# Leaving unmanaged devices out of the app's figures

*   **Author:** the controller, for the owner.
*   **Status:** Draft 2026-12-17, revised after the design, implementation-readiness,
    codebase-details and zoom-out reviews (see "Review resolution" at the end). No open owner
    question: the decisions follow the owner's standing rulings.
*   **Decisions:** each decision carries a recommendation; the rest of the document is written to
    those recommendations. `[Dn]` marks what changes if Decision n goes the other way.
*   **Date:** 2026-12-17
*   **Target:** the beta after the one now being prepared (see "Size and fit").
*   **Request:** the public feature request "There should be a configuration to allow the
    exclusion of unmanaged devices from the app (generated reports and dashboards). Once
    exclusion is enabled, stats should not include unmanaged devices." Area: dashboards and
    screens. Product: Jamf Pro. It helps every Jamf Pro workspace, not one organisation.
*   **Evidence tags:** **proven** means a command was run and its output read; **read** means the
    code was read (by the three code maps behind this document, which reported line numbers at
    the base commit) and nothing was run; **open** means not checked.

--------------------------------------------------------------------------------

## Overview

Today every count and share the app prints about Macs includes Macs that Jamf Pro marks
unmanaged, and every mobile share includes unmanaged mobile devices. An admin whose fleet carries
devices they do not manage (loaners, shared kiosks, devices kept in inventory only) sees
percentages that can never reach 100.

This design adds:

1.  A **setting**, `devices.exclude_unmanaged` (default off), with a switch in Settings that writes
    it to `config.yaml`.
2.  A **scope seam**: one predicate that says a device is unmanaged, and one partition function
    that returns the devices a figure counts and how many it left out, applied after load at each
    of the four families that read device data (summary writer, workbook, HTML report and PDF, GUI),
    for Jamf Pro and Jamf School alike.
3.  A **disclosure** on every surface that drops devices: "N unmanaged left out", never a silent
    drop and never a zero.
4.  A **basis marker** on the daily summary, so Trends, alerts, rollups and period reports read a
    flip of the switch as a change of definition and not as a fall in the fleet.

With the switch off, generated outputs do not change (Decision 9 and "Testing").

Terms used below:

| Term | Meaning |
|---|---|
| Scope | The set of devices a figure counts: the whole fleet, or the fleet without unmanaged devices. |
| Unmanaged | A device whose Jamf Pro managed flag is explicitly false (Decision 2). |
| Unknown | A device whose managed flag is absent or unreadable. It is kept and counted apart. |
| Left out | A device the scope removed from a figure. Counted, shown, never hidden. |
| Recountable figure | A figure computed from per-device rows the app holds, so it can follow the scope. |
| Aggregate figure | A figure jamf-cli or Jamf Pro computes over the whole fleet and the app prints as given. |
| Family | One of the four read paths of device data (section 1 of the Design). |
| Basis marker | `DailySummary.fleetScope`, recorded only on days written with the switch on. |

## Premises checked

Paths are under `app/Sources/JamfReports/` unless they start with `app/`, `docs/` or `config`.

1.  **There is no single seam for "which devices count".** **Read:** collect writes raw jamf-cli
    JSON per kind through one function (`Engine/ReportEngine.swift:5717`), and every output then
    re-reads those snapshots through its own loader: `ReportEngine.cachedData`
    (`Engine/ReportEngine.swift:832`) for the summary, `CoreDashboard.latestSnapshot`,
    `loadLatestJSON` and `loadLatestTyped` (`Engine/CoreDashboard.swift:3763-3880`) for the
    workbook, `HtmlReport.loadInputs` (`Engine/HtmlReport+Inputs.swift:104-245`) for the HTML
    report (the PDF is the same HTML), and `DeviceInventoryService.load`,
    `MobileFleetService.load` and `FleetDeviceStore.derive` for the screens. Four direct-directory
    readers of `computers/` and the stale recount read a fifth way (Design, section 2, item 5).
2.  **The inactive-device exclusion the config comment describes does not exist.**
    `config.example.yaml:799-802` says stale Macs "are treated as inactive and excluded from
    compliance/security agent counts". **Read:** stale is a measure (`staleCount`) and a
    subtraction (`activeDeviceCount = totalDevices - staleCount`, `Models/Models.swift:1608`);
    agent and compliance counts run over the whole fleet (`SecurityScoreInputs` agent measure,
    `SecurityAgentCoverage.percent(fleet: totalDevices)`, `MSCPComplianceService.swift:62`). No
    `filter { !isStale }` over a population feeds those counts. This design does not build on the
    sentence, and Decision 10 says what to do about it.
3.  **There is no shared "is unmanaged" for Macs.** `BinaryMissing.managed(_:)` and `isUnmanaged(_:)`
    (`Models/BinaryMissing.swift:37-47`) are the one text parser (true, yes, 1, Managed against
    false, no, 0, Unmanaged; anything else is nil). Two models already call it, inside the two-term test "has the binary and is not unmanaged"
    (`Models/ManagementHealth.swift:193-195`, `Models/EnrollmentSafetyNet.swift:184-186`), so
    Management Health already leaves unmanaged Macs out and the scope does not change it. One
    workbook site computes "unmanaged" as `total - managedCount`, which counts a Mac with no flag
    as unmanaged (`Engine/CoreDashboard.swift:1693,1708`); `:3578-3581` is the managed share
    `managedCount / deviceTotal`, the same absent-as-not-managed class. The archived epics plan already flags this (`docs/superpowers/archive/plans/2026-10-01-epics-207-226-mechanical-items.md:53`, the absent-is-not-zero class).
4.  **`totalDevices` is not computed from rows.** **Read:** it is the `security` summary's
    `total_devices` (`Engine/ReportEngine.swift:881-886`), else the sum of `inventory-summary`
    rows (`:919-922`). `SecurityDevice` rows carry no managed flag (`Engine/JamfCLIDecoder.swift:94`).
    `SecurityFleetCounts.build` (`Models/SecurityFleetCounts.swift:131,183`) takes the summary's
    total and per-control on-counts as its base and uses device rows only to override them. Every
    Mac percentage divides by `totalDevices`.
5.  **Which flag exists where.** **Read:** `computers` rows carry it as text, read by one function
    (`DeviceInventoryService.managedFlag(ofComputer:)`, `Services/DeviceInventoryService.swift:148`,
    the first of `general.remoteManagement.managed`, `general.managed`, `isManaged`, `managed`);
    `device-compliance` rows carry `managed: Bool?` (`Engine/JamfCLIDecoder.swift:452,489`); the
    mobile inventory carries `general.managed: Bool?` (`:1074`). `security`, `ea-results`,
    `patch-status`, `inventory-summary` and `overview` carry none. The summary reads
    mobile from the `mobile-devices-list` file, which the current collect writes with the general
    section, so it carries `general.managed` (`Engine/ReportEngine.swift:930-937`); the same bytes
    are decoded twice, as light rows for the count (`MobileFleetService.deviceCount`,
    `Services/MobileFleetService.swift:638`, flat `MobileDeviceListRow` `:1153`, no flag) and as
    inventory items for the figures (`MobileSummary.fromMobileDevicesList`, which drops rows
    `reportsPosture` refuses, `Models/MobileSummary.swift:185-195`). Only an old flat snapshot has
    no flag at all.
6.  **`computers` and `device-compliance` can disagree on one Mac, and the merge already picks
    one.** **Read:** `DeviceInventoryRecord.merge` takes `firstNonEmpty(managedState, other.managedState)`
    (`Models/Models.swift:612`) and `DeviceInventoryService.loadFromDisk` loads `computers` first, so
    the `computers` text wins when it is non-empty, whether or not it parses. Decision 5 makes the
    scope use exactly that rule on raw rows, so the merge is not touched.
7.  **Unmanaged is an input to "Jamf binary missing", and the app must keep seeing those Macs.**
    **Read:** `BinaryMissing.isMissing` is never checked in AND (unmanaged OR never inventoried)
    (`Models/BinaryMissing.swift:30-33`). Binary missing drives the Stale and Outreach tiers
    (`Services/StaleDeviceService.swift:137-152`), the HTML attention items
    (`Engine/HtmlReport+Glance.swift:119-240`, `+Sections.swift:184`), the workbook computers
    sheet (`Engine/CoreDashboard.swift:1516`), `FleetDeviceStore` (`:223,252,791-793`) and the
    enrollment safety net. A filter under any of those readers silently deletes the finding.
    The docs agree: unmanaged is not binary missing
    (`docs/architecture/collect-and-config.md:170`).
