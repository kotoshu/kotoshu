# frozen_string_literal: true

module Kotoshu
  module Grammar
    # Neural grammar correction over a shipped grammar model directory.
    #
    # Wraps {Tagger} and {GectorDecoder}: the tagger loads from the
    # model directory (gec-tagger.int8.onnx, labels.json, the tokenizer
    # files and serving.json), the decoder iterates the edit rounds with
    # the artifact's shipped serving thresholds, and the result is
    # reported as character-offset edits next to the corrected text.
    #
    # @example
    #   corrector = Kotoshu::Grammar::Corrector.new(language: "en")
    #   result = corrector.correct("He go to school.")
    #   result[:corrected]  # => "He goes to school."
    #   result[:edits]      # => [{
    #                       #      start_offset: 3, end_offset: 4,
    #                       #      before: "go", after: "goes",
    #                       #      label: "$REPLACE_goes", confidence: 0.98 }]
    class Corrector
      # Raised when the model directory has no loadable grammar model.
      class ModelUnavailable < StandardError; end

      # Iterative decode rounds (the measured CoNLL-14 protocol uses 4).
      DEFAULT_ROUNDS = 4

      # Token pattern: words (letters, digits, apostrophes, hyphens) and
      # the punctuation the tagger was trained on as separate tokens.
      TOKEN = /[[:word:]'-]+|[.,!?;:()"\/]/

      # Sentence-final token.
      SENTENCE_END = /\A[.!?]+\z/

      attr_reader :language, :rounds

      # Default model location in the gem cache: the artifact's shipped
      # files live under <cache>/grammar/<language>.
      #
      # @param language [String] language code
      # @return [String]
      def self.default_model_dir(language)
        File.join(Kotoshu::Paths.cache_path, "grammar", language.to_s)
      end

      # Resolve the model directory for a language: the explicit
      # +model_dir+ when given, otherwise the gem cache location. Raises
      # {ModelUnavailable} when the directory carries no model files.
      #
      # @param language [String] language code
      # @param model_dir [String, nil] explicit model directory
      # @return [String]
      def self.model_dir_for(language, model_dir: nil)
        dir = model_dir || default_model_dir(language)
        present = File.file?(File.join(dir, "gec-tagger.int8.onnx")) &&
          File.file?(File.join(dir, "labels.json"))
        unless present
          raise ModelUnavailable,
                "no grammar model for #{language} at #{dir} " \
                "(expected gec-tagger.int8.onnx and labels.json)"
        end

        dir
      end

      # @param language [String] language code
      # @param model_dir [String, nil] model directory; defaults to
      #   the gem cache location for the language
      # @param rounds [Integer] decode rounds
      # @param min_confidence [Float, nil] confidence floor; nil defers
      #   to the artifact's serving.json calibration
      # @param decoder [GectorDecoder, nil] a pre-built decoder (the
      #   model directory is then not read)
      def initialize(language: "en", model_dir: nil, rounds: DEFAULT_ROUNDS,
                     min_confidence: nil, decoder: nil)
        @language = language.to_s
        @model_dir = model_dir
        @rounds = rounds
        @min_confidence = min_confidence
        @decoder = decoder
      end

      # The model directory in force (resolved and validated lazily).
      def model_dir
        @resolved_model_dir ||= self.class.model_dir_for(@language, model_dir: @model_dir)
      end

      # The decoder in force (built lazily from the model directory).
      def decoder
        @decoder ||= GectorDecoder.new(tagger: Tagger.from_dir(model_dir),
                                       rounds: @rounds,
                                       min_confidence: @min_confidence)
      end

      # Correct +text+ sentence by sentence.
      #
      # @param text [String]
      # @return [Hash] { text:, corrected:, edits: [ { start_offset:,
      #   end_offset:, before:, after:, label:, confidence: } ] }.
      #   Offsets are character offsets into +text+; +end_offset+ is
      #   inclusive and is +start_offset+ - 1 for a pure insertion.
      #   +label+ / +confidence+ come from the decoder's edit trace
      #   (nil when no single applied edit accounts for the span).
      def correct(text)
        text = text.to_s
        return { text: text, corrected: text, edits: [] } if text.empty?

        out = +""
        edits = []
        cursor = 0
        self.class.sentences(text).each do |tokens|
          out << text[cursor...tokens.first[:start]]
          cursor = correct_sentence(text, tokens, out, edits)
        end
        out << text[cursor..]
        { text: text, corrected: out, edits: edits }
      end

      # Sentence token lists with character spans. Public for reuse by
      # the CLI and server surfaces.
      #
      # @param text [String]
      # @return [Array<Array<Hash>>] each sentence is a list of
      #   { word:, start:, end: } tokens
      def self.sentences(text)
        result = []
        current = []
        offset = 0
        text.scan(TOKEN) do
          match = Regexp.last_match
          gap = text[offset...match.begin(0)]
          if current.any? && gap.include?("\n")
            result << current
            current = []
          end
          current << { word: match[0], start: match.begin(0), end: match.end(0) - 1 }
          if SENTENCE_END.match?(match[0])
            result << current
            current = []
          end
          offset = match.end(0)
        end
        result << current if current.any?
        result
      end

      private

      # Decode one sentence, append its text to +out+, record edits, and
      # return the index just past the sentence's last token.
      def correct_sentence(text, tokens, out, edits)
        words = tokens.map { |t| t[:word] }
        result = decoder.correct(words)
        corrected = result[:corrected]
        applied = result[:applied] || []
        ops = self.class.align(words, corrected)
        cursor = tokens.first[:start]
        ops.each do |op|
          i1 = op[:i1]
          i2 = op[:i2]
          out << (i1.zero? ? "" : text[tokens[i1 - 1][:end] + 1...tokens[i1][:start]])
          if op[:kind] == :equal
            (i1...i2).each do |i|
              out << text[tokens[i - 1][:end] + 1...tokens[i][:start]] if i > i1
              out << tokens[i][:word]
            end
          else
            after = corrected[op[:j1]...op[:j2]]
            out << after.join(" ")
            edits << edit_for(tokens, i1, i2, words, after, applied)
          end
          cursor = tokens[i2 - 1][:end] + 1 if i2 > i1
        end
        cursor
      end

      def edit_for(tokens, i1, i2, words, after, applied)
        start_offset = i1 < tokens.length ? tokens[i1][:start] : tokens.last[:end] + 1
        end_offset = i2 > i1 ? tokens[i2 - 1][:end] : start_offset - 1
        before = words[i1...i2]
        label, confidence = match_applied(before, after, applied)
        { start_offset: start_offset, end_offset: end_offset,
          before: before.join(" "), after: after.join(" "),
          label: label, confidence: confidence }
      end

      def match_applied(before, after, applied)
        candidates = applied.select do |a|
          next false unless a[:after].is_a?(Array)

          if a[:after].empty?
            before.include?(a[:before]) && after.empty?
          else
            a[:after].all? { |t| after.include?(t) } &&
              (before.include?(a[:before]) || !a[:label].start_with?("$REPLACE_"))
          end
        end
        best = candidates.max_by { |a| a[:confidence].to_f }
        best ? [best[:label], best[:confidence]] : [nil, nil]
      end

      # Word-level alignment: a list of ops { kind:, i1:, i2:, j1:, j2: }
      # over original tokens (i) and corrected tokens (j).
      def self.align(words, corrected)
        n = words.length
        m = corrected.length
        dp = Array.new(n + 1) { Array.new(m + 1, 0) }
        (n - 1).downto(0) do |i|
          (m - 1).downto(0) do |j|
            dp[i][j] = if words[i] == corrected[j]
                         dp[i + 1][j + 1] + 1
                       else
                         [dp[i + 1][j], dp[i][j + 1]].max
                       end
          end
        end
        ops = []
        i = 0
        j = 0
        while i < n || j < m
          if i < n && j < m && words[i] == corrected[j]
            i1 = i
            j1 = j
            while i < n && j < m && words[i] == corrected[j]
              i += 1
              j += 1
            end
            ops << { kind: :equal, i1: i1, i2: i, j1: j1, j2: j }
          else
            i1 = i
            j1 = j
            while i < n || j < m
              break if i < n && j < m && words[i] == corrected[j]

              if i < n && (j >= m || dp[i + 1][j] >= dp[i][j + 1])
                i += 1
              else
                j += 1
              end
            end
            ops << { kind: :replace, i1: i1, i2: i, j1: j1, j2: j }
          end
        end
        ops
      end
    end
  end
end
