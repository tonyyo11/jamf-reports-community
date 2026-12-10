# Overview morning checks (2.13)

*   **Author:** Tony Young
*   **Status:** Approved 2026-12-09
*   **Date:** 2026-12-09

## Overview

Jamf Reports is a macOS app that reports on Apple devices managed by Jamf Pro or Jamf School,
with optional Jamf Protect and Jamf Security Cloud data. A background item collects data on a
schedule and the app keeps one *daily summary* file per collected day.

An admin who opens the app in the morning asks three things: is it still collecting, what
changed, and is anything wrong. Today the answers are spread over several banners and two
screens, and a Jamf School or Jamf Protect-only workspace gets only part of them.

This design puts two new pieces at the top of the Overview for every kind of workspace: a
*collecting line* and an *issues block*. It extends the existing "what changed" section to
mobile devices and Jamf School, and adds one switch for the small trend lines on cards.

It moves, renames and hides no screen, and leaves these saved values exactly as they are: hidden
screens, the Overview layout, the score-card selection, and every screen identifier. Merging
screens and regrouping the sidebar is a later 3.0 design.

## Terms

| Term | Meaning |
|---|---|
| Overview | The first screen. It is one of three views: the Jamf Pro Overview, the Jamf School Overview, or, for a workspace with Jamf Protect and no device-management server, the Jamf Protect page. |
| Fleet Overview | A separate screen for the active workspace with platform sections and an issues card. |
| Fixed area | The top of the Jamf Pro Overview, above the sections the user can reorder and hide. |
| Score card | A tile on the Overview showing one figure, its change and a small trend line. |
| Trends button | A button on the Trends screen that picks the charted figure; it also carries a small line. |
| Alert rule | A rule in `config.yaml` (`alerts.rules`): a figure, `below`, `above` or `drops_more_than`, and a number. Today it only drives webhook alerts and level lines on Trends. |
| Level rule | An alert rule that is `below` or `above`. |
| Stale | A device with no contact for longer than the workspace's stale setting (30 days unless changed). |
| Present | The app's presenting mode, which shows Overview content as steps for a meeting. |
| Peer | Another Mac using the same shared workspace folder. |
| Demo mode | The app running on built-in sample data. |
| Release test | The check in the last Goal. |

## The Problem

*   **"Is it still collecting?"** has no single answer. The Jamf Pro Overview can stack a
    stale-data banner, a schedule-health banner, a peer banner and a summary-date chip. An
    app-wide strip and a sidebar label repeat parts of it. None states when data was last
    collected and when the next run is due. The Jamf School Overview has none of them.
*   **"What changed?"** is answered by a "Since last collect" section that covers Macs on a Jamf
    Pro workspace only. Mobile devices, on a mixed fleet or a Jamf School workspace, get nothing.
*   **"Is anything wrong?"** is answered on a different screen. Fleet Overview's issues card
    applies four thresholds fixed in code to the newest daily summary. It cannot say how long a
    problem has existed. Two of its rules (any stale Mac at all, and a blended "stability" score
    below 70) fire on most fleets and say little. It is switched off for Jamf School and has no
    mobile or Jamf Protect rule.
*   **The thresholds disagree.** An admin who set "FileVault below 95" as an alert rule still
    sees Fleet Overview judge FileVault at 90.
*   **Trend lines.** Every score card draws a small line. The owner finds the page busy with
    them; other admins use them to spot slow drift. Cards have no switch.

## Goals

*   The Overview answers all three questions for a Jamf Pro workspace (Macs, mobile, or both)
    and a Jamf School workspace. A Jamf Protect-only workspace gets the collecting line and the
    issues block.
*   Each issue shows how long it has been over its level, computed from kept daily summaries.
    Nothing new is stored.
*   The block says "nothing over its level" only when every figure it watches was measured on
    the day it judges. A figure it could not judge has its own row. A figure the workspace has
    never collected is named as not watched.
*   Where an admin has written a level rule for a figure the block watches, the block uses the
    admin's level. Fleet Overview's four fixed thresholds are deleted.
*   The collecting line states when data was last collected, the day the figures are from, and
    when the next run is due, and still carries every fact and action of the banners it replaces
    (the table in section 4 is the check).
*   "What changed" shows mobile figures on a Jamf Pro workspace with mobile devices and on a Jamf
    School workspace. Check: with two daily summaries that both carry mobile figures, the section
    shows a row per figure naming both days.
*   One switch turns the small lines on score cards and Trends buttons off. It is on by default,
    so nobody sees a change on the Overview or Trends on update. Present's tiles stop drawing
    lines, by the owner's decision.
*   **Release test.** On a 2.12 install with hidden screens, a custom Overview layout and a
    score-card selection: each of those saved values reads and writes back unchanged; every 2.12
    screen identifier still resolves; no hidden screen's content reappears on another screen
    except as stated under Risks; every 2.12 screen is still in the sidebar under its name.

## Non-Goals

*   Merging, renaming or regrouping screens (3.0).
*   A configurable comparison period for score cards. See Alternative I.
*   Showing `drops_more_than` rules or credential expiry in the issues block. The block shows
    level rules on the figures in section 1. The docs say so.
*   New `config.yaml` keys or alert figure names.
*   "What changed" for Macs on a Jamf School workspace (the School summary records no Mac change
    counts) and for Jamf Protect.
*   A default rule for Jamf Security Cloud figures.
*   Any change to Present other than: its tiles never draw a trend line, and its "what changed"
    step keeps showing Macs only.