8.  **Sites that need the unfiltered fleet, by design.** **Read:** `FleetState.presence`
    (`Engine/ReportEngine+FleetSides.swift:31-60`, jamf-cli's Managed + Unmanaged Computers and
    Devices; it gates which sides a collect skips, `ReportEngine+CollectSkip.swift`),
    `MobileFleetService.deviceCount` at `ReportEngine+FleetSides.swift:98` (collect planning),
    `SiteScope.evaluate` (`Models/SiteScope.swift:30-36,70-87`, compares managed rows seen with the
    overview's Managed Computers) and the device-scan target list
    (`Engine/ReportEngine+DeviceScan.swift:263`).
9.  **No change log exists in the tree.** **Proven:** `rg -l ChangeLog app/Sources` finds nothing.
    The approved change-log design (`docs/superpowers/specs/2026-12-13-change-log-design.md`) is
    not built. When it is, it reads the unfiltered `computers` rows and removes a device's lines
    when the device leaves the fleet; a scope applied under its reader would turn a flip of this
    switch into a mass departure and delete history. This design therefore never filters below a
    reader that records history (Decision 3 rejects a collect-time rewrite for this reason too).
10. **Whether the security summary's total equals Managed + Unmanaged Computers is open.**
    **Proven:** the committed fixture `overview.json` reads Managed Computers 101 and Unmanaged
    Computers 0, and the fixture `security.json` summary reads `total_devices` 101. That agrees
    only because the unmanaged count is zero; it cannot show equality. **Measured (Step 1, proven,
    2026-12-17, the saved NFR Pro workspace, read only, aggregates only):** the workspace has 5 Macs,
    all managed (overview Managed Computers 5, Unmanaged Computers 0; `security` `total_devices` 5),
    1 mobile device. The snapshot holds no unmanaged Mac, so it cannot say whether `total_devices`
    equals Managed + Unmanaged or Managed alone. `keptMacTotal` therefore keeps its "already
    excludes" branch (Decision 4) and the question stays **open** until a snapshot with an unmanaged
    Mac is read. What the snapshot does show: the 5 `security` `device` rows are the whole fleet
    (5 of 5 join to `computers` by serial, and each row carries a value for every control, not only
    failures); the `computers` and `device-compliance` managed flags agree on 5 of 5 (so how often
    they disagree is unmeasured, **open**); `FileVault` reads empty (not reported) on all 5 device
    rows; `ea-results` rows carry the device name, the EA name and the value, no Jamf ID and no
    serial (340 rows over 5 Macs).
11. **`freshSummaryIsBetter` can keep a stale basis.** **Read** (`Engine/ReportEngine.swift:589-640`):
    a run that lands no live source keeps the same-day summary unless it offers one of the listed
    upgrades. Flipping the switch and re-running without a fresh collect would keep the day's old
    basis. Step 3 adds a scope-differs upgrade.
12. **Figures that stop meaning anything under the scope.** The Compliance Posture KPI
    "Device Compliance (managed %)" (`Engine/CoreDashboard.swift:3576-3592`) is `managedCount /
    deviceTotal` over every `device-compliance` row. Kept rows still include Macs with no managed
    state, so under the scope it is managed over (managed + unknown), near 100 but not 100.
    `SecurityCoverage.Line.managed` and its "missing a layer" count
    (`Services/SecurityCoverage.swift:245-250`) have the same shape. Decision 6 says what shows
    instead.
13. **Demo.** **Read:** every demo Mac is "Managed" (`Models/DemoData.swift:422`,
    `DemoData+Security.swift:199`); demo mobile devices 10 and 20 are unmanaged
    (`managed: i % 10 != 0`, `Models/DemoData+Mobile.swift:114`), so 23 of 25 are managed.
    `DemoData.mobileDeviceCount = 25` is a constant read at `OverviewView+Sections.swift:34`,
    `PresentSnapshotBuilder.swift:173`, `DemoData+Summaries.swift:265` and
    `DemoData+SecurityCloud.swift:15-59` (the Security Cloud gap set is indexed 1 to 25); the
    generator loop `DemoData+Mobile.swift:51` stays on the constant, since it makes the 25.
    The Config screen's controls are not disabled in demo: only View YAML and Save are
    (`Views/ConfigView.swift:389-395`, comment "Demo edits apply on screen"), and
    `WorkspaceStore.deviceRules` builds `DeviceRules` from the in-memory `configState`
    (`Services/WorkspaceStore+Devices.swift:6-17`), so an in-memory demo toggle already re-derives
    the Devices screen.
14. **School has its own flag and its own membership seam.** **Read:** `SchoolFleetService.Device.isManaged`
    (`Services/SchoolFleetService.swift:26`) and `partitionFleet`
    (`:239`, trashed rows counted apart), called at eight sites (`SchoolDashboard.swift:259,486,528,560,597`,
    `SchoolFleetService.swift:165,208`, `Engine/ReportEngine+SchoolDeviceScan.swift:115`). The
    School summary counts every non-trashed Mac in `totalDevices` and passes every mobile device to
    `MobileSummary.build` (`Engine/ReportEngine+SchoolSummary.swift:19-41`), so School has the same
    problem as Pro and a cheaper cut point (the trash rule). `FleetDeviceConverters.swift:140`
    already gives School devices the `.managed` reading the screens use.

## The Problem

*   **Shares that cannot reach 100%.** A fleet with 40 unmanaged Macs of 600 shows FileVault,
    OS currency and agent coverage out of 600, though the admin has no control over those 40.
*   **No way to ask for the managed fleet.** There is no setting. The only unmanaged-aware code
    (Management Health, the enrollment safety net, Stale tiers for binary-missing Macs) excludes
    unmanaged Macs inconsistently and for its own reasons.
*   **The same fleet is counted by more than 40 calculators.** The `totalDevices` field alone is
    read at about 250 sites (**read**, `rg` count in the config map). A setting that filtered one
    reader would leave the Overview, the workbook, the HTML report and the Devices screen
    disagreeing about how many devices there are.
*   **Pre-aggregated figures cannot be filtered.** Patch coverage per title, OS counts from
    `inventory-summary`, the Fleet Overview rows and the Platform benchmark results are computed
    over the whole fleet before the app sees them.

## Goals

*   **One definition, one seam.** One predicate says "unmanaged"; one partition returns the
    counted devices, the left-out count and the unknown count. Every recountable figure on every
    surface goes through it. Check: the agreement test in "Testing" computes one fixture fleet on
    the summary, the workbook, the HTML report and the Devices screen and compares the totals.
*   **Off means unchanged.** With `devices.exclude_unmanaged` absent or false, `summary.json`, the
    workbook, the CSV folder, the HTML report and the CLI output are byte-identical to the base
    commit's, apart from the generated-at stamps. Check: `FleetScopeDefaultOffTests` (Testing)
    compares them to goldens generated at the base commit over a fixture that has unmanaged and
    unknown devices; `format-diff` is the second check for sheet names, headers, headings, CLI help,
    config keys and catalog keys (it does not read `summary.json` or cell values). It shows one new
    config key and new string-catalog keys; those are expected.
*   **Every drop is disclosed.** Each surface that left devices out says how many and of what
    kind. A figure that cannot follow the scope says it still includes them (Decision 4).
*   **The history is honest.** A flip of the switch is a marked change of definition, not a fall.
*   **The setting is in the app.** A Settings switch writes `config.yaml`; no hand edit is a
    workaround.
*   **Portable.** Nothing in the design names an organisation, a server or a custom field.

## Non-Goals

*   Recounting past days to the new setting (Future Improvements; Decision 8 says why not now).
*   Filtering the Devices list itself (Decision 1: it stays the inventory).
*   Splitting jamf-cli aggregates (patch title totals, `overview` rows, Platform benchmark results)
    by managed state; they stay whole-fleet and say so.
*   Changing which Macs a collect scans or which sides it skips (Decision 7).
*   Fixing the `total - managed` arithmetic that counts an absent flag as unmanaged: that changes
    default outputs, so it is flagged, not fixed here (Decision 2).
*   A command-line flag for the setting. The CLI and scheduled runs read `config.yaml` like every
    other setting; one more way to set it is not needed.
*   Hiding devices from jamf-cli, the collected snapshots, diagnostic bundles or backups. The
    setting scopes figures, not data.

## Decisions

Each decision gives the options, the recommendation first, and where the recommendation fails.

### Decision 1: what "left out" removes

*   **A (recommended). Figures and the lists that exist to be counted; findings and the inventory
    stay.** Totals, shares, charts, scores, tiles, trend points, report tables whose subject is the
    fleet's health (Device Compliance, Active Devices, Security Posture, Check-in Health, OS
    Currency, Hardware Models, the mobile fleet sheets) leave unmanaged devices out. Findings about
    enrollment (Jamf binary missing, the enrollment safety net) and the Devices list keep them.
    Outreach tiers are counts over the scope: unmanaged stale Macs leave the tiers and stay in the
    Devices list (decided here, so it is not left implicit); the Outreach header names the
    left-out count.
*   **How the scope reaches a count and its list.** One function, `FleetScope.queryScope`, adds the
    scope to a `DeviceQuery` and is called from `FleetCountRow.init` and
    `SecurityCoverage.Counter` (the two places that build a count one query at a time,
    `Models/FleetCounts.swift:19-29,141-156`, `Services/SecurityCoverage.swift:233-251`), so a count
    and the list it opens remain one function (`Models/DeviceQuery.swift:18`). The predicate is
    "managed is not off", written `.anyOf([.reading(.managed, .on), .reading(.managed,
    .notReported), .reading(.managed, .notCollected)])`: `DevicePredicate` has no negation and a new
    case would change the saved-query format. The Devices list opens with that chip, removable, so
    an admin can see the devices. `DeviceRules.excludeUnmanaged` only triggers the re-derive. A
    linked figure keeps the summary's number (decision log, 2026-12-12); with the switch on the
    summary's number and the list's count are both scoped, so they agree.
*   **B. Hide them everywhere, the Devices list too.** One rule, but an admin cannot find the
    devices to fix or retire them, and the binary-missing finding disappears.
*   **C. Drop them from denominators only.** Smaller, but "Device Compliance (managed %)" and the
    mobile "Unmanaged" bucket keep reporting what the request wants gone.
*   Fails (A): a surface that mixes a count with an enrollment finding (the Needs attention
    sentence) shows both; Decision 6 puts the disclosure beside it.

### Decision 2: what "unmanaged" means

*   **A (recommended). The Jamf Pro (or School) managed flag is explicitly false.**
    `BinaryMissing.isUnmanaged` (`managed(text) == false`) for Macs, `MobileSummary.Device.isUnmanaged`
    for mobile and School devices. A device with no readable flag is **unknown**: kept, and counted
    apart. Check-in age and the Jamf binary are not part of it. Settings help says so in one
    sentence.
*   **B. Not managed OR not checking in.** Mixes enrollment health into a scope. Rejected.
*   **No class fix in this change.** The two-term test in `ManagementHealth` and
    `EnrollmentSafetyNet` ("has the binary and is not unmanaged") already calls the shared
    predicate and already leaves unmanaged Macs out; routing it through `FleetScope.keeps` would
    change default output (a managed Mac that never checked in) and the scope changes nothing there.
    Management Health is therefore not on the list of figures that follow the scope. The
    `total - managedCount` site (`CoreDashboard.swift:1693,1708`) and the managed share
    (`:3578-3581`) keep today's arithmetic with the switch off (changing them alters default
    numbers); flagged as a separate decision (Risk 9). With the switch on they read the partition.

### Decision 3: the seam, and why not the alternatives

*   **A (recommended). Scope at read, after load, at each family, through one partition.**
    `FleetScope` (new, `Models/FleetScope.swift`) holds the setting, the predicate and the
    partition. It is the shape of `SchoolFleetService.partitionFleet`. Snapshots stay raw, so a
    flip applies to the next read with no re-collect, and the readers in Premises 7 to 9 stay
    unfiltered by not calling it.
*   **B. Rewrite saved snapshots at collect time.** Deletes rows binary missing, presence, SiteScope
    and the change log need, cannot be undone by a flip. Rejected.
*   **C. Filter inside the typed record constructors.** Those records feed binary missing and the
    safety net. Rejected.
*   **D. One scoped loader for all families first.** The right long-term shape; larger than this
    feature. Future Improvements.
