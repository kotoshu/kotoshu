# frozen_string_literal: true

require "spec_helper"
require "yeptris"
require "tmpdir"
require_relative "../../support/workflow_fixture"

# Fake suggestion/decoder/checker structs (no doubles): the real
# Lutaml result models and Corrector alignment run over them.
FakeExplainDecoder = Struct.new(:corrected, :applied) do
  def correct(_words)
    { corrected: corrected, applied: applied }
  end
end

class FakeExplainSpellchecker
  def initialize(errors: [], unknown: [])
    @errors = errors
    @unknown = unknown.map(&:downcase)
  end

  def check(_text, **_opts)
    Kotoshu::Models::Result::DocumentResult.new(errors: @errors, word_count: 10)
  end

  def correct?(word)
    !@unknown.include?(word.to_s.downcase)
  end
end

RSpec.describe "Kotoshu.explain" do
  def word_error(word, position, suggestions: [])
    Kotoshu::Models::Result::WordResult.new(
      word: word, correct: false, position: position,
      suggestions: suggestions.map do |candidate|
        Kotoshu::Suggestions::Suggestion.new(word: candidate, distance: 1, confidence: 1.0)
      end
    )
  end

  def essay_spelling_checker(essay)
    position = essay.index("recieve")
    FakeExplainSpellchecker.new(
      errors: [word_error("recieve", position, suggestions: ["receive"])],
      unknown: ["recieve"]
    )
  end

  describe "rule-based report on the fixture essay" do
    it "counts edits by class matching the edits list" do
      essay = File.read(WorkflowFixture::ESSAY)
      checker = essay_spelling_checker(essay)
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :rules, spellchecker: checker
      ).analyze(essay)

      expect(report.edit_count).to eq(10)
      expect(report.sources).to eq("grammar" => "rules", "spelling" => true)
      expect(report.taxonomy_version).to eq("1")
      expect(report.counts.select { |_k, v| v.positive? }).to eq(
        "tense" => 1,
        "agreement" => 2,
        "article" => 1,
        "preposition" => 2,
        "word_choice" => 1,
        "spelling" => 1,
        "punctuation" => 1,
        "capitalisation" => 1
      )
      expect(report.counts.values.sum).to eq(report.edit_count)
      expect(report.why.keys).to match_array(
        %w[tense agreement article preposition word_choice spelling punctuation capitalisation]
      )
      expect(report.counts.keys).to eq(Kotoshu::Explain::Taxonomy::CLASSES)
    end

    it "records offsets, before/after text, rule IDs and source" do
      essay = File.read(WorkflowFixture::ESSAY)
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :rules, spellchecker: essay_spelling_checker(essay)
      ).analyze(essay)

      report.edits.each do |edit|
        expect(edit.start_offset).to be_a(Integer)
        expect(edit.end_offset).to be >= edit.start_offset - 1
        expect(edit.line).to be >= 1
        expect(Kotoshu::Explain::Taxonomy::CLASSES).to include(edit.error_class)
      end
      agreement = report.edits.find { |e| e.rule_id == "EN_SV_AGREEMENT_3SG" }
      expect(agreement.before).to eq("He go")
      expect(agreement.after).to eq("goes")
      expect(agreement.start_offset).to eq(0)
      expect(agreement.end_offset).to eq(4)
      expect(agreement.line).to eq(1)
      expect(agreement.error_class).to eq("agreement")

      spelling = report.edits.find { |e| e.source == "spelling" }
      expect(spelling.before).to eq("recieve")
      expect(spelling.after).to eq("receive")
      expect(spelling.error_class).to eq("spelling")
      expect(essay[spelling.start_offset...spelling.end_offset + 1]).to eq("recieve")
    end

    it "serializes through lutaml to the documented JSON keys" do
      essay = File.read(WorkflowFixture::ESSAY)
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :rules, spellchecker: essay_spelling_checker(essay)
      ).analyze(essay)
      payload = report.to_h

      expect(payload.keys).to include("language", "taxonomy_version", "sources", "counts", "why", "edits", "frequency")
      expect(payload["counts"]).to eq(report.counts)
      expect(payload["edits"].first).to include("start_offset", "end_offset", "line", "before", "after", "error_class", "source")
      expect(payload["frequency"]).to include("available", "tiers", "counts", "document_band")
      roundtrip = Kotoshu::Explain::Report.from_json(Kotoshu::Explain::Report.as_json(report).to_json)
      expect(roundtrip.edit_count).to eq(report.edit_count)
    end

    it "handles clean text with zero edits" do
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :rules, spellchecker: FakeExplainSpellchecker.new
      ).analyze("The people are able to make a new time.")
      expect(report.edits).to be_empty
      expect(report.counts.values.sum).to eq(0)
      expect(report.why).to eq({})
      expect(report.frequency.available).to be(true)
    end
  end

  describe "cached grammar model edits (Struct-based fake decoder)" do
    it "classifies a $TRANSFORM_VERB_S edit as agreement" do
      text = "He go to school."
      decoder = FakeExplainDecoder.new(
        ["He", "goes", "to", "school", "."],
        [{ before: "go", after: ["goes"], label: "$TRANSFORM_VERB_S", confidence: 0.98 }]
      )
      corrector = Kotoshu::Grammar::Corrector.new(decoder: decoder)
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :auto, corrector: corrector,
        spellchecker: FakeExplainSpellchecker.new(unknown: ["go"])
      ).analyze(text)

      expect(report.sources["grammar"]).to eq("model")
      expect(report.edits.size).to eq(1)
      edit = report.edits.first
      expect(edit.source).to eq("grammar")
      expect(edit.label).to eq("$TRANSFORM_VERB_S")
      expect(edit.before).to eq("go")
      expect(edit.after).to eq("goes")
      expect(edit.start_offset).to eq(3)
      expect(edit.end_offset).to eq(4)
      expect(edit.error_class).to eq("agreement")
      expect(edit.confidence).to eq(0.98)
      expect(report.counts["agreement"]).to eq(1)
      expect(report.why.keys).to eq(["agreement"])
    end

    it "classifies a missing article ($APPEND_the) as article" do
      text = "I like apple."
      decoder = FakeExplainDecoder.new(
        ["I", "like", "the", "apple", "."],
        [{ before: "like", after: ["the"], label: "$APPEND_the", confidence: 0.9 }]
      )
      corrector = Kotoshu::Grammar::Corrector.new(decoder: decoder)
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :auto, corrector: corrector,
        spellchecker: FakeExplainSpellchecker.new
      ).analyze(text)

      expect(report.edits.size).to eq(1)
      edit = report.edits.first
      expect(edit.error_class).to eq("article")
      expect(edit.after).to eq("the")
      expect(edit.start_offset).to eq(7)
      expect(edit.end_offset).to eq(6)
      expect(report.counts["article"]).to eq(1)
    end

    it "uses the dictionary predicate to separate spelling from word choice" do
      text = "We recieve it."
      decoder = FakeExplainDecoder.new(
        ["We", "receive", "it", "."],
        [{ before: "recieve", after: ["receive"], label: "$REPLACE_receive", confidence: 0.93 }]
      )
      corrector = Kotoshu::Grammar::Corrector.new(decoder: decoder)
      checker = FakeExplainSpellchecker.new(unknown: ["recieve"])
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :auto, corrector: corrector, spellchecker: checker
      ).analyze(text)

      expect(report.edits.size).to eq(1)
      expect(report.edits.first.error_class).to eq("spelling")
    end

    it "falls back to rules when no model directory exists" do
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :auto,
        model_dir: "/nonexistent/kotoshu-grammar",
        spellchecker: FakeExplainSpellchecker.new
      ).analyze("He go to school.")
      expect(report.sources["grammar"]).to eq("rules")
      expect(report.counts["agreement"]).to eq(1)
    end
  end

  describe "degradation without a dictionary" do
    it "reports rule-based edits and spelling unavailable" do
      Dir.mktmpdir do |dir|
        with_env(
          "XDG_CACHE_HOME" => File.join(dir, "cache"),
          "XDG_CONFIG_HOME" => File.join(dir, "config"),
          "XDG_DATA_HOME" => File.join(dir, "local")
        ) do
          Kotoshu::Configuration.reset
          Kotoshu.reset_spellchecker
          report = Kotoshu.explain("He go to school.", language: "en")
          expect(report.sources).to eq("grammar" => "rules", "spelling" => false)
          expect(report.counts["agreement"]).to eq(1)
          expect(report.edits.map(&:error_class)).to eq(["agreement"])
        end
      end
    end
  end

  describe "vocabulary bands" do
    it "flags words rarer than the document band" do
      text = "The people are able to make a new time. The people are able to see a new time. zzzzquux."
      summary = Kotoshu::Explain::Rarity.analyze(text, language: "en")
      expect(summary.available).to be(true)
      expect(summary.tiers).to eq(%w[top_50 top_200 top_1000])
      expect(%w[top_50 top_200 top_1000 rare]).to include(summary.document_band)
      expect(summary.counts.values.sum).to eq(
        Kotoshu::Explain::Rarity.content_words(text).size
      )
      rare = summary.rarer_words.find { |word| word.word == "zzzzquux" }
      expect(rare).not_to be_nil
      expect(rare.band).to eq("rare")
      expect(rare.count).to eq(1)
    end

    it "reports unavailable for languages without frozen tiers" do
      summary = Kotoshu::Explain::Rarity.analyze("Bonjour le monde.", language: "fr")
      expect(summary.available).to be(false)
    end

    it "excludes function words from content-word bands" do
      words = Kotoshu::Explain::Rarity.content_words("The people are able to see it.")
      expect(words).to eq(%w[people able see])
    end
  end

  describe "learner profile" do
    it "records per-class counts over time and recurring words, and reloads" do
      essay = File.read(WorkflowFixture::ESSAY)
      report = Kotoshu::Explain::Analyzer.new(
        language: "en", grammar: :rules, spellchecker: essay_spelling_checker(essay)
      ).analyze(essay)

      Dir.mktmpdir do |dir|
        path = File.join(dir, "config/kotoshu/learner-profile.json")
        first_time = Time.utc(2027, 1, 2, 3, 4, 5)
        second_time = Time.utc(2027, 1, 3, 4, 5, 6)
        Kotoshu::Explain::Profile.record_report!(report, path: path, at: first_time)
        Kotoshu::Explain::Profile.record_report!(report, path: path, at: second_time)

        expect(File).to exist(path)
        reloaded = Kotoshu::Explain::Profile.load_file(path)
        expect(reloaded.records.size).to eq(2)
        expect(reloaded.records.first.at).to eq("2027-01-02T03:04:05Z")
        expect(reloaded.class_totals["agreement"]).to eq(4)
        expect(reloaded.class_totals["spelling"]).to eq(2)
        expect(reloaded.class_totals.keys).to eq(Kotoshu::Explain::Taxonomy::CLASSES)
        top = reloaded.top_words(limit: 20)
        expect(top.first.count).to eq(2)
        expect(top.map(&:word)).to include("he go")

        exported = Yeptris::JSON.load(reloaded.export)
        expect(exported["version"]).to eq(1)
        expect(exported["records"].size).to eq(2)
        expect(exported["records"].first["counts"]["agreement"]).to eq(2)
      end
    end

    it "is opt-in: explain without profile does not write a profile" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "profile.json")
        with_workflow_home do
          Kotoshu.explain("He go to school.", language: "en", grammar: :rules)
          expect(File).not_to exist(path)
          Kotoshu.explain("He go to school.", language: "en", grammar: :rules,
                                              profile: true, profile_path: path)
          expect(File).to exist(path)
          expect(Kotoshu::Explain::Profile.load_file(path).records.size).to eq(1)
        end
      end
    end

    it "treats a missing profile file as empty" do
      Dir.mktmpdir do |dir|
        profile = Kotoshu::Explain::Profile.load_file(File.join(dir, "missing.json"))
        expect(profile.records).to eq([])
        expect(profile.class_totals.values.sum).to eq(0)
      end
    end
  end
end
