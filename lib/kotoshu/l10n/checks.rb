# frozen_string_literal: true

module Kotoshu
  module L10n
    # Localization QA check modules. Each check class implements
    # +check(segment, file:)+ and returns Array<Finding>.
    module Checks
      autoload :Base, "kotoshu/l10n/checks/base"
      autoload :SpellingCheck, "kotoshu/l10n/checks/spelling_check"
      autoload :UntranslatedCheck, "kotoshu/l10n/checks/untranslated_check"
      autoload :GlossaryCheck, "kotoshu/l10n/checks/glossary_check"
      autoload :PlaceholderCheck, "kotoshu/l10n/checks/placeholder_check"
      autoload :IcuCheck, "kotoshu/l10n/checks/icu_check"
      autoload :PunctuationCheck, "kotoshu/l10n/checks/punctuation_check"

      # SARIF rule descriptors and severities per rule key.
      RULES = {
        spelling: {
          id: "kotoshu/l10n/spelling", name: "L10nSpelling", check: "spelling",
          description: "Word not found in the target-locale dictionary."
        },
        untranslated: {
          id: "kotoshu/l10n/untranslated", name: "L10nUntranslated", check: "untranslated",
          description: "Target is empty, identical to source, or in another language."
        },
        glossary_required: {
          id: "kotoshu/l10n/glossary-required", name: "GlossaryRequired", check: "glossary",
          description: "Required glossary translation missing."
        },
        glossary_allowed: {
          id: "kotoshu/l10n/glossary-allowed", name: "GlossaryAllowed", check: "glossary",
          description: "No approved glossary translation used for the source term."
        },
        glossary_banned: {
          id: "kotoshu/l10n/glossary-banned", name: "GlossaryBanned", check: "glossary",
          description: "Banned glossary term used in the target."
        },
        placeholder: {
          id: "kotoshu/l10n/placeholder", name: "L10nPlaceholder", check: "placeholder",
          description: "Placeholders differ between source and target."
        },
        icu_syntax: {
          id: "kotoshu/l10n/icu-syntax", name: "IcuSyntax", check: "icu",
          description: "Invalid ICU MessageFormat syntax."
        },
        punctuation: {
          id: "kotoshu/l10n/punctuation", name: "L10nPunctuation", check: "punctuation",
          description: "Language-specific punctuation or spacing rule violated."
        }
      }.freeze

      # Check name -> class lookup used by {Checker}.
      REGISTRY = {
        spelling: :SpellingCheck,
        untranslated: :UntranslatedCheck,
        glossary: :GlossaryCheck,
        placeholder: :PlaceholderCheck,
        icu: :IcuCheck,
        punctuation: :PunctuationCheck
      }.freeze

      class << self
        # @param key [Symbol]
        # @return [Hash]
        def rule(key)
          RULES.fetch(key)
        end

        # @return [Array<Hash>] SARIF rule descriptors
        def sarif_rules
          RULES.values.map do |rule|
            {
              "id" => rule[:id],
              "name" => rule[:name],
              "shortDescription" => { "text" => rule[:description] }
            }
          end
        end
      end
    end
  end
end