*   Changes to the HTML report, workbook, PDF, CSV, command-line output or webhook messages.
*   Unifying the HTML report's "Needs attention" list or the mobile findings with these rules.
    After this design three rule sets remain: alert rules (webhooks, Trends levels, the block),
    the HTML list, and mobile findings.

## Open Questions

None. Layout questions are settled in the owner's visual pass.

## Critical User Journeys (CUJs)

### CUJ 1: Daily admin, Jamf Pro, Macs and iPads

*   **Given** a workspace collected overnight, with patch compliance at 76% on the last three
    measured days and 84% before that.
*   **When** the admin opens the app.
*   **Then** the first line reads "Last collect today 06:02 · figures as of Dec 9 · next due at
    or after tomorrow 06:00". Below it the issues block shows "Patch compliance · Macs · 76%
    (level 80%) · since Dec 5 · 3 measured days" with a link to Patch Compliance. The stale-data
    banner, schedule-health banner, peer banner and summary-date chip are gone from the Overview.

### CUJ 2: Occasional reader

*   **Given** an admin who last opened the app nine days ago.
*   **When** they open the Overview.
*   **Then** each issue's "since" date tells them which began after their last visit. They do not
    need to remember earlier figures.

### CUJ 3: Jamf School

*   **Given** a Jamf School workspace where 14 of 120 iPads are stale.
*   **When** the admin opens the Overview.
*   **Then** the collecting line and issues block are at the top. The block shows "Stale devices ·
    iPads · 14 of 120 (11.7%, level 5%) · since <day>". FileVault and patch compliance do not apply to Jamf School and are not
    mentioned. "Jailbroken devices", which Jamf School does not report, is listed once as "Not
    collected in this workspace" and does not block "nothing over its level".
    "What changed" lists the mobile figures against the earlier day.

### CUJ 4: Jamf Protect only

*   **Given** a workspace with a Jamf Protect profile and no Jamf Pro or Jamf School.
*   **When** the admin opens the Overview (the Jamf Protect page).
*   **Then** the collecting line and issues block are above the page's own content, with the
    Jamf Protect rules only. On a workspace that also has Jamf Pro, the same page opened from the
    Jamf Protect sidebar row shows neither.

### CUJ 5: A figure that could not be judged

*   **Given** last night's collect did not return patch data, and patch was measured before.
*   **When** the admin opens the Overview.
*   **Then** the block shows "Patch compliance · not measured on Dec 9 · last measured Dec 8" and
    does not say "nothing over its level".

### CUJ 6: The schedule has stopped

*   **Given** background running was turned off in Login Items three days ago.
*   **When** the admin opens the Overview.
*   **Then** the line leads with the same wording the schedule-health banner uses today, keeps
    "last collect Dec 6 · figures as of Dec 6", and offers Open Automation and Collect now.

### CUJ 7: The admin's own level

*   **Given** `alerts.rules` holds `filevault_pct below 95`, and FileVault is at 93%.
*   **When** the admin opens the Overview, with alerts enabled or not.
*   **Then** the block shows FileVault against 95, not the default 90.

### CUJ 8: Trend lines

*   **Given** any user on update to 2.13.
*   **When** they open the Overview and Trends.
*   **Then** lines draw as before. Turning off "Show trend lines on cards" in Settings removes
    them from score cards and Trends buttons.

### CUJ 9: Upgrade with saved settings

*   **Given** a 2.12 user who hid Fleet Overview and reordered the Overview.
*   **When** they update.
*   **Then** their order and hidden screens are unchanged. The line and block are above their
    sections. Fleet Overview stays hidden.

## Technical Plan (Architecture)

Paths are under `app/Sources/JamfReports/`.

### What exists and is reused

| Piece | Where | Used for |
|---|---|---|
| Alert rules as decoded from config | `AlertsConfig.resolvedRules`, `AlertRule` (`Engine/ConfigDecoder.swift`) | The admin's levels |
| Figure readers | `AlertMetric.value(in:)` (`Services/MetricAlertEvaluator.swift`) | Reading seven of the nine watched figures, and the stale counts when an admin's count rule applies |
| Same-basis checks between two days | `MetricAlertEvaluator.sameBasis` (private today), `DailySummary.staleComparable`, `DailySummary.mobileStaleComparable`, `MobileSummary.osCurrentComparable` | Ending an age run |
| The one reader of a workspace's daily summaries | `TrendStore.readSummaries(profile:)` plus `TrendStore.resolvingMobile` (the mobile backfill) | Full history for age |
| Stale-data state | `CacheSource` (`.neverFetchedLive`, `.stale(at:)`, 36 hours) | Collecting line |
| Cached and missing source counts | `ProvenanceBadge.degradedNote`, made a static function of the sources so a non-view can call it; wording unchanged | Collecting line |
| Schedule health and its wording | `AutomationHealthIssue`, the text built in `Views/OverviewView+Banners.swift` | Collecting line |
| Whether a schedule covers the workspace | `scheduleCovered(hasAgent:policyIsManaged:excluded:)` | Collecting line |
| Peer claim | `SharedWorkspace.readClaim`, the text built in `OverviewView.peerActivityText` | Collecting line |
| "Since last collect" | `Models/OverviewChanges.swift`, `Views/OverviewChangesCard.swift` | Extended to mobile |
| Count wording | `MobileFinding.changeText` | Mobile change rows |
| Hidden-screen rule | `TabVisibility.navigationRefusal` | No link or action to a hidden screen |

