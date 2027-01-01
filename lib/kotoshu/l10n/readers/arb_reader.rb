# frozen_string_literal: true

module Kotoshu
  module L10n
    module Readers
      # Flutter ARB reader. @@locale selects the locale; keys starting
      # with "@" (metadata entries) are skipped; string values become
      # target-only segments (source nil). Locale falls back to the path
      # (app_de.arb).
      class ArbReader < Base
        def read
          data = parse_json
          raise ParseError, "ARB catalog must be a JSON object" unless data.is_a?(Hash)

          declared = data["@@locale"].to_s
          locale = effective_locale(declared.empty? ? infer_locale_from_path : declared)
          lines = JsonLines.new(content)
          data.each_with_object([]) do |(key, value), segments|
            key = key.to_s
            next if key.start_with?("@")
            next unless value.is_a?(String)

            segments << Segment.new(id: key, source: nil, target: value,
                                    locale: locale, line: lines.next_line(key), state: nil)
          end
        end
      end
    end
  end
end
