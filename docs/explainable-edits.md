# Explainable edits for learners

Issue #526 adds an offline learner report: an error taxonomy, a
mapping from grammar edit labels and rule IDs to classes,
`Kotoshu.explain(text, language:)` / `kotoshu explain`, and an opt-in
local learner profile.

The classes are a teaching aid derived from the model's edit labels
and the rule IDs. They are not a graded rubric, and a single edit is
assigned one class even when a teacher could describe it in more than
one way.

## Taxonomy (version 1)

The canonical order below is the order of `counts` in every report.
`counts` always lists all eleven classes, including zeros.

| class | short "why" | what maps here |
|---|---|---|
| `tense` | The verb tense or aspect does not match the time or the other verbs in the sentence. | Verb tense, aspect, and missing or extra auxiliaries that set time (have/do/modal, past and progressive forms). |
| `agreement` | The verb or pronoun does not agree with its subject or antecedent. | Subject-verb agreement (person and number) and be/have/do/auxiliary agreement, plus pronoun agreement. |
| `article` | An article or determiner is missing, extra, or the wrong one. | Articles and determiners: a/an/the, this/that/these/those, possessives, quantifiers. |
| `preposition` | A preposition is missing, extra, or not the one the phrase requires. | Prepositions: missing, extra, or wrong preposition, including fixed verb/adjective + preposition phrases. |
| `plural` | A noun is singular where it should be plural, or the reverse. | Noun number: singular/plural noun forms. |
| `word_form` | The wrong form of a word is used: verb form, comparative, pronoun case, or derivation. | Other inflections and derivations: base form after a modal/to, -ing form, comparatives/superlatives, pronoun case. |
| `word_choice` | A real word is used where another word fits the context: confusables, collocations, fixed expressions. | Real words swapped for other real words: confusables, collocations, fixed expressions. |
| `spelling` | The word is not spelled in its standard form. | Non-word misspellings, diacritics, and word-boundary/compound spelling (merged or split words). |
| `punctuation` | Punctuation is missing, extra, or the wrong mark. | Punctuation marks and apostrophes: missing, extra, doubled, or the wrong mark. |
| `capitalisation` | A letter should be upper case or lower case. | Letter case: sentence starts, proper nouns, acronyms, and case-only changes. |
| `other` | Errors outside the classes above: redundancy, word order, style, and missing or extra words. | Redundancy, word order, style, missing or extra words, and anything without a more specific class. |

## Mapping labels to classes

Every label family the English grammar model emits (5,000 labels in
the shipped `labels.json`: 4,007 `$REPLACE_*`, 524 `$APPEND_*`, 462
`$MERGE_*`, five `$TRANSFORM_*`, `$DELETE`, `$KEEP`) is mapped by
rule on the label shape and the before/after tokens:

