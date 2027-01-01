# frozen_string_literal: true

require "kotoshu"

# Direct spec for Algorithms::Metaphone — the original Metaphone-class
# phonetic encoder for English and German. Reference pairs are the
# standard sound-alike sets the rules target; exact codes pin the
# documented rule table in the source.
RSpec.describe Kotoshu::Algorithms::Metaphone do
  describe ".code (English)" do
    it "returns the empty string for nil or letter-less input" do
      expect(described_class.code(nil)).to eq("")
      expect(described_class.code("")).to eq("")
      expect(described_class.code("123-456")).to eq("")
    end

    it "is case-insensitive and strips non-letters" do
      expect(described_class.code("smith")).to eq("SM0")
      expect(described_class.code("S-m-i-t-h")).to eq("SM0")
    end

    it "encodes the canonical reference words" do
      expect(described_class.code("Smith")).to eq("SM0")
      expect(described_class.code("knight")).to eq("NT")
      expect(described_class.code("phone")).to eq("FN")
      expect(described_class.code("write")).to eq("RT")
      expect(described_class.code("dumb")).to eq("TM")
      expect(described_class.code("thumb")).to eq("0M")
      expect(described_class.code("Xavier")).to eq("SFR")
      expect(described_class.code("xylophone")).to eq("SLFN")
      expect(described_class.code("edge")).to eq("EJ")
      expect(described_class.code("judge")).to eq("J")
      expect(described_class.code("vision")).to eq("FXN")
      expect(described_class.code("ghost")).to eq("KST")
      expect(described_class.code("through")).to eq("0R")
      expect(described_class.code("Mississippi")).to eq("MSP")
    end

    it "equates standard sound-alike reference pairs" do
      pairs = [
        %w[Smith Smyth],
        %w[knight night],
        %w[phone fone],
        %w[write rite],
        %w[gnat nat],
        %w[knot not],
        %w[Schmidt Schmitt],
        %w[Xavier Zavier],
        %w[ghost gost],
        %w[laugh laff],
        %w[cough coff],
        %w[rough ruff],
        %w[tough tuff],
        %w[enough enuff],
        %w[through thru],
        %w[receive recieve],
        %w[logic logik],
        %w[Catherine Katherine],
        %w[Stephan Stefan],
        %w[apple aple]
      ]
      pairs.each do |left, right|
        expect(described_class.code(left))
          .to eq(described_class.code(right)), "#{left} / #{right}"
      end
    end
  end

  describe ".code (German)" do
    it "selects the German rules from the language code" do
      %w[de DE de-DE de_AT].each do |lang|
        expect(described_class.code("Schmidt", language: lang)).to eq("XMT")
      end
      expect(described_class.code("Smith", language: :en)).to eq("SM0")
    end

    it "encodes the reference words" do
      expect(described_class.code("Müller", language: :de)).to eq("MLR")
      expect(described_class.code("Schmidt", language: :de)).to eq("XMT")
      expect(described_class.code("Straße", language: :de)).to eq("STRS")
      expect(described_class.code("Weiß", language: :de)).to eq("FS")
      expect(described_class.code("Theorie", language: :de)).to eq("TR")
    end

    it "equates umlaut, sharp-s and devoicing variants" do
      pairs = [
        %w[Müller Mueller],
        %w[Schmidt Schmitt],
        %w[Straße Strasse],
        %w[Weiß Weiss],
        %w[Maier Mayer],
        %w[Maier Meier],
        %w[Physik Füsik],
        %w[Theorie Teorie],
        %w[Rat Rad],
        %w[Bund Bunt],
        %w[König Koenig],
        %w[für fuer],
        %w[Quelle Kelle]
      ]
      pairs.each do |left, right|
        expect(described_class.code(left, language: :de))
          .to eq(described_class.code(right, language: :de)), "#{left} / #{right}"
      end
    end

    it "returns the empty string for letter-less input" do
      expect(described_class.code("123", language: :de)).to eq("")
      expect(described_class.code(nil, language: :de)).to eq("")
    end
  end

  describe ".encode" do
    it "is an alias for .code" do
      expect(described_class.encode("Smith")).to eq("SM0")
      expect(described_class.encode("Schmidt", language: :de)).to eq("XMT")
    end
  end
end
