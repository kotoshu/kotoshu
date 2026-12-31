# frozen_string_literal: true

require "spec_helper"
require "kotoshu/grammar"

RSpec.describe Kotoshu::Grammar::Corrector do
  # Scripted decoder: feeds fixed per-round findings so the corrector's
  # sentence handling and offset mapping are tested without ONNX.
  let(:decoder_class) do
    Class.new(Kotoshu::Grammar::GectorDecoder) do
      attr_accessor :script

      def detect_with_confidence(_words)
        step = @script.shift || []
        step.map { |f| f.key?(:confidence) ? f : f.merge(confidence: 1.0) }
      end
    end
  end

  def corrector_for(steps)
    decoder = decoder_class.new(
      tagger: Struct.new(:labels, :serving_config).new({}, {}),
      rounds: steps.length
    )
    decoder.script = steps
    described_class.new(language: "en", decoder: decoder)
  end

  describe ".model_dir_for" do
    it "raises ModelUnavailable when the directory carries no model" do
      expect { described_class.model_dir_for("en", model_dir: "/nonexistent/kotoshu-grammar") }
        .to raise_error(described_class::ModelUnavailable, %r{no grammar model for en})
    end

    it "defaults to the gem cache grammar directory" do
      expect(described_class.default_model_dir("fr")).to end_with("/grammar/fr")
    end
  end

  describe "#correct" do
    it "replaces one token and reports character offsets" do
      corrector = corrector_for([[{ index: 1, label: "$REPLACE_goes" }], []])
      result = corrector.correct("He go to school.")
      expect(result[:corrected]).to eq("He goes to school.")
      expect(result[:edits]).to eq([
                                     { start_offset: 3, end_offset: 4, before: "go", after: "goes",
                                       label: "$REPLACE_goes", confidence: 1.0 }
                                   ])
    end

    it "corrects each sentence of a multi-sentence text" do
      corrector = corrector_for([
                                  [{ index: 1, label: "$REPLACE_goes" }], [],
                                  [{ index: 1, label: "$REPLACE_were" }], []
                                ])
      result = corrector.correct("He go to school. They was late.")
      expect(result[:corrected]).to eq("He goes to school. They were late.")
      expect(result[:edits].map { |e| [e[:start_offset], e[:end_offset], e[:before], e[:after]] })
        .to eq([[3, 4, "go", "goes"], [22, 24, "was", "were"]])
    end

    it "reports a pure insertion with an empty span" do
      corrector = corrector_for([[{ index: 0, label: "$APPEND_should" }], []])
      result = corrector.correct("He go.")
      expect(result[:corrected]).to eq("He should go.")
      expect(result[:edits]).to eq([
                                     { start_offset: 3, end_offset: 2, before: "", after: "should",
                                       label: "$APPEND_should", confidence: 1.0 }
                                   ])
    end

    it "keeps the original whitespace and line breaks" do
      corrector = corrector_for([[{ index: 1, label: "$REPLACE_goes" }], [], []])
      result = corrector.correct("He go\nto school.")
      expect(result[:corrected]).to eq("He goes\nto school.")
      expect(result[:edits].map { |e| [e[:start_offset], e[:end_offset]] }).to eq([[3, 4]])
    end

    it "returns the text unchanged and no edits when nothing fires" do
      corrector = corrector_for([[]])
      result = corrector.correct("Hello world.")
      expect(result).to eq(text: "Hello world.", corrected: "Hello world.", edits: [])
    end

    it "handles empty text" do
      corrector = corrector_for([])
      expect(corrector.correct("")).to eq(text: "", corrected: "", edits: [])
    end
  end
end

RSpec.describe "Kotoshu.grammar_correct" do
  it "raises ModelUnavailable when the model directory has no artifact" do
    expect do
      Kotoshu.grammar_correct("He go.", language: "en", model_dir: "/nonexistent/kotoshu-grammar")
    end.to raise_error(Kotoshu::Grammar::Corrector::ModelUnavailable)
  end
end
