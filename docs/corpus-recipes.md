# Corpus programme — corruption recipes, teacher ensemble, open corpora and provenance

Issues #519 (E3) and #513 (Q3). Every number below is measured on the
pinned inputs named beside it; the built packs themselves are derived
text and stay in the private registry homes, not in this repository.

## 1. Corruption recipe set

### Generators (`factory/corrupt.py`)

Each recipe class is one seeded primitive over a clean sentence corpus.
The closed op set:

| op | what it generates | recipe family |
|---|---|---|
| `swap` | word from a confusion table → a listed alternative (`case_fold`, `context_swap`) | homophone / confusion, article |
| `drop` | delete a listed token | article, deletion |
| `adjacent_swap` | swap two adjacent eligible words | word order |
| `punct_drop` | drop punctuation (detached or `attached: true` on a word) | punctuation |
| `suffix_toggle` | toggle a suffix (`-s`) on eligible words | inflection |
| `vowel_article` | a/an disagreement | article |
| `verb_s` | subject-verb agreement through third-person `-s` | agreement |
| `verb_tense` | tense substitution behind time cues | tense |
| `verb_form` | verb form after a modal / infinitive `to` | inflection |
| `case_toggle` | sentence-start lowering / mid-sentence capitalisation | capitalization |
| `det_number` | demonstrative number (this/these, that/those) | article |
| `word_dup` | duplicate an adjacent word | insertion |
| `insert_word` | insert a word after / before a trigger token | insertion, punctuation |
| `keyboard_typo` | **new**: adjacent-key substitution, transposition, doubled or omitted letter (`layout`: qwerty, qwertz, azerty) | keyboard noise |
| `space_toggle` | **new**: join two words, split a word, detach trailing punctuation ("dog," → "dog ,") | spacing |

Keyboard adjacency maps are computed from the layout row strings
(`_KEYBOARD_ROWS`); spacing has no tables. Both are parameterised by
`modes` (weighted list), `min_len` and `skip_any`, like the other ops.

### Seed pinning and determinism

A recipe is a registry YAML under `factory/recipes/` consumed by
`factory/corrupt.py` and `factory/recipe_build.py`:

- `seed` pins the generator; count mode (`--counts-from-registry`) walks a
  seeded permutation of the clean corpus, every clean line feeds at most
  one class, active classes rotate, and the walk stops when every quota
  (`count`) is filled. Same recipe + clean corpus + seed reproduce
  `<lang>.pairs.jsonl` and `<lang>.gector.jsonl` byte for byte.
- `clean_gate` refuses lines that are not single prose sentences (4–60
  tokens, prose ratio ≥ 0.85, sentence case, final punctuation, no code
  characters, no double spaces).
- Exclusions (`--exclude-conll14`, `--exclude-eval-json`,
  `--exclude-eval-clean`) block exact or token-Jaccard ≥ 0.8 matches
  against CoNLL-14 sources and the official M2 file, the frozen real-word
  eval contexts (`en.realword.json`, 21,696 contexts) and its FP-probe
  sentences (`en.clean.jsonl`, 105,629 lines).
- `<lang>.recipe.json` carries the recipe sha256, clean-corpus sha256,
  seed, quotas, `by_rule`, rejected-line counts, shortfall, GECToR label
  distribution, label-density gate and `error_class_coverage` — counts and
  hashes only (aggregate-only).

`factory/recipe_build.py --selftest` (CI: `.github/workflows/corpus-programme.yml`)
rebuilds a generated fixture twice and asserts byte-identical pairs and
GECToR rows, exact quotas and a report that leaks no fixture text.

### Per-language configs and measured error-class coverage

`factory/recipes/recipe-en.yaml` (20 classes, 117,000 pairs quota) over
`base-corpus-en-xl` (Wikipedia 20231101; 739,358 lines, file sha256
`7e88771186a1e7d5f6b3428a64b17c621fd43ceea3da8069df222833f060b7f9`,
registry asset `base-corpus-en-xl`, collection pin `a5af8ee35c70…`):

