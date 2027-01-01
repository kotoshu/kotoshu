# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "stringio"
require "tmpdir"
require "yeptris"
require_relative "../../support/l10n_fixture_helper"

RSpec.describe "kotoshu l10n CLI" do
  include L10nFixtureHelper

  let(:clean_dir) { l10n_fixture("catalogs", "clean") }
  let(:xliff_path) { l10n_fixture("catalogs", "issues", "xliff", "de.xliff") }
  let(:po_path) { l10n_fixture("catalogs", "issues", "po", "de.po") }
  let(:glossary_path) { l10n_fixture("glossary.yml") }

  def run_l10n(*args)
    original_out = $stdout
    original_err = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    status = 0
    begin
      Kotoshu::Cli::Cli.start(["l10n", *args])
    rescue SystemExit => e
      status = e.status
    end
    [$stdout.string, $stderr.string, status]
  ensure
    $stdout = original_out
    $stderr = original_err
  end

  describe "clean catalogs" do
    around do |example|
      with_fixture_dictionaries(:en) { example.run }
    end

    it "exits 0 and prints a text summary" do
      stdout, _stderr, status = run_l10n("check", clean_dir, "--locale", "en")
      expect(status).to eq(0)
      expect(stdout).to include("OK #{clean_dir}/en.xliff (3 segments, no findings)")
      expect(stdout).to include("7 files checked, 17 segments, 0 findings")
      expect(stdout).not_to include("FAIL")
    end

    it "exits 0 and emits JSON keyed by file and segment id" do
      stdout, _stderr, status = run_l10n("check", clean_dir, "--locale", "en", "--format", "json")
      expect(status).to eq(0)
      payload = Yeptris::JSON.load(stdout)
      expect(payload["success"]).to be(true)
      expect(payload["locale"]).to eq("en")
      expect(payload["fileCount"]).to eq(7)
      expect(payload["segmentCount"]).to eq(17)
      expect(payload["findingCount"]).to eq(0)
      expect(payload["files"].keys.length).to eq(7)
      payload["files"].each_value { |segments| expect(segments).to eq({}) }
    end

    it "exits 0 and emits SARIF with the rule catalog" do
      stdout, _stderr, status = run_l10n("check", clean_dir, "--locale", "en", "--format", "sarif")
      expect(status).to eq(0)
      sarif = Yeptris::JSON.load(stdout)
      expect(sarif["version"]).to eq("2.1.0")
      expect(sarif["runs"].first["results"]).to eq([])
      expect(sarif["runs"].first["tool"]["driver"]["rules"].length).to eq(8)
    end

    it "accepts a glossary option without emitting findings" do
      stdout, _stderr, status = run_l10n("check", clean_dir, "--locale", "en",
                                         "--glossary", glossary_path)
      expect(status).to eq(0)
      expect(stdout).to include("0 findings")
    end
  end

  describe "catalogs with findings" do
    around do |example|
      with_fixture_dictionaries(:de) { example.run }
    end

    it "exits 1 and prints findings in text format" do
      stdout, _stderr, status = run_l10n("check", xliff_path, "--locale", "de",
                                         "--glossary", glossary_path)
      expect(status).to eq(1)
      expect(stdout).to match(/FAIL #{Regexp.escape(xliff_path)} \(8 segments, \d+ findings\)/)
      expect(stdout).to include("greeting (line 5) [placeholder]")
      expect(stdout).to include("login-form (line 29) [glossary-banned]")
    end

    it "exits 1 and emits JSON keyed by file and segment id" do
      stdout, _stderr, status = run_l10n("check", xliff_path, "--locale", "de",
                                         "--glossary", glossary_path, "--format", "json")
      expect(status).to eq(1)
      payload = Yeptris::JSON.load(stdout)
      expect(payload["success"]).to be(false)
      expect(payload["locale"]).to eq("de")
      expect(payload["findingCount"]).to be > 0
      segments = payload["files"][xliff_path]
      expect(segments.keys).to include("greeting", "plain", "quick", "plural",
                                       "html", "login-form", "signin")
      expect(segments["greeting"].map { |f| f["rule_id"] }).to include("kotoshu/l10n/placeholder")
      expect(segments["login-form"].map { |f| f["rule_id"] }).to include(
        "kotoshu/l10n/glossary-required", "kotoshu/l10n/glossary-banned"
      )
      expect(segments["signin"].map { |f| f["rule_id"] }).to include("kotoshu/l10n/glossary-allowed")
    end

    it "exits 1 and emits SARIF results with file and segment locations" do
      stdout, _stderr, status = run_l10n("check", xliff_path, "--locale", "de",
                                         "--glossary", glossary_path, "--format", "sarif")
      expect(status).to eq(1)
      sarif = Yeptris::JSON.load(stdout)
      results = sarif["runs"].first["results"]
      expect(results).not_to be_empty
      greeting = results.find do |r|
        r["properties"]["segmentId"] == "greeting" && r["ruleId"] == "kotoshu/l10n/placeholder"
      end
      expect(greeting["ruleId"]).to eq("kotoshu/l10n/placeholder")
      expect(greeting["locations"].first["physicalLocation"]["artifactLocation"]["uri"])
        .to eq(xliff_path)
      expect(greeting["locations"].first["physicalLocation"]["region"]["startLine"]).to eq(5)
    end

    it "checks target-language spelling through the real engine" do
      stdout, _stderr, status = run_l10n("check", po_path, "--locale", "de", "--format", "json")
      expect(status).to eq(1)
      payload = Yeptris::JSON.load(stdout)
      hello = payload["files"][po_path]["Hello world"]
      wrold = hello.find { |f| f["details"]["word"] == "wrold" }
      expect(wrold["rule_id"]).to eq("kotoshu/l10n/spelling")
      expect(wrold["details"]["suggestions"]).to include("world")
      expect(payload["files"][po_path]["Open"].map { |f| f["rule_id"] })
        .to include("kotoshu/l10n/untranslated")
    end

    it "filters directory catalogs by --locale" do
      Dir.mktmpdir do |dir|
        en_po = File.join(dir, "en.po")
        de_po = File.join(dir, "de.po")
        File.write(en_po, "msgid \"Hello\"\nmsgstr \"hello\"\n")
        File.write(de_po, "msgid \"Hello\"\nmsgstr \"help\"\n")
        stdout, _stderr, status = run_l10n("check", dir, "--locale", "de", "--format", "json")
        expect(status).to eq(0)
        payload = Yeptris::JSON.load(stdout)
        expect(payload["files"].keys).to eq([de_po])
      end
    end
  end

  describe "exit-code contract" do
    it "exits 2 for usage errors" do
      _stdout, stderr, status = run_l10n("check", "--locale", "de")
      expect(status).to eq(2)
      expect(stderr).to include("no catalog file or directory given")

      _stdout, stderr, status = run_l10n("check", l10n_fixture("catalogs", "clean"))
      expect(status).to eq(2)
      expect(stderr).to include("missing --locale")

      _stdout, stderr, status = run_l10n("check", "/nonexistent/catalog.po", "--locale", "de")
      expect(status).to eq(2)
      expect(stderr).to include("No such file or directory")

      _stdout, stderr, status = run_l10n("check", clean_dir, "--locale", "en",
                                         "--glossary", "/nonexistent/glossary.yml")
      expect(status).to eq(2)
      expect(stderr).to include("Glossary file not found")
    end

    it "exits 2 when a catalog is malformed" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "de.xliff")
        File.write(path, "<xliff><file></xliff>")
        stdout, stderr, status = run_l10n("check", path, "--locale", "de")
        expect(status).to eq(2)
        expect(stdout).to eq("")
        expect(stderr).to include("Error:")
      end
    end

    it "exits 3 when the target-locale dictionary is not set up" do
      with_empty_cache do
        _stdout, stderr, status = run_l10n("check", xliff_path, "--locale", "de")
        expect(status).to eq(3)
        expect(stderr).to include("not set up")
      end
    end
  end

  describe "help" do
    it "lists the check subcommand" do
      stdout, _stderr, status = run_l10n("help")
      expect(status).to eq(0)
      expect(stdout).to include("check PATH")
      expect(stdout).to include("--locale")
    end
  end
end
