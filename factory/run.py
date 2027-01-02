"""KLF orchestrator — all seven stages, laws encoded.

Stages: make-corpus | teach | verify | train | package | eval |
        calibrate | publish

Registry-driven: segmentation dispatch, data sources, and routes come
from factory/registry/<lang>.yaml. Per-language leading techniques are
pluggable engines (`route: legacy_*`); the pipeline and contracts here
are shared.

Laws encoded (do not re-derive):
  - teach:    PAAS route, --paas-keyfile never displayed, ONE driver
              per checkpoint (check `pgrep -f checkpoint <lang>` first)
  - verify:   exact-restore gate, mandatory before train
  - clang8:   real-learner lane — official pairing at a pinned rev,
              inputs hash-verified in-job, outputs stay PRIVATE (the
              Lang-8 terms are research-only)
  - train:    HF Jobs --timeout 24h ALWAYS · bucket --ckpt-vol ·
              single-file data mount · GEC_DATA_ROOT=/ for absolute
              data paths · smoke any trainer change first
  - package:  prune → int8 (NaN gate) → weight-truth remap → PARITY
              gate (artifact vs torch, decode-mode-matched)
  - corpora:  built artifacts get sha256 sidecars; the registry's
              `built:` block references them; local dir is a cache
"""
from __future__ import annotations
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
CORP = os.environ.get("KLF_CORP", os.path.expanduser("~/.cache/kotoshu-gec/corpora"))
# read-only /code mount: the private org dataset kotoshu/kotoshu-code
# (charsmap, CoNLL-14 slices, m2scorer). KLF_CODE_MOUNT overrides it with a
# staged local directory / bucket path for tokens without org access.
CODE_MOUNT = os.environ.get("KLF_CODE_MOUNT",
                            "hf://datasets/kotoshu/kotoshu-code:/code:ro")
CKVOL = "hf://buckets/rhtse/jobs-artifacts"
BUCKET = f"{CKVOL}/gec"
JOB_BASE = ["hf", "jobs", "run", "--timeout", "24h", "-s", "HF_TOKEN",
            "-e", "GEC_DATA_ROOT=/",
            "-e", "KOTOSHU_RECORD=1"]  # 24h ALWAYS; absolute data paths resolve


def sh(cmd):
    print("+", " ".join(cmd), flush=True)
    return subprocess.run(cmd, check=True).returncode


def registry(lang):
    import yaml
    return yaml.safe_load(open(os.path.join(HERE, "registry", f"{lang}.yaml")))


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def stage_hold(src, hold):
    """Copy one input into a private mount dir, so a job uploads only
    what it reads (the shared corpora cache is tens of GB)."""
    if not os.path.exists(src):
        sys.exit(f"{src} missing")
    os.makedirs(hold, exist_ok=True)
    sh(["cp", src, hold + "/"])
    return hold


# ---------- segmentation (registry-dispatched) ----------

def seg_lang(lang, reg):
    base = f"{CORP}/base_{lang}.txt"
    seg = reg.get("segmentation", "whitespace")
    if seg == "zh_dag":
        tsv = f"{CORP}/base_{lang}.tsv"
        sh(["bundle", "exec", "ruby", "-Ilib", "-rkotoshu",
            "scripts/zh_segment_corpus.rb",
            os.path.expanduser("~/.cache/kotoshu-gec/cjk/zh_dict.txt"), base, tsv])
        return tsv
    if seg == "suika":
        tsv = f"{CORP}/base_{lang}.tsv"
        sh(["bundle", "exec", "ruby", "-Ilib", "scripts/ja_segment_corpus.rb", base, tsv])
        return tsv
    if seg != "whitespace":
        sys.exit(f"unknown segmentation '{seg}' for {lang} — register it in run.py")
    return base


# ---------- stages ----------

CLANG8_SPACY = {
    "en": "en_core_web_sm-3.8.0/en_core_web_sm-3.8.0.tar.gz",
    "de": "de_core_news_sm-3.8.0/de_core_news_sm-3.8.0.tar.gz",
    "ru": "ru_core_news_sm-3.8.0/ru_core_news_sm-3.8.0.tar.gz",
}


