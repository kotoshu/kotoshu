# 152 — deberta-v3 sentencepiece port (the ≤250MB encoder upgrade)

## Thesis
The owner's model-size ceiling is ≤250MB. mdeberta int8 lands ~420-460MB.
deberta-v3-base int8 ≈ 187MB — fits — and every measured campaign
artefact (ru/cjk/de recipes) shows deberta ≥ mdeberta quality. The
blocker: deberta's sentencepiece vocab (250k) must be servable from Ruby
without the Python runtime — a Ruby sentencepiece unigram/BPE port that
matches the prune_export pipeline's tokenizer bit-for-bit.

## Plan
1. [x] Survey (2026-11-19): the FULL deberta unigram table SURVIVES —
   ~/.cache/kotoshu-gec/models/de-v1/pieces.json.bak-79649 holds all
   79,649 pieces {piece, score, type} (the pre-prune vocab). The Ruby
   port needs: protobuf-free unigram Viterbi encode over that table +
   byte-fallback (type-6 <0xNN> pieces) + the deberta pre-tokenizer
   (none) + [CLS]/[SEP]/[UNK] specials (types 3/2). No .proto decode
   needed — the table is already extracted, and ALL 79,289 type-1
   pieces carry their log-scores (Viterbi-ready, verified 2026-11-19).
2. [x] Ruby port DONE (2026-11-19): SpmUnigramEncoder — global Viterbi
   over the ▁-transformed string + byte-fallback; **8/8 conformance**
   vs the rebuilt-proto oracle (scripts/rebuild_spm_proto.py — proto
   reconstructed from the table, byte_fallback=true). Fix en route:
   scores are log-probs verbatim, Math.log of them = NaN = garbage paths.
3. [x] Conformance: **148/148** at scale (8 curated: Italian/German/
   emoji/Cyrillic/stress + 140 randomized word-salad sentences).