| family | pairs | share | GECToR rows | classes |
|---|---:|---:|---:|---|
| article | 20,000 | 17.1% | 20,000 | articles, the_drop, article_drop, det_number |
| inflection | 14,000 | 12.0% | 14,000 | noun_number, verb_form |
| agreement | 12,000 | 10.3% | 12,000 | sva_verb, sva_suffix |
| punctuation | 9,000 | 7.7% | 9,000 | punct_comma_drop, punct_comma_insert |
| homophone_confusion | 8,000 | 6.8% | 8,000 | confusables |
| preposition | 8,000 | 6.8% | 8,000 | prepositions |
| tense | 8,000 | 6.8% | 8,000 | verb_tense |
| insertion | 8,000 | 6.8% | 8,000 | word_dup, insert_word |
| keyboard_noise | 6,000 | 5.1% | 6,000 | keyboard_noise |
| word_order | 6,000 | 5.1% | 6,000 | word_order |
| spacing | 6,000 | 5.1% | 6,000 | spacing |
| capitalization | 6,000 | 5.1% | 6,000 | capitalization |
| deletion | 6,000 | 5.1% | 6,000 | word_drop |

117,000 pairs → 117,000 GECToR rows, 0 inert; mean 1.082 edits/sentence;
DELETE share 0.1704; density gate PASS; labels REPLACE 66,414 · APPEND
26,503 · DELETE 21,565 · TRANSFORM 8,518 · MERGE 3,565; pairs sha256
`4e047859b0559b0308d5f06c666560639f349e796869b67ff0d13277fe29117b`, GECToR
sha256 `65a01cbfcb84991ee00d4ec1b8d20fd914d770b592168605bded9a170d72f8ff`,
recipe sha256 `e798e16ad148e74e5d622c824e91cd5f4b07fa75520d34c7f7f85837cedad1d8`.
Exclusions registered 4,607 CoNLL-14 sentences (sources + annotator
variants) and 105,629 FP-probe lines; `rejected_lines` by gate:
double_space 68,066 · start_case 21,776 · code_chars 12,526 · prose_ratio
3,283 · end_punct 619. Report: `factory/recipes/built/recipe-en.recipe.json`.

`factory/recipes/recipe-fr.yaml` (13 classes, 79,000 pairs quota) over
`base-corpus-fr` (Wikipedia 20231101; 588,874 lines, file sha256
`59e3207f1304083390a35f5c6632bb492e6ac94153d80219a4cd63fe1da03d23`,
registry asset `base-corpus-fr`, collection pin `0b449ead93ef…`):

| family | pairs | share | GECToR rows | classes |
|---|---:|---:|---:|---|
| article | 13,000 | 16.5% | 13,000 | articles, article_drop |
| agreement | 12,000 | 15.2% | 12,000 | accord_nom_adjectif, accord_sujet_verbe |
| homophone_confusion | 10,000 | 12.7% | 10,000 | homophones |
| punctuation | 10,000 | 12.7% | 10,000 | punctuation_virgule, punctuation_finale |
| preposition | 8,000 | 10.1% | 8,000 | prepositions |
| keyboard_noise | 6,000 | 7.6% | 6,000 | keyboard_noise (AZERTY) |
| word_order | 6,000 | 7.6% | 6,000 | word_order |
| spacing | 6,000 | 7.6% | 6,000 | spacing |
| tense | 4,000 | 5.1% | 4,000 | temps_verbe |
| insertion | 4,000 | 5.1% | 4,000 | word_dup |

79,000 pairs → 79,000 GECToR rows, 0 inert; mean 1.122 edits/sentence;
DELETE share 0.154; density gate PASS; labels REPLACE 60,946 · DELETE
13,649 · APPEND 10,405 · MERGE 3,649. The tense class saturates the
pinned corpus at 4,000 pairs (a 6,000 quota found 4,010 and exhausted the
corpus), so the published quota is 4,000 and the shortfall is zero.
Rejected lines: double_space 134,285 · start_case 95,671 · prose_ratio
30,757 · code_chars 5,564 · end_punct 244. Report:
`factory/recipes/built/recipe-fr.recipe.json`.

### Rebuild from a fresh clone

