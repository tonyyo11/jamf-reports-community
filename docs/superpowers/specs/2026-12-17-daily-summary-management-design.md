# Daily summary `management` object: Trends lines and alert keys (epic #421)

Date: 2026-12-17. Tree: `development` at 943e1e0f. Epic item: #421, "Management health follow-ups",
first line ("Daily summary `management` object ... Trends metrics and alert keys"). Earlier design:
`docs/superpowers/specs/2026-11-15-management-health-design.md`, section "Daily summary" and
Decision 9, which moved this work from 2.12 to 2.13. This spec builds that section. Where the two
disagree, this one wins and says why.

## Overview

The daily summary gains one optional object, `management`. It holds four `{met, of}` pairs and a
definition marker, all read from the Management Health calculator that the Health Audit card, the
workbook tab and the summary's three per-Mac counts already use:

```json
"management": {
  "basis": "1",
  "mdmProfileNotExpired": {"met": 644, "of": 652},
  "userApprovedMdm":      {"met": 648, "of": 652},
  "automatedEnrollment":  {"met": 560, "of": 652},
  "attested":             {"met": 569, "of": 585}
}
```

Trends gets four lines (share of Macs, 0 to 100). Alert rules get four keys. No collect, config key,
workbook tab or HTML section changes. A Jamf School, Protect-only or Security Cloud-only workspace
gets nothing, and the spec says why below.

## Premises checked

Marks: **proven** means a command was run and its output is quoted. **read** means the code or
document was read but not run. **open** means not checked. `swift test` was not run: another run
holds the test lock.

1. **One calculator already exists for these figures.** **read:**
   `Models/ManagementHealth.swift:188-221` builds every finding over managed Macs. The summary
   already calls it once per run through `ReportEngine.managementSummaryFigures`
   (`Engine/ReportEngine+ManagementSummary.swift:22-48`), via `ManagementReport.health`
   (`Engine/ManagementReport.swift:9-22`). That is the same entry the workbook uses.
   `finalizeEnvironmentSummary` calls it only when the environment has Jamf Pro
   (`Engine/ReportEngine+EnvironmentFinalize.swift:302-305`), and merges the result through
   `withEnvironment(management:)` (`Services/SummaryJSONParser.swift:361-411`).
2. **Three of the four pairs are inversions of a finding, and one is a finding.** **read:**
   - `mdmProfileNotExpired` is `evaluated - count` of `.profileExpired`
     (`ManagementHealth.swift:225-239`).
   - `userApprovedMdm` is `evaluated - count` of `.notUserApproved` (`:287-301`).
   - `automatedEnrollment` is `evaluated - count` of `.notEnrolledViaADE` (`:287-301`).
   - `attested` is `.attested` itself (`:303-323`). Its `of` leaves out
     `MDA_UNSUPPORTED_DUE_TO_HARDWARE` and Macs with no status.

   Each `Figure` exists only when at least one Mac reported the field (`guard !known.isEmpty`
   `:232`, `guard !reported.isEmpty` `:296`, `guard !judged.isEmpty` `:312`), so a written pair
   always has `of >= 1`.
3. **The four pairs are definition-stable: no config value moves them.** **read:**
   - `addProfile` reads `rule` and `warningDays` only for the three "expiring" buckets. "Expired" is
     `expiration < now` (`:234`).
   - `addFlags` and `addAttestation` take no threshold (`:287-323`).
   - The population is `!isBinaryMissing && !BinaryMissing.isUnmanaged(managedState)` (`:193-195`).
     Both parts read only the row itself (`Models/BinaryMissing.swift:37-47`, `:59-65`), not config.
   - `serverVersion`, `diskLevels` and the section facts feed other findings only.

   So the marker in Decision 2 guards against code changes, not config edits.
4. **`now` is the run's day.** **read:** `managementSummaryFigures` gets `now: day` from finalize
   (`ReportEngine+EnvironmentFinalize.swift:303-305`), and `CollectRouter.swift:623` passes the
   run's `day`. That is checklist class 14.
5. **The summary already holds `{met, of}` shares in one type.** **read:** `MobileSummary.Share`
   (`Models/MobileSummary.swift:7-17`; `pct` is nil when `of == 0`). It is used for
   `protectMatched` and the Protect "behind" pairs. `pctOneDecimal`
   (`Models/ProtectSummaryFigures.swift:43`) is what the matched shares chart and alert on
   (`Services/TrendStore.swift:502-503`, `Services/MetricAlertEvaluator.swift:152`).
