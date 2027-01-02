# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- CJK lane (issue #531):
  - Chinese pinyin/homophone candidate layer
    (`Kotoshu::Cjk::HomophoneCandidates`): generates same-length
    dictionary candidates over one variant-pure frequency list (never
    mixed or converted between `zh-Hans-CN`, `zh-Hant-TW`,
    `zh-Hant-HK`, `zh-Hant`) by replacing one or two characters with
    pinyin homophones at the strict (tone), toneless or fuzzy level
    (z/zh, c/ch, s/sh, n/l, en/eng, in/ing, an/ang, ian/iang,
    uan/uang); ranked by (substitutions, frequency rank); candidate
    generation only, no context scorer. Measured on CSCD-NS test
    (2,303 edited rows) and an LCSTS-IME-2M stride-100 sample (17,649
    edited rows): changed character pairs are homophones at 0.585 /
    0.386 strict, 0.839 / 0.861 toneless and 0.896 / 0.908 fuzzy;
    single-character candidate hit@10 toneless 0.714 / 0.770.
  - Korean spacing rule tier (`Kotoshu::Grammar::KoreanSpacing`,
    original `rules/ko/spacing.yml`): particle, ending, number-and-unit,
    auxiliary-verb and `-(으)ㄹ 수 있다/없다` boundaries, wired into
    `Kotoshu.grammar_check` for `ko`, with spacing-aware dictionary
    lookups (`spacing_aware_lookup?`). Verified on a 122,073-character
    Korean Wikipedia excerpt: 2 findings, both genuine spacing errors
    in the source text, no false positives by inspection.
  - CJK spelling task builder (`eval/cjk/build_cjk_spelling_task.rb`):
    aligned edit spans from real learner/error edits with provenance;
    2,303 records from CSCD-NS test and 17,649 from the LCSTS-IME-2M
    sample (local output only for the private mirror).
  - Docs in `docs/cjk-lane.md`, method and tables in
    `eval/cjk/README.md`; homophone candidate rows in
    `suggesters-benchmark`.
