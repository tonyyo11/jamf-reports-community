# Present: showing where the fleet stands in a meeting

*   **Author:** Tony Young
*   **Status:** Proposed (EGM review and Stage 9 re-audit resolved, 2026-12-09)
*   **Date:** 2026-12-08

--------------------------------------------------------------------------------

## Overview

Admins use this app to show other people where their fleet stands. The people
watching usually don't run the app: leadership, security staff, a help desk or
the admin's own team. Today the admin shares their screen, moves between the
Overview and Trends by hand, and copies chart images out of the generated
workbook into slides.

**Present** turns that into a guided walk with three steps in a fixed order.
Each step is a question:

1.  **Where we stand.**
2.  **What changed since the last collect.**
3.  **How things moved over time.**

Each step shows the app's existing aggregate figures and charts, and says what
it leaves out and why. While presenting, the app shows no serial numbers, no
individual device data and no user details. Device lists, device drill-downs
and workspace switching are closed until the presenter stops presenting.

A **Save image for slide** button saves the chart on screen as an English,
aggregates-only image, with the date its data was collected. People who
present from slides get the same charts without having to find them in the
workbook.

## Terms

*   **Workspace:** one Jamf environment the app reports on, with its own
    config, collected data and reports. Kinds: Jamf Pro with Macs,
    mobile-only Jamf Pro, Protect-only, and Jamf School. **Demo mode** swaps
    in built-in sample data for a Jamf Pro workspace or a Jamf School
    workspace; those are the two demo kinds. "Tenant" means the organization
    a workspace belongs to.
*   **Profile:** the name the app uses for a workspace in code
    (`WorkspaceStore.profile`). "Configuration profile" is different: a
    managed-preferences profile an organization can deploy to lock some app
    settings, such as the default Trends range.
*   **Collect:** a run that fetches data from Jamf through `jamf-cli` and
    saves it. A collect writes raw data files (one folder per kind, for
    example the **inventory summary**, which holds Mac counts per macOS
    version) and a **daily summary**: one small file of fleet totals and
    percentages for that day, with no device rows. Trends, the Overview's
    score cards and "Since last collect" are built from daily summaries.
*   **Generate:** the action that writes the workbook (Excel) and HTML report
    from collected data. It also writes each workbook chart as a PNG file.
*   **Since last collect:** the Overview section that shows what changed for
    Macs (enrolled, left, went stale, turned FileVault off, patch policy
    failures) between the newest collect and one on an earlier day. It needs
    Jamf Pro with Macs, because every figure in it is a Mac figure from Jamf
    Pro.
*   **Score cards:** the Overview's metric tiles (for example FileVault or
    patch compliance), each with a value, a change from the previous day and
    a small sparkline, all read from daily summaries.
*   **mSCP bands:** the macOS Security Compliance Project baseline results,
    grouped into bands by how many rules a Mac fails. The band trend is a
    stacked chart of Mac counts per band over time.
*   **SOFA feed:** a public feed of current macOS releases that the app
    caches, used to tell which Macs are on a current release.
*   **Story level:** the `charts.story` setting (`plain`, `guided`,
    `annotated`). Above `plain`, a chart carries a **takeaway**: one
    sentence the app already writes about the chart, such as how a figure
    moved over the range.
*   **"Measured differently":** the mark the app draws on a trend chart on a
    day a figure's definition changed (for example, when the stale-device
    rule changed), so the line before and after isn't compared as like for
    like. Only metrics whose daily summaries record a definition basis carry
    it (security score, compliance, patch, stale, active devices and a few
    mobile and deployment figures); the mSCP band trend does not.
*   **Sharing redactor:** `LogRedactor.redactedForSharing`, which replaces
    workspace names, tenant IDs and server hosts with placeholders in logs
    and diagnostic bundles before they're shared.
*   **Outreach:** the app's screen and exports that list devices needing
    action, for handing work to technicians.

## The Problem

1.  **A shared screen shows device data to people who don't need it.** The
    Overview's Recent Activity table shows serial numbers, user names and
    departments. One click on a "Since last collect" count opens the Computers
    list. ⌘] from the Overview reaches the Devices tab two steps later, and ⌘1
    to ⌘9 switch to another workspace. On a Protect-only workspace, the whole
    Overview is the Protect screen, with host names and serials. Many meetings
    include people who should see aggregates only.

2.  **The story has to be put together by hand.** A meeting tells two things:
    where the fleet stands now, and how it got there (or stayed there). The app
    has the pieces: score cards, "Since last collect", Trends, chart takeaways
    and "Measured differently" marks. But it has no order for them, and
    nothing tells the audience which pieces this workspace can't show. A
    section that's missing just disappears, and the audience can't tell
    "nothing to report" from "this workspace doesn't measure that".

3.  **The slide images are hard to find, and don't say when they're from.**
    The charts admins paste into slides (macOS adoption, the mSCP band trend)
    are PNG files written next to the workbook at Generate time. Many users
    don't know they exist, and the images don't say when their data was
    collected, so an image pasted weeks ago looks current.

## Goals

*   **G1. Present walks three steps in a fixed order:** where we stand, what
    changed since the last collect, how things moved over time. A step this
    workspace can't answer drops out, and its reason is shown.
*   **G2. Never on screen while presenting:** serial numbers, device names,
    individual device data, and user details such as name, email or
    department. Present draws only from a frozen copy of the workspace's
    daily summaries and a few aggregate values, held in a `PresentSnapshot`
    whose every field was reviewed on purpose; it never reads the Overview's
    live loader, which holds device rows. A figure added to the app later is
    not in the snapshot until someone adds it. Main windows are minimized and
    covered while presenting (D1).
*   **G3. Every step says what it leaves out and why.** Present names each
    part it leaves out with one of three wordings, "This workspace can't
    show it", "Your layout turns it off" or "Not shown while presenting",
    followed by the specific reason. The ordinary Overview gets a "Not shown
    here" list too, one line per section with its specific reason ("Mobile
    Devices: No mobile devices in the latest daily summary."); a hidden section
    reads "Your layout turns it off."
*   **G4. No new claims.** Present shows existing figures, chart takeaways at
    the configured story level, and "Measured differently" marks. It writes
    no sentences or figures of its own. At story level `plain`, charts show no
    sentence.
*   **G5. Nothing new is saved, and the main window's state isn't changed.**
    Presenting is session-only state. The Trends step doesn't change the
    saved Trends range, the saved Overview layout, or the range the main
    window shows.
*   **G6. Figures are frozen while presenting.** The snapshot is taken when
    Present opens and doesn't change during the meeting. The header's "As
    of" date says how current it is; to show newer data, the presenter stops
    and opens Present again.
*   **G7. Save image for slide** saves the chart on screen from the
    snapshot's data and the session's range, drawn by the same renderer as
    the workbook images. Every image, from the button or the workbook, says
    when its data is from: an image is dated by the data it was drawn from.
    Where the renderer can't draw exactly what's on screen, the image may be
    simpler. It is always English, never shows device-level data, keeps the
    "Measured differently" marks that fall in its range, and on bar and
    donut charts keeps each percentage's device count.
*   **G8. Every workspace kind gets a defined experience,** including demo
    mode and workspaces with zero or one daily summary. None gets an empty
    screen.

## Non-Goals

*   **Named, saved arrangements of the Overview for different readers.**
    Deferred until presenters ask for them.
*   **Handing out device-level work.** Outreach and the generated reports
    already do this, and Present doesn't replace them.
*   **Feeding other tools.** The workbook stays the source for detail-level
    data. This spec makes no assumptions about how other tools read it.
*   **New figures, new cards, or story text the app doesn't already produce,**
    including AI-written text made for presenting.
*   **A chart of the release mix inside one macOS version,** for one day or
    over time. Daily summaries keep counts per major version only.
*   **Figures that update during a meeting** (G6).
*   **A "Measured differently" mark on the mSCP band trend.** Nothing records
    a definition change for bands today.
*   **A date on the in-app "Export PNG" image.** That export keeps its
    current form; the change that makes it English is listed under
    Dependencies.
*   **A third chart renderer,** or the in-app export canvas as the slide
    path.
*   **Full-screen mode, density settings, a platform filter, drag reorder or
    a keyboard shortcut to start Present.**
*   **New `config.yaml` keys or shared-workspace settings.**

## Decisions

Made by the author on 2026-12-08 and 2026-12-09. Changing one reopens the
parts of this spec that cite it.

*   **D1. Main windows while presenting.** When Present opens, every main
    window is first covered by a plain "Presenting in another window"
    placeholder with a "Stop presenting" button, then minimized. The admin
    may bring one back, move it to another display or Space; it still shows
    only the placeholder. While a session exists, workspace switching, tab
    and sidebar navigation and demo mode are disabled. **The cover stays
    after the Present window closes**, for any reason, until the admin
    presses "Stop presenting" in a main window. Windows are not restored
    automatically.
