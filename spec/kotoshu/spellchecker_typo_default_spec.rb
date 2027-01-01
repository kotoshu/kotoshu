# frozen_string_literal: true

require "spec_helper"

# Per-language typo-retrieval default (#532): English is on by default
# when its artifacts are cached (measured gain on the public split); other
# languages remain opt-in via KOTOSHU_TYPO_RETRIEVAL / typo_retrieval, and
# an explicit KOTOSHU_TYPO_RETRIEVAL=false switches the layer off.
#
# The engine is injected by subclassing Spellchecker over a real Struct
# engine — no doubles.
RSpec.describe "Typo retrieval per-language default" do
  # Real minimal engine object: returns its words as a ranked slate.
  FakeTypoEngine = Struct.new(:words) do
    def suggest(_word, max_suggestions: nil)
      limit = max_suggestions || 5
      suggestions = words.first(limit).each_with_index.map do |w, i|
        Kotoshu::Suggestions::Suggestion.new(
          word: w, distance: 0, confidence: 0.9 - (i * 0.01), source: :typo_retrieval
        )
      end
      Kotoshu::Suggestions::SuggestionSet.new(suggestions, max_size: limit, ranked: true)
    end
  end

  class TypoStubSpellchecker < Kotoshu::Spellchecker
    attr_accessor :fake_engine

    private

    def typo_retrieval_engine
      @fake_engine
    end
  end

  let(:dictionary) do
    Kotoshu::Dictionary::PlainText.from_words(%w[hello help held], language_code: "en")
  end

  let(:base) do
    Kotoshu::Suggestions::SuggestionSet.from_words(
      %w[help held], source: :test, max_size: 5
    )
  end

  let(:engine) { FakeTypoEngine.new(%w[hello]) }

  around do |example|
    old_flag = ENV.fetch("KOTOSHU_TYPO_RETRIEVAL", nil)
    old_langs = ENV.fetch("KOTOSHU_TYPO_RETRIEVAL_LANGUAGES", nil)
    ENV.delete("KOTOSHU_TYPO_RETRIEVAL")
    ENV.delete("KOTOSHU_TYPO_RETRIEVAL_LANGUAGES")
    begin
      example.run
    ensure
      ENV["KOTOSHU_TYPO_RETRIEVAL"] = old_flag
      ENV["KOTOSHU_TYPO_RETRIEVAL_LANGUAGES"] = old_langs
    end
  end

  def checker(config)
    TypoStubSpellchecker.new(dictionary: dictionary, config: config).tap do |c|
      c.fake_engine = engine
    end
  end

  it "enables English by default when the engine resolves" do
    config = Kotoshu::Configuration.new
    config.language = "en-US"
    expect(config.typo_retrieval).to be(false)
    expect(config.typo_retrieval_languages).to eq(["en"])

    merged = checker(config).merge_typo_retrieval(base, "helo", max_suggestions: 5)
    expect(merged.to_words.first).to eq("hello")
  end

  it "leaves other languages opt-in" do
    config = Kotoshu::Configuration.new
    config.language = "de"
    merged = checker(config).merge_typo_retrieval(base, "helo", max_suggestions: 5)
    expect(merged).to be(base)
  end

  it "force-enables any language when typo_retrieval is true" do
    config = Kotoshu::Configuration.new
    config.language = "de"
    config.typo_retrieval = true
    merged = checker(config).merge_typo_retrieval(base, "helo", max_suggestions: 5)
    expect(merged.to_words.first).to eq("hello")
  end

  it "switches off with KOTOSHU_TYPO_RETRIEVAL=false even for English" do
    ENV["KOTOSHU_TYPO_RETRIEVAL"] = "false"
    config = Kotoshu::Configuration.new
    config.language = "en"
    merged = checker(config).merge_typo_retrieval(base, "helo", max_suggestions: 5)
    expect(merged).to be(base)
  end

  it "switches off for English when typo_retrieval_languages is empty" do
    config = Kotoshu::Configuration.new(typo_retrieval_languages: [])
    config.language = "en"
    merged = checker(config).merge_typo_retrieval(base, "helo", max_suggestions: 5)
    expect(merged).to be(base)
  end

  it "honours KOTOSHU_TYPO_RETRIEVAL_LANGUAGES" do
    ENV["KOTOSHU_TYPO_RETRIEVAL_LANGUAGES"] = "de, en"
    config = Kotoshu::Configuration.new
    expect(config.typo_retrieval_languages).to eq(%w[de en])

    ENV["KOTOSHU_TYPO_RETRIEVAL_LANGUAGES"] = ""
    expect(Kotoshu::Configuration.new.typo_retrieval_languages).to eq([])
  end

  it "falls back to the base slate when no engine resolves" do
    config = Kotoshu::Configuration.new
    config.language = "en"
    plain = TypoStubSpellchecker.new(dictionary: dictionary, config: config)
    merged = plain.merge_typo_retrieval(base, "helo", max_suggestions: 5)
    expect(merged).to be(base)
  end
end
