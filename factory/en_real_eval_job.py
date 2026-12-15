"""In-job CoNLL-14 evaluation of the en real-learner candidate.

Decodes the official CoNLL-2014 sources with the PRIVATE
kotoshu/gec-ckpt-en-deberta-real checkpoint in torch — replicating the
serving decode path (whitespace tokens, per-word argmax, right-to-left
application, confidence floor 0.5, up to 4 rounds) — then scores with
the official M2 scorer from kotoshu-code. The packaged-ONNX path is
NOT used: the candidate inherits research-only Lang-8 data and must
not reach the public gec-artifacts dataset.

Mounts: /app/factory. Outputs (decoded text + score json) land in the
private kotoshu-code dataset under en-real-eval/.
"""
import hashlib
import json
import os
import subprocess
import sys

CKPT_REPO = "kotoshu/gec-ckpt-en-deberta-real"
MIN_CONFIDENCE = 0.5
ROUNDS = 4
MAX_IDS = 200


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    want = json.loads(os.environ["EXPECTED_SHA"])
    from huggingface_hub import hf_hub_download
    for name, digest in want.items():
        got = sha256(hf_hub_download(CKPT_REPO, name))
        assert got == digest, f"{name}: sha256 {got} != pinned"

    import torch
    from transformers import AutoModelForTokenClassification, AutoTokenizer

    import glob as _glob
    snap = hf_hub_download(CKPT_REPO, "r1s2/final/model.safetensors")
    ckpt_dir = os.path.dirname(snap)
    cfg_path = hf_hub_download(CKPT_REPO, "r1s2/final/config.json")
    assert os.path.dirname(cfg_path) == ckpt_dir, "config landed outside the snapshot dir" 
    labels = json.load(open(hf_hub_download(CKPT_REPO, "labels.json")))
    keep_id = next(int(i) for i, l in labels.items() if l == "$KEEP")
    tok = AutoTokenizer.from_pretrained("microsoft/deberta-v3-base")
    model = AutoModelForTokenClassification.from_pretrained(
        ckpt_dir, torch_dtype=torch.float32).eval()

    from huggingface_hub import HfApi
    api = HfApi()
    src = "/code/data/conll14_sources.txt"

    def apply_label(label, tokens, index):
        if label.startswith("$REPLACE_"):
            out = list(tokens)
            out[index] = label[len("$REPLACE_"):]
            return out
        if label.startswith("$APPEND_"):
            out = list(tokens)
            out[index + 1:index + 1] = label[len("$APPEND_"):].split()
            return out
        if label == "$DELETE":
            out = list(tokens)
            del out[index]
            return out
        return None

    out_path = "/tmp/conll14_decoded.txt"
    with torch.no_grad(), open(out_path, "w") as out:
        for si, line in enumerate(open(src, encoding="utf-8")):
            tokens = line.rstrip("\n").split()
            if not tokens:
                out.write("\n")
                continue
            for _ in range(ROUNDS):
                enc = tok(" ".join(tokens), add_special_tokens=True)
                ids = enc["input_ids"][:MAX_IDS]
                wids = (enc.word_ids() or [])[:MAX_IDS]
                logits = model(
                    input_ids=torch.tensor([ids]),
                    attention_mask=torch.ones(1, len(ids), dtype=torch.long),
                ).logits[0]
                per_word = {}
                for pos, w in enumerate(wids):
                    if w is None or w in per_word or w >= len(tokens):
                        continue
                    probs = torch.softmax(logits[pos], dim=-1)
                    conf, lab = probs.max(dim=-1)
                    if int(lab) == keep_id:
                        continue
                    per_word[w] = (labels[str(int(lab))], float(conf))
                findings = [(w, l, c) for w, (l, c) in per_word.items()
                            if c >= MIN_CONFIDENCE]
                changed = False
                for w, label, _ in sorted(findings, key=lambda f: -f[0]):
                    r = apply_label(label, tokens, w)
                    if r is not None:
                        tokens = r
                        changed = True
                if not changed:
                    break
            out.write(" ".join(tokens) + "\n")
            out.flush()
            if (si + 1) % 200 == 0:
                print("decoded", si + 1, flush=True)

    r = subprocess.run([sys.executable, "/code/data/m2scorer/scripts/m2scorer.py",
                        "--max_unchanged_words", "2", out_path,
                        "/code/data/m2scorer/official-2014.combined.m2"],
                       capture_output=True, text=True)
    print(r.stdout[-600:], r.stderr[-300:])
    record = {
        "ckpt_repo": CKPT_REPO, "expected_sha": want,
        "protocol": {"rounds": ROUNDS, "min_confidence": MIN_CONFIDENCE,
                     "conll14_sources_sha256": sha256(src)},
        "m2_stdout": r.stdout.strip()[-400:],
    }
    os.makedirs("/tmp/rec", exist_ok=True)
    with open("/tmp/rec/score.json", "w") as f:
        json.dump(record, f, indent=2, sort_keys=True)
    api.upload_file(path_or_fileobj=out_path,
                    path_in_repo="en-real-eval/conll14_decoded.txt",
                    repo_id="kotoshu/kotoshu-code", repo_type="dataset",
                    commit_message="en-real-eval conll14 decode")
    api.upload_file(path_or_fileobj="/tmp/rec/score.json",
                    path_in_repo="en-real-eval/score.json",
                    repo_id="kotoshu/kotoshu-code", repo_type="dataset",
                    commit_message="en-real-eval record")
    print("DONE", flush=True)


if __name__ == "__main__":
    main()
