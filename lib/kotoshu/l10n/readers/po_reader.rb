# frozen_string_literal: true

module Kotoshu
  module L10n
    module Readers
      # Gettext PO reader. Segment id is msgid, prefixed with
      # "msgctxt|" when a context is present; plural entries emit one
      # segment per msgstr[N] with id "<msgid>[N]" (source is msgid for
      # form 0 and msgid_plural for the remaining forms). Fuzzy entries
      # carry state "fuzzy"; obsolete (#~) entries and the header entry
      # are skipped. Locale comes from the header Language: field, then
      # the path.
      class PoReader < Base
        def read
          entries = parse_entries
          header_locale = header_locale_from(entries)
          declared = header_locale || infer_locale_from_path
          effective = effective_locale(declared)
          entries.each_with_object([]) do |entry, segments|
            next if entry[:msgid].nil? || entry[:msgid].empty?

            segments.concat(build_segments(entry, effective))
          end
        end

        private

        def new_entry
          { msgctxt: nil, msgid: nil, msgid_plural: nil, msgstr: {}, flags: [], line: nil }
        end

        def entry_present?(entry)
          !entry[:msgid].nil? || !entry[:msgctxt].nil? || !entry[:flags].empty?
        end

        def parse_entries
          entries = []
          current = new_entry
          field = nil
          plural_index = nil
          content.each_line.with_index(1) do |raw, line_no|
            line = raw.chomp.delete_suffix("\r")
            stripped = line.strip
            if stripped.empty?
              if entry_present?(current)
                entries << current
                current = new_entry
                field = nil
                plural_index = nil
              end
              next
            end
            next if stripped.start_with?("#~")

            if stripped.start_with?("#")
              parse_comment(stripped, current)
              next
            end
            if stripped.start_with?('"')
              value = parse_literal(stripped, line_no)
              append_literal(current, field, plural_index, value, line_no)
              next
            end
            match = stripped.match(/\A(msgctxt|msgid_plural|msgid|msgstr)(?:\[(\d+)\])?\s+(.*)\z/)
            unless match
              raise ParseError.new("unexpected PO line: #{stripped[0, 40]}", line: line_no)
            end

            key = match[1]
            index = match[2]
            rest = match[3]
            value = parse_literal(rest, line_no)
            field, plural_index = assign_field(current, key, index, value, line_no)
          end
          entries << current if entry_present?(current)
          entries
        end

        def parse_comment(stripped, entry)
          return unless stripped.start_with?("#,")

          flags = stripped.sub(/\A#,\s*/, "").split(",").map(&:strip).map(&:downcase)
          entry[:flags].concat(flags)
        end

        def assign_field(entry, key, index, value, line_no)
          case key
          when "msgctxt"
            entry[:msgctxt] = value
            [:msgctxt, nil]
          when "msgid"
            entry[:msgid] = value
            entry[:line] ||= line_no
            [:msgid, nil]
          when "msgid_plural"
            entry[:msgid_plural] = value
            [:msgid_plural, nil]
          when "msgstr"
            if index
              entry[:msgstr][index.to_i] = value
              [:msgstr_plural, index.to_i]
            else
              entry[:msgstr][0] = value
              [:msgstr, nil]
            end
          end
        end

        def append_literal(entry, field, plural_index, value, line_no)
          case field
          when :msgctxt then entry[:msgctxt] = entry[:msgctxt].to_s + value
          when :msgid then entry[:msgid] = entry[:msgid].to_s + value
          when :msgid_plural then entry[:msgid_plural] = entry[:msgid_plural].to_s + value
          when :msgstr then entry[:msgstr][0] = entry[:msgstr][0].to_s + value
          when :msgstr_plural
            entry[:msgstr][plural_index] = entry[:msgstr][plural_index].to_s + value
          else
            raise ParseError.new("continuation string without a field", line: line_no)
          end
        end

        def parse_literal(text, line_no)
          raise ParseError.new("expected a quoted string", line: line_no) unless text.start_with?('"')

          out = +""
          i = 1
          closed = false
          while i < text.length
            ch = text[i]
            if ch == "\\"
              i += 1
              esc = text[i]
              raise ParseError.new("unterminated escape", line: line_no) if esc.nil?

              out << unescape(esc)
              i += 1
            elsif ch == '"'
              closed = true
              i += 1
              break
            else
              out << ch
              i += 1
            end
          end
          raise ParseError.new("unterminated string", line: line_no) unless closed

          rest = text[i..].to_s.strip
          raise ParseError.new("trailing text after string", line: line_no) unless rest.empty?

          out
        end

        def unescape(char)
          {
            "n" => "\n", "t" => "\t", "r" => "\r", "b" => "\b",
            "f" => "\f", "v" => "\v", "a" => "\a", "\\" => "\\",
            '"' => '"', "'" => "'"
          }.fetch(char, char)
        end

        def header_locale_from(entries)
          header = entries.find do |entry|
            entry[:msgid].to_s.empty? && entry[:msgstr][0].to_s.match?(/Content-Type:|Language:/)
          end
          header && header[:msgstr][0].to_s[/^Language:\s*(\S+)/, 1]
        end

        def build_segments(entry, locale)
          state = entry[:flags].include?("fuzzy") ? "fuzzy" : nil
          base_id = entry[:msgctxt] ? "#{entry[:msgctxt]}|#{entry[:msgid]}" : entry[:msgid]
          if entry[:msgid_plural]
            forms = entry[:msgstr].empty? ? { 0 => "" } : entry[:msgstr].sort.to_h
            forms.map do |index, text|
              source = index.zero? ? entry[:msgid] : entry[:msgid_plural]
              Segment.new(id: "#{base_id}[#{index}]", source: source, target: text.to_s,
                          locale: locale, line: entry[:line], state: state)
            end
          else
            [Segment.new(id: base_id, source: entry[:msgid],
                         target: entry[:msgstr][0].to_s, locale: locale,
                         line: entry[:line], state: state)]
          end
        end
      end
    end
  end
end
