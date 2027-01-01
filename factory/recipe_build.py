"""Build a training pack from a seed-pinned corruption recipe (issue #519).

A recipe is a registry YAML under factory/recipes/ consumed by
factory/corrupt.py: `seed`, `clean_gate`, and `classes`, where each class
carries its generator `op`, its parameters, `count` (the quota in count
mode) and `error_class` (the recipe-family label the coverage report
groups by).

  python3 factory/recipe_build.py --recipe factory/recipes/recipe-en.yaml \
      --clean ~/.cache/.../base_en_xl.txt --clean-asset base-corpus-en-xl \
      --out-dir OUT [--count NAME=N ...] [--seed N] [--no-gector] \
      [--exclude-conll14 PATH ...] [--exclude-eval-json PATH] \
      [--exclude-eval-clean PATH]

Writes into OUT: <lang>.pairs.jsonl, <lang>.gector.jsonl and
<lang>.recipe.json. The same recipe, clean corpus and seed reproduce both
outputs byte for byte; the report carries counts and hashes only
(aggregate-only, never corpus text). `--check` validates the recipe set
without building; `--selftest` runs the deterministic checks.
"""
from __future__ import annotations

import argparse
import collections
import glob
import hashlib
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import corrupt as C  # noqa: E402

RECIPE_DIR = os.path.join(HERE, "recipes")

# the ten recipe families of kotoshu/kotoshu#519 plus three auxiliary
# labels the English rule pack needs (capitalisation, insertion, deletion)
FAMILIES = (
    "keyboard_noise", "homophone_confusion", "inflection", "agreement",
    "tense", "article", "preposition", "word_order", "punctuation",
    "spacing", "capitalization", "insertion", "deletion",
)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def validate_recipe(path):
    """Load one recipe and return a list of problems (empty when valid)."""
    problems = []
    reg = C.load_registry(path)
    for key in ("lang", "seed", "classes"):
        if key not in reg:
            problems.append(f"{os.path.basename(path)}: missing {key!r}")
    classes = reg.get("classes") or {}
    if not classes:
        problems.append(f"{os.path.basename(path)}: no classes")
    for name, spec in classes.items():
        op = spec.get("op")
        if op not in C.OPS:
            problems.append(f"{os.path.basename(path)}: class {name}: unknown op {op!r}")
        ec = spec.get("error_class")
        if not ec:
            problems.append(f"{os.path.basename(path)}: class {name}: missing error_class")
        elif ec not in FAMILIES:
            problems.append(f"{os.path.basename(path)}: class {name}: unknown error_class {ec!r}")
        if int(spec.get("count", 0)) <= 0:
            problems.append(f"{os.path.basename(path)}: class {name}: count must be > 0")
    if "clean_gate" not in reg:
        problems.append(f"{os.path.basename(path)}: missing clean_gate")
    return problems


def build_exclusion(args):
    if not (args.exclude_conll14 or args.exclude_eval_json
            or args.exclude_eval_clean):
        return None, None
    exclusion = C.SentenceExclusion()
    sources = []
    for p in args.exclude_conll14:
        sents = C.m2_sentences(p) if p.endswith(".m2") else C.text_sentences(p)
        exclusion.add_sentences(sents, "conll14")
        sources.append({"name": os.path.basename(p), "sha256": sha256_file(p)})
    if args.exclude_eval_json:
        d = json.load(open(args.exclude_eval_json, encoding="utf-8"))
        ctx = [c.get("sentence", "") for p in d.get("pairs", [])
               for c in p.get("contexts", [])]
        exclusion.add_sentences(ctx, "eval_context")
        sources.append({"name": os.path.basename(args.exclude_eval_json),
                        "sha256": sha256_file(args.exclude_eval_json)})
    if args.exclude_eval_clean:
        exclusion.add_sentences(C.text_sentences(args.exclude_eval_clean),
                                "eval_clean")
        sources.append({"name": os.path.basename(args.exclude_eval_clean),
                        "sha256": sha256_file(args.exclude_eval_clean)})
    info = {"sources": sources, "registered": dict(exclusion.registered),
            "jaccard": exclusion.jaccard}
    return exclusion, info


