# Rule packs

Rule packs are named authoring tiers that a document is checked against
as a whole. They are original YAML rules loaded through the same
`Kotoshu::Grammar::RuleLoader` as the core grammar rules: token-level
rules use the pattern DSL, and sentence-, paragraph- and
document-scoped rules use a `check` key. Every pack rule carries a
stable ID, a rationale and a clean-text example pair.

The core per-language grammar rules stay the default tier. Selecting a
pack checks the document against that pack only (spelling, when run
through `kotoshu check`, is unchanged).

| Profile | What it is for |
|---|---|
| `default` | the core per-language grammar rules (no option needed) |
| `plain` | plain language: sentence length, passive voice, nominalisations, complex words, undefined acronyms, double negatives, nested clauses, long paragraphs, negative contractions, and readability scores; see [plain-language.md](plain-language.md) |
| `iso` | ISO/IEC house style: requirement wording (`shall` vs `must`/`will`), standard reference forms, unit and date style, heading capitalisation, defined-term consistency, explicit cross-references, heading numbering |
| `oiml` | OIML SMART writing style: complete sentences, an agent stated for every requirement, no fragments, no coined labels, no marketing register |
| `legal` | legal drafting: `shall`/`may`/`must` obligations, defined terms, cross-reference forms, numbering, no contractions |

The packs are English-only. Requesting a pack for another language
raises `Kotoshu::Grammar::UnknownProfileError`.

## Selecting a pack

On the CLI (`kotoshu check`):

```text
kotoshu check --profile iso draft.adoc
kotoshu check --profile plain --format json doc.md
kotoshu check --rules iso draft.adoc              # same as --profile
kotoshu check --rules ISO_SHALL_NOT_MUST draft.adoc
kotoshu check --rules ISO_SHALL_NOT_MUST,ISO_UNIT_SPACE draft.adoc
kotoshu check --profile iso --format sarif doc.adoc
```

`--profile NAME` selects a pack. `--rules` accepts a pack name or a
comma-separated list of rule IDs; an unknown pack or rule ID exits 2
with the list of valid choices. The same selection is available in the
Ruby API:

```ruby
# findings only
Kotoshu.grammar_check(text, profile: :iso, format: :asciidoc)
Kotoshu.grammar_check(text, rules: "iso")
Kotoshu.grammar_check(text, rules: ["ISO_SHALL_NOT_MUST"])
Kotoshu.grammar_check(text, rules: ["LEGAL_MAY_NOT", "LEGAL_AND_OR"])

# findings plus the readability report (a Hash for the plain profile)
Kotoshu.grammar_result(text, profile: :plain)
Kotoshu.grammar_result(text, profile: :iso, format: :asciidoc)
Kotoshu.readability(text, language: "en")

# pack metadata and rule documentation (ids, rationale, examples)
Kotoshu.rule_packs
Kotoshu.rule_pack("iso")
```

Each finding is a hash with `rule_id`, `category`, `severity`,
`message`, `rationale`, `start_offset`, `end_offset` (inclusive,
character offsets into the source), 1-based `line` and `column`,
`target_word`, `suggestions`, `sentence`, and `wcag` where the rule has
an advisory accessibility relation.

`kotoshu check --profile NAME` reports spelling errors and rule
findings together. Text output lists one line per finding; JSON adds
`profile`, `ruleFindingCount`, `ruleFindings` (with `rationale` and
`suggestions`) and fails `success` when findings exist; SARIF adds one
result per finding (level `error` or `warning`), the active pack's
rules to `tool.driver.rules`, and the profile to `run.properties`.

## AsciiDoc and Metanorma

AsciiDoc sources (`.adoc`, `.asciidoc`, or `format: :asciidoc`) are
read through `Kotoshu::Documents::AsciidocDocument`, which extracts
only prose:

- paragraphs, section titles (kept as heading nodes with their level),
  list items (with list/ordered-number metadata), admonition bodies and
  table cell text are checked;
- source, listing, literal and passthrough blocks (`----`, `....`,
  `++++`, fenced blocks), comment blocks (`////`) and `//` comments,
  attribute entries (`:name: value`), attribute and anchor lines
  (`[source,...]`, `[[id]]`), `include::`/`image::` directives and
  inline monospace, passthrough, math and link targets are skipped;
- inline bold, italic, heading and list markers are dropped while
  their text is kept;
- every finding carries the source offset, line and column in the
  original `.adoc` file.

Markdown sources (`.md`, `.markdown`, `.mdx` or `format: :markdown`)
are read the same way by `Kotoshu::Documents::MarkdownDocument`
(fenced code, inline code, link targets, HTML comments and front
matter skipped).

Inline code inside a paragraph is removed, so the word count and
sentence boundaries ignore code spans.

### Metanorma / Rake hook

`Kotoshu::Tasks::MetanormaTask` runs the ISO pack over AsciiDoc
sources without requiring a spelling dictionary and fails the build on
error-severity findings. Wire it into a document build:

```ruby
# Rakefile
require "kotoshu/tasks"

Kotoshu::Tasks::MetanormaTask.new          # defines rake kotoshu:metanorma
task html: "kotoshu:metanorma"             # fail the build before rendering
```

Customise the pack, files or failure floor with `RuleTask`:

```ruby
Kotoshu::Tasks::RuleTask.new(:house_style) do |t|
  t.files = FileList["sources/**/*.adoc"]
  t.profile = "iso"            # or rules = ["ISO_SHALL_NOT_MUST"]
  t.severity_floor = "error"   # "warning" fails on warnings too
  t.fail_on_error = true
end
```

