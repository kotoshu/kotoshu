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
