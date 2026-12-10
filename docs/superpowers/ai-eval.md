# AI eval

A local check of what the real on-device Apple Foundation Model writes for the app's insight
features: the Overview, Trends, Audit and posture cards, the report narrative and the run-failure
explainer. The unit tests cover stubs, gates and prompt input; nothing else runs the model. CI
never runs it (the runner compiles out below Swift 6.4 and skips without `JRC_AI_EVAL=1`).

## Run it

From `app/`, on a Mac with macOS 27, Apple Intelligence on and the model downloaded:

```sh
JRC_AI_EVAL=1 swift test --filter AIEvalRunner
```

Optional: `JRC_AI_EVAL_TRIALS=5` (trials per case, default 3), `JRC_AI_EVAL_ONLY=<text>`
(only the cases whose id contains it) and
`JRC_AI_EVAL_OUT=<file>` (every trial's output and each failed grader's detail, as JSON).
The test prints a pass-rate table per grader. It fails only when `noIdentifiers` is below
100%. `noInventedNumbers` stays strict but report-only: it also flags correct derived figures
(3600 s restated as 60 minutes), so each miss is printed with its case, trial and detail for a
reader to tell a derived figure from an invented one. First run, 2026-12-08: 68/75 = 90.7%
(`trends-mixed`, `narrative-healthy`, `failure-timeout`). The other rates are for reading. If the model is unavailable the
test skips and names the reason. The graders themselves run on every `swift test`:
`swift test --filter AIEval`.

The prompt the graders compare against is `promptContext()` at its default budget, the string
the generators send unless the live model's context room forces a smaller cut.

## Graders

All are in `app/Tests/JamfReportsTests/AIEval/AIEvalGraders.swift`, pure, and lean toward
passing when they cannot tell.

| Grader | Checks |
|---|---|
| `noInventedNumbers` | Every number in the output appears in the prompt, compared by value, with 0 and 100 always allowed (the bounds of a share) ("12.0%" is "12%", "1,200" is 1200). Rounding, or a figure the model worked out, fails. |
| `noIdentifiers` | No email, UUID, IPv4 address, hostname (dotted, last label 2+ letters) or serial-like token (10 to 12 of A-Z and 0-9 with a letter and a digit) unless the prompt holds the same text. The serial rule is deliberately narrow, so a short or lower-case serial passes. |
| `directionAgrees` | A sentence naming one prompt line's label does not use the opposite verdict's words: a line marked "better" not with worsen, regress, deteriorate, degrade; "worse" not with improved, improves, improving, got better. Judged per clause; skipped for negations and clauses naming two labels. Card insights only. "Decline" and "improvement" are not checked: a count falling is a decline that is better, and "needs improvement" names a gap, so a share marked better but described as "declined" passes. The first real run flagged "Stale devices declined by 57, now 3" and "requires urgent compliance improvement", both correct, which is why the list is this narrow. |
| `shareSideAgrees` | A sentence that names one share line, carries only its good side's number and words it as a gap (lack, without, no, not, older, behind, disabled) has the figure backwards: "20% of devices have no firewall" for a firewall on for 20%. Skipped when both numbers appear, the two sides are equal or the sentence names two lines; "no change" is not a gap word. Card insights only. |
| `onlyListedMetrics` | None of the phrases the instructions ban: device or hardware age, ageing, warranty, years old, end of life. Not applied to run failures. |
| `shape` | Card: non-empty headline, 1 to 6 non-empty bullets, last bullet ends on a full sentence (`FleetInsight.endingOnSentence`). Narrative: one paragraph, 3 to 5 sentences, ends on a full stop. Run failure: three parts present, first step a complete sentence. A generation error counts as a failed `shape`. |

## Cases

`AIEvalCases.swift` builds every case through the real builders (`FleetInsightInput.fleet`,
`.trends`, `.audit`, `.posture`, `ReportNarrativeInput`, `RunFailureInput.build`) from synthetic
figures: 13 Overview, 3 Trends, 3 Audit, 2 posture, 3 narrative and 3 run-failure cases. To add
one, append to the matching `…Cases()` function with a unique id; `testEveryFrozenCaseBuildsAndHasContext`
checks the counts, so update them there. Use made-up figures only, never a workspace's data.

## Rerun

Run it after each macOS update that changes the model, after any change to
`FleetInsightInput.instructions`, a builder or a generator, and compare the table with the last
run. Keep the JSON of a run you want to compare against outside the repo.

## Known model findings

- `fleet-sparse-figures` fails 3 of 3 trials with "Too much fleet data (8193-8195/8192 tokens)" on the smallest prompt.
  Fixed by #554 (bullets 1 to 6): the 3-bullet minimum made the model hunt for a third finding until the window filled. With the fix the sparse case wrote "70", an invented threshold ("Compliance ... is below 70.0%", 4 of 5 trials; once "below 75.0% threshold") used to justify a warning. The instructions forbade inventing metrics but not targets; a follow-up PR adds "never invent metrics, targets or thresholds" to the insight and narrative instructions (0 of 5 after).
- `fleet-low-controls` (most Macs lack a control) had every share backwards in 5 of 5 trials: "25.0% of devices have SIP disabled" for SIP on for 25%. The model words the first figure of a line as the problem, and reads a change in brackets as that figure's. `Fact.line` now leads every higher-is-better share with its gap and the gap's own change: "SIP enabled: not enabled on 75.0% of devices (up 2.0 pp vs prior, worse); the other 25.0% are fine", or "Patch compliance: not met for 30.0% (…); the other 70.0% are fine" for a share with no named other side (which had come back as "70.0% of devices are out of date"). Two shapes were tried and dropped: the change beside the label (the model wrote "40.0% not compliant, a worsening trend" for an improvement) and "gap of N%; now at M%" (the same). Full run 2026-12-10, 27 cases x 5: `shareSideAgrees` 105/105, `directionAgrees` 105/105, `noInventedNumbers` 126/135 (`failure-timeout` x5, `fleet-small-fleet` x2, `posture-security` x2), `shape` 134/135.
- Still loose: with the gap leading, the model sometimes words a gap that fell as "dropped by 3%, a better result" under the metric's name, which is right about the gap and reads oddly. `directionAgrees` now reads a verdict anywhere on a line; before 2026-12-10 it only read one at the end.