def clang8_corpus(lang, reg):
    """Real-learner corpus (route: clang8): the official cLang-8 pairing
    and the gem's labeling run on HF Jobs (factory/clang8_prep_job.py).
    Inputs and the leak file come from the registry's `clang8:` block
    (leak_file is English-only); outputs land in the private
    kotoshu/kotoshu-code dataset under clang8prep/ — fetch
    <lang>_gector.jsonl into the corpora cache before `train`."""
    src = reg["clang8"]
    language = reg.get("prompt_lang", "en")
    inputs_dir = os.path.expanduser(src["inputs_dir"])
    mounts = [f"{inputs_dir}:/in:ro",
              f"{REPO}/scripts:/app/scripts:ro", f"{HERE}:/app/factory:ro"]
    if src.get("leak_file"):
        leak = stage_hold(os.path.join(REPO, src["leak_file"]),
                          os.path.expanduser(f"~/.cache/kotoshu-gec/{lang}leak"))
        mounts.append(f"{leak}:/leak:ro")
    bash = ("apt-get update -qq && apt-get install -y -qq git >/dev/null 2>&1 && "
            "pip install -q absl-py 'spacy==3.8.5' tqdm huggingface_hub && "
            "pip install -q https://github.com/explosion/spacy-models/"
            f"releases/download/{CLANG8_SPACY[language]}"
            f" && python /app/factory/clang8_prep_job.py {lang} {language}")
    _hf_job(f"clang8-{lang}", bash, mounts=mounts)


def teacher_corpora_corpus(lang, reg):
    """Prebuilt GECToR corpus homed privately in kotoshu/teacher-corpora
    (route: teacher_corpora; e.g. the permissive en-cc line, #515). The
    registry's `teacher_corpora` block pins every part (sha256 + bytes), the
    reassembled corpus sha256 and its row count. Parts are checked and
    concatenated into {CORP}/{lang}_gector.jsonl, the reassembly is
    re-verified, the label-density gate runs, and the corpus stays private
    (never uploaded — the source repository is private and its terms are
    declared in its README). KLF_TEACHER_CORPORA points at an existing
    read-only clone; when absent, a clone is fetched with `gh repo clone`."""
    src = reg["teacher_corpora"]
    clone = os.environ.get("KLF_TEACHER_CORPORA", os.path.expanduser(
        "~/.cache/kotoshu-gec/teacher-corpora"))
    if not os.path.isdir(os.path.join(clone, ".git")):
        os.makedirs(os.path.dirname(os.path.abspath(clone)), exist_ok=True)
        sh(["gh", "repo", "clone", src["repo"], clone])
    os.makedirs(CORP, exist_ok=True)
    out = f"{CORP}/{lang}_gector.jsonl"
    with open(out, "wb") as dst:
        for part in src["parts"]:
            p = os.path.join(clone, part["path"])
            if not os.path.exists(p):
                sys.exit(f"{p} missing — clone {src['repo']} first")
            digest = sha256_file(p)
            size = os.path.getsize(p)
            if digest != part["sha256"] or size != part["bytes"]:
                sys.exit(f"GATE FAIL: {part['path']} is {size} B sha256 {digest}; "
                         f"pinned {part['bytes']} B sha256 {part['sha256']}")
            with open(p, "rb") as fh:
                shutil.copyfileobj(fh, dst)
    digest = sha256_file(out)
    rows = sum(1 for line in open(out, encoding="utf-8") if line.strip())
    if src.get("sha256") and digest != src["sha256"]:
        sys.exit(f"GATE FAIL: {out} sha256 {digest} != pinned {src['sha256']}")
    if src.get("rows") and rows != src["rows"]:
        sys.exit(f"GATE FAIL: {out} has {rows} rows; pinned {src['rows']}")
    open(out + ".sha256", "w").write(f"{digest}  {os.path.basename(out)}\n")
    _label_density_gate(out)
    print(f"corpus: {out} ({rows} rows, sha256 {digest[:16]}…) — private, "
          f"not uploaded")


