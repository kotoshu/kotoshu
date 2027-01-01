# frozen_string_literal: true

module Kotoshu
  module L10n
    # Extracts translatable placeholder tokens from text: printf-style
    # format specifiers (%s, %d, %1$s, %@, %{name}), ICU MessageFormat
    # argument names ({name} and nested arguments) and HTML tag structure.
    module Placeholders
      PRINTF_TOKEN = /%\{[\p{L}\p{N}_.-]+\}|%(?:\d+\$)?[-+ 0#']*\d*(?:\.\d+)?(?:hh|h|ll|l|j|z|t|q|L)?[diouxXeEfFgGaAcspn@]/
      HTML_TAG = /<(\/?)([A-Za-z][\w:-]*)((?:[^>"']|"[^"]*"|'[^']*')*?)(\/?)>/m

      class << self
        # @param text [String, nil]
        # @return [Hash] { printf: [String], icu: [String], html: [String] }
        def extract(text)
          source = text.to_s
          {
            printf: printf_tokens(source),
            icu: Icu.parse(source).arguments.map { |name| "{#{name}}" },
            html: html_tokens(source)
          }
        end

        # @param text [String]
        # @return [Array<String>] printf specifiers in order of appearance
        def printf_tokens(text)
          text.to_s.scan(PRINTF_TOKEN)
        end

        # @param text [String]
        # @return [Array<String>] normalised HTML tags in order ("<b>",
        #   "</b>", "<br/>")
        def html_tokens(text)
          tokens = []
          text.to_s.scan(HTML_TAG) do
            closing = Regexp.last_match(1)
            name = Regexp.last_match(2)
            self_closing = Regexp.last_match(4)
            tokens << if closing == "/"
                        "</#{name}>"
                      elsif self_closing != ""
                        "<#{name}/>"
                      else
                        "<#{name}>"
                      end
          end
          tokens
        end

        # Elements of +left+ not matched by elements of +right+ (multiset
        # difference; +left+ order preserved).
        #
        # @param left [Array<String>]
        # @param right [Array<String>]
        # @return [Array<String>]
        def multiset_diff(left, right)
          counts = Hash.new(0)
          right.each { |token| counts[token] += 1 }
          left.each_with_object([]) do |token, out|
            if counts[token].positive?
              counts[token] -= 1
            else
              out << token
            end
          end
        end
      end
    end
  end
end