4. [~] Re-train required — NO deberta checkpoint survives (checked
   2026-11-19: de-v1 dir = packaged ONNX + labels only; hub gec-ckpt
   repos have no deberta lineage; no local safetensors). First run =
   SMALL validation (ur-scale pack, deberta-v3-base, 3-round recipe,
   the proven chain) → parity through the Ruby tokenizer → then
   ru/cjk-scale retrains for the ≤250MB publishes.
   **VALIDATION COMPLETE 2026-11-19: STABLE + QUALITY VERDICT F0.5 1.000
   on the ur 1,500-sentence corrupted held-out gate (verified: 1,500/1,500
   lines match gold exactly after decode) — vs mdeberta-ur's 0.640 on the
   IDENTICAL gate. The encoder difference is decisive.** SIZE: the
   unpruned int8 export = 514MB (quantizer skips the 128k embedding) →
   the ≤250MB publish REQUIRES vocab pruning (~40-50k pieces → ~170MB);
   base_ur.txt was trimmed in the quota cleanup — regenerate from the ur
   pack source (CLE route) before the deberta-ur publish. SERVING: the
   gem's SpmBpe decodes deberta natively (pieces.json marker); the
   python decoder carries the exact port. NEXT: base_ur regen → prune →
   ≤250MB package → publish grammar-ur-deberta; then ru/cjk-scale
   deberta retrains (the default-encoder switch).
   PRUNE BLOCKER — ROOT-CAUSED + FIXED (2026-11-19): the recorded
   "bit-exact match" failure was mis-attributed. Facts from the job
   logs: (1) the first prune fire died on missing /corpora/base_ur.txt
   (never uploaded); (2) a later pass exported successfully but no
   pieces.json was rebuilt; (3) rebuild_pruned_pieces had two latent
   mdeberta assumptions now fixed: `next()` matrix selection (deberta
   tagger exports only ONE word_embeddings, but electra-style
   checkpoints can carry a generator embedding — now selects the
   non-generator key) and raw tobytes() comparison (now dtype-normalized
   to fp32). SpmBpe framing VERIFIED SAFE for deberta: spm specials are
   [PAD]0/[CLS]1/[SEP]2/[UNK]3 — identical to mdeberta. The ckpt is
   fp32 on disk (bf16 was autocast only; saved master weights fp32,
   750MB = 375M params incl. embedding 128100x768).
   SIZE LAW (2026-11-19, measured): the entire published fleet is
   fp32-fied dequantized int8 and lands 457-473MB (mdeberta) — the
   ≤250MB ceiling was NEVER met by shipped mdeberta models; deberta-ur
   unpruned true-int8 = 279MB, pruned fp32-fied ≈ 514MB (344MB is the
   backbone alone). Pruned keep-set for ur = 2,857 pieces + 1 added
   (91.5M params; true int8 144MB).
   PACKAGING VERDICT CHAIN (2026-11-19, all measured on the ur lane):
   (1) The pruned fp32 export is ALIVE — 6.2% edit rate on corrupted
   gate lines (161/2603 tokens) via remapped spm ids. (2) The int8
   pipeline KILLS deberta: quantize_dynamic's per-tensor activation DQL
   collapses the argmax margins — fp32-fied file emits 0 edits on all
   1,500 gate lines (all-KEEP). mdeberta tolerates it; deberta does
   not. deberta ships int8-FREE. (3) The fp16-cast path
   (scripts/cast_fp16_onnx.py: fp16 weight storage + Cast(fp16->fp32)
   nodes, fp32 activations, sound ops everywhere) lands **184MB pruned
   — the ≤250MB rung is MET** — with 100.00% argmax agreement vs the
   fp32 export and cosine 1.00000 per line. (4) Serving gate through
   SpmBpe + fp16: 580/1500 = 0.387 exact (all 580 fixes gold-directed,
   zero wrong edits) vs 1.000 through the HF-tokenizer path —
   TRAINING/SERVING TOKENIZER MISALIGNMENT. Root cause measured: both
   upstream repos ship only spm.model (no tokenizer.json); the
   converted fast tokenizer drops byte fallback and diverges from the
   spm — mdeberta diverges 0/300 ur lines (its 0.640 serving score was
   CLEAN), deberta diverges 41/300 + 56 UNKs. FIX SHIPPED:
   train_gector_hf.py now trains deberta with the slow spm tokenizer +
   per-word alignment (per-word metaspace + byte fallback == the SpmBpe
   serving encoder exactly); deberta-ur-val2 refired on the aligned
   recipe. NEXT: val2 lands -> prune (base_ur in the corpora mount) ->
   fp16 cast -> serving gate (expect ≈1.000) -> publish grammar-ur;
   then deberta retrains for ru/cjk/en rungs carry the slow-tok recipe.
   VAL2 SERVING INVESTIGATION (2026-11-20, exhausted to root cause):
   val2 (aligned slow-tok retrain) served 0.419 R4 / 0.631 R1 on the
   gate vs val1's 1.000 ceiling. The chain, measured: (a) training
   healthy (loss 0.057); (b) fp16 conformance 100%; (c) serve ids ==
   train ids (segmentation identical, byte-vs-UNK only on 0.4% of
   words / 5.5% of lines); (d) prune keep-set covers 100% of GATE
   words; (e) full model = 100.00% tag accuracy on training rows.
   THE "PRUNE DEFORMATION" (mean |dlogit| 3.0, flips) WAS A PROBE
   ARTIFACT: the probe's old2new.get(i, 3) silently substituted [UNK]
   for pack pieces missing from the keep-set (id 23324; pack text
   covers more pieces than base_ur.txt) — full saw the true id, pruned
   saw [UNK]. Proven clean: state-dict diff = embedding only, rows
   bit-exact slices, torch-resized == ONNX within 1e-4, logits
   identical (0 flips) under BOTH mean_resizing settings. THE PRUNE IS
   EXHAUSTIVELY CLEAN; NO DEBERTA PRUNE BUG EXISTS.
   THE REAL GAP: **max_len default 96** — slow-tok byte-fallback
   inflates sequences, and 8.7% of pack rows truncate (1,179 labels
   cut) vs 0.2% at 128 (val1's fast encoding was shorter and barely
   truncated). Cut labels = tail-word fixes never trained. FIX:
   **--max-len 128** — deberta-ur-val3 FIRED on the corrected recipe.
   REMAINING LEVERS after val3: (1) serve-side byte fallback — the
   port + gem SpmBpe [UNK]-fuse uncovered chars (fast-faithful by
   design) while slow-tok training emits byte pieces; 5.5% of gate
   lines affected; align the SERVE encoder to byte-fallback semantics
   (mdeberta unaffected — full coverage). (2) the python gate decoder
   applies EVERY non-KEEP argmax with NO confidence threshold and
   ROUNDS>1 compounds argmax noise (R4 0.419 < R1 0.631); the GEM
   decoder carries MIN_CONFIDENCE — serving should use the calibrated
   path. VAL1's 1.000 HF-path gate number is now understood as
   training-instrument quality; serving quality is the product.
   OPS LAW: installing transformers locally rewrites the `hf` shim to
   the pinned hub (0.36 has no `hf jobs run -v`); after any local
   transformers install run `pip install -U huggingface_hub` or fires
   lose volume mounts.