*   **Rows with no managed flag are filtered by key, and only the rows that are devices.**
    `security` rows come in three sections (`summary`, `os_version`, `device`;
    `Engine/JamfCLIDecoder.swift:8-29`); only `section == "device"` rows are matched.
    `UnmanagedKeys` is built **only when the switch is on** (building it reads `computers` through
    `cachedData`, which records a source, `ReportEngine.swift:815-819`, and would change a
    switch-off mobile-only day). It holds the Jamf IDs and serials of unmanaged Macs, joined with
    `ComputerDateIndex.match` (a shared identifier is unmatched, never guessed;
    `Services/ComputerDates.swift:174-189`), with the managed flag added to `ComputerDates` from
    `managedFlag(ofComputer:)`. A row with no serial or ID is kept and counted ("could not be
    matched"). Typed rows (`DeviceComplianceRow.managed: Bool?`, `SecurityDevice`, `EAResultRow`,
    `MobileSummary.Device.managed: Bool?`) are looked up by `(jamfID:, serial:)`; the predicate
    takes a `Bool?` and parses text with `BinaryMissing.managed`. `unmatched` counts devices, not
    device-by-EA rows (checklist class 12). `EAResultRow`'s name-only shape
    (`JamfCLIDecoder.swift:555-565`) is all unmatched, and Step 1 showed the rows carry no ID or serial, so mSCP and agent
    coverage stay whole fleet (Decision 4).
*   **One source resolver.** The four families open `computers` differently (summary: `computers`
    with `max_cache_age_hours`; workbook: three names, no age limit; HTML: `computers`,
    `computers-inventory`; GUI: three names). `FleetScope.load(profile:dataDir:)` is the one place
    that names the file and applies the age rule when building keys, and every family passes the
    same `UnmanagedKeys` value in; a family that cannot read it gets nil, not its own guess.
*   **One raw reader for the setting.** `FleetScope.load(profile:)` reads the saved `config.yaml`
    only (the way `DeviceInventoryService.loadConfigHints` does), with the decoder's rule (a
    non-boolean reads as off). The screen services take `scope` and `keys` as parameters
    (`CompliancePostureService.load`, `SecurityPostureService.load`, `OverviewLiveData.load`,
    `ExtensionAttributeService.load`, `StaleDeviceService.snapshot`), so none re-reads config.
    `DeviceRules.excludeUnmanaged` takes the saved value, not an unsaved edit in `configState`
    (decision log line 143), except in demo mode, which has no file (Decision 13).

### Decision 4: figures the app cannot recount, and the one Mac denominator

*   **A (recommended). Two lists, each figure on one of them, and the second list is captioned.**
    *Recountable* (follow the scope): the Mac total; stale count, ages and active devices; the OS
    and model maps and last-seen buckets built from rows (`SummaryDeviceMaps`); `osCurrentPct`;
    mobile figures from inventory rows; Protect and Security Cloud matched shares (both sides over
    kept Macs); the per-device sheets and tiles; everything the GUI derives from the per-device
    list. Agent coverage, the mSCP universe and the compliance proxy do not follow the scope: Step 1 showed
    `ea-results` rows carry no ID or serial (see the gate result below).
    *Re-sourced for `osCurrentPct` only:* when the switch is on and `computers` is readable, the
    numerator and the denominator both come from the kept rows of that one snapshot (bare version
    keys, kept row count), so a share cannot exceed 100 from two snapshots (the parked OS-current item in the
    decision log). Inventory Summary (`CoreDashboard.swift:794`), Hardware Models (`:1247`), the OS
    adoption chart (`ReportEngine.swift:1577`) and the Overview OS distribution
    (`OverviewLiveData.swift:160`) stay on `inventory-summary` and are captioned whole fleet;
    Present's macOS adoption chart (`PresentController.swift:237`) reads it too, counts every
    Mac and carries no whole-fleet caption (the slide holds the chart and its date); promoting
    them is a later request.
    **Step 1 gate result (proven on the NFR snapshot above):** the `security` `device` rows list
    every Mac with a value per control and carry the serial, so the `security` shares stay
    conditional-and-recountable (`securityWholeFleet` applies to those shares only). `ea-results`
    rows carry the device name only, so agent coverage, the mSCP universe and the compliance proxy
    are not recountable: they sit in the metric table's class A, whole fleet and captioned. Their
    numerator counts every Mac, so their denominator is the whole-fleet Mac count (kept plus left
    out), never `keptMacTotal`. A join by device name is not made (names are not unique).
    *Aggregate* (whole fleet, captioned "includes unmanaged Macs: Jamf Pro reports this figure
    for the whole fleet"): patch coverage per title and `PatchStatusService.fleetCompliancePct`, the
    `overview` rows, the `os_version` rows of `security`, group member counts, policy and profile
    scope, Platform benchmarks and audits.
    *Captioned (screens review, round four).* Screens: Patch, Extension Attributes, Compliance
    Benchmarks, DDM Blueprint, Compliance Posture, Groups & Searches, Policy & Profile Health and
    OS Updates, through `wholeFleetCaption`. Workbook sheets (an English note in the sheet's
    blank third row, `wholeFleetSheetNote`): Fleet Overview, Patch Compliance, Inventory Summary,
    Hardware Models, Patch Failures, Update Status, Update Failures, Compliance Devices,
    Compliance Rules, DDM Status, Blueprint Status, DDM Device Status, EA Coverage, Policy
    Health, Smart Groups, Group Hygiene, Protect Overview, Protect Computers and every typed
    custom EA tab. *Bare on purpose:* EA Definitions, EA Warnings, Protect Alerts, Protect Plans
    and Protect Threat Overview (they list definitions, alerts or plans, not devices). *Bare,
    not yet captioned:* the Audit screen's jamf-cli finding counts and the Health Audit Summary
    sheet; the Audit screen is a larger layout and gets its own change.
*   **A screen and the summary show one match share (screens review).** With the switch on, the
    Protect and Security Cloud screens build their match through the same scoped entry points as
    the summary (`ProtectProCorrelation.load`, `SecurityCloudCorrelation.load`), so both show the
    share over the kept devices on both sides, and the note says only what was left out. Where the
    match cannot be rebuilt, the store's own match stays and the note says it counts every device.
*   **A screen whose figures ignore the scope says so, and so do the links from them (screens
    review).** One component (`FleetScopeNote.wholeFleetScreen`) gives such a screen its caption,
    and the unreadable-config note when `config.yaml` could not be read. A link from a figure that
    counts every device opens the Devices list with unmanaged devices included, through the list's
    own "Include unmanaged devices" switch, so the list shows the figure's devices. A screen reads
    the saved setting through one call that drops a read whose profile changed while it ran.
*   **The Mac denominator is one function.** `FleetScope.keptMacTotal(aggregate:, macsLeftOut:)` is
    the only place a kept Mac total is made, and `totalDevices` and the `security` shares call it. With the switch on it is `aggregate - macsLeftOut`, where
    `aggregate` is the `security` summary's `total_devices` (else the `inventory-summary` sum) and
    `macsLeftOut` counts rows this login can read. The marker records the base used. The row count
    does not replace the aggregate and `SiteScope` does not decide the base (it is
    `.notApplicable` for oauth2, API-key, Platform and Security logins and nil whenever one row's
    flag is unknown, `Models/SiteScope.swift:26,85`). A site-limited login can undercount what it
    leaves out; the caption names the source ("left-out count from the rows this login can see").
    Step 1 adds a branch: if `total_devices` already excludes unmanaged Macs (it equals Managed
    Computers), the function subtracts nothing, the left-out count is still shown, and the caption
    says the aggregate was already managed-only; subtracting would remove them twice.
    The aggregate and the name of its base are chosen together by `SummaryScopeRun.macAggregate`,
    for the summary and every reader after it: a `security` total of zero beside an inventory
    that counts Macs is no total, and the base is then `inventory-summary`, so the `security`
    rows are recounted only when `security` is the base. When the aggregate is managed-only the
    whole-fleet Mac count is the overview's managed plus unmanaged, not the aggregate plus the
    rows this login sees; with the overview unreadable and Macs left out it is the aggregate,
    the count the switch off uses. An agent's installed share, standalone and in the score, divides
    by that one whole-fleet count. The `security` rows recount only when they hold a distinct row
    (serial and name) for every kept Mac the run counts; a list that is partial or repeats one Mac
    goes to the whole-fleet fallback.
*   **Security on-counts (FileVault, SIP, firewall, Gatekeeper, and the other `security` shares:
    secure boot, bootstrap, XProtect, CVE).** Conditional on Step 1. If the `security` `device`
    rows list every Mac lacking a control and join to the keys, `SecurityFleetCounts.build(items:,
    hardware:, policy:, keys:)` is given kept device rows, the kept total and an on-count lowered
    by the left-out Macs that read on, clamped at 0, then runs its existing never-inventoried and
    not-reported logic over the kept rows (`Models/SecurityFleetCounts.swift:131-180`). A left-out
    Mac whose control is not reported or never inventoried is not subtracted from `on`. Scoped
    shares bypass jamf-cli's reported percentage and `filevault_encrypted_pct` text
    (`SecurityFleetCounts.summaryPct` `:100-105`, `ReportEngine.swift:893-895`). Step 1 measures
    left-out Macs that are not reported. If the lists are capped or incomplete, these shares move
    to the aggregate list, the marker says `securityWholeFleet`, and weighting uses
    `totalDevices + macsLeftOut`.
*   **B. Re-derive everything from `computers` rows.** The file does not carry every control and a
    site-limited login holds fewer rows. Rejected.
*   **C. Refuse the switch when a figure cannot follow.** Makes the setting unusable.
*   "Every count agrees" therefore means every recountable count, with the exceptions named on the
    screen. The security score mixes both lists; its basis records the scope and its card names the
    whole-fleet inputs.
*   **Rollup weights.** A rollup weighs each figure by the Macs it was measured over. A scoped
    figure (OS currency) weighs the kept Macs. A whole-fleet figure (patch, benchmark compliance)
    and a `security` share of a `securityWholeFleet` day weigh the aggregate the day would have
    counted with the switch off: the kept plus the left-out Macs, or the kept ones alone when the
    day's `macsBase` ends in `:managed-only` (that aggregate never held the Macs left out). The
    day before a flip and the day after therefore weigh a workspace alike. The score of a
    recounted day mixes kept and whole-fleet factors, so it weighs the kept Macs.

### Decision 5: which flag wins

*   **A (recommended). The merge's own order, copied, with no change to the merge.** For a Mac the
    flag text is `computers` first when non-empty (`firstNonEmpty`, `Models/Models.swift:612`),
    else `device-compliance`; text that does not parse (`BinaryMissing.managed` returns nil) is
    unknown and kept. This is also what the Devices screen reads (`managedLabel` passes
    unparseable text through; `FleetDevice.onOff` gives not reported), so the engine and the
    screens agree with no default-output change. `FleetScope.unmanagedKeys(computers:compliance:)`
    is the one place raw rows get the rule. Mobile and School use `general.managed` / `isManaged`.
    Step 1 only measures how often the two sources differ.
*   **B. Either says false.** A re-enrolled Mac would stay out on a stale row.
*   **The rule reaches the readers that match or compare rows (review of the engine layer).**
    The Protect and Security Cloud matches take the left-out devices as well as the kept ones: a
    row that matches one of them by a unique identifier is that device's row and is not counted,
    and a row that matches none or more than one stays. The list rows of a mobile snapshot, which
    carry no flag, leave with the inventory device they join to; a list row nothing joins stays.
    The match reads the newest `device-compliance` file of any age, as the score's sources do;
    the summary reads it within `max_cache_age_hours` and treats a skipped kind as absent, so a
    run whose compliance file is stale or skipped keys the summary by `computers` alone while
    the match still uses the old file. The two agree whenever the compliance file is fresh.
*   **Fleet Drift keys each day by the summary's rule.** The drift, its drill-down and the change
    counts read each `computers` file with that file's own rows and the `device-compliance` file
    stamped on the same local day, since a collect saves the two kinds seconds apart; a day with
    no such file is keyed by its `computers` rows alone. Limits: a second collect on one day or a
    pruned file can move a Mac with no flag of its own between Left Scope and Back in Scope, and a
    day whose compliance collect failed is keyed by `computers` alone where the summary may have
    used an older compliance file within the cache age. A collect that crosses midnight saves
    its `computers` and `device-compliance` files on two local days, so the day short of its
    compliance file is keyed by `computers` alone: the drift pairs the files by day, not by
    collect. A day whose compliance file will not read is keyed the same way, the keys carry
    it as `unreadable`, and the Fleet Drift tab's drill-down says which days were placed by
    the `computers` rows alone.
*   **A shared identifier is not a scope change.** A Mac the other day's whole file holds under an
    identifier several of its records share is counted as ambiguous, not as moved by the scope,
    as the counted list already treats it.
*   **One placement rule.** A Mac is placed when a row carrying all of its own identifiers finds
    it (`ComputerDateIndex.match` over its Jamf ID and serial), and the left-out, unknown and
    no-binary counts, `unplacedCount` and the row filter all use that rule, so the Macs a day
    subtracts are the Macs its rows drop. A Mac whose serial another shares but whose ID is its
    own is placed; a row keyed by the shared serial alone is still unmatched and kept, and a Mac
    with neither identifier unique is unplaced. The matched shares finalize adds (Protect,
    Security Cloud) take the keys the day's summary resolved (`LandedSources.scopeKeys`, held in
    memory for the run, never stored) instead of rebuilding them from the newest files, so a
    compliance file the summary ignored for its age cannot leave a different Mac out. A collect
    run on its own, or a day the run kept as it was, has no keys to hand over and rebuilds them as
    before.
