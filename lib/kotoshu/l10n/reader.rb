# frozen_string_literal: true

module Kotoshu
  module L10n
    # Catalog format detection and reader dispatch.
    module Reader
      CATALOG_EXTENSIONS = %w[.xliff .xlf .po .pot .arb .xcstrings .strings .xml .json].freeze
      LOCALE_HINT_DIRS = %w[locale locales i18n l10n translation translations].freeze

      READER_CLASSES = {
        xliff: :XliffReader,
        po: :PoReader,
        json: :JsonReader,
        arb: :ArbReader,
        android_xml: :AndroidXmlReader,
        apple_strings: :AppleStringsReader,
        xcstrings: :XcstringsReader
      }.freeze

      FORMAT_ALIASES = {
        xliff: :xliff, xlf: :xliff,
        po: :po, pot: :po, gettext: :po,
        json: :json, i18n: :json,
        arb: :arb,
        android: :android_xml, android_xml: :android_xml, "android_xml" => :android_xml,
        strings: :apple_strings, apple_strings: :apple_strings, "apple_strings" => :apple_strings,
        xcstrings: :xcstrings, "xcstrings" => :xcstrings
      }.freeze

      class << self
        # Read a catalog file.
        #
        # @param path [String]
        # @param locale [String, nil]
        # @param skip_default_values [Boolean]
        # @return [Array<Segment>]
        def read(path, locale: nil, skip_default_values: false)
          content = Readers::Base.read_file(path)
          format = format_for(path, content)
          if format.nil?
            raise UnsupportedFormatError, "Unsupported catalog format: #{path}"
          end

          read_string(content, path: path, format: format, locale: locale,
                               skip_default_values: skip_default_values)
        end

        # Read a catalog from a string.
        #
        # @param content [String]
        # @param path [String, nil] logical path for format/locale/line hints
        # @param format [Symbol, String, nil]
        # @param locale [String, nil]
        # @param skip_default_values [Boolean]
        # @return [Array<Segment>]
        def read_string(content, path: nil, format: nil, locale: nil,
                        skip_default_values: false)
          resolved = format ? normalize_format(format) : format_for(path, content)
          raise UnsupportedFormatError, "Unsupported catalog format: #{path || '(string)'}" if resolved.nil?

          klass_name = READER_CLASSES.fetch(resolved)
          Readers.const_get(klass_name).new(
            content, path: path, locale: locale, skip_default_values: skip_default_values
          ).read
        end

        # Determine a catalog format from the path extension and content.
        #
        # @param path [String, nil]
        # @param content [String]
        # @return [Symbol, nil]
        def format_for(path, content)
          ext = path ? File.extname(path).downcase : nil
          case ext
          when ".xliff", ".xlf" then :xliff
          when ".po", ".pot" then :po
          when ".arb" then :arb
          when ".xcstrings" then :xcstrings
          when ".strings" then :apple_strings
          when ".json" then sniff_json(content)
          when ".xml" then sniff_xml(content)
          else sniff_any(content)
          end
        end

        # Whether a path has a catalog extension (cheap pre-filter for
        # directory walks).
        #
        # @param path [String]
        # @return [Boolean]
        def catalog_extension?(path)
          CATALOG_EXTENSIONS.include?(File.extname(path).downcase)
        end

        # Whether a file should be read as a catalog during a directory
        # walk. JSON and XML files are sniffed so project metadata files
        # (package.json, tsconfig.json, layout XML) are skipped.
        #
        # @param path [String]
        # @return [Boolean]
        def catalog_file?(path)
          ext = File.extname(path).downcase
          return false unless CATALOG_EXTENSIONS.include?(ext)
          return true if %w[.xliff .xlf .po .pot .arb .xcstrings .strings].include?(ext)

          content = read_text_safely(path)
          return false if content.nil?

          case ext
          when ".json" then catalog_json?(content, path)
          when ".xml"
            root = content[/<([A-Za-z_][\w:.-]*)/, 1]
            %w[xliff resources].include?(root)
          else false
          end
        end

        private

        def normalize_format(format)
          key = format.to_sym
          FORMAT_ALIASES[key] || FORMAT_ALIASES[format.to_s] || key
        end

        def sniff_xml(content)
          root = content[/<([A-Za-z_][\w:.-]*)/, 1]
          return :xliff if root == "xliff"
          return :android_xml if root == "resources"

          nil
        end

        def sniff_json(content)
          stripped = content.lstrip
          return nil unless stripped.start_with?("{")

          begin
            data = Yeptris::JSON.load(content)
            return :arb if arb_marker?(data)
          rescue StandardError
            return :json
          end
          :json
        end

        def sniff_any(content)
          stripped = content.lstrip
          root = stripped[/\A<([A-Za-z_][\w:.-]*)/, 1]
          return :xliff if root == "xliff"
          return :android_xml if root == "resources"
          return :po if stripped.match?(/^\s*msgid\s+"/)
          return sniff_json(content) if stripped.start_with?("{")
          if stripped.match?(/\A(?:(?:\/\*.*?\*\/|\/\/[^\n]*\n)\s*)*(?:"[^"\n]*"|[A-Za-z0-9_.-]+)\s*=/m)
            return :apple_strings
          end

          nil
        end

        def arb_marker?(data)
          data.is_a?(Hash) && (data.key?("@@locale") || data.keys.any? { |k| k.to_s.start_with?("@") })
        end

        def catalog_json?(content, path)
          data = Yeptris::JSON.load(content)
          return true if arb_marker?(data)
          return false unless data.is_a?(Hash)
          return false unless json_locale_hint?(path)
          return true if data.empty?

          has_strings?(data)
        rescue StandardError
          json_locale_hint?(path)
        end

        def has_strings?(node)
          case node
          when Hash
            node.values.any? do |value|
              case value
              when String then true
              when Hash then has_strings?(value)
              when Array then value.any? { |item| item.is_a?(String) || has_strings?(item) }
              else false
              end
            end
          else false
          end
        end

        def json_locale_hint?(path)
          base = File.basename(path, File.extname(path))
          return true if locale_token?(base)

          parent = File.basename(File.dirname(path))
          return true if locale_token?(parent)

          path.split("/").any? { |part| LOCALE_HINT_DIRS.include?(part.downcase) }
        end

        def locale_token?(token)
          return false if token.nil? || token.empty?

          token.match?(/\A[a-z]{2}(?:[-_](?:[A-Za-z]{4}|[A-Za-z]{2}))*\z/)
        end

        def read_text_safely(path)
          Readers::Base.read_file(path)
        rescue ParseError, SystemCallError
          nil
        end
      end
    end
  end
end
