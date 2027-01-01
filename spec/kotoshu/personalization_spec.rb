# frozen_string_literal: true

require "kotoshu"
require "tmpdir"
require "fileutils"

# Direct spec for Kotoshu::Personalization — the opt-in local learner.
# Uses real files in a tmpdir and an injected clock; no doubles.
RSpec.describe Kotoshu::Personalization do
  let(:tmpdir) { Dir.mktmpdir("kotoshu-personalization-spec") }
  let(:path) { File.join(tmpdir, "personalization.json") }
  let(:t0) { Time.utc(2027, 1, 2, 0, 0, 0) }

  after { FileUtils.rm_rf(tmpdir) if File.exist?(tmpdir) }

  def learner(now: t0)
    described_class.new(path: path, clock: -> { now })
  end

  def slate(*words)
    Kotoshu::Suggestions::SuggestionSet.from_words(words, source: :test, max_size: 10)
  end

  describe ".enabled?" do
    around do |example|
      original = ENV.fetch("KOTOSHU_PERSONALIZATION", nil)
      begin
        example.run
      ensure
        ENV["KOTOSHU_PERSONALIZATION"] = original
      end
    end

    it "is off by default" do
      ENV.delete("KOTOSHU_PERSONALIZATION")
      expect(described_class.enabled?).to be(false)
    end

    it "reads the KOTOSHU_PERSONALIZATION switch" do
      ENV["KOTOSHU_PERSONALIZATION"] = "true"
      expect(described_class.enabled?).to be(true)
      ENV["KOTOSHU_PERSONALIZATION"] = "false"
      expect(described_class.enabled?).to be(false)
    end

    it "prefers an explicit Configuration when given" do
      ENV.delete("KOTOSHU_PERSONALIZATION")
      config = Kotoshu::Configuration.new
      expect(described_class.enabled?(config)).to be(false)
      config.personalization = true
      expect(described_class.enabled?(config)).to be(true)
    end
  end

  describe "off switch" do
    around do |example|
      original = ENV.fetch("KOTOSHU_PERSONALIZATION", nil)
      ENV.delete("KOTOSHU_PERSONALIZATION")
      begin
        example.run
      ensure
        ENV["KOTOSHU_PERSONALIZATION"] = original
      end
    end

    it "records nothing and writes no file when disabled" do
      expect(described_class.record_accept("teh", "the", path: path)).to be(false)
      expect(described_class.record_word("kotoshu", path: path)).to be(false)
      expect(File.exist?(path)).to be(false)
    end

    it "returns the suggestion set untouched when nothing was learned" do
      base = slate("the", "ten", "tea")
      result = described_class.rerank(base, typo: "teh", language: "en", path: path)
      expect(result).to be(base)
    end
  end

  describe "#record_accept" do
    it "writes a versioned, pretty-printed JSON file under the configured path" do
      expect(learner.record_accept("teh", "The")).to be(true)
      data = JSON.parse(File.read(path))
      expect(data["version"]).to eq(described_class::VERSION)
      expect(data.dig("languages", "en", "pairs", "teh", "the", "weight")).to eq(1.0)
      expect(data.dig("languages", "en", "pairs", "teh", "the", "at")).to eq(t0.utc.iso8601)
    end

    it "ignores blank, non-letter, overlong and identity pairs" do
      expect(learner.record_accept(nil, "the")).to be(false)
      expect(learner.record_accept("teh", "")).to be(false)
      expect(learner.record_accept("123", "456")).to be(false)
      expect(learner.record_accept("teh", "the" * 30)).to be(false)
      expect(learner.record_accept("the", "the")).to be(false)
      expect(File.exist?(path)).to be(false)
    end

    it "accumulates repeated accepts, decaying the previous weight first" do
      learner.record_accept("teh", "the")
      learner(now: t0 + (30 * 86_400)).record_accept("teh", "the")
      data = JSON.parse(File.read(path))
      expect(data.dig("languages", "en", "pairs", "teh", "the", "weight")).to be_within(0.001).of(1.5)
    end

    it "caps the stored weight at MAX_WEIGHT" do
      current = t0
      10.times do
        described_class.new(path: path, clock: -> { current }).record_accept("teh", "the")
      end
      data = JSON.parse(File.read(path))
      expect(data.dig("languages", "en", "pairs", "teh", "the", "weight"))
        .to eq(described_class::MAX_WEIGHT)
    end

    it "prunes entries decayed below PRUNE_BELOW on the next write" do
      learner.record_accept("old", "older")
      later = t0 + (500 * 86_400)
      described_class.new(path: path, clock: -> { later }).record_accept("new", "newer")
      data = JSON.parse(File.read(path))
      expect(data.dig("languages", "en", "pairs", "old")).to be_nil
      expect(data.dig("languages", "en", "pairs", "new", "newer")).not_to be_nil
    end

    it "keeps languages in separate buckets" do
      learner.record_accept("teh", "the", language: "en")
      learner.record_accept("teh", "die", language: "de")
      data = JSON.parse(File.read(path))
      expect(data.dig("languages", "en", "pairs", "teh").keys).to eq(["the"])
      expect(data.dig("languages", "de", "pairs", "teh").keys).to eq(["die"])
    end
  end

  describe "#record_word" do
    it "stores language-neutral personal words in the * bucket" do
      expect(learner.record_word("Kotoshu")).to be(true)
      data = JSON.parse(File.read(path))
      expect(data.dig("languages", "*", "words", "kotoshu", "weight")).to eq(1.0)
    end

    it "stores a language-specific word when a language is given" do
      learner.record_word("Kotoshu", language: "en")
      data = JSON.parse(File.read(path))
      expect(data.dig("languages", "en", "words", "kotoshu")).not_to be_nil
    end
  end

  describe "#rerank" do
    before do
      learner.record_accept("teh", "ten")
      learner.record_word("kotoshu")
    end

    it "moves an accepted correction to the top for the same typo" do
      base = slate("tea", "tech", "ten", "the")
      result = learner.rerank(base, typo: "TEH", language: "en")
      expect(result.to_words.first).to eq("ten")
    end

    it "keeps the relative order of unboosted candidates" do
      base = slate("tea", "tech", "ten", "the")
      result = learner.rerank(base, typo: "teh", language: "en")
      expect(result.to_words).to eq(%w[ten tea tech the])
    end

    it "re-inserts an accepted correction the base slate dropped" do
      base = slate("tea", "tech", "the")
      result = learner.rerank(base, typo: "teh", language: "en")
      expect(result.to_words.first).to eq("ten")
      expect(result.to_words.size).to eq(4)
      injected = result.find { |s| s.word == "ten" }
      expect(injected.source).to eq("personalization")
      expect(injected.metadata[:learned]).to be(true)
    end

    it "boosts a learned personal word present in the slate" do
      base = slate("kotosh", "kotushu", "kotoshu", "kotoshi")
      result = learner.rerank(base, typo: "kotosh", language: "en")
      expect(result.to_words.first).to eq("kotoshu")
    end

    it "leaves unrelated typos and other languages in base order" do
      base = slate("tea", "tech", "the")
      expect(learner.rerank(base, typo: "xyzzy", language: "en").to_words)
        .to eq(base.to_words)
      expect(learner.rerank(base, typo: "teh", language: "de").to_words)
        .to eq(base.to_words)
    end

    it "forgets a signal once it decays below PRUNE_BELOW" do
      later = t0 + (200 * 86_400)
      stale = described_class.new(path: path, clock: -> { later })
      base = slate("tea", "tech", "ten", "the")
      expect(stale.rerank(base, typo: "teh", language: "en").to_words)
        .to eq(base.to_words)
    end

    it "weakens the boost with the decay half-life" do
      base = slate("tea", "tech", "ten", "the")
      # After one half-life the exact boost is 2.5, still ahead of the
      # unboosted tail; after two half-lives it is 1.25, still > 0.
      one_half = described_class.new(path: path, clock: -> { t0 + (30 * 86_400) })
      two_half = described_class.new(path: path, clock: -> { t0 + (60 * 86_400) })
      expect(one_half.rerank(base, typo: "teh", language: "en").to_words.first).to eq("ten")
      expect(two_half.rerank(base, typo: "teh", language: "en").to_words.first).to eq("ten")
    end

    it "returns an empty slate unchanged" do
      base = Kotoshu::Suggestions::SuggestionSet.empty
      expect(learner.rerank(base, typo: "teh", language: "en")).to be(base)
    end
  end

  describe "corrupt storage and reset" do
    it "treats an unreadable/corrupt learner file as empty" do
      File.write(path, "{not json")
      base = slate("the", "ten")
      expect(learner.rerank(base, typo: "teh", language: "en")).to be(base)
      expect(learner.summary).to eq({ pairs: 0, words: 0, languages: [] })
    end

    it "deletes the learner file on reset!" do
      learner.record_accept("teh", "the")
      expect(File.exist?(path)).to be(true)
      expect(learner.reset!).to be(true)
      expect(File.exist?(path)).to be(false)
      expect(learner.reset!).to be(false)
    end
  end

  describe ".summary" do
    it "counts active pairs and words" do
      learner.record_accept("teh", "the")
      learner.record_accept("teh", "ten")
      learner.record_word("kotoshu")
      summary = learner.summary
      expect(summary[:pairs]).to eq(2)
      expect(summary[:words]).to eq(1)
      expect(summary[:languages]).to contain_exactly("en", "*")
      expect(learner.summary(language: "en")[:pairs]).to eq(2)
    end
  end

  describe "PersonalDictionary hook" do
    around do |example|
      original_switch = ENV.fetch("KOTOSHU_PERSONALIZATION", nil)
      original_dic = ENV.fetch("KOTOSHU_PERSONAL_DIC", nil)
      original_path = ENV.fetch("KOTOSHU_PERSONALIZATION_PATH", nil)
      ENV["KOTOSHU_PERSONAL_DIC"] = File.join(tmpdir, "personal.dic")
      ENV["KOTOSHU_PERSONALIZATION_PATH"] = path
      begin
        example.run
      ensure
        ENV["KOTOSHU_PERSONALIZATION"] = original_switch
        ENV["KOTOSHU_PERSONAL_DIC"] = original_dic
        ENV["KOTOSHU_PERSONALIZATION_PATH"] = original_path
      end
    end

    it "records a personal dictionary add when personalization is enabled" do
      ENV["KOTOSHU_PERSONALIZATION"] = "true"
      Kotoshu::PersonalDictionary.add_word("Kotoshu")
      data = JSON.parse(File.read(path))
      expect(data.dig("languages", "*", "words", "kotoshu")).not_to be_nil
    end

    it "does not record when personalization is off" do
      ENV["KOTOSHU_PERSONALIZATION"] = "false"
      Kotoshu::PersonalDictionary.add_word("Kotoshu")
      expect(File.exist?(path)).to be(false)
    end
  end
end
