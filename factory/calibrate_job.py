"""In-job body of the per-language calibration sweep (issue #462).

Decodes a held-out slice at a grid of MIN_CONFIDENCE values through the
Ruby serving path (scripts/grammar_gector_decode.rb, ROUNDS=4), scores
each point with the gate scorer (official M2 for en, factory/gold_score.py
for the corruption-gold slices), selects the operating point (max F0.5;
tie-break higher precision), and records the sweep table + recommended
serving.json.

Outputs:
  - /tmp/calib/calibration_<lang>.json (also uploaded to
    kotoshu/gec-artifacts/<artifact>/calibration.json)
  - kotoshu/gec-artifacts/<artifact>/serving.json updated when the chosen
    min_confidence differs from what the artifact carries (unless
    --no-write-serving)

Mounts: /model (artifact dir), /code (kotoshu/kotoshu-code),
        /app/lib, /app/scripts, /app/factory.
"""
from __future__ import annotations
import argparse
import concurrent.futures
import json
import os
import re
import subprocess
import sys
import time

OUT_DIR = "/tmp/calib"
REPO_ID = "kotoshu/gec-artifacts"
DEFAULT_GRID = "0.0,0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8,0.9"


def sh(cmd, env=None):
    return subprocess.run(cmd, env=env, check=True, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def parse_m2(output):
    """Extract P/R/F0.5 from the official M2 scorer's stdout."""
    vals = {}
    for key, pat in (("precision", r"Precision\s*:\s*([\d.]+)"),
                     ("recall", r"Recall\s*:\s*([\d.]+)"),
                     ("f0.5", r"F_0\.5\s*:\s*([\d.]+)")):
        m = re.search(pat, output)
        if not m:
            raise RuntimeError(f"m2scorer output missing {key}:\n{output[-2000:]}")
        vals[key] = float(m.group(1))
    return vals


def slice_lines(path, limit):
    lines = open(path, encoding="utf-8").read().splitlines()
    return lines[:limit] if limit else lines


def build_paired_gold_tsv(src_lines, clean_path, min_sim=0.6):
    """Pair corrupted sources to an unaligned clean-gold corpus by best
    token alignment (es probe slices: probe sources are corrupted copies
    of a subset of the clean corpus). Requires a unique best match per
    source above min_sim; builds /tmp/calib/gold.tsv."""
    import difflib
    clean = slice_lines(clean_path, 0)
    clean_toks = [c.split() for c in clean]
    used = set()
    gold_tsv = os.path.join(OUT_DIR, "gold.tsv")
    with open(gold_tsv, "w", encoding="utf-8") as f:
        for s in src_lines:
            st = s.split()
            best, best_j, second = -1.0, -1, -1.0
            for j, ct in enumerate(clean_toks):
                sim = difflib.SequenceMatcher(None, st, ct,
                                              autojunk=False).ratio()
                if sim > best:
                    second, best, best_j = best, sim, j
                elif sim > second:
                    second = sim
            if best < min_sim:
                raise SystemExit(f"gold pairing weak ({best:.3f} < {min_sim}): {s[:120]}")
            if best_j in used:
                raise SystemExit(f"gold pairing ambiguous: {s[:120]}")
            if best - second < 0.1:
                raise SystemExit(f"gold pairing not unique ({best:.3f} vs "
                                 f"{second:.3f}): {s[:120]}")
            used.add(best_j)
            f.write(f"{s}\t{clean[best_j]}\n")
    return gold_tsv


def build_gold_tsv(src_path, slice_name, gold_arg, limit, pair_gold=""):
    """Write /tmp/calib/gold.tsv for a corruption-gold slice.

    A gold file is either a tab-separated "corrupted<TAB>clean" TSV or a
    clean-sentences file aligned 1:1 with the sources; the latter is
    paired into a TSV. The slice file name (not a --limit temp copy)
    selects the gold candidate. pair_gold names an unaligned clean
    corpus to align against the sources."""
    src_lines = slice_lines(src_path, limit)
    if pair_gold:
        path = pair_gold if os.path.isabs(pair_gold) else f"/code/data/{pair_gold}"
        if not os.path.exists(path):
            raise SystemExit(f"clean gold missing: {path}")
        return build_paired_gold_tsv(src_lines, path), []
    if not gold_arg:
        base = os.path.basename(slice_name)
        for suffix in ("_sources.txt", ".txt"):
            if base.endswith(suffix):
                base = base[:-len(suffix)]
                break
        cand_tsv = f"/code/data/{base}_gold.tsv"
        cand_txt = f"/code/data/{base}_gold.txt"
        gold_arg = cand_tsv if os.path.exists(cand_tsv) else cand_txt
    gold_path = gold_arg if os.path.isabs(gold_arg) else f"/code/data/{gold_arg}"
    if not os.path.exists(gold_path):
        raise SystemExit(f"gold file missing: {gold_path}")
    gold_lines = slice_lines(gold_path, limit)
    gold_tsv = os.path.join(OUT_DIR, "gold.tsv")
    if all("\t" in l for l in gold_lines):
        with open(gold_tsv, "w", encoding="utf-8") as f:
            f.write("\n".join(gold_lines) + "\n")
    else:
        assert len(gold_lines) == len(src_lines), (
            f"gold/source line mismatch: {len(gold_lines)} gold vs {len(src_lines)} sources")
        with open(gold_tsv, "w", encoding="utf-8") as f:
            for s, g in zip(src_lines, gold_lines):
                f.write(f"{s}\t{g}\n")
    return gold_tsv, gold_lines


def score_point(args, mc, src_path, gold_tsv):
    out_path = os.path.join(OUT_DIR, f"{args.lang}_mc{mc}.txt")
    env = dict(os.environ, MIN_CONFIDENCE=str(mc), ROUNDS=str(args.rounds))
    env.pop("MARGIN", None)
    t0 = time.monotonic()
    print(f"START mc={mc} -> {out_path}", flush=True)
    sh(["ruby", "-I/app/lib", "-rkotoshu",
        "/app/scripts/grammar_gector_decode.rb", "/model", src_path, out_path],
       env=env)
    if args.official:
        m2 = sh(["python3", "/code/data/m2scorer/scripts/m2scorer.py",
                 "--max_unchanged_words", "2", out_path,
                 "/code/data/official-2014.combined.m2"]).stdout
        metrics = parse_m2(m2)
    else:
        score_json = os.path.join(OUT_DIR, f"{args.lang}_mc{mc}.score.json")
        sh(["python3", "/app/factory/gold_score.py", gold_tsv, out_path,
            "--json", score_json])
        metrics = json.load(open(score_json))
    row = {"min_confidence": mc, "precision": metrics["precision"],
           "recall": metrics["recall"], "f0.5": metrics["f0.5"],
           "seconds": round(time.monotonic() - t0, 1)}
    print(f"DONE  mc={mc} P={row['precision']:.4f} R={row['recall']:.4f} "
          f"F0.5={row['f0.5']:.4f} ({row['seconds']}s)", flush=True)
    return row


def read_existing_serving(artifact):
    try:
        from huggingface_hub import hf_hub_download
        path = hf_hub_download(REPO_ID, f"{artifact}/serving.json",
                               repo_type="dataset")
        return json.load(open(path))
    except Exception:
        return None


def upload_results(args, report, current):
    from huggingface_hub import HfApi
    api = HfApi()
    local = os.path.join(OUT_DIR, f"calibration_{args.lang}.json")
    with open(local, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=1)
    api.upload_file(path_or_fileobj=local,
                    path_in_repo=f"{args.artifact}/calibration.json",
                    repo_type="dataset", repo_id=REPO_ID,
                    commit_message=f"calibrate {args.artifact}: sweep table")
    print(f"UPLOADED {args.artifact}/calibration.json", flush=True)
    if args.no_write_serving:
        return
    if current is not None and \
            json.dumps(current, sort_keys=True) == \
            json.dumps(report["serving_json"], sort_keys=True):
        print(f"SERVING unchanged: {json.dumps(report['serving_json'])}",
              flush=True)
        return
    serving_local = os.path.join(OUT_DIR, f"serving_{args.lang}.json")
    with open(serving_local, "w", encoding="utf-8") as f:
        json.dump(report["serving_json"], f, indent=1)
        f.write("\n")
    api.upload_file(path_or_fileobj=serving_local,
                    path_in_repo=f"{args.artifact}/serving.json",
                    repo_type="dataset", repo_id=REPO_ID,
                    commit_message=(f"calibrate {args.artifact}: "
                                    f"min_confidence "
                                    f"{report['serving_json']['min_confidence']}"))
    print(f"WROTE {args.artifact}/serving.json: "
          f"{json.dumps(report['serving_json'])}", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True)
    ap.add_argument("--artifact", required=True)
    ap.add_argument("--slice", dest="slice_name", required=True)
    ap.add_argument("--gold", default="")
    ap.add_argument("--pair-gold", default="")
    ap.add_argument("--official", action="store_true")
    ap.add_argument("--grid", default=DEFAULT_GRID)
    ap.add_argument("--rounds", type=int, default=4)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--precision-floor", type=float, default=0.0)
    ap.add_argument("--no-write-serving", action="store_true")
    ap.add_argument("--no-upload", action="store_true")
    args = ap.parse_args()

    os.makedirs(OUT_DIR, exist_ok=True)
    grid = [float(x) for x in args.grid.split(",") if x != ""]
    src_path = args.slice_name if os.path.isabs(args.slice_name) \
        else f"/code/data/{args.slice_name}"
    if not os.path.exists(src_path):
        raise SystemExit(f"slice missing: {src_path}")
    if args.limit:
        limited = os.path.join(OUT_DIR, "src.txt")
        with open(limited, "w", encoding="utf-8") as f:
            f.write("\n".join(slice_lines(src_path, args.limit)) + "\n")
        src_path = limited

    gold_tsv = ""
    if args.official:
        if args.limit:
            raise SystemExit("--limit is not supported with --official")
        scorer = "m2scorer"
    else:
        scorer = "gold_score"
        gold_tsv, _ = build_gold_tsv(src_path, args.slice_name, args.gold,
                                     args.limit, args.pair_gold)

    rows = []
    errors = []
    workers = max(1, min(args.workers, len(grid)))
    print(f"calibration sweep: lang={args.lang} artifact={args.artifact} "
          f"slice={args.slice_name} scorer={scorer} rounds={args.rounds} "
          f"grid={grid} workers={workers}", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
        futs = {ex.submit(score_point, args, mc, src_path, gold_tsv): mc
                for mc in grid}
        for fut in concurrent.futures.as_completed(futs):
            mc = futs[fut]
            try:
                rows.append(fut.result())
            except Exception as e:  # keep other points; report the failure
                detail = getattr(e, "stderr", "") or str(e)
                print(f"FAILED mc={mc}: {detail[-1000:]}", flush=True)
                errors.append({"min_confidence": mc, "error": detail[-1000:]})
    rows.sort(key=lambda r: r["min_confidence"])
    if not rows:
        raise SystemExit(f"all grid points failed: {errors}")
    eligible = [r for r in rows if r["precision"] >= args.precision_floor]
    if not eligible:
        raise SystemExit(f"no point clears precision floor "
                         f"{args.precision_floor}: {rows}")
    best = max(eligible, key=lambda r: (r["f0.5"], r["precision"]))
    default_row = next((r for r in rows if r["min_confidence"] == 0.5), None)
    current = read_existing_serving(args.artifact)
    serving = dict(current) if isinstance(current, dict) else {}
    serving["min_confidence"] = best["min_confidence"]
    report = {
        "lang": args.lang,
        "artifact": args.artifact,
        "slice": args.slice_name,
        "scorer": scorer,
        "rounds": args.rounds,
        "grid": grid,
        "precision_floor": args.precision_floor,
        "results": rows,
        "errors": errors,
        "chosen": best,
        "default_min_confidence": 0.5,
        "default": default_row,
        "lift_vs_default": ({
            "f0.5": round(best["f0.5"] - default_row["f0.5"], 4),
            "precision": round(best["precision"] - default_row["precision"], 4),
            "recall": round(best["recall"] - default_row["recall"], 4),
        } if default_row else None),
        "serving_json": serving,
    }
    print("CALIBRATION_JSON_BEGIN")
    print(json.dumps(report, indent=1))
    print("CALIBRATION_JSON_END")
    if args.no_upload:
        print("NO-UPLOAD: skipping calibration.json/serving.json upload",
              flush=True)
    else:
        upload_results(args, report, current)
    print("CALIBRATION COMPLETE", flush=True)


if __name__ == "__main__":
    main()
