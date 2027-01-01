# frozen_string_literal: true

module Kotoshu
  module L10n
    module Checks
      # Untranslated segments: empty target, target identical to source,
      # or target prose detected as another language through
      # Kotoshu.detect_language (lid-176 when cached, heuristic fallback).
      # Very short targets (fewer than two words or six letters) skip
      # detection to avoid false positives on names and labels.
      class UntranslatedCheck < Base
        DETECTION_MIN_WORDS = 2
        DETECTION_MIN_LETTERS = 6

        def self.check_name
          :untranslated
        end

        def check(segment, file: nil)
          target = segment.target.to_s
          if target.strip.empty?
            return [finding(segment, file: file,
                                     message: "Target is empty (untranslated).",
                                     details: { "reason" => "empty" })]
          end

          source = segment.source
          if source && !source.strip.empty? && source.strip == target.strip
            return [finding(segment, file: file,
                                     message: "Target is identical to source (untranslated).",
                                     details: { "reason" => "identical" })]
          end

          detection_findings(segment, file)
        end

        private

        def detection_findings(segment, file)
          locale = segment.locale || context[:locale]
          detector = context[:detector]
          return [] if locale.nil? || locale.to_s.empty? || !detector

          prose = TextMask.mask(segment.target)
          return [] if TextMask.words(prose).length < DETECTION_MIN_WORDS
          return [] if TextMask.letter_count(prose) < DETECTION_MIN_LETTERS

          detection = detector.call(prose)
          code = detection_code(detection)
          return [] if code.nil? || code.empty? || L10n.locales_match?(code, locale)

          details = { "reason" => "language", "detected" => code, "expected" => locale.to_s }
          if detection.respond_to?(:score) && detection.score
            details["score"] = detection.score.to_f.round(3)
          end
          [finding(segment, file: file,
                            message: "Target text appears to be in '#{code}', expected '#{locale}'.",
                            details: details)]
        end

        def detection_code(detection)
          return detection.code.to_s if detection.respond_to?(:code)

          detection.to_s
        end
      end
    end
  end
end