`WorkspaceStore.alertLevels` is not reused: it is empty when alerts are off and drops figures
that Trends cannot chart.

### 1. Watched figures and rules

The block watches a fixed set of figures. Each has a built-in level; an admin's level rule on
the matching alert figure replaces it.

| Figure | Group | Needs | Built-in level | Admin rule that replaces it | Link |
|---|---|---|---|---|---|
| FileVault | Macs | Jamf Pro | below 90% | `filevault_pct` | Security Posture |
| Patch compliance | Macs | Jamf Pro | below 80% | `patch_pct` | Patch Compliance |
| Stale Macs | Macs | Jamf Pro or Jamf School | share above 5% | `stale_count` | Offline Outreach (Jamf Pro) |
| Stale devices | Mobile | Jamf Pro or Jamf School | share above 5% | `mobile_stale_count` | Mobile Devices / School Devices |
| On current OS | Mobile | Jamf Pro or Jamf School | below 80% | `mobile_os_current_pct` | Mobile Devices / School Devices |
| Jailbroken devices | Mobile | Jamf Pro or Jamf School | above 0 | `mobile_jailbroken_count` | Mobile Devices / School Devices |
| High-severity open alerts | Jamf Protect | Jamf Protect | above 0 | `protect_high_alert_count` | Jamf Protect |
| Agents disconnected | Jamf Protect | Jamf Protect | above 0 | `protect_disconnected_count` | Jamf Protect |
| Macs with signatures behind | Jamf Protect | Jamf Protect | above 0 | `protect_signatures_behind_count` | Jamf Protect |

*   **Stale share.** Computed in the app, with no new config name. For Macs it is
    `staleCount` over `totalDevices`, the calculation Fleet Overview and the stability score
    already do in two places; both are routed through one function. For mobile it is `stale` over
    the number of devices that report a last-seen date, the set the count is taken from. No field
    holds that number today; it is the total of the summary's `staleAges`, exposed as
    `StaleAgeCounts.total`. A day whose summary has no `staleAges` (written before the app
    recorded it) is not a measured day for the share. A device with no date is not counted
    either way.
*   **Small fleets.** A stale share is crossed only when at least two devices are stale, so one
    stale device in a fleet of twelve is not an issue. One rule; no switch of form by fleet size.
*   **Admin rules.** Only `below` and `above` rules on the alert figures in the table are read.
    They count whether or not `alerts.enabled` is on: that switch governs sending webhooks.
    Replacement is per watched figure: if the admin has one or more level rules on the figure's
    alert name, the built-in level is not used and each of the admin's rules is a row. For the
    two stale figures the admin's rule is a count (`stale_count above 10`), so the row then shows
    the count against that count, and the two-device floor does not apply. If `config.yaml`
    cannot be decoded, the built-in levels are used and the block says "Alert rules could not be
    read; using built-in levels". `drops_more_than` rules and rules on
    other figures are not shown in the block; they keep working for webhooks.
*   **Which rules apply.** A rule applies when the workspace has the product in "Needs" (read
    from the same environment record the Overview route uses) and the figure was measured on at
    least one day in the loaded history. A rule whose product is present but whose figure was
    never measured is listed in one line, "Not collected in this workspace: …", and does not
    affect the all-clear. A figure of the Mobile group is listed only when at least one loaded
    summary has a mobile block, so a workspace that never collected a mobile device does not
    list mobile figures as not collected.
*   **Row names.** The block has its own translated names (the table's first column). The alert
    labels stay English and untouched, because they are part of the webhook dedup key.
*   **One comparison.** "Is this value over this level" is one function, called by the block and
    by the webhook evaluator's existing per-rule check.

### 2. Judging and age

Definitions:

*   **Judged day:** the newest daily summary. The block names it ("as of Dec 9") on every host,
    so an old summary is never presented as today's.
*   **Measured day (for a figure):** a daily summary in which the figure has a value.
*   **Outcome of a rule on a measured day:** crossed or not crossed.

A rule's state on the judged day is one of: crossed, not crossed, or not measured (measured on
an earlier day, absent on the judged day).

For a crossed rule, the age walk goes back through the figure's measured days, newest first:

1.  It stops at the first measured day that is not crossed. The run starts at the next measured
    day after it. The row reads "since <run start> · N measured days", N counting the run's
    measured days including the judged day.
2.  It stops when two neighbouring measured days are not on the same basis (a changed stale
    setting, a changed OS feed basis, a changed patch definition), using the existing checks.
    The row reads "since <run start> · measured differently before".
3.  If it reaches the figure's oldest measured day, the row reads "since at least <that day>".

Days with no summary, and days where the figure has no value, are not in the walk. A level
changed by the admin re-judges past days under today's level; this is accepted and listed under
Risks.

### 3. One loader, four hosts

`WorkspaceStore.loadOverviewHealth() async -> OverviewHealth` does its reading off the main
actor, as `loadFleetOverview` does, and returns one value:

*   the full list from `TrendStore.readSummaries(profile:)` with `resolvingMobile` applied;
*   the issue rows, the not-measured rows and the not-collected list;
*   the judged day, the newest summary file's write time, and the `CacheSource` derived from
    them the way `TrendStore.cacheSource` does (any summary from a live run; 36 hours), so a
    host with no trend store can show the stale-data leads.

In demo mode it reads `DemoData.fleetSummaries(for:)` and uses the built-in levels only, never a
real workspace's config. With no summary at all the block reads "No data collected yet" and the
collecting line offers Collect now.

