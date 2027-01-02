# Post-correction evaluation (issue #529)

Evaluation of `Kotoshu::Postcorrect` on synthetic ASR/OCR fixtures, a
public ASR error corpus (RED-ACE) and a natural-text false-positive
probe. Everything in this directory is reproducible from the committed
fixtures; the word lists are read from the sibling public repositories
at run time and are not copied here, and the RED-ACE split files are
downloaded separately (not committed).

## Files

| path | what |
|---|---|
| `fixtures/*.jsonl` | committed fixture records (input, expected, gold error spans, provenance) |
| `fixtures/manifest.json` | seed and per-fixture class counts |
| `build_fixtures.rb` | deterministic fixture generator (`--seed 20270102`) |
| `run_eval.rb` | runs the corrector over the fixtures and writes `results.json` |
| `results.json` | the measured report (per fixture, per class, per kind, latency) |
| `realtext_probe.rb` | natural-text false-positive probe over `README.adoc` |
| `public_asr_eval.rb` | RED-ACE public ASR error evaluation (reads `--data-dir`; downloads nothing) |
| `red_ace_results.json` | measured RED-ACE report (per split, class and kind, top false positives and missed gold) |
| `lexicon.rb` | shared lexicon loader (frequency lists, or dictionary stems for `tr`) |

## Fixtures: method and provenance

* 10 fixtures, 200 items: `en.asr`, `en.ocr`, and one `*.ocr` fixture
  for `fr`, `de`, `es`, `pl`, `vi`, `tr`, `ru`, `el`.
* Every target word is drawn from the language lexicon; context words
  are valid lexicon words. The generator always holds a single target
  slot empty and fills it with a corrupted token.
* A corruption is kept only when it is not in the lexicon (a non-word),
  so the fixtures exercise only the non-word contract of
  `Kotoshu::Postcorrect`: real-word edits are out of scope.
* Error classes and counts:

| class | en.asr | en.ocr | fr/de/es/pl/vi/tr.ocr | ru/el.ocr |
|---|---:|---:|---:|---:|
| `asr_nonword` (transposition, deletion, QWERTY-neighbour substitution) | 10 | - | - | - |
| `ocr_confusion` (original OCR table: `rn`/`m`, `0`/`o`, `1`/`l`/`i`, `5`/`s`, `8`/`b`, `6`/`g`, `9`/`g`, `2`/`z`, `vv`/`w`, `cl`/`d`, `li`/`h`; Cyrillic `0`/`о`, `3`/`з`; Greek `0`/`ο`, `1`/`ι`) | - | 14 | 6 | 6 |
| `diacritic_drop` (NFD/fold strip, target unaccented form is a non-word) | - | - | 8 | - |
| `homoglyph` (one Cyrillic/Greek look-alike replaced by its Latin twin) | - | - | - | 8 |
| `split` (one token that is two dictionary words concatenated, len >= 7) | 4 | 3 | - | - |
| `merge` (two tokens whose join is one dictionary word, not both words) | 4 | 3 | - | - |
| `clean` (all words valid) | 4 | 4 | 3 | 4 |
| `clean_realword` (dictionary words whose fold collides, or English homophone pairs `their`/`there`, `to`/`too`, ...) | 2 | 2 | 2 | - |

* Provenance: the generator is committed (`build_fixtures.rb`, seed
  `20270102`); the lexicon for `en`, `fr`, `de`, `es`, `pl`, `vi`, `ru`,
  `el` is `kotoshu/frequency-list-kelly` `data/<lang>.json` (read at run
  time), and for `tr` the lowercase alphabetic stems of
  `kotoshu/dictionaries` `tr/index.dic` (MIT, Harun Reşit Zafer).
* No third-party corpus text is included: the sentences are synthetic,
  built from the word lists, and no licensed or private data is used.
