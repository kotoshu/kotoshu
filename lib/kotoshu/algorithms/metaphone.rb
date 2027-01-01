# frozen_string_literal: true

module Kotoshu
  module Algorithms
    # Metaphone-class phonetic encoder for English and German.
    #
    # Original implementation of Lawrence Philips' Metaphone rules
    # (1990) for English, plus a German adaptation using the same
    # consonant-class output alphabet. It is an alternative to the
    # 4-character {Soundex} key used by the classic phonetic strategy:
    # where Soundex keeps the first letter and three digits, Metaphone
    # keeps the pronounced consonants and maps the orthographic
    # digraphs that matter ("TH" -> "0", "PH" -> "F", "CH"/"SH" -> "X",
    # "GH" silent, initial "KN"/"WR"/"GN"/"PS" silent, ...).
    #
    # English rules (Philips 1990):
    #
    # - Normalize to A-Z; drop adjacent duplicate letters (except C).
    # - Initial AE/GN/KN/PN/WR: the first letter is dropped (silent).
    # - Vowels A E I O U are emitted only as the first letter.
    # - B -> B unless final after M ("dumb" -> TM).
    # - C -> X before H or in CIA; S before I/E/Y; K otherwise.
    # - D -> J before GE/GI/GY (the G is consumed); T otherwise.
    # - G -> silent before H (K at word start, "ghost" -> KST; F in the
    #   published GH-as-F words "laugh"/"cough"/"rough"/"tough" and
    #   word-final "enough") and before N; J before E/I/Y; K otherwise.
    # - H -> H before a vowel and not after a vowel; silent otherwise.
    # - K -> silent after C ("lock" -> LK); K otherwise.
    # - P -> F before H; P otherwise.
    # - Q -> K.
    # - S -> X before H or in SIO/SIA; S otherwise.
    # - T -> 0 before H; X in TIA/TIO or TCH; T otherwise.
    # - V -> F; W -> W before a vowel, else silent; Y -> Y before a
    #   vowel, else silent; X -> S at word start, else KS; Z -> S.
    #
    # German rules (this gem's documented adaptation, same output
    # alphabet):
    #
    # - Normalize umlauts and sharp S: A/O/U for umlauts, SS for
    #   sharp S, so "Müller"/"Mueller" and "Straße"/"Strasse" agree.
    # - Drop adjacent duplicate letters (except C).
    # - Vowels A E I O U Y are emitted only as the first letter.
    # - SCH -> X ("Schmidt" -> XMT); CH -> X; C before A/O/U/K/L/R/H
    #   -> K, before E/I/Y -> S.
    # - B -> P, D -> T, G -> K (final devoicing classes collapse
    #   "Rat"/"Rad" and "Bund"/"Bunt").
    # - PH -> F; TH -> T; TZ -> S; Z -> S; V -> F; W -> F ("Wein" ->
    #   FN); X -> KS; Q -> K.
    # - H -> H before a vowel and not after a vowel; silent otherwise.
    #
    # The codes are unbounded strings (Soundex's 4-character key is not
    # a Metaphone convention). A word with no A-Z letters codes to "".
    #
    # @example English
    #   Metaphone.code("Smith")   # => "SM0"
    #   Metaphone.code("knight")  # => "NT"
    #   Metaphone.code("phone")   # => "FN"
    #
    # @example German
    #   Metaphone.code("Müller", language: :de)   # => "MLR"
    #   Metaphone.code("Schmidt", language: :de)  # => "XMT"
    module Metaphone
      VOWELS = %w[A E I O U].freeze

      # Published GH -> F exceptions ("laugh", "cough", "rough", "tough",
      # and word-final "enough"); other GH is silent unless word-initial.
      GH_AS_F_HEADS = %w[LAUGH COUGH ROUGH TOUGH].freeze

      module_function

      # Calculate the Metaphone code for a word.
      #
      # @param word [String, nil] The word
      # @param language [String, Symbol] Language code; "de"/"de-*"
      #   selects the German rules, everything else the English rules
      # @return [String] The Metaphone code, or "" when the word has no
      #   A-Z letters
      def code(word, language: :en)
        return "" if word.nil? || word.empty?

        german_language?(language) ? german(word) : english(word)
      end

      # Alias for {.code}.
      #
      # @param word [String, nil] The word
      # @param language [String, Symbol] Language code
      # @return [String]
      def encode(word, language: :en)
        code(word, language: language)
      end

      # Calculate the English Metaphone code.
      #
      # @param word [String, nil] The word
      # @return [String]
      def english(word)
        letters = normalize_ascii(word)
        return "" if letters.empty?

        letters = letters[1..] if letters.start_with?("AE", "GN", "KN", "PN", "WR")
        return "" if letters.nil? || letters.empty?

        chars = collapse_duplicates(letters)
        n = chars.length
        result = +""
        i = 0
        prev = nil

        while i < n
          ch = chars[i]
          nxt = chars[i + 1]
          nxt2 = chars[i + 2]

          case ch
          when "A", "E", "I", "O", "U"
            emit(result, ch) if i.zero?
          when "B"
            # B is silent in a final -MB ("dumb", "thumb").
            emit(result, "B") unless prev == "M" && i == n - 1
          when "C"
            if nxt == "H"
              emit(result, "X")
              i += 1
            elsif nxt == "I" && nxt2 == "A"
              emit(result, "X")
            elsif %w[I E Y].include?(nxt)
              emit(result, "S")
            else
              emit(result, "K")
            end
          when "D"
            if nxt == "G" && %w[E I Y].include?(nxt2)
              emit(result, "J")
              i += 1 # the G of DGE/DGI/DGY is part of the J sound
            else
              emit(result, "T")
            end
          when "F"
            emit(result, "F")
          when "G"
            if nxt == "H"
              if i.zero?
                # Word-initial GH sounds /g/ ("ghost" -> KST).
                emit(result, "K")
              elsif gh_as_f?(chars, i)
                # "laugh", "cough", "rough", "tough", "enough".
                emit(result, "F")
              end
              i += 1
            elsif nxt == "N"
              # GN: silent G ("sign" -> SN); N is coded next step.
              nil
            elsif %w[E I Y].include?(nxt)
              emit(result, "J")
            else
              emit(result, "K")
            end
          when "H"
            # H sounds before a vowel unless it follows a vowel.
            emit(result, "H") if VOWELS.include?(nxt) && !VOWELS.include?(prev)
          when "J"
            emit(result, "J")
          when "K"
            # K is silent after C ("lock" -> LK).
            emit(result, "K") unless prev == "C"
          when "L"
            emit(result, "L")
          when "M"
            emit(result, "M")
          when "N"
            emit(result, "N")
          when "P"
            if nxt == "H"
              emit(result, "F")
              i += 1
            else
              emit(result, "P")
            end
          when "Q"
            emit(result, "K")
          when "R"
            emit(result, "R")
          when "S"
            if nxt == "H"
              emit(result, "X")
              i += 1
            elsif nxt == "I" && %w[O A].include?(nxt2)
              emit(result, "X")
            else
              emit(result, "S")
            end
          when "T"
            if nxt == "H"
              emit(result, "0")
              i += 1
            elsif nxt == "I" && %w[A O].include?(nxt2)
              emit(result, "X")
            elsif nxt == "C" && nxt2 == "H"
              emit(result, "X")
              i += 2
            else
              emit(result, "T")
            end
          when "V"
            emit(result, "F")
          when "W"
            emit(result, "W") if VOWELS.include?(nxt)
          when "X"
            emit(result, i.zero? ? "S" : "KS")
          when "Y"
            emit(result, "Y") if VOWELS.include?(nxt)
          when "Z"
            emit(result, "S")
          end

          prev = ch
          i += 1
        end

        result
      end

      # Calculate the German Metaphone-class code.
      #
      # @param word [String, nil] The word
      # @return [String]
      def german(word)
        return "" if word.nil? || word.empty?

        normalized = word.to_s.upcase
          .gsub("Ä", "A").gsub("Ö", "O").gsub("Ü", "U")
          .gsub("ẞ", "SS").gsub("ß", "SS")
          .gsub(/[^A-Z]/, "")
        return "" if normalized.empty?

        chars = collapse_duplicates(normalized)
        n = chars.length
        vowels = %w[A E I O U Y]
        result = +""
        i = 0
        prev = nil

        while i < n
          ch = chars[i]
          nxt = chars[i + 1]
          nxt2 = chars[i + 2]

          case ch
          when "A", "E", "I", "O", "U", "Y"
            emit(result, ch) if i.zero?
          when "B"
            emit(result, "P")
          when "C"
            if nxt == "H"
              emit(result, "X")
              i += 1
            elsif %w[A O U K L R H].include?(nxt)
              emit(result, "K")
            elsif %w[E I Y].include?(nxt)
              emit(result, "S")
            else
              emit(result, "K")
            end
          when "D"
            emit(result, "T")
          when "F"
            emit(result, "F")
          when "G"
            emit(result, "K")
          when "H"
            emit(result, "H") if vowels.include?(nxt) && !vowels.include?(prev)
          when "J"
            emit(result, "J")
          when "K"
            emit(result, "K")
          when "L"
            emit(result, "L")
          when "M"
            emit(result, "M")
          when "N"
            emit(result, "N")
          when "P"
            if nxt == "H"
              emit(result, "F")
              i += 1
            else
              emit(result, "P")
            end
          when "Q"
            emit(result, "K")
          when "R"
            emit(result, "R")
          when "S"
            if nxt == "C" && nxt2 == "H"
              # SCH is one /ʃ/ sound.
              emit(result, "X")
              i += 2
            else
              emit(result, "S")
            end
          when "T"
            if nxt == "Z"
              emit(result, "S")
              i += 1
            elsif nxt == "H"
              emit(result, "T")
              i += 1
            else
              emit(result, "T")
            end
          when "V"
            emit(result, "F")
          when "W"
            emit(result, "F")
          when "X"
            emit(result, "KS")
          when "Z"
            emit(result, "S")
          end

          prev = ch
          i += 1
        end

        result
      end

      # True when a language code selects the German rules.
      #
      # @param language [String, Symbol, nil]
      # @return [Boolean]
      def german_language?(language)
        lang = language.to_s.downcase
        lang == "de" || lang.start_with?("de-", "de_")
      end

      # Uppercase and keep A-Z only.
      def normalize_ascii(word)
        word.to_s.upcase.gsub(/[^A-Z]/, "")
      end

      # Collapse adjacent duplicate letters, except C (the pair carries
      # gemination information the rules use).
      def collapse_duplicates(letters)
        chars = []
        letters.each_char do |ch|
          chars << ch unless chars.last == ch && ch != "C"
        end
        chars
      end

      # True when the GH at +i+ is one of the published GH -> F words.
      def gh_as_f?(chars, i)
        head = chars[0..(i + 1)].join
        return true if GH_AS_F_HEADS.include?(head)

        head == "ENOUGH" && i == chars.length - 2
      end

      # Append a code fragment, collapsing adjacent identical output
      # letters ("two adjacent letters with the same code are encoded
      # once"): "Schmidt" D+T -> one T, "judge" -> one J.
      def emit(result, fragment)
        fragment.each_char do |c|
          result << c unless result[-1] == c
        end
      end

      private_class_method :normalize_ascii, :collapse_duplicates,
                           :gh_as_f?, :emit
    end
  end
end
