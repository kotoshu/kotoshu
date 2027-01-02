# Serving laws — measured rules for gating and shipping models

Every law here was learned by paying for its violation. When a new
model lands, these apply without re-litigating.

## Gate before publish — one metric, one path

- **Publish only if the gate beats the published number through the
  SHIP decode path in the SHELF metric.** The shelf metric is the
  factory corruption-gold F0.5 (`factory/gold_score.py`); the ship
  decode path is the exact serving pipeline (SpmBpe for spm-family
  artifacts, ByteBpe/HF for roberta-family) at the shipped round count.
- Never mix metrics across a comparison. Exact-match vs F0.5 is the
  error that mis-scored a whole encoder decision (2026-11-20).
- **Assert sources != gold before believing any ~100% gate result.**
  The deberta-ur "1.000" was a clean-input decode compared against its
  own gold (2026-11-20).

## Training recipes

- deberta-v3-family: **slow-spm tokenizer + per-word alignment**
  (`train_gector_hf.py` does this automatically for deberta) — the
  converted fast tokenizer drops byte fallback and misaligns serving.
  mdeberta diverges 0/300 ur lines; deberta 41/300. Train what serving
  produces.
- **`--max-len 128` for byte-fallback tokenizers.** The 96 default
  truncated 8.7% of pack rows (labels cut, tail fixes never trained).
- 3-round schedule (4ep vanilla + 2ep KEEP-weighted @ LR/10, keep 0.3)
  helps fresh trains. **Never resume-and-extend a converged model** —
  en-r23 measured −1.8pt doing exactly that.
- Teacher-exact rows dilute for ko/ja but won for ru — always gate the
  mix against the published number before believing a data thesis.

## Packaging

- **deberta ships int8-free.** `quantize_dynamic` collapses deberta
  activations (0 edits on the whole gate); mdeberta tolerates it. The
  deberta path is `scripts/cast_fp16_onnx.py`: fp16 weight storage +
  Cast-to-fp32 nodes, ~184MB, sound ops on arm64 and x86 (verified).
- mdeberta ships the dequantized fp32 weights (~457-473MB class).
- **Pruned artifacts serve via SpmBpe only** (`pieces.json` +
  `charsmap.json`). A present `tokenizer.json` forces HF dispatch,
  which emits original-id space and OOBs on pruned embeddings. The
  mdeberta charsmap differs from deberta's — each ships its own.
- Parity gate runs on every package; the gate script must count
  unmapped ids before any pruned-vs-full delta is believed
  (old2new.get(i, UNK) fabricates deformation).
