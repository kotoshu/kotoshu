# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

# Ractor compatibility of the public API.
#
# Ruby's Ractor isolation forbids a non-main Ractor from touching a
# class/module's mutable state: reading an unshareable constant or
# instance variable, or writing one, raises Ractor::IsolationError.
# Kotoshu keeps its per-Ractor caches (spellcheckers, the Configuration
# singleton, the registries, the LID/normalization memos) in
# RactorLocal storage and publishes its static tables shareable, so the
# public API answers the same from any Ractor. These specs freeze that
# contract.
#
# Ruby's Windows Ractor support is experimental and the parallel
# take/value path hangs there (ruby/ruby scheduler, not the engine —
# unix passes), so the specs are gated to non-Windows CRuby like
# parsanol-ruby's ractor specs.
ractor_supported = RUBY_ENGINE == "ruby" && defined?(Ractor) &&
  !(/mingw|mswin|windows/.match?(Gem::Platform.local.os) || false)

RSpec.describe "Kotoshu Ractor compatibility", if: ractor_supported do
  # Ruby 4.0 removed Ractor#take in favour of #value.
  def ractor_result(ractor)
    ractor.respond_to?(:value) ? ractor.value : ractor.take
  end

  around do |example|
    Dir.mktmpdir do |dir|
      cache_dir = File.join(dir, "cache", "languages", "en", "spelling")
      FileUtils.mkdir_p(cache_dir)
      fixture_dir = File.expand_path("../fixtures/dictionaries/hunspell", __dir__)
      FileUtils.cp(File.join(fixture_dir, "test.aff"), File.join(cache_dir, "index.aff"))
      FileUtils.cp(File.join(fixture_dir, "test.dic"), File.join(cache_dir, "index.dic"))
      File.write(File.join(cache_dir, "metadata.json"), Yeptris::JSON.dump(
                                                          {
                                                            "language" => "en",
                                                            "type" => "spelling",
                                                            "version" => "2026-01-01T00:00:00Z",
                                                            "cached_at" => Time.now.utc.iso8601,
                                                            "source" => "fixture"
                                                          }
                                                        ))

      prior = %w[KOTOSHU_CACHE_PATH XDG_CONFIG_HOME XDG_DATA_HOME].to_h do |key|
        [key, ENV.fetch(key, nil)]
      end
      ENV["KOTOSHU_CACHE_PATH"] = File.join(dir, "cache")
      ENV["XDG_CONFIG_HOME"] = File.join(dir, "config")
      ENV["XDG_DATA_HOME"] = File.join(dir, "local")
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker

      example.run
    ensure
      prior&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
    end
  end

  describe "spelling API from a non-main Ractor" do
    it "checks a word the same way as the main Ractor" do
      expect(Kotoshu.correct?("hello")).to be(true)

      result = ractor_result(Ractor.new do
        [Kotoshu.correct?("hello"), Kotoshu.correct?("hlelo")]
      end)

      expect(result).to eq([true, false])
    end

    it "suggests the same corrections as the main Ractor" do
      expected = Kotoshu.suggest("hlelo").to_words

      words = ractor_result(Ractor.new { Kotoshu.suggest("hlelo").to_words })

      expect(words).to eq(expected)
      expect(words).to include("hello")
    end

    it "checks a text document and reports the same errors" do
      expected = Kotoshu.check("hello wrld").errors.map(&:word)

      words = ractor_result(Ractor.new do
        Kotoshu.check("hello wrld").errors.map(&:word)
      end)

      expect(words).to eq(expected)
      expect(words).to eq(["wrld"])
    end

    it "answers identically across parallel Ractors" do
      expected = Kotoshu.suggest("hlelo").to_words

      ractors = Array.new(4) do
        Ractor.new { Kotoshu.suggest("hlelo").to_words }
      end

      expect(ractors.map { |ractor| ractor_result(ractor) }).to all(eq(expected))
    end
  end

  describe "per-Ractor state" do
    it "gives each Ractor its own Configuration instance" do
      main_config = Kotoshu.configuration

      ractor_id = ractor_result(Ractor.new { Kotoshu.configuration.object_id })

      expect(ractor_id).not_to eq(main_config.object_id)
    end

    it "isolates configuration changes to the Ractor that made them" do
      Kotoshu.configuration.max_suggestions = 3

      ractor_max = ractor_result(Ractor.new { Kotoshu.configuration.max_suggestions })

      expect(ractor_max).to eq(10)
      expect(Kotoshu.configuration.max_suggestions).to eq(3)
    end

    it "gives each Ractor its own spellchecker cache" do
      main_id = Kotoshu.spellchecker_for("en").object_id

      ractor_id = ractor_result(Ractor.new { Kotoshu.spellchecker_for("en").object_id })

      expect(ractor_id).not_to eq(main_id)
    end
  end

  describe "registries and bundled tables from a non-main Ractor" do
    it "resolves the language registry" do
      expected = Kotoshu::Language::Registry.get("en-US")&.name

      name = ractor_result(Ractor.new { Kotoshu::Language::Registry.get("en-US")&.name })

      expect(name).to eq(expected)
    end

    it "runs grammar_check on the bundled rules" do
      expected = Kotoshu.grammar_check("He go to school.").map { |e| e[:rule_id] }

      ids = ractor_result(Ractor.new do
        Kotoshu.grammar_check("He go to school.").map { |e| e[:rule_id] }
      end)

      expect(ids).to eq(expected)
      expect(ids).to include("EN_SV_AGREEMENT_3SG")
    end
  end

  describe "native engine" do
    it "reports the extension as available in a Ractor" do
      skip "native extension not loaded" unless Kotoshu::Native.available?

      available = ractor_result(Ractor.new { Kotoshu::Native.available? })

      expect(available).to be(true)
    end

    it "loads and queries a native dictionary in a Ractor" do
      skip "native extension not loaded" unless Kotoshu::Native.available?

      dir = File.expand_path("../fixtures/dictionaries/hunspell", __dir__)
      aff = File.join(dir, "test.aff")
      dic = File.join(dir, "test.dic")

      result = ractor_result(Ractor.new(aff, dic) do |aff_path, dic_path|
        dictionary = Kotoshu::Native::Dictionary.load(aff_path, dic_path)
        [dictionary.correct?("hello"), dictionary.correct?("zzz")]
      end)

      expect(result).to eq([true, false])
    end
  end
end
