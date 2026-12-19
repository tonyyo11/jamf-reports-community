---
name: html-persona-review
description: Open the HTML report built from the committed fixtures in the in-app browser and review it as four personas with measured probes (contrast, target size, reflow, focus, headings, names). Advisory; reports MUST-FIX / SHOULD-FIX / CONSIDER. Use before an RC or after a change to the HTML report's CSS, layout or scripts. Not a gate.
---

<!-- Lives under docs/superpowers/ while new files under .claude/ are not allowed. When that lifts,
move this folder to .claude/skills/html-persona-review/ and the reviewer file to .claude/agents/. -->

Design and what was checked: `docs/superpowers/specs/2026-12-19-html-persona-review-design.md`.
Fixture or demo reports only, never a real tenant's: screenshots and page text go to the model
through the session's own login. Advisory: nothing here gates, hooks or runs in CI.

The seat (`html-persona-reviewer.md`) is asked to use the browser tools and `Write` only, and owns one
browser tab, so one run at a time, and never inside `wave-review`. It is started as a general-purpose
agent, so the `tools:` line in its file limits nothing; it will once the file moves to
`.claude/agents/`. You, the controller, run the steps that need a shell.

## 1. Build the report

```
docs/superpowers/html-persona-review/scripts/build-report [--no-build]
```

It stages the fixtures `verify` uses, builds `JamfReports` through the slot script when there is
one, runs `jamf-reports html`, and prints `report: <path>`. SwiftPM and the CLI write outside the
sandbox's allowed folders, so run it where `verify` runs.

## 2. Serve it

`stage` copies the harness, the probes, `personas.json` and the reports into one folder:

```
python3 docs/superpowers/html-persona-review/scripts/persona_review.py stage \
  --serve app/.build/persona-review/serve "<report path>=report"
```

A sandboxed shell cannot bind a port (`python3 -m http.server` fails with EPERM). Start the app's
preview server instead: an untracked `.claude/launch.json` entry that runs
`python3 -I -m http.server 8766 --bind 127.0.0.1 --directory <that serve folder>`, then
`preview_start` with its name. Check `http://127.0.0.1:8766/harness.html` answers.

## 3. Score the seat before trusting it (once per change to a probe or the seat)

```
python3 docs/superpowers/html-persona-review/scripts/persona_review.py seed --report "<report path>" \
  --out app/.build/persona-review/seeded \
  --manifest <a folder outside the repo and outside the serve folder>/manifest.json
python3 docs/superpowers/html-persona-review/scripts/persona_review.py stage --serve app/.build/persona-review/serve "<report path>=report" \
  app/.build/persona-review/seeded/copy-1.html=copy-1 app/.build/persona-review/seeded/copy-2.html=copy-2
```

`seed` writes two copies with eight injected defects each and a manifest the seat never sees.
Run the seat twice on each copy, then:

```
python3 docs/superpowers/html-persona-review/scripts/persona_review.py score --manifest <manifest> \
  --baseline docs/superpowers/html-persona-review/baseline.json --page copy-1.html <run dir 1> <run dir 2>
```

It prints found, missed, false alarms, wrong-view and severity mismatches per run, a per-seed
table, and the overlap of the two runs' finding keys. `baseline.json` holds the findings the probes
make on the unseeded report, adjudicated once; re-adjudicate it after any change to the report's
CSS or layout. `python3 docs/superpowers/html-persona-review/scripts/persona_review.py selftest` checks
the scorer itself.

The trust bar was set before the first run: per run at least 7 of the copy's 8 seeds found (14 of 16 over both copies), at most 3 false
alarms, key overlap of two runs at least 0.85. Sixteen seeds support no per-probe claim.