6. **The comparison seam is `TrendStore.basisPoints`.** **read:**
   - `Services/TrendStore.swift:753-790` lists each metric's `(value, basis)`. Every metric not
     listed has one definition (`default: return nil`, `:782`).
   - `comparablePoints` (`:691-697`) feeds Trends and the AI trend input (`comparablePoints`, `:672-674`).
   - `definitionChangeDates` (`:705-712`) breaks the chart line.
   - Alerts compare through `MetricAlertEvaluator.sameBasis` (`:445-465`, `default: return true`),
     which the Overview issues block also calls (`Models/IssueRules.swift:329`).
   - Other comparers, checked with `rg -n "patchPctBasis|securityScoreBasis" app/Sources`: the
     period report (`Services/PeriodReportModel.swift:129-137`), the HTML glance
     (`Engine/HtmlReport+Glance.swift:46-52`), `FleetRollup` (`Services/FleetRollup.swift:115-122`)
     and `FleetInsight` (`Intelligence/FleetInsight.swift:219-232`). None of them reads a
     management figure, and this spec adds none to them (Non-Goals).
7. **The Overview issues block ignores alert keys outside its fixed list.** **read:**
   `IssueRules.resolve` walks `IssueFigure.allCases` and keeps only rules whose metric is that
   figure's (`Models/IssueRules.swift:258-273`, list at `:6-8`). So a rule on a new key gets no
   issues row and no new link or string.
8. **Issue 565's unmanaged scope does not change these figures.** **read, from the issue 565 branch
   (in flight, committed and clean at c425540a, not on `development`; built through its marker and
   history-comparer step):**
   - Its spec's Decision 2 defines "unmanaged" as `BinaryMissing.isUnmanaged`.
   - It records that Management Health "already leaves unmanaged Macs out and the scope does not
     change it", and lists Management Health as "Unchanged, by design".
   - It adds `RecordedFleetScope.swift` with exhaustive, no-default `scopeReach` switches over
     `TrendSeries.Metric` and `AlertMetric` (`Models/RecordedFleetScope.swift:144-190` on that
     branch). A new case in either enum does not compile until it has a `scopeReach` entry.
   - Its `MetricAlertEvaluator.sameBasis` checks `scopeComparable(metric.scopeReach, …)` before
     any per-metric case (`Services/MetricAlertEvaluator.swift:451` on that branch).
   - It changes `basisPoints` to return a `MetricBasis(scope:metric:)` pair. Its `read` closures
     keep their shape.

   Because the scope removes a subset of what `ManagementHealth` already removes, the managed
   population is the same with the switch on or off. The shapes may still move before 565 merges.
9. **School has no source for three of the pairs, and a different definition for the fourth.**
   **read:**
   - School writes its summary from `school-devices` (`Engine/ReportEngine+SchoolSummary.swift:5-15`).
     It never runs `managementSummaryFigures` (premise 1).
   - The School per-device scan holds `deviceEnrollType`, `totalCapacity` and `batteryLevel` only
     (`Models/SchoolDeviceDetail.swift:5-15`). It is weekly and runs in passes
     (`Models/SchoolDeviceHealth.swift:258-261`, "N of M devices scanned this round"), across Macs
     and mobile devices.
   - Whether School exposes MDM profile expiry, user approval or attestation at all: **open**.
     jamf-cli was not run, and the epic's School notes list none.
10. **Captured values.** **read:** the committed fixtures carry `userApprovedMdm` and
    `enrolledViaAutomatedDeviceEnrollment` both true and false (`computers-v4.json`), and
    `mdmProfileExpiration` on three rows of `computers-v4.json` and one of `computers-macos27.json`. The only `attestationStatus` captured is `PENDING`
    (`computers-macos27.json`). `SUCCESS` and `MDA_UNSUPPORTED_DUE_TO_HARDWARE` come from the 2.12
    design's tenant notes. A test of them uses those words without a captured row: **open** until
    one is captured.
11. **The existing per-Mac counts are filled one by one, and deployment groups whole.** **read:**
    `withEnvironment` replaces each measured count (`SummaryJSONParser.swift:405-410`) and each
    measured group (`:412-413`). `filling(from:)` carries each from the older day (`:486-493`). The
    range check covers counts and pairs in `environmentCounts` and `environmentFieldsAreConsistent`
    (`:854-905`).
