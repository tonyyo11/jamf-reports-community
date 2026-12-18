# Leaving unmanaged devices out of the app's figures

*   **Author:** the controller, for the owner.
*   **Status:** Draft 2026-12-17. Nothing is decided until the owner answers the questions at
    the end of "Decisions".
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
    of the four families that read device data (summary writer, workbook, HTML report and PDF, GUI).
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
    false, no, 0, Unmanaged; anything else is nil). Two models repeat
    `!isBinaryMissing && !BinaryMissing.isUnmanaged(managedState)` (`Models/ManagementHealth.swift:193-195`,
    `Models/EnrollmentSafetyNet.swift:184-186`). Two workbook sites compute "unmanaged" as
    `total - managedCount`, which counts a Mac with no flag as unmanaged (`Engine/CoreDashboard.swift:1693,1708`,
    `:3578-3580`); the archived epics plan already flags this (`docs/superpowers/archive/plans/2026-10-01-epics-207-226-mechanical-items.md:53`, the absent-is-not-zero class).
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
    `patch-status`, `inventory-summary` and `overview` carry none. The light mobile list
    (`MobileDeviceListRow`, `:1153`) has none, so `MobileFleetService.deviceCount(fromMobileDevicesListData:)`
    (`Services/MobileFleetService.swift:638`) counts every row and cannot exclude.
6.  **`computers` and `device-compliance` can disagree on one Mac, and the merge already picks
    one.** **Read:** `DeviceInventoryRecord.merge` takes `firstNonEmpty(managedState, other.managedState)`
    (`Models/Models.swift:612`) and `DeviceInventoryService.loadFromDisk` loads `computers` first, so
    the `computers` flag wins and `device-compliance` fills it only when `computers` has none.
    Decision 5 makes the scope use the same order on raw rows.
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
    only because the unmanaged count is zero; it cannot show equality. Step 1 of the plan measures
    it on a saved NFR snapshot before any figure depends on it.
11. **`freshSummaryIsBetter` can keep a stale basis.** **Read** (`Engine/ReportEngine.swift:589-640`):
    a run that lands no live source keeps the same-day summary unless it offers one of the listed
    upgrades. Flipping the switch and re-running without a fresh collect would keep the day's old
    basis. Step 4 adds a scope-differs upgrade.
12. **A Mac figure that is not a population figure.** The Compliance Posture KPI "Device
    Compliance (managed %)" (`Engine/CoreDashboard.swift:3576-3592`) is the managed share of all
    rows. Under exclusion it is 100% by construction, so it is not computed; Decision 6 says what
    shows instead.
13. **Demo.** **Read:** every demo Mac is "Managed" (`Models/DemoData.swift:422`,
    `DemoData+Security.swift:199`); demo mobile devices 10 and 20 are unmanaged
    (`managed: i % 10 != 0`, `Models/DemoData+Mobile.swift:114`), so 23 of 25 are managed.
    `DemoData.mobileDeviceCount = 25` is a constant read at `OverviewView+Sections.swift:34`,
    `PresentSnapshotBuilder.swift:173`, `DemoData+Summaries.swift:265` and
    `DemoData+SecurityCloud.swift:15-59` (the Security Cloud gap set is indexed 1 to 25).
14. **School has its own flag and its own membership seam.** **Read:** `SchoolFleetService.Device.isManaged`
    (`Services/SchoolFleetService.swift:26`) and `partitionFleet`
    (`:239`, trashed rows counted apart), called at eight sites.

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
    commit's, apart from the generated-at stamps. Check: `format-diff` between the base and the
    change on the committed fixtures shows no change to the workbook, the HTML headings or the CLI
    help. It does show one new config key and new string-catalog keys (the settings row and
    disclosure text); those are expected.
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
*   School workspaces (Decision 11).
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
    enrollment (Jamf binary missing, the enrollment safety net) and the Devices list keep them. A
    Devices count that opens the list carries the scope as an ordinary removable filter chip
    (`managed` is not `off`), so "a count and the list it opens are one function"
    (`Models/DeviceQuery.swift:18`, `Models/FleetCounts.swift:12-25`) still holds and an admin can
    remove the chip to see the devices.
*   **B. Hide them everywhere, the Devices list too.** One rule, but an admin cannot find the
    devices to fix or retire them, and the binary-missing finding (an unmanaged Mac that never
    checked in) disappears.
*   **C. Drop them from denominators only, keep them in lists and "Unmanaged" rows.** Smaller, but
    "Device Compliance (managed %)" and the mobile "Unmanaged" bucket then keep reporting what the
    request wants gone.
*   Fails (A): a surface that mixes a count with an enrollment finding (the Needs attention
    sentence) shows both; Decision 6 puts the disclosure beside it.

### Decision 2: what "unmanaged" means