What a score shows, and what it cannot. The answer key (`SEEDS` in `persona_review.py`: each seed's
id, probe, view and severity) is in this repository, and the seat is a general-purpose agent whose
`Read` reaches any file on the machine, so no folder hides it. The scorer matches page, view, probe and
element, never `measured`, so a seat that read the key scores 8 of 8 as a faithful one does. The
reviewer file forbids reading the key; nothing enforces it. So a score counts only when the seat's
own tool calls show no read of `persona_review.py`, the manifest or `baseline.json` (search the agent's
transcript for those three names before trusting a score). The key stays in the repository because
`seed` and `selftest` need it. The shipped prompt is not the scored one: the scored runs predate the
Tab sentence and two more sentences (see the reviewer file). Re-score with the shipped prompt before
relying on a score; that has not been done. The four scored runs were checked against this rule on
2026-12-19: none of those seats made a tool call naming `persona_review.py`, the manifest,
`baseline.json`, the scorecard or `SEEDS`; the one `Read` any of them made was of its own findings file.

## 4. Run it

Start a general-purpose Sonnet agent whose prompt is the body of `html-persona-reviewer.md` (below
the comment) plus `PAGE=report.html`, `RUN_DIR=<an empty folder outside the repo>` and the persona
list. When it finishes:

```
python3 docs/superpowers/html-persona-review/scripts/persona_review.py merge <RUN_DIR> \
  --title "<what was reviewed>"
```

`merge` writes `findings.md` next to the per-persona files: one entry per (page, probe, element),
the most serious first, with the personas and views that saw it. A severity outside MUST-FIX,
SHOULD-FIX and CONSIDER is listed under OTHER SEVERITY and counted, with a note on stderr. The file
ends with a "Not measured" section: personas with no findings file, what the seat put in
`not_measured` in `timing.json`, and the fixed limits below. A folder with no `findings-*.json`, or a
file that is not a list of finding objects, stops `merge` with exit 2. Page text and the seat's wording
are flattened to one line and stripped of backticks, `<` and brackets in `findings.md`;
`findings.json` keeps the raw values.

## Reading the result

- A probe finding is a measurement with its value; a judgment finding is a reading and carries
  may-be-mistaken. Prove either before acting on it, and send it to the session that owns the HTML
  report. This seat reports; it does not fix.
- Seen in the four scored runs: the first real Tab after `JR.focusStart()` sometimes lands on the frame
  element, not inside the report, and the seat presses a second one (the reviewer file now says so; that
  sentence was added after the scored runs); the
  six-screenshot cap per persona was exceeded or ran out in most runs, so some MUST-FIX findings have
  no screenshot or share one; three seats used `Edit` or `Read` on their own findings file. None changed
  a probe finding. The reflow probe passes an overflow contained in one of the report's own
  sideways-scrolling blocks (a table cut to "Reas" at 640 px); every seat found it by judgment. A merged
  entry shows the `Expected` of the first persona that saw it, so a 7:1 line can sit on a 4.5:1 finding.
- "Focus unmeasurable" means the page showed no ring on the known-good control, not that focus is fine.
- A "Persona ...: no findings file" note under "Not measured" means that persona never ran; a
  persona that ran and found nothing has a file holding `[]`. A mistyped `PAGE` loads the server's 404
  page and measures that: check `title` in the load state the sweep returns.
- What the tool cannot do (`merge` prints these lines under "Not measured"; `selftest` fails when this
  list and the script's differ):
  - Reduced motion and increased contrast cannot be emulated; only the high-contrast persona checks that the stylesheet has a prefers-contrast rule, and nothing checks for a reduced-motion rule.
  - Text zoom: the 640 px frame checks reflow, not text-only zoom to 200%.
  - A Jamf School HTML report: none exists to review.
  - Text over a gradient or image is measured against the nearest solid colour behind it, so a pass there is not proof.
  - SVG text is measured by its fill against the nearest CSS background, so a label over a chart shape is marked may-be-mistaken, and a gradient or url() fill is counted as skipped.
  - Text generated by ::before and ::after is not measured; only text nodes are.
  - Content inside frames in the report is not measured; the probes read the report's own document.
  - Focus indicators are checked for presence, not for colour contrast or thickness.
  - A control that takes focus above or below the page is not flagged; only the left and right edges are checked.
  - The reflow probe lists at most 10 elements past the page edge in one view.
