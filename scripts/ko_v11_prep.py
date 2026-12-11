"""Build the ko-v11 mix corpus from the FULL ko teacher state + ko_v10 pack.

ko-v10 (pack-only, 100% $REPLACE) won the publish gate at 0.394. The
teacher rows (old ko_v6 pack: spacing splits + josa + lex) carry a
DELETE/MERGE label skew (9.4% of tokens vs v10's 0%) — the arm-B gate
tests whether that mix helps or hurts at diluted ratio. Run AFTER the
ko teacher pass completes so the mix uses the FULL state.

Outputs:
  ko_v11_teacher_gector.jsonl  teacher-exact rows only (mix ingredient)
  ko_v11_gector.jsonl          v10 pack + teacher rows (the train corpus)

Usage: python3 ko_v11_prep.py [--no-upload]
"""
import argparse
import json
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gector_prep import main as prep
from huggingface_hub import HfApi, hf_hub_download

HOLD = os.path.expanduser("~/.cache/kotoshu-gec/kodata")
STATE = "teacher/ko_v6/ds_out.jsonl"
PACK = os.path.join(HOLD, "ko_v10_gector.jsonl")  # 359,212 rows, balanced pack


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-upload", action="store_true")
    a = ap.parse_args()
    os.makedirs(HOLD, exist_ok=True)

    state = hf_hub_download("kotoshu/gec-training-private", STATE,
                            repo_type="dataset")
    backup = os.path.join(os.path.expanduser("~/.cache/kotoshu-gec/state-backups"),
                          "ko_v6_glm_final.jsonl")
    os.makedirs(os.path.dirname(backup), exist_ok=True)
    if not os.path.exists(backup):
        shutil.copy(state, backup)
        print(f"state backed up -> {backup}")

    verified = os.path.join(HOLD, "ko_v11_verified.jsonl")
    n = e = 0
    with open(verified, "w") as f:
        for l in open(state):
            if not l.strip():
                continue
            r = json.loads(l)
            e += 1
            if r.get("status") == "exact":
                f.write(json.dumps({"corrupted": r["corrupted"],
                                    "clean": r["clean"],
                                    "cls": r.get("cls")},
                                   ensure_ascii=False) + "\n")
                n += 1
    print(f"{n}/{e} exact rows -> {verified}")
    if n == 0:
        raise SystemExit("no exact rows — state incomplete? aborting mix build")

    gector = os.path.join(HOLD, "ko_v11_teacher_gector.jsonl")
    prep(verified, gector)

    mix = os.path.join(HOLD, "ko_v11_gector.jsonl")
    total = 0
    with open(mix, "w") as out:
        for src in (PACK, gector):
            for l in open(src):
                if l.strip():
                    out.write(l)
                    total += 1
    print(f"ko_v11 mix: {total} rows (v10 pack 359,212 + teacher {n}) -> {mix}")

    if not a.no_upload:
        HfApi().upload_file(path_or_fileobj=mix,
                            path_in_repo="corpora/ko_v11_gector.jsonl",
                            repo_type="dataset",
                            repo_id="kotoshu/gec-training-private",
                            commit_message="ko_v11 mix corpus (v10 pack + full teacher exact)")
        print("uploaded corpora/ko_v11_gector.jsonl")


if __name__ == "__main__":
    main()
