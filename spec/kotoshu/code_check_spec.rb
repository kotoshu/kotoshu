# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "yeptris"

# Code-aware checking (the +code:+ mode): identifiers are split into
# their word parts and every part is checked at its own source offset.
# The fixture dictionary carries hello, world, test, help, held, helo
# and heap — "Wrold"/"wrold" is the misspelling under test.
RSpec.describe "code-aware checking" do
  around do |example|
    Dir.mktmpdir do |dir|
      spelling = File.join(dir, "cache", "languages", "en", "spelling")
      fixture = File.expand_path("../fixtures/dictionaries/hunspell", __dir__)
      FileUtils.mkdir_p(spelling)
      FileUtils.cp(File.join(fixture, "test.aff"), File.join(spelling, "index.aff"))
      FileUtils.cp(File.join(fixture, "test.dic"), File.join(spelling, "index.dic"))
      File.write(File.join(spelling, "metadata.json"), Yeptris::JSON.dump(
                                                         {
                                                           "language" => "en", "type" => "spelling",
                                                           "version" => "2026-01-01T00:00:00Z",
                                                           "cached_at" => Time.now.utc.iso8601, "source" => "fixture"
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

  it "flags the misspelled part of a camelCase identifier at its offset" do
    result = Kotoshu.check("helloWroldWorld", language: :en, code: true)
    expect(result.errors.map(&:word)).to eq(["Wrold"])
    expect(result.errors.first.position).to eq(5)
    expect(result.errors.first.suggestions.map { |s| s.word.downcase }).to include("world")
  end

  it "accepts an identifier whose parts are all words" do
    expect(Kotoshu.check("helloWorld = HelloWorld.new", language: :en, code: true)).to be_success
  end

  it "splits snake_case and reports the part, not the identifier" do
    result = Kotoshu.check("wrold_hello += 1", language: :en, code: true)
    expect(result.errors.map(&:word)).to eq(["wrold"])
    expect(result.errors.first.position).to eq(0)
  end

  it "still checks prose in comments and strings" do
    result = Kotoshu.check("# a wrold wrold\nx = \"wrold\"", language: :en, code: true)
    expect(result.errors.map(&:position)).to eq([4, 10, 21])
  end

  it "leaves prose tokenization unchanged without the flag" do
    result = Kotoshu.check("helloWrold", language: :en)
    expect(result.errors.map(&:word)).to eq(["helloWrold"])
    expect(result.errors.first.position).to eq(0)
  end

  it "checks files in code mode" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "sample.rb")
      File.write(path, "class HelloWorld\n  def hello_wrold\n  end\nend\n")
      result = Kotoshu.check_file(path, language: :en, code: true)
      expect(result.file).to eq(path)
      expect(result.errors.map(&:word)).to eq(["wrold"])
    end
  end

  it "tokenizes code into word and offset pairs through the spellchecker" do
    expect(Kotoshu.spellchecker.tokenize("helloWrold helo_world", code: true)).to eq(
      [["hello", 0], ["Wrold", 5], ["helo", 11], ["world", 16]]
    )
  end
end