`CheckTask` (the default `rake kotoshu:check`) also accepts `profile`
and `rules`, so a repository can combine spelling and a rule pack.

## Disabling a rule inline

The inline ignore directives work for rule findings as well as
spelling. Name the rule ID in the word list:

```asciidoc
// kotoshu:disable-next-line ISO_SHALL_NOT_MUST
The device must be watertight.
```

```markdown
<!-- kotoshu:disable-next-line ISO_SHALL_NOT_MUST -->
The device must be watertight.
```

- `kotoshu:disable-line` suppresses every finding on its line;
- `kotoshu:disable-next-line` suppresses the next line; an optional
  word list restricts it to the listed rule IDs or target words;
- `kotoshu:disable-file` / `kotoshu:enable-file` bracket a block
  (nestable).

## Rule reference

Run `Kotoshu.rule_pack("<name>")` for the machine-readable list with
rationale and examples for every rule.

### `plain` — plain language

| Rule ID | Severity | Checks |
|---|---|---|
| `PLAIN_SENTENCE_LENGTH` | warning | sentences over 25 words |
| `PLAIN_LONG_PARAGRAPH` | warning | paragraphs over 6 sentences or 150 words |
| `PLAIN_PASSIVE_VOICE` | warning | passive voice as a POS pattern (`be` + optional adverb + past participle) |
| `PLAIN_NOMINALISATION` | warning | nominalisations (`-tion`, `-sion`, `-ment`, `-ance`, `-ence`, `-ity`, `-ness`) |
| `PLAIN_COMPLEX_WORD` | warning | 12+ letter words outside the top 1,000 frequency band |
| `PLAIN_UNDEFINED_ACRONYM` | warning | acronyms not defined at first use |
| `PLAIN_DOUBLE_NEGATIVE` | warning | two negative elements in one clause |
| `PLAIN_NESTED_CLAUSE` | warning | more than 3 subordinate clauses in a sentence |
| `PLAIN_CONTRACTIONS` | warning | negative contractions (`can't`, `don't`, ...) |

Every plain rule carries an advisory WCAG 3.1 relation; readability
scores and the formulas are described in
[plain-language.md](plain-language.md).

### `iso` — ISO/IEC house style

| Rule ID | Severity | Checks |
|---|---|---|
| `ISO_SHALL_NOT_MUST` | error | `must` is not used for requirements; use `shall` |
| `ISO_SHALL_NOT_WILL` | error | obligation phrases written with `will`; use `shall` |
| `ISO_STANDARD_REFERENCE` | error | standard references as `ISO 1234:2020` / `ISO/IEC 27001` (space, slash, colon) |
| `ISO_UNIT_SPACE` | error | a space between a value and its unit (`5 kg`, `20 °C`) |
| `ISO_DATE_FORMAT` | error | day-month-year dates (`1 January 2020`) or ISO 8601, not month-first or slash dates |
| `ISO_TITLE_CASE` | error | sentence case for section headings |
| `ISO_DEFINED_TERM_CASE` | error | a defined term keeps its defined capitalisation |
| `ISO_AMBIGUOUS_CROSSREF` | error | relative cross-references (`the table above`, `as stated below`) replaced by a numbered reference |
| `ISO_CONTRACTIONS` | error | no contractions |
| `ISO_HEADING_LEVELS` | error | heading levels are not skipped and only one level-1 title is used |

### `oiml` — OIML SMART writing style

| Rule ID | Severity | Checks |
|---|---|---|
| `OIML_AGENT_STATED` | error | a requirement starts with the agent, not the modal (`Shall be ...`) |
| `OIML_COMPLETE_SENTENCE` | error | prose sentences end with a full stop (or colon/semicolon lead-in) |
| `OIML_NO_FRAGMENTS` | error | sentences have a subject and a finite verb |
| `OIML_NO_COINED_LABELS` | error | coined labels (`so-called`, `what we call`) are replaced by the object or property |
| `OIML_MARKETING_REGISTER` | error | promotional adjectives (`seamless`, `robust`, `comprehensive`, ...) are replaced by a testable statement |
| `OIML_CONTRACTIONS` | error | no contractions |

### `legal` — legal drafting

| Rule ID | Severity | Checks |
|---|---|---|
| `LEGAL_SHALL_NOT_MUST` | error | obligations use `shall`, permissions `may`; not `must` |
| `LEGAL_MAY_NOT` | error | ambiguous `may not`; use `shall not` (prohibition) or `need not` (discretion) |
| `LEGAL_AND_OR` | error | ambiguous `and/or` |
| `LEGAL_HEREINAFTER` | error | define the term inline as `"Term"` instead of `hereinafter` |
| `LEGAL_DEFINED_TERM_CASE` | error | a defined term keeps its capitalisation on later use |
| `LEGAL_AMBIGUOUS_CROSSREF` | error | relative cross-references replaced by a number |
| `LEGAL_CROSSREF_ABBREVIATION` | error | spell out `cl.`, `para.`, `s.`, `art.` |
| `LEGAL_NUMBERING_LIST` | error | ordered list items numbered consecutively |
| `LEGAL_NUMBERING_HEADINGS` | error | heading levels are not skipped and only one level-1 title is used |
| `LEGAL_CONTRACTIONS` | error | no contractions |

## Limits

The packs are deterministic checks with a false-positive budget, not a
substitute for an editor. AsciiDoc input is checked on prose only; the
spelling pass of `kotoshu check` still reads the whole file. HTML
comments in Markdown are skipped as comments, so an unclosed inline
comment is not parsed as prose. Rule packs are English-only.
