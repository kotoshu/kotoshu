# Post-correction for ASR transcripts and OCR text

`kotoshu postcorrect` corrects non-word errors in automatic speech
recognition (ASR) transcripts and optical character recognition (OCR)
output. It is available as a CLI command, through
`Kotoshu.postcorrect` / `Kotoshu::Postcorrect`, and reports per-token
edits with character and byte offsets as text, JSON or SARIF 2.1.0.

## Usage

```bash
# OCR text from a file
kotoshu postcorrect --source ocr --language en --file scan.txt

# ASR transcript from a file; JSON with per-token edits
kotoshu postcorrect --source asr --language en --format json --file transcript.txt

# corrected text on stdout, from an argument or stdin
kotoshu postcorrect --source ocr --language fr "eleve tres"

# SARIF 2.1.0 with fixes
kotoshu postcorrect --source ocr --language en --format sarif --file scan.txt
```

Options:

| option | meaning |
|---|---|
| `--source asr\|ocr` | required; selects the tokenisation mode and whether the OCR confusion table applies |
| `--language LANG` | language code (default `en`; `auto` detects from the text with the character-set heuristic) |
| `--format text\|json\|sarif` | output format (default `text`, which prints the corrected text) |
| `--dictionary FILE` | plain word-list dictionary (one word per line); default is the set-up language dictionary (`kotoshu setup LANG`) |
| `--vocabulary FILE` | protected terms, one per line (or `#` comment); these tokens are never corrected |
| `--file PATH` | read input from a file instead of `TEXT` or stdin (recorded as the SARIF artifact location) |
| `--max-edits N` | maximum edit distance for the dictionary edit sweep (default 2) |
| `--no-edit-sweep` | limit to the table, look-alike and diacritic rules |
| `--frequency-ranked` | treat `--dictionary` word order as a frequency ranking (most frequent first) when breaking ties between OCR table candidates |

Exit codes: `0` success, `2` usage error (missing or invalid
`--source`, missing input or dictionary file), `3` language dictionary
not set up.

### Ruby API

```ruby
result = Kotoshu.postcorrect("rnodern 0ver", source: :ocr, language: "en")
result.corrected              # => "modern over"
result.edits.first.kind       # => :ocr_confusion
result.edits.first.char_start # => 0
result.edits.first.char_end   # => 7
result.real_word_corrections  # => false
```

`Kotoshu::Postcorrect.correct(text, source:, language:, dictionary:,
vocabulary:, max_edits:, edit_sweep:, frequency_ranked:)` takes the
dictionary object directly (for example
`Kotoshu::Dictionary::PlainText` or `Kotoshu::Dictionary::Hunspell`) and
does not read the cache.

## What it corrects

Text is split into word, number, punctuation and space tokens with
character and byte offsets. ASR text is whitespace-delimited and OCR
text is line/region-delimited (a join never crosses a line break).
Han and Kana characters are emitted one per token and are not corrected
in this version; Hangul eojeol are kept whole.

For each word token that is not a dictionary word, candidates are tried
in this order:

1. **Cross-script look-alikes** (both sources): a token mixing Latin,
   Cyrillic and Greek letters is normalised towards its dominant script
   (`pаsswоrd` with Cyrillic `а`/`о` becomes `password`). A token in a
   single script is never rewritten to another script.
2. **Diacritic restoration** (`fr`, `de`, `es`, `vi`, `tr`, `pl`): the
   token is folded (NFD decomposition plus language-specific letters:
   `de` `ß` -> `ss`, `pl` `ł` -> `l`, `vi` `đ` -> `d`, `tr` `ı`/`İ` and
   the cedilla/breve letters) and matched against the folded dictionary.
   `eleve` -> `élève`, `uber` -> `über`, `nino` -> `niño`,
   `zolw` -> `żółw`, `tieng` -> `tiếng`, `ogrenci` -> `öğrenci`.
   A token that is itself a dictionary word is not changed, so
   accented/unaccented pairs such as Spanish `el`/`él` are left alone.
