# Localization QA

`Kotoshu::L10n` checks translation catalogs for spelling, untranslated
segments, glossary adherence, placeholder integrity, ICU MessageFormat
syntax and language-specific punctuation. The `kotoshu l10n check`
command wraps the same checks for pipelines. Catalog files are
read-only: checking never writes to or modifies a catalog.

## Catalog formats

Every reader returns segments with `id`, `source`, `target`, `locale`,
`line` (1-based line in the file) and `state` preserved. Formats that
carry only target text return `source: nil`.

| Format | Extensions | Segment id | Source | State |
|---|---|---|---|---|
| XLIFF 1.2 | `.xliff`, `.xlf` | `<trans-unit id>` | `<source>` | `<target state>` |
| XLIFF 2.x | `.xliff`, `.xlf` | `<unit id>` (`<unit>/<segment>` when a unit has several segments) | `<source>` | `<segment state>` |
| gettext PO | `.po`, `.pot` | `msgid`, prefixed `msgctxt\|` when context is present; `msgid[N]` for plural forms | `msgid` / `msgid_plural` | `fuzzy` |
| JSON i18n | `.json` | dotted path (`menu.title`, `items[0]`) | `nil`, or `source` in `{ "source", "target" }` leaf objects | — |
| Flutter ARB | `.arb` | key (entries starting with `@` are metadata and skipped) | `nil` | — |
| Android XML | `.xml` (`<resources>`) | `name`; `name[quantity]` for plurals; `name[index]` for arrays | `nil` | — |
| Apple `.strings` | `.strings` | key string | key string | — |
| Apple String Catalog | `.xcstrings` | key; `key[type:case]` for variations | key string | `stringUnit.state`, or `missing`/`new` |

The locale comes from the catalog when it declares one (XLIFF
`target-language`/`trgLang`, PO `Language:` header, ARB `@@locale`,
Android `values-<locale>/`, Apple `<locale>.lproj/`, `.xcstrings`
localization keys) and otherwise from the path (`de.po`, `app_de.arb`,
`locales/de/messages.po`) or `--locale`. In a directory walk, files
belonging to another locale are skipped; Android `values/` source files
are skipped when a target locale is requested.

## Checks

- **spelling** (`kotoshu/l10n/spelling`, warning): target text through
  `Kotoshu.check` for the target locale. Cache-only: run
  `kotoshu setup LANG` first. Placeholders, HTML tags, URLs and ICU
  syntax are masked before checking, keeping offsets aligned.
- **untranslated** (`kotoshu/l10n/untranslated`, error): empty target,
  target identical to source, or prose detected as another language by
  `Kotoshu.detect_language` (`lid-176` when set up, heuristic fallback
  otherwise). Targets with fewer than two words or six letters skip
  language detection.
- **glossary** (`kotoshu/l10n/glossary-required` error,
  `kotoshu/l10n/glossary-allowed` warning,
  `kotoshu/l10n/glossary-banned` error): see below.
- **placeholder** (`kotoshu/l10n/placeholder`, error): printf
  specifiers (`%s`, `%d`, `%1$s`, `%@`, `%f`, `%{name}`), ICU argument
  names (`{name}`, including nested plural/select branches) and HTML
  tag structure (`<b>`, `</b>`, `<br/>`) must match between source and
  target. HTML attributes are not compared except placeholders inside
  them. Segments without a source skip this check.
- **icu-syntax** (`kotoshu/l10n/icu-syntax`, error): ICU MessageFormat
  syntax of the target — balanced braces, known argument types
  (`number`, `date`, `time`, `spellout`, `ordinal`, `duration`,
  `plural`, `select`, `selectordinal`), `other` branch required for
  plural/select, valid `=N` selectors and `offset:N`, and ICU
  apostrophe quoting (`'{'` for literal braces). Runs when the source
  or target contains an opening brace.
- **punctuation** (`kotoshu/l10n/punctuation`, warning):
  - `zh`, `ja`: ASCII `, . ; : ! ?` next to CJK text; suggests the
    full-width mark (`，。；：！？`, and `、` for the Japanese comma).
  - `fr`: no-break space (U+00A0 or U+202F) required before `: ; ! ?`
    and inside guillemets `« … »`, never a regular space. URLs and
    times are ignored.
  - `de`: straight double quotes `"`; suggests `„…“`.

  Locale rules apply to the base language (`fr-CA` uses the French
  rules, `zh-Hans-CN` the Chinese rules).

## Glossary

YAML (locale-keyed mapping, or a list of objects carrying `locale`):

