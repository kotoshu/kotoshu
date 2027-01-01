# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "yeptris"

# Shared setup for the localization QA specs: fixture paths, a hermetic
# temp cache carrying the tiny Hunspell fixture dictionary (hello, world,
# test, help, held, helo, heap) for the requested locales, and static
# language detectors (real Kotoshu::Language::Detection instances behind
# a callable) for deterministic language-detection tests.
module L10nFixtureHelper
  FIXTURES = File.expand_path("../fixtures/l10n", __dir__)
  DICTIONARY_FIXTURE = File.expand_path("../fixtures/dictionaries/hunspell", __dir__)

  # @return [String] absolute path under spec/fixtures/l10n
  def l10n_fixture(*parts)
    File.join(FIXTURES, *parts)
  end

  # Run the block with an isolated cache holding the fixture dictionary
  # for each locale. All loaded spellcheckers are reset afterwards.
  def with_fixture_dictionaries(*locales)
    prior = %w[KOTOSHU_CACHE_PATH XDG_CONFIG_HOME XDG_DATA_HOME].to_h do |key|
      [key, ENV.fetch(key, nil)]
    end
    Dir.mktmpdir("kotoshu-l10n-spec") do |dir|
      locales.each { |locale| install_fixture_dictionary(dir, locale) }
      ENV["KOTOSHU_CACHE_PATH"] = File.join(dir, "cache")
      ENV["XDG_CONFIG_HOME"] = File.join(dir, "config")
      ENV["XDG_DATA_HOME"] = File.join(dir, "local")
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
      yield dir
    end
  ensure
    prior&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    Kotoshu::Configuration.reset
    Kotoshu.reset_spellchecker
  end

  # Run the block with an isolated empty cache (no dictionaries).
  def with_empty_cache
    prior = %w[KOTOSHU_CACHE_PATH XDG_CONFIG_HOME XDG_DATA_HOME KOTOSHU_OFFLINE].to_h do |key|
      [key, ENV.fetch(key, nil)]
    end
    Dir.mktmpdir("kotoshu-l10n-empty") do |dir|
      ENV["KOTOSHU_CACHE_PATH"] = File.join(dir, "cache")
      ENV["XDG_CONFIG_HOME"] = File.join(dir, "config")
      ENV["XDG_DATA_HOME"] = File.join(dir, "local")
      ENV["KOTOSHU_OFFLINE"] = "1"
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
      yield dir
    end
  ensure
    prior&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    Kotoshu::Configuration.reset
    Kotoshu.reset_spellchecker
  end

  # Callable detector returning a fixed real Detection.
  def static_detector(code, score: 0.98)
    ->(_text) { Kotoshu::Language::Detection.new(code: code, score: score) }
  end

  # Callable detector that never identifies a language.
  def nil_detector
    ->(_text) { Kotoshu::Language::Detection.new(code: nil, score: 0.0) }
  end

  private

  def install_fixture_dictionary(dir, locale)
    spelling = File.join(dir, "cache", "languages", locale.to_s, "spelling")
    FileUtils.mkdir_p(spelling)
    FileUtils.cp(File.join(DICTIONARY_FIXTURE, "test.aff"), File.join(spelling, "index.aff"))
    FileUtils.cp(File.join(DICTIONARY_FIXTURE, "test.dic"), File.join(spelling, "index.dic"))
    metadata = {
      "language" => locale.to_s, "type" => "spelling",
      "version" => "2026-01-01T00:00:00Z",
      "cached_at" => Time.now.utc.iso8601, "source" => "fixture"
    }
    File.write(File.join(spelling, "metadata.json"), Yeptris::JSON.dump(metadata))
  end
end
