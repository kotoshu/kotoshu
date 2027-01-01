# frozen_string_literal: true

module Kotoshu
  module L10n
    module Readers
      # Android string resource reader (<resources> XML). Reads <string>
      # (skipping translatable="false"), <plurals> items (id
      # "<name>[<quantity>]") and <string-array> items (id
      # "<name>[<index>]"). Target-only segments (source nil). Locale
      # comes from the values-<qualifier> directory (values-de,
      # values-zh-rCN, values-b+sr+Latn); a plain values/ directory is the
      # source catalog and is skipped during directory walks when a
      # target locale is requested.
      class AndroidXmlReader < Base
        def read
          doc = parse_xml
          root = doc.root
          raise ParseError, "not an Android resource document (root <#{root&.name}>)" unless root && root.name == "resources"

          declared = android_locale
          return [] if declared.nil? && @skip_default_values && default_values_dir?

          locale = effective_locale(declared)
          lines = index_lines
          segments = []
          root.children.each do |node|
            next unless node.element?

            case node.name
            when "string" then append_string(node, locale, lines, segments)
            when "plurals" then append_plurals(node, locale, lines, segments)
            when "string-array" then append_string_array(node, locale, lines, segments)
            end
          end
          segments
        end

        private

        def default_values_dir?
          path.to_s.split("/").include?("values")
        end

        def android_locale
          return nil if path.nil?

          dir = path.to_s.split("/").find { |part| part.start_with?("values") }
          return nil unless dir

          qualifier = dir.sub(/\Avalues-?/, "")
          return nil if qualifier.empty?
          return qualifier.delete_prefix('b+').tr("+", "-") if qualifier.start_with?("b+")

          parts = qualifier.split("-")
          return nil unless parts.first.match?(/\A[a-z]{2,3}\z/)

          locale_parts = [parts.first]
          parts[1..].each do |part|
            if part.match?(/\Ar[A-Z]{2}\z/)
              locale_parts << part[1..]
            elsif part.match?(/\A[A-Z][a-z]{3}\z/)
              locale_parts << part
            else
              break
            end
          end
          locale_parts.join("-")
        end

        def index_lines
          entries = XmlLines.index(content)
          {
            string: entries.select { |e| e.name == "string" }.map(&:line),
            plurals: entries.select { |e| e.name == "plurals" }.map(&:line),
            plural_item: entries.select { |e| e.name == "item" && e.text.match?(/quantity\s*=/) }.map(&:line),
            string_array: entries.select { |e| e.name == "string-array" }.map(&:line),
            cursor: Hash.new(0)
          }
        end

        def next_line(lines, kind)
          index = lines[:cursor][kind]
          lines[:cursor][kind] += 1
          lines[kind][index] || 1
        end

        def append_string(node, locale, lines, segments)
          line = next_line(lines, :string)
          return if node["translatable"] == "false"

          segments << Segment.new(id: node["name"] || "string-#{line}", source: nil,
                                  target: element_text(node).to_s, locale: locale,
                                  line: line, state: nil)
        end

        def append_plurals(node, locale, lines, segments)
          next_line(lines, :plurals)
          name = node["name"]
          children_named(node, "item").each do |item|
            line = next_line(lines, :plural_item)
            id = "#{name || 'plurals'}[#{item['quantity'] || 'other'}]"
            segments << Segment.new(id: id, source: nil, target: element_text(item).to_s,
                                    locale: locale, line: line, state: nil)
          end
        end

        def append_string_array(node, locale, lines, segments)
          line = next_line(lines, :string_array)
          name = node["name"]
          children_named(node, "item").each_with_index do |item, index|
            segments << Segment.new(id: "#{name || 'string-array'}[#{index}]", source: nil,
                                    target: element_text(item).to_s, locale: locale,
                                    line: line, state: nil)
          end
        end
      end
    end
  end
end
