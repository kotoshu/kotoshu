# frozen_string_literal: true

module Kotoshu
  module L10n
    module Checks
      # Placeholder integrity between source and target: printf-style
      # specifiers (%s, %d, %1$s, %@, %{name}), ICU MessageFormat argument
      # names (including nested plural/select branches) and HTML tag
      # structure. Target-only segments (source nil) are skipped.
      class PlaceholderCheck < Base
        KINDS = %i[printf icu html].freeze

        def self.check_name
          :placeholder
        end

        def check(segment, file: nil)
          source = segment.source
          return [] if source.nil? || source.strip.empty?

          target = segment.target.to_s
          return [] if target.strip.empty?

          source_tokens = Placeholders.extract(source)
          target_tokens = Placeholders.extract(target)
          missing = []
          unexpected = []
          order_mismatch = false
          KINDS.each do |kind|
            missing_in_kind = Placeholders.multiset_diff(source_tokens[kind], target_tokens[kind])
            unexpected_in_kind = Placeholders.multiset_diff(target_tokens[kind], source_tokens[kind])
            missing.concat(missing_in_kind)
            unexpected.concat(unexpected_in_kind)
            if kind == :html && missing_in_kind.empty? && unexpected_in_kind.empty? &&
                source_tokens[:html] != target_tokens[:html]
              order_mismatch = true
            end
          end
          return [] if missing.empty? && unexpected.empty? && !order_mismatch

          details = { "missing" => missing, "unexpected" => unexpected }
          details["order_mismatch"] = true if order_mismatch
          [finding(segment, file: file, message: build_message(missing, unexpected, order_mismatch),
                            severity: Finding::SEVERITY_ERROR, details: details)]
        end

        private

        def build_message(missing, unexpected, order_mismatch)
          parts = []
          parts << "missing #{quote_tokens(missing)}" unless missing.empty?
          parts << "unexpected #{quote_tokens(unexpected)}" unless unexpected.empty?
          parts << "HTML tags appear in a different order from source" if order_mismatch
          "Placeholders differ from source: #{parts.join('; ')}."
        end

        def quote_tokens(tokens)
          tokens.uniq.map { |token| "'#{token}'" }.join(", ")
        end
      end
    end
  end
end
