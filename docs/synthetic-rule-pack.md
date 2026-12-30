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

Reference on the same evaluation pipeline (factory package -> artifact ->
Ruby decode ROUNDS=4, MIN_CONFIDENCE default -> m2scorer
`--max_unchanged_words 2`, fixed lib from origin/main): the published
`deberta-en-real-mix` artifact scores **F0.5 0.5854** (P 0.6352,
R 0.4456), the ROUNDS=4 baseline.

Screening grid: 15 arms, each trained with the `deberta-en-real-mix`
recipe on the 300k-row base sample (base F0.5 0.5173), the more-data
control (+30k further real-mix rows), and one 30k-row rule pack per
family.

| arm | pack rows = 30,000 unless noted | P | R | F0.5 | delta vs base | delta vs control |
|---|---|---:|---:|---:|---:|---:|
| base | — (300k real-mix sample) | 0.5898 | 0.3468 | 0.5173 | — | — |
| control | +30k further real-mix rows | 0.6000 | 0.3482 | 0.5242 | +0.0069 | — |
| verb_form | verb_form | 0.6018 | 0.3489 | 0.5256 | +0.0083 | +0.0014 |
| determiner | det_number | 0.6037 | 0.3422 | 0.5237 | +0.0064 | -0.0005 |
| verb_tense | verb_tense | 0.5988 | 0.3477 | 0.5232 | +0.0059 | -0.0010 |
| noun_number | noun_number | 0.6007 | 0.3446 | 0.5230 | +0.0057 | -0.0012 |
| confusables | confusables | 0.5958 | 0.3504 | 0.5226 | +0.0053 | -0.0016 |
| word_order | word_order | 0.5993 | 0.3444 | 0.5221 | +0.0048 | -0.0021 |
| punctuation | punct_comma_drop 20k + punct_comma_insert 10k | 0.5963 | 0.3472 | 0.5215 | +0.0042 | -0.0027 |
| insertion | word_dup 15k + insert_word 15k | 0.6003 | 0.3416 | 0.5213 | +0.0040 | -0.0029 |
| sva | sva_verb 15k + sva_suffix 15k (25,252 rows: corpus exhausted) | 0.5987 | 0.3435 | 0.5212 | +0.0039 | -0.0030 |
| word_drop | word_drop | 0.5960 | 0.3464 | 0.5209 | +0.0036 | -0.0033 |
| articles | articles 10k + the_drop 10k + article_drop 10k | 0.5970 | 0.3420 | 0.5195 | +0.0022 | -0.0047 |
| prepositions | prepositions | 0.5967 | 0.3397 | 0.5183 | +0.0010 | -0.0059 |
| capitalization | capitalization | 0.5960 | 0.3375 | 0.5168 | -0.0005 | -0.0074 |
| best | verb_form 30k + det_number 30k + verb_tense 30k + noun_number 30k (120k) | 0.5956 | 0.3501 | 0.5224 | +0.0051 | -0.0018 |
| best-full | same 120k rows on the full real-mix (2,874,934 rows) | 0.6322 | 0.4482 | 0.5842 | -0.0012 vs 0.5854 baseline | — |

Reading of the table:

- Every rule family adds something over the bare 300k base (mean delta
  +0.0042), but the generic more-data control (+0.0069 from 30k further
  real-mix rows) absorbs almost all of it: no rule family beats the
  control by more than +0.0014, which is within gate noise on 1,312
  sentences. At a 10% share on this base, a synthetic pack is worth about
  as much as extra real data, not more.
- The ordering is over-fitted by construction (single seed per arm, one
  gate); the four families with the largest delta over base are
  `verb_form`, `det_number`, `verb_tense` and `noun_number`. The
  `best` arm (`deberta-en-synth-best`, 420k rows) folds those four packs
  (120k rows) into the screening base: F0.5 0.5224, +0.0051 over base
  and -0.0018 against the 30k more-data control. The four-rule union is
  sub-additive (below the best single rule, `verb_form` 0.5256) and
  four times the pack rows still lose to a quarter of that in real-mix
  rows. The `best-full` arm (`deberta-en-synth-best-full`, 2,874,934
  rows) folds the same 120k rows into the full real-mix for the direct
  comparison with the 0.5854 ROUNDS=4 baseline: F0.5 0.5842
  (P 0.6322, R 0.4482) — -0.0012 against the real-mix baseline (recall
  +0.0026 at precision -0.0030), inside gate noise. On the full recipe
  the winning-rule mix is a null: it does not improve the published
  real-mix line.
- Caveats: the screening base is 11% of the real-mix and reaches F0.5
  0.5173, far from the converged 0.5854 model; a pack's marginal value
  can differ at full scale. Each arm is one training run (no seed
  averaging); deltas below ~0.003 are not distinguishable from gate
  noise. The full-recipe result (0.5842 vs 0.5854) shows the screening
  null holds at scale.
