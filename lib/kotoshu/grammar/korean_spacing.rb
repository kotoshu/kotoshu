# frozen_string_literal: true

require "set"
require "yaml"

module Kotoshu
  module Grammar
    # Original Korean spacing (띄어쓰기) rule tier.
    #
    # The rule data lives in rules/ko/spacing.yml and covers four
    # unambiguous boundary families:
    #
    # - particles: a standalone particle attaches to the preceding word
    #   (학교 에 -> 학교에); single-syllable particles with an allomorph
    #   (을/를, 은/는, 와/과, 로/으로) require the matching final sound;
    # - endings: a standalone multi-syllable ending attaches to the
    #   stem (먹 었어요 -> 먹었어요, 학생 입니다 -> 학생입니다);
    # - number and unit: an Arabic numeral and its counter attach
    #   (3 개 -> 3개, 한글 맞춤법 제43항);
    # - auxiliary verbs and -(으)ㄹ 수 있다/없다: a joined token splits
    #   at the standard space (먹어보다 -> 먹어 보다, 할수있다 ->
    #   할 수 있다); lexicalized single words are listed as exceptions.
    #
    # Findings use the Grammar::Checker error-hash shape; offsets are
    # character offsets into the input text, end_offset inclusive.
    class KoreanSpacing
      RULES_PATH = File.expand_path("rules/ko/spacing.yml", __dir__).freeze
      HANGUL = /\p{Hangul}/
      HANGUL_RUN = /\p{Hangul}+/
      NUMBER_RUN = /\d[\d,]*/

      Token = Struct.new(:text, :kind, :char_start, :char_end, keyword_init: true)

      # Load the original rule data.
      def self.rules_data(path = RULES_PATH)
        YAML.load_file(path)
      end

      # The Korean rule tier for +language+ if it applies ("ko", "ko-KR").
      def self.for(language, **options)
        base = language.to_s.downcase.split("-").first
        return nil unless base == "ko"

        new(**options)
      end

      # Spacing-aware dictionary lookup for the Korean dictionary.
      #
      # The LibreOffice Korean dictionary is keyed by eojeol forms:
      # 학교에, 사과를, 학생입니다 and 학생이에요 are absent while 학교,
      # 사과, 학생 are present (and some verb forms such as 먹었어요 are
      # headwords). This lookup accepts a word directly, or strips a
      # trailing particle or ending and looks up the stem (or stem + 다).
      #
      # @param word [String]
      # @param dictionary [#lookup?] a Kotoshu dictionary
      # @return [Boolean]
      def self.spacing_aware_lookup?(word, dictionary, rules_path: RULES_PATH)
        new(rules_path: rules_path, dictionary: dictionary).known?(word)
      end

      # @param rules_path [String] path to spacing.yml
      # @param dictionary [#lookup?, nil] optional dictionary for
      #   {#known?}
      def initialize(rules_path: RULES_PATH, dictionary: nil)
        @dictionary = dictionary
        data = self.class.rules_data(rules_path)
        @multi_particles = Array(data.dig("particles", "multi_syllable"))
        @single_particles = Array(data.dig("particles", "single_syllable"))
        @particles = (@multi_particles + @single_particles).to_set
        @particle_allomorphs = data.dig("particles", "allomorphs") || {}
        @particle_block_after_rieul = Set.new(Array(data.dig("particles", "block_after_rieul")))
        @endings = Array(data["endings"]).to_set
        @ending_allomorphs = data["ending_allomorphs"] || {}
        @units = Set.new(Array(data["units"]))
        @aux_verbs = Array(data.dig("auxiliary", "verbs"))
        @can_stems = Array(data.dig("can_suffix", "stems"))
        @can_verbs = Array(data.dig("can_suffix", "verbs"))
      end

      # Check +text+ and return spacing findings.
      #
      # @param text [String]
      # @return [Array<Hash>] error hashes with :rule_id, :type, :start_offset,
      #   :end_offset (inclusive), :target_word, :tokens, :message,
      #   :suggestions and :sentence
      def check(text)
        return [] if text.nil? || text.empty?

        tokens = tokenize(text)
        findings = []
        consumed = Array.new(tokens.length, false)

        tokens.each_with_index do |tok, i|
          next if consumed[i]

          if tok.kind == :number
            finding, last = number_unit_finding(tokens, i, text)
            if finding
              findings << finding
              consumed[i] = true
              consumed[last] = true if last
            end
            next
          end
          next unless tok.kind == :hangul

          intra = aux_finding(tok, text) || can_finding(tok, text)
          if intra
            findings << intra
            next
          end

          finding, last = boundary_finding(tokens, i, text)
          if finding
            findings << finding
            (i..last).each { |k| consumed[k] = true }
          end
        end
        findings
      end

      # Spacing-aware dictionary lookup (see {.spacing_aware_lookup?}).
      def known?(word)
        return false if word.nil? || word.empty? || @dictionary.nil?
        return true if @dictionary.lookup?(word)

        suffixes = (@particles.to_a + @endings.to_a).sort_by { |s| -s.length }
        suffix = suffixes.find { |s| word.length > s.length && word.end_with?(s) }
        return false if suffix.nil?

        stem = word[0...(word.length - suffix.length)]
        return true if @dictionary.lookup?(stem)

        @dictionary.lookup?("#{stem}다")
      end

      private

      # Split the text into Hangul runs, number runs and single
      # non-space characters, with character offsets.
      def tokenize(text)
        tokens = []
        chars = text.chars
        i = 0
        n = chars.length
        while i < n
          ch = chars[i]
          if ch.match?(/\s/)
            i += 1
            next
          end
          start = i
          if ch.match?(HANGUL)
            i += 1 while i < n && chars[i].match?(HANGUL)
            tokens << Token.new(text: chars[start...i].join, kind: :hangul,
                                char_start: start, char_end: i)
          elsif ch.match?(/\d/)
            i += 1 while i < n && (chars[i].match?(/\d/) || chars[i] == ",")
            tokens << Token.new(text: chars[start...i].join, kind: :number,
                                char_start: start, char_end: i)
          else
            i += 1
            tokens << Token.new(text: ch, kind: :punct, char_start: start, char_end: i)
          end
        end
        tokens
      end

      # True when only spaces separate the two tokens.
      def spaces_gap?(text, left, right)
        gap = text[left.char_end...right.char_start]
        !gap.nil? && gap.match?(/\A +\z/)
      end

      # Final-sound class of the last syllable of +word+: :vowel,
      # :rieul, :consonant, or nil for a non-Hangul syllable.
      def final_class(word)
        ch = word.to_s[-1]
        return nil if ch.nil?

        code = ch.ord - 0xAC00
        return nil unless code.between?(0, 11_171)

        jong = code % 28
        return :vowel if jong.zero?
        return :rieul if jong == 8

        :consonant
      end

      def allomorph_ok?(prev_word, constraint)
        klass = final_class(prev_word)
        return false if klass.nil?

        case constraint
        when "vowel" then klass == :vowel
        when "consonant" then %i[consonant rieul].include?(klass)
        when "vowel_or_rieul" then %i[vowel rieul].include?(klass)
        when "consonant_non_rieul" then klass == :consonant
        else false
        end
      end

      def number_unit_finding(tokens, i, text)
        num = tokens[i]
        unit = tokens[i + 1]
        return [nil, nil] unless unit && unit.kind == :hangul
        return [nil, nil] unless @units.include?(unit.text)
        return [nil, nil] unless spaces_gap?(text, num, unit)

        merged = "#{num.text}#{unit.text}"
        finding = build_finding(
          rule_id: "KO_SPACING_NUMBER_UNIT", tokens: [num, unit], text: text,
          after: merged, tokens_text: [num.text, unit.text],
          message: "'#{num.text} #{unit.text}'는 '#{merged}'로 붙여 씁니다."
        )
        [finding, i + 1]
      end

      def boundary_finding(tokens, i, text)
        prev = tokens[i]
        nxt = tokens[i + 1]
        return [nil, nil] unless nxt && nxt.kind == :hangul
        return [nil, nil] unless spaces_gap?(text, prev, nxt)

        if @particles.include?(nxt.text) && !@particles.include?(prev.text)
          return [nil, nil] if particle_blocked?(prev.text, nxt.text)
          return [nil, nil] unless particle_allomorph_ok?(prev.text, nxt.text)

          merged = prev.text + nxt.text
          finding = build_finding(
            rule_id: "KO_SPACING_PARTICLE", tokens: [prev, nxt], text: text,
            after: merged, tokens_text: [prev.text, nxt.text],
            message: "'#{prev.text} #{nxt.text}'는 '#{merged}'로 붙여 씁니다."
          )
          return [finding, i + 1]
        end

        if @endings.include?(nxt.text)
          return [nil, nil] unless ending_allomorph_ok?(prev.text, nxt.text)

          merged = prev.text + nxt.text
          finding = build_finding(
            rule_id: "KO_SPACING_ENDING", tokens: [prev, nxt], text: text,
            after: merged, tokens_text: [prev.text, nxt.text],
            message: "'#{prev.text} #{nxt.text}'는 '#{merged}'로 붙여 씁니다."
          )
          return [finding, i + 1]
        end

        [nil, nil]
      end

      def particle_allomorph_ok?(prev_text, particle)
        return true unless @single_particles.include?(particle)

        constraint = @particle_allomorphs[particle]
        return true if constraint.nil?

        allomorph_ok?(prev_text, constraint)
      end

      def particle_blocked?(prev_text, particle)
        @particle_block_after_rieul.include?(particle) && final_class(prev_text) == :rieul
      end

      def ending_allomorph_ok?(prev_text, ending)
        constraint = @ending_allomorphs[ending]
        return true if constraint.nil?

        allomorph_ok?(prev_text, constraint)
      end

      # Joined verb + auxiliary -> insert the space before the auxiliary.
      def aux_finding(tok, text)
        word = tok.text
        @aux_verbs.each do |rule|
          suffix = rule["suffix"]
          forms = Array(rule["forms"] || [suffix]).sort_by { |f| -f.length }
          exceptions = Set.new(Array(rule["exceptions"]))
          next if exceptions.include?(word)

          endings = Array(rule["endings"])
          form = forms.find { |f| word.length > f.length && word.end_with?(f) }
          next if form.nil?

          prefix = word[0...(word.length - form.length)]
          next unless endings.any? { |ending| prefix.end_with?(ending) }
          next if rule["dictionary_gated"] && !verb_stem_ok?(prefix)

          after = "#{prefix} #{form}"
          return build_finding(
            rule_id: "KO_SPACING_AUXILIARY", tokens: [tok], text: text,
            after: after, tokens_text: [word],
            message: "'#{word}'는 '#{after}'로 띄어 씁니다."
          )
        end
        nil
      end

      # True when +prefix+ is a verb form ending in 어/아/해 whose stem
      # has a -다 dictionary entry (먹어 -> 먹다, 해 -> 하다). Used to
      # keep the 보다 auxiliary split from firing on noun + comparative
      # particle 보다 (출생아보다).
      def verb_stem_ok?(prefix)
        return false if prefix.empty? || @dictionary.nil?

        ending = prefix[-1]
        return false unless %w[어 아 해].include?(ending)
        return @dictionary.lookup?("하다") if prefix == "해"

        stem = prefix[0...-1]
        return false if stem.empty?

        @dictionary.lookup?("#{stem}다")
      end

      # Joined -(으)ㄹ 수 있다/없다 -> insert the spaces.
      def can_finding(tok, text)
        word = tok.text
        @can_stems.each do |stem|
          index = word.index(stem)
          next if index.nil? || index.zero?
          next unless final_class(word[index - 1]) == :rieul

          rest = word[(index + stem.length)..].to_s
          next unless @can_verbs.any? { |verb| rest.start_with?(verb) }

          prefix = word[0...index]
          after = "#{prefix} #{stem} #{rest}"
          return build_finding(
            rule_id: "KO_SPACING_CAN", tokens: [tok], text: text,
            after: after, tokens_text: [word],
            message: "'#{word}'는 '#{after}'로 띄어 씁니다."
          )
        end
        nil
      end

      def build_finding(rule_id:, tokens:, text:, after:, tokens_text:, message:)
        start_offset = tokens.first.char_start
        end_offset = tokens.last.char_end - 1
        {
          rule_id: rule_id,
          type: "spacing",
          start_offset: start_offset,
          end_offset: end_offset,
          target_word: text[start_offset..end_offset],
          tokens: tokens_text,
          message: message,
          suggestions: [after],
          sentence: sentence_for(text, start_offset)
        }
      end

      # The sentence around +offset+ (bounded by sentence punctuation or
      # a newline).
      def sentence_for(text, offset)
        boundary = /[.!?。\n]/
        start = offset
        while start.positive? && !text[start - 1].match?(boundary)
          start -= 1
        end
        finish = offset
        finish += 1 while finish < text.length - 1 && !text[finish].match?(boundary)
        finish += 1 if finish < text.length && text[finish].match?(boundary)
        text[start...finish].strip
      end
    end
  end
end
