#!/usr/bin/env python3
"""Build GECToR rows from the UA-GEC corpus (CC BY 4.0, grammarly/ua-gec).

UA-GEC ships as M2: one source sentence per block plus token-span edits
per annotator.  For every (sentence, annotator) pair with edits this
script applies the annotator's edits to the source tokens and runs
gector_prep.extract() on the result — the same labeling every other
corpus in the factory goes through (build_zh_real_gector.py's char-diff
projection is zh-specific; UA-GEC is whitespace-tokenized already).

Leak guard: --test-m2 drops any row whose source sentence also occurs
in the frozen test M2 and reports the count (the UA-GEC official splits
share a few short sentences; they are excluded, never trained on).

Usage:
  python3 scripts/build_uagec_gector.py \
      --m2 ua-gec/data/gec-only/train/gec-only.train.m2 \
      --test-m2 ua-gec/data/gec-only/test/gec-only.test.m2 \
      --out ~/.cache/kotoshu-gec/corpora/uk_real_gector.jsonl \
      [--mix ~/.cache/kotoshu-gec/corpora/deberta-uk_gector.jsonl] \
      [--mix-out ~/.cache/kotoshu-gec/corpora/deberta-uk-real-mix_gector.jsonl]
"""
import argparse
import collections
import hashlib
import json
import os
import random
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)
from gector_prep import extract  # noqa: E402

MAX_TOKENS = 90  # gector_prep.main's sentence cap


def load_m2(path):
    """m2scorer.load_annotation's walk (blocks split on blank lines)."""
    sources, gold_edits = [], []
    block = []

    def flush():
        if not block:
            return
        sentence = [line[2:].strip() for line in block if line.startswith("S ")]
        if sentence:
            annotations = collections.defaultdict(list)
            for line in block[1:]:
                if not line.startswith("A "):
                    continue
                f = line[2:].split("|||")
                start, end = int(f[0].split()[0]), int(f[0].split()[1])
                if f[1] == "noop":
                    continue
                corr = f[2].strip()
                corr = "" if corr == "-NONE-" else corr
                annotations[int(f[5])].append((start, end, corr))
            for s in sentence:
                sources.append(s)
                gold_edits.append(dict(annotations))

    for line in open(path, encoding="utf-8").read().splitlines(True):
        if line.strip() == "":
            flush()
            block = []
        else:
            block.append(line)
    flush()
    return sources, gold_edits


def apply_edits(tokens, edits):
    """Apply non-overlapping edits in order; return (target tokens, count)."""
    eds = sorted(edits, key=lambda e: (e[0], e[1]))
    out, pos, applied, skip = [], 0, 0, 0
    while pos <= len(tokens):
        while eds and eds[0][0] == pos and eds[0][1] == pos:
            out.extend(eds[0][2].split())
            applied += 1
            eds.pop(0)
        if pos == len(tokens):
            break
        if eds and eds[0][0] == pos:
            end, corr = eds[0][1], eds[0][2]
            eds.pop(0)
            if end > len(tokens):
                skip += 1
            else:
                out.extend(corr.split())
                applied += 1
                pos = end
                continue
        # drop edits that overlap what was already applied
        if eds and eds[0][0] < pos:
            eds.pop(0)
            skip += 1
            continue
        out.append(tokens[pos])
        pos += 1
    skip += len(eds)
    return out, applied, skip