* Limits: the fixtures are synthetic noise over lexicon words, not a
  public error corpus; they measure recovery of the stated noise
  classes on in-lexicon vocabulary, not recognition of real
  transcription errors. The RED-ACE evaluation below measures the
  non-word contract on real ASR output.

## Scoring

* A gold error matches a system edit when the character spans overlap
  and both `before` and `after` are equal. Matching is one-to-one.
* Precision and recall are micro over edits; F1 is their harmonic mean.
  `exact` is the fraction of items whose corrected text equals the
  expected text. `clean FP` counts edits emitted on `clean` and
  `clean_realword` items (they have no gold edits, so every edit is a
  false positive).
* `top-3 coverage` counts a gold edit when it is the chosen edit or is
  among the up-to-three alternatives attached to the edit on that span.
* Latency: `cold ms` is the first full pass over the fixture, which
  builds the lazy indices (dictionary edit sweep, folded dictionary,
  word ranks); `warm ms` is the mean per item on the second timed pass.
  Measured in-process on the machine that ran the harness
  (Ruby 4.1.0, arm64-darwin27, shared machine under other load; the
  timings are the values in `results.json` and vary run to run, the
  deterministic metrics do not). Lexicon load and dictionary build are
  recorded per fixture in `results.json`.

## How to reproduce

```bash
# from the kotoshu repository root, with sibling checkouts at ../frequency-list-kelly and ../dictionaries
ruby eval/postcorrect/build_fixtures.rb \
  --freq-dir ../frequency-list-kelly/data --dict-dir ../dictionaries
ruby eval/postcorrect/run_eval.rb \
  --freq-dir ../frequency-list-kelly/data --dict-dir ../dictionaries \
  --fixtures eval/postcorrect/fixtures --out eval/postcorrect/results.json
ruby eval/postcorrect/realtext_probe.rb --dict-dir ../dictionaries

# public ASR evaluation: download dev.jsonl and test.jsonl from
# https://huggingface.co/datasets/google/red_ace_asr_error_detection_and_correction
ruby eval/postcorrect/public_asr_eval.rb \
  --data-dir /path/to/red-ace --dict-dir ../dictionaries \
  --splits dev,test --out eval/postcorrect/red_ace_results.json
```

## Results (seed 20270102, kotoshu 1.0.24, 2027-01-02)

| fixture | items | gold | edits | P | R | F1 | exact | clean FP | cold ms | warm ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| de.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 | 212 | 0.05 |
| el.ocr | 18 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/4 | 20 | 0.05 |
| en.asr | 24 | 18 | 18 | 0.9444 | 0.9444 | 0.9444 | 0.9583 | 0/6 | 1612 | 0.26 |
| en.ocr | 26 | 20 | 20 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/6 | 1080 | 0.06 |
| es.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 | 116 | 0.06 |
| fr.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 | 157 | 0.06 |
| pl.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 | 279 | 0.06 |
| ru.ocr | 18 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/4 | 47 | 0.05 |
| tr.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 | 4520 | 0.07 |
| vi.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 | 96 | 0.09 |
| **overall** | 200 | 150 | 150 | 0.9933 | 0.9933 | 0.9933 | 0.9950 | 0/50 | - | 0.08 |

Top-3 candidate coverage: 1.0000 (149 matched + 1 in alternatives of
150 gold errors). The single top-1 miss is `therr` -> `ther` in
`en.asr`; SymSpell ranks the dictionary word `ther` first and `there`
is the third alternative (`their` second).

| gold class | gold | matched | recall |
|---|---:|---:|---:|
| asr_nonword | 10 | 9 | 0.9000 |
| diacritic_drop | 48 | 48 | 1.0000 |
| homoglyph | 16 | 16 | 1.0000 |
| merge | 7 | 7 | 1.0000 |
| ocr_confusion | 62 | 62 | 1.0000 |
| split | 7 | 7 | 1.0000 |

