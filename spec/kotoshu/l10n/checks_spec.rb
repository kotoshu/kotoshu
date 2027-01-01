# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/l10n_fixture_helper"

RSpec.describe "Kotoshu::L10n checks" do
  include L10nFixtureHelper

  def segment(target, source: nil, id: "s1", locale: "de", line: 1, state: nil)
    Kotoshu::L10n::Segment.new(id: id, source: source, target: target,
                               locale: locale, line: line, state: state)
  end

  def run_checks(seg, checks:, locale: nil, glossary: nil, detector: nil_detector,
                 spellchecker: nil)
    checker = Kotoshu::L10n::Checker.new(locale: locale, glossary: glossary,
                                         checks: checks, detector: detector,
                                         spellchecker: spellchecker)
    checker.check([seg], file: "test.catalog")
  end

  describe "spelling" do
    around do |example|
      with_fixture_dictionaries(:en) { example.run }
    end

    it "reports misspellings in the target through the Kotoshu engine" do
      findings = run_checks(segment("hello wrold", source: "hello world", locale: "en", line: 7),
                            checks: [:spelling])
      expect(findings.length).to eq(1)
      finding = findings.first
      expect(finding.rule_id).to eq("kotoshu/l10n/spelling")
      expect(finding.check).to eq("spelling")
      expect(finding.severity).to eq("warning")
      expect(finding.line).to eq(7)
      expect(finding.details["word"]).to eq("wrold")
      expect(finding.details["suggestions"]).to include("world")
      expect(finding.details["offset"]).to eq(6)
      expect(finding.message).to include("'wrold'")
    end

    it "masks placeholders, HTML tags and URLs before checking" do
      expect(run_checks(segment("hello {wrold}", locale: "en"), checks: [:spelling])).to eq([])
      expect(run_checks(segment("hello %s world", locale: "en"), checks: [:spelling])).to eq([])
      expect(run_checks(segment("hello <b>world</b>", locale: "en"), checks: [:spelling])).to eq([])
      expect(run_checks(segment("hello https://wrold.example world", locale: "en"),
                        checks: [:spelling])).to eq([])
    end

    it "passes the masked text (same length) and locale to the engine" do
      seen = []
      engine = lambda do |text, language|
        seen << [text, language]
        Kotoshu.check(text, language: language)
      end
      findings = run_checks(segment("hello {name} world", locale: "en"), checks: [:spelling],
                                                                         spellchecker: engine)
      expect(findings).to eq([])
      text, language = seen.first
      expect(language).to eq("en")
      expect(text.length).to eq("hello {name} world".length)
      expect(text).not_to include("{")
      expect(text).to include("hello", "world")
    end

    it "checks the target only, using the context locale when the segment has none" do
      findings = run_checks(segment("hello world", source: "Helo wrold", locale: nil),
                            locale: "en", checks: [:spelling])
      expect(findings).to eq([])
    end

    it "skips empty targets and unknown locales" do
      expect(run_checks(segment("", locale: "en"), checks: [:spelling])).to eq([])
      expect(run_checks(segment("hello wrold", locale: nil), checks: [:spelling])).to eq([])
    end
  end

  describe "untranslated" do
    it "flags empty targets" do
      findings = run_checks(segment("   ", source: "Hello", locale: "de"), checks: [:untranslated])
      expect(findings.map(&:details)).to eq([{ "reason" => "empty" }])
      expect(findings.first.rule_id).to eq("kotoshu/l10n/untranslated")
      expect(findings.first.severity).to eq("error")
    end

    it "flags targets identical to source and does not also run detection" do
      findings = run_checks(segment("Hello world", source: "Hello world", locale: "de"),
                            checks: [:untranslated], detector: static_detector("fr"))
      expect(findings.length).to eq(1)
      expect(findings.first.details["reason"]).to eq("identical")
    end

    it "flags a target detected as another language" do
      findings = run_checks(segment("Bonjour le monde", source: "Hello world", locale: "de"),
                            checks: [:untranslated], detector: static_detector("fr", score: 0.91))
      expect(findings.length).to eq(1)
      finding = findings.first
      expect(finding.details["reason"]).to eq("language")
      expect(finding.details["detected"]).to eq("fr")
      expect(finding.details["expected"]).to eq("de")
      expect(finding.details["score"]).to eq(0.91)
      expect(finding.message).to include("'fr'", "'de'")
    end

    it "accepts a detected language whose base matches a region or script locale" do
      expect(run_checks(segment("Hallo Welt", locale: "de-DE"), checks: [:untranslated],
                                                                detector: static_detector("de"))).to eq([])
      expect(run_checks(segment("你好世界", locale: "zh-Hant-TW"), checks: [:untranslated],
                                                               detector: static_detector("zh"))).to eq([])
    end

    it "skips detection for very short targets and when detection is disabled" do
      expect(run_checks(segment("Hallo", locale: "de"), checks: [:untranslated],
                                                        detector: static_detector("fr"))).to eq([])
      checker = Kotoshu::L10n::Checker.new(checks: [:untranslated], detector: false)
      seg = segment("Bonjour le monde", locale: "de")
      expect(checker.check([seg], file: "x")).to eq([])
    end

    it "masks placeholders before language detection" do
      seen = []
      detector = lambda do |text|
        seen << text
        Kotoshu::Language::Detection.new(code: "de", score: 0.9)
      end
      target = "Hallo {name} aus der Welt"
      run_checks(segment(target, locale: "de"), checks: [:untranslated], detector: detector)
      expect(seen.first.length).to eq(target.length)
      expect(seen.first).not_to include("{")
      expect(seen.first).to include("Hallo", "Welt")
    end

    it "uses Kotoshu.detect_language by default" do
      mismatch = run_checks(segment("Привет, мир", source: "Hello world", locale: "de"),
                            checks: [:untranslated], detector: :default)
      expect(mismatch.map { |f| f.details["reason"] }).to eq(["language"])
      expect(mismatch.first.details["detected"]).to eq("ru")

      match = run_checks(segment("こんにちは、元気ですか？", source: "Hello", locale: "ja"),
                         checks: [:untranslated], detector: :default)
      expect(match).to eq([])
    end

    it "works for target-only segments" do
      findings = run_checks(segment("Bonjour le monde", locale: "de"),
                            checks: [:untranslated], detector: static_detector("fr"))
      expect(findings.map { |f| f.details["reason"] }).to eq(["language"])
    end
  end

  describe "glossary" do
    let(:glossary) { Kotoshu::L10n::Glossary.load(l10n_fixture("glossary.yml")) }

    it "loads per-locale required, allowed and banned entries and matches base locales" do
      de = glossary.entries_for("de")
      expect(de[:required].map { |e| e["source"] }).to eq(["log in"])
      expect(de[:allowed].map { |e| e["targets"] }).to eq([["anmelden", "einloggen"]])
      expect(de[:banned].map { |e| e["term"] }).to eq(["Login", "Einloggen"])
      expect(glossary.entries_for("de-DE")[:required].length).to eq(1)
      expect(glossary.entries_for("fr")[:banned].map { |e| e["term"] }).to eq(["cliquer"])
      expect(glossary.entries_for("es")[:required]).to eq([])
    end

    it "checks required translations case-insensitively" do
      pass = run_checks(segment("Bitte anmelden", source: "Log in now", locale: "de"),
                        checks: [:glossary], glossary: glossary)
      expect(pass).to eq([])

      findings = run_checks(segment("Bitte registrieren", source: "LOG IN NOW", locale: "de"),
                            checks: [:glossary], glossary: glossary)
      expect(findings.map(&:rule_id)).to eq(["kotoshu/l10n/glossary-required"])
      expect(findings.first.severity).to eq("error")
      expect(findings.first.message).to include("anmelden", "log in")
    end

    it "honours case_sensitive entries" do
      exact = Kotoshu::L10n::Glossary.from_yaml(<<~YAML)
        de:
          required:
            - { source: "Log in", target: "anmelden", case_sensitive: true }
      YAML
      expect(run_checks(segment("Bitte anmelden", source: "log in", locale: "de"),
                        checks: [:glossary], glossary: exact)).to eq([])
      findings = run_checks(segment("Bitte anmelden", source: "Log in", locale: "de"),
                            checks: [:glossary], glossary: exact)
      expect(findings).to eq([])

      findings = run_checks(segment("Bitte registrieren", source: "Log in", locale: "de"),
                            checks: [:glossary], glossary: exact)
      expect(findings.map(&:rule_id)).to eq(["kotoshu/l10n/glossary-required"])

      banned = Kotoshu::L10n::Glossary.from_yaml(<<~YAML)
        de:
          banned:
            - { term: "Login", case_sensitive: true }
      YAML
      expect(run_checks(segment("login hier", locale: "de"), checks: [:glossary],
                                                             glossary: banned)).to eq([])
      expect(run_checks(segment("Login hier", locale: "de"), checks: [:glossary],
                                                             glossary: banned).map(&:rule_id)).to eq(["kotoshu/l10n/glossary-banned"])
    end

    it "requires one of the allowed translations" do
      expect(run_checks(segment("Hier anmelden", source: "Sign in here", locale: "de"),
                        checks: [:glossary], glossary: glossary)).to eq([])
      expect(run_checks(segment("Hier einloggen", source: "Sign in here", locale: "de"),
                        checks: [:glossary], glossary: glossary)).to eq([])

      findings = run_checks(segment("Hier registrieren", source: "Sign in here", locale: "de"),
                            checks: [:glossary], glossary: glossary)
      expect(findings.map(&:rule_id)).to eq(["kotoshu/l10n/glossary-allowed"])
      expect(findings.first.severity).to eq("warning")
      expect(findings.first.details["targets"]).to eq(["anmelden", "einloggen"])
    end

    it "flags banned terms, including source-triggered bans" do
      not_triggered = run_checks(segment("Einloggen hier", source: "Other text", locale: "de"),
                                 checks: [:glossary], glossary: glossary)
      expect(not_triggered).to eq([])

      findings = run_checks(segment("einloggen Formular", source: "Log in form", locale: "de"),
                            checks: [:glossary], glossary: glossary)
      rules = findings.map(&:rule_id)
      expect(rules).to contain_exactly("kotoshu/l10n/glossary-required",
                                       "kotoshu/l10n/glossary-banned")
      banned = findings.find { |f| f.rule_id == "kotoshu/l10n/glossary-banned" }
      expect(banned.message).to include("'Einloggen'", "'Anmelden'")
      expect(banned.details["replacement"]).to eq("Anmelden")
    end

    it "flags global banned terms regardless of source and respects word boundaries" do
      findings = run_checks(segment("Login hier", source: nil, locale: "de"),
                            checks: [:glossary], glossary: glossary)
      expect(findings.map(&:rule_id)).to eq(["kotoshu/l10n/glossary-banned"])
      expect(findings.first.details["term"]).to eq("Login")
      expect(findings.first.details["replacement"]).to eq("Anmeldung")

      expect(run_checks(segment("Logins hier", locale: "de"), checks: [:glossary],
                                                              glossary: glossary)).to eq([])
    end

    it "matches CJK terms as substrings" do
      cjk = Kotoshu::L10n::Glossary.from_yaml(<<~YAML)
        zh:
          banned:
            - { term: "登录", replacement: "登入" }
      YAML
      findings = run_checks(segment("请登录系统", locale: "zh-Hans-CN"), checks: [:glossary],
                                                                    glossary: cjk)
      expect(findings.map(&:rule_id)).to eq(["kotoshu/l10n/glossary-banned"])
      expect(findings.first.locale).to eq("zh-Hans-CN")
    end

    it "loads the accepted entries from CSV" do
      csv = Kotoshu::L10n::Glossary.load(l10n_fixture("glossary.csv"))
      expect(csv.entries_for("de")[:allowed].first["targets"]).to eq(%w[anmelden einloggen])

      findings = run_checks(segment("einloggen Formular", source: "Log in form", locale: "de"),
                            checks: [:glossary], glossary: csv)
      expect(findings.map(&:rule_id)).to contain_exactly("kotoshu/l10n/glossary-required",
                                                         "kotoshu/l10n/glossary-banned")

      pass = run_checks(segment("Bitte anmelden", source: "Log in", locale: "de"),
                        checks: [:glossary], glossary: csv)
      expect(pass).to eq([])
    end

    it "accepts a list of locale objects in YAML and raises on malformed input" do
      yaml = <<~YAML
        - locale: fr
          banned:
            - { term: "cliquer", replacement: "sélectionner" }
      YAML
      glossary = Kotoshu::L10n::Glossary.from_yaml(yaml)
      expect(run_checks(segment("cliquer ici", locale: "fr"), checks: [:glossary],
                                                              glossary: glossary).map(&:rule_id)).to eq(["kotoshu/l10n/glossary-banned"])
      expect { Kotoshu::L10n::Glossary.load("/nonexistent/glossary.yml") }
        .to raise_error(ArgumentError, /not found/)
      expect { Kotoshu::L10n::Glossary.from_yaml("de:\n  required:\n    - {}\n") }
        .to raise_error(ArgumentError)
      expect { Kotoshu::L10n::Glossary.from_csv("de,unknown,a,b,,\n") }
        .to raise_error(ArgumentError, /Unknown glossary type/)
    end
  end

  describe "placeholders" do
    it "matches printf specifiers, including positional and Apple forms" do
      expect(run_checks(segment("Hallo %s, %d Elemente", source: "Hello %s, %d items", locale: "de"),
                        checks: [:placeholder])).to eq([])
      expect(run_checks(segment("Hallo %@", source: "Hello %@", locale: "de"),
                        checks: [:placeholder])).to eq([])
      expect(run_checks(segment("Hallo %1$s von %2$s", source: "Hello %1$s of %2$s", locale: "de"),
                        checks: [:placeholder])).to eq([])
      expect(run_checks(segment("Hallo %{name}", source: "Hi %{name}", locale: "de"),
                        checks: [:placeholder])).to eq([])
    end

    it "flags missing and unexpected printf specifiers" do
      missing = run_checks(segment("Hallo %s", source: "Hello %s, %d items", locale: "de"),
                           checks: [:placeholder])
      expect(missing.length).to eq(1)
      expect(missing.first.rule_id).to eq("kotoshu/l10n/placeholder")
      expect(missing.first.severity).to eq("error")
      expect(missing.first.details["missing"]).to eq(["%d"])
      expect(missing.first.details["unexpected"]).to eq([])
      expect(missing.first.message).to include("missing '%d'")

      positional = run_checks(segment("Hallo %s von %s", source: "Hello %1$s of %2$s", locale: "de"),
                              checks: [:placeholder])
      expect(positional.first.details["missing"]).to eq(["%1$s", "%2$s"])
      expect(positional.first.details["unexpected"]).to eq(["%s", "%s"])

      apple = run_checks(segment("Hallo %s", source: "Hello %@", locale: "de"),
                         checks: [:placeholder])
      expect(apple.first.details["unexpected"]).to eq(["%s"])
      expect(apple.first.details["missing"]).to eq(["%@"])
    end

    it "compares ICU argument names, including nested plural arguments" do
      source = "{count, plural, one {# item} other {# items}} by {name}"
      target = "{count, plural, one {# Element} other {# Elemente}} von {name}"
      expect(run_checks(segment(target, source: source, locale: "de"),
                        checks: [:placeholder])).to eq([])

      renamed = "{count, plural, one {# Element} other {# Elemente}} von {nombre}"
      findings = run_checks(segment(renamed, source: source, locale: "de"),
                            checks: [:placeholder])
      expect(findings.first.details["missing"]).to eq(["{name}"])
      expect(findings.first.details["unexpected"]).to eq(["{nombre}"])
    end

    it "compares HTML tag structure and reports order changes" do
      expect(run_checks(segment("Klick <b>hier</b>", source: "Click <b>here</b>", locale: "de"),
                        checks: [:placeholder])).to eq([])

      findings = run_checks(segment("Klick <i>hier</i>", source: "Click <b>here</b>", locale: "de"),
                            checks: [:placeholder])
      expect(findings.first.details["missing"]).to eq(["<b>", "</b>"])
      expect(findings.first.details["unexpected"]).to eq(["<i>", "</i>"])

      reordered = run_checks(
        segment("<i>b</i><b>a</b><br/>", source: "<b>a</b><i>b</i><br />", locale: "de"),
        checks: [:placeholder]
      )
      expect(reordered.length).to eq(1)
      expect(reordered.first.details["missing"]).to eq([])
      expect(reordered.first.details["unexpected"]).to eq([])
      expect(reordered.first.details["order_mismatch"]).to be(true)
      expect(reordered.first.message).to include("different order")
    end

    it "combines categories in one finding and skips source-less segments" do
      findings = run_checks(
        segment("Hallo {name} <b>!</b>", source: "Hello {name} %s <b>!</b>", locale: "de"),
        checks: [:placeholder]
      )
      expect(findings.length).to eq(1)
      expect(findings.first.details["missing"]).to eq(["%s"])

      expect(run_checks(segment("Hallo %s", source: nil, locale: "de"),
                        checks: [:placeholder])).to eq([])
      expect(run_checks(segment("", source: "Hello %s", locale: "de"),
                        checks: [:placeholder])).to eq([])
      expect(run_checks(segment("Hallo %s", source: "", locale: "de"),
                        checks: [:placeholder])).to eq([])
    end
  end

  describe "ICU MessageFormat syntax" do
    it "accepts valid messages, variations and quoting" do
      valid = [
        "Hallo {name}",
        "{count, plural, one {# Element} other {# Elemente}}",
        "{g, select, male {Herr} female {Frau} other {Person}}",
        "{g, select, other {{n, plural, one {# item} other {# items}}}}",
        "{n, plural, offset:1 =0 {keine} one {# Element} other {# Elemente}}",
        "{n, number, ::currency/USD}",
        "{d, date, short}",
        "I'm {name}",
        "Use '{' and '}' literally"
      ]
      valid.each do |text|
        expect(Kotoshu::L10n::Icu.parse(text).errors).to eq([]), text
      end
    end

    it "reports parser errors with offset and message" do
      {
        "Hallo {name" => /Unclosed argument 'name'/,
        "Hi {name}}" => /Unmatched '}'/,
        "Hi {}" => /Empty argument/,
        "{n, numberr}" => /Unknown ICU argument type 'numberr'/,
        "{count, plural, one {# Element}}" => /missing the 'other' branch/,
        "{count, plural, =x {a} other {b}}" => /Invalid selector '=x'/,
        "{count, plural, offset:x one {# a} other {# b}}" => /offset:/,
        "{count, plural, one # item other {# items}}" => /Expected '\{' after selector 'one'/,
        "{count, plural, one {# a} other {# b}" => /Unclosed plural argument 'count'/
      }.each do |text, pattern|
        errors = Kotoshu::L10n::Icu.parse(text).errors
        expect(errors).not_to be_empty, text
        expect(errors.first.message).to match(pattern), "#{text}: #{errors.map(&:message)}"
      end
    end

    it "extracts nested argument names and masks syntax while keeping prose" do
      text = "{count, plural, one {# item for {name}} other {# items}}"
      result = Kotoshu::L10n::Icu.parse(text)
      expect(result.arguments).to include("count", "name")
      expect(result.masked.length).to eq(text.length)
      expect(result.masked).to include("item for", "items")
      expect(result.masked).not_to include("count", "plural", "one", "other", "{", "}", "#")
      expect(result.errors).to eq([])
    end

    it "emits one icu-syntax finding per parser error when the message uses braces" do
      findings = run_checks(segment("Hallo {name", source: "Hello {name}", locale: "de"),
                            checks: [:icu])
      expect(findings.length).to eq(1)
      expect(findings.first.rule_id).to eq("kotoshu/l10n/icu-syntax")
      expect(findings.first.severity).to eq("error")
      expect(findings.first.message).to include("Unclosed argument")
      expect(findings.first.details["offset"]).to eq(6)

      multiple = run_checks(segment("Invalid {a, b} {c", source: "Invalid {a, b} {c}", locale: "de"),
                            checks: [:icu])
      expect(multiple.length).to eq(2)
      expect(multiple.map(&:details).map { |d| d["error"] }).to include(
        a_string_including("Unknown ICU argument type 'b'"),
        a_string_including("Unclosed argument 'c'")
      )
    end

    it "skips messages without braces, including a lone closing brace" do
      expect(run_checks(segment("Hallo Welt", source: "Hello world", locale: "de"),
                        checks: [:icu])).to eq([])
      expect(run_checks(segment("Hallo }", source: "Hello }", locale: "de"),
                        checks: [:icu])).to eq([])
      expect(run_checks(segment("Hallo", source: "Hello {name}", locale: "de"),
                        checks: [:icu])).to eq([])
    end
  end

  describe "punctuation" do
    it "flags ASCII punctuation adjacent to Chinese text and suggests full-width marks" do
      {
        "," => "，", "." => "。", ";" => "；", ":" => "：", "!" => "！", "?" => "？"
      }.each do |ascii, fullwidth|
        findings = run_checks(segment("你好#{ascii}世界", locale: "zh"), checks: [:punctuation])
        expect(findings.length).to eq(1), ascii
        expect(findings.first.rule_id).to eq("kotoshu/l10n/punctuation")
        expect(findings.first.severity).to eq("warning")
        expect(findings.first.details["kind"]).to eq("cjk-fullwidth")
        expect(findings.first.details["character"]).to eq(ascii)
        expect(findings.first.details["expected"]).to eq(fullwidth)
        expect(findings.first.details["offset"]).to eq(2)
      end

      expect(run_checks(segment("你好。世界，再见！", locale: "zh-Hans-CN"),
                        checks: [:punctuation])).to eq([])
      expect(run_checks(segment("版本 1.2", locale: "zh"), checks: [:punctuation])).to eq([])
      expect(run_checks(segment("Hello, world", locale: "zh"), checks: [:punctuation])).to eq([])
    end

    it "uses the Japanese comma in Japanese text" do
      findings = run_checks(segment("こんにちは,世界", locale: "ja"), checks: [:punctuation])
      expect(findings.length).to eq(1)
      expect(findings.first.details["expected"]).to eq("、")
      expect(findings.first.details["offset"]).to eq(5)
      expect(run_checks(segment("こんにちは、世界。", locale: "ja-JP"),
                        checks: [:punctuation])).to eq([])
    end

    it "requires no-break spaces before French punctuation" do
      attached = run_checks(segment("Bonjour!", locale: "fr"), checks: [:punctuation])
      expect(attached.length).to eq(1)
      expect(attached.first.details["kind"]).to eq("french-nbsp-missing")
      expect(attached.first.details["character"]).to eq("!")

      spaced = run_checks(segment("Bonjour !", locale: "fr"), checks: [:punctuation])
      expect(spaced.length).to eq(1)
      expect(spaced.first.details["kind"]).to eq("french-nbsp-space")
      expect(spaced.first.message).to include("U+00A0")

      %w[: ; ! ?].each do |mark|
        ok = run_checks(segment("Bonjour\u00A0#{mark} oui", locale: "fr"), checks: [:punctuation])
        expect(ok).to eq([]), mark
        narrow = run_checks(segment("Bonjour\u202F#{mark} oui", locale: "fr"), checks: [:punctuation])
        expect(narrow).to eq([]), mark
      end

      expect(run_checks(segment("Bonjour?!", locale: "fr"), checks: [:punctuation]).length).to eq(1)
      expect(run_checks(segment("https://example.com/a", locale: "fr"),
                        checks: [:punctuation])).to eq([])
      expect(run_checks(segment("Il est 12:30", locale: "fr"), checks: [:punctuation])).to eq([])
      expect(run_checks(segment("Bonjour!", locale: "fr-CA"),
                        checks: [:punctuation]).length).to eq(1)
    end

    it "requires no-break spaces inside French guillemets" do
      findings = run_checks(segment("« Bonjour »", locale: "fr"), checks: [:punctuation])
      expect(findings.length).to eq(2)
      expect(findings.map { |f| f.details["kind"] }).to eq(%w[french-guillemet french-guillemet])
      expect(findings.map { |f| f.details["offset"] }).to eq([0, 10])
      expect(run_checks(segment("«\u00A0Bonjour\u00A0»", locale: "fr"),
                        checks: [:punctuation])).to eq([])
    end

    it "flags straight double quotes in German and accepts German quotation marks" do
      findings = run_checks(segment('"Hallo" Welt', locale: "de"), checks: [:punctuation])
      expect(findings.length).to eq(1)
      expect(findings.first.details["kind"]).to eq("german-quotes")
      expect(findings.first.details["offset"]).to eq(0)
      expect(findings.first.message).to include("„…“")
      expect(run_checks(segment("„Hallo“ Welt", locale: "de"), checks: [:punctuation])).to eq([])
      expect(run_checks(segment('"Hallo"', locale: "de-AT"), checks: [:punctuation]).length).to eq(1)
    end

    it "applies no locale-specific punctuation rules to other locales" do
      expect(run_checks(segment('"Hallo"', locale: "en"), checks: [:punctuation])).to eq([])
      expect(run_checks(segment("Bonjour!", locale: "en"), checks: [:punctuation])).to eq([])
      expect(run_checks(segment("你好,世界", locale: "en"), checks: [:punctuation])).to eq([])
      expect(run_checks(segment("你好,世界", locale: nil), checks: [:punctuation])).to eq([])
    end
  end

  describe "checker selection" do
    it "runs only the requested checks and rejects unknown names" do
      seg = segment("你好,世界", source: "same", locale: "zh")
      findings = run_checks(seg, checks: [:punctuation])
      expect(findings.map(&:check)).to eq(["punctuation"])
      expect { Kotoshu::L10n::Checker.new(checks: [:nope]) }
        .to raise_error(ArgumentError, /Unknown l10n check/)
      expect { Kotoshu::L10n::Checker.new(detector: "nope") }
        .to raise_error(ArgumentError, /detector/)
    end
  end
end
