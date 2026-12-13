# Grouped Trends, then a platform lens (3.0)

*   **Author:** EGM controller, for the owner.
*   **Status:** Approved 2026-12-13.
*   **Date:** 2026-12-13.
*   **Release:** 3.0. Part 1 ships on its own. Part 2 is a second step and may be cut.

**Citations.** `App/`, `Engine/`, `Models/`, `Services/`, `Theme/` and `Views/` are under
`app/Sources/JamfReports/`; `Tests/` is `app/Tests/JamfReportsTests/`; every other path is
repo-relative. Every `file:line` was read in the working tree of branch `development` on
2026-12-13. The Trends files have pending edits, so their line numbers can move. The lines of
`TrendsView`, `TrendsHeroModel`, `TrendsView+Comparison`, `TrendsSupport` and
`TrendsView+Archive` were re-read after those edits; those of `TrendsView+Header` were not.

--------------------------------------------------------------------------------

## Overview

Trends draws one figure at a time from the daily summaries. A row of buttons above the chart
picks the figure. On a Jamf Pro workspace with mobile devices, Jamf Protect, Jamf Security Cloud
and server health, that row holds up to 36 fixed figures plus one per configured security agent,
in one flat list, and the screen always opens on the Stability Index.

This design has two parts.

1.  **Grouped Trends (ships alone).** The buttons sit under headings, in this order: Macs, each
    mobile platform that has devices, All mobile devices, Jamf Protect, Jamf Security Cloud,
    Server, Deployment. Each mobile platform gets its own lines, read from the per-platform
    figures the daily summary already writes. Trends opens on the first offered figure of the
    platform with the most devices. A share prints as "x% · n of N <what N counts>" where the
    summary stores n and N. A line whose history starts after the workspace's first summary
    says so, and a day that has a summary but not the figure breaks the line (Decision 9 sets
    which lines).
2.  **A platform lens (second step).** A control on the Overview: All platforms, or one
    platform (Decision 1; the option that adds Trends is kept below). It shows only when the
    workspace has two or more platforms. It is not remembered. While it is on, its name is on
    the screen. Figures that cover more than the chosen platform are labelled with what they
    cover, never hidden. It never reaches any report, export file or command-line output.

--------------------------------------------------------------------------------

## The Problem

*   **A flat list.** `Views/TrendsView+Header.swift:66-72` lays every offered figure out in one
    `FlowLayout`, in the order `Services/WorkspaceStore.swift:268-280` builds them: Mac figures,
    then mobile, then Protect, Security Cloud, server, deployment, then security agents last
    (`WorkspaceStore.swift:278`), after the server figures. Nothing on screen says where one kind
    ends and the next begins.
*   **A fixed opening figure.** `Views/TrendsView.swift:20` starts on `.stability`. An iPad
    fleet with a handful of Macs opens on a Mac figure.
*   **No per-platform lines.** The summary records each mobile platform's own figures from
    commit `35b0b2f9` onwards (unreleased; ships in 3.0) (`Models/MobileSummary.swift:34-38`),
    but every mobile Trends line reads the whole `mobile` block
    (`Services/TrendStore.swift:428-434`). An admin who looks after iPads cannot see iPads alone.
*   **Silent joins.** A day whose summary lacks a figure has no point (`TrendStore.swift:341-346`),
    and the line joins across it unless the gap is longer than four days or 2.5 typical
    intervals (`Views/TrendsView.swift:258`). A figure that started being recorded part way
    through the history is drawn as if it had always been there.
*   **Shares without their count.** The hero prints a share as a percentage alone
    (`Views/TrendsView.swift:303`), even where the summary holds the count and the denominator.

## Goals

1.  Every Trends button sits under a heading that names what it measures.
2.  Trends opens on a figure of the workspace's largest platform, chosen by one stated rule.
3.  A mobile platform with devices has its own lines, read from figures the summary already
    writes. No new collection and no new calculator.
4.  A share whose summary entry stores `{met, of}` prints its percentage and "n of N" with N
    named, both from that one `Share`, through `PercentFormat`. A share stored as a percentage
    alone prints the percentage alone.
5.  A line whose first recorded day is later than the workspace's first summary says
    "History starts on <date>". A day with a summary but without the figure is a gap, named
    in the facts row, and breaks the line on screen and in the images people send round
    (Decision 9 sets whether this is every figure or the per-platform lines only).
6.  (Part 2) A person can look at one platform on the Overview without the app hiding,
    relabelling or recomputing a figure that covers more than that platform.

## Non-Goals

*   A platform scope for the whole app, or for Health Audit, the posture screens, Fleet or
    Devices. Fleet and Devices already filter by platform.
*   New collection, new summary fields or a change to any share's denominator.
*   Per-platform figures on the Overview score cards, in alert rules, in the AI input, in
    Present or in the compared chart in Part 1. Present's Over time step does change how it
    draws the figures it already has: the count line (1.5) always, and under Decision 9's
    default the history caption, gap facts and broken lines too; it gains no new figure.
*   Any change to the workbook, HTML report, PDF, CSV folder output, command-line output,
    webhook messages or AI model input. The lens never reaches them (Decision 7).
*   Any change to the Overview's collecting line or issues block. Both belong to the Overview
    morning-checks design (`docs/superpowers/specs/2026-12-09-overview-morning-checks-design.md`); the lens
    leaves them as they are.
*   Storing the lens anywhere (Decision 5).
*   **A location axis for Jamf School.** The persona panel found that a Jamf School admin asks
    by location ("how many iPads are offline at the middle school"), not by platform. That is
    an owner view by department, building or site, which belongs with that view, not here
    (Future Improvements; epic in Open Questions).

## Premises checked

