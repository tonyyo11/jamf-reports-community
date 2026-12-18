# Sortable tables: design (mini-spec)

Slug `sortable-tables`. Epic #421, item "Sortable columns in every in-app table". Tree:
`development` at 943e1e0f. Paths are repo-relative; line numbers are from that commit.

## Overview

Every in-app SwiftUI `Table` gets sortable columns. Clicking a header sorts by that column, and
clicking it again reverses the order. The sort compares values, not their text: numbers and
percentages as numbers, dates as dates, versions in version order. A missing value ("—",
Unknown, not reported) sorts last in both directions. Each table opens in the order it has
today, and the column and direction the user chooses are remembered for that table on this
Mac. Reports, workbooks, CSV exports and PNG exports keep the order they have today.

The seam already exists: the Devices table's absent-last rule (`DeviceSort.sorted`,
`app/Sources/JamfReports/Models/DeviceQuery.swift:261-291`) and its sort-token pattern
(`DeviceColumnSort`, `app/Sources/JamfReports/Views/DeviceListView+Table.swift:20-37`). This
spec lifts the rule into one shared value comparator and one token type. Every table, Devices
and both Health Audit tables included, sorts through them.

## Premises checked

| # | Premise (from the epic or the task) | Status | How |
|---|---|---|---|
| P1 | Computers (now Devices) sorts | **read**, true | `DeviceListView+Table.swift:58-98`: `Table(..., sortOrder:)` with `TableColumn(_, sortUsing: DeviceColumnSort)`. The token's `compare` returns `.orderedSame` (`:26`), and `DeviceQuery.apply` sorts by `DeviceSort` (`DeviceQuery.swift:21`). Missing values go last either way (`:261-277`); ties fall back to name, then key. |
| P2 | The EA definitions table sorts | **read**, false | `ExtensionAttributesView.swift:543` is `Table(snapshot.definitions)` with no `sortOrder`. What sorts is the coverage list beside it, a `ForEach` row list driven by a segmented control (`:17`, `:257-263`, `:386`). |
| P3 | Part of Health Audit sorts | **read**, true, with two defects | Findings (`AuditView.swift:616`) and Group Hygiene (`:1091`) use `KeyPathComparator`. Severity sorts by the raw `String` (`:642`, field at `:11`), so it orders alphabetically by raw text, not by rank, although `AuditSeverity` is `Comparable` (`:1946`). Hygiene ID sorts `\.id`, a `String` (`:1100`, `:73`), so "10" comes before "9". Finding sorts by `name` (`:617`) while the cell shows `f.label` (`:626`). Duplicate serials (`:776`) does not sort. |
| P4 | Mobile Devices and School Devices tables keep a fixed order | **read**, stale | No such tables exist any more: 2.13 folded Computers, Device Lookup, Mobile Devices and School Devices into Devices (`docs/architecture/app-architecture.md`, Key views; tab labels at `Services/WorkspaceStore.swift:1707-1740`). Those devices are rows of the Devices table, which already sorts (P1). The one School device table left is Automated Device Enrollment (`Views/SchoolADECard.swift:13`, shown at `Views/SchoolOverviewView.swift:68`), and it does not sort. |
| P5 | Patch Compliance, OS Updates, Policies & Profiles, Groups & Searches, Offline Outreach, Overview, Backups, Reports, Schedules and Data Sources keep a fixed order | **read**, true | No `sortOrder:` on any of: `PatchView.swift:297` and `:648`, `UpdatesView.swift:382` and `:441`, `PolicyProfileView.swift:201` and `:340`, `GroupsView.swift:223` and `:304`, `OutreachView.swift:267`, `OverviewView+Cards.swift:287`, `BackupsView.swift:403`, `ReportsView.swift:133`, `SchedulesView.swift:452`, `SourcesView.swift:806`. Found by `rg -n "Table\(|sortOrder" app/Sources/JamfReports/Views`. The epic names screens, so every table on those screens is in scope. Outside its wording: ADE, Health Audit duplicate serials and EA definitions. |
| P6 | `KeyPathComparator` can give absent-last | **proven**, false | A scratch `swiftc` probe on an `Int?` key path printed forward `[nil, 1, 3]` and reverse `[3, 1, nil]`: nil comes first in one direction. |
| P7 | A comparator can carry a closure | **read**, false | `SortComparator` is `Hashable, Sendable` (Apple docs, Foundation › SortComparator). A token can carry a column id and an order, and the view sorts, as `DeviceColumnSort` does. |
| P8 | Patch can sort "by Macs" | **read**, no column | The Patch table draws Title, Latest, Released, Behind, Compliance and Failures. A seventh column did not fit the 548 pt card (`PatchView.swift:293-296`, `:308-310`). `PatchStatusRow.total` holds the count. See Q1. |
| P9 | Exports keep their order | **read**, not uniform | The Devices CSV follows the on-screen sort and filter (`Services/DeviceExport.swift:15`). Patch CSV uses `snapshot.titles` (`PatchView.swift:744`). Patch PNG uses `sortedTitles` (`:723-724`), so it would follow a header sort unless it is given the default list. Audit CSV uses `findings` (`AuditView.swift:1226`). Outreach CSV goes through `StaleDeviceService.outreachCSV` (`OutreachView.swift:423`). Outreach "Copy table data" walks the tier in its order (`:389`). The rule for this work: no export changes order because of this work. |
| P10 | There is a house table component | **read**, false | Tables are native `Table`s; the one shared helper is the `pageTableHeight` modifier (`Theme/PageTableHeight.swift:96`). |
| P11 | Text compare gives version order | **proven** | A scratch probe: `"16.115".localizedStandardCompare("16.99")` and `.compare(options: .numeric)` both return `.orderedDescending`, and `"10"` sorts after `"9"`. |
| P12 | A `Table` accepts an empty `sortOrder` (no indicator) and takes a column's first-click direction from its `sortUsing:` comparator | **open** | Not in the docs read. A render shows only the indicator, not what a click does, so step 1 settles it by clicking a header in the running app (debug build, demo mode) and records the result, or cites the `TableColumn(_:sortUsing:)` documentation if it states the rule. The step says which it used. If an empty array is refused, source-ordered tables start on their first column (see D4). |
| P13 | Overview Recent Activity is a capped preview | **read** | 8 rows, newest contact first (`Services/OverviewLiveData.swift:102`, `:428`). `lastSeen` is display text (`:16`). |
| P14 | Several tables hold display strings, not values | **read** | `Report.size` and `Report.date` are `String` (`Models/Models.swift:331-332`); the byte count and mtime are dropped at `Services/ReportLibrary.swift:192-200`. `Schedule.next` and `.last` are `String` (`Models/Models.swift`, `struct Schedule`). `LaunchAgentService.swift:374-375` builds them from `nextRunDate(from:)` (`:720`) and `lastDate`, so the dates exist and are dropped. `SchedulesView.parseScheduleDate` re-reads `next` text, and its comment (`:266-267`) says a live Mac's rows can show "—". Patch Released and Failures come from view-side lookups (`releaseLookup`, `failingDevices`, `PatchView.swift:292`, `:321`, `:367`). `compliancePct` is text, read through `PatchStatusService.parseCompliancePct`. |
| P16 | Devices already sorts off the main actor: `DeviceListComputed.init` calls `query.apply`, which calls `sort.sorted`, and the list's loader builds it in `Task.detached`, not in `body`. | **read** | `Views/DeviceListView.swift:261-265`, `:424`; `Models/DeviceQuery.swift:17-20`. |
| P15 | Capped tables | **read** | Recent Failures: the 20 newest (`PatchView.swift:686-692`). Policy findings: 100, by severity, with "N of M" (`PolicyProfileView.swift:200`, `:247-253`). Failed plans: listed-of-failing (`UpdatesView.swift:374-376`). Overview: 8 rows. |