*   **A left-out Mac that only an ID can find.** A Mac whose serial another shares but whose ID is
    its own is left out of the Mac total, because the `computers` rows carry its ID. The `security`
    rows carry no ID and look it up by serial alone, which a shared serial never matches, so they
    keep its row. The control shares are then not recounted over the kept Macs (their on-counts
    would still hold that Mac): they stay whole fleet and the marker says so
    (`securityWholeFleet`), and the stale count over `device-compliance` rows, which also have
    no ID there, still holds it. The alternative, a second count of the left-out Macs a
    serial-only row can find, would let the shares pass their own kept total. A test pins it.
*   A mobile snapshot with no inventory rows carrying the flag (an old flat snapshot) excludes
    nothing, and the surface says "mobile management state was not collected" (class 16), not zero.

### Decision 6: degenerate and finding surfaces under the switch

*   **A (recommended).**
    *   "Device Compliance (managed %)", the Active Devices "Managed" and "Unmanaged" rows, the
        Executive Summary "Managed Devices" row (`CoreDashboard.swift:3234,3288`), and
        `SecurityCoverage.Line.managed` with its "missing a layer" count: the percentage is not
        computed; the row reads "Unmanaged left out: N" (workbook text stays English).
    *   Mobile: the Needs attention tile drops its unmanaged part; the supervision "Unmanaged"
        bucket is removed; `FleetInsight` drops its "Unmanaged mobile devices" fact (lower is
        better, so a zero would read as an improvement). Each says "N unmanaged left out".
        `MobileSummary.unmanaged` is built over kept devices and so stores 0; every reader of it
        reads the day's marker first (grep in the PR body).
    *   The attention reason `.unmanaged` is not shown for left-out devices (Pro and School). The
        Audit's `MobileFinding.unmanaged` finding is kept and counts the mobile devices the scope
        left out: the Audit lists what is wrong with the fleet, and a zero over the kept devices
        would read as an improvement. It carries no change figure, since the earlier day counted
        kept devices, and with every mobile device left out it is the card's only finding.
    *   Binary missing is computed before the partition and keeps its own line, Outreach count and
        Needs attention sentence; the left-out note adds "N of them have no Jamf binary and stay
        under Outreach".
        The HTML report's stale note counts the Macs without the binary by the scope of the summary
        that holds the stale figure: a whole-fleet day names every one, a scoped day the kept Macs'
        when this run is scoped too, and none when it is not, since the run cannot say which Macs
        that day left out.
    *   A kept count of zero is measured, not unmeasured: "all N Macs are unmanaged and left out"
        (Mac figures nil, marker and left-out count written), and likewise for mobile.
        Every reader keeps that zero: the HTML header names the kept Mac total (an older summary's
        total is read only when this run has no count), counts built over zero kept Macs report
        nothing in place of the whole fleet's counts, and the coverage line, the mobile section and
        the stale screen still say how many were left out. Whether an environment has Macs is a
        whole-fleet fact, so a fleet whose Macs are all unmanaged is never read as mobile only.
    *   **A measured-empty population is measured, so `filling(from:)` takes nothing of it from an
        older day.** A population is measured empty when the fresh day's own marker names its key,
        its kept count is 0 and its left-out count is above 0 (the run read the devices and left
        every one out). No field is stored for it. A kept 0 with nothing left out, a nil key and
        the switch off (no marker) are not measured empty, and fill as before. The same test, one
        predicate on `DailySummary`, answers the same-day rewrite gate for the existing and the
        fresh summary (`measuredMacs`: some Mac kept or every one left out) and the mobile gate
        (the recorded mobile key, since the fresh run has a count of 0 and no figure).

        | Figures | Taken from the older day when |
        |---|---|
        | OS-current, stale count with its rule, ages and source, Protect matched, model-family counts, the `macOS` keys of both OS maps, the computers last-seen buckets, the computers change part | the scopes agree and the Macs were not measured empty |
        | the eight `security` shares, the security score and its basis | the same, for the security reach |
        | `mobile`, `mobileDeviceCount`, form-factor counts, the other keys of both OS maps, the mobile last-seen buckets and platforms | the scopes agree and the mobile devices were not measured empty |
        | Security Cloud matched share (it counts Macs and mobile devices) | neither population measured empty and neither scope differs |
        | every whole-fleet figure (patch, agent coverage, mSCP bands and score, compliance, EDR, P0/P1/P2, deployment health, the Mac-named management counts, the benchmark and patch change parts) | as before: when this run did not measure it |

        A platform map or last-seen block left with no key is nil, never `{}`. Whole-fleet figures
        count no kept Mac, so a day whose Macs are all left out still measures patch coverage, agent
        coverage and the mSCP results (the control-gap compliance proxy reads the Mac rows and has
        none to read). The workspace merge calls the same `filling`, with the target's marker. With
        the switch off nothing here applies.
*   **B.** Show 0 or 100%. Fails "absent is not zero".

### Decision 7: collect planning and scans stay unfiltered

*   **A (recommended). The scope never reaches collect.** `FleetState.presence`, `skippedSides`,
    `deviceCount` for planning and `SiteScope` read the unfiltered rows (Premises 8). Device-scan
    targets stay as they are; skipping scans for unmanaged Macs is its own design.

### Decision 8: history

*   **A (recommended). A basis marker, no recount.** `DailySummary.fleetScope`
    (`RecordedFleetScope`) is written only when the switch is on and absent otherwise (absent means
    whole fleet; never back-filled). It holds `key` (`"unmanaged-out"`, set when this run could
    scope at least one population from either `computers` or `device-compliance`),
    `macsKey`/`mobileKey` (nil where that population could not be scoped), `macsBase` (which total
    base Decision 4 used), `securityWholeFleet`, and display counts `macsLeftOut`, `mobileLeftOut`,
    `macsUnknown` (`Int?`, nil meaning unreadable). Only the keys and `securityWholeFleet` are a
    basis; a day-to-day change of a count is never a change of definition. A nil key gets its own
    reason text ("Unmanaged devices could not be counted this day"), so one failed read does not
    draw two markers.
*   **The scope is a field of its own, never joined into another basis string.** The stale basis
    key `"\(days)d:" + basis` (`Models/StaleAgeCounts.swift:57`) is parsed by
    `RecordedStaleRule(key:)`, and `"30d:checkIn|unmanaged-out"` would read as an unknown basis
    word and lose the stale-rule change reason (`TrendStore.swift:710-713,788-792`). Every basis
    comparison is therefore a pair `(scopeKey, metricBasis)`, the scope compared first.
    `withUnknownRulesFilled` (`TrendStore.swift:767-785`) copies only the stale-rule part, never the
    scope part. The mobile stale and OS-current bases (`TrendStore.swift:745-756`) get the same
    pair.
*   **Which metrics get the scope.** The table in Design section 6 marks every `TrendSeries.Metric`
    and `AlertMetric` case as scoped, conditional (scoped unless `securityWholeFleet`), or
    unaffected. `basisPoints` adds the scope only when some summary in the range carries a marker,
    so with the switch off the code path and every Trends and alert result are as today (a test
    pins it).
*   **B. Write the unmanaged counts on every day, switch on or off.** Breaks "off means unchanged".
    Rejected.
*   **C. Recount past days.** No past summary recorded Mac managed counts and retention may have
    removed the snapshots. Not now.
*   Day-bound consumers read the day's recorded marker, not today's setting (Design, section 6).
*   **A scope change is a boundary wherever a figure is drawn or compared (review of the engine
    layer).** The Charts sheet's Fleet Size, FileVault and Stale lines carry the same marked days
    as Patch and Trends, from one builder. The Security Cloud matched share counts the rows of
    the Macs and of the mobile devices, so it reads as a different figure when either
    population's key changes; Protect matches Macs only. Whether the workspace has Macs is the
    whole fleet (`measuredMacs`), so a history of days that left every Mac out still offers the
    Mac metrics. The Mac lines carry a mark only where a day carries the marker, so a workspace
    with the switch off draws the sheet as before, whatever its stale rule did; Patch keeps its own
    basis mark. An alert on a figure over two populations says how many it left out from the
    populations the day scoped (`leftOutCounts`), not from comparing a joined basis with one key.
