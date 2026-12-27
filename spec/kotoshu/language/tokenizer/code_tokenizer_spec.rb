# frozen_string_literal: true

require "spec_helper"

RSpec.describe Kotoshu::Language::Tokenizer::CodeTokenizer do
  subject(:tokenizer) { described_class.new }

  def words_of(source)
    tokenizer.tokenize_with_positions(source).map { |token| [token[:token], token[:start]] }
  end

  def lines_columns_of(source)
    tokenizer.tokenize_with_positions(source).map { |token| [token[:line], token[:column]] }
  end

  describe "splitting identifiers" do
    it "splits camelCase and PascalCase at lower-to-upper boundaries" do
      expect(words_of("fetchWroldData")).to eq([["fetch", 0], ["Wrold", 5], ["Data", 10]])
    end

    it "keeps an acronym run together and starts a word after it" do
      expect(words_of("HTMLInput")).to eq([["Input", 4]])
      expect(described_class.split_identifier("HTMLInput")).to eq(
        [["HTML", 0, false], ["Input", 4, false]]
      )
    end

    it "splits every underscore style" do
      expect(words_of("helo_world")).to eq([["helo", 0], ["world", 5]])
      expect(words_of("wrold_counter")).to eq([["wrold", 0], ["counter", 6]])
    end

    it "splits at letter and digit boundaries" do
      expect(described_class.split_identifier("camel2snake")).to eq(
        [["camel", 0, true], ["snake", 6, false]]
      )
    end

    it "covers prose in comments and string literals with the same walk" do
      source = "# a commment with a typo\nmessage = \"helo wrold\""
      expect(words_of(source)).to eq(
        [["commment", 4], ["typo", 20], ["message", 25], ["helo", 36], ["wrold", 41]]
      )
    end
  end

  describe "parts that are not words" do
    it "skips single letters, digits and empty parts" do
      expect(words_of("x = a1 + b_2")).to eq([])
    end

    it "skips a letter run glued to a digit run" do
      expect(words_of("utf8 sha256 base64")).to eq([])
      expect(words_of("encodeUtf8Value")).to eq([["encode", 0], ["Value", 10]])
    end

    it "skips short all-caps acronyms but checks longer capitals" do
      expect(words_of("HTML JSON UUID MAX_RETRY_COUNT DATABASE")).to eq([["DATABASE", 31]])
    end

    it "skips hex literals and hash-like runs" do
      expect(words_of("0xDEADBEEF deadbeefdeadbeef")).to eq([])
    end

    it "skips programming-language keywords" do
      expect(words_of("def end fn elif impl pub mut")).to eq([])
    end

    it "skips words inside URLs and email addresses" do
      source = "see https://github.com/kotoshu/kotoshu or mail me@example.com"
      expect(words_of(source)).to eq([["see", 0], ["mail", 42]])
    end
  end

  describe "positions" do
    it "reports the exact source offset of each part" do
      expect(words_of("  helloWrold")).to eq([["hello", 2], ["Wrold", 7]])
    end

    it "reports one-based line and column" do
      expect(lines_columns_of("a\n  fetchWroldData")).to eq([[2, 3], [2, 8], [2, 13]])
    end

    it "ends each token at start plus its length" do
      token = tokenizer.tokenize_with_positions("fetchWroldData")[1]
      expect([token[:start], token[:end]]).to eq([5, 10])
    end
  end

  describe "tokenize" do
    it "returns the words in source order" do
      expect(tokenizer.tokenize("helloWrold helo_world")).to eq(%w[hello Wrold helo world])
    end

    it "returns nothing for empty input" do
      expect(tokenizer.tokenize("")).to eq([])
      expect(tokenizer.tokenize_with_positions(nil)).to eq([])
    end
  end
end
