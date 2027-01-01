# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../support/l10n_fixture_helper"

RSpec.describe Kotoshu::L10n::Reader do
  include L10nFixtureHelper

  describe "XLIFF 1.2" do
    let(:segments) { described_class.read(l10n_fixture("catalogs", "issues", "xliff", "de.xliff")) }

    it "preserves trans-unit ids, source, target, locale, line and state" do
      greeting = segments.find { |s| s.id == "greeting" }
      expect(greeting.source).to eq("Hello {name}")
      expect(greeting.target).to eq("Hallo {nombre}")
      expect(greeting.locale).to eq("de")
      expect(greeting.line).to eq(5)
      expect(greeting.state).to eq("translated")
    end

    it "keeps every trans-unit in document order with its own line" do
      expect(segments.map(&:id)).to eq(
        %w[greeting plain quick plural html login-ok login-form signin]
      )
      expect(segments.map(&:line)).to eq([5, 9, 13, 17, 21, 25, 29, 33])
      expect(segments.map(&:state)).to eq(
        ["translated", "needs-review-translation", "translated", "translated",
         "final", "translated", "translated", "translated"]
      )
    end

    it "decodes escaped HTML tags back into the segment text" do
      html = segments.find { |s| s.id == "html" }
      expect(html.source).to eq("Click <b>here</b> now")
      expect(html.target).to eq("Klick <i>hier</i> jetzt")
    end
  end

  describe "XLIFF 2.x" do
    let(:segments) { described_class.read(l10n_fixture("catalogs", "issues", "xliff", "de-v2.xliff")) }

    it "reads unit ids, trgLang, state and group nesting" do
      expect(segments.map(&:id)).to eq(["greeting", "multi/a", "multi/b"])
      expect(segments.map(&:line)).to eq([4, 12, 16])
      expect(segments.map(&:state)).to eq(["translated", "initial", "translated"])
      expect(segments.map(&:locale)).to eq(%w[de de de])
      expect(segments.first.source).to eq("Hello {name}")
      expect(segments.first.target).to eq("Hallo {name}")
      expect(segments.last.target).to eq("Speichern")
    end

    it "reads a minimal XLIFF 2.1 segment with trgLang" do
      xml = <<~XML
        <xliff version="2.1" xmlns="urn:oasis:names:tc:xliff:document:2.1" srcLang="en" trgLang="fr">
          <file id="f1"><unit id="u1"><segment state="translated">
            <source>Hello</source><target>Bonjour</target>
          </segment></unit></file>
        </xliff>
      XML
      segments = described_class.read_string(xml, path: "x.xliff")
      expect(segments.map(&:id)).to eq(["u1"])
      expect(segments.first.locale).to eq("fr")
      expect(segments.first.line).to eq(2)
    end
  end

  describe "gettext PO" do
    let(:segments) { described_class.read(l10n_fixture("catalogs", "issues", "po", "de.po")) }

    it "skips the header and obsolete entries, keeping ids, lines, states and plurals" do
      expect(segments.map(&:id)).to eq(
        ["Hello world", "Save file", "Open", "menu|Close",
         "One item[0]", "One item[1]", "Line one line two"]
      )
      expect(segments.map(&:line)).to eq([8, 12, 15, 19, 22, 22, 27])
      expect(segments.first.source).to eq("Hello world")
      expect(segments.first.target).to eq("Hallo wrold")
      expect(segments.map(&:locale).uniq).to eq(["de"])
    end

    it "reads fuzzy state, msgctxt, plural forms and multiline strings" do
      fuzzy = segments.find { |s| s.id == "Save file" }
      expect(fuzzy.state).to eq("fuzzy")
      expect(fuzzy.target).to eq("Datei speichern")

      close = segments.find { |s| s.id == "menu|Close" }
      expect(close.source).to eq("Close")
      expect(close.target).to eq("Schließen")

      plural_one = segments.find { |s| s.id == "One item[0]" }
      plural_other = segments.find { |s| s.id == "One item[1]" }
      expect(plural_one.source).to eq("One item")
      expect(plural_one.target).to eq("Ein Element")
      expect(plural_other.source).to eq("%d items")
      expect(plural_other.target).to eq("%d Elemente")

      multiline = segments.find { |s| s.id == "Line one line two" }
      expect(multiline.target).to eq("Zeile eins Zeile zwei")
    end

    it "infers the locale from the path when the header has none" do
      po = <<~PO
        msgid "Open"
        msgstr "Ouvrir"
      PO
      segments = described_class.read_string(po, path: "locales/fr/LC_MESSAGES/messages.po")
      expect(segments.map(&:locale)).to eq(["fr"])
    end

    it "parses unescaped quotes and newlines" do
      po = <<~PO
        msgid "Say \\"hi\\""
        msgstr "Sag \\"hallo\\"\\n"
      PO
      segment = described_class.read_string(po, path: "de.po").first
      expect(segment.source).to eq('Say "hi"')
      expect(segment.target).to eq("Sag \"hallo\"\n")
    end

    it "raises ParseError with the line on malformed input" do
      expect { described_class.read_string("msgid \"a\"\nnot a field\n", path: "de.po") }
        .to raise_error(Kotoshu::L10n::ParseError, /line 2/)
      expect { described_class.read_string("msgid \"unterminated\n", path: "de.po") }
        .to raise_error(Kotoshu::L10n::ParseError, /unterminated/)
    end
  end

  describe "JSON i18n" do
    let(:segments) { described_class.read(l10n_fixture("catalogs", "issues", "json", "de.json")) }

    it "flattens nested keys and arrays with dots and brackets, preserving lines" do
      expect(segments.map(&:id)).to eq(
        ["greeting", "menu.title", "menu.items[0]", "menu.items[1]", "pair", "same"]
      )
      expect(segments.map(&:line)).to eq([2, 4, 5, 5, 10, 14])
      expect(segments.map(&:locale).uniq).to eq(["de"])
    end

    it "keeps source/target pair objects and leaves plain strings target-only" do
      greeting = segments.find { |s| s.id == "greeting" }
      expect(greeting.source).to be_nil
      expect(greeting.target).to eq("Hallo {name}")

      pair = segments.find { |s| s.id == "pair" }
      expect(pair.source).to eq("Download")
      expect(pair.target).to eq("Herunterladen %s")
    end

    it "skips non-string leaves" do
      json = '{"count": 3, "ok": true, "nothing": null, "title": "Hallo"}'
      segments = described_class.read_string(json, path: "de.json")
      expect(segments.map(&:id)).to eq(["title"])
    end

    it "infers the locale from the path and raises ParseError on bad JSON" do
      segments = described_class.read_string('{"a": "Hallo"}', path: "locales/fr/messages.json")
      expect(segments.first.locale).to eq("fr")
      expect { described_class.read_string("{bad", path: "de.json") }
        .to raise_error(Kotoshu::L10n::ParseError, /invalid JSON/)
    end
  end

  describe "ARB" do
    let(:segments) { described_class.read(l10n_fixture("catalogs", "issues", "arb", "app_de.arb")) }

    it "reads @@locale, skips @ metadata and keeps lines" do
      expect(segments.map(&:id)).to eq(%w[greeting retry])
      expect(segments.map(&:line)).to eq([3, 10])
      expect(segments.map(&:locale)).to eq(%w[de de])
      expect(segments.map(&:source)).to eq([nil, nil])
      expect(segments.map(&:target)).to eq(["Hallo {name}", "Erneut versuchen"])
    end

    it "prefers @@locale over the filename and infers from the filename otherwise" do
      arb = '{"@@locale": "de", "hello": "Hallo"}'
      expect(described_class.read_string(arb, path: "app_fr.arb").first.locale).to eq("de")

      fallback = '{"hello": "Hallo"}'
      segments = described_class.read_string(fallback, path: "app_fr.arb")
      expect(segments.first.locale).to eq("fr")
    end
  end

  describe "Android XML" do
    let(:segments) do
      described_class.read(l10n_fixture("catalogs", "issues", "android", "values-de", "strings.xml"))
    end

    it "reads strings, plurals and arrays with ids and lines" do
      expect(segments.map(&:id)).to eq(
        %w[app_name welcome items[one] items[other] quoted choices[0] choices[1]]
      )
      expect(segments.map(&:line)).to eq([3, 4, 7, 8, 10, 11, 11])
      expect(segments.map(&:locale)).to eq(%w[de de de de de de de])
      expect(segments.map(&:source)).to eq([nil] * 7)
    end

    it "resolves xliff:g placeholders to their text and skips translatable=false" do
      expect(segments.find { |s| s.id == "welcome" }.target).to eq("Hallo, %1$s!")
      expect(segments.find { |s| s.id == "internal" }).to be_nil
      expect(segments.find { |s| s.id == "items[one]" }.target).to eq("%d Element")
      expect(segments.find { |s| s.id == "choices[1]" }.target).to eq("Zweite Wahl")
    end

    it "uses the locale qualifier from values-<locale> directories" do
      xml = '<resources><string name="a">Hallo</string></resources>'
      zh = '<resources><string name="a">你好</string></resources>'
      expect(described_class.read_string(xml, path: "res/values-de/strings.xml").first.locale).to eq("de")
      expect(described_class.read_string(zh, path: "res/values-zh-rCN/strings.xml").first.locale).to eq("zh-CN")
      expect(described_class.read_string(xml, path: "res/values-b+sr+Latn/strings.xml").first.locale).to eq("sr-Latn")
    end

    it "skips a plain values/ source catalog during directory walks" do
      xml = '<resources><string name="a">Hallo</string></resources>'
      expect(described_class.read_string(xml, path: "res/values/strings.xml", locale: "de",
                                              skip_default_values: true)).to eq([])
      fallback = described_class.read_string(xml, path: "res/values/strings.xml", locale: "de")
      expect(fallback.map(&:locale)).to eq(["de"])
    end
  end

  describe "Apple .strings" do
    let(:segments) do
      described_class.read(l10n_fixture("catalogs", "issues", "apple", "de.lproj", "Localizable.strings"))
    end

    it "reads key = value pairs with comments, escapes and line numbers" do
      expect(segments.map(&:id)).to eq(["Hello %@", "Open", "Multiline", 'Quote "inside"'])
      expect(segments.map(&:source)).to eq(["Hello %@", "Open", "Multiline", 'Quote "inside"'])
      expect(segments.map(&:target)).to eq(
        ["Hallo %@", "Öffnen", "Zeile eins\nZeile zwei", 'Anführung "drin"']
      )
      expect(segments.map(&:line)).to eq([2, 5, 7, 8])
      expect(segments.map(&:locale).uniq).to eq(["de"])
    end

    it "supports bare tokens, unicode escapes and UTF-16 BOM files" do
      strings = "name = \"Hallo\\U00E4\";\n"
      expect(described_class.read_string(strings, path: "de.lproj/Localizable.strings").first.target).to eq("Halloä")

      Dir.mktmpdir do |dir|
        path = File.join(dir, "de.lproj", "Localizable.strings")
        FileUtils.mkdir_p(File.dirname(path))
        utf16 = '"Hallo" = "Welt";' + "\n"
        File.binwrite(path, "\xFF\xFE".b + utf16.encode("UTF-16LE").b)
        segments = described_class.read(path)
        expect(segments.first.locale).to eq("de")
        expect(segments.first.target).to eq("Welt")
      end
    end

    it "raises ParseError on an unterminated string" do
      expect { described_class.read_string('"Hallo" = "Welt', path: "de.lproj/Localizable.strings") }
        .to raise_error(Kotoshu::L10n::ParseError, /unterminated/)
    end
  end

  describe "Apple .xcstrings" do
    let(:segments) do
      described_class.read(l10n_fixture("catalogs", "issues", "apple", "de.xcstrings"), locale: "de")
    end

    it "reads stringUnits, plural variations, states and missing localizations" do
      expect(segments.map(&:id)).to eq(
        ["Hello", "items %lld[plural:one]", "items %lld[plural:other]", "Missing"]
      )
      expect(segments.map(&:source)).to eq(
        ["Hello", "items %lld", "items %lld", "Missing"]
      )
      expect(segments.map(&:target)).to eq(["Hallo", "%lld Element", "%lld Elemente", ""])
      expect(segments.map(&:state)).to eq(["translated", "translated", "needs_review", "missing"])
      expect(segments.map(&:line)).to eq([4, 11, 11, 23])
      expect(segments.map(&:locale)).to eq(%w[de de de de])
    end

    it "returns every localization when no locale is requested" do
      segments = described_class.read(
        l10n_fixture("catalogs", "issues", "apple", "de.xcstrings")
      )
      expect(segments.map(&:locale).uniq).to contain_exactly("de", "fr")
      fr = segments.find { |s| s.target == "Manquant" }
      expect(fr.id).to eq("Missing")
      expect(fr.locale).to eq("fr")
    end
  end

  describe "format detection" do
    it "maps extensions and content to formats" do
      expect(described_class.format_for("a.xliff", "")).to eq(:xliff)
      expect(described_class.format_for("a.xlf", "")).to eq(:xliff)
      expect(described_class.format_for("a.po", "")).to eq(:po)
      expect(described_class.format_for("a.arb", "")).to eq(:arb)
      expect(described_class.format_for("a.xcstrings", "")).to eq(:xcstrings)
      expect(described_class.format_for("a.strings", "")).to eq(:apple_strings)
      expect(described_class.format_for("a.json", '{"@@locale":"de"}')).to eq(:arb)
      expect(described_class.format_for("a.json", '{"a":"b"}')).to eq(:json)
      expect(described_class.format_for("res/values-de/strings.xml", "<resources/>")).to eq(:android_xml)
      expect(described_class.format_for("a.xml", "<xliff/>")).to eq(:xliff)
      expect(described_class.format_for("a.xml", "<layout/>")).to be_nil
      expect(described_class.format_for("notes.txt", 'msgid "a"' + "\n")).to eq(:po)
      expect(described_class.format_for("notes.txt", "/* c */\n\"a\" = \"b\";\n")).to eq(:apple_strings)
      expect(described_class.format_for("notes.txt", "{}")).to eq(:json)
    end

    it "sniffs directory candidates and skips non-catalog JSON/XML" do
      Dir.mktmpdir do |dir|
        package = File.join(dir, "package.json")
        File.write(package, '{"name":"x","version":"1.0.0","scripts":{"test":"rspec"}}')
        tsconfig = File.join(dir, "tsconfig.json")
        File.write(tsconfig, "// comment\n{ not json }")
        layout = File.join(dir, "layout.xml")
        File.write(layout, "<LinearLayout/>")
        strings = File.join(dir, "strings.xml")
        File.write(strings, "<resources/>")
        catalog = File.join(dir, "de.json")
        File.write(catalog, '{"hello":"Hallo"}')

        expect(described_class.catalog_file?(package)).to be(false)
        expect(described_class.catalog_file?(tsconfig)).to be(false)
        expect(described_class.catalog_file?(layout)).to be(false)
        expect(described_class.catalog_file?(strings)).to be(true)
        expect(described_class.catalog_file?(catalog)).to be(true)
      end
    end

    it "raises UnsupportedFormatError and ParseError as documented" do
      expect { described_class.read_string("plain prose", path: "notes.txt") }
        .to raise_error(Kotoshu::L10n::UnsupportedFormatError)
      expect { described_class.read_string("<xliff><file>", path: "x.xliff") }
        .to raise_error(Kotoshu::L10n::ParseError)
      expect { described_class.read_string('{"a": ', path: "de.json") }
        .to raise_error(Kotoshu::L10n::ParseError)
    end
  end
end