*   **A marker with no key means the scope is unknown (owner ruling, 2026-12-19).** A School run
    that cannot read config.yaml keeps every device and records a marker with no `key`; a run that
    could scope no population records the same. That shape is never evidence that unmanaged devices
    were left out, so text that says devices were left out, or that the setting changed since the
    run, needs `RecordedFleetScope.confirmsExclusion` (a `key`, `macsKey` or `mobileKey`) for the
    marker as a whole and the population's own key where the sentence is about one population.
    Comparisons do not change: such a day is still a basis of its own (`uncountedScope`) and ends
    a comparable run. The fleet rollup counts it apart ("1 could not say"), not as a workspace that
    leaves unmanaged devices out.

### Decision 9: default off, and what "unchanged" covers

*   **A (recommended). Default off; the key is absent from a config that does not set it.**
    Writing: the key is written only when it differs from the file; turning it off removes the key
    and removes `devices:` if it is empty, so on-then-off leaves the file as it was (a new rule in
    `ConfigService.apply`, which today writes every block, `:852-892`, unlike `applyStaleBasis`,
    which handles one key inside an existing block, `:938-947`). Decoding: a non-boolean value
    reads as off in the decoder and in `FleetScope.load`; Config Doctor names it
    (`ConfigDoctorService` `switches` array, `:533-566`), so `yes` is a finding and not a silent
    off. "Unchanged" covers generated outputs (summary, workbook, CSV, HTML, PDF, CLI) and not the
    config-key and catalog-key lists. With the switch off every disclosure note is nil and every
    renderer skips a nil note, so nothing prints "0 unmanaged left out".

### Decision 10: the stale-exclusion comment

*   **A (recommended). Fix the comment in this change.** `config.example.yaml:802` says stale Macs
    are excluded from compliance and agent counts; they are not (Premises 2). Reword to what the
    code does. It is a comment, not behaviour.
*   **B.** Make the sentence true: a design of its own, changes default figures.

### Decision 11: School

*   **A (recommended). School is in this change.** The owner's rule is that School is first-class
    in every enhancement (decision log, 2026-11-15) and School has the same problem and a cheaper
    cut point than Pro. School devices are partitioned beside the trash rule: after
    `SchoolFleetService.partitionFleet` (trashed apart) a second partition over `Device.isManaged`
    (`Bool?`, false is unmanaged, nil unknown) leaves unmanaged out, in `schoolSummary`
    (`Engine/ReportEngine+SchoolSummary.swift:19-41`, Macs and mobile each), the School workbook
    and `SchoolDashboard`, and the screens through the `.managed` reading already set for School
    devices. The same marker, note and disclosure apply; School Macs and mobile devices are each
    counted and disclosed apart. Each of the eight `partitionFleet` callers is read at Step 9 and
    marked "devices (partition)" or "users (unchanged)"; a School user list is not scoped.
    `MobileSummary.build` stays scope-free and is partitioned at each caller (the Pro and School
    summaries), so the one builder serves both.
*   **B.** Defer School with an explicit owner exception recorded in the decision log. Not
    recommended: it contradicts a standing rule and adds a disabled switch and a pin test.
*   The switch is shown on a School workspace enabled. Protect-only and Security Cloud-only
    workspaces hide it.

### Decision 12: the shared workspace

*   **A (recommended). Accept; do not pin.** The pin covers keys that move data or egress
    (`Services/SharedConfigPin.swift`). This one changes what is counted, and every day's marker
    names the basis it was written under. A peer's flip changes every Mac's figures from the next
    run; the Trends break and the marker make that visible. Settings help says the setting is
    shared on a shared workspace.
*   **B.** A Doctor row when a shared workspace's last seven summaries mix bases. More code for a
    case the marker already makes visible.

### Decision 13: demo

*   **A (recommended). The switch is live in demo mode, like every other Config toggle, and demo
    data runs through the real partition.** The Config screen disables only View YAML and Save in
    demo (`Views/ConfigView.swift:389-395`); `DeviceRules` already reads `configState`; checklist
    class 10 is the reason demo must agree across screens, so the demo loaders take the scope from
    `configState` and call `FleetScope` on the demo records instead of a test-built value
    (`DemoData.scoped(_:)`). The two unmanaged demo mobile devices (10 and 20) show the feature:
    23 of 25 managed. Demo Macs are all managed and stay so, because making a demo Mac unmanaged
    moves Outreach and enrollment figures with the switch off and Management Health with it off
    too; Mac scope is exercised by the committed fixture and an NFR render (flagged; the owner may
    ask for one unmanaged demo Mac that tells a story). The four constant readers in Premises 13
    take the derived count; the generator loop keeps the constant 25; the Security Cloud gap
    indices derive from the kept devices. With the switch off every demo figure is as today.
*   **B.** A test-built scope value only, switch disabled in demo. Smaller, but renders then skip
    the production path and the owner cannot click it.

### Questions for the owner

None. The decisions follow the standing rulings (School first-class, off means unchanged, demo
agrees across screens, both figures kept and captioned where sources differ, design decisions
taken as the reviewers recommend).

## Design

### 1. The seam

`Models/FleetScope.swift` (new). `Sendable`, no UI types.

```swift
struct FleetScope: Sendable, Equatable {
    var excludesUnmanaged: Bool                       // devices.exclude_unmanaged, default false
    static let whole = FleetScope(excludesUnmanaged: false)
    static func load(profile: String) -> FleetScope   // saved config.yaml only; non-boolean is off

    /// Explicit false only; unknown is kept. Text goes through BinaryMissing.managed.
    func keeps(managed: Bool?) -> Bool
    func partition<T>(_ items: [T], managed: (T) -> Bool?)
        -> (kept: [T], leftOut: Int, unknown: Int)

    /// Built only when the switch is on; merge order of Decision 5; ComputerDateIndex join.
    static func unmanagedKeys(computers: [[String: Any]], compliance: [[String: Any]])
        -> UnmanagedKeys?                             // nil: neither source readable
    func keeps(jamfID: String?, serial: String?, keys: UnmanagedKeys) -> KeepResult
    static func keptMacTotal(aggregate: Int, macsLeftOut: Int) -> Int   // Decision 4
    func queryScope(_ query: DeviceQuery) -> DeviceQuery               // Decision 1
}
```

With the switch off every function returns its input and counts nothing left out, and
`unmanagedKeys` is not built, so the families call it unconditionally and no second path exists to
drift.

`FleetScopeNote` (also in `Models/FleetScope.swift`) carries `macsLeftOut`, `mobileLeftOut`,
`macsUnknown`, `unmatched` and `wholeFleetFigures: [String]` as `Int?` (nil is "could not be read",
class 16, never 0). It is nil with the switch off and renders the one disclosure sentence per
surface (section 7).

### 2. The four families, in order, with their bypass sites

The grep for the PR body: `rg -n "managedFlag\(ofComputer|\.managed == (true|false)|isUnmanaged|managedCount|managedState" app/Sources`
plus the loader greps below. Each family keeps its raw list and adds a kept list; the consumer
reads the one it needs and the plan names which (the Premise 7 failure is a consumer reading the
wrong one).

1.  **Summary family** (`ReportEngine.buildSummaryFromCLI` and extensions). `UnmanagedKeys` is built
    before the `totalDevices > 0` guard (`:942`) when the switch is on, because the
    mobile-only branch needs the left-out count. `totalDevices` goes through `keptMacTotal`;
    `staleCount`, `staleAges`, the `rows.filter isStale` fallback (`:955-990`) over kept rows;
    `SummaryDeviceMaps.jamfPro` and its mobile path; `osCurrentPct` (rows, Decision 4); agent
    coverage, the mSCP universe (`MSCPComplianceService.swift:62`) and the compliance proxy where
    Decision 3 allows; `mobileFigures` partitions the inventory rows before `MobileSummary.build`
    and `mobileOnlySummary` takes the scope (a kept count of 0 is a measured day);
    `mobileDeviceCount` is the kept inventory row count when `mobileKey` is set;
    `+ManagementSummary`, `+EnvironmentFinalize` (Protect and Security Cloud matched, both
    sides), `+FleetChanges` (`SnapshotFleetDrift` over kept rows for both days, Risk 5) and the
    `SecurityFleetCounts.build` callers (`:1100`, `HtmlReport.swift:839`,
    `SecurityPostureService.swift:185`, `CoreDashboard.swift` through its wrapper
    `securityFleet(items:)` at `:3145-3150`, `DemoData+Security.swift:761`).
2.  **Workbook family** (`CoreDashboard`). One scoped row loader replaces the three styles of load
    for `computers`, `device-compliance` and mobile inventory: `loadDeviceComplianceRows` (`:867`)
    is the sheet seam; `loadLatestTyped` at `:1451` and `:3232` and the raw `computers` reads at
    `:1157,1506,2750,2802` call it or the keys instead. The CSV folder follows. `executiveMetrics`
    (`:3119`) is also the AI narrative input, so the note travels with it. The Executive Summary
    "Managed Devices" row is in Decision 6.
3.  **HTML family** (`HtmlReport.loadInputs`, `+Inputs.swift:104-245`). `inputs.computers` stays
    raw; a separate kept list is added, and the plan names the list each consumer reads: stale
    count, contact gaps, `totalDevices`, device-compliance counts read kept; the binary-missing
    count and the safety net read raw (`+Inputs.swift:169-203`). `rows()` returns `[]` for an
    unreadable file and an empty one alike (`:117-129`), so the keys come from a reader that
    tells them apart. The HTML total base falls back to the overview's computer total row
    (`+Inputs.swift:175-176`, `HtmlReport.swift:855-864`), which is server-wide: with the switch on
    it goes through `keptMacTotal` from the `security` total, and when only the overview total
    exists the total is captioned whole fleet. Consumers: `HtmlReport.swift:194-227,833-839`,
    `+Glance`, `+Sections`, `+Layout`, `+Mobile`; PDF is the same HTML. The `os_version` rows are
    aggregate.
4.  **GUI family.** `DeviceInventoryService.load` keeps every record (it feeds binary missing and
    the list); `DeviceRules.excludeUnmanaged` and `FleetDeviceStore.Source` re-derive on a flip
    (a `Source` change forces a disk re-read, `FleetDeviceStore.swift:148-152`, a `DeviceRules`
    change only re-derives, `Models/FleetDevice.swift:228-230`, so the scope goes in `DeviceRules`
    only). `FleetCountRow.init`, `SecurityCoverage.Counter`, `PresentSnapshot` and the chip call
    `queryScope`; `OverviewLiveData` (`:160-470`), `CompliancePostureService`,
    `SecurityPostureService`, `ExtensionAttributeService`, `MSCPComplianceService`,
    `StaleDeviceService.snapshot` (tiers over kept; binary-missing count raw) take
    `scope`/`keys` parameters (Decision 3); the mobile readers are `MobileFleetService.Snapshot`,
    `CoreDashboard.normalizeMobileInventory` and the `SummaryDeviceMaps` mobile path, and every
    `MobileSummary.device(` caller (`FleetDeviceConverters.swift:60`,
    `MobileFleetService+Findings.swift:31`, `MobileFleetService.swift:340,431`,
    `CoreDashboard.swift:3064`, `SiteScope.swift:36`) is read and marked scoped or raw.
