# Developer workflow

Issue #527 adds three workflow features to the CLI: diff-aware
checking, commit-message checking, and a safe auto-fix. It also adds
the `diff-only` input to `action-kotoshu`, hook examples, and a
corpus-based comparison against `typos-cli` and `codespell`.

## Diff-aware checking

```sh
kotoshu check --diff HEAD --language en
kotoshu check --diff origin/main:HEAD --language en
kotoshu check --staged --language en
```

- `--diff REV` runs `git diff -U0 REV` (working tree against `REV`).
- `--diff REV1:REV2` runs `git diff -U0 REV1 REV2` (committed range).
- `--staged` runs `git diff -U0 --cached` (index against `HEAD`).
- Only errors whose line is in a changed hunk's new-file line range
  are reported. The whole file still feeds the tokenizer, so error
  offsets and the context used for suggestions stay exact.
- Untracked files are not part of `git diff` and are not selected.
  Deleted files have no new-file lines and are skipped.
- With no file or directory targets, changed files with the known text
  extensions (`md markdown asciidoc adoc txt rst mdx`) are checked;
  with `--code`, any changed file is checked in code-aware mode.
- Targets narrow the selection: explicit files are checked only if
  they have changed lines, and directories are walked with the normal
  extension/ignore rules and intersected with the changed files.
- A `--baseline` file is applied after the changed-line filter, so
  stale-entry counts reflect the changed-line errors in scope.
- Output uses the normal directory result shapes (`--format
  text|json|sarif`). When nothing is in scope the exit code is 0 and
  the text output says `No changed lines to check`.
- Exit codes: 0 no errors in scope, 1 errors found, 2 usage error
  (not a git repository, invalid revision, `--diff` and `--staged`
  together), 3 language not set up.

Limits: a hunk line is included whole. A misspelling on a changed line
is reported even if the misspelling itself is unchanged text carried
over from an earlier edit of the line.

## Commit messages

```sh
kotoshu check --commit-msg .git/COMMIT_EDITMSG --language en
kotoshu check --commit-msg .git/COMMIT_EDITMSG --commit-conventions
```

`--commit-msg FILE` reads a commit-message file. Git comment lines
(lines starting with `#`) and everything from the scissors line
(`# ------------------------ >8 ------------------------`) down are
replaced with spaces, which keeps character offsets identical to the
original file. Spelling errors are reported with the normal text,
JSON and SARIF output.

The opt-in `--commit-conventions` tier adds four original checks
(reported under a `conventions` key in JSON and a
`Commit message conventions:` block in text output):

| Rule ID | Condition |
|---|---|
| `CM_SUBJECT_LENGTH` | Subject line is longer than 72 characters |
| `CM_SUBJECT_PERIOD` | Subject line ends with a period |
| `CM_IMPERATIVE` | First subject word looks like a past/gerund/third-person form (`added`, `fixing`, `adds`) rather than an imperative; a small allow list keeps words such as `need`, `bring`, and `thing` quiet |
| `CM_BLANK_LINE` | A body line follows the subject without an intervening blank line |

Findings make the command exit 1. Without `--commit-conventions` the
conventions block is not produced and the command passes on a clean
message.

A pull-request title or description can be checked the same way: save
the text to a file and pass it to `--commit-msg`. The spelling and
convention layers are local library calls, so a server route (for
example a `/v1/check` endpoint deployed with `kotoshu-server`) can
call the same code; no server change is included here.

### Hook examples

`examples/hooks/pre-commit` runs `kotoshu check --staged` and
`examples/hooks/commit-msg` runs `kotoshu check --commit-msg "$1"`.
Install them with:

```sh
cp examples/hooks/pre-commit .git/hooks/pre-commit
cp examples/hooks/commit-msg .git/hooks/commit-msg
chmod +x .git/hooks/pre-commit .git/hooks/commit-msg
```

## Safe auto-fix

```sh
kotoshu fix FILE [DIR ...]
kotoshu fix --dry-run FILE
kotoshu fix --diff FILE
kotoshu fix --format json FILE
kotoshu fix --grammar FILE
```

`kotoshu fix` applies the top spelling suggestion for each non-word
misspelling reported by the active dictionary when its confidence
clears the threshold (default 0.55). It never touches a word listed in
the personal dictionary (`personal.dic`), even when the checker is run
with the personal dictionary disabled. A file with no applied fixes
is not written, so clean text stays byte-identical. Fixes are applied
right-to-left so earlier offsets stay valid when a replacement changes
the token length, and the original token's capitalisation is mirrored
(`Wrold` -> `World`, `WROLD` -> `WORLD`).

Grammar edits are applied only when `--grammar` is given, and that
requires a cached neural grammar model for the language (exit 3 with
`no grammar model` when it is absent). A grammar edit that overlaps a
spelling fix is skipped with reason `overlap`; spelling fixes win.

### Threshold

Confidence is derived from the ranked suggestion set:

| Top suggestion | Base confidence |
|---|---|
| distance 0 | 1.00 |
| distance 1 | 0.95 |
| distance 2 | 0.75 |
| distance 3 | 0.45 |
| any other distance | 0.20 |

The base is multiplied by 0.6 when the runner-up has the same distance
(a tie), and by the suggestion's own confidence score. The default
threshold 0.55 therefore accepts distance-1 suggestions (0.95 unique,
0.57 tied) and unambiguous distance-2 suggestions (0.75), and rejects
tied distance-2 (0.45) and distance-3 edits. `--threshold N` overrides
it.

