"""Edit-level majority-voting ensemble over teacher corrections.

Implements the aggregation rule of Goto, Sakai & Watanabe (BEA 2026,
https://aclanthology.org/2026.bea-1.60/) and the multi-teacher agreement
filter of kotoshu/kotoshu#446 (issue #513, #519):

  * align every candidate correction to the source at the token level
    and extract its edit set (replace / delete / insert spans);
  * take the union of edits over the k candidates and keep the edits
    that appear in at least `tau` candidates;
  * resolve overlapping kept edits deterministically (most votes first);
  * apply the surviving edits to the source to produce the voted target.

The accepted row is a distillation pair `(src, voted)` when at least one
edit survives; rows with no surviving edit are rejected and attributed
to a reason (`no_edits_proposed`, `below_threshold`, `conflict_removed`).
With `--tau 2` over two teachers the rule is the #446 edit-level
agreement filter; `--tau 1` is the union; `--tau k` is unanimous edits.
`--mode row_agreement` is the row-level #446 filter (keep only rows where
every teacher returns the same text).

Input is JSONL of records:

  {"id": "...", "lang": "zh-Hans", "src": "...", "gold": "...",
   "candidates": [{"teacher": "glm-5.3-flash", "text": "..."},
                  {"teacher": "deepseek-chat", "text": "..."}]}

`gold` is optional and used only for evaluation (`exact_restore`,
edit precision/recall/F0.5, over-correction share).

`join` builds that JSONL from a pairs file plus per-teacher outputs:

  - pairs JSONL: rows with `corrupted` (source) and `clean` (gold);
  - teacher JSONL: rows with `corrupted` and `output` (or `teacher` +
    `output`), joined on the corrupted sentence;
  - teacher text: one output per line, aligned 1:1 with the pairs rows
    (the `*_teacher_out.txt` layout; pass it as `--teacher name=pairs_order.txt`).

Usage:
  python3 factory/ensemble_vote.py vote --input records.jsonl \
      --out voted.jsonl --report report.json --tau 2 [--mode vote]
  python3 factory/ensemble_vote.py join --pairs pairs.jsonl \
      --teacher glm=pairs_order_out.txt --teacher ds=ds_out.jsonl \
      --out records.jsonl [--report join.json]
  python3 factory/ensemble_vote.py --selftest
"""
from __future__ import annotations

import argparse
import collections
import difflib
import json
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

_CJK = re.compile(r"[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]")


