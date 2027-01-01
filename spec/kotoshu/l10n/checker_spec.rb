# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "yeptris"
require_relative "../../support/l10n_fixture_helper"

RSpec.describe "Kotoshu::L10n integration" do
  include L10nFixtureHelper

  let(:clean_dir) { l10n_fixture("catalogs", "clean") }
  let(:issues_dir) { l10n_fixture("catalogs", "issues") }
  let(:xliff_path) { l10n_fixture("catalogs", "issues", "xliff", "de.xliff") }
  let(:po_path) { l10n_fixture("catalogs", "issues", "po", "de.po") }
  let(:glossary) { Kotoshu::L10n::Glossary.load(l10n_fixture("glossary.yml")) }

  def non_spelling
    %i[untranslated glossary placeholder icu punctuation]
  end

  describe "clean catalog" do
    around do |example|
      with_fixture_dictionaries(:en) { example.run }
    end

    it "produces zero findings across every clean format" do
      report = Kotoshu::L10n.check([clean_dir], locale: "en")
      expect(report.findings).to eq([])
      expect(report.success?).to be(true)
      expect(report.finding_count).to eq(0)
      expect(report.file_count).to eq(7)
      expect(report.segment_count).to eq(17)
      expect(report.files.keys.map { |path| File.basename(path) }).to contain_exactly(
        "en.xliff", "en.po", "en.json", "en.arb", "strings.xml", "Localizable.strings", "en.xcstrings"
      )
    end

    it "produces zero findings for each clean file read directly" do
      files = Dir.glob(File.join(clean_dir, "**", "*")).select { |path| File.file?(path) }
      expect(files.length).to eq(7)
      files.each do |path|
        report = Kotoshu::L10n.check([path], locale: "en")
        expect(report.findings).to eq([]), "#{path}: #{report.findings.map(&:message)}"
        expect(report.files.keys).to eq([path])
      end
    end

    it "reports a clean JSON payload and SARIF document" do
      report = Kotoshu::L10n.check([l10n_fixture("catalogs", "clean", "en.xliff")], locale: "en")
      json = Yeptris::JSON.load(report.to_json)
      expect(json["success"]).to be(true)
      expect(json["locale"]).to eq("en")
      expect(json["fileCount"]).to eq(1)
      expect(json["segmentCount"]).to eq(3)
      expect(json["findingCount"]).to eq(0)
      expect(json["files"]).to eq({ l10n_fixture("catalogs", "clean", "en.xliff") => {} })

      sarif = Yeptris::JSON.load(report.to_sarif)
      expect(sarif["version"]).to eq("2.1.0")
      expect(sarif["runs"].first["results"]).to eq([])
      expect(sarif["runs"].first["tool"]["driver"]["rules"].length).to eq(8)
    end
  end

  describe "issue catalogs" do
    around do |example|
      with_fixture_dictionaries(:en, :de) { example.run }
    end

    it "reads every fixture format in a directory walk and checks all of them" do
      report = Kotoshu::L10n.check([issues_dir], locale: "de", glossary: glossary,
                                                 detector: static_detector("de"))
      expect(report.file_count).to eq(8)
      expect(report.success?).to be(false)
      expect(report.segment_count).to eq(
        8 + 3 + 7 + 6 + 2 + 7 + 4 + 4
      )
      rules_by_file = report.findings.group_by(&:file).transform_values do |items|
        items.map(&:rule_id).uniq.sort
      end
      expect(rules_by_file[xliff_path]).to include(
        "kotoshu/l10n/icu-syntax", "kotoshu/l10n/glossary-allowed",
        "kotoshu/l10n/glossary-banned", "kotoshu/l10n/glossary-required",
        "kotoshu/l10n/placeholder", "kotoshu/l10n/punctuation",
        "kotoshu/l10n/spelling", "kotoshu/l10n/untranslated"
      )
      expect(rules_by_file[po_path]).to include(
        "kotoshu/l10n/spelling", "kotoshu/l10n/untranslated"
      )
      expect(rules_by_file[l10n_fixture("catalogs", "issues", "json", "de.json")])
        .to include("kotoshu/l10n/placeholder", "kotoshu/l10n/untranslated")
      expect(rules_by_file[l10n_fixture("catalogs", "issues", "apple", "de.xcstrings")])
        .to include("kotoshu/l10n/untranslated")
      expect(rules_by_file[l10n_fixture("catalogs", "issues", "android", "values-de", "strings.xml")])
        .to include("kotoshu/l10n/punctuation")
    end

    it "does not modify any catalog file (read-only unless a fix is requested)" do
      files = Dir.glob(File.join(issues_dir, "**", "*")).select { |path| File.file?(path) }
      before = files.to_h { |path| [path, File.binread(path)] }
      Kotoshu::L10n.check([issues_dir], locale: "de", glossary: glossary,
                                        detector: static_detector("de"))
      after = files.to_h { |path| [path, File.binread(path)] }
      expect(after).to eq(before)
    end

    it "emits the expected non-spelling findings for the XLIFF catalog" do
      report = Kotoshu::L10n.check([xliff_path], locale: "de", glossary: glossary,
                                                 checks: non_spelling,
                                                 detector: static_detector("de"))
      expect(report.finding_count).to eq(8)
      pairs = report.findings.map { |f| [f.segment_id, f.rule_id.sub("kotoshu/l10n/", "")] }
      expect(pairs).to eq([
                            ["greeting", "placeholder"],
                            ["plain", "untranslated"],
                            ["quick", "punctuation"],
                            ["plural", "icu-syntax"],
                            ["html", "placeholder"],
                            ["login-form", "glossary-required"],
                            ["login-form", "glossary-banned"],
                            ["signin", "glossary-allowed"]
                          ])
      greeting = report.findings.find { |f| f.segment_id == "greeting" }
      expect(greeting.details["missing"]).to eq(["{name}"])
      expect(greeting.details["unexpected"]).to eq(["{nombre}"])
      expect(greeting.line).to eq(5)
      expect(greeting.source).to eq("Hello {name}")
      expect(greeting.target).to eq("Hallo {nombre}")
      expect(greeting.locale).to eq("de")
    end

    it "checks target-language spelling through the real engine" do
      report = Kotoshu::L10n.check([po_path], locale: "de", checks: [:spelling],
                                              detector: static_detector("de"))
      hello = report.findings.select { |f| f.segment_id == "Hello world" }
      expect(hello.map { |f| f.details["word"] }).to include("wrold")
      wrold = hello.find { |f| f.details["word"] == "wrold" }
      expect(wrold.rule_id).to eq("kotoshu/l10n/spelling")
      expect(wrold.details["suggestions"]).to include("world")
      expect(wrold.details["offset"]).to eq(6)
      expect(wrold.line).to eq(8)
    end

    it "reports target-only formats without source-based false positives" do
      arb = l10n_fixture("catalogs", "issues", "arb", "app_de.arb")
      report = Kotoshu::L10n.check([arb], locale: "de", glossary: glossary,
                                          checks: non_spelling,
                                          detector: static_detector("de"))
      expect(report.findings).to eq([])

      xcstrings = l10n_fixture("catalogs", "issues", "apple", "de.xcstrings")
      report = Kotoshu::L10n.check([xcstrings], locale: "de", glossary: glossary,
                                                checks: non_spelling,
                                                detector: static_detector("de"))
      expect(report.findings.map { |f| [f.segment_id, f.rule_id, f.details["reason"]] })
        .to eq([["Missing", "kotoshu/l10n/untranslated", "empty"]])
    end

    it "keys the JSON payload by file and segment id" do
      report = Kotoshu::L10n.check([xliff_path], locale: "de", glossary: glossary,
                                                 checks: non_spelling,
                                                 detector: static_detector("de"))
      payload = report.json_hash
      expect(payload["success"]).to be(false)
      expect(payload["locale"]).to eq("de")
      expect(payload["fileCount"]).to eq(1)
      expect(payload["segmentCount"]).to eq(8)
      expect(payload["findingCount"]).to eq(8)
      segments = payload["files"][xliff_path]
      expect(segments.keys).to eq(
        %w[greeting plain quick plural html login-form signin]
      )
      expect(segments["login-form"].map { |f| f["rule_id"] }).to eq(
        ["kotoshu/l10n/glossary-required", "kotoshu/l10n/glossary-banned"]
      )
      finding = segments["greeting"].first
      expect(finding["rule_id"]).to eq("kotoshu/l10n/placeholder")
      expect(finding["check"]).to eq("placeholder")
      expect(finding["severity"]).to eq("error")
      expect(finding["file"]).to eq(xliff_path)
      expect(finding["locale"]).to eq("de")
      expect(finding["segment_id"]).to eq("greeting")
      expect(finding["line"]).to eq(5)
      expect(finding["source"]).to eq("Hello {name}")
      expect(finding["target"]).to eq("Hallo {nombre}")
      expect(finding["details"]["missing"]).to eq(["{name}"])
    end

    it "round-trips the JSON output through Yeptris::JSON" do
      report = Kotoshu::L10n.check([xliff_path], locale: "de", glossary: glossary,
                                                 checks: non_spelling,
                                                 detector: static_detector("de"))
      expect(Yeptris::JSON.load(report.to_json)).to eq(report.json_hash)
    end

    it "emits a SARIF 2.1.0 document keyed by file and segment id" do
      report = Kotoshu::L10n.check([xliff_path], locale: "de", glossary: glossary,
                                                 checks: non_spelling,
                                                 detector: static_detector("de"))
      sarif = Yeptris::JSON.load(report.to_sarif)
      expect(sarif["version"]).to eq("2.1.0")
      expect(sarif["$schema"]).to include("sarif-2.1.0")
      runs = sarif["runs"]
      expect(runs.length).to eq(1)
      driver = runs.first["tool"]["driver"]
      expect(driver["name"]).to eq("kotoshu")
      expect(driver["version"]).to eq(Kotoshu::VERSION)
      expect(driver["informationUri"]).to eq("https://github.com/kotoshu/kotoshu")
      rule_ids = driver["rules"].map { |r| r["id"] }
      expect(rule_ids).to eq(Kotoshu::L10n::Checks::RULES.values.map { |r| r[:id] })

      results = runs.first["results"]
      expect(results.length).to eq(8)
      greeting = results.find { |r| r["properties"]["segmentId"] == "greeting" }
      expect(greeting["ruleId"]).to eq("kotoshu/l10n/placeholder")
      expect(greeting["level"]).to eq("error")
      expect(greeting["message"]["text"]).to include("name")
      location = greeting["locations"].first
      expect(location["physicalLocation"]["artifactLocation"]["uri"]).to eq(xliff_path)
      expect(location["physicalLocation"]["region"]["startLine"]).to eq(5)
      expect(location["logicalLocations"].first["name"]).to eq("greeting")
      expect(greeting["properties"]["locale"]).to eq("de")

      warning = results.find { |r| r["properties"]["segmentId"] == "signin" }
      expect(warning["ruleId"]).to eq("kotoshu/l10n/glossary-allowed")
      expect(warning["level"]).to eq("warning")
    end

    it "filters directory catalogs to the requested locale" do
      Dir.mktmpdir do |dir|
        en_po = File.join(dir, "en.po")
        de_po = File.join(dir, "de.po")
        File.write(en_po, "msgid \"Hello\"\nmsgstr \"Hi\"\n")
        File.write(de_po, "msgid \"Hello\"\nmsgstr \"Hallo\"\n")
        report = Kotoshu::L10n.check([dir], locale: "de", checks: [:punctuation],
                                            detector: nil_detector)
        expect(report.files.keys).to eq([de_po])
      end
    end

    it "returns an empty successful report for a directory without catalogs and raises on missing paths" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "notes.txt"), "plain prose")
        report = Kotoshu::L10n.check([dir], locale: "de", checks: [:punctuation],
                                            detector: nil_detector)
        expect(report.files).to eq({})
        expect(report.success?).to be(true)
        expect(report.to_text).to eq("No catalog files found.")
      end
      expect { Kotoshu::L10n.check(["/nonexistent/catalog.po"], locale: "de") }
        .to raise_error(ArgumentError, /No such file or directory/)
    end

    it "accepts a glossary path string and reads segments with the documented keys" do
      report = Kotoshu::L10n.check([xliff_path], locale: "de",
                                                 glossary: l10n_fixture("glossary.yml"),
                                                 checks: [:glossary],
                                                 detector: nil_detector)
      expect(report.findings.map(&:rule_id)).to include("kotoshu/l10n/glossary-banned")

      segment = Kotoshu::L10n.read(xliff_path).first
      expect(segment.to_h.keys).to eq(%i[id source target locale line state])
    end
  end

  describe "Report#to_text" do
    around do |example|
      with_fixture_dictionaries(:en, :de) { example.run }
    end

    it "renders one section per file and a summary line" do
      report = Kotoshu::L10n.check([xliff_path], locale: "de", glossary: glossary,
                                                 checks: non_spelling,
                                                 detector: static_detector("de"))
      text = report.to_text
      expect(text).to include("FAIL #{xliff_path} (8 segments, 8 findings)")
      expect(text).to include("greeting (line 5) [placeholder]")
      expect(text).to include("login-form (line 29) [glossary-required]")
      expect(text.lines.last).to eq("1 file checked, 8 segments, 8 findings")

      clean = Kotoshu::L10n.check([l10n_fixture("catalogs", "clean", "en.xliff")], locale: "en")
      expect(clean.to_text).to include("OK #{l10n_fixture('catalogs', 'clean', 'en.xliff')} (3 segments, no findings)")
      expect(clean.to_text).to include("0 findings")
    end
  end
end