- **Below 250 MB is not a post-training quantization lane (#517).**
  The English v0.6.0 artifact is 844,761,900 B fp16 with a pruned
  110,783-piece vocabulary (7,124,902 B `pieces.json`, sha256
  `e7033113…5b39e`) served through SpmBpe. Weight-only
  outlier-protected int8 was measured on the base v0.5.0 artifact at
  177.8 MB (1.97x smaller, F0.5 parity 0.5830 vs 0.5835, 3.07x lower
  peak RSS, 5.5x slower forward), and re-measured on the v0.6.0 large
  checkpoint reachable in the jobs bucket
  (`gec/deberta-en-large-merged/r1s2/final`, which exports to the shipped
  `pieces.json` and bit-identical fp16 logits): 428,821,955 B (1.970x),
  gate F0.5 0.6062 vs 0.6082 and serving-base 0.6183 vs 0.6172, peak RSS
  1,045 MB vs 3,256 MB, 632-656 vs 101-122 ms/sentence; static W8A8
  collapses (edit recall 0.333) and dynamic int8 is a measured negative
  (`models-fasttext-onnx/docs/static-int8-lane.md`). On v0.6.0 the fp16
  artifact is ~422M parameters, so a lossless int8 copy is ~422 MB
  (non-embedding weights alone ~309 MB) — above the 250 MB ceiling before
  any quality question, and QAT does not change the parameter count;
  reaching it needs a smaller/distilled encoder or 4-bit-class training.
  A deberta-v3-base student prefix on the same v0.6.0 recipe corpus is
  measured in `docs/calibration-sweep.md`: 23.65 steps/s, full recipe
  ~12.3 h on one H200; at 160,000 steps (0.92 epoch) the full artifact
  scores gate F0.5 0.5706 (below the frozen rows) and the 32k-piece
  variant 0.5526 at 229.1 MB and 79 ms/sentence.

## Decoding

- **MIN_CONFIDENCE is per-model** (issue #292): the 0.3 default
  over-fires; mc0.5 lifted both slices on the cjk v9 line. Calibrate on
  the gate slice and record the default on the card.
- **`serving.json` carries the calibration, including optional
  `label_thresholds`** (issue #462): `GectorDecoder` defers both
  `min_confidence` and `label_thresholds` to the artifact when the
  caller passes `nil`; explicit caller values win and labels absent
  from `label_thresholds` fall back to `min_confidence`. Run
  `factory/run.py calibrate <lang>` (an HF Job) to sweep
  `MIN_CONFIDENCE` over the held-out slice, score each point (official
  M² for en, `gold_score` otherwise), and upload the sweep table
  (`calibration.json`) plus the chosen `serving.json` (max F0.5,
  tie-break higher precision) to `kotoshu/gec-artifacts/<artifact>/`.
  `--seg zh` segments Chinese slices 1:1 first; comma-separated slices
  aggregate weighted by sentence count; `--model-repo` and
  `--upload-type model` cover private weights kept in a model repo.
  The measured table for every shipped model is in
  `docs/calibration-sweep.md`.
- **The sentence-level accept head ships as an artifact file, enabled
  from `serving.json`** (issues #459, #477). The trained linear gate
  (`en.accept-gate.linear.json`, including its 80k-word unigram
  log-frequency table) is published beside the artifact's
  `serving.json` as `accept_head.json`, and `serving.json` enables it
  with `"accept_head": {"enabled": true, "threshold": 0.25}` while
  `min_confidence` stays 0.3. `Tagger.from_dir` loads the weights onto
  `Tagger#accept_head`; `GectorDecoder#correct` records the edit trace
  (round, index, label, confidence, keep-confidence, runner-up
  confidence, before/after tokens), extracts the 59 features in Ruby
  (`Kotoshu::Grammar::AcceptHead`), scores p(accept) and reverts a
  sentence's whole edit set to the source below the threshold. Passing
  `accept_head: false` to the decoder disables it; an explicit
  `AcceptHead` instance wins over `serving.json`; no accept-head block
  leaves the decode unchanged. Measured on CoNLL-14 (ROUNDS=4): at
  `MIN_CONFIDENCE=0.3` F0.5 0.5884 -> 0.6029 (P 0.6641, R 0.4405);
  at `MIN_CONFIDENCE=0.0` 0.5835 -> 0.5987. Feature extraction plus
  scoring costs under 0.3 ms per sentence (<0.2% of decode time).
  Ported unchanged to the v0.6.0 artifact on 2027-01-02 (issue #512) and
  shipped with it: `kotoshu/grammar-en` carries the same `accept_head.json`
  (sha256 `7520003004db…f645`) and its `serving.json` enables the head at
  threshold 0.5 beside `min_confidence` 0.8. The gate protocol decodes the
  tagger alone (`accept_head: false`; the benchmark harness sets
  `ACCEPT_HEAD=0` for a 0.0 floor), so the gate row stays 0.6082 and the
  served row measures 0.6238 (P 0.7382, R 0.3852), +0.66 pt over the
  head-off serving row 0.6172 (paired 95% CI [0.0002, 0.0130], p = 0.043).
  With the head enabled at the gate the row reaches 0.6189. The full sweep
  and ship status are in `docs/calibration-sweep.md`.
- **N-best rescoring is a hook, not a bundled model** (issues #460,
  #477): `GectorDecoder#correct_nbest` emits candidates with
  `delta_channel`; `GectorDecoder#select_nbest` picks the maximum of
  `delta_channel` (channel-only) or `delta_channel + alpha * scorer
  margin` when a scorer callable is injected, and `#rescore_nbest`
  returns the selected candidate as `:corrected`/`:selected`. The
  masked-LM scorer of #460 stays outside the gem: the callable hook
  accepts any contextual margin, so no extra runtime dependency is
  added and `#correct_nbest` keeps its defaults. Measured on the v0.6.0
  artifact on 2027-01-02 (issue #512, `docs/calibration-sweep.md`): the
  channel-only `#select_nbest` gains +0.18 pt on the gate (0.6082 ->
  0.6100) and is a no-op at the serving floor 0.8; injecting the
  distilroberta-base masked-PLL margin (`delta_channel + alpha * lm_total`)
  lifts the dev-selected gate row to 0.6232 (+1.50 pt) and the serving
  row to 0.6408 (+1.70 pt over the shipped 0.6238; paired 95% CI
  [+0.0097, +0.0245]), with n-best decode at 1.36-1.38x and LM scoring
  at 0.27-0.45 s/sentence on 32 vCPU. The stage is not enabled in
  `grammar-en`'s `serving.json` and the gate target >= 0.65 is still open.
- **Batched decode path (#517).** `GectorDecoder#correct_batch` takes a
  list of tokenized sentences, runs one padded forward pass per round
  over the still-active sentences (`attention_mask` 0 on padding, token
  id 0; converged sentences drop out) and returns results identical to
  `#correct` in input order, accept head included. The padding mask
  matches the artifact parity gate (`batched_vs_single_row_agreement`
  1.0). `scripts/serving_lane_bench.rb` measures decode time,
  per-sentence p50/p95 and peak RSS through the serving path with
  `BATCH_SIZE` and `ORT_THREADS`; measured lanes are in
  `docs/calibration-sweep.md`.
- ROUNDS>1 compounds argmax noise in uncalibrated decoders — R4 scored
  below R1 on the deberta-ur gate until calibration exists.

## Compliance (CLE-adjacent languages)

- Schedule D attribution verbatim on the card ("Training data"
  section) — see pk-cle-urdu NOTICE-TEMPLATE.md.
- **Clause 16(e) gate (`scripts/clause16e_gate.py`) before any
  CLE-adjacent release**: memorization ≥25-word threshold, membership
  AUC, completion-surface absence, WordNet leakage. Run record kept.
- Schedule C prohibited list governs derived artifacts: standalone
  word/frequency lists are prohibited; compiled spell-checker
  dictionary packages are permitted with the gates.
- Measurement law for CLE gates: the corpus is processed locally only;
  nothing from pk-cle-urdu is uploaded anywhere.

## Job-fire and mount laws (HF Jobs)

- **Job mounts read the WORKING TREE, through a never-delete bucket
  cache.** Two failure modes this caused: (1) a stale local main ref
  silently packaged with missing files (registry FileNotFoundError) —
  always `git fetch origin main` and sync the tree before firing;
  (2) campaign-only scripts absent from main ran as STALE BUCKET copies
  from earlier fires (the pre-fix rebuild failed the bit-exact remap) —
  every script a job needs lands on main first (cast_fp16_onnx,
  rebuild_pruned_pieces: same class, both fixed).
- **SCHEDULING rows are invisible in `hf jobs ps` AND `ps -a`** (like
  terminal-row dropping). A fire that "produced no id" may be a QUEUED
  fire that starts hours later when a slot drains — refiring it creates
  a duplicate lane that races the same ckpt-vol. Attribute duplicates
  by SUBMIT ORDER (the fire task's output ids flush on completion),
  never by runtime (a queued job's runtime measures start, not submit);
  cancel the duplicate BY EXACT ID.
- **Terminal set is exactly {COMPLETED, ERROR, CANCELED}** — SCHEDULING
  is not terminal; watchers must filter on the explicit set.

## Runner-era laws (shelf-completion campaign, 2026-11)

- **Heavy loads run on HF Jobs — never on the workstation.** Gate
  decodes, calibration sweeps, perf measurements, trains: all are
  runner jobs (ruby:3.4 + `gem install kotoshu onnxruntime` Linux
  prebuilts, tree ruby code via `-I/app/lib`). The workstation is for
  file and spec work only.
- **HF list_jobs() exposes NO usable name attribute.** Watch jobs by
  ID PREFIX; capture the `id=` line of each fire into a watch file.
- **Job containers are ephemeral.** Every artifact a gate produces
  (decoded output, score JSON) uploads to kotoshu/gec-artifacts before
  job end, or it is lost. The hub library uploads work from jobs; the
  local python httpx2/brotli stack breaks large DOWNLOADS — download
  via curl against the resolve endpoint.
- **Segmenter laws for CJK decodes: ja decodes REQUIRE SEG.ja (suika)**
  — the whitespace fallback turns every Japanese line into one token
  and yields a vacuous zero; zh decodes REQUIRE the ZhSegmenter (and
  zh_segmenter.rb present in the mounted tree). ko decodes direct.
- **Rule-content law (PatternRule):** the matcher swaps the listed word
  verbatim, so one rule must map one exact surface to its exact fix —
  multi-form word lists with a single replace entry suggest unchanged
  text for the unmapped forms. One rule per exact replacement pair.
- **Batch gate jobs withhold ALL output until the slowest slice
  finishes.** One job per slice beats multi-slice batches: logs stay
  visible and a stuck slice cannot hold others' results hostage.