def decoder_apply(tokens, labels):
    """Kotoshu::Grammar::GectorDecoder#correct, one round: gated labels
    applied right-to-left, a $DELETE skipped when the token on its left
    carries a $MERGE (the merge consumes it).  None when a label cannot
    be applied — the exact-restore gate fails on either."""
    out = list(tokens)
    merging = {i for i, lab in enumerate(labels) if lab.startswith("$MERGE_")}
    for i in range(len(labels) - 1, -1, -1):
        lab = labels[i]
        if i >= len(out):
            return None
        if lab == "$KEEP":
            continue
        if lab == "$DELETE":
            if i > 0 and (i - 1) in merging:
                continue
            del out[i]
        elif lab.startswith("$REPLACE_"):
            out[i] = lab[len("$REPLACE_"):]
        elif lab.startswith("$APPEND_"):
            out[i + 1:i + 1] = lab[len("$APPEND_"):].split()
        elif lab.startswith("$MERGE_"):
            if i + 1 >= len(out):
                return None
            out[i] = lab[len("$MERGE_"):]
            del out[i + 1]
        elif lab == "$TRANSFORM_CASE_CAPITALIZE":
            out[i] = out[i][:1].upper() + out[i][1:].lower()
        elif lab == "$TRANSFORM_CASE_LOWER":
            out[i] = out[i].lower()
        else:
            return None
    # grammar_gector_decode.rb writes corrected.join(" "): a multi-word
    # $REPLACE value is one array element but two whitespace tokens
    # on the line, which is what the M2 scorer compares.
    return " ".join(out).split()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--m2", required=True)
    ap.add_argument("--test-m2", default="")
    ap.add_argument("--out", required=True)
    ap.add_argument("--mix", default="")
    ap.add_argument("--mix-out", default="")
    ap.add_argument("--seed", type=int, default=20261230)
    a = ap.parse_args()

    sources, gold_edits = load_m2(a.m2)
    test_sources = set(load_m2(a.test_m2)[0]) if a.test_m2 else set()
    test_overlap_unique = len({s for s in sources if s in test_sources})

    rows = []
    kinds = collections.Counter()
    stats = collections.Counter()
    seen_rows = set()
    for sent, by_ann in zip(sources, gold_edits):
        tokens = sent.split()
        if not tokens or len(tokens) > MAX_TOKENS:
            stats["skipped_len"] += 1
            continue
        if sent in test_sources:
            stats["leak_hits"] += 1
            continue
        for ann in sorted(by_ann):
            target, applied, skip = apply_edits(tokens, by_ann[ann])
            stats["edits_skipped_overlap"] += skip
            if not applied or not target or target == tokens:
                continue
            labels = extract(tokens, target)
            if all(l == "$KEEP" for l in labels):
                stats["skipped_all_keep"] += 1
                continue
            key = (tuple(tokens), tuple(labels))
            if key in seen_rows:
                stats["skipped_dup"] += 1
                continue
            seen_rows.add(key)
            # exact-restore gate: the decoder must rebuild the annotator's
            # target from the labels (labeling/decoding mismatch fails here)
            if decoder_apply(tokens, labels) != target:
                stats["restore_failed"] += 1
                continue
            rows.append({"src_tokens": tokens, "labels": labels})
            for l in labels:
                if l != "$KEEP":
                    kinds[l.split("_")[0]] += 1
    if test_sources and test_overlap_unique > 0.05 * len(test_sources):
        sys.exit(f"LEAK: {test_overlap_unique} train sentences occur in the test M2")

    edits = sum(kinds.values())
    mean = edits / max(1, len(rows))
    del_share = kinds["$DELETE"] / max(1, edits)
    print(json.dumps({
        "rows": len(rows), "edits": edits, "edits_per_sentence": round(mean, 3),
        "label_kinds": dict(kinds), "delete_share": round(del_share, 4),
        "stats": dict(stats),
        "test_overlap_unique_sentences_dropped": test_overlap_unique,
        "test_sentences": len(test_sources),
    }), flush=True)
    # the factory's label-density gate (factory/run.py _label_density_gate)
    if mean > 5.0:
        sys.exit(f"GATE FAIL: mean edits/sentence {mean:.2f} > 5.0")
    if del_share > 0.30:
        sys.exit(f"GATE FAIL: $DELETE share {del_share:.3f} > 0.30")

    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    with open(a.out, "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    print(f"wrote {len(rows)} rows -> {a.out}", flush=True)

    if a.mix:
        mixed = []
        for line in open(a.mix, encoding="utf-8"):
            if line.strip():
                mixed.append(line.rstrip("\n"))
        mix_n = len(mixed)
        mixed.extend(json.dumps(r, ensure_ascii=False) for r in rows)
        random.Random(a.seed).shuffle(mixed)
        out = a.mix_out or a.out.replace("_gector.jsonl", "_mix_gector.jsonl")
        with open(out, "w", encoding="utf-8") as f:
            for line in mixed:
                f.write(line + "\n")
        h = hashlib.sha256(open(out, "rb").read()).hexdigest()
        print(f"wrote {len(mixed)} rows ({mix_n} pack + {len(rows)} real) -> {out} "
              f"sha256 {h}", flush=True)


if __name__ == "__main__":
    main()
