#!/usr/bin/env python3
"""Per-error-type attribution of a decode against the official CoNLL-14 M2
annotations (issue #483, #425).

Uses the official M2 scorer's own edit extraction + matching
(``m2scorer/scripts/levenshtein.py``) so the attribution reproduces the
gate's precision/recall exactly; the only difference is that the gold
edits keep their CoNLL-14 error-type label, so matched vs missed edits
can be tallied per type.

Usage:
  python3 factory/m2_type_attribution.py SYSTEM.txt SOURCE_GOLD.m2 \
      --m2scorer-dir DIR [--json OUT.json] [--unmatched OUT.jsonl]
"""
from __future__ import annotations

import argparse
import collections
import importlib.util
import json
import os
import sys
from copy import deepcopy


def load_m2_with_types(gold_file, paragraphs):
    """Same block parsing as m2scorer.load_annotation, but every gold
    edit carries its type: [(start, end, original, corrections, type)]."""
    source_sentences, gold_edits = [], []
    for item in paragraphs(open(gold_file, encoding="utf-8").read().splitlines(True)):
        item = item.splitlines(False)
        sentence = [line[2:].strip() for line in item if line.startswith("S ")]
        assert sentence != []
        annotations = collections.defaultdict(list)
        for line in item[1:]:
            if line.startswith("I ") or line.startswith("S "):
                continue
            assert line.startswith("A "), line[:40]
            fields = line[2:].split("|||")
            start_offset = int(fields[0].split()[0])
            end_offset = int(fields[0].split()[1])
            etype = fields[1].strip()
            if etype == "noop":
                start_offset = end_offset = -1
            corrections = [c.strip() if c != "-NONE-" else "" for c in fields[2].split("||")]
            original = " ".join(" ".join(sentence).split()[start_offset:end_offset])
            annotator = int(fields[5].strip())
            annotations[annotator].append(
                (start_offset, end_offset, original, corrections, etype))
        tok_offset = 0
        for this_sentence in sentence:
            tok_offset += len(this_sentence.split())
            source_sentences.append(this_sentence)
            this_edits = {}
            for annotator, annotation in annotations.items():
                this_edits[annotator] = [e for e in annotation
                                         if e[0] <= tok_offset and e[1] <= tok_offset
                                         and e[0] >= 0 and e[1] >= 0]
            if not this_edits:
                this_edits[0] = []
            gold_edits.append(this_edits)
    return source_sentences, gold_edits


def match_seq_with_gold(editSeq, gold, ignore_whitespace_casing=False):
    """matchSeq() that also returns the matched gold index per system edit."""
    m = []
    goldSeq = list(gold)
    last_index = 0
    for e in reversed(editSeq):
        for i in range(last_index, len(goldSeq)):
            g = goldSeq[i]
            if lev_match_edit(e, g, ignore_whitespace_casing):
                m.append((e, i))
                last_index = i + 1
                break
    return m