```
python3 factory/recipe_build.py --recipe factory/recipes/recipe-en.yaml \
  --clean <base_en_xl.txt> --clean-asset base-corpus-en-xl --out-dir OUT-en \
  --exclude-conll14 <conll14_sources.txt> --exclude-conll14 <official-2014.combined.m2> \
  --exclude-eval-json <en.realword.json> --exclude-eval-clean <en.clean.jsonl>
python3 factory/recipe_build.py --recipe factory/recipes/recipe-fr.yaml \
  --clean <base_fr.txt> --clean-asset base-corpus-fr --out-dir OUT-fr
```

The clean corpora are the registry's `base-corpus-en-xl` / `base-corpus-fr`
homes (`kotoshu/teacher-corpora`, Wikipedia CC BY-SA 3.0; the file hashes
are in the pins). A rebuild on a fresh clone reproduces the committed
reports' row counts and output sha256 byte for byte (On a fresh clone of this branch the build was re-run with the same
commands over the pinned corpora: en produced 117,000 pairs / 117,000
GECToR rows (pairs sha256 `4e047859…`, GECToR `65a01cbf…`) and fr 79,000
pairs / 79,000 rows (`f575e857…`, `97d3b00f…`), identical to the
committed reports.).

## 2. Teacher ensemble — edit-level majority voting (`factory/ensemble_vote.py`)

### Acceptance rule

Input rows carry a source sentence, the gold clean sentence (optional,
evaluation only) and `k` candidate corrections tagged by teacher. `join`
builds those rows from a pairs file plus per-teacher outputs (JSONL joined
on the corrupted sentence, or a `*_teacher_out.txt` aligned 1:1 to the
pairs rows). For each row:

1. tokenize (whitespace; characters for unsegmented CJK so edit voting is
   not collapsed into row matching) and align every candidate to the
   source (`SequenceMatcher`, deterministic). An edit key is
   `(start, end, replacement tokens)`: replace, delete or insert.
2. take the union of edits over the `k` candidates and keep an edit when
   it appears in at least `tau` candidates (and, with `--tau-teachers`, in
   at least that many distinct teachers).
3. overlapping kept edits are resolved deterministically: most votes,
   then most distinct teachers, then longest span, then earliest position.
4. the row is **accepted** when at least one edit survives and the voted
   text differs from the source; otherwise it is rejected and attributed
   to `no_edits_proposed`, `below_threshold` or `conflict_removed`.
   Accepted rows are the distillation pairs `(src, voted)`.
5. `--mode row_agreement` is the row-level #446 filter: keep a row only
   when every teacher returns the same text.

With two teachers, `--tau 2 --tau-teachers 2` is the #446 edit-level
agreement filter; `--tau 1` is the union; `--tau k` is unanimous edits.

Evaluation against gold uses the same edit keys: exact-restore rate
(voted == gold), edit precision / recall / F0.5 (β = 0.5), and the share
of proposed edits that are not in gold (over-correction).

### Measured: zh-Hans two-teacher ensemble

Inputs: registry asset `teacher-corpus-zh-hans` (pin rev `9b614d44…`;
files `data/zh_hans_aligned_pairs.jsonl`, 81,678 corrupted→clean pairs,
`data/zh_hans_teacher_out.txt`, the GLM-5.3-Flash pass aligned 1:1, and
`data/teacher/zh_hans/ds_out.jsonl`, the DeepSeek pass, 81,661 rows) —
81,678 shared inputs, 81,661 with both teachers. Characters are the edit
tokens; `tau=2 --tau-teachers 2` keeps an edit only when both teachers
propose it. Gold = the clean sentence. The three reports are committed as
`factory/recipes/built/ensemble-zh-hans-{tau2,tau1,row-agreement}.report.json`.
The other languages below read the matching pinned assets
(`teacher-corpus-ko`, `teacher-corpus-ru`, `teacher-corpus-ja`).

