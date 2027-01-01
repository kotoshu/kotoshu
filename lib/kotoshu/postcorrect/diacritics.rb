# frozen_string_literal: true

module Kotoshu
  module Postcorrect
    # Diacritic restoration helpers.
    #
    # Languages whose orthography marks vowels and consonants with
    # diacritics are listed in {LANGUAGES}. Folding strips combining
    # marks after NFD decomposition, plus the language-specific letters
    # that do not decompose (de ß, pl ł, vi đ, tr ı/İ and the Turkish
    # cedilla/breve letters).
    #
    # Restoration is dictionary-gated: a token is only proposed a
    # diacritic-bearing spelling when the token itself is not a
    # dictionary word and a dictionary word folds to the same key. A
    # token that is already a valid word (for example Spanish "el" when
    # "él" exists) is left alone: that is a real-word decision, which
    # this module does not make without a calibrated contextual layer.
    module Diacritics
      # Languages with a shipped diacritic-restoration fold.
      LANGUAGES = %w[fr de es vi tr pl].freeze

      # Language-specific folds for letters NFD does not decompose into
      # an ASCII base plus combining mark.
      FOLD_MAPS = {
        "de" => { "ß" => "ss" },
        "tr" => {
          "ı" => "i", "İ" => "i", "i̇" => "i",
          "ğ" => "g", "Ğ" => "g",
          "ş" => "s", "Ş" => "s",
          "ç" => "c", "Ç" => "c",
          "ö" => "o", "Ö" => "o",
          "ü" => "u", "Ü" => "u"
        },
        "pl" => { "ł" => "l", "Ł" => "l" },
        "vi" => { "đ" => "d", "Đ" => "d" }
      }.freeze

      # Split into single-character and multi-character fold keys so the
      # common path is one hash lookup per character.
      FOLD_SINGLE = FOLD_MAPS.transform_values { |map| map.reject { |k, _v| k.length > 1 } }.freeze
      FOLD_MULTI = FOLD_MAPS.transform_values do |map|
        map.select { |k, _v| k.length > 1 }.sort_by { |k, _v| -k.length }.freeze
      end.freeze

      module_function

      # Base language code ("fr-CA" -> "fr").
      def base(language)
        language.to_s.split("-").first.to_s.downcase
      end

      # Whether +language+ has a diacritic-restoration fold.
      def language?(language)
        LANGUAGES.include?(base(language))
      end

      # Fold +text+ for +language+: downcase, map language-specific
      # letters, decompose remaining characters and drop combining marks.
      #
      # @param text [String]
      # @param language [String]
      # @return [String]
      def fold(text, language)
        lang = base(language)
        lowered = text.to_s.downcase
        single = FOLD_SINGLE[lang]
        multi = FOLD_MULTI[lang]
        if single || multi
          mapped = +""
          i = 0
          while i < lowered.length
            matched = false
            if multi
              multi.each do |key, value|
                next unless lowered[i, key.length] == key

                mapped << value
                i += key.length
                matched = true
                break
              end
            end
            next if matched

            ch = lowered[i]
            mapped << (single && single[ch] ? single[ch] : ch)
            i += 1
          end
          lowered = mapped
        end
        return lowered if lowered.ascii_only?

        Kotoshu::UnicodeNormalization.nfd(lowered).gsub(/\p{Mn}/, "")
      end

      # Number of characters that differ between two strings, used as a
      # lightweight distance for ranking diacritic restorations.
      def char_difference(a, b)
        ca = a.to_s.chars
        cb = b.to_s.chars
        return (ca.length - cb.length).abs if ca.length != cb.length

        ca.zip(cb).count { |x, y| x != y }
      end
    end
  end
end
