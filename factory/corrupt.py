"""Registry-driven corruption engine (KLF).

Implements the closed primitive set over YAML class tables
(factory/registry/<lang>.yaml). Languages whose leading technique needs
more than these primitives keep their proven dedicated engines
(scripts/corrupt_and_distill.py, corrupt_multilingual.py, ...) — the
orchestrator routes to them via `route: legacy_*` declarations.
Per-language leading techniques are pluggable; the pipeline is shared.

Rule kinds (spec["op"]), all configured from the registry YAML:

  swap            word in table -> a random alternative from its list
  context_swap    as swap, only when the previous token is numeric
  drop            delete a token found in table
  adjacent_swap   word order: swap two adjacent eligible words
  punct_drop      delete one punctuation token from the `punct` set
  suffix_toggle   toggle a suffix (e.g. -s) on an eligible word;
                  optional after_any / skip_any / only_any sets
  vowel_article   pick the article form by the next word's initial

Rule kinds of the English rule pack (kotoshu/kotoshu#483):

  verb_s          subject-verb agreement through the third-person -s:
                  drop it after a singular subject, add it after a
                  plural one
  verb_tense      tense substitution from a table, gated on time cues
  verb_form       verb form after a modal / infinitive "to" -> gerund
  case_toggle     capitalization: lower the sentence start, or
                  capitalize a mid-sentence word
  det_number      demonstrative number: this<->these, that<->those
  word_dup        insertion: duplicate an adjacent word
  insert_word     insertion: add a word after a trigger word

Recipe families of the corpus programme (kotoshu/kotoshu#519):

  keyboard_typo   keyboard noise: adjacent-key substitution, letter
                  transposition, doubled or dropped letter on one word
                  (`layout`: qwerty | qwertz | azerty; `modes` weighted)
  space_toggle    spacing: join two adjacent words, split a word, or
                  detach trailing punctuation ("dog," -> "dog ,")

`weight` (default 1) sets a class's share of the mixture; `count` sets a
class's quota in count mode. The engine is seeded (--seed) and writes
per-rule counts to <out>.report.json.

Two modes:

  mixture (default, `--rate`)    every clean line gets one weighted class
                                 draw; the class applies or the line is
                                 skipped
  counts (`--count NAME=N`,      each named class gets exactly N pairs;
  `--counts-from-registry`)      every clean line feeds at most one class

Count mode is the deterministic per-rule path: a seeded permutation of
the clean corpus is walked once, the classes with a remaining quota are
tried in a rotating order on each eligible line, and the walk stops when
every quota is filled. The same registry, corpus and seed reproduce the
pairs byte for byte.

Clean-sentence gate and frozen-eval exclusion (count mode): a
`clean_gate` block in the registry rejects lines that are not single
prose sentences, and the `--exclude-*` flags keep the official benchmark
and the frozen real-word eval out of the pack:

  --exclude-conll14 PATH     CoNLL-14 sources (.txt) and/or the official
                             M2 file (sources + every annotator's corrected
                             variant); exact or token-Jaccard >= 0.8 match
  --exclude-eval-json PATH   frozen eval JSON: every pair context sentence
  --exclude-eval-clean PATH  frozen eval clean lines (jsonl); exact or
                             token-Jaccard >= 0.8 match

`--gector-out PATH` converts the pairs to GECToR rows with the canonical
scripts/gector_prep.py label extraction and reports the label-density
figures (mean edits/sentence, $DELETE share).
"""
import argparse
import collections
import hashlib
import json
import os
import random
import re
import sys

try:
    import yaml
except ImportError:
    yaml = None

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

_LETTERS = re.compile(r"^[^\W\d_]+$")
_WORD_TOK = re.compile(r"[a-z0-9]+(?:'[a-z]+)?")

# ---------------------------------------------------------- clean-sentence gate

_SENT_START = re.compile(r"^[\"'“‘(\[]*([A-Za-z])")
_SENT_END = re.compile(r"[.!?][\"'”’)\]]*$")
# same tables as the real-error miner (models-fasttext-onnx
# scripts/mine_real_errors.py): characters that never occur in clean
# prose, and the prose-like whitespace-token shape
_CODE_CHARS = re.compile(r"[{}\[\]<>|\\/*=@#$^~`_]|://|\t")
_PROSE_WORD = re.compile(
    r"^[\"'(\[]*[A-Za-z0-9\u00C0-\u024F][A-Za-z0-9\u00C0-\u024F'’.\-]*"
    r"[\"')\].,;:!?%°]*$")

DEFAULT_GATE = {"min_tokens": 4, "max_tokens": 60,
                "min_prose_ratio": 0.85, "sentence_case": True,
                "require_end_punct": True}


def numeric(tok):
    return any(c.isdigit() for c in tok)


def _alpha(tok, min_len=2):
    return len(tok) >= min_len and bool(_LETTERS.match(tok))


def prose_word_ratio(tokens):
    ok = sum(1 for t in tokens if _PROSE_WORD.match(t))
    return ok / len(tokens) if tokens else 0.0


def clean_gate_reason(sentence, gate=None):
    """Why a clean line is rejected for a synthetic pack, or None.

    A pack's clean side is the training target, so only single prose
    sentences qualify: no glued headings (double spaces), list or code
    lines, fragments, or run-on chunks."""
    g = dict(DEFAULT_GATE)
    g.update(gate or {})
    if not sentence or sentence != sentence.strip():
        return "whitespace"
    if "  " in sentence:
        return "double_space"
    toks = sentence.split()
    if len(toks) < g["min_tokens"]:
        return "too_short"
    if len(toks) > g["max_tokens"]:
        return "too_long"
    if _CODE_CHARS.search(sentence):
        return "code_chars"
    if g["sentence_case"]:
        m = _SENT_START.match(toks[0])
        if not m or not m.group(1).isupper():
            return "start_case"
    if g["require_end_punct"] and not _SENT_END.search(toks[-1]):
        return "end_punct"
    if prose_word_ratio(toks) < g["min_prose_ratio"]:
        return "prose_ratio"
    return None


# ------------------------------------------------------------------- morphology

_3SG_IRREGULAR = {"have": "has", "do": "does", "go": "goes"}
_3SG_IRREGULAR_BASE = {"has": "have", "does": "do", "goes": "go"}
_GERUND_DOUBLE = set("""run sit set put get stop plan drop begin swim win cut
hit chat shop tap nod dig beg ban fit jog rub slam slip spin spot step trap
wrap admit commit control occur permit prefer refer regret submit transfer
travel cancel label model signal total""".split())


def base_from_3sg(word):
    """Base form of a third-person-singular verb, or None."""
    lw = word.lower()
    if lw in _3SG_IRREGULAR_BASE:
        return _3SG_IRREGULAR_BASE[lw]
    if lw.endswith("ies") and len(lw) > 4:
        return word[:-3] + "y"
    if lw.endswith(("ches", "shes", "sses", "xes", "zes")):
        return word[:-2]
    if lw.endswith("oes") and len(lw) > 4:
        return word[:-2]
    if lw.endswith("s") and not lw.endswith(("ss", "us", "is")):
        return word[:-1]
    return None


