# frozen_string_literal: true

module Kotoshu
  module L10n
    module Checks
      # Shared base for localization checks. Subclasses declare
      # +check_name+ (the Checker registry key) and +rule_key+ (the SARIF
      # rule) and implement +check(segment, file:)+.
      class Base
        attr_reader :context

        class << self
          # @return [Symbol] Checker registry key
          def check_name
            raise NotImplementedError, "#{name} must declare check_name"
          end

          # @return [Symbol] key into {Checks::RULES}
          def rule_key
            check_name
          end

          # @return [String] SARIF rule id
          def rule_id
            Checks.rule(rule_key)[:id]
          end
        end

        # @param context [Hash] :locale, :glossary, :spellchecker, :detector
        def initialize(context = {})
          @context = context
        end

        # @param _segment [Segment]
        # @param file [String, nil]
        # @return [Array<Finding>]
        def check(_segment, file: nil)
          raise NotImplementedError, "#{self.class.name} must implement #check"
        end

        private

        def finding(segment, file:, message:, severity: Finding::SEVERITY_ERROR,
                    details: {}, rule_key: nil)
          key = rule_key || self.class.rule_key
          rule = Checks.rule(key)
          Finding.new(
            rule_id: rule[:id],
            check: rule[:check],
            severity: severity,
            message: message,
            file: file,
            locale: segment.locale || context[:locale],
            segment_id: segment.id,
            line: segment.line,
            source: segment.source,
            target: segment.target,
            details: details
          )
        end
      end
    end
  end
end
