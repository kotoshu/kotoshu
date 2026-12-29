"""Build the ja-v3 corpus: ja-v2's DeepSeek-teacher pairs re-segmented
with suika (scripts/ja_v3_reseg_prep.rb).

ja-v2 trained on the old scripts/ja_segment_corpus.rb tokenization
(mean 8.84 tokens/sentence, 16.0% of tokens > 20 chars) while serving
and the JWTD eval pre-segment raw text through suika (JWTD slice: mean
36.7 tokens/sentence, 0.04% long). The train/decode tokenization
mismatch made ja-v2 copy-through at decode (JWTD F0.5 0.0077, #446).

This script takes the re-segmented pairs file (suika token streams,
same 58,193 teacher-gated rows), checks the raw text is unchanged from
the source pairs, runs gector_prep, the label-density gate, and prints
the corpus health stats.

Usage:
  python3 scripts/ja_v3_reseg_prep.py \
      --pairs ~/.cache/kotoshu-gec/ja-v3reseg/ja_v3_ds_pairs_reseg.jsonl \
      --out ~/.cache/kotoshu-gec/corpora/ja-v3_gector.jsonl \
      --source ~/.cache/kotoshu-gec/corpora/ja_v2_ds_pairs.jsonl
"""

from __future__ import annotations

import argparse
import collections
import hashlib
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

# suika's dictionary carries BOS/EOS as sentence-boundary entries and
# drops standalone BOS/EOS tokens from its output. The serving/eval path
# calls the same suika parse, so the corpus matches what the decoder
# sees; the check below only tolerates exactly this drop.
_BOS_EOS = re.compile(r"BOS|EOS")


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_raw_text(source_path, pairs_path):
    """The re-segmentation is lossless apart from suika's reserved
    BOS/EOS marker drop: whitespace-stripped raw text, modulo BOS/EOS,
    and the teacher status must match the source pairs row for row.
    Returns the number of rows that lost a BOS/EOS marker."""
    n = 0
    bos_eos_rows = 0
    with open(source_path, encoding="utf-8") as sf, \
            open(pairs_path, encoding="utf-8") as pf:
        for sl, pl in zip(sf, pf):
            s, p = json.loads(sl), json.loads(pl)
            affected = False
            for key in ("corrupted", "clean"):
                raw_s = "".join(s[key].split())
                raw_p = "".join(p[key].split())
                if raw_s != raw_p:
                    affected = True
                    assert _BOS_EOS.sub("", raw_s) == _BOS_EOS.sub("", raw_p), \
                        f"row {n}: {key} raw text changed beyond BOS/EOS"
            if affected:
                bos_eos_rows += 1
            assert s["status"] == p["status"], f"row {n}: status changed"
            n += 1
        assert not sf.readline() and not pf.readline(), "row count mismatch"
    print(f"raw-text integrity: {n} rows checked, {bos_eos_rows} rows "
          "differ only by suika's dropped BOS/EOS markers")
    return bos_eos_rows


def gector_stats(gector_path):
    rows = 0
    tok_total = 0
    char_total = 0
    long20 = 0
    edits = 0
    labels = collections.Counter()
    for line in open(gector_path, encoding="utf-8"):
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
            labels["REPLACE" if l.startswith("$REPLACE") else l.lstrip("$").split("_")[0]] += 1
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
    ap.add_argument("--pairs", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--source", default="")
    a = ap.parse_args()

    bos_eos_rows = 0
    if a.source:
        bos_eos_rows = check_raw_text(a.source, a.pairs)

    n_pairs = sum(1 for l in open(a.pairs, encoding="utf-8") if l.strip())

    sys.path.insert(0, HERE)
    from gector_prep import main as prep  # noqa: E402

    prep(a.pairs, a.out)

    sys.path.insert(0, os.path.join(REPO, "factory"))
    from run import _label_density_gate  # noqa: E402

    _label_density_gate(a.out)

    stats = gector_stats(a.out)
    stats["pairs_rows"] = n_pairs
    stats["dropped_by_row_filter"] = n_pairs - stats["rows"]  # > 90 suika tokens
    stats["bos_eos_rows"] = bos_eos_rows
    stats["sha256"] = sha256_file(a.out)
    stats_path = a.out + ".stats.json"
    with open(stats_path, "w", encoding="utf-8") as fh:
        json.dump(stats, fh, indent=1)
        fh.write("\n")
    print(json.dumps(stats, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
