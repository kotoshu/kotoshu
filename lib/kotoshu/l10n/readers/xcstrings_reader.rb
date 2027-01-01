# frozen_string_literal: true

module Kotoshu
  module L10n
    module Readers
      # Apple String Catalog (.xcstrings) reader. Each key in "strings" is
      # the source text and segment id; localizations for the requested
      # locale (or every localization present when no locale is given)
      # yield target segments. stringUnit state is preserved
      # (translated, needs_review, new, stale); a key with no localization
      # for the requested locale yields an empty-target segment with state
      # "missing". Plurals and other variations use
      # "<key>[<type>:<case>]" (e.g. "items[plural:one]").
      class XcstringsReader < Base
        def read
          data = parse_json
          raise ParseError, "String Catalog must be a JSON object" unless data.is_a?(Hash)

          strings = data["strings"]
          return [] unless strings.is_a?(Hash)

          lines = JsonLines.new(content)
          segments = []
          strings.each do |key, entry|
            line = lines.next_line(key.to_s)
            entry = {} unless entry.is_a?(Hash)
            localizations = entry["localizations"].is_a?(Hash) ? entry["localizations"] : {}
            append_key(key.to_s, localizations, line, segments)
          end
          segments
        end

        private

        def append_key(key, localizations, line, segments)
          if locale
            matches = localizations.select { |loc, _| L10n.locales_match?(loc, locale) }
            if matches.empty?
              segments << Segment.new(id: key, source: key, target: "", locale: locale,
                                      line: line, state: "missing")
            else
              matches.each { |loc, node| collect_units(node, key, key, loc, line, segments) }
            end
          elsif localizations.empty?
            segments << Segment.new(id: key, source: key, target: "", locale: nil,
                                    line: line, state: "new")
          else
            localizations.each { |loc, node| collect_units(node, key, key, loc, line, segments) }
          end
        end

        def collect_units(node, id, source, loc, line, segments)
          return unless node.is_a?(Hash)

          unit = node["stringUnit"]
          if unit.is_a?(Hash)
            segments << Segment.new(id: id, source: source, target: unit["value"].to_s,
                                    locale: loc, line: line, state: unit["state"])
          end
          variations = node["variations"]
          return unless variations.is_a?(Hash)

          variations.each do |type, cases|
            next unless cases.is_a?(Hash)

            cases.each do |case_key, case_node|
              collect_units(case_node, "#{id}[#{type}:#{case_key}]", source, loc, line, segments)
            end
          end
        end
      end
    end
  end
end
