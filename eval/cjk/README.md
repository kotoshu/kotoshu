# CJK lane evaluation (issue #531)

Measurements for the CJK lane deliverables: the Chinese
pinyin/homophone candidate layer over the variant-pure frequency list,
the Korean spacing rule tier on clean text, and the CJK spelling task
builder.

## Files

| path | what |
|---|---|
| `homophone_eval.rb` | Chinese homophone candidate evaluation on CSCD-NS test and an LCSTS-IME-2M sample |
| `results.json` | the measured report (`homophone_eval.rb` output) |
| `build_cjk_spelling_task.rb` | aligned-edit task builder with provenance (local output only for private sources) |

## Chinese homophone candidate layer

`Kotoshu::Cjk::HomophoneCandidates` generates dictionary words at the
same length as a token by replacing one or two characters with a
homophone from the embedded pinyin table
(`lib/kotoshu/data/confusion/pinyin.json`, CC-CEDICT pinyin column,
CC-BY-SA 4.0). Three comparison levels:

* `:strict` - same pinyin syllable including tone;
* `:toneless` - same syllable ignoring the tone;
* `:fuzzy` - toneless plus the Mandarin confusable pairs (z/zh, c/ch,
  s/sh, n/l; en/eng, in/ing, an/ang, ian/iang, uan/uang).

Candidates are ranked by (substitutions, frequency rank) over one
variant's word list; only `zh-Hans-CN` is measured here (the lexicon is
`kotoshu/frequency-list-kelly data/zh-Hans-CN.json`, 90,380 words; no
variant conversion runs). The layer is candidate generation only: no
context scorer ships with it (the real-word reranker was a measured
null), so these are coverage numbers, not correction accuracy.

### Method

* CSCD-NS test split: all 5,000 rows (`label <TAB> wrong <TAB> right`).
* LCSTS-IME-2M: deterministic stride-100 sample across the four parts
  (20,300 rows read).
* Each edited row is aligned by common prefix and suffix. Equal-length
  spans are classified by whether each changed character pair is a
  homophone at each level; insertion/deletion spans are counted but not
  covered by a substitution layer.
* Character candidates: for single-change rows whose right character is
  a one-character lexicon entry, the layer generates one-character
  candidates from the wrong character; hit@1/5/10 by rank.
* Word candidates: aligned spans of two or more characters whose right
  form is in the lexicon and needs one or two substitutions; hit@1/5/10
  by rank. Spans outside the lexicon or over the two-substitution budget
  are counted separately.
* The source rows live in the private `kotoshu/cscd-ns` mirror; only
  aggregate counts are recorded, never source text.

### Results (2027-01-02, zh-Hans-CN, kotoshu 1.0.24)

| measure | CSCD-NS test | LCSTS-IME-2M sample |
|---|---:|---:|
| rows read | 5,000 | 20,300 |
| edited rows | 2,303 | 17,649 |
| equal-length spans | 2,303 | 17,649 |
| insertion / deletion spans | 0 / 0 | 0 / 0 |
| substitutions: 1 / 2 / 3+ | 2,101 / 185 / 17 | 9,094 / 6,034 / 2,521 |
| changed character pairs | 2,528 | 29,229 |
| pair homophone rate: strict | 0.5850 | 0.3865 |
| pair homophone rate: toneless | 0.8394 | 0.8607 |
| pair homophone rate: fuzzy | 0.8964 | 0.9082 |
| span reachable: strict / toneless / fuzzy | 0.5710 / 0.8267 / 0.8880 | 0.2591 / 0.7821 / 0.8552 |
| character candidates (single change), n | 2,091 | 9,071 |
| char hit@1 / @5 / @10, strict | 0.2774 / 0.5117 / 0.5720 | 0.2236 / 0.3577 / 0.3815 |
| char hit@1 / @5 / @10, toneless | 0.2869 / 0.5940 / 0.7140 | 0.3516 / 0.6822 / 0.7703 |
| char hit@1 / @5 / @10, fuzzy | 0.2319 / 0.5681 / 0.6915 | 0.3148 / 0.6354 / 0.7667 |
| word spans of 2+ chars, in lexicon | 91 | 3,336 |
| word candidates evaluated | 91 | 3,297 |
| word hit@1 / @5 / @10, strict | 0.0989 / 0.2088 / 0.2088 | 0.1034 / 0.1438 / 0.1453 |
| word hit@1 / @5 / @10, toneless | 0.3516 / 0.7033 / 0.7253 | 0.4568 / 0.7671 / 0.7810 |
| word hit@1 / @5 / @10, fuzzy | 0.2967 / 0.8132 / 0.8462 | 0.3955 / 0.8089 / 0.8505 |
| mean candidate latency (ms) | 0.066 | 0.212 |

