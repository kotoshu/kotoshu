# frozen_string_literal: true

require "set"

module Kotoshu
  module Postcorrect
    # The post-correction pipeline for ASR transcripts and OCR text.
    #
    # For each word token that is not a dictionary word, the corrector
    # builds candidates in this order (lower category first):
    #
    # 1. cross-script look-alike normalisation (a token mixing Latin,
    #    Cyrillic or Greek letters is mapped to its dominant script);
    #    diacritic restoration (a dictionary word folding to the token);
    # 2. OCR confusion-table replacements (source +:ocr+ only);
    # 3. a join of two whitespace-separated tokens that forms one
    #    dictionary word (+:merge+);
    # 4. the dictionary edit sweep (SymSpell deletion index, up to
    #    +max_edits+);
    # 5. a split of one token into two dictionary words (+:split+).
    #
    # A token that is already a dictionary word is never changed, so
    # real-word decisions are out of scope: +real_word_corrections+ is
    # false and no contextual scoring is applied.
    class Corrector
      # Plain-language boundaries attached to every result.
      LIMITS = [
        "real-word corrections are disabled: no calibrated contextual layer is available, so only non-word edits are applied",
        "no punctuation restoration",
        "tokens containing an apostrophe are left unchanged",
        "a join requires a single-space gap and a dictionary word; a split requires two dictionary words"
      ].freeze

      # Internal candidate before it becomes an Edit. +score+ is the
      # ranking score (confidence plus a dictionary-frequency prior where
      # applicable); +order+ breaks ties by the producer's own order.
      Candidate = Struct.new(
        :text, :kind, :rule, :confidence, :distance, :priority,
        :score, :order,
        keyword_init: true
      )

      # @param source [Symbol, String] :asr or :ocr
      # @param language [String] language code (en, fr, de, ...)
      # @param dictionary [Object] a dictionary responding to #lookup?
      #   and #words (Kotoshu::Dictionary::*)
      # @param vocabulary [Array<String>, Set<String>, String, nil] extra
      #   protected terms (strings or a file path, one term per line)
      # @param max_edits [Integer] maximum edit distance for the sweep
      # @param edit_sweep [Boolean] run the dictionary edit sweep
      # @param frequency_ranked [Boolean] the dictionary word order is a
      #   frequency ranking (most frequent first), so ties between OCR
      #   table candidates prefer the more common word
      def initialize(source:, dictionary:, language: "en", vocabulary: nil,
                     max_edits: 2, edit_sweep: true, frequency_ranked: false)
        @source = normalize_source(source)
        @language = language.to_s
        @dictionary = dictionary
        @vocabulary = build_vocabulary(vocabulary)
        @max_edits = Integer(max_edits)
        raise ArgumentError, "max_edits must be >= 1" if @max_edits < 1

        @edit_sweep = edit_sweep ? true : false
        @frequency_ranked = frequency_ranked ? true : false
      end

      # Correct +text+.
      #
      # @param text [String]
      # @return [Result]
      def correct(text)
        text = text.to_s
        tokens = Tokenizer.tokenize(text, source: @source)
        edits = []
        consumed = {}
        word_count = 0
        i = 0
        while i < tokens.length
          tok = tokens[i]
          if tok.kind == :word
            word_count += 1
            if !consumed[i] && !skip_token?(tok)
              edit, last_index = correction_for(tokens, i, consumed)
              if edit
                edits << edit
                (i..last_index).each { |k| consumed[k] = true }
              end
            end
          end
          i += 1
        end
        correct_text = apply_edits(text, edits)
        Result.new(
          text: text, corrected: correct_text, edits: edits,
          source: @source, language: @language, token_count: word_count,
          real_word_corrections: false, limits: LIMITS.dup
        )
      end

      private

      def normalize_source(source)
        value = source.to_s.downcase.to_sym
        unless %i[asr ocr].include?(value)
          raise ArgumentError, "source must be :asr or :ocr (got #{source.inspect})"
        end

        value
      end

      def build_vocabulary(vocabulary)
        terms = case vocabulary
                when nil then []
                when Set then vocabulary.to_a
                when Array then vocabulary
                when String
                  File.readlines(vocabulary, chomp: true)
                    .map(&:strip)
                    .reject { |line| line.empty? || line.start_with?("#") }
                else Array(vocabulary)
                end
        terms.map { |term| term.to_s.downcase }.to_set
      end

      # Tokens that are never corrected.
      def skip_token?(tok)
        return true if tok.text.length < 2
        return true if %i[han kana].include?(tok.script)
        return true if tok.text.match?(/['\u2019]/)
        return true if @vocabulary.include?(tok.text.downcase)

        valid_word?(tok.text)
      end

      # Find the correction for tokens[i]; returns [edit, last_consumed_index]
      # or nil.
      def correction_for(tokens, i, consumed)
        tok = tokens[i]
        if tok.digits?
          # A token with digits only takes OCR confusion candidates; it
          # is never passed to the word edit sweep.
          cands = ocr_candidates(tok)
          return nil if cands.empty?

          cands = rank(cands)
          return [build_edit(tok, cands.first, cands), i]
        end

        strong = []
        strong.concat(homoglyph_candidates(tok))
        strong.concat(diacritic_candidates(tok))
        strong.concat(ocr_candidates(tok)) if @source == :ocr
        strong = rank(strong)
        return [build_edit(tok, strong.first, strong), i] unless strong.empty?

        merge = merge_correction(tokens, i, consumed)
        return merge if merge

        sweep = rank(edit_sweep_candidates(tok))
        # A distance-1 dictionary edit is stronger evidence than a split;
        # a two-word split of a concatenation is stronger than a
        # distance-2 edit.
        distance_one = sweep.select { |cand| cand.distance == 1 }
        return [build_edit(tok, distance_one.first, distance_one), i] unless distance_one.empty?

        split = split_candidate(tok)
        return [build_edit(tok, split, [split]), i] if split

        return [build_edit(tok, sweep.first, sweep), i] unless sweep.empty?

        nil
      end

      # Candidate ranking: lower category first, then fewer edits, then
      # the ranking score, the producer's own order and the text.
      def rank(candidates)
        deduped = {}
        candidates.each do |cand|
          key = cand.text.downcase
          existing = deduped[key]
          if existing.nil? || (sort_key(cand) <=> sort_key(existing)).negative?
            deduped[key] = cand
          end
        end
        deduped.values.sort_by { |cand| sort_key(cand) }
      end

      def sort_key(cand)
        [cand.priority, cand.distance || 0, -cand.score, cand.order, cand.text]
      end

      def make_candidate(text:, kind:, rule:, confidence:, distance:, priority:,
                         order: 0, score: nil)
        Candidate.new(
          text: text, kind: kind, rule: rule, confidence: confidence,
          distance: distance, priority: priority,
          score: score || confidence, order: order
        )
      end

      # True when +text+ is a dictionary word (exact, lowercase or
      # capitalised form).
      def valid_word?(text)
        return false if text.nil? || text.empty?
        return true if @dictionary.lookup?(text)

        lower = text.downcase
        return true if lower != text && @dictionary.lookup?(lower)

        cap = text.capitalize
        cap != text && @dictionary.lookup?(cap)
      end

      # Preserve the case pattern of +original+ in a candidate word.
      def match_case(candidate, original)
        return candidate if candidate == original

        letters = original.gsub(/[^\p{L}]/, "")
        return candidate if letters.empty?

        if letters.length > 1 && letters == letters.upcase && letters != letters.downcase
          candidate.upcase
        elsif original[0].match?(/\p{Lu}/)
          candidate[0].upcase + candidate[1..].to_s
        else
          candidate
        end
      end

      def homoglyph_candidates(tok)
        Confusions.homoglyph_candidates(tok.text).filter_map do |candidate, rule|
          next if candidate.downcase == tok.text.downcase
          next unless valid_word?(candidate)

          make_candidate(
            text: match_case(candidate, tok.text), kind: :homoglyph, rule: rule,
            confidence: 0.95, distance: 1, priority: 0
          )
        end
      end

      # Folded dictionary index: folded form => dictionary words in
      # dictionary order (frequency order for a frequency-ranked list).
      def folded_index
        @folded_index ||= begin
          index = {}
          @dictionary.words.each do |word|
            next if word.nil? || word.empty?

            key = Diacritics.fold(word, @language)
            (index[key] ||= []) << word
          end
          index
        end
      end

      def diacritic_candidates(tok)
        return [] unless Diacritics.language?(@language)
        return [] unless @dictionary.respond_to?(:words)

        key = Diacritics.fold(tok.text, @language)
        return [] if key.empty?

        words = folded_index[key]
        return [] if words.nil? || words.empty?

        candidates = words.reject { |w| w.downcase == tok.text.downcase }.uniq
        return [] if candidates.empty?

        candidates.first(3).each_with_index.map do |word, idx|
          confidence = candidates.length == 1 ? 0.9 : [0.85 - (0.05 * idx), 0.6].max
          # Fold-equal words are all one restoration class; dictionary
          # order (frequency order for a ranked lexicon) decides between
          # them, carried by +order+ and the confidence index.
          make_candidate(
            text: match_case(word, tok.text), kind: :diacritic,
            rule: "diacritic:fold", confidence: confidence.round(4),
            distance: 1, priority: 0, order: idx
          )
        end
      end

      def primary_script(text)
        scripts = Tokenizer.scripts_in(text)
        return nil if scripts.empty?
        return scripts.first if scripts.length == 1

        counts = Hash.new(0)
        text.each_char do |ch|
          script = Tokenizer.script_of(ch)
          counts[script] += 1 if script
        end
        counts.max_by { |script, count| [count, -scripts.index(script)] }.first
      end

      # 1-based position of +text+ in the dictionary word list (frequency
      # order for a frequency-ranked lexicon), or nil. Built once.
      def word_rank(text)
        if !defined?(@word_rank) || @word_rank.nil?
          ranks = {}
          @dictionary.words.each_with_index do |word, idx|
            key = word.downcase
            ranks[key] ||= idx + 1
          end
          @word_rank = ranks
        end
        @word_rank[text.downcase]
      end

      # Frequency prior for a dictionary candidate: a common word beats a
      # rare word when two table entries both yield a dictionary word.
      def frequency_bonus(rank)
        return 0.0 if rank.nil?

        if rank <= 100 then 0.20
        elsif rank <= 1000 then 0.15
        elsif rank <= 5000 then 0.10
        elsif rank <= 20_000 then 0.05
        else 0.0
        end
      end

      def ocr_candidates(tok)
        return [] unless @source == :ocr

        script = primary_script(tok.text)
        return [] if script.nil?

        entries = Confusions.ocr_entries_for(script)
        return [] if entries.empty?

        Confusions.replacement_candidates(tok.text, entries, max_replacements: 2).filter_map do |hit|
          candidate = hit[:candidate]
          next if candidate.downcase == tok.text.downcase
          next unless valid_word?(candidate)

          base = hit[:weight].round(4)
          rank = @frequency_ranked ? word_rank(candidate) : nil
          make_candidate(
            text: match_case(candidate, tok.text), kind: :ocr_confusion,
            rule: hit[:rule], confidence: base,
            distance: hit[:distance], priority: 1,
            order: rank || 0,
            score: (base + frequency_bonus(rank)).round(4)
          )
        end
      end

      # The dictionary edit sweep (SymSpell deletion index), built once
      # on first use.
      def edit_strategy
        return @edit_strategy if defined?(@edit_strategy)

        @edit_strategy = if @edit_sweep && @dictionary.respond_to?(:words)
                           Kotoshu::Suggestions::Strategies::SymSpellStrategy.new(
                             dictionary: @dictionary,
                             language_code: @language,
                             max_results: [@max_edits + 3, 5].max,
                             max_deletion_distance: [@max_edits, 2].min
                           )
                         end
      end

      # All-uppercase OOV tokens are treated as acronyms and left to the
      # table rules; camelCase tokens are treated as identifiers.
      def acronym?(text)
        text.length > 1 && text == text.upcase && text != text.downcase &&
          text.match?(/\A\p{Lu}+\z/)
      end

      def camel_case?(text)
        text.length > 1 && text[1..].match?(/\p{Lu}/)
      end

      def edit_sweep_candidates(tok)
        return [] unless @edit_sweep
        return [] if tok.text.length < 4
        return [] if acronym?(tok.text) || camel_case?(tok.text)

        strategy = edit_strategy
        return [] if strategy.nil?

        word = tok.text.downcase
        context = Kotoshu::Suggestions::Context.new(
          word: word, dictionary: @dictionary,
          max_results: [@max_edits + 3, 5].max
        )
        set = strategy.generate(context)
        set.suggestions.each_with_index.filter_map do |suggestion, idx|
          candidate = suggestion.word.to_s
          distance = suggestion.distance.to_i
          next if distance < 1 || distance > @max_edits
          next if distance == 2 && tok.text.length < 6
          next if candidate.downcase == word
          next unless valid_word?(candidate)

          confidence = (1.0 / (1.0 + (0.5 * distance))).round(4)
          make_candidate(
            text: match_case(candidate, tok.text), kind: :edit_sweep,
            rule: "edit_sweep:#{suggestion.source || 'symspell'}",
            confidence: confidence, distance: distance, priority: 3,
            order: idx
          )
        end
      rescue StandardError
        []
      end

      # Join tokens[i] with an adjacent word token when the gap is one
      # space and the joined string is a dictionary word while the pair
      # is not itself two dictionary words.
      def merge_correction(tokens, i, consumed)
        tok = tokens[i]
        options = []
        previous = adjacent_word(tokens, i, -1, consumed)
        if previous
          options << [previous, tok, :previous, i]
        end
        following = adjacent_word(tokens, i, 1, consumed)
        if following
          options << [tok, following, :next, i + 2]
        end
        options.each do |left, right, side, last_index|
          joined = left.text + right.text
          next if joined.length < 4
          next unless valid_word?(joined)
          next if valid_word?(left.text) && valid_word?(right.text)

          confidence = 0.7
          edit = Edit.new(
            char_start: left.char_start, char_end: right.char_end,
            byte_start: left.byte_start, byte_end: right.byte_end,
            line: left.line, column: left.column,
            before: "#{left.text} #{right.text}", after: joined,
            kind: :merge, rule: "merge:dictionary-join",
            confidence: confidence, distance: 1,
            alternatives: [{ text: joined, confidence: confidence }]
          )
          return [edit, side == :next ? last_index : i]
        end
        nil
      end

      # The word token at tokens[i + direction] when exactly one space
      # token separates it from tokens[i]; nil otherwise.
      def adjacent_word(tokens, i, direction, consumed)
        space_index = i + direction
        word_index = i + (2 * direction)
        return nil if space_index.negative? || word_index.negative?
        return nil if space_index >= tokens.length || word_index >= tokens.length

        space = tokens[space_index]
        word = tokens[word_index]
        return nil unless space.kind == :space && space.text == " "
        return nil unless word.kind == :word
        return nil if consumed[word_index]
        return nil if direction.negative? && consumed[space_index]

        word
      end

      # Split one non-word token into two dictionary words; the earliest
      # split with both parts at least two characters wins.
      def split_candidate(tok)
        return nil if acronym?(tok.text) || camel_case?(tok.text)

        chars = tok.text.chars
        return nil if chars.length < 5

        (2..(chars.length - 2)).each do |cut|
          left = chars[0...cut].join
          right = chars[cut..].join
          next unless valid_word?(left) && valid_word?(right)

          after = "#{left} #{right}"
          return make_candidate(
            text: after, kind: :split, rule: "split:dictionary",
            confidence: 0.7, distance: 1, priority: 4
          )
        end
        nil
      end

      def build_edit(tok, best, candidates)
        alternatives = candidates.first(3).map do |cand|
          { text: cand.text, confidence: cand.confidence }
        end
        Edit.new(
          char_start: tok.char_start, char_end: tok.char_end,
          byte_start: tok.byte_start, byte_end: tok.byte_end,
          line: tok.line, column: tok.column,
          before: tok.text, after: best.text,
          kind: best.kind, rule: best.rule,
          confidence: best.confidence, distance: best.distance,
          alternatives: alternatives
        )
      end

      # Rebuild the text by replacing each edit span in order.
      def apply_edits(text, edits)
        return text if edits.empty?

        chars = text.chars
        out = +""
        cursor = 0
        edits.sort_by(&:char_start).each do |edit|
          out << chars[cursor...edit.char_start].join
          out << edit.after
          cursor = edit.char_end
        end
        out << chars[cursor..].join
        out
      end
    end
  end
end