| strategy | rows changed / accepted | exact restore | edit P | edit R | edit F0.5 | over-correction share |
|---|---:|---:|---:|---:|---:|---:|
| GLM-5.3-Flash alone | 58,076 changed (71.1%) | 35.74% | 0.4047 | 0.6080 | 0.5525 | 0.5953 |
| deepseek-chat alone | 78,448 changed (96.1%) | 29.78% | 0.1993 | 0.7505 | 0.4832 | 0.8007 |
| edit vote τ=2 (both teachers) | 53,164 accepted (65.09% yield) | 38.88% | 0.4985 | 0.5697 | 0.5539 | 0.5015 |
| edit vote τ=1 (union) | 79,285 accepted (97.07% yield) | 27.37% | 0.1957 | 0.7526 | 0.4796 | 0.8043 |
| row agreement (#446 filter) | 29,499 accepted (36.12% yield) | 24.77% | 0.5911 | 0.3360 | 0.3678 | 0.4089 |
| unchanged baseline | 0 | 0.00% | 0 | 0 | 0 | — |

τ=2 rejection reasons over the 81,678 inputs: `below_threshold` 26,121,
`no_edits_proposed` 2,393, `conflict_removed` 0. Of the 163,356 candidate
corrections (81,678 inputs × 2 teachers; 17 inputs have only the GLM
candidate), 136,524 changed the source (GLM 58,076 + DeepSeek 78,448);
93,340 edits survived τ=2, every one of them with both votes. The
agreement vote raises precision over GLM alone by 9.4
points (0.4047 → 0.4985) and cuts over-correction from 59.5% to 50.2%,
lifting exact restore by 3.1 points (35.74% → 38.88%) and edit F0.5
slightly (0.5525 → 0.5539) at a recall cost (0.6080 → 0.5697) — the
precision/recall trade predicted for edit-level majority voting; the
DeepSeek pass over-corrects heavily alone (96.1% of rows changed, 80.1%
of its edits not in gold) and is disciplined by the vote.

The union (τ=1) keeps every edit either teacher proposes: 97.07% of rows
accepted, edit recall 0.7526, but precision 0.1957 and over-correction
80.43%, with exact restore 27.37% — worse than GLM alone on every
precision-side measure. The threshold, not the pooling alone, is what
makes the ensemble usable: τ=2 discards the 220,753 single-teacher edits
and keeps the 93,340 edits both teachers proposed.

The row-level #446 filter (`--mode row_agreement`: keep a row only when
both teachers return the identical text) is the most precise strategy
(edit P 0.5911, over-correction 40.9%), but only 31,892 of the 81,678
rows (39.05%) agree at all: 29,499 accepted (36.12% yield; rejected:
`row_disagreement` 49,786, `no_edits_proposed` 2,393), exact restore
24.77%, edit F0.5 0.3678. Edit-level voting at τ=2 keeps the agreed
edits inside rows where the teachers differ elsewhere — 53,164 accepted
rows (65.09% yield), exact restore 38.88%, F0.5 0.5539 — so the
edit-level vote dominates the row-level filter on yield, recall and F0.5
at a modest precision cost (0.4985 vs 0.5911).

### Measured: English tagger ensemble on CoNLL-14

The same vote was applied to four calibrated English GECToR taggers
already in `kotoshu/gec-artifacts` (dataset rev `b62d36be…`, fresh
collection `a68702fc…`; the committed `hf-gec-artifacts` pin `fd6eed58…`
predates the `deberta-en-fce-mix` upload, tracked in
`kotoshu/sources#76`): `deberta-en-large-merged` (MIN_CONFIDENCE 0.8),
`deberta-en-fce-mix` (0.9), `deberta-en-large` (0.9) and
`deberta-en-real-mix` (0.3, with its `accept_head.json` enabled at
threshold 0.25 by its `serving.json`). Each was decoded on
`conll14_sources.txt` (sha256 `4c12b583…`, 1,312 sentences) with
`ROUNDS=4` on HF Jobs (ruby:3.4; jobs `6b380ac2…`, `6b380ac6…`,
`6b380aca…`, `6b380ace…`) at its own serving threshold; the four outputs
were joined 1:1 and voted on whitespace tokens. Every member and every
voted output was scored with the official M² scorer (`m2scorer.py
--max_unchanged_words 2` against `official-2014.combined.m2`, both from
the pinned `kotoshu/kotoshu-code` dataset at rev `8b7d36f`). Paired 95%
CIs come from a sentence bootstrap (10,000 resamples, seed 7). Report:
`factory/recipes/built/ensemble-en-tagger.report.json`.

