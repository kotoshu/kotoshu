# Software and ML bill of materials

Generated artifacts, never hand-edited. This directory is the public copy of
the source registry's sanitized export (CycloneDX 1.6). It is regenerated and
re-submitted through a pull request whenever the registry's declared layer
changes; the files here are a snapshot of that export.

- `kotoshu-bom.cdx.json` — the CycloneDX 1.6 ML BOM: every declared source
  (corpora, dictionaries, models, tool pins) with license facts, content
  hashes, lineage, and the training formulation per published model. Private
  locations are reduced to license facts; the export is leak-tested against
  every private location string before it is accepted.
- `LICENSES-dictionaries.md` — the per-package license list for the language
  packages, transcribed from the authoritative dictionaries manifest.
- `NOTICE-public.md` / `NOTICE-contract.md` — the attribution fragments for
  publicly licensed and contract-licensed sources. The gem's `NOTICE` carries
  the same text on the shipping surface.