## Goals

- G1. Sortable headers on every in-app `Table` listed under Decisions D5: click to sort, click
  again to reverse.
- G2. One value comparator for every table and the Devices list. Missing values sort last in
  both directions, and ties keep the table's default order.
- G3. Sort on values: numbers (counts, percentages through `parseCompliancePct`), dates (as
  `Date`), versions (`localizedStandardCompare`), ranks (severity by its existing rank).
- G4. Each table opens in today's order, and the chosen column and direction are remembered
  per table on this Mac.
- G5. Workbook, HTML, PDF, CSV and PNG exports keep the order they have now.

## Non-Goals

- `ForEach` row lists are not tables and keep their order: the EA coverage list, Fleet count
  rows, Mobile Devices findings, School tiles and the Health Audit cards (Q5).
- No change to any report, workbook sheet, HTML table, CSV or log. No workbook layout change.
- No multi-column sort, no sort menu, no reset control (Q6).
- No new jamf-cli call. No config key: the sort is a per-Mac UI preference in
  `UserDefaults`, like `hiddenTabs`.
- The Patch screen rework (search, the no-installs filter, the Behind-to-Macs column swap, the
  PNG export, the HTML table) is its own spec, written in parallel:
  `docs/superpowers/specs/2026-12-17-patch-compliance-rework-design.md`. It adds no sorting
  code and assumes this spec's seam under the name `TableSort`. **The rework wires the Patch
  titles table**, once, with its table ID `patch.titles` and its column keys; this spec does
  not touch that table. The Macs column belongs to the rework (Q1).