*   **A (recommended). The Jamf Pro managed flag is explicitly false.** `BinaryMissing.isUnmanaged`
    (`managed(text) == false`) for Macs and `MobileSummary.Device.isUnmanaged` for mobile. A Mac
    with no readable flag is **unknown**: kept, and counted apart ("3 Macs report no managed
    state"). Check-in age and the Jamf binary are not part of it: a Mac can be unmanaged with the
    binary present, and a managed Mac can be silent. Settings help says so in one sentence.
*   **B. Not managed OR not checking in.** Mixes enrollment health into a scope; a stale managed
    Mac would leave the fleet and stale counts would stop meaning anything.
*   Class fix (not behaviour): `ManagementHealth` and `EnrollmentSafetyNet` call the shared
    predicate instead of repeating it (Step 2; no output changes). The two `total - managedCount`
    sites keep today's arithmetic when the switch is off, because moving them to `isUnmanaged`
    changes default outputs for fleets with unknown-state Macs. They are flagged for their own
    decision ("Found", and Risk 9). With the switch on they read the partition's counts.

### Decision 3: the seam, and why not the alternatives

*   **A (recommended). Scope at read, after load, at each family, through one partition.**
    `FleetScope` (new, `Models/FleetScope.swift`) holds the setting, the predicate and
    `partition(_:managedState:)` returning `(kept, leftOut, unknown)`. This is the shape of
    `SchoolFleetService.partitionFleet` (trashed rows counted apart, never in a figure) and of
    `StaleDeviceService`'s binary-missing exclusion that keeps a separate count. Snapshots stay
    raw, so a flip applies to the next read with no re-collect, and the unfiltered readers in
    Premises 7 to 9 stay unfiltered by not calling it.
*   **B. Rewrite saved snapshots at collect time** (`SnapshotRewriteWalk`, the pass the credential
    scrub and lost-mode rewrite use). Reaches every reader at once, but it deletes the rows binary
    missing, presence, SiteScope and the change log need, cannot be undone by a flip, and rewrites
    kept history. Rejected.
*   **C. Filter inside the typed record constructors** (`recordFromComputer`,
    `MobileSummary.device(_:)`). Those records feed binary missing and the safety net. Rejected for
    the same reason as B.
*   **D. Merge the four loader families into one scoped loader first.** The right long-term shape,
    larger than this feature. Future Improvements.
*   Rows with no managed flag (`security`, `ea-results`) are filtered by key. `FleetScope` builds
    an `UnmanagedKeys` value once per run from the `computers` rows (then `device-compliance`
    where `computers` has none, Decision 5): the Jamf IDs and the normalised serials of unmanaged
    Macs, using the join `ComputerDateIndex` and `HardwareEncryption.serialKey` already use. A row
    with neither key is kept and counted ("could not be matched"), never guessed by name.

### Decision 4: figures the app cannot recount

*   **A (recommended). Two lists, each figure on one of them, and the second list is captioned.**
    *Recountable* (follow the scope): the Mac total; stale count, ages and active devices; the OS
    and model maps and last-seen buckets (`SummaryDeviceMaps`); OS currency through the same
    calculator over the kept rows' versions; mobile figures from inventory rows; agent coverage,
    the mSCP compliance universe and the compliance proxy by device key; Protect and Security
    Cloud matched shares (numerator and denominator both over kept Macs); the per-device sheets
    and tiles; everything the GUI derives from the per-device list.
    *Re-sourced when the switch is on:* the OS-version and model views that today read
    `inventory-summary` with no device rows (Inventory Summary `CoreDashboard.swift:794`, Hardware
    Models `:1247`, the OS adoption chart `ReportEngine.swift:1577`, the Overview OS distribution
    `OverviewLiveData.swift:160`, `PresentController.swift:237`, and `osCurrentPct`
    `ReportEngine.swift:997-1005`) read the row-built version and model counts of kept `computers`
    rows instead. This is a source swap, so the surface is captioned "from device records". If the
    `computers` rows are unreadable, they stay on `inventory-summary` and are captioned whole fleet.
    *Aggregate* (stay whole-fleet, captioned "includes unmanaged Macs: Jamf Pro reports this
    figure for the whole fleet"): patch coverage per title and the fleet patch percentage
    (`PatchStatusService.fleetCompliancePct`), the `overview` rows including Managed and Unmanaged
    Computers and Devices, group member counts, policy and profile scope, and the Platform
    benchmark and audit results.
    *Conditional*: the security on-counts (FileVault, SIP, firewall, Gatekeeper). They are
    summary on-counts plus device rows that list the Macs lacking a control. If the `security`
    failure lists are complete and join to the unmanaged keys, the kept on-count is
    `on - (leftOut - leftOutFailing)` over `total - leftOut`, and the figures are recountable. If
    Step 1 shows the lists are capped or incomplete, they move to the aggregate list. This is
    **open** until Step 1.
*   **B. Re-derive everything from `computers` rows.** The `computers` file does not carry every
    control the `security` report does (**open**), and site-limited logins hold fewer rows than the
    server's total. Rejected.
*   **C. Refuse the switch when a figure cannot follow.** Makes the setting unusable.
*   "Every count agrees" therefore means every recountable count, with the exceptions named on the
    screen. A compound figure (the security score) mixes both lists; its basis string records the
    scope and its card names the whole-fleet inputs.

### Decision 5: which flag wins

*   **A (recommended). `computers` first; `device-compliance` fills a Mac with no `computers`
    flag.** This is the order of `DeviceRecordMerger` (Premises 6), so the GUI's merged record and
    the engine's raw-row readers use one rule. One gap: `managedLabel` returns a non-parseable
    non-empty text unchanged (`Services/DeviceInventoryService.swift:858-863`), and `firstNonEmpty`
    then stops `device-compliance` filling it. `FleetScope`'s rule is therefore "the first source
    whose flag parses": `computers`, else `device-compliance`. Step 1 measures how often they
    differ; if it is not zero, the merge routes `managedState` through the same function so the
    screens and the engine agree, and that is a default-output change with a CHANGELOG Fixed
    bullet. `FleetScope.unmanagedKeys(computers:compliance:)` is the one place raw-row readers get
    the rule. Mobile uses `general.managed` from the inventory.
*   **B. Either says false.** A Mac that has already been re-enrolled would stay out on a stale
    row.
*   Without mobile inventory rows (only the light list), nothing is excluded on mobile and the
    surface says "mobile management state was not collected" (checklist class 16), not zero.

### Decision 6: degenerate and finding surfaces under the switch

*   **A (recommended).**
    *   "Device Compliance (managed %)" and the Active Devices "Managed" and "Unmanaged" rows: the
        percentage is not computed; the row reads "Unmanaged left out: N" (workbook English text
        stays English, `CLAUDE.md` Localization).
    *   Mobile: the Needs attention tile drops its unmanaged part; the supervision "Unmanaged"
        bucket is removed; `FleetInsight` drops its "Unmanaged mobile devices" fact (it is
        lower-is-better, so a zero would read as an improvement). Each says "N unmanaged left out".
    *   The attention reason `.unmanaged` (mobile and School) and the `MobileFinding.unmanaged`
        card are not shown for left-out devices.
    *   Binary missing is computed before the partition and keeps its own line, Outreach tile and
        Needs attention sentence; the left-out count includes those Macs and says "N of them have
        no Jamf binary and stay under Outreach".
*   **B.** Show 0 or 100%. Fails the "absent is not zero" rule and reads as an improvement.

### Decision 7: collect planning and scans stay unfiltered

*   **A (recommended). The scope never reaches collect.** `FleetState.presence`, `skippedSides`,
    `deviceCount` for planning and `SiteScope` read the unfiltered rows (Premises 8), so a fleet
    that is all unmanaged does not skip collecting itself. Device-scan targets stay as they are:
    scanning an unmanaged Mac is a collection choice; scan results that become figures reach the
    scope through the families, like any other row. If a later change wants to skip scanning
    unmanaged Macs it is its own design (a different seam: `ReportEngine+DeviceScan.swift:263`).

### Decision 8: history

*   **A (recommended). A basis marker, no recount.** `DailySummary.fleetScope`
    (`RecordedFleetScope`) is written only when the switch is on and absent otherwise. It holds
    two **keys** and some display counts. `macsKey` and `mobileKey` are `"unmanaged-out"` when that
    population was scoped on this run, and nil when the switch was on but the population could not
    be (no readable `computers` rows; mobile with only the light list). Only the keys are compared
    as a basis; `macsLeftOut`, `mobileLeftOut`, `macsUnknown` and `wholeFleetShares` (the shares
    left whole fleet, Decision 4) are for display and weighting, so a day-to-day change of a count
    is never read as a change of definition. Absent means whole fleet. It is never
    back-filled from a neighbouring day (unlike `withUnknownRulesFilled`, `TrendStore.swift:~765`,
    where absent means unknown). Past days stay as recorded; the Trends line breaks at the flip
    with the existing definition-change marker and a plain reason.
*   **B. Write the unmanaged counts on every day, switch on or off.** Allows "with them back"
    figures going forward, but adds fields to every `summary.json` and breaks "off means
    unchanged". Rejected.
*   **C. Recount past days.** `TrendStore.resolvingStale` (`Services/TrendStore+StaleRecount.swift`)
    recounts stale ages from the kept `device-compliance` snapshot, and only where it is kept. No
    past summary recorded Mac managed counts, `totalDevices` and the security shares come from
    jamf-cli aggregates, and retention may have removed the snapshots. Not now.
*   The marker is compared before the per-metric `switch` in the three places that read a basis
    (Design, section 6), for every Mac- and mobile-population metric. Metrics that already carry a
    basis combine, not replace: `stale` and `activeDevices` use `"\(staleRule.key)|unmanaged-out"`,
    the security score appends it to `securityScoreBasis`. `patchPct` is an aggregate figure and
    keeps its own basis unchanged.
*   Day-bound consumers read the day's recorded marker, not today's setting (Design, section 6).

### Decision 9: default off, and what "unchanged" covers

*   **A (recommended). Default off; the key is absent from a config that does not set it.** The
    Settings switch writes the key only when it differs from the file (the `applyStaleBasis`
    rule, `Services/ConfigService.swift:938-947`), so turning it on and off again leaves the file
    as it was. "Unchanged" covers generated outputs (summary, workbook, CSV folder, HTML, PDF,
    CLI) and not the config-key and catalog-key lists, which gain one entry each.

### Decision 10: the stale-exclusion comment

*   **A (recommended). Fix the comment in this change.** `config.example.yaml:802` says stale Macs
    are excluded from compliance and agent counts; they are not (Premises 2). Reword to what the
    code does (active devices subtract stale Macs; compliance and agent counts cover the whole
    fleet), in Step 3. It is a comment, not behaviour.
*   **B.** Make the sentence true. That is a design of its own and would change default figures.

### Decision 11: School

*   **A (recommended). Not in this change.** The request is Jamf Pro. A School workspace already
    reports Managed and Unmanaged as separate rows and counts trashed devices apart through
    `partitionFleet`. The switch is shown on a School workspace disabled with "Applies to Jamf Pro
    workspaces", no School figure reads the key, and a test pins that a School run with the key
    set is byte-identical to one without (checklist class 4). Adding School later is one more
    predicate in `partitionFleet` plus its summary writer and demo (Future Improvements).
*   **B.** Share the key now. Eight call sites reach `partitionFleet`, but the School summary
    writer, its trend columns ("Managed mobile devices") and demo each need the marker and
    disclosure, and a School tenant cannot be verified from this Mac beyond demo data.

### Decision 12: the shared workspace

*   **A (recommended). Accept; do not pin.** The pin covers keys that move data or egress
    (`Services/SharedConfigPin.swift`). This one changes what is counted, and every day's marker
    already names the basis it was written under (`DailySummary.collectedByHost` names the Mac).
    A peer that flips it in a shared `config.yaml` changes every Mac's figures from the next run;
    the Trends break and the marker make that visible. Settings help says the setting is shared on
    a shared workspace.
*   **B.** Add a Doctor row when a shared workspace's last seven summaries mix bases. More code
    for a case the marker already makes visible.

### Decision 13: demo

*   **A (recommended). The switch is disabled in demo mode with `DemoData.liveOnlyHelp`, like the
    Config screen's other file-backed controls (`Views/ConfigView.swift:390-395`; checklist
    class 10); demo is rendered with the scope on through a test-built `DemoData` scope value.**
    **Read:** no in-memory demo toggle exists for a config key, so none is built. The two
    unmanaged demo mobile devices (10 and 20) show the feature in renders and tests; demo Macs are
    all managed and stay so, because making a demo Mac unmanaged moves Management Health and
    Outreach figures with the switch off. Mac scope is exercised by a committed fixture and an NFR
    render. Demo mobile counts are derived from the demo snapshot, not from constants (Design,
    section 9).
*   **B.** An in-memory demo toggle in `WorkspaceStore`: lets the owner click it in demo mode, but
    is new state with no precedent. Pick it if live demonstration matters more than precedent.

### Questions for the owner

1.  Decision 1 A: the Devices list keeps unmanaged devices behind a removable chip. Acceptable?
2.  Decision 4: security on-counts follow the scope only if Step 1 proves the failure lists
    complete. Accept a fallback to whole-fleet with a caption if not?
3.  Decision 11: School deferred. Acceptable?
4.  Size and fit: build for the beta after the current one (recommended), or hold for 3.0.0?

## Design

### 1. The seam

`Models/FleetScope.swift` (new). `Sendable`, no UI types.

```swift
struct FleetScope: Sendable, Equatable {
    var excludesUnmanaged: Bool                       // devices.exclude_unmanaged, default false
    static let whole = FleetScope(excludesUnmanaged: false)

    /// Explicit false only (BinaryMissing.isUnmanaged); unknown is kept.
    func keeps(managedState: String) -> Bool
    func keeps(mobileManaged: Bool?) -> Bool

    /// The counted items, the number left out, and the number kept with no managed state.
    func partition<T>(_ items: [T], managedState: (T) -> String)
        -> (kept: [T], leftOut: Int, unknown: Int)

    /// Keys for rows that carry no flag, built once per run from `computers`, then
    /// `device-compliance` for a Mac `computers` has no flag for (Decision 5).
    static func unmanagedKeys(computers: [[String: Any]], compliance: [[String: Any]])
        -> UnmanagedKeys                              // Jamf IDs and normalised serials
    func keeps(row: [String: Any], keys: UnmanagedKeys) -> KeepResult   // .kept/.leftOut/.unmatched
}
```

With `excludesUnmanaged == false` every function returns its input unchanged and counts zero left
out; the families call it unconditionally, so there is no second code path to drift.

`FleetScopeNote` (also in `Models/FleetScope.swift`) carries `macsLeftOut`, `mobileLeftOut`,
`macsUnknown`, `unmatchedRows` and `wholeFleetFigures: [String]`, and renders the one disclosure
sentence per surface (section 7). Each count is `Int?`: nil means the source could not be read
(class 16), which is different from 0.

### 2. The four families, in order, with their bypass sites

The class fix names the seam each site bypasses and routes every sibling in the same change. The
grep for the PR body: `rg -n "managedFlag\(ofComputer|\.managed == (true|false)|isUnmanaged|managedCount|managedState" app/Sources`
plus the loader greps in each family below.

1.  **Summary family** (`ReportEngine.buildSummaryFromCLI` and its extensions). Mac total
    (`totalDevices`) becomes `summaryTotal - macsLeftOut` when the security summary is the source
    (with the switch on only, the kept-row count replaces the aggregate base when `computers` is complete; SiteScope decides, Step 5; with it off the aggregate base is untouched);
    `staleCount`, `staleAges`, `staleSource` rows (`:955-990`) and the `rows.filter isStale`
    fallback at `:989` both over kept rows; `SummaryDeviceMaps.jamfPro` and `.mobile`;
    `osCurrentPct`; agent coverage (`SecurityAgentCoverage.percent(fleet:)`); the mSCP universe
    (`MSCPComplianceService.swift:62`); the compliance proxy; `MobileSummary.build`, `figures` and
    `mobileOnlySummary`; `ReportEngine+ManagementSummary`, `+EnvironmentFinalize` (Protect and
    Security Cloud matched shares, both sides), `+FleetChanges` (`SnapshotFleetDrift` over kept
    rows for both days, Risk 5) and `SecurityFleetCounts.build` callers (`:1100`, `HtmlReport.swift:839`,
    `SecurityPostureService.swift:185`, `CoreDashboard.swift:281,3134,3150,3566`,
    `DemoData+Security.swift:761`).
2.  **Workbook family** (`CoreDashboard`). One scoped row loader replaces the three styles of load
    for `computers`, `device-compliance` and mobile inventory: `loadDeviceComplianceRows`
    (`:867`) already exists as the sheet seam; `loadLatestTyped` at `:1451` and `:3232` and the raw
    `computers` reads at `:1157,1506,2750,2802` call it (or the keys) instead. The CSV folder
    follows because it serialises the same cells. Executive metrics (`:3100-3104`) are also the AI
    narrative input, so the note travels with them.
3.  **HTML family** (`HtmlReport.loadInputs.rows`, `+Inputs.swift:104-245`). Its local `rows()`
    reads `security`, `device-compliance`, `computers`, `ea-results`. It builds
    `staleMacCount`, `binaryMissingCount` (unfiltered, Decision 6), `contactGapCounts`,
    `ManagementHealth` and `totalDevices`; the consumers in `HtmlReport.swift:194-227,833-839`,
    `+Glance`, `+Sections`, `+Layout:245-290,341-381` and `+Mobile` then follow. PDF is the same
    HTML (`Engine/PDFExporter.swift`).
4.  **GUI family.** `DeviceInventoryService.load` keeps every record (it feeds binary missing and
    the list); the scope is a `DeviceRules` field (`Models/FleetDevice.swift:230`, built at
    `Services/WorkspaceStore+Devices.swift:8`) and a `FleetDeviceStore.Source` field, so a flip
    re-derives. `FleetCounts`, `SecurityCoverage` (`:224-253`), `PresentSnapshot` and the
    `DeviceQuery` chip read it; `OverviewLiveData` (`:160-470`), `CompliancePostureService`,
    `SecurityPostureService`, `ExtensionAttributeService`, `ComplianceBenchmarksService` (aggregate
    list), `MSCPComplianceService`, `StaleDeviceService.snapshot` (tiers over kept; binary-missing
    count unfiltered), and the three mobile readers (`MobileFleetService.Snapshot`,
    `CoreDashboard.normalizeMobileInventory`, `SummaryDeviceMaps.mobileRows`) read it.
5.  **Direct `computers/` readers and EA readers** use the keys: `HardwareEncryption.swift:88`,
    `EnrollmentSafetyNet.swift:109` (stays unfiltered), `DDMDeviceStatusService.swift:211`,
    `ConfigDoctorService.swift:805`, `SecurityScoreInputs.swift:86,101`, `MacSectionFacts`,
    `ComputerScoreFacts.decodeSnapshot`, `PeriodEAReader`, `EAParseHealthService`, `EASheets`.

Sites that stay unfiltered by design are listed in Premises 7 to 9 and Decision 7. The plan puts a
test on each: they must give the same answer with the switch on and off.

### 3. Figures, one table

| Figure | Scope | Source after the change |
|---|---|---|
| Mac total, Devices tile | Follows | summary total minus Macs left out (Step 1 decides the base) |
| Stale, active, stale ages | Follows | kept `device-compliance` rows |
| OS current, OS and model views (Mac) | Follows, source swap | the existing calculator over kept `computers` versions, captioned; else `inventory-summary`, whole fleet |
| FileVault, SIP, firewall, Gatekeeper | Conditional (Decision 4) | on-count adjusted by the join, else whole fleet and captioned |
| Agent coverage, mSCP, compliance proxy | Follows | kept device keys |
| Protect, Security Cloud matched | Follows | kept Macs on both sides |
| Mobile counts and shares | Follows when inventory rows exist | `MobileSummary.build` over kept devices |
| Patch coverage | Whole fleet | aggregate, captioned |
| `overview` Managed/Unmanaged | Whole fleet | aggregate, captioned |
| Groups, policy and profile scope, Platform benchmarks | Whole fleet | aggregate, captioned |
| Security score | Mixed | basis records the scope; card names whole-fleet inputs |
| Binary missing, safety net, presence | Unfiltered | by design |

### 4. The Overview total against jamf-cli's Managed + Unmanaged

With the switch off nothing changes: `totalDevices` is the security summary's count and, per
Premises 10, may or may not equal Managed + Unmanaged Computers (open until Step 1). With the
switch on, the Overview "Devices" tile is kept Macs plus kept mobile devices, and the tile's
caption states the source ("from device records; N unmanaged left out"). The jamf-cli pair stays
as jamf-cli reports it wherever it is printed (the workbook's Fleet Overview sheet), captioned
"Jamf Pro, whole server". It is server-wide and not site-aware, so it is a cross-check and never
the base. Two screens that print the two figures keep both and caption each source (owner ruling).
A site-limited login holds fewer `computers` rows than the server total: `SiteScope` (unfiltered)
decides whether the row count may replace the aggregate base; when it cannot, the total is
`aggregate - macsLeftOut` and the caption says "left-out count from the rows this login can see".

### 5. What unmanaged means for mobile

`general.managed == false` in the mobile inventory (`MobileSummary.Device.isUnmanaged`,
`Models/MobileSummary.swift:57-70`); `managed == nil` is unknown and kept
(`managementStateUnknown`). Mobile managed counts already exist (`MobileSummary.managed`,
`Services/MobileFleetService.swift:336-340`), so the mobile partition is exact when inventory rows
were collected. The three mobile readers all go through `FleetScope.keeps(mobileManaged:)`; the
light list's `mobileDeviceCount` is not excluded and is shown whole with its caption.
`MobileSummary.supervised` is already taken over managed devices; the other shares (passcode, data
protection, OS) use all devices as the denominator today (`Models/MobileSummary.swift:105-125`)
and move to kept devices. Mobile attention findings and the `.unmanaged` supervision bucket go
under Decision 6.

### 6. History and trends

`DailySummary.fleetScope: RecordedFleetScope?` (`Services/SummaryJSONParser.swift`). A summary
written before the field existed, or with the switch off, has none, and none means whole fleet.
Every consumer below gets the marker, with the grep `rg -n "securityScoreBasis|patchPctBasis|osCurrentComparable|comparableValues|comparablePoints|complianceIsProxy|definitionChange|sameBasis" app/Sources`
in the PR body:

*   `TrendStore.basisPoints` (`:726`): before the per-metric `switch`, any Mac- or
    mobile-population metric returns the scope basis; `.stale`, `.activeDevices` and the score
    combine. `comparablePoints`, `comparableValues`, `definitionChangeDates`,
    `definitionChangeReason` (new text: "Unmanaged devices left out from this day") and
    `latestValuesComparable` follow.
*   `MetricAlertEvaluator.sameBasis` (`:422-458`, `default: true` today): the same metric set, so a
    `drops_more_than` rule never fires on a flip. Its `.totalDevices` case (`:75,110,143,193`) is
    the one most likely to fire.
*   `IssueRules.swift:164,329`; `FleetInsight` `comparable:` closures (`:203-232,266,282-294`);
    `HtmlReport+Glance` `comparable:` closures (`:46-62`); `PeriodReportModel.definitionChanged`
    (`:127-134`) and `PeriodReportEmitter`; `OverviewChanges` (`:265-287`); `TrendsHeroModel`,
    `TrendsView+Charts`, `TrendsSupport`, `SlideImage`, `ChartRenderer` (it already breaks the line
    and draws a marker per definition change); `FleetChangeSummary` and `ChangeFilter`.
*   `FleetRollup` and `FleetWorkbookModel`: a rollup over workspaces with different markers adds a
    "mixed basis: N of M workspaces leave unmanaged devices out" note, as it does for patch and
    score bases.
*   `DailySummary.forPresenting()` classifies the field for Present (it carries counts and no
    names, so it is presentable); `DailySummaryPresentingTests` fails until it is classified.
*   `freshSummaryIsBetter` gains "the two summaries' keys differ and `fresh` measured the Macs",
    so a flip followed by a run without a live source rewrites the day (Premises 11), while a run
    that could not read `computers` (nil keys, nil counts) never replaces a measured day (the
    existing `fresh.totalDevices == 0` guard stays first).
*   **Day-bound readers** use the day's recorded marker, not today's setting. A scoped day's
    recorded `staleAges` are already scoped and are used as they are. The stale recount (a new
    rule over the kept snapshot, `TrendStore.resolvingStale`) runs on a scoped day only when it
    can rebuild the same `unmanagedKeys` from that day's `computers` and `device-compliance`
    files (Decision 5's rule); if either is gone, the day keeps its recorded ages.
    `TrendStore+AgentBackfill` fills only days without a marker.
*   **Stored totals on a scoped day.** `totalDevices` holds kept Macs; `mobileDeviceCount` holds
    kept mobile devices when `mobileKey` is set and the whole count otherwise. The whole-fleet Mac
    count is `totalDevices + macsLeftOut`. A share left whole fleet (`wholeFleetShares`) is
    weighted by that whole count, never by the kept `totalDevices`: `FleetRollup`'s weighted sums
    (`:46,68,115-137`), `TrendStore+AgentBackfill:49` and `SecurityFleetCounts` read the list
    before they multiply.
*   **The HTML report's own history file** (`html.track_history`, `html.history_file`, off by
    default, `Engine/HtmlReport.swift:554,606-686`) appends the run's timestamp and OS-version
    counts from the `security` rows. With the switch on it takes the kept rows, so its chart steps
    at the flip with no marker. It is an opt-in second history store with its own file format;
    a marker for it is its own design (grep: `rg -n "appendHistoryEntry|HistoryEntry" app/Sources`).
    Flagged, not fixed.

### 7. Honesty: where the disclosure appears

One `FleetScopeNote` renders the sentence everywhere; nothing prints "0" or a hidden gap.

*   **Screens:** a footnote component (`ScopeFootnote`, used by Overview, Fleet, Security
    posture, Compliance posture, Outreach, Trends and the Devices bar) reads the note from the
    workspace store. English: "N unmanaged Macs and M unmanaged mobile devices are left out of
    these figures." With a nil count: "Unmanaged Macs could not be counted this run." With unknown:
    "K Macs report no managed state and are counted." Aggregate figures carry their own caption.
*   **Workbook:** one row on Cover and Executive Summary, one note row on each sheet that prints a
    device total, and the changed rows of Decision 6. Every change is a CHANGELOG Changed bullet
    (the workbook-layout rule). Text stays English.
*   **HTML and PDF:** one strip under the header and the same caption on aggregate sections.
*   **CLI and logs:** one headless log line, "unmanaged devices left out: Macs N, mobile M".
*   **Webhook cards:** the alert card's measured-value line carries "(unmanaged left out)".
*   **AI input:** `executiveMetrics` and `FleetInsight` carry the note, so a narrative cannot
    present kept counts as the whole fleet.
*   **Trends:** the definition-change marker and its reason.

### 8. Config

`devices:` is a new block, `devices.exclude_unmanaged: false`. It is a population choice, not a
threshold and not a display format, so it does not go under `thresholds` or `display`. Readers
(checklist class 6: each names its reader):

| Reader | Where |
|---|---|
| Engine decode and default | `DevicesConfig` in `Engine/ConfigDecoder.swift`, accessor on `ReportConfig`; `ConfigSchema` learns the key from `CodingKeys` |
| Settings state and write | `ConfigState.excludeUnmanaged`, read and `apply` in `Services/ConfigService.swift` (only when it differs from the file) |
| Devices screen raw reader | `DeviceInventoryService.ConfigHints` and `loadConfigHints` (`:296-330`), the second raw reader most likely missed |
| Re-derive trigger | `DeviceRules.excludeUnmanaged` and `FleetDeviceStore.Source` |
| Stale recount | `TrendStore+StaleRecount` loads its own config; it reads the day's marker instead |
| Config Doctor | the `switches` array (`ConfigDoctorService.swift:534-569`), so a typo such as `yes` is named and not silently off; `ConfigDoctorService+Values` default row |
| Edited-keys list | `ConfigEditedKeys.derive` (`Services/ConfigEditedKeys.swift:11-36`) |
| Settings UI | `outputToggleRow` in `Views/ConfigView.swift` (`:1105-1112`), disabled on a School workspace; demo per Decision 13 |
| Documents | `config.example.yaml` (comment says what is left out and what is not), `docs/architecture/config-reference.md`, `collect-and-config.md`, `docs/wiki/04-Configuration-and-Templates.md`, `Glossary.md`, `README.md` |

Not needed: `SharedConfigPin` (Decision 12) and the diagnostic bundle key list (a boolean is kept
as written). The headless CLI and scheduled runs read the key through `ConfigLoader.load` like
every other key.

### 9. Demo

With the switch disabled in demo (Decision 13), scope-on demo is a test and render value. The
Overview, Fleet and Present screens in demo read mobile counts from `DemoData.mobileSummary`
(built by `MobileSummary.build` over the 25 demo devices), not the constant
`DemoData.mobileDeviceCount`; the five readers listed in Premises 13 take the derived value, and
the Security Cloud gap indices (`DemoData+SecurityCloud.swift:15-59`) skip left-out devices. With
the switch on, demo shows 23 mobile devices, a "2 unmanaged left out" note, no mobile Unmanaged
bucket and Needs attention without its unmanaged part. With it off, every demo figure is the same
as today (a test pins it).

### 10. Localization

All screen text goes through `L()`; the disclosure sentences are two whole strings per plural
(`n == 1 ? ... : ...`), never a suffix. Workbook, HTML, CLI, log and webhook text stay English
(`Localization.english { }` around report generation). New terms for `app/Localization/glossary.md`:
"left out", "unmanaged", "no managed state", "whole fleet". No fixed English value is displayed, so `LK` and `LShown` are not needed. After the strings: `app/scripts/sync-strings.zsh --prune-stale`, translate every
new key into the seven languages; `LocalizationCatalogTests` and
`HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` must pass.

## What each workspace gets

| Workspace | Gets |
|---|---|
| Jamf Pro (Macs and mobile) | The switch and everything above. |
| Jamf Pro, mobile only (no Mac side) | Mobile figures follow the scope; the Mac line says "no Macs". |
| Jamf Pro with Protect or Security Cloud | Matched shares count kept Macs on both sides (Decision 4). |
| Jamf Protect only, Security Cloud only | Nothing: no device records with a managed flag; the switch is hidden (product gate seams, class 4). |
| Jamf School | Nothing in this change; the switch is shown disabled (Decision 11). |

## Testing

*   **Seam:** `FleetScopeTests`: only an explicit false is unmanaged (`false`, `no`, `0`,
    `Unmanaged`); unknown and blank are kept and counted; `computers` wins over `device-compliance`;
    a row with no key is kept and counted unmatched; off returns input unchanged.
*   **Agreement:** one fixture fleet (30 Macs, 4 unmanaged, 2 unknown, 2 binary missing; 10 mobile
    devices, 2 unmanaged) computed on the summary, the workbook cell, the HTML text and
    `FleetCounts`: kept totals agree, left-out counts agree, aggregate figures are captioned.
*   **Default off:** `format-diff` base against change on the committed fixtures shows no workbook,
    HTML or CLI-help change; `summary.json` has no `fleet_scope` key; a golden pins it.
*   **Unfiltered sites:** presence, `skippedSides`, SiteScope, binary missing, safety net and
    device-scan targets return the same answer with the switch on and off.
*   **History:** `sameBasis`, `basisPoints`, `comparablePoints` break at a flip; `drops_more_than`
    does not fire; `freshSummaryIsBetter` rewrites on a scope difference; the stale recount and the
    agent backfill respect a day's marker; `DailySummaryPresentingTests` classifies the field;
    rollup note.
*   **Config:** the decoder default, `ConfigService` read and write (writes only on a difference),
    `loadConfigHints`, `ConfigSchema` knows the key, Doctor names a non-boolean, `ConfigEditedKeys`
    lists it.
*   **School:** a School workspace with the key set produces the same bytes as without.
*   **Demo:** 25 mobile devices off, 23 on; the five constant readers agree.
*   **Real data:** Step 1's measurements on a saved NFR snapshot are kept as a test of the join
    (not the data).
*   **Visual:** every changed view has a `#Preview` in `#if DEBUG`, rendered dark at
    `PageScaffold.minSupportedWidth` through the `render-previews` skill; commits carry
    "DRAFT — needs visual verification" and the owner passes them.

## Detailed Implementation Plan

Paths are relative to the repository root; `Sources/` is `app/Sources/JamfReports/` and `Tests/`
is `app/Tests/JamfReportsTests/`. Every step compiles, passes its tests and lands with a caller
or a test. Commit after each step. No push, no PR.

### Group 1: measurement, seam, config, marker

1.  **Measure (no product code).** On a saved NFR snapshot set (read only; no jamf-cli run): does
    `security` `total_devices` equal Managed + Unmanaged Computers; do the `security` failure
    lists hold every Mac and join by serial to `computers`; how often do `computers` and
    `device-compliance` disagree on the managed flag; do `ea-results` rows carry a Jamf ID or
    serial. Write the answers into this spec's Premises 10 and Decision 4, and add a small
    fixture under `Tests/JamfReportsTests/Fixtures/`. Gate: if the failure lists are not complete,
    Decision 4's conditional list moves to the aggregate list before Step 5.
2.  **`Sources/Models/FleetScope.swift`** (create), `Tests/FleetScopeTests.swift` (create).
    `Sources/Models/ManagementHealth.swift`, `Sources/Models/EnrollmentSafetyNet.swift` (modify):
    call the shared predicate; their tests must not change output.
3.  **Config and Settings.** `Sources/Engine/ConfigDecoder.swift`, `Sources/Services/ConfigService.swift`,
    `Sources/Services/DeviceInventoryService.swift` (`ConfigHints`),
    `Sources/Models/FleetDevice.swift` (`DeviceRules`), `Sources/Services/FleetDeviceStore.swift`
    (`Source`), `Sources/Services/WorkspaceStore+Devices.swift`,
    `Sources/Services/ConfigDoctorService.swift`, `+Values.swift`,
    `Sources/Services/ConfigEditedKeys.swift`, `Sources/Views/ConfigView.swift`, `config.example.yaml`
    (modify; the comment fix of Decision 10 here); `Tests/` for each reader. The key has a reader
    in the same change (class 6).
4.  **Marker.** `Sources/Services/SummaryJSONParser.swift` (`RecordedFleetScope`,
    `forPresenting`, `filling`), `Sources/Engine/ReportEngine.swift` (`freshSummaryIsBetter`
    only); tests, including `DailySummaryPresentingTests`.

### Group 2: the engine families

5.  **Summary family** (Design, section 2, item 1): `Sources/Engine/ReportEngine.swift` and its extensions,
    `Sources/Services/SummaryDeviceMaps.swift`, `Sources/Models/MobileSummary.swift`,
    `Sources/Models/SecurityFleetCounts.swift`, `Sources/Services/MSCPComplianceService.swift`,
    `Sources/Models/SecurityAgentCoverage` callers, `SnapshotFleetDrift`. Writes the marker.
6.  **Workbook family** (Design, section 2, item 2): `Sources/Engine/CoreDashboard.swift` and `+ManagementHealth`,
    `Sources/Engine/ReportEngine.swift` chart sheet, `SchoolDashboard` untouched; the Decision 6
    rows; the CSV folder follows. Run `format-diff` here with the switch off.
7.  **HTML family** (Design, section 2, item 3): `Sources/Engine/HtmlReport+Inputs.swift`, `HtmlReport.swift`, `+Glance`,
    `+Sections`, `+Layout`, `+Mobile`; PDF follows.

### Group 3: the screens

8.  **Device store and counts** (Design, section 2, item 4): `Sources/Services/DeviceInventoryService.swift`,
    `FleetDeviceStore.swift`, `Sources/Models/DeviceQuery.swift`, `FleetCounts.swift`,
    `Sources/Services/SecurityCoverage.swift`, `Sources/Models/PresentSnapshot.swift`,
    `Sources/Services/StaleDeviceService.swift`, `Views/DeviceListView+Filters.swift` (the chip).
9.  **Overview and posture services:** `Sources/Services/OverviewLiveData.swift`,
    `CompliancePostureService`, `SecurityPostureService`, `ExtensionAttributeService`,
    `SecurityScoreInputs`, `ScoreCardFigures`, `OverviewView*`, and the three mobile readers
    (`MobileFleetService`, `normalizeMobileInventory`, `SummaryDeviceMaps.mobileRows`).

### Group 4: history consumers

10. `Sources/Services/TrendStore.swift`, `TrendStore+StaleRecount.swift`, `TrendStore+AgentBackfill.swift`,
    `MetricAlertEvaluator.swift`, `Models/IssueRules.swift`, `Intelligence/FleetInsight.swift`,
    `Engine/HtmlReport+Glance.swift`, `PeriodReportModel.swift`, `FleetRollup.swift`,
    `Models/OverviewChanges.swift`, `Views/Trends*`, `Services/SlideImage.swift`,
    `Engine/ChartRenderer.swift`, `Models/FleetChangeSummary.swift`; tests per Testing.

### Group 5: disclosure, demo, text, documents

11. `ScopeFootnote` and its placements; workbook, HTML, log and webhook lines; AI input
    (`ReportNarrativeGenerator` metrics, `FleetInsight`). Each view gets a `#Preview` in
    `#if DEBUG` (class 20).
12. Demo (Design 9): `Sources/Models/DemoData.swift`, `DemoData+Mobile.swift`,
    `DemoData+SecurityCloud.swift`, `DemoData+Summaries.swift`, `PresentSnapshotBuilder.swift`,
    `OverviewView+Sections.swift`; a scope-on `DemoData` value for tests and renders.
13. Localization (Design 10): `app/Localization/Localizable.xcstrings`, `glossary.md`.
14. Documents: `CHANGELOG.md` (Unreleased: Added, plus a Changed bullet per workbook row of
    Decision 6), `README.md`, `docs/architecture/*`, `docs/wiki/*`.
15. **Verification.** `cd app && swift build --build-tests`, then one `swift test` at a time under
    the lock; the `class-sweep` skill with `--changed` over each group (classes 1, 2, 4, 5, 6, 8,
    9, 10, 12, 13, 15, 16, 17, 19, 20 answered; its block kept for the PR body); `format-diff` with
    the switch off; the `verify` skill; the CI-parity VMs for the Swift 6.1 and 6.2 floors; the
    `render-previews` skill for every changed view; the owner's visual pass.

### Size and fit

About 15 steps, an estimated 60 files (four read families, three config readers, about 14
history consumers, seven languages). It does not fit a beta that is otherwise ready: a beta that
carries only some families would show the Overview and the Devices screen disagreeing about how
many devices there are, which breaks the one goal that matters. The one coherent slice is mobile
only (one measured seam, exact managed counts, demo data ready), which is a different, smaller
feature than the one asked for. Recommend: build after the current beta, as one wave, with the
Step 1 measurements first (they decide Decision 4 and cost a day, not a week).

## Risks and Mitigations

1.  **A reader that does not call the seam.** The family lists are from reads, not runs.
    Mitigation: the agreement test, the class-sweep grep, and a unit test that lists every
    `computers`-reading loader name and fails on a new one that does not call `FleetScope`.
2.  **Security on-counts cannot follow.** Decision 4 falls back to whole-fleet with a caption.
3.  **Site-limited logins.** The row count is smaller than the server's total, so the left-out
    count may undercount. Mitigation: caption names the source of the count; SiteScope unfiltered.
4.  **The Overview total differs from jamf-cli's pair.** Expected when on; both captioned.
5.  **Digest "added/removed" noise when a Mac flips managed state.** With scope applied to both
    days by the day's own flag, a Mac that becomes unmanaged leaves the counted fleet and one that
    returns arrives again. Disclosed as "left scope"; not suppressed.
6.  **Same-day flip.** Covered by `freshSummaryIsBetter`; a test pins it.
7.  **Peer flip on a shared workspace.** Accepted (Decision 12); visible by the marker.
8.  **A summary written by an older build reads as whole fleet.** True by construction: the switch
    did not exist.
9.  **The `total - managed` sites.** Left as they are with the switch off (Decision 2); a separate
    decision changes default numbers.
10. **Change log (not built).** Must read unfiltered rows; this design adds no filter below any
    reader that records history (Premises 9).
11. **Size.** See "Size and fit"; the plan is groupable into one wave, not shippable in slices.

## Future Improvements

*   One scoped loader for the four families (Decision 3 D); it removes the per-family calls.
*   Recount past days where `computers` snapshots are kept (`resolvingStale` precedent).
*   School (Decision 11): one predicate in `partitionFleet` plus its summary writer, trend
    columns and demo.
*   Skipping device scans for unmanaged Macs.
*   Site-aware use of jamf-cli's Managed Computers as the base.

## Additional Resources

*   The review checklist: `docs/superpowers/review-checklist.md`.
*   The change-log design: `docs/superpowers/specs/2026-12-13-change-log-design.md`.
*   The Management Health design: `docs/superpowers/specs/2026-11-15-management-health-design.md`.
*   The stale basis and contact gap design: `docs/superpowers/specs/2026-10-05-stale-basis-and-contact-gap-design.md`.
*   The three code maps behind the Premises (engine, screens, config; no committed copy).
