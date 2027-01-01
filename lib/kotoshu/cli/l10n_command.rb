# frozen_string_literal: true

require "thor"

module Kotoshu
  module Cli
    # Localization QA CLI — wired as `kotoshu l10n <subcommand>` in
    # cli.rb (which hands the remaining argv straight to this command, like
    # `grammar`, so the shared --format option does not collide).
    #
    # Exit codes follow the main CLI contract:
    #   0 — no findings
    #   1 — findings reported
    #   2 — usage error (missing path/locale, bad glossary, malformed catalog)
    #   3 — target-locale dictionary not set up (run `kotoshu setup LANG`)
    class L10nCommand < Thor
      class_option :locale,
                   type: :string,
                   default: nil,
                   desc: "Target locale (e.g. de, fr-FR, zh-Hans-CN)"
      class_option :glossary,
                   type: :string,
                   default: nil,
                   desc: "Glossary YAML or CSV file"
      class_option :format,
                   type: :string,
                   enum: %w[text json sarif],
                   default: "text",
                   desc: "Output format (text, json, sarif)"

      desc "check PATH ...",
           "Check localization catalogs for spelling, placeholders, glossary and punctuation"
      long_desc <<~DESC
        Reads translation catalogs under each PATH (file or directory):
        XLIFF 1.2/2.x (.xliff, .xlf), gettext PO (.po, .pot), JSON i18n
        (.json, flat or nested), ARB (.arb), Android XML (values-*/strings.xml,
        .xml), Apple .strings and .xcstrings.

        Checks: target-language spelling through the Kotoshu engine
        (cache-only: run `kotoshu setup LANG` first), untranslated
        segments (empty, identical to source, or detected as another
        language), glossary terms (--glossary YAML/CSV), placeholder
        integrity (printf, ICU, HTML tags), ICU MessageFormat syntax,
        and language-specific punctuation (CJK full-width marks, French
        no-break spaces, German quotes).

        Catalog files are read-only: nothing is written or modified.

        Output is text, JSON keyed by file and segment id, or SARIF 2.1.0.

        Exit codes:
          0 — no findings
          1 — findings reported
          2 — usage error (missing path/locale/glossary, malformed catalog)
          3 — target-locale dictionary not set up (run `kotoshu setup LANG`)
      DESC
      def check(*paths)
        raise Errors::UsageError, "no catalog file or directory given" if paths.empty?

        locale = options[:locale]
        if locale.nil? || locale.to_s.strip.empty?
          raise Errors::UsageError, "missing --locale (e.g. --locale de)"
        end

        report = build_report(paths, locale)
        render(report)
        exit 1 unless report.success?
      rescue Kotoshu::ResourceNotSetupError => e
        raise Errors::ResourceUnavailable, e.message
      rescue Kotoshu::L10n::ParseError, Kotoshu::L10n::UnsupportedFormatError,
             ArgumentError => e
        raise Errors::UsageError, e.message
      end

      private

      def build_report(paths, locale)
        glossary = options[:glossary] ? Kotoshu::L10n::Glossary.load(options[:glossary]) : nil
        Kotoshu::L10n.check(paths, locale: locale, glossary: glossary)
      end

      def render(report)
        case options[:format]
        when "json" then puts report.to_json
        when "sarif" then puts report.to_sarif
        else puts report.to_text
        end
      end
    end
  end
end
