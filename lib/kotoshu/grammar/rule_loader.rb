# frozen_string_literal: true

require "yaml"

module Kotoshu
  module Grammar
    # Loads grammar rules from YAML configuration files.
    #
    # Two formats load from the rules directory:
    #
    # - rules.yaml — the envelope format ({"rules" => [...]}) consumed
    #   by the legacy Rule (conditions-based matchers)
    # - *.yml — flat arrays of pattern-DSL rules (TODO.grammar/1),
    #   loaded as PatternRule, and document-scoped rules (entries with
    #   a +check+ key) loaded as DocumentRule; this is the format of
    #   the hand-authored rules, the rule packs and LanguageTool-converted
    #   packs. Pack metadata lives in pack.yml (a Hash, skipped here).
    class RuleLoader
      def initialize(rules_path)
        @rules_path = rules_path
      end

      # Load every rule from the rules directory.
      #
      # @return [Array<Rule, PatternRule, DocumentRule>] rule instances
      def load_rules
        load_envelope_rules + load_pattern_rules + load_document_rules
      end

      private

      def load_envelope_rules
        rules_file = File.join(@rules_path, "rules.yaml")
        return [] unless File.exist?(rules_file)

        config = YAML.load_file(rules_file)
        return [] unless config && config["rules"]

        config["rules"].map { |rule_config| Rule.from_yaml(rule_config) }
      end

      def rule_entries
        Dir.glob(File.join(@rules_path, "*.yml")).flat_map do |file|
          entries = YAML.load_file(file)
          entries.is_a?(Array) ? entries : []
        end
      end

      def load_pattern_rules
        rule_entries.filter_map do |entry|
          PatternRule.from_yaml(entry) if entry.is_a?(Hash) && entry["pattern"]
        end
      end

      def load_document_rules
        rule_entries.filter_map do |entry|
          DocumentRule.from_yaml(entry) if entry.is_a?(Hash) && !entry["pattern"] && entry["check"]
        end
      end
    end
  end
end
