# frozen_string_literal: true

require "yaml"

module Kotoshu
  module Grammar
    # Raised when a profile/pack name is not one of the shipped packs.
    class UnknownProfileError < ArgumentError; end

    # Raised when an explicit rule id does not exist in any pack.
    class UnknownRuleError < ArgumentError; end

    # Named rule packs ("profiles"): authoring tiers that a document is
    # checked against as a whole, selected with --profile / --rules on
    # the CLI and with +profile+/+rules+ on the API, HTTP server and
    # LSP.
    #
    # Each pack is a directory under grammar/rules/packs/<name>/ holding
    # pattern-DSL rules ("pattern") and document-scoped rules ("check")
    # in the same YAML format, loaded through {RuleLoader}. +default+ is
    # the core per-language rule set (the existing grammar tier).
    module RulePacks
      PACKS_DIR = File.expand_path("rules/packs", __dir__)
      DEFAULT_NAME = "default"
      LANGUAGES = %w[en].freeze

      # A loaded rule pack.
      Pack = Struct.new(:name, :title, :description, :standard, :language, :rules, :dir,
                        keyword_init: true) do
        # @return [Array<String>] rule ids in pack order
        def rule_ids
          rules.map(&:id)
        end

        # @return [Array<PatternRule, DocumentRule>] token-scoped rules
        def token_rules
          rules.grep_v(DocumentRule)
        end

        # @return [Array<DocumentRule>] document-scoped rules
        def document_rules
          rules.grep(DocumentRule)
        end

        # Metadata for one rule (id, name, category, severity, rationale,
        # wcag, examples), for documentation and SARIF rule descriptors.
        #
        # @return [Array<Hash>]
        def rule_docs
          rules.map { |rule| RulePacks.rule_doc(rule) }
        end
      end

      module_function

      # Shipped pack names (excluding +default+), sorted.
      #
      # @return [Array<String>]
      def names
        Dir.glob(File.join(PACKS_DIR, "*")).select { |path| File.directory?(path) }
          .map { |path| File.basename(path) }.sort
      end

      # Every selectable profile: +default+ plus the shipped packs.
      #
      # @return [Array<String>]
      def available
        [DEFAULT_NAME] + names
      end

      # Whether +name+ is a selectable profile.
      #
      # @param name [String, Symbol]
      # @return [Boolean]
      def pack?(name)
        value = name.to_s
        value == DEFAULT_NAME || names.include?(value)
      end

      # Directory holding a pack's YAML rules (nil for +default+).
      #
      # @param name [String, Symbol]
      # @return [String, nil]
      # @raise [UnknownProfileError]
      def dir_for(name)
        value = name.to_s
        unless pack?(value)
          raise UnknownProfileError,
                "unknown rule profile '#{name}' (available: #{available.join(', ')})"
        end
        return nil if value == DEFAULT_NAME

        File.join(PACKS_DIR, value)
      end

      # Pack metadata from pack.yml.
      #
      # @param name [String, Symbol]
      # @return [Hash]
      def metadata(name)
        value = name.to_s
        if value == DEFAULT_NAME
          return {
            "name" => DEFAULT_NAME,
            "title" => "Core English grammar rules",
            "standard" => "kotoshu core grammar tier",
            "description" => "The per-language grammar rules shipped with kotoshu " \
                             "(the default tier; no --profile needed)."
          }
        end

        dir = dir_for(value)
        path = File.join(dir, "pack.yml")
        return { "name" => value, "title" => value } unless File.exist?(path)

        YAML.load_file(path) || { "name" => value, "title" => value }
      end

      # Load a pack's rules through {RuleLoader}.
      #
      # @param name [String, Symbol] profile name
      # @param language [String] language code
      # @param include_disabled [Boolean] include rules marked default: off
      # @return [Pack]
      def load(name, language: "en", include_disabled: false)
        value = name.to_s
        dir = dir_for(value)
        lang = language.to_s
        unless value == DEFAULT_NAME || LANGUAGES.include?(lang.split("-").first)
          raise UnknownProfileError,
                "rule pack '#{value}' ships English rules; requested language '#{lang}'"
        end

        rules = if dir
                  RuleLoader.new(dir).load_rules
                else
                  RuleLoader.new(default_rules_path(lang)).load_rules
                end
        rules = rules.select(&:enabled?) unless include_disabled
        meta = metadata(value)
        Pack.new(
          name: value,
          title: meta["title"] || value,
          description: meta["description"],
          standard: meta["standard"],
          language: lang,
          rules: rules,
          dir: dir
        )
      end

      # Rule instances for a profile name.
      #
      # @return [Array<PatternRule, DocumentRule>]
      def rules_for(name, language: "en", include_disabled: false)
        load(name, language: language, include_disabled: include_disabled).rules
      end

      # Resolve a +rules+ selector: a profile name, a single rule id, or
      # an array of rule ids. Returns nil when +spec+ is nil.
      #
      # @param spec [String, Symbol, Array<String>, nil]
      # @return [Array<PatternRule, DocumentRule>, nil]
      # @raise [UnknownProfileError, UnknownRuleError]
      def resolve(spec, language: "en", include_disabled: false)
        case spec
        when nil then nil
        when Array then select_ids(spec.map(&:to_s), language: language,
                                                     include_disabled: include_disabled)
        when String, Symbol
          value = spec.to_s
          if pack?(value)
            rules_for(value, language: language, include_disabled: include_disabled)
          else
            select_ids([value], language: language, include_disabled: include_disabled)
          end
        else
          raise UnknownRuleError, "rules must be a profile name or an array of rule ids"
        end
      end

      # Look up rules by id across the default tier and every pack.
      #
      # @param ids [Array<String>]
      # @return [Array<PatternRule, DocumentRule>]
      def select_ids(ids, language: "en", include_disabled: false)
        pool = {}
        rules_for(DEFAULT_NAME, language: language,
                                include_disabled: include_disabled).each { |r| pool[r.id] = r }
        names.each do |pack_name|
          rules_for(pack_name, language: language,
                               include_disabled: include_disabled).each do |rule|
            pool[rule.id] ||= rule
          end
        end
        ids.map do |id|
          pool[id] || raise(UnknownRuleError,
                            "unknown rule id '#{id}' (see Kotoshu.rule_packs for rule ids)")
        end
      end

      # Describe every profile for API/tooling consumers.
      #
      # @return [Array<Hash>]
      def describe_all
        available.map { |name| describe(name) }
      end

      # Describe one profile, including its rules and rule ids.
      #
      # @param name [String, Symbol]
      # @return [Hash]
      def describe(name)
        pack = load(name, include_disabled: true)
        {
          "name" => pack.name,
          "title" => pack.title,
          "standard" => pack.standard,
          "description" => pack.description,
          "language" => pack.language,
          "rules" => pack.rule_docs
        }
      end

      # The documented shape of one rule.
      #
      # @param rule [PatternRule, DocumentRule, Rule]
      # @return [Hash]
      def rule_doc(rule)
        doc = {
          "id" => rule.id,
          "name" => rule.respond_to?(:name) ? rule.name : nil,
          "category" => rule.category,
          "severity" => rule.respond_to?(:severity) && rule.severity ? rule.severity : "warning",
          "message" => rule.message,
          "rationale" => rule.respond_to?(:rationale) ? rule.rationale : nil
        }
        doc["wcag"] = rule.wcag if rule.respond_to?(:wcag) && rule.wcag
        doc["examples"] = rule.examples if rule.respond_to?(:examples) && rule.examples
        doc
      end

      # The gem-bundled core rule directory for a language.
      #
      # @param language [String]
      # @return [String]
      def default_rules_path(language)
        File.expand_path("rules/#{language}", __dir__)
      end
    end
  end
end
