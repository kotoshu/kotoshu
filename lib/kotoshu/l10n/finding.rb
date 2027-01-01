# frozen_string_literal: true

require "lutaml/model"
Kotoshu::LutamlCompat.apply!

module Kotoshu
  module L10n
    # One localization QA finding. Serialized through lutaml-model
    # (+Finding.as_json(finding)+); no hand-rolled +to_h+.
    #
    # Attributes:
    #   rule_id    - "kotoshu/l10n/<check>" (SARIF ruleId)
    #   check      - check name: spelling, untranslated, glossary_required,
    #                glossary_allowed, glossary_banned, placeholder,
    #                icu_syntax, punctuation
    #   severity   - "error" or "warning"
    #   message    - human-readable description
    #   file       - catalog path
    #   locale     - target locale the finding applies to
    #   segment_id - catalog segment id
    #   line       - 1-based line of the segment in the catalog
    #   source     - source segment text (when the format carries it)
    #   target     - target segment text
    #   details    - check-specific structured fields (string keys)
    class Finding < Lutaml::Model::Serializable
      SEVERITY_ERROR = "error"
      SEVERITY_WARNING = "warning"

      attribute :rule_id, :string
      attribute :check, :string
      attribute :severity, :string, default: SEVERITY_ERROR
      attribute :message, :string
      attribute :file, :string
      attribute :locale, :string
      attribute :segment_id, :string
      attribute :line, :integer
      attribute :source, :string
      attribute :target, :string
      attribute :details, :hash, default: {}
    end
  end
end
