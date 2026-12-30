# frozen_string_literal: true

require "yeptris"

module Kotoshu
  module Grammar
    # The neural detection half of the hybrid grammar checker
    # (TODO.grammar/9): a closed-class tagger that runs LOCALLY through
    # onnxruntime — nothing leaves the machine.
    #
    # The tagger detects WHICH token is wrong and NAMES the error
    # class; the concrete fix is generated deterministically from the
    # class (morphology and closed replacement sets) — the open-vocab
    # replacement problem is deliberately not in the model.
    #
    # The model directory carries: gec-tagger.int8.onnx, labels.json
    # (the trained id->label map — do not rebuild it), vocab.json,
    # merges.txt (distilroberta byte-level BPE).
    #
    # @example
    #   tagger = Grammar::Tagger.from_dir("/path/to/model-dir")
    #   tagger.detect("They was late".split)
    #   # => [{ index: 1, label: "$AGREEMENT_WAS_WERE" }]
    #   tagger.fix_for("$AGREEMENT_WAS_WERE", "was") # => ["were"]
    class Tagger
      class ModelUnavailable < StandardError; end

      CLASS_MESSAGES = {
        "$AGREEMENT_3SG" => "Subject-verb agreement",
        "$AGREEMENT_WAS_WERE" => "was/were agreement",
        "$AGREEMENT_MODAL_OF" => "Use 'have' after a modal",
        "$CAPITALIZATION" => "Capitalization",
        "$ARTICLE" => "Article (a/an)",
        "$DETERMINER_NUMBER" => "Determiner number (this/these)",
        "$SPELLING" => "Possible spelling error"
      }.freeze

      attr_reader :labels, :model, :tokenizer

      # Per-model serving calibration from the artifact's serving.json
      # (issues #292, #462): { "min_confidence" => 0.7, "label_thresholds" =>
      # { "$REPLACE_foo" => 0.5 } } and friends. Empty when the artifact
      # carries no calibration.
      attr_accessor :serving_config

      # The sentence-level accept head loaded from the artifact's
      # accept_head.json when serving.json enables it (issues #459,
      # #477); nil otherwise.
      attr_accessor :accept_head

      # @param model_path [String] int8 ONNX tagger
      # @param labels_path [String] labels.json shipped with the model
      # @param vocab_path [String] distilroberta vocab.json (roberta layout)
      # @param merges_path [String] distilroberta merges.txt (roberta layout)
      # @param pieces_path [String] pieces.json (deberta spm layout)
      # @param charsmap_path [String] charsmap.json (deberta spm layout)
      # @param session_options [Hash] forwarded to OnnxRuntime::Model.new
      #   (e.g. intra_op_num_threads for sharded decode)
      def initialize(model_path:, labels_path:, vocab_path: nil, merges_path: nil,
                     pieces_path: nil, charsmap_path: nil, prefix_space: false,
                     session_options: {})
        require "onnxruntime"
        @model = OnnxRuntime::Model.new(model_path, **session_options)
        @labels = Yeptris::JSON.load(File.read(labels_path))
        @serving_config = {}
        @accept_head = nil
        @tokenizer =
          if pieces_path
            SpmBpe.new(pieces_path, charsmap_path)
          else
            ByteBpe.new(vocab_path, merges_path, prefix_space: prefix_space)
          end
      end

      # Load from a model directory laid out as from_dir expects.
      # A `prefix_space` marker file selects space-prefixed word
      # encoding (v8-era en models); its absence keeps the bare-word
      # v1 encoding.
      #
      # @param dir [String]
      # @return [Tagger]
      # The artifact's serving.json calibration (issues #292, #462):
      # per-model serving defaults such as min_confidence and
      # label_thresholds. Empty hash when absent.
      def self.load_serving_config(dir)
        path = File.join(dir, "serving.json")
        File.exist?(path) ? Yeptris::JSON.load(File.read(path)) : {}
      end

      def self.from_dir(dir, session_options: {})
        prefix_space = File.exist?(File.join(dir, "prefix_space"))
        pieces = File.join(dir, "pieces.json")
        serving = load_serving_config(dir)
        t = if File.exist?(pieces)
              new(
                model_path: File.join(dir, "gec-tagger.int8.onnx"),
                labels_path: File.join(dir, "labels.json"),
                pieces_path: pieces,
                charsmap_path: File.join(dir, "charsmap.json"),
                session_options: session_options
              )
            else
              new(
                model_path: File.join(dir, "gec-tagger.int8.onnx"),
                labels_path: File.join(dir, "labels.json"),
                vocab_path: File.join(dir, "vocab.json"),
                merges_path: File.join(dir, "merges.txt"),
                prefix_space: prefix_space,
                session_options: session_options
              )
            end
        t.serving_config = serving
        t.accept_head = AcceptHead.load(dir, serving["accept_head"])
        t
      end

      # Detect error classes per word.
      #
      # @param words [Array<String>] the sentence's words
      # @return [Array<Hash>] [{ index:, label: }] for non-$KEEP words
      def detect(words)
        logits, align = forward_logits(words)
        per_word = {}
        align.each_with_index do |word_index, pos|
          next if word_index.nil?
          next if per_word.key?(word_index)

          per_word[word_index] = argmax(logits[pos])
        end
        per_word.filter_map do |index, label_id|
          label = @labels[label_id.to_s]
          next if label.nil? || label == "$KEEP"

          { index: index, label: label }
        end
      end

      # Per-word label distributions from one forward pass: the top-k
      # non-$KEEP labels with their softmax probabilities plus the
      # $KEEP probability. Feeds the decoder's n-best path without
      # extra tagger passes.
      #
      # @param words [Array<String>] the sentence's words
      # @param top_k [Integer] non-$KEEP labels kept per word
      # @return [Array<Hash>] [{ index:, top: [{label:, confidence:}],
      #   keep_confidence: }] — words beyond the model's position window
      #   are omitted
      def label_distributions(words, top_k: 3)
        # roberta learned positions cap at 514 incl BOS/EOS; beyond the
        # window ORT returns short logits (see GectorDecoder)
        logits, align = forward_logits(words, max_tokens: 512)
        keep_id = @labels.key("$KEEP")&.to_i
        per_word = {}
        align.each_with_index do |word_index, pos|
          next if word_index.nil?
          next if per_word.key?(word_index)

          row = logits[pos]
          next if row.nil?

          per_word[word_index] = top_distribution(row, keep_id, top_k)
        end
        per_word.map do |index, summary|
          { index: index, top: summary[:top],
            keep_confidence: summary[:keep_confidence] }
        end
      end

      # Deterministic fix candidates for a detected class.
      #
      # @param label [String] the error class
      # @param word [String] the flagged token
      # @return [Array<String>] replacement candidates
      def fix_for(label, word)
        case label
        when "$AGREEMENT_3SG"
          [Morphology.inflect_3sg(word), Morphology.uninflect_3sg(word)].uniq
        when "$AGREEMENT_WAS_WERE"
          word.casecmp("was").zero? ? ["were"] : ["was"]
        when "$AGREEMENT_MODAL_OF"
          ["have"]
        when "$CAPITALIZATION"
          [word.capitalize]
        when "$ARTICLE"
          word.casecmp("a").zero? ? ["an"] : ["a"]
        when "$DETERMINER_NUMBER"
          word.casecmp("this").zero? ? ["these"] : ["this"]
        else
          []
        end
      end

      # The human message for a class.
      #
      # @param label [String]
      # @return [String]
      def message_for(label)
        CLASS_MESSAGES.fetch(label, "Grammar")
      end

      private

      # Braces are load-bearing: the gem's Model#predict takes **run_options,
      # and a brace-less trailing hash is captured as keywords, not input_feed.
      def forward_logits(words, max_tokens: nil)
        ids = @tokenizer.encode_words(words)
        align = @tokenizer.alignment(words)
        if max_tokens && @tokenizer.is_a?(ByteBpe) && ids.length > max_tokens
          ids = ids.take(max_tokens)
          align = align.take(max_tokens)
        end
        logits = @model.predict({
                                  "input_ids" => [ids],
                                  "attention_mask" => [@tokenizer.mask_for(ids)]
                                })["logits"][0]
        [logits, align]
      end

      def top_distribution(row, keep_id, top_k)
        max = row.max
        exps = row.map { |value| Math.exp(value - max) }
        sum = exps.sum
        top = []
        exps.each_with_index do |mass, id|
          next if id == keep_id

          insert_top(top, [mass / sum, id], top_k)
        end
        entries = top.filter_map do |confidence, id|
          label = @labels[id.to_s]
          label && { label: label, confidence: confidence }
        end
        { top: entries, keep_confidence: keep_id ? exps[keep_id] / sum : 0.0 }
      end

      def insert_top(list, entry, limit)
        return if limit <= 0

        slot = list.index { |confidence, _| confidence < entry[0] } || list.length
        list.insert(slot, entry)
        list.pop if list.length > limit
      end

      def argmax(row)
        row.each_with_index.max_by { |value, _| value }[1]
      end
    end
  end
end