| strategy | rows changed / accepted | P | R | F0.5 | ΔF0.5 vs best member [95% CI], p |
|---|---:|---:|---:|---:|---|
| `deberta-en-large-merged` alone (mc 0.8) | 821 changed | 0.7069 | 0.4093 | 0.6172 | — |
| `deberta-en-fce-mix` alone (mc 0.9) | 780 changed | 0.7223 | 0.3879 | 0.6161 | |
| `deberta-en-large` alone (mc 0.9) | 795 changed | 0.7128 | 0.3920 | 0.6126 | |
| `deberta-en-real-mix` alone (mc 0.3, accept head on) | 832 changed | 0.6685 | 0.4404 | 0.6058 | |
| edit vote τ=2 (majority of four) | 820 accepted (62.50% yield) | 0.7167 | 0.4187 | 0.6274 | +1.02 pt [+0.22, +1.82], p = 0.014 |
| edit vote τ=3 | 751 accepted (57.24%) | 0.7476 | 0.3750 | 0.6237 | +0.65 pt [−0.27, +1.56], p = 0.153 |
| edit vote τ=4 (unanimous) | 623 accepted (47.48%) | 0.7938 | 0.3069 | 0.6026 | −1.46 pt [−2.79, −0.12], p = 0.032 |
| edit vote τ=1 (union) | 932 accepted (71.04%) | 0.6470 | 0.4782 | 0.6043 | |
| row agreement | 282 accepted (21.49%) | 0.8028 | 0.1579 | 0.4418 | |

The best member alone is `deberta-en-large-merged` at 0.6172 (its
calibration point, reproduced exactly); `deberta-en-fce-mix` and
`deberta-en-large` reproduce their calibration rows exactly too, and
`deberta-en-real-mix` measures 0.6058 with its accept head on (0.5884
head-off at the same threshold). The τ=2 vote beats every member
individually: vs large-merged +1.02 pt [+0.22, +1.82] (p = 0.014), vs
fce-mix +1.13 pt [+0.26, +2.00] (p = 0.011), vs large +1.48 pt [+0.59,
+2.38] (p = 0.001), vs real-mix +2.16 pt [+0.86, +3.39] (p = 0.001),
and vs the τ=1 union +2.31 pt [+1.31, +3.28] (p = 0.0002); τ=2 vs τ=3
is not significant (p = 0.39). Of the 5,248 candidate outputs (1,312 ×
4), 3,228 changed the source and proposed 5,935 token-edit instances
that collapse to 2,097 distinct edits: 526 proposed by one tagger only,
267 by two, 341 by three, 963 by all four. τ=2 keeps the 1,571 edits
with two or more votes (`below_threshold` 112 rows,
`no_edits_proposed` 380 rows rejected); all four outputs are identical
on 662 rows, 380 of them unchanged, and row agreement accepts the 282
rows where all four agree on a correction.

The shipped `grammar-en` v0.6.0 served row (the `deberta-en-large-merged`
tagger with the accept head at 0.5) is 0.6238 on the same instrument;
the τ=2 vote point estimate is 0.6274, +0.36 pt above it, but that is
not a paired comparison (the served row was not decoded in this run).
The vote is an inference-time aggregation of four taggers, not a single
shipped artifact and not the #513 distillation gate.

### Per-language teacher yield

Exact-restore yield (teacher output == gold) on the stored teacher state
files, before any voting (`teacher` field as recorded in the file):

| language | rows | teacher | exact restore | variant kept (≤2 tokens delta) |
|---|---:|---|---:|---:|
| zh-Hans | 81,678 | GLM-5.3-Flash (`teacher_out`) | 35.7% | — |
| zh-Hans | 81,661 | deepseek-chat | 29.8% | 56,925 |
| ko | 85,000 | GLM-5.3-Flash (`teacher_out`) | 43.7% | — |
| ko | 150,205 | deepseek-chat | 43.9% | 78,899 |
| ru | 203,026 | GLM-5.3-Flash (wave 10) | 34.3% | 130,839 |
| ja | 70,995 | wave 3 state (rows self-labelled `glm-5.3-flash`) | 16.8% | 33,173 |

