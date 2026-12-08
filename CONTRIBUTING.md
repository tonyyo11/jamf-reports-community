# Contributing

Thanks for helping. This page covers what you need to send a change: how to build and test,
where a pull request goes, and the rules a review checks. The rules for a change are in [`CLAUDE.md`](CLAUDE.md) (`AGENTS.md` links to it for other
coding agents); the code-level detail (every service, config key and file format) is in
[`docs/architecture/`](docs/architecture/).

## Before you start

- For a bug, use the [issue forms](https://github.com/tonyyo11/jamf-reports-community/issues/new/choose):
  Bug Report, Report Accuracy (a number in a report looks wrong), Feature Request or
  Documentation. Ideas and how-to questions go to
  [Discussions](https://github.com/tonyyo11/jamf-reports-community/discussions).
- A security problem is reported privately, as [`SECURITY.md`](SECURITY.md) describes. An
  accessibility barrier is described in [`ACCESSIBILITY.md`](ACCESSIBILITY.md).
- Work that was found and deferred is tracked in epic issues, indexed by
  [`BACKLOG.md`](BACKLOG.md). Check the matching epic before you start; the item may already be
  scoped there.
- For anything larger than a fix, open an issue or discussion first, so the approach is agreed
  before you write it.

## Set up and build

You need macOS Sequoia 15 or later on Apple silicon and Xcode 16.4 or later. The app is a
SwiftPM package in `app/`; there is no Xcode project file. Opening `app/Package.swift` in Xcode
is fine.

```bash
git config core.hooksPath .githooks
```

```bash
cd app && swift build --build-tests && swift test
```

The hook builds the app and its tests before every push. CI compiles with Swift 6.1 (Xcode
16.4), which enforces actor isolation more strictly than newer toolchains, so code that builds
locally on a newer Xcode can still fail CI. [`docs/testing.md`](docs/testing.md) covers the
suite, and [`app/README.md`](app/README.md) covers running the app and demo data. Tests never
launch a real `jamf-cli`, and no change needs a Jamf server to test.

## Branches and pull requests

- Branch from the current release branch (`dev/<version>`, for example `dev/2-13-0`) and open
  the pull request against it, not against `main`. `main` takes the release branch when a
  version ships.
- One logical change per commit, with an imperative subject of 72 characters or fewer.
- A change people using the app would notice gets a line under `## [Unreleased]` in
  [`CHANGELOG.md`](CHANGELOG.md), in plain words. A change to a workbook tab, column or row
  order gets a "Changed" line, because readers point tools at those positions.
- Describe in the pull request what the diff does and how you checked it. For a SwiftUI layout
  change, attach a screenshot at the app's narrowest supported window width
  (`PageScaffold.minSupportedWidth`).

## What a review checks

[`REVIEW.md`](REVIEW.md) is how every change is reviewed. The rules that most often send a change
back:

- **No organization-specific values.** No company names, internal hosts, webhook URLs or
  extension attribute names in code, fixtures or examples.
- **Fix the class, not the site.** If a bug skips a shared reader, validator, timeout or
  calculator, fix every place that skips it the same way.
  [`docs/superpowers/review-checklist.md`](docs/superpowers/review-checklist.md) lists the
  classes that keep coming back and the check for each.
- **No setting without a reader.** A new `config.yaml` key needs a default, a reader in the
  app and a comment in `config.example.yaml`.
- **No new file without a caller.** A new service or view lands with whatever uses it.
- **Tests that can fail.** A test still passing when the code under it returns nothing proves
  nothing ("What a test has to prove" in `docs/testing.md`).
- **Synthetic fixtures only.** Test data is fabricated or scrubbed, as
  [the fixtures README](app/Tests/JamfReportsTests/Fixtures/README.md) describes. Never commit
  a real tenant's export.
- **Screen text is translated, reports are not.** New on-screen text goes through the string
  catalog: run `app/scripts/sync-strings.zsh --prune-stale` and add every language, following
  [the glossary](app/Localization/glossary.md). Workbooks, HTML reports, CLI output and logs
  stay in English. The Localization section of `CLAUDE.md` gives the rules.
- **Accessibility.** New views keep the accessibility tests passing, as the contributor section
  of `ACCESSIBILITY.md` describes.

## Coding agents and maintainer tooling

If you use a coding agent, it reads `CLAUDE.md` or `AGENTS.md` on its own. The project skills in
`.claude/skills/` and the documents in `docs/superpowers/` describe the maintainer's own agent
workflow. You do not need them, and a pull request is reviewed the same way either way.

## License

The project is under the [MIT license](LICENSE). By sending a pull request you agree that your
change is licensed the same way.