Each host keeps the value in view state and reloads it when `overviewHealthLoadKey` changes.
The key is today's `fleetOverviewLoadKey` (demo flag and workspace) plus the percent format and
a counter the store raises when a collect, a background run, a Refresh or a config save ends.
Until the first load returns, a host draws neither piece, so "nothing over its level" never
flashes.

```text
ContentView, tab .overview
 ├─ Jamf School   → SchoolOverviewView            ┐ each draws, top of page:
 ├─ Protect-only  → ProtectView(asOverview: true) ├─  CollectingLine
 └─ otherwise     → OverviewView                  ┘   IssuesBlock
FleetOverviewView → IssuesBlock in place of its issues card (no CollectingLine)

all four → WorkspaceStore.loadOverviewHealth() → TrendStore.readSummaries + resolvingMobile
```

**The block draws**, in this order: crossed rows, newest run start first, "since at least" rows
after dated ones, ties in table order; then not-measured rows; then the not-collected line. With
at least one applicable rule and no crossed or not-measured row it reads "Nothing over its
level". With no applicable rule at all (for example a workspace with only Jamf Security Cloud)
it reads "No figure is watched for this workspace" and never the all-clear. Values go through
`PercentFormat`; a share row shows its count and total. A row's link is drawn only when
`TabVisibility.navigationRefusal` allows the screen.

**Fixed-area order on the Jamf Pro Overview**, final: header; workspace-setup banner;
getting-started card; collecting line; heavy-collect prompt (an offer to run the slower, deeper
collect, unchanged); issues block; then the saved sections. The block is not a layout section,
so no saved layout changes and Present does not pick it up.

**Jamf School Overview**, final order: header; getting-started card; collecting line; issues
block; then the page's tiles and sections. Both pieces sit inside the loaded branch.

**Jamf Protect page.** `ProtectView` takes `asOverview` (default false). When true it draws the
line and block above its content in every state except loading; they read summaries and
schedules, not the Jamf Protect snapshot. Its own `CollectNowBanner` and freshness chips stay in
both cases: they are about Jamf Protect sources and offer a narrower collect.

**Fleet Overview.** `fleetProfileIssues` and `FleetProfileIssue` are deleted. The stability and
any-stale-Mac issues go away. Someone who hid Fleet Overview now sees issues on the Overview.

### 4. The collecting line

One line with a lead and up to three trailing facts. The lead is the first that applies:

| # | Lead | Source | Actions |
|---|---|---|---|
| 1 | "Collecting now" | a collect in flight here, or the background lock held | none |
| 2 | "No data collected yet" | `CacheSource.neverFetchedLive` | Collect now |
| 3 | The schedule-health wording used today (background running off; scheduled run overdue; failing or cannot run, with its reason and exit-code text; "+N more"; all-workspace schedules) | `AutomationHealthIssue`, text builder moved out of `OverviewView+Banners.swift` | Open Automation; Collect now |
| 4 | "Data is N days old" | `CacheSource.stale(at:)` | Collect now |
| 5 | "No schedule set" | `scheduleCovered(...)` false | Open Automation |
| 6 | "Collecting on schedule" | none of the above | none |

A schedule fault is never hidden: when lead 1 or 2 applies and schedule health reports an
issue, the issue's wording and Open Automation follow the lead as a second sentence.

Trailing facts, each shown whenever it is known, whatever the lead:

*   "last collect <time>" (the newest summary's write time) and "figures as of <day>".
*   The summary-date chip's own note and tooltip ("sources: N cached, M missing").
*   "next due at or after <time>": the earliest next date over the enabled schedules that schedule
    health already considers for this workspace, computed by the existing next-run function from the
    same calendar entries the expected-fire date uses. Left out when no date can be computed (a managed schedule with no
    calendar entries, or no schedule).
*   The peer text as worded today ("<Mac> is running <operation> in this shared workspace …").

How each replaced piece maps:

| Today, on the Jamf Pro Overview | In the line |
|---|---|
| Stale-data banner: never collected; older than 36 hours; Collect now | Leads 2 and 4, same action |
| Schedule-health banner: every kind, its wording, Open Automation | Lead 3, same wording and action |
| Peer banner | Trailing fact, same text |
| Summary-date chip: date, cached and missing counts, tooltip | Trailing facts |

Kept: the workspace-setup banner, getting-started card and heavy-collect prompt; the app-wide
strip and the sidebar's "Data as of" label, which serve every screen. The strip already repeats
schedule faults on the Overview today; that stays.

*   **Hosts without a trend store.** One shared helper gives each host what the Jamf Pro
    Overview does itself today: it refreshes schedule health on appear and on workspace switch,
    polls the peer text, and takes the host's "Collect now" closure (`runFirstCollect` on the
    store, then a health reload).
*   **Updating.** The peer claim read moves from the Jamf Pro Overview's private state into one
    shared helper each host's task calls once a minute, as today. Schedule health keeps its
    existing triggers (app active, refresh, workspace switch, every 30 minutes). The line's
    relative times are re-derived each minute from values in memory. No new timer calls the full
    schedule-health refresh.
*   **Hidden screens.** An action is drawn only when its screen may be opened.
*   **By workspace kind.** Jamf School records one live source, so the cached and missing counts
    never show there. Protect-only records the kinds that landed.
*   **Demo mode.** Lead 6 with fixed times; no actions; no file read.

### 5. "What changed" for mobile

