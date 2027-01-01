# frozen_string_literal: true

module Kotoshu
  module L10n
    module Readers
      # XLIFF 1.2 and 2.x reader.
      #
      # XLIFF 1.2: trans-unit ids; target-language on <file>; state on
      # <target>. XLIFF 2.x: unit ids (segment ids appended when a unit
      # carries several segments); trgLang on <xliff>; state on
      # <segment>. Line numbers point at the trans-unit (1.2) or unit /
      # segment (2.x) opening tag.
      class XliffReader < Base
        def read
          doc = parse_xml
          root = doc.root
          raise ParseError, "not an XLIFF document (root <#{root&.name}>)" unless root && root.name == "xliff"

          version = root["version"].to_s
          lines = XmlLines.index(content)
          version.start_with?("1.") ? read_v1(root, lines) : read_v2(root, lines)
        end

        private

        def read_v1(root, lines)
          unit_lines = tag_lines(lines, "trans-unit")
          cursor = 0
          findings = []
          descendants(root, "file").each do |file|
            file_locale = effective_locale(file["target-language"])
            descendants(file, "trans-unit").each do |unit|
              line = unit_lines[cursor] || 1
              cursor += 1
              findings << v1_segment(unit, file_locale, line)
            end
          end
          findings
        end

        def v1_segment(unit, locale, line)
          preserve = unit["xml:space"] == "preserve"
          source_node = first_child(unit, "source")
          target_node = first_child(unit, "target")
          state = target_node && (target_node["state"] || unit["state"])
          Segment.new(
            id: unit["id"] || "trans-unit-#{line}",
            source: source_node ? element_text(source_node, preserve: preserve) : "",
            target: target_node ? element_text(target_node, preserve: preserve) : "",
            locale: locale,
            line: line,
            state: state
          )
        end

        def read_v2(root, lines)
          root_locale = root["trgLang"]
          unit_lines = tag_lines(lines, "unit")
          segment_lines = tag_lines(lines, "segment")
          unit_cursor = 0
          segment_cursor = 0
          segments = []
          descendants(root, "file").each do |file|
            file_locale = effective_locale(file["target-language"] || root_locale)
            descendants(file, "unit").each do |unit|
              unit_line = unit_lines[unit_cursor] || 1
              unit_cursor += 1
              unit_segments = descendants(unit, "segment")
              unit_segments = [unit] if unit_segments.empty? && first_child(unit, "source")
              unit_segments.each_with_index do |segment, index|
                segment_line = segment_lines[segment_cursor] || unit_line
                segment_cursor += 1
                segments << v2_segment(unit, segment, file_locale, unit_line, segment_line,
                                       index, unit_segments.length)
              end
            end
          end
          segments
        end

        def v2_segment(unit, segment, locale, unit_line, segment_line, index, total)
          preserve = (unit["xml:space"] == "preserve") || (segment["xml:space"] == "preserve")
          source_node = first_child(segment, "source")
          target_node = first_child(segment, "target")
          unit_id = unit["id"] || "unit-#{unit_line}"
          id = if total == 1
                 unit_id
               else
                 "#{unit_id}/#{segment['id'] || (index + 1)}"
               end
          Segment.new(
            id: id,
            source: source_node ? element_text(source_node, preserve: preserve) : "",
            target: target_node ? element_text(target_node, preserve: preserve) : "",
            locale: locale,
            line: total == 1 ? unit_line : segment_line,
            state: segment["state"] || unit["state"]
          )
        end

        def tag_lines(entries, name)
          entries.select { |entry| entry.name == name }.map(&:line)
        end
      end
    end
  end
end
