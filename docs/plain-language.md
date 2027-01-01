# Plain language and accessibility linter

`--profile plain` is an original rule tier for plain-language and
accessibility review (WCAG 3.1 Readable, EN 301 549 readability
expectations). It combines deterministic prose checks with local
readability scores. Nothing in this tier is a conformance test: every
finding and score is an advisory heuristic for a reviewer, not a
substitute for a reader.

The tier is English-only (the complex-word check reads the frozen
English frequency bands and the syllable estimate is English).

## Running

```text
kotoshu check --profile plain report.md
kotoshu check --profile plain --format json report.md
kotoshu check --profile plain --format sarif report.adoc
```

```ruby
Kotoshu.grammar_check(text, profile: :plain)
Kotoshu.grammar_result(text, profile: :plain)   # findings + readability
Kotoshu.readability(text, language: "en")         # readability only
Kotoshu.readability(adoc, language: "en", format: :asciidoc)
Kotoshu.rule_pack("plain")                        # rule ids, rationale, WCAG
```

AsciiDoc and Markdown sources are checked on prose only through
`Kotoshu::Documents::AsciidocDocument` / `MarkdownDocument`: source and
listing blocks, attribute entries, comments, inline code, link targets
and headings (for sentence rules) are skipped. Findings carry the
source offset (inclusive `end_offset`), 1-based line and column, a
`rationale`, and the advisory WCAG relation in `wcag`.

## Rules

Every finding relates to a WCAG 3.1 guideline in an advisory capacity;
the relation is not a claim that passing these rules satisfies the
guideline.

| Rule ID | What it checks | Advisory WCAG relation |
|---|---|---|
| `PLAIN_SENTENCE_LENGTH` | sentences over 25 words | WCAG 3.1.5 Reading Level (AAA) |
| `PLAIN_LONG_PARAGRAPH` | paragraphs over 6 sentences or 150 words | WCAG 3.1.5 Reading Level (AAA) |
| `PLAIN_PASSIVE_VOICE` | auxiliary `be` (not `have`) + optional adverb + past participle, as a part-of-speech pattern, not a word list | WCAG 3.1.5 Reading Level (AAA) |
| `PLAIN_NOMINALISATION` | nouns in `-tion/-sion/-ment/-ance/-ence/-ity/-ness` outside a common-noun exception list (`utilisation` -> `use`) | WCAG 3.1.5 Reading Level (AAA) |
| `PLAIN_COMPLEX_WORD` | words of 12+ letters outside the top 1,000 English frequency band (nominalisations are excluded: the rule above owns them) | WCAG 3.1.3 Unusual Words (AAA) |
| `PLAIN_UNDEFINED_ACRONYM` | an all-caps acronym (2+ letters) whose first use has no `full name (ACR)` or `ACR (full name)` definition; common acronyms are exempt | WCAG 3.1.4 Abbreviations (AAA) |
| `PLAIN_DOUBLE_NEGATIVE` | two negative elements in one clause (`don't have no`, `not never`) | WCAG 3.1.5 Reading Level (AAA) |
| `PLAIN_NESTED_CLAUSE` | a sentence with more than 3 subordinate conjunctions/relatives | WCAG 3.1.5 Reading Level (AAA) |
| `PLAIN_CONTRACTIONS` | negative contractions (`can't`, `don't`, `won't`); the pack policy is `avoid_negative` (contraction policy is set per house style in the rule YAML) | WCAG 3.1.5 Reading Level (AAA) |

Each finding carries the exact string, for example
`"WCAG 3.1.5 Reading Level (AAA) - advisory"`, in `wcag` (API and
JSON), in the SARIF result `properties.wcag`, and in the SARIF rule
descriptor.

The complex-word check reads the gem's frozen Kelly frequency tiers
(`top_50`, `top_200`, `top_1000`) shipped in
`lib/kotoshu/data/frozen_kelly/en.json`. A word is flagged when it is
12+ letters long and outside `top_1000` (the band is set in the rule's
`band:` option) or listed in the rule's `exceptions`.

## Readability scores

`Kotoshu.readability(text, language:)` and the `readability` block of
`Kotoshu.grammar_result(text, profile: :plain)` return document-level
scores and one entry per paragraph:

```json
{
  "words": 7,
  "sentences": 1,
  "syllables": 10,
  "characters": 36,
  "longWords": 1,
  "fleschReadingEase": 78.87,
  "fleschKincaidGrade": 2.66,
  "lix": 21.29,
  "automatedReadabilityIndex": 1.69,
  "colemanLiauIndex": -1.62,
  "language": "en",
  "applicability": {
    "fleschReadingEase": true,
    "fleschKincaidGrade": true,
    "lix": true,
    "automatedReadabilityIndex": true,
    "colemanLiauIndex": true
  },
  "formulas": {
    "fleschReadingEase": "206.835 - 1.015 * (words/sentences) - 84.6 * (syllables/words)",
    "fleschKincaidGrade": "0.39 * (words/sentences) + 11.8 * (syllables/words) - 15.59",
    "lix": "(words/sentences) + 100 * (longWords/words)",
    "automatedReadabilityIndex": "4.71 * (characters/words) + 0.5 * (words/sentences) - 21.43",
    "colemanLiauIndex": "0.0588 * (characters/words * 100) - 0.296 * (sentences/words * 100) - 15.8"
  },
  "advisory": "Heuristic readability estimates; not a conformance test and not a substitute for a reader.",
  "paragraphs": [
    { "index": 0, "startOffset": 0, "endOffset": 42, "words": 7, "sentences": 1,
      "syllables": 10, "characters": 36, "longWords": 1,
      "fleschReadingEase": 78.87, "fleschKincaidGrade": 2.66, "lix": 21.29,
      "automatedReadabilityIndex": 1.69, "colemanLiauIndex": -1.62 }
  ]
}
```

- **Flesch Reading Ease** and **Flesch-Kincaid Grade** need syllable
  counts, so they apply to English only (language code starting with
  `en`); for other languages they are `null` and the matching
  `applicability` entries are `false`.
- **LIX** and the two character-based scores, **Automated Readability
  Index (ARI)** and **Coleman-Liau Index**, need no syllable counting
  and are computed for every language.
- Words are runs of letters with internal apostrophes or hyphens.
  Sentences use the rule engine's splitter (decimal points,
  abbreviations and initials do not end a sentence); paragraphs are
  separated by blank lines.
- `characters` counts letters; `longWords` counts words with more than
  6 letters.
- English syllables are estimated by counting vowel groups, with a
  silent final `-e` removed when it follows a consonant and is not a
  `-le` ending, minimum one per word. This is a heuristic: it misreads
  some words, which is one reason the scores are advisory.
- Scores are rounded to two decimals.

The whole block is reported in `kotoshu check --profile plain --format
json` under `readability` and in SARIF under `runs[].properties.readability`.

## Limits

- The scores are surface heuristics; they do not measure comprehension
  and do not replace a reader or user testing.
- The WCAG relation is advisory: the rules are not conformance tests
  for WCAG 3.1, EN 301 549 or any accessibility standard.
- The passive-voice check is a POS pattern; adjectival participles
  (`the value is unchanged`) can be flagged.
- The tier is English-only.
- The project's own technical documentation and planning notes are not
  plain-language copy, so running `--profile plain` over them reports
  genuine matches (long sentences, passive voice, rare words) rather
  than a clean document; the clean-text fixture and the per-rule
  example pairs are the false-positive guard.