`OverviewChanges` gains an optional mobile part: the newest daily summary with mobile figures
compared with the newest earlier one that has them. The part names both days. Rows:

| Row | Compared when |
|---|---|
| Managed devices, and per platform where both days carry it (iPhones, iPads, Apple TVs, Vision Pros) | both days have the count |
| Stale devices | `mobileStaleComparable` holds |
| Jailbroken devices | both days have the count |
| On current OS | `osCurrentComparable` holds; worded as a share change ("84% → 81%"), a new string |

Counts are worded by `MobileFinding.changeText`. A row whose figure is absent or not comparable
reads "Not measured" or "Not comparable". Device names are used for counts and OS names for
versions.

*   The change model is built when either a Mac part or a mobile part exists.
*   The layout section is offered on a Jamf Pro workspace with Macs or mobile devices.
*   `SchoolOverviewView` draws the same card.
*   Present removes the mobile part before drawing. If nothing else is left, the result is nil
    and the step is dropped exactly as today. With only a mobile part the model's day is the
    mobile part's newer day.

### 6. Trend lines on cards

One switch, "Show trend lines on cards", in Settings › Data & Charts, on by default. It covers
Overview score cards (including the Devices tile) and Trends buttons.

*   The Trends-button switch this replaces was added after 2.12 shipped and has never been
    released, so there is no stored or deployed value to carry over. Its key is renamed
    `cardTrendLines` to match what it now covers. Pre-release builds lose a stored "off".
*   The key and its default live in one constant read by Settings, Trends and the Overview.
*   `StatTile.init(figure:)` gains a `showsTrendLine` parameter. The Overview passes the setting;
    Present passes false. The figure keeps its series either way, because "has data" tests read it.
*   The managed-preferences page and example profile are updated to the new key and scope.

### What does not change

*   `hiddenTabs`, the Overview layout value, the score-card selection, every `Tab` case, the
    sidebar.
*   The webhook path: its rules, dedup ledger, messages and logging.
*   `config.yaml` keys and alert figure names.
*   Reports and command-line output.

## Risks and Mitigations

| Risk | Mitigation |
|---|---|
| Hidden Fleet Overview's issues now show on the Overview. | Intended: it is Overview content. Stated in the changelog. |
| An admin who parked level rules behind `alerts.enabled: false` sees them applied on screen, and Trends still draws level lines only with alerts on. | Changelog and docs state that level rules set the Overview's levels. Config Doctor's "no rule runs" text is corrected. |
| A changed level, or a changed stale setting, re-judges history, so an age can jump. | A basis change ends the run and says so. The row's tooltip says ages use today's level. |
| Reading every summary on three more screens. | One off-main load per host, reloaded only on the load key; Fleet Overview already does this. |
| A peer can write summaries in a shared workspace. | Unchanged from today: every screen already trusts that folder through the one reader. |
| A peer's Mac name appears on two more screens. | Same text the Jamf Pro Overview shows today. |
| An unreadable summary is skipped by the one reader (logged), which can move the judged day back. | The block and the line both name the judged day. |
| A figure filled from cache counts as measured on that day. | The line's "N cached" fact is shown with every lead. |
| The line shows one lead. | Facts that could be hidden (cache, peer, dates) are trailing facts shown with any lead. |
| No Protect-only demo workspace exists. | The layout test renders `ProtectView(asOverview: true)` on the demo workspace that has Jamf Protect; the live check is on a test server. |
| Rollback to 2.12. | No saved value changes shape. 2.12 ignores `cardTrendLines`. |

## Alternatives Considered

### Alternative A: Regroup the sidebar first

*   **Pros**: The most visible simplification.
*   **Cons**: The proposed grouping depends on merged screens that do not exist yet; it touches
    every saved navigation value and answers none of the three questions.
*   **Reason for Rejection**: Rejected by author: it cannot ship alone. Planned for 3.0.

### Alternative B: Merge Fleet Overview into the Overview now

*   **Pros**: One screen fewer.
*   **Cons**: Hidden screens are a saved setting that can be deployed by profile, which the app
    cannot rewrite. Removing the sidebar row fails the release test.
*   **Reason for Rejection**: Rejected by author: Fleet Overview stays and shares the block.

### Alternative C: Mark issues new, still open or cleared by comparing two days

*   **Pros**: Direct answer to "is this new".
*   **Cons**: An unmeasured day reads as cleared or new; "new" lasts one collect; useless to a
    weekly reader.
*   **Reason for Rejection**: Rejected by author: age from kept summaries replaces it.

### Alternative D: Show every alert rule the admin wrote, of every kind

*   **Pros**: "The admin's rules first" with no exceptions; the Overview and webhooks could not
    disagree.
*   **Cons**: A drop rule is crossed for one day and needs an earlier day chosen by lookback;
    credential expiry has one value per credential judged against the clock; about forty figures
    would each need a translated name, group and link. Three evaluation paths instead of one.
*   **Reason for Rejection**: Rejected by author for 2.13: level rules on nine figures cover the
    morning question. Drop rules and more figures can be added later as rows without changing
    which built-in levels apply, because replacement is already per figure and kind.

### Alternative E: The issues block as a section in the saved Overview layout

*   **Pros**: The user could move or hide it.
*   **Cons**: A new section lands last for anyone with a saved layout, changes that saved value,
    and flows into Present.
*   **Reason for Rejection**: Rejected by author: the fixed area changes nothing saved. Cost: it
    cannot be moved or hidden in 2.13.