*   **D2. Protect-only step 1** is a row of count tiles labelled with the
    existing Trends metric labels: Jamf Protect computers; Jamf Protect open
    alerts, with the severity split as its caption; Jamf Protect signatures
    behind; Jamf Protect agents behind the installer; Jamf Protect
    disconnected over a day. Never the Protect screen. A figure the workspace
    doesn't report shows a dash.
*   **D3. Trends step** opens on the saved Trends range (or the range a
    configuration profile forces) and on the first metric the Trends tab
    offers this workspace. Range and metric changes stay in the session.
*   **D4. AI Fleet Insight** is not shown while presenting. It is generated
    text, which G4 rules out.
*   **D5. Saved layout.** Step 1 follows the saved Overview layout's order and
    names what it skips. Step 2 always shows the change figures, because it
    is the step.
*   **D6. As-of date.** The header's date is the newest daily summary in the
    snapshot. Each image's date is the date of the data it was drawn from
    (Technical Plan §7).
*   **D7. Workspace name on images:** left out of the image and of its
    default file name, which is on the shared screen when the save panel
    opens. The sharing redactor's rule stays as it is.
*   **D8. Alt text:** a "Copy description" action beside each image button
    copies the chart's title, its takeaway (if the story level shows one)
    and its "As of" line, in English: existing text only.
