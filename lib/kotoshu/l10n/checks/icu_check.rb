# frozen_string_literal: true

module Kotoshu
  module L10n
    module Checks
      # ICU MessageFormat syntax validation of the target. Runs when the
      # source or target contains an opening brace (a message that uses
      # ICU placeholders or branches); every parser error is reported.
      class IcuCheck < Base
        def self.check_name
          :icu
        end

        def check(segment, file: nil)
          target = segment.target.to_s
          source = segment.source.to_s
          return [] unless target.include?("{") || source.include?("{")

          result = Icu.parse(target)
          result.errors.map do |error|
            finding(segment, file: file, rule_key: :icu_syntax,
                             message: "Invalid ICU MessageFormat: #{error.message} " \
                                             "(at offset #{error.offset}).",
                             details: { "error" => error.message, "offset" => error.offset })
          end
        end
      end
    end
  end
end