def lev_match_edit(e, g, ignore_whitespace_casing=False):
    if e[0] != g[0] or e[1] != g[1] or e[2] != g[2]:
        return False
    return e[3] in g[3]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("system")
    ap.add_argument("gold")
    ap.add_argument("--m2scorer-dir", required=True,
                    help="dir containing scripts/levenshtein.py + scripts/util.py")
    ap.add_argument("--max-unchanged-words", type=int, default=2)
    ap.add_argument("--json", default="")
    ap.add_argument("--unmatched", default="",
                    help="write missed gold edits (jsonl) for inspection")
    a = ap.parse_args()

    sdir = os.path.join(a.m2scorer_dir, "scripts")
    sys.path.insert(0, sdir)
    import levenshtein as lev  # noqa: E402
    from util import paragraphs  # noqa: E402

    sources, gold_edits = load_m2_with_types(a.gold, paragraphs)
    systems = [line.rstrip("\n") for line in open(a.system, encoding="utf-8")]
    assert len(systems) == len(sources), (len(systems), len(sources))

    beta = 0.5
    sqbeta = beta * beta
    stat_correct = stat_proposed = stat_gold = 0.0
    by_type = collections.defaultdict(lambda: {"gold": 0, "correct": 0})
    unmatched = []
    for idx, (candidate, source, golds_set) in enumerate(zip(systems, sources, gold_edits)):
        candidate_tok = candidate.split()
        source_tok = source.split()
        lmatrix1, backpointers1 = lev.levenshtein_matrix(source_tok, candidate_tok, 1, 1, 1)
        lmatrix2, backpointers2 = lev.levenshtein_matrix(source_tok, candidate_tok, 1, 1, 2)
        V1, E1, dist1, edits1 = lev.edit_graph(lmatrix1, backpointers1)
        V2, E2, dist2, edits2 = lev.edit_graph(lmatrix2, backpointers2)
        V, E, dist, edits = lev.merge_graph(V1, V2, E1, E2, dist1, dist2, edits1, edits2)
        V, E, dist, edits = lev.transitive_arcs(V, E, dist, edits,
                                                a.max_unchanged_words, False)
        f1_max = -1.0
        best = None
        for annotator, gold in golds_set.items():
            # strip type for the scorer's own weighting helpers
            plain = [g[:4] for g in gold]
            localdist = lev.set_weights(E, dist, edits, plain, False, False)
            editSeq = lev.best_edit_seq_bf(V, E, localdist, edits, False)
            matches = match_seq_with_gold(editSeq, plain)
            stat_correct_local = stat_correct + len(matches)
            stat_proposed_local = stat_proposed + len(editSeq)
            stat_gold_local = stat_gold + len(plain)
            p_local = lev.comp_p(stat_correct_local, stat_proposed_local)
            r_local = lev.comp_r(stat_correct_local, stat_gold_local)
            f1_local = lev.comp_f1(stat_correct_local, stat_proposed_local,
                                   stat_gold_local, beta)
            if (f1_max < f1_local
                    or (f1_max == f1_local and (best is None or best["correct"] < len(matches)))):
                f1_max = f1_local
                best = {"annotator": annotator, "gold": gold, "plain": plain,
                        "editSeq": editSeq, "matches": matches,
                        "correct": len(matches)}
        gold = best["gold"]
        matched_gold = collections.Counter(i for _, i in best["matches"])
        stat_correct += len(best["matches"])
        stat_proposed += len(best["editSeq"])
        stat_gold += len(gold)
        for i, g in enumerate(gold):
            etype = g[4] if len(g) > 4 else "?"
            by_type[etype]["gold"] += 1
            if matched_gold.get(i):
                by_type[etype]["correct"] += 1
            elif a.unmatched:
                unmatched.append({"sentence": idx, "source": source,
                                  "start": g[0], "end": g[1], "orig": g[2],
                                  "corr": list(g[3]), "type": etype,
                                  "candidate": candidate})
    p = stat_correct / stat_proposed if stat_proposed else 1.0
    r = stat_correct / stat_gold if stat_gold else 1.0
    f = (1 + beta * beta) * p * r / (beta * beta * p + r) if (beta * beta * p + r) else 0.0
    print(f"P {p:.4f} R {r:.4f} F0.5 {f:.4f}  "
          f"(correct {int(stat_correct)} / proposed {int(stat_proposed)} / gold {int(stat_gold)})")
    rows = []
    for t, c in sorted(by_type.items(), key=lambda kv: -kv[1]["gold"]):
        rec = c["correct"] / c["gold"] if c["gold"] else 0.0
        share_miss = (c["gold"] - c["correct"]) / max(1, stat_gold - stat_correct)
        rows.append({"type": t, "gold": c["gold"], "correct": c["correct"],
                     "recall": round(rec, 4), "share_of_misses": round(share_miss, 4)})
        print(f"{t:12s} gold {c['gold']:4d}  hit {c['correct']:4d}  "
              f"R {rec:.3f}  miss-share {share_miss:.3f}")
    if a.json:
        json.dump({"precision": round(p, 4), "recall": round(r, 4),
                   "f05": round(f, 4), "correct": int(stat_correct),
                   "proposed": int(stat_proposed), "gold": int(stat_gold),
                   "by_type": rows}, open(a.json, "w"), indent=1)
    if a.unmatched:
        with open(a.unmatched, "w") as fh:
            for rec in unmatched:
                fh.write(json.dumps(rec, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
