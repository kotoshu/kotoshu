# frozen_string_literal: true

require "set"

module Kotoshu
  module Explain
    # Vocabulary band analysis over the embedded Kelly frequency tiers
    # (English only: top_50, top_200, top_1000).
    #
    # Every alphabetic token is placed in the first tier that contains
    # it, or in the "rare" band when it is outside all tiers. The
    # document band is the median band of the tokens outside top_50
    # (function words would otherwise hide every content word), falling
    # back to the median of all tokens when every token is top_50.
    # Words in a band rarer than the document band are reported as
    # +rarer_words+. When no frozen tier table exists for the language
    # the summary reports +available: false+ and nothing is flagged.
    module Rarity
      # Embedded tier names, most frequent first.
      TIERS = %i[top_50 top_200 top_1000].freeze
      BANDS = (%w[top_50 top_200 top_1000] + ["rare"]).freeze

      # Function words are skipped: the Kelly tiers are content-word
      # lists (inflected forms such as "was" or "went" are absent), so
      # counting them would flag ordinary grammar words as rare.
      FUNCTION_WORDS = (
        Taxonomy::ARTICLES + Taxonomy::DETERMINERS + Taxonomy::PREPOSITIONS +
        %w[
          i me my mine myself you your yours yourself he him his himself
          she her hers herself it its itself we us our ours ourselves they
          them their theirs themselves who whom whose which what when where
          why how and or but nor so yet for because although though while if
          unless until since as than then there here not no yes very too
          also just only even still already always never often sometimes
          am is are was were be been being have has had having do does did
          done doing will would shall should can could may might must
          this that these those all any both each every few more most much
          many some such other another own same
        ] + Taxonomy::BE_FORMS + Taxonomy::HAVE_FORMS + Taxonomy::DO_FORMS +
        Taxonomy::MODALS
      ).to_set.freeze

      module_function

      # Analyse vocabulary bands for +text+.
      #
      # @param text [String]
      # @param language [String] language code (only "en" has tiers)
      # @return [FrequencyReport]
      def analyze(text, language: "en")
        tiers = Kotoshu::Suggestions::FrozenTiers.tiers_for(language)
        return unavailable unless tiers

        words = content_words(text)
        return empty_available if words.empty?

        bands = words.map { |word| band_for(word, tiers) }
        counts = BANDS.to_h { |band| [band, 0] }
        bands.each { |band| counts[band] += 1 }

        doc_index = document_band_index(bands)
        doc_band = BANDS[doc_index]
        rarer = rarer_words(words, bands, doc_index)

        FrequencyReport.new(
          available: true,
          tiers: TIERS.map(&:to_s),
          counts: counts,
          document_band: doc_band,
          rarer_words: rarer
        )
      end

      # The band for one lower-case word.
      #
      # @param word [String]
      # @param tiers [Hash{Symbol=>Set}]
      # @return [String]
      def band_for(word, tiers)
        TIERS.each do |tier|
          return tier.to_s if tiers[tier]&.include?(word)
        end
        "rare"
      end

      # Extract lower-cased alphabetic content words (length >= 2,
      # function words excluded).
      #
      # @param text [String]
      # @return [Array<String>]
      def content_words(text)
        text.to_s.scan(/[[:alpha:]][[:alpha:]'-]*/).filter_map do |raw|
          word = raw.downcase.gsub(/\A['-]+|['-]+\z/, "")
          next unless word.length >= 2 && word.match?(/[[:alpha:]]/)
          next if FUNCTION_WORDS.include?(word)

          word
        end
      end

      # Median band index: 0..3 (top_50..rare). Excludes top_50 tokens
      # when there are other tokens, because function words dominate
      # the raw counts.
      #
      # @param bands [Array<String>]
      # @return [Integer]
      def document_band_index(bands)
        indexes = bands.map { |band| BANDS.index(band) }
        beyond_top50 = indexes.reject(&:zero?)
        pool = beyond_top50.empty? ? indexes : beyond_top50
        pool.sort[(pool.length - 1) / 2]
      end

      def rarer_words(words, bands, doc_index)
        paired = words.zip(bands)
        rarer = paired.select { |_word, band| BANDS.index(band) > doc_index }
        counts = rarer.tally
        counts.map do |(word, band), count|
          FrequencyWord.new(word: word, band: band, count: count)
        end.sort_by { |entry| [-entry.count, BANDS.index(entry.band), entry.word] }
      end

      def unavailable
        FrequencyReport.new(available: false)
      end

      def empty_available
        FrequencyReport.new(
          available: true,
          tiers: TIERS.map(&:to_s),
          counts: BANDS.to_h { |band| [band, 0] },
          document_band: nil,
          rarer_words: []
        )
      end
    end
  end
end
