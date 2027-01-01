# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"

# Integration specs for the opt-in local learner in the suggest path
# (#532): the default is a byte-identical passthrough; with
# Configuration#personalization on, accepted suggestions reorder the
# slate; and the phonetic_algorithm configuration reaches the
# PhoneticStrategy.
RSpec.describe "Spellchecker personalization and phonetic_algorithm" do
  let(:tmpdir) { Dir.mktmpdir("kotoshu-spellchecker-personalization") }
  let(:learner_path) { File.join(tmpdir, "personalization.json") }
  let(:dictionary) do
    Kotoshu::Dictionary::PlainText.from_words(
      %w[the ten tea tech tell hello help held],
      language_code: "en"
    )
  end

  around do |example|
    old_path = ENV.fetch("KOTOSHU_PERSONALIZATION_PATH", nil)
    old_switch = ENV.fetch("KOTOSHU_PERSONALIZATION", nil)
    ENV["KOTOSHU_PERSONALIZATION_PATH"] = learner_path
    begin
      example.run
    ensure
      ENV["KOTOSHU_PERSONALIZATION_PATH"] = old_path
      ENV["KOTOSHU_PERSONALIZATION"] = old_switch
    end
  end

  after { FileUtils.rm_rf(tmpdir) if File.exist?(tmpdir) }

  describe "off switch (default)" do
    it "returns the base slate untouched and writes no learner file" do
      config = Kotoshu::Configuration.new
      expect(config.personalization).to be(false)
      spellchecker = Kotoshu::Spellchecker.new(dictionary: dictionary, config: config)

      base = spellchecker.generator.generate("teh", max_suggestions: 5)
      result = spellchecker.suggest("teh", max_suggestions: 5)

      expect(result.map(&:word)).to eq(base.map(&:word))
      expect(result.map(&:confidence)).to eq(base.map(&:confidence))
      expect(File.exist?(learner_path)).to be(false)
    end
  end

  describe "enabled" do
    let(:config) do
      Kotoshu::Configuration.new.tap { |c| c.personalization = true }
    end

    let(:spellchecker) { Kotoshu::Spellchecker.new(dictionary: dictionary, config: config) }

    it "puts a previously accepted correction first for the same typo" do
      base = spellchecker.suggest("teh", max_suggestions: 5).to_words
      accepted = base.last
      expect(accepted).not_to eq(base.first)

      Kotoshu::Personalization.new(path: learner_path).record_accept("teh", accepted)
      result = spellchecker.suggest("teh", max_suggestions: 5).to_words

      expect(result.first).to eq(accepted)
    end

    it "re-inserts an accepted correction absent from the base slate" do
      Kotoshu::Personalization.new(path: learner_path).record_accept("teh", "zebra")
      result = spellchecker.suggest("teh", max_suggestions: 5).to_words
      expect(result.first).to eq("zebra")
    end
  end

  describe "phonetic_algorithm plumbing" do
    let(:soundalike_dictionary) do
      Kotoshu::Dictionary::PlainText.from_words(
        %w[phone fone],
        language_code: "en"
      )
    end

    def phonetic_strategy(checker)
      checker.generator.strategy.strategies
        .find { |s| s.is_a?(Kotoshu::Suggestions::Strategies::PhoneticStrategy) }
    end

    it "defaults to Soundex (no phone match for fone)" do
      config = Kotoshu::Configuration.new
      checker = Kotoshu::Spellchecker.new(dictionary: soundalike_dictionary, config: config)
      strategy = phonetic_strategy(checker)
      context = Kotoshu::Suggestions::Context.new(word: "fone", dictionary: soundalike_dictionary)
      expect(strategy.generate(context).to_words).not_to include("phone")
    end

    it "passes KOTOSHU_PHONETIC_ALGORITHM=metaphone through to the strategy" do
      old = ENV.fetch("KOTOSHU_PHONETIC_ALGORITHM", nil)
      begin
        ENV["KOTOSHU_PHONETIC_ALGORITHM"] = "metaphone"
        config = Kotoshu::Configuration.new
        checker = Kotoshu::Spellchecker.new(dictionary: soundalike_dictionary, config: config)
        strategy = phonetic_strategy(checker)
        context = Kotoshu::Suggestions::Context.new(word: "fone", dictionary: soundalike_dictionary)
        expect(strategy.generate(context).to_words).to include("phone")
      ensure
        ENV["KOTOSHU_PHONETIC_ALGORITHM"] = old
      end
    end
  end
end
