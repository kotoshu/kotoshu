# frozen_string_literal: true

require "spec_helper"
require "kotoshu/grammar"

RSpec.describe Kotoshu::Grammar::GectorDecoder do
  subject(:decoder) do
    described_class.new(tagger: Struct.new(:labels, :serving_config).new({}, {}), label_thresholds: label_thresholds)
  end

  let(:label_thresholds) { { "$REPLACE_into" => 0.5 } }

  # Scripted tagger subclass: feeds fixed per-round findings so the
  # application semantics of #correct are tested in isolation from ONNX.
  let(:scripted_decoder) do
    Class.new(described_class) do
      attr_accessor :script

      def detect_with_confidence(_words)
        step = @script.shift || []
        step.map { |f| f.key?(:confidence) ? f : f.merge(confidence: 1.0) }
      end
    end
  end

  describe "#threshold_for" do
    it "uses the tuned floor for a listed label" do
      expect(decoder.threshold_for("$REPLACE_into")).to eq(0.5)
    end

    it "falls back to min_confidence for unlisted labels" do
      expect(decoder.threshold_for("$APPEND_the")).to eq(0.0)
    end

    it "honors a raised min_confidence" do
      decoder = described_class.new(
        tagger: Struct.new(:labels, :serving_config).new({}, {}),
        min_confidence: 0.2, label_thresholds: { "$REPLACE_into" => 0.5 }
      )
      expect(decoder.threshold_for("$APPEND_the")).to eq(0.2)
      expect(decoder.threshold_for("$REPLACE_into")).to eq(0.5)
    end
  end

  def decoder_for(rounds_script)
    d = scripted_decoder.new(tagger: Struct.new(:labels, :serving_config).new({}, {}), rounds: rounds_script.length)
    d.script = rounds_script
    d
  end

  describe "#correct application semantics" do
    it "lands two appends from one round at their original positions" do
      d = decoder_for([[{ index: 0, label: "$APPEND_b" }, { index: 1, label: "$APPEND_d" }]])
      expect(d.correct(%w[a c])[:corrected]).to eq(%w[a b c d])
    end

    it "keeps a later REPLACE valid when an earlier DELETE shifts tokens" do
      d = decoder_for([[{ index: 0, label: "$DELETE" }, { index: 2, label: "$REPLACE_x" }]])
      expect(d.correct(%w[p q r])[:corrected]).to eq(%w[q x])
    end

    it "applies multiple DELETEs from one round without index drift" do
      d = decoder_for([[{ index: 0, label: "$DELETE" }, { index: 2, label: "$DELETE" }]])
      expect(d.correct(%w[a b c d])[:corrected]).to eq(%w[b d])
    end

    it "handles MERGE and REPLACE in the same round right-to-left" do
      d = decoder_for([[{ index: 1, label: "$MERGE_xy" }, { index: 3, label: "$REPLACE_z" }]])
      expect(d.correct(%w[a b c d])[:corrected]).to eq(%w[a xy z])
    end

    it "lets a MERGE consume the $DELETE the extractor pairs it with" do
      d = decoder_for([[{ index: 0, label: "$MERGE_xy" }, { index: 1, label: "$DELETE" }]])
      expect(d.correct(%w[a b c])[:corrected]).to eq(%w[xy c])
    end

    it "still applies a $DELETE that no MERGE consumes" do
      d = decoder_for([[{ index: 0, label: "$MERGE_xy" }, { index: 2, label: "$DELETE" }]])
      expect(d.correct(%w[a b c d])[:corrected]).to eq(%w[xy d])
    end

    it "does not re-apply the same finding within a round" do
      d = decoder_for([[{ index: 0, label: "$APPEND_b" }]])
      expect(d.correct(%w[a])[:corrected]).to eq(%w[a b])
    end

    it "skips findings below the label threshold" do
      d = scripted_decoder.new(tagger: Struct.new(:labels, :serving_config).new({}, {}), rounds: 1,
                               label_thresholds: { "$REPLACE_z" => 0.9 })
      d.script = [[{ index: 0, label: "$REPLACE_z", confidence: 0.5 }]]
      expect(d.correct(%w[a])[:corrected]).to eq(%w[a])
    end
  end

  describe "#correct_batch" do
    # Token ids: "z" -> 2 ($KEEP); every other word -> 1 ($REPLACE_z).
    # Padding (0) gets an all-zero row and is masked; alignment has nil
    # at CLS/SEP so the padded positions are never read.
    let(:batch_tokenizer) do
      Struct.new(:unused) do
        def encode_words(words)
          [1] + words.map { |w| w == "z" ? 2 : 1 } + [2]
        end

        def alignment(words)
          [nil] + words.each_index.to_a + [nil]
        end

        def mask_for(ids)
          ids.map { 1 }
        end
      end.new(nil)
    end
    let(:batch_labels) { { "0" => "$KEEP", "1" => "$REPLACE_z", "2" => "$KEEP" } }
    let(:batch_model) do
      Struct.new(:calls) do
        def row_for(id)
          return [0.0, 3.0, 0.0] if id == 1
          return [4.0, 0.0, 0.0] if id == 2

          [0.0, 0.0, 0.0]
        end

        def predict(feed)
          ids = feed["input_ids"].first.is_a?(Array) ? feed["input_ids"] : [feed["input_ids"]]
          mask = feed["attention_mask"].first.is_a?(Array) ? feed["attention_mask"] : [feed["attention_mask"]]
          calls << [ids.map(&:length), mask.map(&:sum)]
          { "logits" => ids.map { |seq| seq.map { |id| row_for(id) } } }
        end
      end.new([])
    end
    let(:batch_tagger) do
      Struct.new(:labels, :serving_config, :tokenizer, :model)
        .new(batch_labels, {}, batch_tokenizer, batch_model)
    end

    it "matches #correct per sentence and pads the batch" do
      decoder = described_class.new(tagger: batch_tagger, rounds: 3,
                                    min_confidence: 0.0)
      sentences = [%w[a b], %w[z], %w[c d e]]
      batched = decoder.correct_batch(sentences)
      expect(batched).to eq(sentences.map { |s| decoder.correct(s) })
      # first round carries all three; converged sentences drop out
      expect(batch_model.calls.first).to eq([[5, 5, 5], [4, 3, 5]])
      expect(batch_model.calls.first[0]).to eq([5, 5, 5]) # padded to max len
    end

    it "returns an empty array for an empty input" do
      decoder = described_class.new(tagger: batch_tagger, rounds: 2)
      expect(decoder.correct_batch([])).to eq([])
    end

    it "applies the accept head per sentence like #correct" do
      names = Kotoshu::Grammar::AcceptHead::FEATURES
      weights = Array.new(names.length, 0.0)
      weights[names.index("n_edits")] = 5.0
      head = Kotoshu::Grammar::AcceptHead.new(
        features: names, weights: weights,
        means: Array.new(names.length, 0.0),
        scales: Array.new(names.length, 1.0),
        intercept: -6.0, threshold: 0.9
      )
      decoder = described_class.new(tagger: batch_tagger, rounds: 1,
                                    min_confidence: 0.0, accept_head: head)
      sentences = [%w[a b], %w[z]]
      expect(decoder.correct_batch(sentences))
        .to eq(sentences.map { |s| decoder.correct(s) })
      batched = decoder.correct_batch(sentences)
      expect(batched[0][:accepted]).to be(true)   # two edits: accepted
      expect(batched[1][:accepted]).to be(true)   # no edits: probability 1.0
    end
  end

  describe "detect_with_confidence softmax" do
    # Real tokenizer/model/label shapes via Structs: two words encode to
    # [CLS] word0 word1 [SEP]; three labels per position ($KEEP, x, y).
    let(:tokenizer_stub) do
      Struct.new(:unused) do
        def encode_words(words)
          [1] + Array.new(words.length) { |i| i + 2 } + [2]
        end

        def alignment(words)
          [nil] + words.each_index.to_a + [nil]
        end

        def mask_for(ids)
          ids.map { 1 }
        end
      end.new(nil)
    end

    let(:labels) { { "0" => "$KEEP", "1" => "$REPLACE_x", "2" => "$REPLACE_y" } }

    let(:rows) do
      [
        [0.0, 0.0, 0.0],  # [CLS]
        [0.0, 2.0, 1.0],  # word 0: $REPLACE_x best
        [0.0, 0.5, 1.5],  # word 1: $REPLACE_y best
        [0.0, 0.0, 0.0]   # [SEP]
      ]
    end

    let(:model_stub) do
      Struct.new(:rows) do
        def predict(_feed)
          { "logits" => [rows] }
        end
      end.new(rows)
    end

    let(:tagger) do
      Struct.new(:labels, :serving_config, :tokenizer, :model)
        .new(labels, {}, tokenizer_stub, model_stub)
    end

    it "computes softmax confidence over the full label row" do
      decoder = described_class.new(tagger: tagger, rounds: 1, min_confidence: 0.0)
      result = decoder.correct(%w[alpha beta])

      expect(result[:corrected]).to eq(%w[x y])
      expect(result[:applied].map { |f| f[:index] }).to eq([1, 0])
      expected = lambda do |row, id|
        max = row.max
        exps = row.map { |v| Math.exp(v - max) }
        (exps[id] / exps.sum).round(4)
      end
      word1 = result[:applied].find { |f| f[:index] == 1 }
      word0 = result[:applied].find { |f| f[:index] == 0 }
      expect(word0[:label]).to eq("$REPLACE_x")
      expect(word0[:confidence]).to eq(expected.call(rows[1], 1))
      expect(word0[:keep_confidence]).to eq(expected.call(rows[1], 0))
      expect(word1[:label]).to eq("$REPLACE_y")
      expect(word1[:confidence]).to eq(expected.call(rows[2], 2))
      expect(word1[:keep_confidence]).to eq(expected.call(rows[2], 0))
      expect(word0[:second_confidence]).to eq(expected.call(rows[1], 2))
      expect(word1[:second_confidence]).to eq(expected.call(rows[2], 1))
    end
  end

  describe "#correct edit trace" do
    it "records round, before/after tokens and second confidence per edit" do
      d = decoder_for([
                        [{ index: 0, label: "$REPLACE_z", confidence: 0.8,
                           keep_confidence: 0.1, second_confidence: 0.07 }],
                        [{ index: 0, label: "$APPEND_q", confidence: 0.6,
                           keep_confidence: 0.2, second_confidence: 0.19 }]
                      ])
      result = d.correct(%w[a])
      expect(result[:corrected]).to eq(%w[z q])
      first, second = result[:applied]
      expect(first).to include(round: 1, index: 0, before: "a", after: ["z"],
                               second_confidence: 0.07)
      expect(second).to include(round: 2, index: 0, before: "z", after: ["q"],
                                second_confidence: 0.19)
    end

    it "derives after tokens for transforms and merges" do
      d = decoder_for([
                        [{ index: 0, label: "$TRANSFORM_CASE_CAPITALIZE", confidence: 0.9 },
                         { index: 1, label: "$MERGE_foobar", confidence: 0.9 }]
                      ])
      result = d.correct(%w[hello foo bar])
      expect(result[:corrected]).to eq(%w[Hello foobar])
      applied = result[:applied].sort_by { |f| f[:index] }
      expect(applied[0][:after]).to eq(["Hello"])
      expect(applied[1][:after]).to eq(["foobar"])
    end
  end

  describe "accept head integration" do
    def tagger_with(serving_config: {}, accept_head: nil)
      tagger = Kotoshu::Grammar::Tagger.allocate
      tagger.serving_config = serving_config
      tagger.accept_head = accept_head
      tagger
    end

    def accept_head(weight:, intercept:, threshold:)
      names = Kotoshu::Grammar::AcceptHead::FEATURES
      weights = Array.new(names.length, 0.0)
      weights[names.index("n_edits")] = weight
      Kotoshu::Grammar::AcceptHead.new(
        features: names, weights: weights,
        means: Array.new(names.length, 0.0),
        scales: Array.new(names.length, 1.0),
        intercept: intercept, threshold: threshold
      )
    end

    def scripted_with(tagger:, script:, **options)
      d = scripted_decoder.new(tagger: tagger, rounds: script.length, **options)
      d.script = script
      d
    end

    it "leaves the default result untouched when no head is configured" do
      d = scripted_with(tagger: tagger_with, script: [[{ index: 0, label: "$REPLACE_z" }]])
      result = d.correct(%w[a])
      expect(d.accept_head).to be_nil
      expect(result).to eq(corrected: %w[z],
                           applied: [{ round: 1, index: 0, label: "$REPLACE_z",
                                       confidence: 1.0, keep_confidence: nil,
                                       second_confidence: nil, before: "a",
                                       after: ["z"] }])
    end

    it "defers to serving.json when the tagger carries a loaded head" do
      head = accept_head(weight: 0.0, intercept: -10.0, threshold: 0.25)
      tagger = tagger_with(
        serving_config: { "accept_head" => { "enabled" => true, "threshold" => 0.25 } },
        accept_head: head
      )
      d = scripted_with(tagger: tagger, script: [[{ index: 0, label: "$REPLACE_z" }]])
      expect(d.accept_head).to equal(head)
      result = d.correct(%w[a])
      expect(result[:accepted]).to be(false)
      expect(result[:corrected]).to eq(%w[a])
      expect(result[:applied].map { |f| f[:label] }).to eq(["$REPLACE_z"])
      expect(result[:accept_probability]).to be_within(1e-6).of(1.0 / (1.0 + Math.exp(10)))
    end

    it "keeps the edits when the head accepts" do
      head = accept_head(weight: 0.0, intercept: 10.0, threshold: 0.25)
      tagger = tagger_with(
        serving_config: { "accept_head" => { "enabled" => true, "threshold" => 0.25 } },
        accept_head: head
      )
      d = scripted_with(tagger: tagger, script: [[{ index: 0, label: "$REPLACE_z" }]])
      result = d.correct(%w[a])
      expect(result[:accepted]).to be(true)
      expect(result[:corrected]).to eq(%w[z])
    end

    it "scores the extracted features through the head" do
      # raw = 5 * n_edits - 6: one edit -> p 0.269 (reject at 0.9),
      # two edits -> p 0.982 (accept).
      head = accept_head(weight: 5.0, intercept: -6.0, threshold: 0.9)
      one = scripted_with(
        tagger: tagger_with(accept_head: head),
        script: [[{ index: 0, label: "$REPLACE_z" }]],
        accept_head: head
      )
      expect(one.correct(%w[a])[:corrected]).to eq(%w[a])

      two = scripted_with(
        tagger: tagger_with(accept_head: head),
        script: [[{ index: 0, label: "$REPLACE_z" },
                  { index: 1, label: "$REPLACE_y" }]],
        accept_head: head
      )
      result = two.correct(%w[a b])
      expect(result[:accepted]).to be(true)
      expect(result[:corrected]).to eq(%w[z y])
    end

    it "accepts an explicit AcceptHead even without serving config" do
      head = accept_head(weight: 0.0, intercept: -10.0, threshold: 0.25)
      d = scripted_with(tagger: tagger_with, script: [[{ index: 0, label: "$REPLACE_z" }]],
                        accept_head: head)
      expect(d.accept_head).to equal(head)
      expect(d.correct(%w[a])[:accepted]).to be(false)
    end

    it "lets accept_head: false override an enabled serving config" do
      head = accept_head(weight: 0.0, intercept: -10.0, threshold: 0.25)
      tagger = tagger_with(
        serving_config: { "accept_head" => { "enabled" => true, "threshold" => 0.25 } },
        accept_head: head
      )
      d = scripted_with(tagger: tagger, script: [[{ index: 0, label: "$REPLACE_z" }]],
                        accept_head: false)
      expect(d.accept_head).to be_nil
      result = d.correct(%w[a])
      expect(result[:corrected]).to eq(%w[z])
      expect(result).not_to have_key(:accepted)
    end

    it "raises when serving.json enables a head the tagger did not load" do
      tagger = tagger_with(
        serving_config: { "accept_head" => { "enabled" => true, "threshold" => 0.25 } }
      )
      expect { described_class.new(tagger: tagger) }
        .to raise_error(ArgumentError, /no accept head weights/)
    end

    it "accepts a sentence with no edits (probability 1.0)" do
      head = accept_head(weight: 0.0, intercept: -10.0, threshold: 0.25)
      d = scripted_with(tagger: tagger_with(accept_head: head), script: [[]],
                        accept_head: head)
      result = d.correct(%w[a b])
      expect(result[:accepted]).to be(true)
      expect(result[:accept_probability]).to eq(1.0)
      expect(result[:corrected]).to eq(%w[a b])
    end
  end

  describe "n-best rescoring" do
    let(:candidates) do
      [
        { kind: "baseline", tokens: %w[a b], delta_channel: 0.0 },
        { kind: "flip_keep", tokens: %w[a c], delta_channel: 0.4 },
        { kind: "flip_label", tokens: %w[a d], delta_channel: -0.2 }
      ]
    end

    let(:low_conf_script) do
      [
        [{ index: 1, top: [{ label: "$REPLACE_were", confidence: 0.4 }],
           keep_confidence: 0.3 }],
        []
      ]
    end
    let(:tagger_stub) do
      tagger = Kotoshu::Grammar::Tagger.allocate
      tagger.serving_config = {}
      tagger
    end
    # Feeds fixed per-round label distributions; #detect_with_confidence is
    # derived from the same script so #correct and #correct_nbest can be
    # compared on identical input.
    let(:distribution_decoder_class) do
      Class.new(described_class) do
        attr_accessor :dist_script

        def detect_distributions(_words, _top_k)
          @dist_script.shift || []
        end

        def detect_with_confidence(_words)
          (@dist_script.shift || []).filter_map do |d|
            best = d[:top].first
            next if best.nil? || d[:keep_confidence] >= best[:confidence]

            { index: d[:index], label: best[:label],
              confidence: best[:confidence].round(4),
              keep_confidence: d[:keep_confidence].round(4) }
          end
        end
      end
    end

    it "selects the highest channel delta when no scorer is given" do
      expect(decoder.select_nbest(%w[a b], candidates))
        .to eq(candidates[1])
    end

    it "keeps the earlier candidate on a channel tie (baseline first)" do
      tied = [
        { kind: "baseline", tokens: %w[a b], delta_channel: 0.5 },
        { kind: "flip_keep", tokens: %w[a c], delta_channel: 0.5 }
      ]
      expect(decoder.select_nbest(%w[a b], tied)).to eq(tied[0])
    end

    it "adds alpha * scorer margin to delta_channel" do
      seen = []
      scorer = lambda do |words, candidate|
        seen << [words, candidate[:kind]]
        candidate[:kind] == "flip_label" ? 1.0 : 0.0
      end
      expect(decoder.select_nbest(%w[a b], candidates, scorer: scorer, alpha: 0.7))
        .to eq(candidates[2])
      # at alpha 0.5 the flip_label total (-0.2 + 0.5) is below flip_keep's 0.4
      expect(decoder.select_nbest(%w[a b], candidates, scorer: scorer, alpha: 0.5))
        .to eq(candidates[1])
      expect(seen.map(&:first).uniq).to eq([%w[a b]])
    end

    def low_conf_decoder(**options)
      d = distribution_decoder_class.new(tagger: tagger_stub, rounds: 1,
                                         min_confidence: options.delete(:min_confidence) || 0.2)
      d.dist_script = low_conf_script.map(&:dup)
      d
    end

    it "channel-only rescoring picks a positive-delta flip over the baseline" do
      result = low_conf_decoder.rescore_nbest(%w[They was late], top_k: 3,
                                                                 gray_floor: 2.0, max_promote: 0)
      baseline = result[:candidates].find { |c| c[:kind] == "baseline" }
      flipped = result[:candidates].find { |c| c[:tokens] == %w[They was late] }
      expect(flipped).not_to be_nil
      expect(flipped[:delta_channel]).to be_within(1e-4).of(Math.log(0.6 / 0.4))
      expect(baseline[:tokens]).to eq(%w[They were late])
      expect(result[:selected]).to eq(flipped)
      expect(result[:corrected]).to eq(%w[They was late])
      expect(result[:baseline]).to eq(%w[They were late])
    end

    it "returns the baseline when every alternative has negative channel delta" do
      d = distribution_decoder_class.new(tagger: tagger_stub, rounds: 1,
                                         min_confidence: 0.5)
      d.dist_script = [
        [{ index: 1, top: [{ label: "$REPLACE_were", confidence: 0.7 }],
           keep_confidence: 0.2 }],
        []
      ]
      result = d.rescore_nbest(%w[They was late], top_k: 3, gray_floor: 2.0,
                                                  max_promote: 0)
      expect(result[:selected][:kind]).to eq("baseline")
      expect(result[:corrected]).to eq(%w[They were late])
    end

    it "lets a scorer hook re-rank the candidates" do
      d = low_conf_decoder
      scorer = ->(_words, candidate) { candidate[:kind] == "baseline" ? 1.0 : 0.0 }
      result = d.rescore_nbest(%w[They was late], scorer: scorer, alpha: 1.0,
                                                  top_k: 3, gray_floor: 2.0,
                                                  max_promote: 0)
      expect(result[:selected][:kind]).to eq("baseline")
      expect(result[:corrected]).to eq(%w[They were late])
    end

    it "leaves #correct_nbest unchanged" do
      result = low_conf_decoder.correct_nbest(%w[They was late], top_k: 3,
                                                                 gray_floor: 2.0, max_promote: 0)
      expect(result.keys).to contain_exactly(:baseline, :candidates, :rounds_executed)
    end
  end

  describe "margin gate" do
    it "fires an edit whose confidence clears margin * p(KEEP)" do
      d = scripted_decoder.new(tagger: Struct.new(:labels, :serving_config).new({}, {}), rounds: 1, margin: 0.5)
      d.script = [[{ index: 0, label: "$REPLACE_z", confidence: 0.3, keep_confidence: 0.5 }]]
      expect(d.correct(%w[a])[:corrected]).to eq(%w[z])
    end

    it "skips an edit below margin * p(KEEP) even at min_confidence 0" do
      d = scripted_decoder.new(tagger: Struct.new(:labels, :serving_config).new({}, {}), rounds: 1, margin: 0.5)
      d.script = [[{ index: 0, label: "$REPLACE_z", confidence: 0.24, keep_confidence: 0.5 }]]
      expect(d.correct(%w[a])[:corrected]).to eq(%w[a])
    end

    it "ignores the gate entirely when margin is nil" do
      d = scripted_decoder.new(tagger: Struct.new(:labels, :serving_config).new({}, {}), rounds: 1, margin: nil)
      d.script = [[{ index: 0, label: "$REPLACE_z", confidence: 0.01, keep_confidence: 0.99 }]]
      expect(d.correct(%w[a])[:corrected]).to eq(%w[z])
    end
  end

  describe "#correct_nbest" do
    # Feeds fixed per-round label distributions; #detect_with_confidence is
    # derived from the same script so #correct and #correct_nbest can be
    # compared on identical input.
    let(:distribution_decoder_class) do
      Class.new(described_class) do
        attr_accessor :dist_script

        def detect_distributions(_words, _top_k)
          @dist_script.shift || []
        end

        def detect_with_confidence(_words)
          (@dist_script.shift || []).filter_map do |d|
            best = d[:top].first
            next if best.nil? || d[:keep_confidence] >= best[:confidence]

            { index: d[:index], label: best[:label],
              confidence: best[:confidence].round(4),
              keep_confidence: d[:keep_confidence].round(4) }
          end
        end
      end
    end

    let(:tagger_stub) { Struct.new(:serving_config).new({}) }

    # Round 0 fires $REPLACE_were at 1 (alt $REPLACE_was2 at 0.2) and
    # leaves two promotable decisions ($REPLACE_We 0.1, $REPLACE_early 0.05);
    # round 1 fires $REPLACE_later at 2 (alt $REPLACE_latest 0.1);
    # round 2 converges.
    let(:script) do
      [
        [
          { index: 0, top: [{ label: "$REPLACE_We", confidence: 0.1 }],
            keep_confidence: 0.9 },
          { index: 1, top: [{ label: "$REPLACE_were", confidence: 0.7 },
                            { label: "$REPLACE_was2", confidence: 0.2 }],
            keep_confidence: 0.1 },
          { index: 2, top: [{ label: "$REPLACE_early", confidence: 0.05 }],
            keep_confidence: 0.95 }
        ],
        [
          { index: 0, top: [{ label: "$REPLACE_They2", confidence: 0.02 }],
            keep_confidence: 0.98 },
          { index: 1, top: [{ label: "$REPLACE_be", confidence: 0.02 }],
            keep_confidence: 0.98 },
          { index: 2, top: [{ label: "$REPLACE_later", confidence: 0.6 },
                            { label: "$REPLACE_latest", confidence: 0.1 }],
            keep_confidence: 0.2 }
        ],
        []
      ]
    end

    def nbest(script_steps, words: %w[They was late], **options)
      options = { top_k: 3, gray_floor: 0.05, max_promote: 2 }.merge(options)
      d = distribution_decoder_class.new(
        tagger: tagger_stub, rounds: options.delete(:rounds) || 4,
        min_confidence: options.delete(:min_confidence) || 0.5,
        margin: options.delete(:margin)
      )
      d.dist_script = script_steps.map(&:dup)
      d.correct_nbest(words, **options)
    end

    it "returns the same baseline as #correct" do
      correct_decoder = distribution_decoder_class.new(tagger: tagger_stub, rounds: 4,
                                                       min_confidence: 0.5)
      correct_decoder.dist_script = script.map(&:dup)
      expect(correct_decoder.correct(%w[They was late])[:corrected]).to eq(%w[They were later])
      expect(nbest(script)[:baseline]).to eq(%w[They were later])
    end

    it "emits unique candidates tagged with their kind" do
      result = nbest(script)
      tokens = result[:candidates].map { |c| c[:tokens] }
      expect(tokens.uniq.length).to eq(tokens.length)
      expect(result[:candidates].map { |c| c[:kind] }.uniq)
        .to include("baseline", "round_stop", "flip_keep", "flip_label", "promote")
      expect(result[:candidates].first[:kind]).to eq("baseline")
      expect(result[:rounds_executed]).to eq(3)
    end

    it "carries the later-round edit when an earlier edit is reverted" do
      result = nbest(script)
      reverted = result[:candidates].find { |c| c[:tokens] == %w[They was later] }
      expect(reverted).not_to be_nil
      expect(reverted[:kind]).to eq("flip_keep")
      expect(reverted[:delta_channel]).to be_within(1e-4).of(Math.log(0.3 / 0.7))
    end

    it "drops a later decision whose token the variant replaced" do
      result = nbest(script)
      early = result[:candidates].find { |c| c[:tokens] == %w[They were early] }
      expect(early).not_to be_nil
      expect(early[:kind]).to eq("promote")
      expect(early[:delta_channel]).to be_within(1e-4).of(Math.log(0.05))
    end

    it "swaps a fired edit for its runner-up label" do
      result = nbest(script)
      alt = result[:candidates].find { |c| c[:tokens] == %w[They was2 later] }
      expect(alt).not_to be_nil
      expect(alt[:kind]).to eq("flip_label")
      expect(alt[:delta_channel]).to be_within(1e-4).of(Math.log(0.2 / 0.7))
    end

    it "promotes a KEEP decision above the gray floor" do
      result = nbest(script)
      promoted = result[:candidates].find { |c| c[:tokens] == %w[We were later] }
      expect(promoted).not_to be_nil
      expect(promoted[:kind]).to eq("promote")
      expect(promoted[:delta_channel]).to be_within(1e-4).of(Math.log(0.1))
    end

    it "emits earlier round snapshots as round_stop candidates" do
      result = nbest(script)
      stop0 = result[:candidates].find { |c| c[:tokens] == %w[They was late] }
      stop1 = result[:candidates].find { |c| c[:tokens] == %w[They were late] }
      expect(stop0[:kind]).to eq("round_stop")
      expect(stop0[:rounds]).to eq(0)
      expect(stop0[:delta_channel]).to be_within(1e-4)
        .of(Math.log(0.3 / 0.7) + Math.log(0.4 / 0.6))
      expect(stop1[:kind]).to eq("round_stop")
      expect(stop1[:delta_channel]).to be_within(1e-4).of(Math.log(0.4 / 0.6))
    end

    it "applies the margin gate when tracing rounds" do
      dist = [[{ index: 1, top: [{ label: "$REPLACE_were", confidence: 0.3 }],
                 keep_confidence: 0.2 }]]
      fired = nbest(dist, rounds: 1, min_confidence: 0.0, margin: 1.0)
      expect(fired[:baseline]).to eq(%w[They were late])
      gated = nbest(dist, rounds: 1, min_confidence: 0.0, margin: 2.0)
      expect(gated[:baseline]).to eq(%w[They was late])
      promoted = gated[:candidates].find { |c| c[:tokens] == %w[They were late] }
      expect(promoted[:kind]).to eq("promote")
      expect(promoted[:delta_channel]).to be_within(1e-4).of(Math.log(0.3))
    end
  end
end
