# frozen_string_literal: true

module Kotoshu
  module L10n
    module Checks
      # Target-language spelling through the existing Kotoshu engine
      # (cache-only: the target locale's dictionary must be set up; a
      # missing dictionary raises ResourceNotSetupError, mapped to CLI
      # exit 3). Markup, placeholders and URLs are masked before the
      # engine sees the text, preserving offsets.
      class SpellingCheck < Base
        def self.check_name
          :spelling
        end

        def check(segment, file: nil)
          locale = segment.locale || context[:locale]
          return [] if locale.nil? || locale.to_s.empty?

          prose = TextMask.mask(segment.target)
          return [] if prose.strip.empty?

          engine = context[:spellchecker] || default_spellchecker
          result = engine.call(prose, locale)
          result.errors.map do |error|
            suggestions = suggestions_for(error)
            finding(segment, file: file,
                             message: spelling_message(error.word, locale, suggestions),
                             severity: Finding::SEVERITY_WARNING,
                             details: { "word" => error.word,
                                        "suggestions" => suggestions,
                                        "offset" => error.position }.compact)
          end
        end

        private

        def default_spellchecker
          ->(text, language) { Kotoshu.check(text, language: language) }
        end

        def suggestions_for(error)
          return [] unless error.respond_to?(:top_suggestions)

          error.top_suggestions(3)
        end

        def spelling_message(word, locale, suggestions)
          message = "'#{word}' is not in the #{locale} dictionary."
          message += " Suggestions: #{suggestions.join(', ')}." unless suggestions.empty?
          message
        end
      end
    end
  end
end