12. **`freshSummaryIsBetter` never sees these fields; `filling` carries them.** **proven:**
    `rg -n "withEnvironment\(|managementSummaryFigures\(" app/Sources` printed only
    `ReportEngine+EnvironmentFinalize.swift:303` and `:310`, plus three `DemoData+Summaries.swift`
    lines. So the MDM build `buildSummaryFromCLI` (`Engine/ReportEngine.swift:803`) never holds a
    management figure. **read:** its one caller (`:542-553`) runs `freshSummaryIsBetter` and then
    `built.filling(from: existing)`. An upgrade line for `management` there could never fire. The
    same is true of the `protect*` lines already in `freshMeasuresNewEnvironmentField`
    (`:639-660`), which `withEnvironment` alone fills. `filling` is what keeps the morning's
    object through that rebuild, so `filling` must carry it (Decision 6).
13. **Issue 565 adds no caption or fill rule that reads `.none`.** **proven, on the 565 branch:**
    `rg -n "scopeReach" app/Sources` (excluding the model file) printed only
    `PeriodReportModel.swift:109,152,162-163`, `MetricAlertEvaluator.swift:444,451` and
    `TrendStore.swift:798,802`. There is no screen caption keyed on it. **read:** its `filling`
    (`SummaryJSONParser.swift:422-440` on that branch) withholds older Mac, mobile or security
    figures across a scope difference and fills whole-fleet aggregates. `management` is unscoped
    (premise 8), so it fills from `older` on either side, as an aggregate does.

## Goals

1. A Jamf Pro day's summary records the four pairs whenever the `computers` snapshot it reads
   judged them. A pair no Mac reported is absent.
2. Trends draws each pair as a share of Macs. A line breaks wherever the definition marker changes,
   so history never compares two definitions.
3. Four alert keys read the same values. A `drops_more_than` rule is skipped across a marker change.
4. The Health Audit card, the workbook tab and the summary give the same figure for the same
   snapshot, because one calculator makes all three.

## Non-Goals

- No new collect, source, config key or Data Sources switch. The figures come from the
  `computers` snapshot already collected.
- No Overview score card, no Overview issues row, no Present tile, no period-report row, no HTML
  report or workbook change, no security score factor.
- No backfill of earlier days. A day before this build has no object, and Trends shows a gap.
- The "expiring", "binary behind", supervised, MDM capable, battery and toggle findings are not
  stored. They move with config or with the fleet's newest version (2.12 design, "Daily summary").
- School figures: the epic's separate item "School in the daily summary and Trends" (Decision 5).
- A fix for the three existing per-Mac counts (Risks, item 5).

## Decisions

### Decision 1: shape and where it is computed

- **A (recommended).** One `ManagementSummary` struct, persisted as `management`. It holds four
  `MobileSummary.Share?` and `basis: String?`.
  - `ManagementSummaryFigures` gains `var management: ManagementSummary?`, filled in
    `managementSummaryFigures` from the same `health` value (`ReportEngine+ManagementSummary.swift:40-47`).
  - The nil guard at `:47` already compares the whole struct with an empty one, so a run that judged
    only the pairs still writes.
  - `ManagementSummary` is nil when all four pairs are nil.
- **B.** Four flat `Share?` fields beside `macsIdentityCertExpiringCount`. No marker can travel with
  them as one unit, and pairs from two days could be mixed during a fill.
- **C.** A second `ManagementHealth` build in the summary writer. This is checklist class 1 (one
  figure, two calculators). Rejected.

### Decision 2: the definition marker

The marker exists so that a later change to any rule behind a pair breaks the history there. Such
changes would include: reading `appleEnrollmentType` for automated enrollment on macOS 27, another
attestation status left out of `of`, or a changed population.

- **A (recommended). Write `basis` on the object now, as one constant, `ManagementSummary.definition = "1"`.**
  - Its doc comment names what it pins: the managed-Macs population from
    `ManagementHealth.swift:193-195`, the four source fields, and the attestation exclusion.
  - `basisPoints` gets one `read` case for the four metrics:
    `($0.management?.<pair>?.pctOneDecimal, $0.management?.basis)`.
  - `sameBasis` gets one case for the four keys:
    `current.management?.basis == prior.management?.basis`.
  - The next definition change edits the constant and a `definitionChangeReason` sentence, and
    nothing else, so the comparers cannot be forgotten.
  - The marker travels inside the object, so `withEnvironment` and `filling` never pair one day's
    marker with another day's figures.
  - A decoded `basis` is peer-written text (class 13). It is compared and never shown, and is read
    as nil when it is empty or longer than 64 characters, as `RecordedFleetScope` does on the 565
    branch.