def inflect_3sg(base):
    lw = base.lower()
    if lw in _3SG_IRREGULAR:
        return _3SG_IRREGULAR[lw]
    if lw.endswith(("s", "x", "z", "ch", "sh", "o")):
        return base + "es"
    if lw.endswith("y") and len(lw) > 2 and lw[-2] not in "aeiou":
        return base[:-1] + "ies"
    return base + "s"


def inflect_ing(base):
    lw = base.lower()
    if lw.endswith("ie"):
        return base[:-2] + "ying"
    if lw.endswith("e") and not lw.endswith(("ee", "oe", "ye")):
        return base[:-1] + "ing"
    if lw in _GERUND_DOUBLE:
        return base + base[-1] + "ing"
    return base + "ing"


def _match_case(src, repl):
    """Carry src's capitalization onto the replacement."""
    if not repl:
        return repl
    if src.isupper() and len(src) > 1:
        return repl.upper()
    if src[:1].isupper():
        return repl[:1].upper() + repl[1:]
    return repl


def _shuffled(items, rng):
    xs = list(items)
    rng.shuffle(xs)
    return xs


def _table_key(table, word, fold):
    """Exact table key, else the case-folded one when `fold` is on."""
    if word in table:
        return word
    if fold:
        lw = word.lower()
        if lw in table:
            return lw
    return None


def _skip_adverbs_back(words, i, adverbs, max_gap):
    """Index of the subject of the verb at i: walk back over at most
    max_gap adverbs. -1 when the walk leaves the sentence."""
    k = i - 1
    gaps = 0
    while k >= 0 and words[k].lower() in adverbs and gaps < max_gap:
        k -= 1
        gaps += 1
    return k


def _skip_adverbs_fwd(words, i, adverbs, max_gap):
    """Index of the first token after i that is not an adverb, or None."""
    j = i + 1
    gaps = 0
    while j < len(words) and words[j].lower() in adverbs and gaps < max_gap:
        j += 1
        gaps += 1
    return j if j < len(words) else None


# ------------------------------------------------------------- pretokenizers

# punctuation detached from words, the way the official CoNLL-14 sources
# are tokenized ("However, if" -> "However , if"); digits keep their
# decimal points ("3.5" stays one token) and apostrophes stay inside words
_SPLIT_PUNCT = re.compile(
    r"(?<!\d)[.,;:!?](?!\d)|(?<=\d)[.,;:!?](?!\d)|[()]")


def split_punct(tokens):
    out = []
    for t in tokens:
        out.extend(p for p in _SPLIT_PUNCT.sub(r" \g<0> ", t).split(" ") if p)
    return out


PRETOKENIZERS = {"split_punct": split_punct}


# -------------------------------------------------------------------- rule ops

OPS = {}


def _op(name):
    def deco(fn):
        OPS[name] = fn
        return fn
    return deco


@_op("swap")
def _op_swap(words, spec, rng):
    """swap / context_swap: table word -> a random alternative."""
    table = spec.get("table", {})
    fold = spec.get("case_fold", False)
    context = spec["op"] == "context_swap"
    for i in _shuffled(range(len(words)), rng):
        w = words[i]
        if context and not (spec.get("prev_numeric") and i > 0
                            and numeric(words[i - 1])):
            continue
        key = _table_key(table, w, fold)
        if key is None:
            continue
        repl = table[key][rng.randrange(len(table[key]))]
        return words[:i] + [_match_case(w, repl) if key != w else repl] \
            + words[i + 1:]
    return None


@_op("drop")
def _op_drop(words, spec, rng):
    """drop: delete a token found in table."""
    table = spec.get("table", {})
    fold = spec.get("case_fold", False)
    for i in _shuffled(range(len(words)), rng):
        if _table_key(table, words[i], fold) is not None:
            return words[:i] + words[i + 1:]
    return None


@_op("adjacent_swap")
def _op_adjacent_swap(words, spec, rng):
    """Word order: swap two adjacent eligible words."""
    min_len = spec.get("min_len", 3)
    skip = {s.lower() for s in spec.get("skip", ())}
    pairs = [(i, i + 1) for i in range(len(words) - 1)
             if _alpha(words[i], min_len) and _alpha(words[i + 1], min_len)
             and words[i].lower() not in skip
             and words[i + 1].lower() not in skip]
    if pairs:
        k = pairs[rng.randrange(len(pairs))]
        out = words[:]
        out[k[0]], out[k[1]] = out[k[1]], out[k[0]]
        return out
    return None


@_op("punct_drop")
def _op_punct_drop(words, spec, rng):
    """Delete one punctuation token; with `attached: true` also one
    punctuation character attached to a word ("dog," -> "dog")."""
    punct = set(spec.get("punct", (".", ",")))
    idxs = _shuffled(range(len(words)), rng)
    if not spec.get("attached", False):
        cand = [i for i in idxs if words[i] in punct]
        if cand:
            return words[:cand[0]] + words[cand[0] + 1:]
        return None
    skip = {s.lower() for s in spec.get("skip", ())}
    edits = {}
    for i in idxs:
        w = words[i]
        if w in punct:
            edits[i] = None
        elif len(w) > 2 and w[-1] in punct and w[-2].isalpha() \
                and w[:-1].lower() not in skip \
                and not any(c in punct for c in w[:-1]):
            edits[i] = w[:-1]
    if not edits:
        return None
    i = _shuffled(edits, rng)[0]
    new = edits[i]
    return words[:i] + ([] if new is None else [new]) + words[i + 1:]


@_op("suffix_toggle")
def _op_suffix_toggle(words, spec, rng):
    """Toggle a suffix (e.g. -s) on an eligible word."""
    suf = spec.get("suffix", "s")
    after = {s.lower() for s in spec.get("after_any", ())}
    skip = {s.lower() for s in spec.get("skip_any", ())}
    only = {s.lower() for s in spec.get("only_any", ())}
    min_len = spec.get("min_len", 3)
    for i in _shuffled(range(len(words)), rng):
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
    return None


@_op("vowel_article")
def _op_vowel_article(words, spec, rng):
    # inject article disagreement: the agreeing form (a + consonant,
    # an + vowel) is replaced by the disagreeing one
    forms = list(spec.get("forms", ("a", "an")))
    vowels = set(spec.get("vowels", "aeiou"))
    for i in _shuffled(range(len(words)), rng):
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
    return None


@_op("verb_s")
def _op_verb_s(words, spec, rng):
    """Subject-verb agreement through the third-person -s.

    after_any         singular subjects: the agreeing -s verb loses it
    plural_after_any  plural subjects: the base verb gains the -s
    only_any          base verbs both paths may touch
    adverbs           tokens skipped between the subject and its verb
    """
    after = {s.lower() for s in spec.get("after_any", ())}
    plural_after = {s.lower() for s in spec.get("plural_after_any", ())}
    skip = {s.lower() for s in spec.get("skip_any", ())}
    only = {s.lower() for s in spec.get("only_any", ())}
    adverbs = {s.lower() for s in spec.get("adverbs", ())}
    max_gap = int(spec.get("max_gap", 2))
    min_len = spec.get("min_len", 3)
    for i in _shuffled(range(len(words)), rng):
        w = words[i]
        lw = w.lower()
        if i == 0 or not lw.isalpha() or lw in skip or len(lw) < min_len:
            continue
        k = _skip_adverbs_back(words, i, adverbs, max_gap)
        if k < 0:
            continue
        subj = words[k].lower()
        if subj in after:
            # only listed base verbs: "this thing" must not become
            # "this thin" — the suffix alone does not make a verb
            base = base_from_3sg(w)
            if base and base.lower() != lw and base.lower() in only:
                return words[:i] + [_match_case(w, base)] + words[i + 1:]
        elif subj in plural_after and lw in only and not lw.endswith("s"):
            return words[:i] + [_match_case(w, inflect_3sg(w))] + words[i + 1:]
    return None


