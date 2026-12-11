"""Build the ru-v11 MIX corpus from the ru_v8 pack + ru_v10 teacher state.

Per the ru-v9 verdict: teacher rows alone undertrain (32,721 rows -> KEEP
collapse at ~8k steps); the ru_v8 pack-gold corpus (112,567 rows) is the
strongest ru data. ru-v11 = pack (112,567) + teacher-exact rows from the
completed ru_v10 pass, so the head sees ~180k rows across both sources.

Run AFTER the ru_v10 teacher pass completes (state on hub is final).

Usage: python3 ru_v10_prep.py [--no-upload]
"""
import argparse
import json
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gector_prep import main as prep
from huggingface_hub import HfApi, hf_hub_download

HOLD = os.path.expanduser("~/.cache/kotoshu-gec/rudata")
STATE = "teacher/ru_v10/glm_out.jsonl"
PACK = os.path.join(HOLD, "ru_gector.jsonl")  # 112,567 rows, v8 pack gold


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-upload", action="store_true")
    a = ap.parse_args()
    os.makedirs(HOLD, exist_ok=True)

    state = hf_hub_download("kotoshu/gec-training-private", STATE,
                            repo_type="dataset")
    backup = os.path.join(os.path.expanduser("~/.cache/kotoshu-gec/state-backups"),
                          "ru_v10_glm_out.jsonl")
    os.makedirs(os.path.dirname(backup), exist_ok=True)
    if not os.path.exists(backup):
        shutil.copy(state, backup)
        print(f"state backed up -> {backup}")

    verified = os.path.join(HOLD, "ru_v10_verified.jsonl")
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

    gector = os.path.join(HOLD, "ru_v10_gector.jsonl")
    prep(verified, gector)

    mix = os.path.join(HOLD, "ru_v11_gector.jsonl")
    total = 0
    with open(mix, "w") as out:
        for src in (PACK, gector):
            for l in open(src):
                if l.strip():
                    out.write(l)
                    total += 1
    print(f"ru_v11 mix: {total} rows ({PACK.rsplit('/', 1)[-1]} + teacher {n}) -> {mix}")

    if not a.no_upload:
        HfApi().upload_file(path_or_fileobj=mix,
                            path_in_repo="corpora/ru_v11_gector.jsonl",
                            repo_type="dataset",
                            repo_id="kotoshu/gec-training-private",
                            commit_message="ru_v11 mix corpus (pack + ru_v10 teacher exact)")
        print("uploaded corpora/ru_v11_gector.jsonl")


if __name__ == "__main__":
    main()