def make_corpus(lang):
    reg = registry(lang)
    if reg.get("route") == "clang8":
        return clang8_corpus(lang, reg)
    if reg.get("route") == "teacher_corpora":
        return teacher_corpora_corpus(lang, reg)
    tsv = seg_lang(lang, reg)
    base = tsv if reg.get("segmentation", "whitespace") != "whitespace" \
        else f"{CORP}/base_{lang}.txt"
    # base-corpus gate (the ja v1 class of poisoning: multi-sentence wiki
    # chunks + headings reached the teacher pass and burned ~70k calls)
    sh([sys.executable, os.path.join(HERE, "validate_base.py"), base,
        "--lang", lang])
    out = f"{CORP}/{lang}_corrupt_raw.jsonl"
    reg_file = os.path.join(HERE, "registry", f"{lang}.yaml")
    route = reg.get("route", "")
    if not route:
        classes = reg.get("classes", {})
        first = next(iter(classes), None)
        route = classes.get(first, {}).get("route", "") if first else ""
    if route.startswith("legacy_en"):
        sh([sys.executable, "scripts/corrupt_and_distill.py", "corrupt",
            f"{CORP}/base_{lang}.txt", out, "--rate", str(reg.get("rate", 0.8))])
    elif route == "legacy_jako":
        sh([sys.executable, "scripts/corrupt_jako.py",
            reg.get("legacy_lang", lang), tsv, out,
            "--rate", str(reg.get("rate", 0.8))])
    elif route == "legacy_multi":
        sh([sys.executable, "scripts/corrupt_multilingual.py", "corrupt",
            "--lang", reg.get("legacy_lang", lang), "--in", base,
            "--out", out, "--rate", str(reg.get("rate", 0.8))])
    else:
        sh([sys.executable, os.path.join(HERE, "corrupt.py"), reg_file, tsv, out,
            "--rate", str(reg.get("rate", 0.8))])
    # dedup extraction: raw pairs -> unique corrupted teacher input
    norm = lang.replace("-", "_").lower()
    seen = set()
    inp = f"{CORP}/{norm}_teacher_input.txt"
    with open(inp, "w") as tf:
        for line in open(out):
            c = json.loads(line)["corrupted"]
            if c not in seen:
                seen.add(c)
                tf.write(c + "\n")
    print(f"teacher input: {len(seen)} unique -> {inp}")
    digest = sha256_file(out)
    sidecar = out + ".sha256"
    open(sidecar, "w").write(f"{digest}  {os.path.basename(out)}\n")
    built = reg.setdefault("built", {})
    built["corrupt_raw"] = {"path": out, "sha256": digest,
                            "pairs": sum(1 for _ in open(out))}
    import yaml
    yaml.safe_dump(reg, open(reg_file, "w"), sort_keys=False, allow_unicode=True)
    # publish as a versioned dataset artifact (issue #251 item 5):
    # repo kotoshu/gec-corpora, path corpora/<lang>/<file>, sidecar attached
    sh(["hf", "upload", "--repo-type", "dataset", "--repo-id",
        "kotoshu/gec-corpora", out, f"corpora/{lang}/{os.path.basename(out)}",
        "--quiet"])
    sh(["hf", "upload", "--repo-type", "dataset", "--repo-id",
        "kotoshu/gec-corpora", sidecar,
        f"corpora/{lang}/{os.path.basename(sidecar)}", "--quiet"])
    url = (f"https://huggingface.co/datasets/kotoshu/gec-corpora/"
           f"blob/main/corpora/{lang}/{os.path.basename(out)}")
    built["corrupt_raw"]["artifact_url"] = url
    yaml.safe_dump(reg, open(reg_file, "w"), sort_keys=False, allow_unicode=True)
    print(f"corpus: {out} (sha256 {digest[:16]}…, pinned + published: {url})")


def teach(lang, conc="8"):
    reg = registry(lang)
    inp = f"{CORP}/{lang}_teacher_input.txt"
    out = f"{CORP}/{lang}_teacher_out.txt"
    if not os.path.exists(inp):
        sys.exit(f"{inp} missing — build it from the raw pairs (dedup) first")
    prompt = reg.get("prompt_lang", lang.split("_")[0])
    sh([sys.executable, "scripts/glm_teacher.py", inp, out,
        "--checkpoint", lang, "--lang", prompt, "--conc", conc, "--paas"])