### Alternative F: Remove trend lines outright, or off by default

*   **Pros**: A calmer page for a new user.
*   **Cons**: Removing takes drift-at-a-glance from readers who use it. Off for new installs and
    on for existing ones needs a one-time step to tell them apart, with edge cases (a restored
    home folder, a profile-forced value later removed).
*   **Reason for Rejection**: Rejected by author: one switch, on for everyone, changes nothing on
    update and needs no migration. The default can be revisited in 3.0.

### Alternative G: Separate switches for Trends buttons and Overview cards

*   **Pros**: Finer control.
*   **Cons**: Two settings and two managed keys for one preference.
*   **Reason for Rejection**: Rejected by author: nothing released depends on a separate key, so
    one switch costs no one anything.

### Alternative H: New alert figure names for the stale shares, or a count stepped by fleet size

*   **Pros**: Admins could write and alert on a share; or nothing new at all.
*   **Cons**: New names add config surface, exhaustive switches, labels that must not collide in
    the webhook dedup key, and documentation in several places. A stepped count changes level
    when one device is added.
*   **Reason for Rejection**: Rejected by author for 2.13: the share is computed in the app. The
    names can be added later without changing the block.

### Alternative I: A "Compare with" period for score cards (week, month, quarter)

*   **Pros**: A weekly or monthly reader sees change over their own period.
*   **Cons**: None of the three questions needs it; per-issue age already serves the occasional
    reader. It needs full history behind every card, a new empty state on young workspaces, and
    new wording beside four existing comparison phrases.
*   **Reason for Rejection**: Rejected by author for 2.13: additive later, on the loader this
    design adds.

### Alternative J: A stored "last looked" date or a dismissed state per issue

*   **Pros**: Exactly what an occasional reader asks; a dismissed issue stops repeating.
*   **Cons**: New stored state per workspace and Mac; in a shared workspace every peer could
    write it; a dismissed issue drops out of what is handed to someone else.
*   **Reason for Rejection**: Rejected by author for 2.13: age answers it with nothing stored.

### Alternative K: A separate attention-queue screen

*   **Pros**: One list across products.
*   **Cons**: Its most useful columns (owner, time to fix) have no data; it adds a screen.
*   **Reason for Rejection**: Rejected by author for 2.13: the block comes first.

### Alternative L: One exclusive state for the collecting line

*   **Pros**: The shortest possible line.
*   **Cons**: The banners it replaces can show together; an exclusive state hides the cache
    marker, the peer and the dates behind any fault.
*   **Reason for Rejection**: Rejected by author: a lead plus trailing facts keeps them.

--------------------------------------------------------------------------------

## Detailed Implementation

Five commit groups on the local `development` branch, in order. Every new type has a caller in
its group. Each group ends with the full test suite, the Swift 6.1 build,
`app/scripts/sync-strings.zsh --prune-stale` and translation of new strings into the six other
languages, and a changelog entry. Layout changes are marked DRAFT for the owner's visual pass at
the narrowest supported page width.

`S/` is `app/Sources/JamfReports/`, `T/` is `app/Tests/JamfReportsTests/`.

### Group 1: Rules, age, the loader, and the block on Fleet Overview

