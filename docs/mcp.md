# Kotoshu MCP server

`kotoshu-mcp` (also `kotoshu mcp`) is a Model Context Protocol server
over stdio that exposes Kotoshu's local checking tools to agents and
editors. Messages are newline-delimited JSON-RPC 2.0 on stdin/stdout;
diagnostics go to stderr. Nothing leaves the machine: every tool reads
only the gem cache, and no tool downloads a dictionary or model.

## Setup

```text
gem install kotoshu
kotoshu setup en              # dictionary for check_text / suggest_word
kotoshu grammar fetch en      # optional: neural grammar model for grammar_correct
```

Client configuration (the same shape every MCP stdio client uses):

```json
{
  "mcpServers": {
    "kotoshu": { "command": "kotoshu-mcp" }
  }
}
```

`kotoshu mcp` runs the same server when the gem's executable is already
on the client's path. `KOTOSHU_CACHE_PATH`, `KOTOSHU_CONFIG_PATH` and
`KOTOSHU_PERSONAL_DIC` are honoured exactly as in the CLI.

## Protocol

- Transport: stdio, one JSON-RPC 2.0 message per line. Requests with an
  `id` get one response line; notifications get none.
- Methods: `initialize`, `ping`, `tools/list`, `tools/call`,
  `resources/list`, `resources/templates/list`, `resources/read`.
- Protocol versions: the server answers `2025-06-18`, `2025-03-26` or
  `2024-11-05` with the requested revision; anything else falls back to
  `2025-06-18`.
- Errors: JSON-RPC errors use `-32700` (parse), `-32600` (invalid
  request), `-32601` (unknown method), `-32602` (unknown tool or bad
  params) and `-32002` (unknown resource). A tool that fails at run time
  — missing dictionary, missing grammar model, invalid arguments —
  returns a normal tool result with `"isError": true` and the message in
  `content[0].text`.

## Tools

Every tool is annotated read-only (`readOnlyHint: true`,
`openWorldHint: false`). Successful results carry the payload twice:
`structuredContent` (the JSON object) and `content[0].text` (the same
object serialized).

### `check_text`

| argument | type | default | description |
|---|---|---|---|
| `text` | string (required) | — | text to check |
| `language` | string | `en` | language code |
| `code` | boolean | `false` | code-aware mode: split identifiers into word parts |

Returns `{ language, success, wordCount, errorCount, uniqueErrorCount,
errors: [{ word, correct, position, suggestions: [{ word, distance,
confidence, source, metadata }] }] }` — the same fields as
`kotoshu check --format json`. The dictionary must be cached
(`kotoshu setup <language>`); otherwise the result is an error
explaining what is missing.

### `suggest_word`

| argument | type | default | description |
|---|---|---|---|
| `word` | string (required) | — | the misspelled word |
| `language` | string | `en` | language code |
| `max` | integer 1–20 | `5` | suggestions to return |

Returns `{ word, language, suggestions: [...] }` from the configured
suggestion strategies.

### `grammar_correct`

| argument | type | default | description |
|---|---|---|---|
| `text` | string (required) | — | text to correct |
| `language` | string | `en` | language with a cached grammar model |
| `rounds` | integer 1–8 | `4` | decode rounds |
| `min_confidence` | number 0–1 | artifact `serving.json` | confidence floor for an edit |

Returns `{ text, corrected, edits: [{ start_offset, end_offset, before,
after, label, confidence }] }`; `end_offset` is inclusive and is
`start_offset - 1` for a pure insertion. The correction is token-level
editing by the cached ONNX model: it fixes the error classes the model
was trained on and does not rewrite whole sentences. A missing model is
an error result whose message names `kotoshu grammar fetch <language>`.
Model licences are on the model cards (most grammar models are
research models under CC-BY-NC-SA-4.0).

### `detect_language`

| argument | type | default | description |
|---|---|---|---|
| `text` | string (required) | — | text to identify |

Returns `{ language, score }`: lid-176 over 176 languages when the
model is cached, the built-in heuristic otherwise.

## Resources

- `kotoshu://languages` — the registered language codes (`supported`)
  and the languages with a published neural grammar model
  (`grammarModels`).
- `kotoshu://grammar/cache` — the grammar model directories present
  under `<cache>/grammar`, each with a `ready` flag (`labels.json`
  present).

Both are `application/json`.
