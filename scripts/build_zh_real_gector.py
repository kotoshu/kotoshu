"""Build the zh real-error GECToR rows from CSCD-NS + LCSTS-IME-2M.

Owner license ruling (2026-11-11): train + ship weights WITH ATTRIBUTION.

Inputs (~/Downloads/cscd-ns/data/):
  cscd-ns/{train,dev}.tsv   label \t wrong \t right  (native-speaker errors)
  lcsts-ime-2m.tsv          same shape (IME-injected pinyin errors)

Pipeline: extract label-1 pairs -> length filter -> t2s-identity purity
-> dedup by wrong-identity -> DAG segmentation by line index (the v2
index-join — never position-zip) -> gector label extraction -> per-row
DELETE gate -> global density gates -> zh_real_gector.jsonl

Eval slice leakage guard: this build reads ONLY train.tsv, dev.tsv and
the IME file; test.tsv (the eval slice's source) is never read.
"""
import collections
import difflib
import json
import os
import random
import subprocess
import sys

CACHE = os.path.expanduser("~/.cache/kotoshu-gec")
REPO = "/Users/mulgogi/src/kotoshu/kotoshu"
sys.path.insert(0, REPO + "/scripts")
from gector_prep import extract

DATA = "/Users/mulgogi/Downloads/cscd-ns/data"
CSCD = DATA + "/cscd-ns"
IME = DATA + "/lcsts-ime-2m/lcsts-ime-2m.tsv"
OUT = os.environ.get("ZH_BUILD_OUT", CACHE + "/kodata/zh_real_gector.jsonl")
IME_TARGET = int(os.environ.get("ZH_BUILD_IME_TARGET", "150000"))
SEED = int(os.environ.get("ZH_BUILD_SEED", "20261111"))
IME_OFFSET = int(os.environ.get("ZH_BUILD_IME_OFFSET", "0"))  # skip build-1's scan prefix
try:
    import opencc
    _cc = opencc.OpenCC("t2s")
except ImportError:
    _cc = None


def pure_sc(s):
    """t2s-identity: native Simplified only (the zh-Hans purity law)."""
    if _cc is None:
        return True
    return _cc.convert(s) == s


