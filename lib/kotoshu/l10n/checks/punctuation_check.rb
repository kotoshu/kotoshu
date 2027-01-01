# frozen_string_literal: true

module Kotoshu
  module L10n
    module Checks
      # Language-specific punctuation and spacing:
      # - zh / ja: full-width punctuation adjacent to CJK text
      # - fr: no-break space before : ; ! ? and inside guillemets
      # - de: German quotation marks („…“) instead of straight quotes
      class PunctuationCheck < Base
        CJK_CHAR = /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]/
        CJK_PUNCTUATION = {
          "zh" => { "," => "，", "." => "。", ";" => "；", ":" => "：", "!" => "！", "?" => "？" },
          "ja" => { "," => "、", "." => "。", ";" => "；", ":" => "：", "!" => "！", "?" => "？" }
        }.freeze
        NBSP = ["\u00A0", "\u202F"].freeze
        FRENCH_MARKS = [":", ";", "!", "?"].freeze

        def self.check_name
          :punctuation
        end

        def check(segment, file: nil)
          target = segment.target.to_s
          return [] if target.empty?

          locale = segment.locale || context[:locale]
          base = L10n.base_locale(locale)
          case base
          when "zh", "ja" then check_cjk(segment, file, base, target)
          when "fr" then check_french(segment, file, target)
          when "de" then check_german(segment, file, target)
          else []
          end
        end

        private

        def check_cjk(segment, file, base, target)
          expected_map = CJK_PUNCTUATION.fetch(base)
          chars = target.chars
          chars.each_with_index.each_with_object([]) do |(char, index), out|
            expected = expected_map[char]
            next unless expected

            prev = index.positive? ? chars[index - 1] : nil
            next unless prev && prev.match?(CJK_CHAR)

            out << finding(segment, file: file, rule_key: :punctuation,
                                    severity: Finding::SEVERITY_WARNING,
                                    message: "Use full-width '#{expected}' instead of '#{char}' " \
                                             "in #{base} text.",
                                    details: { "kind" => "cjk-fullwidth", "character" => char,
                                               "expected" => expected, "offset" => index })
          end
        end

        def check_french(segment, file, target)
          chars = target.chars
          findings = []
          chars.each_with_index do |char, index|
            if FRENCH_MARKS.include?(char)
              item = french_mark_finding(segment, file, chars, index, char)
              findings << item if item
            elsif ["«", "»"].include?(char)
              item = guillemet_finding(segment, file, chars, index, char)
              findings << item if item
            end
          end
          findings
        end

        def french_mark_finding(segment, file, chars, index, char)
          return nil if index.zero?

          prev = chars[index - 1]
          nxt = chars[index + 1]
          return nil if char == ":" && nxt == "/"
          return nil if char == ":" && prev.match?(/\d/) && nxt&.match?(/\d/)
          return nil if NBSP.include?(prev)
          return nil if FRENCH_MARKS.include?(prev)

          if prev == " "
            finding(segment, file: file, rule_key: :punctuation,
                             severity: Finding::SEVERITY_WARNING,
                             message: "Use a no-break space (U+00A0 or U+202F) before '#{char}' " \
                                             "instead of a regular space in French text.",
                             details: { "kind" => "french-nbsp-space", "character" => char,
                                        "offset" => index })
          elsif prev.match?(/\s/)
            nil
          elsif prev.match?(/\p{P}/)
            nil
          else
            finding(segment, file: file, rule_key: :punctuation,
                             severity: Finding::SEVERITY_WARNING,
                             message: "Add a no-break space (U+00A0 or U+202F) before '#{char}' " \
                                             "in French text.",
                             details: { "kind" => "french-nbsp-missing", "character" => char,
                                        "offset" => index })
          end
        end

        def guillemet_finding(segment, file, chars, index, char)
          adjacent = if char == "«"
                       chars[index + 1]
                     else
                       (index.positive? ? chars[index - 1] : nil)
                     end
          return nil if adjacent.nil? || NBSP.include?(adjacent)

          side = char == "«" ? "after" : "before"
          finding(segment, file: file, rule_key: :punctuation,
                           severity: Finding::SEVERITY_WARNING,
                           message: "Use a no-break space (U+00A0) #{side} '#{char}' in French text.",
                           details: { "kind" => "french-guillemet", "character" => char,
                                      "offset" => index })
        end

        def check_german(segment, file, target)
          offset = target.index('"')
          return [] if offset.nil?

          [finding(segment, file: file, rule_key: :punctuation,
                            severity: Finding::SEVERITY_WARNING,
                            message: "Use German quotation marks („…“) instead of straight " \
                                           "double quotes.",
                            details: { "kind" => "german-quotes", "character" => '"',
                                       "expected" => "„…“", "offset" => offset })]
        end
      end
    end
  end
end