5.  **Direct `computers/` readers and EA readers** use the keys: `HardwareEncryption.swift:88` (its
    `serialKey` uppercases while `ComputerDateIndex` lowercases; the join normalises both),
    `DDMDeviceStatusService.swift:211`, `ConfigDoctorService.swift:805`,
    `SecurityScoreInputs.swift:86,101`, `MacSectionFacts`, `ComputerScoreFacts.decodeSnapshot`,
    `PeriodEAReader`, `EAParseHealthService`, `EASheets`. `EnrollmentSafetyNet.swift:109` stays raw.
6.  **School family.** `schoolSummary`, `SchoolDashboard`, `SchoolFleetService` and
    `ReportEngine+SchoolDeviceScan.swift:115` per Decision 11.

Readers that stay unfiltered by design are Premises 7 to 9 and Decision 7; each gets a test that
the answer is the same with the switch on and off. The guard against a missed reader is a
source-scan test (Risk 1).

### 3. Figures, one table

| Figure | Scope | Source after the change |
|---|---|---|
| Mac total, Devices tile | Follows | `keptMacTotal` (Decision 4) |
| Stale, active, stale ages | Follows | kept `device-compliance` rows |
| OS current (summary) | Follows, rows | kept `computers` versions over the kept row count |
| OS and model views, OS distribution | Whole fleet | `inventory-summary`, captioned |
| FileVault, SIP, firewall, Gatekeeper, secure boot, bootstrap, XProtect, CVE | Conditional | rebuilt through `SecurityFleetCounts.build` over kept rows, else whole fleet |
| Agent coverage, mSCP, compliance proxy | Conditional | kept device keys when `ea-results` joins, else whole fleet |
| Protect, Security Cloud matched | Follows | kept Macs on both sides |
| Mobile counts and shares | Follows | `MobileSummary.build` over kept inventory rows |
| Patch coverage, `overview`, groups, scope, benchmarks | Whole fleet | aggregate, captioned |
| Security score | Mixed | basis records the scope; card names whole-fleet inputs |
| Management Health, binary missing, safety net, presence | Unchanged | by design |

### 4. The Overview total against jamf-cli's Managed + Unmanaged

With the switch off nothing changes. With it on, the Overview "Devices" tile is kept Macs plus kept
mobile devices from `keptMacTotal` and the kept mobile count, captioned "N unmanaged left out". The
jamf-cli pair stays as jamf-cli reports it wherever printed (the workbook's Fleet Overview sheet),
captioned "Jamf Pro, whole server". It is server-wide, so it is a cross-check and never the base.
Two screens that print the two figures keep both and caption each source (owner ruling).

### 5. What unmanaged means for mobile and School

`general.managed == false` in the mobile inventory (`MobileSummary.Device.isUnmanaged`,
`Models/MobileSummary.swift:57-70`); `nil` is unknown and kept. The partition sits in the callers
(`mobileFigures`, `MobileSummary.fromMobileDevicesList`, the School summary), never inside
`build`, which both products share. `mobileKey` is set when at least one row decodes with a general
section; the kept `mobileDeviceCount` is the partition's kept count over inventory rows (not the
light count). `MobileSummary.supervised` is already over managed devices; the other shares are over
devices that report the field (`:105-125`) and move to kept devices. A School Mac or mobile device
uses `Device.isManaged`.

### 6. History and trends

`DailySummary.fleetScope: RecordedFleetScope?` (`Services/SummaryJSONParser.swift`); JSON key
`fleetScope`, camelCase like the other summary keys. Its counts are added to `numbersAreInRange`
(`:830-851`, class 3). Every consumer gets the marker, with the grep `rg -n "securityScoreBasis|patchPctBasis|osCurrentComparable|comparableValues|comparablePoints|complianceIsProxy|definitionChange|sameBasis|staleComparable|withUnknownRulesFilled" app/Sources`
in the PR body.

**Metric table.** S = scoped (basis pair), C = conditional (scoped unless `securityWholeFleet`),
A = unaffected.

| Metric (`TrendSeries.Metric` / `AlertMetric`) | |
|---|---|
| stability, activeDevices, stale, managedDevices (`totalDevices`), osCurrent | S |
| fileVault, sip, firewall, gatekeeper, secureBootPct, bootstrapPct, xprotectPct, cvePct | C |
| compliance (a benchmark score, or the proxy), edrAgent, `agent(_)`, patch, mscpBandTrend, mscpScorePct | A (whole fleet: `ea-results` has no ID or serial, Decision 4) |
| securityScore | C (basis pair plus its own basis) |
| mobileManaged, mobileOSCurrent, mobilePasscode, mobileSupervised, mobileDataProtection, mobileStale, mobileJailbroken, `mobilePlatform` | S |
| protectMatched, securityCloudMatched | S |
| protectComputers, protectOpenAlerts, protect signatures/agent/disconnected, securityCloudDevices, securityCloudHighRisk, securityCloudMediumRisk | A (the product's own counts) |
| patch | A (keeps its own basis) |
| serverCredentialSoonestDays, jamfProNotifications, lapsPending, adeSyncFailing, appInstallersAtLevel, patchPoliciesAtLevel, actionItemsP0 | A |

**Consumers.**

*   `TrendStore.basisPoints` (`:728`): when some summary in range has a marker, the basis is the
    pair for S and C metrics; `comparablePoints`, `comparableValues`, `definitionChangeDates`,
    `definitionChangeReason` (new text: "Unmanaged devices left out from this day"; nil-key days
    their own text) and `latestValuesComparable` follow.
*   `MetricAlertEvaluator.sameBasis` (`:445-465`, `default: true` today): the scope pair is
    checked first for S and C cases, so a `drops_more_than` rule never fires on a flip; the
    `.totalDevices` case is the one most likely to fire.
*   The four stale comparers that compare the rule alone take the scope pair as well:
    `DailySummary.staleComparable` (`StaleAgeCounts.swift:174-177`), `MetricAlertEvaluator`
    `.staleCount` (`:455`), `FleetRollup.staleComparable` (`:110`), `TrendStore+StaleRecount`
    `sameBasis` (`:101-103`).
*   `IssueRules.swift:164,329`; `FleetInsight` `comparable:` closures; `HtmlReport+Glance`
    `comparable:` closures; `PeriodReportModel.definitionChanged` and `PeriodReportEmitter`;
    `OverviewChanges`; `TrendsHeroModel`, `TrendsView+Charts`, `TrendsSupport`, `SlideImage`,
    `ChartRenderer`; `FleetChangeSummary`, `ChangeFilter`; `FleetWorkbookModel`, which asks
    `TrendStore.definitionChangeDates` and `definitionChangeReason` per workspace for the scope
    (`comparing: .scopeOnly` for the security score), and of the group's own drawn days for the
    definition of patch and of the security score (`comparing: .metricOnly`: a day whose
    workspaces mix definitions has no group point, so the break is on the first drawn day of the
    new one, and the workspace that stands for a day never decides it), and says why in the note
    under the table; `FleetRollup.withheldNotes`, the Fleet
    Summary's one note per cause that withheld a Previous, each naming only the rows that cause
    took; the Charts sheet
    (`ReportEngine.renderChartSheet`) and the HTML report's trend lines
    (`HtmlReport.renderTimelineSVG`, whose `SummarySnapshot` carries no basis yet).
*   `FleetRollup`: a rollup over workspaces that do not all leave unmanaged devices out adds
    "mixed basis: N of M workspaces leave unmanaged devices out" (a marker that confirms exclusion
    counts; one that does not is said apart, ", K could not say", and "scope unknown: K of M
    workspaces could not say whether unmanaged devices were left out" when none confirms); a
    conditional share on a `securityWholeFleet` day is
    weighted by the aggregate it was counted over: `totalDevices + macsLeftOut`, or `totalDevices`
    alone when the day's `macsBase` ends in `:managed-only` (Decision 4, rollup weights).
*   `DailySummary.forPresenting()` classifies the field for Present (counts, no names);
    `DailySummaryPresentingTests` fails until it does.
*   **`filling(from:)` (`SummaryJSONParser.swift:417-484`) and `freshSummaryIsBetter`.** When the
    two summaries' scope keys differ, `filling` takes no population figure from the older summary
    (FileVault, OS current, stale, SIP, firewall, Gatekeeper, `mobileDeviceCount`, the mobile
    shares); only whole-fleet aggregate fields may fill, and `fleetScope` itself always comes from
    the fresh summary, nil included. `WorkspaceMergeExecutor.swift:444` calls the same function and
    gets the same rule. `freshSummaryIsBetter` returns true when the keys differ and `fresh`
    measured the Macs, and a fresh run whose keys are nil because `computers` was unreadable never
    replaces a measured day: that guard sits before the early returns at `:609` (changes) and
    `:635` (a live source). The existing "fresh read no Macs" guard (`fresh.totalDevices == 0`)
    does not block a fresh day that records `macsLeftOut > 0` (all Macs unmanaged is a measured
    day).
*   **Day-bound readers** use the day's marker. A scoped day's recorded `staleAges` are already
    scoped and the stale recount skips a marked day, keeping the recorded ages; `TrendStore+AgentBackfill`
    fills only days without a marker.
*   **Stored totals on a scoped day.** `totalDevices` holds kept Macs; `mobileDeviceCount` kept
    mobile when `mobileKey` is set. The whole-fleet Mac count is `totalDevices + macsLeftOut`.
*   **The HTML report's own history file** (`html.track_history`, `html.history_file`, off by
    default) appends the `os_version` rows' server-computed counts (`HtmlReport.swift:611-626`,
    `JamfCLIDecoder.swift:67-78`). They are aggregate and stay whole fleet; nothing in that file
    steps at a flip. The list of its readers is not changed.

### 7. Honesty: where the disclosure appears

One `FleetScopeNote` renders the sentence everywhere; nothing prints "0" or a hidden gap; nil note
(switch off) renders nothing.

