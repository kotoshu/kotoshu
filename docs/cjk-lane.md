# CJK lane: pinyin/homophone candidates, Korean spacing, spelling task

This page describes the CJK lane deliverables of issue #531 and their
measured status. Variant separation is a hard rule of the lane: a
Chinese lexicon is one of `zh-Hans-CN`, `zh-Hant-TW`, `zh-Hant-HK` or
`zh-Hant`, never mixed and never converted between variants. The
variant-pure frequency lists in `kotoshu/frequency-list-kelly` are the
only lexicons the lane reads.

## Chinese: pinyin/homophone candidate layer

`Kotoshu::Cjk::HomophoneCandidates` generates candidate words over one
variant's ordered word list (the frequency list):

```ruby
words = # zh-Hans-CN frequency list words, most frequent first
layer = Kotoshu::Cjk::HomophoneCandidates.new(
  words: words, language: "zh-Hans-CN", level: :toneless
)
layer.candidates("出线", max_substitutions: 1, limit: 10)
# => [#<struct word="出现", substitutions=1, rank=..., positions=[1]>, ...]
```

The layer replaces one or two characters of a token with characters
that share a pinyin key from the embedded table
(`lib/kotoshu/data/confusion/pinyin.json`, CC-CEDICT pinyin column,
CC-BY-SA 4.0; 14,452 characters, 1,590 syllables) and keeps lexicon
words only. Candidates are ranked by (substitutions, frequency rank).
Three comparison levels are available: `:strict` (same syllable and
tone), `:toneless` (same syllable, tone ignored) and `:fuzzy`
(toneless plus the common Mandarin confusable pairs: z/zh, c/ch, s/sh,
n/l; en/eng, in/ing, an/ang, ian/iang, uan/uang).

Measured on real Chinese error data (aggregate counts only; the source
rows live in the private `kotoshu/cscd-ns` mirror):

| dataset | changed char pairs | strict | toneless | fuzzy | single-char candidate hit@10 (toneless) | word candidate hit@10 (toneless) |
|---|---:|---:|---:|---:|---:|---:|
| CSCD-NS test (2,303 edited rows) | 2,528 | 0.5850 | 0.8394 | 0.8964 | 0.7140 | 0.7253 |
| LCSTS-IME-2M stride-100 sample (17,649 edited rows) | 29,229 | 0.3865 | 0.8607 | 0.9082 | 0.7703 | 0.7810 |

IME-injected errors are mostly toneless homophones; native-speaker
spelling errors reach 89.6% fuzzy homophone pairs and the remaining
~10% are not pinyin-homophone pairs. The table is candidate coverage,
not correction accuracy: no context scorer ships, because the
project's real-word reranker was a measured null and no masked-LM
reranker was calibrated. Picking one candidate needs context. Full
tables, per-level hit rates, latency (0.07 to 0.21 ms per candidate
call) and method are in `eval/cjk/README.md` and
`eval/cjk/results.json`.

The existing pinyin confusion-set ranking feature in the suggestion
pipeline (`Kotoshu::Suggestions::ConfusionSet`, embedded in
`lib/kotoshu/data/confusion/pinyin.json`) is unchanged. No new Chinese
grammar model was trained in this slice (optional in the issue), so the
NaCGEC and grammar-cjk v11 rows did not change.

## Korean: spacing rule tier

`Kotoshu::Grammar::KoreanSpacing` applies an original precision-first
spacing (띄어쓰기) tier, loaded from
`lib/kotoshu/grammar/rules/ko/spacing.yml`. It is applied by
`Kotoshu.grammar_check(text, language: "ko")` (and
`Grammar::Checker.new(language: "ko")` unless an explicit rule list is
passed). Findings use the grammar error shape with inclusive character
offsets; `type` is `"spacing"`. Rule families:

* `KO_SPACING_PARTICLE`: a standalone particle attaches to the
  preceding word (학교 에 -> 학교에; 에서, 에게, 한테, 께, 부터, 까지,
  처럼, 마다, 조차, 마저, 커녕, 더러, 의, 에, 만, 을, 를, 은, 는, 와, 과,
  로, 으로). Single-syllable particles check the allomorph
  (을/를, 은/는, 와/과, 로/으로) from the preceding syllable's final
  sound; `만` is not attached after a ㄹ-final word.
* `KO_SPACING_ENDING`: a standalone multi-syllable ending attaches to
  the stem (먹 었어요 -> 먹었어요, 학생 입니다 -> 학생입니다, 학교 예요 ->
  학교예요), with the 이에요/예요 allomorph check.
* `KO_SPACING_NUMBER_UNIT`: an Arabic numeral and its counter attach
  (3 개 -> 3개, 1,000 원 -> 1,000원, 한글 맞춤법 제43항).
