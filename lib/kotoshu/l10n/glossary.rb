# frozen_string_literal: true

require "csv"
require "yaml"

module Kotoshu
  module L10n
    # Per-locale translation glossary loaded from YAML or CSV.
    #
    # YAML (locale-keyed, or a list of objects with a +locale+ key):
    #
    #   de:
    #     required:
    #       - { source: "log in", target: "anmelden" }
    #     allowed:
    #       - { source: "log in", targets: ["anmelden", "einloggen"] }
    #     banned:
    #       - { term: "Login", replacement: "Anmeldung" }
    #       - { source: "log in", term: "Einloggen", replacement: "Anmelden" }
    #
    # CSV (header row or fixed column order
    # +locale,type,source,target,replacement,case_sensitive+):
    #
    #   locale,type,source,target,replacement,case_sensitive
    #   de,required,log in,anmelden,,
    #   de,banned,,Login,Anmeldung,
    #
    # Semantics:
    #   required - when +source+ contains the source term, +target+ must
    #              contain the translation.
    #   allowed  - when +source+ contains the source term, +target+ must
    #              contain at least one of the approved translations
    #              (rows with the same source term are grouped).
    #   banned   - when +target+ contains the banned term (restricted to
    #              segments whose source contains +source+ when given), a
    #              finding is emitted; +replacement+ is the suggested term.
    #
    # Matching is case-insensitive by default; +case_sensitive: true+
    # makes it exact. Latin-script terms match on Unicode word boundaries;
    # CJK terms match as substrings.
    class Glossary
      TYPES = %w[required allowed banned].freeze
      SCRIPT_NO_BOUNDARY = /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]/

      # @return [Hash<String, Hash<Symbol, Array<Hash>>>]
      attr_reader :entries

      class << self
        # @param path [String] YAML or CSV glossary path
        # @return [Glossary]
        def load(path)
          content = File.read(path)
          if File.extname(path).downcase == ".csv"
            from_csv(content)
          else
            from_yaml(content)
          end
        rescue Errno::ENOENT
          raise ArgumentError, "Glossary file not found: #{path}"
        end

        # @param content [String] YAML glossary
        # @return [Glossary]
        def from_yaml(content)
          data = YAML.safe_load(content, aliases: false)
          new(normalize_yaml(data))
        rescue Psych::SyntaxError => e
          raise ArgumentError, "Invalid glossary YAML: #{e.message}"
        end

        # @param content [String] CSV glossary
        # @return [Glossary]
        def from_csv(content)
          rows = CSV.parse(content)
          return new({}) if rows.empty?

          header = rows.first.map { |cell| cell.to_s.strip.downcase }
          if header.include?("locale") && header.include?("type")
            new(from_csv_rows(rows[1..], header))
          else
            new(from_csv_rows(rows, nil))
          end
        rescue CSV::MalformedCSVError => e
          raise ArgumentError, "Invalid glossary CSV: #{e.message}"
        end

        # Whether +term+ occurs in +text+ respecting script word
        # boundaries for non-CJK terms.
        #
        # @param text [String]
        # @param term [String]
        # @param case_sensitive [Boolean]
        # @return [Boolean]
        def term_present?(text, term, case_sensitive: false)
          return false if text.nil? || term.nil? || term.empty?

          flags = case_sensitive ? 0 : Regexp::IGNORECASE
          if term.match?(SCRIPT_NO_BOUNDARY)
            text.match?(Regexp.new(Regexp.escape(term), flags))
          else
            pattern = "(?<![\\p{L}\\p{N}])#{Regexp.escape(term)}(?![\\p{L}\\p{N}])"
            text.match?(Regexp.new(pattern, flags))
          end
        end

        private

        def normalize_yaml(data)
          return {} if data.nil?

          specs = if data.is_a?(Hash)
                    data.map { |locale, spec| [locale.to_s, spec || {}] }
                  elsif data.is_a?(Array)
                    data.map { |item| [item["locale"].to_s, item] }
                  else
                    raise ArgumentError, "Glossary YAML must be a locale-keyed mapping or a list"
                  end
          specs.each_with_object({}) do |(locale, spec), out|
            raise ArgumentError, "Glossary locale '#{locale}' must be a mapping" unless spec.is_a?(Hash)

            out[locale] = normalize_spec(spec)
          end
        end

        def normalize_spec(spec)
          {
            required: normalize_required(spec["required"] || spec[:required]),
            allowed: normalize_allowed(spec["allowed"] || spec[:allowed]),
            banned: normalize_banned(spec["banned"] || spec[:banned])
          }
        end

        def normalize_required(list)
          Array(list).map do |item|
            entry = stringify_keys(item)
            source = entry["source"] || entry["term"]
            target = entry["target"] || entry["translation"]
            raise ArgumentError, "required glossary entry needs source and target" if source.to_s.empty? || target.to_s.empty?

            {
              "source" => source.to_s,
              "target" => target.to_s,
              "case_sensitive" => truthy?(entry["case_sensitive"])
            }
          end
        end

        def normalize_allowed(list)
          Array(list).map do |item|
            entry = stringify_keys(item)
            source = entry["source"] || entry["term"]
            targets = Array(entry["targets"]) + Array(entry["target"]) + Array(entry["translations"])
            targets = targets.compact.map(&:to_s).reject(&:empty?)
            raise ArgumentError, "allowed glossary entry needs source and at least one target" if source.to_s.empty? || targets.empty?

            {
              "source" => source.to_s,
              "targets" => targets,
              "case_sensitive" => truthy?(entry["case_sensitive"])
            }
          end
        end

        def normalize_banned(list)
          Array(list).map do |item|
            entry = stringify_keys(item)
            term = entry["term"] || entry["target"]
            raise ArgumentError, "banned glossary entry needs term" if term.to_s.empty?

            {
              "term" => term.to_s,
              "source" => presence(entry["source"]),
              "replacement" => presence(entry["replacement"]),
              "case_sensitive" => truthy?(entry["case_sensitive"])
            }
          end
        end

        def from_csv_rows(rows, header)
          entries = {}
          rows.each do |row|
            next if row.nil? || row.all? { |cell| cell.to_s.strip.empty? }

            locale, type, source, target, replacement, case_sensitive = header ? csv_by_header(row, header) : row
            locale = locale.to_s.strip
            type = type.to_s.strip.downcase
            unless TYPES.include?(type)
              raise ArgumentError, "Unknown glossary type '#{type}' (expected required, allowed or banned)"
            end

            bucket = (entries[locale] ||= { required: [], allowed: [], banned: [] })
            case type
            when "required"
              bucket[:required] << {
                "source" => source.to_s.strip, "target" => target.to_s.strip,
                "case_sensitive" => truthy?(case_sensitive)
              }
            when "allowed"
              existing = bucket[:allowed].find { |e| e["source"].casecmp?(source.to_s.strip) }
              if existing
                existing["targets"] << target.to_s.strip
              else
                bucket[:allowed] << {
                  "source" => source.to_s.strip, "targets" => [target.to_s.strip],
                  "case_sensitive" => truthy?(case_sensitive)
                }
              end
            when "banned"
              bucket[:banned] << {
                "term" => target.to_s.strip, "source" => presence(source),
                "replacement" => presence(replacement),
                "case_sensitive" => truthy?(case_sensitive)
              }
            end
          end
          entries
        end

        def csv_by_header(row, header)
          index = ->(name) { header.index(name) }
          [
            row[index.call("locale")],
            row[index.call("type")],
            row[index.call("source")],
            row[index.call("target")],
            index.call("replacement") ? row[index.call("replacement")] : nil,
            index.call("case_sensitive") ? row[index.call("case_sensitive")] : nil
          ]
        end

        def stringify_keys(hash)
          raise ArgumentError, "glossary entry must be a mapping" unless hash.is_a?(Hash)

          hash.each_with_object({}) { |(k, v), out| out[k.to_s] = v }
        end

        def presence(value)
          str = value.to_s.strip
          str.empty? ? nil : str
        end

        def truthy?(value)
          return value if [true, false].include?(value)

          %w[true yes 1 y].include?(value.to_s.strip.downcase)
        end
      end

      # @param entries [Hash] normalised entries (see {.from_yaml})
      def initialize(entries = {})
        @entries = entries
      end

      # Entries applicable to +locale+ (exact key or matching base
      # language).
      #
      # @param locale [String, nil]
      # @return [Hash<Symbol, Array<Hash>>]
      def entries_for(locale)
        result = { required: [], allowed: [], banned: [] }
        return result if locale.nil? || locale.to_s.empty?

        @entries.each do |key, spec|
          next unless L10n.locales_match?(key, locale)

          TYPES.each do |type|
            result[type.to_sym].concat(spec[type.to_sym] || [])
          end
        end
        result
      end

      # @return [Boolean]
      def empty?
        @entries.values.all? do |spec|
          spec.values.all?(&:empty?)
        end
      end
    end
  end
end