def verify(lang):
    """Align raw pairs with teacher output 1:1, then exact-restore gate."""
    import json
    reg = registry(lang)
    norm = lang.replace("-", "_").lower()
    inp = f"{CORP}/{norm}_teacher_input.txt"
    outp = f"{CORP}/{norm}_teacher_out.txt"
    aligned = f"{CORP}/{norm}_aligned_pairs.jsonl"
    raw = {}
    for src in (f"{CORP}/{norm}_corrupt_raw.jsonl",):
        if not os.path.exists(src):
            continue
        for line in open(src):
            r = json.loads(line)
            raw.setdefault(r["corrupted"], r)
    n = miss = 0
    with open(aligned, "w") as f:
        for c in (l.rstrip("\n") for l in open(inp)):
            r = raw.get(c)
            if r is None:
                miss += 1
                continue
            # field-name normalization: CJK packs write the clean side as
            # "src"; the verify gate reads "clean" — emit both
            r.setdefault("clean", r.get("src", r.get("corrupted")))
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
            n += 1
    print(f"aligned: {n} pairs ({miss} unmatched)")
    verified = f"{CORP}/{lang}_verified.jsonl"
    sh([sys.executable, "scripts/corrupt_and_distill.py", "verify",
        aligned, outp, verified])
    sys.path.insert(0, os.path.join(REPO, "scripts"))
    from gector_prep import main as prep
    gector = f"{CORP}/{lang}_gector.jsonl"
    prep(verified, gector)
    _label_density_gate(gector)


def _label_density_gate(gector_path):
    """Hard gate on the built GECToR rows: a poisoned pack (cross-paired
    src/clean, the zh_gector_seg incident) shows up as absurd edit
    density and a $DELETE-label majority. Fail the stage before any
    train can consume it."""
    import collections
    rows = 0
    edits = 0
    labels = collections.Counter()
    for line in open(gector_path, encoding="utf-8"):
        d = json.loads(line)
        rows += 1
        for l in d["labels"]:
            if l == "$KEEP":
                continue
            edits += 1
            labels["REPLACE" if l.startswith("$REPLACE") else l.lstrip("$").split("_")[0]] += 1
    mean_edits = edits / rows if rows else 0.0
    del_share = labels["DELETE"] / max(1, sum(labels.values()))
    print(f"label-density gate: {rows} rows, {mean_edits:.2f} edits/sent, "
          f"labels {dict(labels.most_common(4))}, DELETE share {del_share:.3f}")
    if mean_edits > 5.0:
        sys.exit(f"GATE FAIL: {gector_path} mean edits/sentence {mean_edits:.2f} > 5.0")
    if del_share > 0.30:
        sys.exit(f"GATE FAIL: {gector_path} $DELETE share {del_share:.3f} > 0.30")


def _hf_job(name, bash, flavor="cpu-performance", mounts=(), image="python:3.12"):
    cmd = JOB_BASE + ["--flavor", flavor]
    for m in mounts:
        cmd += ["-v", m]
    cmd += ["--name", name, image, "bash", "-c", bash]
    print("+ hf jobs run (detached; follow with `hf jobs logs`)", flush=True)
    subprocess.Popen(cmd)


def train(lang):
    reg = registry(lang)
    data = f"{CORP}/{lang}_gector.jsonl"
    if not os.path.exists(data):
        sys.exit(f"{data} missing — run gector_prep on the verified pairs first")
    hold = stage_hold(data, os.path.expanduser(f"~/.cache/kotoshu-gec/{lang}data"))
    enc, head = reg.get("enc_lr", "1e-5"), reg.get("head_lr", "1e-4")
    s1w = f"--keep-weight-s1 {reg['keep_s1']}" if reg.get("keep_s1") else ""
    tl = f"--top-labels {reg['top_labels']}" if reg.get("top_labels") else ""
    ep = f"--epochs-s1 {reg['epochs_s1']} --epochs-s2 {reg['epochs_s2']}" \
        if reg.get("epochs_s1") else ""
    base = reg.get("encoder", "roberta-base")
    bf16 = "--bf16" if reg.get("bf16", base.startswith(("mdeberta", "xlm"))) else ""
    rounds = reg.get("rounds", 1)
    lora = reg.get("lora") or {}
    lora_flags = ""
    if lora:
        lora_flags = (f"--lora-r {lora['r']} "
                      f"--lora-alpha {lora.get('alpha', 2 * lora['r'])} "
                      f"--lora-dropout {lora.get('dropout', 0.05)}")
        if lora.get("target_modules"):
            tm = lora["target_modules"]
            lora_flags += " --lora-target-modules " + (
                tm if isinstance(tm, str) else ",".join(tm))
    peft_pip = " peft" if lora else ""
    mounts = [f"{hold}:/{'d2'}:ro", f"{REPO}/scripts:/app:ro"]
    vol_flags = ""
    ckpt_vol = reg.get("ckpt_vol", "")
    if ckpt_vol:
        # bucket-vol ckpt flow (storage law): weights stay on the rw bucket
        mounts.append("hf://buckets/rhtse/jobs-artifacts:/ckvol:rw")
        vol_flags = f"--ckpt-vol /ckvol/{ckpt_vol}"
    bash = (f"pip install -q torch --index-url https://download.pytorch.org/whl/cu124 && "
            f"pip install -q 'transformers==4.50.3' accelerate onnx onnxruntime onnxscript "
            f"sentencepiece protobuf{peft_pip} && GEC_CKPT_DIR=/tmp/ckpt python /app/train_gector_hf.py "
            f"--data /d2/{os.path.basename(data)} --base-model {base} --rounds {rounds} "
            f"--keep {reg.get('keep', 0.8)} --enc-lr {enc} --head-lr {head} "
            f"--grad-clip 1.0 {bf16} {s1w} {tl} {ep} {lora_flags} {vol_flags} "
            f"--ckpt-repo {reg.get('ckpt_repo', f'kotoshu/gec-ckpt-{lang}')} "
            f"--out-repo {reg.get('ckpt_repo', f'kotoshu/gec-ckpt-{lang}')}")
    _hf_job(f"train-{lang}", bash, flavor=reg.get("flavor", "h200"), mounts=mounts)


