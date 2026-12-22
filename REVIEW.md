# How to review a change here

For anyone reviewing a pull request in this repo: Claude Code Review on GitHub, a local
`/code-review`, a review subagent, or a person. The rules live in the files linked below; this
page says the order to apply them in.

## Before the standard review

1. Read [`docs/superpowers/review-checklist.md`](docs/superpowers/review-checklist.md) and run
   each class's check over the diff. Those defect classes came back release after release,
   each time at a sibling of the site that was fixed.
2. Before calling a finding new, look in the matching epic issue (the index is
   [`BACKLOG.md`](BACKLOG.md)). If it is already tracked, say so and link the item.

## Order and tags

Review architecture first, then code quality, tests and performance.

Tag every finding with file:line and one recommendation:

- **MUST-FIX**: blocks the merge.
- **SHOULD-FIX**: fix before the next release.
- **CONSIDER**: worth doing, not required.

A review reports at most five CONSIDER entries, and says how many it dropped.

Write one entry per class, not one per site. A class finding lists every sibling site the
checklist grep finds. A fix that routes one site through a seam (a shared reader, validator,
timeout, product gate, redactor, escape or calculator) and leaves its siblings unrouted is a
finding of that class.

## Tests

Apply "What a test has to prove" in [`docs/testing.md`](docs/testing.md): a test that still
passes when the code under it returns nothing proves nothing.

## Out of scope

- Style nits a linter or formatter would catch.
- Rewording CHANGELOG entries.