*   **Screens:** a footnote component (`ScopeFootnote`, used by Overview, Fleet, Security posture,
    Compliance posture, Outreach, Trends and the Devices bar). English: "N unmanaged Macs and M
    unmanaged mobile devices are left out of these figures." With a nil count: "Unmanaged Macs
    could not be counted this run." With unknown: "K Macs report no managed state and are counted."
    Aggregate figures carry their own caption.
*   **Workbook:** one row on Cover and Executive Summary, one note row on each sheet that prints a
    device total, and the changed rows of Decision 6. The title-row helper for the per-sheet note
    is confirmed in Step 10. Every change is a CHANGELOG Changed bullet. Text stays English.
*   **HTML and PDF:** one strip under the header and the caption on aggregate sections.
*   **CLI and logs:** one headless log line, "unmanaged devices left out: Macs N, mobile M".
*   **Webhook cards:** the measured-value line carries "(unmanaged left out)"; the card builders
    are listed in Step 10 (the Present and notify sites beyond the ones read are open).
*   **AI input:** `executiveMetrics` and `FleetInsight` carry the note.
*   **Trends:** the definition-change marker and its reason.

### 8. Config

`devices:` is a new block, `devices.exclude_unmanaged: false`. It is a population choice, not a
threshold and not a display format. Readers (checklist class 6):

| Reader | Where |
|---|---|
| Engine decode and default | `DevicesConfig` in `Engine/ConfigDecoder.swift`, accessor on `ReportConfig`; a non-boolean reads as off |
| Schema | `"devices": Node(DevicesConfig.CodingKeys.self)` in `ConfigSchema.tree` (`Engine/ConfigSchema.swift:215-249`), or Doctor reports `devices` as an unknown key |
| Settings state and write | `ConfigState.excludeUnmanaged`; read and `apply` in `Services/ConfigService.swift` with the write and remove rule of Decision 9 |
| Raw reader for engine-adjacent code and screens | `FleetScope.load(profile:)` (saved file only); `DeviceRules.excludeUnmanaged` takes it (demo: `configState`) |
| Config Doctor | `switches` array (`ConfigDoctorService.swift:533-566`) and `ConfigDoctorService+Values` default row |
| Edited-keys list | `ConfigEditedKeys` derives keys by running `apply` on `probeState` (`:54-64`); the probe sets `excludeUnmanaged = true` or the key never lists |
| Settings UI | a row added with `outputToggleRow` (`Views/ConfigView.swift:1152`; it has no disabled or help parameter, so the build adds them); card and strings chosen at Step 13 and listed there; hidden on Protect-only and Security Cloud-only by the existing product gate (class 4) |
| Documents | `config.example.yaml` (what is left out and not), `docs/architecture/config-reference.md`, `collect-and-config.md`, `docs/wiki/04-Configuration-and-Templates.md`, `Glossary.md`, `README.md` |

Not needed: `SharedConfigPin` (Decision 12) and the diagnostic bundle key list (a boolean is kept
as written).

### 9. Demo

Per Decision 13: the demo loaders call `FleetScope` over the demo records with the scope from
`configState`. Overview, Fleet and Present in demo read mobile counts from the derived summary, not
the constant; the Security Cloud gap indices skip left-out devices. With the switch on, demo shows 23
mobile devices, a "2 unmanaged left out" note, no mobile Unmanaged bucket and Needs attention
without its unmanaged part. With it off every demo figure is as today (a test pins it).

### 10. Localization

All screen text goes through `L()`; disclosure sentences are two whole strings per plural. Workbook,
HTML, CLI, log and webhook text stay English (`Localization.english { }`). New terms for
`app/Localization/glossary.md`: "left out", "unmanaged", "no managed state", "whole fleet". No fixed
English value is displayed, so `LK` and `LShown` are not needed. After the strings:
`app/scripts/sync-strings.zsh --prune-stale`, translate every new key into the seven languages;
`LocalizationCatalogTests` and `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog`
must pass.

## What each workspace gets

| Workspace | Gets |
|---|---|
| Jamf Pro (Macs and mobile) | The switch and everything above. |
| Jamf Pro, mobile only (no Mac side) | Mobile figures follow the scope; the Mac line says "no Macs". |
| Jamf Pro with Protect or Security Cloud | Matched shares count kept Macs on both sides. |
| Jamf Protect only, Security Cloud only | Nothing: no device records with a managed flag; the switch is hidden. |
| Jamf School | The switch and the same behaviour for School Macs and mobile devices (Decision 11); users unchanged. |

## Testing

*   **Seam:** `FleetScopeTests`: only an explicit false is unmanaged (`false`, `no`, `0`,
    `Unmanaged`); unknown, blank and unparseable text are kept and counted; the `computers` text
    wins when non-empty, else `device-compliance`; a shared serial and a row with no key are
    unmatched and kept; off returns input unchanged and builds no keys.
*   **Agreement:** one fixture fleet (30 Macs: 4 unmanaged, 2 unknown, 2 binary missing, one shared
    serial, one security row with no serial; 10 mobile devices, 2 unmanaged; School equivalents)
    on the summary, the workbook cell, the HTML text, `FleetCounts` and the Devices chip: kept
    totals and left-out counts agree. Fixtures are copies of the committed jamf-cli captures with
    only the managed flag edited (class on fabricated fixtures), at
    `Tests/JamfReportsTests/Fixtures/`.
*   **Default off:** `Tests/JamfReportsTests/FleetScopeDefaultOffTests.swift` runs the summary, the
    workbook cells, the CSV folder and the HTML over that fixture with the key absent and compares
    to goldens generated at base commit 25322185 (timestamps ignored); `summary.json` has no
    `fleetScope`. `format-diff` runs as the second check.
*   **Unfiltered sites:** presence, `skippedSides`, SiteScope, binary missing, Management Health,
    safety net and device-scan targets give the same answer with the switch on and off.
*   **History:** `sameBasis`, `basisPoints`, `comparablePoints` and the four stale comparers break
    at a flip; `drops_more_than` does not fire; with the switch off Trends and alert results are
    as today; `filling` takes no population figure across differing keys; `freshSummaryIsBetter`
    rewrites on a scope difference, never on nil keys; all-unmanaged writes a measured day; the
    stale recount and agent backfill respect a marker; `DailySummaryPresentingTests`; rollup note.
*   **Config:** decoder default and non-boolean, `ConfigService` read and write (writes only on a
    difference; on-then-off removes `devices:`), `FleetScope.load`, `ConfigSchema` knows the key,
    Doctor names a non-boolean, `ConfigEditedKeys` lists it.
*   **School:** the agreement fixture's School equivalent; users unchanged.
*   **Demo:** 25 mobile devices off, 23 on, on every screen that reads the count.
*   **Real data:** Step 1's measurements on a saved NFR snapshot are kept as a test of the join
    (not the data).
*   **Visual:** every changed view has a `#Preview` in `#if DEBUG`, rendered dark at
    `PageScaffold.minSupportedWidth` through `render-previews`; commits carry
    "DRAFT — needs visual verification".

## Detailed Implementation Plan

Paths are relative to the repository root; `Sources/` is `app/Sources/JamfReports/` and `Tests/`
is `app/Tests/JamfReportsTests/`. One wave, one PR: the seam's callers land in the same PR, and the
Settings row lands last (Step 13), so no screen offers the switch before every family follows.
Every step compiles and passes its tests; commit after each step. No push, no PR.

1.  **Measure (no product code).** On a saved NFR snapshot set (read only; no jamf-cli run): does
    `security` `total_devices` equal Managed + Unmanaged Computers or Managed Computers; do the
    `security` `device` rows hold every Mac and join to `computers`; how many left-out Macs are not
    reported; how often `computers` and `device-compliance` disagree on the flag; do `ea-results`
    rows carry a Jamf ID or serial. Write the answers into Premise 10 and Decision 4 (no path in
    the committed file). Add the agreement fixture (copies of committed captures, managed flags
    edited) under `Tests/JamfReportsTests/Fixtures/`. Gate: if the failure lists are incomplete,
    Decision 4's conditional rows move to the aggregate list before Step 4.
2.  **Seam, config readers, scan test.** Create `Sources/Models/FleetScope.swift`,
    `Tests/FleetScopeTests.swift`, `Tests/FleetScopeDefaultOffTests.swift` (goldens from the base
    commit), `Tests/FleetScopeReaderScanTests.swift` (Risk 1). Modify
    `Sources/Engine/ConfigDecoder.swift`, `ConfigSchema.swift`, `Sources/Services/ConfigService.swift`,
    `ConfigDoctorService.swift`, `+Values.swift`, `ConfigEditedKeys.swift`, `config.example.yaml`
    (with the Decision 10 comment fix); tests for each reader. No Settings row yet.
3.  **Marker and history consumers.** `Sources/Services/SummaryJSONParser.swift`
    (`RecordedFleetScope`, `forPresenting`, `filling`, `numbersAreInRange`),
    `Sources/Engine/ReportEngine.swift` (`freshSummaryIsBetter` only),
    `Sources/Services/TrendStore.swift`, `TrendStore+StaleRecount.swift`, `TrendStore+AgentBackfill.swift`,
    `MetricAlertEvaluator.swift`, `FleetRollup.swift`, `WorkspaceMergeExecutor.swift`,
    `Models/StaleAgeCounts.swift`, `Models/IssueRules.swift`, `Intelligence/FleetInsight.swift`,
    `Engine/HtmlReport+Glance.swift`, `PeriodReportModel.swift`, `PeriodReportEmitter`,
    `Models/OverviewChanges.swift`, `Views/Trends*`, `Services/SlideImage.swift`,
    `Engine/ChartRenderer.swift`, `Models/FleetChangeSummary.swift`, `ChangeFilter`,
    `FleetWorkbookModel`; tests per Testing "History". The guards land before any writer.
4.  **Summary family, Pro** (Design 2.1): `Sources/Engine/ReportEngine.swift` and extensions,
    `Sources/Services/SummaryDeviceMaps.swift`, `Models/MobileSummary.swift` callers,
    `Models/SecurityFleetCounts.swift`, `Services/MSCPComplianceService.swift`,
    `Services/SecurityAgentCoverage` callers, `SnapshotFleetDrift`. Writes the marker.
5.  **Workbook family** (Design 2.2): `Sources/Engine/CoreDashboard.swift` and `+ManagementHealth`,
    the Decision 6 rows. Run `format-diff` with the switch off.
6.  **HTML family** (Design 2.3): `Sources/Engine/HtmlReport+Inputs.swift`, `HtmlReport.swift`,
    `+Glance`, `+Sections`, `+Layout`, `+Mobile`; PDF follows.