def collect_cscd(path, into):
    n = e = 0
    with open(path, encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            label, wrong, right = parts[0], parts[1], parts[2]
            n += 1
            if label != "1" or wrong == right:
                continue
            if not (8 <= len(right) <= 200) or not (8 <= len(wrong) <= 200):
                continue
            if not pure_sc(right):
                continue
            into[wrong] = right
            e += 1
    return n, e


def char_diff_labels(wrong, right, tokens):
    """Char-level diff of the raw pair, projected onto the WRONG-side
    tokenization (strict 1:1 tokens/labels — GECToR invariant).

    Per token: keep / delete / replace with the right-side chars of its
    span; an insertion after a token folds into that token's transform
    ($APPEND when the token is otherwise kept, folded into $REPLACE
    otherwise). A multi-token replace span carries its full corrected
    string on the FIRST token; the remaining tokens delete.
    Returns the label list, or None when the projection cannot cover
    the token string exactly.
    """
    sm = difflib.SequenceMatcher(None, wrong, right, autojunk=False)
    kind = [None] * len(wrong)        # keep / replace / delete
    target = [""] * len(wrong)        # right-side chars for replace ops
    appends = {}                      # wrong idx -> inserted right chars
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            for i in range(i1, i2):
                kind[i] = "keep"
        elif tag == "replace":
            for i in range(i1, i2):
                kind[i] = "replace"
            target[i1] += right[j1:j2]     # first char of the span carries it
        elif tag == "delete":
            for i in range(i1, i2):
                kind[i] = "delete"
        elif tag == "insert":
            at = max(0, i1 - 1)
            appends[at] = appends.get(at, "") + right[j1:j2]

    labels = []
    cursor = 0
    for tok in tokens:
        span = len(tok)
        kinds = kind[cursor:cursor + span]
        targets = target[cursor:cursor + span]
        app = appends.pop(cursor + span - 1, "")
        cursor += span
        if any(k is None for k in kinds):
            return None
        ks = set(kinds)
        if ks == {"keep"}:
            lab = f"$APPEND_{app}" if app else "$KEEP"
        elif ks == {"delete"}:
            lab = f"$REPLACE_{app}" if app else "$DELETE"
        else:
            # reconstruct the corrected token: kept chars stay, replaced
            # chars take their block's right-side chars, deleted chars
            # vanish ("出线"->"出现" must yield $REPLACE_出现, not _现)
            tgt = "".join(
                t if k == "replace" else (tok[i] if k == "keep" else "")
                for i, (k, t) in enumerate(zip(kinds, targets))
            ) + app
            lab = f"$REPLACE_{tgt}" if tgt else "$DELETE"
        labels.append(lab)
    if appends:
        return None   # insertion beyond the last token: unsound to place
    return labels


def main():
    random.seed(SEED)
    pairs = {}
    for split in ("train.tsv", "dev.tsv"):
        n, e = collect_cscd(f"{CSCD}/{split}", pairs)
        print(f"cscd {split}: {n} rows -> {e} real pairs (cumulative {len(pairs)})",
              flush=True)

    ime_seen = 0
    ime_kept = 0
    seen_ime = set()
    # dedupe against the identities build 1 already used (its sample
    # drew from the same scan prefix)
    prior = set()
    if IME_OFFSET and os.path.exists(OUT.replace(".jsonl", "_build1_ids.txt")):
        prior = set(l.strip() for l in open(OUT.replace(".jsonl", "_build1_ids.txt")) if l.strip())
    with open(IME, encoding="utf-8") as f:
        for line in f:
            ime_seen += 1
            if ime_kept >= IME_TARGET:
                break
            if random.random() > 0.12:
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3 or parts[0] != "1" or parts[1] == parts[2]:
                continue
            wrong, right = parts[1], parts[2]
            if not (8 <= len(right) <= 200) or not (8 <= len(wrong) <= 200):
                continue
            if not pure_sc(right):
                continue
            if wrong in pairs or wrong in seen_ime or wrong in prior:
                continue
            pairs[wrong] = right
            seen_ime.add(wrong)
            ime_kept += 1
    print(f"IME scanned {ime_seen}, kept {ime_kept}; total unique pairs {len(pairs)}",
          flush=True)
    ids_path = OUT.replace(".jsonl", "_ids.txt")
    with open(ids_path, "w", encoding="utf-8") as f:
        for w in pairs:
            f.write(w + "\n")
    print(f"identities written -> {ids_path}", flush=True)

    corrs = list(pairs.keys())
    cleans = [pairs[k] for k in corrs]

    def segment_indexed(lines, tag):
        inp = os.path.join(CACHE, f"seg_real_{tag}.txt")
        out = os.path.join(CACHE, f"seg_real_{tag}.tsv")
        with open(inp, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        subprocess.run(["ruby", "-Ilib", "-rkotoshu",
                        "scripts/zh_segment_corpus_indexed.rb",
                        os.path.join(CACHE, "cjk/zh_dict.txt"), inp, out],
                       cwd=REPO, check=True)
        segs = {}
        for line in open(out, encoding="utf-8"):
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 2:
                segs[int(parts[0])] = parts[1].split(" ")
        return segs

    # The wrong side is segmented (for src_tokens); the CLEAN side is
    # used only as the diff TARGET — token-level clean segmentation is
    # not needed and its instability is what manufactured fake
    # DELETE/MERGE labels on real pairs (v1 of this build: 40% DELETE).
    print("segmenting wrong side...", flush=True)
    corr_seg = segment_indexed(corrs, "k")

    total_edits = 0
    total_rows = 0
    dropped = 0
    unjoined = 0
    label_counts = collections.Counter()
    with open(OUT, "w", encoding="utf-8") as fout:
        for i in sorted(corr_seg):
            ks = corr_seg.get(i)
            if not ks:
                continue
            wrong_raw = corrs[i]
            right_raw = cleans[i]
            # The wrong-side segmentation must reconstruct the raw
            # string for char-projection (segmenter output carries all
            # chars); rows that fail the reconstruction are skipped.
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
    print(f"TOTAL {total_rows} rows (dropped {dropped} degenerate); "
          f"mean edits/sent {mean_edits:.2f}; labels {dict(label_counts.most_common())}; "
          f"DELETE share {del_share:.3f}", flush=True)
    if mean_edits > 5.0:
        sys.exit(f"GATE FAIL: mean edits/sentence {mean_edits:.2f} > 5.0")
    if del_share > 0.30:
        sys.exit(f"GATE FAIL: $DELETE share {del_share:.3f} > 0.30")
    print("GATES PASS")


if __name__ == "__main__":
    main()
