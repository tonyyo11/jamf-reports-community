# Active Macs: count the Macs in contact, not every Mac that is not stale

*   **Status:** Draft 2026-12-17, mini-spec for the owner. Every decision is a recommendation;
    nothing is decided until he says so.
*   **Epic:** #421, "Active Macs counts Macs it cannot age" (Surfacing data the app already
    holds).
*   **Target:** 3.0 (the stale ages this builds on are still in `Unreleased`).
*   **Base:** development tip 943e1e0f. Paths are repo-relative; line numbers are from that tip.
*   **Evidence tags:** **proven** (run here, output named), **read** (code or file read, not
    run), **open** (not checked). Nothing was built, tested or rendered for this spec, and
    jamf-cli was not run; live shapes come from the epic text.

--------------------------------------------------------------------------------

## Overview

The Overview's Active card is `DailySummary.activeDeviceCount`, `max(totalDevices - staleCount, 0)`
(`app/Sources/JamfReports/Models/Models.swift:1608-1611`). "Not stale" is not "in contact": a
Mac with no counted date, a date in the future, or (under a `contact` basis) no Jamf binary is
not stale, so it lands in Active although nothing shows it was seen. The epic's evidence: on a test
workspace the tile read 5 while 3 of those Macs had no date or a date decades ahead. The Devices
list the card opens (`ageBand(overDays: -1, upToDays: staleDays)`,
`app/Sources/JamfReports/Views/OverviewView+Detail.swift:463-466`) leaves them out and explains
the gap in a sentence (`app/Sources/JamfReports/Views/DeviceListText.swift:415-425`). That
sentence describes the bug rather than fixing it.

The subtraction also crosses two sources: `totalDevices` is the security report's
`total_devices` (`app/Sources/JamfReports/Engine/ReportEngine.swift:888`, with an
inventory-summary fallback at `:919-923`), and `staleCount` is counted over the device-compliance
rows (`:968-990`).

The fix: one per-Mac verdict, "active", next to `StaleRule.isStale`. A Mac is active when its stale age is a
day count from 0 through `stale_device_days` and it is not a binary-missing Mac. The daily
summary counts it from the device-compliance rows it already ages, through `StaleAgeCounts`,
which gains three counts beside its stale buckets, so it answers the verdict at any threshold
without moving a stale figure. The card, Trends,
the workbook's two active figures, the `checked_in` score factor and the Devices link all read
that verdict. Macs the verdict cannot age are counted, never hidden: the card's sub-line names
them. History keeps its old figures with a definition marker, and Trends draws the change once.

## Premises checked