def package(lang):
    """HUB-FLOW packaging (durability law): hub ckpt -> prune -> int8 ->
    parity gate -> upload to kotoshu/gec-artifacts (dataset repo)."""
    reg = registry(lang)
    prune_corpus = reg.get("base", {}).get(
        "prune_corpus", f"base_{lang}.txt")
    hold = stage_hold(os.path.join(CORP, prune_corpus),
                      os.path.expanduser(f"~/.cache/kotoshu-gec/{lang}pkg"))
    mounts = [f"{hold}:/corpora:ro",
              CODE_MOUNT,
              f"{REPO}/scripts:/app/scripts:ro",
              f"{HERE}:/app/factory:ro"]
    vol = reg.get("ckpt_vol", "")
    env = ""
    if vol:
        # bucket-vol ckpt flow: package from the mounted bucket checkpoint dir
        rounds = reg.get("rounds", 1)
        mounts.append("hf://buckets/rhtse/jobs-artifacts:/ckvol:rw")
        env = (f"CKPT_DIR=/ckvol/{vol}/r{rounds}s2/final "
               f"LABELS=/ckvol/{vol}/export/labels.json ")
    bash = ("pip install -q torch --index-url https://download.pytorch.org/whl/cpu && "
            "pip install -q transformers sentencepiece protobuf onnx onnxruntime "
            "huggingface_hub pyyaml && " + env +
            "python /app/factory/package_job.py --lang " + lang)
    _hf_job(f"package-{lang}", bash, flavor="cpu-performance", mounts=mounts)