@_op("verb_tense")
def _op_verb_tense(words, spec, rng):
    """Tense substitution from a table (clean form -> wrong tense)."""
    table = spec.get("table", {})
    cues = [re.compile(c, re.I) for c in spec.get("cues", ())]
    if cues:
        text = " ".join(words)
        if not any(c.search(text) for c in cues):
            return None
    for i in _shuffled(range(len(words)), rng):
        w = words[i]
        key = _table_key(table, w, True)
        if key is None:
            continue
        repl = table[key][rng.randrange(len(table[key]))]
        return words[:i] + [_match_case(w, repl)] + words[i + 1:]
    return None


@_op("verb_form")
def _op_verb_form(words, spec, rng):
    """Verb form after a modal or the infinitive "to" -> gerund
    ("can go" -> "can going")."""
    modals = {s.lower() for s in spec.get("modals", ())}
    skip = {s.lower() for s in spec.get("skip", ())}
    adverbs = {s.lower() for s in spec.get("adverbs", ())}
    only = {s.lower() for s in spec.get("only_any", ())}
    max_gap = int(spec.get("max_gap", 2))
    min_len = spec.get("min_len", 2)
    cands = []
    for i, w in enumerate(words[:-1]):
        lw = w.lower()
        if lw not in modals and not (spec.get("to_infinitive", True)
                                     and lw == "to"):
            continue
        j = _skip_adverbs_fwd(words, i, adverbs, max_gap)
        if j is None:
            continue
        v = words[j]
        vw = v.lower()
        if not v.isalpha() or len(vw) < min_len or vw in skip \
                or vw.endswith("ing") or (lw == "to" and vw not in only):
            continue
        cands.append(j)
    if not cands:
        return None
    j = cands[rng.randrange(len(cands))]
    return words[:j] + [_match_case(words[j], inflect_ing(words[j]))] \
        + words[j + 1:]


@_op("case_toggle")
def _op_case_toggle(words, spec, rng):
    """Capitalization errors: lower the sentence start, or capitalize a
    mid-sentence word (`modes` is a weighted list)."""
    modes = spec.get("modes") or [{"mode": "start_lower", "weight": 1}]
    total = sum(int(m.get("weight", 1)) for m in modes)
    r = rng.random() * total
    mode = modes[-1]["mode"]
    acc = 0
    for m in modes:
        acc += int(m.get("weight", 1))
        if r <= acc:
            mode = m["mode"]
            break
    if mode == "start_lower":
        if not words:
            return None
        w = words[0]
        m = _SENT_START.match(w)
        # the pronoun "I" and initials ("J.") are already correct
        if m and (len(w) > 2 or w == "A") and not w.isupper() \
                and not w.endswith("."):
            pos = m.start(1)
            return [w[:pos] + w[pos].lower() + w[pos + 1:]] + words[1:]
        return None
    if mode == "word_cap":
        skip = {s.lower() for s in spec.get("skip", ())}
        min_len = spec.get("min_len", 4)
        cand = [i for i in range(1, len(words)) if _alpha(words[i], min_len)
                and words[i][0].islower() and words[i].lower() not in skip]
        if cand:
            i = cand[rng.randrange(len(cand))]
            return words[:i] + [words[i].capitalize()] + words[i + 1:]
    return None


@_op("det_number")
def _op_det_number(words, spec, rng):
    """Demonstrative number: this<->these, that<->those. A guarded word
    ("that", also a conjunction) is only rewritten at the sentence start
    or after a word from `allow_prev`."""
    table = spec.get("table", {})
    allow_prev = {s.lower() for s in spec.get("allow_prev", ())}
    guarded = {s.lower() for s in spec.get("guard_first", ("that",))}
    for i in _shuffled(range(len(words)), rng):
        w = words[i]
        lw = w.lower()
        if lw not in table:
            continue
        if lw in guarded and i > 0 and words[i - 1].lower() not in allow_prev:
            continue
        repl = table[lw][rng.randrange(len(table[lw]))]
        return words[:i] + [_match_case(w, repl)] + words[i + 1:]
    return None


@_op("word_dup")
def _op_word_dup(words, spec, rng):
    """Insertion: duplicate an adjacent word ("the dog" -> "the dog dog")."""
    min_len = spec.get("min_len", 3)
    skip = {s.lower() for s in spec.get("skip", ())}
    cand = [i for i in range(1, len(words) - 1) if _alpha(words[i], min_len)
            and words[i][0].islower() and words[i].lower() not in skip
            and words[i - 1].lower() != words[i].lower()
            and words[i + 1].lower() != words[i].lower()]
    if cand:
        i = cand[rng.randrange(len(cand))]
        return words[:i] + [words[i], words[i]] + words[i + 1:]
    return None


@_op("insert_word")
def _op_insert_word(words, spec, rng):
    """Insertion: add a word after a trigger word ("discuss the" ->
    "discuss about the") or before one ("that is" -> ", that is")."""
    after = {k.lower(): list(v) for k, v in spec.get("after", {}).items()}
    before = {k.lower(): list(v) for k, v in spec.get("before", {}).items()}
    cands = []
    for i, w in enumerate(words):
        lw = w.lower()
        if after and i + 1 < len(words) and w.isalpha() and lw in after:
            cands.append((i, "after"))
        if before and i > 0 and lw in before:
            cands.append((i, "before"))
    for i, where in _shuffled(cands, rng):
        table = after if where == "after" else before
        repls = table[words[i].lower()]
        repl = repls[rng.randrange(len(repls))]
        at = i + 1 if where == "after" else i
        if (at > 0 and words[at - 1].lower() == repl.lower()) or \
                (at < len(words) and words[at].lower() == repl.lower()):
            continue  # already there
        return words[:at] + [repl] + words[at:]
    return None


# ---------------------------------------------------- keyboard and spacing

_KEYBOARD_ROWS = {
    "qwerty": ["qwertyuiop", "asdfghjkl", "zxcvbnm"],
    "qwertz": ["qwertzuiop", "asdfghjkl", "yxcvbnm"],
    "azerty": ["azertyuiop", "qsdfghjklm", "wxcvbn"],
}

_KB_CACHE = {}


