"""Build the training corpus of one synthetic rule-pack A/B arm
(kotoshu/kotoshu#483).

An arm registry (factory/registry/deberta-en-synth-<arm>.yaml) carries a
`synth:` block on top of the ordinary training recipe:

  synth:
    base_corpus: deberta-en-real-mix_gector.jsonl  # source of base rows
    base_rows: 300000        # seeded sample size
    extra_rows: 30000        # optional: next seeded rows, disjoint
    seed: 483
    pack: {articles: 10000, the_drop: 10000, article_drop: 10000}

The corpus is `base_rows` rows sampled deterministically from the base
corpus, plus `extra_rows` further rows (the more-data control), plus the
rule pack: `pack` quotas built by factory/corrupt.py in count mode over
the clean base corpus (factory/registry/en-rules.yaml + its clean gate),
with the official benchmark and the frozen real-word eval excluded.

Usage (inside an HF Job or locally):

  python3 factory/synth_ab_build.py \
      --registry factory/registry/deberta-en-synth-prepositions.yaml \
      --rules factory/registry/en-rules.yaml \
      --base /in/deberta-en-real-mix_gector.jsonl \
      --clean /in/base_en_xl.txt \
      --conll14 /in/conll14_sources.txt \
      --conll14 /in/official-2014.combined.m2 \
      --eval-json /in/en.json --eval-clean /in/en.clean.jsonl \
      --out-dir /out

Writes <out-dir>/<lang>_gector.jsonl and <out-dir>/<lang>_synth_record.json
(counts, sha256 pins, exclusion stats, label-density figures).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--registry", required=True)
    ap.add_argument("--rules", required=True)
    ap.add_argument("--base", required=True, help="base gector corpus (jsonl)")
    ap.add_argument("--clean", default="", help="clean base corpus for the pack")
    ap.add_argument("--conll14", action="append", default=[])
    ap.add_argument("--eval-json", default="")
    ap.add_argument("--eval-clean", default="")
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--limit", type=int, default=0,
                    help="smoke: cap base_corpus lines read")
    args = ap.parse_args()

    import corrupt as C

    reg = C.load_registry(args.registry)
    rules = C.load_registry(args.rules)
    synth = reg.get("synth") or {}
    lang = reg["lang"]
    os.makedirs(args.out_dir, exist_ok=True)
    if synth.get("pack") or synth.get("extra_rows"):
        if not args.clean:
            raise SystemExit("--clean is required for an arm with a pack")
    record = {
        "lang": lang,
        "registry": os.path.basename(args.registry),
        "registry_sha256": sha256_file(args.registry),
        "rules_registry": os.path.basename(args.rules),
        "rules_registry_sha256": sha256_file(args.rules),
        "synth": synth,
        "inputs": {},
        "base_corpus": {"path": os.path.basename(args.base),
                        "sha256": sha256_file(args.base)},
    }

    # ---- deterministic base / control / pack sampling --------------------
    with open(args.base, encoding="utf-8") as fh:
        base_lines = [l for l in fh if l.strip()]
    if args.limit:
        base_lines = base_lines[:args.limit]
    n_base = int(synth.get("base_rows", 0))
    n_extra = int(synth.get("extra_rows", 0))
    if n_base + n_extra > len(base_lines):
        raise SystemExit(f"base_rows+extra_rows {n_base + n_extra} "
                         f"> base corpus {len(base_lines)}")
    seed = int(synth.get("seed", 483))
    rng = random.Random(seed)
    idx = list(range(len(base_lines)))
    rng.shuffle(idx)
    base_idx = sorted(idx[:n_base])
    extra_idx = sorted(idx[n_base:n_base + n_extra])

    pack_rows = []
    pack = synth.get("pack") or {}
    if pack:
        classes = {n: s for n, s in rules["classes"].items()}
        missing = [n for n in pack if n not in classes]
        if missing:
            raise SystemExit(f"pack classes not in {args.rules}: {missing}")
        gate = rules.get("clean_gate") or {}
        exclusion = None
        sources = []
        if args.conll14 or args.eval_json or args.eval_clean:
            exclusion = C.SentenceExclusion()
            for p in args.conll14:
                sents = C.m2_sentences(p) if p.endswith(".m2") \
                    else C.text_sentences(p)
                exclusion.add_sentences(sents, "conll14")
                sources.append({"path": os.path.basename(p),
                                "sha256": sha256_file(p)})
            if args.eval_json:
                d = json.load(open(args.eval_json, encoding="utf-8"))
                ctx = [c.get("sentence", "") for p in d.get("pairs", [])
                       for c in p.get("contexts", [])]
                exclusion.add_sentences(ctx, "eval_context")
                sources.append({"path": os.path.basename(args.eval_json),
                                "sha256": sha256_file(args.eval_json)})
            if args.eval_clean:
                exclusion.add_sentences(C.text_sentences(args.eval_clean),
                                        "eval_clean")
                sources.append({"path": os.path.basename(args.eval_clean),
                                "sha256": sha256_file(args.eval_clean)})
        clean_lines = C.load_lines(args.clean)
        pairs_path = os.path.join(args.out_dir, f"packs/{lang}_pairs.jsonl")
        pack_gector = os.path.join(args.out_dir, f"packs/{lang}.gector.jsonl")
        os.makedirs(os.path.dirname(pairs_path), exist_ok=True)
        stats = C.build_counts(clean_lines, classes, pack,
                               pairs_path, seed, sep=" ",
                               gate=gate, exclusion=exclusion)
        gector = C.gector_convert(pairs_path, pack_gector)
        with open(pack_gector, encoding="utf-8") as fh:
            pack_rows = [l for l in fh if l.strip()]
        record["pack"] = {
            "build": stats,
            "pairs_path": os.path.relpath(pairs_path, args.out_dir),
            "pairs_sha256": sha256_file(pairs_path),
            "gector_path": os.path.relpath(pack_gector, args.out_dir),
            "gector_sha256": sha256_file(pack_gector),
            "gector_rows": len(pack_rows),
            # pack-level label density (informational: a single-class
            # deletion/insertion pack trips the corpus-level gate alone)
            "gector_density": gector,
            "clean_corpus": os.path.basename(args.clean),
            "clean_corpus_sha256": sha256_file(args.clean),
            "exclusion": None if exclusion is None else {
                "sources": sources,
                "registered": dict(exclusion.registered),
                "jaccard": exclusion.jaccard,
            },
        }

    # ---- corpus = base sample + control rows + pack ----------------------
    out = os.path.join(args.out_dir, f"{lang}_gector.jsonl")
    n = 0
    with open(out, "w", encoding="utf-8") as fh:
        for i in base_idx:
            fh.write(base_lines[i])
            n += 1
        for i in extra_idx:
            fh.write(base_lines[i])
            n += 1
        for line in pack_rows:
            fh.write(line)
            n += 1
    density = C.corpus_label_stats(out)
    record["corpus"] = {
        "path": os.path.basename(out),
        "rows": n,
        "sha256": sha256_file(out),
        "base_rows": len(base_idx),
        "extra_rows": len(extra_idx),
        "pack_rows": len(pack_rows),
        "density": density,
        "density_gate": C.density_gate(density),
    }
    record_path = os.path.join(args.out_dir, f"{lang}_synth_record.json")
    with open(record_path, "w", encoding="utf-8") as fh:
        json.dump(record, fh, indent=1)
    print(f"{lang}: corpus {n} rows = base {len(base_idx)} + extra "
          f"{len(extra_idx)} + pack {len(pack_rows)} -> {out}")
    print(f"  sha256 {record['corpus']['sha256']}")
    print(f"  label-density gate {record['corpus']['density_gate']}: "
          f"{record['corpus']['density']['mean_edits']} edits/sent, "
          f"DELETE share {record['corpus']['density']['delete_share']}")
    print(f"  record {record_path}")


if __name__ == "__main__":
    main()
