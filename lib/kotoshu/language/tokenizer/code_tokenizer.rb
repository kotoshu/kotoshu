# frozen_string_literal: true

module Kotoshu
  module Language
    module Tokenizer
      # Code-aware tokenizer: splits source-code identifiers into their
      # word parts before spelling (the +code:+ mode of Kotoshu.check
      # and +kotoshu check --code+).
      #
      # A misspelling inside +fetchWroldData+ or +wrold_counter+ is not
      # a whitespace-delimited word, so prose tokenization never sees
      # it. This tokenizer walks every run of letters, digits and
      # underscores and splits it at:
      #
      # - camelCase / PascalCase boundaries (+fetchWroldData+ -> fetch,
      #   Wrold, Data);
      # - acronym boundaries (+HTMLInput+ -> HTML, Input);
      # - underscores in every case style (+wrold_counter+);
      # - letter/digit boundaries (+camel2snake+ -> camel, snake).
      #
      # Each part carries its character offset in the source, so an
      # error points at the exact span of the misspelled part. Prose in
      # comments and string literals is covered by the same walk.
      #
      # Parts that are not words are skipped: digits, single letters,
      # letter runs glued to a digit run (+utf8+, +sha256+), short
      # all-caps acronyms (+HTML+, +JSON+, +UUID+), hex literals
      # (+0xDEADBEEF+), hash-like runs, programming-language keywords
      # (+def+, +end+, +fn+, +elif+), and anything inside a URL or an
      # email address.
      class CodeTokenizer < Base
        IDENTIFIER = /[\p{L}\p{N}_]+/
        URL_OR_EMAIL = /[a-z][a-z0-9+.-]*:\/\/\S+|\S+@\S+\.\S+/i
        HEX_LITERAL = /\A0[xX][0-9a-fA-F]+\z/
        HASH_LIKE = /\A[0-9a-f]+\z/i

        # Keywords of the mainstream languages a code checker meets.
        # Only the ones a dictionary does not carry matter; keeping the
        # whole set costs nothing and makes the list readable.
        KEYWORDS = %w[
          abstract and as assert async auto await begin bool boolean break byte
          case catch chan char class const continue crate debugger declare
          def default defer defined del delete do double dyn echo elif else elsif
          end endif ensure enum esac except export extends extern fallthrough
          false fi final finally float fn for foreach friend from func function
          global go goto if impl implements import in inline instanceof int
          interface is isset lambda let long loop map match mod module move mut
          namespace native new nil nonlocal not null nullptr operator or package
          pass private protected pub public raise readonly redo ref register
          rescue retry return select self short signed sizeof static strictfp
          struct super switch synchronized template then this throw throws
          transient true try type typedef typename typeof undef union unless
          unsafe unsigned unset until use using var virtual void volatile
          when where while with yield endwhile
        ].to_h { |word| [word, true] }.freeze

        # All-caps parts up to this length are acronyms, never words.
        ACRONYM_MAX_LENGTH = 5

        # Hex-only runs from this length are digests, not words.
        HASH_MIN_LENGTH = 16

        private_constant :IDENTIFIER, :URL_OR_EMAIL, :HEX_LITERAL, :HASH_LIKE,
                         :KEYWORDS, :ACRONYM_MAX_LENGTH, :HASH_MIN_LENGTH

        # Tokenize source code into the word parts of its identifiers.
        #
        # @param text [String] Source code
        # @return [Array<String>] Checkable words, in source order
        def tokenize(text)
          tokenize_with_positions(text).map { |token| token[:token] }
        end

        # Tokenize source code into word parts with their positions.
        #
        # @param text [String] Source code
        # @return [Array<Hash>] {token:, start:, end:, line:, column:}
        #   per checkable word, in source order
        def tokenize_with_positions(text)
          return [] if text.nil? || text.empty?

          ignored = ignored_ranges(text)
          tokens = []
          text.to_enum(:scan, IDENTIFIER).each do
            match = Regexp.last_match
            next if ignored.any? { |range| range.cover?(match.begin(0)) }
            next if match[0].match?(HEX_LITERAL)

            self.class.split_identifier(match[0]).each do |word, offset, digit_adjacent|
              next unless checkable?(word, digit_adjacent: digit_adjacent)

              start = match.begin(0) + offset
              line, column = line_column(text, start)
              tokens << { token: word, start: start, end: start + word.length,
                          line: line, column: column }
            end
          end
          tokens
        end

        # @return [Regexp] the characters an identifier is made of
        def word_boundary_regex
          /[\p{L}\p{N}_]/
        end

        # @return [Regexp] the letters a checkable word is made of
        def spellcheck_word_regex
          /[\p{L}]/
        end

        class << self
          # Split an identifier into its word parts.
          #
          # @param identifier [String]
          # @return [Array(Array(String, Integer, Boolean))] word, its
          #   offset inside the identifier, and whether a digit run
          #   follows it directly
          def split_identifier(identifier)
            words = []
            current = +""
            start = 0

            identifier.each_char.with_index do |char, index|
              if char == "_" || char.match?(/\p{N}/)
                words << [current.dup, start, char.match?(/\p{N}/)] unless current.empty?
                current = +""
                next
              end

              if !current.empty? && boundary?(identifier, index)
                words << [current.dup, start, false]
                current = +""
              end
              start = index if current.empty?
              current << char
            end
            words << [current.dup, start, false] unless current.empty?

            words.select { |word, _, _| word.match?(/\p{L}/) }
          end

          private

          # True when a new word starts at +index+: lower -> upper, or
          # the last capital of an acronym run followed by a lowercase
          # letter (HTML|Input).
          def boundary?(identifier, index)
            prev = identifier[index - 1]
            cur = identifier[index]
            return false unless upper?(cur)
            return true unless upper?(prev)

            nxt = identifier[index + 1]
            !nxt.nil? && cased?(nxt) && !upper?(nxt)
          end

          def cased?(char)
            char.upcase != char.downcase
          end

          def upper?(char)
            char == char.upcase && cased?(char)
          end
        end

        private

        # Whether a word part is worth spell-checking.
        def checkable?(word, digit_adjacent:)
          return false if word.length < 2
          return false if digit_adjacent
          return false if KEYWORDS.key?(word)
          return false if word == word.upcase && word.length <= ACRONYM_MAX_LENGTH
          return false if word.length >= HASH_MIN_LENGTH && word.match?(HASH_LIKE)

          true
        end

        # Character ranges of URLs and email addresses — their words
        # are names, not prose.
        def ignored_ranges(text)
          text.to_enum(:scan, URL_OR_EMAIL).map do
            match = Regexp.last_match
            match.begin(0)...match.end(0)
          end
        end

        def line_column(text, offset)
          line = 1
          column = 1
          text[0, offset].each_char do |char|
            if char == "\n"
              line += 1
              column = 1
            else
              column += 1
            end
          end
          [line, column]
        end
      end
    end
  end
end
