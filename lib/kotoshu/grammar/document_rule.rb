# frozen_string_literal: true

module Kotoshu
  module Grammar
    # A rule scoped to a sentence, paragraph or the document as a
    # whole (as opposed to the token-sequence {PatternRule}). Authored
    # in the same YAML rule-pack format as pattern rules: an entry
    # with a +check+ key instead of a +pattern+ key.
    #
    #   - id: ISO_TITLE_CASE
    #     category: style
    #     severity: warning
    #     language: en
    #     matcher: document
    #     check: title_capitalisation
    #     message: "Use sentence case for headings"
    #     rationale: "Carries the house-style reason this rule exists"
    #     wcag: "WCAG 3.1.5 Reading Level (AAA) - advisory"   # optional
    #     exceptions: [ISO, IEC]                             # check-specific
    #     examples:
    #       - bad: "..."
    #         good: "..."
    class DocumentRule
      attr_reader :id, :name, :category, :language, :severity, :check,
                  :message, :rationale, :wcag, :suggestions, :examples, :options

      # @param config [Hash] YAML rule hash
      def self.from_yaml(config)
        new(
          id: config["id"], name: config["name"], category: config["category"],
          language: config["language"] || "en",
          severity: config["severity"] || "warning",
          check: config["check"], message: config["message"],
          rationale: config["rationale"], wcag: config["wcag"],
          suggestions: config["suggestions"] || [],
          examples: config["examples"] || [], options: config
        )
      end

      def initialize(id:, check:, message:, category:, language: "en", name: nil,
                     severity: "warning", rationale: nil, wcag: nil,
                     suggestions: [], examples: [], options: {})
        @id = id
        @name = name
        @category = category
        @language = language
        @severity = severity
        @check = check
        @message = message
        @rationale = rationale
        @wcag = wcag
        @suggestions = suggestions
        @examples = examples
        @options = options
      end

      # Read a check-specific option from the rule's YAML hash.
      #
      # @param key [String] option name
      # @param default [Object] value when the option is absent
      # @return [Object]
      def option(key, default = nil)
        return default unless @options.key?(key)

        value = @options[key]
        value.nil? ? default : value
      end

      def enabled?
        option("default", "on").to_s != "off"
      end

      def single_match?
        false
      end

      # Document rules match sentences, paragraphs or the document, not
      # a token window; PatternRule compatibility surface.
      def pattern_data
        nil
      end

      # Evaluate the rule against a {ProseView}.
      #
      # @param view [ProseView]
      # @return [Array<Hash>] finding hashes with prose offsets
      def check_view(view)
        DocumentChecks.run(self, view)
      end
    end
  end
end