def coverage(classes, by_rule, pairs_path, gector_path):
    """Measured error-class coverage: pairs and GECToR rows per family.

    Paired with the per-family shares of the built pack. A pair row maps
    to a GECToR row when its corrupted side tokenizes to 1..90 tokens
    (the gector_convert skip rule)."""
    rule_family = {n: s["error_class"] for n, s in classes.items()}
    rows_by_rule = collections.Counter()
    gector_rows = 0
    with open(pairs_path, encoding="utf-8") as fh:
        for line in fh:
            r = json.loads(line)
            src = r.get("corrupted", r.get("src"))
            if not src or not src.split() or len(src.split()) > 90:
                continue
            gector_rows += 1
            rows_by_rule[r["class"]] += 1
    total_pairs = sum(by_rule.values())
    fam = collections.OrderedDict()
    for name, spec in classes.items():
        ec = spec["error_class"]
        if ec not in fam:
            fam[ec] = {"classes": [], "pairs": 0, "gector_rows": 0}
        fam[ec]["classes"].append(name)
        fam[ec]["pairs"] += by_rule.get(name, 0)
        fam[ec]["gector_rows"] += rows_by_rule.get(name, 0)
    out = collections.OrderedDict()
    for ec in FAMILIES:
        if ec not in fam:
            continue
        v = fam[ec]
        v["pairs_share"] = round(v["pairs"] / total_pairs, 4) if total_pairs else 0.0
        v["gector_share"] = round(v["gector_rows"] / gector_rows, 4) if gector_rows else 0.0
        out[ec] = v
    return out, dict(sorted(rows_by_rule.items())), gector_rows


def build_recipe(recipe_path, clean_path, out_dir, clean_asset="", seed=None,
                 count_overrides=None, write_gector=True, exclusion_args=None,
                 max_lines=0):
    reg = C.load_registry(recipe_path)
    problems = validate_recipe(recipe_path)
    if problems:
        raise SystemExit("invalid recipe:\n  " + "\n  ".join(problems))
    lang = reg["lang"]
    seed = int(seed if seed is not None else reg["seed"])
    classes = dict(reg["classes"])
    quotas = {n: int(s.get("count", 0)) for n, s in classes.items()}
    for n, v in (count_overrides or {}).items():
        if n not in classes:
            raise SystemExit(f"--count names unknown class {n!r}")
        quotas[n] = int(v)
    quotas = {n: q for n, q in quotas.items() if q > 0}
    active = {n: classes[n] for n in quotas}

    sep = " " if reg.get("segmentation", "") == "whitespace" else ""
    lines = C.load_lines(clean_path, max_lines)
    os.makedirs(out_dir, exist_ok=True)
    pairs_path = os.path.join(out_dir, f"{lang}.pairs.jsonl")
    stats = C.build_counts(lines, active, quotas, pairs_path, seed, sep=sep,
                           gate=reg.get("clean_gate") or {},
                           exclusion=exclusion_args[0] if exclusion_args else None)
    report = {
        "issue": "kotoshu/kotoshu#519",
        "recipe": os.path.basename(recipe_path),
        "recipe_sha256": sha256_file(recipe_path),
        "lang": lang,
        "seed": seed,
        "clean_corpus": {
            "asset": clean_asset or None,
            "file_sha256": sha256_file(clean_path),
            "lines": len(lines),
        },
        "mode": "counts",
        "quotas": quotas,
        "pairs": stats["pairs"],
        "pairs_path": os.path.basename(pairs_path),
        "pairs_sha256": sha256_file(pairs_path),
        "shortfall": stats["shortfall"],
        "lines_visited": stats["lines_visited"],
        "clean_lines": stats["clean_lines"],
        "rejected_lines": stats["rejected_lines"],
        "clean_gate": {**C.DEFAULT_GATE, **(reg.get("clean_gate") or {})},
        "by_rule": stats["by_rule"],
    }
    if exclusion_args and exclusion_args[1] is not None:
        report["exclusion"] = exclusion_args[1]

    gector_info = None
    rows_by_rule = {}
    if write_gector:
        gector_path = os.path.join(out_dir, f"{lang}.gector.jsonl")
        gector_info = C.gector_convert(pairs_path, gector_path)
        gector_info["path"] = os.path.basename(gector_path)
        gector_info["sha256"] = sha256_file(gector_path)
        gector_info["density_gate"] = C.density_gate(gector_info)
        cov, rows_by_rule, gector_rows = coverage(active, stats["by_rule"],
                                                  pairs_path, gector_path)
        if gector_rows != gector_info["rows"]:
            raise SystemExit(f"coverage row mismatch: {gector_rows} vs "
                             f"{gector_info['rows']}")
        report["gector"] = gector_info
        report["error_class_coverage"] = cov
        report["gector_rows_by_rule"] = rows_by_rule
    else:
        cov, rows_by_rule, _ = coverage(active, stats["by_rule"], pairs_path, "")
        report["error_class_coverage"] = cov

    report_path = os.path.join(out_dir, f"{lang}.recipe.json")
    with open(report_path, "w", encoding="utf-8") as fh:
        json.dump(report, fh, indent=1, sort_keys=True)
        fh.write("\n")
    return report, report_path


