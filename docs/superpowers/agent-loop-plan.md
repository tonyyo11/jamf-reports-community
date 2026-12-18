# Agent loop plan

One row per change to the subagent-driven-development loop, in the order made. The audit and the
rules are in [agent-loop.md](agent-loop.md). A change is judged on the next wave's
[loop-eval](agent-loop.md#the-eval) delta against the baseline, one change per wave; the result
column is filled in from that delta and a reverted change keeps its row.

Audit date: 2026-10-29. Baseline: waves 0 to 6, [table](archive/agent-loop-eval/2026-10-28-waves-0-6.md)
and [JSON](archive/agent-loop-eval/2026-10-28-waves-0-6.json).

## Status

- [x] Verdicts written (agent-loop.md, "The audit").
- [x] Eval defined and baseline measured (`loop-eval`, waves 0 to 6).
- [ ] Verdicts agreed after the first wave scored with the eval. As of 2026-11-29 no wave after the 2026-10-28 baseline has been scored: the 2.12 NFR wave, the environment-model stack and the 2.13 waves A to E (planned with EGM) ran without a `loop-eval` comparison, so every "Pending" below still stands.

## Changes

| # | Change | Verdict it applies | Status | Measured result |
|---|---|---|---|---|
| 1 | Skills `review-package`, `class-sweep`, `changelog-union`, `bundle-wave`, `stack-adopt`, `tip-test` replace retyped shell | `fold` | Landed with this plan | Pending: next wave. Expect no change Expect no change in rounds or findings; the check is that no step was typed by hand and no flag error recurs. |
| 2 | `loop-eval` and the committed baseline | `fold` (eval) | Landed | Baseline taken; first comparison is the next wave. |
| 3 | Scoped re-review of a small, plain fix round (under about 150 changed source lines, no new seam, file write path or product gate) becomes a controller read | `fold` | Rule written; the baseline already has 8 rounds confirmed handled this way (11 by ledger phrase) | Pending: re-review seats should stay at or below the baseline's 7 while rounds, MUST-FIX and SHOULD-FIX do not rise. |
| 4 | Ledger line format (one line per event) so the eval parses cleanly | n/a | Written in the plan's SDD section | Pending: next ledger reports no unreadable task lines. |
| 5 | Personal `vm-test` skill (not in this repository) | `fold` | Written; checked against a stub `tart` only | Pending: first real VM run. |
| 6 | `wave-review`: a wave's reviewer and security-reviewer seats run as one workflow; dead seats listed for hand dispatch | `as-tool` (same seats, new dispatcher) | Written | Pending: next wave. Expect no change in verdicts or tags; the check is no uncovered seat ledgered as reviewed and no review lost. |
| 7 | Skills `verify` and `format-diff`: the CLI smoke test on the fixtures, and a shape diff of workbook, HTML headings, CLI help, config keys and catalog keys between two refs | `fold` | Landed | Pending: next scored wave. Expect no change in rounds or findings; the check is an unannounced layout change caught by the diff before review rather than by a reviewer. |
| 8 | Visual-reviewer seat, checklist class 20 and the `render-previews` skill that fills the seat's PNG folder | `as-tool` (new seat), `fold` (renders) | Landed; the seat is newer than the baseline, so `loop-eval` counts its line as a review | Pending: score the first wave that uses it before comparing review counts. |
| 9 | `gt-check`: a second opinion on new catalog translations from General Translation, until fluent reviewers take part | `fold` | Landed; reports only, never writes the catalog | Pending: first run before an RC. |
| 10 | `wave-review` records class counts on each ledger line and takes `disprove: true`, a second pass that tries to refute each MUST-FIX and SHOULD-FIX | `as-tool` | Landed; `disprove` off by default | Pending: run `disprove` for one wave and compare the controller's rejections with and without it. |
| 11 | Build waves as one Workflow in 3.0: one agent per spec step, then code and honesty review seats in parallel, a fix agent and a gate agent | `as-tool` (one-shot seats) | In use for 3.0 | Pending: not scored with `loop-eval`. |

## Break map

What this loop could get wrong, and what would notice it.

| What could break | What would notice it |
|---|---|
| A folded re-review misses a defect | A later review of the same layer or CI finds it; the eval's MUST-FIX and SHOULD-FIX medians rise. Restore the seat. |
| A skill script gives a wrong answer | Its dry run and the controller's reading of the output; the class greps list sites and do not decide. |
| A class grep misses a sibling | The reviewer's own pass over the checklist; a finding of a known class in review. |
| The ledger drifts from the parser's format | `loop-eval` lists the lines it could not read. |

## Open questions

- Whether the 150-line threshold is right: it comes from one wave's experience (8 confirmed
  small rounds, 11 by ledger phrase, no miss recorded). Move it only on the next wave's numbers.
- Ponytail is a variable the next wave does not control. `PONYTAIL_DEFAULT_MODE` went from `off`
  to `full` at user level some time after 2026-10-22 (the change is not dated), so the baseline's
  reviewer and implementer seats may have run without ponytail's rules and the next wave's will
  run with them. Read the next delta with that in mind; if findings fall, check this first.
- Whether `class-sweep` should grow a per-class "new site not in the list" check from the diff
  rather than a list of existing sites. Needs its own design.

## Left as it is, and why

- Implementer, task reviewer, security reviewer, research agents: each meets one of the three tests
  (parallel fresh context, independent verification, reads more than the loop needs).
- Briefs, fix-round composition, rulings and the ledger stay in the controller; they need the whole
  conversation.
