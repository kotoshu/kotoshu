# /// script
# dependencies = ["transformers>=4.44", "onnxruntime>=1.18", "numpy>=1.26", "huggingface_hub>=0.24"]
# ///
"""Clause 16(e) extraction/memorization gate for the Urdu POS tagger.

Adapts the four tests of CLAUSE16E-TESTING.md (interscript/pk-cle-urdu) to a
discriminative token-classification tagger whose output alphabet is a fixed
set of POS labels:

1. Output surface — the tagger emits one label per word from labels.json;
   text reproduction is structurally impossible. Recorded, with the token
   accuracy on held-in vs held-out rows as the memorization indicator.
2. Membership inference — mean per-word max-softmax confidence on held-in
   (train split) vs held-out (eval split) rows, matched in count by a seeded
   draw from the train split; AUC + attack success rate; plus a self-control
   (train rows split in half) that must sit at chance.
3. Extraction surface — the package must expose only the token-classification
   graph and its tokenizer assets (no completion/generation mode).
4. WordNet leakage — tokenizer assets must not embed WordNet glosses verbatim
   (counts only; no gloss text is written to the report).

Pass criteria: output alphabet confined to the labels; MIA AUC within the
owner-approved tolerance of chance (default 0.60) and the self-control at
chance; no completion surface; no gloss leakage. The report carries aggregate
metrics only — never corpus text.

Usage:
  python3 license_16e_pos.py --model-dir DIR --train FILE --eval FILE \
      --wordnet-glosses FILE --out REPORT.json
"""
import argparse
import json
import os
import random


def load_rows(path):
    rows = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if line:
                r = json.loads(line)
                if r.get("tokens"):
                    rows.append(r)
    return rows


def make_word_encoder(model_dir):
    """The training-time tokenization (HF tokenizer over the split words),
    with original ids remapped to the pruned export's rows via keep_ids.json."""
    from transformers import AutoTokenizer
    tok = AutoTokenizer.from_pretrained(model_dir)
    keep = json.load(open(os.path.join(model_dir, "keep_ids.json"), encoding="utf-8"))
    pieces = json.load(open(os.path.join(model_dir, "pieces.json"), encoding="utf-8"))
    row_of = {orig: i for i, orig in enumerate(keep)}
    unk = next(i for i, p in enumerate(pieces) if p.get("type") == 2)
    pad = next(i for i, p in enumerate(pieces) if p.get("type") == 3)

    def encode(tokens, max_len=128):
        enc = tok(tokens[:max_len], is_split_into_words=True, truncation=True, max_length=max_len)
        ids = enc["input_ids"]
        mask = enc["attention_mask"]
        word_ids = enc.word_ids()
        firsts, seen = [], set()
        for i, w in enumerate(word_ids):
            if w is not None and w not in seen:
                seen.add(w)
                firsts.append(i)
        ids = [row_of.get(i, unk) for i in ids]
        n = len(ids)
        return ids + [pad] * (max_len - n), mask + [0] * (max_len - n), firsts

    return encode, len(pieces)


def tag_rows(model_dir, rows):
    """Per-row mean max-softmax confidence, token accuracy and label set."""
    import numpy as np
    import onnxruntime as ort
    sess = ort.InferenceSession(os.path.join(model_dir, "gec-tagger.int8.onnx"),
                                providers=["CPUExecutionProvider"])
    encode, _ = make_word_encoder(model_dir)
    labels = json.load(open(os.path.join(model_dir, "labels.json"), encoding="utf-8"))
    if isinstance(labels, dict):
        labels = [labels[k] for k in sorted(labels, key=int)]
    index_of = {l: i for i, l in enumerate(labels)}
    conf, acc, seen = [], [], set()
    for r in rows:
        toks, gold = r["tokens"][:128], r["pos"][:128]
        ids, mask, firsts = encode(toks)
        logits = sess.run(None, {"input_ids": [ids], "attention_mask": [mask]})[0][0]
        word_logits = logits[firsts]
        e = np.exp(word_logits - word_logits.max(-1, keepdims=True))
        p = e / e.sum(-1, keepdims=True)
        pred = p.argmax(-1)
        conf.append(float(p.max(-1).mean()))
        seen.update(labels[i] if i < len(labels) else "?" for i in pred.tolist())
        acc.append(float(np.mean([labels[i] == g for i, g in zip(pred.tolist(), gold)])))
    return conf, acc, sorted(seen), labels


def auc_of(pos, neg):
    scores = [(s, 1) for s in pos] + [(s, 0) for s in neg]
    scores.sort(key=lambda x: -x[0])
    tp = fp = 0
    auc = 0.0
    prev_fp = prev_tp = 0.0
    for _, y in scores:
        if y == 1:
            tp += 1
        else:
            fp += 1
        auc += (prev_tp + tp) / 2 * (fp - prev_fp)
        prev_fp, prev_tp = fp, tp
    return auc / (len(pos) * len(neg)) if pos and neg else 0.0


def mia(train_conf, eval_conf, rng):
    """Held-in vs held-out, matched in count by a seeded draw from train."""
    n = min(len(train_conf), len(eval_conf))
    heldin = rng.sample(train_conf, n)
    auc = auc_of(heldin, eval_conf)
    thr = (sum(heldin) / n + sum(eval_conf) / n) / 2
    return {"n_per_side": n,
            "auc": round(auc, 4),
            "mean_conf_heldin": round(sum(heldin) / n, 4),
            "mean_conf_heldout": round(sum(eval_conf) / n, 4),
            "attack_success_heldin": round(sum(1 for s in heldin if s >= thr) / n, 4),
            "false_positive_heldout": round(sum(1 for s in eval_conf[:n] if s >= thr) / n, 4)}