| File | Change | Why |
|---|---|---|
| `S/Models/IssueRules.swift` (new) | `IssueFigure` (the nine figures: group, needed product, built-in level, matching `AlertMetric`, link `Tab`, translated name); rule resolution from `AlertsConfig.resolvedRules`; the value reader (through `AlertMetric.value(in:)`, or the share function); the two-stale-devices floor; state on the judged day; the age walk; `IssueRow` (key = figure + comparison + level, never translated text); `OverviewHealth` (rows, not-measured rows, not-collected list, judged day, summary write time, summaries). | Sections 1–3. `IssueRow`, not `Issue`, which Swift Testing exports. |
| `S/Models/StaleAgeCounts.swift`, `S/Models/MobileSummary.swift`, `S/Models/Models.swift`, `S/Views/FleetOverviewView.swift` | `StaleAgeCounts.total`; `DailySummary.staleShare` beside `staleComparable`; `MobileSummary.staleShare` in its own file. `FleetOverviewView.stalePercent` is replaced by the first, and the caller of the static stability score passes it in place of its inline division. | One calculator. |
| `S/Services/MetricAlertEvaluator.swift` | Make `sameBasis` internal. Extract the level comparison into one function and call it from the existing per-rule check. No new case, no logging change. | Reuse; one comparison. |
| `S/Services/WorkspaceStore+FleetOverview.swift` | Add `loadOverviewHealth()` (live: `readSummaries` + `resolvingMobile`, rules from config; demo: `DemoData.fleetSummaries(for:)`, built-in levels) and its load key. Delete `FleetWorkspaceOverview.issues` and correct the out-of-date School comment; `isSchool` stays, the platform section reads it. | Section 3. |
| `S/Views/IssuesBlock.swift` (new) | The shared view as in section 3. | Shared by four hosts. |
| `S/Views/FleetOverviewView.swift` | Delete `fleetProfileIssues`, `FleetProfileIssue`; draw `IssuesBlock` from `loadOverviewHealth()`. | Replaces four fixed thresholds. |
| `S/Services/ConfigDoctorService+Values.swift`, `T/ConfigDoctorValueRowsTests.swift` | Reword "Alerts are off unless it is true, so no rule runs" to say no alert is sent and level rules still set the Overview's levels; update the pinned string. | False once level rules set on-screen levels. |
| `S/Models/DemoData+Summaries.swift` | Demo summaries: patch compliance below 80% on the newest three days of the Jamf Pro demo; one mobile figure crossed on several days; one figure absent on the newest day. Existing demo figures are changed only where no built-in level is already crossed for several days; the demo tests the suite then fails are updated in this group. | Demo and layout tests need an aged row and a not-measured row. |
| `config.example.yaml` | In the `alerts` comment: level rules on the listed figures also set the Overview's levels, with alerts on or off. | The file says rules run only after a scheduled run. |
| `docs/wiki/03-App-Dashboards.md`, `04-Configuration-and-Templates.md`, `05b-Automation-Trust.md`, `06-Historical-Trends.md`, `Glossary.md` | Describe the block, which rules it reads and which it ignores. | User docs that describe alert rules or Fleet Overview issues. |
| `docs/architecture/app-architecture.md` | Replace the `fleetProfileIssues` line with an "Issues block" entry. | Architecture reference. |
| `T/IssueRulesTests.swift` (new) | Every function under test is pure over (summaries, rules, products, percent format). Resolution (built-in, admin level replaces, several rules on one figure, drop rule ignored, alerts off still applies, product filter, never measured → not-collected); share with zero total, one stale device, two; each state; age (stops at not crossed, skipped unmeasured day, basis change, oldest measured day, N counts the judged day); row order; all-clear withheld by a not-measured row; keys identical under `JRC_PSEUDO_L10N`; zero summaries; no applicable rule never reads all-clear; undecodable config falls back with its note; admin count rule on a stale figure. | New logic. |
| `T/MetricAlertEvaluatorTests.swift` | Webhook results unchanged after the comparison extraction. | Guard. |
| `T/FleetOverviewFilterTests.swift` | Delete the cases on stability below 70, any stale Mac and `.tab`; port FileVault, patch and nil-summary cases to `IssueRulesTests`. | 19 calls to the deleted function. |
| `T/PercentFormatTests.swift` | Replace the two pinned issue strings with the new row text ("FileVault · Macs · 89.6% (level 90%)"). | Pinned strings. |
| `app/Localization/Localizable.xcstrings`, `CHANGELOG.md` | Strings; a Changed bullet: Fleet Overview issues now follow level rules, show age, and no longer list stability or every stale Mac. | Standing rules. |

### Group 2: The block on the three Overviews

| File | Change | Why |
|---|---|---|
| `S/Views/OverviewView.swift` | Load `OverviewHealth` in the view's task on the load key; draw `IssuesBlock` after the heavy-collect prompt, before the saved sections. | Section 3 order. |
| `S/Views/SchoolOverviewView.swift` | Same load; draw the block first in the page. | School is first-class. |
| `S/Views/ProtectView.swift` | Add `asOverview: Bool = false`; when true, same load and the block above the content in every state except loading. | Protect-only. |
| `S/App/ContentView.swift` | Pass `asOverview: true` on the Protect-only `.overview` route only. | Routing. |
| `T/OverviewIssuesPlacementTests.swift` (new) | A saved 2.12 layout value, `hiddenTabs` value and score-card selection read and write back unchanged; the block is not an `OverviewSection`; Present's snapshot has no issue rows; `ProtectView()` default draws no block; no link for a hidden screen. | The release test and section 3. |
| `T/LocalizationLayoutTests.swift` | Render Jamf School tabs in every language and judge them; add `ProtectView(asOverview: true)` on the demo workspace with Jamf Protect. | Three new School surfaces; no Protect-only demo exists. |
| `docs/wiki/03-App-Dashboards.md`, `08-Jamf-School.md`, `app/Localization/Localizable.xcstrings`, `CHANGELOG.md` | Docs, strings, an Added bullet that also says the block shows on the Overview for someone who hid Fleet Overview. | Standing rules. |

### Group 3: The collecting line

