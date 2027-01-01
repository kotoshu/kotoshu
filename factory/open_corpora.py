"""Licence-clean open corpus recipe checker (issue #519).

Validates factory/recipes/open-corpora.yaml:

  * every source declares its registry asset, licence text, whether it is
    cleared for training and whether its licence permits redistribution
    of derived text in a public artifact (`public_artifact_allowed`);
  * a source marked `public_artifact_allowed: true` may not carry a
    research-only / non-commercial / no-redistribution licence;
  * a recipe whose `artifact_visibility` is public may reference only
    sources that allow public artifacts;
  * with `--bom` (default: the committed public snapshot
    sbom/kotoshu-bom.cdx.json) every source present in the BOM must
    declare the same licence text as the registry projection.

Usage:
    python3 factory/open_corpora.py --check [--bom PATH] [--registry-dir PATH]
    python3 factory/open_corpora.py --selftest
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
CONFIG = os.path.join(HERE, "recipes", "open-corpora.yaml")
DEFAULT_BOM = os.path.join(REPO, "sbom", "kotoshu-bom.cdx.json")

SCHEMA = "kotoshu.corpus-programme/open-corpora/1"

# licence phrases that forbid redistribution in a public artifact
RESTRICTED_MARKERS = (
    "non-commercial", "non commercial", "no-redistribution", "no redistribution",
    "research licence", "research use", "research or educational use",
    "evaluation only", "research-only", "not permitted",
)


def restricted_license(license_text):
    low = (license_text or "").lower()
    return [m for m in RESTRICTED_MARKERS if m in low]


def check_config(cfg, bom=None):
    """Return a list of problems (empty when the config is licence-clean)."""
    problems = []
    if cfg.get("schema") != SCHEMA:
        problems.append(f"schema must be {SCHEMA!r}, got {cfg.get('schema')!r}")
    sources = cfg.get("sources") or []
    recipes = cfg.get("recipes") or []
    if not sources:
        problems.append("no sources declared")
    by_id = {}
    for s in sources:
        sid = s.get("id")
        if not sid:
            problems.append("source without id")
            continue
        if sid in by_id:
            problems.append(f"duplicate source id {sid!r}")
        by_id[sid] = s
        for field in ("registry_asset", "license", "obligations"):
            if not s.get(field):
                problems.append(f"{sid}: missing {field}")
        if not isinstance(s.get("training_cleared"), bool):
            problems.append(f"{sid}: training_cleared must be a boolean")
        if not isinstance(s.get("public_artifact_allowed"), bool):
            problems.append(f"{sid}: public_artifact_allowed must be a boolean")
        if s.get("public_artifact_allowed"):
            bad = restricted_license(s.get("license"))
            if bad:
                problems.append(f"{sid}: public_artifact_allowed with a restricted "
                                f"licence ({', '.join(bad)})")

    for r in recipes:
        rid = r.get("id") or "<unnamed>"
        inputs = r.get("inputs") or []
        if not inputs:
            problems.append(f"recipe {rid}: no inputs")
        for i in inputs:
            if i not in by_id:
                problems.append(f"recipe {rid}: input {i!r} is not a declared source")
        if str(r.get("artifact_visibility", "")).startswith("public"):
            if not r.get("public_artifact_allowed"):
                problems.append(f"recipe {rid}: public artifact without public_artifact_allowed")
            for i in inputs:
                s = by_id.get(i)
                if s is not None and not s.get("public_artifact_allowed"):
                    problems.append(f"recipe {rid}: public artifact references "
                                    f"restricted source {i!r}")
        for i in inputs:
            s = by_id.get(i)
            if s is not None and not s.get("training_cleared"):
                problems.append(f"recipe {rid}: input {i!r} is not cleared for training")

    if bom is not None:
        comps = {c.get("name"): c for c in bom.get("components", [])}
        for sid, s in by_id.items():
            comp = comps.get(s.get("registry_asset"))
            if comp is None:
                continue
            texts = []
            for entry in comp.get("licenses") or []:
                inner = entry.get("license") or {}
                texts.append(inner.get("id") or inner.get("name"))
            if s.get("license") not in texts and s.get("spdx") not in texts:
                problems.append(f"{sid}: licence text differs from the BOM for "
                                f"{s.get('registry_asset')}: {texts}")
    return problems


def selftest():
    import yaml

    good = {
        "schema": SCHEMA,
        "sources": [
            {"id": "open-src", "registry_asset": "open-src",
             "license": "CC-BY-4.0", "spdx": "CC-BY-4.0",
             "training_cleared": True, "public_artifact_allowed": True,
             "obligations": ["attribution"]},
            {"id": "research-src", "registry_asset": "research-src",
             "license": "University research licence (non-commercial research use)",
             "spdx": None, "training_cleared": True,
             "public_artifact_allowed": False,
             "obligations": ["non-commercial"]},
        ],
        "recipes": [
            {"id": "open-recipe", "inputs": ["open-src"],
             "artifact_visibility": "public", "public_artifact_allowed": True},
            {"id": "private-recipe", "inputs": ["research-src"],
             "artifact_visibility": "private", "public_artifact_allowed": False},
        ],
    }
    assert check_config(good) == [], check_config(good)

    # a restricted licence cannot be marked public
    bad = json.loads(json.dumps(good))
    bad["sources"][1]["public_artifact_allowed"] = True
    assert any("restricted licence" in p for p in check_config(bad))

    # a public recipe cannot consume a restricted source
    bad = json.loads(json.dumps(good))
    bad["recipes"][0]["inputs"] = ["research-src"]
    assert any("restricted source" in p for p in check_config(bad))

    # an input that is not training-cleared is refused
    bad = json.loads(json.dumps(good))
    bad["sources"][1]["training_cleared"] = False
    assert any("not cleared for training" in p for p in check_config(bad))

    # an undeclared source id is refused
    bad = json.loads(json.dumps(good))
    bad["recipes"][1]["inputs"] = ["ghost"]
    assert any("not a declared source" in p for p in check_config(bad))

    # BOM licence mismatch is refused
    bom = {"components": [{"name": "open-src",
                           "licenses": [{"license": {"id": "MIT"}}]}]}
    assert any("differs from the BOM" in p for p in check_config(good, bom))
    bom["components"][0]["licenses"] = [{"license": {"id": "CC-BY-4.0"}}]
    assert check_config(good, bom) == []

    # the committed config validates; its committed BOM matches
    cfg = yaml.safe_load(open(CONFIG, encoding="utf-8"))
    probs = check_config(cfg)
    assert not probs, probs
    if os.path.isfile(DEFAULT_BOM):
        bom = json.load(open(DEFAULT_BOM, encoding="utf-8"))
        probs = check_config(cfg, bom)
        assert not probs, probs
    print("open_corpora selftest OK")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--bom", default=DEFAULT_BOM)
    ap.add_argument("--registry-dir", default="",
                    help="checkout of kotoshu/sources: compare licence text with its gen/bom.json")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        selftest()
        return 0
    import yaml
    cfg = yaml.safe_load(open(CONFIG, encoding="utf-8"))
    bom_path = a.bom
    if a.registry_dir:
        bom_path = os.path.join(a.registry_dir, "gen", "bom.json")
    bom = json.load(open(bom_path, encoding="utf-8")) if os.path.isfile(bom_path) else None
    problems = check_config(cfg, bom)
    print(f"open-corpora: {len(cfg.get('sources', []))} source(s), "
          f"{len(cfg.get('recipes', []))} recipe(s), {len(problems)} problem(s)"
          + (f" (BOM: {os.path.basename(bom_path)})" if bom else " (no BOM)"))
    for p in problems:
        print("  FAIL: " + p)
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