- **B. No marker until a definition changes.** This follows the `patchPctBasis` and
  `osCurrentBasis` precedent, where nil means the first definition. It costs nothing now. But the
  change that needs it must also remember to add the `basisPoints` and `sameBasis` cases, which
  are a `default:` away from silent.
- **C. A marker per pair.** This allows one pair to change alone. That is four times the surface
  for a case no known change needs.

### Decision 3: issue 565 fleet scoping

The 565 rule is that scoped figures carry the `fleetScope` marker. The question is whether these
four are scoped figures.

- **A (recommended). They are not.** They take `ScopeReach.none` in both `scopeReach` switches on
  the 565 branch, with a one-line reason: Management Health already leaves out every Mac the scope
  leaves out (premise 8).
  - Under 565's `MetricBasis` the scope part is then `""` every day, and only `management.basis`
    decides comparability.
  - A test pins the claim: the same `computers` fixture, holding one unmanaged Mac, gives an equal
    `ManagementSummary` with `devices.exclude_unmanaged` on and off.
  - `managementSummaryFigures` reads the raw snapshot itself (premise 1). 565 keeps snapshots raw
    and scopes at read, so nothing in this path changes when 565 lands.
- **B. `.macs`.** Every flip of the setting would draw a "definition changed" marker on lines that
  did not change. Rejected.
- **C. Compute over `FleetScope`'s kept records.** This gives the same result through a second
  population path (class 1). Rejected.

### Decision 4: absent versus zero

The house rule is that a value is Optional until a source reports it.

| State | Stored | Trends | Alert | Detail value |
|---|---|---|---|---|
| Not a Jamf Pro day, no current `computers` snapshot, or none of the four judged | no `management` object (an earlier same-day object stands, Decision 6) | no point that day; metric not offered until a loaded day has it | never fires; existing "metric not present" log line | dash |
| A pair no managed Mac reported | that key absent | no point for that line | never fires | dash |
| `{met: 0, of: N}` | stored | 0% | can fire | 0% |
| `of == 0` in a file (hand edit or peer) | decodes, but `pct` is nil | no point | never fires | dash |

`numbersAreInRange` rejects a day with a negative count or `met > of`, as it does for
`protectMatched`. A day before this build is a gap, never 0. There is no backfill.

### Decision 5: what School gets

- **A (recommended). Nothing in this change, stated on the Trends offer:**
  - `managementMetricsOffered` is false on a School workspace.
  - The School summary writer never calls `managementSummaryFigures`.
  - School has no MDM profile expiry, user approval or attestation in what the app collects
    (premise 9).
  - The one candidate, `deviceEnrollType`, would count every platform, with a denominator that
    grows through each weekly scan round. That is a different definition, so it must not share
    `automatedEnrollment`'s key or Trends line. It belongs to the epic's "School in the daily
    summary and Trends" item, with its own key and its own round-coverage rule.
- **B.** Fill `automatedEnrollment` from `deviceEnrollType` on School days. This puts two
  definitions under one key, and a School workspace that adds Jamf Pro later would draw them as one
  line.

### Decision 6: fill and merge

- **A (recommended). Whole object.** In `withEnvironment`, a measured object replaces the day's
  object. In `filling(from:)`, it is `management ?? older.management`.
  - The four pairs come from one snapshot read, so a pair absent today is not reported today.
    Keeping yesterday's pair beside today's would mix two snapshots under one marker.
  - `freshSummaryIsBetter` is not changed (premise 12).
  - `forPresenting` keeps the object, which names no Mac, person or tenant.
    `DailySummaryPresentingTests` classifies it.
- **B. Per pair, like the per-Mac counts.** This mixes snapshots, as above.

### Decision 7: alert keys