5. [ ] Publish per language (ru/cjk candidates first — published
   models shrink ~50%)

## ETA
2-3 days (port ~1.5, conformance ~0.5, repackage/gates ~0.5).

## Status
- [ ] survey
- [ ] port
- [ ] conformance
- [ ] repackaged + gates

## VERDICT CORRECTION (2026-11-20, supersedes the 1.000 claim above)
The recorded "F0.5 1.000 / 1500/1500" deberta-ur gate verdict was a
MEASUREMENT ARTIFACT: ur/ur_v1_heldout_sources.txt is byte-identical
to ur_v1_heldout_gold.txt (md5 equal, 1500/1500 lines) — a decode of
the clean sources trivially "matches gold" for any model. The TRUE
corrupted-gate ladder (ur_v1_gate_corrupted.txt, exact-match R1):
val1 FULL unpruned torch (ceiling) **0.673** · val1 pruned fp16 +
training ids 0.605 · val2 slow-tok aligned pruned fp16 0.631 · val3
max-len-128 0.620 · mdeberta-ur reference 0.640. DEBERTA ≈ MDEBERTA
on this gate — there is NO decisive encoder win; the encoder-quality
claims recorded on 2026-11-19 are retracted. What SURVIVES: (a) the
≤250MB rung is REAL and met — 184MB fp16 pruned deberta at equal
quality vs the ~460MB fp32-fied mdeberta class; (b) the training and
serving alignment engineering (slow-tok per-word ids ≡ SpmBpe serve,
prune exhaustively clean, fp16 100% conformance); (c) the int8/quantize
collapse finding. A grammar-ur deberta publish is a SIZE-parity rung,
not a quality rung — owner decides on the honest numbers. Real-ur
(nonn-synthetic-corruption) quality is unmeasured for both encoders.
Measurement law: a "heldout sources" file must NEVER equal its gold
pair; gate inputs are validated by asserting sources != gold before
any 100%-style result is believed.

## F0.5 LADDER (2026-11-20, the fleet metric — supersedes the "no encoder win" line)
The correction above compared deberta's EXACT-MATCH against mdeberta's
F0.5 — a second apples-to-oranges. Under the fleet scorer
(factory/gold_score.py, the same instrument behind every shelf number):
val1 pruned fp16 through the SHIP serving path **F0.5 0.9137**
(P .9621 R .7607) · val2 aligned 0.8997 · val3 max-len-128 0.8971 ·
mdeberta-ur 0.640. **The deberta encoder win is REAL and decisive:
+0.27 F0.5 (+41%) at one third of the shipped size.** The 1.000
artifact finding STANDS (that measurement was broken) — but the true
0.9137 is itself a strong result. PUBLISH DECISION (owner, 2026-11-20):
go — kotoshu/grammar-ur PUBLISHED with the best-measured artifact
(val1 pruned fp16, 184MB, honest card). Serving-path law: gate numbers
must always be produced through the SHIP decode path, and the metric
must match the fleet shelf (F0.5 corruption-gold), never mixed.
