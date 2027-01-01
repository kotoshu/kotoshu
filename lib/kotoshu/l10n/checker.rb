# frozen_string_literal: true

module Kotoshu
  module L10n
    # Runs the configured checks over segments for one file.
    #
    # @example
    #   checker = Kotoshu::L10n::Checker.new(locale: "en")
    #   findings = checker.check(segments, file: "messages.po")
    class Checker
      DEFAULT_CHECKS = %i[spelling untranslated glossary placeholder icu punctuation].freeze

      attr_reader :checks, :context

      # @param locale [String, nil] default locale for segments that carry none
      # @param glossary [Glossary, nil] glossary to enforce
      # @param checks [Array<Symbol>] checks to run (see {Checks::REGISTRY})
      # @param spellchecker [#call, nil] overrides Kotoshu.check(text, language:)
      # @param detector [#call, nil] overrides Kotoshu.detect_language(text);
      #   pass false or nil to disable language detection
      def initialize(locale: nil, glossary: nil, checks: DEFAULT_CHECKS,
                     spellchecker: nil, detector: :default)
        @checks = resolve_checks(checks)
        @context = {
          locale: locale,
          glossary: glossary,
          spellchecker: spellchecker,
          detector: resolve_detector(detector)
        }
        @instances = @checks.map { |klass| klass.new(@context) }
      end

      # @param segments [Array<Segment>]
      # @param file [String, nil]
      # @return [Array<Finding>]
      def check(segments, file: nil)
        segments.each_with_object([]) do |segment, findings|
          @instances.each do |check|
            findings.concat(check.check(segment, file: file))
          end
        end
      end

      private

      def resolve_checks(checks)
        Array(checks).map do |name|
          constant = Checks::REGISTRY[name.to_sym]
          raise ArgumentError, "Unknown l10n check: #{name.inspect}" if constant.nil?

          Checks.const_get(constant)
        end
      end

      def resolve_detector(detector)
        return detector if detector.respond_to?(:call)
        return nil if detector.nil? || detector == false
        return ->(text) { Kotoshu.detect_language(text) } if detector == :default

        raise ArgumentError, "detector must be callable, :default, nil or false"
      end
    end
  end
end