- **A (recommended). Keep the 2.12 names:** `mdm_profile_not_expired_pct`,
  `user_approved_mdm_pct`, `automated_enrollment_pct`, `attested_pct`.
  - They match the unprefixed Mac keys (`filevault_pct`, `os_current_pct`).
  - Labels (English, webhook card): "MDM profile not expired", "User-approved MDM",
    "Automated Device Enrollment", "Attested".
  - Values are `pctOneDecimal`, and `isPercentage` is true (the default branch).
  - All three comparisons are accepted.
  - `trendMetric` maps each key to its line, so a `below`/`above` level draws on Trends
    (`AlertLevel.levels`).
- **B.** A `macs_` prefix to match the summary's flat `macs*Count` fields. None of the existing Mac
  alert keys has a prefix.

### Decision 8: Trends placement, polarity, offer

- **Heading. A (recommended):** a new list, `TrendSeries.Metric.managementMetrics`, with
  `isManagement`. The exhaustive `group` switch maps it to `.macs`, and `covers` is `.macs`.
  - There is no new heading string.
  - The grouped-Trends test that ties each list to its heading
    (`docs/superpowers/specs/2026-12-13-grouped-trends-design.md`, 1.2) gains the list.
  - **B:** a new "Management" heading. That is one more heading and one more string in seven
    languages, for four lines.
- **Polarity. A (recommended):**
  - `.higherIsBetter` for `mdmProfileNotExpired` and `userApprovedMdm`, both gaps in the calculator.
  - `.neutral` for `automatedEnrollment` and `attested`. The calculator marks both findings
    neutral (`ManagementHealth.swift:56`), because an organization may enroll by hand on purpose,
    and hardware or setup decides attestation.
  - **B:** all four `.higherIsBetter`. That colours a by-hand fleet as failing.
- **Offer.**
  - The four go into `availableMetrics` when
    `managementMetricsOffered = environmentProducts.has(.jamfPro) && !isSchoolWorkspace`.
  - `TrendStore.offersUncached` and `TrendMetricOffer.offered` treat `isManagement` like
    `isDeployment`: offered only where a loaded day (or the demo series) carries it.
  - `WorkspaceStore.isOffered` returns false for score cards.
  - `y` runs 0 to 100. The unit is `%`.
  - Colours reuse existing `ChartPalette` slots, never a status colour.
  - Raw values are the JSON keys, added to `init?(rawValue:)`.

### Decision 9: demo

- **A (recommended).** The Jamf Pro demo workspace gets four series that end on the Health Audit
  card's own figures.
  - `DemoData+Summaries` builds them with `endingOn(...)` over
    `DailySummary.withEnvironment(management:)`, fed by the same `ManagementHealth` as
    `DemoData.managementCard` (`Models/DemoData+Management.swift:93-99`). The newest point is
    therefore the card's number.
  - The School demo workspace gets none.
  - This gives class 20 its demo render of the Trends picker and a line.
- **B.** Not offered in demo, as the server-health and deployment lines are. This is smaller, but
  there is no demo render, and the owner cannot see the feature without a live server.

### Decision 10: order against issue 565

- **A (recommended).** Build after 565 merges into `development`. The `scopeReach` switches and
  `MetricBasis` exist only on that branch. Building first makes the 565 merge add four cases to two
  switches it is still changing.
- **B.** Build first and leave the `scopeReach` cases to the 565 merge.

## What each workspace gets

| Workspace | Summary | Trends | Alert keys |
|---|---|---|---|
| Jamf Pro (cloud or self-hosted) with Macs | `management` when the `computers` snapshot landed this run, or is within `max_cache_age_hours`, and judged a pair | four lines under Macs, once a loaded day has them; never score cards | four keys; absent never fires |
| Jamf Pro, mobile devices only | no object (no `computers` rows) | not offered (no day carries them) | never fire |
| Jamf School (with or without Protect) | no object (finalize gates on Jamf Pro; Decision 5) | not offered (`managementMetricsOffered` false; `schoolMetrics` unchanged) | never fire |
| Protect-only | no object | not offered (no Jamf Pro) | never fire |
| Security Cloud-only | no object | not offered | never fire |
| Demo, Jamf Pro workspace | demo series ending on the card (Decision 9) | four lines | not evaluated: alerts run only after a collect (`docs/wiki/05b-Automation-Trust.md`, "Only on runs that collect"), and demo runs none (read) |
| Demo, School workspace | none | none | none |

## Testing

All tests are XCTest under `app/Tests/JamfReportsTests/`. None runs jamf-cli. Fixtures are the
committed `computers` captures. Each test must fail if the code under it returned nothing.