| system kind | edits | matched | precision |
|---|---:|---:|---:|
| diacritic | 48 | 48 | 1.0000 |
| edit_sweep | 10 | 9 | 0.9000 |
| homoglyph | 16 | 16 | 1.0000 |
| merge | 7 | 7 | 1.0000 |
| ocr_confusion | 62 | 62 | 1.0000 |
| split | 7 | 7 | 1.0000 |

## Public ASR error corpus: RED-ACE (kotoshu 1.0.25, 2027-01-02)

`public_asr_eval.rb` evaluates the ASR mode on RED-ACE
(`google/red_ace_asr_error_detection_and_correction` on Hugging Face),
a public ASR error corpus under CC-BY-4.0: Google Cloud
Speech-to-Text hypotheses (default and video models) on LibriSpeech
(CC-BY-4.0) with reference transcripts and word-level error labels
(Gekhman et al., RED-ACE: Robust Error Detection for ASR using
Confidence Embeddings, EMNLP 2022). The dataset is downloaded from
Hugging Face and is not committed here: 22,172 items across `dev`
(11,073) and `test` (11,099).

Method:

* Input is the hypothesis words joined by single spaces; the expected
  text is the reference transcript. The corrector runs with the stock
  English dictionary the server uses (`kotoshu/dictionaries`
  `en/spelling`, dictionary-en 4.0.0, SCOWL en_US size 60, 48,262
  stems, MIT AND BSD), `source: :asr`, defaults (`max_edits` 2, edit
  sweep on) and no vocabulary.
* Hypothesis words are aligned to reference words with a
  minimum-edit-distance alignment on lowercased words with
  leading/trailing punctuation stripped. The alignment agrees with the
  dataset's `error_labels` on 99.47% of hypothesis words (413,290 /
  415,505).
* Between matches, 1 hyp word -> 2 ref words is a split gold edit and
  2 hyp -> 1 ref a merge gold edit; other blocks give one gold edit
  per substitution, deletion (extra hyp word) or insertion (missing
  ref word). Gold classes inside the corrector's contract:
  `nonword_substitution` (hyp token not a dictionary word, reference
  word is), `split` and `merge`. Out of scope: `realword_substitution`,
  `merge_realword`, `split_realword`, `insertion_missing`,
  `deletion_extra`, `apostrophe_token`, `short_token` (< 2 chars),
  `oov_to_oov`, `split_other`, `merge_other`, `punctuation_token`.
* A gold edit matches a system edit when spans overlap and before and
  after are equal case-insensitively, one-to-one. Precision and recall
  are micro over edits; `F0.5 = 1.25*P*R / (0.25*P + R)`. Per-class
  precision counts a false-positive edit under its kind's class
  (`edit_sweep`, `homoglyph`, `diacritic`, `ocr_confusion` ->
  `nonword_substitution`; `merge`; `split`). `exact` compares the
  normalized word sequence of corrected text and reference.

| split | items | gold edits | in-scope gold | system edits | matched | P | R | F0.5 | F1 | in-scope R | exact | clean FP (edits/items) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| dev | 11073 | 25921 | 594 | 1244 | 73 | 0.0587 | 0.0028 | 0.0118 | 0.0053 | 0.1229 | 0.2806 | 88/3179 (86 items) |
| test | 11099 | 26693 | 596 | 1310 | 70 | 0.0534 | 0.0026 | 0.0109 | 0.0050 | 0.1174 | 0.2720 | 95/3104 (92 items) |
| **overall** | 22172 | 52614 | 1190 | 2554 | 143 | 0.0560 | 0.0027 | 0.0113 | 0.0052 | 0.1202 | 0.2763 | 183/6283 (178 items) |

In-scope F0.5 (overall precision 0.0560, in-scope recall 0.1202):
0.0627. Clean FP counts edits on items whose hypothesis equals the
reference after normalization (they have no aligned gold error, so
every edit is a false positive).

