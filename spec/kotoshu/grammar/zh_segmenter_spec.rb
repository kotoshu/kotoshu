# frozen_string_literal: true

require_relative "../../spec_helper"
require "yeptris"

RSpec.describe Kotoshu::Grammar::ZhSegmenter, :cjk do
  DICT = File.expand_path("~/.cache/kotoshu-gec/cjk/zh_dict.txt", __dir__)
  FIXTURES = File.expand_path("../../fixtures/zh_segment_fixtures.json", __dir__)

  before do
    skip "zh dict not built (see TODO.multilang-grammar/05)" unless File.exist?(DICT)
  end

  it "reproduces jieba 0.42.1 DAG cut byte-identically on frozen fixtures" do
    seg = described_class.new(DICT)
    cases = Yeptris::JSON.load(File.read(FIXTURES))["sentences"]
    cases.each do |c|
      expect(seg.segment(c["text"])).to eq(c["seg"])
    end
  end

  it "splits known compounds and keeps punctuation as single tokens" do
    seg = described_class.new(DICT)
    expect(seg.segment("今天天气很好。")).to eq(%w[今天天气 很 好 。])
  end

  it "keeps Latin letters and other non-Han characters in the token stream" do
    seg = described_class.new(DICT)
    text = "今天ABC天气很好milk测试。"
    tokens = seg.segment(text)
    expect(tokens.join).to eq(text)
    expect(tokens).to include("A", "B", "C", "m", "i", "l", "k")
  end
end