- Post-correction for ASR transcripts and OCR text (issue #529):
  `Kotoshu::Postcorrect` and `kotoshu postcorrect --source asr|ocr
  --language LANG` correct non-word errors with script-aware
  tokenisation, an original OCR confusion table (`rn`/`m`, `0`/`o`,
  `1`/`l`, `5`/`s`, ...), cross-script Latin/Cyrillic/Greek look-alike
  normalisation, dictionary-gated diacritic restoration for `fr`, `de`,
  `es`, `vi`, `tr` and `pl`, the dictionary edit sweep, and
  dictionary-gated token joins and splits. Output is text, JSON or
  SARIF 2.1.0 with per-token edits (character and byte offsets, line,
  column, confidence and up to three alternatives). Only non-word
  tokens are changed: real-word corrections are disabled because no
  calibrated contextual layer is shipped, there is no punctuation
  restoration, and every result states its limits
  (`realWordCorrections: false`). `--vocabulary` protects domain terms.
  Synthetic evaluation fixtures (10 fixtures, 200 items, 150 gold
  edits; seed 20270102) give micro P/R/F1 0.9933 and 0/50 clean
  controls; the method, provenance and natural-text probe are in
  `eval/postcorrect/README.md`, docs in `docs/postcorrect.md`.
- Accept-head sweep tools for grammar-en v0.6.0 (issue #512):
  `scripts/grammar_accept_head_sweep.rb` decodes through the serving path
  with the loaded `AcceptHead` at threshold 0 and records p(accept) per
  sentence; `scripts/grammar_accept_head_eval.py` applies a threshold
  sweep and scores each point with the official M² scorer. Measured on
  the shipped v0.6.0 artifact: the unchanged #459 linear head lifts the
  gate row 0.6082 -> 0.6189 and the serving row 0.6172 -> 0.6238 at
  threshold 0.5 (0.6109 / 0.6200 at the dev-selected 0.25), with paired
  95% intervals excluding zero; the full sweep is in
  `docs/calibration-sweep.md`. Shipped on `kotoshu/grammar-en` v0.6.0:
  `accept_head.json` beside `serving.json` (`min_confidence` 0.8,
  `accept_head` enabled at threshold 0.5); the benchmark harness decodes
  0.0-floor gate rows with `ACCEPT_HEAD=0` (tagger alone), so the gate row
  is unchanged at 0.6082 and the served row is re-measured at 0.6238
  (P 0.7382, R 0.3852, 95% CI [0.6040, 0.6431]).
- N-best rescoring x accept head measurement on grammar-en v0.6.0
  (issue #512): the gem's `correct_nbest` candidates (8,987 at mc 0.0 /
  7,719 at mc 0.8) rescored with distilroberta-base masked-PLL span
  margins and the shipped accept head. Dev-selected on W&I+LOCNESS,
  CoNLL-14 F0.5 reaches 0.6232 on the gate row (+1.50 pt over the frozen
  0.6082; 0.6189 with independent knobs) and 0.6408 on the serving row
  (+1.70 pt over the shipped 0.6238; paired 95% CI [+0.0097, +0.0245]).
  The channel-only `select_nbest` gains +0.18 pt on the gate and is a
  no-op at the serving floor 0.8; the gate target >= 0.65 is not met.
  Not enabled in `serving.json`; sweep, oracles and latency in
  `docs/calibration-sweep.md`.
- Localization QA (issue #525): `Kotoshu::L10n` reads XLIFF 1.2/2.x,
  gettext PO, JSON i18n (flat and nested), ARB, Android XML and Apple
  `.strings`/`.xcstrings` catalogs into segments preserving ids, line
  numbers and states; checks target-language spelling through the
  existing engine (cache-only, per locale), untranslated segments
  (empty, identical to source, or language detection disagreeing with
  the target locale), glossary terms from YAML or CSV (required,
  allowed and banned per locale), placeholder integrity (printf, ICU
  `{name}`, `%s`, `%1$s`, HTML tags), ICU MessageFormat syntax and
  language-specific punctuation (CJK full-width marks, French no-break
  spaces, German quotation marks). Reports as text, JSON keyed by file
  and segment id, or SARIF 2.1.0; `kotoshu l10n check DIR --locale xx`
  follows the CLI exit-code contract (0 clean, 1 findings, 2 usage, 3
  dictionary not set up). Catalog files are never modified; fixture
  catalogs cover every format and a clean catalog yields zero findings.
  Docs in `docs/localization-qa.md`.
- Batched grammar decode and serving-lane bench (issue #517):
  `GectorDecoder#correct_batch` decodes a list of tokenized sentences
  with one padded forward pass per round (`attention_mask` 0 on
  padding; converged sentences drop out) and returns results identical
  to `#correct` in input order, accept head included.
  `scripts/serving_lane_bench.rb` measures decode time, per-sentence
  p50/p95 and peak RSS through the serving path with `BATCH_SIZE` and
  `ORT_THREADS`; measured lanes are in `docs/calibration-sweep.md`.
- English v0.6.0 checkpoint quantization and student measurements
  (issue #517): the reachable v0.6.0 training checkpoint
  (`gec/deberta-en-large-merged/r1s2/final`, which exports to the shipped
  `pieces.json` and identical fp16 logits) gives a weight-only
  outlier-protected int8 artifact of 428,821,955 B (1.970x) at F0.5
  0.6062 gate / 0.6183 serving base, peak RSS 1,045 MB vs 3,256 MB and
  632-656 vs 101-122 ms/sentence; static W8A8 collapses (edit recall
  0.333). A deberta-v3-base student prefix on the v0.6.0 recipe corpus is
  measured at 23.65 steps/s (1 epoch = 2.05 h; the full 6-epoch recipe
  projects to ~12.3 h on one H200): at 160,000 steps (0.92 epoch) the full
  artifact scores gate F0.5 0.5706 and the 32k-piece variant 0.5526 at
  229.1 MB and 79 ms/sentence; neither reaches the 250 MB + 0.65 targets.
  Numbers in `docs/calibration-sweep.md` and
  `models-fasttext-onnx/docs/static-int8-lane.md`.
- Developer workflow (issue #527): `kotoshu check --diff REV[:REV2]`
  and `--staged` read `git diff -U0` hunks and report only errors on
  changed lines while the whole file still feeds the tokenizer;
  `kotoshu check --commit-msg FILE` checks a commit message with git
  comment lines and the scissors section blanked at their original
  offsets, with the opt-in `--commit-conventions` tier (subject length,
  imperative mood, subject period, blank line before the body);
  `kotoshu fix [--dry-run] [--diff] [--grammar] [--format json]`
  applies the top suggestion for non-word misspellings when confidence
  clears 0.55 (derived from suggestion distance and ties; see
  `docs/developer-workflow.md`), skips personal-dictionary words, leaves
  clean text byte-identical, and emits a structured JSON patch with a
  unified diff. `examples/hooks/` holds pre-commit and commit-msg hook
  examples; `action-kotoshu` gains a `diff-only` input;
  `eval/tool_compare.rb` records the kotoshu/typos/codespell
  comparison on the identical corpus.
- Explainable edits for learners (issue #526): `Kotoshu::Explain`
  defines taxonomy v1 (tense, agreement, article, preposition, plural,
  word_form, word_choice, spelling, punctuation, capitalisation, other)
  with a rationale table and maps every GECToR label family
  (`$REPLACE_*`, `$APPEND_*`, `$MERGE_*`, `$DELETE`, transform labels,
  closed-class names) and every shipped rule ID to a class;
  `Kotoshu.explain(text, language:)` / `kotoshu explain TEXT
  [--format json] [--profile]` returns a per-document report with
  counts by class, edits with offsets/before/after, a short "why" per
  class and vocabulary bands from the embedded Kelly tiers (English),
  degrading to rule-based grammar plus spelling when no grammar model
  is cached; the opt-in learner profile stores records as local JSON
  under `~/.config/kotoshu/learner-profile.json` with no upload path.
  See `docs/explainable-edits.md`.
- Plain-language and accessibility tier (issue #530): the original
  `plain` rule pack, selected with `kotoshu check --profile plain` or
  `Kotoshu.grammar_check` / `Kotoshu.grammar_result` (`profile: :plain`),
  covers sentence length, long paragraphs, passive voice (a
  part-of-speech pattern, not a word list), nominalisations, complex
  words outside the top 1,000 frequency band, undefined acronyms, double
  negatives, nested clauses and negative contractions. Every finding
  carries the advisory WCAG 3.1 relation it relates to in `wcag` and its
  rationale; the relation is advisory, not a conformance claim.
  `Kotoshu.readability` and the `readability` block of the plain profile
  report document and per-paragraph scores — Flesch Reading Ease,
  Flesch-Kincaid grade, LIX, Automated Readability Index and Coleman-Liau
  Index — with the formula and language applicability named (syllable
  scores for English only; character-based scores for every language),
  in JSON and SARIF; the reference implementation fixtures live in
  `spec/fixtures/readability-fixtures.json`. Design, formulas and limits
  in `docs/plain-language.md`.
- Standards and legal rule packs (issue #524): named rule tiers selectable
  with `kotoshu check --profile` (or `--rules`, a pack name or comma-
  separated rule ids) and through `Kotoshu.grammar_check` /
  `Kotoshu.grammar_result` (`profile:` / `rules:`): `iso` (ISO/IEC house
  style: shall versus must and will, standard reference forms, unit and
  date style, heading sentence case, defined-term consistency, explicit
  cross-references, heading numbering), `oiml` (OIML SMART writing style:
  agent-stated requirements, complete sentences, no fragments, no coined
  labels, no marketing register, no contractions) and `legal` (shall/may/
  must obligations, defined terms, cross-reference forms, numbered lists
  and headings, no contractions). All rules are original YAML loaded
  through `Kotoshu::Grammar::RuleLoader`; every rule has a stable id, a
  rationale and a bad/good example pair, and `Kotoshu.rule_packs` /
  `Kotoshu.rule_pack(name)` expose the documentation. The JSON output adds
  `profile`, `ruleFindingCount` and `ruleFindings`, SARIF adds results and
  rule descriptors with the rationale, and inline ignore directives accept
  rule ids (`kotoshu:disable-next-line ISO_SHALL_NOT_MUST`).
- AsciiDoc/Metanorma prose checking (issue #524):
  `Kotoshu::Documents::AsciidocDocument` (and `MarkdownDocument` for
  `.md`) tokenize a document into exact source slices, skipping source,
  listing, literal and passthrough blocks, attribute entries, comments and
  inline code; findings carry source offsets, line and column. The
  `Kotoshu::Tasks::MetanormaTask` / `RuleTask` Rake hook runs a pack over
  AsciiDoc sources without a spelling dictionary and fails the build on
  error-severity findings. Design and rule reference in
  `docs/rule-packs.md`.
- Local personalization learner (issue #532): an opt-in local learner over
  the user's own decisions — suggestions accepted in `kotoshu check
  --interactive` and words added to `personal.dic` / `kotoshu personal
  add`. `Kotoshu::Personalization` stores accepted `(typo -> correction)`
  pairs and learned words as versioned JSON at
  `~/.config/kotoshu/personalization.json` (override
  `KOTOSHU_PERSONALIZATION_PATH`), decays weights with a 30-day half-life,
  and reranks the generated slate for the typed word (accepted corrections
  lead or are re-inserted; learned words are boosted). Off by default
  (`KOTOSHU_PERSONALIZATION` / `Configuration#personalization`): when
  disabled suggestions are a byte-identical passthrough and nothing is
  recorded or written; no signal leaves the machine. `kotoshu personal
  status` and `kotoshu personal reset` inspect and clear the local data;
  `scripts/bench_personalization.rb` measures the synthetic user-edit-log
  effect. On the first 200 pairs of each public English split (HF Jobs
  `cpu-performance`) one simulated acceptance moved top-1 from 95.5% to
  100% (nonword) and 26.5% to 29.5% (realword), fixing 9/9 and 6/6
  rerankable top-1 misses with no pair worsened; adding a personal word
  moved its in-slate candidates to top-1 (8/8 nonword, 4/4 realword).
  See `docs/personalization.md`.
- Metaphone-class phonetic encoder (issue #532):
  `Kotoshu::Algorithms::Metaphone` is an original implementation of
  Philips' 1990 English Metaphone rules plus a German adaptation
  (umlaut/sharp-s folding, devoicing, SCH/CH, PH/TH, W/V), with unit tests
  against reference pairs. It is selectable as the phonetic strategy key
  with `KOTOSHU_PHONETIC_ALGORITHM=metaphone` (default stays `soundex`);
  the per-language code table is built lazily on the dictionary sweep
  index (`Suggestions::SweepIndex#each_with_metaphone`). Measured on the
  first 1,000 pairs of each public English split the switch left
  top-1/3/5 identical (0.901/0.953/0.960 nonword, 0.143/0.161/0.166
  realword for both keys), so it stays off by default.
- Model Context Protocol server over stdio (issue #520):
  `Kotoshu::Mcp::Server` serves newline-delimited JSON-RPC 2.0 on
  stdin/stdout with four read-only tools — `check_text` (spelling with
  offsets and ranked suggestions; `code: true` for identifiers),
  `suggest_word`, `grammar_correct` (the cached neural model, returning
  `corrected` and character-offset `edits`) and `detect_language` — plus
  the resources `kotoshu://languages` and `kotoshu://grammar/cache`.
  Available as the `kotoshu-mcp` executable and `kotoshu mcp`; every
  tool reads only the gem cache (no network, no implicit downloads).
- Sentence-level edit-acceptance head in `GectorDecoder#correct`
  (issues #459, #477): `Kotoshu::Grammar::AcceptHead` is a linear
  logistic model over a 59-feature trace of the decode (confidence,
  keep-confidence and top-2 gap statistics, edit-kind mix, edit
  counts, unigram log-frequency of the before/after tokens,
  capitalization, sentence length). Weights ship next to
  `serving.json` as `accept_head.json` and are enabled through
  `"accept_head": {"enabled": true, "threshold": 0.25}` in
  `serving.json`; `Tagger.from_dir` loads them onto
  `Tagger#accept_head`, `GectorDecoder` defers to the artifact when no
  explicit `accept_head:` is passed (`false` disables, an `AcceptHead`
  instance wins), and a rejected sentence reverts to its source tokens.
  On CoNLL-14 (ROUNDS=4, MIN_CONFIDENCE=0.3) the artifact's linear head
  at threshold 0.25 lifts F0.5 from 0.5884 to 0.6029 (P 0.6641,
  R 0.4405) at under 0.3 ms/sentence; defaults are unchanged when no
  head is configured, and a parity spec replays the #459 feature
  vectors, probabilities and decisions.
- Channel-only n-best rescoring in the decoder (issues #460, #477):
  `GectorDecoder#select_nbest` scores each `#correct_nbest` candidate
  as `delta_channel` (or `delta_channel + alpha * scorer margin` when a
  scorer callable is injected, the hook for the masked-LM path) and
  picks the highest, ties keeping the baseline; `#rescore_nbest` runs
  `#correct_nbest` and returns the selected candidate as `:corrected` /
  `:selected`. `#correct_nbest` is unchanged.
- The English synthetic rule pack (issues #444, #483): `factory/corrupt.py`
  gained a deterministic count mode (`--count NAME=N`,
  `--counts-from-registry`) where each rule class in
  `factory/registry/en-rules.yaml` gets an exact number of pairs over the
  clean base corpus, plus seven rule kinds (`verb_s`, `verb_tense`,
  `verb_form`, `case_toggle`, `det_number`, `word_dup`, `insert_word`)
  mapped to the CoNLL-14 error types the tagger misses. Count mode runs a
  clean-sentence gate and excludes the official benchmark (exact or
  token-Jaccard match against the CoNLL-14 sources and M2 file) and the
  frozen real-word eval (context sentences and clean lines);
  `--gector-out` writes the GECToR rows with the label-density figures.
- `factory/synth_ab_build.py`: builds the training corpus of a per-rule
  A/B arm from the `synth:` block of its registry (a seeded base sample,
  optional control rows and one rule pack), and
  `factory/m2_type_attribution.py`: per-error-type recall of a decode
  against the official CoNLL-14 M2 annotations through the official
  scorer's own edit matching. Design in `docs/synthetic-rule-pack.md`.
- Per-label serving thresholds in `serving.json` (`label_thresholds`,
  alongside `min_confidence`): `GectorDecoder` defers to the artifact's
  per-label thresholds when the caller does not pass them explicitly;
  explicit caller values win and unlisted labels fall back to
  `min_confidence` (#462).
- The `calibrate` factory stage (`factory/run.py calibrate <lang>`,
  `factory/calibrate_job.py`): decodes a held-out slice over a grid of
  `MIN_CONFIDENCE` values through the Ruby serving path on an HF Job,
  scores each point with the gate scorer (official M² for en,
  `gold_score` otherwise), and records the sweep table
  (`calibration.json`) with the chosen operating point (max F0.5,
  tie-break higher precision) and its `serving.json` (#462). `--seg zh`
  word-segments Chinese slices 1:1 before decoding (as the eval stage
  does), comma-separated `--slice` values aggregate multi-slice sweeps
  (zh-Hans + zh-Hant) weighted by sentence count, and `--model-repo` /
  `--upload-repo` / `--upload-type model` calibrate weights held in a
  private model repo (ur). The full per-language table is in
  `docs/calibration-sweep.md`.
- Code-aware checking: `Kotoshu.check(text, code: true)`,
  `Kotoshu.check_file(path, code: true)` and `kotoshu check --code`
  split source-code identifiers into their word parts
  (`Language::Tokenizer::CodeTokenizer`: camelCase and PascalCase
  boundaries, acronym runs, underscores in every case style,
  letter/digit boundaries) and check each part at its own source
  offset, so a misspelling inside `helloWroldWorld` or `wrold_hello`
  is reported as `Wrold` / `wrold` where it sits. Prose in comments
  and string literals is covered by the same walk; digits, single
  letters, letter runs glued to digits (`utf8`, `sha256`), short
  all-caps acronyms, hex literals, hash-like runs, language keywords
  and URL/email contents are skipped.
- Ractor support: the public API (`Kotoshu.correct?`, `.suggest`,
  `.check`, `grammar_check`, `detect_language`, the language and
  dictionary registries, the native engine) runs from non-main Ractors.
  Per-Ractor caches live in `Kotoshu::RactorLocal` storage
  (`Ractor.current`), static tables are shareable (deep-frozen), the
  native extension declares `rb_ext_ractor_safe(true)`, and
  `Kotoshu::UnicodeNormalization` stands in for
  `String#unicode_normalize` (not Ractor-safe on Ruby 4.0) at its seven
  call sites. Ractor support needs lutaml >= 0.12.26.
- `scripts/license_16e_pos.py`: the Clause 16(e) extraction and
  memorization gate for the Urdu POS tagger package (output-alphabet,
  membership-inference, extraction-surface and WordNet-leakage tests;
  aggregate metrics only).
- `Kotoshu::LutamlCompat`: on Ruby 4.1 with a prebuilt lutaml release
  before 0.12.48, kotoshu keeps lutaml on its pure-Ruby KV lane
  (`Lutaml::Model::Config.native_kv_lane = :ruby`). Those lutaml gems
  carry a Ruby 4.1 slice built against 4.1.0-preview1 (ABI 5), which the
  4.1.0 final runtime loads with no ABI gate and then segfaults in
  `register_plan`; the Ruby lane returns before the extension is probed,
  so the slice never loads. A source-built lutaml and lutaml >= 0.12.48
  keep the `:auto` default, and a lane the host chose explicitly is left
  alone (#405). The rake matrix now runs its Ruby 4.1 legs as required.
- The cross-build Gemfile resolves lutaml to a local placeholder gem
  while `RUBY_CC_VERSION` is set: inside the rb-sys-dock, the host Ruby
  4.1.0-preview1 cannot install the lutaml 0.12.48 platform gems (capped
  below 4.1.dev), so the resolver builds the lutaml source gem under the
  cross target and rb-sys refuses for every platform but the host's own.
  The cross build never loads lutaml. The 1.0.16 release therefore built
  only x86_64-linux and x86_64-linux-musl; 1.0.17 restored the full
  12-artifact set with a 0.12.47 dock pin, and the placeholder keeps the
  dock buildable under the 0.12.48 floor.
- Precompiled Ruby 4.1 slice for x86_64-linux, aarch64-linux, arm64-darwin
  and x86_64-darwin (#405): rake-compiler-dock 1.13.0 ships Ruby 4.1.0
  final images without a Rust toolchain, and the rbsys images that add the
  Rust layer still carry 4.1.0-preview1 (ABI 5). The slice is therefore
  compiled natively on the final Ruby (ubuntu-22.04, ubuntu-22.04-arm,
  macos-15, macos-15-intel; the darwin builds pin the 11.0 deployment
  target, the Linux hosts match the dock image base) and merged into the
  cross-built platform gem as `lib/kotoshu/4.1/kotoshu_native.<dlext>` by
  `scripts/merge_ruby_slice.rb`. Those four platform gems declare Ruby
  >= 3.1 and < 4.2.dev, and the Ruby 4.1 smoke legs prove the 4.1 slice is
  the one that loads. musl, arm-linux and both mingw-ucrt gems keep the
  cap below 4.1 until the rbsys images carry 4.1.0 final; a Ruby 4.1
  install there builds the extension from source. The release verify job
  asserts the RubyGems ruby_version bounds of the sliced gems.

### Changed
- The native extension upgrades `magnus` from 0.9.0 to 0.9.5 (with
  `magnus-macros` 0.9.1). 0.9.5 carries `rb_len_t`, the 64-bit length
  type Ruby 4.1 introduced on 64-bit Windows, so the two mingw-ucrt
  platform gems now ship the Ruby 4.1 slice too (`>= 3.1, < 4.2.dev`;
  aarch64-mingw-ucrt `>= 3.4, < 4.2.dev`): all ten native platform gems
  admit Ruby 4.1, and the release verify job's 4.1 coverage guard
  covers every one of them. 0.9.3 also keeps `$!` intact when Rust
  rescues a Ruby exception (Ruby bug #22240).
- The `lutaml` runtime dependency is floored at `~> 0.12.48`: earlier
  0.12.x releases carry a Ruby 4.1 platform slice built against
  4.1.0-preview1 (ABI 5), and 0.12.48 is the first release without it
  (its platform gems cap below 4.1.dev, so a Ruby 4.1 install builds
  lutaml and the kotoshu extension from source). The
  `Kotoshu::LutamlCompat` lane guard stays for existing locks on earlier
  releases (#405).
- `Kotoshu::Native::LidModel#detect` returns the typed
  `Kotoshu::Language::Detection` (`code`, `score`) instead of a
  String-keyed Hash; `Kotoshu::Language::LidDetector.detect` returns the
  native result directly (#397).
- JSON parsing and generation go through `Yeptris::JSON` (the new
  `yeptris` runtime dependency) instead of the `json` gem:
  `Yeptris::JSON.load` for parsing, `Yeptris::JSON.dump` for compact
  and `pretty: true` output, `Yeptris::JSON::ParseError` for parse
  failures.
- The cross-built platform gems no longer carry the preview1-built Ruby
  4.1 slice (#405): the 1.0.14 slice was built against 4.1.0-preview1
  (ABI 5) while 4.1.0 final declares ABI 8, and a release Ruby loads it
  with no ABI gate. x86_64-linux, aarch64-linux, arm64-darwin and
  x86_64-darwin instead ship a natively compiled 4.1 slice; the other
  platform gems cap below 4.1 and a Ruby 4.1 install there builds the
  extension from source through the rb-sys stable-API fallback.

### Fixed
- `lib/kotoshu/grammar/spm_bpe.rb` and `lib/kotoshu/grammar/zh_segmenter.rb`
  were missing from the repository and from the released gem although
  `lib/kotoshu/grammar.rb` autoloads both constants: loading a deberta
  SPM-layout grammar artifact through `Kotoshu::Grammar::Tagger.from_dir`
  raised `LoadError: cannot load such file -- kotoshu/grammar/spm_bpe`.
  Both tokenizers, their specs and the zh segmentation fixture are now
  tracked, and a guard spec asserts every `autoload` target under `lib/`
  resolves to a file (#467).
- `GectorDecoder` computes the softmax row maximum once per word instead
  of once per label (`detect_with_confidence` rescanned the 5,000-label
  row for every element, quadratic in the label count): the greedy decode
  on the CoNLL-14 set drops from about 6.9 s to about 0.18 s per sentence
  with identical output (#468).
- `ZhSegmenter` interpolated its Han regexp inside a character class
  (`[^\s#{HAN}]+`), which inserted regex syntax as class characters and
  dropped Latin capitals and lower-case a-m/x from the token stream; the
  run pattern is now literal and a spec pins mixed-text segmentation (#489).

### Documentation
- README: the Urdu POS tagger's model pointer (`KOTOSHU_UR_POS_MODEL`,
  published at huggingface.co/kotoshu/pos-ur); the acknowledgments scope
  the Wiktionary-derived `ur` spelling dictionary out of the CLE-derived
  list.

### Engine notes (real-word detection arc — documentation only)

The gem's detection surface is still vocabulary membership everywhere
(`SemanticAnalyzer#analyze` keeps `next if valid_word?`); an in-vocab
word is never questioned. Real-word errors (en "I want to each rice",
zh homophone selections) are invisible, and every model we ship only
ranks corrections for words already flagged as non-words. That is
the open product gap the arc addresses; the work lives in the
sibling models repo:

- Plan 15: Phase-0 evidence (`models-fasttext-onnx/docs/
  realword-detection-design.md`) — extraction + confusion-table v1
  with the Damerau-Levenshtein identity-variant fix; frozen probes
  (`eval/realword/en.probe.{cosine,freq,skipgram}.json`); the
  `cc.*.300` output matrices are zero so the fastText conditional
  scorer must be TRAINED.
- Plan 16: Phase-1 bigram rung — confusion table v2 (coverage
  15.6% → 62.2%) PASSED, the en ctx-LM over one Wikipedia shard
  (94.3M tokens) FAILED the gate (argmax capability 65.5% but
  clean / error margin distributions overlap; four aggregation
  variants tested, none separates). The gate stands unweakened.
- Plan 146 (this repo): analyzer detection branch + opt-in API —
  PROPOSED, blocked on plan 17 (neural context scorer, owner-gated).
- Plan 17: the neural rung — small LM per language (or one
  multilingual model, first owner fork), same Wikipedia shards,
  same frozen harness, same unweakened gate.

Documentation only; no code change here until the gate passes
upstream.

## [1.0.11] — 2026-12-03

Versions 1.0.9 and 1.0.10 were withdrawn from RubyGems on 2026-12-03:
each shipped `lib/kotoshu/grammar/data/ur_pos_sample_lexicon.json`, a
word-to-tag list derived from licensed material that the license does
not allow us to distribute. The file no longer exists in the
repository's history, and 1.0.11 replaces both versions. Nothing else
in those releases changes.

### Added
- `UrPosTagger` gains a model backend: a model directory in the
  grammar-tagger layout (ONNX graph, `labels.json`, SPM assets) served
  through `Grammar::Tagger` answers every covered word, and the stable
  closed classes answer the rest. The directory resolves only through
  the explicit `KOTOSHU_UR_POS_MODEL` opt-in - no implicit download.
  `PosTagger` and `Checker` thread `ur_model_dir` / `ur_lexicon` through.
- The Urdu tagset grows from 32 to the 36 tags the annotation attests -
  FR (fraction), QM (multiplicative), FF (foreign fragment), PRE
  (preposition) - and `REDUCED` maps all of them.
- `NOTICE` and the README acknowledgments carry the attribution the
  CLE license requires for the tagset, the rules and the models.
- `scripts/train_pos_cle.py` trains the tagger on Hugging Face Jobs;
  `scripts/eval_pos_serving.rb` scores the shipped artifact through the
  gem's serving path and prints aggregate metrics only.

### Removed
- `lib/kotoshu/grammar/data/ur_pos_sample_lexicon.json` (854 word-to-tag
  entries derived from licensed material) and its spec; see the note
  above.

## [1.0.10] — 2026-12-02

Withdrawn from RubyGems on 2026-12-03; see 1.0.11.

### Added
- Serbian starter rule set: 15 original rules (Latin-script accent
  omissions such as možda, uspešno, vežba).
- The registry carries the deberta-cjk-v13 lane (the diluted-mix rung on
  the verified v11 mix).

### Changed
- The native extension pins kotoshu-rs 0.4.0 (the rules engine port and
  noisy-channel ranking); the native surface follows the enhanced score,
  asserted against the Ruby engine on the `hlelo` slate, and the
  embedded-index vector is asserted.
- The README status points at the current release and the CI badge at
  `rake.yml`.

### Fixed
- The German `DE_INTERRESANT` rule's examples use its exact listed form;
  the rule self-check spec failed once rules moved to exact-form pairs.

## [1.0.9] — 2026-11-29

Withdrawn from RubyGems on 2026-12-03; see 1.0.11.

### Added
- The grammar engine's loaders and rule DSL: a strict LanguageTool-XML
  loader (on moxml and leptris), `PatternRule`, and the recursive
  matcher; POS-keyed rules over a Universal tagset module (UD v2, 17
  tags); rule sets for fourteen languages in all (en, de, el, es, fr, it,
  ko, nl, pl, pt, ru, tr, uk, ur - the German lane with its orthography
  extension) - original rules only.
- Urdu language support: the language module, the CRULP keyboard layout,
  the CLE Urdu tagset module (the 32-tag spec) and the `UrPosTagger`
  skeleton. The sample-derived lexicon it shipped with was withdrawn in
  1.0.11.
- Noisy-channel suggestion ranking (channel op-class, band merge,
  morphological sweep); hunspell-inflected expansion recovers 605 rules
  (49.7% to 60.6%); repetition fan-out for ranged tokens (#204).
- Per-model serving calibration through `serving.json`
  (`Tagger.load_serving_config`; `GectorDecoder` defers to it); the exact
  `SpmBpe` port for pruned mdeberta artifacts (charsmap + NFC,
  metaspace, character-level Viterbi) and the pruned-artifact decode
  path.
- Training and packaging tooling under `scripts/` for the grammar
  campaign: the preemption-resilient trainer, the fp16-cast and pruned
  exports with parity gates, the registry lanes and the teacher
  dispatch.

### Changed
- The `rubyzip` constraint relaxes to `>= 2.3, < 4`, so Bundler resolves
  rubyzip 3 alongside kotoshu; the zip spec uses the OutputStream API
  present in both majors.
- The morphology table grows from 18 to 71 irregular verbs (for example
  seeked suggests sought).
- The release workflow bumps and tags on a release branch under the
  kotoshu-ci identity (main is protected).

### Fixed
- The typo-matrix cache resolve falls back to the primary URL when the
  registry mirror is null.
- The decoder applies edits right-to-left with a confidence floor; the
  scorer and the factory gates are hardened.
- yard: the malformed RBS signature on `DirectoryCheck#initialize`.

## [1.0.8] — 2026-09-29

### Added
- Cross-script retrieval through romanization sidecars: an ASCII-only
  query on a non-Latin language (today Arabic) unions the exact key's
  bucket and its single-deletion neighborhood into the candidate sweep,
  ranked by key match then frequency; native-script input is untouched,
  and languages without a sidecar are inert.

## [1.0.7] — 2026-09-29

### Added
- SymSpell-first, language-aware suggestion ranking: true-distance
  Damerau ranking with the double-letter pattern over published
  frequency lists; SymSpell's frequency ranking leads the composite
  merge, and an explicitly passed SymSpell dictionary stays
  authoritative.
- Diacritic-fold candidate matching in ranking, scoped to its
  sanctioned languages (fold-equal ranking).
- Pinyin confusion-set ranking (S4 v1) and plain-text wordlist spelling
  for the CJK languages (zh-Hans-CN, zh-Hant, zh-Hant-TW, ja).
- Frequency lists indexed for the fleet waves: es, fr, pt (C8); nl, pl
  (wave 2); the CJK set; vi, ko and zh-Hant-HK staged.
- The Checks framework: spelling is check #1 of N (plan 148).

### Changed
- magnus 0.8 to 0.9 in the native extension.
- Ranked mode drops tail rows that echo a primary word.
- The frequency lookup cascade, the ranked-lead gate and the tokenizer
  offset fix; deterministic composite-ranking specs (the prefix property,
  no hash-seed flakes).

### Fixed
- Vocalized input suggests again (vowelless-script marks are
  normalized).
- Variant frequency lists resolve by exact code; only the dictionary
  folds.
- Vietnamese ranks on raw strings (the dấu fold inverted tone ranking).
- The ru demo's acc/gen entry was one key twice (#216).

## [1.0.6] — 2026-09-15

### Added
- The full walkthrough directory under `examples/` runs, and is
  committed (#214).
- A prebuilt matrix states its tier pairing: the registry entry carries
  `paired_vocab_sha256`, the cache records it, and a matrix that does
  not pair with the tier being armed is rejected so the engine derives
  instead of answering wrong slates (plan 142).

### Fixed
- Readers are TTL-free (plan 140): `resolve` and `setup?` treat
  present, checksummed bytes as set up - a cache whose metadata
  predates `cached_at` bookkeeping resolves instead of raising
  `ResourceNotSetupError`, and expiry only drives the setup refresh.
- `check_file`/`check_directory` raise `InputFileNotFoundError` for a
  missing input path instead of the misleading
  `DictionaryNotFoundError` (plan 141).
- The parallel-checker property spec no longer flakes: its `Tempfile`
  objects outlive the example, so GC finalization cannot unlink the
  input files mid-run.
- `NgramSuggest` no longer crashes when root scores tie across mixed
  dictionary entry shapes (`comparison of Array with Array` on the
  spylls fixtures); the top-roots trim sorts by score only (#215).
- No dead URL leaves the library (plan 145): `model_url`'s defensive
  else built a URL that 404'd twice over and now raises honestly; the
  deprecated `dictionaries_url` default and the plain-text docstring
  example point at `v1`.

### Changed
- `kotoshu setup --list` and `Kotoshu.languages_setup` union every
  cache - a model/typo-only setup is no longer invisible (plan 141).
- The release verify job retries on an EMPTY RubyGems API payload
  (the API lags brand-new versions; curl exits 0 on the degraded
  list) (#206).
- The native-suite CI leg arms the typo engine both ways and asserts
  the path (`:derived`, `:matrix`) on every PR.
- `Dictionaries::Catalog` fetches from the `v1` branch - every catalog
  download URL 404'd against `main` (plan 144).
- Bounded `timeout-minutes` on the hang-prone CI jobs and
  `write_timeout` on both Net::HTTP sites (plan 143).
- `sig/kotoshu.rbs` parses (it never did) and declares the typo layer,
  the resource predicates, and the input-file error (plan 144).


## [1.0.5] — 2026-09-14


### Fixed
- The 1.0.4 platform gems compiled an 18-revisions-stale kotoshu-rs
  pin and shipped without the typo native surface
  (`Kotoshu::Native::TypoModel` undefined, `Typo::Engine.for` always
  nil). The ext now pins current kotoshu-rs, and the release verify
  job installs the shipped gem and asserts the native surface
  (`TypoModel`/`TypoTier`/`TypoEngine` + the `TypoEngine.matrix`
  binding) before a cut is called complete.

## [1.0.4] — 2026-09-14


### Added
- Prebuilt typo matrices (plans 135-139): `setup LANG --typo`
  downloads the registry-served KTM1 artifact and arming is a load
  (~0.5 s) instead of a 25-45 s derivation; already-satisfied setups
  backfill the matrix; `Typo::Engine#armed_via` records the path;
  `setup?` accepts `:typo_matrix`; `setup --list` prints per-resource
  detail; a weekly workflow fails loudly when the ext's kotoshu-rs pin
  drifts behind main; the README documents the layer.


## [1.0.3] — 2026-09-14


### Added
- `kotoshu setup LANG --typo` fetches the typo-retrieval layer
  (plan 131): the 0.481 MB character bi-encoder retrieves a top-20
  vocabulary slate that the full tier rescores exactly, opt-in via
  `KOTOSHU_TYPO_RETRIEVAL`.
- Plan 134: the typo index builds eagerly with the Ruby GVL released;
  CI gains a native-suite leg (compiles the ext, full suite) and a
  release verify job; a weekly SLOW_TESTS perf job.

### Fixed
- Strict typo setup reports through the typed error, and typo setup
  degrades on any transport error (Windows surfaces closed ports as
  raw `Errno` classes).


## [1.0.2] — 2026-09-12


### Added
- Native platform gems (plan 133): per-runner builds for
  x86_64/aarch64 Linux, arm64/x86_64 macOS, and Windows MinGW; the
  backend default moves ruby -> auto (native engages when the
  extension loads); toolchain-free installs verified end to end.

### Fixed
- Release builds the platform gems from the release TAG (a race
  shipped them one version behind); Windows bindgen sources MinGW
  headers from the RubyInstaller devkit; the retired macos-13 runner
  is replaced by macos-15-intel.


## [1.0.1] — 2026-09-11


### Added
- The frozen Kelly English tiers ship inside the gem: suggestions are
  deterministic without a frequency cache (empty-cache conformance
  2630/0/0). The Jekyll generator skips the suggestion sweep for
  baseline-covered occurrences.


## [1.0.0] — 2026-09-10


### Fixed
- Suggestion ranking no longer depends on frequency-cache age
  (plan 117): present-but-expired cache bytes stay usable - TTL is a
  refresh signal for setup, never a dataset switch.


## [0.11.1] — 2026-09-10


### Fixed
- CLI `baseline init` works on real repositories: directory/glob
  targets expand, no-match targets refuse with an exit code instead of
  silently skipping, the personal dictionary is never consulted
  (machine-independent baselines), and `.scrub` invalid bytes do not
  crash the tokenizer.

### Performance
- Baseline-covered occurrences skip the suggestion sweep - the
  reference repository's gate drops from 13m+ to 13.7 s.


## [0.11.0] — 2026-09-07


### Added
- **Korean and Nepali full-feature modules** (plan 108) - the last
  big-population languages without modules move from the plan 107
  basic tier to full feature. `ko` ships the Hangul tokenizer
  (an eojeol is a run of Hangul syllables U+AC00-D7A3 plus bare jamo
  U+1100-11FF/U+3130-318F that escaped IME composition) and the
  Dubeolsik keyboard grid keyed on jamo per the KS X 5002 standard 2-set
  layout, so typo proximity lands on the unit vowel mergers and
  fortis/lenis confusions operate on. `ne` ships the Devanagari
  tokenizer (matras U+093E-094C, the virama U+094D and vowel signs
  stay attached to the base consonant; the danda and Devanagari
  digits are separators) and the Devanagari InScript grid (the Indian
  national standard, mirrored from the models repo eval harness and
  drift-checked against it; the Nepali Traditional Romanized layout
  is more common on the ground but is not a documented standard).
  Both dictionaries were already staged, so `kotoshu setup ko ne`
  serves them; full-feature languages grow 33 to 35.
- **Basic support for every staged dictionary language** (plan 107) -
  `kotoshu setup` now serves all 95 languages staged in the
  kotoshu/dictionaries manifest, not just the ones with gem modules.
  `LanguageCache::AVAILABLE_LANGUAGES` derives from a vendored
  snapshot of the manifest (Cache::StagedLanguages, refreshed by
  `rake kotoshu:staged_languages:sync`), keeping the hot path
  network-free. Languages without a module run on the basic tier:
  script classification (Language::Script) picks the tokenizer whose
  word regex drives check/suggest word extraction (shared Latin /
  Cyrillic / Greek tokenizers plus a generic regex tokenizer for
  Arabic, Hebrew, Armenian, Georgian, Devanagari and Hangul), and the
  keyboard registry falls back to the script's standard grid (JCUKEN
  for Cyrillic, Arabic 101, Hebrew SI-1452, QWERTY otherwise) instead
  of QWERTY for everything. Two documented tiers: full feature =
  module (registered keyboard + verified specimens,
  `LanguageCache.full_feature_languages`), basic = manifest-present.
  `nn` (Norwegian Nynorsk) is wired as a full-feature module while
  here - dictionary and model are both staged. Modules keep winning
  over the fallbacks; the 32 existing modules behave identically
  (conformance vectors untouched).
### Changed
- Accidental public surface privatized ahead of 1.0 (plan 109).


## [0.10.0] — 2026-09-07


### Added
- **Personal dictionary in the check path** (plan 105) -
  `Spellchecker#check` (and therefore `Kotoshu.check`,
  `Kotoshu.check_file`, and `kotoshu check`) no longer flags words
  present in the user personal dictionary
  (~/.config/kotoshu/personal.dic, KOTOSHU_PERSONAL_DIC override),
  matching the semantics the LSP already applies to diagnostics:
  case-insensitive, filtered at result assembly without suppression
  metadata, words still counted, and `suggest`/`correct?` untouched so
  personal words stay spellcheckable. The dictionary is loaded once
  per process (no hot reload; the LSP keeps its mtime-based reload).
  Opt out with `Kotoshu.configure { |c| c.personal_dictionary = false }`
  / KOTOSHU_PERSONAL_DICTIONARY=false / `kotoshu check --no-personal`.
- **Native language detection** (plan 106) - `Kotoshu.detect_language(text)`
  now returns a `Kotoshu::Language::Detection` (`code` + `score`) scored by
  the Rust extension over the `kotoshu://models/lid/lid-176` registry
  artifact pair (the ONNX-converted lid.176 model, 176 languages,
  bit-faithful to the fastText bindings - parity 55/55 against the frozen
  corpus shared with kotoshu-rs). Fetch the pair once with
  `Kotoshu.setup_lid` (registry-resolved, sha-verified, cached under
  `models-cache/lid/`); detect resolves cache-only and never downloads.
  The 7-language `Language::Detector` heuristic stays the fallback when
  the extension is absent, the model is not set up, or
  `KOTOSHU_BACKEND=ruby` opts out - so pure-Ruby installs are unaffected
  (no new gemspec dependency, no onnxruntime). The magnus shim
  (ext/kotoshu_native) gains `Kotoshu::Native::LidModel.load` +
  `#detect` behind the kotoshu-rs `model` feature; the workspace
  Cargo.lock moves to the kotoshu-rs revision carrying the reader.
  `Kotoshu.detect_language_with_confidence` keeps its `[code, score]`
  shape and now routes through the same engine.

## [0.9.3] — 2026-09-07


### Added
- **Full-feature language batch 3** (plan 100) - twelve languages gain the
  downloadable spelling dictionary, a keyboard layout, and a gem module:
  `ar` `id` `fa` `he` `bg` `sr` `hr` `sk` `sl` `lt` `lv` `et` (the RTL
  ar/fa/he modules are promoted from tokenizer-only wiring; the other nine
  are new thin modules - id hr sl sk et lt lv on `LatinBase`, bg sr with
  the Cyrillic tokenizer). Six national key grids join the layout registry
  (Arabic 101, Persian standard ISIRI 9147, Hebrew SI-1452, Bulgarian BDS,
  Serbian Cyrillic, and the shared Croatian/Slovenian QWERTZ), all mirrored
  from the models repo eval harness and drift-checked against it; five new
  Latin family members (Indonesian Slovak Estonian Lithuanian Latvian)
  type on the US QWERTY grid like the eval model. Bulgarian and Serbian
  register ahead of JCUKEN so their Cyrillic grids win the lookup. The
  eval-grid drift fixture now covers all nine national grids. Specimen
  misspelling -> correction pairs for every language are engine-verified
  against the staged dictionaries in a `:network` spec.

## [0.9.2] — 2026-09-07


### Performance
- The dictionary is indexed once and suggestion sweeps touch only the
  relevant slices (en average 1472 -> 661 ms; short words 6.2x).


## [0.9.1] — 2026-09-07


### Fixed
- **Suggestion candidate sweep missed transpositions, substitutions, and
  dictionary forms** - `EditDistanceStrategy` only scored raw dictionary
  stems, so valid dictionary forms could never be suggested no matter how
  close: an adjacent transposition paired with a case difference ("Teh" ->
  "The") was charged as two operations, and affixed forms ("definately" ->
  "definitely", a stem + `-ly` suffix never present as a stem) were absent
  from the candidate set entirely. The strategy now also sweeps the
  distance-1 edits of the misspelling itself - adjacent transposition
  (restricted Damerau operation, cost 1), substitution and insertion over
  the dictionary TRY string, and deletion - validating each against the
  full affix-aware dictionary lookup, and case-variant duplicates of the
  same word are deduplicated keeping the best-scoring form. The phonetic
  and keyboard-proximity strategies now measure candidates with
  `Algorithms::EditDistance` (Damerau-Levenshtein; previously each carried
  a private plain-Levenshtein copy charging transpositions 2), and the
  keyboard variant generator enumerates adjacent transpositions as a
  single edit. `Dictionary::Base#try_string` / `Dictionary::Hunspell#try_string`
  expose the Hunspell TRY directive for the sweep alphabet. Conformance
  suggest vectors regenerated (84 of 1315 rows improved - affixed, compound,
  and correctly-cased forms now appear; all 1315 correct vectors unchanged).
### Performance
- Indexed suggestion sweep with an n-gram pre-gate: pure-Ruby
  full-en_US suggests drop from 20.6-140.2 s to 0.59-0.87 s.


## [0.9.0] — 2026-09-06


### Fixed
- **Dictionary mutation correctness** (from suleman-uzair, PR rescue of #93) -
  `remove_word` deleted the wrong word after any prior removal because the
  word set stored array indices that went stale; `Custom`, `PlainText`, and
  `UnixWords` now track membership (word => true) and remove by value, so
  every copy of a duplicate word is gone and `words` / `include?` stay
  consistent across interleaved add/remove sequences. `PlainText#add_word` /
  `#remove_word` now also keep the length-bucketed index in sync, so
  `find_by_length_range` (the edit-distance candidate filter) reflects
  post-construction mutations instead of returning stale buckets.
- **Edit-distance threshold on empty strings** (from suleman-uzair, PR rescue
  of #93) - `Algorithms::EditDistance.distance_with_threshold` returned the
  other string's length for empty inputs even when that exceeded the
  threshold; the length pre-filter now runs before the empty-string
  shortcuts, so the nil-above-threshold contract holds for empty strings.
- **Offline mode enforcement and cache-only suggestion hot path** (from
  suleman-uzair, PR rescue of #93) - `Kotoshu::Configuration.offline` /
  `KOTOSHU_OFFLINE=1` previously did not stop downloads. Every cache
  download path now refuses in offline mode (`BaseCache#download` and the
  `download_url` / `download_file` transports raise
  `ResourceNotCachedError`; `Integrity::NetHTTP.get` refuses before opening
  a connection; `LanguageCache#download_spelling` / `#download_grammar`
  raise). The resolve paths (`ResourceManager`, `FrequencyProvider`) read
  via the public cache-only `load_cached` instead of the download-on-miss
  `get`, so the suggestion hot path never triggers a download.
  `Configuration.default` no longer re-applies `DEFAULTS` as explicit
  settings, which clobbered every `KOTOSHU_*` ENV-derived value including
  `KOTOSHU_OFFLINE`. `kotoshu cache download` surfaces offline and
  integrity failures as `ResourceUnavailable` instead of a stack trace.
- **Kelly frequency loader dead branch** (from suleman-uzair, PR rescue of
  #93) - `CommonWordsLoader.load_from_frequency_file` kept a legacy
  array-format branch that crashed on its own probe and had no producer;
  it now parses the Kelly shape only and degrades unknown shapes to empty
  tiers.
### Added
- **Norwegian Bokmal module with no alias** - `nb` from cc.no with
  Bokmal provenance; `no` resolves to it; models registry v1.3.0.


## [0.8.0] — 2026-09-06


### Fixed
- **RTL word extraction on the check path** - the plan-91 script-aware
  word regex never reached the Arabic, Persian and Hebrew tokenizers, so
  `Kotoshu.check` / `kotoshu check -l ar|fa|he` extracted zero words and
  silently passed every RTL document. The three tokenizers now declare
  their script sets (`\p{Arabic}`, `\p{Arabic}` + ZWNJ for Persian
  compounds like می‌روم, `\p{Hebrew}` + geresh/gershayim), and RTL
  misspellings surface with ranked suggestions.
- Remote `kotoshu setup` for staged languages: the dictionaries repo ships only
  `en` under the `{lang}/spelling/` layout while staged languages sit flat at
  `{lang}/index.*`; downloads now try the sublayout first and fall back to the
  flat layout (verified end-to-end for `it`).
- `require "kotoshu/tasks"` / `require "kotoshu/jekyll"` standalone now load
  without needing `require "kotoshu"` first.
- Baseline paths compare canonically: entries recorded as `docs/a.md` match a
  directory-walk check over `./docs/a.md`, and recorded entries are stored
  canonical.
- **Unicode word detection** (plan 91 Track A) - `Spellchecker` word
  extraction accepted only ASCII letters, so Greek and Ukrainian users
  could not check any text through the CLI. Extraction now follows the
  configured language's tokenizer: Greek words for `el`, Cyrillic for
  `uk` (in-word apostrophe included, for names like Мар'яна), and
  Latin-script letters including capitals such as Å and Ä for Latin
  languages. Wrong-script words stay uncheckable; languages without a
  script tokenizer (en, de, ...) keep the historical ASCII behavior;
  the frozen conformance vectors are unchanged.
- **Swedish aff parsing** (plan 91 Track B) - `Readers::AffReader`
  raised `RegexpError: unmatched close parenthesis` on the Swedish
  dictionary (dictionaries pin 1829a3e). `COMPOUNDRULE )k` uses `)`
  itself as a flag character, but the rule compiler escaped it only in
  some positions. Every flag character is now escaped at compile time,
  so the dictionary loads and its compound rules match.
### Added
- **Framework integrations** (plan 89) - four opt-in integration
  layers, all inside the gem with NO new runtime dependencies
  (soft-dependency pattern, like onnxruntime/suika):
  - `Kotoshu::Validators::SpellingValidator`, an ActiveModel
    EachValidator (`validates :body, spelling: true` after the
    documented one-line alias, or `validates_with` directly): one
    validation error per misspelling with the top suggestion in the
    message; `language:` and `personal_words:` options. Loads the
    real ActiveModel standalone - Rails is not required.
  - RSpec matchers (`require "kotoshu/rspec"` +
    `include Kotoshu::Rspec::Matchers`):
    `expect_words("helo").to all_be_spelled_correctly`, and
    `expect(text) / expect_document(path).to be_spelled_correctly`
    for words or whole documents, with failure messages that list
    each misspelling and its suggestions.
  - Rake task (`require "kotoshu/tasks"`): `rake kotoshu:check`
    over the repository text files using the plan-88 file selection
    (known extensions, .gitignore/.ignore, default skips);
    `Kotoshu::Tasks::CheckTask` exposes files/language/fail_on_error
    /baseline configuration.
  - Jekyll generator (`Kotoshu::Jekyll::Generator`, `safe`):
    checks posts and drafts and fails the build on new spelling
    errors; a `.kotoshu-baseline.json` in the site source is
    respected so baselined errors do not block builds.
- **CLI directory mode** (plan 88) - `kotoshu check DIR [DIR ...]`
  walks trees and checks every file with a known text extension
  (md markdown asciidoc adoc txt rst mdx) unless `--include` /
  `--exclude` globs say otherwise. `.gitignore` and `.ignore` files
  are honored through a standard glob subset implemented in Ruby
  (`*`, `?`, `**` as a whole segment, `!` negation with last-match
  wins, trailing `/` for directory-only patterns, anchoring, nested
  scoping; files inside ignored directories cannot be re-included).
  Hidden files and `.git` / `node_modules` / `vendor` / `target` are
  skipped by default. Text output prints one section per file plus a
  summary; JSON and SARIF emit one combined document with per-file
  entries/runs; `--baseline` applies per file as shipped; exit codes
  are unchanged; interactive mode stays file-only with an explicit
  notice for directory targets. Single-file and stdin behavior is
  byte-identical to before.
- **Wave-1 language modules and keyboard layouts** (plan 84) -
  language modules for the thirteen model-registry newcomers (ca cs
  da el hu it nl pl ro sv tr uk vi): thin compositions over the shared
  Latin tokenizer/normalizer plus registry entries, with real care
  where the script needs it — Turkish dotless-i case folding
  (`İZMİR` -> `izmir`, `ISTANBUL` -> `ıstanbul`), Greek-aware
  normalization (final sigma `ΕΛΛΑΣ` -> `ελλας`, opt-in accent
  stripping) and Greek/Cyrillic script tokenizers that keep
  non-Latin words. Keyboard layouts grow from 5 to 19: Turkish-Q,
  Ukrainian-JCUKEN and Greek-Phonetic national grids mirrored from
  the models repo eval harness (a drift spec asserts the gem grids
  cover the eval grids; `scripts/extract_eval_grids.rb` refreshes the
  committed snapshot), plus one parameterized Latin family
  (`Keyboard::Layouts::Latin` and members) over the qwerty/qwertz
  base grids with real Nordic å/æ/ø and å/ä/ö keys. The pre-existing
  five layouts and ten language modules are unchanged.
- **Inline ignore directives** (plan 82) - `kotoshu:disable-line`,
  `kotoshu:disable-next-line [WORDS]`, and the nestable
  `kotoshu:disable-file` / `kotoshu:enable-file` block, recognized in
  each format's comment syntax: HTML comments in Markdown, `//` line
  comments in AsciiDoc, bare lines in plain text (trailing directives
  in Markdown/AsciiDoc). One shared scanner in `Documents::Suppressions`
  attaches them to every `Document`, and the `Spellchecker` facade
  filters them out of `check`: suppressed words move to
  `DocumentResult#suppressed_errors` (marked `suppressed: true`,
  `suppressed_by: "inline"`), and `kotoshu check --show-suppressed`
  lists them. Result JSON gains `suppressed` / `suppressed_by` on
  errors and `suppressedCount` / `suppressedErrors` at the top level.
- **CI baselines** (plan 82) - `kotoshu baseline init FILE ...` writes
  `.kotoshu-baseline.json` (canonical `{version, entries: [{file, line,
  word, count}]}` via lutaml-model; count-based, so it survives
  reformatting); `kotoshu check --baseline FILE` lets covered errors
  pass, fails on new ones, and reports stale entries. SARIF output
  marks baseline-suppressed results with a `suppressions` entry
  (`kind: external`, `justification: "baseline"`), and JSON output
  adds a `baseline` block.
- **pre-commit hook** (plan 81) - `.pre-commit-hooks.yaml` ships hook
  id `kotoshu` (`language: system`, entry `kotoshu check`, text-format
  file pattern); requires Ruby plus the gem, documented honestly in the
  README.
### Fixed
- `NearestNeighbor` accepts the full cosine range and clamps to [0, 1]
  - in-vocab words crashed with `ArgumentError: Similarity must be
  0-1`.


## [0.7.0] — 2026-09-05

The universal-kotoshu cut (plan 65's roadmap milestone): tiered
models, the Rust core, and the native extension.

### Added

- **Model tiers** — `full` (~120 MB) / `fluency` (~15 MB, the new
  default) / `mini` (~3 MB), resolved through the models repo's
  registry (`kotoshu://models/{lang}/{tier}`) with sha256-verified
  primary→mirror→vocab downloads; `KOTOSHU_MODEL_TIER`, `setup
  LANG --model --tier`, and a tier-less legacy-cache bridge.
- **Native extension** (`ext/kotoshu_native`, optional Rust
  accelerator): `KOTOSHU_BACKEND=ruby|native|auto` (default ruby;
  pure-Ruby installs unchanged), `Kotoshu::Native.available?`, and
  `rake kotoshu:conformance:compare` — 2630 vectors, zero divergences
  between the Ruby and Rust engines.
- **Conformance export** — `rake kotoshu:conformance:export` freezes
  engine behavior as golden vectors (2630 lines) consumed by
  kotoshu-rs CI.
- **Confidence cascade** — `semantic_cascade_threshold`
  (`KOTOSHU_SEMANTIC_CASCADE_THRESHOLD`): skip the ONNX rerank when
  the composite strategies are already confident.
- Hunspell correctness: CHECKCOMPOUNDPATTERN replacement support,
  dot-split casing, INITCAP ngram-root skip, AF alias flag-format
  parsing, and a long tail of fixture fixes (integrational suite
  176 examples, 0 failures, 1 documented pending).

### Fixed

- Model downloads cached 134-byte LFS pointer stubs whose own sha256
  verified forever — the model source now fetches from the media host
  and rejects stubs at download and verify.
- `Embeddings::Vocabulary` crashed on the shipped wrapped vocab
  format; shared normalizer added.
- `Models::OnnxModel` used a nonexistent ONNX Runtime API and wrong
  IO names — rewritten against `InferenceSession`.
- CLI JSON output restored to the documented camelCase contract;
  `DictionaryNotFoundError` mapping restored at the cache boundary.

## [0.5.0] — 2026-06-30

Tier 2.5 release. Adds the personal-dictionary CLI, completes direct
spec coverage for every previously-untested namespace (~370 new
examples), eliminates every `respond_to?` / `send`-to-private /
`instance_variable_*` violation from `lib/`, and fixes a long list of
production bugs the refactors surfaced.

### Added

- **Cache eviction** (`Kotoshu::Cache::EvictionPolicy` +
  `BaseCache#evict` + `kotoshu cache evict`). A pure value object
  decides which entries to evict (LRU by `cached_at`, oldest first)
  to fit a configured size cap; `BaseCache#evict` collects on-disk
  entries (one record per discovered `metadata.json`) and executes
  the plan. `--dry-run` returns the plan without touching disk. The
  cap defaults to `max_cache_size` (1 GB, `KOTOSHU_MAX_CACHE_SIZE`)
  and is now wired through `Configuration` instead of a hardcoded
  constant. Corrupt metadata (missing `cached_at`) sorts oldest so it
  is evicted first.
- **Audit log rotation** (`Kotoshu::Integrity::RotationPolicy`). When the
  current `audit.log` exceeds `audit_max_bytes` (default 10 MB,
  `KOTOSHU_AUDIT_MAX_BYTES`), the log rotates through `audit_rotations`
  historical files (default 5, `KOTOSHU_AUDIT_ROTATIONS`). Total on-disk
  footprint is bounded at `max_bytes * (rotations + 1)`. The rotation
  policy is a pure value object — `AuditLog#record` consults it on every
  write and executes the returned rename plan under an exclusive flock
  on a sibling lockfile (`audit.log.lock`) so concurrent writers cannot
  race the rename chain. `AuditLog#entries` now walks both the current
  log and all rotations, newest-first.
- **Shell completion** (`kotoshu completions bash|zsh|fish`). Emits a
  shell-specific completion script that completes top-level subcommands
  and dynamically completes language codes for `setup` / `fetch` by
  shelling out to `kotoshu completions languages`. README documents
  install paths for bash, zsh, and fish.
- **Load-time model cache integrity** (`Cache::ModelCache`). A cached
  ONNX model file is re-verified against the SHA-256 recorded in its
  `metadata.json` every time it is loaded — not just at download time.
  Tampering, truncation, or partial writes are caught before the file
  reaches the ONNX runtime, and the resulting `Kotoshu::IntegrityError`
  includes a `remediation:` hint pointing the user at
  `kotoshu cache download :LANG --model`. Legacy caches whose metadata
  predates the checksum field continue to load (graceful degradation).
- **`IntegrityError#remediation`** — the error now accepts an optional
  `remediation:` keyword whose text is appended to the message and
  exposed via a reader, so callers can surface the user-facing fix
  (e.g. "Run `kotoshu cache download :en --model` to re-download").
  Existing callers that omit it see no change in the message format.
- **Personal dictionary CLI** (`kotoshu personal SUBCOMMAND`). Thor
  subcommand wrapping `Kotoshu::PersonalDictionary`: `add`, `remove`,
  `list`, `import` (with `--dry-run`), `path`, and `clear` (with
  `--yes`). Errors raise `Kotoshu::Cli::Errors::UsageError` (exit 2),
  matching the existing CLI error contract.
- **Direct specs for previously-untested namespaces.** ~370 new
  examples pinning the public contract of `Integrity`, `Embeddings`,
  `Language`, `Dictionary`, and `Cache` namespaces — each spec uses
  real instances and tmpdir/fixture IO, never `double()`.
- **`Kotoshu::Dictionary::Unified`** is now loadable. The class
  was previously declared as `class Kotoshu::Dictionary`, colliding
  with the existing `module Kotoshu::Dictionary` namespace and
  raising `TypeError` on autoload. Renamed to `Unified` to match the
  autoload entry. Two follow-on bugs (mismatched `Suggester.new`
  kwargs and a custom `build_dic_structure` that produced the wrong
  shape) fixed in the same change.

### Changed

- **`Embeddings::LruCache#fetch`** now yields the *key* to the provided
  block (matching Ruby's `Hash#fetch` convention) instead of invoking
  the block with no arguments. Callers that compute the missing value
  from the key no longer need a closure over an outer variable.
- **`Embeddings::SimilarityEngine`** exposes a `pre_normalize?`
  predicate (replacing a dead `attr_reader :pre_normalize` that was
  silently shadowed by a private method of the same name) and now
  raises `ArgumentError` with a clear dimension-mismatch message
  instead of crashing with a `TypeError` from `Array#zip` when given
  vectors of differing lengths. `nil` and empty inputs still return
  `0.0` (early-return path).
- **Eliminated `respond_to?` across `lib/`.** Replaced every
  occurrence with `is_a?` / `case-when` / `method_defined?` / direct
  calls. Duck-typing via `respond_to?` hid real type errors — the
  production bugs surfaced by this refactor (see Fixed) had been
  silently no-op'ing for as long as the code existed.
- **Eliminated `send` to private/protected methods** in `lib/`. The
  `cache` CLI subcommand's `cache.send(:read_metadata, ...)` is now
  `cache.read_metadata(...)` after promoting the method to public
  (`public def`). `SemanticStrategy#embedding_for` was dead code that
  called `@search.send(:get_embedding, ...)` on a method that didn't
  exist — removed entirely.
- **Eliminated `instance_variable_set/get` across `lib/`.**
  `BloomFilter#merge` now reads `other.bits` (public `attr_reader`)
  instead of `other.instance_variable_get(:@bits)`.
  `Dictionary::PlainText` and `Dictionary::CSpell` constructors now
  accept a `words:` keyword instead of `from_words` poking ivars via
  `allocate` + `instance_variable_set`. `Readers::LookupBuilder`
  gained `aff_data:` / `words:` keyword args to replace the same
  pattern in `from_data`.
- **Configuration dispatch is type-checked, not duck-typed.**
  `Configuration#apply_*` previously called
  `send("#{key}=", value) if respond_to?("#{key}=")`; now uses
  `public_send(setter, value) if self.class.method_defined?(setter)`.
- **`Dictionary::Base` exposes a default `path` method** returning
  `nil` (overridden by file-backed subclasses). `Spellchecker`
  previously guarded with `dictionary.respond_to?(:path)`; now calls
  unconditionally.
- **`Language::Registry.info` checks the type bound.** Was
  `klass.respond_to?(:instance)`; now
  `klass.is_a?(Class) && klass <= Kotoshu::Language::Base`.

### Fixed

- **`AuditLog#each` now iterates newest-first across current and
  rotations.** The docstring promised newest-first but the
  implementation yielded each file in write order (oldest line first)
  then walked current → oldest file, producing a jumbled order. Each
  file's lines are now read into memory and yielded in reverse before
  walking to the next older rotation.
- **`Embeddings::Protocol` is no longer broken.** The module declared
  `required_methods` and `required_methods(*names)` (a reader + a
  writer with the same name). Ruby's last-def-wins shadowed the
  reader, so every protocol registration silently dropped its
  arguments and `compliance_errors` returned `[]` unconditionally —
  every class appeared to conform to every protocol. Renamed the
  writer to `required` (and `optional_methods` → `optional`); also
  fixed `compliance_errors` to use `klass.method_defined?` instead of
  `klass.respond_to?` (which checks class methods, not instance
  methods).
- **`Embeddings::OnnxRuntimeModel` defines `loaded?`.** The protocol
  requires `loaded?` but the class declared only `attr_reader :loaded`
  (no question mark). `EmbeddingPipeline#stats` and `#to_s` called
  `@model.loaded?` — would have raised `NoMethodError` on the real
  model.
- **`Dictionary::Base` aliases dispatch dynamically.** Ruby's `alias`
  keyword binds to the parent method body at definition time,
  bypassing subclass overrides. `has_word?`/`include?`/`contains?`/
  `lookup?`/`<<`/`all_words` on a concrete subclass (e.g.,
  `UnixWords`) would invoke the abstract `Base#lookup` /
  `Base#add_word` and raise `NotImplementedError`. Replaced with
  one-line method definitions that call the abstract method (which
  then dispatches dynamically to the subclass override).
- **`Dictionary::CSpell#add_word` no longer crashes.** Tried to
  `@trie.insert` on a frozen `Trie` (frozen by `Builder#build`),
  raising `FrozenError`. Aligned with `remove_word`'s existing
  "always returns false (immutable after load)" contract.
- **`Cache::FrequencyCache#get_frequency` no longer raises
  `ArgumentError`.** Called `get(language_code, force_download)`
  positionally, but `BaseCache#get` declares `force_download:` as
  keyword. Fixed to use the keyword form.
- **`Cache::FrequencyCache#cached_resources` no longer reports the
  `tmp/` scratch slot.** `BaseCache#initialize` creates
  `<cache_path>/tmp/` as a working directory; the directory-walking
  implementation in `FrequencyCache` listed it as a cached language.
  Added an explicit `basename != "tmp"` exclusion.
- **`Cache::FrequencyCache#install_local` exists.** `ResourceManager`
  called `freq_cache.install_local(...)` behind a `respond_to?` guard
  that always returned `false`, so local frequency installs were
  silently skipped — `setup(from:)` reported `frequency_status: :local`
  even though no install happened. Added the method, mirroring
  `LanguageCache#install_local` but taking a single `path:` kwarg.
- **`PhonetTable::Rule#match?` is no longer dead code.**
  `Algorithms::PhonetSuggest` had its own `match_rule` that
  duplicated the rule-matching logic, ignoring `Rule#match?`
  entirely. Consolidated into `Rule#match_length` (returning
  `Integer|nil` — the metaphone walker needs the length to advance
  its position) with `Rule#match?` as a boolean wrapper;
  `PhonetSuggest#match_rule` now delegates.
- **`DoubleNegativeMatcher` recognizes the "not only...but also"
  correlative.** The previous check fired only on the narrow shape
  `not [current_negative] only`, missing the actual idiom (where
  "not" and "only" are adjacent). Replaced with a region-based
  matcher that finds every exception phrase in the token stream and
  suppresses any negative whose index falls inside a region. Supports
  both `"prefix...suffix"` (open-ended) and `"literal n-gram"` (no
  ellipsis) phrase shapes, driven by the rule's `exceptions.phrases`
  config.
- **`SemanticAnalyzer` no longer returns `[]` for OOV words.**
  `suggest_corrections` called `@model.nearest_neighbors(word)`,
  which returns `[]` for OOV inputs — but OOV is precisely what the
  analyzer exists to handle. Added an edit-distance fallback: when
  the model returns `[]`, walk the vocabulary and return words within
  Levenshtein distance 2, scored by `1/(1+distance)`. Drive-by fix:
  `Models::Suggestion.new` was called with `word:` as keyword but
  the constructor takes `word` positional — exposed once the OOV
  fallback actually reached the `Suggestion.new` call.

### Removed

- **Orphan files emptied to no-op stubs.**
  `lib/kotoshu/embeddings/protocols.rb` (plural) had
  `require_relative 'protocols/embedding_model'` pointing at
  nonexistent files (loading it raised `LoadError`).
  `lib/kotoshu/readers/readers.rb` (nested) duplicated the autoload
  setup in `lib/kotoshu/readers.rb` with `require_relative` calls
  (violating the project rule against `require_relative` in lib/).
  Both reduced to documentation-only stubs; no callers were affected.
  The real protocol definitions live in
  `lib/kotoshu/embeddings/protocol.rb`; the real reader autoloads
  live in `lib/kotoshu/readers.rb`.

## [0.4.0] — 2026-06-29

Tier 2 release. Completes the Hunspell correctness work (morphological
rules, REP/phonet/ngram ranking, compound handling), migrates the entire
library from `require_relative` to Ruby `autoload`, and tightens the
cache interface alignment that 0.3.1 sketched.

### Added

- **Hunspell morphological correctness** (T2 Phases 2A–2D):
  - `FLAG long|num|utf-8` parsing and `AF` alias resolution.
  - `COMPOUNDRULE`, `CHECKCOMPOUNDPATTERN` (with empty-flag fix),
    `CIRCUMFIX` handling.
  - `ICONV`/`OCONV` `ConvTable` with stable sort — preserves Nepali
    `ZWNJ`/`ZWJ` ordering.
  - `KEEPCASE` suggestion flag with `CHECKSHARPS` exception, plus the
    German eszet rule (`ss` ↔ `SS`).
  - `REP` table, phonet ordering, ngram ranking wired end-to-end.
  - Edge cases: `IJ` digraph, `i58202` case preservation,
    `opentaal_forbiddenword2`, `breakdefault` `BREAK` pattern.
- **Hunspell Suggester** is now wired into the Hunspell dictionary; the
  default affix directives are honoured when generating suggestions.
- **`BaseCache#max_cache_size`** attribute (1 GB default) — the
  forward-looking hook for cache eviction work (see
  `TODO.impl/34-cache-eviction.md`).
- **`LanguageCache#language_path(lang, type)`** public helper; resource
  and metadata path resolution is now DRY'd through it.
- **`Kotoshu::Language` suika soft-load module** with specs — keeps
  tokenization lazy and optional.
- **Multi-language EditDistanceStrategy spec coverage** — pins
  per-language keyboard selection (QWERTZ/AZERTY/QWERTY/JCUKEN) and
  verifies German and French typo correction end-to-end. The previous
  `skip 'Multi-language support not yet implemented'` hook is removed;
  the strategy has been language-aware via `Keyboard::Registry` +
  `Cache::FrequencyCache` for several releases.

### Changed

- **Library-wide `autoload` migration.** Every `require_relative` (and
  in-library `require`) under `lib/kotoshu/` is replaced with a Ruby
  `autoload` declared in the immediate parent namespace's file. This
  fixes load-order races, makes the eager/opt-in split explicit, and
  matches the contributor guidance in `CLAUDE.md`. Behaviour is
  unchanged for callers who only `require "kotoshu"`, but extenders who
  reached past the public facade may need to update their load entry
  points.
- **`Embeddings` namespace consolidation.** All embedding classes are
  nested under `Kotoshu::Embeddings` (was scattered with several
  `require_relative` shims).
- **Grammar rules bundled in the gem.** English `rules.yaml` ships
  inside the gem package so a `gem install kotoshu` is self-contained
  for grammar checking without a separate download.
- **Plain-text edit distance is now case-insensitive**, matching the
  Hunspell backend's behaviour for `PlainText` dictionaries.

### Fixed

- **`Cli::CacheCommand` wired to the real `LanguageCache` API.** The
  previous implementation called nonexistent methods (`cache_status`,
  `get_frequency_data`, `get_language_info`, `purge_all`); `kotoshu cache`
  now correctly routes through `available?`, `cached_resources`,
  `clear_all`, `clean`, `stats`, `get_spelling`, `get_grammar`, and the
  standalone `Cache::FrequencyCache` for frequency downloads.
- **`Keyboard::Registry` lazy reload.** `clear` now marks
  `@languages_loaded = true` to prevent an infinite lazy-reload loop
  when the registry is reset at runtime.
- **German common-words YAML.** `data/common_words/de.yml` line 466 had
  `-ecke` (missing space after dash), a syntax error that prevented the
  file from loading and silently broke German strategy instantiation.
- **`Readers::AffReader` Hunspell edge cases** — encoding fallback for
  Latin-1 fixtures, `REP` table splitting, `MultiWord` dash variants,
  default affix directives honoured when the `.aff` file omits them.
- **RuboCop 3.x / plugins migration.** `rubocop-rspec` is bumped to
  3.x and the config uses the new plugins syntax; safe auto-corrections
  applied across `lib/` and `spec/` (`Layout/ExtraSpacing`,
  `Layout/EmptyLine`).
- **Cross-platform CI.** `bundle` is invoked via `Gem.ruby -S` for
  Windows compatibility; Ruby 4.0 compatibility fixes applied.

### Internal

- `TODO.impl/` planning documents (00–40) are the tiered execution
  plan. Tier 2 is complete; Tier 3 (`audit-log-rotation`,
  `cache-eviction`, `shell-completion`) and content-repo tasks
  (`onnx-vocab-json-generation`) remain deferred past 0.4.0.

## [0.3.1] — 2026-06-28

Bug-fix release. Closes the regressions introduced by the 0.3.0
lutaml-model migration and tightens up spec gating so the default suite
is green on the non-network, non-ONNX subset.

### Fixed

- `WordResult#suggestions` is `Array<Suggestion>` after the lutaml
  migration; the integration spec now reads it as
  `suggestions.map(&:word)` instead of the removed `SuggestionSet#words`.
- `WordResult#to_h` was removed by lutaml; the integration spec now uses
  the framework-supplied `to_hash`.
- `Readers::AffReader#detect_encoding` now handles a nil path so the
  reader can be constructed from an in-memory `StringReader` (used by
  the unit tests and by programmatic callers that build affix data
  without a file on disk).
- `Embeddings::SimilaritySearch` is now eagerly loaded alongside the
  rest of the embeddings namespace; previously the constant was
  uninitialized when `SemanticStrategy` tried to use it.
- `Embeddings::Vocabulary.from_cache` is implemented (was missing). It
  resolves the `vocab.json` sibling of the cached ONNX model and
  returns nil when the model or vocab is unavailable, so callers can
  degrade gracefully.
- `Embeddings::OnnxRuntimeModel.from_cache` now accepts the `cache:`
  keyword (matching `Vocabulary.from_cache` and
  `SimilaritySearch.from_cache`); the previous positional signature
  silently swallowed the cache as a Hash.
- `Suggestions::Strategies::SemanticStrategy` now surfaces its named
  constructor kwargs (`min_semantic_similarity`,
  `semantic_boost_weight`, `max_context_window`) through `get_config`,
  so the strategy's configurable knobs are queryable the same way as
  the base strategy's `**config` bag.

### Changed

- `spec/spec_helper.rb` excludes `:onnx`-tagged examples unless
  `ONNX_TESTS=1` is set, mirroring the existing `:network` and `:slow`
  opt-in pattern. `spec/kotoshu/suggestions/strategies/semantic_strategy_spec.rb`
  is the sole consumer; its `:integration` tags are now `:onnx`.
- The SymSpell benchmark spec and the edit-distance / symspell
  performance describe blocks are tagged `:slow`, removing
  environment-dependent timing flakes from the default run.
- Arabic language detection is marked `pending` with a pointer to
  `TODO.impl/30-language-auto-detection.md` (FastText LID missing the
  Arabic vector).
- `edit_distance_strategy_spec` now uses the `from_source?` predicate
  instead of asserting `source == :edit_distance`, matching the
  lutaml-era contract that `Suggestion#source` is a string.

### Internal

- Added `TODO.impl/36-cleanup-regressions-0.3.1.md` (this release),
  `TODO.impl/37-hunspell-correctness-tier2.md`,
  `TODO.impl/38-onnx-semantic-gating.md`, and
  `TODO.impl/39-tier3-and-beyond.md` as the tiered execution plan.

## [0.3.0] — 2026-06-27

The two-stage release. Resources are now downloaded explicitly via
`Kotoshu.setup(:en)`; the hot path (`correct?`, `suggest`, `check`) reads
only from cache and raises a typed error when a language is missing instead
of triggering a network download. The CLI adds `setup`, `status`, language
auto-detection, SARIF/JSON output, and an interactive auto-setup prompt.
`onnxruntime` is now a soft dependency, so `gem install kotoshu` succeeds on
hosts that can't load native ONNX runtime.

### Added

- **Two-stage resource model** (`Kotoshu::ResourceManager`):
  `Kotoshu.setup(:en, want: %i[spelling frequency model])` writes into the
  cache; `Kotoshu::ResourceManager.resolve(language:, want:)` is instant and
  cache-only, raising `ResourceNotSetupError` on miss. `Kotoshu.setup?` is
  the predicate for "is this language already cached?". The library never
  triggers a surprise download; the CLI prompts the user via `AutoSetup`.
- **`SourceRegistry`** — single source of truth for the three content repos'
  URLs and per-repo pins. `kotoshu/dictionaries` is pinned to the `v1`
  branch; `frequency-list-kelly` and `models-fasttext-onnx` are on `main`.
  Override at runtime via `KOTOSHU_REPOS_BASE_URL`, `KOTOSHU_DICTIONARIES_PIN`,
  `KOTOSHU_FREQUENCY_PIN`, `KOTOSHU_MODELS_PIN`.
- **XDG Base Directory layout** (`Kotoshu::Paths`): dictionaries, frequency
  lists, ONNX models under `$XDG_CACHE_HOME/kotoshu/`; personal dictionary
  and `kotoshu.cfg` under `$XDG_CONFIG_HOME/kotoshu/`; audit log under
  `$XDG_DATA_HOME/kotoshu/audit.log`. Override per-axis with
  `KOTOSHU_CACHE_PATH`, `KOTOSHU_CONFIG_PATH`, `KOTOSHU_DATA_PATH`.
- **Integrity verification** — `Kotoshu::Integrity::Manifest` (SHA-256) is
  fetched per content repo and matched against every download. Mismatches
  raise `Kotoshu::IntegrityError`. Outcomes (verified / unverified / mismatch)
  are written to the audit log. Missing manifests degrade gracefully.
- **CLI `setup` command** — `kotoshu setup LANG [--force] [--no-frequency]
  [--no-model]` writes the requested resources into the cache with progress
  reporting.
- **CLI `status` command** — `kotoshu status [--json]` summarises installed
  resources, sizes, mtimes, and ONNX runtime availability.
- **CLI `check --language auto`** — auto-detects document language via
  FastText LID; falls back to the configured default language when detection
  is unavailable or the detected language is not set up.
- **CLI `check --format json|sarif`** — machine-readable output. SARIF
  follows v2.1.0 with `kotoshu/spelling` rule id, JSON exposes
  `success`/`wordCount`/`errorCount`/`uniqueErrorCount`/`errors`/`source`.
- **CLI auto-setup prompt** — when the hot path raises
  `ResourceNotSetupError` in an interactive session, the user is prompted to
  run setup now and the original command is retried on success. Non-TTY,
  offline (`--offline`), and `--no-prompt` invocations skip the prompt and
  surface the error as before.
- **Download progress reporting** (`Kotoshu::Cli::ProgressReporter`) — TTY
  mode renders a determinate/indeterminate progress bar; non-TTY mode prints
  a periodic line every 10 MiB. `Kotoshu.configuration.download_reporter=`
  exposes the reporter for programmatic use.
- **End-to-end smoke spec** (`spec/integration/end_to_end_spec.rb`) covers
  install → setup → `correct?` → `suggest.to_words` → `check` →
  `setup?` predicate → `ResourceNotSetupError` → idempotent re-setup.
  Tagged `:network`, opted into via `NETWORK_TESTS=1`.
- **CLI format spec** (`spec/kotoshu/cli/check_format_spec.rb`) shells out to
  the real `kotoshu` CLI and asserts JSON / SARIF structure and exit codes.

### Changed

- **`onnxruntime` is a soft dependency.** Removed from `kotoshu.gemspec`.
  `Kotoshu::Models::OnnxModel` soft-requires it at load time and exposes
  `ONNX_LOADED`. When false, semantic methods raise
  `Kotoshu::Models::OnnxModel::OnnxUnavailable` with a caller-friendly
  message. `KOTOSHU_NO_ONNX=1` forces semantic off even when the gem is
  present. The traditional spell-checking path never touches `onnxruntime`.
- **Loading strategy** — `lib/kotoshu.rb` eagerly loads only the facade
  dependencies; heavier or optional pieces (ONNX models, interactive CLI,
  caches, language detection) are wired through Ruby `autoload` registered
  in their immediate parent namespace.
- **Public API** — `suggest` returns a `SuggestionSet`; call `.to_words` for
  an `Array<String>`. `Kotoshu.check` returns a `DocumentResult`; iterate
  `errors` for `WordResult` instances with `word`, `position`, `line`,
  `column`, `suggestions`.
- **README quickstart** — reflects the two-stage API; documents XDG paths;
  marks `onnxruntime` as optional.

### Fixed

- `gem install kotoshu` no longer requires `onnxruntime` or its native
  toolchain.
- Resource resolution no longer triggers downloads from inside the hot path.
- Per-repo pins are honoured — the `v1` branch of `kotoshu/dictionaries` is
  fetched instead of `main`.

### Known limitations (carried from 0.1.0, scope reduced)

- **Hunspell correctness**: compound rules, circumfix, ICONV/OCONV, German ß,
  Turkish dotless-i remain partial. See `TODO.impl/01-hunspell-correctness.md`.
- **CJK and RTL**: tokenizer, normalizer, and keyboard layouts exist for
  supported languages; full CJK/RTL support deferred past 0.3.
  See `TODO.impl/06-cjk-support.md` and `TODO.impl/07-rtl-support.md`.
- **Grammar rules**: the rule engine exists; no rule packs are shipped.
  See `TODO.impl/08-grammar-engine.md`.
- **Audit log rotation, cache eviction policy, and shell completion** are
  deferred past 0.3 (T3 TODOs).

### Internal

- 9 logical commits on `release-0.3` cover the T1 (architectural) and T2
  (user-facing) work for this release.
- `SourceRegistry`, `Paths`, `ResourceManager`, `ResourceBundle`,
  `SetupResult`, `Integrity::Manifest`, `Integrity::AuditLog`,
  `Cli::AutoSetup`, `Cli::StatusReport`, `Cli::LanguageResolver`,
  `Cli::ProgressReporter` are new model-driven types.
- 73 new specs added (source_registry, end_to_end, check_format,
  progress_reporter, language_resolver, status_report, auto_setup).

### Contributors

- Ribose Inc.

## [0.1.0] — 2026-06-25

First public release. Kotoshu is a pure-Ruby spellchecker that combines a
Ruby port of the Hunspell algorithm with optional FastText ONNX embeddings
for semantic reranking. This release establishes the public Ruby API, the
basic CLI, and the cache layer.

### Working

- **Ruby API**: `Kotoshu.correct?`, `Kotoshu.suggest`, `Kotoshu.check`,
  `Kotoshu.check_file`, `Kotoshu.detect_language`
- **CLI**: `kotoshu check TARGET`, `kotoshu dict SUBCOMMAND`, `kotoshu cache
  SUBCOMMAND`, `kotoshu version`
- **Dictionary backends**: Hunspell (`.aff`/`.dic`), CSpell, UnixWords
  (`/usr/share/dict/words`), PlainText, Custom
- **Suggestion strategies**: edit distance, phonetic (Phonet), keyboard
  proximity, n-gram, symspell, composite pipeline
- **Configuration**: `Kotoshu.configure`, CLI > ENV (`KOTOSHU_*`) >
  programmatic > defaults via `Configuration::Resolver`
- **Cache layer**: `LanguageCache`, `FrequencyCache`, `ModelCache` with TTLs
  and download from `kotoshu/dictionaries`, `kotoshu/frequency-list-kelly`,
  `kotoshu/models-fasttext-onnx`
- **Language detection**: FastText LID, 127 languages
- **Documents**: Plain text, Markdown (Kramdown), AsciiDoc (Asciidoctor)
- **Test suite**: 803 of 866 examples passing (92.7%), 6 pending

### Known limitations (not blocking 0.1)

- **Hunspell correctness**: compound rules, circumfix, ICONV/OCONV, German
  ß, Turkish dotless-i are not fully implemented. Single-word lookup and
  basic affixes work. See `TODO.impl/01-hunspell-correctness.md`.
- **CLI surface**: `--interactive`, `--format sarif|json|yaml|csv`,
  `--model fasttext|hybrid`, `--language auto` exist in
  `lib/kotoshu/commands/check_command.rb` but are not wired through
  `exe/kotoshu`. See `TODO.impl/02-cli-unification.md`.
- **Semantic path**: gated behind `ENV['KOTOSHU_REQUIRE_ONNX']` because
  `onnxruntime` loads eagerly otherwise. Hybrid mode is not the default.
  See `TODO.impl/05-semantic-path.md`.
- **Dynamic resolution**: the three caches exist independently; there is
  no unified `ResourceManager` that takes arbitrary text and yields the
  full resource bundle. See `TODO.impl/03-dynamic-download.md`.
- **Languages**: code is wired for English by default. The
  `dictionaries` repo has 98 language directories but the gem's
  `lib/kotoshu/languages/` has only 7 modules (de, en, es, fr, ja, pt,
  ru). See `TODO.impl/04-language-modules.md`.
- **CJK, RTL**: not implemented. See `TODO.impl/06-cjk-support.md`
  and `TODO.impl/07-rtl-support.md`.
- **Grammar rules**: the rule engine exists; no rule packs are shipped.
  See `TODO.impl/08-grammar-engine.md`.
- **Integrity verification**: downloaded resources are not currently
  checksummed. See `TODO.impl/09-integrity-security.md`.

### Internal

- 12 plans under `TODO.impl/` define the path to 1.0
- Architecture documentation consolidated under `docs/`

### Contributors

- Ribose Inc.