| gold class | in scope | gold | matched | recall | predicted edits | FP | precision | F0.5 |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| `apostrophe_token` | no | 2005 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `deletion_extra` | no | 3350 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `insertion_missing` | no | 5486 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `merge` | yes | 3 | 0 | 0.0000 | 9 | 9 | 0.0000 | 0.0000 |
| `merge_other` | no | 164 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `merge_realword` | no | 2245 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `nonword_substitution` | yes | 1014 | 114 | 0.1124 | 1895 | 1781 | 0.0602 | 0.0664 |
| `oov_to_oov` | no | 755 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `punctuation_token` | no | 17 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `realword_substitution` | no | 33328 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `short_token` | no | 1565 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `split` | yes | 173 | 29 | 0.1676 | 650 | 621 | 0.0446 | 0.0523 |
| `split_other` | no | 146 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |
| `split_realword` | no | 2363 | 0 | 0.0000 | 0 | 0 | - | 0.0000 |

| system kind | edits | matched | precision | class |
|---|---:|---:|---:|---|
| `edit_sweep` | 1895 | 114 | 0.0602 | `nonword_substitution` |
| `merge` | 9 | 0 | 0.0000 | `merge` |
| `split` | 650 | 29 | 0.0446 | `split` |

Reading: RED-ACE errors are dominated by edits outside the
post-corrector's non-word contract. Of 52,614 aligned gold edits,
33,328 (63.3%) are real-word substitutions, 5,486 are missing words
(insertions), 3,350 are extra words (deletions), and 2,245 / 2,363 are
real-word merges and splits; 2,005 touch apostrophe tokens and 1,565
are shorter than two characters. Only 1,190 gold edits (2.3%) fall in
the in-scope classes (1,014 nonword substitutions, 173 splits, 3
merges). Recall on those is 0.1124 (nonword substitutions) and 0.1676
(splits), with precision 0.0602 and 0.0446 and F0.5 0.0664 and
0.0523; merge is 0/3 with 9 false positives.

False positives are dominated by proper names and words absent from
the dictionary: `Bartley` -> `Barley` (32), `Anders` -> `Andres` (17),
`Murdock` -> `Burdock` (17), `Poyser` -> `Poser` (16), and splits of
dictionary gaps such as `amongst` -> `among st` (29), `mastership` ->
`master ship` (14) and `Valjean` -> `Val jean` (13). Missed gold edits
are mostly real-word substitutions (`and` -> `in` 457, `in` -> `and`
326, `the` -> `a` 326) and missing or extra words. Warm latency was
0.33 ms/item (`dev`) and 0.38 ms/item (`test`); the first pass over
`dev` (which builds the lazy indices) took 6.05 s, dictionary load
598 ms, on the same shared machine as the fixture runs.

Limits: this measures recovery of the non-word contract on real ASR
output with the stock dictionary and no vocabulary; it is not a claim
of general ASR post-correction quality. The in-scope error set is 2.3%
of RED-ACE's aligned errors; real-word corrections are disabled and no
punctuation or insertion/deletion model is included. Supplying a
vocabulary for names and domain terms is the available mitigation.

## Natural-text false-positive probe

`realtext_probe.rb` runs the corrector over `README.adoc` (5,681 word
tokens of English technical prose) with the English Hunspell dictionary
(48,262 stems) and no vocabulary file:

| source | word tokens | edits | edit rate | by kind |
|---|---:|---:|---:|---|
| asr | 5,681 | 188 | 3.31% | split 79, edit_sweep 107, merge 2 |
| ocr | 5,681 | 206 | 3.63% | split 79, edit_sweep 107, ocr_confusion 18, merge 2 |

The probe measures the boundary of the word-list contract: technical
terms and product names (`github`, `onnx`, `json`, `sarif`, `fasttext`,
`impl`) are not in the dictionary and are proposed as edits unless they
are supplied in `--vocabulary`. It is not an accuracy score. Passing a
site vocabulary and using the language's full dictionary are the
mitigations; a contextual layer for real-word decisions was not
calibrated and is not included.
