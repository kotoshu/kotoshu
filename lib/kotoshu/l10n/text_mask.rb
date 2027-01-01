# frozen_string_literal: true

module Kotoshu
  module L10n
    # Replaces markup, placeholders and URLs with spaces while preserving
    # string length and newlines, so spelling, glossary and language
    # detection see only translatable prose.
    module TextMask
      HTML_TAG = /<\/?[A-Za-z][\w:-]*(?:[^>"']|"[^"]*"|'[^']*')*\/?>/m
      PRINTF_TOKEN = /%\{[\p{L}\p{N}_.-]+\}|%(?:\d+\$)?[-+ 0#']*\d*(?:\.\d+)?(?:hh|h|ll|l|j|z|t|q|L)?[diouxXeEfFgGaAcspn@]/
      URL = %r{\b(?:https?|ftp)://[^\s<>"']+}i
      EMAIL = /\b[\w.+-]+@[\w-]+(?:\.[\w-]+)+\b/
      STRAY_BRACE_TOKEN = /\{[^{}]*\}/

      class << self
        # @param text [String, nil]
        # @return [String] same length, syntax replaced by spaces
        def mask(text)
          source = text.to_s
          chars = source.chars
          masked = Array.new(chars.length, false)

          icu = Icu.parse(source)
          icu.masked.chars.each_with_index do |ch, i|
            masked[i] = true if ch != chars[i]
          end

          apply_regex(masked, source, HTML_TAG)
          apply_regex(masked, source, URL)
          apply_regex(masked, source, EMAIL)
          apply_regex(masked, source, PRINTF_TOKEN)
          if icu.errors.any?
            apply_regex(masked, source, STRAY_BRACE_TOKEN)
            chars.each_with_index { |ch, i| masked[i] = true if ["{", "}"].include?(ch) }
          end

          chars.each_with_index.map do |ch, i|
            if masked[i] && ch != "\n" && ch != "\r"
              " "
            else
              ch
            end
          end.join
        end

        # @param text [String]
        # @return [Integer] count of Unicode letters
        def letter_count(text)
          text.to_s.scan(/\p{L}/).length
        end

        # @param text [String]
        # @return [Array<String>] word-like runs of letters and digits
        def words(text)
          text.to_s.scan(/[\p{L}\p{N}]+/)
        end

        private

        def apply_regex(masked, source, regex)
          source.scan(regex) do
            match = Regexp.last_match
            (match.begin(0)...match.end(0)).each do |i|
              masked[i] = true if i < masked.length
            end
          end
        end
      end
    end
  end
end
