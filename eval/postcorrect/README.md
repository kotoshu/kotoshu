# Post-correction evaluation (issue #529)

Evaluation of `Kotoshu::Postcorrect` on synthetic ASR/OCR fixtures and a
natural-text false-positive probe. Everything in this directory is
reproducible from the committed fixtures; the word lists are read from
the sibling public repositories at run time and are not copied here.

## Files

| path | what |
|---|---|
| `fixtures/*.jsonl` | committed fixture records (input, expected, gold error spans, provenance) |
| `fixtures/manifest.json` | seed and per-fixture class counts |
| `build_fixtures.rb` | deterministic fixture generator (`--seed 20270102`) |
| `run_eval.rb` | runs the corrector over the fixtures and writes `results.json` |
| `results.json` | the measured report (per fixture, per class, per kind, latency) |
| `realtext_probe.rb` | natural-text false-positive probe over `README.adoc` |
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
* Limits: this is synthetic noise, not a public ASR/OCR error corpus.
  No public ASR error set was evaluated in this slice; the numbers
  measure recovery of the stated noise classes on in-lexicon
  vocabulary, not recognition of real transcription errors.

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
