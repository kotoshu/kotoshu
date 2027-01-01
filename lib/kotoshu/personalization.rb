# frozen_string_literal: true

require "json"
require "fileutils"
require "time"

module Kotoshu
  # Opt-in local learner over the user's own spelling decisions.
  #
  # Records two signals, both local to this machine:
  #
  # - accepted suggestions: a (typo -> correction) decision, recorded
  #   by the CLI interactive review and callable from the API
  #   ({.record_accept});
  # - personal dictionary words: words added to personal.dic / via
  #   `kotoshu personal add` ({.record_word}, hooked in
  #   {PersonalDictionary.add_word}).
  #
  # Every signal carries a weight that decays with an exponential
  # half-life ({DEFAULT_HALF_LIFE_DAYS}, 30 days by default): a
  # decision made one half-life ago counts half as much. When enabled,
  # {.rerank} reorders the generated suggestion slate for the typed
  # word: a previously accepted correction for that exact typo leads
  # the slate (and is re-inserted when the base pipeline dropped it),
  # and learned/personal words move ahead of other candidates.
  #
  # Privacy: the data lives in `~/.config/kotoshu/personalization.json`
  # (XDG config dir; override with KOTOSHU_PERSONALIZATION_PATH or
  # KOTOSHU_CONFIG_PATH). This class performs no network I/O; nothing is
  # sent anywhere. The learner is off by default (KOTOSHU_PERSONALIZATION
  # / {Configuration#personalization}); when off nothing is read,
  # recorded, or written and suggestions are returned unchanged. Reset
  # with `kotoshu personal reset` or {.reset!}.
  class Personalization
    # On-disk schema version.
    VERSION = 1

    # Weight half-life in days: a recorded decision loses half its
    # weight every 30 days.
    DEFAULT_HALF_LIFE_DAYS = 30.0

    # Boost applied to a candidate accepted for the same typo,
    # multiplied by its decayed weight (capped at MAX_WEIGHT).
    EXACT_BOOST = 5.0

    # Boost applied to a candidate that is a learned / personal word.
    WORD_BOOST = 1.5

    # Cap on the decayed weight one entry can accumulate, so repeated
    # accepts saturate instead of dominating forever.
    MAX_WEIGHT = 4.0

    # Entries whose decayed weight falls below this are pruned on the
    # next write and ignored by rerank.
    PRUNE_BELOW = 0.05

    # Upper bound on stored entries per language bucket (pairs + words);
    # the lowest-weight entries are dropped on write.
    MAX_ENTRIES_PER_LANGUAGE = 2000

    # Longest typo/correction/word recorded; longer tokens are ignored
    # (they are identifiers or paste artifacts, not spelling decisions).
    MAX_TOKEN_LENGTH = 64

    # Language bucket for signals that are not language-specific
    # (personal.dic words from `kotoshu personal add`).
    ANY_LANGUAGE = "*"

    # @return [String] Path of the on-disk learner file
    attr_reader :path

    # @return [Float] Decay half-life in days
    attr_reader :half_life_days

    # @param path [String, nil] Learner file path (defaults to
    #   {Paths.personalization_path})
    # @param half_life_days [Float] Decay half-life in days
    # @param clock [#call, nil] Time source returning Time; injectable
    #   for deterministic decay tests
    def initialize(path: nil, half_life_days: DEFAULT_HALF_LIFE_DAYS, clock: nil)
      @path = path || Kotoshu::Paths.personalization_path
      @half_life_days = half_life_days
      @clock = clock || -> { Time.now }
    end

    class << self
      # Is the learner switched on? With a Configuration argument its
      # +personalization+ flag decides; without one the
      # KOTOSHU_PERSONALIZATION environment value decides (default off).
      #
      # @param configuration [Configuration, nil]
      # @return [Boolean]
      def enabled?(configuration = nil)
        return configuration.personalization ? true : false if configuration

        switch = ENV.fetch("KOTOSHU_PERSONALIZATION", "false").to_s
        switch.match?(/\A(true|t|yes|y|1)\z/i)
      end

      # Record an accepted suggestion (typo -> correction). No-op unless
      # the learner is enabled (pass +enabled:+ to override the
      # environment switch, or call the instance method directly).
      #
      # @param typo [String] The misspelled word shown to the user
      # @param correction [String] The suggestion the user accepted
      # @param language [String] Language code
      # @param enabled [Boolean, nil] Override the switch
      # @param path [String, nil] Learner file path override
      # @return [Boolean] true when recorded
      def record_accept(typo, correction, language: "en", enabled: nil, path: nil)
        return false unless enabled.nil? ? enabled? : enabled

        new(path: path).record_accept(typo, correction, language: language)
      rescue StandardError
        false
      end

      # Record a word the user added to their personal dictionary. No-op
      # unless the learner is enabled.
      #
      # @param word [String] The added word
      # @param language [String, nil] Language code; nil stores it in
      #   the language-neutral bucket
      # @param enabled [Boolean, nil] Override the switch
      # @param path [String, nil] Learner file path override
      # @return [Boolean]
      def record_word(word, language: nil, enabled: nil, path: nil)
        return false unless enabled.nil? ? enabled? : enabled

        new(path: path).record_word(word, language: language)
      rescue StandardError
        false
      end

      # Reorder +suggestions+ using the local learner. Returns the input
      # set unchanged when the file is absent/empty or nothing learned
      # applies.
      #
      # @param suggestions [Suggestions::SuggestionSet]
      # @param typo [String] The typed word
      # @param language [String] Language code
      # @param path [String, nil] Learner file path override
      # @return [Suggestions::SuggestionSet]
      def rerank(suggestions, typo:, language: "en", path: nil)
        new(path: path).rerank(suggestions, typo: typo, language: language)
      rescue StandardError
        suggestions
      end

      # Delete the learner file. Returns true when a file was removed.
      #
      # @param path [String, nil] Learner file path override
      # @return [Boolean]
      def reset!(path: nil)
        new(path: path).reset!
      rescue StandardError
        false
      end

      # Counts of active learned signals for display.
      #
      # @param language [String, nil] restrict to a language; nil counts
      #   every bucket
      # @param path [String, nil] Learner file path override
      # @return [Hash] { pairs:, words:, languages: }
      def summary(language: nil, path: nil)
        new(path: path).summary(language: language)
      rescue StandardError
        { pairs: 0, words: 0, languages: [] }
      end
    end

    # Record an accepted suggestion for +typo+.
    #
    # @param typo [String]
    # @param correction [String]
    # @param language [String]
    # @param weight [Float] Signal weight to add (default 1.0)
    # @return [Boolean] true when recorded
    def record_accept(typo, correction, language: "en", weight: 1.0)
      typo_key = normalize_token(typo)
      correction_key = normalize_token(correction)
      return false if typo_key.nil? || correction_key.nil? || typo_key == correction_key

      bucket = language_bucket(language || "en")
      update_entry(bucket, "pairs", typo_key, correction_key, weight)
    end

    # Record a word the user added to their personal dictionary.
    #
    # @param word [String]
    # @param language [String, nil] nil stores in the language-neutral bucket
    # @param weight [Float]
    # @return [Boolean]
    def record_word(word, language: nil, weight: 1.0)
      word_key = normalize_token(word)
      return false if word_key.nil?

      bucket = language_bucket(language || ANY_LANGUAGE)
      update_entry(bucket, "words", word_key, nil, weight)
    end

    # Reorder a suggestion set for +typo+.
    #
    # @param suggestion_set [Suggestions::SuggestionSet]
    # @param typo [String]
    # @param language [String]
    # @return [Suggestions::SuggestionSet]
    def rerank(suggestion_set, typo:, language: "en")
      return suggestion_set if suggestion_set.nil? || suggestion_set.empty?

      typo_key = normalize_token(typo)
      return suggestion_set if typo_key.nil?

      data = load_data
      now = current_time
      pair_weights = weights_for(data, "pairs", typo_key, language, now)
      word_weights = word_map_for(data, language, now)
      return suggestion_set if pair_weights.empty? && word_weights.empty?

      # Exact accepted corrections not present in the base slate are
      # re-inserted: the user told us this is the right word for this
      # exact typo before.
      candidates = suggestion_set.to_a.dup
      present = candidates.map { |s| s.word.to_s.downcase }
      pair_weights.each do |word, weight|
        next if weight < PRUNE_BELOW
        next if present.include?(word)

        candidates << Suggestions::Suggestion.new(
          word: word,
          distance: 1,
          confidence: 0.5,
          source: :personalization,
          learned: true
        )
        present << word
      end

      boosts = candidates.map do |suggestion|
        word = suggestion.word.to_s.downcase
        exact = pair_weights[word] || 0.0
        learned = word_weights[word] || 0.0
        exact = 0.0 if exact < PRUNE_BELOW
        learned = 0.0 if learned < PRUNE_BELOW
        (EXACT_BOOST * [exact, MAX_WEIGHT].min) + (WORD_BOOST * [learned, MAX_WEIGHT].min)
      end

      return suggestion_set if boosts.none?(&:positive?)

      ordered = candidates.each_with_index.sort_by do |_, idx|
        [-boosts[idx], idx]
      end.map(&:first)

      Suggestions::SuggestionSet.new(
        ordered, max_size: suggestion_set.max_size, ranked: true
      )
    end

    # Delete the learner file.
    #
    # @return [Boolean] true when a file was removed
    def reset!
      return false unless File.exist?(@path)

      File.delete(@path)
      true
    rescue SystemCallError
      false
    end

    # Count active (non-decayed-out) signals.
    #
    # @param language [String, nil]
    # @return [Hash] { pairs:, words:, languages: }
    def summary(language: nil)
      data = load_data
      now = current_time
      buckets =
        if language
          [language_bucket(language)]
        else
          data["languages"].keys
        end
      pairs = 0
      words = 0
      buckets.each do |bucket|
        lang_data = data["languages"][bucket] || {}
        (lang_data["pairs"] || {}).each do |_typo, corrections|
          next unless corrections.is_a?(Hash)

          corrections.each_value do |entry|
            pairs += 1 if effective_weight(entry, now) >= PRUNE_BELOW
          end
        end
        (lang_data["words"] || {}).each_value do |entry|
          words += 1 if effective_weight(entry, now) >= PRUNE_BELOW
        end
      end
      { pairs: pairs, words: words, languages: data["languages"].keys }
    end

    private

    def current_time
      @clock.call
    end

    def normalize_token(token)
      return nil if token.nil?

      key = token.to_s.strip.downcase
      return nil if key.empty? || key.length > MAX_TOKEN_LENGTH
      return nil unless key.match?(/\p{L}/)

      key
    end

    def language_bucket(language)
      code = language.to_s.strip.downcase
      code.empty? ? "en" : code
    end

    # Decayed weight of a stored entry {"weight" => Float, "at" => iso8601}.
    def effective_weight(entry, now)
      return 0.0 unless entry.is_a?(Hash)

      weight = entry["weight"].to_f
      at = begin
        Time.iso8601(entry["at"].to_s)
      rescue ArgumentError
        nil
      end
      return weight if at.nil?

      age_days = (now - at) / 86_400.0
      age_days = 0.0 if age_days.negative?
      weight * (0.5**(age_days / @half_life_days))
    end

    # Add a signal to [bucket][section][key] (and [key][subkey] when
    # +subkey+ is given), decaying the previous weight first and capping
    # at MAX_WEIGHT.
    def update_entry(bucket, section, key, subkey, weight)
      data = load_data
      now = current_time
      languages = (data["languages"] ||= {})
      lang_data = (languages[bucket] ||= {})
      section_data = (lang_data[section] ||= {})

      target = section_data
      if subkey
        target = (section_data[key] ||= {})
        entry_key = subkey
      else
        entry_key = key
      end

      previous = effective_weight(target[entry_key], now)
      new_weight = [previous + weight.to_f, MAX_WEIGHT].min
      target[entry_key] = { "weight" => new_weight, "at" => now.utc.iso8601 }

      prune_bucket!(lang_data, now)
      save_data(data)
    end

    def prune_bucket!(lang_data, now)
      %w[pairs words].each do |section|
        table = lang_data[section]
        next unless table.is_a?(Hash)

        if section == "pairs"
          table.each_value do |corrections|
            next unless corrections.is_a?(Hash)

            corrections.delete_if { |_w, entry| effective_weight(entry, now) < PRUNE_BELOW }
          end
          table.delete_if { |_typo, corrections| corrections.empty? }
        else
          table.delete_if { |_w, entry| effective_weight(entry, now) < PRUNE_BELOW }
        end
      end

      # Bound the bucket: drop the lowest-weight entries first.
      total = count_entries(lang_data)
      return if total <= MAX_ENTRIES_PER_LANGUAGE

      excess = total - MAX_ENTRIES_PER_LANGUAGE
      scored = []
      (lang_data["words"] || {}).each do |word, entry|
        scored << [effective_weight(entry, now), :word, word]
      end
      (lang_data["pairs"] || {}).each do |typo, corrections|
        next unless corrections.is_a?(Hash)

        corrections.each do |word, entry|
          scored << [effective_weight(entry, now), :pair, [typo, word]]
        end
      end
      scored.sort_by! { |weight, _, _| weight }
      scored.first(excess).each do |_weight, kind, key|
        if kind == :word
          lang_data["words"].delete(key)
        else
          typo, word = key
          corrections = lang_data["pairs"][typo]
          next unless corrections

          corrections.delete(word)
          lang_data["pairs"].delete(typo) if corrections.empty?
        end
      end
    end

    def count_entries(lang_data)
      count = (lang_data["words"] || {}).size
      (lang_data["pairs"] || {}).each_value do |corrections|
        count += corrections.is_a?(Hash) ? corrections.size : 0
      end
      count
    end

    # Decayed weights of exact corrections for +typo+ across the
    # language bucket and the language-neutral bucket.
    def weights_for(data, section, typo, language, now)
      result = {}
      [language_bucket(language), ANY_LANGUAGE].uniq.each do |bucket|
        entries = data.dig("languages", bucket, section, typo)
        next unless entries.is_a?(Hash)

        entries.each do |word, entry|
          result[word] = effective_weight(entry, now)
        end
      end
      result
    end

    # Decayed word weights across the language bucket and the
    # language-neutral bucket.
    def word_map_for(data, language, now)
      result = {}
      [language_bucket(language), ANY_LANGUAGE].uniq.each do |bucket|
        entries = data.dig("languages", bucket, "words")
        next unless entries.is_a?(Hash)

        entries.each do |word, entry|
          result[word] = effective_weight(entry, now)
        end
      end
      result
    end

    def load_data
      return empty_data unless File.exist?(@path)

      parsed = JSON.parse(File.read(@path))
      return empty_data unless parsed.is_a?(Hash) && parsed["languages"].is_a?(Hash)

      parsed
    rescue JSON::ParserError, SystemCallError
      # A corrupt or unreadable learner file must never break suggest.
      empty_data
    end

    def empty_data
      { "version" => VERSION, "languages" => {} }
    end

    def save_data(data)
      tmp = nil
      FileUtils.mkdir_p(File.dirname(@path))
      tmp = "#{@path}.tmp.#{Process.pid}"
      File.write(tmp, JSON.pretty_generate(data) + "\n")
      File.rename(tmp, @path)
      true
    rescue SystemCallError
      false
    ensure
      begin
        File.delete(tmp) if tmp && File.exist?(tmp)
      rescue SystemCallError
        nil
      end
    end
  end
end