def keyboard_neighbors(layout):
    """Letter -> list of adjacent keys on `layout` (same-row left/right and
    the nearest keys of the rows above and below)."""
    if layout in _KB_CACHE:
        return _KB_CACHE[layout]
    rows = _KEYBOARD_ROWS.get(layout)
    if not rows:
        raise ValueError(f"unknown keyboard layout: {layout!r}")
    nbr = {}
    for r, row in enumerate(rows):
        for i, ch in enumerate(row):
            n = set()
            if i > 0:
                n.add(row[i - 1])
            if i + 1 < len(row):
                n.add(row[i + 1])
            for rr in (r - 1, r + 1):
                if 0 <= rr < len(rows):
                    for off in (0, -1):
                        j = i + off
                        if 0 <= j < len(rows[rr]):
                            n.add(rows[rr][j])
            n.discard(ch)
            nbr[ch] = sorted(n)
    _KB_CACHE[layout] = nbr
    return nbr


def _weighted_mode(modes, rng):
    total = sum(int(m.get("weight", 1)) for m in modes)
    r = rng.random() * total
    acc = 0
    for m in modes:
        acc += int(m.get("weight", 1))
        if r <= acc:
            return m["mode"]
    return modes[-1]["mode"]


@_op("keyboard_typo")
def _op_keyboard_typo(words, spec, rng):
    """Keyboard noise on one eligible word: substitute a letter with an
    adjacent key, transpose two adjacent letters, double a letter, or
    omit a letter (`min_len` applies to omit)."""
    nbr = keyboard_neighbors(spec.get("layout", "qwerty"))
    modes = spec.get("modes") or [{"mode": "substitute", "weight": 3},
                                  {"mode": "transpose", "weight": 2},
                                  {"mode": "double", "weight": 1},
                                  {"mode": "omit", "weight": 1}]
    skip = {s.lower() for s in spec.get("skip_any", ())}
    min_len = spec.get("min_len", 4)
    cand = [i for i, w in enumerate(words)
            if w.isalpha() and len(w) >= 2 and w.lower() not in skip]
    if not cand:
        return None
    for i in _shuffled(cand, rng):
        w = words[i]
        lw = w.lower()
        mode = _weighted_mode(modes, rng)
        if mode == "substitute":
            pos = [k for k, ch in enumerate(lw) if ch in nbr]
            if not pos:
                continue
            k = pos[rng.randrange(len(pos))]
            choices = nbr[lw[k]]
            repl = choices[rng.randrange(len(choices))]
            if w[k].isupper():
                repl = repl.upper()
            nw = w[:k] + repl + w[k + 1:]
        elif mode == "transpose":
            if len(lw) < 3:
                continue
            k = rng.randrange(len(lw) - 1)
            if lw[k] == lw[k + 1]:
                continue
            nw = w[:k] + w[k + 1] + w[k] + w[k + 2:]
        elif mode == "double":
            if len(lw) < 3:
                continue
            k = rng.randrange(len(lw))
            nw = w[:k] + w[k] + w[k:]
        elif mode == "omit":
            if len(lw) < min_len:
                continue
            k = rng.randrange(1, len(lw) - 1)   # keep the outer letters
            nw = w[:k] + w[k + 1:]
        else:
            raise ValueError(f"unknown keyboard_typo mode: {mode!r}")
        if nw != w:
            return words[:i] + [nw] + words[i + 1:]
    return None


@_op("space_toggle")
def _op_space_toggle(words, spec, rng):
    """Spacing noise: join two adjacent words ("the dog" -> "thedog"),
    split a word ("however" -> "how ever"), or detach trailing
    punctuation ("dog," -> "dog ,")."""
    modes = spec.get("modes") or [{"mode": "join", "weight": 2},
                                  {"mode": "split", "weight": 2},
                                  {"mode": "punct_space", "weight": 1}]
    skip = {s.lower() for s in spec.get("skip_any", ())}
    min_len = spec.get("min_len", 4)
    mode = _weighted_mode(modes, rng)
    if mode == "join":
        pairs = [i for i in range(len(words) - 1)
                 if _alpha(words[i], 3) and _alpha(words[i + 1], 3)
                 and words[i].lower() not in skip
                 and words[i + 1].lower() not in skip]
        if not pairs:
            return None
        i = pairs[rng.randrange(len(pairs))]
        return words[:i] + [words[i] + words[i + 1]] + words[i + 2:]
    if mode == "split":
        cand = [i for i, w in enumerate(words)
                if w.isalpha() and len(w) >= min_len and w.lower() not in skip]
        if not cand:
            return None
        i = cand[rng.randrange(len(cand))]
        w = words[i]
        k = rng.randrange(2, len(w) - 1)
        return words[:i] + [w[:k], w[k:]] + words[i + 1:]
    if mode == "punct_space":
        cand = [i for i, w in enumerate(words)
                if len(w) > 2 and w[-1] in ",.;:!?" and w[-2].isalpha()
                and w[:-1].lower() not in skip]
        if not cand:
            return None
        i = cand[rng.randrange(len(cand))]
        return words[:i] + [words[i][:-1], words[i][-1]] + words[i + 1:]
    raise ValueError(f"unknown space_toggle mode: {mode!r}")


def apply_rule(words, name, spec, rng):
    """Apply one rule class; returns the corrupted word list or None."""
    op = spec["op"]
    if op not in OPS:
        raise ValueError(f"unknown corruption op: {op}")
    return OPS[op](words, spec, rng)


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


def corrupt_tokens(words, classes, rng, rate):
    """Mixture mode: returns (corrupted words, class name) or None."""
    if rng.random() > rate:
        return None
    name, spec = choose_class(classes, rng)
    out = apply_rule(words, name, spec, rng)
    return (out, name) if out is not None else None


# ------------------------------------------------------------ eval exclusion

JACCARD = 0.8


def _norm_tokens(s):
    return tuple(_WORD_TOK.findall(s.lower()))


def _ngrams(toks, n=3):
    return [tuple(toks[i:i + n]) for i in range(len(toks) - n + 1)]


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


class SentenceExclusion:
    """Keeps the official benchmark and the frozen eval out of a pack.

    A sentence is blocked when it equals (after token normalization) or
    near-duplicates (token-set Jaccard >= 0.8) any sentence of a
    registered source. Sources carry a tag, so the report attributes
    every blocked line to one."""

    def __init__(self, jaccard=JACCARD):
        self.jaccard = jaccard
        self.exact = {}                     # token tuple -> source tag
        self.gram_index = collections.defaultdict(set)
        self.sent_sets = []                 # (source tag, token set)
        self.registered = collections.Counter()
        self.blocked = collections.Counter()

    def add_sentences(self, sentences, tag):
        """Register every sentence of one source under `tag`."""
        for s in sentences:
            toks = _norm_tokens(str(s))
            if not toks:
                continue
            self.exact.setdefault(toks, tag)
            idx = len(self.sent_sets)
            self.sent_sets.append((tag, set(toks)))
            for g in set(_ngrams(toks)):
                self.gram_index[g].add(idx)
            self.registered[tag] += 1

    def reason(self, sentence):
        """"<tag>_exact" / "<tag>_near" when blocked, else None."""
        toks = _norm_tokens(sentence)
        if not toks:
            return None
        tag = self.exact.get(toks)
        if tag is not None:
            self.blocked[f"{tag}_exact"] += 1
            return f"{tag}_exact"
        cand = set()
        a = set(toks)
        for g in set(_ngrams(toks)):
            cand |= self.gram_index.get(g, set())
        if not cand:
            return None
        best_j, best_tag = 0.0, None
        for i in cand:
            stag, b = self.sent_sets[i]
            inter = len(a & b)
            if not inter:
                continue
            j = inter / len(a | b)
            if j > best_j:
                best_j, best_tag = j, stag
        if best_tag is not None and best_j >= self.jaccard:
            self.blocked[f"{best_tag}_near"] += 1
            return f"{best_tag}_near"
        return None


