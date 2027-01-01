# frozen_string_literal: true

require "kotoshu"

# Specs for Configuration as an injectable dependency (TODO.impl/56
# T5.2 stepping stone).
#
# The full T5.2 goal is to drop the Configuration.instance singleton
# entirely and require every caller to pass an explicit Configuration.
# This PR adds the writer that makes the singleton injectable (so
# tests can swap configurations without process-global state bleeding
# across examples), plus explicit specs covering both the singleton
# path and the explicit-config path through Spellchecker.
RSpec.describe "Configuration as data" do
  after { Kotoshu::Configuration.reset }

  it "defaults the deprecated dictionaries_url to the live v1 branch (plan 145)" do
    expect(Kotoshu::Configuration.new.dictionaries_url)
      .to end_with("kotoshu/dictionaries/v1")
  end

  describe "Kotoshu.configuration / Kotoshu.configuration=" do
    it "exposes the process-default Configuration" do
      expect(Kotoshu.configuration).to be_a(Kotoshu::Configuration)
    end

    it "configuration= replaces the process default" do
      replacement = Kotoshu::Configuration.new
      replacement.max_suggestions = 99
      Kotoshu.configuration = replacement
      expect(Kotoshu.configuration.max_suggestions).to eq(99)
      expect(Kotoshu.configuration).to be(replacement)
    end

    it "configuration= rejects a non-Configuration argument" do
      expect { Kotoshu.configuration = "not a config" }
        .to raise_error(ArgumentError, /must be a Configuration instance/)
    end

    it "Configuration.instance= also replaces the default" do
      replacement = Kotoshu::Configuration.new
      Kotoshu::Configuration.instance = replacement
      expect(Kotoshu::Configuration.instance).to be(replacement)
    end

    it "Configuration.instance= rejects a non-Configuration argument" do
      expect { Kotoshu::Configuration.instance = nil }
        .to raise_error(ArgumentError, /must be a Configuration/)
    end
  end

  describe "Spellchecker with an explicit Configuration" do
    let(:dictionary) do
      Kotoshu::Dictionary::Custom.new(words: %w[hello world ruby], language_code: "en")
    end

    it "uses the injected Configuration rather than the singleton" do
      config = Kotoshu::Configuration.new
      config.max_suggestions = 7

      spellchecker = Kotoshu::Spellchecker.new(dictionary: dictionary, config: config)

      expect(spellchecker.config).to be(config)
      expect(spellchecker.config.max_suggestions).to eq(7)
    end

    it "falls back to a fresh Configuration when none is given" do
      spellchecker = Kotoshu::Spellchecker.new(dictionary: dictionary)
      expect(spellchecker.config).to be_a(Kotoshu::Configuration)
    end
  end

  describe "Configuration.reset (cleanup)" do
    it "rebuilds the process default from scratch" do
      Kotoshu.configuration.max_suggestions = 42
      Kotoshu::Configuration.reset
      expect(Kotoshu.configuration.max_suggestions).to eq(Kotoshu::Configuration::DEFAULTS[:max_suggestions])
    end
  end
end

RSpec.describe "phonetic_algorithm and personalization options" do
  it "defaults phonetic_algorithm to soundex and personalization to off" do
    config = Kotoshu::Configuration.new
    expect(config.phonetic_algorithm).to eq("soundex")
    expect(config.personalization).to be(false)
  end

  it "reads KOTOSHU_PHONETIC_ALGORITHM and KOTOSHU_PERSONALIZATION" do
    old_alg = ENV.fetch("KOTOSHU_PHONETIC_ALGORITHM", nil)
    old_pers = ENV.fetch("KOTOSHU_PERSONALIZATION", nil)
    begin
      ENV["KOTOSHU_PHONETIC_ALGORITHM"] = "metaphone"
      ENV["KOTOSHU_PERSONALIZATION"] = "true"
      config = Kotoshu::Configuration.new
      expect(config.phonetic_algorithm).to eq("metaphone")
      expect(config.personalization).to be(true)
    ensure
      ENV["KOTOSHU_PHONETIC_ALGORITHM"] = old_alg
      ENV["KOTOSHU_PERSONALIZATION"] = old_pers
    end
  end

  it "round-trips through to_h" do
    config = Kotoshu::Configuration.new
    config.phonetic_algorithm = "metaphone"
    config.personalization = true
    expect(config.to_h[:phonetic_algorithm]).to eq("metaphone")
    expect(config.to_h[:personalization]).to be(true)
  end
end

RSpec.describe "typo_retrieval" do
  it "defaults to false" do
    expect(Kotoshu::Configuration::DEFAULTS[:typo_retrieval]).to be(false)
    expect(Kotoshu::Configuration.new.typo_retrieval).to be(false)
  end

  it "reads KOTOSHU_TYPO_RETRIEVAL" do
    prior = ENV.to_h
    begin
      ENV["KOTOSHU_TYPO_RETRIEVAL"] = "true"
      expect(Kotoshu::Configuration.new.typo_retrieval).to be(true)
      ENV["KOTOSHU_TYPO_RETRIEVAL"] = "false"
      expect(Kotoshu::Configuration.new.typo_retrieval).to be(false)
    ensure
      ENV.replace(prior)
    end
  end

  it "round-trips through to_h" do
    config = Kotoshu::Configuration.new
    config.typo_retrieval = true
    expect(config.to_h[:typo_retrieval]).to be(true)
  end
end
