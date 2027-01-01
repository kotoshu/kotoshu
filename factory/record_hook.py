"""One-line capture hook for the packaging jobs (source registry, spec 7.1).

Each job calls emit_from_job_locals(dict(locals())) right before its completion
line. The hook picks the variables it understands (lang, out, target, repo,
prune_corpus, tokenizer, gate, rows), so the same line fits every job variant.
Opt-in via KOTOSHU_RECORD=1; see run_envelope.py for the envelope contract.
"""
from __future__ import annotations

import os

KNOWN = ("lang", "line", "out", "target", "repo", "ckpt", "prune_corpus", "tokenizer", "gate", "rows", "vol_dir")


def emit_from_job_locals(job_locals: dict, purpose: str = "package", target: str | None = None) -> None:
    if os.environ.get("KOTOSHU_RECORD") != "1":
        return
    from run_envelope import emit

    g = {k: job_locals.get(k) for k in KNOWN}
    line = str(g.get("line") or g.get("lang") or "unknown")
    from run_envelope import input_entry

    def observed_sha(path):
        """Hash a local input file the job actually holds, so the registry
        can cross-check it against the harvested pin (issue #519)."""
        try:
            if path and os.path.isfile(str(path)):
                from run_envelope import _sha256
                return _sha256(str(path))
        except Exception:  # noqa: BLE001
            return None
        return None

    inputs = []
    checkpoint = None if g.get("vol_dir") else g.get("repo")
    if checkpoint:
        inputs.append(input_entry("checkpoint", str(checkpoint)))
    if g.get("prune_corpus"):
        inputs.append(input_entry("corpus", str(g["prune_corpus"]),
                                  sha256=observed_sha(g["prune_corpus"])))
    if g.get("tokenizer"):
        inputs.append(input_entry("base-model", str(g["tokenizer"])))
    directory = target or g.get("target") or line
    gates = []
    if g.get("gate"):
        gates.append({"name": "parity",
                      "result": "pass" if str(g["gate"]).upper() == "PASS" else "fail",
                      "record": f"{directory}/parity.json"})
    params = {k: v for k, v in (("rows", g.get("rows")),) if v is not None}
    emit(purpose=purpose, line=line, inputs=inputs, out_dir=g["out"],
         out_repo="kotoshu/gec-artifacts", out_kind="package", out_directory=str(directory),
         gates=gates, params=params)
