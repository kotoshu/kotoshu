"""Build the ru-v9 verified pairs + GECToR rows from the ru_v8 teacher state.

Filters status=='exact' rows out of teacher/ru_v8/ds_out.jsonl, then
extracts GECToR labels via gector_prep. Run again after the teacher
pass completes; the chain fires on the final state.

Usage: python3 ru_v9_prep.py
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gector_prep import main as prep
from huggingface_hub import hf_hub_download

HOLD = os.path.expanduser("~/.cache/kotoshu-gec/rudata")

state = hf_hub_download("kotoshu/gec-training-private",
                        "teacher/ru_v8/ds_out.jsonl", repo_type="dataset")
os.makedirs(HOLD, exist_ok=True)
verified = os.path.join(HOLD, "ru_v9_verified.jsonl")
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

gector = os.path.join(HOLD, "ru_v9_gector.jsonl")
prep(verified, gector)
