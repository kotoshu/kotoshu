"""Build the ja lane corpus from the DeepSeek teacher output (#446, #428 T4).

Owner decision (2026-12-28): the ja lane switches to the DeepSeek teacher
path. The GLM pass on ja_v2 yielded 0.6% exact-restore; the DeepSeek
output for the same corrupted inputs (`teacher/ja_v2_ds/ds_out.jsonl`,
state rows clean/corrupted/teacher/status/output) gives 29.7% exact.

This script replays the factory verify gate on that state:

- dedupe state rows by `corrupted` (a refire re-appends the row);
- exact: the teacher `output` equals the gold `clean` (verified);
- variant: otherwise kept when the token-length delta is <= 2
  (the corrupt_and_distill `verify` rule);
- everything else is dropped.

Then it runs gector_prep (labels from corrupted -> clean) and the
label-density gate (mean edits/sentence <= 5.0, DELETE share <= 0.30).

Usage:
  python3 scripts/ja_v2_ds_prep.py \
      --state ~/.cache/kotoshu-gec/ja_v5_verify/teacher/ja_v2_ds/ds_out.jsonl \
      --out-dir ~/.cache/kotoshu-gec/corpora --name ja_v2_ds
"""

from __future__ import annotations

import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--state", required=True)
    ap.add_argument("--out-dir", default=os.path.expanduser("~/.cache/kotoshu-gec/corpora"))
    ap.add_argument("--name", default="ja_v2_ds")
    a = ap.parse_args()

    rows: dict[str, dict] = {}
    n_lines = 0
    for line in open(a.state, encoding="utf-8"):
        n_lines += 1
        d = json.loads(line)
        rows.setdefault(d["corrupted"], d)

    exact = variant = dropped = 0
    kept = []
    for d in rows.values():
        out = d.get("output")
        clean = d.get("clean")
        if out is None or clean is None:
            dropped += 1
            continue
        if out == clean:
            status = "verified"
            exact += 1
        elif abs(len(clean.split()) - len(out.split())) <= 2:
            status = "variant"
            variant += 1
        else:
            dropped += 1
            continue
        kept.append({"corrupted": d["corrupted"], "clean": clean,
                     "teacher": out, "status": status})

    os.makedirs(a.out_dir, exist_ok=True)
    pairs = os.path.join(a.out_dir, f"{a.name}_pairs.jsonl")
    with open(pairs, "w", encoding="utf-8") as fh:
        for r in kept:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")
    n = len(rows)

    sys.path.insert(0, HERE)
    from gector_prep import main as prep  # noqa: E402

    gector = os.path.join(a.out_dir, f"{a.name}_gector.jsonl")
    prep(pairs, gector)

    sys.path.insert(0, os.path.join(REPO, "factory"))
    from run import _label_density_gate  # noqa: E402

    _label_density_gate(gector)

    stats = {
        "state_lines": n_lines,
        "unique_inputs": n,
        "exact": exact,
        "exact_rate": round(exact / n, 4) if n else None,
        "variant": variant,
        "dropped": dropped,
        "kept": len(kept),
        "exact_share_of_kept": round(exact / len(kept), 4) if kept else None,
        "gector_rows": sum(1 for _ in open(gector, encoding="utf-8")),
        "pairs": pairs,
        "gector": gector,
    }
    print(json.dumps(stats, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