Reading: IME-injected errors (LCSTS-IME-2M) are mostly toneless
homophones - only 38.7% of changed pairs match on the exact tone, 86.1%
without the tone and 90.8% with the fuzzy pairs. Native-speaker
spelling errors (CSCD-NS) reach 83.9% toneless and 89.6% fuzzy; the
remaining ~10% are not pinyin-homophone pairs (visual or grammatical
edits). Candidate recall@10 on single-character errors is 0.71
(CSCD-NS) and 0.77 (LCSTS-IME-2M) at the toneless level; the fuzzy level
raises pair reachability but not recall@10 because it adds lower-ranked
candidates. A context scorer is still needed to pick among the
candidates.

### Reproduce

```bash
ruby eval/cjk/homophone_eval.rb \
  --cscd-dir ../cscd-ns/data \
  --freq-dir ../frequency-list-kelly/data \
  --out eval/cjk/results.json
```

## CJK spelling task builder

`build_cjk_spelling_task.rb` turns real learner/error edits into aligned
edit-span records with provenance (source file name and sha256, row,
split, variant, offsets, substitution count, in-lexicon rank,
word-level flag). Input formats: `cscd_tsv` (`label wrong right`),
`pairs_tsv` (`wrong right`), `jsonl` (`{"wrong","right"}`).

The output carries source text; for the private `kotoshu/cscd-ns`
mirror it stays local and is not committed. Measured locally on
2027-01-02 (zh-Hans-CN lexicon 90,380 words):

| source | records | single change | in lexicon | word-level (2+ chars, in lexicon) |
|---|---:|---:|---:|---:|
| CSCD-NS test | 2,303 | 2,101 | 2,182 | 91 |
| LCSTS-IME-2M stride-100 sample | 17,649 | 9,094 | 12,407 | 3,336 |

Korean and Japanese: no cleared word-level learner-edit source is on
disk in this slice. KoLLA is GPL-3.0-or-later (share-alike), K-NCT has
no declared licence, Kor-Native/Kor-Learner and the Korean/Japanese
Lang-8 learner text are not mirrored locally (Lang-8 is research-only,
private), and the Japanese real-learner line is research-licensed and
not shipped. The builder accepts `pairs_tsv`/`jsonl` for those sources
once cleared; they were not built here.

## Korean spacing rule tier

`Kotoshu::Grammar::KoreanSpacing` (rules in
`lib/kotoshu/grammar/rules/ko/spacing.yml`) was checked on a
122,073-character excerpt of the Korean Wikipedia articles 한국어,
대한민국 and 서울특별시 (MediaWiki API, retrieved 2027-01-02, CC BY-SA
4.0; fixture `spec/fixtures/grammar/ko_wikipedia_clean.txt`, sha256
`1e9745992417a2d22b2d6a462599e9cf4c36947ae81592ba80089af181ae3ac3`).

It emits 2 findings, both genuine spacing errors in the source text
(`미소공위 마저` -> `미소공위마저`, `1월 부터` -> `1월부터`); no false
positives by inspection. Rules that fired falsely on first run were
removed or gated: the particle 도 and the counter 대 (noun/ratio
ambiguity), and the 보다 auxiliary split (noun + comparative particle
보다, e.g. `출생아보다`) is dictionary-gated on the verb stem's `-다`
entry.