def eval_stage(lang):
    reg = registry(lang)
    # hub-flow: the packaged model comes from kotoshu/gec-artifacts
    model_dir = "/model"
    model_mount = f"hf://datasets/kotoshu/gec-artifacts/{lang}:/model:ro"
    slices = (reg.get("eval", {}).get("slices")
              or [f"{lang}_heldout_sources.txt"])
    if os.environ.get("EVAL_SLICES"):
        slices = [s for s in os.environ["EVAL_SLICES"].split(",") if s]
    seg = reg.get("segmentation", "whitespace")
    # The slices are raw continuous text; the tagger was trained on
    # word-segmented tokens. A Chinese slice must be segmented 1:1
    # before decoding, or each sentence enters the tagger as one
    # uneditable token (the published cjk card's 0.003/0.022 were
    # measured through exactly that mistake).
    zh_seg = seg in ("zh_dag", "pre_segmented")
    mounts = [f"{REPO}/lib:/app/lib:ro", f"{REPO}/scripts:/app/scripts:ro",
              model_mount, CODE_MOUNT]
    if zh_seg:
        hold = stage_hold(os.path.expanduser(
            "~/.cache/kotoshu-gec/cjk/zh_dict.txt"),
            os.path.expanduser(f"~/.cache/kotoshu-gec/{lang}segdict"))
        mounts.append(f"{hold}:/seg:ro")
    # the gem's runtime dependency set (kotoshu.gemspec): precompiled
    # platform gems exist for x86_64-linux-gnu
    gem_install = ("gem install -q --no-document onnxruntime thor rubyzip "
                   "'lutaml:~> 0.12.48' 'moxml:~> 0.5' 'leptris:~> 1.9' "
                   "'yeptris:~> 0.6' && ")
    # optional per-registry decode confidence floor (the decoder's default
    # is 0.5; large replacement vocabularies rarely reach it, the el gate
    # chain decoded at 0.0)
    mc = reg.get("eval", {}).get("min_confidence")
    mc_env = f"MIN_CONFIDENCE={mc} " if mc is not None else ""
    if reg.get("eval", {}).get("official") or lang == "en":
        bash = (gem_install + mc_env + "ROUNDS=4 ruby -I/app/lib "
                "-rkotoshu /app/scripts/grammar_gector_decode.rb "
                f"{model_dir} /code/data/conll14_sources.txt /tmp/out.txt && "
                "apt-get update -qq && apt-get install -y -qq python3-minimal "
                "python3-pip >/dev/null 2>&1 && python3 -m pip install -q "
                "--break-system-packages numpy && python3 "
                "/code/data/m2scorer/scripts/m2scorer.py --max_unchanged_words 2 "
                "/tmp/out.txt /code/data/official-2014.combined.m2")
    else:
        steps = []
        for slc in slices:
            src = f"/code/data/{slc}"
            if zh_seg and slc.startswith("zh_"):
                # gem install precedes: the segmenter needs the gem's lib
                steps.append(
                    "ruby -I/app/lib -rkotoshu /app/scripts/zh_segment_eval.rb "
                    f"/seg/zh_dict.txt {src} /tmp/{slc}.seg")
                src = f"/tmp/{slc}.seg"
            steps.append(
                mc_env + "ROUNDS=4 ruby -I/app/lib -rkotoshu /app/scripts/grammar_gector_decode.rb "
                f"{model_dir} {src} /tmp/{slc}.out")
            steps.append(
                "apt-get update -qq && apt-get install -y -qq python3-minimal "
                "python3-pip >/dev/null 2>&1; python3 -m pip install -q "
                "--break-system-packages huggingface_hub 2>/dev/null; "
                "python3 -c \"from huggingface_hub import HfApi; "
                "HfApi(token=True).upload_file(path_or_fileobj='/tmp/" + slc + ".out', "
                f"path_in_repo='{lang}_{slc}_decoded.txt', repo_type='dataset', "
                "repo_id='kotoshu/kotoshu-code', commit_message='" + lang + " decode'); "
                "print('UPLOADED " + slc + "')\"")
        bash = (gem_install + " && ".join(steps))
    _hf_job(f"eval-{lang}", bash, mounts=mounts, image="ruby:3.4")


def calibrate(lang, artifact=None, slice_name=None, gold=None, grid=None,
              workers="4", limit=None, precision_floor=0.0,
              no_write_serving=False, no_upload=False, pair_gold=None,
              seg=None, model_repo=None, upload_repo=None, upload_type=None):
    """Per-language calibration sweep (issue #462): decode the held-out
    slice at a grid of MIN_CONFIDENCE values through the Ruby serving
    path on an HF Job, score each point with the gate scorer (official
    M2 for en, gold_score for the corruption-gold slices), and select
    the operating point (max F0.5; tie-break higher precision). The
    in-job body (factory/calibrate_job.py) uploads the sweep table
    (calibration.json) and, when it differs, the chosen serving.json to
    kotoshu/gec-artifacts/<artifact> (or the model repo for private
    weights via --model-repo/--upload-repo/--upload-type model)."""
    reg = registry(lang)
    ev = reg.get("eval", {})
    artifact = artifact or lang
    official = bool(ev.get("official") or lang == "en")
    slices = ev.get("slices") or []
    if slice_name is None:
        slice_name = "conll14_sources.txt" if official else (
            slices[0] if slices else f"{lang}_heldout_sources.txt")
    grid = grid or "0.0,0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8,0.9"
    upload_repo = upload_repo or "kotoshu/gec-artifacts"
    upload_type = upload_type or "dataset"
    if model_repo:
        model_mount = f"hf://models/{model_repo}:/model:ro"
    else:
        model_mount = f"hf://datasets/{upload_repo}/{artifact}:/model:ro"
    mounts = [f"{REPO}/lib:/app/lib:ro", f"{REPO}/scripts:/app/scripts:ro",
              f"{HERE}:/app/factory:ro", model_mount, CODE_MOUNT]
    gem_install = ("gem install -q --no-document onnxruntime thor rubyzip "
                   "'lutaml:~> 0.12.48' 'moxml:~> 0.5' 'leptris:~> 1.9' "
                   "'yeptris:~> 0.6' && ")
    py_install = ("apt-get update -qq && apt-get install -y -qq "
                  "python3-minimal python3-pip >/dev/null 2>&1 && "
                  "python3 -m pip install -q --break-system-packages numpy "
                  "huggingface_hub && ")
    args = (f"python3 /app/factory/calibrate_job.py --lang {lang} "
            f"--artifact {artifact} --slice {slice_name} --grid {grid} "
            f"--rounds 4 --workers {workers} "
            f"--precision-floor {precision_floor} "
            f"--upload-repo {upload_repo} --upload-type {upload_type}")
    if official:
        args += " --official"
    if gold:
        args += f" --gold {gold}"
    if pair_gold:
        args += f" --pair-gold {pair_gold}"
    if seg:
        args += f" --seg {seg}"
    if limit:
        args += f" --limit {limit}"
    if no_write_serving:
        args += " --no-write-serving"
    if no_upload:
        args += " --no-upload"
    _hf_job(f"calibrate-{lang}", gem_install + py_install + args,
            mounts=mounts, image="ruby:3.4")


