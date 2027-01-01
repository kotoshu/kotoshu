# frozen_string_literal: true

require "spec_helper"
require "kotoshu"

# Rule packs (issue #524): the ISO/IEC house-style, OIML SMART and
# legal-drafting packs, loaded through the RuleLoader, selected by
# profile/rules id, with a rationale and a clean-text example pair per
# rule. No doubles, no fixtures: the shipped YAML is the subject.
RSpec.describe "rule packs" do
  PACK_NAMES = %w[iso oiml legal plain].freeze

  it "advertises the default tier and the shipped packs" do
    expect(Kotoshu::Grammar::RulePacks.available).to include("default", *PACK_NAMES)
    expect(Kotoshu.rule_packs.map { |pack| pack["name"] }).to include(*PACK_NAMES)
  end

  it "loads each pack through the RuleLoader with its metadata" do
    PACK_NAMES.each do |name|
      pack = Kotoshu::Grammar::RulePacks.load(name)
      expect(pack.rules).not_to be_empty
      expect(pack.title).not_to be_empty
      expect(pack.description).not_to be_empty
      expect(pack.standard).not_to be_empty
      expect(pack.rule_ids).to eq(pack.rule_ids.uniq)
    end
  end

  it "gives every pack rule a stable id, a rationale and a clean-text guard" do
    PACK_NAMES.each do |name|
      Kotoshu::Grammar::RulePacks.load(name).rules.each do |rule|
        expect(rule.id).to match(/\A[A-Z][A-Z0-9_]+\z/)
        expect(rule.rationale).to be_a(String), "#{rule.id} has no rationale"
        expect(rule.rationale.strip).not_to be_empty
        expect(%w[error warning]).to include(rule.severity), "#{rule.id} severity"
        expect(rule.examples).not_to be_empty, "#{rule.id} has no examples"
        rule.examples.each do |example|
          expect(example["bad"]).to be_a(String)
          expect(example["good"]).to be_a(String)
        end
      end
    end
  end

  it "keeps rule ids unique across the packs and the core tier" do
    ids = PACK_NAMES.flat_map do |name|
      Kotoshu::Grammar::RulePacks.load(name).rule_ids
    end
    core_ids = Kotoshu::Grammar::RulePacks.load("default").rule_ids
    all = ids + core_ids
    expect(all.length).to eq(all.uniq.length)
  end

  it "fires every bad example and stays quiet on every good example, per rule" do
    missed = []
    false_positives = []
    PACK_NAMES.each do |name|
      Kotoshu::Grammar::RulePacks.load(name).rules.each do |rule|
        checker = Kotoshu::Grammar::Checker.new(language: "en", rules: [rule])
        rule.examples.each do |example|
          if example["bad"]
            fired = checker.check(example["bad"]).any? { |e| e[:rule_id] == rule.id }
            missed << "#{rule.id}: #{example['bad'].inspect}" unless fired
          end
          next unless example["good"]

          fired = checker.check(example["good"]).any? { |e| e[:rule_id] == rule.id }
          false_positives << "#{rule.id}: #{example['good'].inspect}" if fired
        end
      end
    end
    expect(missed).to be_empty, "bad examples did not fire:\n#{missed.join("\n")}"
    expect(false_positives).to be_empty, "good examples fired:\n#{false_positives.join("\n")}"
  end

  it "selects a pack by profile on the Checker" do
    checker = Kotoshu::Grammar::Checker.new(language: "en", profile: "iso")
    expect(checker.rules.map(&:id)).to include("ISO_SHALL_NOT_MUST")
    expect(checker.rules.map(&:id)).not_to include("EN_SV_AGREEMENT_3SG")
  end

  it "starts with the default tier when no profile is given" do
    checker = Kotoshu::Grammar::Checker.new(language: "en")
    expect(checker.rules.map(&:id)).to include("EN_SV_AGREEMENT_3SG")
    expect(checker.rules.map(&:id)).not_to include("ISO_SHALL_NOT_MUST")
  end

  it "raises a clear error for an unknown profile" do
    expect { Kotoshu::Grammar::Checker.new(language: "en", profile: "nope") }
      .to raise_error(Kotoshu::Grammar::UnknownProfileError, /available/)
  end

  it "rejects a pack for a language it does not ship" do
    expect { Kotoshu::Grammar::Checker.new(language: "de", profile: "iso") }
      .to raise_error(Kotoshu::Grammar::UnknownProfileError, /English/)
  end

  describe "Kotoshu.grammar_check" do
    let(:text) { "The device must work. See ISO9001:2015." }

    it "accepts a profile name" do
      ids = Kotoshu.grammar_check(text, profile: :iso).map { |f| f[:rule_id] }
      expect(ids).to include("ISO_SHALL_NOT_MUST", "ISO_STANDARD_REFERENCE")
    end

    it "accepts a pack name through rules:" do
      ids = Kotoshu.grammar_check(text, rules: "iso").map { |f| f[:rule_id] }
      expect(ids).to include("ISO_SHALL_NOT_MUST")
    end

    it "accepts explicit rule ids" do
      findings = Kotoshu.grammar_check(text, rules: ["ISO_SHALL_NOT_MUST"])
      expect(findings.map { |f| f[:rule_id] }).to eq(["ISO_SHALL_NOT_MUST"])
    end

    it "raises UnknownRuleError for an unknown rule id" do
      expect { Kotoshu.grammar_check(text, rules: ["NO_SUCH_RULE"]) }
        .to raise_error(Kotoshu::Grammar::UnknownRuleError, /NO_SUCH_RULE/)
    end

    it "carries severity, rationale and 1-based line/column on findings" do
      finding = Kotoshu.grammar_check(text, profile: :iso).first
      expect(finding[:severity]).to eq("error")
      expect(finding[:rationale]).to be_a(String)
      expect(finding[:line]).to eq(1)
      expect(finding[:column]).to be >= 1
    end

    it "documents the rules through Kotoshu.rule_pack" do
      doc = Kotoshu.rule_pack("legal")
      ids = doc["rules"].map { |rule| rule["id"] }
      expect(ids).to include("LEGAL_SHALL_NOT_MUST", "LEGAL_DEFINED_TERM_CASE")
      doc["rules"].each do |rule|
        expect(rule["rationale"]).to be_a(String)
        expect(rule["rationale"]).not_to be_empty
      end
    end
  end

  describe "AsciiDoc awareness" do
    let(:source) do
      <<~ADOC
        = Calibration Of Instruments

        :doctype: standard

        The device must work.

        [source,ruby]
        ----
        # The device must fail here (ISO9001:2015)
        puts "Shall be ignored"
        ----

        ++++
        The device must work in a passthrough.
        ++++

        ....
        The device must work in a literal block.
        ....

        The device shall work.
      ADOC
    end

    it "checks only prose and skips source, listing, passthrough, attribute entries" do
      findings = Kotoshu.grammar_check(source, profile: :iso, format: :asciidoc)
      ids = findings.map { |f| f[:rule_id] }
      expect(ids).to include("ISO_SHALL_NOT_MUST", "ISO_TITLE_CASE")
      expect(ids).not_to include("ISO_STANDARD_REFERENCE")
      must = findings.select { |f| f[:rule_id] == "ISO_SHALL_NOT_MUST" }
      expect(must.length).to eq(1)
      expect(must.first[:line]).to eq(5)
      expect(must.first[:target_word]).to eq("must")
    end

    it "sniffs AsciiDoc markup with format: :auto" do
      findings = Kotoshu.grammar_check(source, profile: :iso, format: :auto)
      expect(findings.map { |f| f[:rule_id] }).to include("ISO_SHALL_NOT_MUST")
    end

    it "honors an inline disable directive naming the rule id" do
      text = "// kotoshu:disable-next-line ISO_SHALL_NOT_MUST\nThe device must work.\n\nThe device must work.\n"
      findings = Kotoshu.grammar_check(text, profile: :iso, format: :asciidoc)
      expect(findings.map { |f| [f[:rule_id], f[:line]] }).to eq([["ISO_SHALL_NOT_MUST", 4]])
    end

    it "honors a Markdown HTML-comment disable directive in plain text" do
      text = "<!-- kotoshu:disable-next-line ISO_SHALL_NOT_MUST -->\nThe device must work.\n"
      expect(Kotoshu.grammar_check(text, profile: :iso)).to be_empty
    end
  end

  describe "pack-specific behaviour" do
    it "flags an agentless modal in the OIML pack" do
      findings = Kotoshu.grammar_check("Shall be kept dry.", profile: :oiml)
      expect(findings.map { |f| f[:rule_id] }).to include("OIML_AGENT_STATED")
    end

    it "flags a fragment in the OIML pack" do
      findings = Kotoshu.grammar_check("The instrument in the protective case.", profile: :oiml)
      expect(findings.map { |f| f[:rule_id] }).to include("OIML_NO_FRAGMENTS")
    end

    it "flags an ambiguous 'may not' in the legal pack" do
      findings = Kotoshu.grammar_check("The buyer may not resell the goods.", profile: :legal)
      expect(findings.map { |f| f[:rule_id] }).to include("LEGAL_MAY_NOT")
    end

    it "checks AsciiDoc ordered list numbering from the document parser" do
      source = "= Agreement\n\n== Steps\n\n1. Sign the form.\n2. Pay the fee.\n4. Send the receipt.\n"
      findings = Kotoshu.grammar_check(source, profile: :legal, format: :asciidoc)
      numbering = findings.select { |f| f[:rule_id] == "LEGAL_NUMBERING_LIST" }
      expect(numbering.length).to eq(1)
      expect(numbering.first[:message]).to include("4")
      expect(numbering.first[:message]).to include("3")
    end

    it "checks AsciiDoc heading level skips from heading nodes" do
      source = "= Agreement\n\n=== Delivery\n\nText.\n"
      ids = Kotoshu.grammar_check(source, profile: :legal, format: :asciidoc)
        .map { |f| f[:rule_id] }
      expect(ids).to include("LEGAL_NUMBERING_HEADINGS")
    end
  end
end
