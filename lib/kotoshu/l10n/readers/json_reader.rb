# frozen_string_literal: true

module Kotoshu
  module L10n
    module Readers
      # JSON i18n reader (flat and nested). Nested keys are flattened
      # with "." ({"menu": {"open": "Öffnen"}} -> "menu.open"); array
      # items use "[N]" ({"items": ["a"]} -> "items[0]"). Leaf strings
      # are target-only segments (source nil). A leaf object carrying
      # string "source" and "target" keys is a source/target pair.
      # Locale comes from the path (de.json, locales/de/...).
      class JsonReader < Base
        def read
          data = parse_json
          raise ParseError, "JSON i18n catalog must be a JSON object" unless data.is_a?(Hash)

          locale = effective_locale(infer_locale_from_path)
          lines = JsonLines.new(content)
          segments = []
          flatten(data, "", lines) do |id, source, target, line|
            segments << Segment.new(id: id, source: source, target: target.to_s,
                                    locale: locale, line: line, state: nil)
          end
          segments
        end

        private

        def flatten(node, prefix, lines, &block)
          node.each do |key, value|
            id = prefix.empty? ? key.to_s : "#{prefix}.#{key}"
            case value
            when Hash
              if pair_hash?(value)
                yield id, pair_source(value), pair_target(value), lines.next_line(key.to_s)
              else
                flatten(value, id, lines, &block)
              end
            when String
              yield id, nil, value, lines.next_line(key.to_s)
            when Array
              flatten_array(value, id, key.to_s, lines, &block)
            end
          end
        end

        def flatten_array(array, id, key, lines, &block)
          line = nil
          array.each_with_index do |item, index|
            item_id = "#{id}[#{index}]"
            case item
            when String
              line ||= lines.next_line(key)
              yield item_id, nil, item, line
            when Hash
              if pair_hash?(item)
                line ||= lines.next_line(key)
                yield item_id, pair_source(item), pair_target(item), line
              else
                flatten(item, item_id, lines, &block)
              end
            when Array
              flatten_array(item, item_id, key, lines, &block)
            end
          end
        end

        def pair_hash?(value)
          keys = value.keys.map(&:to_s)
          return false unless keys.include?("source") && keys.include?("target")

          [value["source"] || value[:source], value["target"] || value[:target]]
            .all? { |item| item.nil? || item.is_a?(String) }
        end

        def pair_source(value)
          value["source"] || value[:source]
        end

        def pair_target(value)
          (value["target"] || value[:target]).to_s
        end
      end
    end
  end
end