def selftest():
    # the committed recipe set is structurally valid
    recipes = sorted(glob.glob(os.path.join(RECIPE_DIR, "recipe-*.yaml")))
    assert recipes, "no recipes under factory/recipes/"
    for r in recipes:
        probs = validate_recipe(r)
        assert not probs, probs

    # deterministic count-mode build over a generated prose fixture
    fixture = []
    for i in range(400):
        fixture.append(f"The number {i} is written on the list and on the page.")
        fixture.append(f"She always walks to the station in the morning.")
    classes = {
        "kb": {"op": "keyboard_typo", "layout": "qwerty", "min_len": 4,
               "error_class": "keyboard_noise", "count": 12},
        "sp": {"op": "space_toggle", "min_len": 5,
               "error_class": "spacing", "count": 10},
        "dup": {"op": "word_dup", "error_class": "insertion", "count": 8},
        "prep": {"op": "swap", "case_fold": True,
                 "table": {"in": ["on"], "on": ["at"]},
                 "error_class": "preposition", "count": 10},
    }
    with tempfile.TemporaryDirectory() as d:
        clean = os.path.join(d, "clean.txt")
        with open(clean, "w", encoding="utf-8") as fh:
            fh.write("\n".join(fixture) + "\n")
        rec = {"lang": "xx", "seed": 519, "segmentation": "whitespace",
               "clean_gate": {"min_tokens": 4, "max_tokens": 60},
               "classes": classes}
        import yaml
        rp = os.path.join(d, "recipe-xx.yaml")
        with open(rp, "w", encoding="utf-8") as fh:
            yaml.safe_dump(rec, fh, sort_keys=False)
        assert validate_recipe(rp) == []
        a = build_recipe(rp, clean, os.path.join(d, "a"), clean_asset="fixture")
        b = build_recipe(rp, clean, os.path.join(d, "b"), clean_asset="fixture")
        assert a[0] == b[0] and a[0]["pairs"] == 40, a[0]
        assert a[0]["shortfall"] == {}
        g = a[0]["gector"]
        assert g["density_gate"] == C.density_gate(g), g
        assert g["mean_edits"] <= 5.0
        for name in ("xx.pairs.jsonl", "xx.gector.jsonl"):
            assert open(os.path.join(d, "a", name), "rb").read() == \
                open(os.path.join(d, "b", name), "rb").read()
        cov = a[0]["error_class_coverage"]
        assert set(cov) == {"keyboard_noise", "spacing", "insertion", "preposition"}
        assert sum(v["pairs"] for v in cov.values()) == 40
        # aggregate-only report: no fixture sentence text leaks into it
        raw = open(a[1], encoding="utf-8").read()
        assert "The number" not in raw and "station" not in raw
    print("recipe_build selftest OK")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--recipe", help="recipe YAML (factory/recipes/recipe-<lang>.yaml)")
    ap.add_argument("--clean", help="clean sentence corpus, one sentence per line")
    ap.add_argument("--clean-asset", default="", help="registry asset id of the clean corpus")
    ap.add_argument("--out-dir")
    ap.add_argument("--seed", type=int, default=None)
    ap.add_argument("--count", action="append", default=[], metavar="NAME=N")
    ap.add_argument("--max-lines", type=int, default=0)
    ap.add_argument("--no-gector", action="store_true")
    ap.add_argument("--exclude-conll14", action="append", default=[])
    ap.add_argument("--exclude-eval-json", default="")
    ap.add_argument("--exclude-eval-clean", default="")
    ap.add_argument("--check", action="store_true", help="validate every committed recipe")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        selftest()
        return
    if a.check:
        rc = 0
        for r in sorted(glob.glob(os.path.join(RECIPE_DIR, "recipe-*.yaml"))):
            probs = validate_recipe(r)
            print(("ok   " if not probs else "FAIL ") + os.path.basename(r))
            for p in probs:
                print("  " + p)
            rc = rc or bool(probs)
        raise SystemExit(1 if rc else 0)
    if not (a.recipe and a.clean and a.out_dir):
        ap.error("--recipe, --clean and --out-dir are required")
    counts = C.parse_counts(a.count) if a.count else {}
    exclusion = build_exclusion(a)
    report, path = build_recipe(
        a.recipe, a.clean, a.out_dir, clean_asset=a.clean_asset, seed=a.seed,
        count_overrides=counts, write_gector=not a.no_gector,
        exclusion_args=exclusion, max_lines=a.max_lines)
    print(f"{report['lang']}: {report['pairs']} pairs, "
          f"{report['gector']['rows'] if 'gector' in report else 0} gector rows "
          f"-> {path}")
    for ec, v in report["error_class_coverage"].items():
        print(f"  {ec:20s} pairs {v['pairs']:6d} ({v['pairs_share']:.1%})  "
              f"rows {v['gector_rows']:6d}")
    if report["shortfall"]:
        print(f"  shortfall: {report['shortfall']}")


if __name__ == "__main__":
    main()