| # | Premise | Tag | How |
|---|---|---|---|
| P1 | The card is `totalDevices - staleCount`, clamped at 0, nil when `staleCount` is nil. | read | `Models.swift:1603-1611`; `TrendStore.swift:459-462` reads it for every chart. |
| P2 | `totalDevices` comes from the security report's summary section; `staleCount` from device-compliance rows. | read | `ReportEngine.swift:879-889`, `:919-923`, `:968-990`. |
| P3 | Whether the security report and device-compliance cover the same Macs on a live server. | open | Not run. The captured fixtures agree (security `total_devices` 101 in all three files; device-compliance 101 rows): **proven** by a python count over `app/Tests/JamfReportsTests/Fixtures/jamf-cli-data/{security,device-compliance}`. One fixture does not show the live servers agree. Once Active stops subtracting, the mismatch only affects the stale share (Non-Goal). |
| P4 | The committed device-compliance fixture cannot show the defect: every row has a day count over 30. | proven | Same python tally: `Counter({'>30': 101})`. Tests need their own rows. |
| P5 | `StaleAgeCounts` folds a future date into bucket 0 and keeps no Mac with no counted date and no flag, so recorded history cannot answer the new figure. | read | `StaleAgeCounts.swift:92` (`max(count, 0)`), `:95-96` (`nil` age, unflagged: dropped). |
| P6 | A future age stays negative in the rule. | read | `StaleRule.wholeDays` is negative for a future date (`StaleRule.swift:131-135`); `age(of:)` does not clamp (`:138-165`). |
| P7 | The Devices list gives a binary-missing Mac no age and leaves a future Mac's age negative, so `ageBand(-1, days)` already matches the new verdict. | read | `FleetDeviceStore.swift:819` (nil for binary missing); `FleetDeviceStore.judged` (`:774-779`) drops the clamped day count when the record has the date, so the date's unclamped age is used; `DeviceQuery.swift:142-147`. |
| P8 | Under any basis that lists `check_in`, a binary-missing Mac is never active: it never checked in, so its check-in age is `never` (a source that dates every Mac) or unknown. Under `contact` alone it can have a recent age. | read | `BinaryMissing.swift:25-34`, `:58-64`; `StaleRule.swift:142-149`, `:156-161`. |
| P9 | What jamf-cli emits in `days_since_contact` for a Mac whose last contact is in the future, or that has none (absent, null, negative or 0). | open | Not run. The epic's "decades ahead" was seen through the `computers` dates, which reach the list. Decision 4 is correct for a negative or absent count. A 0 is left as today, and Q6 asks for one NFR row to settle it. |
| P10 | `staleAges`, `staleRule` and `staleSource` are unreleased, so changing their shape costs only days written by development builds. | read | `CHANGELOG.md:36`, under `## [Unreleased]` (`:8`); last tag v2.12.0. |
| P11 | The once-per-workspace stale backfill measures every pre-stale-ages day from its snapshot, with the current measuring code. | read | `ReportEngine+StaleBackfill.swift:73-103` (filter `staleRule == nil`), via `TrendStore.measureStaleDays`. |
| P12 | Measured ages are cached per Mac in Application Support, keyed by snapshot, computers file and basis, with no version. | read | `TrendStore+StaleRecount.swift:270-303` (`StaleAgesStore`, `key`). |
| P13 | Trends, the card delta and the chart break all follow `basisPoints`: a basis change stops comparisons and draws one marker. | read | `TrendStore.swift:695-724` (`currentPoints`, `definitionChangeDates`, `definitionChangeReason`), `:769`. |
| P14 | Active is not offered on Jamf School or Protect-only workspaces. | read | `WorkspaceStore.swift:287-299` (`availableMetrics`); `Models.swift:1183-1186` (`schoolMetrics` has no `.activeDevices`). |
| P15 | A Security Cloud-only workspace has no device-compliance, so if the card is shown it has no value ("Not reported by this profile"). Whether the Overview offers it there is not traced. | open (offer) / read (no value) | The Trends list gates only Protect-only (`WorkspaceStore.swift:291-294`). The Overview gates cards through `isOffered(_:in:)` by composition (`WorkspaceStore.swift:341-355`, `metric.isOffered(under:in:)`), not followed here. No value: `ScoreCardFigures.swift:104`. |
| P16 | The demo fleet has no Mac without a usable date: 524 Macs, 26 stale, 498 active. | read | `DemoData.swift:124-129`, `DemoData+Security.swift:26-30`; no undated or binary-missing demo Mac found (`rg -i "binary|neverInventor" app/Sources/JamfReports/Models/DemoData*.swift`). |
| P18 | On the issue 565 branch (committed, c425540a) `basisPoints` returns `MetricBasis(scope:metric:)`. For `.stale` and `.activeDevices` the `metric` part is the stale rule key, which `definitionChangeReason` parses back through `RecordedStaleRule(key:)` (the struct's comment: "Never one joined string"), and a nil key is back-filled by `withUnknownRulesFilled`. `.activeDevices` has scope reach `.macs`, and the scope is compared first. 565's `resolvingStale` never measures a day whose `fleetScope` is set again from a snapshot; that day's own ages answer a new threshold. Its summary step, the kept rows in front of `StaleAgeCounts.measure`, is not written yet. | read | Issue 565 branch at c425540a: `Services/TrendStore.swift:759-830` (`MetricBasis`, `basisPoints`, `withUnknownRulesFilled`), `:722-745` (`definitionChangeReason`); `Models/RecordedFleetScope.swift:110-113` (the scope is "compared beside, never joined into" the metric basis), `:149`; `Services/TrendStore+StaleRecount.swift:61-63`; `Engine/ReportEngine.swift:966-995` unchanged in that block. |
| P17 | The `checked_in` score factor counts a Mac with no age but `stale == false`, and a future Mac, as checked in. | read | `SecurityScoreInputs.swift:154-160`. |
| P19 | The Security Score's basis is `id=weight` per factor only (`checked_in=5` at the default weight), so changing what the factor counts changes no basis: the score would step with no marker, Trends would compare across the step, and a `security_score drops_more_than` alert could fire on it. Every comparer is string equality on `securityScoreBasis`. The one parser, `labels(inBasis:)`, looks the id up with `Kind(rawValue:)` and drops an unknown word, and the score note blames Config › Scoring for any basis change. | read | `Models/SecurityScoreFactor.swift:11`, `:55`, `:115-120` (`basis`), `:125-139` (`labels`); `Services/MetricAlertEvaluator.swift:451`; `Services/TrendStore.swift:617-631`, `:758`; `Services/FleetRollup.swift:120-122`; `Services/PeriodReportModel.swift:134`; `Engine/HtmlReport+Glance.swift:46`; `Intelligence/FleetInsight.swift:232`. |
| P20 | 565's spec puts active devices and the stale ages on the kept device-compliance rows, and the Mac total on `FleetScope.keptMacTotal` (the security total less the left-out Macs), the one Mac denominator. Its workbook step changes the Active Devices sheet's "Managed" and "Unmanaged" rows (`Engine/CoreDashboard.swift:1692`, `:1707-1708`); that step is not committed at c425540a. | read | 565 spec, Decision 4, Decision 6, Design 3 ("Figures, one table"), plan step 5; `git diff 943e1e0f..c425540a` lists no `CoreDashboard.swift` change. |

## Goals

1. One verdict for "active", used by the summary, the card, Trends, the workbook and the Devices
   link.
2. Count Active from the rows that are aged, so `active + stale + unaged` equals the rows
   `StaleAgeCounts.measure` is given (565's kept rows, once its summary step lands), with no
   cross-source subtraction.
3. Keep history honest. An old day keeps its figure, marked with its definition. Trends draws
   the change once and says what changed. No day reads as "0 unaged" when it never recorded that.
4. Macs the verdict cannot age are counted and shown on the card, not dropped.
5. Leave `staleCount` and every stale figure unchanged, by construction: the stale buckets and
   `count(atDays:)` are not edited (Decision 3).

## Non-Goals

-   Changing `staleCount`, the stale share, or which Macs are stale. The Overview's stale card
    still counts binary-missing Macs, and the Devices sentence for `.staleMacs` stays.
-   The stale share's denominator (`staleShare`, `stabilityIndex`, `IssueRules`). It still divides by
    `totalDevices` (P3). That is class 12 on its own figure, and it goes to #421 as its own line.
-   The last-seen buckets, School and mobile ages, which clamp a future date to 0. These are named
    in the sweep, not fixed. They describe "last seen", not "active", and changing them is
    another summary format change.
-   Excluding unmanaged Macs (#565). This design leaves a seam for it (Decision 7).
-   No new config key. `thresholds.stale_device_days` and `stale_basis` stay the inputs.

## Decisions

### Decision 1: what the card counts

-   **A. Count Active directly.** Active is the number of Macs whose stale age is a day count in
    0 through `stale_device_days` and that are not binary-missing. Macs with no usable date go
    on the card's sub-line.
-   **B. Keep `total - stale` and show the undated Macs beside it.** "5 active (3 with no
    date)".

**Recommendation: A.** B is a caption on a wrong number. The Devices list still disagrees with
the card, and the subtraction still crosses two sources. A makes the card and the list count
the same verdict, and it drops the cross-source subtraction.

### Decision 2: where the one calculator lives

-   **A. On `StaleRule`, beside `isStale(_:binaryMissing:now:)`**
    (`StaleRule.swift:174-176`). The pure verdict is `isActive(_ age: StaleAge?) -> Bool`
    (`.days(d)` with `0...days ~= d`). The per-Mac form is `isActive(_:binaryMissing:now:)`.
    `StaleAgeCounts` answers the same verdict for a whole day at any threshold.
-   **B. A new `ActiveRule` type.**

**Recommendation: A.** It is the rule that already defines stale, and a reader finds both
verdicts in one place. Every site below calls one of the two forms. A parity test pins that
`StaleAgeCounts.active(atDays:)` equals the per-Mac count, and that `ageBand(-1, days)` matches
the same Macs.

### Decision 3: what `StaleAgeCounts` records

The day's ages must answer Active at any threshold, so a changed `stale_device_days` still
recounts it (`TrendStore.resolvingStale`). Today's buckets cannot (P5). The stale buckets stay as
they are: `days`, `older`, `flagged` and `total` keep their meaning and their values, and every
Mac lands in the bucket it lands in today. Three Optional fields go beside them. Two are
overlays, counts of Macs already in `days` that are not active; the third is new.

| Field | Holds | Absent means |
|---|---|---|
| `future: Int?` | Overlay. Macs with a negative age (a counted date ahead of the measuring instant). They stay in `days["0"]`, where the initializer folds them today (P5); `future` says how many of that bucket they are. Not stale, not active. | Ages from before this change. Active cannot be answered from them. |
| `binaryMissing: [String: Int]?` | Overlay. Binary-missing Macs with an age from 0 through `maxDays`, by the same day keys as `days`; each is also counted in that `days` bucket. A future binary-missing Mac is counted in `future` only, so no Mac is subtracted twice. Only non-empty under a basis without `check_in` (P8): under any other basis such a Mac is `never` and sits in `older` as today. | Same. |
| `undated: Int?` | New. Macs with no counted date and no stale flag, which the initializer drops today. Not stale, not active. | Same. |

-   `count(atDays:)` (stale) is not edited. It reads `days`, `older` and `flagged` only, so
    `staleCount` and every recounted stale figure are the numbers today's code gives, row for
    row.
-   `active(atDays: t)` is `sum(days 0...t) - future - sum(binaryMissing 0...t)`. It is nil when
    any of the three fields is absent, when `t` is outside 0 through `maxDays`, or when an overlay
    is larger than the bucket it is part of (`future + binaryMissing["0"] > days["0"]`, or `binaryMissing[k] > days[k]`):
    a damaged day reads nil, never a clamped figure.
-   `unaged(atDays: t)` is `future + undated + sum(binaryMissing 0...t)`, nil on the same terms. A
    binary-missing Mac older than `t` is stale, as today.
-   So `active + count + unaged` equals the Macs `measure` was given (`total + undated`).
-   The give-back check in `recountingStale` (`Services/SummaryJSONParser.swift:263-269`)
    compares `count(atDays:)` with the recorded count. It reads only the unchanged buckets, so a
    day whose overlays are absent, damaged or cleared still recounts its stale figure.
-   `measure` always sets the three fields, `0` and `{}` when no Mac falls in them, and the
    encoder writes every field that is set. Every Mac day therefore carries all three keys, and
    an absent key only ever means "not recorded". A test pins the encoded keys for a fleet with
    no unaged Mac.
-   `counts` (the summary range check, `SummaryJSONParser.swift:844`) includes the new values.
-   The decoder keeps "never throws". A new field that is absent or damaged decodes as nil, not
    0 (absent is not zero).
-   `init(lastSeen:)` (mobile and School devices) clamps and cannot tell a future date. It leaves
    all three fields nil and the encoder writes none of them; Active is not offered there (P14).

**Recommendation:** as tabled. Options considered:

-   Moving future and binary-missing Macs out of `days` into buckets of their own. Rejected: the
    stale count would then depend on fields that can be absent, damaged or cleared, the give-back
    check would refuse the recount on such a day, and `count(atDays:)` would need editing.
-   Storing an `activeCount` integer on the summary. Rejected: a changed threshold could not
    recount it.

Against issue 565 (P18): the buckets count only the rows `measure` is given. 565's summary step,
not yet written, filters the kept rows in front of `measure` in the same block
(`Engine/ReportEngine.swift:966-990`), so the new counts follow its scope with no change here,
and its `fleetScope` marker already separates the two populations. A scoped day is never
measured again from a snapshot, which holds every Mac; it keeps the buckets it recorded, and
those answer a new threshold (565's `TrendStore+StaleRecount.swift` header and its guard at
`:63`).

### Decision 4: what jamf-cli sends (P9)

Four feeders age device-compliance rows:

-   the summary (`ReportEngine.swift:968-990`),
-   the recount and backfill (`TrendStore.measureStaleDays`),
-   the workbook (`CoreDashboard.computerDates(for:)`, `:885-887`),
-   the `checked_in` factor (`SecurityScoreInputs.swift:96-102`).

Each one joins `computers` only when the rule `needsComputers`, and they must agree. So the new
verdict reads only what every feeder already has:

-   A negative age (the row's `days_since_contact`, or an inventory or contact date ahead of the
    instant when those are counted) reads as future. `StaleRule.age` already returns it
    (`StaleRule.swift:131-135`, `:164`).
-   No counted date and no flag reads as undated, as today.
-   Binary-missing is decided only where a `computers` match exists. A row cannot say "never
    checked in" without one (the record rule, `BinaryMissing.swift:58-64`). Only a basis without
    `check_in` can give such a Mac an age (P8), and every such basis `needsComputers`, so all four
    feeders already have the match there.
-   No new `computers` cross-check for a future check-in. If jamf-cli sends 0 for a future
    check-in, that Mac stays active. This is no worse than today. Owner question Q6 settles it
    with one NFR row before any code.
-   The row's `last_contact` text is not parsed. No captured row has a date without a count.
-   `staleInputs` (`JamfCLIDecoder.swift:521-535`) is not changed. In particular `carriesDates`
    is still set only for never-inventoried rows or a `computers` match, so a row that falls
    back to the stale flag keeps doing so. Test 1 pins `count(atDays:)` unchanged, row for row,
    against today's code.

**Recommendation:** as above. Every feeder answers the verdict from the inputs it has today, so
the card, a recounted day, the workbook and the factor cannot differ on a future Mac.

### Decision 5: history marker and backfill

-   **A.** An old day keeps `total - stale`, marked as the old definition. Trends breaks the line and
    shows a note at the change. Days that can be measured again get the new definition.
-   **B.** An old day has no Active (nil). The series starts with the first new day.

**Recommendation: A.**

-   **Basis:** built on 565's `MetricBasis(scope:metric:)` (P18), not on a joined string. The
    `metric` part stays the stale rule key, because `definitionChangeReason` parses it back into
    a rule and `withUnknownRulesFilled` back-fills it. `MetricBasis` gains a third field,
    `definition: String?`, nil for every metric but `.activeDevices`, where it is `dated` or
    `notStale`. A day is `dated` when its ages answer `active(atDays:)`. Two days compare when
    all three fields are equal.
-   **Fill:** `withUnknownRulesFilled` fills `metric` only. `definition` is always the day's own:
    a day written before 2.13 has no ages, so it is `notStale` whichever rule it inherits, and a
    back-filled rule never makes it read `dated`.
-   **Once only:** walking from the newest day back, the first `notStale` day ends the dated run,
    and every older day reads `notStale`. This is the stale recount's own rule, so the series
    changes definition once even when beta-written days sit between backfilled ones. The walk
    lives in `TrendStore.resolvingStale`, which already walks newest-back and runs in every
    summary loader (`TrendStore.readSummaries`, the HTML report, the workbook charts, the School
    workbook). It is a separate pass after 565's recount and reads no snapshot, so it covers a
    scoped day too, which the recount skips (P18). It clears the three overlay and undated fields on every older day and leaves `days`, `older`
    and `flagged` alone, so the walk cannot move a stale figure. `trendValue` is per summary
    (`TrendStore.swift:453`), and with the fields cleared it falls back to `total - stale`. Each
    day's value and its basis then always agree.
-   **Reason text:** `definitionChangeReason` (`TrendStore.swift:735-737`) gains the definition
    case, with one GUI string through `L()` in seven languages:

    > Active now counts the Macs with a date within N days. Before, it counted every Mac that
    > was not stale, so a Mac with no date, a date in the future or no Jamf binary counted as
    > active.

    Order of the reasons for one day: the scope first (565's rule, "a day that changed both
    says what the setting did"), then the definition, then the rule. So when the rule and the
    definition change on the same day, the definition note is shown.
-   **Backfill:** no new pass and no new marker. The existing stale backfill (P11) measures every
    pre-3.0 day through the new `measure`, so those days gain the split and read `dated` while
    their snapshot is kept. Machines that ran a development build differ. There the backfill
    has already run and its marker (`state/stale-history-backfill.done`) exists, so up to
    `staleBackfillMaxDays` (400) days carry ages in the old shape. `patchSummary` also refuses a
    file that already has `staleAges` (`ReportEngine+StaleBackfill.swift:119-120`). Those days
    read `notStale` unless a rule change re-measures them, and on those machines the whole
    history before 3.0 can be the old definition. Owner question Q7.
-   **Cache:** `StaleAgesStore` treats an entry whose ages lack `future` as a miss and measures
    it again (P12), so a cached development-build measurement never pins a day to `notStale`. A
    scoped day is never measured from a snapshot (565's guard, P18), so the miss cannot re-measure
    one over the whole fleet; it keeps the ages it recorded.
-   **Older peer:** a peer on an older release rewrites a summary and drops `staleAges` or its
    new keys. That day reads `notStale` with its marker, never "0 unaged".

### Decision 6: what the card and the Devices list say

-   **Card sub-line:** `ScoreCardFigures.subText` (`ScoreCardFigures.swift:106-108`) adds the
    unaged count when it is above 0: "3 Macs not counted: no usable date or no Jamf binary"
    (two whole strings, singular and plural). A legacy day has no unaged count, so it shows
    nothing extra. The card itself is unchanged.
-   **Detail hint:** "Excludes devices stale beyond Nd …" (`OverviewView+Detail.swift:337-340`)
    is no longer the whole truth. New text: "Macs with a date within Nd (basis). Macs with no
    usable date or no Jamf binary are not counted. Open Devices to inspect …" This replaces the
    two existing variants.
-   **Devices list:** the `.activeMacs where undated > 0` sentence (`DeviceListText.swift:415-425`)
    becomes false, because the Overview no longer counts every Mac that is not stale. Delete it,
    with `DeviceListComputed.undated`, `DeviceListView.undatedMacs` (`DeviceListView.swift:411`,
    `:423`, `:448-454`) and their catalog keys. Any remaining difference is source and time,
    which the general `.activeMacs` sentence (`:434-436`) already states. The counter and the
    sentence came in 96dc0531 ("Fix three findings from the beta 2894 visual pass"). That
    commit described the gap because the engine could not yet close it. This change closes it
    in the engine, so deleting them is not a revert of an intent. The commit body names
    96dc0531.

**Recommendation:** as above. Option considered: keeping the Devices sentence as well. Rejected,
because it would say what the card no longer does.

### Decision 7: the other calculators of "active"

The sweep: `rg -n "activeDeviceCount|staleCount|ageBand|activeRatio|non-stale|isStaleDevice|checkedIn" app/Sources`.

| Site | Today | Change |
|---|---|---|
| `Models.swift:1608` `activeDeviceCount` | `total - stale` | `staleAges.active(atDays: staleRule.days)`, falling back to `total - stale` marked `notStale`. Adds `unagedMacs`. |
| `TrendStore.swift:462`, `:769`, `:793` | reads the card figure, basis is the rule key (565: `MetricBasis` with the rule key as `metric`) | `MetricBasis` gains `definition` for this metric (Decision 5). |
| `CoreDashboard.swift:1684-1715` Active Devices sheet | `total - stale` over rows | Active through the verdict. Row "Active (non-stale)" is renamed "Active (in contact)", and a "Not counted" row (shipped as "Not counted (no usable date or no Jamf binary)") is added after "Stale Devices". Workbook stays English. CHANGELOG Changed. |
| `CoreDashboard.swift:2617-2620`, `:2675-2683` Patch Summary Dashboard | `!isStaleDevice` | The verdict. "Inactive Computers" now includes unaged Macs, and `activeRatio` (which rescales every patch title's adjusted totals) shrinks by them. Labels kept. CHANGELOG Changed. |
| `SecurityScoreInputs.swift:154-160` `checked_in` factor | passes not stale; unaged Macs with `stale == false` pass | Through the verdict: active Macs pass, stale Macs fail, unaged Macs are left out (`judged` nil). The score basis marks the new definition (P19): `SecurityScoreFactor.basis` writes this factor's id as `checked_in@2` (`checked_in@2=5` at the default weight), so the score breaks once on the upgrade day and every equality comparer stops there. `labels(inBasis:)` strips a trailing `@<digits>` from the kind word before its `Kind` lookup (an agent's name after `:` is untouched). `securityScoreDefinitionNote` gains a case for two bases that are equal once the suffix is removed, with its own text instead of "changed in Config › Scoring". The factor's label is the card's (`checkedInLabel`). CHANGELOG Changed. Owner question Q3. |
| `OverviewView+Detail.swift:463-466` Devices link | `ageBand(-1, staleDays)` | Built from `rule.bounds(of: .recent)`, which is the same range, so the link and the verdict share one definition. Parity test. |
| `FleetDeviceStore.swift:819` | nils a binary-missing Mac's age | Unchanged. It already applies the verdict's binary rule. |
| `DemoData.swift:124-129`, `DemoData+Operations.swift:338` | `total - stale` | Values unchanged: the demo has no unaged Mac (P16), so the two definitions agree. The comment is corrected. Demo summaries carry no `staleAges` and read `notStale` on every day, so there is no marker. |
| `RiskScoringService.swift:128-131` no-baseline penalty | applies to Macs that are not stale | Left alone: penalising an unaged Mac is the conservative reading. Named, not changed. |
| Clamps: `SummaryDeviceMaps.swift:215-217`, `SchoolFleetService.swift:41-43`, `:55-57`, `MobileSummary.swift:76`, `StaleAgeCounts.swift:162`, `FleetDeviceStore.swift:836`, `DeviceInventoryService.swift:784-785` | future reads as today | Flagged for its own design: the last-seen buckets ("Under a day" includes a Mac dated decades ahead, `FleetDeviceMapTile.swift:41`) and School and mobile ages. Added to #421 with this grep: `rg -n "max\(0, StaleRule.wholeDays\|max\(count, 0\)\|max\(\$0, 0\)" app/Sources`. |

The score note for the `checked_in@2` step, GUI strings through `L()` in seven languages:

> The Security Score is measured differently from DATE: "Checked in" now leaves out Macs with no
> usable date, a date in the future or no Jamf binary. Before, they counted as checked in, so
> the change can account for the step there.

It runs both ways (`TrendStore.checkedInDefinitionNote`), because a build from before the mark can
write a day after a marked one on a shared workspace: a second string says "Checked in" now counts
those Macs as checked in, as an earlier version of the app did.

For #565: `StaleAgeCounts.measure` takes the rows it is given. 565's summary step filters the
kept rows before `measure` (Decision 3), and the one calculator needs no second path.

## What each workspace gets

-   **Jamf Pro:** the card counts Macs in contact within the stale days, and the sub-line names
    Macs not counted. Trends shows one definition marker. The workbook's Active Devices sheet
    and Patch Summary Dashboard use the same verdict, and the `checked_in` factor leaves unaged
    Macs out, so the Security Score steps once on the upgrade day, with its note (Decision 7).
    The Devices link lists the same Macs, less any source or time difference.
-   **Jamf School:** nothing. Active is not a School metric (P14). School Mac ages come from
    `init(lastSeen:)`, which leaves the new fields nil. School's future-date clamp is named in
    the sweep.
-   **Protect-only:** nothing. The card is not offered (P14).
-   **Security Cloud-only:** nothing new. The card reads "Not reported by this profile" (P15), and
    the sub-line appears only on a card with a value.
-   **Demo:** the same figures (498 active, 26 stale). No sub-line (no unaged Mac), no marker, and
    every screen still agrees. Owner question Q2 asks whether to add a demo Mac that shows
    the sub-line.

## Testing

Case matrix (from the plan review, with the overlay rule of Decision 3). N is
`stale_device_days`.

| Case | Active | Stale | Unaged | Test |
|---|---|---|---|---|
| Age 0...N days, has binary | counted | no | no | `StaleAgeCountsTests` window row |
| Age over N | no | counted | no | same; `count(atDays:)` equals today's code row for row |
| `never` (dated source, no date) | no | counted (`older`) | no | same |
| No date, flag true | no | counted (`flagged`) | no | same |
| No date, no flag | no | no | `undated` | `active + stale + unaged == rows` |
| Negative age (future) | no | no | `future` | same, at two thresholds |
| Binary missing, basis lists `check_in` | no | as today | no | parity with `StaleRule.isActive` |
| Binary missing, `[contact]`, age up to N | no | no | `binaryMissing` | parity with `ageBand(-1, N)` |
| Binary missing, `[contact]`, age over N | no | counted | no | stale count unchanged |
| jamf-cli sends 0 for a future check-in | counted (as today) | no | no | open until Q6 |
| Old-shape day (no new keys) | `total - stale`, marked `notStale` | recorded | nil, never 0 | decode test; `TrendStoreTests` one marker |
| Dated day older than a `notStale` day | reads `notStale` (overlays cleared) | unchanged | nil | dated, legacy, dated history test |
| Threshold changed, day has overlays | recounted | recounted | recounted | all three answers at another threshold |
| Scoped day (565 on) | over kept rows | over kept rows | over kept rows | 565 parity test; never re-measured from a snapshot |
| School, mobile (`init(lastSeen:)`) | not offered | as today | nil | `MobileOnlySummaryTests` unchanged |

Engine and model tests (XCTest, `app/Tests/JamfReportsTests/`):

1.  `StaleAgeCountsTests`: one row per Mac case of the matrix (its first ten rows), plus a future
    inventory or contact date under a basis that counts it. Pin `count(atDays:)` equal to today's
    code row for row, `active + stale + unaged == rows`, and all three answers at another
    threshold. Encoding: a fleet with no unaged Mac encodes `future: 0`, `undated: 0` and
    `binaryMissing: {}`, and `init(lastSeen:)` encodes none of the three. An overlay larger than
    its bucket gives nil `active` and `unaged` and leaves `count(atDays:)` as recorded. Old JSON
    without the new keys decodes them as nil, and `active` is then nil. Damaged new keys also
    decode as nil.
2.  Parity (`CountLinkParityTests`): for the same Macs, `StaleAgeCounts.active` equals
    `StaleRule.isActive` per Mac, and `ageBand(-1, days)` on the derived `FleetDevice`s lists
    the same Macs. Replace `testActiveDifferenceNamesTheMacsWithNoUsableContactDate`
    (`CountLinkParityTests.swift:672-692`) with this test.
3.  `DailySummary.activeDeviceCount`: dated, legacy fallback, and nil without `staleCount`
    (`MobileOnlySummaryTests.swift:77`, `:320` keep passing).
4.  `TrendStoreTests`: a legacy run followed by a dated run gives one definition change and the
    new reason. A dated, legacy, dated history reads legacy below the newest legacy day. A rule
    change plus a definition change on one day shows the definition note; a scope change on the
    same day shows the scope note. A pre-2.13 day with no rule, before a backfilled `dated` day,
    reads `notStale` after the rule fill. The once-only walk leaves `days`, `older`, `flagged` and
    `staleCount` of every day it clears unchanged.
5.  `StaleAgesStore`: an entry without `future` is measured again; a scoped day is not.
6.  Backfill (`ReportEngine+StaleBackfill` tests): a pre-3.0 day measured from its snapshot
    gains the split.
7.  Workbook: `NeverCheckedInReportsTests.swift:56`, `StaleBasisReportsTests.swift:123` and
    `WorkbookStaleCountTests.swift:87` move to the renamed row, with a case where an undated
    row makes Active differ from `total - stale`. The Patch Summary Dashboard gets an undated
    row.
8.  `checked_in` factor and score basis: an undated row with `stale: false` and a future row are
    left out of the denominator. The basis reads `checked_in@2=5`. `labels(inBasis:)` names the
    factor for both `checked_in=5` and `checked_in@2=5`, and keeps an agent whose name holds `@`.
    `securityScoreDefinitionNote` across `checked_in=5` to `checked_in@2=5` gives the new text,
    and `MetricAlertEvaluator.sameBasis(.securityScore, …)` is false across that step.
9.  `LocalizationCatalogTests` after `sync-strings.zsh --prune-stale`: new keys translated to all
    seven languages, and the deleted Devices sentence keys pruned.
    `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` stays green, because
    the workbook rows are English literals.

Fixtures: hand-built rows in the test (P4). Do not add a captured fixture that was not captured.

Visual: the card sub-line is a text change in an existing caption, not a layout primitive.
Still render the Active card preview dark at `PageScaffold.minSupportedWidth`, with and without
the sub-line, under the longest language (`LocalizationLayoutTests`). Commit body:
`DRAFT — needs visual verification`.

Before done: the `verify` skill on the committed fixtures, and `format-diff` against the base,
which must show only the two workbook row changes and the catalog keys.

## Detailed Implementation Plan

Paths are under `app/Sources/JamfReports/` unless they start with `app/` or `docs/`. Each step
compiles with `swift build --build-tests` and lands with its tests.

1.  **Verdict.** `Models/StaleRule.swift`: `isActive(_ age:)` and
    `isActive(_:binaryMissing:now:)`, beside `isStale`. Tests.
2.  **Ages.** Gate: read Q6's NFR row first (P9). `Models/StaleAgeCounts.swift`: per-Mac input
    gains `binaryMissing`; add the overlays `future` and `binaryMissing` and the new `undated`
    (Optional), `active(atDays:)`, `unaged(atDays:)`; `count(atDays:)` is not edited; the decoder,
    and an encoder that writes every set field (`measure` sets all three); `counts`;
    `init(lastSeen:)` leaves them nil.
    `measure` keeps its signature (the index only when `needsComputers`).
    `Engine/JamfCLIDecoder.swift`: `DeviceComplianceRow.isBinaryMissing(computers:)`, through
    `BinaryMissing.isMissing` from the row's `managed` flag and the matched dates; false without a
    match. `staleInputs` is unchanged. Tests 1, 2 (1 includes the row-for-row `staleCount`
    check).
3.  **Summary.** `Engine/ReportEngine.swift:966-990`: passes the binary-missing state through
    `measure`; no new snapshot read. `Services/SummaryJSONParser.swift`: range check.
    `Models/Models.swift:1603-1611`: `activeDeviceCount`, `unagedMacs` and the definition.
    Test 3.
4.  **History.** `Services/TrendStore.swift`: `MetricBasis.definition`, the `.activeDevices`
    read, `withUnknownRulesFilled` left filling `metric` only, and the reason case after the
    scope check.
    `Services/TrendStore+StaleRecount.swift`: the once-only walk inside `resolvingStale` (clears
    the new fields on older days), and the cache miss. Tests 4, 5, 6.
5.  **Screens.** `Models/ScoreCardFigures.swift` (sub-line), `Views/OverviewView+Detail.swift`
    (hint; link from `bounds(of: .recent)`), `Views/DeviceListView.swift` and
    `Views/DeviceListText.swift` (delete the undated sentence and its counter),
    `app/Localization/Localizable.xcstrings` (sync, translate with `app/Localization/glossary.md`,
    prune). Render. DRAFT.
6.  **Workbook and score.** `Engine/CoreDashboard.swift` (Active Devices rows, Patch Summary
    Dashboard), `Services/SecurityScoreInputs.swift:154-160`, `Models/SecurityScoreFactor.swift`
    (the `checked_in@2` id in `basis`, the suffix strip in `labels(inBasis:)`) and
    `Services/TrendStore.swift` (the `securityScoreDefinitionNote` case and its `L()` string,
    translated with the step 5 keys). Tests 7, 8. Existing tests that move:
    `SecurityScoreCalculatorTests.swift:56-59` pins the default basis with `checked_in=5`, which
    becomes `checked_in@2=5`; `SecurityScoreMeasuresTests.swift:280-306` is re-checked against the
    verdict (its row with neither figure stays not judged). The `labels(inBasis:)` tests at
    `SecurityScoreFactorTests.swift:161` and `StaleBasisSummaryTests.swift:189` keep the old form
    as history and gain the new one. No demo summary carries a score basis.
7.  **Demo.** `Models/DemoData.swift` comment; nothing else unless Q2 says yes.
8.  **Docs and log.** `CHANGELOG.md` Unreleased:
    -   Fixed: Active counts only Macs in contact, and names the rest.
    -   Changed: the Active Devices sheet rows, the Patch Summary Dashboard's active and inactive
        counts, the `checked_in` factor (the Security Score steps once, with a note).
    -   Amend the stale-ages bullet at `:36` (ages now also record future, undated and binary-missing
        Macs).

    `docs/architecture/collect-and-config.md` (the stale-rule paragraph, `:141-205`: the active
    verdict and the new age fields), `docs/architecture/app-architecture.md` (daily summary fields).
    Add the clamp and stale-share lines to #421, and check off the epic item with the SHA once
    pushed.

Before the PR: the `class-sweep` skill with `--changed` over the diff, and the Decision 7 grep in
the PR body.

## Size and overlap

**M**: about 11 source files, a format change inside an unreleased field, one new GUI string pair,
two replacement hint strings and one score note, one deleted sentence, and two workbook row
changes.

Overlap with #565 (unmanaged exclusion), which touches several of the same files:

-   `ReportEngine` (summary build, the same block),
-   `SummaryJSONParser`,
-   `TrendStore` (basis reads),
-   `FleetDeviceStore` (read only here),
-   `OverviewView` (the card),
-   `CoreDashboard`: 565's workbook step changes the Active Devices sheet's "Managed" and
    "Unmanaged" rows (P20), and this spec renames "Active (non-stale)" and adds a row in the same
    `pairs` list (`Engine/CoreDashboard.swift:1702-1708`). That 565 step is not committed yet, so
    this step is written on top of it,
-   `CHANGELOG`.

Against 565's Decision 4 (the one Mac denominator, P20): Active is a count of kept
device-compliance rows, as 565's figures table already says, not a share over the Mac total, so
it never calls `FleetScope.keptMacTotal`. Today `max(total - stale, 0)` ties Active to the
Computers card; after this change nothing does, and Active can exceed the card, on a scoped day
too (Risks). Neither is adjusted to the other: each card names its source.

Build order: #565, then this spec, then the daily-summary management spec, built serially.
565 has already committed the `MetricBasis(scope:metric:)` rewrite of `basisPoints` and the
`staleComparable` split, so this spec builds on them (Decision 5). Its summary step (kept rows in
front of `StaleAgeCounts.measure`) is not written yet and needs no second calculator from this
spec (Decision 3). This spec goes before daily-summary because it changes an unreleased on-disk
shape (`staleAges`), so fewer old-shape days get written; the two edit different cases of the
same functions (`TrendStore.basisPoints`, the `SummaryJSONParser` range check and fill,
`DailySummaryPresentingTests`), so they are not built in parallel. There is no overlap with `ChartRenderer`, `DeviceInventoryService`
or `ConfigView`: this change makes no edit there, and `DeviceInventoryService` only appears in
the sweep's named clamp.

## Risks

-   **Active can exceed the Computers card.** Active comes from device-compliance rows, and
    Computers is `totalDevices`; the clamp that tied them goes. If P3 is false on a server, the two
    cards can read, say, 104 and 101. With 565's scope on, they stay on separate sources by 565's
    own Decision 4 (Active over the kept rows, Computers from `keptMacTotal`), so a scoped day can
    show the same gap. The sub-line and the hint name the source. Q1 asks whether to log the
    mismatch.
-   **Contact-only basis.** The binary-missing overlay is the only way to stay on one rule there.
    If the row's binary-missing state disagrees with the record's (a row without a `computers`
    match cannot say "never checked in"), the card and the list differ by those Macs. The
    general Devices sentence still shows the gap.
-   **Machines that ran a development build.** The backfill marker is already written there, so up
    to 400 days keep old-shape ages and read `notStale`. On those machines the Active history
    before 3.0 can be entirely the old definition, with one marker at the boundary (Q7).
-   **Score shift.** The `checked_in` factor moves by the unaged Macs' share. The `checked_in@2`
    basis id breaks the score once (P19): Trends draws its note, and `security_score
    drops_more_than` does not fire across the step. The CHANGELOG names it (Q3).
-   **Patch Summary Dashboard.** Its adjusted totals drop where Macs were undated. Anyone reading
    that sheet's figures over time sees a step. The CHANGELOG Changed bullet names it.
-   **jamf-cli form unknown (P9).** If jamf-cli sends 0 for a future check-in, that Mac still
    reads active on the card (no worse than today), while the Devices list, which ages the
    `computers` date, leaves it out. The general Devices sentence shows the gap until Q6 is
    settled.
-   **Overlap in `resolvingStale`.** The once-only walk adds to a file the stale recount already
    owns. Keep it a separate pass after the recount, so the recount's "first day that cannot be
    ends it" logic is untouched.

## Open questions for the owner

-   **Q1.** Log a `[note]` line in the collect when the device-compliance rows and the security
    report's `total_devices` differ? **Recommended: no, not in this change.** Add it to #421 and
    compare the two counts on NFR at the next visual pass. That settles P3 with data before more
    code is written.
-   **Q2.** Give the demo fleet one Mac with a future contact date, so the sub-line and the Devices
    difference show in demo? **Recommended: no.** Every demo screen (Fleet bands, Devices,
    Outreach, the change log) would have to agree on it, for a story only the sub-line tells.
    Cover the sub-line with a `#Preview` fixture instead.
-   **Q3.** Route the `checked_in` score factor through the verdict now (unaged Macs left out),
    marked in the score basis as `checked_in@2`? **Decided 2026-12-18 (owner): yes**, with a
    CHANGELOG Changed bullet. It is the same figure under the same label, and leaving it would be a known sibling
    left behind. Without the basis id the score steps on upgrade day with no marker (P19). The
    other choice is to leave the factor on today's rule and log it to #421 with the Decision 7
    grep; the factor and the card then disagree on unaged Macs until it lands.
-   **Q4.** Rename the workbook row "Active (non-stale)" to "Active (in contact)" and add "Not
    counted (no usable date)"? **Recommended: yes.** The old label describes the bug. Readers
    keyed on the label get a CHANGELOG Changed bullet (the house rule for workbook layout).
-   **Q5.** Old days: keep `total - stale` with a marker (Decision 5 A), or drop them (B)?
    **Recommended: A.** The Overview card keeps a comparison day, and the note says why the line
    breaks.
-   **Q6.** What does jamf-cli's `days_since_contact` hold for a Mac whose last check-in is in
    the future (P9)? **Recommended:** read the device-compliance row of the future-dated Mac on
    NFR, or set one there, before step 2.
    -   Negative: Decision 4 already covers it.
    -   0: add the `computers` cross-check to all four feeders in a follow-up, with the
        precedence "a matched check-in date ahead of the instant reads as future only when the
        row's count is 0", so `staleCount` cannot move.
-   **Q7.** On machines that ran a development build, re-measure the old-shape days under a new
    backfill marker? This would let `patchSummary` replace `staleAges` when the new
    measurement gives back the recorded count. **Recommended: no.** Accept the old definition
    for those days. The marker explains it, they are test machines, and the pass would add a
    second rewrite path to summary files for a one-time gain.

## Review resolution

The plan review of 2026-12-17 (tree 943e1e0f) rated this spec "ready after edits", with two
MUST-FIX, three SHOULD-FIX and one CONSIDER item and a case matrix. A first pass rewrote
Decisions 3 and 5 from the review's build order and the issue 565 branch (c425540a) without its
section for this spec. A second pass checked every item against that section and the tree:

- **MUST-FIX, Decision 5 basis.** Already met by the first pass: the definition is a third
  `MetricBasis` component, never filled by `withUnknownRulesFilled`, with its own reason text.
  The "combine in the basis string" sentence the review names under Size and overlap was already
  gone. Second pass: P18 no longer names a local worktree, and cites the scope comparer's
  "never joined into" comment.
- **MUST-FIX, Decision 7 `checked_in` / Q3.** Added P19. The factor goes through the verdict with
  a `checked_in@2` id in the score basis, so the score breaks once; `labels(inBasis:)` strips the
  suffix and the score note gains its own case, since its text blames Config › Scoring. The
  review's `checkedIn@2` is spelled `checked_in@2` because the factor's id is `checked_in`. Q3
  names the #421 fallback. The risk, step 6, Test 8 and the CHANGELOG line follow.
- **SHOULD-FIX, Decision 3 overlay rule.** Decision 3 is rewritten: `days`, `older`, `flagged`
  and `total` are unchanged; `future` and `binaryMissing` are overlays of `days`; `undated` is
  new; `count(atDays:)` is not edited, so Goal 5 holds by construction. A future binary-missing
  Mac counts in `future` only, and an overlay larger than its bucket reads nil. Decision 5's walk
  clears only the new fields. Step 2 and the contact-only risk follow.
- **SHOULD-FIX, Decision 3 encoding.** `measure` always sets the three fields, the encoder writes
  every set one, and Test 1 pins the keys. `init(lastSeen:)` stays nil rather than writing `0`
  and `{}`, since a mobile day cannot tell a future date and the matrix's last row needs nil.
- **SHOULD-FIX, Size and overlap.** `CoreDashboard` is added (565's workbook step, not yet
  committed, P20), with a paragraph reconciling Active with 565's Decision 4. The first risk
  follows.
- **Sweep for the basis id.** `PeriodReportModel.swift:134` joins P19's comparers; step 6 lists the
  existing tests that pin `checked_in=5`; no demo summary carries a score basis. "What each
  workspace gets" says the score steps once.
- **CONSIDER, Q6.** Step 2 is gated on Q6's NFR row.
- **Case matrix.** Copied into Testing; Tests 1, 4, 5 and 8 follow it. The cache-miss
  re-measure skips a scoped day (Decision 5).
- First pass, kept: Size and overlap's build order is 565, then this spec, then daily-summary
  management, built serially.
