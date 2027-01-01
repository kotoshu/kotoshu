# frozen_string_literal: true

require "spec_helper"
require "yaml"
require_relative "../../support/workflow_fixture"

# Pinned taxonomy and mapping tests (issue #526): the class list, the
# rationale/why tables, every GECToR label family the English models
# emit, and every shipped rule ID.
RSpec.describe Kotoshu::Explain::Taxonomy do
  describe "the taxonomy table" do
    it "defines the eleven classes in canonical order" do
      expect(described_class::CLASSES).to eq(
        %w[tense agreement article preposition plural word_form
           word_choice spelling punctuation capitalisation other]
      )
    end

    it "gives every class a name, a short why and a rationale" do
      described_class::CLASSES.each do |klass|
        expect(described_class::NAMES[klass]).to be_a(String)
        expect(described_class::WHY[klass]).to be_a(String)
        expect(described_class::RATIONALE[klass]).to be_a(String)
      end
    end

    it "versions the taxonomy" do
      expect(described_class::VERSION).to eq("1")
    end
  end
end

RSpec.describe Kotoshu::Explain::Classifier do
  def classify(label, **opts)
    described_class.classify_label(label, **opts)
  end

  describe "GECToR label mapping (pinned)" do
    it "ignores $KEEP" do
      expect(classify("$KEEP")).to be_nil
      expect(classify(nil)).to be_nil
    end

    {
      "$TRANSFORM_CASE_CAPITALIZE" => "capitalisation",
      "$TRANSFORM_CASE_LOWER" => "capitalisation",
      "$TRANSFORM_VERB_S" => "agreement",
      "$TRANSFORM_VERB_ED" => "tense",
      "$TRANSFORM_VERB_ING" => "tense",
      "$TRANSFORM_VERB_BASE" => "word_form"
    }.each do |label, expected|
      it "maps #{label} to #{expected}" do
        expect(classify(label)).to eq(expected)
      end
    end

    {
      "$APPEND_the" => "article",
      "$APPEND_a" => "article",
      "$APPEND_an" => "article",
      "$APPEND_in" => "preposition",
      "$APPEND_of" => "preposition",
      "$APPEND_." => "punctuation",
      "$APPEND_," => "punctuation",
      "$APPEND_'s" => "punctuation",
      "$APPEND_is" => "agreement",
      "$APPEND_was" => "agreement",
      "$APPEND_have" => "tense",
      "$APPEND_will" => "tense",
      "$APPEND_do" => "tense",
      "$APPEND_not" => "other",
      "$APPEND_people" => "other",
      "$APPEND_in the" => "preposition"
    }.each do |label, expected|
      it "maps #{label} to #{expected}" do
        expect(classify(label)).to eq(expected)
      end
    end

    {
      "the" => "article",
      "a" => "article",
      "in" => "preposition",
      "to" => "preposition",
      "," => "punctuation",
      "?" => "punctuation",
      "is" => "agreement",
      "was" => "agreement",
      "have" => "tense",
      "must" => "tense",
      "very" => "other"
    }.each do |before, expected|
      it "maps $DELETE of #{before.inspect} to #{expected}" do
        expect(classify("$DELETE", before: before, after: "")).to eq(expected)
      end
    end

    {
      "$MERGE_something" => "spelling",
      "$MERGE_website" => "spelling",
      "$MERGE_." => "punctuation",
      "$MERGE_...." => "punctuation",
      "$MERGE_I'm" => "punctuation"
    }.each do |label, expected|
      it "maps #{label} to #{expected}" do
        expect(classify(label)).to eq(expected)
      end
    end

    {
      ["$REPLACE_a", "the", "a"] => "article",
      ["$REPLACE_an", "a", "an"] => "article",
      ["$REPLACE_the", "an", "the"] => "article",
      ["$REPLACE_this", "these", "this"] => "article",
      ["$REPLACE_at", "in", "at"] => "preposition",
      ["$REPLACE_to", "of", "to"] => "preposition",
      ["$REPLACE_.", "?", "."] => "punctuation",
      ["$REPLACE_,", "?", ","] => "punctuation",
      ["$REPLACE_there", "their", "there"] => "word_choice",
      ["$REPLACE_it's", "its", "it's"] => "word_choice",
      ["$REPLACE_too", "to", "too"] => "word_choice",
      ["$REPLACE_than", "then", "than"] => "word_choice",
      ["$REPLACE_effect", "affect", "effect"] => "word_choice",
      ["$REPLACE_went", "go", "went"] => "tense",
      ["$REPLACE_saw", "see", "saw"] => "tense",
      ["$REPLACE_walked", "walk", "walked"] => "tense",
      ["$REPLACE_going", "go", "going"] => "word_form",
      ["$REPLACE_bigger", "big", "bigger"] => "word_form",
      ["$REPLACE_books", "book", "books"] => "plural",
      ["$REPLACE_book", "books", "book"] => "plural",
      ["$REPLACE_I", "i", "I"] => "capitalisation",
      ["$REPLACE_hello", "Hello", "hello"] => "capitalisation"
    }.each do |(label, before, after), expected|
      it "maps #{label} (#{before} -> #{after}) to #{expected}" do
        expect(classify(label, before: before, after: after)).to eq(expected)
      end
    end

    it "maps a 3sg replacement after a subject pronoun to agreement" do
      expect(classify("$REPLACE_goes", before: "go", after: "goes", prev_word: "He")).to eq("agreement")
      expect(classify("$REPLACE_go", before: "goes", after: "go", prev_word: "They")).to eq("agreement")
    end

    it "maps an s-form replacement in noun position to plural" do
      expect(classify("$REPLACE_books", before: "book", after: "books", prev_word: "many")).to eq("plural")
      expect(classify("$REPLACE_book", before: "books", after: "book", prev_word: "some")).to eq("plural")
    end

    it "separates spelling from word choice with the dictionary predicate" do
      known = ->(word) { %w[receive from form].include?(word) }
      expect(classify("$REPLACE_receive", before: "recieve", after: "receive",
                                          known_word: known)).to eq("spelling")
      expect(classify("$REPLACE_from", before: "form", after: "from",
                                       known_word: known)).to eq("word_choice")
      expect(classify("$REPLACE_receive", before: "recieve", after: "receive")).to eq("word_choice")
    end
  end

  describe "closed-class tagger label names" do
    {
      "$AGREEMENT_WAS_WERE" => "agreement",
      "$TENSE_WAS_WERE" => "tense",
      "$ARTICLE_A_AN" => "article",
      "$DETERMINER_THIS_THESE" => "article",
      "$PREPOSITION_IN_ON" => "preposition",
      "$PLURAL_BOOK" => "plural",
      "$WORD_FORM_X" => "word_form",
      "$WORD_CHOICE_X" => "word_choice",
      "$SPELLING_X" => "spelling",
      "$PUNCT_COMMA" => "punctuation",
      "$CAPITALIZATION_I" => "capitalisation",
      "$UNKNOWN_CLASS" => "other"
    }.each do |label, expected|
      it "maps #{label} to #{expected}" do
        expect(classify(label)).to eq(expected)
      end
    end
  end

  describe "rule-ID mapping (pinned)" do
    {
      ["EN_SV_AGREEMENT_3SG", "agreement"] => "agreement",
      ["EN_WAS_PLURAL", "agreement"] => "agreement",
      ["EN_THERE_IS_PLURAL", "agreement"] => "agreement",
      ["EN_HAS_PLURAL", "agreement"] => "plural",
      ["EN_A_PLURAL", "agreement"] => "plural",
      ["EN_DOES_PLURAL", "agreement"] => "plural",
      ["EN_HAVE_WENT", "agreement"] => "tense",
      ["EN_IS_ATE", "agreement"] => "tense",
      ["EN_IS_BEEN", "agreement"] => "tense",
      ["EN_LOST_LOSE_TENSE", "confusion"] => "tense",
      ["EN_A_AN_VOWEL", "articles"] => "article",
      ["EN_A_VS_AN", "articles"] => "article",
      ["EN_IN_REGARDS_TO", "style"] => "preposition",
      ["EN_GOOD_IN_MATH", "prepositions"] => "preposition",
      ["EN_DISCUSS_ABOUT", "prepositions"] => "preposition",
      ["EN_COULD_OF", "grammar"] => "word_choice",
      ["EN_THERE_THEIR", "confusion"] => "word_choice",
      ["EN_ITS_IT_S", "confusion"] => "word_choice",
      ["EN_AFFECT_EFFECT", "confusion"] => "word_choice",
      ["EN_MORE_THEN", "grammar"] => "word_choice",
      ["EN_DOUBLE_PUNCT", "punctuation"] => "punctuation",
      ["EN_LOWER_I", "capitalization"] => "capitalisation",
      ["EN_SENTENCE_START_CAP", "capitalization"] => "capitalisation",
      ["EN_ALOT", "grammar"] => "spelling",
      ["EN_A_LOT_OF_WORD", "style"] => "spelling",
      ["EN_EACHOTHER", "style"] => "spelling",
      ["EN_MORE_BETTER", "style"] => "word_form",
      ["EN_BETWEEN_YOU_AND_I", "style"] => "word_form",
      ["EN_MY_FRIEND_AND_ME", "agreement"] => "word_form",
      ["EN_BEEN_BEING", "confusion"] => "word_form",
      ["EN_SUPPOSE_TO", "grammar"] => "word_form",
      ["EN_ATM_MACHINE", "redundancy"] => "other",
      ["EN_DOUBLE_NEGATIVE", "style"] => "other",
      ["EN_COULD_CARE_LESS", "grammar"] => "other"
    }.each do |(rule_id, category), expected|
      it "maps #{rule_id} (#{category}) to #{expected}" do
        expect(described_class.classify_rule(rule_id, category: category)).to eq(expected)
      end
    end

    it "maps the multilingual pack categories" do
      expect(described_class.classify_rule("DE_SEIT_SEID_TIME", category: "confusion")).to eq("word_choice")
      expect(described_class.classify_rule("DE_ICH_IST", category: "agreement")).to eq("agreement")
      expect(described_class.classify_rule("ES_TAMBIEN", category: "accents")).to eq("spelling")
      expect(described_class.classify_rule("ES_A_EL", category: "contractions")).to eq("word_form")
      expect(described_class.classify_rule("IT_APOSTROPHE", category: "apostrophes")).to eq("punctuation")
      expect(described_class.classify_rule("UR_VOICE_ORDER", category: "word-order")).to eq("other")
    end

    it "fallbacks on ID shape when no category is given" do
      expect(described_class.classify_rule("XX_SV_AGREEMENT_3SG")).to eq("agreement")
      expect(described_class.classify_rule("XX_DOUBLE_PUNCT")).to eq("punctuation")
      expect(described_class.classify_rule("XX_TENSE_MIX")).to eq("tense")
      expect(described_class.classify_rule("XX_MYSTERY")).to eq("other")
    end
  end

  describe "coverage of every shipped rule" do
    def shipped_rules
      root = File.expand_path("../../../lib/kotoshu/grammar/rules", __dir__)
      Dir.glob(File.join(root, "*", "*.yml")).flat_map do |file|
        entries = YAML.load_file(file)
        next [] unless entries.is_a?(Array)

        entries.select { |entry| entry.is_a?(Hash) && entry["pattern"] }
      end
    end

    def envelope_rules
      path = File.expand_path("../../../data/en/grammar/rules.yaml", __dir__)
      config = YAML.load_file(path)
      config.fetch("rules")
    end

    it "maps every pattern rule in every language pack to a taxonomy class" do
      rules = shipped_rules
      expect(rules.size).to be > 200
      mapped = rules.to_h do |rule|
        [rule["id"], described_class.classify_rule(rule["id"], category: rule["category"])]
      end
      expect(mapped.values.uniq - Kotoshu::Explain::Taxonomy::CLASSES).to eq([])
      expect(mapped.keys.uniq.size).to eq(rules.size)
    end

    it "maps every legacy envelope rule to a taxonomy class" do
      rules = envelope_rules
      expect(rules.size).to be >= 30
      rules.each do |rule|
        klass = described_class.classify_rule(rule["id"], category: rule["category"])
        expect(Kotoshu::Explain::Taxonomy::CLASSES).to include(klass)
      end
      by_id = envelope_rules.to_h { |r| [r["id"], described_class.classify_rule(r["id"], category: r["category"])] }
      expect(by_id["EN_A_VS_AN"]).to eq("article")
      expect(by_id["EN_SENTENCE_START_CAP"]).to eq("capitalisation")
      expect(by_id["EN_ALOT"]).to eq("spelling")
    end

    it "leaves no English rule without a specific match" do
      en = shipped_rules.select { |rule| rule["language"] == "en" }
      expect(en.size).to eq(150)
      classes = en.map { |rule| described_class.classify_rule(rule["id"], category: rule["category"]) }.tally
      expect(classes.keys - Kotoshu::Explain::Taxonomy::CLASSES).to eq([])
      # Pin the per-class distribution so a mapping change is visible.
      expect(classes).to eq(
        "agreement" => 14,
        "preposition" => 19,
        "word_choice" => 39,
        "article" => 6,
        "plural" => 4,
        "capitalisation" => 6,
        "tense" => 11,
        "punctuation" => 4,
        "spelling" => 5,
        "other" => 33,
        "word_form" => 9
      )
    end
  end
end
