# Kotoshu Source Registry and ML BOM Specification

**Version:** 1.0.0
**Status:** Ratified — adopted and in force (implementation: kotoshu/sources)
**Date:** 2026-12-07 (ratified 2026-12-10)
**Supersedes:** ad-hoc attribution and provenance practice (hand-written NOTICE edits,
`factory/registry/*.yaml` stage notes, per-repo SHA256SUMS conventions remain valid data,
but their *governance* moves under this spec).

## 1. Purpose

Kotoshu trains per-language models from corpora that carry real license obligations and
live across several systems. Nothing today guarantees that the sources behind a published
model remain reachable, and attribution/BOM artifacts are assembled by hand.

This specification standardizes:

1. **Source tracking** — every source feeding a published artifact is declared, pinned,
   and monitored in one authoritative registry on GitHub.
2. **Provenance** — every training run consumes a verified input manifest and produces a
   run record and a verified output manifest. The chain from sources to published model is
   mechanical.
3. **ML BOM generation** — CycloneDX 1.6 BOMs, model-card data, MAP, and attribution
   fragments are *generated* from the registry, never hand-written.

The governing flow:

```
registry pins ─► input manifest ─► job (verify, train, record)
                                        │
                                        ├─► run record + output manifest ─► gates ─► published model
                                        │
             BOM generator ◄────────────┘
                ├─► CycloneDX 1.6 bom.json      (external parties, certificate annex)
                ├─► MAP.md                      (the documentation map)
                └─► attribution fragments       (NOTICE, README, model cards)
```

## 2. Conformance language

The key words MUST, MUST NOT, REQUIRED, SHALL, SHOULD, SHOULD NOT, RECOMMENDED, MAY, and
OPTIONAL in this document are to be interpreted as described in RFC 2119
([S. Bradner, *Key words for use in RFCs*, BCP 14, RFC 2119, March 1997]).

A component conforms to this spec when it satisfies every MUST and every applicable
conditional MUST (e.g. all MUSTs in section 8 for a training job).

## 3. Terms and definitions

| Term | Definition |
|---|---|
| **Asset** | Any tracked item: corpus, dictionary, model, frozen archive, or upstream tool file. Identified by a stable `id`. |
| **Registry** | The private git repository designated by the owner that holds all record types defined here. The registry is the single authority for what is canonical. |
| **Pin** | Machine-harvested identity of an asset: content hash, parts list, upstream URL, or artifact repository + revision. |
| **Manifest** | A per-run contract listing inputs or outputs with content hashes. Jobs verify against manifests fail-closed. |
| **Run record** | The observed execution record written by a job at run time. |
| **Line** | A language workstream (e.g. `ur`, `de`, `cjk`) that produces one succession of model versions. |
| **Gate** | A verification step required before publication (e.g. the license clause 16(e) gate for CLE-derived weights). |
| **T0–T4** | Availability tiers defined in section 7. |
| **The vault** | The private legal archive holding raw licensed resources and the compliance framework. Named in the vault's own documentation; not enumerated here. |
| **Private data repos** | The private git repositories holding derived working data and corpora parts. |

## 4. System overview

Four record types, one repository:

- **Asset** (declared) — legal and organizational facts, hand-authored, changes rarely.
- **Pin** (identity) — harvested from source systems, never hand-copied.
- **Manifest** (contract) — what a job consumes and what it produced, hash-bound.
- **Run** (observation) — what actually executed, written by the job at run time.

The declared layer is authoritative for *obligations*; the observed layers are
authoritative for *facts*. A projection MUST NOT be derived from any other projection;
all projections derive from the registry.

## 5. Registry model

### 5.1 Asset records (`assets.yaml`) — declared layer

Hand-authored. Every change through a reviewed PR. Fields:

| Field | Req | Type | Rule |
|---|---|---|---|
| `id` | MUST | kebab-case string | Globally unique, **immutable once used in any other record**. Never renamed, never reused for a different asset. |
| `kind` | MUST | enum | `corpus \| dictionary \| model \| archive \| tool-pin` |
| `title` | MUST | string | Human-readable name. For licensed resources, the licensor's catalogue title verbatim. |
| `license.name` | MUST | string | License name; for bespoke agreements the agreement title. |
| `license.spdx` | SHOULD | SPDX id or null | When an SPDX identifier exists. |
| `license.licensor` | MUST* | string | Required for contract-licensed assets. |
| `licensee` | MUST* | string | Required for contract-licensed assets. |
| `license.expires` | MAY | date | When the license has a term. |
| `attribution` | MUST* | string | The exact credit text required by the license contract (e.g. the Schedule D citation). Flows verbatim into projections. |
| `home.type` | MUST | enum | `vault \| github \| hf-private \| hf-public \| url` |
| `home.repo` / `home.path` | MUST* | string | For git/vault homes. |
| `home.url` | MUST* | string | For `url` homes (upstream-published files). |
| `tier` | MUST | enum | T0–T4 (section 7). |
| `clauses` | MAY | string list | Governing license clauses (e.g. `16(e)`, `19`). Drives enforcement. |
| `notes` | MAY | string | Owner rulings and internal guidance. MUST NOT contain corpus content. |

(* = conditionally required as noted.)

**Synced packages.** Where a source repository publishes an authoritative manifest
of its contents, those entries join the declared layer by transcription rather than
by hand: a sync script reads the manifest, emits one record per entry (identifier,
license, upstream source, content hash), and matches every declared hash against the
harvested repository pin. The sync MUST fail on a count or hash mismatch. An entry
with no declared license is recorded as undeclared and surfaced to the owner; it
MUST NOT be dropped or given an inferred license.

### 5.2 Pin records (`pins/<asset_id>.json`) — identity layer

**MUST be machine-harvested** from the source system; hand-edited pins MUST fail CI
(harvest-sync gate, section 10). Contents depend on home type:

| Home | Pin contents |
|---|---|
| github (split) | source repo + rev + path, per-part sha256 list, reference to the repo's `SHA256SUMS` |
| github (direct) | source repo + rev + path, file sha256 |
| hf-public / hf-private | HF repo + revision, per-file sha256 |
| url | URL + sha256 (`re_fetchable: true`) — the pin IS the contract; bytes are not stored |
| vault | repo + rev (the vault is immutable; pins recorded for completeness) |

Each pin carries `harvested_from` (system, rev, path) and `harvested_at` (UTC timestamp).

### 5.3 Manifests (`manifests/<run_id>.input.json`, `<run_id>.output.json`)

The verified contract between registry and jobs.

**Input manifest** — built from pins before a run; the job verifies every hash before
training starts and MUST abort on any mismatch (fail closed):

```json
{
  "run_id": "ur-train-20261207-01",
  "line": "ur",
  "inputs": [
    { "asset": "teacher-ur-v1-pairs", "sha256": "…" },
    { "asset": "mdeberta-base", "sha256": "…", "url": "hf://<org>/<repo>@<rev>" }
  ],
  "code": { "repo": "<training repo>", "rev": "<git sha>" },
  "env": { "image": "<image>@sha256:<digest>", "lockfiles": { "<lockfile>": "sha256:…" } }
}
```

**Output manifest** — written by the job on completion; the publication step verifies
every hash before promoting (fail closed):

```json
{
  "run_id": "ur-train-20261207-01",
  "outputs": [
    { "asset": "pos-ur", "kind": "model",
      "location": "hf:<org>/<repo>@<rev>", "sha256": "…",
      "files": { "<file>": "sha256:…" } }
  ]
}
```

### 5.4 Run records (`runs/<run_id>.json`) — observed layer

Written by `record_run()` (section 8.3) at run time; validated against the registry's JSON
Schema in CI.

```json
{
  "schema": "kotoshu.source-registry/run/1",
  "run_id": "ur-train-20261207-01",
  "date": "2026-12-07",
  "purpose": "train",
  "line": "ur",
  "inputs": [ { "asset": "teacher-ur-v1-pairs", "pin": "sha256:…" } ],
  "code": { "repo": "<training repo>", "rev": "<git sha>" },
  "env": { "image": "<image>@sha256:<digest>", "runner": "hf-jobs", "job_id": "…" },
  "params": { "…": "…" },
  "metrics": { "path": "runs/<run_id>.metrics.json", "sha256": "…" },
  "outputs": [ { "asset": "pos-ur", "pin": "hf:<org>/<repo>@<rev>", "sha256": "…" } ],
  "gates": [ { "name": "16e", "result": "pass", "record": "<path to gate record>" } ],
  "content_policy": "aggregate-only"
}
```