def tokenizer_for(src, seg="auto"):
    """(tokens, separator, resolved_seg) for a source sentence.

    `auto` uses character tokens for CJK text that carries no word spacing
    (the unsegmented Chinese/Japanese packs; a whitespace tokenisation would
    collapse the sentence into one token and turn edit voting into row
    matching) and whitespace tokens everywhere else.
    """
    if seg == "auto":
        if _CJK.search(src) and len(src.split()) < max(2, len(src) // 8):
            seg = "chars"
        else:
            seg = "whitespace"
    if seg == "chars":
        return list(src), "", seg
    return src.split(), " ", seg


def _tokens(text, seg):
    return list(text) if seg == "chars" else text.split()


# an edit is (start, end, replacement_tuple) over source tokens; start == end
# is an insertion before token `start`; an empty replacement is a deletion.


def edits_between(src_tokens, tgt_tokens):
    """Word-level edit set turning `src_tokens` into `tgt_tokens`.

    Uses SequenceMatcher on token lists (no autojunk) so the alignment is
    deterministic across candidates and comparable to `gector_prep`."""
    sm = difflib.SequenceMatcher(None, src_tokens, tgt_tokens, autojunk=False)
    edits = []
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            continue
        edits.append((i1, i2, tuple(tgt_tokens[j1:j2])))
    return edits


def edit_key(edit):
    return (edit[1] - edit[0], edit[2])


def _conflict(a, b):
    """Two edits conflict when they cannot both be applied to one source."""
    a1, a2, ar = a
    b1, b2, br = b
    if a1 == a2 and b1 == b2:
        return a1 == b1 and ar != br          # two different insertions at one point
    if a1 == a2:                              # a is an insertion
        return b1 < a1 < b2
    if b1 == b2:
        return a1 < b1 < a2
    return max(a1, b1) < min(a2, b2)          # overlapping spans


def _apply(src_tokens, edits):
    out = list(src_tokens)
    for i, j, repl in sorted(edits, key=lambda e: (e[0], e[1]), reverse=True):
        out[i:j] = list(repl)
    return out


class Ensemble:
    """Vote over candidate texts for one source sentence."""

    def __init__(self, tau=2, tau_teachers=None, mode="vote", seg="auto"):
        self.tau = int(tau)
        self.tau_teachers = tau_teachers
        self.mode = mode
        self.seg = seg

    def vote(self, src, candidates):
        """candidates: list of {"teacher": str, "text": str}.

        Returns a dict: voted text, kept edits with votes, rejection reason.
        """
        src_tokens, sep, seg = tokenizer_for(src, self.seg)
        k = len(candidates)
        votes = collections.Counter()
        voters = collections.defaultdict(set)
        proposed = collections.Counter()
        same_as_src = 0
        for cand in candidates:
            text = cand.get("text")
            teacher = cand.get("teacher") or ""
            if text is None:
                continue
            toks = _tokens(text, seg)
            if toks == src_tokens:
                same_as_src += 1
                continue
            seen = set()
            for e in edits_between(src_tokens, toks):
                if e in seen:
                    continue
                seen.add(e)
                votes[e] += 1
                voters[e].add(teacher)
                proposed[e] += 1

        if self.mode == "row_agreement":
            texts = [c.get("text") for c in candidates if c.get("text") is not None]
            agree = bool(texts) and all(t == texts[0] for t in texts)
            if not agree:
                return {"voted": src, "accepted": False,
                        "reason": "row_disagreement", "edits": []}
            if _tokens(texts[0], seg) == src_tokens:
                return {"voted": src, "accepted": False,
                        "reason": "no_edits_proposed", "edits": []}
            kept = [(e, votes[e], sorted(voters[e]))
                    for e in edits_between(src_tokens, _tokens(texts[0], seg))]
            return {"voted": texts[0], "accepted": True, "reason": None,
                    "edits": kept, "n_candidates": k}

        if not proposed:
            return {"voted": src, "accepted": False, "reason": "no_edits_proposed",
                    "edits": [], "n_candidates": k}

        def passes(e):
            if votes[e] < self.tau:
                return False
            if self.tau_teachers is not None and len(voters[e]) < self.tau_teachers:
                return False
            return True

        surviving = [e for e in proposed if passes(e)]
        if not surviving:
            return {"voted": src, "accepted": False, "reason": "below_threshold",
                    "edits": [], "n_candidates": k,
                    "proposed_edits": len(proposed)}

        # deterministic conflict resolution: most votes, most teachers,
        # longest span, earliest position
        order = sorted(surviving, key=lambda e: (-votes[e], -len(voters[e]),
                                                 -(e[1] - e[0]), e[0], e[2]))
        chosen, dropped = [], 0
        for e in order:
            if any(_conflict(e, c) for c in chosen):
                dropped += 1
                continue
            chosen.append(e)
        chosen.sort(key=lambda e: (e[0], e[1]))
        voted = sep.join(_apply(src_tokens, chosen))
        if voted == src:
            return {"voted": src, "accepted": False,
                    "reason": "conflict_removed" if dropped else "no_change",
                    "edits": [], "n_candidates": k}
        return {
            "voted": voted, "accepted": True, "reason": None,
            "edits": [(e, votes[e], sorted(voters[e])) for e in chosen],
            "dropped_conflicts": dropped,
            "n_candidates": k,
            "same_as_src": same_as_src,
        }


def edit_set(tokens_a, tokens_b):
    return set(edits_between(tokens_a, tokens_b))


def _text_edits(src, text, seg="auto"):
    src_t, sep, seg = tokenizer_for(src, seg)
    return set(edits_between(src_t, _tokens(text, seg)))


def score_strategy(records, transform, tau=1, tau_teachers=None, mode="vote",
                   seg="auto", gold_cache=None, pred_cache=None):
    """Evaluate one aggregation strategy against gold over `records`.

    `transform(record) -> voted text` produces the candidate output.
    `records` rows must carry `src` and `gold`. Optional caches keyed by
    record id reuse the gold edit set across strategies (`gold_cache`)
    and a precomputed predicted edit set (`pred_cache`)."""
    n = 0
    exact = changed = 0
    proposed = hit = wrong = missed = 0
    rows_with_edit = rows_edit_correct = 0
    for r in records:
        gold = r.get("gold")
        if gold is None:
            continue
        n += 1
        rid = r.get("id")
        voted = transform(r)
        if voted == gold:
            exact += 1
        if voted != r["src"]:
            changed += 1
        if gold_cache is not None:
            gold_edits = gold_cache.get(rid)
            if gold_edits is None:
                gold_edits = _text_edits(r["src"], gold, seg)
                gold_cache[rid] = gold_edits
        else:
            gold_edits = _text_edits(r["src"], gold, seg)
        if pred_cache is not None and rid in pred_cache:
            voted_edits = pred_cache[rid]
        else:
            voted_edits = _text_edits(r["src"], voted, seg)
        proposed += len(voted_edits)
        hit += len(voted_edits & gold_edits)
        wrong += len(voted_edits - gold_edits)
        missed += len(gold_edits - voted_edits)
        if voted_edits:
            rows_with_edit += 1
            if voted == gold:
                rows_edit_correct += 1
    p = hit / proposed if proposed else 0.0
    rec = hit / (hit + missed) if (hit + missed) else 0.0
    beta2 = 4.0
    f05 = ((1 + beta2) * p * rec / (beta2 * p + rec)) if (p and rec) else 0.0
    return {
        "rows": n,
        "exact_restore": exact,
        "exact_restore_rate": round(exact / n, 4) if n else None,
        "changed_rate": round(changed / n, 4) if n else None,
        "edits_proposed": proposed,
        "edits_hit": hit,
        "edits_wrong": wrong,
        "edits_missed": missed,
        "edit_precision": round(p, 4),
        "edit_recall": round(rec, 4),
        "edit_f05": round(f05, 4),
        "over_correction_share": round(wrong / proposed, 4) if proposed else None,
        "rows_with_edit": rows_with_edit,
        "rows_with_edit_exact": rows_edit_correct,
    }


def vote_records(records, tau=2, tau_teachers=None, mode="vote", seg="auto"):
    ens = Ensemble(tau=tau, tau_teachers=tau_teachers, mode=mode, seg=seg)
    out_rows = []
    reasons = collections.Counter()
    accepted = 0
    vote_hist = collections.Counter()
    edits_kept = edits_proposed = 0
    n_cand = collections.Counter()
    for r in records:
        cands = r.get("candidates") or []
        n_cand[len(cands)] += 1
        res = ens.vote(r["src"], cands)
        if res["accepted"]:
            accepted += 1
            edits_kept += len(res["edits"])
            for _, v, _ in res["edits"]:
                vote_hist[v] += 1
        else:
            reasons[res["reason"]] += 1
        _, _, rseg = tokenizer_for(r["src"], seg)
        edits_proposed += sum(1 for c in cands
                              if c.get("text") and _tokens(c["text"], rseg)
                              != _tokens(r["src"], rseg))
        row = {
            "id": r.get("id"),
            "lang": r.get("lang"),
            "src": r["src"],
            "voted": res["voted"],
            "accepted": res["accepted"],
            "reason": res["reason"],
            "gold": r.get("gold"),
            "edits": [
                {"start": e[0], "end": e[1], "replacement": " ".join(e[2]),
                 "replacement_tokens": list(e[2]),
                 "votes": v, "teachers": t}
                for e, v, t in res.get("edits", [])
            ],
        }
        out_rows.append(row)
    n = len(records)
    return out_rows, {
        "mode": mode,
        "tau": tau,
        "tau_teachers": tau_teachers,
        "inputs": n,
        "candidates_per_input": dict(sorted(n_cand.items())),
        "accepted_rows": accepted,
        "yield": round(accepted / n, 4) if n else None,
        "rejected_rows": n - accepted,
        "rejection_reasons": dict(sorted(reasons.items(), key=lambda kv: -kv[1])),
        "edits_proposed_by_candidates": edits_proposed,
        "edits_kept": edits_kept,
        "kept_edit_vote_histogram": dict(sorted(vote_hist.items())),
    }


# ------------------------------------------------------------------ join

def _read_jsonl(path):
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if line:
                yield json.loads(line)


def join_sources(pairs_path, teacher_specs):
    """Build candidate records from a pairs file and per-teacher outputs.

    pairs rows: `corrupted` (source) + `clean` (gold), optional `cls`.
    teacher specs: list of (name, path). A `.jsonl` path carries rows with
    `corrupted` + `output`; a `.txt` path carries one output per line in
    pairs order (aligned by row position, so the first occurrence of a
    duplicated source keeps that row's line).
    """
    records = []
    index = {}
    row_records = []          # one entry per pairs row: record or None (dup)
    dup_pairs = 0
    for i, r in enumerate(_read_jsonl(pairs_path)):
        src = r.get("corrupted") or r.get("src")
        gold = r.get("clean") or r.get("gold")
        if src is None:
            row_records.append(None)
            continue
        if src in index:
            dup_pairs += 1
            row_records.append(None)
            continue
        rec = {"id": f"p{i}", "src": src, "gold": gold, "candidates": []}
        index[src] = rec
        records.append(rec)
        row_records.append(rec)

    stats = {"pairs_rows": len(records), "duplicate_pairs_dropped": dup_pairs,
             "teachers": {}}
    for name, path in teacher_specs:
        matched = unmatched = 0
        if path.endswith(".txt"):
            with open(path, encoding="utf-8") as fh:
                for rec, line in zip(row_records, fh):
                    if rec is None:
                        continue
                    rec["candidates"].append(
                        {"teacher": name, "text": line.rstrip("\n")})
                    matched += 1
        else:
            for r in _read_jsonl(path):
                src = r.get("corrupted") or r.get("src")
                rec = index.get(src)
                if rec is None:
                    unmatched += 1
                    continue
                text = r.get("output")
                if text is None:
                    text = r.get("text")
                rec["candidates"].append({"teacher": r.get("teacher") or name,
                                          "text": text})
                matched += 1
        stats["teachers"][name] = {"matched": matched, "unmatched": unmatched}
    # a candidate is only usable when at least one teacher covered the row
    kept = [r for r in records if r["candidates"]]
    stats["shared_inputs"] = len(kept)
    return kept, stats


# ---------------------------------------------------------------- selftest

def selftest():
    import tempfile

    # edit extraction
    assert edits_between("He go home .".split(), "He goes home .".split()) == \
        [(1, 2, ("goes",))]
    assert edits_between("a b c".split(), "a c".split()) == [(1, 2, ())]
    assert edits_between("a c".split(), "a b c".split()) == [(1, 1, ("b",))]

    # majority vote: two of three candidates share one edit
    cands = [
        {"teacher": "t1", "text": "the cat sat on the mat"},
        {"teacher": "t2", "text": "the cat sat on the mat"},
        {"teacher": "t3", "text": "a cat sit on mat"},
    ]
    res = Ensemble(tau=2).vote("the cat sit on the mat", cands)
    assert res["accepted"] and res["voted"] == "the cat sat on the mat", res
    assert [(e, v) for e, v, _ in res["edits"]] == [((2, 3, ("sat",)), 2)]
    res1 = Ensemble(tau=1).vote("the cat sit on the mat", cands)
    assert res1["voted"] == "a cat sat on mat", res1
    res3 = Ensemble(tau=3).vote("the cat sit on the mat", cands)
    assert not res3["accepted"] and res3["reason"] == "below_threshold"

    # row agreement mode keeps only unanimous rows
    res = Ensemble(mode="row_agreement").vote(
        "He go home .", [{"teacher": "a", "text": "He goes home ."},
                         {"teacher": "b", "text": "He went home ."}])
    assert not res["accepted"] and res["reason"] == "row_disagreement"
    res = Ensemble(mode="row_agreement").vote(
        "He go home .", [{"teacher": "a", "text": "He goes home ."},
                         {"teacher": "b", "text": "He goes home ."}])
    assert res["accepted"] and res["voted"] == "He goes home ."

    # no edits proposed
    res = Ensemble(tau=2).vote("Good enough.", [
        {"teacher": "a", "text": "Good enough."},
        {"teacher": "b", "text": "Good enough."}])
    assert not res["accepted"] and res["reason"] == "no_edits_proposed"

    # conflict: an insertion inside a replaced span keeps the stronger edit
    ens = Ensemble(tau=1)
    res = ens.vote("a b c d", [{"teacher": "a", "text": "a z d"},
                               {"teacher": "b", "text": "a b x c d"},
                               {"teacher": "c", "text": "a b x c d"}])
    assert res["accepted"] and res["voted"] == "a b x c d", res
    assert res["dropped_conflicts"] == 1
    res = ens.vote("a b c", [{"teacher": "a", "text": "a x b c"},
                             {"teacher": "b", "text": "a x b c"},
                             {"teacher": "c", "text": "a y b c"}])
    assert res["voted"] == "a x b c", res

    # distinct-teacher threshold: two samples of one teacher do not count as two
    res = Ensemble(tau=2, tau_teachers=2).vote("a b", [
        {"teacher": "glm", "text": "a x b"}, {"teacher": "glm", "text": "a x b"},
        {"teacher": "ds", "text": "a b"}])
    assert not res["accepted"] and res["reason"] == "below_threshold"
    res = Ensemble(tau=2, tau_teachers=2).vote("a b", [
        {"teacher": "glm", "text": "a x b"}, {"teacher": "glm", "text": "a x b"},
        {"teacher": "ds", "text": "a x b"}])
    assert res["accepted"] and res["voted"] == "a x b"

    # scoring against gold
    records = [{"src": "He go home .", "gold": "He goes home ."},
               {"src": "The dog is big .", "gold": "The dog is big ."}]
    sc = score_strategy(records, lambda r: "He goes home ." if r["src"].startswith("He")
                        else r["src"])
    assert sc["exact_restore_rate"] == 1.0 and sc["edit_precision"] == 1.0
    assert sc["edit_recall"] == 1.0 and sc["edit_f05"] == 1.0

    # join: jsonl join on corrupted + text alignment by pairs order
    with tempfile.TemporaryDirectory() as d:
        pairs = os.path.join(d, "pairs.jsonl")
        ds = os.path.join(d, "ds.jsonl")
        txt = os.path.join(d, "glm.txt")
        with open(pairs, "w", encoding="utf-8") as fh:
            fh.write(json.dumps({"corrupted": "a b", "clean": "a c"}) + "\n")
            fh.write(json.dumps({"corrupted": "d e", "clean": "d e"}) + "\n")
        with open(ds, "w", encoding="utf-8") as fh:
            fh.write(json.dumps({"corrupted": "a b", "output": "a c",
                                 "teacher": "deepseek-chat"}) + "\n")
            fh.write(json.dumps({"corrupted": "unseen", "output": "x"}) + "\n")
        open(txt, "w", encoding="utf-8").write("a c\nd f\n")
        recs, stats = join_sources(pairs, [("glm", txt), ("ds", ds)])
        assert stats["teachers"]["ds"]["matched"] == 1
        assert stats["teachers"]["ds"]["unmatched"] == 1
        assert stats["shared_inputs"] == 2
        assert recs[0]["gold"] == "a c"
        assert [c["teacher"] for c in recs[0]["candidates"]] == \
            ["glm", "deepseek-chat"]
        rows, rep = vote_records(recs, tau=1)
        assert rep["inputs"] == 2 and rep["accepted_rows"] == 2
        assert rows[0]["voted"] == "a c" and rows[1]["voted"] == "d f"
        assert rep["rejection_reasons"] == {}
        rows, rep2 = vote_records(recs, tau=2, tau_teachers=2)
        # "d e" -> "d f" has only glm's vote
        assert rep2["accepted_rows"] == 1
        assert rep2["rejection_reasons"] == {"below_threshold": 1}
        assert rep2["yield"] == 0.5

    print("ensemble_vote selftest OK")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd")
    v = sub.add_parser("vote", help="vote over candidate records")
    v.add_argument("--input", required=True)
    v.add_argument("--out", required=True, help="voted JSONL output")
    v.add_argument("--report", required=True, help="report JSON output")
    v.add_argument("--tau", type=int, default=2)
    v.add_argument("--tau-teachers", type=int, default=None)
    v.add_argument("--mode", choices=["vote", "row_agreement"], default="vote")
    v.add_argument("--seg", choices=["auto", "whitespace", "chars"], default="auto")

    j = sub.add_parser("join", help="build candidate records from teacher files")
    j.add_argument("--pairs", required=True)
    j.add_argument("--teacher", action="append", default=[], metavar="NAME=PATH")
    j.add_argument("--out", required=True)
    j.add_argument("--report", default="")

    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        selftest()
        return

    if args.cmd == "join":
        specs = []
        for item in args.teacher:
            name, sep, path = item.partition("=")
            if not sep or not path:
                raise SystemExit(f"--teacher must be NAME=PATH, got {item!r}")
            specs.append((name, path))
        recs, stats = join_sources(args.pairs, specs)
        with open(args.out, "w", encoding="utf-8") as fh:
            for r in recs:
                fh.write(json.dumps(r, ensure_ascii=False) + "\n")
        if args.report:
            with open(args.report, "w") as fh:
                json.dump(stats, fh, indent=1, sort_keys=True)
        print(f"joined {len(recs)} shared inputs -> {args.out}")
        return

    if args.cmd == "vote":
        recs = list(_read_jsonl(args.input))
        rows, rep = vote_records(recs, tau=args.tau,
                                 tau_teachers=args.tau_teachers, mode=args.mode,
                                 seg=args.seg)
        with open(args.out, "w", encoding="utf-8") as fh:
            for r in rows:
                fh.write(json.dumps(r, ensure_ascii=False) + "\n")
        with_gold = [r for r in recs if r.get("gold") is not None]
        if with_gold:
            voted_by_id = {r["id"]: r["voted"] for r in rows}
            gold_cache = {}
            pred_cache = {r["id"]: {(e["start"], e["end"],
                                     tuple(e["replacement_tokens"]))
                                    for e in r["edits"]} for r in rows}
            rep["scores"] = {
                "voted": score_strategy(
                    with_gold, lambda r: voted_by_id[r["id"]], seg=args.seg,
                    gold_cache=gold_cache, pred_cache=pred_cache),
                "unchanged": score_strategy(with_gold, lambda r: r["src"],
                                            seg=args.seg, gold_cache=gold_cache),
            }
            # each teacher alone, for the yield/precision comparison
            teachers = sorted({c.get("teacher") for r in with_gold
                               for c in r.get("candidates", []) if c.get("teacher")})
            rep["scores"]["by_teacher"] = {}
            for t in teachers:
                def alone(r, t=t):
                    for c in r.get("candidates", []):
                        if c.get("teacher") == t and c.get("text") is not None:
                            return c["text"]
                    return r["src"]
                rep["scores"]["by_teacher"][t] = score_strategy(
                    with_gold, alone, seg=args.seg, gold_cache=gold_cache)
        with open(args.report, "w") as fh:
            json.dump(rep, fh, indent=1, sort_keys=True)
        print(f"voted {rep['inputs']} inputs: {rep['accepted_rows']} accepted "
              f"(yield {rep['yield']}), reasons {rep['rejection_reasons']}")
        return

    ap.print_help()


if __name__ == "__main__":
    main()