*   **D9. Mobile devices in step 1** (mobile-only and mixed Jamf Pro
    workspaces, in the Mobile Devices section's place) are the same row of
    count tiles with the mobile metric labels, with the per-platform counts
    as the caption on the managed-devices tile. A figure the workspace
    doesn't report shows a dash.
*   **D10. Step 3 chart:** a read-only copy of the Trends tab's hero chart
    over a private `TrendStore` built from the snapshot. This is the one
    read-only switch on a view in the feature (Alternative G). Step 2's rows
    lose their links in the data instead: the snapshot holds
    `OverviewChanges.withoutLinks()`, and the card draws a row without a link
    as plain text, as it already does.

## Open Questions

None.

## Critical User Journeys (CUJs)

### CUJ 1: Present a Jamf Pro fleet with Macs

*   **Given**: a Jamf Pro workspace with Macs and at least two daily
    summaries. The newest collect ran the day before the meeting.
*   **When**: the admin chooses View > Present, shares the Present window,
    and moves through the three steps with the arrow keys.
*   **Then**: the main windows are covered and minimized. The Present header
    reads "As of \<date\>" with the newest summary's date. The audience sees
    the score cards, device counts and macOS adoption, then the change
    figures under the Overview's own "Since last collect" heading, then the
    trend chart. No serial, device name or user detail appears at any point.

### CUJ 2: Save a slide image

*   **Given**: the Trends step shows the stale-devices trend over 90 days,
    and the stale rule changed inside that range.
*   **When**: the admin presses Save image for slide.
*   **Then**: a save panel opens on the Present window with a default file
    name made of the chart name and date (no workspace name). The saved PNG
    is drawn by `ChartRenderer`, in English, with an "As of \<date\>" line
    and the "Measured differently" mark. No saved setting changes, and the
    main window's Trends range is unchanged.

### CUJ 3: Present a workspace that can't answer a step

*   **Given**: a Jamf School workspace (or mobile-only, Protect-only, or a
    workspace with one daily summary).
*   **When**: the admin chooses View > Present.
*   **Then**: the steps this workspace can answer are shown. Each missing
    step appears as one line with its reason ("What changed needs Jamf Pro
    with Macs", "Over time needs two collects"). No step is an empty screen.
    With no daily summary at all, the Present window says "Nothing to
    present yet: Present needs at least one collect." and the main windows
    are not covered.

### CUJ 4a: A collect lands mid-meeting

*   **Given**: Present is open.
*   **When**: a scheduled collect finishes.
*   **Then**: nothing on screen changes. The header still says "As of
    \<date\>". To show the new data, the admin presses "Stop presenting" and
    opens Present again.

### CUJ 4b: Present ends by accident

*   **Given**: Present is open, and the admin is sharing the whole display.
*   **When**: the admin presses Esc in the Present window, or closes it.
*   **Then**: the Present window closes. The main windows stay minimized and
    covered; any one the admin brings back shows only the placeholder. Live
    data appears only after "Stop presenting" is pressed. ⌘1 to ⌘9 and demo
    mode stay disabled until then, so no other tenant can appear.

## Technical Plan (Architecture)

### 1. Shape

Present is a separate window built from a frozen snapshot of aggregate
figures (author's choices, 2026-12-08 and 2026-12-09).

```text
JamfReportsApp
 ├─ WorkspaceStore (app-level @State)      live data, every main window
 ├─ PresentController (app-level @State)   always exists
 │     ├─ session: PresentSession?         nil when not presenting
 │     │     ├─ state: .checking | .nothingToPresent | .preparing | .ready(PresentSnapshot)
 │     │     └─ step, metric, range        session only
 │     ├─ windowsCovered: Bool             true from open until Stop presenting
 │     └─ registry: MainWindowRegistry     the main windows, to minimize
 ├─ WindowGroup ── ContentView (zero or more main windows)
 │                  └─ PresentCoverContainer: shell, or the cover while windowsCovered
 ├─ .commands     ⌘1-⌘9, ⌘[ ⌘], ⌘0, Refresh, Find, demo mode disabled while windowsCovered
 │                View > Present (PresentMenuButton)
 └─ Window "Present" (single instance)
        └─ PresentView(controller)
              ├─ step 1 Where we stand  ─ tiles + adoption image
              ├─ step 2 What changed    ─ OverviewChangesCard, rows without links
              └─ step 3 Over time       ─ TrendsHeroChart(model:, actions: nil)
                    └─ Save image for slide → SlideImage → ChartRenderer → PNG
```

### 2. The data: a frozen snapshot

The Overview gets device rows (Recent Activity, failing-rule device lists)
and its macOS card from its live loader, `OverviewLiveData`, and its score
cards and "Since last collect" from daily summaries in
`WorkspaceStore.trendStore`. The change rows carry a `filter` and an `opens`
value that lead to device lists (`OverviewChanges.Row`).

Present never reads `OverviewLiveData`, and reads no figure from the shared
`trendStore`, which School and Protect-only workspaces may not have loaded.
When it opens, it captures a few settings on the main actor (§3) and loads
its own copy of the data, then builds a `PresentSnapshot`:

| Snapshot field | Type | Built from (the same code the app already uses) |
|---|---|---|
| `asOf` | `Date` | the newest summary's `parsedDate`; demo: `DemoData.referenceDate` |
| `demoProfile` | `String?` | the demo workspace's profile in demo mode, else nil |
| `store` | `TrendStore` | live: a private store (§3); demo: an empty store, and every view takes its demo branch keyed on `demoProfile`, as the Overview and Trends tabs do |
| `kind` | `PresentKind` | `.school` if `EnvironmentProducts.isSchool`, else `.jamfPro` if it has Jamf Pro, else `.protectOnly` if `isProtectOnly`, else `.otherProducts` (Security Cloud-only, Platform-only) |
| `composition` | `EnvironmentComposition` | `EnvironmentComposition(summary:previous:)` over the load's newest two summaries; demo: `DemoData.composition(for:)` |
| `devices` | `DeviceCounts?` | Jamf Pro: `computers: Int`, `mobile: Int?` from the newest summary, as the Overview's Devices tile reads them; demo: `DemoData.totalDevices` and `DemoData.mobileDeviceCount` |
| `scoreCards` | `[ScoreCardFigure]` | `ScoreCardFigures.make` for each card `OverviewScoreCards.shown(selected:composition:isOffered:)` picks from the saved selection, with the snapshot's composition and `WorkspaceStore.isOffered(_:in:)`; Jamf Pro only |
| `tiles` | `[PresentTile]` | one tile per metric (§5): `figure` from `ScoreCardFigures.make` (title, value, and "--" with "Not reported by this profile" when not reported) and `caption: String?` |
| `changes` | `OverviewChanges?` | `OverviewChanges.build(summaries:format:)` (demo: `DemoData.overviewChanges`), then `withoutLinks()`, so no row carries a `filter` or `opens` |
| `adoption` | `AdoptionFigures?` | `bars: [OSAdoptionChart.Bar]` from `OSAdoptionChart.bars(rows:sofaRows:)` over the latest inventory summary and the cached SOFA feed (the workbook's calculator), `hasFeed: Bool` as the workbook computes it, and `asOf`, the inventory file's date; demo: an `InventorySummaryRow(osVersion:count:)` for each of `DemoData.osDistribution`'s versions with its "macOS " prefix removed, no SOFA rows |
| `school` | `SchoolTileValues?` | `SchoolTileValues.make(snapshot:staleDays:now:)`: total, managed, supervised, stale and per-platform counts; demo: `DemoData.schoolSnapshot` with `DemoData.referenceDate` |
| `trendMetrics` | `[TrendSeries.Metric]` | `TrendMetricOffer.offered(…)`, the Trends tab's filter, over the captured candidates and the private store (§5) |
| `labels` | `MetricLabelInputs` | `benchmarkLabel`, `edrAgentName`, `complianceIsProxy` (from the private store), `staleDays`, as `metricDetailTitle` reads them |
| `story` | `ChartStory` | `WorkspaceStore.chartStory` |
| `notShown` | `[LeftOut]` | `name`, `wording` (one of G3's three), `detail` (the specific reason) for every part step 1 leaves out and every dropped step (§5) |

**Privacy.** Before any summary reaches the private store or a builder, it
goes through `DailySummary.forPresenting()`, which returns a copy with three
fields changed: `collectedByHost` (the collecting Mac's name on a shared
workspace) and `provenance` (the operator's "username@hostname", the tenant
URL and the profile name) set to nil, and `serverCredentialExpiries`
re-keyed to `credential-1…n` (its keys name ADE and VPP tokens; the
soonest-expiry metric reads only the dates). Every other stored field of
`DailySummary` holds counts, shares, dates, file stamps or names from
product vocabulary and the organization's configuration (agent, baseline
and severity names, EA column names, which Present never draws). A test
lists every stored field as kept or cleared and fails on a field it does not
list, so a field added later is not carried into Present unreviewed (§8). The
School snapshot and the inventory summary are read once to copy counts and
are not kept. No snapshot field holds a serial, device name, user or host
name, tenant URL, token ID, or anything that opens a device list.

### 3. Session, controller and loading

*   `PresentController` is `@MainActor @Observable`, held as app-level
    `@State` in `JamfReportsApp`, passed with `.environment(_:)` to the
    `WindowGroup` content and the Present window, and by argument to
    `PresentMenuButton` (commands have no environment). It owns `session`,
    `windowsCovered` and a `MainWindowRegistry`.
*   **View > Present** is enabled whenever a workspace is open or demo mode
    is on (`!workspace.profiles.isEmpty || workspace.demoMode`, the test
    `ContentView.root` uses to leave onboarding). The menu button calls `controller.open(workspace:)` and then
    `openWindow(id: "present")`; only a view can open a window.
*   **Open** (`open(workspace:)`): captures `PresentSettings` on the main
    actor, creates the session in `.checking`, and runs
    `TrendStore.hasDailySummary(profile:)` (a listing of
    `WorkspacePaths.summariesDir(for:)`) off the main actor; demo mode skips
    it. With no summary the session goes to `.nothingToPresent`, the Present
    window says "Nothing to present yet: Present needs at least one
    collect.", and nothing is covered. Otherwise `open` sets
    `windowsCovered = true`, moves to `.preparing`, and on the next
    main-actor turn (after the cover has drawn) calls
    `registry.miniaturizeAll()`.
*   **Loading.** The Present window shows "Preparing…". Inside
    `AppLogger.signpost("PresentLoad")`, off the main actor, the controller
    runs `TrendStore.computeSnapshot(profile:)`, then
    `resolvingAgentCoverage` and `resolvingMobile` (the steps the Trends
    tab's loader runs), then `forPresenting()` on every summary, and reads
    the latest inventory summary with its date, the SOFA feed and (School)
    the School snapshot. Back on the main actor it builds the private store
    with `TrendStore()`, `beginLoading()` and
    `apply(_:profile:range:generation:)` (the only path that installs a
    `TrendSnapshot`'s band series), then `PresentSnapshot.make`, and sets
    `.ready`. In demo mode it reads only the demo sources in §2. It never
    reloads.
*   **One summary:** steps 2 and 3 drop out with "This workspace can't show
    it" and "Needs two collects.", which wins over any other reason.
*   **Present window closes** (Esc, the close button, or any other way):
    `PresentView`'s `onDisappear` calls `presentWindowClosed()`, which sets
    `session = nil` and leaves `windowsCovered` as it is (D1, CUJ 4b). View >
    Present with no session opens a new one; under a cover still up, the
    new session skips the cover step.
*   **Stop presenting** (`stopPresenting()`, the button on the cover): sets
    `session = nil` and `windowsCovered = false`; `PresentView` sees the nil
    session and calls `dismissWindow(id: "present")` if it is still open.
*   **Backstop:** the controller observes `WorkspaceStore.profile` and
    `demoMode` with `withObservationTracking`, re-armed after each change, so
    it runs with or without a main window. A change calls
    `end(reason: .workspaceChanged)`: the session ends, the Present window
    closes, the cover stays.
*   Nothing in the controller is written to disk. The Present window has a
    minimum size of 960 × 640 pt, `.restorationBehavior(.disabled)`, and
    `.commandsRemoved()` so it is not listed in the Window menu; opened with
    no session, it closes itself.

### 4. Covering the main windows and closing navigation

*   In `ContentView.root`'s non-onboarding branch, a
    `PresentCoverContainer(covered:content:)` draws `shell`, or
    `PresentCoverView` (the placeholder and "Stop presenting") while
    `windowsCovered` is true. Removing `shell` removes everything it draws:
    the sidebar, the screen, the window toolbar's items, the titles, any
    search field in the toolbar, and an open sheet.
*   The launch `.task` (`App/ContentView.swift:214-250`), the six
    notification receivers (:163, :166, :179, :206, :210, :253) and
    `.onChange(of: environmentProducts)` (:203) move from `shell` to the
    container. The container exists exactly when `shell` does today and
    keeps its identity when the cover comes and goes, so the launch work
    does not run again on Stop presenting. `.sheet(item:)` (:176) and
    `.onGeometryChange` (:158) stay on `shell`.
*   The app-level commands in `JamfReportsApp` (⌘1-⌘9 workspace switch,
    ⌘[ / ⌘] tabs, ⌘0 sidebar, Refresh, Find, demo mode) get
    `.disabled(controller.windowsCovered)`. A disabled shortcut only beeps,
    so the Present window's status line says once, on open, "Workspace
    switching and demo mode are off while presenting."
*   **Minimize:** SwiftUI has no minimize call on macOS 15, so each
    `ContentView` registers its `NSWindow` with
    `MainWindowRegistry.register(_:)` through a small `NSViewRepresentable`
    (weak references); `miniaturizeAll()` calls `miniaturize(_:)` on each.
    This is the feature's one AppKit use; minimizing is a convenience on top
    of the cover, which carries the privacy guarantee.
*   No navigation gate inside any screen is needed: nothing in any window
    can reach a device view while the cover is up, and Present's own rows
    carry no links.

### 5. The three steps

*   **Where we stand.** Built from snapshot values, then the "Not shown
    here" lines. Each part left out gets one of G3's wordings and a detail:
    a reason from `OverviewSection.availability` is "This workspace can't
    show it" with that reason; `.hiddenByLayout` is "Your layout turns it
    off"; Present's own exclusions are "Not shown while presenting" with the
    detail in the tables below. By kind:
    *   **Jamf Pro (Macs, mobile-only or mixed):** the sections of
        `OverviewLayout.plan` over the snapshot's composition, in the saved
        layout's order (D5), as in the first table.
    *   **Protect-only (D2):** a row of count tiles labelled with the Trends
        metric labels: Jamf Protect computers; Jamf Protect open alerts, with
        the severity split as its caption; Jamf Protect signatures behind;
        Jamf Protect agents behind the installer; Jamf Protect disconnected
        over a day. Left out: "Jamf Protect alerts and computers", "Not shown
        while presenting", "They list individual computers."
    *   **Security Cloud-only and Platform-only:** the same row for each
        metric the snapshot's `trendMetrics` lists. With none, step 1 is one
        line: "This workspace can't show it", "No figure this workspace
        collects is part of Present yet."
    *   **Jamf School:** the School tile counts through `SchoolDeviceTiles`
        fed by `SchoolTileValues` (no device list, tiles inert). Left out:
        the School Overview's platform, device health and resources sections,
        each "Not shown while presenting", "Not part of Present yet."

    Each tile is the metric's score-card figure (`ScoreCardFigures.make`,
    the Overview's own value and formatting) drawn through
    `StatTile(figure:caption:)` with the caption in place of the score
    card's sub text; a figure the workspace doesn't report shows the score
    card's "--" and "Not reported by this profile". Captions:
    *   Jamf Protect open alerts: each severity in `protectAlertCounts` as
        "\<Severity\> \<count\>" joined with " · ", in the HTML report's
        Protect order (high, medium, low, informational, then others by
        name) and with the words `severityValue(_:)` gives.
    *   Managed mobile devices (D9): each platform in
        `MobileSummary.platforms` with its `managed` count, as
        "\<platform\> \<count\>" joined with " · ", zero counts left out,
        largest first and then by name, the platform key shown through
        `LShown` (it is a data value, "Other" included).

| Overview section | In step 1 (Jamf Pro) | If left out |
|---|---|---|
| Devices (`managedDevices`) | the Devices tile: total, and the Overview's computers and mobile caption, no link | — |
| Score Cards (`scoreCards`) | the layout's chosen cards | — |
| macOS Distribution (`osDistribution`) | the macOS adoption chart (the workbook's), drawn as its slide image | "This workspace can't show it" with the Overview's reason, or "No inventory summary collected yet." |
| Mobile Devices (`mobileDevices`) | the mobile tile row (D9): Managed mobile devices; Supervised mobile devices; Mobile devices on current OS; Mobile passcode compliant; Mobile data protection; Stale mobile devices; Jailbroken mobile devices, each left out when a score card in step 1 already shows it | "This workspace can't show it" with the Overview's reason |
| AI Fleet Insight (`aiInsight`) | — | "Not shown while presenting", "It is generated text." (D4); not named where it can't run (`ModelAvailability.platformSupported` false) |
| Since last collect (`changes`) | — (it is step 2) | — |
| Top Failing Rules (`topFailingRules`) | — | "Not shown while presenting", "It comes from device-level data." |
| Security Agents (`securityAgents`) | — | "Not shown while presenting", "It comes from device-level data." |
| Recent Activity (`recentActivity`) | — | "Not shown while presenting", "It lists individual devices." |
| Workspace Status (`workspaceStatus`) | — | "Not shown while presenting", "It shows this Mac's folders and connection." |

*   **What changed.** `OverviewChangesCard(changes:today:)` with the
    snapshot's `changes` (rows without links, which the card already draws
    as plain rows) and the as-of day as `today`, so its own "From the summary
    of" line appears only when the comparison is older. Needs Jamf Pro with
    Macs; elsewhere the step drops out with "This workspace can't show it"
    and "What changed needs Jamf Pro with Macs." With Macs and two or more
    summaries but no comparison, the detail is the Overview's own "No
    comparison yet: needs computers collected on two different days."
*   **Over time.** `TrendsHeroChart(model:selection:actions: nil)` (D10):
    the chart, takeaway at the configured story level, facts row, alert
    levels and "Measured differently" marks, as the Trends tab draws them,
    with no Open in Finder button and no baseline picker. The model comes
    from `TrendsHeroModel.make` over the private store. It opens on the
    captured opening range and the first of `trendMetrics` (D3); a metric
    picker (the snapshot's `trendMetrics`) and a range picker rebuild the
    model from the private store only. With no metric it drops out with
    "This workspace can't show it" and "No figure to chart yet."
*   The Present window sets `.environment(\.percentFormat, …)` from the
    workspace, as `ContentView` does; nothing in it reads `WorkspaceStore`.
*   Movement: Next and Back buttons, the left and right arrow keys, VoiceOver
    actions with the same names, and Esc to close the window (CUJ 4b).

### 6. What each workspace kind gets

| Workspace | Where we stand | What changed | Over time |
|---|---|---|---|
| Jamf Pro with Macs | Devices, score cards, macOS adoption, and the mobile tile row when mixed, in layout order | Change figures | Trend chart |
| Mobile-only Jamf Pro | Devices, score cards, mobile tile row, in layout order | Drops out, with reason | Trend chart |
| Protect-only | Protect tile row | Drops out, with reason | Trend chart |
| Security Cloud-only, Platform-only | Tile row of the metrics offered, or one line saying none is | Drops out, with reason | Trend chart, or drops out if no metric is offered |
| Jamf School | School tile counts | Drops out, with reason | Trend chart (School metrics) |
| Any, with one daily summary | As above | Drops out ("Needs two collects.") | Drops out ("Needs two collects.") |
| Any, with no daily summary | "Nothing to present yet", nothing covered | — | — |
| Demo mode | Same as the matching kind, from demo data, with a "Demo" label beside "Presenting" | Same as the matching kind | Same as the matching kind |

### 7. Slide images

*   `SlideChart` is an enum: `.trend(TrendSlide)` or `.adoption(AdoptionSlide)`.
    *   `TrendSlide`: `metric`, `title`, `series: [ChartSeries]` (labels and
        colours as the hero draws them), `yAxis: ChartYAxis`,
        `definitionChangeDays: [Date]`, `definitionChangeReason: String?`,
        `takeaway: String?`, `asOf: Date`. `.mscpBandTrend` renders with
        `stackedAreaChart`, every other metric with `lineChart`.
    *   `AdoptionSlide`: `OSAdoptionChart.chartData(bars)` and
        `OSAdoptionChart.footnote(bars, hasFeed:)` (the workbook's),
        `asOf: Date`, rendered with `barChart`.
*   `SlideImage.chart(from: PresentSession)` builds the trend chart for the
    session's metric and range from its private store and settings, and
    `SlideImage.chart(from: AdoptionFigures)` the adoption chart. Both run
    inside `Localization.english { }`, rebuilding the hero model there so the
    title, takeaway (one source: `TrendsHeroModel.takeawayText`) and
    definition-change reason are English. `SlideImage.render(_:) -> Data?`
    calls `ChartRenderer`, also inside `Localization.english`; on `nil`
    (nothing to draw) the buttons are disabled.
*   Every image's footnote starts with "As of yyyy-MM-dd" (POSIX locale).
    `lineChart`, `stackedAreaChart`, `barChart` and `donutChart` take
    `asOf: Date? = nil`. Each kind's notes are joined by an internal
    `ChartRenderer` note builder (`lineNotes`, `stackedNotes`, `barNotes`,
    `donutFooter`) that its draw function calls, so tests check the text and
    order without a PNG: as-of line first, then the definition-change note,
    then the footnote. `nil` gives today's notes. The renderer already cuts a
    note too long for its one line at the tail; the as-of text, first, is
    never the part cut.
*   **One dating rule:** an image is dated by the data it was drawn from.
    Trend charts: the newest summary the chart draws. macOS adoption and the
    mSCP donuts: the date of the raw data file read, from
    `ReportEngine.loadLatestSnapshot(kind:dataDir:…)`, which returns the data
    and `FileManager.snapshotDate(of:)` for the same URL in one read; the
    adoption fallback that reads no file is dated by the newest summary. The
    mSCP band trend: its newest band point. Patch velocity
    (`CoreDashboard`): its newest point. Fleet workbook charts mix several
    workspaces' data and pass `nil`; this spec says so rather than invent a
    range.
*   Where `ChartRenderer` can't draw something the screen shows (labels at
    line ends, the facts row, hover), the image leaves it out. It never
    leaves out English, a "Measured differently" mark in range, or a bar
    chart's device counts.

    **Note, 2026-12-18 (Tony ruled; release 3.0 chart polish).** Labels at line
    ends are no longer left out of a line chart's image. At Guided and
    Annotated, `ChartRenderer.lineChart` names each line at its end in place
    of the legend; at Plain it keeps the legend. Report charts never ask for
    them, so the workbook, HTML report and PDF are drawn as before. The facts
    row and hover stay out. D7 stands, and the footer gains range and source
    without a workspace name: a first line "As of <date>  ·  <first> → <last>
    · N snapshots  ·  Source: <source>" (the adoption chart is one
    snapshot, so no range), then the definition-change note, takeaway and
    one-day note on a second line. The two lines did not fit one: with range
    and source the first line alone is about 440 pt, and the notes line
    about 740 pt, in a footnote band about 1120 pt wide. The notes line itself
    can run past the band (a definition-change reason plus the takeaway), so
    its parts take as many rows as they need, up to three. A part longer than
    a row wraps by words onto the rows after it, and only the third row is cut
    with an ellipsis.

    **Note, 2026-12-19 (CodeRabbit on the layer 5 review; the footer's source).**
    `<source>` is not always "jamf-cli snapshots". `FigureSource` names it from
    the summaries of the days the chart draws (a band chart: of the days its bands come
    from, an ea-results snapshot counting as jamf-cli): "jamf-cli
    snapshots", "CSV export" or "demo data", joined with " + " in that order when the
    days differ, and "saved summaries" for a stored value it does not know (never
    copied into the image). A demo workspace always says "demo data". The adoption
    chart names its source the same way, from the figures' demo flag. The image
    exports of Trends, Compliance Posture, Protect, Security Posture, Updates,
    Patch and Extension Attributes use the same names.
*   Save image for slide and Copy description (D8) sit under each chart in
    the Present window. The save panel opens on the Present window, which is
    on the shared screen, starting in the user's Desktop folder; its default
    file name is `ExportNaming.sanitize` of the chart title and the as-of
    date, never a workspace name or path.

### 8. Tests and evidence

*   `PresentSnapshot` tests: for each `PresentKind`, mobile-only and mixed
    Jamf Pro, both demo kinds, and a one-summary workspace, `make` gives the
    expected fields (a workspace with no summary never reaches `make`; the
    controller tests cover it); unreported tile figures show "--"; every
    left-out part has a wording and a detail. A fixture test seeds summaries
    (with `collectedByHost`, `provenance` and `serverCredentialExpiries`), an
    inventory summary and a School snapshot with serials, device names, host
    names, a tenant URL and token IDs, and checks that none appears in the
    summaries handed to the private store or in any `String` the snapshot
    holds. A field test reads `Mirror(reflecting:)` of a `DailySummary` and
    fails on any stored property not in its reviewed kept-or-cleared list.
    `OverviewChangesCard.navigation(for:)` is nil for every row of every
    snapshot, demo included. The demo adoption bars are majors 15, 14, 13
    and 12.
*   `PresentController` tests (with a fake `MainWindowRegistry` and a stubbed
    summary check): no summary gives `.nothingToPresent` and
    `windowsCovered` false; `open` sets `windowsCovered` before
    `miniaturizeAll`; `presentWindowClosed` keeps `windowsCovered`;
    `stopPresenting` clears it; a metric or range change leaves
    `WorkspaceStore.trendStore.currentRange` and `UserDefaults` unchanged;
    a profile or demo change ends the session with no main window open.
*   `PresentCoverContainer` test: hosted in an `NSHostingView` in an
    off-screen window with a probe `.task` attached as `ContentView`
    attaches the launch task, covering and uncovering twice runs the probe
    once.
*   `ChartRenderer` tests: each note builder puts the as-of line first and
    keeps the definition-change note; `asOf: nil` gives today's notes. A
    `ReportEngine` test checks that the OS adoption chart's notes carry the
    inventory file's date. `SlideImage` tests: inside
    `Localization.$isPseudo.withValue(true)` (pseudo-localization marks
    every translated string) no marked string reaches a `SlideChart` string,
    the notes or the description; the same holds for the Trends tab's PNG
    export titles.
*   Visual evidence (review checklist class 20): `PreviewSnapshotTests`
    renders `PresentView` from demo snapshots, each step, in demo and School
    demo, dark, at 960 pt and at 1,440 pt, with `JRC_RENDER_PREVIEWS=1` and
    `JRC_PREVIEW_OUT=<folder>`. Group 2's no-visible-change claim is checked
    with the English renders of `LocalizationLayoutTests`, which draw every
    tab, before and after.

## Alternatives Considered

### Alternative A: Named views (saved Overview arrangements per audience)

*   **Pros**: one click to switch arrangements per audience.
*   **Cons**: needs storage, migration of the current layout keys and stable
    identifiers; does nothing for device data or slide images.
*   **Reason for Rejection**: Deferred by author: presenters today keep one
    arrangement; named views wait until a presenter asks.

### Alternative B: Role-named built-in views

*   **Pros**: works with no setup.
*   **Cons**: encodes one organization's roles; teams differ.
*   **Reason for Rejection**: Rejected by author: roles differ between
    organizations.

### Alternative C: Device lists in Present or in slide images

*   **Pros**: summary and follow-up in one place.
*   **Cons**: puts identifiers in front of people who shouldn't see them.
*   **Reason for Rejection**: Rejected by author: device hand-off stays with
    Outreach and the generated reports.

### Alternative D: A free-form dashboard builder

*   **Pros**: any organization builds exactly what it shows.
*   **Cons**: a free widget can show a percentage of four devices, or zero
    for data nobody reported.
*   **Reason for Rejection**: Rejected by author: flexibility comes from a
    fixed set of honest pieces.

### Alternative E: Real tabs with presenting gates

*   **Pros**: the audience sees the everyday screens.
*   **Cons**: every screen needs a gate, and a device row added later inside
    an allowed screen leaks unless someone remembers its gate.
*   **Reason for Rejection**: Rejected by author (2026-12-08) for a separate
    window built from a snapshot.

### Alternative F: A separate Present screen inside the main window

*   **Pros**: one window to share.
*   **Cons**: the sidebar, workspace list, banners and shortcuts stay inside
    the shared window, each needing its own gate.
*   **Reason for Rejection**: Rejected by author (2026-12-08) for a separate
    window.

### Alternative G: Present built from views shared with the Overview

*   **Pros**: one set of views; a fix reaches both screens.
*   **Cons**: shared views carry device links and need a read-only switch on
    each; they read the shared `trendStore`, so a range change in Present
    changes the main window; extracting them is a rewrite of the Overview.
*   **Reason for Rejection**: Rejected by author (2026-12-09) for a frozen
    snapshot. One exception is accepted (D10): the Trends hero chart, a
    single view with three live hooks (demo series, Open in Finder, the
    shared store), is drawn from a value model over a private store, with
    `actions: nil` as its one read-only switch,
    because redrawing it would be a second trend chart to keep in step.

### Alternative H: Stepping with ⌘[ and ⌘] plus a help note

*   **Pros**: no code.
*   **Cons**: from the Overview the next tabs reach Devices; ⌘1-⌘9 switch
    workspace; Protect-only's Overview shows serials.
*   **Reason for Rejection**: Rejected in the first design review: every
    path reaches device data.

### Alternative I: A presenting flag checked inside each screen, or each command

*   **Pros**: small change per screen; a refused command can explain itself.
*   **Cons**: a screen, row or command added later has no check unless
    someone remembers it (review checklist class 8), and a test must list
    every command.
*   **Reason for Rejection**: Rejected in design review: the cover and the
    disabled commands close every path at once.

### Alternative J: The in-app `DashboardChartExport` canvas as the slide path

*   **Pros**: already wired to nine screens.
*   **Cons**: can't draw stacked mSCP bands, and dates images by export time.
*   **Reason for Rejection**: Rejected in design review: slide images use the
    workbook's renderer so the two can't drift.

### Alternative K: A third chart renderer

*   **Pros**: could match the screen exactly.
*   **Cons**: one more renderer to keep English and in step.
*   **Reason for Rejection**: Rejected by author: an image may be simpler
    than the screen as long as it says when its data is from.

### Alternative L: Slide images from the latest generated report only

*   **Pros**: button images always match the workbook.
*   **Cons**: may not match what's shown.
*   **Reason for Rejection**: Rejected by author: the button saves what's on
    screen; each image's "As of" line shows the difference.

### Alternative M: Restore the main windows when Present closes

*   **Pros**: no extra step after the meeting.
*   **Cons**: one Esc on a shared display puts live device data or another
    tenant on screen.
*   **Reason for Rejection**: Rejected by author (2026-12-09, D1).

### Alternative N: Step 3 as the slide image

*   **Pros**: no shared view; the screen matches the saved slide exactly.
*   **Cons**: no hover, no facts row, a second look for the same chart.
*   **Reason for Rejection**: Rejected by author (2026-12-09) for a
    read-only copy of the hero chart (D10).

## Risks & Mitigations

| Risk | Mitigation |
|---|---|
| The presenter shares the whole display | Main windows are covered, then minimized, and stay covered after Present closes (D1) |
| A figure added later carries identifiers into Present | Only reviewed snapshot fields reach Present; a fixture test checks no identifier reaches a snapshot string |
| Present freezes the wrong data (another workspace, partly loaded, or real data in demo) | The session loads its own copy for the active profile, or demo sources in demo mode, and shows "Preparing…" until done |
| Figures go stale during a long meeting | Frozen by design (G6), with an "As of" date in the header |
| A workspace switch puts another tenant on screen | Switching and demo mode are disabled while presenting; the session ends on any change as a backstop |
| A slide image is pasted weeks later and looks current | Every image carries "As of YYYY-MM-DD" |
| Step 3 and the Trends tab drift apart | Both draw `TrendsHeroChart` from `TrendsHeroModel`; step 3 differs only by `actions: nil` and its store |
| Workbook images change and break a downstream reader | The as-of line is announced in the CHANGELOG as a Changed bullet |
| Stop presenting resets screen state | Removing `shell` drops each screen's own state (filters, search text, scroll position); the selected tab is `ContentView` state and stays, and Config edits live in `WorkspaceStore`, so nothing unsaved is lost |
| Loading takes long on a large fleet | It runs off the main actor once per Present, the same work the Trends tab does on open |

--------------------------------------------------------------------------------

## Non-Functional Requirements

*   **Privacy.** G2 by construction (Technical Plan §2, §4). Slide images
    are aggregates only. The sharing redactor is unchanged.
*   **Localization.** The Present window follows the GUI language. Slide
    images and copied descriptions are English. New strings are translated
    to all seven languages before merge.
*   **Platform floor.** macOS 15. `Window` scenes and `openWindow` are
    available there; `.restorationBehavior(.disabled)` is macOS 15.0 and
    later. Builds on Swift 6.1, 6.2 and 6.4.
*   **Performance.** One off-main load per Present open, the same work as
    opening the Trends tab.
*   **Rollout.** Every commit group lands with a caller (no unused code). No config
    keys and no stored settings, so nothing to migrate. Output change: the
    "As of" line on workbook chart images, announced in Group 3.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Paths are relative to the repository root. Base: the `development` branch at
`f22b30cb` (2026-12-09), which has the Overview split (`OverviewView+*.swift`)
and the Trends split (`TrendsView+*.swift`). Line numbers below are from that
commit. Paths under `app/Sources/JamfReports/` are shortened to start at the
folder below it (`Views/…`, `Models/…`).

### Dependencies

None outside this plan. The English path for the in-app chart export
(`Views/DashboardChartExport.swift:124-137`) and the per-platform mobile
figures (`Models/MobileSummary.swift:38`) are on the base.

### Commit groups and order

The five groups below land as commits on `development`; no pull request is
opened for any of them. Each group is one or more themed commits and builds
and passes its tests on its own. Groups 1, 2 and 3 are independent of each
other. Group 4 needs all three. Group 5 needs Group 4.

### Group 1: "Not shown here" on the ordinary Overview

#### 1. `Models/OverviewLayout.swift` (Modify)

*   **Proposed Changes**: add `case hiddenByLayout` to `OverviewAvailability`
    (:109); `isShown` is false and `reason` returns "Your layout turns it
    off." Add `struct PlannedSection: Equatable, Sendable { let section:
    OverviewSection; let availability: OverviewAvailability }` and a pure
    `OverviewLayout.plan(layout:composition:hasJamfPro:demoMode:aiSupported:)
    -> [PlannedSection]`. It walks `layout.order`: a section in
    `layout.hidden` is `.hiddenByLayout`; otherwise
    `availability(in:hasJamfPro:)` (:88), then the two rules now in
    `renderedSections`. AI Fleet Insight is not in the list at all when
    `aiSupported` is false (`ModelAvailability.platformSupported`), the rule
    Customize uses (`Views/OverviewCustomizeSheet.swift:91-96`), and is
    `.leftOut("Not shown in demo mode.")` in demo mode. Workspace Status is
    `.leftOut("Not shown in demo mode.")` in demo mode.

#### 2. `Views/OverviewView+Layout.swift` (Modify)

*   **Proposed Changes**: `renderedSections` (:8-20) becomes the `.shown`
    entries of `OverviewLayout.plan`. A new `notShownLines: [String]` gives
    one line per other entry: `L("\(title): \(reason)")`, so the reason's own
    period ends the line ("Mobile Devices: No mobile devices in the latest
    daily summary.").

#### 3. `Views/OverviewView.swift` (Modify)

*   **Proposed Changes**: below the `ForEach(sectionRows…)` (:202-204), when
    `notShownLines` is not empty, a "Not shown here" caption and the lines
    (caption font, tertiary text). A layout change: verified at
    `PageScaffold.minSupportedWidth` with `PreviewSnapshotTests.render(_:
    name:width:)` at the Overview's full height (the `LocalizationLayoutTests`
    pages stop at 900 pt, above these lines), commit body marked
    `DRAFT — needs visual verification`.

#### 4. `app/Tests/JamfReportsTests/OverviewLayoutTests.swift` (Modify)

*   **Proposed Changes**: for each composition, with and without Jamf Pro,
    in and out of demo mode, and with `aiSupported` true and false: every
    section appears once, shown or with a reason, except AI Fleet Insight
    when `aiSupported` is false; hidden sections report `.hiddenByLayout`.

#### 5. `app/Localization/Localizable.xcstrings`, `CHANGELOG.md` (Modify)

*   **Proposed Changes**: the new strings in all seven languages; an Added
    bullet ("The Overview says which sections it leaves out, and why").

### Group 2: Score-card figures, offered metrics and the hero chart as a view

No visible change in this group.

#### 1. `Models/ScoreCardFigures.swift` (Create)

*   **Proposed Changes**: `struct ScoreCardFigure: Equatable { metric; title;
    valueText; subText: String?; deltaText: String?; trend; isDanger: Bool;
    sparkline: [Double]; sparkDomain: ClosedRange<Double>?; labelLineLimit:
    Int? }` and `ScoreCardFigures.make(metric:points:demoValues:comparable:
    labels:format:staleRule:) -> ScoreCardFigure`, with `points` from
    `TrendStore.currentPoints(metric:)` (empty in demo), `demoValues` from
    `DemoData.trends(for:)` (nil live) and `comparable` from
    `TrendStore.latestValuesComparable(metric:)` (`Services/TrendStore.swift:
    549-551`; true in demo). The body is today's `scoreCard(for:)` arithmetic
    (`Views/OverviewView+Sections.swift:173-262`: value "--" when unreported,
    `deltaText` nil with fewer than two values, "Not comparable", "Not
    reported by this profile", the stale label, "vs \<day\>",
    `scoreCardLabelLineLimit`), `scoreCardComparable` (:151), and the statics
    `tileTrend` (:275) and `tileIsDanger` (:290), which move here as
    `ScoreCardFigures.trend(…)` and `ScoreCardFigures.isDanger(…)`. `title`
    is `metric.displayLabel(labels)`. `ScoreCardFigures.devicesCaption(
    computers:mobile:)` takes the caption from `managedDevicesTile` (:91-115),
    which then calls it. An `extension StatTile { init(figure:caption:) }`
    in the same file is the one drawing path for a figure (label, value, sub
    text or caption, delta, trend, sparkline, `fillsHeight`, label line
    limit, spark domain); the Overview adds its `.help` and drill-down
    action as today.

#### 2. `Models/Models.swift` (Modify)

*   **Proposed Changes**: `struct MetricLabelInputs: Equatable, Sendable {
    benchmarkLabel; edrAgentName; complianceIsProxy; staleDays }` and
    `TrendSeries.Metric.displayLabel(_ inputs: MetricLabelInputs)`, which
    calls the existing `displayLabel(benchmarkLabel:…)` (:1314).

#### 3. `Views/OverviewView+Sections.swift`, `Views/OverviewView+Detail.swift` (Modify)

*   **Proposed Changes**: `scoreCard(for:)` draws `StatTile(figure:)` from
    `ScoreCardFigures.make`; `managedDevicesTile` calls
    `ScoreCardFigures.devicesCaption`; `statRow` (:124) calls
    `ScoreCardFigures.isDanger`; `metricDetailTitle` (`+Detail.swift:417`)
    builds a `MetricLabelInputs`. The statics are removed, not forwarded.

#### 4. `app/Tests/JamfReportsTests/AccessibilitySweepTests.swift` (Modify)

*   **Proposed Changes**: the calls at :195-222 move to
    `ScoreCardFigures.isDanger` and `ScoreCardFigures.trend`.

#### 5. `Models/TrendMetricOffer.swift` (Create), `Views/TrendsView+Header.swift` (Modify)

*   **Proposed Changes**: `TrendMetricOffer.offered(candidates:demoMode:
    isSchool:storeOffers:hasMSCPBandHistory:hasPoints:) -> [TrendSeries.
    Metric]`, the filter in `TrendsView.availableMetrics`
    (`TrendsView+Header.swift:79-101`) moved verbatim, its view reads turned
    into parameters (`storeOffers` and `hasPoints` are closures over the
    store or the demo series). `availableMetrics` calls it.

#### 6. `Views/TrendsHeroModel.swift` (Create)

*   **Proposed Changes**: `struct TrendsHeroModel` holds every value the hero
    chart, the PNG export and the comparison chart read, computed once:
    `metric`, `range`, `label`, `points`, `definitionChanges`, `domain`,
    `yDomain`, `percentTicks`, `alertLevels`, `shadesAlerts`, `statsRun`,
    `currentValue`, `currentValueText`, `delta`, `takeawayText`, `facts`,
    `highlights`, `definitionCaption`, `change`, `changeText`,
    `rangeBadgeText`, `legendVisibility`, `bandScale`, `bandSeries`,
    `percentFormat`, and `nearestPoint(to:)`. `TrendsHeroModel.make(store:
    metric:range:story:labels:alertLevels:demoProfile:percentFormat:)`: with
    `demoProfile` set it reads `TrendDemoSeries` for that profile
    (`Views/TrendsSupport.swift:22-25, 90-93`), otherwise the store. The code
    moves from `TrendsView.swift` (`trendPoints` :29, `takeawayText` :94,
    `definitionChanges` :121, `chartDomain` :125, `chartYDomain` :167,
    `percentTicks` :178, `nearestPoint` :250, `currentValue`, `displayVal`
    and `delta` :258-288, `heroChange` :416, `heroChangeText` :420,
    `rangeBadgeText` :433), `TrendsView+HeroChart.swift` (the run at :93,
    `shadesAlerts` at :168), `TrendsView+Charts.swift`
    (`storyHighlights` :7, `storyFacts` :47, `scoreDefinitionCaption` :89,
    `heroLegendVisibility` :116) and `TrendsView+Comparison.swift`
    (`mscpBandChartScale` :348). Those properties are removed from the
    view, not forwarded.

#### 7. `Views/TrendsHeroChart.swift` (Create)

*   **Proposed Changes**: `struct TrendsHeroChart: View` with
    `model: TrendsHeroModel`, `selection: Binding<Date?>` and
    `actions: TrendsHeroActions?`; the body is `heroChart(selection:)`
    (`TrendsView+HeroChart.swift:62-~300`). `TrendsHeroActions` holds the two
    live controls: `openSummariesFolder: () -> Void` with its demo-mode help
    (:300-304), and the baseline names, selected name and select closure
    `mscpBaselinePicker` uses (`TrendsView+Comparison.swift:76-82`). With
    `actions: nil` neither control is drawn. `highlightMarks`
    (`+Charts.swift:18`) moves into it; `trendXAxisMarks` (`+Charts.swift:
    279`) and `verdictColor` (`TrendsView.swift:424`), which the tab also
    calls, become `static` on `TrendsHeroChart`. The view reads no
    `WorkspaceStore` and no `TrendStore`; its only environment reads are the
    system's (contrast).

#### 8. `Views/TrendsView.swift`, `TrendsView+HeroChart.swift`, `TrendsView+Charts.swift`, `TrendsView+Comparison.swift`, `TrendsView+Archive.swift` (Modify)

*   **Proposed Changes**: `TrendsView` gains `var heroModel:
    TrendsHeroModel` (from `trendStore`, `workspaceStore.alertLevels`
    filtered to the metric (:44-46), and `demoProfile` set to
    `workspaceStore.profile` in demo) and draws `HeroSelectionHost(resetOn:
    range) { TrendsHeroChart(model: heroModel, selection: $0, actions: …) }`
    (:469). Every other reader of the moved properties reads `heroModel`:
    the header (`+Header.swift:30, 129-133`), the archive and PNG export
    (`+Archive.swift:15, 45-63, 139-156`), the charts (`+Charts.swift:160,
    175, 199-218`) and the comparison (`+Comparison.swift:322, 331-332`).
    The export's `exportTitles` (`+Archive.swift:166-183`) builds its own
    `TrendsHeroModel.make` inside its `Localization.english` scope, so its
    title and subtitle stay English. The AI insight card
    (`+HeroChart.swift:316-326`) stays in the tab.

#### 9. Tests (Create): `ScoreCardFiguresTests.swift`, `TrendMetricOfferTests.swift`, `TrendsHeroModelTests.swift`

*   **Proposed Changes**: each pins today's output before the move, run
    again after it: score-card figures for every metric on a fixture store
    and on demo values; the offered metrics for live, demo, School and
    mobile-only inputs; the hero model's points, domain, takeaway and
    definition changes for a fixture store and for the demo profile and the
    School demo profile; under `Localization.$isPseudo.withValue(true)` the
    export titles carry no marked string. The no-visible-change claim is
    checked with the
    English renders `LocalizationLayoutTests` writes for every tab, before
    and after.

### Group 3: "As of" line in `ChartRenderer`

#### 1. `Engine/ChartRenderer.swift` (Modify)

*   **Proposed Changes**: `lineChart` (:41), `stackedAreaChart` (:57),
    `barChart` (:72) and `donutChart` (:102) take `asOf: Date? = nil`. Four
    internal note builders, each called by its draw function so the text
    has one source: `lineNotes(series:footnote:asOf:calendar:)` (today
    :127-142), `stackedNotes(footnote:first:last:asOf:calendar:)` (:297-308),
    `barNotes(footnote:asOf:)` (:345) and `donutFooter(_:asOf:)` (:392).
    Each puts `asOfLine(_:)` ("As of yyyy-MM-dd", POSIX locale) first, then
    what is there today in today's order. `nil` gives today's text.

#### 2. `Engine/ReportEngine.swift` (Modify)

*   **Proposed Changes**:
    *   `loadLatestSnapshot(kind:dataDir:maxCacheAgeHours:now:) -> (data:
        Data, date: Date?)` reads one URL from `latestSnapshotURL` and dates
        it with `FileManager.snapshotDate(of:)`
        (`Services/FileSystemHelpers.swift:162-174`);
        `loadLatestSnapshotData` (:5738) returns its `data`, so other
        callers are unchanged.
    *   `osAdoptionBarData(summaries:)` (:1559) returns `asOf: Date?` too:
        the inventory file's date, or in the fallback branch (:1568-1575)
        the newest summary's `parsedDate`. The bar chart (:1537) passes it.
    *   The line charts at :1466, :1500 and :1521 pass the `parsedDate` of
        the newest summary the chart draws; the band trend (:1639) its
        newest band point's date.
    *   Where `ea-results` is read for the mSCP donuts (:1433), the read
        switches to `loadLatestSnapshot` and keeps the date;
        `renderMSCPCharts` (:1582-1592) gains `asOf: Date?` and passes it to
        each donut (:1610).
    *   `parsedDate == .distantPast` gives `nil`, never "As of 0001-01-01".

#### 3. `Engine/CoreDashboard.swift`, `Services/FleetWorkbookEmitter.swift` (Modify)

*   **Proposed Changes**: patch velocity (`CoreDashboard.swift:576-600`)
    passes its newest point's date. The fleet calls (`FleetWorkbookEmitter.
    swift:88, :138, :189, :216, :263`) are unchanged; a one-line comment at
    the first says fleet charts mix workspaces and stay undated by design.

#### 4. `app/Tests/JamfReportsTests/Engine/ChartRendererTests.swift` (Modify), `app/Tests/JamfReportsTests/Engine/ReportEngineChartDateTests.swift` (Create)

*   **Proposed Changes**: each note builder: as-of line first, the
    definition-change note kept, `nil` gives today's text, `.distantPast`
    gives no line. `ReportEngineChartDateTests` generates from a fixture data
    folder with a dated `inventory-summary` and checks the OS adoption
    chart's notes carry that date, and the fallback's carry the newest
    summary's.

#### 5. `CHANGELOG.md`, `docs/architecture/config-reference.md` (Modify)

*   **Proposed Changes**: a Changed bullet ("Workbook chart images say when
    their data is from"); the `charts` section notes the line.

### Group 4: Present window, controller and snapshot

#### 1. `Services/SummaryJSONParser.swift` (Modify)

*   **Proposed Changes**: `collectedByHost` (:169) and `provenance` (:126)
    become `private(set) var`, like `serverCredentialExpiries` (:212). In
    the same file (the setters are private to it),
    `DailySummary.forPresenting() -> DailySummary` returns a copy with
    `collectedByHost` and `provenance` nil and `serverCredentialExpiries`
    re-keyed to `credential-1…n` in key order, entries unchanged (Technical
    Plan §2). Nothing in the trend or Overview code reads either cleared
    field.

#### 2. `Models/OverviewChanges.swift` (Modify)

*   **Proposed Changes**: a stored `var linksRemoved = false` and `func
    withoutLinks() -> OverviewChanges`, which returns a copy with it set. A
    plain defaulted `var` keeps the synthesized initializer its three callers
    use (`OverviewChanges.swift:58`, `DemoData+Summaries.swift:311`,
    `FleetChangeSurfaceTests.swift:130-140`). `computerRows` (:84-92) and `patchRows` (:110-119) pass
    `filter: nil`, and `benchmarkRow` (:138-148) `opens: nil`, when it is
    set. Nothing else changes for the Overview.

#### 3. `Services/TrendStore.swift` (Modify)

*   **Proposed Changes**: `nonisolated static func hasDailySummary(profile:)
    -> Bool`, true when the folder `readSummaries(profile:)` (:237-246)
    resolves (`WorkspacePaths.summariesDir(for:)`, else
    `fallbackSummariesDir(for:)`) lists at least one `summary_*.json`, the
    files `readLatestSnapshotMTime` (:255) also looks at, without decoding
    any.

#### 4. `Services/WorkspaceStore.swift` (Modify)

*   **Proposed Changes**: `isOffered(_:in: EnvironmentComposition)` holds
    today's `isOffered(_:)` body (:308-321) with the composition as a
    parameter; `isOffered(_:)` calls it with `environmentComposition`, so the
    Overview is unchanged. Present passes the composition of its own load,
    because the shared store behind `environmentComposition` may not be
    loaded on a School or Protect-only workspace.

#### 5. `Models/PresentSnapshot.swift` (Create)

*   **Proposed Changes**: the types in Technical Plan §2: `PresentSnapshot`,
    `PresentKind`, `DeviceCounts`, `PresentTile { figure: ScoreCardFigure;
    caption: String? }`, `AdoptionFigures { bars; hasFeed; asOf }`,
    `SchoolTileValues` (with `make(snapshot:staleDays:now:)`), `LeftOut`.
    Two inputs:
    *   `PresentLoad` (the off-main read): `trendSnapshot: TrendSnapshot`
        (`Services/TrendStore.swift:79-85`), its `summaries` replaced by the
        output of `resolvingAgentCoverage`, `resolvingMobile` and
        `forPresenting()`; `inventoryRows: [InventorySummaryRow]?`,
        `inventoryDate: Date?`, `sofaRows: [SOFAFeedService.OSFamilyRow]`,
        `school: SchoolFleetService.Snapshot?`.
    *   `PresentSettings` (read on the main actor at open): `layout`,
        `products`, `selectedScoreCards` (the saved selection),
        `scoreCardOffered` (`WorkspaceStore.isOffered(_:in:)`, called on the
        main actor when `make` runs), `labels`
        (without `complianceIsProxy`, which comes from the private store),
        `story`, `staleRule`, `schoolStaleDays`, `percentFormat`,
        `aiSupported`, `alertLevels` (`WorkspaceStore.alertLevels`, empty in
        demo), `openingRange` (`TrendRange(rawValue:)` of the `defaultTrendRange`
        default the Trends tab opens on, `TrendsView.swift:10, 476-478`, a
        value a configuration profile forces read the same way; `.w4`
        otherwise),
        `metricCandidates` (`WorkspaceStore.availableMetrics`), `demoProfile:
        String?`, `now`.

    `PresentSnapshot.make(load: PresentLoad?, store: TrendStore, settings:
    PresentSettings)`; `load` is nil in demo mode, where every source is the
    demo one in §2. It decides the kind and composition, builds the step-1
    parts, captions and left-out entries exactly as Technical Plan §5 and
    its tables say (with `OverviewLayout.plan` from Group 1 for Jamf Pro),
    the Protect caption in the HTML report's Protect order
    (`Engine/HtmlReport+Sections.swift:635-637`) with the words
    `severityValue(_:)` gives (`Models/ManagementDetail.swift:38`), and
    `changes` through `withoutLinks()`.

#### 6. `Services/PresentController.swift` (Create)

*   **Proposed Changes**: `PresentController`, `PresentSession` (`state`:
    `.checking`, `.nothingToPresent`, `.preparing` or `.ready`; `step`,
    `metric`, `range`, `settings`, and `heroModel` built from the private
    store and settings), `MainWindowRegistry` protocol (`register(_:)`,
    `miniaturizeAll()`) with `AppKitWindowRegistry` holding weak
    `NSWindow`s, a `summaryCheck: (String) async -> Bool` seam (default
    `TrendStore.hasDailySummary` off the main actor) for tests, and the
    methods in Technical Plan §3: `open(workspace:)`,
    `presentWindowClosed()`, `stopPresenting()`, `end(reason:)`, and the
    `withObservationTracking` loop on `profile` and `demoMode`. The load
    runs in `Task.detached` inside `AppLogger.signpost("PresentLoad")`
    (`App/AppLogger.swift:26`).

#### 7. `Views/PresentView.swift`, `Views/PresentView+Steps.swift` (Create)

*   **Proposed Changes**: the header ("Presenting", "As of \<date\>",
    "Demo" in demo mode, the one-line status note); "Nothing to present
    yet…" for `.nothingToPresent`; `PresentStandStep` (the Devices tile,
    score cards and tiles through `StatTile(figure:caption:)`, the adoption
    image, School tiles through `SchoolDeviceTiles` with `opens: nil`),
    `PresentChangesStep` (`OverviewChangesCard`), `PresentTrendStep`
    (`HeroSelectionHost` and `TrendsHeroChart(model:selection:actions:
    nil)`, metric and range pickers); the "Not shown here" lines; Next,
    Back, arrow keys, Esc, VoiceOver actions; "Preparing…"; `onDisappear`
    calls `presentWindowClosed()`.

#### 8. `Views/SchoolDevicesView.swift`, `Views/SchoolOverviewView.swift` (Modify)

*   **Proposed Changes**: `SchoolDeviceTiles` (`SchoolDevicesView.swift:
    251-257`) takes `SchoolTileValues` in place of the snapshot; its two
    callers, the Devices screen and the School Overview
    (`SchoolOverviewView.swift:38-41`), build it with
    `SchoolTileValues.make`. No visible change.

#### 9. `Services/SlideImage.swift` (Create)

*   **Proposed Changes**: `SlideChart` with its `.adoption` case,
    `SlideImage.chart(from: AdoptionFigures)` (inside `Localization.english`,
    with `OSAdoptionChart.footnote(_:hasFeed:)`) and `SlideImage.render(_:)
    -> Data?` (Technical Plan §7). Step 1 draws the adoption image from it;
    Group 5 adds the trend case.

#### 10. `Views/PresentCoverView.swift` (Create), `App/ContentView.swift` (Modify)

*   **Proposed Changes**: `PresentCoverView` is the placeholder and "Stop
    presenting". `PresentCoverContainer<Content: View>(covered: Bool,
    content: () -> Content)` draws `content` or `PresentCoverView`. In
    `ContentView.root`'s non-onboarding branch it wraps `shell`, and the
    launch `.task` (:214-250), the six receivers (:163, :166, :179, :206,
    :210, :253) and `.onChange(of: environmentProducts)` (:203) move from
    `shell` onto it (Technical Plan §4). `.sheet(item:)` (:176),
    `.onGeometryChange` (:158), the toolbar and the titles stay on `shell`.
    The window registers itself through a small `NSViewRepresentable`.

#### 11. `App/PresentMenuButton.swift` (Create)

*   **Proposed Changes**: `PresentMenuButton(controller:workspace:)`,
    modelled on `AcknowledgementsMenuButton`
    (`App/AcknowledgementsView.swift:7`): calls `controller.open(workspace:)`
    and then `openWindow(id: "present")`. Enabled when
    `!workspace.profiles.isEmpty || workspace.demoMode` (Technical Plan §3).
    No keyboard shortcut, so `AppShortcut` and
    `AccessibilityModesTests` are untouched.

#### 12. `App/JamfReportsApp.swift` (Modify)

*   **Proposed Changes**: `@State var presentController =
    PresentController()`; `.environment(presentController)` on the
    `WindowGroup` content (:22); `Window("Present", id: "present")` after the
    Acknowledgements window (:101) with `PresentView`, dark, minimum
    960 × 640, `.restorationBehavior(.disabled)`, `.commandsRemoved()`;
    `PresentMenuButton` in a new `CommandGroup(after: .sidebar)`.
    `.disabled(presentController.windowsCovered)` on the Cycle Sidebar,
    Previous and Next Tab, and Switch to Profile buttons (:46-47, :54-58,
    :66-72), Refresh and Find (:77-81), and the demo-mode Button (:85-88),
    not on its `CommandGroup`, which also holds Check for Updates and
    Acknowledgements.

#### 13. Tests (Create): `PresentSnapshotTests.swift`, `PresentControllerTests.swift`, `PresentCoverContainerTests.swift`; `FleetChangeSurfaceTests.swift`, `PreviewSnapshotTests.swift` (Modify)

*   **Proposed Changes**: Technical Plan §8. `FleetChangeSurfaceTests`,
    where `OverviewChanges` is tested today, adds `withoutLinks()` on a
    fixture with every kind of row.

#### 14. `app/Localization/Localizable.xcstrings`, `CHANGELOG.md`, `README.md`, `docs/architecture/app-architecture.md` (Modify)

*   **Proposed Changes**: strings in all seven languages; an Added bullet; a
    README paragraph on presenting; an architecture entry for the snapshot
    rule, `forPresenting()` and its field test, and the cover.

### Group 5: Save image for slide

#### 1. `Services/SlideImage.swift` (Modify)

*   **Proposed Changes**: the `.trend(TrendSlide)` case and
    `SlideImage.chart(from: PresentSession)`, which rebuilds the hero model
    from the session's private store, settings, metric and range inside
    `Localization.english`, so the title, takeaway and definition-change
    reason are English; `SlideImage.notes(for:) ->
    [String]` (through Group 3's note builders) and `SlideImage.describe(_:)
    -> String` (D8: title, takeaway, as-of line); `SlideImage.fileName(_:)`
    is `ExportNaming.sanitize` (`Services/ExportNaming.swift:121`) of the
    title and the as-of date.

#### 2. `Views/PresentView+Steps.swift` (Modify)

*   **Proposed Changes**: Save image for slide (`NSSavePanel` as a sheet on
    the Present window, `directoryURL` the user's Desktop, the default file
    name) and Copy description (`NSPasteboard`) under each chart, both
    disabled when `render` gives nil.

#### 3. `app/Tests/JamfReportsTests/SlideImageTests.swift` (Create)

*   **Proposed Changes**: the as-of line and definition-change note on a
    stale fixture with a rule change in range; inside
    `Localization.$isPseudo.withValue(true)`, no marked string in the
    `SlideChart`, the notes or the description; `nil` on empty input; the
    file name holds no workspace name or path.

#### 4. `app/Localization/Localizable.xcstrings`, `CHANGELOG.md` (Modify)

*   **Proposed Changes**: strings; an Added bullet.

### Verification Plan

*   **Compilation/Build**: `cd app && swift build --build-tests` on the host
    (Swift 6.4), and on Swift 6.1 and 6.2, CI's two older jobs.
*   **Unit Tests**: the full `swift test` at the tip of each group through
    the project's `tip-test` skill.
*   **Localization**: `app/scripts/sync-strings.zsh --prune-stale`,
    `LocalizationCatalogTests`, and
    `JRC_L10N_LAYOUT=1 JRC_PREVIEW_OUT=<folder> swift test --filter
    LocalizationLayoutTests`.
*   **Class sweep**: the project's `class-sweep` skill with
    `--changed development` on each group, answering each hit with
    `docs/superpowers/review-checklist.md`.
*   **Report output**: the project's `verify` skill (the included CLI on the
    committed fixtures) after Group 3.
*   **Visual**: `JRC_RENDER_PREVIEWS=1 JRC_PREVIEW_OUT=<folder> swift test
    --filter PreviewSnapshotTests` for the renders in Technical Plan §8; the
    maintainer's visual pass before the release candidate.

--------------------------------------------------------------------------------

*Drafted with EGM*
