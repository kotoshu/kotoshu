"""FCE (BEA-2019 v2.1) learner corpus -> GECToR-labeled rows (issue #501).

Reads the FCE .m2 files (or a src\\ttgt TSV), applies each block's golden
edits to its source sentence, and writes the GECToR rows the trainer
consumes, with the same quality filters as label_clang8.py:
1..80 tokens per side, at most 50% of source tokens edited.

Two exclusions are kept, as for the other English corpora:

- CoNLL-14 leak filter: drop a pair whose source sentence appears in
  the CoNLL-14 source list (--leak conll14_sources.txt);
- frozen real-word eval exclusion: the frozen real-word slate
  (eval/realword/en.json) is built from GitHub typo edits, so its
  leak risk is context-level — a training row that repeats a slate
  sentence would leak into that evaluation. Drop a pair whose source
  sentence appears among the slate's context sentences. (The mined
  corpus shares the GitHub source with the slate and additionally
  excludes slate (typo, correction) pairs; learner essays do not, and
  the incumbent corpus keeps co-occurring word pairs — W&I+LOCNESS
  rows carry 6,554 rows that share a slate word pair.)

Usage:
  python3 factory/fce_prep.py OUT.jsonl --m2 fce.train.gold.bea19.m2 \
      --leak conll14_sources.txt --realword eval/realword/en.json
"""
import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(REPO, "scripts"))

from wi_locness_prep import apply_edits, parse_m2  # noqa: E402
from gector_prep import extract  # noqa: E402


def load_leak(path):
    if not path:
        return set()
    with open(path, encoding="utf-8") as fh:
        return {" ".join(line.split()) for line in fh}


def load_realword_contexts(paths):
    """Frozen real-word eval context sentences: normalized whitespace."""
    contexts = set()
    for path in paths or []:
        data = json.load(open(path, encoding="utf-8"))
        for p in data.get("pairs", []):
            for ctx in p.get("contexts", []):
                sentence = ctx.get("sentence")
                if sentence:
                    contexts.add(" ".join(sentence.split()))
    return contexts


def hits_realword_slate(src, slate):
    """True when the source sentence is a frozen slate context."""
    return " ".join(src) in slate


def iter_pairs(paths):
    for path in paths:
        if path.endswith(".m2"):
            for sent, edits in parse_m2(path):
                src, tgt = apply_edits(sent, edits)
                yield src, tgt
        else:
            with open(path, encoding="utf-8") as fh:
                for line in fh:
                    parts = line.rstrip("\n").split("\t")
                    if len(parts) == 2:
                        yield parts[0].split(), parts[1].split()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--m2", nargs="+", default=[])
    ap.add_argument("--tsv", nargs="+", default=[])
    ap.add_argument("--leak", default=None)
    ap.add_argument("--realword", nargs="*", default=[])
    ap.add_argument("--max-frac-edited", type=float, default=0.5)
    args = ap.parse_args()

    leak = load_leak(args.leak)
    slate = load_realword_contexts(args.realword)
    kept = dropped = 0
    dropped_leak = dropped_slate = 0
    with open(args.out, "w", encoding="utf-8") as out:
        for src, tgt in iter_pairs(args.m2 + args.tsv):
            if not src or not tgt:
                dropped += 1
                continue
            if " ".join(src) in leak:
                dropped += 1
                dropped_leak += 1
                continue
            if hits_realword_slate(src, slate):
                dropped += 1
                dropped_slate += 1
                continue
            if not (1 <= len(src) <= 80) or not (1 <= len(tgt) <= 80):
                dropped += 1
                continue
            labels = extract(src, tgt)
            edited = sum(1 for lbl in labels if lbl != "$KEEP")
            if edited / max(len(src), 1) > args.max_frac_edited:
                dropped += 1
                continue
            out.write(json.dumps({"src_tokens": src, "labels": labels}) + "\n")
            kept += 1
    print(f"kept {kept}, dropped {dropped} "
          f"(conll14 leak {dropped_leak}, frozen real-word slate {dropped_slate})")


if __name__ == "__main__":
    main()
