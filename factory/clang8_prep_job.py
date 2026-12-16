"""In-job body of the cLang-8 corpus build (route: clang8).

Pairs the homed Lang-8 raw corpus with the homed cLang-8 targets using
the official preparation script from google-research-datasets/clang8 at
a pinned revision, then labels the pairs with the gem's own recipe
(scripts/label_clang8.py: GECToR labels, quality filters, and the
CoNLL-14 leak filter for English). Inputs are verified against their
registry hashes before anything runs; outputs are uploaded to the
private kotoshu/kotoshu-code dataset under clang8prep/.

Mounts: /in (lang-8-20111007-L1-v2.dat, clang8_<language>.detokenized.tsv),
        /leak (conll14_sources.txt; English only), /app/scripts, /app/factory.
argv[1] is the lane name, argv[2] the cLang-8 language (default en);
the labeled output is <lane>_gector.jsonl, the file the train stage mounts.
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys

CLANG8_REV = "0fa5bf90bfa7a038b62175c7b262c4b72023393d"
LANG8_DAT = ("lang-8-20111007-L1-v2.dat",
             "5c662a603404c5342aaaa2164d8b9356c98d69809d4204e96d6ccbd9a1377790")
TARGETS = {
    "en": ("clang8_en.detokenized.tsv",
           "ea8fbdfc6adea720852e595a1609368884dd4cc23101c6cc152aa96bef1d8a1f"),
    "de": ("clang8_de.detokenized.tsv",
           "b4300f5ce9cf8c70de56ab4062176d01c70161e0303a384eafd4800a03e9b70d"),
    "ru": ("clang8_ru.detokenized.tsv",
           "ca02d4e5a2236fa612168dc3dc76590209396d218b6b5b00dec80fae5c5bd53a"),
}
LEAK = {"en": "/leak/conll14_sources.txt"}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    lane = sys.argv[1]
    language = sys.argv[2] if len(sys.argv) > 2 else "en"
    tname, tsha = TARGETS[language]
    inputs = {LANG8_DAT[0]: LANG8_DAT[1], tname: tsha}
    for name, digest in inputs.items():
        got = sha256(os.path.join("/in", name))
        assert got == digest, f"{name}: sha256 {got} != pinned {digest}"
    os.environ["GIT_LFS_SKIP_SMUDGE"] = "1"
    subprocess.run(["git", "clone", "-q",
                    "https://github.com/google-research-datasets/clang8",
                    "/clang8"], check=True)
    subprocess.run(["git", "-C", "/clang8", "checkout", "-q", CLANG8_REV],
                   check=True)
    shutil.copy(os.path.join("/in", tname), "/clang8/targets/")
    os.makedirs("/out", exist_ok=True)
    pairs = f"/out/clang8_source_target_{language}.spacy_tokenized.tsv"
    subprocess.run([sys.executable, "-m", "prepare_clang8_dataset",
                    "--lang8_dir=/in", "--clang8_dir=targets",
                    "--output_dir=/out", f"--languages={language}",
                    "--tokenize_text=True"],
                   cwd="/clang8", check=True)
    labeled = f"/out/{lane}_gector.jsonl"
    cmd = [sys.executable, "/app/scripts/label_clang8.py", pairs, labeled]
    if language in LEAK:
        cmd += ["--leak", LEAK[language]]
    subprocess.run(cmd, check=True)

    from huggingface_hub import HfApi
    api = HfApi()
    record = {"clang8_rev": CLANG8_REV, "inputs": inputs, "outputs": {}}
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
    record_name = "clang8prep.json" if language == "en" \
        else f"clang8prep_{language}.json"
    with open("/out/clang8prep.json", "w") as f:
        json.dump(record, f, indent=2, sort_keys=True)
    api.upload_file(path_or_fileobj="/out/clang8prep.json",
                    path_in_repo=f"clang8prep/{record_name}",
                    repo_id="kotoshu/kotoshu-code", repo_type="dataset",
                    commit_message="clang8prep record")
    print(json.dumps(record["outputs"], indent=2), flush=True)


if __name__ == "__main__":
    main()
