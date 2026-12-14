# docs/

Operator-facing documentation for jamf-reports-community lives in the
**[project wiki](https://github.com/tonyyo11/jamf-reports-community/wiki)** —
installation, the app walkthrough, dashboards, scheduling, configuration, the included
command-line interface, and Jamf School. The wiki source is kept in [`wiki/`](wiki/) and published to the
GitHub Wiki manually.

This directory holds documentation that is versioned alongside the code:

- [`architecture/`](architecture/) — design records and the threat model:
  - [`jamf-reports-community-threat-model.md`](architecture/jamf-reports-community-threat-model.md):
    the repository threat model, refreshed for the 3.0 beta (2026-12-13).
  - [`JAMF_CLI_FIRST.md`](architecture/JAMF_CLI_FIRST.md): why `jamf-cli` is the data
    source and how the app, the cache and scheduled runs fit around it.
  - [`clibridge-error-typing-adr.md`](architecture/clibridge-error-typing-adr.md): why
    `CLIBridge` throws typed errors instead of returning `-1`.
  - [`archive/tiered-collection-adr.md`](architecture/archive/tiered-collection-adr.md):
    the 2026-05 tiered collection proposal, kept as history; most of it did not ship as
    written.
- [`../app/scripts/README.md`](../app/scripts/README.md) — the release pipeline: build,
  sign, notarize, package.
- [`testing.md`](testing.md) — the Swift test suite.
- [`images/`](images/) — the screenshots and bento tiles the repository README uses.
- [`../app/Localization/glossary.md`](../app/Localization/glossary.md) — the glossary the
  translations follow.
- [`../.claude/skills/`](../.claude/skills/) — the project skills the maintainer's agent loop
  uses (`review-package`, `class-sweep`, `changelog-union`, `bundle-wave`, `stack-adopt`,
  `tip-test`, `loop-eval`, `wave-review`, `verify`, `gt-check`);
  [`superpowers/agent-loop.md`](superpowers/agent-loop.md) says when each runs. Contributors do
  not need them.
- [`superpowers/`](superpowers/) — point-in-time design specs from the 2.7.0 to 2.13.0
  cycles; [`superpowers/README.md`](superpowers/README.md) indexes them, says which shipped
  and where the shipped code diverged. Executed plans and unbuilt specs are in
  [`superpowers/archive/`](superpowers/archive/).

For a quick overview of the project, see the repository [`README.md`](../README.md).
How to contribute is in [`CONTRIBUTING.md`](../CONTRIBUTING.md); the code-level conventions
are in [`CLAUDE.md`](../CLAUDE.md).
