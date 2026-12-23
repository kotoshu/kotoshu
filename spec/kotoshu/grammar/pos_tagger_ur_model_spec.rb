# frozen_string_literal: true

require "yeptris"

# The Urdu POS tagger's serving contract (issues #277-#280; the CLE17T015
# model backend). No CLE-derived lexicon ships in the gem — the trained
# model is the permitted derivative; these specs exercise the closed
# classes, the caller-supplied lexicon path (test fixtures only), and —
# when KOTOSHU_UR_POS_MODEL points at the trained tagger's model dir —
# the model backend through the real serving path.
RSpec.describe "Urdu POS tagger (model backend + closed classes)" do
  MODEL_DIR = ENV.fetch("KOTOSHU_UR_POS_MODEL", nil)

  it "ships no CLE-derived word-to-tag list (Addendum no. 1, Clause 5)" do
    data_dir = File.expand_path("../../lib/kotoshu/grammar/data", __dir__)
    shipped = Dir.exist?(data_dir) ? Dir.children(data_dir) : []
    expect(shipped.grep(/lexicon/i)).to be_empty
  end

  it "covers the CLE tagset through the REDUCED map" do
    # the 35 tags attested in the CLE17T015 annotation (36-tag set minus
    # VB, which the annotation renders as VBF/VBI)
    attested = %w[APNA AUXA AUXM AUXP AUXT CC CD FF FR INJ JJ NEG NN NNP OD
                  PDM PRD PRE PRF PRP PRR PRS PRT PSP PU Q QM RB SC SCK SCP
                  SYM VALA VBF VBI]
    unknown = attested.reject { |t| Kotoshu::Grammar::UrPosTagger::REDUCED.key?(t) }
    expect(unknown).to be_empty
  end

  it "answers closed classes and UNKNOWN without a model or lexicon" do
    tagged = Kotoshu::Grammar::UrPosTagger.new.tag("وہ نہیں ہے گاؤں ۔")
    expect(tagged.map { |t| t[:pos] }).to eq(["PRP", "NEG", "AUXT", :UNKNOWN, "PU"])
  end

  it "takes a caller-supplied lexicon for test fixtures" do
    tagger = Kotoshu::Grammar::UrPosTagger.new(lexicon: { "گاؤں" => "NN" })
    expect(tagger.tag("وہ گاؤں کو آیا").map { |t| t[:pos] })
      .to eq(["PRP", "NN", "PSP", :UNKNOWN])
  end

  it "resolves the model dir only through the explicit opt-in env" do
    # nil when the host has not opted in; the directory when it has
    expect(Kotoshu::Grammar::UrPosTagger.default_model_dir).to eq(MODEL_DIR)
  end

  describe "the POS-keyed rules through the real dispatch (fixture lexicon)" do
    # this block exercises the rule engine over a fixture lexicon — a
    # host model (opt-in env) must not answer in its place
    around do |example|
      previous = ENV.delete("KOTOSHU_UR_POS_MODEL")
      example.run
    ensure
      ENV["KOTOSHU_UR_POS_MODEL"] = previous if previous
    end

    let(:checker) do
      Kotoshu::Grammar::Checker.new(
        language: "ur", ur_lexicon: { "بچے" => "NN", "خاندانوں" => "NN", "گاؤں" => "NN",
                                      "آیا" => "VBF", "پیغام" => "NN", "پہنچا" => "VBF" }
      )
    end

    it "loads the ur pos rules" do
      expect(checker.rules.map(&:id)).to contain_exactly(
        "UR_AUX_PLURAL_AGREEMENT", "UR_PSP_DOUBLE", "UR_FINITE_VERB_PSP"
      )
    end

    it "flags plural noun with singular auxiliary" do
      expect(checker.check("بچے ہے").map { |e| e[:rule_id] })
        .to include("UR_AUX_PLURAL_AGREEMENT")
    end

    it "flags stacked postpositions" do
      expect(checker.check("اس کو کو پیغام پہنچا").map { |e| e[:rule_id] })
        .to include("UR_PSP_DOUBLE")
    end

    it "flags finite verb directly followed by a postposition" do
      expect(checker.check("وہ آیا کو گاؤں").map { |e| e[:rule_id] })
        .to include("UR_FINITE_VERB_PSP")
    end

    it "stays quiet on the corrected forms" do
      {
        "بچے ہیں" => "UR_AUX_PLURAL_AGREEMENT",
        "اس کو پیغام پہنچا" => "UR_PSP_DOUBLE",
        "وہ گاؤں کو آیا" => "UR_FINITE_VERB_PSP"
      }.each do |text, rule_id|
        fired = checker.check(text).map { |e| e[:rule_id] }
        expect(fired).not_to include(rule_id), "#{text} must stay quiet (fired: #{fired})"
      end
    end
  end

  describe "the trained model backend", :onnx do
    before { skip "KOTOSHU_UR_POS_MODEL not set" unless MODEL_DIR }

    it "tags open-class words through the real serving path" do
      tagger = Kotoshu::Grammar::UrPosTagger.new(model_dir: MODEL_DIR)
      tagged = tagger.tag("وہ گاؤں کو آیا ۔")
      expect(tagged.map { |t| t[:pos] }).to eq(%w[PRP NN PSP VBF PU])
      expect(tagged.map { |t| t[:pos] }).not_to include(:UNKNOWN)
    end

    it "reaches the same tags through PosTagger's ur dispatch" do
      reduced = Kotoshu::Grammar::PosTagger.new(language: "ur", ur_model_dir: MODEL_DIR)
        .tag("وہ گاؤں کو آیا")
      expect(reduced.map { |t| t[:pos] }).to eq(%i[PRON NOUN ADP VERB])
    end
  end
end