```yaml
de:
  required:
    - { source: "log in", target: "anmelden" }
  allowed:
    - { source: "sign in", targets: ["anmelden", "einloggen"] }
  banned:
    - { term: "Login", replacement: "Anmeldung" }
    - { source: "log in", term: "Einloggen", replacement: "Anmelden" }
```

CSV with the header
`locale,type,source,target,replacement,case_sensitive`:

```csv
locale,type,source,target,replacement,case_sensitive
de,required,log in,anmelden,,
de,allowed,sign in,anmelden,,
de,allowed,sign in,einloggen,,
de,banned,,Login,Anmeldung,
```

- `required`: when source contains the source term, the target must
  contain the translation.
- `allowed`: when source contains the source term, the target must
  contain at least one approved translation (rows with the same source
  term are grouped).
- `banned`: flags the banned term in the target; when `source` is
  given, only segments whose source contains it are checked.
  `replacement` is reported as the suggested term.

Matching is case-insensitive by default; `case_sensitive: true` makes
it exact. Latin-script terms match on Unicode word boundaries; CJK
terms match as substrings.

## Command

```text
kotoshu l10n check PATH ... --locale de [--glossary FILE] [--format text|json|sarif]
```

`PATH` may be one or more catalog files or directories. Directory
walks recurse through catalog extensions, skip hidden files, `.git`,
`node_modules`, `vendor`, `target`, `build` and `dist`, and sniff JSON
and XML so project files such as `package.json` or layout XML are
ignored. `--glossary` takes a YAML or CSV file.

Exit codes follow the main CLI contract:

| code | meaning |
|---|---|
| 0 | no findings |
| 1 | findings reported |
| 2 | usage error: missing path or `--locale`, bad glossary, malformed catalog |
| 3 | target-locale dictionary not set up (`kotoshu setup LANG`) |

### JSON output

Top-level counts plus `files`, keyed by file path and then by segment
id. Segments with no findings are omitted; a clean file maps to `{}`.

```json
{
  "success": false,
  "locale": "de",
  "fileCount": 1,
  "segmentCount": 2,
  "findingCount": 1,
  "files": {
    "locales/de/messages.po": {
      "greeting": [
        {
          "rule_id": "kotoshu/l10n/placeholder",
          "check": "placeholder",
          "severity": "error",
          "message": "Placeholders differ from source: missing '{name}'; unexpected '{nombre}'.",
          "file": "locales/de/messages.po",
          "locale": "de",
          "segment_id": "greeting",
          "line": 8,
          "source": "Hello {name}",
          "target": "Hallo {nombre}",
          "details": { "missing": ["{name}"], "unexpected": ["{nombre}"] }
        }
      ]
    }
  }
}
```

### SARIF output

SARIF 2.1.0 with one run. `tool.driver.rules` lists every
`kotoshu/l10n/*` rule. Each result carries the rule id, level
(`error` or `warning`), message, `physicalLocation` with the catalog
uri and `region.startLine`, `logicalLocations[0].name` set to the
segment id, and `properties` with `segmentId`, `locale` and the check
details.

## Library API

```ruby
segments = Kotoshu::L10n.read("locales/de/messages.po")
report = Kotoshu::L10n.check("locales/de", locale: "de", glossary: "glossary.yml")
report.success?        # => false
report.to_json         # JSON keyed by file and segment id
report.to_sarif        # SARIF 2.1.0
report.to_text         # human-readable
report.findings.each { |f| puts "#{f.segment_id}: #{f.rule_id} #{f.message}" }
```

`Kotoshu::L10n::Checker` accepts `checks:` (any of `spelling`,
`untranslated`, `glossary`, `placeholder`, `icu`, `punctuation`),
`spellchecker:` (a callable overriding `Kotoshu.check`), `detector:`
(a callable overriding `Kotoshu.detect_language`, or `false` to
disable language detection) and `glossary:`. `Kotoshu::L10n::Reader`
and `Segment` are available for custom pipelines.

## Notes

- Spelling requires the target locale's dictionary in the cache; a
  missing dictionary raises `Kotoshu::ResourceNotSetupError`
  (CLI exit 3).
- Without the `lid-176` model the heuristic detector covers fewer
  languages and can misclassify short Latin-script targets; set up
  the model with `Kotoshu.setup_lid` for full detection.
- JSON i18n, ARB and Android XML carry no source text, so placeholder
  comparison and source-based glossary rules do not apply to them;
  untranslated detection, spelling, ICU syntax, punctuation, banned
  terms and glossary allowed lists still run.
- No fix mode: catalogs are never written.
