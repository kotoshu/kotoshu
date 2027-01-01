# frozen_string_literal: true

require "yeptris"

module Kotoshu
  module Cjk
    # Pinyin/homophone candidate generation over a variant-pure Chinese
    # word list (the frequency list), backed by the embedded pinyin
    # table (data/confusion/pinyin.json).
    #
    # Given a token (a word or an error span), the generator returns
    # dictionary words at the same length built by replacing one or two
    # characters with a homophone at the chosen comparison level:
    #
    # - :strict    same pinyin syllable including tone (the IME
    #              same-syllable error class: 出线 -> 出现);
    # - :toneless  same syllable ignoring tone (xian4/xian2);
    # - :fuzzy     toneless plus the Mandarin confusable pairs (z/zh,
    #              c/ch, s/sh, n/l, en/eng, in/ing, an/ang, ian/iang,
    #              uan/uang).
    #
    # Candidates are ranked by (substitutions, dictionary rank), where
    # the dictionary rank is the 1-based position in the ordered word
    # list (frequency order for a frequency list). This is candidate
    # generation only: no context scorer ships with it (the project's
    # real-word reranker was a measured null), so the caller decides
    # among the candidates.
    #
    # The lexicon must be one variant's list (see
    # {Kotoshu::Cjk::CHINESE_VARIANTS}); no variant conversion runs here.
    class HomophoneCandidates
      TABLE_PATH = File.expand_path("../data/confusion/pinyin.json", __dir__).freeze
      TABLE_KEY = :kotoshu_cjk_pinyin_table

      # One candidate word.
      Candidate = Struct.new(:word, :substitutions, :rank, :positions, keyword_init: true)

      # @return [String] the Chinese variant of the lexicon
      attr_reader :language
      # @return [Symbol] the pinyin comparison level
      attr_reader :level

      # The shared pinyin table, loaded once per Ractor.
      def self.table
        storage = Kotoshu::RactorLocal.storage
        storage[TABLE_KEY] ||= Yeptris::JSON.load(File.read(TABLE_PATH, encoding: "UTF-8"))
      end

      # @param words [Array<String>] ordered lexicon words (frequency order)
      # @param language [String] one Chinese variant code
      # @param level [Symbol] :strict, :toneless or :fuzzy
      def initialize(words:, language: "zh-Hans-CN", level: :strict)
        @language = language.to_s
        unless Kotoshu::Cjk::CHINESE_VARIANTS.include?(@language)
          raise ArgumentError,
                "language must be one of #{Kotoshu::Cjk::CHINESE_VARIANTS.join(', ')} (got #{language.inspect})"
        end
        @level = Pinyin.normalize_level(level)
        @words = words.map(&:to_s).reject(&:empty?).uniq
        @rank = {}
        @words.each_with_index { |word, idx| @rank[word] ||= idx + 1 }
        @position_sets = {}
        build_homophone_groups
      end

      # Number of lexicon words.
      def lexicon_size
        @words.length
      end

      # 1-based rank of +word+ in the ordered lexicon, or nil.
      def rank_of(word)
        @rank[word.to_s]
      end

      # True when +a+ and +b+ are homophones at this level.
      def homophone?(a, b)
        return false if a == b

        (@char_homophones[a] || []).include?(b)
      end

      # Homophone characters for +ch+ at this level (empty when none).
      def char_homophones(ch)
        @char_homophones[ch] || []
      end

      # Candidate lexicon words reachable from +token+ by replacing up to
      # +max_substitutions+ characters with homophones.
      #
      # @param token [String]
      # @param max_substitutions [Integer] 1 or 2
      # @param limit [Integer] maximum candidates returned
      # @return [Array<Candidate>] ranked by (substitutions, rank, word)
      def candidates(token, max_substitutions: 1, limit: 10)
        chars = token.to_s.chars
        return [] if chars.empty? || limit <= 0

        max_substitutions = Integer(max_substitutions)
        raise ArgumentError, "max_substitutions must be 1 or 2" unless [1, 2].include?(max_substitutions)

        options = chars.map { |ch| @char_homophones[ch] || [] }
        positions = options.each_index.select { |i| !options[i].empty? }
        return [] if positions.empty?

        length = chars.length
        position_sets = position_sets_for(length)
        results = {}

        add_single(results, chars, positions, options, position_sets)
        add_pairs(results, chars, positions, options, position_sets) if max_substitutions >= 2 && length >= 2

        results.values
          .sort_by { |cand| [cand.substitutions, cand.rank, cand.word] }
          .first(limit)
      end

      private

      def add_single(results, chars, positions, options, position_sets)
        positions.each do |pos|
          options[pos].each do |replacement|
            next unless position_sets[pos][replacement]

            candidate = chars.dup
            candidate[pos] = replacement
            word = candidate.join
            rank = @rank[word]
            next if rank.nil? || results.key?(word)

            results[word] = Candidate.new(
              word: word, substitutions: 1, rank: rank, positions: [pos]
            )
          end
        end
      end

      def add_pairs(results, chars, positions, options, position_sets)
        positions.combination(2).each do |first, second|
          first_options = options[first].select { |ch| position_sets[first][ch] }
          second_options = options[second].select { |ch| position_sets[second][ch] }
          next if first_options.empty? || second_options.empty?

          first_options.each do |a|
            second_options.each do |b|
              candidate = chars.dup
              candidate[first] = a
              candidate[second] = b
              word = candidate.join
              rank = @rank[word]
              next if rank.nil? || results.key?(word)

              results[word] = Candidate.new(
                word: word, substitutions: 2, rank: rank, positions: [first, second]
              )
            end
          end
        end
      end

      # Build char => homophone chars for this level from the table's
      # syllable groups (union over every reading of the character).
      def build_homophone_groups
        table = self.class.table
        syllable_chars = table["syllable_chars"] || {}
        groups = Hash.new { |h, k| h[k] = [] }
        syllable_chars.each do |syllable, chars|
          key = Pinyin.key(syllable, @level)
          groups[key].concat(Array(chars))
        end
        groups.each_value(&:uniq!)

        homophones = {}
        syllable_chars.each do |syllable, chars|
          group = groups[Pinyin.key(syllable, @level)]
          Array(chars).each do |ch|
            (homophones[ch] ||= []).concat(group)
          end
        end
        homophones.each do |ch, list|
          list.uniq!
          list.delete(ch)
        end
        @char_homophones = homophones
      end

      # For each position, the set of characters that occur at that
      # position in lexicon words of the same length. Built lazily.
      def position_sets_for(length)
        @position_sets[length] ||= begin
          sets = Array.new(length) { {} }
          @words.each do |word|
            next unless word.length == length

            word.each_char.with_index { |ch, idx| sets[idx][ch] = true }
          end
          sets
        end
      end
    end
  end
end
