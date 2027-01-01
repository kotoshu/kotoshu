# Calibration sweep — every shipped grammar model (issue #462)

Measured 2026-12-30 through `factory/run.py calibrate` on HF Jobs
(`cpu-performance`, `ruby:3.4`, the fixed `GectorDecoder` of #469):
4 rounds, grid `0.0 0.1 ... 0.9` extended to `0.95`, `0.99`, `0.999`,
`1.0` wherever the argmax sat at the top of the grid. Selection is max
F0.5 with higher precision as the tie-break. Per-point tables live in
`kotoshu/gec-artifacts/<artifact>/calibration.json` and the chosen value
in the same directory's `serving.json`; the private Urdu weights carry
the same two files at the root of `kotoshu/grammar-ur`.

| language | artifact | slice | F0.5 at default 0.5 | chosen MIN_CONFIDENCE | F0.5 at chosen | P / R at chosen | lift vs default |
|---|---|---|---|---|---|---|---|
| en | `deberta-en-real-mix` | CoNLL-14 official M² (1,312) | 0.5854 | 0.3 | 0.5884 | 0.6321 / 0.4609 | +0.30 pt |
| de | `deberta-de` | `de_heldout_eval_sources.txt` (gold_score) | 0.7633 | 0.0 | 0.8018 | 0.9686 / 0.4748 | +3.85 pt |
| fr | `perf-serving/fr` | `fr_heldout_probe_sources.txt` (gold_score) | 0.9268 | 0.999 | 0.9485 | 0.9777 / 0.8475 | +2.17 pt |
| es | `perf-serving/es` | `es_heldout_probe_sources.txt` (gold_score, paired gold) | 0.8531 | 1.0 | 0.9178 | 0.9641 / 0.7698 | +6.47 pt |
| ru | `perf-serving/ru` | `ru_heldout_sources.txt` (gold_score) | 0.7335 | 0.9 | 0.7413 | 0.8724 / 0.4631 | +0.78 pt |
| zh | `cjk-v11-r3` | `zh_hans_heldout_eval_sources.txt` + `zh_hant_heldout_eval_sources.txt` (gold_score, segmented) | 0.7585 | 0.95 | 0.8558 | 0.9136 / 0.7022 | +9.73 pt |
| ko | `deberta-ko` | `ko_heldout_eval_sources.txt` (gold_score) | 0.5632 | 1.0 | 0.6545 | 0.8138 / 0.3670 | +9.13 pt |
| ur | `grammar-ur` (model repo) | `ur_v1_heldout_sources.txt` (gold_score) | 0.8336 | 0.6 | 0.8433 | 0.9481 / 0.5847 | +0.97 pt |
| pt | `deberta-pt` | `pt_heldout_eval_sources.txt` (gold_score) | 0.6218 | 0.0 | 0.7902 | 0.9819 / 0.4438 | +16.84 pt |
| nl | `deberta-nl` | `nl_heldout_eval_sources.txt` (gold_score) | 0.5756 | 0.0 | 0.7390 | 0.9030 / 0.4280 | +16.34 pt |
| pl | `deberta-pl` | `pl_heldout_eval_sources.txt` (gold_score) | 0.6336 | 0.0 | 0.7698 | 0.9794 / 0.4148 | +13.62 pt |
| it | `deberta-it` | `it_heldout_eval_sources.txt` (gold_score) | 0.7780 | 0.0 | 0.8035 | 0.9633 / 0.4830 | +2.55 pt |
| uk | `deberta-uk` | `uk_heldout_eval_sources.txt` (gold_score) | 0.6343 | 0.0 | 0.7401 | 0.9551 / 0.3895 | +10.58 pt |
| tr | `deberta-tr` | `tr_heldout_eval_sources.txt` (gold_score) | 0.6256 | 0.0 | 0.7526 | 0.9614 / 0.4027 | +12.70 pt |
| sr | `deberta-sr` | `sr_heldout_eval_sources.txt` (gold_score) | 0.6193 | 0.0 | 0.7390 | 0.9630 / 0.3828 | +11.97 pt |
| el | `deberta-el` | `el_heldout_eval_sources.txt` (gold_score) | 0.5477 | 0.0 | 0.6471 | 0.9349 / 0.2900 | +9.94 pt |

## Notes

- The zh row aggregates two slices weighted by sentence count (254 +
  253). Per-slice F0.5 at the chosen threshold 0.95: zh-Hans 0.8070
  (P 0.9051, R 0.5630; 0.6607 at mc 0.0), zh-Hant 0.9048 (P 0.9221,
  R 0.8419; 0.7883 at mc 0.0). Both are word-segmented with
  `zh_segment_eval.rb` before decoding, as in the eval stage.
- `GectorDecoder` rounds confidence to 4 decimals, so a 1.0 threshold
  keeps only predictions whose rounded softmax confidence is 1.0.
  es and ko peak there; fr peaks at 0.999. The serving default moves
  from a permissive floor to a near-certain-edit gate for these
  highly peaked models.
- The site grammar-es row reports 0.668 (one round) and 0.6999 (Ruby
  product surface at 0.0) on the 908-sentence slice. The shipped
  artifact is `perf-serving/es` (identical onnx, pieces.json and
  labels.json to `kotoshu/grammar-es`), and `gates/perf/es_heldout_sources.txt`
  is byte-identical to `data/es_heldout_probe_sources.txt`; the row's
  numbers are not reproducible on that artifact/slice. The dataset has
  no `es_heldout_probe_gold.txt`, so the sweep pairs each source with
  its unique best match in `data/es_heldout_gold.txt` (908/908 paired;
  each pair differs by one token). Fresh runs through this lane give
  0.8554 (P 0.8521 / R 0.8689) at mc 0.0, four rounds, and 0.9688
  (P 0.9868 / R 0.9031) at one round; the old `es` artifact (473 MB)
  scores 0.5439, matching the historical `es_v8_probe_decoded.txt`.
  Every other row on the card reproduces to four decimals through the
  same lane, which isolates the es card figure as stale.
- ur ships in the private model repo (`grammar-ur`), not in
  `gec-artifacts`, because its weights sit behind the CLE license
  boundary; its `calibration.json` and `serving.json` are written to
  that repo root. At mc 0.7 the table reproduces the site's 0.8377
  exactly; mc 0.6 is the measured peak at 0.8433.
- All 16 rows of the site model shelf are covered (the cjk row covers
  zh-Hans and zh-Hant; the Japanese and Korean slices of the shared
  cjk artifact were not part of this sweep — Korean has its dedicated
  model, and Japanese needs the suika segmenter).
- Propagation (issue #474): the public model repos `grammar-fr`
  (0.999), `grammar-es` (1.0), `grammar-ru` (0.9), `grammar-cjk` (0.95)
  and `grammar-ko` (1.0) carry the chosen `serving.json` and the sweep
  table `calibration.json` next to the weights, and their model cards
  point to this document. `factory/run.py publish` copies both files
  when the artifact carries them.

## Sentence-level accept head ported to grammar-en v0.6.0 — Q2 (#512)

Measured 2027-01-02 on HF Jobs `cpu-performance` (x86-64), `ruby:3.4`,
kotoshu 1.0.24, onnxruntime 0.11.9, on the shipped `kotoshu/grammar-en`
v0.6.0 artifact (sha256 `45c1b050…149c701`, 844,761,900 B), 4 rounds, official
M² scorer (1,312 sentences). The #459 linear accept head
(`en.accept-gate.linear.json`, published in `kotoshu/gec-artifacts`
`deberta-en-real-mix/accept_head.json`, sha256 `7520003004db…f645`, 59
features + 80k-word frequency table) was applied unchanged to the v0.6.0
decode through `Kotoshu::Grammar::AcceptHead` and
`GectorDecoder#correct` — no retraining. `scripts/grammar_accept_head_sweep.rb`
records the decode and p(accept) per sentence at threshold 0.0 (so the
decode is the unmodified greedy decode); `scripts/grammar_accept_head_eval.py`
applies each threshold and scores with the official M² scorer.
`--min-confidence 0.0` reproduces the frozen gate row's base decode
(0.6082) and the 0.0–0.9 base sweep reproduces `calibration.json` exactly
(0.6082, 0.6091, 0.6091, 0.6095, 0.6105, 0.6126, 0.6147, 0.6167, 0.6172,
0.6144), so the accept-head deltas are on the same instrument.

### Threshold sweep at the shipped operating points

| operating point | accept T | P | R | F0.5 [95% CI] | accepted / changed sentences |
|---|---:|---:|---:|---|---|
| gate (mc 0.0) base | — | 0.6630 | 0.4570 | 0.6082 [0.5899, 0.6264] | — |
| gate (mc 0.0) + head | 0.25 (dev-selected, #459) | 0.6719 | 0.4481 | 0.6109 | — |
| **gate (mc 0.0) + head** | **0.50 (sweep argmax)** | **0.7141** | **0.4036** | **0.6189** [0.5991, 0.6383] | 1100 / 680 |
| serving (mc 0.8) base | — | 0.7069 | 0.4093 | 0.6172 [0.5975, 0.6366] | — |
| serving (mc 0.8) + head | 0.25 (dev-selected, #459) | 0.7124 | 0.4082 | 0.6200 [0.6003, 0.6393] | 1300 / 706 |
| **serving (mc 0.8) + head** | **0.50 (sweep argmax)** | **0.7382** | **0.3852** | **0.6238** [0.6040, 0.6431] | 1197 / 706 |

Paired bootstrap on the same 1,312 sentences (incumbent − candidate):
gate + head T=0.5 − gate: F0.5 −0.0107 [−0.0191, −0.0022], p = 0.015;
serving + head T=0.5 − serving: F0.5 −0.0067 [−0.0130, −0.0002], p = 0.043;
serving + head T=0.25 − serving: F0.5 −0.0028 [−0.0050, −0.0009], p = 0.0008.
Both operating points improve with the interval excluding zero. The head
overhead is unchanged from #459 (<0.3 ms/sentence); timing is decode-bound.

### Full calibration sweep with the accept head

Base rows are `MIN_CONFIDENCE` = mc with no head (the existing calibration
sweep); T=0.25 is the W&I+LOCNESS dev-selected threshold from #459; "best"
is the CoNLL-14 sweep argmax, which is T=0.50 at every mc (a flat plateau;
T=0.25 also improves at every mc).

| MIN_CONFIDENCE | base F0.5 | + head T=0.25 F0.5 | + head best T | + head best F0.5 | + head best P / R |
|---:|---:|---:|---:|---:|---|
| 0.0 | 0.6082 | 0.6109 | 0.50 | 0.6189 | 0.7141 / 0.4036 |
| 0.1 | 0.6091 | 0.6114 | 0.50 | 0.6198 | 0.7152 / 0.4040 |
| 0.2 | 0.6091 | 0.6119 | 0.50 | 0.6212 | 0.7162 / 0.4058 |
| 0.3 | 0.6095 | 0.6126 | 0.50 | 0.6209 | 0.7156 / 0.4061 |
| 0.4 | 0.6105 | 0.6128 | 0.50 | 0.6192 | 0.7121 / 0.4068 |
| 0.5 | 0.6126 | 0.6147 | 0.50 | 0.6218 | 0.7166 / 0.4067 |
| 0.6 | 0.6147 | 0.6193 | 0.50 | 0.6217 | 0.7225 / 0.3990 |
| 0.7 | 0.6167 | 0.6202 | 0.50 | 0.6239 | 0.7318 / 0.3924 |
| 0.8 | 0.6172 | 0.6200 | 0.50 | 0.6238 | 0.7382 / 0.3852 |
| 0.9 | 0.6144 | 0.6168 | 0.50 | 0.6224 | 0.7467 / 0.3736 |

Best measured row: 0.6239 at mc 0.7 / T=0.50 (P 0.7318, R 0.3924); at the
shipped mc 0.8, T=0.50 gives 0.6238 (P 0.7382, R 0.3852, higher precision).
The sweep-maximum threshold 0.50 is selected on the same CoNLL-14 gate sweep
that chooses `min_confidence`; the dev-selected threshold 0.25 from #459
gives a smaller, consistent gain (serving 0.6172 → 0.6200, p = 0.0008).

### Verdict against #512

- The port beats the incumbent at the gate (0.6082 → 0.6189, +1.07 pt at
  T=0.50; 0.6109 at the dev-selected T=0.25) and on the calibrated serving
  surface (0.6172 → 0.6238, +0.66 pt at T=0.50; 0.6200 at T=0.25), with the
  paired 95% intervals excluding zero at both operating points.
- The gate target >= 0.65 (GECToR low) is **not met** (best gate 0.6189;
  best calibrated 0.6239). The remaining ~2.6–3.1 points need the n-best /
  contextual rerank stage (Q2 item 2), which is not part of this port.
- Ship status (2027-01-02): shipped on `kotoshu/grammar-en` v0.6.0 as a
  pull request (https://huggingface.co/kotoshu/grammar-en/discussions/1):
  `accept_head.json` (sha256 `7520003004db…f645`) beside `serving.json`
  with `min_confidence` 0.8 and `accept_head` enabled at threshold 0.5.
  Re-measured from that shipped configuration on HF Jobs `cpu-performance`
  (job `k27-q2-ship`, 2027-01-02): serving F0.5 0.6238 (P 0.7382, R 0.3852,
  95% CI [0.6040, 0.6431]; head-on minus head-off serving +0.0067, paired
  95% CI [0.0002, 0.0130], p = 0.043) and paired gate minus serving F0.5
  −0.0157 [−0.0269, −0.0043], p = 0.0046. The gate row stays 0.6082: the
  benchmark harness decodes 0.0-floor gate rows with the accept head
  disabled (`ACCEPT_HEAD=0`), and the fresh gate decode reproduced the
  frozen en_gate counts and attribution byte-for-byte. The frozen benchmark
  rows, counts, attribution, CI, cards and site protocol row are refreshed;
  the gate target >= 0.65 remains open and the n-best / contextual rerank
  stage (Q2 item 2) is the next rung.

## Serving lanes — English ceiling, batching and link to quantization (#517)

Measured 2027-01-02 on HF Jobs `cpu-performance` (x86-64), `ruby:3.4`,
kotoshu 1.0.24 + the `feat/e1-serving-lanes` lib (`GectorDecoder#correct_batch`),
onnxruntime 0.11.9, on the shipped `kotoshu/grammar-en` v0.6.0 artifact
(sha256 `45c1b050…149c701`, 844,761,900 B). All lanes use 4 rounds and
`MIN_CONFIDENCE 0.8` (the artifact's `serving.json`); the script is
`scripts/serving_lane_bench.rb`, which reports decode wall time
per sentence, per-sentence p50/p95 (excluding model load), peak RSS and the
output sha256. Every lane below produced the **same output sha256**
(`57e15c8920a31996512d88fbbb037c294d00ca353f8013ce4d6fc93beebb7a21`), the
CoNLL-14 decode that scores P 0.7069 / R 0.4093 / F0.5 0.6172 with the
official M² scorer; the base lane re-scored to 0.6172 in the same job.

### SentencePiece pruned vocabulary lane (shipped)

The v0.6.0 English path already serves through the slow SentencePiece
tokenizer with a pruned vocabulary: `pieces.json` carries 110,783 pieces
(110,522 normal, 256 byte entries, 3 control, 1 unknown, 1 user; 7,124,902
bytes, sha256 `e7033113697d657b449ac9522e0b62a46f3897b279507b8a5f223fa55ea5b39e`)
with `charsmap.json` through `Kotoshu::Grammar::SpmBpe`; the tokenizer port
is fixture-pinned to HF `DebertaV2TokenizerFast` (`spec/kotoshu/grammar/spm_bpe_spec.rb`)
and the artifact's `parity.json` records ORT-vs-torch fp32 row agreement 1.0
(max abs diff 4e-5) and batched-vs-single row agreement 1.0 (max abs diff
0.0, 60 rows). The frozen gate/serving rows are decoded through this path:
F0.5 0.6082 [0.5899, 0.6264] / 0.6172 [0.5975, 0.6366]. No separate lane
was needed; the served artifact is this lane.

### Batching and threading lanes — full CoNLL-14 (1,312 sentences, 4 rounds)

| lane | BATCH_SIZE | SORT_BATCH | ORT_THREADS | ms/sentence decode | incl load | p50 | p95 | peak RSS |
|---|---:|---|---|---:|---:|---:|---:|---:|
| baseline (shipped default) | 1 | no | default | 160.4 | 166.1 | 146.6 | 336.4 | 3256.7 MB |
| threads 16 | 1 | no | 16 | 153.6 | 158.3 | 143.3 | 323.9 | 3262.6 MB |
| batch 4 | 4 | no | default | 150.0 | 154.2 | 135.6 | 249.0 | 3257.0 MB |
| **batch 8, length-sorted** | 8 | yes | default | **122.7** | **127.4** | 105.1 | 216.2 | 3263.0 MB |
| batch 16, length-sorted | 16 | yes | default | 123.9 | 128.2 | 103.0 | 200.6 | 3276.9 MB |
| **batch 8, length-sorted, threads 16** | 8 | yes | 16 | **122.4** | **126.4** | 104.0 | 215.4 | 3262.4 MB |

Run-to-run/load note: the frozen 2026-12-31 serving row is 157.6 ms/sentence
including load (p50 142.9, p95 314.3, RSS 3296.1 MB); the baseline lane in
this job measured 166.1 (about 5% slower, other jobs were running on the
grid), so compare lanes within the table and against the frozen row with
that caveat. The 256-sentence thread sweep in the same job: default 194.1,
threads 1 = 488.4, 4 = 218.9, 8 = 176.3, 16 = 163.1, 32 = 229.1; batch 4
= 146.8, batch 8 sorted = 130.0, batch 16 sorted = 131.8 ms/sentence.

Adopted: `GectorDecoder#correct_batch` (padding mask 0, id 0, converged
sentences drop out) and `scripts/serving_lane_bench.rb`. Server batching
with length-sorted chunks at batch 8 cuts decode time per sentence from
160.4 to 122.4–122.7 ms (1.31x) with token-identical output and unchanged
peak RSS. Single-request latency (batch 1) improves only to 153.6 ms with
16 threads. **Targets**: <=100 ms/sentence is not met (best measured 122.4
ms decode, 126.4 incl load); <=1 GB peak RSS is not met (3.26 GB); <=250 MB
artifact is not met (844.8 MB). The remaining gap is the encoder itself.

### Quantization / QAT lanes

| lane | status | size | F0.5 | ms/sentence | peak RSS | source |
|---|---|---:|---:|---:|---:|---|
| shipped fp16 + pruned SpmBpe | shipped | 844,761,900 B | 0.6082 gate / 0.6172 serving | 169.2 / 157.6 frozen (160.4 baseline here) | 3255.9 / 3296.1 MB | `grammar-en` v0.6.0 |
| dynamic `quantize_dynamic` | measured negative (not re-run) | — | 0 edits on the gate | — | — | `docs/serving.md` packaging law |
| static W8A8 (QDQ / QOperator) | measured negative (not re-run) | 177.0–205.4 MB on v0.5.0 | edit recall 0.00–0.14 | 28–300 ms/forward | — | `models-fasttext-onnx/docs/static-int8-lane.md` |
| weight-only outlier-protected int8 | measured on v0.5.0, not adopted | 177,830,118 B (1.967x smaller than 349,733,531 B) | 0.5830 vs 0.5835 parity (P 0.6232 / R 0.4637) | forward 5.5x slower | 470.1 MB vs 1444.8 MB | `docs/static-int8-lane.md` |
| weight-only outlier int8 on v0.6.0 | not run (projected) | ~429 MB at the measured 1.967x ratio | — | slower (same 5.5x forward) | — | arithmetic from the measured lane; still 1.7x over the 250 MB ceiling |
| QAT int8 on v0.6.0 | not run — blocked | >= ~422 MB even lossless | — | — | — | no pinned v0.6.0 training checkpoint in the tree; see below |

Why QAT / int8 cannot reach the 250 MB ceiling on v0.6.0: the fp16 artifact
is 844,761,900 B, about 422M parameters at 2 bytes each. At 1 byte/parameter
a lossless int8 copy is ~422 MB, and the non-embedding weights alone
(~309M parameters, after the 110,783 x 1024 embedding = 113.4M parameters)
are ~309 MB — above 250 MB before any embedding, scales or quality loss.
Reaching <=250 MB needs a smaller or distilled encoder (a training
programme, e.g. deberta-v3-base-class <=250 MB) or <=4-bit-class
training/compression; it is not a post-training quantization lane. QAT was
not run: no pinned v0.6.0 training checkpoint is published in the model
repos (only ONNX artifacts) and the public repos carry no checkpoint; the
same-model weight-only PTQ measurements above define the link.

Verdict for #517: the SPM pruned-vocab lane is shipped and measured; the
batching lane is adopted (token-identical, 1.31x decode throughput gain);
the quantization lanes are measured negatives or blocked by parameter-count
arithmetic; none of the three targets (<=250 MB, <=100 ms/sentence, ~1 GB)
is met by this artifact, and closing them requires a trained smaller
encoder.
