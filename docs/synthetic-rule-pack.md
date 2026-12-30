# Synthetic rule pack and per-rule A/B (English)

Rule-configurable synthetic error generation over the clean Wikipedia base
corpus, and the per-rule A/B that measures each rule family on the official
CoNLL-14 M² gate (issues #425, #444, #483).

## Why

The shipped English tagger (`deberta-en-real-mix`, gate F0.5 0.5835, ROUNDS=4
0.5854) is recall-shaped: precision 0.6352, recall 0.4456. A per-error-type
attribution of the published decode (`factory/m2_type_attribution.py`,
official M² edit matching with the gold type kept) shows where the misses
sit:

| CoNLL-14 type | gold | hit | recall | share of misses |
|---|---:|---:|---:|---:|
| Wci | 377 | 48 | .127 | 21.7% |
| Mec | 398 | 229 | .575 | 11.2% |
| ArtOrDet | 407 | 280 | .688 | 8.4% |
| Nn | 223 | 122 | .547 | 6.7% |
| Prep | 329 | 230 | .699 | 6.5% |
| Rloc- | 140 | 46 | .329 | 6.2% |
| Vt | 138 | 59 | .428 | 5.2% |
| Vform | 109 | 39 | .358 | 4.6% |
| Pref | 99 | 33 | .333 | 4.4% |
| Wform | 91 | 36 | .396 | 3.6% |
| SVA | 127 | 72 | .567 | 3.6% |
| Trans | 75 | 20 | .267 | 3.6% |

The rule classes in `factory/registry/en-rules.yaml` are chosen against
those missed classes. The fixed corruption pack generated one mixture; the
question #444 asks is which rule families actually lift the gate when
folded into the training mix.

## Generator

`factory/corrupt.py` is the registry-driven corruption engine. The English
rule pack lives in `factory/registry/en-rules.yaml`.

Two modes:

- **mixture** (default): every clean line gets one weighted class draw; the
  class applies or the line is skipped. This is the KLF `make-corpus` path.
- **counts** (`--count NAME=N`, `--counts-from-registry`): each named class
  gets exactly N pairs, each clean line feeds at most one class, and the
  walk stops when every quota is filled. The engine seeds a permutation of
  the corpus (`--seed`, default from the registry), walks it once, and
  tries the classes with a remaining quota in a rotating order. The same
  registry, corpus and seed reproduce the pairs byte for byte.

Rule classes (`op`):

| class | op | target CoNLL-14 type |
|---|---|---|
| `articles` | `vowel_article` (a/an) | ArtOrDet |
| `the_drop`, `article_drop` | `drop` | ArtOrDet |
| `det_number` | `det_number` (this/these, that/those) | ArtOrDet |
| `prepositions` | `swap` | Prep |
| `noun_number` | `suffix_toggle` | Nn |
| `sva_verb` | `swap` (is/are, was/were, has/have, does/do) | SVA |
| `sva_suffix` | `verb_s` (third-person -s) | SVA |
| `verb_tense` | `verb_tense` (past -> present behind time cues) | Vt |
| `verb_form` | `verb_form` (modal / infinitive -> gerund) | Vform |
| `capitalization` | `case_toggle` | Mec |
| `punct_comma_drop`, `punct_comma_insert` | `punct_drop`, `insert_word` | Mec |
| `confusables` | `swap` (real-word confusions) | Wci |
| `word_order` | `adjacent_swap` (content words) | WOinc |
| `word_drop` | `drop` (function words) | Rloc-/Um |
| `word_dup`, `insert_word` | `word_dup`, `insert_word` | Um |

Design notes:

- `verb_s` only touches verbs on a base-verb list (`only_any`): the suffix
  alone would turn nouns into non-words ("this thing" must not become
  "this thin").
- `verb_tense` only fires behind time cues (`in 1990`, `yesterday`,
  `ago`, `formerly`, ...), because a tense swap without a temporal
  context is not an error.
- The two comma rules run `pretokenize: split_punct`: the clean side is
  detached-punctuation tokens, the way the official CoNLL-14 sources are
  tokenized, so a dropped comma yields `$APPEND_,` (the label the
  benchmark actually needs) rather than a word-attached rewrite.
- `case_toggle` mixes lowercasing the sentence start (`start_lower`,
  weight 3) with capitalizing a mid-sentence word (`word_cap`, weight 1).

## Clean gate and frozen-eval exclusion

A pack's clean side is the training target, so count mode refuses lines
that are not single prose sentences (`clean_gate` in the registry; same
tables as the real-error miner): no glued headings (double spaces), no
list or code lines, sentence-initial capital, sentence-final
punctuation, 4-60 tokens, prose-word ratio >= 0.85.

The official benchmark and the frozen real-word eval never enter a pack
(the #458 strict tiers):

- `--exclude-conll14` (repeatable): the official sources and the official
  M2 file (sources plus every annotator's corrected variant). A sentence
  is blocked on an exact token match or token-set Jaccard >= 0.8.
- `--exclude-eval-json`: every context sentence of the frozen eval JSON
  (`eval/realword/en.json`), 21,696 sentences.
- `--exclude-eval-clean`: every clean line of `eval/realword/en.clean.jsonl`,
  105,629 lines, same exact/Jaccard test.

Source paths and SHA-256 pins are written to the report. Word pairs that
a rule shares with the frozen eval pair list (a/an, is/are, ...) are not
excluded: the eval's sentence contexts are what would leak, and those are
excluded; closed-class grammar pairs are not tied to any eval item.

## Building a pack

```bash
python3 factory/corrupt.py factory/registry/en-rules.yaml \
  ~/.cache/kotoshu-gec/corpora/base_en_xl.txt OUT.jsonl \
  --counts-from-registry --only prepositions \
  --exclude-conll14 ~/.cache/kotoshu-gec/corpora/conll14_sources.txt \
  --exclude-conll14 ~/.cache/kotoshu-gec/official-2014.combined.m2 \
  --exclude-eval-json models-fasttext-onnx/eval/realword/en.json \
  --exclude-eval-clean models-fasttext-onnx/eval/realword/en.clean.jsonl \
  --gector-out OUT.gector.jsonl
```

`--gector-out` converts the pairs with `scripts/gector_prep.py` and reports
the label-density figures used by the factory gate (mean edits/sentence
<= 5.0, `$DELETE` share <= 0.30, no inert rows).

`python3 factory/corrupt.py x y z --selftest` runs the engine's
deterministic checks (every op, morphology, the gate, the exclusion
filter, the M2 reader and count mode).

## Per-rule A/B design

Arms are one registry YAML each (`factory/registry/deberta-en-synth-*.yaml`)
built by `factory/synth_ab_build.py`:

- **base** (`deberta-en-synth-base`): 300,000 rows sampled deterministically
  (seed 483) from `deberta-en-real-mix_gector.jsonl` (2,754,934 rows).
- **control** (`deberta-en-synth-control`): base plus 30,000 further
  real-mix rows, disjoint from the sample — the more-data control.
- **rule arms** (`deberta-en-synth-<family>`): base plus 30,000 rows of one
  rule family from `en-rules.yaml` (count mode, clean gate, exclusions).

Every arm trains with the `deberta-en-real-mix` recipe (deberta-v3-base,
keep 0.3, bf16, h200, 1 round of 4+2 epochs) and is scored on the official
CoNLL-14 M² gate through the factory pipeline (package -> int8/fp16
artifact -> Ruby decode `ROUNDS=4` -> m2scorer `--max_unchanged_words 2`).
A 300k-row base trains in ~1.2 h on h200, so the full 15-arm grid is
budget-feasible; the base sample is a screening proxy for the full mix
(the full-recipe check is the best-mix candidate trained on the complete
real-mix plus the winning packs).

## Results

See the issue #483 comment for the per-rule table and the best-mix
candidate.