Rules:

- `run_id` MUST match `<line>-<purpose>-<yyyymmdd>-<seq>` and MUST be unique.
- Run records are **append-only**. Corrections happen via a new record referencing the
  superseded `run_id`; history MUST NOT be rewritten.
- Back-filled historical runs (e.g. migrated from the gem's factory registry) MUST carry
  `"purpose": "historical"` and as much of the schema as is verifiably known; unknown
  fields are recorded as `null`, never guessed.

## 6. Availability tiers (normative)

| Tier | Meaning | Bytes home | Obligation |
|---|---|---|---|
| **T0** | Published artifact | Public model repository | MUST never be removed or altered without a new version |
| **T1** | Source of record | Git (direct, or split parts ≤ 95 MiB + `SHA256SUMS`) | MUST never be removed |
| **T2** | Re-fetchable pin | Upstream URL + sha256 | MUST stay re-fetchable; monitored |
| **T3** | Current-best training state | Private model repository, **one per line** | Latest only; when superseded it becomes T4 |
| **T4** | Record-only | none | Bytes disposable once the run record exists |

Normative rules:

1. Every asset referenced (directly or transitively) by a T0 artifact MUST be T0–T3 and
   hold a valid pin. A T0 artifact whose lineage contains a T4-only input MUST NOT be
   published.
2. The working cache on developer machines and job runners is **staging**. It MUST NOT be
   treated as a source of record. Reports, metrics, and benchmarks worth keeping MUST be
   promoted into `runs/` (or the docs) before the cache is cleared.
3. Retention reviews downgrade superseded T3 states to T4 **only after** the run record
   and output manifest for the superseding state exist.

## 7. Pipeline conformance

### 7.1 Training jobs

A conforming training job MUST:

1. Receive an input manifest built from registry pins.
2. Verify every input hash before the first training step; abort on any mismatch.
3. Record the code revision and environment digest it actually ran with (not what it was
   told to run with).
4. Call `record_run()` on completion (7.3), producing the run record and output manifest.
5. Emit aggregate-only outputs for contract-restricted data (section 11).

### 7.2 Publication

The publication step MUST verify the output manifest hashes against the artifact, confirm
every gate result is `pass`, and reference the `run_id` in the published model card. The
model card's training-data section MUST use attribution text from `assets.yaml`, unedited.

### 7.3 Capture library (`record_run()`)

One shared implementation in the registry repo, imported by job wrappers:

```python
record_run(run_id=…, input_manifest=…, outputs=…, metrics=…, gates=…, runner=…)
```

It MUST refuse to write when: any input hash mismatches the manifest; a required field is
missing; or a content field appears to carry corpus text (section 10). It MUST verify the
output files exist and hash-match before writing the output manifest.

### 7.4 Run envelopes (jobs without registry write access)

A job that holds credentials for the artifact store but not for the registry MUST
still capture at run time. Such a job emits a **run envelope**: an aggregate-only
record of what it consumed and produced (locators, revisions, per-file hashes of its
output directory, gate results, scalar parameters, job identity). The envelope is
written to a private location in the artifact store, never to a public one.

The registry imports envelopes: each is validated against the envelope schema,
its raw locators are mapped to declared asset ids, its input manifest is derived
from harvested pins, and the run record is filed through the same fail-closed path
as section 7.3. An envelope whose inputs cannot all be mapped and pinned MUST be
skipped and reported, never filed with guessed inputs. A package produced without
its envelope is an incomplete package.

### 7.5 Provenance gate (artifact -> sources)

The registry resolves every published model to its sources mechanically
(`kotoshu/sources` `scripts/provenance.py`):

1. the artifact's CycloneDX component and its dependency closure in
   `gen/bom.json` exist and carry a licence;
2. every asset in the registry lineage closure is declared, carries a
   licence (name or SPDX id) and holds a harvested pin; `verify: pending`
   fails; a disposable T4 input is accepted only when its recipe's inputs
   are declared and pinned;
3. the producing run record (`published_run`, else the latest run that
   outputs the artifact) exists, lists the artifact, and its inputs are
   declared, licensed and pinned; a non-historical run input MUST match
   the current pin hash (a historical record keeps the pin it observed,
   so hash drift is noted, not failed); an `unbacked` artifact (published
   before run evidence existed) is noted and its sources are still
   checked.

`scripts/record.py` applies the same licence/pin rule to every input
manifest before a run record is written (fail closed). Run envelopes may
carry the `sha256` the job observed for an input; `scripts/import_envelopes.py`
cross-checks it against the harvested pin and fails on mismatch.

The public snapshot `sbom/kotoshu-bom.cdx.json` is checked on its own
(`kotoshu/kotoshu` `scripts/check_provenance.py`): every published
grammar model component and its dependency closure carry a licence, and
every `modelCard.datasets` reference resolves to a data component. Given
a registry checkout (`--registry-dir`) the client also verifies the
snapshot is byte-identical to `gen/public/bom.json` and runs the registry
provenance gate.

## 8. Projections (generated)

All projections are built by the registry's generator into `gen/` and committed by CI.
Hand-editing anything under `gen/` MUST fail CI.

### 8.1 CycloneDX 1.6 ML BOM (`gen/bom.json`)

Mapping (per the CycloneDX 1.6 JSON reference):

| Registry concept | CycloneDX representation |
|---|---|
| corpus / dataset asset | component `type: "data"`, `data.type: "dataset"`, content hashes, `license` (name + licensor/licensee for contracts; SPDX otherwise), `externalReferences[vcs]`, `properties: kotoshu:tier` |
| license governance | component `data.governance` (owners / stewards) |
| model artifact | component `type: "machine-learning-model"`, `modelCard` (`modelParameters.task`, `datasets[]: {ref}`), `pedigree.ancestors` (base model + training datasets) |
| training runs | `formulation` (workflows → tasks → steps), descriptive, derived from run records |
| lineage edges | `dependencies` graph (`ref` / `dependsOn`) |
| gates and certificates | `externalReferences[certification-report]`; JSF `signature` where a signed annex is required |
| references across BOMs | BOM-Link `urn:cdx:<uuid>/<version>#<bom-ref>` |

The BOM MUST NOT embed any bytes of contract-restricted data; it describes hashes,
licenses, and lineage only.

### 8.2 MAP (`gen/MAP.md`)

Per line: sources → corpora → runs → published artifacts, with tiers and links. This is
the documentation map required for future improvements. Generated from `assets.yaml` +
run-record lineage; MUST contain a coverage check that every T0 artifact's lineage
resolves completely.

### 8.3 Attribution fragments (`gen/notice/`)

The exact `attribution` text per asset, packaged for each surface (gem NOTICE, README
acknowledgments, site About page, model cards). Surfaces MUST consume generated fragments;
a hand-written attribution in any surface MUST fail the surfaces' CI once this spec is
adopted there.

## 9. Continuous enforcement (CI gates)

1. **Schema validation** — all record types validate against `schema/*.schema.json`.
2. **Harvest sync** — re-harvest pins from source systems; fail on drift between committed
   and freshly harvested pins.
3. **Restricted-content lint** — run records and notes scanned for free-text content
   fields; aggregate-only is enforced mechanically (section 11).
4. **Tier rule** — T0 lineage completeness (rule 6.1).
5. **Card ↔ run check** — every published model card references a `run_id` present in
   `runs/`.
6. **Availability monitor** (scheduled) — T2 URLs re-fetch and hash-match; T0/T3 artifact
   repos exist at pinned revisions; T1 sums-files verify.
7. **Reproducibility drill** (quarterly) — for each active line, re-execute the latest
   run's pipeline in a clean environment from its input manifest and compare metrics
   within tolerance. A failed drill is a registry defect, not a training defect.
8. **Attribution surfaces** — every public or private surface that ships or describes a
   model (NOTICE, README acknowledgments, site pages, model cards) is fetched and checked
   to carry the attribution text declared for its assets, verbatim up to whitespace, and
   to contain no statement an owner ruling has made incorrect.
9. **Package integrity** — every synced package's declared hash is matched against the
   harvested repository pin and the manifest's declared count; a mismatch fails regardless
   of the gate's mode. A package with no declared license is surfaced to the owner.
10. **Public projection leak test** — the public export is scanned for every private
    location string (repositories, paths, URLs, clone directories); any occurrence fails.
11. **Provenance** — every T0 model resolves through its BOM component to declared,
    licensed, pinned sources and a producing run record (section 7.5); the gate
    (`provenance`, strict) runs in the registry CI and the public snapshot check runs
    in `kotoshu/kotoshu` CI.

### 9.1 Historical records (back-fill)

Runs that predate this specification are back-filled from verifiable evidence only:
the line configuration in force when the artifact was published, the encoder it
names, the training corpus where the registry holds one, and the published revision.
Fields that cannot be verified are null. A model with no surviving configuration
evidence is reported as unbacked rather than given an inferred record.

## 10. Privacy and license constraints (normative)

1. **Aggregate-only records.** Run records, metrics, notes, and BOMs MUST NOT contain
   corpus text — no lines, rows, or token/tag sequences — from contract-restricted
   resources. Counts, hashes, and distributions only. This implements license clause 19.
2. **No credentials.** No record MAY contain a credential, token, or key. Presence is
   expressed by name/location only.
3. **No restricted bytes in public surfaces.** Projections consumed by public repositories
   MUST be derivable from public tiers only; private asset identities appear in public
   projections as tier + license facts, never content.
4. **Private paths stay private.** Public documents and projections refer to private
   systems by role ("the vault", "the private data repos"), not by name.

## 11. Evolution and versioning

1. Asset `id`s are immutable (5.1). Deprecation is declared with `tier` changes and a
   successor `id`, never a rename.
2. Record schemas carry a `schema` version field; breaking schema changes bump the major
   version and the registry MUST keep validators for one previous major version.
3. This specification is versioned; normative changes require the owner's ratification and
   a `Version:` bump in the header.

## 12. Registry repository layout

```
assets.yaml          # 5.1 declared layer
pins/                # 5.2 harvested identities
manifests/           # 5.3 input/output manifests
runs/                # 5.4 run records + metrics
schema/              # JSON Schemas (normative, section 6)
gen/                 # 8 projections (CI-built, committed)
scripts/             # harvest, verify, record_run, generate, lint
```

## 13. Adoption

1. **Verification pass** — inventory what actually exists: artifact repos vs local
   checkpoint backups (hashes only), corpora repos vs working cache, current-best states
   per line. No content, hashes only.
2. Create the registry; seed `assets.yaml` from the gem factory registry, NOTICE, model
   cards, and the vault compliance docs — transcribed completely; every section accounted
   for.
3. Harvest pins; commit first projections; CI gates 1–5 live.
4. Wire `record_run()` into job wrappers.
5. Assign homes per section 6: current-best states → private artifact repos (T3);
   working-data corpora → corpora repos as split parts (T1); verify all T2 pins re-fetch.
6. Switch attribution surfaces to generated fragments.
7. Enable the scheduled monitor; run the first drill.

## 14. References

- CycloneDX 1.6 JSON reference — https://cyclonedx.org/docs/1.6/json/
- RFC 2119 — S. Bradner, *Key words for use in RFCs to Indicate Requirement Levels*, BCP 14, 1997.
- License compliance framework and clause texts — the vault's COMPLIANCE documents (private).
- Schedule D attribution contract — NOTICE-TEMPLATE in the vault (private).

## Appendix A. Decisions

The decisions this specification left open at ratification are resolved.

| # | Decision | Status |
|---|---|---|
| 1 | Registry repository name (`kotoshu/sources` proposed) | Resolved: the private `kotoshu/sources` repository |
| 2 | Availability monitor venue (Actions scheduled vs job runner) | Resolved: GitHub Actions on a schedule (`.github/workflows/monitor.yml`) |
| 3 | Reproducibility drill venue (job runner proposed — drill needs GPU) | Resolved: a jobs runner (`.github/workflows/drill.yml`); executed for the 16(e) gate on 2026-12-09 |
| 4 | Historical factory registry back-filled as `purpose: "historical"` run records (recommended: yes) | Resolved: yes (historical records in `runs/`; corrections filed by `scripts/backfill_evidence.py`) |