3. **OCR confusion table** (`ocr` source only): an original table in
   `lib/kotoshu/postcorrect/confusions.rb` with `rn`/`m`, `vv`/`w`,
   `cl`/`d`, `li`/`h`, digit-for-letter reads `0`/`o`, `1`/`l`,
   `1`/`i`, `5`/`s`, `8`/`b`, `6`/`g`, `9`/`g`, `2`/`z`, Cyrillic
   `0`/`о`, `3`/`з` and Greek `0`/`ο`, `1`/`ι`. A candidate must be a
   dictionary word. When `--frequency-ranked` is set, a common word
   wins over a rare word when two entries both produce dictionary words.
4. **Join** (both sources): two tokens separated by a single space whose
   concatenation is a dictionary word, when the pair is not itself two
   dictionary words (`mod ern` -> `modern`). A join with two valid words
   such as `in to` is not attempted: that is a contextual decision.
5. **Dictionary edit sweep**: SymSpell deletion index over the dictionary
   up to `--max-edits`, distance 1 first.
6. **Split** (both sources): one token that is two dictionary words
   concatenated (`thequick` -> `the quick`); the earliest split whose
   parts are both at least two characters wins. Tried after distance-1
   edit-sweep candidates and before distance-2 candidates.
7. **Distance-2 edit sweep** when no split applies.

Confidence is a heuristic ranking score in `[0, 1]`, not a calibrated
probability: look-alike 0.95; diacritic 0.9 (single candidate) down to
0.6; OCR table entries carry their table weight (0.55 to 0.86) plus a
small frequency prior when `--frequency-ranked` is set; edit-sweep
distance 1 is 0.6667 and distance 2 is 0.5; join and split are 0.7.

### Output shapes

With `--format json` the payload carries `source`, `language`, `input`,
`corrected`, `changed`, `editCount`, `tokenCount`,
`realWordCorrections`, `limits` and `edits`. Each edit carries `start`
and `end` (character offsets, end-exclusive), `byteStart` and `byteEnd`
(UTF-8 byte offsets), `line` and `column` (1-based), `before`, `after`,
`kind`, `rule`, `confidence`, `distance` and up to three
`alternatives` (`{text, confidence}`).

With `--format sarif` the document is SARIF 2.1.0: one result per edit
with a rule id per kind (`kotoshu/postcorrect-ocr-confusion`,
`-homoglyph`, `-diacritic`, `-edit-sweep`, `-merge`, `-split`), a
region (`startLine`, `startColumn`, `charOffset`, `charLength`) and a
fix, plus run properties repeating `source`, `language`,
`realWordCorrections` and `limits`.

## What it does not do

* **No real-word corrections.** A token that is a dictionary word is
  never changed. `realWordCorrections` is always `false` and every
  result states the reason: no calibrated contextual layer (masked-LM
  or reranker) is shipped to decide real-word edits, so `their`/`there`,
  `to`/`too` and similar pairs are left alone.
* **No punctuation restoration and no sentence segmentation or
  capitalisation model.** The grammar rule engine is not wired into
  this command; case is only preserved on a replaced token.
* **Apostrophe tokens are left unchanged**, and tokens containing only
  digits are never edited.
* **Conservative edit sweep.** Tokens shorter than four characters,
  all-uppercase tokens (treated as acronyms) and camelCase tokens skip
  the dictionary edit sweep and split rules; distance-2 sweep edits
  require a token of at least six characters. The look-alike,
  diacritic and OCR table rules still apply to them.
* **Word-list contract.** Edits are proposed only when they form a
  dictionary word, so domain terms, product names and identifiers need
  to be passed in `--vocabulary` or covered by the dictionary. On the
  English README (5,681 word tokens, Hunspell dictionary, no
  vocabulary) the probe reports 188 edits (ASR) and 206 edits (OCR);
  those are mostly technical terms (`github`, `onnx`, `json`, `fasttext`)
  and dictionary-stem plurals. That probe measures the boundary of the
  contract, not accuracy.
