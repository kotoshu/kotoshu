#!/usr/bin/env python3
"""Threshold sweep for the sentence-level accept head (issue #512).

Reads the JSONL written by `grammar_accept_head_sweep.rb` (full decode +
p(accept) per sentence) and, for each threshold, emits the system output
(accept -> decoded sentence, reject -> source sentence) and scores it with
the official M2 scorer on CoNLL-14. The accept head's feature extraction
and probability are the gem's (`Kotoshu::Grammar::AcceptHead`); only the
threshold application is done here from the recorded probability, so one
decode covers every threshold.

Usage:
  python3 grammar_accept_head_eval.py --jsonl mc0.0.jsonl \
      --conll14-dir /conll14 --m2scorer /conll14/m2scorer/scripts/m2scorer.py \
      --min-confidence 0.0 --out sweep-mc0.0.json
"""
import argparse
import concurrent.futures
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

DEFAULT_THRESHOLDS = [round(0.05 * i, 2) for i in range(21)]


def run_m2(system_text, conll14_dir, m2scorer, td, tag):
    sys_file = Path(td) / f"system_{tag}.txt"
    sys_file.write_text(system_text, encoding="utf-8")
    gold = Path(conll14_dir) / "official-2014.combined.m2"
    proc = subprocess.run(
        [sys.executable, m2scorer, "--max_unchanged_words", "2",
         str(sys_file), str(gold)],
        text=True, capture_output=True)
    if proc.returncode != 0:
        raise SystemExit(f"m2scorer failed:\n{proc.stderr[-2000:]}")
    out = proc.stdout
    vals = {}
    for key, pat in (("precision", r"Precision\s*:\s*([\d.]+)"),
                     ("recall", r"Recall\s*:\s*([\d.]+)"),
                     ("f0.5", r"F_0\.5\s*:\s*([\d.]+)")):
        m = re.search(pat, out)
        if not m:
            raise SystemExit(f"m2scorer output missing {key}:\n{out[-1000:]}")
        vals[key] = float(m.group(1))
    return vals


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--jsonl", required=True)
    ap.add_argument("--conll14-dir", required=True)
    ap.add_argument("--m2scorer", required=True)
    ap.add_argument("--min-confidence", type=float, default=None)
    ap.add_argument("--thresholds", default=",".join(str(t) for t in DEFAULT_THRESHOLDS))
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--emit-threshold", type=float, default=None,
                    help="also write the system output at this threshold to --emit-output")
    ap.add_argument("--emit-output", default="")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    rows = [json.loads(line) for line in open(a.jsonl, encoding="utf-8") if line.strip()]
    rows.sort(key=lambda r: r["id"])
    thresholds = [float(x) for x in a.thresholds.split(",") if x.strip()]

    systems = {
        t: [" ".join(r["corrected"]) if r["prob"] >= t else " ".join(r["source"])
            for r in rows]
        for t in thresholds
    }
    if a.emit_threshold is not None and a.emit_output:
        t = a.emit_threshold
        Path(a.emit_output).write_text(
            "\n".join(" ".join(r["corrected"]) if r["prob"] >= t
                      else " ".join(r["source"]) for r in rows) + "\n",
            encoding="utf-8")

    result = {"min_confidence": a.min_confidence, "sentences": len(rows), "rows": []}
    with tempfile.TemporaryDirectory() as td:
        def score_one(t):
            return t, run_m2("\n".join(systems[t]) + "\n", a.conll14_dir,
                             a.m2scorer, td, f"{t:.2f}")
        with concurrent.futures.ThreadPoolExecutor(max_workers=a.workers) as ex:
            scored = list(ex.map(score_one, thresholds))
    for t, vals in scored:
        accepted = sum(1 for r in rows if r["prob"] >= t)
        changed = sum(1 for r in rows
                      if r["prob"] >= t and r["corrected"] != r["source"])
        result["rows"].append({
            "threshold": t, "accepted_sentences": accepted,
            "changed_sentences": changed,
            "precision": vals["precision"], "recall": vals["recall"],
            "f0.5": vals["f0.5"],
        })
    result["best"] = max(result["rows"],
                         key=lambda r: (r["f0.5"], r["precision"], -r["threshold"]))
    text = json.dumps(result, indent=1)
    print(text)
    Path(a.out).write_text(text + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
