# frozen_string_literal: true

module Kotoshu
  module Grammar
    # Local readability estimates for a document and each of its
    # paragraphs. The scores are advisory heuristics: they measure
    # surface features (sentence length, word length, syllable
    # estimates) and are not a conformance test or a substitute for a
    # reader.
    #
    # Formulas (rounded to two decimals):
    #
    # - Flesch Reading Ease (FRE): 206.835 - 1.015 * (words/sentences) -
    #   84.6 * (syllables/words). Higher is easier.
    # - Flesch-Kincaid Grade (FKGL): 0.39 * (words/sentences) +
    #   11.8 * (syllables/words) - 15.59 (US school grade).
    # - LIX: (words/sentences) + 100 * (longWords/words), where a long
    #   word has more than 6 letters. Needs no syllable counting.
    # - Automated Readability Index (ARI): 4.71 * (characters/words) +
    #   0.5 * (words/sentences) - 21.43. Character-based, needs no
    #   syllable counting.
    # - Coleman-Liau Index (CLI): 0.0588 * (characters/words * 100) -
    #   0.296 * (sentences/words * 100) - 15.8. Character-based.
    #
    # Words are runs of letters with internal apostrophes or hyphens.
    # Sentences are split with {TextSegments}; paragraphs are separated
    # by blank lines. Syllables are counted for English only (vowel
    # groups, with a silent final -e adjustment); for other languages
    # the syllable-based scores are nil and reported as not applicable,
    # while LIX, ARI and Coleman-Liau are still computed.
    module Readability
      ADVISORY = "Heuristic readability estimates; not a conformance test and " \
                 "not a substitute for a reader."

      FORMULAS = {
        "fleschReadingEase" => "206.835 - 1.015 * (words/sentences) - 84.6 * (syllables/words)",
        "fleschKincaidGrade" => "0.39 * (words/sentences) + 11.8 * (syllables/words) - 15.59",
        "lix" => "(words/sentences) + 100 * (longWords/words)",
        "automatedReadabilityIndex" => "4.71 * (characters/words) + 0.5 * (words/sentences) - 21.43",
        "colemanLiauIndex" => "0.0588 * (characters/words * 100) - 0.296 * (sentences/words * 100) - 15.8"
      }.freeze

      module_function

      # Readability scores for +text+ and each paragraph.
      #
      # @param text [String] prose text
      # @param language [String] language code (syllable scores apply to
      #   English only)
      # @return [Hash] scores with string keys (JSON-ready)
      def scores(text, language: "en")
        text = text.to_s
        lang = language.to_s
        syllable_applicable = lang.downcase.split("-").first == "en"
        counts = measure(text, syllable_applicable)
        result = build_scores(counts, lang, syllable_applicable)
        result["paragraphs"] = TextSegments.paragraphs(text).each_with_index.map do |para, index|
          para_counts = measure(para.text, syllable_applicable)
          para_scores = build_scores(para_counts, lang, syllable_applicable,
                                     include_meta: false)
          {
            "index" => index,
            "startOffset" => para.start_offset,
            "endOffset" => para.end_offset
          }.merge(para_scores)
        end
        result
      end

      # Count the surface features of +text+.
      #
      # @param text [String]
      # @param syllable_applicable [Boolean]
      # @return [Hash] words, sentences, syllables, characters, longWords
      def measure(text, syllable_applicable)
        words = text.scan(/[[:alpha:]]+(?:['’\-][[:alpha:]]+)*/)
        sentences = TextSegments.paragraphs(text).sum { |para| para.sentences.length }
        letter_counts = words.map { |word| word.scan(/[[:alpha:]]/).length }
        long_words = letter_counts.count { |count| count > 6 }
        characters = letter_counts.sum
        {
          words: words.length,
          sentences: sentences,
          syllables: syllable_applicable ? words.sum { |word| syllables(word) } : nil,
          characters: characters,
          long_words: long_words
        }
      end

      # Estimate the syllables in an English word: count vowel groups,
      # subtract a silent final -e (except -le after a consonant), at
      # least one.
      #
      # @param word [String]
      # @return [Integer]
      def syllables(word)
        lower = word.downcase
        return 0 if lower.empty?

        groups = lower.scan(/[aeiouy]+/).length
        if silent_final_e?(lower) && groups > 1
          groups -= 1
        end
        groups.positive? ? groups : 1
      end

      # A final -e is silent when it follows a consonant and is not part
      # of a consonant + -le ending ("make", "define" silent; "table",
      # "committee", "see" not).
      def silent_final_e?(word)
        return false unless word.end_with?("e")
        return false if word.length < 3
        return false if word.end_with?("le")

        !word[-2].match?(/[aeiouy]/)
      end

      # Build the score hash from counts.
      def build_scores(counts, language, syllable_applicable, include_meta: true)
        words = counts[:words]
        sentences = counts[:sentences]
        scores = {
          "words" => words,
          "sentences" => sentences,
          "syllables" => counts[:syllables],
          "characters" => counts[:characters],
          "longWords" => counts[:long_words],
          "fleschReadingEase" => syllable_applicable ? flesch(counts) : nil,
          "fleschKincaidGrade" => syllable_applicable ? fk_grade(counts) : nil,
          "lix" => lix(counts),
          "automatedReadabilityIndex" => ari(counts),
          "colemanLiauIndex" => coleman_liau(counts)
        }
        return scores unless include_meta

        scores["language"] = language
        scores["applicability"] = {
          "fleschReadingEase" => syllable_applicable,
          "fleschKincaidGrade" => syllable_applicable,
          "lix" => true,
          "automatedReadabilityIndex" => true,
          "colemanLiauIndex" => true
        }
        scores["formulas"] = FORMULAS
        scores["advisory"] = ADVISORY
        scores
      end

      def flesch(counts)
        return nil if counts[:words].zero? || counts[:sentences].zero?

        wps = counts[:words].to_f / counts[:sentences]
        spw = counts[:syllables].to_f / counts[:words]
        (206.835 - (1.015 * wps) - (84.6 * spw)).round(2)
      end

      def fk_grade(counts)
        return nil if counts[:words].zero? || counts[:sentences].zero?

        wps = counts[:words].to_f / counts[:sentences]
        spw = counts[:syllables].to_f / counts[:words]
        ((0.39 * wps) + (11.8 * spw) - 15.59).round(2)
      end

      def lix(counts)
        return nil if counts[:words].zero? || counts[:sentences].zero?

        ((counts[:words].to_f / counts[:sentences]) +
          (100.0 * counts[:long_words] / counts[:words])).round(2)
      end

      def ari(counts)
        return nil if counts[:words].zero? || counts[:sentences].zero?

        ((4.71 * counts[:characters] / counts[:words]) +
          (0.5 * counts[:words] / counts[:sentences]) - 21.43).round(2)
      end

      def coleman_liau(counts)
        return nil if counts[:words].zero? || counts[:sentences].zero?

        letters_per_100 = counts[:characters].to_f / counts[:words] * 100
        sentences_per_100 = counts[:sentences].to_f / counts[:words] * 100
        ((0.0588 * letters_per_100) - (0.296 * sentences_per_100) - 15.8).round(2)
      end
    end
  end
end