* **No real-word or structure edits.** The RED-ACE public ASR evaluation
  below measures the non-word contract on real ASR output; the synthetic
  fixtures cover the stated noise classes over public word lists. See
  `eval/postcorrect/README.md`, `eval/postcorrect/results.json` and
  `eval/postcorrect/red_ace_results.json`.

## Evaluation

200 synthetic items (150 gold errors, 50 clean controls) across 10
fixtures, seed 20270102, lexicons read from the public
`kotoshu/frequency-list-kelly` lists and the `tr` Hunspell stems:

| fixture | items | gold | edits | P | R | F1 | exact | clean FP |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| de.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 |
| el.ocr | 18 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/4 |
| en.asr | 24 | 18 | 18 | 0.9444 | 0.9444 | 0.9444 | 0.9583 | 0/6 |
| en.ocr | 26 | 20 | 20 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/6 |
| es.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 |
| fr.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 |
| pl.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 |
| ru.ocr | 18 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/4 |
| tr.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 |
| vi.ocr | 19 | 14 | 14 | 1.0000 | 1.0000 | 1.0000 | 1.0000 | 0/5 |
| **overall** | 200 | 150 | 150 | 0.9933 | 0.9933 | 0.9933 | 0.9950 | 0/50 |

Recall by gold class: `asr_nonword` 9/10, `diacritic_drop` 48/48,
`homoglyph` 16/16, `merge` 7/7, `ocr_confusion` 62/62, `split` 7/7.
Top-3 candidate coverage is 150/150: the one top-1 miss (`therr` ->
`ther`, with `there` third in the alternatives) is covered by the
alternatives. Warm latency is 0.08 ms per item on average; the one-time
index build (`cold ms` in `results.json`) is 20 to 4,520 ms depending
on the lexicon size and whether the edit sweep is built. The latency
numbers were measured in-process on a shared machine and vary run to
run; the quality metrics are deterministic for the committed fixtures.

The fixtures are synthetic, built from public word lists; no licensed
or private corpus text is included. Method, scoring, provenance and the
natural-text probe are in `eval/postcorrect/README.md`.

### Public ASR corpus: RED-ACE

`eval/postcorrect/public_asr_eval.rb` evaluates the ASR mode on RED-ACE
(`google/red_ace_asr_error_detection_and_correction`, CC-BY-4.0), 22,172
items across `dev` (11,073) and `test` (11,099), with the stock English
dictionary (`kotoshu/dictionaries` `en/spelling`, dictionary-en 4.0.0,
SCOWL en_US size 60, 48,262 stems, MIT AND BSD), `source: :asr`, defaults
and no vocabulary:

| split | items | in-scope gold | system edits | matched | P | R | F0.5 | in-scope R | exact | clean FP (edits/items) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| dev | 11073 | 594 | 1244 | 73 | 0.0587 | 0.0028 | 0.0118 | 0.1229 | 0.2806 | 88/3179 (86 items) |
| test | 11099 | 596 | 1310 | 70 | 0.0534 | 0.0026 | 0.0109 | 0.1174 | 0.2720 | 95/3104 (92 items) |
| **overall** | 22172 | 1190 | 2554 | 143 | 0.0560 | 0.0027 | 0.0113 | 0.1202 | 0.2763 | 183/6283 (178 items) |

Only 1,190 of 52,614 aligned gold edits (2.3%) fall in the corrector's
non-word contract: 1,014 non-word substitutions, 173 splits and 3 merges.
Recall is 0.1124 for non-word substitutions (P 0.0602, F0.5 0.0664),
0.1676 for splits (P 0.0446, F0.5 0.0523) and 0 for merges (0/3, with 9
false positives); in-scope F0.5 is 0.0627. The majority of RED-ACE errors
are real-word substitutions (33,328), missing words (5,486) and extra
words (3,350), which this version does not correct. False positives are
dominated by proper names and words absent from the dictionary (for
example `Bartley` -> `Barley`, 32) and splits of dictionary gaps
(`amongst` -> `among st`, 29). Supplying a vocabulary for names and
domain terms is the available mitigation. This measures the non-word
contract on real ASR output, not general post-correction quality.
