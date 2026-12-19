#!/usr/bin/env python3
"""Build zh-Hans GECToR rows from the NaCGEC shared-task training archive
(NLPCC 2023 Shared Task 1 — the designated training data: HSK, Lang8,
CTC2021, MuCGEC, YACLC, CGED).

The archive supplies real (learner / native) error pairs; the pipeline is
the same as build_zh_real_gector.py: pair collection and filters -> DAG
segmentation of the WRONG side (indexed join) -> char-diff label
projection onto the wrong-side tokens -> density gates -> JSONL of
{src_tokens, labels}.

CGED is skipped for now: its training splits are XML annotation files.

Inputs (unzipped nacgec_training/): HSK/hsk.{src,trg}, CTC2021/train/
train_large_v2.json, Lang8/data.train, MuCGEC/MuCGEC_dev.txt,
YACLC/valid.jsonl.
Output: $ZH_NACGEC_OUT (default ~/.cache/kotoshu-gec/kodata/zh_nacgec_gector.jsonl)
"""
import collections
import json
import os
import random
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)
from build_zh_real_gector import char_diff_labels, pure_sc

CACHE = os.path.expanduser("~/.cache/kotoshu-gec")
REPO = os.path.dirname(SCRIPT_DIR)
ROOT = os.environ.get(
    "ZH_NACGEC_DIR",
    CACHE + "/nacgec-eval/nacgec_training/nacgec_training",
)
OUT = os.environ.get("ZH_NACGEC_OUT", CACHE + "/kodata/zh_nacgec_gector.jsonl")
SEED = int(os.environ.get("ZH_NACGEC_SEED", "20261219"))


def add_pairs(pairs, loaded, tag, stats):
    for wrong, right in loaded:
        if not isinstance(wrong, str) or not isinstance(right, str):
            continue
        wrong, right = wrong.strip(), right.strip()
        if not wrong or not right or wrong == right:
            stats[tag]["same"] += 1
            continue
        if not (4 <= len(right) <= 200) or not (4 <= len(wrong) <= 200):
            stats[tag]["len"] += 1
            continue
        if not pure_sc(right):
            stats[tag]["script"] += 1
            continue
        if wrong in pairs:
            stats[tag]["dup"] += 1
            continue
        pairs[wrong] = right
        stats[tag]["kept"] += 1


def load_hsk(root):
    with open(f"{root}/HSK/hsk.src", encoding="utf-8") as fs, open(
        f"{root}/HSK/hsk.trg", encoding="utf-8"
    ) as ft:
        return [tuple(x) for x in zip(fs, ft)]


def load_ctc(root):
    out = []
    for l in open(f"{root}/CTC2021/train/train_large_v2.json", encoding="utf-8"):
        d = json.loads(l)
        out.append((d.get("source", ""), d.get("target", "")))
    return out


def load_lang8(root):
    out = []
    for l in open(f"{root}/Lang8/data.train", encoding="utf-8"):
        p = l.rstrip("\n").split("\t")
        if len(p) >= 4:
            out.append((p[2], p[3]))
    return out


def load_mucgec(root):
    out = []
    for l in open(f"{root}/MuCGEC/MuCGEC_dev.txt", encoding="utf-8"):
        p = l.rstrip("\n").split("\t")
        if len(p) >= 3:
            out.append((p[1], p[2]))
    return out


def load_yaclc(root):
    out = []
    for l in open(f"{root}/YACLC/valid.jsonl", encoding="utf-8"):
        d = json.loads(l)
        annos = [a for a in (d.get("sentence_annos") or []) if a.get("correction")]
        good = [a for a in annos if str(a.get("is_grammatical")) == "1"] or annos
        if not good:
            continue
        best = max(good, key=lambda a: (a.get("annotator_count") or 0))
        out.append((d.get("sentence_text", ""), best["correction"]))
    return out


def main():
    random.seed(SEED)
    pairs = {}
    stats = collections.defaultdict(collections.Counter)
    loaders = [
        ("HSK", "hsk", load_hsk),
        ("CTC", "ctc", load_ctc),
        ("Lang8", "lang8", load_lang8),
        ("MuCGEC", "mucgec", load_mucgec),
        ("YACLC", "yaclc", load_yaclc),
    ]
    for tag, stat, fn in loaders:
        add_pairs(pairs, fn(ROOT), stat, stats)
        print(f"{tag}: {dict(stats[stat])} (unique total {len(pairs)})", flush=True)

    corrs = list(pairs.keys())
    cleans = [pairs[k] for k in corrs]

    inp = os.path.join(CACHE, "seg_nacgec.txt")
    out = os.path.join(CACHE, "seg_nacgec.tsv")
    with open(inp, "w", encoding="utf-8") as f:
        f.write("\n".join(corrs) + "\n")
    subprocess.run(
        ["bundle", "exec", "ruby", "-Ilib", "-rkotoshu",
         "scripts/zh_segment_corpus_indexed.rb",
         os.path.join(CACHE, "cjk/zh_dict.txt"), inp, out],
        cwd=REPO, check=True,
    )
    segs = {}
    for line in open(out, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 2:
            segs[int(parts[0])] = parts[1].split(" ")
    print(f"segmented {len(segs)}/{len(corrs)}", flush=True)

    label_counts = collections.Counter()
    total_edits = total_rows = dropped = unjoined = 0
    with open(OUT, "w", encoding="utf-8") as fout:
        for i in sorted(segs):
            ks = segs[i]
            wrong_raw, right_raw = corrs[i], cleans[i]
            if "".join(ks) != wrong_raw:
                unjoined += 1
                continue
            labels = char_diff_labels(wrong_raw, right_raw, ks)
            if labels is None:
                unjoined += 1
                continue
            n_edit = sum(1 for l in labels if l != "$KEEP")
            if n_edit == 0:
                continue
            n_del = sum(1 for l in labels if l == "$DELETE")
            if n_del > 0.3 * len(labels):
                dropped += 1
                continue
            total_rows += 1
            total_edits += n_edit
            for l in labels:
                if l != "$KEEP":
                    label_counts["REPLACE" if l.startswith("$REPLACE")
                                 else l.lstrip("$").split("_")[0]] += 1
            fout.write(json.dumps({"src_tokens": ks, "labels": labels},
                                  ensure_ascii=False) + "\n")
    mean_edits = total_edits / max(1, total_rows)
    del_share = label_counts["DELETE"] / max(1, sum(label_counts.values()))
    print(f"TOTAL {total_rows} rows (dropped {dropped} degenerate, "
          f"{unjoined} unjoined); mean edits/sent {mean_edits:.2f}; "
          f"labels {dict(label_counts.most_common(6))}; DELETE share {del_share:.3f}",
          flush=True)
    if mean_edits > 5.0:
        sys.exit(f"GATE FAIL: mean edits/sentence {mean_edits:.2f} > 5.0")
    if del_share > 0.30:
        sys.exit(f"GATE FAIL: $DELETE share {del_share:.3f} > 0.30")
    print("GATES PASS", flush=True)


if __name__ == "__main__":
    main()
