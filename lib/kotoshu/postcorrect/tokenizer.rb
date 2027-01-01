# frozen_string_literal: true

module Kotoshu
  module Postcorrect
    # Script-aware tokeniser for ASR transcripts and OCR text.
    #
    # Both sources are split into word, number, punctuation and space
    # runs with character and byte offsets into the original text, so
    # every edit can be reported as an exact span. The difference is
    # in the unit of correction:
    #
    # - ASR text is whitespace-delimited. A word token is a run of
    #   letters (with combining marks), digits and in-word apostrophes;
    #   punctuation is a separate one-character token.
    # - OCR text is line/region-delimited: newlines and other
    #   whitespace break tokens, and a later cross-token join never
    #   crosses a line break because it requires a single-space gap.
    #
    # Script handling: Han and Kana characters are emitted one per
    # token (word-level corrections are not attempted on them here),
    # Hangul eojeol stay whole, and a token that mixes scripts (for
    # example Latin letters with Cyrillic look-alikes) is tagged
    # +:mixed+ so the corrector can normalise it.
    class Tokenizer
      # One token span. +char_start+..+char_end+ are character offsets
      # into the original text (end exclusive); +byte_start+ and
      # +byte_end+ are UTF-8 byte offsets.
      Token = Struct.new(
        :text, :kind, :script, :char_start, :char_end,
        :byte_start, :byte_end, :line, :column,
        keyword_init: true
      ) do
        def word?
          kind == :word
        end

        def digits?
          text.match?(/\p{Nd}/)
        end

        def letters?
          text.match?(/\p{L}/)
        end
      end

      WHITESPACE = /\s/
      LETTER = /\p{L}/
      MARK = /\p{M}/
      DIGIT = /\p{Nd}/
      APOSTROPHES = ["'", "\u2019"].freeze

      # Classify one character into its script symbol.
      #
      # @param ch [String] single character
      # @return [Symbol, nil] :han, :kana, :hangul, :latin, :cyrillic,
      #   :greek, :arabic, :hebrew, :devanagari, :other, or nil for a
      #   non-letter
      def self.script_of(ch)
        return nil unless ch.match?(LETTER)

        case ch
        when /\p{Han}/ then :han
        when /\p{Hiragana}|\p{Katakana}/ then :kana
        when /\p{Hangul}/ then :hangul
        when /\p{Latin}/ then :latin
        when /\p{Cyrillic}/ then :cyrillic
        when /\p{Greek}/ then :greek
        when /\p{Arabic}/ then :arabic
        when /\p{Hebrew}/ then :hebrew
        when /\p{Devanagari}/ then :devanagari
        else :other
        end
      end

      # The scripts present among the letters in +text+.
      #
      # @param text [String]
      # @return [Array<Symbol>] unique script symbols, in first-seen order
      def self.scripts_in(text)
        text.each_char.filter_map { |ch| script_of(ch) }.uniq
      end

      # The primary script of a token: its only script, or +:mixed+ when
      # its letters span more than one script.
      #
      # @param text [String]
      # @return [Symbol, nil]
      def self.token_script(text)
        scripts = scripts_in(text)
        return nil if scripts.empty?
        return scripts.first if scripts.length == 1
        return :mixed if scripts.length > 1

        nil
      end

      # Tokenise +text+.
      #
      # @param text [String]
      # @param source [Symbol] :asr or :ocr
      # @return [Array<Token>]
      def self.tokenize(text, source:)
        new(source: source).tokenize(text)
      end

      def initialize(source:)
        @source = source.to_sym
      end

      # @param text [String]
      # @return [Array<Token>]
      def tokenize(text)
        text = text.to_s
        chars = text.chars
        n = chars.length
        # Cumulative byte offset before each character index.
        bytes = Array.new(n + 1, 0)
        chars.each_with_index { |ch, i| bytes[i + 1] = bytes[i] + ch.bytesize }

        tokens = []
        i = 0
        line = 1
        column = 1
        while i < n
          ch = chars[i]
          start = i
          start_line = line
          start_column = column
          kind, script = nil

          if ch.match?(WHITESPACE)
            kind = :space
            i += 1 while i < n && chars[i].match?(WHITESPACE)
          elsif ch.match?(LETTER) || ch.match?(MARK)
            script = self.class.script_of(ch)
            if %i[han kana].include?(script)
              # CJK ideographs and kana: one token per character.
              kind = :word
              i += 1
            elsif script == :hangul
              kind = :word
              i += 1
              i += 1 while i < n && hangul_part?(chars[i])
            else
              kind = :word
              i += 1
              while i < n
                c = chars[i]
                if literal_part?(c)
                  i += 1
                elsif APOSTROPHES.include?(c) && i + 1 < n && literal_part?(chars[i + 1])
                  i += 1
                else
                  break
                end
              end
              script = self.class.token_script(chars[start...i].join)
            end
          elsif ch.match?(DIGIT)
            # A run of digits with no letters: a number token, never
            # corrected (OCR digit confusions need a letter context).
            start_digit = i
            i += 1
            i += 1 while i < n && (chars[i].match?(DIGIT) || literal_part?(chars[i]) ||
                                   APOSTROPHES.include?(chars[i]))
            text_run = chars[start_digit...i].join
            if text_run.match?(LETTER)
              kind = :word
              script = self.class.token_script(text_run)
            else
              kind = :number
            end
          else
            kind = :punct
            i += 1
          end

          seg = chars[start...i]
          new_line = start_line
          new_column = start_column
          seg.each do |c|
            if c == "\n"
              new_line += 1
              new_column = 1
            else
              new_column += 1
            end
          end

          tokens << Token.new(
            text: seg.join, kind: kind, script: script,
            char_start: start, char_end: i,
            byte_start: bytes[start], byte_end: bytes[i],
            line: start_line, column: start_column
          )
          line = new_line
          column = new_column
        end
        tokens
      end

      private

      # Characters that continue a letter run (letters, combining marks,
      # digits) inside a word token.
      def literal_part?(ch)
        ch.match?(LETTER) || ch.match?(MARK) || ch.match?(DIGIT)
      end

      def hangul_part?(ch)
        ch.match?(/\p{Hangul}/) || ch.match?(MARK)
      end
    end
  end
end
