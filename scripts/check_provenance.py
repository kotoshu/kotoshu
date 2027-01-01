#!/usr/bin/env python3
"""Public provenance check for the grammar model BOM snapshot (issue #519).

Reads sbom/kotoshu-bom.cdx.json (the public projection of the source
registry) with the standard library only and resolves every published
model component to its sources:

  * the component carries a licence (SPDX id or licence name);
  * every dataset and dependency in its CycloneDX dependency closure
    resolves to a component that carries a licence;
  * every modelCard dataset ref resolves to a data component;
  * every model-to-model / model-to-data edge points at a declared
    component (no dangling bom-ref).

With `--registry-dir <checkout of kotoshu/sources>` it additionally
verifies that the snapshot equals the registry's public projection
(gen/public/bom.json, byte-identical) and runs the registry's provenance
gate, which resolves source pins and run records. Without a registry
checkout (public CI) the snapshot-only checks still run.

Usage:
  python3 scripts/check_provenance.py [--bom sbom/kotoshu-bom.cdx.json]
      [--artifact NAME]... [--registry-dir PATH] [--selftest]
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DEFAULT_BOM = REPO / "sbom" / "kotoshu-bom.cdx.json"


def license_text(comp):
    for entry in comp.get("licenses") or []:
        inner = entry.get("license") or {}
        text = inner.get("id") or inner.get("name") or ""
        if text and text.strip().lower() not in ("unknown", "undisclosed"):
            return text
    return None


def bom_maps(bom):
    comps = {c.get("bom-ref"): c for c in bom.get("components", [])}
    deps = {d.get("ref"): list(d.get("dependsOn") or [])
            for d in bom.get("dependencies", [])}
    return comps, deps


def closure(ref, deps):
    seen, stack = set(), [ref]
    while stack:
        cur = stack.pop()
        if cur in seen:
            continue
        seen.add(cur)
        stack.extend(deps.get(cur, []))
    return seen


def published_models(comps):
    """Grammar artifacts: model components carrying a modelCard dataset list."""
    return sorted(ref for ref, c in comps.items()
                  if c.get("type") == "machine-learning-model"
                  and (c.get("modelCard") or {}).get("datasets"))


def check_bom(bom, artifacts=None):
    errors, results = [], []
    if bom.get("bomFormat") != "CycloneDX" or bom.get("specVersion") != "1.6":
        errors.append("BOM is not CycloneDX 1.6")
    comps, deps = bom_maps(bom)

    # every component (dataset or model) must carry a licence
    for ref, comp in sorted(comps.items()):
        if license_text(comp) is None:
            errors.append(f"{ref}: component carries no licence")
    # no dangling dependency edges
    for ref, targets in sorted(deps.items()):
        if ref not in comps:
            errors.append(f"{ref}: dependency entry for an undeclared component")
        for t in targets:
            if t not in comps:
                errors.append(f"{ref}: dependency {t} has no component")

    selected = artifacts or published_models(comps)
    for name in selected:
        ref = name if name.startswith("kotoshu:") else f"kotoshu:{name}"
        comp = comps.get(ref)
        if comp is None:
            errors.append(f"{ref}: component missing from the BOM")
            results.append({"artifact": ref, "ok": False, "errors": ["missing"]})
            continue
        errs = []
        lic = license_text(comp)
        if lic is None:
            errs.append("model component carries no licence")
        cl = closure(ref, deps) - {ref}
        datasets = []
        for d in (comp.get("modelCard") or {}).get("datasets") or []:
            dref = d.get("ref")
            if not dref or dref not in comps:
                errs.append(f"modelCard dataset {dref} has no component")
                continue
            datasets.append(dref)
            if license_text(comps[dref]) is None:
                errs.append(f"dataset {dref} carries no licence")
        if not datasets and not comp.get("modelCard"):
            pass  # upstream base models are not published grammar artifacts
        for c in sorted(cl):
            if c not in comps:
                errs.append(f"dependency {c} has no component")
            elif license_text(comps[c]) is None:
                errs.append(f"dependency {c} carries no licence")
        results.append({"artifact": ref, "ok": not errs, "license": lic,
                        "datasets": datasets, "closure": sorted(cl),
                        "errors": errs})
        errors.extend(f"{ref}: {e}" for e in errs)
    return {"bom": str(bom), "artifacts": results, "ok": not errors,
            "errors": errors}


def selftest():
    good = {
        "bomFormat": "CycloneDX", "specVersion": "1.6",
        "components": [
            {"bom-ref": "kotoshu:grammar-x", "type": "machine-learning-model",
             "licenses": [{"license": {"id": "CC-BY-4.0"}}],
             "modelCard": {"datasets": [{"ref": "kotoshu:corpus-x"}]}},
            {"bom-ref": "kotoshu:corpus-x", "type": "data",
             "licenses": [{"license": {"name": "CC BY-SA 4.0"}}]},
            {"bom-ref": "kotoshu:base-x", "type": "machine-learning-model",
             "licenses": [{"license": {"name": "MIT"}}]},
        ],
        "dependencies": [{"ref": "kotoshu:grammar-x",
                          "dependsOn": ["kotoshu:corpus-x", "kotoshu:base-x"]}],
    }
    res = check_bom(good)
    assert res["ok"] and len(res["artifacts"]) == 1, res

    import copy
    bad = copy.deepcopy(good)
    bad["components"][1]["licenses"] = []
    res = check_bom(bad)
    assert not res["ok"] and any("corpus-x" in e for e in res["errors"]), res

    bad = copy.deepcopy(good)
    bad["dependencies"][0]["dependsOn"].append("kotoshu:ghost")
    res = check_bom(bad)
    assert not res["ok"] and any("ghost" in e for e in res["errors"]), res

    bad = copy.deepcopy(good)
    bad["components"][0]["licenses"] = [{"license": {"name": "undisclosed"}}]
    res = check_bom(bad)
    assert not res["ok"] and any("grammar-x" in e for e in res["errors"]), res

    bad = copy.deepcopy(good)
    bad["components"][0]["modelCard"]["datasets"] = [{"ref": "kotoshu:nope"}]
    res = check_bom(bad)
    assert not res["ok"] and any("nope" in e for e in res["errors"]), res

    print("check_provenance selftest OK")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bom", type=Path, default=DEFAULT_BOM)
    ap.add_argument("--artifact", action="append", default=[],
                    help="artifact name (default: every published grammar model)")
    ap.add_argument("--registry-dir", type=Path, default=None,
                    help="checkout of kotoshu/sources for the pins + runs check")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        selftest()
        return 0
    if not args.bom.is_file():
        print(f"check_provenance: BOM missing: {args.bom}", file=sys.stderr)
        return 2
    bom = json.loads(args.bom.read_text(encoding="utf-8"))
    res = check_bom(bom, artifacts=args.artifact or None)
    for r in res["artifacts"]:
        status = "OK  " if r["ok"] else "FAIL"
        print(f"{status} {r['artifact']}: licence={r.get('license')} "
              f"datasets={len(r.get('datasets', []))} closure={len(r.get('closure', []))}")
        for e in r.get("errors", []):
            print(f"  FAIL: {e}")
    print(f"check_provenance: {'PASS' if res['ok'] else 'FAIL'} "
          f"({len(res['artifacts'])} artifact(s), {len(res['errors'])} error(s))")
    rc = 0 if res["ok"] else 1

    if args.registry_dir is not None:
        reg_dir = args.registry_dir.resolve()
        public_bom = reg_dir / "gen" / "public" / "bom.json"
        if not public_bom.is_file():
            print(f"registry: {public_bom} missing", file=sys.stderr)
            return 1
        if public_bom.read_bytes() != args.bom.read_bytes():
            print("registry: snapshot differs from gen/public/bom.json — refresh sbom/", file=sys.stderr)
            rc = 1
        prov = reg_dir / "scripts" / "provenance.py"
        cmd = [sys.executable, str(prov)]
        for a in args.artifact:
            cmd += ["--artifact", a]
        proc = subprocess.run(cmd)
        print("registry provenance gate:", "PASS" if proc.returncode == 0 else "FAIL")
        rc = rc or proc.returncode
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
