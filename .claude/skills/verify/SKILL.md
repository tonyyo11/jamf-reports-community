---
name: verify
description: Smoke-test the included jamf-reports CLI on the committed fixtures, so a change is shown to produce a workbook and an HTML report in the built binary, not only in tests. Use before calling an engine, CLI or HTML report change done, before a commit and before asking for a push or PR.
argument-hint: "[--dry-run]"
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/verify *)
---

# Verify

Run `${CLAUDE_SKILL_DIR}/scripts/verify $ARGUMENTS` from the worktree that holds the change.
It builds the debug binary, stages a workspace under `app/.build/verify-smoke.*` from the
fixture kinds `CSVFolderTests` uses, runs `jamf-reports generate` and `jamf-reports html` on it
in a home of its own, and checks a non-empty `.xlsx` and `.html` land in its
`Generated Reports`. It prints one line per command and exits 0 only when both passed.

- The run has a home and tick lock of its own under `app/.build`, so the Mac's scheduled runs do
  not make it skip. A command that is skipped anyway (exit 75) fails the run, and the last line says
  verify did not run. Exit 7 is a partial run (a sheet failed to write) and counts as a failure.
- The CLI refuses a workspaces root under the temp folder, which is why the root is in
  `app/.build`.
- Copy the printed lines into the reply as they are. After three failed fix rounds on the same
  change, stop and hand back to Tony with the lines and what was tried.

The other checks have their own owners: compile with the `pre-push` hook (`docs/testing.md`), the
full suite with the `tip-test` skill, the CI-parity check with the personal `vm-test` skill, a
screen with a headless render (`LocalizationLayoutTests` with `JRC_PREVIEW_OUT`) or
`swift run JamfReports`, never a `build-app.sh` bundle.