| edit | class | reason |
|---|---|---|
| `$KEEP` | none | not an edit |
| `$TRANSFORM_CASE_CAPITALIZE`, `$TRANSFORM_CASE_LOWER` | `capitalisation` | case only |
| `$TRANSFORM_VERB_S` | `agreement` | third-person -s is subject-verb agreement |
| `$TRANSFORM_VERB_ED`, `$TRANSFORM_VERB_ING` | `tense` | past and progressive set tense/aspect |
| `$TRANSFORM_VERB_BASE` | `word_form` | base form after modal/to, not tense |
| `$APPEND_` of an article/determiner | `article` | missing determiner |
| `$APPEND_` of a preposition | `preposition` | missing preposition |
| `$APPEND_` of punctuation or apostrophe | `punctuation` | missing mark |
| `$APPEND_` of be/have/do/modal | `agreement` (be) or `tense` (have, do, modal) | missing auxiliary |
| `$APPEND_` of anything else | `other` | missing word without a more specific class |
| `$DELETE` of article/determiner, preposition, punctuation, auxiliary | that class | extra word |
| `$DELETE` of anything else | `other` | redundant or extra word |
| `$MERGE_x` containing punctuation or apostrophe | `punctuation` | contraction or joiner mark |
| `$MERGE_x` otherwise | `spelling` | word-boundary or compound spelling |
| `$REPLACE_x` case-only | `capitalisation` | letters unchanged |
| `$REPLACE_x` to or from punctuation | `punctuation` | mark changed |
| `$REPLACE_x` between confusable pairs (their/there, its/it's, to/too, then/than, ...) | `word_choice` | real word for real word |
| `$REPLACE_x` between articles/determiners | `article` | determiner changed |
| `$REPLACE_x` between prepositions | `preposition` | preposition changed |
| `$REPLACE_x` to a 3sg form after a subject pronoun | `agreement` | subject-verb agreement; otherwise `plural` |
| `$REPLACE_x` between past/participle forms | `tense` | verb time changed |
| `$REPLACE_x` to/from an -ing, base or comparative form | `word_form` | non-finite or derived form |
| `$REPLACE_x` unknown word to known word | `spelling` | non-word corrected (dictionary predicate) |
| `$REPLACE_x` known word to known word | `word_choice` | real-word substitution |
| `$REPLACE_x` with no dictionary available | `word_choice` | conservative default |

A one-sided article or preposition match (for example `the` -> `they`
or `form` -> `from`) defers to the dictionary predicate when one is
available, so it is not counted as an article or preposition edit.
Closed-class label names such as `$AGREEMENT_*`, `$TENSE_*`,
`$ARTICLE_*`, `$PREPOSITION_*`, `$PLURAL_*`, `$WORD_FORM_*`,
`$WORD_CHOICE_*`, `$SPELLING_*`, `$PUNCT_*` and `$CAPITALIZATION_*`
map by name.

## Mapping rule IDs to classes

Every shipped rule ID maps to a class. The YAML `category` field is the
primary source, with an explicit override table for rules whose class
is more specific than their category:

| category | class |
|---|---|
| `agreement` | `agreement` (overrides: `_PLURAL` noun rules -> `plural`, `EN_HAVE_*`/`EN_IS_ATE`/`EN_IS_BEEN` -> `tense`, pronoun-case rules -> `word_form`) |
| `articles` | `article` |
| `prepositions` | `preposition` |
| `capitalization` | `capitalisation` |
| `punctuation`, `apostrophes` | `punctuation` |
| `confusion`, `verb-choice` | `word_choice` (`EN_LOST_LOSE_TENSE`, `EN_SEEN_SAW`, `EN_DONE_DID`, `EN_GONE_WENT` -> `tense`; `EN_BEEN_BEING` -> `word_form`) |
| `spelling`, `accents` | `spelling` |
| `comparison`, `contractions` | `word_form` |
| `style`, `redundancy`, `doubled`, `grammar`, `word-order` | `other` (overrides: `EN_IN_REGARDS_TO`/`EN_OFF_OF` -> `preposition`, comparative style rules and `EN_BETWEEN_YOU_AND_I` -> `word_form`, merged-word style rules and `EN_ALOT`/`EN_ALRIGHT` -> `spelling`, `EN_COULD_OF` and the then/than and too/much rules -> `word_choice`, `EN_SUPPOSE_TO`/`EN_USE_TO`/`EN_AS_FOLLOW` -> `word_form`) |

The English pattern pack (150 rules) maps to: 14 `agreement`, 19
`preposition`, 39 `word_choice`, 6 `article`, 4 `plural`, 6
`capitalisation`, 11 `tense`, 4 `punctuation`, 5 `spelling`, 33
`other`, and 9 `word_form`. Rules without an explicit override or
recognised category fall back to ID shapes (`*_AGREEMENT*` ->
`agreement`, `*_PUNCT*` -> `punctuation`, and so on) and then to
`other`. The unit spec pins the override table, the multilingual
categories, and the per-class distribution.

## `Kotoshu.explain`

```ruby
report = Kotoshu.explain("He go to school. This is a apple.")
report.counts["agreement"]   # => 1
report.edits.first.before    # => "He go"
report.why["agreement"]      # => "The verb or pronoun does not agree ..."
report.to_h                   # => the documented JSON shape
```

Options: `language:` (default `"en"`), `model_dir:` (grammar model
directory override), `spellchecker:` (checker override),
`grammar:` (`:auto` uses the cached model and falls back to rules;
`:rules` skips the model; `false` skips grammar), `profile:` (record
into the learner profile), `profile_path:`.

Grammar edits come from the cached neural grammar model when one is
present (source `grammar`), otherwise from the bundled rule checker
(`source` `rule`). Spelling edits (`source` `spelling`) use the cached
dictionary with the top suggestion as `after`; they are omitted when
the language is not set up (and skipped where a grammar edit covers
the same span). The report's `sources` object records
`{"grammar": "model"|"rules"|"none", "spelling": true|false}`.

Each edit carries `start_offset` and `end_offset` (character offsets
into the input, `end_offset` inclusive; a pure insertion has
`end_offset = start_offset - 1`, matching `Kotoshu.grammar_correct`),
`line`, `before`, `after`, `error_class`, `source`, and where
available `label`, `confidence`, `rule_id` and `message`.

### Vocabulary bands

For English, the report adds a `frequency` summary built from the
embedded frozen Kelly tiers (`top_50`, `top_200`, `top_1000`):

- Function words (articles, determiners, prepositions, pronouns,
  auxiliaries, conjunctions) are excluded, because the tiers are
  content-word lists (inflected forms such as `was` or `went` are not
  in them).
- Each remaining token is placed in the first tier containing it, or
  in `rare` when it is outside all three tiers.
- `document_band` is the median band of the tokens outside `top_50`
  (falling back to all tokens when every token is `top_50`).
- `rarer_words` lists the words in a band rarer than `document_band`,
  with their band and count.

`rare` means "outside the embedded top-1000 Kelly list", not a
judgement that the word is difficult. Other languages report
`{"available": false}` because no frozen tier table is embedded for
them.

## CLI

```sh
kotoshu explain TEXT [--format json] [--profile] [--language en]
kotoshu explain essay.txt --format json
cat essay.txt | kotoshu explain --format text
```

TEXT may be the text itself, a path to a UTF-8 file, or omitted to
read stdin. `--format text` prints counts by class, the edit list, the
class notes (the short "why" for each class present), and the
vocabulary section. `--format json` emits the JSON shape below;
`--format sarif` is rejected as a usage error. `--profile` appends the
report to the local learner profile. `--model-dir` overrides the
grammar model directory.

### JSON shape

```json
{
  "language": "en",
  "taxonomy_version": "1",
  "sources": { "grammar": "rules", "spelling": true },
  "counts": {
    "tense": 1, "agreement": 2, "article": 1, "preposition": 2,
    "plural": 0, "word_form": 0, "word_choice": 1, "spelling": 1,
    "punctuation": 1, "capitalisation": 1, "other": 0
  },
  "why": {
    "tense": "The verb tense or aspect does not match the time or the other verbs in the sentence.",
    "agreement": "The verb or pronoun does not agree with its subject or antecedent."
  },
  "edits": [
    {
      "start_offset": 0,
      "end_offset": 4,
      "line": 1,
      "before": "He go",
      "after": "goes",
      "error_class": "agreement",
      "source": "rule",
      "rule_id": "EN_SV_AGREEMENT_3SG",
      "message": "Subject-verb agreement: 'He' requires a third-person verb form"
    }
  ],
  "frequency": {
    "available": true,
    "tiers": ["top_50", "top_200", "top_1000"],
    "counts": { "top_50": 12, "top_200": 10, "top_1000": 5, "rare": 11 },
    "document_band": "top_1000",
    "rarer_words": [
      { "word": "photosynthesis", "band": "rare", "count": 1 }
    ]
  }
}
```

Serialization goes through the lutaml model in
`lib/kotoshu/explain/report.rb`. Empty collections and hashes (`edits`,
`why`, `rarer_words`) and nil keys (`label`, `rule_id`, `confidence`,
`message`, `document_band`) are omitted in the emitted JSON. `counts`
always contains all eleven classes.

## Learner profile

`--profile` (or `Kotoshu.explain(..., profile: true)`) appends one
record to `~/.config/kotoshu/learner-profile.json` (honouring
`XDG_CONFIG_HOME`; override the file with `KOTOSHU_LEARNER_PROFILE`).
Without the flag nothing is written.

The profile is local-only: the class and its dependencies contain no
network code and no upload path. The file is plain JSON and is also
the export format; `Kotoshu::Explain::Profile.load_file(path)` reads
it, `#class_totals` sums per-class counts across records,
`#top_words(limit:)` aggregates recurring `(word, after, class)`
entries, and `#export` returns pretty JSON for the same data.

Each record has the shape:

```json
{
  "version": 1,
  "records": [
    {
      "at": "2027-01-02T03:04:05Z",
      "language": "en",
      "counts": { "agreement": 2, "spelling": 1 },
      "words": [
        { "word": "he go", "after": "goes", "error_class": "agreement", "count": 1 }
      ]
    }
  ]
}
```

`counts` in a record lists the classes with a non-zero count for that
run; `words` lists the edit `before`/`after` pairs that triggered
edits.

## Limits and licensing

- The classes are assigned by deterministic rules over edit labels,
  edit surfaces, and rule metadata. A multi-token edit is attributed
  to one class, and the mapping is an approximation of how a teacher
  would describe the change.
- Rule-based edits report the rule's matched span as `before` and its
  first suggestion as `after`; a suggestion that replaces a span can
  therefore be shorter than `before`.
- Grammar correction needs a cached model; without one the report
  covers bundled rules plus spelling. Spelling needs a set-up
  dictionary; without one only grammar classes appear.
- The English grammar model (`kotoshu/grammar-en`) is published
  under CC BY-NC-SA 4.0 on its model repository (checked 2027-01-02);
  that model's terms apply to model-based reports. The bundled rule
  packs are original data shipped with the gem. Consult the model
  repository for the licence of each language artifact before
  redistribution.
- The vocabulary bands use the embedded Kelly tiers (English); they
  are a frequency reference, not a CEFR or grade-level assignment.