| File | Change | Why |
|---|---|---|
| `S/Models/CollectingStatus.swift` (new) | The six leads and trailing facts, from inputs passed in: collect in flight, lock held, `CacheSource`, `[AutomationHealthIssue]`, schedule covered, `OverviewHealth` (write time, judged day, source counts via `ProvenanceBadge.degradedNote`), next-due date, peer text, `now`, demo flag. The schedule-health wording functions move here from `OverviewView+Banners.swift`, unchanged except that they take `now` instead of reading the clock. `ProvenanceBadge.degradedNote` becomes a static function both callers use. | Section 4; testable with a fixed time. |
| `S/Services/LaunchAgentService.swift` | Make `nextRunDate(from:now:)` internal; in `healthInputs` add `nextFire: Date?` to each input, computed with it from the entries `expectedFire` uses; nil when there are none. | "Next due" for stored and managed schedules, which have no date today. |
| `S/Services/WorkspaceStore+Automation.swift` | Hold `nextScheduledRun: Date?` (the earliest `nextFire` among the inputs `filterHealthInputs` keeps) with the health issues; expose "collect in flight for this workspace" as a read-only Bool; add `SharedWorkspace`-based `peerActivityText(profile:)` moved from `OverviewView` with its demo guard. | Inputs for hosts that have no trend store. |
| `S/Views/CollectingLine.swift` (new) | The view, wrapping at the narrowest width; a shared `.task` helper that refreshes schedule health on appear and workspace switch, polls the peer text once a minute, re-derives relative times, and takes the host's Collect now closure. | Shared by three hosts. |
| `S/Views/OverviewView.swift`, `S/Views/OverviewView+Banners.swift` | Draw the line after the getting-started card. Remove the `StaleDataBanner`, `automationHealthBanner`, peer `InlineBanner` and `ProvenanceBadge` calls, `pollPeerActivity`, the `peerActivity` state, and `automationHealthBanner` itself. | Replaced as mapped in section 4. |
| `S/Views/SchoolOverviewView.swift`, `S/Views/ProtectView.swift` | Draw the line above the block (Protect: when `asOverview`). `CollectNowBanner` and the freshness chips stay. | Every Overview gets it. |
| `S/Theme/StaleDataBanner.swift`, `S/Theme/ProvenanceBadge.swift` | Unchanged; still used by Health Audit, Device Lookup, `CollectNowBanner`, Fleet Overview and Trends. | Not dead code. |
| `T/CollectingStatusTests.swift` (new) | Each lead from fixed inputs; lead order; every trailing fact shown with every lead; next-due omitted when nil; multi-schedule and cannot-run wording equal to today's strings; demo shows lead 6 with no actions; an action is absent for a hidden screen. | New logic; the mapping table. |
| `T/AutomationHealthTests.swift` | Next-due date for a stored schedule, a managed schedule, none; update the comment that names the Overview banner. | New computation. |
| `docs/wiki/03-App-Dashboards.md`, `05-Scheduling-and-Automation.md`, `05b-Automation-Trust.md`, `11-Data-Provenance.md`, `docs/architecture/app-architecture.md` | Describe the line; replace descriptions of the four Overview banners. | Docs match the screen. |
| `app/Localization/Localizable.xcstrings`, `CHANGELOG.md` | Strings; a Changed bullet naming what the line replaces. | Standing rules. |

### Group 4: "What changed" for mobile

| File | Change | Why |
|---|---|---|
| `S/Models/OverviewChanges.swift` | Optional `mobile` part with a default of nil (the demo initialiser keeps compiling): both days and the rows in section 5, using `mobileStaleComparable` and `osCurrentComparable`; `build` returns a value when either part exists; `withoutMobile()`, which returns nil when no other part is left. | Section 5. |
| `S/Models/MobileFinding.swift` | A share-change wording function beside `changeText`. | Counts-only helper today. |
| `S/Models/OverviewLayout.swift` | `availability` offers the section for a fleet with mobile devices and no Macs; update the section summary and `noComparisonYet`, which say Macs. | Mobile-only Jamf Pro fleets. |
| `S/Views/OverviewChangesCard.swift` | Draw the mobile rows under their own two days. | Section 5. |
| `S/Views/SchoolOverviewView.swift` | Build the model from the loaded summaries and draw the card. | School gets "what changed". |
| `S/Models/PresentSnapshotBuilder.swift` | Call `withoutMobile()`; its rule for showing the step is unchanged. | Non-goal: Present shows Macs only. |
| `S/Models/DemoData+Summaries.swift` | A second demo day with differing mobile figures (Jamf Pro and School demos). | Demo and layout tests. |
| `T/FleetChangeSurfaceTests.swift`, `T/OverviewMobileSectionTests.swift`, `T/PresentSnapshotTests.swift` | Mobile part built; absent and not-comparable rows; mobile-only fleet gets the section; Present unchanged on a mixed fleet. | New logic. |
| `docs/wiki/03-App-Dashboards.md`, `08-Jamf-School.md`, `app/Localization/Localizable.xcstrings`, `CHANGELOG.md` | Docs, strings, an Added bullet. | Standing rules. |

### Group 5: Trend lines on cards

| File | Change | Why |
|---|---|---|
| `S/Models/ScoreCardFigures.swift` | `CardTrendLines` constant (key `cardTrendLines`, default true); `StatTile.init(figure:showsTrendLine:)`. | One owner of key and default. |
| `S/Views/OverviewView+Sections.swift` | Read the setting; pass it to score cards and to the Devices tile. | Covers every Overview card. |
| `S/Views/PresentView+Steps.swift` | Pass `showsTrendLine: false`. | Present never draws lines. |
| `S/Views/TrendsView.swift`, `S/Views/SettingsView.swift` | Read the constant; reword the row "Show trend lines on cards" with text naming both places; it stays in Data & Charts and stays disabled when forced. | One switch. |
| `S/Models/OverviewLayout.swift` | Reword the score-card description "each with its trend". | False with the switch off. |
| `application_management/README.md`, `application_management/jamf-reports-example.mobileconfig`, `docs/wiki/14-Managed-Preferences.md` | Rename the key, restate its scope and default, fix the example's "default true" comment. | Managed key docs. |
| `T/ScoreCardFiguresTests.swift`, `T/PresentSnapshotTests.swift` | Tile has no series when off; has it when on; Present never. | New parameter. |
| `app/Localization/Localizable.xcstrings`, `CHANGELOG.md` | Strings; fold into the existing Unreleased bullet for the Trends switch. | Standing rules. |

### After the five groups

*   The owner's visual pass on every DRAFT layout change.
*   A beta build for one outside admin on their own Jamf Pro, asked: did the line tell you what
    you needed about collecting; was any issue row wrong or missing; what did you look for on the
    Overview and not find.

## Non-Functional Requirements

*   **Privacy:** no new data leaves the Mac.
*   **Performance:** the health load runs off the main actor. The line's minute update reads one
    small shared file (as today) and values in memory.
*   **Compatibility:** macOS 15 floor, Swift 6.1 build, no new dependency.
