# frozen_string_literal: true

module Kotoshu
  module Explain
    # Builds a {Report} for a document: grammar edits (the cached
    # neural model when present, otherwise the bundled rule checker),
    # spelling errors with their top suggestion, the class mapping,
    # counts, per-class "why" text, and the vocabulary band summary.
    #
    # Grammar correction needs the cached model; when it is absent the
    # report degrades to rule-based grammar classes plus spelling.
    class Analyzer
      # @param language [String] language code
      # @param model_dir [String, nil] grammar model directory override
      # @param spellchecker [Spellchecker, nil] checker override; defaults
      #   to the cached spellchecker for +language+ (skipped when the
      #   dictionary is not set up)
      # @param grammar [Symbol, Boolean] :auto (model when cached, else
      #   rules), :rules (skip the model), or false (no grammar pass)
      # @param corrector [Grammar::Corrector, nil] grammar corrector
      #   override (injectable for tests; treated as the model source)
      def initialize(language: "en", model_dir: nil, spellchecker: nil,
                     grammar: :auto, corrector: nil)
        @language = language.to_s
        @model_dir = model_dir
        @spellchecker = spellchecker
        @grammar = grammar
        @corrector = corrector
      end

      # Analyse +text+.
      #
      # @param text [String]
      # @return [Report]
      def analyze(text)
        text = text.to_s
        grammar_edits, grammar_source, = grammar_edits_for(text)
        checker = resolve_spellchecker
        edits = grammar_edits + spelling_edits_for(text, checker, grammar_edits)
        edits.sort_by! { |edit| [edit.start_offset || 0, edit.end_offset || 0] }

        counts = Taxonomy::CLASSES.to_h { |klass| [klass, 0] }
        edits.each { |edit| counts[edit.error_class] = counts.fetch(edit.error_class, 0) + 1 }
        why = Taxonomy::CLASSES.each_with_object({}) do |klass, out|
          out[klass] = Taxonomy::WHY[klass] if counts[klass].positive?
        end

        Report.new(
          language: @language,
          taxonomy_version: Taxonomy::VERSION,
          sources: {
            "grammar" => grammar_source,
            "spelling" => !checker.nil?
          },
          counts: counts,
          why: why,
          edits: edits,
          frequency: Rarity.analyze(text, language: @language)
        )
      end

      private

      def resolve_spellchecker
        return @spellchecker unless @spellchecker.nil?

        @spellchecker = Kotoshu.spellchecker_for(@language)
      rescue Kotoshu::ResourceNotSetupError, Kotoshu::DictionaryNotFoundError
        @spellchecker = nil
      end

      # @return [Array(Array<Edit>, String, Hash<String,String>|nil)]
      def grammar_edits_for(text)
        return [[], "none", nil] if @grammar == false

        if @grammar == :auto || @grammar == true
          model_edits = model_grammar_edits(text)
          return [model_edits, "model", nil] unless model_edits.nil?
        end
        rule_grammar_edits(text)
      end

      # Edits from the cached neural model, or nil when no model is
      # available.
      def model_grammar_edits(text)
        corrector = @corrector || Grammar::Corrector.new(language: @language, model_dir: @model_dir)
        result = corrector.correct(text)
        known = known_word_predicate
        result[:edits].map do |edit|
          code = Classifier.classify_label(
            edit[:label], before: edit[:before], after: edit[:after],
                          prev_word: prev_word(text, edit[:start_offset]), known_word: known
          ) || "other"
          Edit.new(
            start_offset: edit[:start_offset],
            end_offset: edit[:end_offset],
            line: line_for(text, edit[:start_offset]),
            before: edit[:before].to_s,
            after: edit[:after].to_s,
            error_class: code,
            source: "grammar",
            label: edit[:label],
            confidence: edit[:confidence]
          )
        end
      rescue Grammar::Corrector::ModelUnavailable, Models::OnnxModel::OnnxUnavailable, LoadError
        nil
      end

      def rule_grammar_edits(text)
        checker = Grammar::Checker.new(language: @language)
        category_by_id = checker.rules.to_h { |rule| [rule.id, rule.category] }
        seen = {}
        edits = []
        checker.check(text).each do |error|
          key = [error[:start_offset], error[:end_offset]]
          next if seen[key]

          seen[key] = true
          code = Classifier.classify_rule(error[:rule_id], category: category_by_id[error[:rule_id]])
          edits << Edit.new(
            start_offset: error[:start_offset],
            end_offset: error[:end_offset],
            line: line_for(text, error[:start_offset]),
            before: text[error[:start_offset]..error[:end_offset]].to_s,
            after: Array(error[:suggestions]).first.to_s,
            error_class: code,
            source: "rule",
            rule_id: error[:rule_id],
            message: error[:message]
          )
        end
        [edits, edits.empty? && category_by_id.empty? ? "none" : "rules", category_by_id]
      end

      def spelling_edits_for(text, checker, grammar_edits)
        return [] if checker.nil?

        result = checker.check(text)
        result.errors.filter_map do |error|
          position = error.position || 0
          finish = position + error.word.length - 1
          next if grammar_edits.any? do |edit|
            spans_overlap?(position, finish, edit.start_offset, edit.end_offset)
          end

          top = error.suggestions.first
          Edit.new(
            start_offset: position,
            end_offset: finish,
            line: line_for(text, position),
            before: error.word,
            after: top ? top.word.to_s : "",
            error_class: "spelling",
            source: "spelling",
            confidence: top&.confidence
          )
        end
      end

      def known_word_predicate
        checker = resolve_spellchecker
        return nil if checker.nil?

        ->(word) { checker.correct?(word) }
      end

      def prev_word(text, offset)
        return nil if offset.nil? || offset <= 0

        prefix = text[0...offset]
        match = prefix.match(/([[:alpha:]']+)[^[:alpha:]']*\z/)
        match && match[1]
      end

      def line_for(text, offset)
        Documents::SourcePosition.line_for_offset(text, offset.to_i)
      end

      def spans_overlap?(start1, end1, start2, end2)
        return false if start1.nil? || start2.nil?

        finish1 = end1 || start1
        finish2 = end2 || start2
        start1 <= finish2 && start2 <= finish1
      end
    end
  end
end
