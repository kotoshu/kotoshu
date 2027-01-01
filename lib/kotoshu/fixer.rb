# frozen_string_literal: true

require "lutaml/model"
Kotoshu::LutamlCompat.apply!

module Kotoshu
  # Safe auto-fix (issue #527): applies the top spelling suggestion for
  # non-word misspellings when its confidence clears a threshold, never
  # touches a word on the personal dictionary, and leaves clean text
  # byte-identical.
  #
  # Grammar edits are applied only when +grammar: true+ (the explicit
  # `--grammar` CLI flag), and then through the cached neural grammar
  # model.
  #
  # Confidence is derived from the ranked suggestion set:
  #
  #   distance 1 -> 0.95, distance 2 -> 0.75, distance 3 -> 0.45,
  #   distance 0 -> 1.00, anything else -> 0.20;
  #   x 0.6 when the runner-up has the same distance (ambiguous);
  #   x the suggestion's own confidence score.
  #
  # The default threshold 0.55 therefore accepts every distance-1
  # correction (0.57 when tied, 0.95 when unique) and unambiguous
  # distance-2 corrections (0.75), and rejects ambiguous distance-2
  # (0.45) and distance-3 edits. The threshold was chosen from a
  # measured sample of 140 adjacent-transposition typos over Kelly
  # top-1000 words (script/fix_threshold.rb): top-1 accuracy was
  # 100.0% (42/42) where the best suggestion had no distance tie and
  # 95.9% (94/98) where another suggestion tied at distance 1.
  class Fixer
    DEFAULT_THRESHOLD = 0.55

    # One fix to apply to the text.
    class Edit < Lutaml::Model::Serializable
      attribute :offset, :integer
      attribute :length, :integer
      attribute :before, :string, default: ""
      attribute :after, :string, default: ""
      attribute :kind, :string, default: "spelling"
      attribute :confidence, :float
      attribute :label, :string
      attribute :error_class, :string, default: "spelling"

      # @param offset [Integer]
      # @param length [Integer]
      # @param before [String]
      # @param after [String]
      # @param kind [String] "spelling" or "grammar"
      # @param confidence [Float, nil]
      # @param label [String, nil]
      # @param error_class [String]
      def initialize(offset: 0, length: 0, before: "", after: "", kind: "spelling",
                     confidence: nil, label: nil, error_class: "spelling", **kwargs)
        super(offset: offset, length: length, before: before.to_s, after: after.to_s,
              kind: kind.to_s, confidence: confidence, label: label,
              error_class: error_class.to_s, **kwargs)
      end
    end

    # One error left unfixed, with the reason.
    class Skipped < Lutaml::Model::Serializable
      attribute :offset, :integer
      attribute :before, :string, default: ""
      attribute :reason, :string
      attribute :confidence, :float
      attribute :suggestion, :string

      # @param offset [Integer, nil]
      # @param before [String]
      # @param reason [String]
      # @param confidence [Float, nil]
      # @param suggestion [String, nil]
      def initialize(offset: nil, before: "", reason: "", confidence: nil,
                     suggestion: nil, **kwargs)
        super(offset: offset, before: before.to_s, reason: reason.to_s,
              confidence: confidence, suggestion: suggestion, **kwargs)
      end
    end

    # Result of planning fixes for one text.
    Plan = Struct.new(:text, :fixed_text, :edits, :skipped, keyword_init: true) do
      # True when at least one edit changes the text.
      def changed?
        text != fixed_text
      end
    end

    attr_reader :language, :threshold

    # @param language [String] language code
    # @param spellchecker [Spellchecker, nil] checker override
    # @param threshold [Float] confidence threshold (default
    #   {DEFAULT_THRESHOLD})
    # @param grammar [Boolean] also apply neural grammar edits
    # @param model_dir [String, nil] grammar model directory override
    # @param grammar_corrector [#call, nil] callable(text) returning a
    #   grammar_correct-style Hash (injectable for tests)
    # @param code [Boolean] code-aware spelling mode (split identifiers)
    def initialize(language: "en", spellchecker: nil, threshold: DEFAULT_THRESHOLD,
                   grammar: false, model_dir: nil, grammar_corrector: nil,
                   code: false)
      @language = language.to_s
      @spellchecker = spellchecker
      @threshold = threshold.to_f
      @grammar = grammar
      @model_dir = model_dir
      @grammar_corrector = grammar_corrector
      @code = code
    end

    # Confidence of a suggestion set for auto-fix.
    #
    # @param suggestions [Suggestions::SuggestionSet, Array<Suggestions::Suggestion>]
    # @return [Float] in [0.0, 1.0]
    def self.confidence_for(suggestions)
      list = suggestions.respond_to?(:to_a) ? suggestions.to_a : Array(suggestions)
      top = list.first
      return 0.0 if top.nil?

      second = list[1]
      base = case top.distance.to_i
             when 0 then 1.0
             when 1 then 0.95
             when 2 then 0.75
             when 3 then 0.45
             else 0.2
             end
      base *= 0.6 if second && second.distance.to_i == top.distance.to_i
      if top.respond_to?(:confidence) && !top.confidence.nil?
        base *= top.confidence.to_f.clamp(0.0, 1.0)
      end
      base.round(4)
    end

    # Plan fixes for +text+ without writing anything.
    #
    # @param text [String]
    # @return [Plan]
    def plan(text)
      text = text.to_s
      spelling = plan_spelling(text)
      grammar = @grammar ? plan_grammar(text) : []
      edits = resolve_overlaps(spelling[:edits], grammar, spelling[:skipped])
      fixed = apply_edits(text, edits)
      Plan.new(text: text, fixed_text: fixed, edits: edits, skipped: spelling[:skipped])
    end

    # Apply edits right-to-left so offsets stay valid.
    #
    # @param text [String]
    # @param edits [Array<Edit>]
    # @return [String]
    def apply_edits(text, edits)
      out = text.dup
      edits.sort_by { |edit| -edit.offset }.each do |edit|
        out[edit.offset, edit.length] = edit.after
      end
      out
    end

    # Restore the case shape of the original token on a suggestion.
    #
    # @param original [String]
    # @param suggestion [String]
    # @return [String]
    def self.match_case(original, suggestion)
      return suggestion if suggestion.nil? || suggestion.empty?
      return suggestion if original.nil? || original.empty?

      if original == original.upcase && original != original.downcase
        suggestion.upcase
      elsif original[0] == original[0].upcase && original[0] != original[0].downcase &&
          suggestion[0] == suggestion[0].downcase
        "#{suggestion[0].upcase}#{suggestion[1..]}"
      else
        suggestion
      end
    end

    # Minimal unified diff for edits that change text within lines (the
    # fixer never inserts or removes newlines).
    #
    # @param path [String]
    # @param before_text [String]
    # @param after_text [String]
    # @return [String]
    def self.unified_diff(path, before_text, after_text)
      return "" if before_text == after_text

      before_lines = before_text.lines
      after_lines = after_text.lines
      line_count = [before_lines.length, after_lines.length].max
      changed = []
      line_count.times do |i|
        old_line = before_lines[i] || ""
        new_line = after_lines[i] || ""
        changed << [i + 1, old_line, new_line] unless old_line == new_line
      end
      return "" if changed.empty?

      out = "--- a/#{path}\n+++ b/#{path}\n"
      hunks = changed.slice_when { |a, b| b[0] != a[0] + 1 }
      hunks.each do |hunk|
        start = hunk.first[0]
        count = hunk.last[0] - start + 1
        out << "@@ -#{start},#{count} +#{start},#{count} @@\n"
        hunk.each do |_line_no, old_line, _new_line|
          out << "-#{terminate_line(old_line)}"
        end
        hunk.each do |_line_no, _old_line, new_line|
          out << "+#{terminate_line(new_line)}"
        end
      end
      out
    end

    def self.terminate_line(line)
      return "\n" if line.empty?
      return line if line.end_with?("\n")

      "#{line}\n\\ No newline at end of file\n"
    end

    private

    def checker
      @checker ||= @spellchecker || Kotoshu.spellchecker_for(@language)
    end

    def plan_spelling(text)
      edits = []
      skipped = []
      checker.check(text, code: @code).errors.each do |error|
        position = error.position || 0
        word = error.word
        if PersonalDictionary.include?(word)
          skipped << Skipped.new(offset: position, before: word, reason: "personal_dictionary")
          next
        end

        top = error.suggestions.first
        if top.nil?
          skipped << Skipped.new(offset: position, before: word, reason: "no_suggestion")
          next
        end

        confidence = self.class.confidence_for(error.suggestions)
        if confidence < threshold
          skipped << Skipped.new(offset: position, before: word,
                                 reason: "below_threshold", confidence: confidence,
                                 suggestion: top.word)
          next
        end

        edits << Edit.new(
          offset: position, length: word.length, before: word,
          after: self.class.match_case(word, top.word),
          kind: "spelling", confidence: confidence, error_class: "spelling"
        )
      end
      { edits: edits.sort_by(&:offset), skipped: skipped }
    end

    def plan_grammar(text)
      result = grammar_correct(text)
      known = known_word_predicate
      result[:edits].filter_map do |edit|
        after = edit[:after].to_s
        next if after == edit[:before].to_s

        start = edit[:start_offset].to_i
        finish = edit[:end_offset].to_i
        length = [finish - start + 1, 0].max
        code = Explain::Classifier.classify_label(
          edit[:label], before: edit[:before], after: after,
                        prev_word: prev_word(text, start), known_word: known
        ) || "other"
        Edit.new(
          offset: start, length: length, before: edit[:before].to_s, after: after,
          kind: "grammar", confidence: edit[:confidence], label: edit[:label],
          error_class: code
        )
      end
    end

    def grammar_correct(text)
      return @grammar_corrector.call(text) if @grammar_corrector

      Grammar::Corrector.new(language: @language, model_dir: @model_dir).correct(text)
    end

    def known_word_predicate
      active = checker
      ->(word) { active.correct?(word) }
    rescue Kotoshu::ResourceNotSetupError, Kotoshu::DictionaryNotFoundError
      nil
    end

    def resolve_overlaps(spelling_edits, grammar_edits, skipped)
      # Spelling matches are deterministic dictionary corrections and
      # win a tie with a grammar edit covering the same span.
      accepted = []
      spelling_edits.sort_by(&:offset).each { |edit| accepted << edit unless overlap?(accepted, edit) }
      grammar_edits.sort_by(&:offset).each do |edit|
        if overlap?(accepted, edit)
          skipped << Skipped.new(offset: edit.offset, before: edit.before,
                                 reason: "overlap", confidence: edit.confidence,
                                 suggestion: edit.after)
        else
          accepted << edit
        end
      end
      accepted.sort_by(&:offset)
    end

    def overlap?(accepted, edit)
      finish = edit.offset + [edit.length - 1, 0].max
      accepted.any? do |prior|
        prior_finish = prior.offset + [prior.length - 1, 0].max
        edit.offset <= prior_finish && prior.offset <= finish
      end
    end

    def prev_word(text, offset)
      return nil if offset.nil? || offset <= 0

      match = text[0...offset].match(/([[:alpha:]']+)[^[:alpha:]']*\z/)
      match && match[1]
    end
  end
end
