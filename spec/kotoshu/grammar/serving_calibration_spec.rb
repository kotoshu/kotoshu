# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"

RSpec.describe "per-model serving calibration (issue #292)" do
  let(:dir) { Dir.mktmpdir }

  after { FileUtils.rm_rf(dir) }

  def tagger_with(serving_config)
    tagger = Kotoshu::Grammar::Tagger.allocate
    tagger.serving_config = serving_config
    tagger
  end

  it "loads serving.json when the artifact carries calibration" do
    File.write(File.join(dir, "serving.json"), '{"min_confidence": 0.7}')
    expect(Kotoshu::Grammar::Tagger.load_serving_config(dir))
      .to eq("min_confidence" => 0.7)
  end

  it "loads per-label thresholds from serving.json (issue #462)" do
    File.write(File.join(dir, "serving.json"),
               '{"min_confidence": 0.3, "label_thresholds": {"$REPLACE_foo": 0.5}}')
    expect(Kotoshu::Grammar::Tagger.load_serving_config(dir))
      .to eq("min_confidence" => 0.3, "label_thresholds" => { "$REPLACE_foo" => 0.5 })
  end

  it "answers an empty config when the artifact carries none" do
    expect(Kotoshu::Grammar::Tagger.load_serving_config(dir)).to eq({})
  end

  it "defers decoder min_confidence to the artifact calibration" do
    tagger = tagger_with("min_confidence" => 0.7)
    decoder = Kotoshu::Grammar::GectorDecoder.new(tagger: tagger)
    expect(decoder.threshold_for("$APPEND_the")).to eq(0.7)
  end

  it "keeps an explicit min_confidence over the artifact calibration" do
    tagger = tagger_with("min_confidence" => 0.7)
    decoder = Kotoshu::Grammar::GectorDecoder.new(tagger: tagger, min_confidence: 0.2)
    expect(decoder.threshold_for("$APPEND_the")).to eq(0.2)
  end

  it "defers decoder label_thresholds to the artifact calibration" do
    tagger = tagger_with("min_confidence" => 0.3,
                         "label_thresholds" => { "$REPLACE_foo" => 0.5 })
    decoder = Kotoshu::Grammar::GectorDecoder.new(tagger: tagger)
    expect(decoder.threshold_for("$REPLACE_foo")).to eq(0.5)
    expect(decoder.threshold_for("$REPLACE_bar")).to eq(0.3)
  end

  it "lets explicit label_thresholds win over the artifact calibration" do
    tagger = tagger_with("min_confidence" => 0.3,
                         "label_thresholds" => { "$REPLACE_foo" => 0.5 })
    decoder = Kotoshu::Grammar::GectorDecoder.new(
      tagger: tagger, label_thresholds: { "$REPLACE_bar" => 0.8 }
    )
    expect(decoder.threshold_for("$REPLACE_bar")).to eq(0.8)
    expect(decoder.threshold_for("$REPLACE_foo")).to eq(0.3)
  end

  it "keeps uncalibrated artifacts on the min_confidence floor" do
    decoder = Kotoshu::Grammar::GectorDecoder.new(tagger: tagger_with({}))
    expect(decoder.threshold_for("$REPLACE_foo")).to eq(0.0)
  end

  it "applies the artifact's label threshold when decoding" do
    tagger = tagger_with("label_thresholds" => { "$REPLACE_z" => 0.9 })
    decoder = Class.new(Kotoshu::Grammar::GectorDecoder) do
      def detect_with_confidence(_words)
        [{ index: 0, label: "$REPLACE_z", confidence: 0.5, keep_confidence: 0.4 }]
      end
    end.new(tagger: tagger, rounds: 1)
    expect(decoder.correct(%w[a])[:corrected]).to eq(%w[a])
  end
end