## Decisions

**D1. The seam.**
Options considered:
(a) Native `sortOrder` with `KeyPathComparator`, per view, as `AuditView` does today. It puts
nil first going forward (P6), and display strings sort as text.
(b) A house table component wrapping `Table`. None exists (P10). Building one rewrites the
layout of 18 tables and puts each through visual verification.
(c) Native `Table(..., sortOrder:)` with one shared token, `TableSort<Row>: SortComparator`.
The token carries a stable column id and an order, and its `compare` returns `.orderedSame`,
following the `DeviceColumnSort` pattern. The view sorts with one shared function, given a
per-table `sortValue(row, column) -> SortValue?`.
**Recommendation: (c).** `SortValue` is `text(String) | number(Double) | date(Date)` and
replaces `DeviceSort.Value` (`DeviceQuery.swift:280-291`). These three kinds cover every table
here and in the Patch rework: a percentage is a `number` (the parsed share), a rank is a
`number`, and a version is `text`, compared with `localizedStandardCompare`. Neither spec adds a
kind. Its one rule is
`SortValue.precedes(_:_:ascending:) -> Bool?`: absent last, nil on a tie. `DeviceSort.sorted`
calls that rule and keeps its name-then-key tie-break. Tables call
`TableSort.sorted(rows, by:, value:)`, which breaks ties by each row's index in the default
order (Swift's sort is not stable). Versions are `text`, compared with
`localizedStandardCompare` (P11).

**D2. Sentinels and absent values.**
Options: map "—" in each view, or read through the existing seams.
**Recommendation: the existing seams.** Compliance goes through
`PatchStatusService.parseCompliancePct`, OS text through `OSVersionName.isMeasured` where a
table shows it, and dates through `ISO8601Time.parse`. Empty strings are absent, as in
`DeviceSort.sortValue`. Never write `?? 0`. A missing count (Groups `memberCount`, Patch
`failingDevices` when no scan was read) is absent, not 0.

**D3. Persistence.**
Options: `config.yaml` (a workspace setting), `@SceneStorage` (per window), or `UserDefaults`
per table.
**Recommendation: `UserDefaults`, one `@AppStorage("tableSort.<tableID>")` string per table,
holding `<columnID>:asc|desc`.** The table and column ids are fixed English ids in a per-table
`enum Column: String`, never localized titles (class 17). A stored column the table no longer
draws, or an unreadable value, falls back to the default, as `DeviceListView.swift:281-285`
does. Nothing clears it on profile switch or demo toggle: like `hiddenTabs`, it is a
preference of this Mac (class 9, answered). No config key, so `config.example.yaml` and
`ConfigSchema` are untouched.

**D4. Default order.**
Options: start every table on its first column, or keep each table's current order.
**Recommendation: keep the current order.** Where that order is a column order, the table
opens with that column's token, so the header shows it from the start:
- Patch titles: Compliance, ascending (worst first, absent last; same as
  `PatchStatusService.sortsBefore`). Wired by the Patch rework.
- Recent Failures: Status Date, descending.
- Policy findings: Severity by `severityPriority`.
- Outreach: Days Since, descending.
- Reports: Generated, descending (`ReportLibrary.swift:88`).
- Backups: Created, descending (`BackupsView.swift:894`).
- Health Audit Hygiene: name, ascending (unchanged).
- Health Audit findings: Finding, ascending, by the label the cell shows. Today the column
  sorts by `name` (`AuditView.swift:617`) while the cell shows `label` (`:626`), and `label`
  is localized, so the default order changes wherever the two differ, and in every
  non-English language. This is the one default-order change in this spec, chosen so the
  column sorts by what it shows; the CHANGELOG Added bullet says so.

Source-ordered tables (Groups, Advanced Searches, Profiles, EA definitions, failed plans,
error devices, ADE, duplicate serials, Schedules, Data Sources, whose families come from a directory listing at `SnapshotArchiveService.swift:33`) open unsorted, with
an empty `sortOrder` (P12 open). First-click directions follow the epic: Title A–Z,
Compliance 100% first, Released newest first, Macs most first. Counts and dates open
descending and text ascending.

**D5. Which tables.**
**Recommendation: 19 of the 20 `Table`s, all but Overview Recent Activity.** This spec wires 18 of
them; the Patch titles table is wired by the Patch rework on this seam. That is Patch titles (the
rework's) and Recent Failures; OS Updates failed plans and error devices; Policies findings and Profiles;
Groups and Advanced Searches; Outreach; Backups; Reports; Schedules; Data Sources families;
School ADE; EA definitions; Health Audit findings, Hygiene and duplicate serials; and Devices
(already sorting, moved onto the shared rule). Overview is left out (Q4): it is an 8-row
newest-contact preview whose link opens Devices, and issue 565 is editing `OverviewView`.

**D6. Caps.**
Options: sort inside the cap, or re-select the capped rows by the sort.
**Recommendation: sort inside the cap.** The cap keeps choosing rows as it does today (newest
20 failures, worst 100 findings), so the sort never changes which rows are shown (class 12).
Policy findings keeps its "N of M" caption and failed plans its listed-of-failing caption.
Recent Failures has no caption for its 20-row cap today; with a sort on it, add "20 newest"
as its trailing text (one new string, seven languages). Re-selecting would change the counts the caption names.

**D7. Exports.**
**Recommendation: exports read the data, never the sorted view array.** The Patch exports
belong to the rework, which deletes the table PNG export and writes CSV and XLSX from its row
builder; this rule holds there too. Audit CSV and Outreach CSV already read source arrays, so
they stay as they are. The Devices CSV
keeps following its view (Q2). Clipboard "Copy table data" on Outreach follows what is on
screen (Q3).

**D8. Main actor.**
Options: sort in `body`, or where the rows are loaded, off the main actor.
**Recommendation: the large tables sort where their rows are loaded, never in `body`** (class
18). Outreach and Reports keep their sorted rows in `@State`, rebuilt by a `.task(id:)` keyed on
the source rows and the sort token, with `TableSort.sorted` in `Task.detached`, as Devices
already sorts (P16), under an `AppLogger.signpost("table-sort")` measured on the large synthetic
fleet (about 6,000 Macs). The Patch titles table follows the same rule in the rework. The other
tables hold tens of rows (capped or source-ordered lists) and sort in `body` under the same
signpost; whether they too move off `body` is open question 8.

## What each workspace gets

- **Jamf Pro:** every table in D5. Patch sorts by Macs once the rework's Macs column lands (Q1).
- **Jamf School:** Devices (already sorts, moves onto the shared rule), School Overview's
  Automated Device Enrollment table, Generated (Reports), Automation (Schedules) and Data
  Sources. With Protect connected, Backups too (`Tab.schoolTabs`,
  `WorkspaceStore.swift:1784-1787`, `:1946-1951`). School has no Patch, OS Updates, Policies,
  Groups or Outreach screens, so it gets nothing there. ADE columns: Serial, Name, Model,
  Status and Profile, all text, with an empty value absent.
- **Protect-only:** Generated, Automation and Data Sources (`WorkspaceStore.swift:1952-1958`).
  The Protect screen has no `Table`, so nothing changes there.
- **Security Cloud-only:** read: `isProtectOnly` needs Protect (`Models/EnvironmentProducts.swift:59`)
  and School is not set, so `limited(to:)` takes the Jamf Pro branch
  (`WorkspaceStore.swift:1959-1967`): it hides Benchmarks, Protect and Posture, and the other
  tabs keep their tables and empty states. Sorting applies to whatever rows exist. Whether
  that is the intended Security Cloud-only sidebar is not this spec's question (open).
- **Demo:** every table sorts its demo rows. A sort changes no figure, so demo screens still
  agree with each other. The stored sort is shared with live workspaces, because it is per Mac.

Product gates: the change adds no screen element. The sort indicator is native header
behaviour on tables already behind their tab's gate. The rework's Patch Macs column (Q1)
sits on a tab already limited to Jamf Pro.

## Testing

- `TableSortTests` (new, `app/Tests/JamfReportsTests/`):
  - absent last ascending and descending;
  - numbers, dates and versions ("16.115" above "16.99");
  - ties keep default order;
  - round trip of the stored token, and fallback on an unknown column or a bad value.
- `DeviceQueryTests`: unchanged expectations pass on the shared rule.
- Per-table value mapping, as `nonisolated static` functions so they test without a view
  (the Patch titles keys are tested in the rework):
  - Audit Severity by rank, not text;
  - Audit Finding by the shown label;
  - Hygiene ID numeric;
  - Reports by bytes and by `Date`;
  - Outreach Days Since by date, never-contacted last;
  - Schedules Next Run and Last Run by `nextDate`/`lastDate`, never-run last.
- Exports: Audit CSV and Outreach CSV equal their source order after a header sort.
  `AuditConsistencyTests` still passes.
- A test that would fail if `sortValue` returned nil for every column: assert at least one
  non-nil per column on the demo rows (`docs/testing.md`).
- Renders (class 20): every changed screen rendered dark, in demo mode, at
  `PageScaffold.minSupportedWidth`, once unsorted and once with a column sorted. ADE in the
  School demo workspace. Run `JRC_L10N_LAYOUT=1 ... --filter LocalizationLayoutTests` for the
  seven languages, because the header arrow costs width in columns tuned to the point
  (Patch `:293-310`, Updates and Outreach columns at their minimums). Commit body `DRAFT — needs visual verification`.
- VoiceOver: a sorted header speaks its order. Native `Table` behaviour, checked once.
- `verify` skill: the CLI fixtures produce the same workbook and HTML (no engine change
  expected).

## Detailed Implementation Plan

1. **Seam plus one wired table: Health Audit findings.**
   - Add `app/Sources/JamfReports/Models/TableSort.swift`, holding `SortValue` with `precedes`,
     `TableSort<Row>` (token, `sorted`, and parse and format of the stored string), and a
     `binding(raw:default:columns:)` helper for `@AppStorage`.
   - Move `DeviceSort.Value` onto `SortValue`: `Models/DeviceQuery.swift`.
   - Wire the Health Audit findings table in `Views/AuditView.swift`: it already has a
     `sortOrder`, and this step fixes its defects (P3). Severity by `AuditSeverity`, Finding by
     the shown `label` (D4), the `.task(id:)` sort (D8), `@AppStorage`. The `filteredFindings`
     search filter stays.
   - Add the tests.
   - Settle P12 by clicking a header in the running app, or by the documented
     `TableColumn(_:sortUsing:)` behaviour, and record which.
2. **The rest of Health Audit.** In `Views/AuditView.swift`, replace the Hygiene
   `KeyPathComparator` state, with ID numeric. Add the duplicate-serials columns: Serial and
   Names text, Last Contact as a date.

   Then the Patch rework lands (its own spec), wiring the Patch titles table on this seam,
   before step 3 edits `PatchView.swift` again.
3. **Patch Recent Failures** (`Views/PatchView.swift`): Device, Policy and Last Action as text,
   Status Date as a date. The cap is kept (D6).
4. **OS Updates** (`Views/UpdatesView.swift`): both tables. OS Version as a version, Updated as
   a date. The failed-plans "listed of failing" caption is kept.
5. **Policies & Profiles** (`Views/PolicyProfileView.swift`): findings sort inside the 100 cap
   (Severity by `severityPriority`); Profiles has Errors and Devices numeric, Last Error and
   Top Error as text.
6. **Groups & Searches** (`Views/GroupsView.swift`): sort the wrappers after they are built,
   so `index` ids stay. Members missing is absent; ID numeric.
7. **Offline Outreach** (`Views/OutreachView.swift`): Days Since by `lastContact` date; the
   table and "Copy table data" read one sorted array (Q3); the CSV export is unchanged.
8. **Backups, Reports, Data Sources** (`Views/BackupsView.swift`, `Views/ReportsView.swift`,
   `Views/SourcesView.swift`):
   - Add `bytes: Int64?` and `modified: Date?` to `Report` (`Models/Models.swift`) and set them
     at `Services/ReportLibrary.swift:192` and in the demo list
     (`Models/DemoData+Operations.swift:479`, from `file.bytes` and a parsed `file.date`), so
     demo rows sort.
   - Backups Created and Size, and families Latest and Storage, are already typed.
   - Selection bindings are unchanged.
9. **Schedules** (`Views/SchedulesView.swift`, `Models/Models.swift`,
   `Services/LaunchAgentService.swift`, `Services/ScheduleStore.swift`):
   - Add `nextDate: Date?` and `lastDate: Date?` to `Schedule`, set where `next`/`last` are
     built (`LaunchAgentService.swift:368-375`; `ScheduleStore.swift:64`, which has no run yet,
     leaves them nil). Demo schedules fall back to `parseScheduleDate` on their fixed text
     against `DemoData.referenceDate`, the reading `nextUpSchedule` already uses.
   - The table reads `sortedSchedules`. `filteredSchedules` stays unsorted for `nextUpSchedule`
     (`:273`).
10. **School ADE and EA definitions** (`Views/SchoolADECard.swift`,
    `Views/ExtensionAttributesView.swift`): text columns; EA Enabled by its Bool with absent
    last.
11. **Devices**: no behaviour change. `Views/DeviceListView+Table.swift` keeps its token; the
    rule now lives in `SortValue`.
12. **Docs and notes.**
    - `CHANGELOG.md` Unreleased **Added**: "Click a column header to sort a table, and click
      it again to reverse it; each table remembers its sort on this Mac. Health Audit findings
      now sort by the name shown." No workbook layout change, so no workbook **Changed**
      bullet.
    - `docs/architecture/app-architecture.md` gets one paragraph under Key views on
      `TableSort`.
    - Tick the #421 item with SHAs once the code is pushed.
    - One new string, Recent Failures' "20 newest" (D6), through `sync-strings.zsh` and the
      seven languages. Headers are existing `TableColumn` literals, and the arrow is native.
13. **Gates.** Run `class-sweep --changed`, and `rg -n "Table\("` to show every table has a
    `sortOrder:` or is listed as left out. Then renders, `swift build --build-tests`, and the
    Swift 6.1 VM build, since a generic `SortComparator` with a phantom `Row` needs a
    `Sendable`/`Hashable` check on the floor.

## Size

**L.** The seam is about 80 lines. There are about 15–25 lines in each of 17 tables (the Patch
titles table is the rework's), two model fields each on `Report` and `Schedule`, and the tests. The cost is the visual pass: 14 screens
rendered sorted and unsorted, plus the seven-language layout run.

**Overlap with in-flight work.** The Patch rework spec (written in parallel, same date)
edits `PatchView.swift` and builds on this seam. Build order: this spec's steps 1-2 (the seam
and Health Audit), then the rework (which wires Patch titles), then this spec's step 3 onward,
since step 3 edits `PatchView.swift` again. Issue 565 (unmanaged exclusion) touches `ReportEngine`,
`SummaryJSONParser`, `TrendStore`, `ChartRenderer`, `DeviceInventoryService`,
`FleetDeviceStore`, `OverviewView`, `ConfigView` and `CHANGELOG.md`. This spec shares only
`CHANGELOG.md`, because Overview is left out (D5) and nothing here touches the engine, the
device store or Config. `DeviceQuery.swift` is next to `FleetDeviceStore` but is not one of
565's files. If Q4 adds Overview, land after 565. The 3.0 UI/UX review pass
edits the same `Views/` files. Land this before that pass's fix
batch, or fold it in, so its renders include sort arrows.

## Risks

- **P12 fails.** If `Table` will not take an empty `sortOrder` or ignores the first-click
  direction, source-ordered tables open on their first column ascending, a visible change of
  default order. Settled in step 1 before the rest.
- **Header width.** The sort arrow takes room in columns tuned to the point (Patch
  `:293-310`). German and French headers may truncate. `LocalizationLayoutTests` catches page
  width, not header truncation, so the renders are read by eye.
- **Swift 6.1.** A phantom-generic `SortComparator` must be `Sendable` and `Hashable` on 6.1.
  Build in the CI-parity Swift 6.1 VM before pushing.
- **Other readers of a sorted array.** Each view's source array keeps its readers: `nextUpSchedule`,
  the exports, context-menu lookups by id. Only the `Table` reads the sorted copy. Grep each
  source array's readers in each step.
- **Stored sort surprise.** A remembered sort outlives the session. With no reset control
  (Q6), a source-ordered table cannot return to collected order once sorted.

## Pre-existing findings seen while reading (not fixed here; log to #421)

- `ExtensionAttributesView.swift:567-570`: an absent `enabled` shows ✗ and "Disabled"
  (class 2).
- `Services/StaleDeviceService.swift:180`: an absent age sorts as `.days(0)` (least stale)
  (class 2).
- `OutreachView.swift:328`: `Int(age) ?? .max` colours an unparsed age as the most stale
  (class 15).

## Open questions for the owner

1. Patch "by Macs": there is no Macs column. **Recommend:** let the parallel Patch rework
   spec own it. That spec drops "Behind" for a "Macs" column (`PatchStatusRow.total`), and
   the `macs` sort case (most first) lands with that column. Do not add a seventh column here.
2. Devices CSV follows the on-screen sort today. **Recommend:** keep it. It is a view export
   (filters and chosen columns), unlike the full-data exports.
3. Outreach "Copy table data". **Recommend:** follow the on-screen order. It copies the table
   as shown; the CSV export keeps its order.
4. Overview Recent Activity. **Recommend:** leave it out. It is an 8-row preview whose link
   opens the sortable Devices list, and 565 is editing `OverviewView`.
5. `ForEach` row lists (EA coverage, Fleet rows, Mobile findings). **Recommend:** out of scope.
   They are ranked lists, not tables.
6. A reset to the default order. **Recommend:** no control. Tables whose default is a column
   order get back by clicking that header. Collected order on the others carries no meaning
   for the admin.
7. Persist the Devices sort. **Recommend:** no. Links set the Devices sort
   (`DeviceListView.swift:377-383`), and a remembered sort would fight them.
8. The small tables (capped or source-ordered, tens of rows): sort in `body` under the signpost,
   or move them off `body` like Outreach and Reports? **Recommend:** `body`, unless the signpost
   shows one over 16 ms on the large synthetic fleet. Class 18 asks for sorts off the main actor;
   for lists this size the `.task` round trip costs a frame of unsorted rows for no measured gain.

## Review resolution

The plan review of 2026-12-17 (tree 943e1e0f) found one cross-spec MUST-FIX and four SHOULD-FIX
items here. Changed:

- **MUST-FIX, step 1 against the Patch rework.** The Patch titles table is wired once, by the
  rework, under its `patch.titles` ID. Step 1 now wires Health Audit findings, which already
  has a `sortOrder`, and fixes its defects there; step 2 is the rest of Health Audit.
  `defaultTitles` and the Patch PNG export rule are gone (the rework deletes that export). The
  Non-Goals, D4, D7, Testing, Size and the build order follow.
- **SHOULD-FIX, P12 / step 1.** P12 is settled by a click in the running app or by the
  documented `TableColumn(_:sortUsing:)` behaviour, and the step records which; a render
  cannot show a first-click direction.
- **SHOULD-FIX, D4 against step 2.** D4 now says the Audit findings default changes from `name`
  to the shown, localized `label` (`AuditView.swift:617` against `:626`), and the CHANGELOG
  bullet says so.
- **SHOULD-FIX, D1 against the rework.** D1 states that percentage and rank are `number` and
  version is `text` under `localizedStandardCompare`, so neither spec adds a kind.
- **SHOULD-FIX, D8 (class 18).** Outreach and Reports (and Patch titles, in the rework) sort in a
  `.task(id:)` with `Task.detached`, not in `body`. Added P16: Devices already sorts that way
  (`DeviceListComputed.init` → `query.apply` → `sort.sorted`, built in `Task.detached` at
  `DeviceListView.swift:261-265`), which settles the review's open trace. Whether the small
  tables also leave `body` is new open question 8.
