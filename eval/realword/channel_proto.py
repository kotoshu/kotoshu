"""GTC op-aware channel prototype (TODO 151 follow-up, license cleared
2026-11-20): re-rank frozen suggestion slates with a real-error channel —
per-op priors + substitution-confusion bonuses derived from the GitHub
Typo Corpus (eval split excluded at derivation time).

REAL-SPLIT-FIRST law: the channel ships only if the real split gains
>=3pt top-1; the synthetic split is then a no-regression check.

Usage:
  python3 channel_proto.py SLATES.json [SLATES2.json ...] [--alpha A] [--beta B]
"""
import argparse
import json
import math
from collections import Counter

CONFUSIONS = "eval/realword/en.typo-confusions.json"


def op_of(w, c):
    """Single-edit op class between words, or dist2+/None."""
    if w == c:
        return "same"
    if len(w) == len(c):
        diffs = [(a, b) for a, b in zip(w, c) if a != b]
        if len(diffs) == 1:
            return "sub"
        if (len(diffs) == 2 and diffs[0][0] == diffs[1][1]
                and diffs[1][0] == diffs[0][1]):
            return "trans"
        return "dist2"
    if len(c) == len(w) + 1:
        return "ins"
    if len(w) == len(c) + 1:
        return "del"
    return "dist2"


def sub_key(w, c):
    for a, b in zip(w, c):
        if a != b:
            return a + b
    return ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("slates", nargs="+")
    ap.add_argument("--alpha", type=float, default=1.0,
                    help="op-prior weight (log space)")
    ap.add_argument("--beta", type=float, default=1.0,
                    help="sub-confusion weight (log space)")
    args = ap.parse_args()

    conf = json.load(open(CONFUSIONS))
    totals = conf["meta"]["op_totals"]
    total_ops = sum(totals.values())
    op_log = {op: math.log10(n / total_ops) for op, n in totals.items()}
    sub = conf["sub"]
    mean_sub = sum(sub.values()) / len(sub)

    for path in args.slates:
        slates = json.load(open(path))
        base = Counter()
        chan = Counter()
        n = 0
        for s in slates:
            w = s["typo"].lower()
            gold = s["correction"].lower()
            cands = s["top5"]
            n += 1
            for rank, c in enumerate(cands):
                cl = c.lower()
                pos_prior = -0.3 * rank  # the engine's own order
                score = pos_prior
                op = op_of(w, cl)
                if op in op_log:
                    score += args.alpha * op_log[op]
                if op == "sub":
                    cnt = sub.get(sub_key(w, cl), 0)
                    score += args.beta * math.log10((cnt + 1) / mean_sub)
                if cl == gold:
                    if rank == 0:
                        base["t1"] += 1
                    if rank < 3:
                        base["t3"] += 1
                    if rank < 5:
                        base["t5"] += 1
                chan["cands"] += 1
            re_ranked = sorted(
                cands,
                key=lambda c: -( -0.3 * cands.index(c)
                                 + (args.alpha * op_log.get(op_of(w, c.lower()), -3.0)
                                    if op_of(w, c.lower()) in op_log else -3.0 * args.alpha)
                                 + (args.beta * math.log10((sub.get(sub_key(w, c.lower()), 0) + 1) / mean_sub)
                                    if op_of(w, c.lower()) == "sub" else 0.0)))
            if re_ranked and re_ranked[0].lower() == gold:
                chan["t1"] += 1
            if gold in [x.lower() for x in re_ranked[:3]]:
                chan["t3"] += 1
            if gold in [x.lower() for x in re_ranked[:5]]:
                chan["t5"] += 1
        label = " ".join(args.slates)
        print(f"[{label}] alpha={args.alpha} beta={args.beta} n={n}")
        for k, tot in (("t1", n), ("t3", n), ("t5", n)):
            b = base[k] / tot * 100
            c = chan[k] / tot * 100
            print(f"  {k}: base {b:.2f} -> channel {c:.2f} ({c-b:+.2f})")


if __name__ == "__main__":
    main()