def m2_sentences(path):
    """Every sentence an M2 file exposes: each source line and each
    annotator's corrected variant (token offsets as m2scorer reads
    them: 0-based start, exclusive end)."""
    block = []
    for line in open(path, encoding="utf-8"):
        line = line.rstrip("\n")
        if line.startswith("S "):
            if block:
                yield from _m2_block_sentences(block)
            block = [line]
        elif line.strip():
            if block:
                block.append(line)
    if block:
        yield from _m2_block_sentences(block)


def _m2_block_sentences(block):
    src = " ".join(l[2:].strip() for l in block if l.startswith("S "))
    toks = src.split()
    yield src
    edits = collections.defaultdict(list)
    for l in block:
        if not l.startswith("A "):
            continue
        f = l[2:].split("|||")
        if len(f) < 6 or f[1].strip() == "noop":
            continue
        a, b = (int(x) for x in f[0].split()[:2])
        edits[int(f[5])].append((a, b, f[2].strip()))
    for es in edits.values():
        out = toks[:]
        for a, b, corr in sorted(es, key=lambda e: -e[0]):
            if 0 <= a <= b <= len(out):
                out[a:b] = [] if corr == "-NONE-" else corr.split()
        yield " ".join(out)


def text_sentences(path):
    for line in open(path, encoding="utf-8"):
        if line.strip():
            yield line.strip()


# ---------------------------------------------------------------- count mode

def parse_counts(items):
    """["sva=15000", "prep=30"] -> {"sva": 15000, "prep": 30}."""
    out = {}
    for item in items:
        name, sep, n = item.partition("=")
        if not sep or not n.strip().isdigit():
            raise SystemExit(f"bad --count {item!r}: expected NAME=N")
        out[name.strip()] = int(n)
    return out


def build_counts(lines, classes, quotas, out_path, seed, sep=" ",
                 gate=None, exclusion=None):
    """Count mode: exactly `quotas[name]` pairs per class, every clean
    line used at most once. Returns the stats block of the report."""
    rng = random.Random(seed)
    order = list(range(len(lines)))
    rng.shuffle(order)
    remaining = dict(quotas)
    emitted = collections.Counter()
    attempted = collections.Counter()
    rejected = collections.Counter()
    active = [name for name in classes if remaining.get(name, 0) > 0]
    rotation = 0
    visited = 0
    with open(out_path, "w", encoding="utf-8") as out:
        for idx in order:
            if not any(remaining[n] > 0 for n in active):
                break
            visited += 1
            lineno, s = lines[idx]
            why = clean_gate_reason(s, gate) if gate is not None else None
            if why is None and exclusion is not None:
                why = exclusion.reason(s)
            if why is not None:
                rejected[why] += 1
                continue
            raw_words = s.split()
            names = [n for n in active if remaining[n] > 0]
            hit = False
            for t in range(len(names)):
                name = names[(rotation + t) % len(names)]
                attempted[name] += 1
                spec = classes[name]
                # a class may re-tokenize the sentence first; the clean
                # side is then the re-tokenized text, so the pair stays
                # in one tokenization
                clean_words = raw_words
                pre = spec.get("pretokenize")
                if pre:
                    clean_words = PRETOKENIZERS[pre](raw_words)
                new = apply_rule(clean_words, name, spec, rng)
                if new is None or new == clean_words:
                    continue
                clean_text = sep.join(clean_words)
                out.write(json.dumps(
                    {"class": name, "line": lineno + 1, "src": clean_text,
                     "clean": clean_text, "clean_raw": s,
                     "corrupted": sep.join(new)},
                    ensure_ascii=False) + "\n")
                remaining[name] -= 1
                emitted[name] += 1
                rotation = (rotation + t + 1) % len(names)
                hit = True
                break
            if not hit:
                rotation = (rotation + 1) % len(names)
    return {
        "seed": seed,
        "mode": "counts",
        "clean_lines": len(lines),
        "lines_visited": visited,
        "quotas": dict(quotas),
        "pairs": sum(emitted.values()),
        "by_rule": dict(sorted(emitted.items(), key=lambda kv: -kv[1])),
        "attempts_by_rule": dict(sorted(attempted.items(), key=lambda kv: -kv[1])),
        # a non-zero shortfall means the corpus ran out of eligible lines
        "shortfall": {k: v for k, v in remaining.items() if v > 0},
        "rejected_lines": dict(sorted(rejected.items(), key=lambda kv: -kv[1])),
    }


def gector_convert(pairs_path, gector_path):
    """Pairs -> GECToR rows through scripts/gector_prep.py; returns the
    label-density figures of factory/run.py::_label_density_gate."""
    sys.path.insert(0, os.path.join(REPO, "scripts"))
    from gector_prep import extract
    rows = edits = inert = 0
    labels = collections.Counter()
    with open(pairs_path, encoding="utf-8") as fin, \
            open(gector_path, "w", encoding="utf-8") as fout:
        for line in fin:
            obj = json.loads(line)
            src = obj.get("corrupted", obj.get("src"))
            tgt = obj.get("clean", obj.get("tgt"))
            if src is None or tgt is None:
                continue
            src_tokens, tgt_tokens = src.split(), tgt.split()
            if not src_tokens or not tgt_tokens or len(src_tokens) > 90:
                continue
            labs = extract(src_tokens, tgt_tokens)
            fout.write(json.dumps({"src_tokens": src_tokens, "labels": labs},
                                  ensure_ascii=False) + "\n")
            rows += 1
            if all(l == "$KEEP" for l in labs):
                inert += 1
            for l in labs:
                if l == "$KEEP":
                    continue
                edits += 1
                labels["REPLACE" if l.startswith("$REPLACE")
                       else l.lstrip("$").split("_")[0]] += 1
    mean_edits = edits / rows if rows else 0.0
    total = sum(labels.values())
    del_share = labels["DELETE"] / total if total else 0.0
    return {
        "rows": rows,
        "inert_rows": inert,
        "mean_edits": round(mean_edits, 3),
        "delete_share": round(del_share, 4),
        "labels": dict(labels.most_common()),
    }


def density_gate(stats):
    """factory/run.py::_label_density_gate verdict for a label-stat
    block (mean edits/sentence <= 5.0, $DELETE share <= 0.30): a poisoned
    pack shows absurd edit density or a $DELETE majority. It is a
    corpus-level gate — a single-class deletion or insertion pack fails
    it alone and passes once mixed into the arm's corpus, so
    synth_ab_build.py runs it on the full corpus."""
    return "PASS" if stats["mean_edits"] <= 5.0 \
        and stats["delete_share"] <= 0.30 else "FAIL"


