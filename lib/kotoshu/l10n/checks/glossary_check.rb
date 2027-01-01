# frozen_string_literal: true

module Kotoshu
  module L10n
    module Checks
      # Glossary adherence: required translations, approved translation
      # lists (allowed) and banned terms, per locale and optionally
      # restricted to segments whose source contains a trigger term.
      class GlossaryCheck < Base
        def self.check_name
          :glossary
        end

        def check(segment, file: nil)
          glossary = context[:glossary]
          locale = segment.locale || context[:locale]
          return [] if glossary.nil? || locale.nil? || locale.to_s.empty?

          entries = glossary.entries_for(locale)
          return [] if entries.values.all?(&:empty?)

          target_text = TextMask.mask(segment.target)
          source_text = segment.source.nil? ? nil : TextMask.mask(segment.source)
          findings = []
          findings.concat(required_findings(segment, file, entries[:required], source_text, target_text))
          findings.concat(allowed_findings(segment, file, entries[:allowed], source_text, target_text))
          findings.concat(banned_findings(segment, file, entries[:banned], source_text, target_text, locale))
          findings
        end

        private

        def required_findings(segment, file, entries, source_text, target_text)
          entries.each_with_object([]) do |entry, out|
            next unless source_text &&
              Glossary.term_present?(source_text, entry["source"],
                                     case_sensitive: entry["case_sensitive"])
            next if Glossary.term_present?(target_text, entry["target"],
                                           case_sensitive: entry["case_sensitive"])

            out << finding(segment, file: file, rule_key: :glossary_required,
                                    message: "Required glossary term '#{entry['target']}' is missing " \
                                             "for source term '#{entry['source']}'.",
                                    details: { "kind" => "required",
                                               "source_term" => entry["source"],
                                               "target_term" => entry["target"] })
          end
        end

        def allowed_findings(segment, file, entries, source_text, target_text)
          entries.each_with_object([]) do |entry, out|
            next unless source_text &&
              Glossary.term_present?(source_text, entry["source"],
                                     case_sensitive: entry["case_sensitive"])
            next if entry["targets"].any? do |target|
              Glossary.term_present?(target_text, target,
                                     case_sensitive: entry["case_sensitive"])
            end

            out << finding(segment, file: file, rule_key: :glossary_allowed,
                                    severity: Finding::SEVERITY_WARNING,
                                    message: "Source term '#{entry['source']}' needs one of the " \
                                             "approved translations: #{entry['targets'].join(', ')}.",
                                    details: { "kind" => "allowed",
                                               "source_term" => entry["source"],
                                               "targets" => entry["targets"] })
          end
        end

        def banned_findings(segment, file, entries, source_text, target_text, locale)
          entries.each_with_object([]) do |entry, out|
            next unless banned_triggered?(entry, source_text)
            next unless Glossary.term_present?(target_text, entry["term"],
                                               case_sensitive: entry["case_sensitive"])

            out << finding(segment, file: file, rule_key: :glossary_banned,
                                    message: banned_message(entry, locale),
                                    details: banned_details(entry))
          end
        end

        def banned_triggered?(entry, source_text)
          return true if entry["source"].nil?

          !source_text.nil? &&
            Glossary.term_present?(source_text, entry["source"],
                                   case_sensitive: entry["case_sensitive"])
        end

        def banned_message(entry, locale)
          message = "Banned term '#{entry['term']}' used in #{locale} target"
          message += "; use '#{entry['replacement']}'" if entry["replacement"]
          "#{message}."
        end

        def banned_details(entry)
          details = { "kind" => "banned", "term" => entry["term"] }
          details["replacement"] = entry["replacement"] if entry["replacement"]
          details["source_term"] = entry["source"] if entry["source"]
          details
        end
      end
    end
  end
end
