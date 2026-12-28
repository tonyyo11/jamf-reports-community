---
id: changelog-covers-visible-changes
name: Changelog covers visible changes
mode: warning
---
Fail if this pull request changes something a user or their automation would notice and adds or
edits no line about it under `## [Unreleased]` in `CHANGELOG.md`. That means a change to:

- what a screen shows or lets someone do;
- a workbook tab, its columns or their order, or an HTML report section;
- a `jamf-reports` command, option, output or exit code;
- a `config.yaml` key, its default or what it does, or a managed preference;
- what is collected, stored, sent or deleted, and when;
- what installing, upgrading or removing the app does on a Mac, package scripts included.

One changelog line may cover several related changes. A fix to something that is itself still
under Unreleased passes when the existing line is still true.

Pass when the pull request only changes tests, comments, documentation, CI files, development
tooling, or code, build or packaging files whose effect on users and their Macs stays the same.

When it fails, name each uncovered change and the file it is in. Do not comment on how existing
changelog lines are worded.