7.  **Device store and counts** (Design 2.4): `Services/DeviceInventoryService.swift`,
    `FleetDeviceStore.swift`, `WorkspaceStore+Devices.swift`, `Models/FleetDevice.swift`,
    `DeviceQuery.swift`, `FleetCounts.swift`, `Services/SecurityCoverage.swift`,
    `Models/PresentSnapshot.swift`, `Services/StaleDeviceService.swift`,
    `Views/DeviceListView+Filters.swift` (the chip).
8.  **Overview and posture services:** `Services/OverviewLiveData.swift`, `CompliancePostureService`,
    `SecurityPostureService`, `ExtensionAttributeService`, `SecurityScoreInputs`, `ScoreCardFigures`,
    `OverviewView*`, the mobile readers and every `MobileSummary.device(` caller.
9.  **School:** `Engine/ReportEngine+SchoolSummary.swift`, `Services/SchoolFleetService.swift`,
    `Views/SchoolDashboard.swift`, `ReportEngine+SchoolDeviceScan.swift`, the School workbook; read
    each of the eight `partitionFleet` callers; School demo checked and given the same treatment
    (open: not yet read).
10. **Disclosure:** `ScopeFootnote` and its placements; workbook, HTML, log and webhook lines; AI
    input (`ReportNarrativeGenerator` metrics, `FleetInsight`). Each view gets a `#Preview` in
    `#if DEBUG` (class 20).
11. **Demo** (Design 9): `Models/DemoData.swift` (`scoped(_:)`), `DemoData+Mobile.swift`,
    `DemoData+SecurityCloud.swift`, `DemoData+Summaries.swift`, `PresentSnapshotBuilder.swift`,
    `OverviewView+Sections.swift`.
12. **Localization:** `app/Localization/Localizable.xcstrings`, `glossary.md`, seven languages.
13. **Settings row** in `Views/ConfigView.swift` with disabled/help parameters, product gate, strings.
14. **Documents:** `CHANGELOG.md` (Unreleased: Added, plus a Changed bullet per workbook row of
    Decision 6), `README.md`, `docs/architecture/*`, `docs/wiki/*`.
15. **Verification.** `cd app && swift build --build-tests`, then one `swift test` at a time under
    the lock; `class-sweep --changed` over each group (classes 1, 2, 3, 4, 5, 6, 8, 9, 10, 12, 13,
    15, 16, 17, 19, 20 answered; block kept for the PR body); `format-diff` with the switch off;
    `verify`; the CI-parity VMs; `render-previews` for every changed view; the owner's visual pass.

### Size and fit

15 steps, an estimated 65 files (four read families plus School, three config readers, about 20
history consumers, seven languages). **Verdict: follows 2913.** It does not fit a beta that is
otherwise ready: a partial slice would show the Overview and the Devices screen disagreeing about
how many devices there are. The one coherent smaller slice is mobile only, which is a different
feature. Build it after the current beta as one wave, Step 1 measurements first (they decide the
security and EA rows of Decision 4).

## Risks and Mitigations

1.  **A reader that does not call the seam.** The family lists are from reads, not runs.
    Mitigation: the agreement test, the class-sweep grep, and `FleetScopeReaderScanTests`, a source
    scan over `app/Sources` for reads of the `computers`, `device-compliance`, `security`,
    `ea-results` and `mobile-devices-list` kinds in which every hit is on an allow-list tagged
    "scoped" or "unfiltered"; a new reader fails until someone classifies it (the precedent is
    `PercentFormatTests`' allow-list).
2.  **Security on-counts cannot follow.** Decision 4 falls back to whole fleet with a caption.
3.  **Site-limited logins.** The left-out count may undercount; the caption names the source.
4.  **The Overview total differs from jamf-cli's pair.** Expected when on; both captioned.
5.  **Digest "added/removed" noise when a Mac flips managed state.** Disclosed as "left scope"; not
    suppressed.
6.  **Same-day flip.** Covered by `filling` and `freshSummaryIsBetter`; tests pin both.
7.  **Peer flip on a shared workspace.** Accepted (Decision 12); visible by the marker.
8.  **A summary written by an older build reads as whole fleet.** True by construction.
9.  **The `total - managed` sites.** Left as they are with the switch off; a separate decision
    changes default numbers.
10. **Change log (not built).** Must read unfiltered rows; this design adds no filter below any
    reader that records history.
11. **Size.** One wave, not shippable in slices.

## Future Improvements

*   One scoped loader for the four families (Decision 3 D).
*   Recount past days where `computers` snapshots are kept.
*   Skipping device scans for unmanaged Macs.
*   Site-aware use of jamf-cli's Managed Computers as the base.
*   Promote the OS and model views from `inventory-summary` to kept rows.

## Additional Resources

*   The review checklist: `docs/superpowers/review-checklist.md`.
*   The change-log design: `docs/superpowers/specs/2026-12-13-change-log-design.md`.
*   The Management Health design: `docs/superpowers/specs/2026-11-15-management-health-design.md`.
*   The stale basis and contact gap design: `docs/superpowers/specs/2026-10-05-stale-basis-and-contact-gap-design.md`.

## Review resolution

Four reviews ran (design, implementation-readiness, codebase-details, zoom-out). Their findings
are tagged **read** unless this line says otherwise. What I ran against the tree: `sed`/`rg` reads
of `ConfigView.swift:385-397`, `WorkspaceStore+Devices.swift`, `SchoolFleetService.swift:232-246`,
`ReportEngine+SchoolSummary.swift`, `ReportEngine.swift:537-550,925-952,590-640`,
`TrendStore.swift:725-760`, `StaleAgeCounts.swift:45-70`, `HtmlReport.swift:605-626`,
`ConfigSchema.swift:210-222`, `CoreDashboard.swift:3573-3592`; all **read**, none executed.

**Accepted, in every case checked against code above (read):**

*   School deferral against the standing rule (all four reviews): School is in (Decision 11).
*   Same-day flip mixes bases through `filling`: rule added (Design 6).
*   Three Mac-denominator rules: one function `keptMacTotal` and the "already excludes" branch.
*   Decision 5's default-output change: dropped; the merge order is copied, the merge is untouched.
*   Joined basis string breaks `RecordedStaleRule(key:)`: scope is its own pair; four stale
    comparers and the mobile bases added.
*   Chip predicate: `anyOf` on/not reported/not collected through one `queryScope` function.
*   Degenerate surfaces added (managed share, `SecurityCoverage.Line.managed`, Managed Devices row);
    Premise 12 corrected.
*   HTML raw versus kept lists; `security` filtered by `section == "device"`; HTML history file is
    aggregate (its entry was wrong).
*   Conditional security formula rebuilt through `SecurityFleetCounts.build`; mSCP and agent
    conditional; unmatched counts devices.
*   Source-scan test for Risk 1; default-off test file with goldens at a named SHA; fixtures named;
    `ConfigSchema` in Step 2; write, remove and non-boolean rules; screen services take parameters;
    keys built only when the switch is on; kept zero is measured; `numbersAreInRange`; metric
    table; `basisPoints` adds the scope only when a marker exists; ordering (guards before
    writers, Settings row last); `managementStateUnknown` and `SummaryDeviceMaps.mobileRows`
    removed; demo premise corrected (toggles are live in demo).
*   Zoom-out items taken: drop the Step 2 class fix; re-source `osCurrentPct` only; skip the stale
    recount on a marked day; `securityWholeFleet` replaces `wholeFleetShares` and the weighting.

**Rejected or reduced:**

*   Readiness M3 (name a static `isEnrolledManaged` helper): rejected for the zoom-out cut. Both
    sites already call `BinaryMissing.isUnmanaged`, so nothing needs extracting.
*   Codebase M1's Option B on the argument that the in-memory toggle needs no new state: accepted
    as the base (Decision 13 A now), but the demo Mac stays managed, so Mac scope in demo is not
    shown; recorded for the owner.
*   Zoom-out #11 (prose instead of signatures and site lists): rejected. The class rule requires the
    bypass sites named, and the typed-row signatures carry fixes S3 and S2.
*   Zoom-out #4 (drop the weighting entirely): reduced to the one boolean, because a whole-fleet
    security share beside a kept total would otherwise be weighted wrongly.
*   Design C1 (add the scope basis only when a marker exists): taken. Design C5 (Outreach): decided,
    unmanaged stale Macs leave the tiers and show in the Devices list.
*   Citation drift (`sameBasis :445-465`, `basisPoints :728`, `outputToggleRow :1152`): fixed where
    the spec cites them; other line numbers remain as the code maps gave them (read).

**Follow-up review (issue 565, CR2), kept as is:** the summary builds its unmanaged keys from the
`computers` and `device-compliance` kinds only, while the workbook and HTML readers take
`CoreDashboard.computersKinds` and `complianceKinds` (with the older `computers-list` and
`computers_list` folders). Widening the summary's keys alone would match the scope against a
snapshot that none of the summary's own figures read: the keys, the scoped OS-current share and
the score's computer-based factors read `cachedData(kind: "computers")` (`ReportEngine.swift`, the
summary section), and `cachedData` records each kind it reads as a collection source. A workspace
with only an older folder therefore has no `computers` rows in the summary, and what that costs
depends on the other source. The stale count reads `device-compliance` (and `computers` only for
an inventory or contact stale basis, where it falls back to the check-in alone). The keys are built
from either source (`FleetScope.unmanagedKeys` needs one of the two, and the marker names the other
under `unreadableSources`), so with `device-compliance` readable the Mac total and the stale count
are scoped by its flags, and `macsKey` is recorded whenever the kept total can be made
(`FleetScope.keptMacTotal`: an aggregate, and a readable overview when any Mac is left out). Only
the figures that read `computers` alone are not scoped: the OS-current share shows no share and
the score's computer-based factors have no rows. With neither source readable there are no keys,
`macsKey` is nil and every Mac figure is whole fleet. The security-derived shares read `security`:
when their rows cannot be recounted they stay whole fleet, the marker records `securityWholeFleet`
true, and the screens say so (`ReportEngine.securityShareBasis`). So no figure is scoped against a
snapshot it did not read, and the app is safe; an earlier version of this paragraph said legacy
inventory leaves no Mac figures at all, and a later one that the total, the stale count and the
contact gap read `computers`; neither was right (the summary builds no contact gap). The gap
closes only by moving every summary reader to the alias list at once, which is its own change
(`SourcesView.legacyCacheNames` names those folders as older builds' names). Read,
not run: `rg -n 'cachedData\(kind: "computers' app/Sources/JamfReports/Engine`.

**Open (not checked):** the title-row helper for per-sheet workbook notes; Present and notify card
sites beyond those listed; School demo data; the eight `partitionFleet` callers' device-or-user
split; jamf-cli flags that could omit unmanaged devices at collect time; the unverified
citations the reviews listed (`IssueRules`, `FleetInsight`, `ChartRenderer`, `TrendStore+AgentBackfill`).
