# Local personalization (opt-in)

Kotoshu can learn from the user's own spelling decisions on this machine.
The learner is **off by default**: when it is off, the suggest path
neither reads nor writes the learner file, no decisions are recorded, and
`Kotoshu.suggest` returns the base slate unchanged (byte-identical
passthrough).

## What it learns

Two local signals, and nothing else:

- **Accepted suggestions** — when the user accepts a suggestion in
  `kotoshu check --interactive` ([1-9] accept), the `(typo → correction)`
  decision is recorded. The API entry point is
  `Kotoshu::Personalization.record_accept(typo, correction,
  language: "en")` / `Configuration#personalization`.
- **Personal dictionary words** — words added with `kotoshu personal add`,
  `kotoshu personal import`, or `Kotoshu::PersonalDictionary.add_word`
  (recorded via `Kotoshu::Personalization.record_word`).

No surrounding text, file paths, or document content is stored. Every
entry is a word pair (or a single word) with a weight and a timestamp.

## Off switch and storage

| Setting | Effect |
|---|---|
| `KOTOSHU_PERSONALIZATION=true` (or `Configuration#personalization = true`) | Enable recording and reranking |
| default / `KOTOSHU_PERSONALIZATION=false` | Off: `suggest` is a passthrough; no decisions recorded, no file written |
| `KOTOSHU_PERSONALIZATION_PATH` | Override the learner file; default `~/.config/kotoshu/personalization.json` (`KOTOSHU_CONFIG_PATH` / `XDG_CONFIG_HOME` honored) |

The learner file is plain JSON, versioned (`version: 1`), grouped by
language bucket (`"*"` holds language-neutral personal-dictionary words).
It stays in the user's config directory. `Kotoshu::Personalization`
performs no network I/O — no signal leaves the machine — and reading a
corrupt or missing file is treated as "nothing learned" so it can never
break a check.

Example:

```json
{
  "version": 1,
  "languages": {
    "en": {
      "pairs": {
        "teh": { "ten": { "weight": 1.0, "at": "2027-01-02T00:00:00Z" } }
      }
    },
    "*": {
      "words": {
        "kotoshu": { "weight": 1.0, "at": "2027-01-02T00:00:00Z" }
      }
    }
  }
}
```

## Ranking and decay

When enabled, `Suggestions::Generator` output is reranked locally before
it is returned:

- a correction previously accepted for the exact typed word is boosted
  to the front, and is re-inserted if the base pipeline returned a slate
  that did not contain it (a correctly spelled word returns no slate, so
  nothing is invented for it);
- learned personal words present in the slate are boosted ahead of other
  candidates;
- all other candidates keep their base order.

Weights decay with a 30-day half-life (a decision made 30 days ago counts
half as much). Repeated accepts accumulate up to a cap of 4.0. Entries
that decay below 0.05 are pruned on the next write and ignored by the
reranker.

## Inspecting and resetting

```bash
kotoshu personal status    # whether enabled, file path, active signal counts
kotoshu personal reset     # delete everything learned (prompts; --yes to skip)
```

From Ruby: `Kotoshu::Personalization.summary` and
`Kotoshu::Personalization.reset!`. Resetting the learner does **not** touch
`personal.dic`.

## Measured effect (synthetic user-edit log)

The gain is measured with `scripts/bench_personalization.rb` on the public
English suggest splits (`en.suggest-nonword.json`, `en.suggest-realword.json`,
first N pairs each), using the same frozen dictionary and frequency list as
the suggestion benchmark. For each pair the script queries the base slate,
simulates the user accepting `correction` once for that typo, and queries
again; a pair already at top-1 skips the second query. The log is synthetic
(no real user data): it models a user who repeats a typo after accepting a
correction once.

Measured 2027-01-02 on HF Jobs `cpu-performance` (x86-64, `ruby:3.4`,
kotoshu `feat/ranking-personal` @ `0a3a249`, English dictionary + Kelly
frequency list) over the first 200 pairs of each public split
(`en.suggest-nonword.json`, `en.suggest-realword.json`), top-10 slate:

| class | n | baseline top-1/3/5 | after one acceptance top-1/3/5 | delta top-1 | personal word added top-1/3/5 |
|---|---|---|---|---|---|
| nonword | 200 | 95.5 / 98.5 / 99.0% | 100 / 100 / 100% | +4.5 pp | 99.5 / 99.5 / 99.5% (+4.0 pp) |
| realword | 200 | 26.5 / 28.5 / 28.5% | 29.5 / 29.5 / 29.5% | +3.0 pp | 28.5 / 28.5 / 28.5% (+2.0 pp) |

- Accept-once signal: 9 of 9 nonword and 6 of 6 realword top-1 misses that
  had a non-empty base slate returned to top-1 after the simulated
  acceptance; no pair's top-1 worsened. The remaining realword top-1
  misses are correctly spelled words whose base slate is empty (141 of
  200); nothing is invented for them.
- Personal-word signal: all in-slate additions moved to top-1 (8/8
  nonword, 4/4 realword); a word the base slate does not propose is not
  injected.
- The log is synthetic: every "fix" is a repeated typo the user accepted
  once before, so the conditional fix rate is 100% by construction. The
  measurement is reported to show the mechanism works end to end, that
  there are no regressions on the other pairs, and how large the
  rerankable subset is — not as a prediction of real-user accuracy.
- Decay is covered by unit tests: weight halves every 30 days and an
  entry decays out of the reranker below 0.05 (about five half-lives).

