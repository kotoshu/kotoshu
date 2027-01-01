# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "yeptris"
require "stringio"
require "kotoshu/cli"

# `kotoshu check --profile / --rules` (issues #524): a document checked
# against one named rule pack on top of spelling, across text, JSON and
# SARIF output, with AsciiDoc prose-only checking and inline disabling.
RSpec.describe "kotoshu check rule profiles" do
  EN_AFF = File.expand_path("../../integrational/fixtures/en_US.aff", __dir__)
  EN_DIC = File.expand_path("../../integrational/fixtures/en_US.dic", __dir__)

  around do |example|
    skip "en_US fixtures missing" unless File.exist?(EN_AFF) && File.exist?(EN_DIC)

    Dir.mktmpdir do |dir|
      @dir = dir
      @cache = File.join(dir, "cache")
      populate_en_cache(@cache)
      old_env = env_overrides
      ENV["KOTOSHU_CACHE_PATH"] = @cache
      ENV["XDG_CONFIG_HOME"] = File.join(dir, "config")
      ENV["XDG_DATA_HOME"] = File.join(dir, "local")
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
      example.run
      Kotoshu::Configuration.reset
      Kotoshu.reset_spellchecker
      restore_env(old_env)
    end
  end

  def env_overrides
    %w[KOTOSHU_CACHE_PATH XDG_CONFIG_HOME XDG_DATA_HOME].to_h { |k| [k, ENV.fetch(k, nil)] }
  end

  def restore_env(old_env)
    old_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  def populate_en_cache(cache)
    dir = File.join(cache, "languages", "en", "spelling")
    FileUtils.mkdir_p(dir)
    FileUtils.cp(EN_AFF, File.join(dir, "index.aff"))
    FileUtils.cp(EN_DIC, File.join(dir, "index.dic"))
    File.write(File.join(dir, "metadata.json"), Yeptris::JSON.dump(
                                                  {
                                                    "language" => "en",
                                                    "type" => "spelling",
                                                    "version" => "2026-01-01T00:00:00Z",
                                                    "cached_at" => Time.now.utc.iso8601,
                                                    "source" => "fixture"
                                                  }
                                                ))
  end

  def write(name, content)
    path = File.join(@dir, name)
    File.write(path, content)
    path
  end

  def run_cli(*args)
    stdout = StringIO.new
    stderr = StringIO.new
    status = 0
    begin
      orig_out = $stdout
      orig_err = $stderr
      $stdout = stdout
      $stderr = stderr
      Kotoshu::Cli::Cli.start(args)
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = orig_out
      $stderr = orig_err
    end
    [stdout.string, stderr.string, status]
  end

  let(:violation) { "The instrument must work.\n" }
  let(:clean) { "The instrument shall work.\n" }

  describe "text output" do
    it "reports a rule-pack finding and exits 1" do
      file = write("doc.txt", violation)
      output, _stderr, status = run_cli("check", "--profile", "iso", "--language", "en", file)
      expect(status).to eq(1)
      expect(output).to include("[ISO_SHALL_NOT_MUST]")
      expect(output).to include("use 'shall'")
    end

    it "exits 0 on clean text" do
      file = write("clean.txt", clean)
      output, _stderr, status = run_cli("check", "--profile", "iso", "--language", "en", file)
      expect(status).to eq(0)
      expect(output).to start_with("OK ")
    end

    it "selects explicit rule ids with --rules" do
      file = write("doc.txt", violation)
      output, _stderr, status = run_cli("check", "--rules", "ISO_SHALL_NOT_MUST",
                                        "--language", "en", file)
      expect(status).to eq(1)
      expect(output).to include("[ISO_SHALL_NOT_MUST]")
    end
  end

  describe "json output" do
    it "adds rule findings, the profile and counts to the payload" do
      file = write("doc.txt", violation)
      output, _stderr, _status = run_cli("check", "--profile", "iso", "--language", "en",
                                         "--format", "json", file)
      payload = Yeptris::JSON.load(output.lines.reject { |l| l.start_with?("#") }.join)

      expect(payload["profile"]).to eq("iso")
      expect(payload["success"]).to be(false)
      expect(payload["ruleFindingCount"]).to eq(1)
      finding = payload["ruleFindings"].first
      expect(finding["rule_id"]).to eq("ISO_SHALL_NOT_MUST")
      expect(finding["severity"]).to eq("error")
      expect(finding["start_offset"]).to be_a(Integer)
      expect(finding["rationale"]).to be_a(String)
      expect(finding["suggestions"]).to eq(["shall"])
    end

    it "leaves the payload unchanged without a profile" do
      file = write("clean.txt", clean)
      output, _stderr, _status = run_cli("check", "--language", "en", "--format", "json", file)
      payload = Yeptris::JSON.load(output.lines.reject { |l| l.start_with?("#") }.join)
      expect(payload).not_to have_key("ruleFindings")
      expect(payload).not_to have_key("profile")
    end
  end

  describe "sarif output" do
    it "emits the finding with its rule descriptor and rationale" do
      file = write("doc.txt", violation)
      output, _stderr, _status = run_cli("check", "--profile", "iso", "--language", "en",
                                         "--format", "sarif", file)
      sarif = Yeptris::JSON.load(output.lines.reject { |l| l.start_with?("#") }.join)
      run = sarif["runs"].first

      result = run["results"].find { |r| r["ruleId"] == "ISO_SHALL_NOT_MUST" }
      expect(result).not_to be_nil
      expect(result["level"]).to eq("error")
      expect(result["properties"]["rationale"]).to be_a(String)

      driver_rule = run["tool"]["driver"]["rules"].find { |r| r["id"] == "ISO_SHALL_NOT_MUST" }
      expect(driver_rule).not_to be_nil
      expect(driver_rule["shortDescription"]["text"]).to include("shall")
      expect(run["properties"]["profile"]).to eq("iso")
    end
  end

  describe "AsciiDoc sources" do
    let(:adoc) do
      <<~ADOC
        = Scope

        ----
        The instrument must work.
        ----

        The instrument shall work.
      ADOC
    end

    it "checks only prose and skips a listing block" do
      file = write("doc.adoc", adoc)
      output, _stderr, _status = run_cli("check", "--profile", "iso", "--language", "en",
                                         "--format", "json", file)
      payload = Yeptris::JSON.load(output.lines.reject { |l| l.start_with?("#") }.join)
      expect(payload["ruleFindings"]).to eq([])
    end

    it "honors an AsciiDoc inline disable directive" do
      text = "// kotoshu:disable-next-line ISO_SHALL_NOT_MUST\nThe instrument must work.\n"
      file = write("doc.adoc", text)
      output, _stderr, _status = run_cli("check", "--profile", "iso", "--language", "en",
                                         "--format", "json", file)
      payload = Yeptris::JSON.load(output.lines.reject { |l| l.start_with?("#") }.join)
      expect(payload["ruleFindings"]).to eq([])
    end
  end

  describe "directory mode" do
    it "includes rule findings in the combined JSON" do
      write("good.md", clean)
      write("bad.md", violation)
      output, _stderr, status = run_cli("check", "--profile", "iso", "--language", "en",
                                        "--format", "json", @dir)
      payload = Yeptris::JSON.load(output.lines.reject { |l| l.start_with?("#") }.join)
      expect(status).to eq(1)
      expect(payload["ruleFindingCount"]).to eq(1)
      expect(payload["success"]).to be(false)
    end
  end

  describe "usage errors" do
    it "rejects an unknown profile with exit 2" do
      file = write("clean.txt", clean)
      _out, stderr, status = run_cli("check", "--profile", "nope", file)
      expect(status).to eq(2)
      expect(stderr).to include("unknown rule profile")
    end

    it "rejects an unknown rule id with exit 2" do
      file = write("clean.txt", clean)
      _out, stderr, status = run_cli("check", "--rules", "NO_SUCH_RULE", file)
      expect(status).to eq(2)
      expect(stderr).to include("unknown rule id")
    end
  end
end
