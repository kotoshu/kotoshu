# frozen_string_literal: true

require "spec_helper"
require "json"
require "kotoshu"

# Readability scores (issue #530): the formula outputs are compared
# with the independent reference implementation that generated
# spec/fixtures/readability-fixtures.json (plain Python, same
# documented formulas and syllable heuristic).
RSpec.describe Kotoshu::Grammar::Readability do
  let(:fixtures) do
    JSON.parse(File.read(File.expand_path("../../fixtures/readability-fixtures.json", __dir__)))
  end

  it "matches the reference implementation on every fixture" do
    fixtures.each do |fixture|
      actual = described_class.scores(fixture["text"], language: fixture["language"])
      expect(actual).to eq(fixture["expected"]), "fixture #{fixture['name']} diverged"
    end
  end

  it "names the formula and applicability for every score" do
    result = described_class.scores("The cat sat on the mat.", language: "en")
    expect(result["formulas"].keys).to contain_exactly(
      "fleschReadingEase", "fleschKincaidGrade", "lix",
      "automatedReadabilityIndex", "colemanLiauIndex"
    )
    expect(result["applicability"].values).to all(be(true))
    expect(result["advisory"]).to include("not a conformance test")
  end

  it "reports syllable-based scores as not applicable for non-English text" do
    fixture = fixtures.find { |f| f["language"] == "de" }
    result = described_class.scores(fixture["text"], language: "de")

    expect(result["fleschReadingEase"]).to be_nil
    expect(result["fleschKincaidGrade"]).to be_nil
    expect(result["applicability"]["fleschReadingEase"]).to be(false)
    expect(result["applicability"]["fleschKincaidGrade"]).to be(false)
    expect(result["applicability"]["lix"]).to be(true)
    expect(result["lix"]).to be_a(Float)
    expect(result["automatedReadabilityIndex"]).to be_a(Float)
    expect(result["colemanLiauIndex"]).to be_a(Float)
  end

  it "scores each paragraph separately with offsets" do
    fixture = fixtures.find { |f| f["name"] == "moderate" }
    result = described_class.scores(fixture["text"], language: "en")

    expect(result["paragraphs"].length).to eq(2)
    result["paragraphs"].each do |para|
      expect(para).to include("index", "startOffset", "endOffset", "words",
                              "sentences", "fleschReadingEase", "lix")
      expect(fixture["text"][para["startOffset"]..para["endOffset"]]).not_to be_empty
    end
  end

  it "counts English syllables with the documented heuristic" do
    expect(described_class.syllables("cat")).to eq(1)
    expect(described_class.syllables("table")).to eq(2)
    expect(described_class.syllables("make")).to eq(1)
    expect(described_class.syllables("committee")).to eq(3)
  end

  it "reads only prose from an AsciiDoc source" do
    source = "= Title\n\n----\nputs \"a very long code line with many many words\"\n----\n\nThe cat sat on the mat.\n"
    result = Kotoshu.readability(source, language: "en", format: :asciidoc)
    expect(result["words"]).to eq(6)
    expect(result["sentences"]).to eq(1)
  end
end