def corpus_label_stats(gector_path):
    """Label-density figures of an existing GECToR rows file."""
    rows = edits = inert = 0
    labels = collections.Counter()
    with open(gector_path, encoding="utf-8") as fh:
        for line in fh:
            d = json.loads(line)
            lab = d["labels"]
            rows += 1
            if all(l == "$KEEP" for l in lab):
                inert += 1
            for l in lab:
                if l == "$KEEP":
                    continue
                edits += 1
                labels["REPLACE" if l.startswith("$REPLACE")
                       else l.lstrip("$").split("_")[0]] += 1
    total = sum(labels.values())
    return {"rows": rows, "inert_rows": inert,
            "mean_edits": round(edits / rows if rows else 0.0, 3),
            "delete_share": round(labels["DELETE"] / total if total else 0.0, 4),
            "labels": dict(labels.most_common())}


def load_registry(path):
    assert yaml, "pip install pyyaml"
    with open(path, encoding="utf-8") as fh:
        return yaml.safe_load(fh)


def load_lines(path, max_lines=0):
    lines = []
    with open(path, encoding="utf-8", errors="replace") as fh:
        for lineno, line in enumerate(fh):
            s = line.rstrip("\n")
            if not s.strip():
                continue
            lines.append((lineno, s))
            if max_lines and len(lines) >= max_lines:
                break
    return lines


def build_mixture(lines, classes, out_path, seed, rate, sep):
    """Mixture mode (the original KLF make-corpus path)."""
    rng = random.Random(seed)
    n = 0
    counts = {}
    with open(out_path, "w", encoding="utf-8") as out:
        for _, s in lines:
            res = corrupt_tokens(s.split(), classes, rng, rate)
            if res is not None:
                new, cls = res
                counts[cls] = counts.get(cls, 0) + 1
                out.write(json.dumps({"class": cls, "src": s, "clean": s,
                                      "corrupted": sep.join(new)},
                                     ensure_ascii=False) + "\n")
                n += 1
    return {"seed": seed, "mode": "mixture", "rate": rate,
            "attempts": len(lines), "pairs": n,
            "classes": [name for name, _ in classes],
            "by_rule": dict(sorted(counts.items(), key=lambda kv: -kv[1]))}


