"""Emit a run envelope for the kotoshu source registry (aggregate-only).

Opt-in: set KOTOSHU_RECORD=1 in the job. The envelope carries what the job
actually consumed and produced — locators, revisions, hashes, gate results,
scalar parameters — and never any corpus text. It is written to a PRIVATE Hub
dataset; the registry imports it into a run record. When opted in, a failure
to emit fails the job: a package without its record is not a complete package.
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
from datetime import datetime, timezone

ENVELOPE_REPO = "kotoshu/gec-run-records"

# Lines whose artifacts carry contract restrictions (CLE Urdu license).
CLE_LINES = {"ur"}


def _sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def input_entry(kind: str, locator: str, rev: str | None = None,
                sha256: str | None = None) -> dict:
    """One envelope input. `sha256` is the hash the job observed for the
    input bytes; the registry's import_envelopes cross-checks it against
    the harvested pin (issue #519)."""
    entry = {"kind": kind, "locator": locator}
    if rev is not None:
        entry["rev"] = rev
    if sha256:
        entry["sha256"] = sha256
    return entry


def _code_identity() -> dict:
    repo = os.environ.get("KOTOSHU_CODE_REPO", "hf:dataset/kotoshu/kotoshu-code")
    rev = os.environ.get("KOTOSHU_CODE_REV", "")
    dirty = None
    if not rev:
        for cwd in ("/app", os.getcwd()):
            try:
                rev = subprocess.run(["git", "-C", cwd, "rev-parse", "HEAD"], capture_output=True,
                                     text=True, check=True).stdout.strip()
                status = subprocess.run(["git", "-C", cwd, "status", "--porcelain"], capture_output=True, text=True)
                dirty = bool(status.stdout.strip())
                repo = os.environ.get("KOTOSHU_CODE_REPO_GIT", "kotoshu/kotoshu")
                break
            except Exception:  # noqa: BLE001
                continue
    return {"repo": repo, "rev": rev or "unknown", "dirty": dirty}


def emit(*, purpose: str, line: str, inputs: list[dict], out_dir: str, out_repo: str,
         out_kind: str, out_directory: str, gates: list[dict], params: dict,
         repo_type: str = "dataset", runner: str = "hf-jobs") -> str | None:
    if os.environ.get("KOTOSHU_RECORD") != "1":
        return None

    files = {}
    for name in sorted(os.listdir(out_dir)):
        full = os.path.join(out_dir, name)
        if os.path.isfile(full) and not name.startswith("."):
            files[name] = _sha256(full)
    collection = hashlib.sha256(
        "".join(f"{sha}  {name}\n" for name, sha in sorted(files.items(), key=lambda kv: kv[0])).encode()
    ).hexdigest()

    envelope = {
        "schema": "kotoshu.source-registry/envelope/1",
        "emitted_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "purpose": purpose,
        "line": line,
        "code": _code_identity(),
        "env": {
            "runner": runner,
            "image": os.environ.get("KOTOSHU_JOB_IMAGE"),
            "job_id": os.environ.get("HF_JOB_ID") or os.environ.get("JOB_ID") or os.environ.get("HF_RUN_ID"),
            "lockfiles": {},
        },
        "inputs": inputs,
        "outputs": [{
            "kind": out_kind, "repo": out_repo, "repo_type": repo_type,
            "directory": out_directory, "sha256": collection, "files": files,
        }],
        "gates": gates,
        "params": params,
        "content_policy": "aggregate-only",
    }

    from huggingface_hub import HfApi

    api = HfApi()
    # CLE-line privacy backstop: an envelope for a contract-restricted line must
    # never reference a public repository. Fail the job if it would.
    if line in CLE_LINES:
        info = api.repo_info(out_repo, repo_type=repo_type)
        if not info.private:
            raise SystemExit(
                f"PRIVACY GATE: line {line!r} is contract-restricted but its output "
                f"repository {out_repo} is public. Move the output to a private "
                f"repository before recording; nothing is emitted.")
    api.create_repo(ENVELOPE_REPO, repo_type="dataset", private=True, exist_ok=True)
    info = api.repo_info(ENVELOPE_REPO, repo_type="dataset")
    assert info.private, f"{ENVELOPE_REPO} must be private; run envelopes never go to a public repo"
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    job = (envelope["env"]["job_id"] or "local")[-12:].replace("/", "-")
    path = f"inbox/{line}-{purpose}-{stamp}-{job}/envelope.json"
    api.upload_file(path_or_fileobj=json.dumps(envelope, indent=2, sort_keys=True).encode("utf-8"),
                    path_in_repo=path, repo_id=ENVELOPE_REPO, repo_type="dataset",
                    commit_message=f"run envelope: {line} {purpose}")
    print("RECORDED", path, flush=True)
    return path