1. **`ManagementSummaryTests` (new).**
   - Over `computers-v4.json`, with a fixed `now`, each pair equals the calculator's own figure:
     `met = evaluated - count` for the three inverted findings, and `.attested` as it is. The
     expected numbers are counted by hand from the fixture's managed rows and written into the
     test, never read back from `ManagementHealth`.
   - A field no row reports gives no pair.
   - No pair gives no object.
   - `basis == ManagementSummary.definition`.
   - `computers-v4.json` has no `attestationStatus`, so it writes no `attested` pair.
     `computers-macos27.json` has one `PENDING` row, which is a captured `attested` of `{0, 1}`.
   - `SUCCESS` and `MDA_UNSUPPORTED_DUE_TO_HARDWARE` (left out of `of`) are tested on hand-built
     records. The test marks them as words from the 2.12 notes, not captured rows (premise 10).
2. **Summary round trip and range.**
   - Encode and decode keep the object.
   - `met > of`, a negative count and an over-long `basis` are each refused or read as nil, as
     Decision 2 says.
   - `of == 0` decodes and gives no point.
   - `DailySummaryPresentingTests` lists the new field as kept.
3. **Merge.**
   - `withEnvironment` replaces the whole object.
   - `filling(from:)` carries the older object when today has none, and never mixes pairs.
4. **Trends.**
   - The four values are read through `environmentValue`.
   - `comparablePoints` stops at a day whose `basis` differs.
   - `definitionChangeDates` marks it.
   - Offered on a Jamf Pro history that carries the object; not on School, Protect-only or an
     empty history; never a score card.
   - The grouped-Trends list-to-heading test includes `managementMetrics`.
5. **Alerts** (in the style of `DeploymentAlertMetricTests`).
   - Raw values, `value(in:)`, absent gives nil.
   - `drops_more_than` is skipped across a `basis` change and fires on an equal one.
   - Under 565, `sameBasis` checks the scope first; the four keys return `.none`, so a day pair
     with different `fleetScope` markers and equal `management.basis` still fires, and only
     `management.basis` decides.
   - `trendMetric` maps each key.
   - Config Doctor accepts the four keys.
6. **565 parity** (after 565): the same fixture with one unmanaged Mac, with the setting on and
   off, gives equal `ManagementSummary` values. Both `scopeReach` switches return `.none` for the
   four.
