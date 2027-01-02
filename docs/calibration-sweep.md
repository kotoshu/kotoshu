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

## n-best rescoring x accept head on grammar-en v0.6.0 — Q2 (#512)

Measured 2027-01-02 on HF Jobs `cpu-performance` (decode/evals) and `l4x1`
(masked-LM scoring of the 4,384-sentence W&I dev set), `ruby:3.4`, kotoshu
1.0.24, onnxruntime 0.11.9, on the unchanged shipped `kotoshu/grammar-en`
v0.6.0 artifact (sha256 `45c1b050…149c701`, 844,761,900 B) with the shipped
#459 linear accept head (`accept_head.json`, sha256 `75200030…f645`, from
the model-repo PR ref). Jobs `k27-sv2-nbest` (`6b3844ab…`),
`k27-sv2-nbest-cont2` (`6b385e82…`); outputs in `rhtse/jobs-artifacts`
bucket `k27-sv2/nbest/`.

Candidates are the gem's `GectorDecoder#correct_nbest` semantics (baseline,
round_stop, flip_keep, flip_label, promote; `top_k=3`, `gray_floor=0.05`,
`max_promote=2`) recorded with per-candidate applied-edit traces by
`models-fasttext-onnx` `scripts/en_stack_decode.rb`: 8,987 candidates for
then 1,312 sentences at MIN_CONFIDENCE 0.0 and 7,719 at 0.8. Every candidate
is scored with distilroberta-base masked-PLL span margins (#460 `SpanPll`,
`lm_total` into the same `delta_channel` units as the #460 pipeline); the
policy is `delta_channel + alpha * lm_total` over filters
{all, no_promote, revert_only} x 12 alphas + `lm_only` (104 policies). The
accept head is the shipped head unchanged and the features are the gem's
59-feature trace (`scripts/en_stack_features.py`).

Instrument checks: greedy 0.6082 / 0.6172 and head T=0.50 0.6238 reproduce
the frozen rows exactly; baseline tokens equal the frozen traces on
1,312/1,312 sentences at both floors; Python features+head match the gem
`AcceptHead` p to 5e-7; the gem's own `correct_nbest` candidate list
(kind, tokens, delta_channel) and channel-only `select_nbest` agree with
the harness on the sample; all emitted systems match `m2scorer.py`.

### CoNLL-14 (1,312 sentences, official M² scorer)

| operating point | knobs | P | R | F0.5 [95% CI] | vs frozen |
|---|---|---:|---:|---|---|
| gate (mc 0.0) frozen | headless | 0.6630 | 0.4570 | 0.6082 [0.5899, 0.6264] | — |
| gate + shipped head | T 0.50 | 0.7141 | 0.4036 | 0.6189 [0.5991, 0.6383] | +1.07 |
| gate: channel-only `select_nbest` | no scorer | 0.6710 | 0.4472 | 0.6100 | +0.18 |
| gate: channel-only + head | T 0.50 | 0.7157 | 0.4045 | 0.6203 | +0.14 over 0.6189 |
| gate: n-best alone (dev) | total\|no_promote\|a0.75 | 0.6818 | 0.4514 | 0.6186 | +1.04 |
| gate: n-best -> gate (dev, independent) | same, T 0.25 | 0.6876 | 0.4421 | 0.6189 | +1.07 |
| **gate: n-best -> gate (dev, joint gate_filtered)** | revert_only\|a1.5, T 0.35 | 0.7027 | 0.4290 | **0.6232** [0.6043, 0.6418] | **+1.50** |
| gate: CoNLL grid best (reference) | revert_only\|a5.0, T 0.50 | 0.7408 | 0.3925 | 0.6292 | +2.10 |
| serving (mc 0.8) base frozen | head off | 0.7069 | 0.4093 | 0.6172 [0.5975, 0.6366] | — |
| serving + shipped head | T 0.50 | 0.7382 | 0.3852 | 0.6238 [0.6040, 0.6431] | — |
| serving: channel-only `select_nbest` | no scorer | 0.7069 | 0.4093 | 0.6172 | no-op (0 changed) |
| serving: n-best alone (dev) | revert_only\|a3.0 | 0.7510 | 0.4000 | 0.6389 [0.6195, 0.6582] | +1.51 over 0.6238 |
| **serving: n-best -> gate (dev, independent)** | revert_only\|a3.0, T 0.40 | 0.7623 | 0.3912 | **0.6408** [0.6208, 0.6602] | **+1.70** |
| serving: n-best -> gate (dev, joint) | revert_only\|a3.0, T 0.35 | 0.7589 | 0.3940 | 0.6403 | +1.65 |
| serving: gate_filtered (dev, joint) | revert_only\|a3.0, T 0.35 | 0.7570 | 0.3965 | 0.6405 | +1.67 |
| serving: CoNLL grid best (reference) | revert_only\|a3.0, T 0.25 | 0.7555 | 0.3993 | 0.6411 | +1.73 |

Dev knobs were selected on W&I+LOCNESS dev only (4,384 sentences, same
policies/thresholds): widev greedy 0.5285 (mc 0.0) / 0.5354 (mc 0.8);
dev-selected n-best policy `total|no_promote|a0.75` (mc 0.0; dev 0.5393,
gate T 0.25) and `total|revert_only|a3.0` (mc 0.8; dev 0.5472, gate T 0.40);
"independent" combines the n-best-alone dev policy with the gate-alone dev
threshold, "joint" is the best dev combo. CoNLL 2-fold parity CV: gate
n-best 0.6251, n-best -> gate independent 0.6292 (joint 0.6267); serving
n-best 0.6389, n-best -> gate independent 0.6380 (joint 0.6392). Paired
sentence bootstrap (10,000 replicates, seed 20260102, candidate minus
incumbent): serving n-best+head dev minus shipped serving +0.0169
[0.0097, 0.0245], p < 0.0001; serving n-best alone minus shipped serving
+0.0151 [0.0072, 0.0233]; serving base vs n-best+head +0.0236 [0.0162,
0.0310]; gate dev joint minus frozen gate +0.0150 [0.0076, 0.0223],
p = 0.0002.

Oracles (upper bounds): candidate-set oracle (per sentence the best
candidate by sentence M² F0.5) 0.7604 gate / 0.7693 serving; gold-knowledge
sentence gate on the greedy decode (clean / net) 0.6466 / 0.6717 gate and
0.6557 / 0.6705 serving; on the dev-selected n-best set 0.6563 / 0.6760
(gate) and 0.6787 / 0.6998 (serving).

### Verdict (#512)

- The shipped surface improves without retraining: serving 0.6238 ->
  0.6408 at the dev-selected operating point (+1.70 pt) and the gate row
  0.6082 -> 0.6232 at the dev-selected joint point (+1.50 pt; 0.6189 with
  independent knobs). The gate target >= 0.65 is **not met** (best gate
  0.6232 dev-selected; 0.6296 CoNLL-tuned reference) — ~2.0-2.7 pt remain.
- The win needs the masked-LM scorer hook. The gem's channel-only
  `#select_nbest` gains +0.18 pt on the gate (0.6082 -> 0.6100; + head
  T 0.50 0.6203) and is a no-op at the serving floor 0.8 (every fired edit
  has confidence >= 0.8 and promote deltas are negative; 0 of 1,312
  sentences change). The scorer is an external distilroberta-base model
  (license not evaluated here), injected as the `select_nbest` callable.
- Cost: n-best decode is 1.36-1.38x the greedy decode (24-sentence sample,
  32 threads); masked-LM scoring adds 0.27-0.45 s/sentence wall for all
  candidates on 32 vCPU (0.45 at mc 0.0, 0.27 at mc 0.8) or mean 20-30
  ms/sentence on one NVIDIA L4 (bf16, batch 64); accept-head features +
  head ~0.2-0.26 ms/sentence over all candidates. Not a latency win.
- Not shipped: the rescoring stage is a measured candidate and is not
  enabled in `grammar-en`'s `serving.json`. Report:
  `models-fasttext-onnx` `eval/reports/en-nbest-v060.json` (full grids,
  matrices, dev selection, CV, oracles, latency).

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
| static W8A8 (QDQ / QOperator) | measured negative | 177.0–205.4 MB on v0.5.0; 427,032,480 B on v0.6.0 | edit recall 0.00–0.14 (v0.5.0); 0.333 on v0.6.0 (7/100 collapse) | 28–300 ms/forward | — | `models-fasttext-onnx/docs/static-int8-lane.md` |
| weight-only outlier-protected int8 | measured on v0.5.0, not adopted | 177,830,118 B (1.967x smaller than 349,733,531 B) | 0.5830 vs 0.5835 parity (P 0.6232 / R 0.4637) | forward 5.5x slower | 470.1 MB vs 1444.8 MB | `docs/static-int8-lane.md` |
| **weight-only outlier int8 on v0.6.0** | **measured from the training checkpoint** | **428,821,955 B (1.970x smaller than 844,761,900 B)** | **0.6062 gate / 0.6183 serving base** (fp16 0.6082 / 0.6172; Δ −0.0020 / +0.0011) | **632–656 ms/sent perf slice (5.1–5.6x); full decode 1,157–1,286 s vs 206–250 s** | **1,045–1,047 MB vs 3,256 MB** | `docs/static-int8-lane.md` v0.6.0 section |
| QAT int8 on v0.6.0 | not run — arithmetic blocker | >= ~422 MB even lossless | — | — | — | QAT does not change the parameter count; see below |

v0.6.0 checkpoint: `rhtse/jobs-artifacts` bucket
`gec/deberta-en-large-merged/r1s2/final/model.safetensors` (sha256
`7e6f99f9…e9745`) is reachable. Re-running `prune_export_hf.py` on it gives
`pieces.json` sha256 `e7033113…5b39e` (identical to the shipped file) and an
fp16 export numerically identical to the shipped ONNX on 50 clean sentences
(word agreement 1.0, max abs logit diff 0.0). Measured on CoNLL-14 through
the shipped gem/decode path (kotoshu 1.0.24, 4 rounds): gate (mc 0.0) fp16
0.6082 (P 0.6630 / R 0.4570, 250.1 s, 3,255.7 MB) vs int8 0.6062 (P 0.6614
/ R 0.4545, 1,285.5 s, 1,046.8 MB), Δ F0.5 −0.0020, outputs differ on
25/1,312 sentences; serving base (mc 0.8) fp16 0.6172 (P 0.7069 / R 0.4093,
206.1 s, 3,256.5 MB) vs int8 0.6183 (P 0.7070 / R 0.4116, 1,157.2 s,
1,045.2 MB), Δ +0.0011, 17/1,312 outputs differ. Static W8A8
(`qdq_quint8_pct_pad_inonly`) collapses as on v0.5.0; the outlier-protected
weight-only form holds parity at 2x size, 3.1x lower peak RSS (≈1.05 GB)
but 5.1–5.6x slower decode. It still misses the 250 MB ceiling by 1.72x
and the <=100 ms ceiling by ~6x. Details and the sweep JSON:
`models-fasttext-onnx/docs/static-int8-lane.md`.

Why QAT / int8 cannot reach the 250 MB ceiling on v0.6.0: the fp16 artifact
is 844,761,900 B, about 422M parameters at 2 bytes each. At 1 byte/parameter
a lossless int8 copy is ~422 MB, and the non-embedding weights alone
(~309M parameters, after the 110,783 x 1024 embedding = 113.4M parameters)
are ~309 MB — above 250 MB before any embedding, scales or quality loss.
QAT does not change the parameter count, so it cannot reach 250 MB on this
encoder either; reaching it needs a smaller or distilled encoder or
<=4-bit-class training/compression.

### Smaller-encoder student — deberta-v3-base prefix (#517)

The 250 MB / <=100 ms / ~1 GB targets require a smaller encoder. A
`microsoft/deberta-v3-base` tagger (187.7M params) was started on the same
2,795,005-row v0.6.0 recipe corpus with the v0.6.0 hyperparameters
(rounds 1, 4+2 epochs, keep 0.3, enc-lr 1e-5, head-lr 1e-4, batch 16,
max-len 96, top-labels 5000, bf16; `scripts/train_gector_hf.py` from the
kotoshu-code snapshot) on one H200 (job `k27-sv2-student-base`
`6b3844f5…`). Measured throughput: 23.65 steps/s (163,023 steps in
6,893 s; 1 epoch = 174,688 steps = 2.05 h; the full 6-epoch recipe is
1,048,128 steps = 12.3 h on one H200, not finished inside the timebox).
Two stage-1 prefix snapshots (80,000 and 160,000 steps) were exported with
`prune_export_hf.py` (corpus keep 110,783 pieces; `--max-pieces 48000` =
48,258 and `--max-pieces 32000` = 32,258; the checkpoint id2label map
equals the shipped v0.6.0 `labels.json`) and decoded on CoNLL-14 through
the gem serving lane (kotoshu 1.0.25, `GectorDecoder#correct_batch`,
BATCH_SIZE 8 length-sorted, 8 threads, 4 rounds; single-sentence lane
BATCH_SIZE 1, 32 threads):

| checkpoint | artifact | size | gate mc 0.0 F0.5 | best mc F0.5 | batch-8 ms/sent | single ms/sent | peak RSS |
|---|---|---:|---:|---:|---:|---:|---:|
| 80,000 steps (0.46 ep) | full | 349,748,974 B | 0.5373 (P 0.6181 / R 0.3528) | 0.5436 (mc 0.2) | 76.0 | 121.0 | 1,360–1,476 MB |
| 80,000 | cap48k | 253,710,573 B | 0.5249 | 0.5249 (mc 0.0) | 77.9 | — | 1,182–1,278 MB |
| 80,000 | cap32k | 229,134,573 B | 0.5102 | 0.5102 (mc 0.0) | 80.2 | — | 1,177–1,200 MB |
| 160,000 steps (0.92 ep) | full | 349,748,974 B | 0.5706 (P 0.6544 / R 0.3774) | 0.5706 (mc 0.0) | 73.8 | 122.6 | 1,412–1,494 MB |
| 160,000 | cap48k | 253,710,573 B | 0.5611 (P 0.6427 / R 0.3721) | 0.5611 (mc 0.0) | 76.0 | — | 1,182–1,307 MB |
| 160,000 | cap32k | 229,134,573 B | 0.5526 (P 0.6314 / R 0.3685) | 0.5526 (mc 0.0) | 79.3 | — | 1,163–1,233 MB |

Batch-8 column is the mc 0.0 lane (52.1–79.3 ms/sentence over the full
10-point sweep; the calibrated sweep peaks at mc 0.0 for the prefixes).
F0.5 rises 0.5373 -> 0.5706 (+3.33 pt) between 80k and 160k steps at the
gate floor; the full artifact is below the frozen gate row 0.6082 by
3.76 pt and the serving row 0.6172 by 4.66 pt, so the accuracy targets are
not met by this prefix. The size and latency arms move: cap32k is 229.1 MB
(<=250 MB met), all three meet <=100 ms/sentence at batch 8 (batch 1 is
121–123 ms/sent), and peak RSS is 1.16–1.49 GB (the ~1 GB target is not
met). The 160,000-step snapshot stays in the bucket
(`k27-sv2/student-base/ckpt/r1s1/latest`); the remaining ~0.33 epoch of
stage 1 plus stage 2 (KEEP-weighted, LR/10) are the follow-up, projected
at ~10.4 h on one H200. Report:
`models-fasttext-onnx` `eval/reports/en-student-base-v060.json`.

Verdict for #517: the SPM pruned-vocab lane is shipped and measured; the
batching lane is adopted (token-identical, 1.31x decode throughput gain);
the v0.6.0 checkpoint int8 lane is a measured 429 MB / 1.05 GB RSS parity
point at 5-6x latency; the deberta-v3-base student prefix meets the size
(cap32k, 229 MB) and batch-8 latency (49–80 ms) arms but not the accuracy
(best gate 0.5706 at 160k steps) or ~1 GB RSS arms. None of the three
targets is met together by any shipped or measured artifact; closing them
requires finishing the smaller-encoder training run.