| Claim (source) | Holds? | Evidence |
|---|---|---|
| The summary records mobile figures per platform since 2.13 (brief) | Yes | `MobileSummary.platforms` (`Models/MobileSummary.swift:34-38`) holds every mobile figure for each platform except `updateErrors`, more than the brief says. It was added in commit `35b0b2f9` (2026-12-08), after tag `v2.12.0`. 2.13 will not ship: the decision log for 2026-12-13 moves all work to 3.0, though `app/build-app.sh:22` still reads 2.13.0. |
| Per-platform history starts on the day a workspace first ran 2.13; earlier days have figures for all mobile devices only (brief) | No | `TrendStore.resolvingMobile` rebuilds `mobile` at read time for days that have none, from a same-day `mobile-devices-list` snapshot, for up to 21 such days (`Services/TrendStore+MobileBackfill.swift:12`, `:31-56`). It calls `MobileSummary.build` (`Models/MobileSummary.swift:86-98`), which writes `platforms`. So a day from before 2.11 with a same-day snapshot gets per-platform figures, without OS currency (`TrendStore+MobileBackfill.swift:8-10`, `latestByFeed: [:]` at `:48`). Days written by 2.11 and 2.12 already have `mobile`, so they are never backfilled (`:54`) and have no per-platform figures. Per-platform history can therefore be an early island, a long stretch with no figure, then the days from the first collect that recorded per-platform figures. The caption date must come from the data, not from a version. |
| The brief's per-platform figures are "stale, OS current, counts" | Partly | Each platform entry has managed, unmanaged, supervised, passcode, data protection, Activation Lock, OS current, stale, jailbroken and device count (`Models/MobileSummary.swift:15-33`, `:107-129`). A Jamf School device fills only managed, supervised, OS and last seen (`:164-176`). |
| `PercentFormat` is the one place a percentage is formatted (brief) | Yes | `Models/PercentFormat.swift:3-7`. `Tests/PercentFormatTests.swift:170-206` fails on a hand-built percentage outside the allow-list at `:177-187`. |
| "Using the existing calculator's n and N" (brief, carry-over item 6) | Partly | Holds only for shares stored as `{met, of}`: mobile shares (`Models/MobileSummary.swift:7-13`), Protect and Security Cloud match (`Services/SummaryJSONParser.swift:193`, `:205`, both `MobileSummary.Share?`). The Mac shares are stored as a percentage only (`fileVaultPct`, `sipPct` and the rest in `DailySummary`); the writer sometimes takes jamf-cli's own percentage (`Engine/ReportEngine.swift:895`) and sometimes divides by `totalDevices` (`:897`), so N is not known from the summary. `patchPct` is device-weighted over patch titles, not devices. Those figures print as a percentage alone. Deriving n as percentage × total is ruled out. |
| `ensureOfferedMetric` falls back when the opened figure is not offered (brief) | Partly | It runs at the start of the load task, before the scan (`Views/TrendsView.swift:391-395`), and `TrendStore.offers` returns true for every Mac figure while no history is loaded (`Services/TrendStore.swift:457-463`). On a cold load of a mobile-only workspace the hero can stay on `.stability`, which that workspace does not offer. Found by reading, not by running. The opening rule in Part 1 runs after the load instead (1.4). |
| Trends "always opens on stability" (brief) | Yes | `Views/TrendsView.swift:20`. |
| Trends offers more than thirty figures (brief) | Yes | 36 fixed cases plus `.agent(name)` per configured agent (table 1.1). |
| "Save image for slide" exists and grouped Trends keeps it (panel) | Partly | The button is Present's, not Trends': `Views/PresentView+Steps.swift:137-151`. Trends has its own "Export PNG" (`Views/TrendsView+Header.swift:39-44`, `Views/TrendsView+Archive.swift:137-165`). Both stay. |
| The lens shows "for two or more platforms" and "the largest platform" (brief) | Partly | `PlatformOverview.build` orders platforms by device count with macOS first on a tie, then by name (`Models/PlatformOverview.swift:87-91`), from `osMajorCounts`, which counts only version-reporting devices, is capped at five values and never holds "Other". Its names need not match `mobile.platforms` keys. This design orders Trends headings and the lens from one local source instead (`TrendPlatforms`, 1.3) and leaves `PlatformOverview` and its tie-break alone. |
| The Overview is one screen (brief, implied) | No | Jamf Pro and Jamf School have different Overviews: `Views/OverviewView.swift` and `Views/SchoolOverviewView.swift`, routed at `App/ContentView.swift:456-460`. Part 2 lists both. |
| The device design said the issues block and collecting line stay as they are (brief Decision 2) | Yes | Both are drawn above the sections on both Overviews (`Views/OverviewView.swift:158-170`, `Views/SchoolOverviewView.swift:42-45`); the morning-checks design owns them. |
| Present opens on a fixed figure (implied by the brief's Present decision) | No | Present opens on the first figure it offers (`Services/PresentController.swift:191`), from `workspace.availableMetrics` (`:270`). Reordering that list would change Present. Part 1 leaves `availableMetrics` as it is. |
| The minimum width is `PageScaffold.minSupportedWidth` | Partly | Two widths exist. The page minimum is 640 (`Theme/PageScaffold.swift:26`); the window minimum is 960 (`App/JamfReportsApp.swift:11`). `LocalizationLayoutTests` is opt-in (`Tests/LocalizationLayoutTests.swift:17-18`), renders at a fixed 900 pt height and measures width only (`:140-148`). |
| A Jamf School workspace has no Protect or Security Cloud figures (draft before review) | No | `availableMetrics` sets School to `schoolMetrics`, then adds `productMetrics` for every workspace (`Services/WorkspaceStore.swift:271-276`), and `productMetrics` adds Protect and Security Cloud by environment product (`:283-288`, `:300`, `:308`). School with Protect is a supported pairing (decision log 2026-12-12 V5). |

--------------------------------------------------------------------------------

## Critical User Journeys

*   **CUJ 1, grouped buttons (Goal 1).** Given a Jamf Pro workspace with Macs, iPads and
    Jamf Protect, when the person opens Trends, then the buttons sit under the headings "Macs",
    "iPadOS", "All mobile devices" and "Jamf Protect", in that order, and a heading with no
    offered figure is not drawn.
*   **CUJ 2, opening figure (Goal 2).** Given a workspace whose newest summary counts 900
    iPads and 40 Macs, when the person opens Trends, then the hero shows the first offered
    line under the iPadOS heading. Given the person
    clicks "Compliance" while the history is still loading, then the hero stays on Compliance
    when the load finishes.
*   **CUJ 3, one platform's lines (Goal 3).** Given a workspace with iPads and iPhones, when
    the person picks the supervised line under the iPadOS heading, then the line reads
    `mobile.platforms["iPadOS"].supervised` on each day and has no point on a day without that
    entry.
*   **CUJ 4, a share with its count (Goal 4).** Given an iPadOS supervised share of 120 of 210
    on the newest day, then the hero reads "57%" and, under it, "120 of 210 reporting managed
    devices". Given a Jamf Protect match of 2499 of 2500, then the hero reads "99%", not "100%".
    Given FileVault, then the hero reads the percentage alone, as today.
*   **CUJ 5, late start and gaps (Goal 5).** Given a platform line first recorded on 3 Feb
    in a history that starts on 1 Dec, then the facts row reads "History starts on Feb 3".
    Given five summaries in a row without the figure, then the line breaks there, the facts
    row reads "Not recorded between <date> and <date>", and Export PNG and Save image for slide
    break the line at the same place.
*   **CUJ 6, the lens (Goal 6).** Given a Jamf Pro workspace with Macs and iPads, when the
    person chooses iPadOS on the Overview, then the header reads "Showing iPadOS only", the
    mobile score cards show the iPadOS lines, and one line names every card left out:
    "Not shown for iPadOS: …". Given the person switches workspace, then the lens is back on
    All platforms.

--------------------------------------------------------------------------------

## Technical Plan

### What exists and is reused

*   `TrendSeries.Metric` (`Models/Models.swift:1080-1125`) and its fixed lists:
    `allCases` (`:1128-1132`), `mobileMetrics` (`:1136-1139`), `schoolMetrics` (`:1144-1147`),
    `protectMetrics` (`:1151-1154`), `securityCloudMetrics` (`:1156-1158`),
    `serverHealthMetrics` (`:1160-1162`), `deploymentMetrics` (`:1166`). The headings follow
    these lists; the one second list is the exhaustive `group` switch, held to the lists by a
    test (1.2).
*   `TrendMetricOffer.offered` (`Models/TrendMetricOffer.swift:9-34`): which figures have data.
*   `TrendStore.trendValue` and `environmentValue` (`Services/TrendStore.swift:388-453`): the one
    reader of a figure from a summary. `basisPoints` (`:633-653`) and `comparableValues`
    (`:566`): where a figure's definition changed.
*   `MobileSummary.platforms` and `platformKey` (`Models/MobileSummary.swift:34-48`), and the
    per-platform stale recount (`:224-232`).
*   `DevicePlatform` and `init(word:)` (`Models/FleetDevice.swift:73-100`): the platform words
    and their fixed order.
*   `TrendsView.lineSegmentIndices`, `lineGaps` (`Views/TrendsView.swift:258`, `:278`) and the
    hero's facts row (`Views/TrendsHeroModel.swift:194-244`).
*   `PercentFormat` (`Models/PercentFormat.swift`).
*   `WorkspaceStore.setProfile` (`Services/WorkspaceStore.swift:568`) and `setDemoMode` (`:688`):
    where per-workspace state is cleared.

### Part 1, grouped Trends

#### 1.1 The figure table

Every case of `TrendSeries.Metric`, its heading, what it covers, and the first release whose
summary carries the field it reads. "First release" was found by checking each tag from
`v2.0.0` (the oldest probed) onwards, searching `Services/SummaryJSONParser.swift` (and
`Models/MobileSummary.swift` for the mobile block) for the field. A field present in the
decoder at a tag shows the format had it then; it does not prove that release's collect
filled it on every workspace. No reviewer re-checked this column. "Unreleased" means present on
`development` after `v2.12.0` (it ships in 3.0). "Derived" means the line is computed at read
time from the fields named.

Coverage values: **Macs** (computers only), **Macs, from the server** (a server-side count of
Mac work), **Each mobile platform** (one line per platform, new in this design), **All mobile
devices** (every device that is not a Mac, together), **Jamf Protect computers**, **Security
Cloud devices** (any platform Security Cloud lists), **Server** (the Jamf Pro server, every
platform). Part 2 uses this column, and the note it prints under a lens is in 2.1.

| # | Case | Heading | Covers | Reads | First release |
|---|---|---|---|---|---|
| 1 | `stability` | Macs | Macs | Derived (`Models/Models.swift:1467`) from `compliancePct`, `patchPct`, `staleCount`, `totalDevices` | 2.0.0 or earlier (fields) |
| 2 | `activeDevices` | Macs | Macs | Derived (`Models/Models.swift:1481`): `totalDevices − staleCount` | 2.0.0 or earlier (fields); definition since 2.6 (`Services/TrendStore.swift:393-396`) |
| 3 | `compliance` | Macs | Macs | `compliancePct` | 2.0.0 or earlier |
| 4 | `fileVault` | Macs | Macs | `fileVaultPct` | 2.0.0 or earlier |
| 5 | `osCurrent` | Macs | Macs | `osCurrentPct` | 2.0.0 or earlier |
| 6 | `edrAgent` | Macs | Macs | `crowdstrikePct` | 2.0.0 or earlier |
| 7 | `stale` | Macs | Macs | `staleCount` (rule and ages for recount: unreleased) | 2.0.0 or earlier |
| 8 | `patch` | Macs | Macs (over patch titles, not devices) | `patchPct` (device-weighted basis since 2.9) | 2.0.0 or earlier |
| 9 | `securityScore` | Macs | Macs | `securityScore` (basis since 2.9) | 2.0.0 or earlier |
| 10 | `mscpBandTrend` | Macs | Macs | `mscpBands` | 2.2.0 |
| 11 | `managedDevices` | Macs | Macs | `totalDevices` | 2.0.0 or earlier |
| 12 | `sip` | Macs | Macs | `sipPct` | 2.0.0 or earlier (field); offered as a line since 2.9 |
| 13 | `firewall` | Macs | Macs | `firewallPct` | 2.0.0 or earlier (field); line since 2.9 |
| 14 | `gatekeeper` | Macs | Macs | `gatekeeperPct` | 2.0.0 or earlier (field); line since 2.9 |
| 15 | `agent(name)` | Macs | Macs | `securityAgentCoverage[name]` | 2.9.0 |
| 16 | `mobileManaged` | All mobile devices | All mobile devices | `mobile.managed` | 2.11.0 |
| 17 | `mobileOSCurrent` | All mobile devices | All mobile devices | `mobile.osCurrent` (iPhone and iPad only until the unreleased per-platform feed basis, `Services/TrendStore.swift:624-625`) | 2.11.0 |
| 18 | `mobilePasscode` | All mobile devices | All mobile devices | `mobile.passcode` | 2.11.0 |
| 19 | `mobileSupervised` | All mobile devices | All mobile devices | `mobile.supervised` | 2.11.0 |
| 20 | `mobileDataProtection` | All mobile devices | All mobile devices | `mobile.dataProtection` | 2.11.0 |
| 21 | `mobileStale` | All mobile devices | All mobile devices | `mobile.stale` (threshold recorded: unreleased) | 2.11.0 |
| 22 | `mobileJailbroken` | All mobile devices | All mobile devices | `mobile.jailbroken` | 2.11.0 |
| 23 | `protectComputers` | Jamf Protect | Jamf Protect computers | `protectComputerCount` | 2.12.0 |
| 24 | `protectMatched` | Jamf Protect | Jamf Protect computers | `protectMatched` | 2.12.0 |
| 25 | `protectOpenAlerts` | Jamf Protect | Jamf Protect computers | `protectOpenAlerts` | 2.12.0 |
| 26 | `protectSignaturesBehind` | Jamf Protect | Jamf Protect computers | `protectSignaturesBehind` | Unreleased |
| 27 | `protectAgentBehind` | Jamf Protect | Jamf Protect computers | `protectAgentBehind` | Unreleased |
| 28 | `protectDisconnected` | Jamf Protect | Jamf Protect computers | `protectDisconnected` | Unreleased |
| 29 | `securityCloudDevices` | Jamf Security Cloud | Security Cloud devices | `securityCloudDeviceCount` | 2.12.0 |
| 30 | `securityCloudMatched` | Jamf Security Cloud | Security Cloud devices | `securityCloudMatched` | 2.12.0 |
| 31 | `securityCloudHighRisk` | Jamf Security Cloud | Security Cloud devices | Derived (`Models/SecurityCloudSummaryFigures.swift:17`) from `securityCloudRiskCounts` | 2.12.0 |
| 32 | `serverCredentialSoonestDays` | Server | Server | Derived (`Models/ServerHealthSummaryFigures.swift:33`) from `serverCredentialExpiries` | Unreleased |
| 33 | `jamfProNotifications` | Server | Server | `jamfProNotificationCount` | Unreleased |
| 34 | `lapsPending` | Server | Macs, from the server (Mac local admin rotations the server holds) | `lapsPendingCount` | Unreleased |
| 35 | `adeSyncFailing` | Server | Server | `adeSyncFailingCount` | Unreleased |
| 36 | `appInstallersAtLevel` | Deployment | Macs, from the server (level note counts "Macs in scope", `Services/TrendStore.swift:531`) | `appInstallersHealth` | Unreleased |
| 37 | `patchPoliciesAtLevel` | Deployment | Macs, from the server (same note) | `patchPolicyHealth` | Unreleased |
| 38 | `mobilePlatform(platform, figure)` (new) | the platform's own heading | One mobile platform | `mobile.platforms[platform]`, the same field as `figure` (one of cases 16-22) | Unreleased (ships in 3.0), plus backfilled days (Premises) |

Counts per heading: Macs 14 fixed plus one per agent; All mobile devices 7; each mobile
platform up to 7 new lines; Jamf Protect 6; Jamf Security Cloud 3; Server 4; Deployment 2.

On a Jamf School workspace the candidates are `schoolMetrics` plus the product figures its
environment has (`Services/WorkspaceStore.swift:271-276`, `:283-308`): Macs gets
`managedDevices`, `stale`, `osCurrent`; All mobile devices gets `mobileManaged`,
`mobileSupervised`, `mobileStale`, `mobileOSCurrent`; each School platform gets the same four as
`mobilePlatform` lines, because School rows carry nothing else
(`Models/MobileSummary.swift:164-176`); Jamf Protect and Jamf Security Cloud get their figures
when the environment has those products. Server and Deployment never appear on School
(`:295-297`).

#### 1.2 Headings

*   `TrendSeries.Metric` gains a computed `group` (Declarations), one of: `macs`, `allMobile`,
    `platform(String)`, `protect`, `securityCloud`, `server`, `deployment`. It is an exhaustive
    `switch` with no `default`, matching `.mobilePlatform` first, then each fixed case by name,
    then `.agent` as `macs`. A new figure is a compile error until it is given a heading,
    which is the repo's own rule for `polarity` (`Models/Models.swift:1326-1328`). A test checks
    that every case in `allCases` gets Macs and every case in each of the five product lists
    (`isMobile`, `isProtect`, `isSecurityCloud`, `isServerHealth`, `isDeployment`,
    `Models/Models.swift:1164-1171`) gets that list's heading, so the switch and the lists cannot
    drift. `schoolMetrics` mixes Mac and mobile cases from those lists, so it has no heading of
    its own.
*   Heading words on screen: "Macs", "All mobile devices", the platform word shown through
    `LShown` ("iPadOS", "iOS", "tvOS", "visionOS"), "Other mobile devices" for the `Other` key
    (devices nothing places, `Models/MobileSummary.swift:43-48`), "Jamf Protect",
    "Jamf Security Cloud", "Server", "Deployment".
*   Order: Macs, then the mobile platforms in the order of 1.3, then All mobile devices, then
    Jamf Protect, Jamf Security Cloud, Server, Deployment. A heading with no offered figure is
    not drawn (absent, not empty).
*   Within a heading the existing order is kept: `availableMetrics` order for fixed figures,
    `mobileMetrics` order for platform lines.
*   The picker is one `VStack` of groups, each a heading above that group's `FlowLayout` of the
    existing pill (`Views/TrendsView+Header.swift:83-162`, unchanged). The heading is marked as
    an accessibility header and uses the house caption style (Declarations names the view).

#### 1.3 Per-platform lines

*   New case `mobilePlatform(String, MobileFigure)`. `MobileFigure` is a seven-case enum that
    maps one to one onto `mobileMetrics` (Declarations), so an invalid pair such as a platform
    FileVault line cannot be written. No `indirect`.
*   **Forwarded members.** The new case takes the inner figure's value for every member below.
    Each switch with a `default` gets an `if case .mobilePlatform(_, let figure) = self` line
    that forwards to `figure.metric` before the switch, because the compiler cannot flag a
    switch that has a `default`:
    *   `unit` (default "%", `Models/Models.swift:1322`), `isDeviceCount` (`:1352`), `minY`,
        `maxY` (`:1388`), `polarity` (exhaustive, so the compiler names it).
    *   `TrendStore.environmentValue` (default at `Services/TrendStore.swift:450`),
        `basisPoints` (default at `:652`; it reads the platform entry's `osCurrentBasis` and
        `staleDays` the way it reads the all-mobile block's at `:641-651`),
        `definitionChangeReason` (`:602-628`) and the unknown-rule fill (`:660-663`).
    *   `ChartPalette.hex(forMetric:scheme:)` (`Engine/ChartPalette.swift:135`): the inner
        figure's colour.
    *   A test checks, for all seven figures, that each forwarded member of
        `.mobilePlatform(p, f)` equals `f.metric`'s, that the stale recount at a new threshold
        moves the platform line, and that the unknown-rule fill applies to it.
*   **`isMobile` stays false for the new case** (`isMobile` is `mobileMetrics.contains(self)`,
    `Models/Models.swift:1169`); making it true would put platform lines under All mobile
    devices. A new `isPlatformLine` is added, and each `isMobile` reader is told about it:
    *   `TrendStore.offers` (`Services/TrendStore.swift:457-463`): adds `|| metric.isPlatformLine`.
        Without it a platform line falls through to the Mac rule and is offered with no
        history loaded.
    *   `TrendMetricOffer.offered` (`Models/TrendMetricOffer.swift:17`): adds the same, so a
        platform line is offered only where a day carries it.
    *   `WorkspaceStore.isOffered(_:in:)` (`Services/WorkspaceStore.swift:323`): adds the same
        for its demo check. Part 1 never calls it with a platform line; Part 2's score cards do.
*   Label: one catalog string, `L("\(platform): \(label)")`, with the platform word through
    `LShown` and the label the inner figure's own words, for example
    "iPadOS: Supervised Mobile Devices". The platform word stays English.
*   **Raw value, never parsed.** `rawValue` is `platform:<word>:<figure>`, with the word escaped
    like `agent:` (`Models/Models.swift:1236-1245`) and `:` escaped as `%3A`, so `id` is unique
    and unambiguous. `init?(rawValue:)` is unchanged and refuses `platform:` values, which is
    what it does today (`Models/Models.swift:1221-1234`). So every reader of stored raw values
    drops them with no change: the compared chart (`ComparedChartSelection.lines`,
    `Models/ComparedChartSelection.swift:34-38`, parses and keeps offered choices), the
    score-card store (`WorkspaceStore.loadPersistedScoreCards`,
    `Services/WorkspaceStore.swift:238-248`) and the workbook's KPI colour
    (`Services/FleetWorkbookEmitter.swift:150`, which falls back to the neutral grey). Alert
    rules parse their own `AlertMetric` (`Services/MetricAlertEvaluator.swift:244`), which never
    names one. Part 2's score-card drill carries the `Metric` value itself (2.3), so nothing
    has to parse `platform:`.
*   `TrendStore.environmentValue` reads `summary.mobile?.platforms?[word]` with the inner
    figure's own reading. A platform with no entry on a day has no point.
*   **Two lists.** `TrendsView.availableMetrics` (`Views/TrendsView+Header.swift:75-81`) keeps
    today's meaning and today's contents; the compared chart reads it
    (`Views/TrendsView+Comparison.swift:104`), so its menu is unchanged. A new
    `TrendsView.pickerMetrics` is `availableMetrics` plus the offered platform lines; the picker,
    the opening rule and `ensureOfferedMetric` read it. `WorkspaceStore.availableMetrics` is
    untouched, so Present (`Services/PresentController.swift:270`), the Trends AI card
    (`Views/TrendsView+HeroChart.swift:16`) and the score cards see the same figures as today.
*   **Which platforms, and their order** (headings, the opening rule and Part 2's control),
    from one local source, `TrendPlatforms.ordered(_:)` (Declarations), over the loaded
    summaries (all loaded history, not the shown range):
    *   Keys: the union of `mobile.platforms` keys over the loaded history, so a newest day
        with no `mobile` block does not remove every heading. A key is kept only when it equals,
        word for word, the raw value of a platform in `DevicePlatform.mobile` other than
        `.unknown` (`Models/FleetDevice.swift:73-77`), or is `"Other"`, since the file is written
        by whoever can write the workspace folder (review checklist class 13).
        `DevicePlatform(word:)` is not used as the filter: it ignores case and accepts "macOS"
        (`:92-100`), so a written "ipados" or "macOS" key would add a second heading. At most
        `ManagementHealth.maxShownValues` (5, `Models/ManagementHealth.swift:136`) mobile keys
        are kept.
    *   macOS is listed only when the newest loaded summary's `totalDevices` is above 0, so a
        mobile-only or Protect-only workspace has no Macs entry.
    *   Device counts: from the newest loaded summary, Macs by `totalDevices`, each mobile key by
        `mobile.platforms[k].devices` (0 when absent).
    *   Order: most devices first, then macOS first on a tie, then `DevicePlatform.allCases`
        order (macOS, iPadOS, iOS, tvOS, visionOS, watchOS; `Models/FleetDevice.swift:73-74`),
        then `"Other"`, then by name.
    *   A platform key is a heading only when it has at least one offered line.
    *   `PlatformOverview` and its by-name tie-break are left alone (Fleet and the School
        Overview keep their order; `Tests/PlatformOverviewTests.swift:148-152` is untouched).
*   Alert levels match a line by `metric ==` (`Views/TrendsHeroModel.swift:76`), so a platform
    line shows no alert level, even where the matching mobile figure has one. Per-platform
    alert rules are a Non-Goal; the hero shows no dashed alert line for a platform line.
*   **Demo mode.** The demo history has no per-platform series
    (`Views/TrendsSupport.swift:11-35`, `Models/DemoData+Summaries.swift:17-24`), and
    `TrendDemoSeries.points` pairs values with dates from the oldest date, so a demo series
    cannot start late. Demo platform lines are added to `DemoData.trends(for:)` under
    `.mobilePlatform` keys, each the full length of `DemoData.trendDates`, derived from the demo
    fleet's own `DemoData.mobileSummary.platforms` (`Models/DemoData+Mobile.swift:16-21`). The
    demo opening rule and heading order read
    `TrendPlatforms.ordered(DemoData.fleetSummaries(for:))`; if those demo summaries carry no
    `mobile.platforms`, P1-4 adds them from `DemoData.mobileSummary`. The School demo workspace
    gets its four School figures per platform the same way. Demo points carry no `Share`, the
    demo hero draws no definition changes (`Views/TrendsHeroModel.swift:73-79`), and the demo
    store never loads, so demo shows no history caption, no gap facts and percentages alone. The
    share, caption and gap evidence comes from the fixture history P1-6 creates (rendered in
    P1-6, P1-7 and P1-8), not from demo. The demo fleet has an Apple TV with no tvOS feed
    (`Models/DemoData+Mobile.swift:11-13`), so its OS-current line is absent, which is what a
    live Apple TV without a cached feed shows.

#### 1.4 The opening figure

*   The rule is `TrendOpeningFigure.openingMetric(platforms:offered:)` (Declarations): the
    first offered figure under the heading of the first platform in `TrendPlatforms` order.
    macOS maps to the Macs heading; a mobile key to its own heading.
*   Fallbacks in order: that platform has no offered figure → first offered figure under All
    mobile devices → first offered figure overall. `TrendPlatforms` reads only
    `mobile.platforms`, never `osMajorCounts`, so on a history written only by 2.12 (no
    `platforms` and no backfilled day) it lists macOS alone, or nothing, and Trends opens as
    it would on a Macs-only or a no-platform workspace. No platforms (Protect-only, or no Mac or
    mobile count) → first offered figure overall.
*   **When it runs.** One keyed task serves entry, reload, profile switch and demo flip
    (`Views/TrendsView.swift:391-395`; reloads bumped at `:407`). A load has two phases,
    `apply` (`:433`) and `backfillHistory` (`:434`), and the backfill can add platform days.
    `TrendsView` gains `@State var openingDone = false`, declared like its other state
    (`Views/TrendsView.swift:19-25`) because the pill action is in `TrendsView+Header.swift`
    (`:98-99`):
    *   Set to true by the pill action, so a pick made while the history is still loading is
        never overwritten.
    *   The rule runs once, after `loadTrendsOffMain()` returns (after the backfill), only
        while `openingDone` is false, and then sets it to true. A reload or a range change does
        not move the figure.
    *   When the store is already loaded from cache for this profile (`TrendsView.swift:16-18`),
        the rule runs at once on appear, so a re-entry does not wait for the rescan.
    *   A profile switch or a demo flip resets `openingDone` to false: it is a new entry.
    *   Demo returns from the load at once (`:423`); the rule then runs with the demo inputs
        named in 1.3.
    *   `trendsPreview(_:)` (`:458-459`), the one caller that passes a metric, also passes
        `openingDone: true` through the same memberwise initializer, so a preview keeps the
        figure it asked for.
*   `ensureOfferedMetric` (`:413-417`) keeps its job (a figure no longer offered falls back),
    reads `pickerMetrics`, and also runs after the load completes, which fixes the early-run
    finding in the Premises.

#### 1.5 One share format

*   **One source.** `TrendStore.share(_:in:)` (Declarations) is the one per-metric reader of a
    stored `Share`: the four mobile shares (OS current, passcode, supervised, data protection),
    their platform lines, `protectMatched` and `securityCloudMatched`. `environmentValue`
    derives those points from it (keeping today's values: `pct` for the mobile shares,
    `pctOneDecimal` for the two match shares, `Services/TrendStore.swift:436`, `:442`), so there
    is still one reader, not two switches.
*   `TrendPoint` gains `var share: MobileSummary.Share? = nil`, filled by `points(metric:)` in
    the same pass that reads the value, so a hovered point carries the `Share` of the summary it
    came from, even when two summaries share a date (`Services/TrendStore.swift:475-478`).
    `MobileSummary.Share` is already `Equatable` (`Models/MobileSummary.swift:7`).
*   **The hero prints both numbers from the `Share`.** Where a point has a `Share`, the big
    number is `PercentFormat.whole.text(met, of:)` (`Models/PercentFormat.swift:49-51`), not the
    stored point value. Today the match shares are rounded twice: 2499 of 2500 is read as
    100.0 by `pctOneDecimal` (`Models/ProtectSummaryFigures.swift:43`) and prints "100%",
    though `text(2499, of: 2500)` prints "99%" under the end guard (`PercentFormat.swift:21-28`);
    1129 of 2000 is read as 56.5 (56.45 × 10 is exactly 564.5 in a `Double`, rounded away
    from zero) and prints "57%" where `text(1129, of: 2000)` prints "56%". Read from the code
    and checked by hand, not run; P1-6 tests both. The High and Low facts still print the
    stored point value, so "High 100%" can sit beside a "99%" number; they stay as they are,
    since a high or low is a point, not a share of one day.
*   **The count line.** `PercentFormat.countText(_:noun:)` prints "120 of 210 reporting managed
    devices".
    The noun is a `ShareNoun` (Declarations); each case maps to two whole catalog strings, one
    for `of == 1` and one for any other count (review checklist class 17). Where the app already
    words the same share, the same strings are reused. `MobileSummary`'s `share(_:)` drops
    devices that did not report the field (`Models/MobileSummary.swift:105-109`), so N is always
    the devices that reported it:

| Figure | n | `ShareNoun` | Strings (`of == 1` / otherwise) |
|---|---|---|---|
| `mobileOSCurrent` and its platform lines | met | `withListedVersion` | the existing `MobileOverviewTile` pair, "\(met) of \(of) device with a listed version" / "… devices with a listed version" (`Models/MobileOverviewTile.swift:42-44`) |
| `mobilePasscode`, `mobileDataProtection` and their platform lines | met | `reporting` | the existing pair, "\(met) of \(of) reporting device" / "… reporting devices" (`MobileOverviewTile.swift:46-48`) |
| `mobileSupervised` and its platform lines | supervised | `managed` | new: "\(met) of \(of) reporting managed device" / "… reporting managed devices" (N is managed devices that reported supervision, `Models/MobileSummary.swift:119`) |
| `protectMatched` | matched | `identifiedProtect` | new strings in the words Config Doctor already uses, "\(met) of \(of) identified Jamf Protect computer" / "… computers" (`Services/ConfigDoctorService+Environment.swift:141`) |
| `securityCloudMatched` | matched | `securityCloudInventory` | new: "\(met) of \(of) Security Cloud device with an inventory ID" / "… devices with an inventory ID" |
| Every Mac share, `patch`, `securityScore`, `stability` | none stored | none | percentage alone, as today |

*   For `mobileOSCurrent`, N is the devices judged against a cached release feed
    (`Models/MobileSummary.swift:82-85`, `:112-115`), which is what "with a listed version" says.
*   `of == 0` prints the dash for the number and no count line, as `text(_:of:missing:)` does.
*   **Where.** The hero's value row (`Views/TrendsHeroChart.swift:148-158`) keeps the big number
    at its `.fixedSize()`; the count line sits under it in the secondary caption style, on the
    newest day and on the hovered point:

    ```
    57%
    120 of 210 reporting managed devices
    ```

*   Present's Over time step draws the same hero (`Views/PresentView+Steps.swift:127-131`), so it
    shows the count line too. Save image for slide and Export PNG do not draw the value row, so
    they do not change here.
*   Count lines are unchanged. The three Jamf Protect "behind" figures are stored as `Share`
    but drawn as counts of Macs (`Services/TrendStore.swift:438-440`, unit "" at
    `Models/Models.swift:1313-1323`); they stay counts, since the format is for percentages
    (Future Improvements).
*   The Overview score cards adopt the format in Part 2, where a swapped card needs its N named.

#### 1.6 History start and gaps

Decision 9 sets which lines this section covers. The text below is the default, every figure.

*   **New store readers** (Declarations): `TrendStore.firstSummaryDate`,
    `firstRecordedDate(metric:)`, `unrecordedRuns(metric:)` and `summaryDatesInRange`. They
    read the whole loaded history (`allSummaries`, private at `Services/TrendStore.swift:14`),
    not the shown range.
*   **History starts on.** When a line's `firstRecordedDate` is later than `firstSummaryDate`,
    the facts row adds "History starts on <date>". This covers the per-platform lines and every
    other late figure (Protect agent figures, server figures, the 2.9 control lines). The date
    comes from the data. The run of summaries before the first recorded day is this caption,
    never a "Not recorded" run.
*   **Not recorded.** `unrecordedRuns` returns each run of loaded summaries after the first
    recorded day that lack the figure. The facts row names a run that overlaps the shown range
    "Not recorded between <date> and <date>", and a run that reaches the newest summary
    "Not recorded since <date>".
*   **No snapshots.** `lineGaps` is fed `summaryDatesInRange`, not the points
    (`Views/TrendsHeroModel.swift:216` reads `points.map(\.date)` today), so "No snapshots
    between" names only spans with no summary at all. Today a run of summaries that lack the
    figure already prints "No snapshots between", which is wrong because snapshots exist. A
    "Not recorded" run is made of summaries and a "No snapshots" gap has none, and
    `unrecordedRuns` cuts a run at every span `lineGaps` names over the summary dates, so a
    "No snapshots" gap never sits inside a "Not recorded" run and the two lists cannot overlap.
    A test covers the early-island case: backfilled days, a stretch of summaries without the
    figure, then recorded days; and one where a stretch without the figure has a summary-free
    span in its middle.
*   **Caps and dates.** The "Not recorded" and "No snapshots" facts share the one
    `TrendsView.maxGapFacts` budget (`Views/TrendsHeroModel.swift:217-225`), newest first, and
    the existing "N earlier gaps" line counts both. A date prints month and day as today
    (`:200-202`); when a run's dates are not both in the newest point's year, it prints the year
    too. `.mscpBandTrend` keeps no facts (`:198`).
*   **Gap breaks.** `lineSegmentIndices` starts a segment only at a date in `breaks`
    (`Views/TrendsView.swift:258`), and a day without the figure has no point. So
    `TrendsHeroModel` gains `gapBreaks`: the date of the first point after each unrecorded run.
    The hero calls `lineSegmentIndices(dates, breaks: definitionChanges + gapBreaks)`. Gap
    breaks are kept apart from `definitionChanges` (`Views/TrendsHeroModel.swift:77`, `:95`):
    they split the line but draw no dashed marker and add no "measured differently" caption
    (`:263`). Where a run is also longer than the interval limit `lineSegmentIndices`
    already breaks at, the extra break is the same index and changes nothing; the fact still
    says "Not recorded", because summaries exist.
*   **The images break the same way.** Today both shared images join what the hero would
    break:
    *   `ChartSeries` (`Engine/ChartRenderer.swift:8`) gains `gapBreaks: [Date] = []`, and
        `drawLineChart`'s stroke loop (`:141`, `:160-163`, where a definition-change day starts a
        new stroke) starts a new stroke there too, with no definition marker. `highlightsNote`'s
        segments (`:276-280`) keep reading `definitionChanges` only. Reports never set
        `gapBreaks`, so their charts render byte for byte as before (a golden test).
    *   `drawLineChart` has no interval-limit break, so the slide image still joins a long span
        with no summary that the hero and Export PNG break (`lineSegmentIndices`); that is
        today's behaviour and stays (Open Questions).
    *   `SlideImage.chart(from:)` (`Services/SlideImage.swift:51-54`) passes `model.gapBreaks`.
    *   `ChartExportView` (`Views/TrendsSupport.swift:221`, segments at `:283`) gains
        `gapBreaks` and uses it beside `definitionChanges`; `exportChartPNG`
        (`Views/TrendsView+Archive.swift:137-160`) passes the hero's.
*   **Present.** Present's Over time step draws the same `TrendsHeroModel`
    (`Views/PresentView+Steps.swift:127-131`), so it gains the history caption, the gap facts
    and the broken lines, and Save image for slide gains the broken lines. Present's private
    store never runs `backfillHistory` (its only callers are `Views/TrendsView.swift:434` and
    `Views/OverviewView+Banners.swift:64`), so Present can print a later "History starts on"
    than Trends for a mobile figure. Decision 10 keeps that, each caption being true of the line
    it sits on. Present's metric menu and opening figure do not change.
*   **Measured first.** Nobody has counted how often a figure is missing from a summary that
    exists. Mobile figures come from a cached list on a two-day tier
    (`Engine/ReportEngine.swift:930-937`, `Services/CollectionTier.swift:12-15`), so they may
    miss often. P1-7 counts the runs per figure on one real workspace history before the
    every-figure change lands, and the counts go in the PR body.
*   An absent figure is never drawn as 0: the reader returns nil, the point is skipped, and the
    hero value shows the dash (`Views/TrendsView.swift:303`).

#### 1.7 What each workspace sees (Part 1)

| Workspace | Headings | Opens on |
|---|---|---|
| Jamf Pro, Macs only | Macs; Jamf Protect / Jamf Security Cloud if connected; Server; Deployment | Stability Index, as today |
| Jamf Pro, mixed | Macs; one per mobile platform with devices (iPadOS, iOS, tvOS, visionOS, Other mobile devices); All mobile devices; product headings; Server; Deployment | First figure of the platform with the most devices |
| Jamf Pro, mobile only | One per mobile platform; All mobile devices; product headings; Server; Deployment | First figure of the largest mobile platform |
| Jamf School | Macs (three figures) if it has Macs; one per School platform; All mobile devices; Jamf Protect and Jamf Security Cloud if the environment has them; no Server or Deployment heading (`Services/WorkspaceStore.swift:271-276`, `:295-297`) | Largest platform's first figure |
| Jamf Protect only | Jamf Protect (and Jamf Security Cloud if connected) | First offered Protect figure |

**Apple TV and Vision Pro.** Under Jamf Pro, the form factor places them as tvOS and visionOS
(`Services/SummaryDeviceMaps.swift:233-250`), each with its own heading when it has devices. Its
lines are those the platform entry reports: managed, supervised, stale and OS current where a
tvOS or visionOS feed is cached (`Services/SOFAFeedService.swift:262-269`). Passcode, data
protection and jailbreak lines appear only if those devices report the fields; otherwise the
line is not offered. Under Jamf School the platform word comes from the device's OS text
(`Services/SchoolFleetService.swift:33-38`); a tvOS row gets a tvOS heading with School's four
figures, and a row whose word is "Unknown" is left out of the School summary's mobile figures
(`Engine/ReportEngine+SchoolSummary.swift:22`). No School Apple TV or Vision Pro row has been
captured (`Models/MobileSummary.swift:165-166`), so this is unverified against real School data.

#### 1.8 Height at the minimum width

The page minimum is 640 pt (`Theme/PageScaffold.swift:26`); the window minimum is 960 pt
(`App/JamfReportsApp.swift:11`), whose page is narrower by the sidebar. Each heading adds one
caption line and its spacing above a `FlowLayout`. A mixed Jamf Pro workspace with three mobile
platforms and every product draws up to ten headings and about 57 pills. No height has been
measured, and English itself has no bound.

`LocalizationLayoutTests` cannot measure this as it stands: it is opt-in, renders at a fixed 900
pt height and reads width only (`Tests/LocalizationLayoutTests.swift:17-18`, `:140-148`), and
its demo store never offers Server, Deployment or Security Cloud
(`Services/WorkspaceStore.swift:295-297`, `:307-308`). So P1-8 renders the picker from the
fixture history P1-6 creates, which has every heading, at 640 pt and 960 pt, in English and the
six other languages, as PNG evidence for the owner's visual pass. A height assertion is added
only if a render shows a problem, through an injectable `TrendsMetricPicker(groups:)` with an
absolute English bound. P1-8 also measures the picker's body time on a one-year history, since
each pill scans the summaries (`Views/TrendsView+Header.swift:75-90`; review checklist class
18).

### Part 2, the platform lens

Under Decision 1's default (D) the lens is on the two Overviews only; section 2.5 and P2-5
apply only if the owner picks option A.

#### 2.1 State

*   `WorkspaceStore.platformLens: DevicePlatform?`, nil for All platforms, and
    `WorkspaceStore.lensPlatforms: [DevicePlatform]`, the one list the control offers
    (Declarations). In memory only: not in `UserDefaults`, `config.yaml` or any workspace file.
    Views are rebuilt on each tab switch, so the values live on the store.
*   **One source.** `lensPlatforms` is `TrendPlatforms.ordered` over the newest summary, with
    `"Other"` dropped, read off the main actor in the Overview's existing load (the read beside
    `Views/OverviewView+Banners.swift:64`) and in the School Overview's. It is not built from
    `PlatformOverview`, which is built separately in Fleet
    (`Services/WorkspaceStore+FleetOverview.swift:78-80`), the School Overview
    (`Views/SchoolOverviewView.swift:143`) and demo, nor from `TrendStore`, which may not be
    loaded (`Services/WorkspaceStore.swift:318-320`).
*   **One clearing seam** (review checklist class 9): `revalidateLens(platforms:)` sets
    `lensPlatforms` and clears `platformLens` when the list no longer holds it. It is the only
    writer besides the control. Also cleared by: app launch (it is never stored); any change of
    `profile` or `demoMode`, through a `didSet` on each property that clears it when the value
    changes. That covers every assignment site: `setProfile` (`Services/WorkspaceStore.swift:584`),
    `reloadFromDisk` (`:641`, `:643`, `:647`, `:655`) and `setDemoMode` (`:693`, `:695`).
*   Shown only when `lensPlatforms` has two or more platforms.
*   **One rule for every figure under the lens.** A figure that covers the chosen platform
    alone is shown as the platform's. A figure that covers the chosen platform and more stays,
    with the note for its Covers value from table 1.1:

| Covers (table 1.1) | Under a mobile lens | Under the macOS lens |
|---|---|---|
| Macs; Macs, from the server; Jamf Protect computers | Left out and named | Shown, no note |
| One mobile platform (a platform line) | The chosen platform's line shown, no note; other platforms' left out and named | Left out and named |
| All mobile devices | Shown, note "Covers all mobile devices" | Left out and named |
| Security Cloud devices | Shown, note "Covers Security Cloud devices on every platform" | Same |
| Server | Shown, note "Covers every platform" | Same |

*   One line under the header names every item left out: "Not shown for iPadOS: macOS
    Distribution, Top failing rules, 6 Mac score cards". Nothing is left out without being named.

#### 2.2 The control

*   A pop-up button (a `Picker` with the menu style) in the page header: "All platforms", then
    `lensPlatforms` in order, words through `LShown`. A pop-up button holds any number of
    platforms in one fixed width at 640 pt; a segmented control would grow by one segment per
    platform, up to seven. The PR cites the Human Interface Guidelines page for pop-up buttons
    (`/design/human-interface-guidelines/pop-up-buttons`).
*   While a platform is chosen the header reads "Showing iPadOS only" with a "Show all
    platforms" button beside it.
*   Keyboard reachable with a spoken label ("Platform").
*   One view, `PlatformLensControl` (Create `Views/PlatformLensControl.swift`), used by both
    Overviews.

#### 2.3 What it changes on the Jamf Pro Overview

| Element | Under a lens |
|---|---|
| Header (`Views/OverviewView.swift:151`) | Gains the control, the "Showing <platform> only" line and the "Not shown for <platform>" line |
| Workspace-not-initialized banner, Getting started (`Views/OverviewView.swift:152-157`) | Unchanged |
| Collecting line (`Views/OverviewView.swift:158-161`) | Unchanged (morning-checks design) |
| Heavy-collect prompt (`Views/OverviewView.swift:166-169`) | Unchanged |
| Issues block (`Views/OverviewView.swift:170`) | Unchanged (morning-checks design; its rows already name Macs or mobile devices) |
| Devices tile (`Views/OverviewView+Sections.swift:28-48`, `:108-130`) | **Changes**: the chosen platform's count, its spark line the matching managed line, caption "<platform> only". The count is the one the swapped cards read: `totalDevices` for macOS, `mobile.platforms[p].devices` (the posture rows, `Models/MobileSummary.swift:132`, `:187`) for a mobile platform. Fleet's platform card counts version-reporting devices (`PlatformOverview`) and today's tile counts `MobileFleetService.deviceCount` (`Engine/ReportEngine.swift:931`), so the three can differ. The tile's link opens Devices with `platforms: [p]` and carries the shown figure, so when the list matches a different number it shows device design section 7's sentence for any other summary figure ("The Overview shows {shown}, counted when data was collected. This list shows {listed} from the device inventory.") |
| Score cards (`Views/OverviewView+Sections.swift:135-156`) | **Changes** by the 2.1 rule: under a mobile lens a mobile card swaps to the chosen platform's `mobilePlatform` line, with its count line where 1.5 allows it; Mac and Jamf Protect cards are left out and named; Security Cloud and server cards stay with their notes. Under the macOS lens: Mac and Jamf Protect cards unchanged; mobile cards left out and named. A card's drill becomes `OverviewDrillDown.metric(TrendSeries.Metric)` (`Views/OverviewSupport.swift:4`, today `metric(String)`; set at `Views/OverviewView+Sections.swift:142`, read at `Views/OverviewView+Detail.swift:9-10`), so a platform line opens its own detail without parsing a raw value. Its drill links (`Views/OverviewView+Detail.swift:469-475`) carry `platforms: [p]` |
| Mobile devices section (`Views/OverviewView+Sections.swift:84-104`) | **Changes** under a mobile lens: `MobileOverviewCard` is given the platform's `MobileSummary` entry, which has the same type; its `formFactors` become that platform's only, and `onOpen` (`:91-101`) opens Devices with `platforms: [p]`. Under the macOS lens: left out and named |
| Since last collect (`Views/OverviewView+Sections.swift:61-69`) | Unchanged, captioned "All platforms" |
| macOS Distribution, Top failing rules, Security agents | Under a mobile lens: left out and named. Under the macOS lens: unchanged |
| Recent activity | Unchanged, captioned "All platforms" |
| AI Fleet Insight (`Views/OverviewView+Sections.swift:9-22`) | Unchanged input, captioned "All platforms" |
| Workspace status, not-shown list | Unchanged, no caption |

#### 2.4 What it changes on the Jamf School Overview

| Element | Under a lens |
|---|---|
| Header (`Views/SchoolOverviewView.swift:29-35`) | Gains the control |
| Getting started, collecting line, issues block (`Views/SchoolOverviewView.swift:40-45`) | Unchanged |
| Device tiles (`Views/SchoolOverviewView.swift:46-51`) | Unchanged, captioned "All platforms". They count the snapshot's rows; a filtered tile would be a new figure the summary does not record |
| Since last collect (`Views/SchoolOverviewView.swift:52-57`) | Unchanged, captioned "All platforms" |
| Platform section (`Views/SchoolOverviewView.swift:58`) | **Changes**: only the chosen platform's card |
| Device health, ADE, resources (`Views/SchoolOverviewView.swift:59-62`) | Unchanged, captioned "All platforms" |

#### 2.5 What it changes on Trends (only under Decision 1 option A)

Under the default (D) this section and P2-5 are dropped: Part 1's platform headings already
give one platform's lines on Trends, and the lens there would mainly hide headings Part 1 added.

*   Headings, by the rule in 2.1: the chosen platform's heading first, then every heading that
    covers it and more, each with its note. Other platforms' headings, and the Mac-only
    headings under a mobile lens, are left out and named in the "Not shown for <platform>" line.
*   The hero switches to the chosen platform's first offered figure if the shown figure is
    another platform's. A figure covering more than the platform stays selected if it was
    selected.
*   **Export PNG** (`Views/TrendsView+Archive.swift:137-188`): while a platform is chosen the
    subtitle starts with the lens and what the drawn figure covers, so a figure wider than the
    platform is never captioned as the platform's: "Platform view: iPadOS. This figure covers all
    mobile devices." or "Platform view: iPadOS. This figure covers iPadOS." The image stays
    English (`exportTitles`, `:170-188`).

#### 2.6 Where it never goes

Present (Decision 6), the workbook, the HTML report, PDF, CSV, command-line output, webhooks,
alerts and AI input. A source scan (P2-6) over `app/Sources/JamfReports/` fails when
`platformLens` or `lensPlatforms` appears in any file outside this allow-list:
`Services/WorkspaceStore.swift`, `Views/PlatformLensControl.swift`, `Views/OverviewView.swift`,
`Views/OverviewView+Sections.swift`, `Views/OverviewView+Detail.swift`,
`Views/SchoolOverviewView.swift`, and under Decision 1 option A `Views/TrendsView+Header.swift`
and `Views/TrendsView+Archive.swift`. Files such as `Models/ScoreCardFigures.swift` take the
platform as a parameter and never name the lens, so Present, `Services/SlideImage.swift`,
`Models/PresentSnapshotBuilder.swift`, `Intelligence/`, `Services/MetricAlertEvaluator.swift`,
`Services/FleetWorkbookEmitter.swift`, `Engine/` and `CLI/` are all covered by the one scan.

#### 2.7 What each workspace sees (Part 2)

| Workspace | Lens |
|---|---|
| Jamf Pro, Macs only | None (one platform) |
| Jamf Pro, mixed or mobile with two or more platforms | Shown |
| Jamf Pro, one mobile platform only | None |
| Jamf School | Shown when two or more School platforms have devices |
| Jamf Protect only | None (`lensPlatforms` is empty) |

Apple TV and Vision Pro are lens choices when they have devices, under Jamf Pro and Jamf School
alike, with the figures 1.7 lists.

#### 2.8 Height under the lens

The control adds one row to the page header on both Overviews. P2-2 renders it at 640 pt and
960 pt.

--------------------------------------------------------------------------------

## Declarations

Part 1 (`Models/Models.swift` unless named):

```swift
extension TrendSeries {
    /// One to one with `Metric.mobileMetrics`.
    enum MobileFigure: String, CaseIterable, Hashable, Sendable {
        case managed, osCurrent, passcode, supervised, dataProtection, stale, jailbroken
        var metric: Metric { get }
    }
}
// In TrendSeries.Metric:
case mobilePlatform(String, MobileFigure)          // the String is a `mobile.platforms` key
var isPlatformLine: Bool { get }
enum Group: Hashable, Sendable {
    case macs, allMobile, platform(String), protect, securityCloud, server, deployment
    var title: String { get }                       // catalog strings; platform via LShown
}
var group: Group { get }                            // exhaustive switch, no default

// Models/TrendPlatforms.swift (Create)
struct TrendPlatform: Hashable, Sendable { let key: String; let devices: Int }
enum TrendPlatforms {
    static let macKey = "macOS"
    static func ordered(_ summaries: [DailySummary]) -> [TrendPlatform]
}

// Models/TrendOpeningFigure.swift (Create)
enum TrendOpeningFigure {
    static func openingMetric(
        platforms: [TrendPlatform], offered: [TrendSeries.Metric]) -> TrendSeries.Metric?
}

// Views/TrendsView+Header.swift, Views/TrendsView.swift
var pickerMetrics: [TrendSeries.Metric] { get }
@State var openingDone = false                     // not private: set from TrendsView+Header
struct TrendsMetricPicker: View {                  // the grouped picker, injectable for tests
    init(groups: [(TrendSeries.Metric.Group, [TrendSeries.Metric])], ...)
}

// Services/TrendStore.swift
struct TrendPoint { ...; var share: MobileSummary.Share? = nil }
nonisolated static func share(
    _ metric: TrendSeries.Metric, in summary: DailySummary) -> MobileSummary.Share?
var firstSummaryDate: Date? { get }
func firstRecordedDate(metric: TrendSeries.Metric) -> Date?
struct UnrecordedRun: Sendable, Equatable { let from: Date; let to: Date? }  // to nil: since
func unrecordedRuns(metric: TrendSeries.Metric) -> [UnrecordedRun]
var summaryDatesInRange: [Date] { get }

// Models/PercentFormat.swift
enum ShareNoun: Sendable {
    case withListedVersion, reporting, managed, identifiedProtect, securityCloudInventory
    static func forMetric(_ metric: TrendSeries.Metric) -> ShareNoun?
}
func countText(_ share: MobileSummary.Share, noun: ShareNoun) -> String

// Views/TrendsHeroModel.swift
let gapBreaks: [Date]

// Engine/ChartRenderer.swift, Views/TrendsSupport.swift
var gapBreaks: [Date] = []                          // on ChartSeries and ChartExportView
```

Part 2:

```swift
// Services/WorkspaceStore.swift
var platformLens: DevicePlatform?
private(set) var lensPlatforms: [DevicePlatform]
func revalidateLens(platforms: [DevicePlatform])

// Views/OverviewSupport.swift
case metric(TrendSeries.Metric)                     // was metric(String)

// Views/PlatformLensControl.swift (Create)
struct PlatformLensControl: View
```

--------------------------------------------------------------------------------

## Decisions

### Decision 1: Lens scope

*   A. Overview and Trends. Cost: the two Overviews, Trends (2.5) and the Export PNG subtitle.
    Fails when the Trends lens and Part 1's headings disagree; they must be kept consistent in
    the hero switch, the "Not shown" line and the export subtitle.
*   B. Also Health Audit and the posture screens. Cost: each screen's own figures need a
    per-platform source most do not have. Fails where a screen has no per-platform figure and
    must label everything.
*   C. The whole app (cut earlier). Fails as before: a filter far from the figures it filters.
*   D. The two Overviews only. Part 1's platform headings carry "one platform on Trends".
    Cost: least; 2.5 and P2-5 go. Fails if an admin expects the Overview's choice to follow
    them to Trends; the control is absent there, so nothing is mislabelled.

Decided (owner, 2026-12-13, as recommended): D. Under A, 2.5 and P2-5 come back as written.

### Decision 2: What the lens changes on the Overview

*   A. The Devices tile, score cards and mobile section on the Jamf Pro Overview, and the
    platform section on the School Overview change; sections that cover more than the platform
    are captioned; sections about other platforms only are left out and named (2.1 rule,
    tables 2.3, 2.4). Fails if a captioned section is read as filtered; the caption names what
    it covers.
*   B. A plus the issues block and the collecting line. Cost: changes the morning-checks
    design's output. Fails because that design does not define per-platform issues.
*   C. Score cards only. Cost: least. Fails because the Devices tile then contradicts the lens.

Decided (owner, 2026-12-13, as recommended): A.

### Decision 3: Figures that cover more than the chosen platform

*   A. Label with what they cover; figures about other platforms only are left out and named
    in one line (2.1). Fails only if the label is missed; it sits beside the figure.
*   B. Hide them. Fails as the panel said: a hidden figure looks like a clean result.

Decided (owner, 2026-12-13, as recommended): A.

### Decision 4: Which figure belongs to which heading

*   A. An exhaustive `group` switch, checked against the existing lists by a test (1.2), with
    per-platform lines under their own headings. Fails if a figure's list membership is wrong;
    the test then fails too (P1-1).
*   B. A hand-written table. Fails when a new figure is added to a list and not the table.
*   C. Derived from the lists with a fallback to Macs (the draft before review). Fails
    silently: a new figure on no list lands under Macs with no compiler prompt.

Decided (owner, 2026-12-13, as recommended): A.

### Decision 5: Where the lens is stored, its default and when it resets

*   A. Not stored. In memory on `WorkspaceStore`, default All, reset at launch, on workspace
    switch, on the demo flip and when its platform disappears (`revalidateLens`). Fails only by
    asking the person to choose again after a switch.
*   B. Remembered per workspace on this Mac (the carry-over). Cost: a stored key and its
    invalidation. Fails as the panel said: a person returns and thinks devices are missing.

Decided (owner, 2026-12-13, as recommended): A.

### Decision 6: Present

*   A. Always all platforms; the lens never reaches Present. Fails only for a School or
    manager presenter who wanted one platform; they pick the platform's line in Present's
    metric menu once per-platform lines are offered there (Future Improvements).
*   B. Present follows the lens, its name on every step and on Save image for slide. Cost:
    threading the lens into `PresentSettings` and every step. Fails if one step omits the name
    and shows a platform figure as the fleet's.

The panel split. Decided (owner, 2026-12-13, as recommended): A, the option that cannot show a
mislabelled number.

### Decision 7: Reports

Decided (owner, 2026-12-13, as recommended; the design brief had already chosen it).

*   A. The lens never reaches the workbook, HTML report, PDF, CSV or command-line output,
    enforced by the allow-list source scan (2.6). Fails only if a later change reads it from
    a file outside the list; the scan catches that.

Decided (owner, 2026-12-13, as recommended): A.

### Decision 8: Grouped Trends without the lens

*   A. Part 1 ships first and alone; Part 2 follows if kept. Fails if Part 2 is never built;
    Part 1 still stands.
*   B. One release for both. Fails if the lens slips and holds the grouping back.

Decided (owner, 2026-12-13, as recommended): A.

### Decision 9: Which lines get the history caption and the gap breaks

*   A. Every figure, on Trends, in Present's Over time step, in Export PNG and in Save image
    for slide, as its own step (P1-7) after the run counts are measured on one real history.
    Fails if a figure misses many scattered days: its line draws in many pieces. That is the
    honest drawing, and the counts in the PR show how often it happens before it lands.
*   B. The per-platform lines only (the brief's ask). Cost: least; the gap and caption changes
    reach Present and the slide image only where a platform line is drawn, which Part 1 never
    does there. Fails as
    Alternative D says: every other late or gapped figure keeps its silent join.

Decided (owner, 2026-12-13, as recommended): A. Under B, P1-7 limits `gapBreaks` and the facts to
`isPlatformLine`, and Present's Over time step changes only by the count line (1.5).

### Decision 10: Present's history start

*   A. Present's private store keeps not running `backfillHistory`. Its "History starts on"
    is computed from the summaries it loaded, so for a mobile figure it can be later than
    Trends'. Each caption is true of the line drawn beside it. Cost: none.
*   B. Present's load runs `backfillHistory` too, so both screens draw the same early days.
    Cost: a second disk scan of up to 21 snapshots when Present opens. Fails if the scan slows
    a presenter's first step.

Decided (owner, 2026-12-13, as recommended): A.

--------------------------------------------------------------------------------

## Risks and Mitigations

*   **Short or broken per-platform history.** A workspace upgrading from 2.12 has per-platform
    lines only from the first collect that recorded per-platform figures, perhaps with an early
    island from backfilled days. Mitigation: the "History starts on" caption and the
    "Not recorded" facts say so, and the All mobile devices lines keep the longer history
    beside them.
*   **More buttons.** Per-platform lines add up to seven buttons per mobile platform. A fleet
    with iPads, iPhones and Apple TVs gains about eighteen. Mitigation: the headings make the
    list readable; P1-8 renders the worst case in every language and times the picker. If the
    renders show the page is too tall, the fallback is to collapse each platform heading to its
    first line with a "More" pill, as a follow-up step decided on the renders.
*   **More broken lines.** Under Decision 9 A, 1.6 breaks every figure at a day without its
    value, so a history with a figure missing on scattered days draws more pieces than before.
    Mitigation: P1-7 counts the runs on a real history first and the counts go in the PR body;
    if one figure breaks often, Decision 9 B is the fallback.
*   **Lens read as filtering everything.** Mitigation: captions and notes say what each
    unfiltered section covers, and the header says "Showing <platform> only".

## Alternatives Considered

### Alternative A: A Trends-only selection of figure plus platform instead of a new `Metric` case

*   **Pros:** report code, which shares `ChartPalette` (`Engine/ChartPalette.swift:135`) and
    reads `TrendSeries.Metric` in `Engine/HtmlReport+Sections.swift:1234-1243`, never sees a
    new case, and no store can be handed a per-platform raw value.
*   **Cons:** the hero model, points, domain, export, comparable values, basis readers and demo
    series all key on `Metric`; each would take a second parameter.
*   **Reason for rejection:** more signatures change for the same result. Reports never build a
    per-platform line, and the new case's raw value never parses (1.3), so no store can be
    handed one either: the second Pro is kept without the cost.

### Alternative B: Put the All mobile devices lines under each platform heading when there is one mobile platform

*   **Pros:** no duplicate lines on a one-platform fleet, and the longer all-mobile history
    sits under the platform's heading.
*   **Cons:** the all-mobile lines' days before per-platform figures were recorded may include
    devices of a platform since retired; the line would be labelled as one platform's when it
    is not.
*   **Reason for rejection:** mislabels a number.

### Alternative C: Show "n of N" for Mac shares using `totalDevices`

*   **Pros:** every share on the screen would print a count, not only the mobile and match
    shares.
*   **Cons:** some Mac shares are jamf-cli's own percentages (`Engine/ReportEngine.swift:895`),
    whose N is unknown; `patchPct` is over titles.
*   **Reason for rejection:** it would be a new calculator and could print a wrong N.

### Alternative D: Keep "History starts on" to per-platform lines only

*   **Pros:** the smallest change, the brief's ask, and no existing line is drawn differently.
*   **Cons:** the same silent start and silent join affect every figure added after a
    workspace's first summary, and Present and the slide image keep joining them.
*   **Reason for rejection:** fixing one site of the class leaves the others. It stays open as
    Decision 9 B.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Each step is one commit, with its tests in the same commit. Part 1 is complete before any
Part 2 step starts. No step changes a report, export file or CLI output, except that Export PNG
and Save image for slide break lines at unrecorded runs (P1-7). Every step that adds strings
also modifies `app/Localization/Localizable.xcstrings` (through
`app/scripts/sync-strings.zsh --prune-stale`) and translates the new keys with
`app/Localization/glossary.md`.

### Part 1

#### P1-1 Heading per figure

*   Modify `Models/Models.swift`: `TrendSeries.Metric.Group`, `group` (exhaustive switch),
    `Group.title` (catalog strings).
*   Create `Tests/TrendMetricGroupTests.swift`: every case in table 1.1 maps to its heading;
    every case in `allCases` has Macs and every case in the five product lists has the heading
    of its list (1.2); every case of the seven lists, `schoolMetrics` included, has a heading.

#### P1-2 Per-platform lines

*   Modify `Models/Models.swift`: `MobileFigure`, `case mobilePlatform(String, MobileFigure)`,
    raw value (with `:` escaped), label, `isPlatformLine`, and the forwarded members of 1.3.
    `init?(rawValue:)` unchanged.
*   Modify `Engine/ChartPalette.swift`: forward to the inner figure's colour.
*   Modify `Services/TrendStore.swift`: `environmentValue`, `basisPoints`,
    `definitionChangeReason`, the unknown-rule fill, `offers` (`isPlatformLine`).
*   Modify `Models/TrendMetricOffer.swift` and `Services/WorkspaceStore.swift` (`isOffered`):
    `isPlatformLine` beside `isMobile`.
*   Modify `Tests/TrendStoreMobileMetricsTests.swift`: a platform line reads the platform entry;
    a day without the entry has no point (never 0); a 2.12-shaped day has none; a backfilled
    day has stale but no OS current; for all seven figures each forwarded member equals the
    inner figure's; the stale recount at a new threshold moves the platform line; the
    unknown-rule fill applies; `init?(rawValue:)` refuses a `platform:` value; a word holding
    `:` or `,` round-trips through `id` uniquely.
*   `Services/FleetWorkbookEmitter.swift:150`, `ComparedChartSelection` and
    `loadPersistedScoreCards` are parse sites that stay unchanged: they already drop what
    `init?(rawValue:)` refuses.

#### P1-3 Trends platform list and order

*   Create `Models/TrendPlatforms.swift`: `TrendPlatform`, `TrendPlatforms.ordered(_:)` (1.3).
*   Create `Tests/TrendPlatformsTests.swift`: union over history; a newest day with no `mobile`
    block keeps the headings; an `.unknown` word is dropped and `"Other"` kept; the cap at five;
    iPadOS before iOS on a tie; macOS wins a tie; `"Other"` last; a mobile-only summary has no
    macOS entry; a `mobile.platforms` key "ipados" or "macOS" is dropped.

#### P1-4 Grouped picker and platform lines on screen

*   Modify `Views/TrendsView+Header.swift`: the picker becomes `TrendsMetricPicker(groups:)`;
    `pickerMetrics` adds per-platform candidates for each `TrendPlatforms` key, passed through
    `TrendMetricOffer.offered`. `availableMetrics` and the compared chart's choices unchanged.
*   Modify `Views/TrendsSupport.swift`, `Models/DemoData+Summaries.swift` (and
    `Models/DemoData+Mobile.swift` if the demo summaries lack `mobile.platforms`): demo
    per-platform series, full length, Pro and School (1.3).
*   Modify `Tests/TrendMetricOfferTests.swift`: Macs-only, mixed, School, School with Protect
    and Security Cloud, and Protect-only candidate sets produce the headings of table 1.7; a
    platform with no offered line has no heading.
*   Render at 640 pt in demo (Pro and School workspaces), dark; PNGs named in the PR, never
    committed. Commit body marked `DRAFT — needs visual verification`.

#### P1-5 Opening figure

*   Create `Models/TrendOpeningFigure.swift`: `openingMetric(platforms:offered:)`.
*   Modify `Views/TrendsView.swift`: `openingDone`, set by the pill action; the rule after the
    load (after `backfillHistory`), at once from cache, reset on a profile or demo change;
    `TrendsView(metric:)` starts with `openingDone` true; `ensureOfferedMetric` also after the
    load, over `pickerMetrics`.
*   Create `Tests/TrendOpeningFigureTests.swift`: Mac-largest, iPad-largest, tie, platform with
    no offered line, no platforms, mobile-only cold load, and the demo Pro and School inputs.

#### P1-6 Share format

*   Create the fixture history the later steps reuse: Macs, three mobile platforms, Protect,
    Security Cloud, Server and Deployment; a platform line with a late start and an early
    island; a figure with an unrecorded run; and shares including 2499 of 2500 and
    1129 of 2000. It lives with the test fixtures, never in a real workspace.
*   Modify `Models/PercentFormat.swift`: `ShareNoun`, `countText(_:noun:)`.
*   Modify `Services/TrendStore.swift`: `share(_:in:)`; `environmentValue` reads the share
    figures through it; `TrendPoint.share` filled by `points(metric:)`.
*   Modify `Views/TrendsHeroChart.swift`, `Views/TrendsView.swift` (`metricValueText` callers):
    the big number from the `Share` where there is one, and the count line under it, for the
    newest and the hovered point.
*   Modify `Tests/PercentFormatTests.swift`: each `ShareNoun` at `of == 1` and otherwise;
    `of == 0` gives the dash and no count line; the allow-list at `:177-187` stays unchanged
    because the new method lives in `PercentFormat.swift`.
*   Modify `Tests/TrendsHeroModelTests.swift` (or the suite that covers the value row): 2499 of
    2500 prints "99%"; 1129 of 2000 prints "56%"; a hovered point on a date two summaries share
    prints its own summary's count.
*   Render the hero from the fixture at 640 pt, dark, newest and hovered point; PNGs named in
    the PR, never committed. Commit body marked `DRAFT — needs visual verification`.

#### P1-7 History start and gaps

*   First, count the unrecorded runs per figure on one real workspace history (Decision 9);
    the counts go in the PR body.
*   Modify `Services/TrendStore.swift`: `firstSummaryDate`, `firstRecordedDate(metric:)`,
    `unrecordedRuns(metric:)`, `summaryDatesInRange`.
*   Modify `Views/TrendsHeroModel.swift`: "History starts on", "Not recorded between" and
    "Not recorded since" facts; `lineGaps` over `summaryDatesInRange`; one shared fact cap; the
    year in a date that needs it; `gapBreaks` passed to `lineSegmentIndices` beside, not inside,
    `definitionChanges`.
*   Modify `Engine/ChartRenderer.swift` (`ChartSeries.gapBreaks`, `drawLineChart`'s stroke loop),
    `Services/SlideImage.swift`, `Views/TrendsSupport.swift` (`ChartExportView.gapBreaks`),
    `Views/TrendsView+Archive.swift` (`exportChartPNG`).
*   Tests: modify `Tests/TrendsViewLineSegmentTests.swift` (a day with a summary but no value
    breaks the line); modify `Tests/TrendsHeroModelTests.swift` (caption date from data; the
    island case; a leading run is the caption, not a "Not recorded" fact; a trailing run reads
    "since"; "No snapshots" and "Not recorded" never name the same span, including a run with a
    summary-free span in its middle; the shared cap; a
    year-crossing date); a golden test that a report's `ChartSeries` with no `gapBreaks`
    renders byte for byte as before; a `SlideImage` and an Export PNG case that break at a run.
*   Render the hero, Export PNG and Save image for slide from the fixture at 640 pt, dark; PNGs
    named in the PR. Commit body marked `DRAFT — needs visual verification`.

#### P1-8 Height evidence

*   Render the Trends picker from the P1-6 fixture (every heading) at 640 pt and 960 pt in
    English and the six other languages, dark, as PNG evidence for the owner's pass.
*   Measure the picker's body time on a one-year history.
*   Only if a render shows a problem: modify `Tests/LocalizationLayoutTests.swift` to assert a
    height through `TrendsMetricPicker(groups:)`, with an absolute English bound.

#### P1-9 Docs and changelog

*   Modify `docs/architecture/app-architecture.md` (Trends notes) and `CHANGELOG.md` Unreleased:
    grouped buttons, platform lines, opening figure, the count beside a share, and broken lines
    at unrecorded days on Trends, in Present's Over time step and in both images.
*   Run the `class-sweep` skill over the diff; classes 2, 9, 13, 17, 18, 19, 20 answered in
    the PR body.

### Part 2

#### P2-1 Lens state

*   Modify `Services/WorkspaceStore.swift`: `platformLens`, `lensPlatforms`,
    `revalidateLens(platforms:)`, the `didSet` on `profile` and `demoMode`.
*   Modify the Overview loads (`Views/OverviewView+Banners.swift`, `Views/SchoolOverviewView.swift`)
    to call `revalidateLens` with `TrendPlatforms.ordered` over the newest summary.
*   Tests: `setProfile`, `setDemoMode`, `reloadFromDisk` falling back to demo and switching
    profile each clear it; `revalidateLens` clears a lens whose platform left the list and keeps
    one that is still there; nothing writes it to `UserDefaults`.

#### P2-2 Control

*   Create `Views/PlatformLensControl.swift`: the pop-up button of 2.2.
*   Modify `Views/OverviewView.swift`, `Views/SchoolOverviewView.swift`: the header row.
*   Tests: shown for mixed; hidden for Macs-only, one mobile platform and Protect-only.
*   Render both Overviews at 640 pt and 960 pt (2.8).

#### P2-3 Jamf Pro Overview

*   Modify `Views/OverviewView+Sections.swift`, `Views/OverviewView+Detail.swift`,
    `Views/OverviewSupport.swift` (`OverviewDrillDown.metric(TrendSeries.Metric)`),
    `Models/ScoreCardFigures.swift` (takes the platform as a parameter) and the
    `Views/MobileOverviewCard.swift` call sites: the changes and notes of tables 2.1 and 2.3;
    score cards use `PercentFormat.countText` where 1.5 allows.
*   Tests: a mobile card under an iPadOS lens reads the platform line; a Mac card under it is
    left out and named in the "Not shown for iPadOS" line; a server card stays with "Covers
    every platform"; the card's drill opens the platform line's detail; the Devices tile, the
    mobile card's `onOpen` and the drill links carry `platforms: [.iPadOS]` (a parity test).
*   Render in demo at 640 pt.

#### P2-4 Jamf School Overview

*   Modify `Views/SchoolOverviewView.swift`: table 2.4. Render in the School demo workspace at
    640 pt.

#### P2-5 Trends under the lens (only under Decision 1 option A)

*   Modify `Views/TrendsView+Header.swift`, `Views/TrendsView+Archive.swift`: heading filter,
    notes, hero switch, export subtitle.
*   Modify `Tests/TrendsChartExportTests.swift`: `exportTitles` with a lens names it; without
    one it is unchanged; a whole-server figure under an iPadOS lens says it covers every
    platform, not iPadOS.

#### P2-6 Boundary test

*   Create `Tests/PlatformLensBoundaryTests.swift`: the allow-list scan of 2.6.

#### P2-7 Docs and changelog

*   As P1-9.

--------------------------------------------------------------------------------

## Verification Plan

*   `swift build --build-tests` on Swift 6.1 (the macOS 15 CI VM), 6.2 (the macOS 26 VM) and
    6.4 (the host), before each push.
*   `swift test` on the host, with the executed test counts and the Swift Testing totals in the
    PR body.
*   The `class-sweep` skill over the diff, its PR body block pasted (P1-9, P2-7).
*   `JRC_L10N_LAYOUT=1 JRC_PREVIEW_OUT=<folder> swift test --filter LocalizationLayoutTests`,
    the opt-in localization layout run, for every step that adds strings.
*   The 640 pt and 960 pt render set: P1-4 (demo, Pro and School), P1-6 (hero from the
    fixture), P1-7 (hero, Export PNG, Save image for slide from the fixture), P1-8 (picker from
    the fixture, seven languages), P2-2 to P2-4.
*   The unrecorded-run counts from one real history (P1-7).
*   **Part 1 exit gate:** every P1 step merged, the builds and tests above green, the render
    set seen by the owner. Part 2 starts only after it.

## Non-Functional Requirements

*   **Performance.** The picker's body time on a one-year history is measured (P1-8); the new
    store readers scan the loaded history once per figure shown, not per pill.
*   **Accessibility.** Headings are accessibility headers; the lens control has a spoken label
    and keyboard access.
*   **Localization.** New strings go through the catalog in all seven languages; platform words
    stay English through `LShown`; Export PNG and Save image for slide stay English.
*   **Honesty.** An absent figure is never drawn as 0; a share's N is named only where the
    summary stores it; no figure is hidden under the lens without being named.

## Rollout

*   Part 1 merges into the 3.0 development branch behind no switch. The changelog says the
    buttons are grouped, mobile platforms have their own lines from the first collect that
    recorded per-platform figures, Trends opens on the largest platform, a share shows its
    count, and lines now break at days a figure was not recorded, on Trends, in Present's Over
    time step and in both images (Decision 9).
*   Visual check of every Part 1 screen (Pro, School, Protect-only) before the 3.0 release
    candidate, at 640 pt, dark, in demo, plus the fixture renders.
*   Part 2 starts only after Part 1 is merged. If the owner cuts it, Part 1 stands unchanged.
*   No migration: nothing new is stored. A downgrade loses nothing.

## Open Questions

*   **Epic #421.** The persona panel names epic #421 for the Jamf School location view;
    `BACKLOG.md:13` lists #421 as the epic for server and admin health, new sources, change and
    aging views. This design did not read the issue body, so the owner should confirm #421 is
    the right epic before the note is filed there.
*   **Not verified** (no build, test or render was run; heights, the cold-load opening finding,
    the rounding examples and every test outcome above are from reading the code):
    *   Jamf School Apple TV and Vision Pro rows (none captured).
    *   Whether a Protect-only summary carries a Mac or mobile count (assumed none, so no lens).
    *   Whether `osMajorCounts` names match `mobile.platforms` keys word for word (no longer
        needed: Trends and the lens read `mobile.platforms` only).
    *   How often an existing figure is missing from a summary that exists (P1-7 measures it).
    *   `ChartRenderer`'s break lines, read but not run: the stroke breaks in `drawLineChart`
        (`:141`, `:160-163`); `:276-280` is `highlightsNote`'s segment count, not a stroke.
*   **Slide image and long gaps.** `drawLineChart` never breaks at the interval limit the hero
    uses, so Save image for slide joins a long no-snapshot span the hero breaks. Left as today
    (1.6); the owner can ask for the same break.
    *   Table 1.1's "First release" column.
    *   Whether `DemoData.fleetSummaries(for:)` carries `mobile.platforms` (P1-4 adds it if not).

## Future Improvements

*   Per-platform lines in Present's metric menu (Decision 6 A).
*   Per-platform figures on the Overview score cards without the lens, in alert rules, in the
    AI input and in the compared chart (Non-Goals).
*   "of N" for the three Jamf Protect "behind" counts (1.5).
*   Present's store running `backfillHistory` (Decision 10 B), if presenters ask for the early
    days.
*   A Jamf School view by location (department, building or site), from the persona panel.

## Additional Resources

*   The design brief and its persona panel.
*   The carry-over note.
*   `docs/superpowers/specs/2026-12-09-overview-morning-checks-design.md`.
*   `docs/superpowers/specs/2026-12-10-device-work-design.md` (house design format; section 7 on device counts).
*   `docs/superpowers/review-checklist.md` (classes 2, 9, 13, 17, 18, 19, 20).
*   The review, and the draft before it was resolved.