def selftest():
    """Deterministic checks of every op, the gate, the exclusion filter
    and count mode. Exits non-zero on the first failure."""
    import tempfile
    rng = random.Random(1)
    words = lambda s: s.split()  # noqa: E731
    run = lambda op, spec, s: OPS[op](words(s), spec, rng)  # noqa: E731

    # legacy ops keep their contract
    assert run("swap", {"op": "swap", "table": {"in": ["on", "at"]}},
               "He lives in Paris.") in (words("He lives on Paris."),
                                         words("He lives at Paris."))
    assert run("swap", {"op": "swap", "table": {"in": ["on"]}},
               "He lives in Paris.") == words("He lives on Paris.")
    assert run("swap", {"op": "swap", "table": {"in": ["on"]}, "case_fold": True},
               "In Paris he lives.") == words("On Paris he lives.")
    assert run("swap", {"op": "swap", "table": {"in": ["on"]}},
               "In Paris he lives.") is None
    assert run("drop", {"op": "drop", "table": {"the": []}},
               "He saw the dog.") == words("He saw dog.")
    assert run("vowel_article", {"op": "vowel_article"},
               "She ate an apple.") == words("She ate a apple.")
    assert run("vowel_article", {"op": "vowel_article"},
               "She ate a pear.") == words("She ate an pear.")
    assert run("punct_drop", {"op": "punct_drop"},
               "He said , hello.") == words("He said hello.")
    assert run("punct_drop", {"op": "punct_drop", "attached": True},
               "The dog is big.") == words("The dog is big")
    assert run("punct_drop", {"op": "punct_drop", "attached": True},
               "He said, hello.") in (words("He said hello."),
                                      words("He said, hello"))
    assert run("punct_drop", {"op": "punct_drop", "attached": True},
               "It cost 3.5 dollars in the U.S.") is None
    sw = run("adjacent_swap", {"op": "adjacent_swap", "min_len": 3},
             "A red car stopped.")
    assert sw is not None and sorted(sw) == sorted(words("A red car stopped.")) \
        and sw != words("A red car stopped.")

    # morphology
    assert base_from_3sg("goes") == "go" and base_from_3sg("studies") == "study"
    assert base_from_3sg("watches") == "watch" and base_from_3sg("runs") == "run"
    assert base_from_3sg("class") is None and base_from_3sg("analysis") is None
    assert inflect_3sg("go") == "goes" and inflect_3sg("study") == "studies"
    assert inflect_3sg("walk") == "walks" and inflect_3sg("watch") == "watches"
    assert inflect_ing("make") == "making" and inflect_ing("run") == "running"
    assert inflect_ing("lie") == "lying" and inflect_ing("go") == "going"

    sva = {"op": "verb_s", "after_any": ["he", "she", "it", "this"],
           "plural_after_any": ["they", "we", "you"],
           "only_any": ["go", "know", "want", "make"],
           "skip_any": ["is", "was", "has"], "adverbs": ["always", "often"]}
    assert run("verb_s", sva, "He goes home.") == words("He go home.")
    assert run("verb_s", sva, "He always goes home.") == words("He always go home.")
    assert run("verb_s", sva, "They want it.") == words("They wants it.")
    assert run("verb_s", sva, "They said it.") is None
    assert run("verb_s", sva, "He has books.") is None
    assert run("verb_s", sva, "This class ends.") is None

    tense = {"op": "verb_tense", "table": {"was": ["is"], "went": ["goes"]},
             "cues": [r"\b(19|20)\d\d\b"]}
    assert run("verb_tense", tense, "It was built in 1990.") == words("It is built in 1990.")
    assert run("verb_tense", tense, "It was built recently.") is None

    form = {"op": "verb_form", "modals": ["can", "will"],
            "skip": ["not", "be"], "adverbs": ["easily"],
            "to_infinitive": True, "only_any": ["go", "make"]}
    assert run("verb_form", form, "They can go home.") == words("They can going home.")
    assert run("verb_form", form, "They can easily make it.") == \
        words("They can easily making it.")
    assert run("verb_form", form, "They will not go.") is None
    assert run("verb_form", form, "They want to make it.") == words("They want to making it.")
    assert run("verb_form", form, "They went to school.") is None

    start = {"op": "case_toggle", "modes": [{"mode": "start_lower", "weight": 1}]}
    capw = {"op": "case_toggle", "modes": [{"mode": "word_cap", "weight": 1}]}
    assert run("case_toggle", start, "The dog is big.") == words("the dog is big.")
    assert run("case_toggle", start, "I am here.") is None
    assert run("case_toggle", start, "J. Smith wrote it.") is None
    assert run("case_toggle", capw, "The small dog is big.") == \
        words("The Small dog is big.")
    assert run("case_toggle", capw, "The dog is big.") is None

    det = {"op": "det_number", "table": {"this": ["these"], "that": ["those"],
                                         "these": ["this"], "those": ["that"]},
           "allow_prev": ["of", "in"]}
    assert run("det_number", det, "This dog is big.") == words("These dog is big.")
    assert run("det_number", det, "That dog is big.") == words("Those dog is big.")
    assert run("det_number", det, "He said that it works.") is None
    assert run("det_number", det, "In that case it works.") == words("In those case it works.")

    assert run("word_dup", {"op": "word_dup"}, "The dog is big.") == \
        words("The dog dog is big.")
    assert run("word_dup", {"op": "word_dup"}, "The dog.") is None
    ins = {"op": "insert_word", "after": {"discuss": ["about"], "return": ["back"]}}
    assert run("insert_word", ins, "We discuss the plan.") == words("We discuss about the plan.")
    assert run("insert_word", ins, "We discuss it.") == words("We discuss about it.")
    assert run("insert_word", ins, "We talk.") is None
    insb = {"op": "insert_word", "before": {"that": [","]}}
    assert run("insert_word", insb, "He said that it was true.") == \
        words("He said , that it was true.")
    assert run("insert_word", insb, "He said , that it was true.") is None
    assert run("insert_word", insb, "That is true.") is None
    assert split_punct("However, if they go.".split()) == \
        ["However", ",", "if", "they", "go", "."]
    assert split_punct("It cost 3.5 dollars.".split()) == \
        ["It", "cost", "3.5", "dollars", "."]
    assert split_punct("In 1987, it ended.".split()) == \
        ["In", "1987", ",", "it", "ended", "."]
    assert split_punct("It grew to 3.5%.".split()) == \
        ["It", "grew", "to", "3.5", "%", "."] or \
        split_punct("It grew to 3.5%.".split())[-1] == "."

    # clean gate
    gate = {"min_tokens": 4, "max_tokens": 60}
    assert clean_gate_reason("The dog is big.", gate) is None
    assert clean_gate_reason("Works  In 1864, he left.", gate) == "double_space"
    assert clean_gate_reason("the dog is big.", gate) == "start_case"
    assert clean_gate_reason("The dog is big", gate) == "end_punct"
    assert clean_gate_reason("See https://x.y for {details}.", gate) == "code_chars"
    assert clean_gate_reason("Dog big.", gate) == "too_short"

    # exclusion filter: exact, near-duplicate, source attribution
    ex = SentenceExclusion()
    ex.add_sentences(["The quick brown fox jumps over the lazy dog."], "conll14")
    ex.add_sentences(["Another entirely different sentence about code."], "eval_clean")
    assert ex.reason("The quick brown fox jumps over the lazy dog.") == "conll14_exact"
    assert ex.reason("the QUICK brown fox jumps over the lazy dog!") == "conll14_exact"
    assert ex.reason("The quick brown fox jumps over a lazy dog.") == "conll14_near"
    assert ex.reason("Another entirely different sentence about code.") == "eval_clean_exact"
    assert ex.reason("A sentence that shares no content with any source.") is None
    assert ex.blocked == {"conll14_exact": 2, "conll14_near": 1,
                          "eval_clean_exact": 1}

    # M2 reader: source + corrected variants, noop ignored
    with tempfile.TemporaryDirectory() as d:
        m2 = os.path.join(d, "g.m2")
        with open(m2, "w") as fh:
            fh.write("S This are a test .\n"
                     "A 1 2|||SVA|||is|||REQUIRED|||-NONE-|||0\n\n"
                     "S All good here .\n"
                     "A -1 -1|||noop|||-NONE-|||REQUIRED|||-NONE-|||0\n\n")
        got = list(m2_sentences(m2))
    assert got == ["This are a test .", "This is a test .", "All good here ."], got

    # count mode: exact quotas, unique clean lines, deterministic
    lines = [(i, f"The number {i} is shown in the list and on the page.")
             for i in range(200)]
    classes = {"prep": {"op": "swap", "table": {"in": ["on"], "on": ["at"]}},
               "dup": {"op": "word_dup"}}
    with tempfile.TemporaryDirectory() as d:
        a, b = os.path.join(d, "a.jsonl"), os.path.join(d, "b.jsonl")
        s1 = build_counts(lines, classes, {"prep": 20, "dup": 10}, a, 7)
        s2 = build_counts(lines, classes, {"prep": 20, "dup": 10}, b, 7)
        assert open(a).read() == open(b).read()
        assert s1 == s2 and s1["by_rule"] == {"prep": 20, "dup": 10}
        assert s1["shortfall"] == {}
        rows = [json.loads(l) for l in open(a)]
        assert len({r["clean"] for r in rows}) == 30
        assert all(r["corrupted"] != r["clean"] for r in rows)
        s3 = build_counts(lines, classes, {"prep": 500}, os.path.join(d, "c.jsonl"), 7)
        assert s3["shortfall"] == {"prep": 500 - s3["by_rule"]["prep"]}

    # keyboard noise and spacing ops
    kb = {"op": "keyboard_typo", "layout": "qwerty", "min_len": 4,
          "modes": [{"mode": "substitute", "weight": 1},
                    {"mode": "transpose", "weight": 1},
                    {"mode": "double", "weight": 1},
                    {"mode": "omit", "weight": 1}]}
    nb = keyboard_neighbors("qwerty")
    assert "w" in nb["q"] and "s" in nb["a"] and "q" not in nb["q"]
    assert keyboard_neighbors("azerty")["a"] and "a" in keyboard_neighbors("azerty")["q"]
    clean_s = "The quick brown fox jumps over the dog."
    rng2 = random.Random(7)
    for _ in range(40):
        out = OPS["keyboard_typo"](words(clean_s), kb, rng2)
        assert out is not None and len(out) == 8 and out != words(clean_s)
    sub = {"op": "keyboard_typo", "layout": "qwerty",
           "modes": [{"mode": "substitute", "weight": 1}]}
    out = run("keyboard_typo", sub, "Hello world.")
    assert out is not None and out[0] != "Hello" and out[1] == "world."
    tr = {"op": "keyboard_typo", "layout": "qwerty",
          "modes": [{"mode": "transpose", "weight": 1}]}
    out = run("keyboard_typo", tr, "abcdefg is here.")
    assert out is not None and len(out[0]) == 7 and sorted(out[0]) == sorted("abcdefg")
    om = {"op": "keyboard_typo", "layout": "qwerty", "min_len": 4,
          "modes": [{"mode": "omit", "weight": 1}]}
    out = run("keyboard_typo", om, "abcdefg is here.")
    assert out is not None and len(out[0]) == 6 and out[0][0] == "a" and out[0][-1] == "g"
    jn = {"op": "space_toggle", "modes": [{"mode": "join", "weight": 1}]}
    assert run("space_toggle", jn, "The big dog runs.") is not None
    out = run("space_toggle", jn, "The big dog runs.")
    assert len(out) == 3 and out != words("The big dog runs.") \
        and "".join(out) == "Thebigdogruns."
    sp = {"op": "space_toggle", "min_len": 5,
          "modes": [{"mode": "split", "weight": 1}]}
    out = run("space_toggle", sp, "However it works.")
    assert out is not None and len(out) == 4 and (out[0] + out[1]) == "However"
    ps = {"op": "space_toggle", "modes": [{"mode": "punct_space", "weight": 1}]}
    assert run("space_toggle", ps, "The dog, a cat.") in (
        words("The dog , a cat."), words("The dog, a cat ."))

    assert density_gate({"mean_edits": 1.0, "delete_share": 0.2,
                         "inert_rows": 0}) == "PASS"
    assert density_gate({"mean_edits": 1.0, "delete_share": 0.4,
                         "inert_rows": 0}) == "FAIL"
    assert density_gate({"mean_edits": 6.0, "delete_share": 0.2}) == "FAIL"
    sys.path.insert(0, os.path.join(REPO, "scripts"))
    from gector_prep import extract
    assert extract("He go home .".split(), "He goes home .".split()) == \
        ["$KEEP", "$REPLACE_goes", "$KEEP", "$KEEP"]
    assert extract("the dog is big .".split(), "The dog is big .".split()) == \
        ["$TRANSFORM_CASE_CAPITALIZE", "$KEEP", "$KEEP", "$KEEP", "$KEEP"]
    assert extract("They can going home .".split(), "They can go home .".split()) == \
        ["$KEEP", "$KEEP", "$REPLACE_go", "$KEEP", "$KEEP"]
    assert extract("They went home .".split(), "They go home .".split()) == \
        ["$KEEP", "$REPLACE_go", "$KEEP", "$KEEP"]
    assert extract("He saw dog .".split(), "He saw the dog .".split()) == \
        ["$KEEP", "$APPEND_the", "$KEEP", "$KEEP"]
    print("selftest OK")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("registry_yaml")
    ap.add_argument("segmented_tsv",
                    help="sentence\\tseg1 seg2 ... (or plain lines for whitespace languages)")
    ap.add_argument("out")
    ap.add_argument("--rate", type=float, default=None)
    ap.add_argument("--seed", type=int, default=None,
                    help="default: the registry's `seed`, else 20261017")
    ap.add_argument("--only", default="", help="comma list of classes to keep (per-rule A/B)")
    ap.add_argument("--count", action="append", default=[], metavar="NAME=N",
                    help="count mode: exact pairs for one class (repeatable)")
    ap.add_argument("--counts-from-registry", action="store_true",
                    help="count mode: take each class's quota from its `count`")
    ap.add_argument("--max-lines", type=int, default=0)
    ap.add_argument("--exclude-conll14", action="append", default=[],
                    help="CoNLL-14 sources (.txt) or the official M2 file")
    ap.add_argument("--exclude-eval-json", default="",
                    help="frozen eval JSON (pair contexts)")
    ap.add_argument("--exclude-eval-clean", default="",
                    help="frozen eval clean lines (jsonl)")
    ap.add_argument("--no-clean-gate", action="store_true",
                    help="count mode: disable the clean-sentence gate")
    ap.add_argument("--gector-out", default="",
                    help="also write GECToR rows for the emitted pairs")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        selftest()
        return

    reg = load_registry(a.registry_yaml)
    seed = a.seed if a.seed is not None else int(reg.get("seed", 20261017))
    classes = list(reg["classes"].items())
    if a.only:
        keep = {c.strip() for c in a.only.split(",") if c.strip()}
        classes = [(n, s) for n, s in classes if n in keep]
        assert classes, f"--only {a.only} matched no classes"
    by_name = dict(classes)
    counts = parse_counts(a.count)
    unknown = [n for n in counts if n not in by_name]
    assert not unknown, f"--count names unknown classes (or outside --only): {unknown}"
    if a.counts_from_registry:
        for name, spec in classes:
            counts.setdefault(name, int(spec.get("count", 0)))
        counts = {n: c for n, c in counts.items() if c > 0}
    count_mode = bool(counts) or bool(a.count) or a.counts_from_registry
    rate = a.rate if a.rate is not None else reg.get("rate", 0.8)
    sep = " " if reg.get("segmentation", "") == "whitespace" else ""
    lines = load_lines(a.segmented_tsv, a.max_lines)
    if not count_mode:
        # mixture mode keeps the original line split (tab-separated
        # segmented corpora carry their own token separator)
        tsv = reg.get("segmentation", "") != "whitespace"
        if tsv:
            lines = [(n, (s.partition("\t")[2] or s.partition("\t")[0]))
                     for n, s in lines]

    report = {"registry": os.path.basename(a.registry_yaml),
              "registry_sha256": sha256_file(a.registry_yaml),
              "clean_corpus": a.segmented_tsv,
              "clean_corpus_sha256": sha256_file(a.segmented_tsv)}
    gector_path = ""
    if count_mode:
        gate = None if a.no_clean_gate else (reg.get("clean_gate") or {})
        exclusion = None
        if a.exclude_conll14 or a.exclude_eval_json or a.exclude_eval_clean:
            exclusion = SentenceExclusion()
            sources = []
            for p in a.exclude_conll14:
                sents = m2_sentences(p) if p.endswith(".m2") else text_sentences(p)
                exclusion.add_sentences(sents, "conll14")
                sources.append({"path": p, "sha256": sha256_file(p)})
            if a.exclude_eval_json:
                d = json.load(open(a.exclude_eval_json, encoding="utf-8"))
                ctx = [c.get("sentence", "") for p in d.get("pairs", [])
                       for c in p.get("contexts", [])]
                exclusion.add_sentences(ctx, "eval_context")
                sources.append({"path": a.exclude_eval_json,
                                "sha256": sha256_file(a.exclude_eval_json)})
            if a.exclude_eval_clean:
                exclusion.add_sentences(text_sentences(a.exclude_eval_clean),
                                        "eval_clean")
                sources.append({"path": a.exclude_eval_clean,
                                "sha256": sha256_file(a.exclude_eval_clean)})
        report["clean_gate"] = "off" if gate is None else \
            {**DEFAULT_GATE, **gate}
        report.update(build_counts(lines, by_name, counts, a.out, seed,
                                   sep=sep, gate=gate, exclusion=exclusion))
        if exclusion is not None:
            report["exclusion"] = {
                "sources": sources,
                "registered": dict(exclusion.registered),
                "jaccard": exclusion.jaccard,
            }
    else:
        report.update(build_mixture(lines, classes, a.out, seed, rate, sep))
    if a.gector_out:
        report["gector"] = gector_convert(a.out, a.gector_out)
        report["gector"]["path"] = a.gector_out
        report["gector"]["density_gate"] = density_gate(report["gector"])
    with open(a.out + ".report.json", "w") as rf:
        json.dump(report, rf, indent=1)
    print(f"wrote {report['pairs']} corrupted pairs -> {a.out}")
    for name, _ in classes:
        print(f"  {name:16s} {report['by_rule'].get(name, 0)}")
    if count_mode:
        if report["shortfall"]:
            print(f"  shortfall (corpus exhausted): {report['shortfall']}")
        print(f"  rejected lines: {report['rejected_lines']}")
    if a.gector_out:
        g = report["gector"]
        print(f"gector rows {g['rows']} -> {a.gector_out}; "
              f"{g['mean_edits']} edits/sent, DELETE share {g['delete_share']}, "
              f"density gate {g['density_gate']}")


if __name__ == "__main__":
    main()
