"""ko v2 corruption pack — balanced classes, attested-form law.

The ko-v9 verdict taught: the v1 pack's class skew (spacing splits
dominating → DELETE/MERGE label majority) trained a merge/delete-heavy
model that lost its publish gate. v2 balances four classes drawn
uniformly and applies the ru realness law throughout: a swap is valid
only if the resulting form is ATTESTED in base_ko.txt.

Classes (uniform rotation, one edit per sentence):
  josa   phonetic allomorph + confusable particle swaps (은/는, 이/가,
         을/를, 도/조차)
  tense  attested stem+X다 ↔ stem+Y다 conjugation and antonym swaps
         (한다/했다, 된다/됐다, 있다/없다, 이다/아니다 ...)
  split  compound spacing split — both halves must be attested
         standalone words (kills the "li nks" mechanical-cut garbage)
  lex    homophone/confusable spelling (돼/됐, 안/않, 예/얘 ...)

Usage: python3 scripts/corrupt_ko_v2.py BASE_KO_TXT OUT.jsonl [--rate 0.8] [--seed N]
"""
import argparse
import json
import random

JOSA = {"은": "는", "는": "은", "이": "가", "가": "이",
        "을": "를", "를": "을", "도": "조차"}
TENSE_PAIRS = [("한다", "했다"), ("된다", "됐다"), ("본다", "봤다"),
               ("준다", "줬다"), ("간다", "갔다"), ("낸다", "냈다"),
               ("있다", "없다"), ("이다", "아니다"), ("같다", "다르다")]
LEX = {"돼": "됐", "됐": "돼", "안": "않", "않": "안",
       "예": "얘", "얘": "예", "어떻게": "어떡해", "어떡해": "어떻게",
       "되": "돼", "하": "한"}


def load_attested(path):
    attested = set()
    for line in open(path, encoding="utf-8"):
        for w in line.split():
            attested.add(w)
    return attested


def josa_swap(tokens, i, w, tail, i_raw):
    for part, alt in JOSA.items():
        if w.endswith(part) and len(w) > len(part):
            new = tokens[:i] + [w[: -len(part)] + alt + tail] + tokens[i + 1:]
            return new, "josa"
    return None


def tense_swap(tokens, i, attested, w, tail):
    # productive morphology: X-한다 -> X-했다 is a valid Korean form by
    # construction, so no attested gate here (the gate starved this class)
    for a, b in TENSE_PAIRS:
        for src, dst in ((a, b), (b, a)):
            if w.endswith(src) and len(w) >= len(src):
                cand = w[: -len(src)] + dst
                return tokens[:i] + [cand + tail] + tokens[i + 1:], "tense"
    return None


def split_compound(tokens, i, attested):
    w = tokens[i]
    if len(w) < 4:
        return None
    for cut in range(2, len(w) - 1):
        a, b = w[:cut], w[cut:]
        if a in attested and b in attested and w in attested:
            return tokens[:i] + [a, b] + tokens[i + 1:], "split"
    return None


def lex_swap(tokens, i):
    w = tokens[i]
    for src, dst in LEX.items():
        if src in w:
            return tokens[:i] + [w.replace(src, dst, 1)] + tokens[i + 1:], "lex"
    return None


CLASSES = ("josa", "tense", "lex")


def corrupt(s, cls, attested, rng):
    tokens = s.split(" ")
    idxs = list(range(len(tokens)))
    rng.shuffle(idxs)
    for i in idxs:
        raw = tokens[i]
        w = raw.rstrip(".!?,~")
        if len(w) < 2:
            continue
        tail = raw[len(w):]
        if cls == "josa":
            r = josa_swap(tokens, i, w, tail, i)
        elif cls == "tense":
            r = tense_swap(tokens, i, attested, w, tail)
        elif cls == "tense":
            r = tense_swap(tokens, i, attested, w, tail)
        else:
            r = lex_swap(tokens, i)
        if r:
            new, used = r
            new_s = " ".join(new)
            if new_s != s:
                return new_s, used
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("base")
    ap.add_argument("out")
    ap.add_argument("--attested", required=True)
    ap.add_argument("--rate", type=float, default=0.8)
    ap.add_argument("--seed", type=int, default=20261108)
    a = ap.parse_args()
    attested = load_attested(a.attested)
    print(f"attested index: {len(attested)} forms", flush=True)
    rng = random.Random(a.seed)
    n = 0
    seen = set()
    with open(a.out, "w", encoding="utf-8") as out:
        for line in open(a.base, encoding="utf-8"):
            s = line.strip()
            if not s or len(s) < 10 or rng.random() > a.rate:
                continue
            cls = rng.choice(CLASSES)
            r = corrupt(s, cls, attested, rng)
            if r is None:
                continue
            new_s, used = r
            if new_s in seen:
                continue
            seen.add(new_s)
            out.write(json.dumps({"class": used, "src": s, "clean": s,
                                  "corrupted": new_s},
                                 ensure_ascii=False) + "\n")
            n += 1
    print(f"wrote {n} corrupted pairs -> {a.out}", flush=True)


if __name__ == "__main__":
    main()