Only zh-Hans has two teachers over the same inputs today (the ru wave-8
and wave-10 packs share 4 corrupted sentences; Korean GLM and DeepSeek
packs share 3,325). The #446 shared-input agreement figures remain the
reference for ru (93.9% exact / 94.8% edit-span) and ja (29.7% / 51.7%).

### What remains for #513

The English ensemble-teacher distillation gate (official CoNLL-14 M²
F0.5 ≥ 0.670 from a shipped artifact) was not run: no teacher API
credential is present on the host and the English teacher outputs are in
private datasets the available token cannot read. The voting aggregation
itself is measured on the English benchmark with the four existing
calibrated taggers (τ=2: F0.5 0.6274, +1.02 pt over the best member);
that is an inference-time ensemble, not a distilled artifact. The
voting pipeline, acceptance rule and evaluation above are
language-independent and measured on real two-teacher outputs; the
remaining steps are the English teacher pass (GLM-5.3-Flash plus a
second teacher over the English corruption and learner inputs), the
voted-teacher corpus, and the deberta-v3-large (or smaller) distillation
train + package + official M² gate on HF Jobs.

## 3. Licence-clean open corpora recipes

`factory/recipes/open-corpora.yaml` records, per cleared source, its
registry asset, licence text, whether it is cleared for training, whether
its licence permits derived text in a public artifact, the obligations,
and the recipes built from it. `factory/open_corpora.py --check` enforces:

- a source marked `public_artifact_allowed` may not carry a research-only
  / non-commercial / no-redistribution licence;
- a recipe with public `artifact_visibility` may reference only sources
  that allow public artifacts;
- every recipe input is cleared for training and declared;
- with the committed BOM snapshot, each source present there declares the
  same licence text as the registry projection (`--registry-dir` uses the
  full `gen/bom.json`).

