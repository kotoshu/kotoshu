"""Build the ja-v4 corpus: the ja-v1 mix rows plus the suika-corrected
ja-v3 DeepSeek rows (#481).

ja-v1 (`corpora/ja-v1_gector.jsonl`, 348,938 rows) is the cjk v11 mix's
ja split (scripts/split_cjk_by_language.py): 174,477 unique corrupted
sentences, every one stored twice as adjacent exact-duplicate rows
(174,461 duplicate pairs + 16 singletons), tokenized with the v11 mix's
tokenizer (26.1 tokens/sentence, 1.81% of tokens > 20 chars).

ja-v3 (`corpora/ja-v3_gector.jsonl`, 47,358 rows, sha256 49268f44...) is
the suika re-segmentation of the DeepSeek-teacher-verified ja_v2 pairs
(scripts/ja_v3_reseg_prep.{rb,py}; 44.83 tokens/sentence, 0.26% > 20
chars). 47,349 of its rows share the corrupted text of a ja-v1 row — the
same base_ja_clean sentences through the corruption pipeline, with an
identical reconstructed clean target — but under suika tokens (0 rows
share a token list with ja-v1; they are tokenization variants, not row
duplicates). 9 ja-v3 rows are new sentences; ja-v3 itself carries 2
exact duplicate rows.

Union modes:
  concat  (default, #481 union): ja-v1's rows verbatim, then ja-v3's
          rows deduplicated by corrupted text within the added pool
          (2 duplicate rows dropped; 348,938 + 47,356 = 396,294 rows).
          The same sentence may appear under both tokenizations; the
          suika row is the point of the union.
  strict  source-text dedupe across pools with ja-v1 priority: ja-v1's
          rows + only the 9 ja-v3-only sentences (348,947 rows) — this
          collapses the union to ja-v1 plus 9 rows.

Runs the factory `_label_density_gate` on the output and writes the
health stats to `<out>.stats.json` and the sha256 sidecar `<out>.sha256`.

Usage:
  python3 scripts/ja_v4_union_prep.py \
      --v1 ~/.cache/kotoshu-gec/corpora/ja-v1_gector.jsonl \
      --v3 ~/.cache/kotoshu-gec/corpora/ja-v3_gector.jsonl \
      --out ~/.cache/kotoshu-gec/corpora/ja-v4_gector.jsonl
"""

from __future__ import annotations

import argparse
import collections
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

V1_ROWS = 348938
V3_ROWS = 47358
V3_SHA256 = "49268f44e75d786efb7044eb0901266113de7da64d3ded9da5a2f354f2420ffd"


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def corrupted_text(row):
    """The GECToR source side: the corrupted sentence raw text."""
    return "".join(row["src_tokens"])


def read_lines(path):
    with open(path, encoding="utf-8") as fh:
        return [line for line in fh if line.strip()]


def build(v1_path, v3_path, out_path, mode):
    v1_lines = read_lines(v1_path)
    v3_lines = read_lines(v3_path)
    if len(v1_lines) != V1_ROWS:
        sys.exit(f"{v1_path}: {len(v1_lines)} rows, expected {V1_ROWS}")
    if len(v3_lines) != V3_ROWS:
        sys.exit(f"{v3_path}: {len(v3_lines)} rows, expected {V3_ROWS}")
    v3_sha = sha256_file(v3_path)
    if v3_sha != V3_SHA256:
        sys.exit(f"{v3_path}: sha256 {v3_sha}, expected {V3_SHA256}")

    v1_keys = {corrupted_text(json.loads(line)) for line in v1_lines}
    v1_token_rows = {
        tuple(json.loads(line)["src_tokens"]) for line in v1_lines
    }

    kept_v3 = []
    seen_v3 = set()
    dup_in_v3 = 0
    cross_overlap = 0
    token_dup = 0
    for line in v3_lines:
        row = json.loads(line)
        key = corrupted_text(row)
        if key in v1_keys:
            cross_overlap += 1
            if tuple(row["src_tokens"]) in v1_token_rows:
                token_dup += 1
            if mode == "strict":
                continue
        if key in seen_v3:
            dup_in_v3 += 1
            continue
        seen_v3.add(key)
        kept_v3.append(line)

    out_dir = os.path.dirname(os.path.abspath(out_path))
    os.makedirs(out_dir, exist_ok=True)
    with open(out_path, "w", encoding="utf-8") as out:
        for line in v1_lines:
            out.write(line if line.endswith("\n") else line + "\n")
        for line in kept_v3:
            out.write(line if line.endswith("\n") else line + "\n")

    return {
        "mode": mode,
        "v1_rows": len(v1_lines),
        "v1_unique_corrupted": len(v1_keys),
        "v3_rows": len(v3_lines),
        "v3_duplicate_rows_dropped": dup_in_v3,
        "v3_rows_kept": len(kept_v3),
        "cross_pool_corrupted_overlap": cross_overlap,
        "cross_pool_token_list_duplicates": token_dup,
    }


def corpus_stats(path):
    rows = 0
    tok_total = 0
    char_total = 0
    long20 = 0
    edits = 0
    labels = collections.Counter()
    for line in open(path, encoding="utf-8"):
        d = json.loads(line)
        rows += 1
        toks = d["src_tokens"]
        tok_total += len(toks)
        for t in toks:
            char_total += len(t)
            if len(t) > 20:
                long20 += 1
        for l in d["labels"]:
            if l == "$KEEP":
                continue
            edits += 1
            labels["REPLACE" if l.startswith("$REPLACE")
                   else l.lstrip("$").split("_")[0]] += 1
    return {
        "rows": rows,
        "mean_tokens_per_sentence": round(tok_total / rows, 2) if rows else 0.0,
        "long20_share": round(long20 / tok_total, 4) if tok_total else 0.0,
        "mean_chars_per_token": round(char_total / tok_total, 2) if tok_total else 0.0,
        "mean_edits_per_sentence": round(edits / rows, 2) if rows else 0.0,
        "delete_share": round(labels["DELETE"] / max(1, sum(labels.values())), 3),
        "labels": dict(labels.most_common(6)),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--v1", default=os.path.expanduser(
        "~/.cache/kotoshu-gec/corpora/ja-v1_gector.jsonl"))
    ap.add_argument("--v3", default=os.path.expanduser(
        "~/.cache/kotoshu-gec/corpora/ja-v3_gector.jsonl"))
    ap.add_argument("--out", default=os.path.expanduser(
        "~/.cache/kotoshu-gec/corpora/ja-v4_gector.jsonl"))
    ap.add_argument("--mode", choices=("concat", "strict"), default="concat")
    a = ap.parse_args()

    composition = build(a.v1, a.v3, a.out, a.mode)

    sys.path.insert(0, os.path.join(REPO, "factory"))
    from run import _label_density_gate  # noqa: E402

    _label_density_gate(a.out)

    stats = corpus_stats(a.out)
    stats.update({k: v for k, v in composition.items() if k != "mode"})
    stats["mode"] = composition["mode"]
    stats["v1_sha256"] = sha256_file(a.v1)
    stats["v3_sha256"] = V3_SHA256
    stats["sha256"] = sha256_file(a.out)
    with open(a.out + ".stats.json", "w", encoding="utf-8") as fh:
        json.dump(stats, fh, indent=1)
        fh.write("\n")
    with open(a.out + ".sha256", "w", encoding="utf-8") as fh:
        fh.write(f"{stats['sha256']}  {os.path.basename(a.out)}\n")
    print(json.dumps(stats, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
