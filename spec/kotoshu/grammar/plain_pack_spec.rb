# frozen_string_literal: true

require "spec_helper"
require "kotoshu"

# The plain-language tier (issue #530): positive fixtures per rule,
# a clean document with zero findings, advisory WCAG relations on
# every finding, and the readability report attached to results.
RSpec.describe "plain-language profile" do
  let(:clean_text) do
    <<~TEXT
      The device is small and light. The operator can carry it in one hand.
      The battery lasts for one day. Press the red button to start the test.
      The result appears on the screen in two seconds.

      Each step is short. The screen shows the result clearly.
      Keep the device dry and clean.
    TEXT
  end

  it "loads the plain pack with its nine rules" do
    pack = Kotoshu::Grammar::RulePacks.load("plain")
    expect(pack.rule_ids).to contain_exactly(
      "PLAIN_SENTENCE_LENGTH", "PLAIN_LONG_PARAGRAPH", "PLAIN_PASSIVE_VOICE",
      "PLAIN_NOMINALISATION", "PLAIN_COMPLEX_WORD", "PLAIN_UNDEFINED_ACRONYM",
      "PLAIN_DOUBLE_NEGATIVE", "PLAIN_NESTED_CLAUSE", "PLAIN_CONTRACTIONS"
    )
  end

  it "reports zero findings on clean plain text" do
    expect(Kotoshu.grammar_check(clean_text, profile: :plain)).to eq([])
  end

  it "carries an advisory WCAG relation and a rationale on every rule" do
    pack = Kotoshu::Grammar::RulePacks.load("plain")
    pack.rules.each do |rule|
      expect(rule.wcag).to match(/WCAG 3\.1\.\d/), "#{rule.id} has no WCAG relation"
      expect(rule.wcag).to include("advisory")
      expect(rule.rationale).to be_a(String)
      expect(rule.rationale.strip).not_to be_empty
    end
  end

  it "attaches the WCAG relation to findings" do
    findings = Kotoshu.grammar_check("The report was written by the committee.", profile: :plain)
    passive = findings.find { |f| f[:rule_id] == "PLAIN_PASSIVE_VOICE" }
    expect(passive).not_to be_nil
    expect(passive[:wcag]).to eq("WCAG 3.1.5 Reading Level (AAA) - advisory")
    expect(passive[:severity]).to eq("warning")
    expect(passive[:rationale]).to include("passive")
  end

  describe "per-rule positive fixtures" do
    {
      "PLAIN_SENTENCE_LENGTH" => "The committee reviewed the proposal that the new calibration " \
                                 "procedure should be applied to every instrument in the laboratory " \
                                 "before the end of the current financial year.",
      "PLAIN_LONG_PARAGRAPH" => "The instrument is ready. The test begins today. The operator " \
                                "checks the seal. The reading is stable. The record is complete. " \
                                "The report is signed. The file is closed.",
      "PLAIN_PASSIVE_VOICE" => "The samples were analysed by the team.",
      "PLAIN_NOMINALISATION" => "The utilisation of the new method was approved.",
      "PLAIN_COMPLEX_WORD" => "Notwithstanding the delay, the test passed.",
      "PLAIN_UNDEFINED_ACRONYM" => "The laboratory uses a LIMS to record readings.",
      "PLAIN_DOUBLE_NEGATIVE" => "I don't have no money.",
      "PLAIN_NESTED_CLAUSE" => "Although the device is small because it uses a new chip, while it also runs faster since the design is simple, it works well for users who need speed.",
      "PLAIN_CONTRACTIONS" => "The device can't overheat during the test."
    }.each do |rule_id, text|
      it "fires #{rule_id}" do
        ids = Kotoshu.grammar_check(text, profile: :plain).map { |f| f[:rule_id] }
        expect(ids).to include(rule_id)
      end
    end
  end

  it "flags an acronym only when it is not defined at first use" do
    defined = "The laboratory uses a laboratory information management system (LIMS) to record readings."
    expect(Kotoshu.grammar_check(defined, profile: :plain).map { |f| f[:rule_id] })
      .not_to include("PLAIN_UNDEFINED_ACRONYM")
  end

  it "uses a POS pattern for passive voice rather than a word list" do
    rule = Kotoshu::Grammar::RulePacks.load("plain").rules
      .find { |r| r.id == "PLAIN_PASSIVE_VOICE" }
    expect(rule.pattern.any? { |slot| slot.key?("pos") }).to be(true)
    expect(rule.pattern.any? { |slot| slot.key?("word") }).to be(false)
  end

  describe "readability report" do
    it "is attached only to the plain profile results" do
      plain = Kotoshu.grammar_result(clean_text, profile: :plain)
      expect(plain[:readability]).to include("fleschReadingEase", "lix",
                                             "automatedReadabilityIndex", "paragraphs")
      expect(plain[:readability]["paragraphs"].length).to eq(2)

      iso = Kotoshu.grammar_result("The device shall work.", profile: :iso)
      expect(iso[:readability]).to be_nil
    end

    it "computes document and paragraph scores through Kotoshu.readability" do
      report = Kotoshu.readability(clean_text, language: "en")
      expect(report["words"]).to be > 20
      expect(report["fleschReadingEase"]).to be_a(Float)
      expect(report["paragraphs"].map { |p| p["index"] }).to eq([0, 1])
    end
  end

  it "documents the pack through Kotoshu.rule_pack" do
    doc = Kotoshu.rule_pack("plain")
    expect(doc["rules"].map { |r| r["id"] }).to include("PLAIN_SENTENCE_LENGTH")
    expect(doc["rules"].first["wcag"]).to include("advisory")
  end
end