7. **Demo:** the newest demo point of each line equals the demo card's figure.
7a. **Card and summary parity (Risk 2):** over `computers-v4.json`, `ManagementHealth` built
    from the merged `DeviceInventorySnapshot.devices` (the card's path) and from the raw rows
    (the summary's path) gives the same four pairs.
8. **Localization:** `sync-strings.zsh --prune-stale`, seven languages, `LocalizationCatalogTests`
   green. Alert labels are not in the catalog.
9. **Gates before PR:** `swift build --build-tests`, then the full suite (the `tip-test` skill),
   `class-sweep --changed`, `verify` on the fixtures, and `render-previews` of the Trends picker and
   one line in dark demo mode at `PageScaffold.minSupportedWidth`. The commit body is marked
   `DRAFT — needs visual verification`.

## Detailed Implementation Plan

Paths are under `app/Sources/JamfReports/` unless they start at the repo root.

1. **Model.** In `Engine/ReportEngine+ManagementSummary.swift`, add `struct ManagementSummary:
   Codable, Equatable, Sendable`. It has four `MobileSummary.Share?`, `basis: String?`, the
   `definition` constant, `isConsistent`, `counts`, and a decoder that bounds `basis`. Add
   `var management: ManagementSummary?` to `ManagementSummaryFigures`, and fill it in
   `managementSummaryFigures` from `health.figures`. Update the doc comment at `:16-21`.
2. **Summary field.** In `Services/SummaryJSONParser.swift`:
   - add the `management` coding key (`:82`) and the stored property (`:226-230`);
   - add it to `init`, the decoder, `encodeIfPresent` and `withEnvironment` (whole object, `:405`);
   - add it to `filling` (`:486-493`), `environmentCounts` (`:854-880`) and
     `environmentFieldsAreConsistent` (`:883-905`).
3. **Trends metrics.** In `Models/Models.swift`:
   - add the four cases (`:1114-1162`) and `managementMetrics` with `isManagement` (`:1206-1208`);
   - add them to `group` → `.macs` (`:1238`), `covers` → `.macs` (`:1267`), `rawValue`,
     `init?(rawValue:)` (`:1339-1351`), `displayLabel` (`L`), `polarity` (`:1452`), `minY` and
     `maxY`.
   - In the same step, add them to 565's `TrendSeries.Metric` `scopeReach` switch in
     `Models/RecordedFleetScope.swift`, returning `.none` with one comment (Decision 3). The
     switch has no default, so the cases do not compile without it.
4. **Trends reads.** In `Services/TrendStore.swift`, add the cases to:
   - `value` (`:477-484`) and `environmentValue` (`:488-519`), with `pctOneDecimal`;
   - `share` (`:540-552`), so the point carries its counts;
   - `offersUncached` (`:576-579`) and `basisPoints` (`:753-790`), one `read` case.
5. **Offer and gates.** `Views/TrendsHeroModel.swift:400` (`definitionCaption`) gets no entry:
   that branch is for `isDeployment`'s levels note. The four management lines take the generic
   branch below it, a dashed line with `definitionChangeReason`, which the marker feeds. This is
   a decision, not an omission.
   - `Services/WorkspaceStore.swift`: `managementMetricsOffered`, `availableMetrics` (`:288-300`),
     and `isOffered` returning false for score cards (`:351`).
   - `Models/TrendMetricOffer.swift:17-19`.
   - `Models/OverviewLayout.swift`: `dataRequirement` (`:350-362`, one new `L` sentence) and
     `isOffered` (`:385`).
   - `Views/OverviewView+Detail.swift`: the detail footer (`:360-375`, one new `L` sentence naming
     Health Audit) and the switch at `:505`.
   - `Engine/ChartPalette.swift:140-150`: existing slots.
6. **Alert keys.** In `Services/MetricAlertEvaluator.swift`, add the four cases with their raw
   values and labels, and add them to `value(in:)`, `trendMetric` and `sameBasis` (`:445-465`).
   In the same step, add them to 565's `AlertMetric` `scopeReach` switch in
   `Models/RecordedFleetScope.swift`, returning `.none` (no default there either).
7. **Demo.** In `Models/DemoData+Summaries.swift`, add four series built with `endingOn` over a
   summary carrying the demo `ManagementHealth`'s object, merged where `protectTrends` is, for the
   Jamf Pro demo workspace only. Expose the demo `ManagementHealth` from
   `Models/DemoData+Management.swift` so the card and the series share it.
8. **Docs and catalog.**
   - `config.example.yaml`: the alert key list comment (around `:395-407`) gains a "Management
     health (a Jamf Pro workspace)" group. No new config key.
   - `docs/wiki/05b-Automation-Trust.md`: recount the keys and add a table row. The page says 37
     keys (19 percentages, 18 counts), but `AlertMetric` already has 38 (19 and 19). After this
     change it has 42 (23 and 19). See Risks 7.
   - `docs/architecture/app-architecture.md`: the daily summary fields section gains one paragraph.
   - `CHANGELOG.md` Unreleased: one Added bullet (Trends lines and alert keys from the daily
     summary). There is no Changed bullet: no workbook or HTML layout changes.
   - `app/Localization/Localizable.xcstrings`: six strings (four labels, the requirement and the
     footer) in all seven languages.
9. **Tests:** the files in Testing, plus `DailySummaryPresentingTests`.
10. **Epic:** tick the #421 line with the SHA once the code is pushed, and add the Found item below
    to #421.

## Size and overlap

**Size: M.** About fifteen source files, almost all enum cases that follow the deployment-metrics
pattern. One small model. One demo series block. Six catalog strings. Eight test areas.

**Overlap with in-flight work (issue 565, unmanaged exclusion):**

| 565 touches | This change | Conflict |
|---|---|---|
| `SummaryJSONParser` | field, decode, fill, range | additive lines in the same lists (`environmentCounts`, `filling`, coding keys) |
| `TrendStore` | `basisPoints` read case, values, offer | 565 rewrites `basisPoints`' return type; this adds one `read` case, which has the same shape on both sides |
| `RecordedFleetScope` (new in 565) | four cases in two switches | exists only on 565; steps 3 and 6 add them, so this builds after 565 (Decision 10) |
| `SummaryJSONParser.filling` (565 makes it scope-aware) | `management ?? older.management`, taken from `older`, not from a scope-gated `older*` | one argument line; must use the ungated `older` (premise 13) |
| `CHANGELOG`, `config.example.yaml`, `Localizable.xcstrings` | one bullet, one comment block, six strings | union merges (`changelog-union`, `sync-strings`) |
| `ReportEngine`, `ChartRenderer`, `DeviceInventoryService`, `FleetDeviceStore`, `OverviewView`, `ConfigView` | not touched | none |

`MetricAlertEvaluator` and `Models.swift` are touched by both, as additive cases. 565 also edits
`MetricAlertEvaluator` (six lines).

## Risks

1. **A rule changes without the constant.** A later edit to `addProfile`, `addFlags`,
   `addAttestation` or the managed filter that moves a pair, without bumping
   `ManagementSummary.definition`, compares two definitions. Mitigation: the constant's doc comment
   names those four symbols. A `ManagementHealth` doc line points back at the constant.
2. **Card and summary read different record sets.** The Audit card builds `ManagementHealth` over
   `DeviceInventorySnapshot.devices` (`Models/ManagementCard.swift:213-220`). The summary and
   workbook build it over raw `computers` rows (`ManagementReport.swift:15-20`). Management facts
   come only from `recordFromComputer`, so the figures should agree. If merged records ever disagree
   and nil a fact, the card's `of` could be smaller than the summary's. Testing 7a pins parity on
   `computers-v4.json`; other merges stay **open**.
3. **Attestation statuses.** Only `PENDING` is captured. If Jamf adds an "unsupported" variant, it
   counts in `of` until the exclusion and the constant change together.
4. **Issue 565 shapes move.** Premise 8 is read from the committed 565 branch, which is built
   through its history-comparer step only; its summary step is not written yet. Steps 3 and 6 and
   the parity test are written against whatever 565 merges.
5. **Found, not fixed (class 2 or 6 adjacent):** `macsIdentityCertExpiringCount` and
   `macsLowDiskCount` are persisted with no basis, although they move with
   `thresholds.cert_warning_days` and the disk levels (`ReportEngine+ManagementSummary.swift:36-46`).
   That breaks the 2.12 rule of storing only definition-stable figures. No Trends line or alert key
   reads them today, so nothing compares them yet. Log this to #421 before either gains a reader.
6. **Polarity on a share.** Every existing `.neutral` Trends metric is a count. `TrendChange`
   already builds neutral changes (`Models/TrendChange.swift:93`), so a neutral share should colour
   no direction. How the Trends hero and the AI input word a neutral percentage change is **open**
   until rendered.
7. **Found, not fixed:** the wiki's alert key count is already stale: it says 37, but there are 38
   (premise checked by counting `AlertMetric` cases in `Services/MetricAlertEvaluator.swift:9-50`).
   Step 8 recounts.
8. **Picker length.** Four more pills under Macs, where 14 plus one per agent already sit. Check the
   render at `PageScaffold.minSupportedWidth` and in the seven-language layout test.

## Review resolution

The plan review of 2026-12-17 (tree 943e1e0f, issue 565 read at c425540a) found one MUST-FIX and
two SHOULD-FIX items. Changed:

- **MUST-FIX, steps 3, 6 and 7.** 565's two `scopeReach` switches have no default, so the new
  `TrendSeries.Metric` and `AlertMetric` cases do not compile without them. Step 7 is folded into
  steps 3 and 6, and the later steps are renumbered. Premise 8 now says the 565 branch is
  committed and clean (checked: the issue 565 branch's `git status` printed nothing; head c425540a), and cites
  the switches and the scope-first `sameBasis`; Risk 4 and the overlap table follow.
- **SHOULD-FIX, Decision 2 / step 6.** The alert tests gain the case that, under 565's
  scope-first `sameBasis` (checked at `Services/MetricAlertEvaluator.swift:451` on the branch),
  only `management.basis` decides for the four keys.
- **SHOULD-FIX, step 5.** Step 5 now states that `TrendsHeroModel.definitionCaption`
  (`Views/TrendsHeroModel.swift:400`, the `isDeployment` note) needs no management entry, since
  the generic dashed-line branch with `definitionChangeReason` covers them.
- **CONSIDER, Risk 2.** Added Testing 7a, a card-versus-summary parity test on
  `computers-v4.json`.
