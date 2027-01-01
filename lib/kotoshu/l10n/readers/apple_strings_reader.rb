# frozen_string_literal: true

module Kotoshu
  module L10n
    module Readers
      # Apple .strings (old-style property list) reader: "key" = "value";
      # pairs with /* */ and // comments, quoted or bare tokens and
      # plist escapes (\" \\ \n \t \r \Uxxxx). The key is both segment
      # id and source; the value is the target. Locale comes from the
      # <locale>.lproj directory.
      class AppleStringsReader < Base
        def read
          @chars = content.chars
          @len = @chars.length
          @i = 0
          @line = 1
          locale = effective_locale(infer_locale_from_path)
          segments = []
          loop do
            skip_ignorable
            break if @i >= @len

            line = @line
            key = read_value
            break if key.nil?

            skip_ignorable
            expect("=")
            skip_ignorable
            value = read_value
            raise ParseError.new("expected a value", line: @line) if value.nil?

            skip_ignorable
            expect(";") unless @i >= @len
            segments << Segment.new(id: key, source: key, target: value,
                                    locale: locale, line: line, state: nil)
          end
          segments
        end

        private

        def skip_ignorable
          loop do
            while @i < @len && @chars[@i].match?(/\s/)
              @line += 1 if @chars[@i] == "\n"
              @i += 1
            end
            if @chars[@i, 2].join == "/*"
              skip_block_comment
            elsif @chars[@i, 2].join == "//"
              skip_line_comment
            else
              break
            end
          end
        end

        def skip_block_comment
          @i += 2
          while @i < @len && @chars[@i, 2].join != "*/"
            @line += 1 if @chars[@i] == "\n"
            @i += 1
          end
          raise ParseError.new("unterminated comment", line: @line) if @i >= @len

          @i += 2
        end

        def skip_line_comment
          @i += 2
          @i += 1 while @i < @len && @chars[@i] != "\n"
        end

        def expect(char)
          raise ParseError.new("expected '#{char}'", line: @line) unless @chars[@i] == char

          @i += 1
        end

        def read_value
          return nil if @i >= @len

          @chars[@i] == '"' ? read_quoted : read_bare
        end

        def read_bare
          start = @i
          while @i < @len
            ch = @chars[@i]
            break if ch.match?(/\s/) || ch == "=" || ch == ";"
            break if ch == "/" && %w[* /].include?(@chars[@i + 1])

            @i += 1
          end
          @chars[start...@i].join
        end

        def read_quoted
          start_line = @line
          @i += 1
          out = +""
          while @i < @len
            ch = @chars[@i]
            if ch == "\\"
              read_escape(out)
            elsif ch == '"'
              @i += 1
              return out
            else
              @line += 1 if ch == "\n"
              out << ch
              @i += 1
            end
          end
          raise ParseError.new("unterminated string", line: start_line)
        end

        def read_escape(out)
          @i += 1
          esc = @chars[@i]
          raise ParseError.new("unterminated escape", line: @line) if esc.nil?

          case esc
          when "n" then out << "\n"
          when "t" then out << "\t"
          when "r" then out << "\r"
          when '"' then out << '"'
          when "\\" then out << "\\"
          when "U", "u" then return read_unicode_escape(out, esc)
          else out << esc
          end
          @i += 1
        end

        def read_unicode_escape(out, esc)
          hex = @chars[@i + 1, 4].join
          unless hex.match?(/\A[0-9A-Fa-f]{4}\z/)
            out << esc
            @i += 1
            return
          end
          code = hex.to_i(16)
          if code.between?(0xD800, 0xDBFF) && @chars[@i + 5, 2].join.match?(/\A\\[Uu]\z/)
            low_hex = @chars[@i + 7, 4].join
            low = low_hex.to_i(16)
            if low_hex.match?(/\A[0-9A-Fa-f]{4}\z/) && low.between?(0xDC00, 0xDFFF)
              out << (0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)).chr(Encoding::UTF_8)
              @i += 11
              return
            end
          end
          out << code.chr(Encoding::UTF_8)
          @i += 5
        rescue RangeError
          raise ParseError.new("invalid Unicode escape", line: @line)
        end
      end
    end
  end
end
