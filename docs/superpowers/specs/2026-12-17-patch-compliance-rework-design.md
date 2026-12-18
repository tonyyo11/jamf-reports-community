# Patch Compliance rework: search, sort, hide titles with no installs, exports, the "Behind" column

*   **Status:** Draft 2026-12-17. Every decision is a recommendation for the owner; nothing is
    decided until he says so. Open questions are listed at the end with a recommended answer.
*   **Date:** 2026-12-17. **Target:** 3.0.
*   **Epic:** #421, "Patch Compliance screen rework" (the first two bullets and the "Days Behind"
    bullet). The other bullets of that item are Non-Goals here.
*   **Host:** the Patch part of "Patch & OS Updates" (`docs/superpowers/specs/2026-12-17-sidebar-3-0-design.md`,
    Host cases table: `.patchUpdates` hosts `.patch`, `.updates`). Built at the tip:
    `PartHostView` routes `.patch` to `PatchView()` (`app/Sources/JamfReports/Views/PartHostView.swift:58`)
    and hands the part header down through the environment (`PartHostView.swift:24`), so
    `PatchView` needs no header parameter.
*   **Depends on:** the sortable-tables spec written in parallel (epic #421, "Sortable columns in
    every in-app table"). This spec assumes it lands one shared sorting seam and calls it
    **`TableSort`** below; whatever name that spec settles is the one the build uses. This spec
    adds no sorting code of its own.
*   **Base:** development tip 943e1e0f. Line numbers are from that tree.
*   **Evidence tags:** **proven** (run, output named), **read** (code, epic or file read, not
    run), **open** (not checked). Nothing was built, run or rendered for this draft.

--------------------------------------------------------------------------------

## Overview

The Patch Titles table on the Patch part lists every `patch-status` title in one fixed order
(lowest share first), with no search, and counts titles nobody has installed in its Total. Its
"Export PNG" draws at most 12 rows on an 848×448 image, and its "Behind" column is the newest
version's age, not how long the fleet has been behind. This design:

1.  Adds a **search field** over title names and a **"Show titles with no installs"** switch,
    off by default, with "N of M shown" whenever the table is narrowed.
2.  Makes every column **sortable** through `TableSort`, with today's order as the default.
3.  **Drops the PNG table export** and exports the table as **CSV and XLSX**, both written from
    the rows the workbook's "Patch Compliance" tab is written from, so the three agree.
4.  **Drops the "Behind" column** (the "Released" column already shows the same date) and puts
    a **Macs** column in its place, which the sort needs.
5.  Puts the **whole table in the HTML report** by widening "Patch titles behind" to every title
    with installs, behind first.

## Premises checked

| # | Premise | Tag | How |
|---|---|---|---|
| P1 | The Patch Titles table has no sort and no search. | read | `Table(sortedTitles)` has no `sortOrder:` (`PatchView.swift:297`); the order is `PatchStatusService.sortsBefore` (`PatchView.swift:387-389`, `PatchStatusService.swift:224-229`); no `TextField` or `.searchable` in the file. |
| P2 | Titles with no installs count toward Total Titles and nowhere else. | read | `totalTitles` is `titles.count` (`PatchStatusService.swift:27-29`); compliant, failing and fleet compliance skip `total == 0` (`PatchStatusService.swift:33-44`, `189-202`). The workbook's Patch Summary Dashboard already writes "Total Patch Titles" with "N with devices" beside it (`CoreDashboard.swift:2651`, `2688-2692`). |
| P3 | Titles with no installs are common on a live server. | read | Epic, "Patch titles that cannot patch": NFR 68 title configurations, 67 with no package; another Jamf Pro 11.34 server 151 titles, 134 with no package. A title with no package is not proof of no installs; how many `patch-status` rows carry `total: 0` on those servers is **open**. |
| P4 | The PNG export is not the full table. | read | It draws `PatchTitlesTableExport` with the first 12 sorted rows and "+ N more titles not shown" (`PatchView.swift:233-234`, `715-729`, `761-856`). The epic says it renders the on-screen table clipped to the window; that described the build before #441's cap. Either way it is not the table. |
| P5 | Only the Patch screen exports a table as PNG; every other PNG export is a chart. | read | `rg -n 'DashboardChartExport.run' -A 8 app/Sources/JamfReports/Views`: Patch Titles (table), Plan State, Open Alerts by Severity, Trends archive, macOS Version Distribution, Compliance Bands (×2), all charts or donuts. |
| P6 | The screen's CSV is not the workbook tab's shape when release dates exist. | read | CSV header is six columns (`PatchStatusService.swift:234`); the tab adds "Latest Released" and "Days Behind" when dates exist (`CoreDashboard.swift:366-367`). The doc row says the CSV matches the sheet (`docs/architecture/app-architecture.md:80`). |
| P7 | No screen exports XLSX today. | read | `rg -n -i xlsx app/Sources/JamfReports/Views`: only Generate, Reports and Settings mention it. The engine's `Workbook`/`Worksheet` (`OOXMLWriter.swift:147`, `266`) can write a one-sheet file. |
| P8 | "Behind" is the newest version's age, and already drops its warn tone at 100%. | read | `PatchReleaseDateService.daysBehind` counts days since the release date (`PatchReleaseDateService.swift:115-120`); the cell shows it for every title and warns only when over 30 days and not all on latest (`PatchView.swift:330-349`, `337-342`). So the epic's "drop the warning colour at 100%" is done; the name and the spoken label ("N days behind the latest release") are not. |
| P9 | The same misnomer is on the velocity rows and the workbook's Patch Velocity tab; the Patch Compliance tab's "Days Behind" is not one. | read | Velocity row `L("\($0)d behind")` from `TitleVelocity.daysBehind` (`PatchView.swift:448`, `PatchVelocityBuilder.swift:19`); Patch Velocity tab writes it for every title (`CoreDashboard.swift:429-430`, `452`). The Patch Compliance tab writes a dash when every Mac is on the newest version (`CoreDashboard.swift:381-390`), so its value is how long the Macs not on it have lacked it. |
| P10 | The Patch Compliance tab's Days Behind counts to the wall clock, not the run's `now`. | read | `PatchReleaseDateService.daysBehind(releaseDate: releaseDate)` takes the default `Date()` (`CoreDashboard.swift:386`) inside a writer that has `now` (`CoreDashboard.swift:350`). Checklist class 14. |
| P11 | The HTML report has no full patch table, and its patch chart caps an unsorted list. | read | "Patch titles behind" lists only titles with `on_other > 0` (`HtmlReport+Sections.swift:332-350`); the chart takes the first 10 titles in collected order (`HtmlReport.swift:410-421`). Checklist class 12. |
| P12 | Jamf School and Protect-only workspaces have no Patch part. | read | `Tab.schoolTabs` has no `.patch` (`WorkspaceStore.swift:1784-1787`); the Protect-only branch keeps no `.patch` (`WorkspaceStore.swift:1952-1958`). A Security Cloud-only workspace takes the Jamf Pro branch and keeps it (`WorkspaceStore.swift:1959-1967`); already flagged in the sidebar spec's Risks, out of scope. |
| P13 | The demo has four patch titles, all with installs, and a title "Example Viewer" with nothing installed on the Deployments card. | read | `DemoData.patchStatus` maps `patchTitleSummary` (`DemoData+Operations.swift:27`, `135-147`); Deployments lists App Installer "Example Viewer" with 0 installed and a source-off patch title of that name (`DemoData+Deployments.swift:29`, `38`). |
| P14 | The `patch-status` row shape. | read | `PatchStatusRow`: `title`, `id`, `on_latest`, `on_other`, `total`, `latest`, `compliance_pct` (`JamfCLIDecoder.swift:178-196`). No vendor field; vendor (`softwareTitlePublisher`) lives only in `patch-title-configurations` (epic, NFR probe 2026-12-06). |
| P15 | The house search pattern and the demo rule for exports. | read | Devices: `TextField(L(...), text:)`, `.roundedBorder`, `.focusSearch` for Command-F (`DeviceListView+Filters.swift:10-15`); its Export CSV is disabled in demo mode with `DemoData.liveOnlyHelp` (`DeviceListView+Filters.swift:273-280`). The Patch CSV export is not disabled in demo (`PatchView.swift:273-281`). |
| P16 | The sorting seam exists. | open | Written in parallel; this spec names what it needs from it (Decision 2). |
| P17 | The workbook's "N with devices" is not a count of titles with installs. It is `measured.count` in `writePatchSummaryDashboard`: rows that pass `hasUsableCounts`, with `total` rescaled by `activeRatio` and rounded, kept only when the rescaled total is above 0. A title with 1 install on a mostly stale fleet rounds to 0 there and drops out. | read | `Engine/CoreDashboard.swift:2620-2653` (`activeRatio`, `adjTotal`, `measured`), the cell at `:2692`. |
| P18 | `ReportEngine.generate` builds its workbook in three lines: the sanitized branding accent, `config.percentFormat`, and `siteScopeNote` from `SiteScope.persisted(dataDir:)`. School generate repeats the first two and sets no site note. | read | `Engine/ReportEngine.swift:120-123`, `:5069-5070`. |

## Goals and Non-Goals

### Goals

*   Any title is findable by name in one step, on a server with 150 titles.
*   Titles with no installs are out of the way by default and one switch away, and the table
    always says how many it is showing of how many.
*   Every column sorts on its value, with today's lowest-share-first order as the default.
*   The table leaves the app whole: CSV and XLSX from the screen, a full table in the HTML report,
    all from the rows the workbook tab is written from.
*   No column calls the newest version's age "behind".

### Non-Goals

*   **Failures only where patch policies exist**, the named policy and the Recent Failures
    window (the epic's third bullet): it needs the `patch-policies` join and its own design.
*   **Velocity the admin chooses**, **compliance on an older version**, the allowed lag, and
    **definitions whose newest entry is another product line**: they hang on the per-version
    history item and the patch-history spec. Only the velocity row's wording changes here
    (Decision 5).
*   **Grouping by vendor or product group** (the epic says optional): `patch-status` has no
    vendor (P14), so it needs a join on `patch-title-configurations`. Flagged.
*   Sorting on other screens' tables: the sortable-tables spec.
*   The Patch Compliance workbook tab's columns and order, other than through the shared row
    builder (Decision 4), which writes the same cells.
*   A new collect, a new jamf-cli call, a new config key.

## Decisions

### Decision 1: what "no installs" means and how it is hidden

*   **Options.** (a) Hide `total == 0` behind a switch, off by default. (b) Hide them always.
    (c) A filter chip like the Compliant and Failing tiles set.
*   **Recommendation: (a).** A title with `total == 0` is one jamf-cli reported with no
    devices, a reported zero, not an absent value, so hiding it is not absent-read-as-zero. The
    switch reads **"Show titles with no installs"** and sits in the card's filter row. When it
    is off and any are hidden, the header's trailing text says "N of M shown", as the tile
    filter does today (`PatchView.swift:268-269`), and it now shows whenever search, the switch
    or a tile filter narrows the table. The switch is screen state, not remembered: no new
    stored value (open question 4).
*   **Total Titles tile** keeps M, all tracked titles, and its sub-line becomes "With installs: N".
    The workbook's "N with devices" beside Total Patch Titles is a different figure (P17): it is
    rescaled by the active ratio and drops a title whose rescaled total rounds to 0. So one
    calculator, `PatchStatusService.titlesWithInstalls(_ rows: [PatchStatusRow]) -> Int`
    (`total > 0`), feeds both: `Snapshot.titlesWithInstalls` reads it for the tile, and
    `writePatchSummaryDashboard` reads it for the cell, which then reads "N with installs"
    (class 1). The bands under it keep counting rescaled rows, so they can sum below N on a
    mostly stale fleet; the cell's comment says so. The cell change is a workbook layout change
    with a CHANGELOG Changed bullet. Compliant, Failing and Fleet Compliance are unchanged: they
    already skip these titles. The active-macs spec also changes `activeRatio`; this figure no
    longer depends on it.
*   Rows with a negative `total` (a planted file, `hasUsableCounts`) are not "no installs" and
    stay listed, as they are today.

### Decision 2: sorting

*   **Options.** (a) Adopt `TableSort` for every column. (b) A local `KeyPathComparator` sort as
    Health Audit has (`AuditView.swift:155`, `616`). (c) Wait for the seam and ship search,
    switch and exports first.
*   **Recommendation: (a)**, with a firm build order: the sortable-tables seam (its steps 1-2)
    lands first, and this spec is not started until it has. There is no fallback to (c): a Macs
    column with no sort is the one thing the column swap exists for. Never a local sort (a
    second calculator is the class the seam exists to remove).
*   **This spec wires the Patch Titles table**, once, here. The sortable-tables spec leaves it
    to this spec and takes Health Audit as its first wired table.
*   **What this spec needs from `TableSort`:** its three kinds, `text`, `number` and `date`.
    A percentage is a `number` (the parsed share), and a version is `text`, which the seam
    compares with `localizedStandardCompare` (16.115 above 16.99). A missing value sorts last in
    both directions; the screen's own order is the default until a header is clicked; the
    chosen column and direction are remembered per table on this Mac under a stable table ID.
    No kind is added to the seam.
*   **Patch Titles columns and keys** (table ID `patch.titles`):

| Column | Key | Kind | Missing |
|---|---|---|---|
| Title | `title` | text | never missing |
| Latest | `latest` | text (`localizedStandardCompare`: 16.115 above 16.99) | blank last |
| Released | the release date parsed by `SOFAFeedService.parseSOFADate` | date | no date last |
| Macs (new) | `total` | number | never missing |
| Compliance | `PatchStatusService.parseCompliancePct` | number (the share) | "N/A"/blank last (class 15) |
| Failures | failing devices for the title | number | no failure scan read: last |

*   **Default order** is `PatchStatusService.sortsBefore` (lowest share first, unmeasured last).
    Clicking Compliance reverses it (100% first), which is the epic's "by compliance (100% first)".
*   Recent Failures and the Version History card are not in scope; the sortable-tables spec
    covers Recent Failures with the other tables.

### Decision 3: search

*   **Options.** (a) A field in the card's filter row matching title names. (b) `.searchable` in
    the toolbar, as Reports and Schedules do. (c) Also match the Latest version.
*   **Recommendation: (a)**, title names only. The toolbar field belongs to the window, and the
    Patch part shares its window with OS Updates, which has no search; a field on the card is
    the Devices pattern (P15). Matching is `localizedStandardContains` (case and diacritics
    ignored), combined with the switch and a tile filter (all must hold). The field takes
    Command-F through `.focusSearch`, as Devices does. With no match, the table is replaced by
    one line, "No titles match", and a Clear button.
*   Prompt "Search titles"; spoken label "Search patch titles".

### Decision 4: exports

*   **PNG.** Drop "Export PNG" for the table, with `exportPatchTitlesTable`,
    `PatchTitlesTableExport`, `pngExportRowCap` and the test that pins the cap
    (`QolOpsScreensTests.swift:33`). The charts keep theirs (P5: no other table export exists).
*   **One row builder.** Move the row logic out of `CoreDashboard.writePatch` into
    `PatchStatusService.complianceRows(_:releaseLookup:now:)`, returning whether release dates
    exist and one row per title (title, latest, on latest, on other, total, compliance text,
    latest released, days behind under the tab's rule: a dash when every Mac is on the newest
    version). `now` is passed in, which closes P10. Three sinks read it:
    *   the workbook tab (`CoreDashboard.writePatch`, same cells, same formats);
    *   the screen CSV (`PatchStatusService.complianceCSV`), which gains "Latest Released" and
        "Days Behind" when dates exist, so it matches the tab as its doc already claims (P6);
    *   the screen XLSX: a one-sheet workbook "Patch Compliance" written by the tab's own sheet
        writer, extracted as `CoreDashboard.writePatchSheet(_:rows:title:subtitle:)` and
        called by `writePatch` and the export alike.
*   **One workbook factory.** The export's workbook is built the way `ReportEngine.generate`
    builds its own (P18): the accent, `percentFormat` and the site-scope note. Copying those
    lines would be a second builder, so they move into one factory,
    `Workbook(config:dataDir:)` in a `Workbook` extension under `Engine/`, which `ReportEngine.generate`
    (`ReportEngine.swift:120-123`) and the export both call. The site note matters: a
    site-limited login's export says so as the workbook does. School generate (`:5069-5070`)
    sets no site note today and keeps its two lines; whether it should use the factory is left
    to School work.
*   **One `now`.** The screen export captures one `Date()` when the button is clicked, after
    the save panel returns, and passes it to `complianceRows` (Days Behind) and to the file name
    and toast, so the file never disagrees with itself (class 14).
*   **Which rows and in which order. Options.** (a) Every title, collected order, as today. (b)
    The listed rows (search, switch and tile filter applied) in collected order. (c) The listed
    rows in the screen's sort order.
*   **Recommendation: (b).** Devices exports the listed devices (P15), and the sortable-tables
    item says exports keep their order, so a CSV and the workbook tab agree row for row. The
    toast says "Exported N of M patch titles to <file>" when narrowed (open question 3).
*   **Buttons.** "Export CSV" stays; "Export XLSX" takes the PNG button's place, so the header
    row keeps its width. Both are disabled in demo mode with `DemoData.liveOnlyHelp`, as Devices
    is (class 10); the CSV export works in demo today, so this is a change (open question 7).
*   Both run inside `Localization.english` (today's CSV does, `PatchView.swift:744`) and write
    off the main actor after the save panel returns (class 18). Escapes stay at their sinks:
    `StaleDeviceService.csvField` for CSV, `CellValue.safe` for XLSX (class 11).

### Decision 5: the "Behind" column

*   **Options.** (a) Rename the header ("Age", or the epic's "Newest released"). (b) Measure how
    long the fleet has been behind (needs the per-version history item). (c) Drop the column.
*   **Recommendation: (c).** "Newest released" is what the Released column next to it already
    shows; the age is the same fact as a count, and sorting by Released gives the same order.
    The Released cell's help and spoken label add the age ("Released Apr 16, 2026, 20 days
    ago"; singular and plural as two whole strings). The warn tone goes with the column: it had
    no glyph (class 20) and the Compliance cell carries the status. The freed width (46-56 pt,
    `PatchView.swift:349`) takes the Macs column the sort needs; the card stays at six
    columns, the count the 640 pt comment allows (`PatchView.swift:293-310`).
*   **Siblings of the same misnomer** (grep in the class-sweep block below):
    *   the velocity row's "Nd behind" becomes "released Nd ago" (wording only; the card's
        rework is a Non-Goal);
    *   the workbook's **Patch Velocity** tab column "Days Behind" becomes **"Days Since
        Release"**: it is filled for every title (P9). Workbook layout change, CHANGELOG
        Changed bullet; the CSV folder output carries the same header (open question 2);
    *   the workbook's **Patch Compliance** tab keeps "Days Behind": it is blank once every Mac
        is on the newest version, so its value is time behind (P9).
*   The velocity property `TitleVelocity.daysBehind` keeps its name: renaming it touches the
    builder, the tab and tests for no change a user sees.

### Decision 6: the table in the HTML report

*   **Options.** (a) Widen "Patch titles behind" (`patch_queue`) to every title with installs.
    (b) A new `patch_titles` section. (c) Leave the report alone; the workbook has the tab.
*   **Recommendation: (a).** No template, section key, anchor or "Needs attention" link changes
    (`HtmlReport+Glance.swift:183`, `277-281`). Rows: titles with `total > 0`, behind first
    (most Macs on another version first, as today), then fully patched titles by name; columns
    as today (Title, Latest Version, Behind, Total, Compliance; "Behind" there counts Macs on
    another version, which is behind). The capped table shows ten and the rest behind "Show
    all" (`renderCappedTable`). Heading "Patch titles (N behind of M)"; the appendix label
    becomes "Patch titles" (`HtmlReport+Layout.swift:38`). Its omitted reason for "nobody is
    behind" goes away; "no patch-status snapshot" and "no title has installs" stay. HTML report
    change, CHANGELOG Changed bullet.
*   **The chart's cap** (P11, class 12): the ten bars become the ten lowest shares, titled
    "Patch compliance (10 lowest of N titles)". Two lines, in the same group, same change.

### Decision 7: demo data

*   **Options.** (a) Add "Example Viewer" with `total: 0` to `DemoData.patchStatus` only. (b)
    Add it to `patchTitleSummary`. (c) No demo change.
*   **Recommendation: (a).** It is the title the Deployments card already shows with nothing
    installed and its source off (P13), so the demo tells one story. `patchTitleSummary` feeds
    the Devices snapshot, the daily summaries and the Data Sources log line
    (`DemoData.swift:384`, `DemoData+Admin.swift:224`); leaving it alone keeps every other
    screen's figures. A `total: 0` title joins neither sum, so Fleet Compliance stays 87.5%
    (`DemoData+Operations.swift:18-22`); a test pins that. Total Titles reads 5, "With installs: 4";
    the switch hides one. Its `compliance_pct` is "N/A", the text jamf-cli gives an unmeasured
    title (`PatchStatusService.swift:215-221`); the ID scheme (`patchTitleID`) is by position in
    `patchTitles`, so the new title gets a fixed ID outside that list (open question 6).

## What each workspace gets

| Workspace | Patch part | Search, switch, sort | Exports | HTML report |
|---|---|---|---|---|
| Jamf Pro | Yes | Yes | CSV, XLSX | Widened "Patch titles" table, sorted chart |
| Jamf School | No Patch part (P12); OPERATIONS is not drawn (sidebar spec, School) | n/a | n/a | School reports have no patch sections; unchanged |
| Protect-only | No Patch part (P12) | n/a | n/a | No `patch-status`, so the section is omitted with its reason, as today |
| Security Cloud-only | The Patch part is offered and shows its empty state (P12, flagged, not changed here) | Not drawn: the controls sit inside the titles card, which an empty snapshot does not draw (`PatchView.swift:58-62`) | Not drawn | As Protect-only |
| Demo (Jamf Pro) | Yes, five titles, one with no installs | Yes | Disabled with `DemoData.liveOnlyHelp` | The demo generates no report; unchanged |
| Demo (School) | No Patch part | n/a | n/a | n/a |

Product gates: every new element (field, switch, Macs column, XLSX button) lives inside the
titles card, which draws only when the Patch part is available and `snapshot.totalTitles > 0`,
so no new gate is needed beyond `TabVisibility.limited(to:)`. The checklist's class 4 entry
points (CLI, scheduled runs, Generate) gain nothing from this change; the HTML change runs only
where `patch-status` was collected, which is Jamf Pro.

## Localization

*   New GUI keys, through `L()` or a `LocalizedStringKey` literal, seven languages: "Search
    titles", "Search patch titles", "Show titles with no installs", "With installs: \(n)",
    "No titles match", "Clear", "Macs", "\(n) Mac"/"\(n) Macs" (spoken), "Released \(date),
    \(n) day ago"/"... days ago", "released \(n)d ago", "Export XLSX", its help and spoken
    label, "Export Patch Compliance XLSX" (panel title), "Exported \(n) of \(m) patch titles to
    \(file)". Keys that go: "Export PNG" (this card's), the "Behind" header, "\(n) day(s) behind
    the latest release", "Days behind unavailable", "\(n)d behind", "+ \(n) more titles not
    shown". `sync-strings.zsh --prune-stale` drops them.
*   Stays English: the CSV and XLSX (column names are values readers key on), the workbook
    tabs, the HTML report, log lines. Search text is matched against title names and never
    wrapped (class 17).
*   The 640 pt width test (`LocalizationLayoutTests`) renders the Patch part in every language;
    the filter row wraps (`WrappingRow`, as Devices) rather than widening the page.

## Testing

*   **Listed rows** (`PatchView.listed(_:filter:search:showEmpty:)`, `nonisolated static`, as
    `titles(_:in:)` is): search ignores case and diacritics; the switch hides `total == 0` and
    not a negative total; search, switch and tile filter combine; "N of M" counts.
*   **Rows** (`PatchStatusService.complianceRows`): no release dates gives six columns; dates
    give eight; Days Behind is a dash at 100% and when every Mac is on latest; `now` is used,
    not the clock (a fixed `now` and a release date one day before it gives 1).
*   **CSV**: the header with and without dates; formula-injection cells stay neutralized
    (existing `PatchStatusServiceTests.swift:264-308`, header assertions updated).
*   **XLSX**: write to a temporary file, open the archive and read the sheet's header row and
    one data row; the same rows as `writePatch` writes for the same input.
*   **Titles with installs**: the tile and the Patch Summary Dashboard cell give the same N for
    a fixture with a 1-install title and an active ratio of 0.1 (the old cell dropped it).
*   **XLSX factory**: `Workbook(config:dataDir:)` with a persisted site scope sets
    `siteScopeNote`; `ReportEngine.generate` output is unchanged (`format-diff`).
*   **Workbook**: Patch Velocity tab header "Days Since Release"; Patch Compliance tab unchanged
    for a fixture (`CoreDashboardTests`); the CSV folder output's header follows
    (`CSVFolderTests`).
*   **HTML**: "Patch titles" lists fully patched titles after behind ones, leaves out
    `total == 0`, heading counts; the chart takes the ten lowest; `HtmlAbsentCountTests` and
    `HtmlSectionTests` updated for the new heading and the removed omission reason.
*   **Demo**: Fleet Compliance still 87.5% with the zero-install title; Total Titles 5, with
    installs 4.
*   **Sort**: the seam's own tests cover kinds; here one test per Patch column key: version order
    (16.115 above 16.99), "N/A" last both ways, no date last both ways, no failure scan last.
*   `LocalizationCatalogTests`, `testNoTranslatedTextReachesAReportOrItsLog` (the exports run
    under `Localization.english`), `LocalizationLayoutTests` at 640 pt.
*   **Visual:** `render-previews` on the `PatchView` preview, dark, demo, at
    `PageScaffold.minSupportedWidth`; commit body marked `DRAFT — needs visual verification`.
    `PatchView.swift` has eight recent layout commits for the 640 pt fit
    (`git log --oneline -8 -- app/Sources/JamfReports/Views/PatchView.swift`), so the column
    swap is checked at 640 pt with the seam's sort indicator drawn.
*   `verify` skill on the committed fixtures (a workbook and an HTML report come out), and
    `format-diff` against the base: the diff shows only the Patch Velocity header, the "with
    installs" cell, the CSV's two columns and the HTML patch section.
*   `swift build --build-tests` in the Swift 6.1 CI-parity VM before push.

## Detailed Implementation Plan

1.  **Row builder.** Add `PatchStatusService.titlesWithInstalls(_:)`, read by
    `Snapshot.titlesWithInstalls` and by the "N with installs" cell in
    `writePatchSummaryDashboard` (`CoreDashboard.swift:2692`). Add
    `PatchStatusService.ComplianceRow` and `complianceRows(_:releaseLookup:now:)`,
    moving the release-date and below-full logic from `CoreDashboard.writePatch`
    (`CoreDashboard.swift:341-391`); pass `now`. Extract `CoreDashboard.writePatchSheet(_:rows:title:subtitle:)`
    (widths, header row, cells, `colorForPct` formats) and call it from `writePatch`. Rewrite
    `complianceCSV` over the rows.
    Files: `Services/PatchStatusService.swift`, `Engine/CoreDashboard.swift`,
    `Tests/.../PatchStatusServiceTests.swift`, `Tests/.../Engine/CoreDashboardTests.swift`.
2.  **Listed rows and search.** Add `PatchView.listed(...)`; the search field, the switch and the
    widened "N of M shown" in `patchTitlesCard`; the no-match line; `.focusSearch`; the Total
    Titles sub-line. Files: `Views/PatchView.swift`, `Tests/.../QolOpsScreensTests.swift`.
3.  **Columns.** Remove the Behind column; add Macs; Released help and spoken label with the age;
    velocity row wording. Files: `Views/PatchView.swift`.
4.  **Sort.** Adopt `TableSort` with table ID `patch.titles` and the keys in Decision 2; the
    default is `sortsBefore`. Files: `Views/PatchView.swift`, the seam's test file for the Patch
    keys. The seam has merged before step 1 starts (Decision 2).
5.  **Exports.** Delete the PNG export and `PatchTitlesTableExport`; add the
    `Workbook(config:dataDir:)` factory and call it from `ReportEngine.generate`; add Export XLSX
    through the factory and `writePatchSheet`; one `now` per click; listed rows in collected
    order; demo disabling; off-main writes; toast.
    Files: `Views/PatchView.swift`, `Tests/.../QolOpsScreensTests.swift` (drop the cap
    assertion), a new XLSX export test in `PatchStatusServiceTests.swift`.
6.  **Workbook Patch Velocity header.** "Days Behind" to "Days Since Release"
    (`CoreDashboard.swift:429-430`). Files: `Engine/CoreDashboard.swift`,
    `Tests/.../Engine/CoreDashboardTests.swift`, `Tests/.../Engine/CSVFolderTests.swift` where
    it pins the header, any golden workbook fixture that carries it (regenerate, check the diff).
7.  **HTML.** Widen `buildPatchQueue`; sort the chart before its cap; appendix label. Files:
    `Engine/HtmlReport+Sections.swift`, `Engine/HtmlReport.swift`, `Engine/HtmlReport+Layout.swift`,
    `Tests/.../Engine/HtmlSectionTests.swift`, `Tests/.../Engine/HtmlReportTests.swift`,
    `Tests/.../HtmlAbsentCountTests.swift`.
8.  **Demo.** Add the zero-install "Example Viewer" to `DemoData.patchStatus` and its release
    lookup left without a date. Files: `Models/DemoData+Operations.swift`, a demo agreement test.
9.  **Strings.** `app/scripts/sync-strings.zsh --prune-stale`; translate the new keys in seven
    languages with `app/Localization/glossary.md`. Files: `app/Localization/Localizable.xcstrings`.
10. **Docs.** `docs/architecture/app-architecture.md` rows for `PatchStatusService` (rows
    builder, CSV shape, XLSX) and `PatchReleaseDateService` (the Days Behind column now only on
    the workbook tab); `docs/wiki/03-App-Dashboards.md` Patch Compliance entry (search, switch,
    sort, CSV and XLSX, no "failures drawer", no "Days Behind" column on screen);
    `docs/wiki/06b-Patch-Velocity.md` lines 9, 14 and 31 (the screen column is gone; the
    workbook column's new name); `CHANGELOG.md` Unreleased: Added (search, switch, sort, XLSX
    export), Changed (Patch Velocity tab column renamed; the Patch Summary Dashboard counts
    titles "with installs" as the screen does; Patch Compliance CSV gains two columns
    when release dates are collected; the HTML report's patch table lists every title with
    installs and its chart shows the ten lowest; the screen's PNG table export and Behind
    column removed; Patch exports are not offered in demo mode).
11. **Gates.** `class-sweep --changed <base>`; render-previews; the 6.1 VM build; `verify`;
    `format-diff`.

**Class-sweep greps for the PR body:**

```
rg -n 'DashboardChartExport.run' -A 8 app/Sources/JamfReports/Views          # table PNG exports: Patch only
rg -n -i 'days behind|d behind|daysBehind' app/Sources --glob '!*.xcstrings'   # the misnomer's sites
rg -n '\.prefix\(' app/Sources/JamfReports/Engine/HtmlReport*.swift            # capped lists: the patch chart is the unsorted one
rg -n 'daysBehind\(releaseDate: [a-zA-Z]+\)' app/Sources                       # Days Behind counting to Date()
```

## Size and overlap

**Size: M.** One screen, one extracted writer, one HTML section, a demo row, about fifteen
catalog keys in seven languages.

| In-flight work | Overlap |
|---|---|
| Issue 565 (unmanaged exclusion: `ReportEngine`, `SummaryJSONParser`, `TrendStore`, `ChartRenderer`, `DeviceInventoryService`, `FleetDeviceStore`, `OverviewView`, `ConfigView`, `CHANGELOG`) | `CHANGELOG.md` only (section-aware merge, `changelog-union`). This design reads `ReportEngine`'s accent rule and does not edit the file. If 565 excludes unmanaged Macs from patch figures, it does so upstream of `patch-status` rows or in the summary; `PatchStatusService` is not in its list (open to check when 565's diff exists). |
| Sortable-tables spec | `PatchView.swift`'s Table; this spec depends on its seam (build order: seam first). |
| 3.0 UI/UX review pass (decision log 2026-12-17) | Every screen, `PatchView.swift` included; its findings land in one batch, so this lands before that batch or is reviewed in it. |
| The epic's other Patch rework bullets (failures, velocity, older-version compliance, other product line) | Same file, later; nothing here blocks them. The velocity wording change is the only touch. |
| `Localizable.xcstrings`, `docs/architecture/app-architecture.md` | Touched by most branches; merge by key and by row, `--prune-stale` after others land. |

## Risks

*   **640 pt fit.** The table was fitted to 640 pt over eight commits; a sort indicator on six
    headers may push a header past its column in German or French. Caught by
    `LocalizationLayoutTests` and the renders; the fallback is a narrower Released column, not
    a seventh column.
*   **Readers of the Patch Velocity tab or the CSV** keyed on "Days Behind" or on six CSV
    columns. Announced in the CHANGELOG; the Patch Compliance tab, the one most readers use, is
    unchanged.
*   **A template that used "Patch titles behind"** as a to-do list now gets fully patched titles
    after the behind ones. The first ten rows are the same whenever ten or more are behind.
*   **The seam is late.** Then this spec waits (Decision 2); nothing ships without the sort.
*   **P3 is open.** If live `patch-status` lists few `total: 0` rows, the switch hides little; it
    costs one control.
*   **Demo ID.** The zero-install demo title needs an ID that `patchTitleID` does not assign; a
    collision would give it another title's release date in `patchReleaseLookup`.

## Open questions for the owner

1.  Drop the screen's "Behind" column and put Macs in its place, or keep it renamed "Age"?
    **Recommended: drop it** (Decision 5).
2.  Rename the workbook's Patch Velocity column "Days Behind" to "Days Since Release" in this
    change, keeping the Patch Compliance tab's "Days Behind"? **Recommended: yes**, with a
    Changed bullet.
3.  Do the screen exports take the listed rows (search, switch, tile filter) in collected order,
    or every title always? **Recommended: listed rows, collected order** (Decision 4).
4.  Should "Show titles with no installs" be remembered on this Mac? **Recommended: no**; off on
    every visit until someone asks.
5.  Widen the HTML "Patch titles behind" section to every title with installs, rather than add
    a section? **Recommended: widen it** (Decision 6).
6.  Add a zero-install "Example Viewer" to the demo's Patch titles only? **Recommended: yes**
    (Decision 7).
7.  Disable the Patch exports in demo mode, as Devices does, though the CSV works in demo today?
    **Recommended: yes**.
8.  Fix the HTML chart's unsorted "first 10" cap in the same change? **Recommended: yes**, two
    lines in the same group.
9.  Grouping by vendor needs a join on `patch-title-configurations`; leave it out of 3.0?
    **Recommended: leave it out**, keep it on the epic.

## Review resolution

The plan review of 2026-12-17 (tree 943e1e0f) found one MUST-FIX and three SHOULD-FIX items here,
plus one cross-spec MUST-FIX with sortable-tables. Changed:

- **MUST-FIX, Decision 1.** The claim that "With installs: N" equals the workbook's figure was
  wrong. Added P17 (the workbook's "N with devices" is the rescaled `measured.count`, checked at
  `Engine/CoreDashboard.swift:2620-2653`, `:2692`). Decision 1 now has one calculator,
  `PatchStatusService.titlesWithInstalls`, read by the tile and the workbook cell, with a
  Changed bullet. Step 1, Testing and the CHANGELOG step follow.
- **SHOULD-FIX, Decision 4 (factory).** Added P18. The export's workbook comes from one factory,
  `Workbook(config:dataDir:)`, which `ReportEngine.generate` also calls, so the site-scope note
  is not lost. Step 5 and Testing follow.
- **SHOULD-FIX, Decision 4 (`now`).** One instant, captured at the click, feeds Days Behind,
  the file name and the toast (class 14).
- **SHOULD-FIX, Decision 2 / step 4.** The build order is firm: the seam lands first, fallback
  (c) is gone, and the "seam is late" risk now says the spec waits.
- **Cross-spec MUST-FIX (with sortable-tables).** This spec alone wires the Patch Titles table
  (`patch.titles`). Its key kinds now use the seam's three: percentage is `number`, version is
  `text` under `localizedStandardCompare`.
- **CONSIDER, Decision 6.** No change: the review confirmed the "under 50%" attention link counts
  from `patchStatus`, not the section rows.