| source | licence | training | public artifact | notes |
|---|---|---|---|---|
| `base-corpus-en-xl` / `base-corpus-fr` | Wikipedia GFDL + CC BY-SA 3.0 | yes | yes (attribution, share-alike) | recipes above; packs kept private because the corpus home is private |
| `cscd-lcsts-ime-2m` (CSCD-NS + LCSTS-IME-2M, zh-Hans) | CC-BY-4.0, derived from LCSTS | yes (owner ruling 2026-11-11: train + ship weights with attribution) | yes (attribution) | rows not built yet; registry `verify: pending` home assignment |
| `kotoshu-frequency-kelly` | per-source: CC-BY-SA-4.0 (UiO), CC-BY-NC-SA-2.0 (Sharoff), CC-BY-SA-3.0 / LGPL-3.0 (Swedish) | yes | restricted per source | the NC Sharoff list must not feed a public artifact |
| `wiktionary-dictionaries` (`kotoshu-dictionaries`) | per-package (manifest); e.g. Urdu from Wiktionary CC BY-SA 4.0 | yes | yes (attribution, per-package licence) | `sbom/LICENSES-dictionaries.md` |
| `teacher-corpus-cc-v3` | project work product; CoEdIT rows Apache-2.0 | yes | yes (attribution) | the `grammar-en-cc` line (Apache-2.0, gate 0.3621); the registry rung measured 2027-01-02: gate 0.3340 at MIN_CONFIDENCE 0.0, best calibrated 0.3636 at MIN_CONFIDENCE 0.8 — not adopted (#515) |
| `fce-public` | CLC FCE agreement (non-commercial research/education, no redistribution) | yes (owner #445) | no | 28,196 GECToR rows; candidate `deberta-en-fce-mix` measured, not adopted |
| `bea-wi-locness` | Cambridge research licence | yes | no | 34,067 rows inside the en learner corpus; now pinned (section 4) |
| `conll-2014` | NUS licence (research) | no (evaluation only) | no | excluded from every pack |
| `clang8-en-targets` | Lang-8 terms (research/education only) | yes | no | rows private, weights only |
| `realmining-en-strict` | GitHub Typo Corpus (MIT repo) + Wikipedia CC BY-SA 4.0 | yes | no | derived text archived private |

NUCLE is not listed: blocked on the NUS licence form (issue #501).

## 4. Provenance as a service

Registry side (`kotoshu/sources`, PR #74):

- `scripts/provenance.py` resolves a published model: BOM component and
  dependency closure (every component needs a licence), registry lineage
  (declared, licensed, pinned; `verify: pending` fails; a T4 input needs a
  complete pinned recipe), and the producing run record (`published_run`
  or the latest run that outputs the artifact; inputs declared, licensed,
  pinned; non-historical run inputs must match the current pin, historical
  records keep their observed pin as a note; `unbacked` artifacts are
  noted). New strict `provenance` gate in `scripts/lint.py`.
- `scripts/record.py` refuses a manifest input that is undeclared, has no
  licence, or has no pin (T4 recipe exception); `scripts/selftest.py`
  covers all three.
- Run envelopes may carry the `sha256` a job observed for an input
  (`factory/run_envelope.py` `input_entry`, `factory/record_hook.py` hashes
  the local corpus it holds); `scripts/import_envelopes.py` fails on a
  mismatch with the harvested pin.
- `bea-wi-locness` (W&I+LOCNESS, BEA-2019 v2.1 release tarball, 6,120,469
  bytes, sha256 `d5cbf68cda3da0c3af69dd672614d07287bfe996b87da0c75051d5349d76c666`,
  collection pin `1ab5d2141abc…`) is now pinned; it was the only source in
  a T0 lineage without a pin.
- The scaled strict English real-error corpus of issue #514 (53,662 rows,
  40 Wikipedia windows + GitHub Typo Corpus) is registered as
  `realmining-en-scaled` (pin `b3de778e0c94…`, 85 files,
  `kotoshu/kotoshu-code` rev `4414cab`); it is private and not yet in a
  T0 lineage, and its attribution enters the public NOTICE projection.
  The candidate trained on it (`deberta-en-real-scaled`, 2,842,663 rows)
  measured 2027-01-02: gate F0.5 0.5828 at MIN_CONFIDENCE 0.0, best
  calibrated 0.5892 at MIN_CONFIDENCE 0.7 — not adopted (#514; below the
  incumbent `grammar-en` v0.6.0 gate 0.6082 / calibrated 0.6172).
- Measured: `provenance` PASS over 19 T0 models, 0 failures, 8 notes
  (historical pin drift on de/it/ko, historical runs omitting
  `mdeberta-base` on ru/ur and `bea-wi-locness` on en, `unbacked`
  grammar-en-cc and kotoshu-fasttext-onnx).

Public side (`kotoshu/kotoshu`):

- `scripts/check_provenance.py` reads `sbom/kotoshu-bom.cdx.json` with the
  standard library: every published grammar model component and its
  dependency closure carry a licence, every `modelCard.datasets` ref
  resolves, and no dependency edge dangles. With `--registry-dir` it also
  checks the snapshot is byte-identical to `gen/public/bom.json` and runs
  the registry gate. CI: `.github/workflows/provenance.yml`.
- `sbom/kotoshu-bom.cdx.json` is refreshed to the new public projection
  (the `bea-wi-locness` hash and timestamp change).
- The normative description is in `docs/source-registry.md` §7.5 and §9
  item 11.

## 5. Continuous checks

- `kotoshu/kotoshu` `.github/workflows/corpus-programme.yml`:
  `corrupt.py --selftest`, `recipe_build.py --check`, `recipe_build.py
  --selftest`, `ensemble_vote.py --selftest`, `open_corpora.py --check`.
- `kotoshu/kotoshu` `.github/workflows/provenance.yml`:
  `check_provenance.py --selftest` and `check_provenance.py`.
- `kotoshu/sources` `validate.yml`: `lint.py` (now including the
  `provenance` gate) and `provenance.py --selftest`.