* `KO_SPACING_AUXILIARY`: joined verb + auxiliary split
  (먹어보다 -> 먹어 보다, 해주다 -> 해 주다, 가고싶다 -> 가고 싶다).
  The 보다 split is dictionary-gated on the verb stem's `-다` entry
  (먹어 -> 먹다), so noun + comparative particle 보다 (출생아보다) and
  lexicalized compounds (돌아보다, 알아보다, 물어보다, ...) are not split;
  without a Korean dictionary the 보다 rule is skipped.
* `KO_SPACING_CAN`: joined -(으)ㄹ 수 있다/없다 splits after a ㄹ-final
  syllable (할수있다 -> 할 수 있다, 먹을수있어요 -> 먹을 수 있어요).

Deliberately excluded because they are ambiguous on the surface and
fired falsely on clean text: the particle 도 (noun 도 = province,
degree), the counter 대 (ratio particle: 72 대 28), the particles 이/가
(determiner 이, verb 가), 대로/밖에/뿐/만큼/보고, and standalone
single-syllable endings.

Clean-text verification: on a 122,073-character excerpt of the Korean
Wikipedia articles 한국어, 대한민국 and 서울특별시 (retrieved 2027-01-02
through the MediaWiki API, CC BY-SA 4.0; fixture
`spec/fixtures/grammar/ko_wikipedia_clean.txt`) the tier emits 2
findings, both genuine spacing errors in the source text
(미소공위 마저 -> 미소공위마저, 1월 부터 -> 1월부터); no false positives by
inspection.

### Spacing-aware dictionary lookups

The Korean dictionary is keyed by eojeol forms: 학교에, 사과를,
학생입니다 and 학생이에요 are absent while 학교, 사과 and 학생 are
present (some verb forms such as 먹었어요 are headwords). The helper
`Kotoshu::Grammar::KoreanSpacing.spacing_aware_lookup?(word, dictionary)`
accepts a word directly, or strips a trailing particle or ending and
looks up the stem (or stem + 다).

```ruby
Kotoshu::Grammar::KoreanSpacing.spacing_aware_lookup?("학교에", dictionary)
# => true   (에 stripped, 학교 found)
```

## CJK spelling task builder

`eval/cjk/build_cjk_spelling_task.rb` turns real learner and error edits
into aligned edit-span records with provenance: source file name and
sha256, row, split, language and variant, character offsets, before and
after span, sentence pair, substitution count, in-lexicon flag and rank,
and a word-level flag (a span of two or more characters whose gold form
is in the lexicon). Input formats are `cscd_tsv` (label, wrong, right),
`pairs_tsv` (wrong, right) and `jsonl`.

Measured on the local private mirror (2027-01-02; output kept local, not
committed): CSCD-NS test gives 2,303 aligned edit spans (2,101 single
change, 2,182 in lexicon, 91 word-level); the LCSTS-IME-2M stride-100
sample gives 17,649 spans (9,094 single change, 12,407 in lexicon, 3,336
word-level). Korean and Japanese task files were not built: no cleared
word-level learner-edit source is on disk for them (KoLLA is
GPL-3.0-or-later, K-NCT has no declared licence, Kor-Native/Kor-Learner
and Lang-8 are not mirrored locally; Lang-8 is research-only).

## Japanese: measured null and licence status

No cleared Japanese real-error dataset is shipped in this slice: JWTD
(Kawahara et al., 2020) and the real-learner line are research-licensed
and the Lang-8 corpus is research-only and private. The existing
measured record stands unchanged: grammar-cjk v11 scores F0.5 0.319 on
JWTD. No new Japanese data or model was added.

## Board rows

The measured homophone candidate rows are recorded in
`suggesters-benchmark` (`results/cjk-homophone.json` and the CJK
candidate lane section of `LEADERBOARD.md`) next to the existing CJK
real-error rows. They are candidate-coverage rows, not F0.5 rows, and
say so.

## Licences and provenance

* Code: BSD-2-Clause.
* Pinyin table: CC-CEDICT pinyin column (CC-BY-SA 4.0), embedded frozen
  with attribution.
* Frequency lists: read at run time from `kotoshu/frequency-list-kelly`;
  not copied into this repository.
* CSCD-NS / LCSTS-IME-2M: private mirror `kotoshu/cscd-ns`; owner
  ruling allows training and shipping weights with attribution; raw
  rows are not published; only aggregate counts are recorded here.
* Korean Wikipedia clean-text excerpt: CC BY-SA 4.0, retrieved
  2027-01-02, attributed in `spec/fixtures/grammar/` and the spec.
