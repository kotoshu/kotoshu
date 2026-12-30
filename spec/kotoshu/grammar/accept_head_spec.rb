# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "kotoshu/grammar"

RSpec.describe Kotoshu::Grammar::AcceptHead do
  let(:freq) do
    { "the" => 5.0, "a" => 4.0, "went" => 3.0, "home" => 2.5, "is" => 4.2 }
  end

  def edit(round: 1, index: 1, label: "$REPLACE_was", confidence: 0.8,
           keep_confidence: 0.1, second_confidence: 0.08, before: "is",
           after: ["was"])
    { round: round, index: index, label: label, confidence: confidence,
      keep_confidence: keep_confidence, second_confidence: second_confidence,
      before: before, after: after }
  end

  describe ".feature_vector" do
    it "returns the zero vector for an empty edit set" do
      fs = described_class.feature_vector(%w[the cat], [], freq)
      expect(fs.keys).to eq(described_class::FEATURES)
      expect(fs.values).to all(eq(0.0))
    end

    it "extracts edit-kind, confidence and frequency features" do
      src = %w[the cat is went home is]
      applied = [
        edit(round: 1, index: 1, label: "$REPLACE_the", confidence: 0.9,
             keep_confidence: 0.05, second_confidence: 0.03, before: "cat",
             after: ["the"]),
        edit(round: 2, index: 5, label: "$DELETE", confidence: 0.4,
             keep_confidence: 0.5, second_confidence: 0.45, before: "is",
             after: [])
      ]
      fs = described_class.feature_vector(src, applied, freq)

      expect(fs["n_edits"]).to eq(2.0)
      expect(fs["log_n_edits"]).to be_within(1e-12).of(Math.log(3))
      expect(fs["n_rounds"]).to eq(2.0)
      expect(fs["max_round"]).to eq(2.0)
      expect(fs["frac_round1"]).to eq(0.5)
      expect(fs["min_conf"]).to eq(0.4)
      expect(fs["mean_conf"]).to be_within(1e-12).of(0.65)
      expect(fs["max_conf"]).to eq(0.9)
      expect(fs["n_replace"]).to eq(1.0)
      expect(fs["n_delete"]).to eq(1.0)
      expect(fs["has_delete"]).to eq(1.0)
      expect(fs["has_append"]).to eq(0.0)
      expect(fs["n_conf_lt_03"]).to eq(0.0)
      expect(fs["n_conf_lt_05"]).to eq(1.0)
      expect(fs["n_conf_lt_07"]).to eq(1.0)
      expect(fs["n_tokens"]).to eq(6.0)
      expect(fs["edit_density"]).to be_within(1e-12).of(2.0 / 6)
      # cat is unseen; the/is are in the frequency table.
      expect(fs["unk_rate_source"]).to be_within(1e-12).of(1.0 / 6)
      # replace cat(unseen) -> the(5.0); delete is(4.2) -> 0.0
      expect(fs["mean_freq_before"]).to be_within(1e-12).of(2.1)
      expect(fs["min_freq_before"]).to eq(0.0)
      expect(fs["mean_freq_after"]).to be_within(1e-12).of(2.5)
      expect(fs["min_freq_after"]).to eq(0.0)
      expect(fs["n_freq_before_zero"]).to eq(1.0)
      expect(fs["n_freq_increased"]).to eq(1.0)
      expect(fs["mean_conf_replace"]).to eq(0.9)
      expect(fs["mean_conf_delete"]).to eq(0.4)
      expect(fs["mean_conf_append"]).to eq(0.0)
      expect(fs["mean_conf_gap"]).to be_within(1e-12).of(((0.9 - 0.03) + (0.4 - 0.45)) / 2)
      expect(fs["min_conf_gap"]).to be_within(1e-12).of(0.4 - 0.45)
      expect(fs["n_closed_edit"]).to eq(1.0)
      expect(fs["n_repeat_before_token"]).to eq(1.0)
      expect(fs["n_before_cap_midsent"]).to eq(0.0)
    end

    it "counts mid-sentence capitalized before tokens, case-only changes and punctuation appends" do
      src = %w[They Foo foo]
      applied = [
        edit(round: 1, index: 1, label: "$TRANSFORM_CASE_LOWER", confidence: 0.7,
             keep_confidence: 0.2, second_confidence: 0.1, before: "Foo",
             after: ["foo"]),
        edit(round: 1, index: 2, label: "$APPEND_,", confidence: 0.6,
             keep_confidence: 0.3, second_confidence: 0.1, before: "foo",
             after: [","])
      ]
      fs = described_class.feature_vector(src, applied, freq)

      expect(fs["n_transform_case"]).to eq(1.0)
      expect(fs["has_transform"]).to eq(1.0)
      expect(fs["n_before_cap_midsent"]).to eq(1.0)
      expect(fs["n_case_only_change"]).to eq(1.0)
      expect(fs["n_punct_edit"]).to eq(1.0)
      expect(fs["n_punct_append"]).to eq(1.0)
      expect(fs["n_word_append"]).to eq(0.0)
    end

    it "treats a nil frequency table as all-unseen" do
      fs = described_class.feature_vector(%w[hello world], [edit], nil)
      expect(fs["n_freq_before_zero"]).to eq(1.0)
      expect(fs["unk_rate_source"]).to eq(1.0)
    end
  end

  describe "#probability and #accept?" do
    def head(weights:, means: nil, scales: nil, intercept: 0.0, threshold: 0.5)
      names = described_class::FEATURES
      described_class.new(
        features: names,
        weights: weights,
        means: means || Array.new(names.length, 0.0),
        scales: scales || Array.new(names.length, 1.0),
        intercept: intercept,
        threshold: threshold
      )
    end

    it "scores 1.0 for a sentence with no edits" do
      h = head(weights: Array.new(described_class::FEATURES.length, 0.0),
               intercept: -50.0)
      expect(h.probability(described_class.feature_vector(%w[a b], [], nil))).to eq(1.0)
      expect(h.accept?(described_class.feature_vector(%w[a b], [], nil))).to be(true)
    end

    it "applies standardization and the sigmoid" do
      names = described_class::FEATURES
      weights = Array.new(names.length, 0.0)
      means = Array.new(names.length, 0.0)
      scales = Array.new(names.length, 1.0)
      i = names.index("n_edits")
      weights[i] = 2.0
      means[i] = 1.0
      scales[i] = 2.0
      h = head(weights: weights, means: means, scales: scales, intercept: -0.5,
               threshold: 0.6)

      feat = described_class.feature_vector(%w[a b], [edit], nil)
      # raw = -0.5 + 2.0 * (1.0 - 1.0) / 2.0 = -0.5
      expect(h.probability(feat)).to be_within(1e-12).of(1.0 / (1.0 + Math.exp(0.5)))
      expect(h.accept?(feat)).to be(false)
    end
  end

  describe ".load and .from_json" do
    let(:dir) { Dir.mktmpdir }
    let(:gate_json) do
      {
        "format" => "linear",
        "features" => described_class::FEATURES,
        "weights" => Array.new(described_class::FEATURES.length, 0.0),
        "means" => Array.new(described_class::FEATURES.length, 0.0),
        "scales" => Array.new(described_class::FEATURES.length, 1.0),
        "intercept" => 0.25,
        "freq" => { "the" => 4.0 }
      }
    end

    after { FileUtils.rm_rf(dir) }

    it "returns nil when the serving config does not enable a head" do
      expect(described_class.load(dir, nil)).to be_nil
      expect(described_class.load(dir, { "enabled" => false })).to be_nil
    end

    it "loads accept_head.json next to serving.json when enabled" do
      File.write(File.join(dir, "accept_head.json"), Yeptris::JSON.dump(gate_json))
      head = described_class.load(dir, { "enabled" => true, "threshold" => 0.25 })
      expect(head).to be_a(described_class)
      expect(head.threshold).to eq(0.25)
      expect(head.freq).to eq("the" => 4.0)
      expect(head.probability({ "n_edits" => 1.0 }))
        .to be_within(1e-12).of(1.0 / (1.0 + Math.exp(-0.25)))
    end

    it "defaults the threshold to 0.5 and honors a custom path" do
      File.write(File.join(dir, "gate.json"), Yeptris::JSON.dump(gate_json))
      head = described_class.load(dir, { "enabled" => true, "path" => "gate.json" })
      expect(head.threshold).to eq(0.5)
    end

    it "raises when enabled but the weights file is missing" do
      expect { described_class.load(dir, { "enabled" => true }) }
        .to raise_error(ArgumentError, /accept_head\.json is missing/)
    end

    it "rejects unknown model formats" do
      expect do
        described_class.from_json(Yeptris::JSON.dump(gate_json.merge("format" => "gbdt")))
      end.to raise_error(ArgumentError, /unsupported accept head format/)
    end
  end

  describe "parity with the #459 feature extractor and shipped linear gate" do
    fixture = Yeptris::JSON.load(
      File.read(File.expand_path("../../fixtures/grammar/accept_head_parity.json", __dir__))
    )
    model = fixture.fetch("model")
    head = described_class.new(
      features: model.fetch("features"),
      weights: model.fetch("weights"),
      means: model.fetch("means"),
      scales: model.fetch("scales"),
      intercept: model.fetch("intercept"),
      freq: fixture.fetch("freq"),
      threshold: fixture.fetch("meta").fetch("threshold")
    )

    it "uses the canonical feature order of the trained model" do
      expect(described_class::FEATURES).to eq(model.fetch("features"))
    end

    it "reproduces the reference feature vectors, probabilities and decisions" do
      cases = fixture.fetch("cases")
      expect(cases.length).to be >= 20

      cases.each_with_index do |rec, i|
        applied = rec.fetch("applied").map { |a| a.transform_keys(&:to_sym) }
        got = described_class.feature_vector(rec.fetch("src"), applied, head.freq)
        rec.fetch("features").each do |name, expected|
          expect(got[name]).to be_within(1e-9).of(expected),
                               "case #{i} feature #{name}: #{got[name]} != #{expected}"
        end
        prob = head.probability(got)
        expect(prob).to be_within(1e-9).of(rec.fetch("gate_prob")),
                        "case #{i} gate_prob: #{prob} != #{rec['gate_prob']}"
        expect(head.accept?(got)).to eq(rec.fetch("accepted")), "case #{i} decision"
      end
    end

    it "covers both accepted and rejected decisions" do
      decisions = fixture.fetch("cases").map { |rec| rec.fetch("accepted") }
      expect(decisions).to include(true, false)
    end
  end
end