def publish(lang):
    """HUB-FLOW publish: copy packaged artifacts (kotoshu/gec-artifacts)
    into the public model repo kotoshu/grammar-{short}. No mounts.

    Serving files travel with the weights (issue #474): serving.json is
    the calibrated operating point written by the calibrate stage, and
    calibration.json is the sweep table behind it. Both are copied when
    the artifact carries them."""
    short = lang.split("_")[0]
    repo = f"kotoshu/grammar-{short}"
    inner = f"""
from huggingface_hub import HfApi
api = HfApi()
api.create_repo({repo!r}, private=True, exist_ok=True)
src = 'kotoshu/gec-artifacts'
present = set(api.list_repo_files(src, repo_type='dataset'))
for f in ('gec-tagger.int8.onnx', 'labels.json', 'pieces.json',
          'charsmap.json', 'parity.json', 'serving.json',
          'calibration.json'):
    if f in ('serving.json', 'calibration.json') and '{lang}/' + f not in present:
        print('skip (absent in artifact)', f)
        continue
    api.copy_file(src_repo_type='dataset', src_repo_id=src,
                  src_path_in_repo='{lang}/' + f, repo_id={repo!r},
                  commit_message='v0.1.0 ' + f)
    print('published', f)
api.update_repo_settings(repo_id={repo!r}, private=False)
print('PUBLISHED')
"""
    bash = "pip install -q huggingface_hub && python3 -c " + repr(inner)
    _hf_job(f"publish-{lang}", bash, flavor="cpu-basic")


STAGES = {"make-corpus": make_corpus, "teach": teach, "verify": verify,
          "train": train, "package": package, "eval": eval_stage,
          "calibrate": calibrate, "publish": publish}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=sorted(STAGES))
    ap.add_argument("lang")
    ap.add_argument("--conc", default="8")
    ap.add_argument("--artifact")
    ap.add_argument("--slice", dest="slice_name")
    ap.add_argument("--gold")
    ap.add_argument("--pair-gold")
    ap.add_argument("--seg")
    ap.add_argument("--model-repo")
    ap.add_argument("--upload-repo")
    ap.add_argument("--upload-type")
    ap.add_argument("--grid")
    ap.add_argument("--workers", default="4")
    ap.add_argument("--limit", type=int)
    ap.add_argument("--precision-floor", type=float, default=0.0)
    ap.add_argument("--no-write-serving", action="store_true")
    ap.add_argument("--no-upload", action="store_true")
    a = ap.parse_args()
    kw = {"conc": a.conc} if a.stage == "teach" else {}
    if a.stage == "calibrate":
        kw = {k: getattr(a, k) for k in
              ("artifact", "slice_name", "gold", "pair_gold", "seg",
               "model_repo", "upload_repo", "upload_type", "grid",
               "workers", "limit", "precision_floor", "no_write_serving",
               "no_upload") if getattr(a, k) not in (None, False)}
    STAGES[a.stage](a.lang, **kw)


if __name__ == "__main__":
    main()
