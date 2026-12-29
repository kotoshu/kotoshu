"""W&I+LOCNESS (BEA-19 gold .m2) -> tokenized (src\ttgt) pairs TSV.

Owner decision #445: the gated learner corpora may be used for training.
Reads one or more .m2 files, applies each block's edits to its source
sentence, and writes "src tokens\ttgt tokens" lines (same TSV shape that
scripts/label_clang8.py consumes for GECToR labeling).

Usage: python3 factory/wi_locness_prep.py OUT.tsv M2 [M2 ...]
"""
import sys


def parse_m2(path):
    sent = None
    edits = []
    for line in open(path, encoding="utf-8"):
        line = line.rstrip("\n")
        if line.startswith("S "):
            if sent is not None:
                yield sent, edits
            sent, edits = line[2:], []
        elif line.startswith("A "):
            parts = line[2:].split("|||")
            span = parts[0].split()
            if len(span) != 2:
                continue
            start, end = int(span[0]), int(span[1])
            rep = parts[2] if len(parts) > 2 else ""
            edits.append((start, end, rep))
    if sent is not None:
        yield sent, edits


def apply_edits(sentence, edits):
    toks = sentence.split()
    out = []
    i = 0
    k = 0
    es = sorted(edits, key=lambda e: (e[0], -e[1]))
    while i < len(toks):
        if k < len(es) and es[k][0] == i:
            s, e, rep = es[k]
            k += 1
            if rep:
                out.extend(rep.split())
            i = max(e, i + 1)
        else:
            out.append(toks[i])
            i += 1
    return toks, out


def main():
    out_path, paths = sys.argv[1], sys.argv[2:]
    n = 0
    with open(out_path, "w", encoding="utf-8") as out:
        for p in paths:
            for sent, edits in parse_m2(p):
                src, tgt = apply_edits(sent, edits)
                if not src or not tgt:
                    continue
                out.write(" ".join(src) + "\t" + " ".join(tgt) + "\n")
                n += 1
    print(f"wrote {n} pairs -> {out_path}")


if __name__ == "__main__":
    main()
