# frozen_string_literal: true

module Kotoshu
  # Localization QA (issue #525): read translation catalogs (XLIFF 1.2/2.x,
  # gettext PO, JSON i18n, ARB, Android XML, Apple .strings/.xcstrings),
  # check them for spelling, untranslated segments, glossary adherence,
  # placeholder integrity, ICU MessageFormat syntax and language-specific
  # punctuation, and report findings as JSON or SARIF.
  #
  # @example Check a German catalog
  #   report = Kotoshu::L10n.check("locales/de/messages.po", locale: "de")
  #   report.success?  # => false
  #   report.findings.map(&:rule_id)
  #
  # @example Read a catalog
  #   segments = Kotoshu::L10n.read("locales/de/messages.po")
  #   segments.first.to_h  # => { id:, source:, target:, locale:, line:, state: }
  module L10n
    autoload :Segment, "kotoshu/l10n/segment"
    autoload :ParseError, "kotoshu/l10n/errors"
    autoload :UnsupportedFormatError, "kotoshu/l10n/errors"
    autoload :Finding, "kotoshu/l10n/finding"
    autoload :Glossary, "kotoshu/l10n/glossary"
    autoload :Reader, "kotoshu/l10n/reader"
    autoload :Readers, "kotoshu/l10n/readers"
    autoload :Runner, "kotoshu/l10n/runner"
    autoload :Report, "kotoshu/l10n/report"
    autoload :Checker, "kotoshu/l10n/checker"
    autoload :Checks, "kotoshu/l10n/checks"
    autoload :Icu, "kotoshu/l10n/icu"
    autoload :Placeholders, "kotoshu/l10n/placeholders"
    autoload :TextMask, "kotoshu/l10n/text_mask"
    autoload :JsonLines, "kotoshu/l10n/json_lines"
    autoload :XmlLines, "kotoshu/l10n/xml_lines"

    class << self
      # Base language subtag, lower-case: "de-DE" -> "de",
      # "zh-Hans-CN" -> "zh".
      #
      # @param code [String, Symbol, nil]
      # @return [String, nil]
      def base_locale(code)
        return nil if code.nil? || code.to_s.empty?

        code.to_s.split(/[-_]/).first.downcase
      end

      # Whether two locale codes refer to the same language: exact match
      # (case-insensitive) or the same base language subtag. "de" matches
      # "de-DE"; "zh-Hant-TW" matches "zh".
      #
      # @param left [String, Symbol, nil]
      # @param right [String, Symbol, nil]
      # @return [Boolean]
      def locales_match?(left, right)
        return false if left.nil? || right.nil?
        return true if left.to_s.casecmp(right.to_s).zero?

        base_locale(left) == base_locale(right)
      end

      # Read one catalog file into segments.
      #
      # @param path [String] catalog path
      # @param locale [String, nil] requested target locale (overrides or
      #   fills in the file-declared locale)
      # @param skip_default_values [Boolean] internal: skip Android
      #   `values/` source catalogs during directory walks
      # @return [Array<Segment>]
      def read(path, locale: nil, skip_default_values: false)
        Reader.read(path, locale: locale, skip_default_values: skip_default_values)
      end

      # Read catalog file content from a string.
      #
      # @param content [String] file content
      # @param path [String, nil] logical path (format/locale/line hints)
      # @param format [Symbol, String, nil] explicit format
      # @param locale [String, nil] requested target locale
      # @return [Array<Segment>]
      def read_string(content, path: nil, format: nil, locale: nil)
        Reader.read_string(content, path: path, format: format, locale: locale)
      end

      # Read, check and report on one or more catalog files or directories.
      #
      # @param paths [Array<String>] files and/or directories
      # @param locale [String, nil] target locale
      # @param glossary [Glossary, String, nil] glossary instance or path
      # @param options [Hash] forwarded to {Checker}
      # @return [Report]
      def check(paths, locale: nil, glossary: nil, **options)
        glossary = Glossary.load(glossary) if glossary.is_a?(String)
        Runner.new(locale: locale, glossary: glossary, **options).run(Array(paths))
      end
    end
  end
end
