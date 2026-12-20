# HTML persona review seat

A one-shot reviewer for the HTML report. It opens a report built from the committed fixtures in the
in-app browser, measures what a diff cannot show (drawn contrast, target size, reflow, focus,
heading order, accessible names) as four personas, and reports in the review findings format.
Advisory, never a gate, hook or CI job. Fixture or demo reports only: screenshots and page text
reach Anthropic through the session's own login. No file under `app/` or `.claude/`.

## What was checked (2026-12-19; reviewed by `plan-reviewer`)

| Question | Answer |
|---|---|
| Can a subagent call the in-app browser? | Yes (proven): a `general-purpose` subagent ran `tabs_context` and `javascript_tool` on the main loop's tab. The pane is shared: one run at a time, one tab each, never inside `wave-review`. The agent file is not auto-loaded while `.claude/` takes no new files, so the caller passes its body to a general-purpose Sonnet agent. |
| Dark theme, reduced motion, increased contrast, 200% zoom? | `resize_window` emulates `prefers-color-scheme` (proven) but the report ignores it: its dark theme is a button plus `localStorage`, so the harness clears the key, reloads, clicks the real toggle and checks `data-theme`. Reduced motion and increased contrast cannot be set: dropped, not faked; the high-contrast persona gets 7:1 and 44 px thresholds. There is no page zoom: 200% is a 640 px frame (reflow only), and a width under 768 turns on phone emulation, so widths are set on an iframe in a harness page. |
| Does the report's CSP block the probes? | No (proven on the real report: the harness frame is same-origin; groups opened, computed styles read, the theme toggled). |
| Does `python3 -m http.server` bind? | Not from the sandboxed shell (EPERM, proven); no bypass. The app's preview server runs the same command from an untracked `.claude/launch.json`; the caller starts it. |
| Cost | A full seat run (four personas, serial) took 421 to 547 s and 228k to 250k subagent tokens over five runs; per persona 22 to 198 s. Probes alone take about 2 s a page. Tokens were measured per run, not per persona. |

`jamf-reports html` refuses a School workspace, so there is no School HTML report to review: the
fourth persona is a mobile-fleet admin. The report's own `prefers-contrast` and reduced-motion rules
cannot be exercised; the contrast probe only checks that a rule exists.

## Layout (under `docs/superpowers/html-persona-review/`)

`SKILL.md` (procedure), `html-persona-reviewer.md` (the seat's prompt), `personas.json`,
`probes.js`, `harness.html`, `baseline.json`, `scripts/build-report` (stages fixtures and runs
`html`, as `verify` does), `scripts/persona_review.py` (`stage`, `seed`, `merge`, `score`,
`selftest`). The seat is asked to use no shell: `JR.sweep` loads every view of a persona and returns
its probes grouped (24 identical cells are one finding with a count); the seat adds the real Tab
press, answers the judgment questions from `JR.text`, and writes `findings-<persona>.json` and the
probes' own `digest-<persona>.json`. The caller runs `stage` and `merge`, and scores with
`--transcript` so a seat's tool calls are checked.

## Findings

One entry per (page, probe, element), merged across personas, MUST-FIX first. Fields: what happened,
expected, page, view (width and theme), element, measured value, screenshot, sure or may-be-mistaken.
Probe findings carry the probe's own key and are sure; judgment findings are may-be-mistaken and never
scored. Contrast under 3:1, a control with no name or no focus indicator: MUST-FIX. Contrast under 4.5:1,
a target under 24 px, overflow at 640 px, a missing alt, an empty heading, a positive tabindex: SHOULD-FIX.
7:1 and 44 px misses and skipped heading levels: CONSIDER. Focus is measured after a real Tab press and
against a known-good control; if that control shows no ring the probe says unmeasurable, never MUST-FIX.

## Scorecard

Two scores. **Probes** (no agent): `seed` writes two copies with 16 defects over all six probes, each
appended inside the Breakdowns block, with ids that carry no marker, and a manifest outside the
worktree and the served folder. Some seeds show only in dark, only at 640 px, or only in a group. The
probes run on every persona view of both copies and are scored directly. **Seat**: the seat runs twice
per copy and is scored on driving and faithful reporting.

Baseline: the probes' findings on the unseeded report, adjudicated by hand once as `real` (neither found
nor missed) or `probe-false` (a probe error: it counts as a false alarm every run), one `*`-glob entry per
class of element. It is built from the probes' own output, so it can only say which findings are not new. A seeded element's
other probes (a small button also failing 44 px) are ignored. A finding is matched by page, view, probe
and element key, never prose; a finding from the wrong page is rejected. Reported per run: found, missed,
false alarms, severity mismatches; per seed 2/2, 1/2 or 0/2; the overlap of the two runs' key sets.
Trust bar, set before running: per run at least 7 of the copy's 8 seeds found (14 of 16 over both
copies), at most 3 false alarms, key-set overlap at least 0.85; sixteen seeds support no per-probe claim.

## Result (2026-12-19)

Probes alone, first pass: 15 of 16 (copy-2 missed the wide-strip seed). The report's own `.block` scrolls
sideways, so a 900 px strip inside it never overflows the page; the seed was not a defect in this report.
It was moved outside the block and both copies then scored 16 of 16, a correction made after seeing the
miss. Seat, two runs per copy: 8 of 8 each time, 0 false alarms, 0 severity mismatches, key-set overlap
1.00 on both copies. The seat copies probe output, so this is the probes' ceiling and a check that the
drive is faithful; it does not show the seat finds what no probe measures. The runs were scored on the
prompt before the Tab sentence, and the shipped prompt has since gained that and two more sentences, so
it has not been scored. The scorer also cannot tell a faithful seat from one that read the answer key,
which sits in `persona_review.py` where the seat's `Read` reaches it; SKILL.md says how a score is checked. The reflow probe passes an
overflow contained in the report's own scrolling blocks (a table cut to "Reas" at 640 px); every seat
found that one by judgment.