The default was chosen from a measured sample (`script/fix_threshold.rb`):
the first 150 Kelly top-1000 words of four or more letters were
corrupted with one adjacent transposition each and scored against the
shipped en suggestion pipeline. Of 140 samples that produced
suggestions, top-1 accuracy was 100.0% (42/42) where the best
suggestion had no distance tie and 95.9% (94/98) where another
suggestion tied at distance 1. Tied distance-2 and distance-3 cases
were not accepted at the default threshold.

### JSON patch shape

```json
{
  "dryRun": true,
  "files": [
    {
      "path": "doc.txt",
      "changed": true,
      "written": false,
      "edits": [
        {
          "offset": 3,
          "length": 7,
          "before": "recieve",
          "after": "receive",
          "kind": "spelling",
          "confidence": 0.95,
          "error_class": "spelling"
        }
      ],
      "skipped": [
        {
          "offset": 11,
          "before": "wrold",
          "reason": "below_threshold",
          "confidence": 0.45,
          "suggestion": "world"
        }
      ],
      "diff": "--- a/doc.txt\n+++ b/doc.txt\n..."
    }
  ],
  "appliedCount": 1,
  "skippedCount": 1
}
```

- `kind` is `spelling` or `grammar`; grammar edits also carry `label`.
- `skipped[].reason` is one of `no_suggestion`, `below_threshold`,
  `personal_dictionary`, or `overlap`.
- `diff` is a unified diff for the file (empty string when unchanged).
- Keys whose value is nil are omitted by the serializer.
- `--diff` prints the unified diffs without writing files and implies
  a dry run; `--dry-run` prints the edit list without writing files.
- Exit codes: 0 success (including when all candidate fixes are
  skipped), 2 usage error, 3 language not set up or grammar model
  missing.

Limits: the fixer only handles tokens the dictionary reports as
misspellings (non-word errors) and only uses the top suggestion. It
does not change real-word confusions, style, or grammar unless
`--grammar` is given with a cached model. A grammar model's own
decoding thresholds decide which grammar edits are proposed.

## action-kotoshu `diff-only` input

`action-kotoshu` exposes a `diff-only` input:

- `diff-only: "true"` passes `--diff` with the event's base commit
  (`github.event.pull_request.base.sha` on pull requests,
  `github.event.before` on pushes).
- `diff-only: "<rev>"` or `"<rev1>:<rev2>"` uses that revision or
  range verbatim.
- Empty or `false` disables diff-only checking.

The workflow checkout must contain the base commit (for example
`actions/checkout` with `fetch-depth: 0`); a shallow clone cannot
diff against a base that was not fetched. The action self-test runs a
`diff-only` job on the fixture repository.

## Comparison with codespell and typos

Measured on 2027-01-02 on macOS arm64 (Darwin 27.2.0), Ruby 4.1.0,
kotoshu 1.0.24 working tree, typos-cli 1.54.0 and codespell 2.4.3.
The corpus is `eval/tool_compare/corpus.txt` (229 words of plain
English prose). The script injects 12 deterministic adjacent-letter
transpositions (seed 20270102), writes the clean and corrupted copies,
and runs each tool as one cold process on identical files. True
positives are flagged words equal to an injected typo; false positives
are flags on the corrupted corpus whose word was not injected; clean
false positives are flags on the clean corpus. Peak RSS comes from
`/usr/bin/time -l`; wall time is the monotonic time of the process.

| tool | TP (of 12) | FP on corrupted | FP on clean | wall time | peak RSS |
|---|---|---|---|---|---|
| kotoshu 1.0.24 | 12 | 0 | 0 | 21855.4 ms | 376912 KiB (368.1 MiB) |
| typos-cli 1.54.0 | 7 | 0 | 0 | 17.7 ms | 18736 KiB (18.3 MiB) |
| codespell 2.4.3 | 4 | 0 | 0 | 74.5 ms | 35872 KiB (35.0 MiB) |

Injected typos (word -> typo): `smiles->simles`,
`discussion->discsusion`, `teacher->teacehr`,
`tomorrow->tomororw`, `tables->tbales`, `morning->monring`,
`mistakes->mistaeks`, `group->gorup`, `share->sahre`,
`bright->birght`, `small->smlal`, `which->wihch`.

`typos-cli` missed `discsusion`, `teacehr`, `tbales`, `mistaeks`,
`smlal`; `codespell` missed `discsusion`, `teacehr`, `tomororw`,
`tbales`, `monring`, `mistaeks`, `sahre`, `smlal`.

Reading the table: kotoshu is a dictionary checker, so it flags every
non-word typo on this corpus, including transpositions absent from the
typo lists of the two list-based tools. The cost is speed and memory:
suggestion generation for each flagged word dominates kotoshu's
21.9 s wall time, while `typos-cli` and `codespell` only match known
typo entries and stay under 100 ms. On clean plain prose all three
reported zero false positives.

Reproduce (after `kotoshu setup en`, with `typos` on `PATH` and
codespell installed):

```sh
ruby -Ilib eval/tool_compare.rb --codespell /path/to/codespell
```

The recorded run is in `eval/tool_compare/result.json`.