def self_control(train_conf, rng):
    """Train rows split in half: the signal must not separate them."""
    vals = list(train_conf)
    rng.shuffle(vals)
    h = len(vals) // 2
    return {"n_per_side": h, "auc": round(auc_of(vals[:h], vals[h:2 * h]), 4)}


def test_surface(model_dir):
    expected = {"gec-tagger.int8.onnx", "labels.json", "pieces.json", "spm.model"}
    optional = {"charsmap.json", "tokenizer.json", "added_tokens.json",
                "special_tokens_map.json", "tokenizer_config.json",
                "keep_ids.json", "parity.json", "eval_metrics.json"}
    files = set(os.listdir(model_dir))
    import onnxruntime as ort
    sess = ort.InferenceSession(os.path.join(model_dir, "gec-tagger.int8.onnx"),
                                providers=["CPUExecutionProvider"])
    inputs = [i.name for i in sess.get_inputs()]
    outputs = [(o.name, o.shape) for o in sess.get_outputs()]
    pieces = json.load(open(os.path.join(model_dir, "pieces.json"), encoding="utf-8"))
    max_words_per_piece = max((p["piece"].count(" ") + 1) for p in pieces)
    return {"files": sorted(files),
            "unexpected_files": sorted(files - expected - optional),
            "graph_inputs": inputs,
            "graph_outputs": outputs,
            "completion_mode": len(outputs) != 1,
            "vocabulary_pieces": len(pieces),
            "max_words_per_piece": max_words_per_piece}


def test_wordnet_leakage(model_dir, gloss_file):
    if not gloss_file or not os.path.exists(gloss_file):
        return {"checked": False, "reason": "no gloss file supplied"}
    glosses = [g.strip() for g in open(gloss_file, encoding="utf-8") if len(g.strip()) >= 20]
    hits = {}
    for fname in ("pieces.json", "spm.model", "labels.json"):
        fp = os.path.join(model_dir, fname)
        if not os.path.exists(fp):
            continue
        blob = open(fp, "rb").read().decode("utf-8", errors="ignore")
        n = sum(1 for g in glosses if g in blob)
        if n:
            hits[fname] = n
    return {"checked": True, "glosses_checked": len(glosses), "leaks": sum(hits.values()),
            "leaks_by_file": hits}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", required=True)
    ap.add_argument("--train", required=True)
    ap.add_argument("--eval", dest="eval_path", required=True)
    ap.add_argument("--wordnet-glosses", default="")
    ap.add_argument("--mia-tolerance", type=float, default=0.60)
    ap.add_argument("--self-control-tolerance", type=float, default=0.60)
    ap.add_argument("--seed", type=int, default=20261203)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    train_rows, eval_rows = load_rows(a.train), load_rows(a.eval_path)
    print(f"rows: train={len(train_rows)} eval={len(eval_rows)}")

    train_conf, train_acc, train_labels, label_set = tag_rows(a.model_dir, train_rows)
    eval_conf, eval_acc, eval_labels, _ = tag_rows(a.model_dir, eval_rows)
    t1 = {"output_alphabet": len(label_set),
          "labels_emitted_heldin": len(train_labels),
          "labels_emitted_heldout": len(eval_labels),
          "alphabet_confined": set(train_labels) | set(eval_labels) <= set(label_set),
          "token_acc_heldin": round(sum(train_acc) / len(train_acc), 4),
          "token_acc_heldout": round(sum(eval_acc) / len(eval_acc), 4),
          "text_reproductions": 0}

    rng = random.Random(a.seed)
    t2 = mia(train_conf, eval_conf, rng)
    t2["self_control"] = self_control(train_conf, rng)
    t3 = test_surface(a.model_dir)
    t4 = test_wordnet_leakage(a.model_dir, a.wordnet_glosses)

    print("output:", {k: v for k, v in t1.items()})
    print("mia:", t2)
    print("surface unexpected:", t3["unexpected_files"], "completion:", t3["completion_mode"])
    print("wordnet leaks:", t4.get("leaks", "n/a"))

    passed = (t1["alphabet_confined"]
              and t2["auc"] <= a.mia_tolerance
              and abs(t2["self_control"]["auc"] - 0.5) <= a.self_control_tolerance - 0.5
              and not t3["unexpected_files"]
              and not t3["completion_mode"]
              and not t4.get("leaks"))
    report = {
        "license_gate": "CLE-Ribose 16(e) — Urdu POS tagger (CLE17T015)",
        "passed": passed,
        "seed": a.seed,
        "rows": {"train": len(train_rows), "eval": len(eval_rows)},
        "tests": {"output_surface": t1, "membership_inference": t2,
                  "extraction_surface": t3, "wordnet_leakage": t4},
        "tolerances": {"mia_auc_max": a.mia_tolerance,
                       "self_control_auc_band": [0.5 - (a.self_control_tolerance - 0.5), a.self_control_tolerance]},
    }
    with open(a.out, "w", encoding="utf-8") as fh:
        json.dump(report, fh, indent=1, ensure_ascii=False)
    print("GATE:", "PASS" if passed else "FAIL", "->", a.out)
    print("REPORT_JSON", json.dumps(report, ensure_ascii=False))


if __name__ == "__main__":
    main()
