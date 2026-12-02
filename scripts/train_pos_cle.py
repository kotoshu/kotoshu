#!/usr/bin/env python3
"""Train a CLE-tagset Urdu POS tagger (token classification) on the
CLE Urdu Digest IOB Tagged Corpus 100K (CLE17T015).

License boundary (Addendum no. 1, Clause 5 / Schedule C): the TRAINED
MODEL WEIGHTS are the permitted derivative, together with the tagset
definition (labels.json), source code, and aggregate evaluation
numbers. This script never writes word->tag lists, tag-frequency
tables, or any corpus text: the only artifacts are the model, its
labels, the tokenizer assets, and the metrics summary.

Data: {GEC_DATA_ROOT}/data/cle_urdu_pos/cle_urdu_pos_{train,eval}.jsonl
    rows {"tokens": [...], "pos": [...], "iob": [...]} — the PRIVATE
    dataset repo (kotoshu/gec-training-private), volume-mounted.

Run on HF Jobs (heavy-loads law). Mirrors train_gector_hf.py's
conventions: GEC_DATA_ROOT / GEC_CKPT_DIR envs, --ckpt-vol for the
bucket checkpoint lane, ONNX export -> int8 dynamic -> labels.json ->
verify-by-readback.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import time

REPO_TYPE_CKPT = "model"


def hub():
    from huggingface_hub import HfApi
    return HfApi()


def data_path(rel: str) -> str:
    root = os.environ.get("GEC_DATA_ROOT")
    if root:
        mounted = os.path.join(root, rel)
        if os.path.exists(mounted):
            return mounted
    from huggingface_hub import hf_hub_download
    return hf_hub_download("kotoshu/gec-training-private", rel,
                           repo_type="dataset",
                           local_dir=os.environ.get("GEC_DATA_IN", "data_in"))


def read_jsonl(path: str):
    rows = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-model", default="microsoft/mdeberta-v3-base")
    ap.add_argument("--data", default="data/cle_urdu_pos")
    ap.add_argument("--ckpt-repo", default="kotoshu/gec-ckpt-ur-pos")
    ap.add_argument("--ckpt-vol", default="")
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--epochs", type=float, default=8.0)
    ap.add_argument("--max-len", type=int, default=256)
    ap.add_argument("--lr", type=float, default=3e-5)
    ap.add_argument("--warmup", type=float, default=0.1)
    ap.add_argument("--seed", type=int, default=20261202)
    ap.add_argument("--run-name", default="r1")
    ap.add_argument("--bf16", action="store_true", default=True)
    args = ap.parse_args()

    import torch
    from transformers import (AutoModelForTokenClassification, AutoTokenizer,
                              DataCollatorForTokenClassification, Trainer,
                              TrainingArguments)
    import numpy as np

    torch.manual_seed(args.seed)
    local_ckpt = os.environ.get("GEC_CKPT_DIR", "ckpt")
    run_dir = os.path.join(local_ckpt, args.run_name)
    os.makedirs(run_dir, exist_ok=True)

    train_rows = read_jsonl(data_path(f"{args.data}/cle_urdu_pos_train.jsonl"))
    eval_rows = read_jsonl(data_path(f"{args.data}/cle_urdu_pos_eval.jsonl"))
    print(f"train rows={len(train_rows)} eval rows={len(eval_rows)}", flush=True)

    # The tagset is a DEFINITION (permitted): the sorted label inventory
    # of the corpus annotation, id-ordered for the classification head.
    labels = sorted({t for r in train_rows for t in r["pos"]}
                    | {t for r in eval_rows for t in r["pos"]})
    label2id = {l: i for i, l in enumerate(labels)}
    print(f"labels={len(labels)} {labels}", flush=True)

    tokenizer = AutoTokenizer.from_pretrained(args.base_model)
    model = AutoModelForTokenClassification.from_pretrained(
        args.base_model, num_labels=len(labels), torch_dtype=torch.float32,
        id2label={i: l for i, l in enumerate(labels)}, label2id=label2id)

    def encode(rows):
        out = []
        for r in rows:
            words = r["tokens"]
            enc = tokenizer(words, is_split_into_words=True,
                            truncation=True, max_length=args.max_len)
            word_labels = [label2id[t] for t in r["pos"]]
            # every subtoken carries its word's label; serving reads the
            # first subtoken position per word (the gem's alignment law)
            enc["labels"] = [word_labels[w] if w is not None and w < len(word_labels)
                             else -100 for w in enc.word_ids()]
            out.append(enc)
        return out

    train_enc, eval_enc = encode(train_rows), encode(eval_rows)

    def compute_metrics(eval_pred):
        logits, label_ids = eval_pred
        preds = np.argmax(logits, axis=-1)
        mask = label_ids != -100
        acc = float((preds[mask] == label_ids[mask]).mean())
        f1s = []
        for i in range(len(labels)):
            tp = int(((preds == i) & mask & (label_ids == i)).sum())
            fp = int(((preds == i) & mask & (label_ids != i)).sum())
            fn = int(((preds != i) & mask & (label_ids == i)).sum())
            p = tp / (tp + fp) if tp + fp else 0.0
            r = tp / (tp + fn) if tp + fn else 0.0
            f1s.append(2 * p * r / (p + r) if p + r else 0.0)
        return {"token_accuracy": acc, "macro_f1": float(np.mean(f1s))}

    targs = TrainingArguments(
        output_dir=run_dir,
        num_train_epochs=args.epochs,
        per_device_train_batch_size=args.batch,
        per_device_eval_batch_size=args.batch,
        learning_rate=args.lr,
        warmup_ratio=args.warmup,
        lr_scheduler_type="cosine",
        weight_decay=0.01,
        bf16=args.bf16,
        eval_strategy="epoch",
        save_strategy="epoch",
        save_total_limit=1,
        logging_steps=20,
        report_to=[],
        seed=args.seed,
        load_best_model_at_end=True,
        metric_for_best_model="macro_f1",
    )

    trainer = Trainer(model=model, args=targs,
                      train_dataset=train_enc, eval_dataset=eval_enc,
                      data_collator=DataCollatorForTokenClassification(tokenizer),
                      compute_metrics=compute_metrics)
    trainer.train()
    metrics = trainer.evaluate()
    print(f"FINAL EVAL {json.dumps(metrics)}", flush=True)
    json.dump({k: float(v) for k, v in metrics.items()},
              open(os.path.join(run_dir, "eval_metrics.json"), "w", encoding="utf-8"), indent=1)

    # ---- package (the proven GEC path: HF checkpoint -> prune_export_hf
    # -> parity gate). The trainer-side quantize_dynamic produces an
    # invalid graph on mdeberta (the deberta-family quantization law);
    # the pruner is the pipeline every published mdeberta model ships
    # through. Output stays PRIVATE (ckpt repo `package/`) until the
    # Clause 16(e) gate and owner approval — never gec-artifacts.
    final_dir = os.path.join(run_dir, "final")
    trainer.save_model(final_dir)
    tokenizer.save_pretrained(final_dir)
    labels_path = os.path.join(final_dir, "labels.json")
    json.dump({str(i): l for i, l in enumerate(labels)},
              open(labels_path, "w", encoding="utf-8"), indent=1,
              ensure_ascii=False)
    del model
    torch.cuda.empty_cache()

    import subprocess
    prune_corpus = data_path("corpora/base_ur.txt")
    charsmap = "/app/data/charsmap_mdeberta.json"
    out_dir = os.path.join(run_dir, "package")
    os.makedirs(out_dir, exist_ok=True)
    subprocess.run([sys.executable, "/app/scripts/prune_export_hf.py",
                    "--ckpt-dir", final_dir, "--labels", labels_path,
                    "--corpus", prune_corpus, "--charsmap", charsmap,
                    "--tokenizer", args.base_model, "--out-dir", out_dir],
                   check=True)
    parity = os.path.join(out_dir, "parity.json")
    subprocess.run([sys.executable, "/app/factory/parity.py",
                    "--pruned-onnx", os.path.join(out_dir, "gec-gector.onnx"),
                    "--full-ckpt", os.path.join(final_dir, "model.safetensors"),
                    "--corpus", prune_corpus, "--rows", "200",
                    "--json", parity, "--labels", labels_path,
                    "--tok-dir", out_dir, "--base-model", args.base_model],
                   check=True)
    gate = json.load(open(parity))["gate"]
    assert gate == "PASS", f"PARITY GATE FAILED: {parity}"
    print("PARITY GATE PASS", flush=True)
    for f in ("gec-gector.onnx",):  # fp32 graph: not shipped
        fp = os.path.join(out_dir, f)
        if os.path.exists(fp):
            os.remove(fp)

    package_files = sorted(os.listdir(out_dir))
    print(f"PACKAGE {package_files}", flush=True)
    if args.ckpt_vol:
        vol_pkg = os.path.join(args.ckpt_vol, "package")
        os.makedirs(vol_pkg, exist_ok=True)
        for f in package_files:
            shutil.copy(os.path.join(out_dir, f), os.path.join(vol_pkg, f))
            print(f"PACKAGE TO VOLUME {f} "
                  f"{os.path.getsize(os.path.join(out_dir, f)) / (1024 * 1024):.1f}MB",
                  flush=True)
        shutil.copy(os.path.join(run_dir, "eval_metrics.json"), vol_pkg)
        for f in os.listdir(final_dir):
            shutil.copy(os.path.join(final_dir, f), vol_pkg)
    hub().create_repo(args.ckpt_repo, repo_type=REPO_TYPE_CKPT, private=True,
                      exist_ok=True)
    for f in package_files + ["eval_metrics.json"]:
        fp = os.path.join(out_dir, f) if f != "eval_metrics.json" \
            else os.path.join(run_dir, f)
        hub().upload_file(path_or_fileobj=fp, path_in_repo=f"package/{f}",
                          repo_id=args.ckpt_repo, repo_type=REPO_TYPE_CKPT,
                          commit_message=f"package {f}")
    # VERIFY-BY-READBACK
    import hashlib
    from huggingface_hub import hf_hub_download as _dl
    h = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()[:16]
    for f in ("gec-tagger.int8.onnx", "labels.json"):
        remote = _dl(args.ckpt_repo, f"package/{f}", repo_type=REPO_TYPE_CKPT)
        assert h(remote) == h(os.path.join(out_dir, f)), f"PACKAGE VERIFY FAILED: {f}"
        print(f"PACKAGE VERIFIED {f} "
              f"{os.path.getsize(os.path.join(out_dir, f)) / (1024 * 1024):.1f}MB",
              flush=True)


if __name__ == "__main__":
    main()
