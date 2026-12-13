---
name: format-diff
description: Diff the shape of what users and their automation depend on between two refs, without reading code - workbook sheets and columns, HTML headings, CLI help, config.example.yaml keys and the string catalog. Use before a PR or release when a change touches the engine, the CLI, config or the catalog, and to check a batch for unannounced layout changes.
argument-hint: "BASE [HEAD]"
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/format-diff *)
---

# Format diff

Run `${CLAUDE_SKILL_DIR}/scripts/format-diff $ARGUMENTS` from the repo (the second ref defaults to
`HEAD`). For each ref it adds a detached worktree under `app/.build/format-diff.*`, runs
this checkout's `verify` script inside it (a debug build plus a `generate` and `html` run on the
committed fixtures), reads the result into a small JSON snapshot, and diffs the two. Both
worktrees are removed on exit. Two cold debug builds take several minutes.

A snapshot holds:

- **workbook**: sheet names in order; per sheet the header row (the row among the first ten
  with the most text cells) and, for sheets of 60 rows or fewer, the column-A labels.
- **html**: the h1/h2/h3 texts in order.
- **cli**: `--help` for the root and every subcommand, found from each SUBCOMMANDS block.
- **config**: dotted key paths in `config.example.yaml` (list items as `key[].sub`).
- **catalog**: the keys in `app/Localization/Localizable.xcstrings`.

Exit 0 means no differences, 1 differences (printed per section, one summary line last), 2 a
usage error or a failed step, named with its ref.

- A changed workbook section means the CHANGELOG needs a Changed bullet; a new config key must be
  read by the app and documented. The output repeats both reminders.
- The workbook comes from the fixture kinds `verify` stages, so a sheet that needs other data
  does not appear. A difference here is real; a missing sheet is not evidence of a removal.
- Paste the printed diff into the PR body or the reply as it is.

Not covered (v1): `summary.json` keys. `verify`'s generate run writes no summary; covering them
needs a test that writes a demo summary, which is Swift work.
