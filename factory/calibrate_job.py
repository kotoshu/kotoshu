"""In-job body of the per-language calibration sweep (issue #462).

Decodes one or more held-out slices at a grid of MIN_CONFIDENCE values
through the Ruby serving path (scripts/grammar_gector_decode.rb,
ROUNDS=4), scores each point with the gate scorer (official M2 for en,
factory/gold_score.py for the corruption-gold slices), selects the
operating point (max F0.5; tie-break higher precision), and records the
sweep table + recommended serving.json.

Chinese slices are word-segmented 1:1 before decoding (--seg zh, the
eval_stage convention); multi-slice sweeps (zh-Hans + zh-Hant on the
shared cjk artifact) aggregate F0.5 weighted by sentence count.

Outputs:
  - /tmp/calib/calibration_<lang>.json (also uploaded to
    <upload-repo>/<artifact>/calibration.json or the model repo root)
  - serving.json updated when the chosen min_confidence differs from
    what the artifact carries (unless --no-write-serving)

Mounts: /model (artifact dir or model repo), /code
        (kotoshu/kotoshu-code), /app/lib, /app/scripts, /app/factory.
"""
from __future__ import annotations
import argparse
import concurrent.futures
import json
import os
import re
import subprocess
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


def build_paired_gold_tsv(src_lines, clean_path, out_tsv, min_sim=0.6):
    """Pair corrupted sources to an unaligned clean-gold corpus by best
    token alignment (es probe slices: probe sources are corrupted copies
    of a subset of the clean corpus). Requires a unique best match per
    source above min_sim; writes out_tsv."""
    import difflib
    clean = slice_lines(clean_path, 0)
    clean_toks = [c.split() for c in clean]
    used = set()
    with open(out_tsv, "w", encoding="utf-8") as f:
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
    return out_tsv


