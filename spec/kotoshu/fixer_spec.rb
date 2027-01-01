# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../support/workflow_fixture"

RSpec.describe Kotoshu::Fixer do
  Suggestion = Kotoshu::Suggestions::Suggestion

  def suggestion(word, distance, confidence = 1.0)
    Suggestion.new(word: word, distance: distance, confidence: confidence)
  end

  describe ".confidence_for" do
    it "scores a unique distance-1 suggestion 0.95" do
      set = [suggestion("world", 1), suggestion("word", 2)]
      expect(described_class.confidence_for(set)).to eq(0.95)
    end

    it "discounts a distance-1 tie to 0.57" do
      set = [suggestion("the", 1), suggestion("ten", 1)]
      expect(described_class.confidence_for(set)).to eq(0.57)
    end

    it "scores a unique distance-2 suggestion 0.75 and a tied one 0.45" do
      expect(described_class.confidence_for([suggestion("world", 2), suggestion("word", 3)])).to eq(0.75)
      expect(described_class.confidence_for([suggestion("world", 2), suggestion("word", 2)])).to eq(0.45)
    end

    it "scores distance 3 at 0.45 and has no confidence without suggestions" do
      expect(described_class.confidence_for([suggestion("world", 3)])).to eq(0.45)
      expect(described_class.confidence_for([])).to eq(0.0)
    end

    it "scales by the suggestion's own confidence" do
      set = [suggestion("world", 1, 0.5)]
      expect(described_class.confidence_for(set)).to eq(0.475)
    end
  end

  describe ".match_case" do
    it "mirrors the original token's case shape" do
      expect(described_class.match_case("wrold", "world")).to eq("world")
      expect(described_class.match_case("Wrold", "world")).to eq("World")
      expect(described_class.match_case("WROLD", "world")).to eq("WORLD")
    end
  end

  describe ".unified_diff" do
    it "emits a standard unified diff for changed lines" do
      before = "one\ntwo\nthree\n"
      after = "one\nTWO\nthree\n"
      diff = described_class.unified_diff("doc.txt", before, after)
      expect(diff).to eq(
        "--- a/doc.txt\n+++ b/doc.txt\n@@ -2,1 +2,1 @@\n-two\n+TWO\n"
      )
    end

    it "returns an empty string for identical text" do
      expect(described_class.unified_diff("doc.txt", "same\n", "same\n")).to eq("")
    end
  end

  describe "#plan" do
    around do |example|
      with_workflow_home { example.run }
    end

    let(:checker) { Kotoshu.spellchecker_for("en") }

    it "leaves clean text byte-identical" do
      text = "Hello world. This is a clean sentence.\n"
      plan = described_class.new(language: "en", spellchecker: checker).plan(text)
      expect(plan.edits).to eq([])
      expect(plan.skipped).to eq([])
      expect(plan.fixed_text).to eq(text)
      expect(plan.changed?).to be(false)
    end

    it "applies the top suggestion and keeps offsets exact across length changes" do
      text = "We accomodate recieve.\n"
      plan = described_class.new(language: "en", spellchecker: checker).plan(text)

      expect(plan.edits.map(&:before)).to eq(%w[accomodate recieve])
      expect(plan.edits.map(&:after)).to eq(%w[accommodate receive])
      plan.edits.each do |edit|
        expect(text[edit.offset, edit.length]).to eq(edit.before)
      end
      expect(plan.edits.first.offset).to eq(3)
      expect(plan.edits.last.offset).to eq(14)
      expect(plan.fixed_text).to eq("We accommodate receive.\n")
      expect(plan.changed?).to be(true)
    end

    it "preserves the token's capitalisation on the replacement" do
      text = "Recieve the wrold.\n"
      plan = described_class.new(language: "en", spellchecker: checker).plan(text)
      expect(plan.fixed_text).to eq("Receive the world.\n")
    end

    it "skips a suggestion below the threshold" do
      text = "We recieve it.\n"
      plan = described_class.new(language: "en", spellchecker: checker, threshold: 0.99).plan(text)
      expect(plan.edits).to eq([])
      expect(plan.fixed_text).to eq(text)
      skip = plan.skipped.first
      expect(skip.before).to eq("recieve")
      expect(skip.reason).to eq("below_threshold")
      expect(skip.confidence).to eq(0.95)
      expect(skip.suggestion).to eq("receive")
    end

    it "never touches a word on the personal dictionary" do
      personal = ENV.fetch("KOTOSHU_PERSONAL_DIC")
      FileUtils.mkdir_p(File.dirname(personal))
      File.write(personal, "recieve\n")
      Kotoshu.configuration.personal_dictionary = false
      Kotoshu.reset_spellchecker
      active = Kotoshu.spellchecker_for("en")
      expect(active.check("recieve langauge").errors.map(&:word)).to include("recieve")

      plan = described_class.new(language: "en", spellchecker: active).plan("recieve langauge")
      expect(plan.edits.map(&:before)).to eq(["langauge"])
      expect(plan.fixed_text).to eq("recieve language")
      skip = plan.skipped.find { |entry| entry.before == "recieve" }
      expect(skip.reason).to eq("personal_dictionary")
    ensure
      Kotoshu.configuration.personal_dictionary = true
    end

    it "applies no grammar edits without the grammar flag" do
      corrector = ->(_text) { { edits: [{ start_offset: 3, end_offset: 6, before: "have", after: "has", label: "$TRANSFORM_VERB_S", confidence: 0.9 }] } }
      text = "He have a book."
      plan = described_class.new(language: "en", spellchecker: checker, grammar: false,
                                 grammar_corrector: corrector).plan(text)
      expect(plan.edits).to eq([])
      expect(plan.fixed_text).to eq(text)
    end

    it "applies neural grammar edits with the explicit grammar flag" do
      corrector = ->(_text) { { edits: [{ start_offset: 3, end_offset: 6, before: "have", after: "has", label: "$TRANSFORM_VERB_S", confidence: 0.9 }] } }
      text = "He have a book."
      plan = described_class.new(language: "en", spellchecker: checker, grammar: true,
                                 grammar_corrector: corrector).plan(text)
      expect(plan.edits.size).to eq(1)
      edit = plan.edits.first
      expect(edit.kind).to eq("grammar")
      expect(edit.error_class).to eq("agreement")
      expect(edit.label).to eq("$TRANSFORM_VERB_S")
      expect(edit.after).to eq("has")
      expect(plan.fixed_text).to eq("He has a book.")
    end

    it "drops a grammar edit that overlaps a spelling edit" do
      corrector = ->(_text) { { edits: [{ start_offset: 3, end_offset: 9, before: "recieve", after: "receive", label: "$REPLACE_receive", confidence: 0.9 }] } }
      text = "We recieve."
      plan = described_class.new(language: "en", spellchecker: checker, grammar: true,
                                 grammar_corrector: corrector).plan(text)
      expect(plan.edits.size).to eq(1)
      expect(plan.edits.first.kind).to eq("spelling")
      expect(plan.skipped.map(&:reason)).to include("overlap")
      expect(plan.fixed_text).to eq("We receive.")
    end
  end
end
