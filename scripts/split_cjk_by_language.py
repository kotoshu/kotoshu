#!/usr/bin/env python3
"""Split the cjk union GECToR corpus by language and Chinese variant.

Owner ruling (2026-12-21): a string-bound GECToR tagger has no
representation for grammar relations (they are nodes/relationships in a
semantic model, not token labels), so a union over zh / ko / ja is
language interference — train dedicated per-language/variant models:

  zh-hans-v1  the v11 mix zh-Hans rows + the NaCGEC-archive zh rows
              (the cjk-v15 25% sample, seed 20261220)
  zh-hant-v1  the v11 mix zh-Hant rows
  ja-v1       the v11 mix ja rows
  (ko already has the dedicated grammar-ko model)

Classification is measured, not assumed: kana -> ja, Hangul -> ko, the
remaining CJK rows -> zh, split with opencc's TSCharacters table (a row
with any traditional character is zh-Hant, else zh-Hans).

Inputs:
  ~/.cache/kotoshu-gec/kodata/cjk_gector_v11_mix.jsonl   (1,454,363 rows)
  ~/.cache/kotoshu-gec/corpora/cjk-v15_gector.jsonl      (v11 + NaCGEC sample)
Outputs (rows keep their original JSON lines verbatim) and .sha256 sidecars:
  ~/.cache/kotoshu-gec/corpora/zh-hans-v1_gector.jsonl
  ~/.cache/kotoshu-gec/corpora/zh-hant-v1_gector.jsonl
  ~/.cache/kotoshu-gec/corpora/ja-v1_gector.jsonl
"""
import collections
import hashlib
import json
import os
import re
import sys

CACHE = os.path.expanduser("~/.cache/kotoshu-gec")
V11 = os.path.join(CACHE, "kodata", "cjk_gector_v11_mix.jsonl")
V15 = os.path.join(CACHE, "corpora", "cjk-v15_gector.jsonl")
V11_ROWS = 1454363

KANA = re.compile("[぀-ヿ]")
HANGUL = re.compile("[가-힣ᄀ-ᇿ㄰-㆏]")


def traditional_chars():
    import opencc
    path = os.path.join(os.path.dirname(opencc.__file__), "dictionary",
                        "TSCharacters.txt")
    chars = set()
    with open(path, encoding="utf-8") as f:
        for line in f:
            for ch in line.split("\t")[0]:
                chars.add(ch)
    return chars


def classify(text, trad):
    if KANA.search(text):
        return "ja"
    if HANGUL.search(text):
        return "ko"
    if any(ch in trad for ch in text):
        return "zh-hant"
    return "zh-hans"


def main():
    trad = traditional_chars()
    outs = {k: open(os.path.join(CACHE, "corpora", f"{k}_gector.jsonl"),
                    "w", encoding="utf-8")
            for k in ("zh-hans-v1", "zh-hant-v1", "ja-v1")}
    counts = collections.Counter()
    with open(V11, encoding="utf-8") as f:
        for line in f:
            text = "".join(json.loads(line)["src_tokens"])
            cls = classify(text, trad)
            counts[cls] += 1
            if cls == "ko":
                continue
            key = {"zh-hans": "zh-hans-v1", "zh-hant": "zh-hant-v1",
                   "ja": "ja-v1"}[cls]
            outs[key].write(line)
    # the NaCGEC-archive rows (the cjk-v15 25% sample) are zh-Hans
    with open(V15, encoding="utf-8") as f:
        for i, line in enumerate(f):
            if i < V11_ROWS:
                continue
            outs["zh-hans-v1"].write(line)
            counts["nacgec-sample"] += 1
    for key, fh in outs.items():
        fh.close()
        path = os.path.join(CACHE, "corpora", f"{key}_gector.jsonl")
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        with open(path + ".sha256", "w", encoding="utf-8") as f:
            f.write(h.hexdigest() + "\n")
        n = sum(1 for _ in open(path, encoding="utf-8"))
        print(f"{key}: {n} rows -> {path} sha256 {h.hexdigest()[:16]}…")
    print("classified:", dict(counts))
    expected = {"zh-hans-v1": 452913 + 185048, "zh-hant-v1": 176448,
                "ja-v1": 348938}
    for key, want in expected.items():
        got = sum(1 for _ in open(os.path.join(CACHE, "corpora",
                                               f"{key}_gector.jsonl"),
                                  encoding="utf-8"))
        if got != want:
            sys.exit(f"{key}: {got} rows, expected {want}")


if __name__ == "__main__":
    main()