def build_gold_tsv(src_path, slice_name, gold_arg, limit, out_tsv,
                   pair_gold=""):
    """Write out_tsv for a corruption-gold slice.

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
        return build_paired_gold_tsv(src_lines, path, out_tsv), []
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
    if all("\t" in l for l in gold_lines):
        with open(out_tsv, "w", encoding="utf-8") as f:
            f.write("\n".join(gold_lines) + "\n")
    else:
        assert len(gold_lines) == len(src_lines), (
            f"gold/source line mismatch: {len(gold_lines)} gold vs {len(src_lines)} sources")
        with open(out_tsv, "w", encoding="utf-8") as f:
            for s, g in zip(src_lines, gold_lines):
                f.write(f"{s}\t{g}\n")
    return out_tsv, gold_lines


def segment_zh(src_path, out_path):
    """Segment a Chinese slice 1:1 with the eval-stage segmenter."""
    sh(["ruby", "-I/app/lib", "-rkotoshu",
        "/app/scripts/zh_segment_eval.rb", "/code/data/zh_dict.txt",
        src_path, out_path])
    return out_path


def score_point(args, mc, jobs):
    env = dict(os.environ, MIN_CONFIDENCE=str(mc), ROUNDS=str(args.rounds))
    env.pop("MARGIN", None)
    t0 = time.monotonic()
    per = {}
    for idx, job in enumerate(jobs):
        out_path = os.path.join(OUT_DIR, f"{args.lang}_mc{mc}_{idx}.txt")
        print(f"START mc={mc} slice={job['slice']} -> {out_path}", flush=True)
        sh(["ruby", "-I/app/lib", "-rkotoshu",
            "/app/scripts/grammar_gector_decode.rb", "/model",
            job["decode_src"], out_path], env=env)
        if args.official:
            m2 = sh(["python3", "/code/data/m2scorer/scripts/m2scorer.py",
                     "--max_unchanged_words", "2", out_path,
                     "/code/data/official-2014.combined.m2"]).stdout
            metrics = parse_m2(m2)
        else:
            score_json = os.path.join(OUT_DIR,
                                      f"{args.lang}_mc{mc}_{idx}.score.json")
            sh(["python3", "/app/factory/gold_score.py", job["gold_tsv"],
                out_path, "--json", score_json])
            metrics = json.load(open(score_json))
        entry = {"precision": metrics["precision"],
                 "recall": metrics["recall"],
                 "f0.5": metrics["f0.5"],
                 "sentences": job["sentences"]}
        if "gold_edits" in metrics:
            entry["gold_edits"] = metrics["gold_edits"]
        per[job["slice"]] = entry
    total_w = sum(j["sentences"] for j in jobs) or 1
    precision = sum(per[j["slice"]]["precision"] * j["sentences"]
                    for j in jobs) / total_w
    recall = sum(per[j["slice"]]["recall"] * j["sentences"]
                 for j in jobs) / total_w
    f05 = sum(per[j["slice"]]["f0.5"] * j["sentences"]
              for j in jobs) / total_w
    row = {"min_confidence": mc,
           "precision": round(precision, 4),
           "recall": round(recall, 4),
           "f0.5": round(f05, 4),
           "seconds": round(time.monotonic() - t0, 1),
           "slices": per}
    detail = " ".join(f"{s}:P={m['precision']:.4f},R={m['recall']:.4f},"
                      f"F0.5={m['f0.5']:.4f}" for s, m in per.items())
    print(f"DONE  mc={mc} P={row['precision']:.4f} R={row['recall']:.4f} "
          f"F0.5={row['f0.5']:.4f} ({row['seconds']}s) {detail}",
          flush=True)
    return row


def upload_prefix(args):
    return "" if args.upload_type == "model" else f"{args.artifact}/"


def read_existing_serving(args):
    try:
        from huggingface_hub import hf_hub_download
        path = hf_hub_download(args.upload_repo,
                               f"{upload_prefix(args)}serving.json",
                               repo_type=args.upload_type)
        return json.load(open(path))
    except Exception:
        return None


def upload_results(args, report, current):
    from huggingface_hub import HfApi
    api = HfApi()
    prefix = upload_prefix(args)
    local = os.path.join(OUT_DIR, f"calibration_{args.lang}.json")
    with open(local, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=1)
    api.upload_file(path_or_fileobj=local,
                    path_in_repo=f"{prefix}calibration.json",
                    repo_type=args.upload_type, repo_id=args.upload_repo,
                    commit_message=f"calibrate {args.artifact}: sweep table")
    print(f"UPLOADED {args.upload_repo}/{prefix}calibration.json", flush=True)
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
                    path_in_repo=f"{prefix}serving.json",
                    repo_type=args.upload_type, repo_id=args.upload_repo,
                    commit_message=(f"calibrate {args.artifact}: "
                                    f"min_confidence "
                                    f"{report['serving_json']['min_confidence']}"))
    print(f"WROTE {args.upload_repo}/{prefix}serving.json: "
          f"{json.dumps(report['serving_json'])}", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True)
    ap.add_argument("--artifact", required=True)
    ap.add_argument("--slice", dest="slice_name", required=True,
                    help="comma-separated source slice names")
    ap.add_argument("--gold", default="",
                    help="optional gold override (comma-separated per slice)")
    ap.add_argument("--pair-gold", default="")
    ap.add_argument("--seg", default="", choices=["", "zh"])
    ap.add_argument("--official", action="store_true")
    ap.add_argument("--grid", default=DEFAULT_GRID)
    ap.add_argument("--rounds", type=int, default=4)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--precision-floor", type=float, default=0.0)
    ap.add_argument("--upload-repo", default=REPO_ID)
    ap.add_argument("--upload-type", default="dataset")
    ap.add_argument("--no-write-serving", action="store_true")
    ap.add_argument("--no-upload", action="store_true")
    args = ap.parse_args()

    os.makedirs(OUT_DIR, exist_ok=True)
    grid = [float(x) for x in args.grid.split(",") if x != ""]
    slice_names = [s.strip() for s in args.slice_name.split(",") if s.strip()]
    gold_args = [g.strip() for g in args.gold.split(",") if g.strip()]
    if gold_args and len(gold_args) not in (1, len(slice_names)):
        raise SystemExit("--gold must be one value or one per slice")
    if args.pair_gold and len(slice_names) > 1:
        raise SystemExit("--pair-gold supports a single slice")
    if args.official and len(slice_names) > 1:
        raise SystemExit("--official supports a single slice")
    if args.limit and args.official:
        raise SystemExit("--limit is not supported with --official")

    jobs = []
    for idx, sl in enumerate(slice_names):
        src_path = sl if os.path.isabs(sl) else f"/code/data/{sl}"
        if not os.path.exists(src_path):
            raise SystemExit(f"slice missing: {src_path}")
        raw_src = src_path
        if args.limit:
            raw_src = os.path.join(OUT_DIR, f"src_{idx}.txt")
            with open(raw_src, "w", encoding="utf-8") as f:
                f.write("\n".join(slice_lines(src_path, args.limit)) + "\n")
        decode_src = raw_src
        if args.seg == "zh":
            decode_src = segment_zh(raw_src,
                                    os.path.join(OUT_DIR, f"seg_{idx}.txt"))
        gold_tsv = ""
        if not args.official:
            g_arg = gold_args[idx] if gold_args else ""
            gold_tsv, _ = build_gold_tsv(
                raw_src, sl, g_arg, args.limit,
                os.path.join(OUT_DIR, f"gold_{idx}.tsv"), args.pair_gold)
        jobs.append({"slice": sl, "decode_src": decode_src,
                     "gold_tsv": gold_tsv,
                     "sentences": len(slice_lines(raw_src, 0))})

    scorer = "m2scorer" if args.official else "gold_score"
    rows = []
    errors = []
    workers = max(1, min(args.workers, len(grid)))
    print(f"calibration sweep: lang={args.lang} artifact={args.artifact} "
          f"slices={slice_names} scorer={scorer} seg={args.seg or '-'} "
          f"rounds={args.rounds} grid={grid} workers={workers} "
          f"upload={args.upload_type}:{args.upload_repo}", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
        futs = {ex.submit(score_point, args, mc, jobs): mc for mc in grid}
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
    current = read_existing_serving(args)
    serving = dict(current) if isinstance(current, dict) else {}
    serving["min_confidence"] = best["min_confidence"]
    report = {
        "lang": args.lang,
        "artifact": args.artifact,
        "slice": args.slice_name,
        "slices": slice_names,
        "seg": args.seg,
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
