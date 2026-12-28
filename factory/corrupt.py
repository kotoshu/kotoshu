"""Registry-driven corruption engine (KLF).

Implements the closed primitive set over YAML class tables
(factory/registry/<lang>.yaml). Languages whose SOTA technique needs
more than these primitives keep their proven dedicated engines
(scripts/corrupt_and_distill.py, corrupt_multilingual.py, ...) — the
orchestrator routes to them via `route: legacy_*` declarations.
Per-language SOTA techniques are pluggable; the pipeline is shared.

Rule kinds (spec["op"]), all configured from the registry YAML:

  swap            word in table -> a random alternative from its list
  context_swap    as swap, only when the previous token is numeric
  drop            delete a token found in table
  adjacent_swap   word order: swap two adjacent eligible words
  punct_drop      delete one punctuation token from the `punct` set
  suffix_toggle   toggle a suffix (e.g. -s) on an eligible word;
                  optional after_any / skip_any / only_any sets
  vowel_article   pick the article form by the next word's initial

`weight` (default 1) sets a class's share of the mixture. The engine is
seeded (--seed) and writes per-rule counts to <out>.report.json.
"""
import argparse
import json
import random
import re

try:
    import yaml
except ImportError:
    yaml = None

_LETTERS = re.compile(r"^[^\W\d_]+$")


def numeric(tok):
    return any(c.isdigit() for c in tok)


def _alpha(tok, min_len=2):
    return len(tok) >= min_len and bool(_LETTERS.match(tok))


def choose_class(classes, rng):
    """Weighted pick over the class list -> (name, spec)."""
    total = sum(spec.get("weight", 1) for _, spec in classes)
    r = rng.random() * total
    acc = 0.0
    for name, spec in classes:
        acc += spec.get("weight", 1)
        if r <= acc:
            return name, spec
    return classes[-1]


def _apply(words, spec, rng):
    """Apply one rule to a word list; returns the corrupted list or None."""
    op = spec["op"]
    table = spec.get("table", {})
    idxs = list(range(len(words)))
    rng.shuffle(idxs)
    if op in ("swap", "context_swap"):
        for i in idxs:
            w = words[i]
            if op == "context_swap" and not (
                    spec.get("prev_numeric") and i > 0 and numeric(words[i - 1])):
                continue
            if w in table:
                repl = table[w][rng.randrange(len(table[w]))]
                return words[:i] + [repl] + words[i + 1:]
    elif op == "drop":
        for i in idxs:
            if words[i] in table:
                return words[:i] + words[i + 1:]
    elif op == "adjacent_swap":
        min_len = spec.get("min_len", 3)
        skip = set(spec.get("skip", ()))
        pairs = [(i, i + 1) for i in range(len(words) - 1)
                 if _alpha(words[i], min_len) and _alpha(words[i + 1], min_len)
                 and words[i] not in skip and words[i + 1] not in skip]
        if pairs:
            k = pairs[rng.randrange(len(pairs))]
            out = words[:]
            out[k[0]], out[k[1]] = out[k[1]], out[k[0]]
            return out
    elif op == "punct_drop":
        punct = set(spec.get("punct", (".", ",")))
        cand = [i for i in idxs if words[i] in punct]
        if cand:
            return words[:cand[0]] + words[cand[0] + 1:]
    elif op == "suffix_toggle":
        suf = spec.get("suffix", "s")
        after = set(spec.get("after_any", ()))
        skip = set(spec.get("skip_any", ()))
        only = set(spec.get("only_any", ()))
        min_len = spec.get("min_len", 3)
        for i in idxs:
            w = words[i]
            lw = w.lower()
            if not lw.isalpha() or lw in skip or (only and lw not in only):
                continue
            if after and (i == 0 or words[i - 1].lower() not in after):
                continue
            if lw.endswith(suf):
                if len(lw) > min_len:
                    return words[:i] + [w[:-len(suf)]] + words[i + 1:]
            elif len(lw) >= min_len:
                return words[:i] + [w + suf] + words[i + 1:]
    elif op == "vowel_article":
        # inject article disagreement: the agreeing form (a + consonant,
        # an + vowel) is replaced by the disagreeing one
        forms = list(spec.get("forms", ("a", "an")))
        vowels = set(spec.get("vowels", "aeiou"))
        for i in idxs:
            w = words[i]
            lw = w.lower()
            if lw not in forms or i + 1 >= len(words):
                continue
            nxt = words[i + 1][:1].lower()
            if not nxt.isalpha():
                continue
            good = forms[1] if nxt in vowels else forms[0]
            bad = forms[0] if nxt in vowels else forms[1]
            if lw == good:
                bad = bad.capitalize() if w[:1].isupper() else bad
                return words[:i] + [bad] + words[i + 1:]
    else:
        raise ValueError(f"unknown corruption op: {op}")
    return None


def corrupt_tokens(words, classes, rng, rate):
    """Returns (corrupted words, class name) or None."""
    if rng.random() > rate:
        return None
    name, spec = choose_class(classes, rng)
    out = _apply(words, spec, rng)
    return (out, name) if out is not None else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("registry_yaml")
    ap.add_argument("segmented_tsv",
                    help="sentence\\tseg1 seg2 ... (or plain lines for whitespace languages)")
    ap.add_argument("out")
    ap.add_argument("--rate", type=float, default=None)
    ap.add_argument("--seed", type=int, default=20261017)
    ap.add_argument("--only", default="", help="comma list of classes to keep (per-rule A/B)")
    a = ap.parse_args()
    assert yaml, "pip install pyyaml"
    reg = yaml.safe_load(open(a.registry_yaml))
    rng = random.Random(a.seed)
    classes = list(reg["classes"].items())
    if a.only:
        keep = {c.strip() for c in a.only.split(",") if c.strip()}
        classes = [(n, s) for n, s in classes if n in keep]
        assert classes, f"--only {a.only} matched no classes"
    rate = a.rate or reg.get("rate", 0.8)
    sep = " " if reg.get("segmentation", "") == "whitespace" else ""
    n = attempts = 0
    counts = {}
    with open(a.out, "w") as out:
        for line in open(a.segmented_tsv):
            s, tab, words_str = line.rstrip("\n").partition("\t")
            if not tab:
                words_str = s
            if not words_str:
                continue
            attempts += 1
            words = words_str.split(" ") if tab else words_str.split()
            res = corrupt_tokens(words, classes, rng, rate)
            if res is not None:
                new, cls = res
                counts[cls] = counts.get(cls, 0) + 1
                out.write(json.dumps({"class": cls, "src": s, "clean": s,
                                      "corrupted": sep.join(new)},
                                     ensure_ascii=False) + "\n")
                n += 1
    report = {"seed": a.seed, "rate": rate, "attempts": attempts, "pairs": n,
              "classes": [name for name, _ in classes],
              "by_rule": dict(sorted(counts.items(), key=lambda kv: -kv[1]))}
    with open(a.out + ".report.json", "w") as rf:
        json.dump(report, rf, indent=1)
    print(f"wrote {n} corrupted pairs -> {a.out}")
    for name, _ in classes:
        print(f"  {name:14s} {counts.get(name, 0)}")


if __name__ == "__main__":
    main()
