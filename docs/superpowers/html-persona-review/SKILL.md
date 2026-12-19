---
name: html-persona-review
description: Open the HTML report built from the committed fixtures in the in-app browser and review it as four personas with measured probes (contrast, target size, reflow, focus, headings, names). Advisory; reports MUST-FIX / SHOULD-FIX / CONSIDER. Use before an RC or after a change to the HTML report's CSS, layout or scripts. Not a gate.
---

<!-- Lives under docs/superpowers/ while new files under .claude/ are not allowed. When that lifts,
move this folder to .claude/skills/html-persona-review/ and the reviewer file to .claude/agents/. -->

Design and what was checked: `docs/superpowers/specs/2026-12-19-html-persona-review-design.md`.
Fixture or demo reports only, never a real tenant's: screenshots and page text go to the model
through the session's own login. Advisory: nothing here gates, hooks or runs in CI.

The seat (`html-persona-reviewer.md`) has no shell and owns one browser tab, so one run at a time,
and never inside `wave-review`. You, the controller, run the steps that need a shell.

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
persona_review.py seed --report "<report path>" --out app/.build/persona-review/seeded \
  --manifest <a folder outside the repo and outside the serve folder>/manifest.json
persona_review.py stage --serve app/.build/persona-review/serve "<report path>=report" \
  app/.build/persona-review/seeded/copy-1.html=copy-1 app/.build/persona-review/seeded/copy-2.html=copy-2
```

`seed` writes two copies with eight injected defects each and a manifest the seat never sees.
Run the seat twice on each copy, then:

```
persona_review.py score --manifest <manifest> --baseline docs/superpowers/html-persona-review/baseline.json \
  --page copy-1.html <run dir 1> <run dir 2>
```

It prints found, missed, false alarms, wrong-view and severity mismatches per run, a per-seed
table, and the overlap of the two runs' finding keys. `baseline.json` holds the findings the probes
make on the unseeded report, adjudicated once; re-adjudicate it after any change to the report's
CSS or layout. `persona_review.py selftest` checks the scorer itself.

The trust bar was set before the first run: per run at least 7 of the copy's 8 seeds found (14 of 16 over both copies), at most 3 false
alarms, key overlap of two runs at least 0.85. Sixteen seeds support no per-probe claim.

## 4. Run it

Start a general-purpose Sonnet agent whose prompt is the body of `html-persona-reviewer.md` (below
the comment) plus `PAGE=report.html`, `RUN_DIR=<an empty folder outside the repo>` and the persona
list. When it finishes:

```
persona_review.py merge <RUN_DIR> --title "<what was reviewed>"
```

`merge` writes `findings.md` next to the per-persona files: one entry per (page, probe, element),
the most serious first, with the personas and views that saw it.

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
- What the tool cannot do: reduced motion and increased contrast cannot be emulated, 200% zoom is a
  640 px frame (reflow only, not text-only zoom), and there is no School HTML report to review.
