"""In-job body of the cLang-8 corpus build (route: clang8).

Pairs the homed Lang-8 raw corpus with the homed cLang-8 targets using
the official preparation script from google-research-datasets/clang8 at
a pinned revision, then labels the pairs with the gem's own recipe
(scripts/label_clang8.py: GECToR labels, quality filters, CoNLL-14
leak filter). Inputs are verified against their registry hashes before
anything runs; outputs are uploaded to the private kotoshu/kotoshu-code
dataset under clang8prep/.

Mounts: /in (lang-8-20111007-L1-v2.dat, clang8_en.detokenized.tsv),
        /leak (conll14_sources.txt), /app/scripts, /app/factory.
argv[1] is the lane name; the labeled output is <lane>_gector.jsonl,
the file the train stage mounts.
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys

CLANG8_REV = "0fa5bf90bfa7a038b62175c7b262c4b72023393d"
INPUTS = {
    "lang-8-20111007-L1-v2.dat":
        "5c662a603404c5342aaaa2164d8b9356c98d69809d4204e96d6ccbd9a1377790",
    "clang8_en.detokenized.tsv":
        "ea8fbdfc6adea720852e595a1609368884dd4cc23101c6cc152aa96bef1d8a1f",
}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    for name, digest in INPUTS.items():
        got = sha256(os.path.join("/in", name))
        assert got == digest, f"{name}: sha256 {got} != pinned {digest}"
    os.environ["GIT_LFS_SKIP_SMUDGE"] = "1"
    subprocess.run(["git", "clone", "-q",
                    "https://github.com/google-research-datasets/clang8",
                    "/clang8"], check=True)
    subprocess.run(["git", "-C", "/clang8", "checkout", "-q", CLANG8_REV],
                   check=True)
    shutil.copy("/in/clang8_en.detokenized.tsv", "/clang8/targets/")
    os.makedirs("/out", exist_ok=True)
    pairs = "/out/clang8_source_target_en.spacy_tokenized.tsv"
    subprocess.run([sys.executable, "-m", "prepare_clang8_dataset",
                    "--lang8_dir=/in", "--clang8_dir=targets",
                    "--output_dir=/out", "--languages=en",
                    "--tokenize_text=True"],
                   cwd="/clang8", check=True)
    labeled = f"/out/{sys.argv[1]}_gector.jsonl"
    subprocess.run([sys.executable, "/app/scripts/label_clang8.py", pairs,
                    labeled, "--leak", "/leak/conll14_sources.txt"],
                   check=True)

    from huggingface_hub import HfApi
    api = HfApi()
    record = {"clang8_rev": CLANG8_REV, "inputs": INPUTS, "outputs": {}}
    for path in (pairs, labeled):
        digest = sha256(path)
        rows = sum(1 for _ in open(path))
        record["outputs"][os.path.basename(path)] = {
            "sha256": digest, "rows": rows, "bytes": os.path.getsize(path)}
        api.upload_file(path_or_fileobj=path,
                        path_in_repo=f"clang8prep/{os.path.basename(path)}",
                        repo_id="kotoshu/kotoshu-code", repo_type="dataset",
                        commit_message=f"clang8prep {os.path.basename(path)}")
        print("uploaded", os.path.basename(path), rows, "rows", flush=True)
    with open("/out/clang8prep.json", "w") as f:
        json.dump(record, f, indent=2, sort_keys=True)
    api.upload_file(path_or_fileobj="/out/clang8prep.json",
                    path_in_repo="clang8prep/clang8prep.json",
                    repo_id="kotoshu/kotoshu-code", repo_type="dataset",
                    commit_message="clang8prep record")
    print(json.dumps(record["outputs"], indent=2), flush=True)


if __name__ == "__main__":
    main()
