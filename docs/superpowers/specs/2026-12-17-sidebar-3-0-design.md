# Sidebar regroup: five groups, hosts with parts, one drawing rule for a part

*   **Status:** Draft 2026-12-17. Every decision below is a recommendation for the owner; nothing
    is decided until he says so. Two decisions (1 and 5) need him before any code. Revised
    2026-12-17 after the design, readiness, code-detail and zoom-out reviews (see Review
    resolution at the end).
*   **Author:** session draft, for the owner's review.
*   **Date:** 2026-12-17.
*   **Target:** 3.0.
*   **Brief:** the sidebar brief (first draft 2026-12-13, its own persona panel) and the redesign
    brief of 2026-12-09 ("simplify an interface I find busy; fewer, calmer groups").
*   **Builds on:** the Security screens design (`docs/superpowers/specs/2026-12-13-security-screens-design.md`):
    the host mechanism (`Tab.host`, `Tab.parts`, `Tab.defaultPart`, `Tab.landing`,
    `Tab.afterVisibilityChange`, `PartHostView`), built at the tip this spec was written against.
    It settles how a part is drawn, which the sidebar brief lists as its decision 2 and that
    design defers (its Decisions 1 and 10 cover only Security).
*   **Base:** the tip, commit 25322185.
*   **Evidence tags:** every claim about code, tests and counts is **read** (the tip checked out and
    read, nothing built, run or rendered). Nothing here is **proven**. Symbols are cited, not
    line numbers; the two maps this was drafted from disagreed by a few lines.

--------------------------------------------------------------------------------

## Overview

The sidebar lists 23 rows in 7 groups for a Jamf Pro workspace with every product (26 rows in
7 groups in 2.12.0). The groups are named by kind of thing, and one question ("what needs me today?") is
spread across REPORTS, FLEET and POSTURE. This design:

1.  Regroups the sidebar into **five groups**: TODAY, SECURITY, OPERATIONS, REPORTS, CONFIGURATION,
    **20 rows** for the fullest workspace.
2.  Turns three more destinations into hosts with parts, the way Security already is: Compliance
    (Compliance Posture, Compliance Benchmarks), Patch & OS Updates (Patch Compliance, OS
    Updates) and Report History (Generated, Run History). Every part keeps its `Tab` case, its
    stored identifier and its own hidden bit. Fleet stays its own row (Decision 1).
3.  Draws a part as a **segmented control at the top of the page**, the look Security already
    uses as a placeholder, now a decision (Decision 2).
4.  Keeps every saved value, every `.navigateToTab` poster and every 2.12 screen working: no
    `Tab` raw value is removed or renamed.

No screen's content changes. The workbook, HTML report, CSV, command-line output and webhook
cards do not change.

## Terms

| Term | Meaning |
|---|---|
| Row | One sidebar entry. A host is a row; a part is not. |
| Host | A `Tab` case that is a sidebar row standing for several part cases. It is never the selected tab and never holds a hidden bit. |
| Part | A `Tab` case shown inside a host's page. It keeps its own hidden bit. |
| Group | A heading with rows under it. |
| Tip | The development tip this spec was written against. |

## The Problem

*   **Seven groups, one of them one row.** At the tip SYSTEM holds one row, AUTOMATION and FLEET
    two each. An admin who opens the app once a day uses four or five rows and scans past the rest
    (brief).
*   **Names by kind, not by question.** Generated sits under REPORTS beside screens that are not
    reports; Run History is a second answer to "what did the app do"; Compliance Posture and
    Compliance Benchmarks are two rows for one subject; Patch Compliance and OS Updates likewise.
*   **The host mechanism has one user and a placeholder.** Security shows how a merged row works,
    but the switcher's look, the hidden-part rule and Settings' listing were each decided for
    one host (security spec, Decisions 1 and 10; the look is a placeholder there).
*   **The Settings list assumes one host.** `toggleableGroups` emits one extra group per host,
    named by the host's label, ahead of the group that held it, and a heading can equal that
    label (Japanese "セキュリティ" is both the translation of the heading SECURITY and of the row
    Security). The sidebar itself keys groups by label (`ForEach(visibleGroups, id: \.label)`)
    and rows by `Tab` id, so only the group key is at risk there.

## Goals

*   Five groups, 20 rows at most, in a fixed order that no workspace changes.
*   Each merged destination is one row; each of its parts is reachable from the page and from a
    link.
*   Every stored value reads and writes back unchanged: `hiddenTabs` (stored and managed), the
    values posted on `.navigateToTab`, the 2.12 raw values.
*   A hidden part stays hidden; Settings › Sidebar Visibility keeps one switch per part.
*   A Jamf School workspace, a Protect-only environment and a Security Cloud mix each get a
    sidebar with no empty group and no group of one row that has a longer name than its row.
*   Keyboard: Cmd-[ and Cmd-] step row to row as today; the switcher's segments are buttons and
    Tab-navigable.
*   Every label (group, row, segment) fits in all seven languages.

## Non-Goals

*   No change to any page's content. A part is today's screen with a switcher above it.
*   No rename or removal of a `Tab` raw value, and no new setting or flag.
*   No collapsing groups, no titlebar platform scope, no saved views (brief, decided).
*   The brand block's text ("Jamf Reports · v…") belongs to the 3.0 rename; flagged, not
    designed here.
*   A School OS Updates part (iPadOS versions by school): no screen exists; flagged.
*   A fixed shortcut for Devices, launch-on-Devices, and keys for stepping between parts
    (Decision 7): flagged, not built.
*   Folding Customize into Settings or Config: the panel was split (one of six); not done.

## Decisions

Each carries a recommendation; the owner decides.

### Decision 1: what happens to Fleet (needs the owner)

Two lines in the decision log look like they disagree. 2026-12-09 (the redesign split): "3.0 =
merges as parts, sidebar regroup, Fleet Overview retires". 2026-12-10, later, the owner's
acceptance: "sidebar Overview / Fleet (composition cards, replaces Fleet Overview) / Devices".
The second line says what retired Fleet Overview: the screen named Fleet replaced it, and Fleet
is a sidebar row beside Overview. The sidebar brief lists "Fleet stays its own screen" as decided
from the device-work design. The tip has Fleet as its own row, under that name.

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Fleet is a part of an Overview host | New host case `.overviewHost` (label "Overview"); parts `.overview`, `.fleet` | A host case; a switcher on the screen every admin opens first; a `header` slot on four more views (`OverviewView`, `SchoolOverviewView`, `ProtectView` as overview, `FleetView`), none built on `PageScaffold`; `PartHostView` copies `TabPage`'s three-way Overview branch; the row "Overview" does nothing while Fleet is open (`landing` keeps the current part of a host) and the window title reads "Overview" on Fleet | A user clicking the home row stays where they are |
| B. Fleet stays a row under TODAY | No change | 20 rows instead of 19 (School 9, not 8) | None found: it matches the 2026-12-10 line, and the 2026-12-09 "retires" is already done |
| C. Fleet's cards move onto the Overview page | Content change | Overview gets longer | Breaks the non-goal and the release test (a 2.12 screen unreachable; a hidden `fleet` value has nothing to hide) |

Recommendation: **B**. It does what the newest owner line says, touches no Overview view, keeps
`.overview` the initial tab, the `landing` fallback and the link target without a host around it,
and costs one row. The 2026-12-09 line needs a decision-log note that "Fleet Overview retires"
was met by 2.13's Fleet screen. If the owner wants A, the plan's A notes are in Step 1.

### Decision 2: how a part is drawn

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Segmented control at the top of the page | `PartHostView` and `SegmentedControl` (built) | A header slot on each part view | A host with more parts than fit at 640 pt (the widest has three); `SegmentedControl` scrolls rather than clipping when too wide, so the width test must define "fits" as "does not scroll" |
| B. Sub-rows under the host | Indented rows in the sidebar | Nine more rows: 29 instead of 20 (hosts plus every part), undoing goal 1 | Compact mode (64 pt, icons only, no headings) has nowhere to put them; the 142.5 pt label budget loses the indent; Cmd-[ and Cmd-] would step through every sub-row |
| C. Native tabs in the toolbar | `TabView` or toolbar picker | New chrome | Duplicates the segmented control with a second visual language |

Recommendation: **A**, and the control stops being a placeholder. The panel favoured it (three
of six, none against); it works in compact mode because the sidebar never shows a part; and it
keeps one row per destination. Draw it where Security's parts draw it today, in the page's own
header slot, which the security spec calls a placeholder.

A smaller route exists: `PageScaffold` could draw a header handed down from `PartHostView`
through the environment, one edit instead of six view parameters. It is not taken because
`PageScaffold` is shared by every page, so the change would reach screens that are not parts;
Step 1 checks first whether the six views all use it and takes the environment route if they do.

### Decision 3: the five groups and their order

TODAY (Overview, Fleet, Devices, Trends, Health Audit), SECURITY (Security, Compliance),
OPERATIONS (Patch & OS Updates, DDM Blueprints, Policies & Profiles, Extension Attributes, Groups &
Searches, Offline Outreach), REPORTS (Report History, Automation), CONFIGURATION (Config,
Customize, Data Sources, Backups, Settings). By question, as four of six panelists chose.

*   OPERATIONS, REPORTS and CONFIGURATION keep their present headings and translations. TODAY and
    SECURITY are new keys; FLEET, POSTURE, AUTOMATION and SYSTEM are retired. German
    "SICHERHEITSSTATUS" (POSTURE) was the longest heading; the longest left is Italian
    "CONFIGURAZIONE" (read from the catalog).
*   Settings joins CONFIGURATION: a group of one row (SYSTEM) is the oddity the brief names.
*   The order is the same in every workspace: a row is absent when its product is absent and
    never moves or changes group (panel gap, rule).
*   Devices is third, in every workspace that has it. In 2.12 and at the tip it is sixth. This
    changes Cmd-] muscle memory; see Decision 7.
*   TODAY holds Trends (history) and leaves out Security and Patch, so the name should be checked
    by the owner against its contents; a neutral name (Overview) would collide with the row.
    Provisional until the width test runs.

### Decision 4: Compliance, Patch & OS Updates, Report History

*   Compliance: one host, two parts (labels in the switcher "Posture" and "Benchmarks", full
    names everywhere else, and the spoken label of each segment is the part's full label, since
    Security also has a "Posture" segment). The panel split (Solo and Security two rows; MSP and
    Manager one). One row is the recommendation because both names stay reachable and visible as
    segments; where the Platform API is absent Benchmarks is unavailable and the row has one part.
*   Patch & OS Updates: one host, two parts (decided in the sidebar brief).
*   Report History: one host, two parts, Generated and Run History (Solo, School, Security and
    Manager favoured one row). Automation stays its own row beside it: it configures, the
    others report. The host label "Report History" differs from the group's name REPORTS only by
    choice; Decision 8 does not rely on it. Provisional until the width test runs.
*   Compliance Benchmarks, Extension Attributes and DDM Blueprints keep their own screens (brief).
    Offline Outreach keeps its row (device-work design) and sits in OPERATIONS. Health Audit sits in
    TODAY.

### Decision 5: the row and title of a host with one visible part (needs the owner)

A hidden part, or a missing product, can leave a host with one part. Security's decided rule:
the row shows while any part shows; no switcher at one part; the window title is the host's
label. So a Protect-only environment has a row "Security" and a page that is today's Jamf
Protect screen.

| Option | Cost | When it fails |
|---|---|---|
| A. Host label always | Predictable layout; the page title names the part ("Jamf Protect") | The 2.12 name "Jamf Protect" is not on the sidebar for a Protect-only user; the release test says every 2.12 screen is reachable "under its name" |
| B. The lone part's own label | The 2.12 name stays | The row's name changes when a product is added or a part hidden, so the sidebar moves between workspaces |

Recommendation: **A**, as decided for Security, with the release notes saying where each row
went. This is the call that reads against the release test, so it is the owner's.

### Decision 6: Settings > Sidebar Visibility

Today a host adds a group named for itself before the group that held it. Recommendation: **one
group per sidebar group, parts as plain rows in place**. A host has no switch; its available,
non-core parts are listed as ordinary rows inside the host's sidebar group under their own full
labels ("Compliance Posture", "Patch Compliance", "OS Updates", "Generated", "Run History",
"Jamf Protect"), next to the group's other rows. No caption, no indent, no lone-part rule: the
part labels already name themselves. Part switches keep writing the same hidden bits. The core
filter (`!isCoreTab`) applies to parts as well as plain rows, so a core part never gets a
no-op switch. This corrects the security spec's "under the host's label" listing for the class;
the correction is logged beside the original in the decision log.

### Decision 7: keyboard

*   Cmd-[ and Cmd-] step through rows (`sidebarOrder` holds rows: hosts and plain tabs), as for
    Security today. A host is one stop.
*   No new part keys. Security shipped without them (security spec, Testing), the switcher's
    segments are buttons reachable by keyboard, and Option-Command keys would fail
    `AccessibilityModesTests.testEveryShortcutUsesCommandAloneSoItCannotShadowATypedCharacter`
    (and are awkward where `[` already needs Option, as on German layouts). Revisit when an admin
    asks.
*   Cmd-1 to Cmd-9 switch workspaces; no Devices shortcut is proposed. Devices being third means
    Cmd-] from Overview reaches it in two presses, in every workspace that has it.
*   Cmd-[ on an open device page still closes the page first (`previousTabStep`).
*   Launch on Devices with search focused (the help-desk gap) is flagged, not built.

Recommendation: accept the order change (Devices from sixth to third).

### Decision 8: group ids

Give `NavGroup` a stable id (an enum, not the translated label) and use it in the sidebar's and
Settings' `ForEach`. Identity rests on ids only: group ids are unique, and `Tab` ids already
are. No label-uniqueness test: a heading SECURITY over a row "Security" is accepted, and
Japanese shows the same string in both places by nature of the language. Headings are not
renamed to dodge a collision.

### Decision 9: groups that hold one row

Draw the heading anyway (Protect-only: SECURITY holds Security). Hiding it would move rows between
workspaces. Recommendation: draw.

### Decision 10: migration and collapsing

No collapsing groups (Manager, MSP, Help desk against). No in-app migration notice: it needs new
stored state and a view for a one-time line; the release notes and a "where things moved" table
in the wiki carry it. The panel allowed "one dismissible line at most", so this is a choice to
revisit, not a rule.

## Design

### Host cases

Three new `Tab` cases, as `.security` was: `.compliance`, `.patchUpdates`, `.reportHistory`.
Every merged destination's existing cases stay as parts. `Tab.parts` becomes a switch over the
four hosts:

| Host | Parts, in switcher order | Segment labels | Row symbol |
|---|---|---|---|
| `.security` | `.securityPosture`, `.protectDashboard`, `.securityCloud` | Posture, Jamf Protect, Jamf Security Cloud (as built) | `checkmark.shield` (as built; its first part uses `lock.shield`) |
| `.compliance` | `.compliancePosture`, `.complianceBenchmarks` | Posture, Benchmarks | its own, not `checkmark.shield` (Step 1 picks one) |
| `.patchUpdates` | `.patch`, `.updates` | Patch, OS Updates | its own |
| `.reportHistory` | `.reports`, `.runs` | Generated, Run History | its own |

Every host gets its own symbol: `.compliancePosture` and `.security` both use `checkmark.shield`
today, and compact mode shows icons only. A test asserts the visible rows' symbols are unique.

Part labels (`Tab.label`) stay the full names, because `navigationRefusal` and Settings use them.
`Tab.host` stays the reverse lookup. Everything else the Security work built applies unchanged
and is read, not rewritten: `TabVisibility.isAvailable` and `isVisible` derive a host from its
parts, `init` strips a hidden bit from a host or core tab, `toggle` refuses a host,
`defaultPart` takes the first visible part, `landing` keeps the current part of the same host,
`afterVisibilityChange` moves a hidden part to its host's default part, and `nextVisibleTab` and
`previousVisibleTab` position by `host`. (`defaultPart`'s Security Cloud preference needs no
change: `visible` is already limited to the host's own parts, so it only fires for Security.)

`afterVisibilityChange` runs only when the environment's products change (`ContentView`), not
when `hiddenTabs` changes, so a managed push that hides the open part leaves it on screen until
the next navigation. That is today's behaviour for every tab; with four hosts it is more
visible. Flagged: it needs its own `.onChange(of: hiddenTabsRaw)` and a look at the sibling
writes below.

### Groups

`NavGroup` gains `id` (stable enum: today, security, operations, reports, configuration).
`Tab.navGroups`, in `sidebarOrder`:

1.  TODAY: `.overview`, `.fleet`, `.devices`, `.trends`, `.audit`
2.  SECURITY: `.security`, `.compliance`
3.  OPERATIONS: `.patchUpdates`, `.ddmBlueprints`, `.policyProfile`, `.extensionAttributes`,
    `.groupInventory`, `.outreach`
4.  REPORTS: `.reportHistory`, `.schedules`
5.  CONFIGURATION: `.config`, `.customize`, `.sources`, `.backups`, `.settings`

`.onboarding` stays unlisted. A group with no visible row is not drawn (as `Sidebar.visibleGroups`
does today).

### Before and after

Counts are rows and groups, read from `navGroups` and `limited(to:)` at the tip and the 2.12.0
tag. "Proposed" is this design. Parts are in brackets.

**Jamf Pro workspace, every product (Platform API, Protect, Security Cloud)**

| | 2.12.0 (26 rows, 7 groups) | Tip (23 rows, 7 groups) | Proposed (20 rows, 5 groups) |
|---|---|---|---|
| 1 | REPORTS: Overview, Fleet Overview, Trends, Health Audit, Generated | REPORTS: Overview, Fleet, Trends, Health Audit, Generated | TODAY: Overview, Fleet, Devices, Trends, Health Audit |
| 2 | FLEET: Computers, Mobile Devices, Device Lookup, Jamf Protect, Groups & Searches | FLEET: Devices, Groups & Searches | SECURITY: Security [Posture, Jamf Protect, Jamf Security Cloud], Compliance [Posture, Benchmarks] |
| 3 | POSTURE: Security Posture, Compliance Posture, Compliance Benchmarks, Offline Outreach | POSTURE: Security [3 parts], Compliance Posture, Compliance Benchmarks, Offline Outreach | OPERATIONS: Patch & OS Updates [Patch, OS Updates], DDM Blueprints, Policies & Profiles, Extension Attributes, Groups & Searches, Offline Outreach |
| 4 | OPERATIONS: Patch Compliance, OS Updates, DDM Blueprints, Policies & Profiles, Extension Attributes | OPERATIONS: the same five | REPORTS: Report History [Generated, Run History], Automation |
| 5 | AUTOMATION: Automation, Run History | AUTOMATION: Automation, Run History | CONFIGURATION: Config, Customize, Data Sources, Backups, Settings |
| 6 | CONFIGURATION: Config, Customize, Data Sources, Backups | CONFIGURATION: the same four | |
| 7 | SYSTEM: Settings | SYSTEM: Settings | |

Screens reachable (rows plus parts): 26 in 2.12.0 (26 rows, no parts), 25 at the tip (23 rows
plus Jamf Protect and Jamf Security Cloud inside Security; Computers, Mobile Devices and Device
Lookup merged into Devices, Security Cloud added), 25 proposed (20 rows plus five parts: Jamf
Protect, Jamf Security Cloud, Compliance Benchmarks, OS Updates, Run History).

**Every 2.12.0 sidebar identifier and where it lands.** The compatibility test (Testing) copies
its literal list from this table, and the release notes' "where things moved" table comes from
it. `Tab.resolving` is the path for a posted or stored name; `Tab(rawValue:)` alone is nil for
the three retired names.

| 2.12.0 raw value | 3.0 |
|---|---|
| `overview`, `fleet`, `trends`, `audit`, `devices` | row of the same name (`fleet` was labelled Fleet Overview) |
| `deviceLookup`, `mobileFleet`, `schoolDevices` | Devices (`resolving`, since the tip) |
| `reports` | Report History, part Generated |
| `runs` | Report History, part Run History |
| `schedules` | Automation row |
| `securityPosture`, `protectDashboard` | Security, parts Posture and Jamf Protect |
| `compliancePosture`, `complianceBenchmarks` | Compliance, parts Posture and Benchmarks |
| `patch`, `updates` | Patch & OS Updates, parts Patch and OS Updates |
| `ddmBlueprints`, `policyProfile`, `extensionAttributes`, `groupInventory`, `outreach` | row of the same name |
| `config`, `customize`, `sources`, `backups`, `settings` | row of the same name |
| `onboarding` | unlisted, as now |

**Jamf School workspace** (`Tab.schoolTabs`, plus Protect and Security Cloud when present)

| | 2.12.0 (9 rows, 5 groups) | Tip (10 rows, 5 groups) | Proposed (9 rows, 3 groups) |
|---|---|---|---|
| Groups | REPORTS: Overview, Trends, Generated; FLEET: Devices; AUTOMATION: Automation, Run History; CONFIGURATION: Config, Data Sources; SYSTEM: Settings | REPORTS: Overview, Fleet, Trends, Generated; FLEET: Devices; AUTOMATION: Automation, Run History; CONFIGURATION: Config, Data Sources; SYSTEM: Settings | TODAY: Overview, Fleet, Devices, Trends; REPORTS: Report History [Generated, Run History], Automation; CONFIGURATION: Config, Data Sources, Settings |
| With Protect | adds Jamf Protect (FLEET), Backups | adds Security, Backups | adds SECURITY: Security [Jamf Protect]; Backups in CONFIGURATION: 11 rows, 4 groups |

**Protect-only environment** (Overview is the Protect overview; no Devices, Fleet or Jamf Pro rows)

| | 2.12.0 (9 rows, 5 groups) | Tip (9 rows, 5 groups) | Proposed (8 rows, 4 groups) |
|---|---|---|---|
| Groups | REPORTS: Overview, Trends, Generated; FLEET: Jamf Protect; AUTOMATION: 2; CONFIGURATION: Config, Data Sources; SYSTEM: Settings | REPORTS: Overview, Trends, Generated; POSTURE: Security [Jamf Protect]; AUTOMATION: 2; CONFIGURATION: 2; SYSTEM: 1 | TODAY: Overview, Trends; SECURITY: Security [Jamf Protect]; REPORTS: Report History [Generated, Run History], Automation; CONFIGURATION: Config, Data Sources, Settings |
| With Security Cloud | Security Cloud had no screen | Security gains a part | Security shows two segments (Jamf Protect, Jamf Security Cloud) |

In a Protect-only workspace the rows Overview (the Protect overview) and Security [Jamf Protect]
open the same screen (`ProtectView`); the security spec accepted that. Flagged as a "fewer
screens" candidate, not touched here.

**Security Cloud with Jamf Pro and no Protect or Platform:** Security [Posture, Jamf Security
Cloud] and Compliance [Posture] (one part: no switcher). The layout is the full Pro table: a host
row stays while one part is available.

**Demo mode.** The demo has four workspaces (read from the demo environment table): one with
Jamf Pro, the Platform API, Protect and Security Cloud; one Jamf School; one Jamf Pro alone; one
Jamf Pro with Protect. The first reads as the full Pro table above (20 rows, 5 groups); Jamf
School reads as the School table; Jamf Pro alone and Jamf Pro with Protect also show 20 rows,
with Security holding fewer parts and Compliance holding one part (no Platform API). There is no
demo Protect-only workspace, so the Protect-only column is shown by a test over
`TabVisibility.limited(to:)` and a preview that injects the visibility, not by the demo (see
Demo).

### The page of a host

`PartHostView` becomes the generic host page: it shows the selected part, draws the segmented
control above it when two or more parts are visible, and nothing extra when one is. Three
points are specified because the Security-only version hides them:

*   **Identity.** `ContentView` routes the four hosts and their parts to `PartHostView` through
    one `case` arm, and SwiftUI keeps a view's identity and `@State` across a tab change inside
    one arm: `coverage`, `coverageSource` and the two `.task(id:)` keys would carry from one host
    to the next, so opening Security after Compliance would not reload its store. The routing
    adds `.id(tab.host)`, and both task keys include the host. A test opens Security after
    another host and asserts the store load starts.
*   **Security-only work** (the coverage row, loading the device store, the notice line) runs
    under a check that the host is `.security`; it is not rewritten. Other hosts' parts load
    their own data as they do today.
*   **The header slot.** Each of the six part views (`CompliancePostureView`,
    `ComplianceBenchmarksView`, `PatchView`, `UpdatesView`, `ReportsView`, `RunsView`) takes
    `partHeader: AnyView? = nil` and draws it first in its content, as the three Security parts
    take theirs (`ProtectView` already does). The name is not `header`, which `ReportsView`,
    `RunsView` and others already use for a view property; `ReportsView` and
    `ComplianceBenchmarksView` have explicit initializers that take it too. The window title is
    `tab.host.label`; the kicker stays per part. Step 1 first checks whether all six draw
    inside `PageScaffold`; if so the environment route in Decision 2 replaces the six
    parameters.

Two generic-host details stay as they are: a part's own breadcrumb (Generated's) stays, and the
window title of a host with one visible part is the host's label (Decision 5).

### The sidebar

Highlight stays `activeTab.host == item`. A host row's accessibility hint lists its visible
parts ("Security, 3 sections"; singular and plural are two whole strings, checklist class 17).
Compact mode is unchanged (icons, tooltips, no headings).

**Badges.** `Sidebar.badge(for:)` gives the Generated count to `.reports`, which stops being a
row. The `.reportHistory` row carries it instead (the count of its first part), in the demo and
live branches alike; `Trends` and `Automation` are unchanged. `LocalizationSidebarWidthTests.badgedTabs`
gains `.reportHistory` so the longest label is measured with its badge, and the row's
accessibility label keeps the count. No other host carries a badge.

### Saved values

*   `hiddenTabs`: nothing renamed, nothing retired. A stored `patch` hides Patch Compliance and
    leaves OS Updates; a stored host value (never written by the app, but one an MDM admin could
    write from the sidebar names they see) is dropped by `TabVisibility.init`, as `security` is
    today. That stays: only part names hide anything, and the managed-preference docs say so with
    the part names per host (Step 4).
*   `.navigateToTab` and `Tab.resolving`: every raw value still resolves; a post of a host raw value
    lands on that host's default part through `landing`. The three Devices aliases keep resolving.
*   The selected tab is not persisted anywhere, so nothing needs migrating (read: the selected tab
    is `@State` in `ContentView`; the only stored navigation value is `hiddenTabs`).
*   Managed `hiddenTabs` (forced preference) keeps its meaning part by part.

## School

A School workspace gets the same five groups with the empty ones dropped, not a grouping of its
own: the panel's rule is that a row never moves or changes group between workspaces, and the
result is already calm (three groups, nine rows). SECURITY appears only with Protect or
Security Cloud, with one or two parts. OPERATIONS never appears (none of its screens read School
data). A School OS Updates part has no screen to host and is flagged. School data reaching each
part is unchanged, and the part views this design touches (Report History's two) already adapt
to School. The School and Protect-only Overviews are not touched.

## Demo

*   Every part and host must render in demo mode from the demo data that already exists; this
    design adds no demo content, because it adds no screen content.
*   The sidebar's footer in demo mode shows a fixed "Synced" line; unchanged.
*   Verification (Testing, Plan step 5): render the previews, run the app in demo mode in a
    Tart VM (the CI-parity images) and look at each demo workspace at the minimum width, in two
    languages.
*   A Protect-only demo workspace would help the owner see that layout; it is a demo-data change
    and is flagged, not built.

## Localization

*   New keys: the headings TODAY and SECURITY; the host labels "Patch & OS Updates", "Report
    History" and the segment label "Benchmarks" (the key "Compliance" exists); the segment
    labels "Posture", "Patch", "OS Updates", "Generated", "Run History" where a catalog key
    for the short form does not exist; the host accessibility hint (singular and plural).
*   Retired headings (POSTURE, AUTOMATION, SYSTEM, FLEET) are pruned by `sync-strings.zsh
    --prune-stale`. "FLEET" is also Overview's window subtitle (`ContentView`), so it stays;
    Step 1 decides whether to change that subtitle, since it now reads beside a "Fleet" row.
*   Translate every new key to the six languages with the glossary in the same step that adds the
    key, so `LocalizationCatalogTests` stays green between steps; run the `gt-check` skill
    before the RC (reports only).
*   Width: `LocalizationSidebarWidthTests` covers every `Tab.label`, which includes the three new
    host labels. It does not cover group headings or segment labels. Two tests are added in
    Step 1, before views are built around the names: headings at the sidebar's heading font and
    width, and each host's visible segment labels side by side at `PageScaffold.minSupportedWidth`
    without scrolling, in all seven languages, with all parts visible. If a language fails,
    shorten the translation; do not widen the sidebar or shrink the font (decision log,
    2026-11-13).
*   `LocalizationLayoutTests` already renders every tab per language at the minimum width; it
    renders each part through its host.

## Testing

All **open** until run. (Paths are under `app/Tests/JamfReportsTests/`.)

*   `TabVisibilityTests`: one case per host: availability follows parts; a host never holds a
    hidden bit; `toggle` of a host does nothing; every raw value in the 2.12.0 table above goes
    through `Tab.resolving` and lands on a `Tab` whose `host` is in `sidebarOrder` or is
    `.onboarding`; a forced managed `hiddenTabs` value per part hides that part only.
*   `LegacyTabTests`: `Tab.resolving` for every 2.12 name; `navigateToTab` to a hidden or
    unavailable part is refused with today's wording.
*   `KeyboardNavigationTests`: rewritten with Step 1 (it hard-codes `.fleet` second,
    `.compliancePosture` and `.groupInventory` next to Security, and "only Security is a host"):
    the invariant becomes "`sidebarOrder` holds each host once and no part"; Cmd-[ and Cmd-] from
    each part and host.
*   `SidebarVisibilityListTests`: rewritten with Step 3 (it asserts FLEET, POSTURE and a Security
    group ahead of POSTURE): five groups, parts as plain rows in their host's group, no core row,
    no host switch, `testEveryHideableTabHasExactlyOneSwitch` holds.
*   A new `SidebarGroupsTests`: for each of Pro with every product, Pro alone, School, School
    with Protect, Protect-only, Protect with Security Cloud: the visible groups and rows equal
    the tables above; no empty group; group ids unique; the visible rows' symbols unique; the
    `.reportHistory` row carries the Generated count.
*   `PartHostViewTests`: no switcher at one visible part; a segment per visible part; the
    Security header logic unchanged; opening Security after another host starts the store load.
*   `GettingStartedChecklistTests`, `EnvironmentProductsTests`, `SchoolWorkspaceTests`,
    `DemoDataEnvironmentTests`: raw-value and set expectations gain the three host cases.
*   `swift build --build-tests` on the host and in the Xcode 16.4 VM before any push (SwiftUI
    bodies type-check differently on Swift 6.1).

## Detailed Implementation Plan

Paths are under `app/Sources/JamfReports/` unless they start with `app/` or `docs/`. Each step lands
with a caller or a test that exercises it and leaves the build, the tests and the catalog green.
Before each Swift commit: `swift build --build-tests`; before the PR: the `class-sweep` skill over
the diff, and the grep below in the PR body. A step marked DRAFT changes layout: it carries a
`#Preview` inside `#if DEBUG`, is rendered with the `render-previews` skill at
`PageScaffold.minSupportedWidth`, and its commit body says `DRAFT — needs visual verification`.

The class this change closes is "code that assumes one host or a label as an identity". The
sweep: `rg -n "Tab\.allCases|sidebarOrder|navGroups|\.parts\b|\.host\b|id: \\\\\.label|\btab = \\\\\." app/Sources
app/Tests` (outside `_quarantine/`). Siblings to expect: `Sidebar` (ForEach by label), `SettingsView`
(`toggleableGroups`, ForEach by label), `ContentView` (three direct `tab = .runs / .audit /
.backups` writes that skip `land`, routed through it here), `LocalizationLayoutTests`,
`LocalizationSidebarWidthTests`, `GettingStartedChecklistTests`. False positives:
`AcknowledgementsView` and `PolicyProfileView` each declare their own nested `Tab` type.

### Step 1: hosts, generic host page, groups, catalog [D2, D3, D4, D8] DRAFT

*   `Services/WorkspaceStore.swift` (Modify): three cases; their `label`, `sfSymbol` (each host its
    own), `isCoreTab` (non-core), and any exhaustive switch the compiler names; `parts` as a
    switch over four hosts; `NavGroup.id`; `navGroups` as above. `schoolTabs` and
    `limited(to:)` list non-host cases and are checked, not changed: a host is available while a
    part is.
*   `Views/PartHostView.swift` (Modify): `page` switches over all parts; the coverage and store
    loading run only for `.security`; host in both task keys; `segmentLabel` covers every part;
    `headerChoice` keeps its signature for Security.
*   The six part views (Modify): `partHeader`, or the `PageScaffold` environment route; a
    `#Preview` in `#if DEBUG` where there is none, pinned dark at the minimum width, switcher
    shown.
*   `App/ContentView.swift` (Modify): the exhaustive subtitle and `TabPage.body` switches route the
    three hosts and their parts to `PartHostView` with `.id(tab.host)`; the direct `tab = ` writes
    go through `land`. The routing and the page land in this one step, so no screen draws blank
    between commits.
*   `app/Localization/Localizable.xcstrings` (Modify) via `app/scripts/sync-strings.zsh
    --prune-stale`; six translations per the glossary.
*   Tests: `TabVisibilityTests`, `LegacyTabTests`, `KeyboardNavigationTests`, `PartHostViewTests`,
    `SidebarGroupsTests` (new), `LocalizationSidebarWidthTests` (Modify: headings and segment
    rows), plus the expectation updates listed under Testing.
*   If the owner chooses A in Decision 1: add `.overviewHost` (parts `.overview`, `.fleet`), a
    partHeader on four more views, `PartHostView`'s three-way Overview branch, a rule that the
    `.overviewHost` row always opens `.overview`, and counts of 19 rows (School 8).

### Step 2: sidebar drawing [D3, D8, D9] DRAFT

*   `Views/Sidebar.swift` (Modify): `ForEach` by group id; host row hint; the `.reportHistory`
    badge; no other layout change. `LocalizationSidebarWidthTests.badgedTabs` gains
    `.reportHistory`. Previews: Pro with every product, School, Protect-only (injected
    visibility), and compact.
*   Test: `SidebarGroupsTests` (Step 1) asserts the visible rows per environment.

### Step 3: Settings > Sidebar Visibility [D6] DRAFT

*   `Views/SettingsView.swift` (Modify): `toggleableGroups` returns the five groups with each host's
    available, non-core parts as plain rows in place; row and group identity by id; the
    "Core tabs (...)" help text is built from `isCoreTab` and goes through `L()` (it is a
    non-localized literal with a hard-coded list today; this section is being rewritten).
*   `Tests/JamfReportsTests/SidebarVisibilityListTests.swift` (Modify): as under Testing.
*   Preview of the section with host parts and the "Show all" button.
*   Decision log: correction beside the security spec's listing.

### Step 4: documentation and changelog

*   `CHANGELOG.md` (Modify): Changed bullets for the five groups, the three merged rows,
    Devices' new place; a plain "where things moved" table in the 3.0 release notes.
*   `docs/architecture/app-architecture.md` (sidebar, hosts, key views) and the wiki pages that name
    the old groups (`docs/wiki/03-App-Dashboards.md`, the Glossary).
*   Managed preferences (Modify): `application_management/README.md`,
    `application_management/jamf-reports-example.mobileconfig` and
    `docs/wiki/14-Managed-Preferences.md` describe an old tab set (two still say "Computers");
    each lists the current part names that `hiddenTabs` accepts, per host, and says a host name
    hides nothing.
*   Screenshots of the sidebars are re-rendered from the previews, not reused (the 2.12 and earlier
    tip pictures show the old groups).

### Step 5: verification

*   `render-previews` over the changed views; `LocalizationLayoutTests` with
    `JRC_L10N_LAYOUT=1`; `vm-test` of the full build and the filtered suites on the Xcode 16.4 and
    Xcode 26 images; the app run in demo mode in a VM, each demo workspace at the minimum width in
    English and German (or Japanese), and one live-mode Overview while it loads (the loading
    overlay is off in demo mode). PNGs go to the DRAFT visual item for the owner's pass.

## Risks

*   **A hidden screen reappears.** Part cases keep their own bit and hosts hold none. Tests cover
    every 2.12 raw value and a forced managed value per host.
*   **Keyboard order moves.** Devices goes from sixth to third; Cmd-] muscle memory changes. The
    release notes say so.
*   **A Protect-only or Platform-less user loses the old row name** (Decision 5). Release notes.
*   **A part with three segments does not fit in German or Japanese at 640 pt.** The new segment
    width test fails in Step 1, before views are built around the names.
*   **Group id collision in a caseless language.** Closed by the stable group id.
*   **Six part views gain a header parameter at once.** A mistake shows as a part with a switcher
    drawn twice or not at all; the previews and `PartHostViewTests` cover it.
*   **`PartHostView` carries state between hosts.** Closed by `.id(tab.host)` and a test.
*   **`Tab.host` is a linear scan over `allCases`.** Four hosts make it slightly slower; not a
    hot path. Not changed unless a profile says so.
*   **A Security Cloud-only workspace** (no Protect, no School, no Jamf Pro) takes the Jamf Pro
    branch of `limited(to:)`, which hides only three tabs; flagged, out of scope (open: whether
    that environment can exist).
*   **Protect-only keeps no Devices row** although Devices is a core tab (the unavailable set
    overrides core). Unchanged; flagged.
*   **The brand block text** carries the product name the 3.0 rename touches; unchanged here.
*   **Collect-time mtime and other classes** the Security design flagged are not touched.
*   **Other branches in flight.** `WorkspaceStore.swift`, `Localizable.xcstrings`, `CHANGELOG.md`
    and `docs/architecture/app-architecture.md` are touched by other branches; the catalog and
    the changelog merge by section, and `--prune-stale` runs after the others land.

## Alternatives Considered

*   **Sub-rows under a host** (Decision 2 B): 29 rows, no compact mode, narrower labels.
*   **Native tabs** (Decision 2 C): second visual language.
*   **Fleet inside an Overview host** (Decision 1 A): a switcher on the first screen, four more
    header slots, a home row that stays on Fleet.
*   **A School-only grouping:** rows would change group between workspaces.
*   **Seven groups kept, names changed:** does not address "fewer, calmer".
*   **Pinned switcher through `safeAreaInset`:** fewer view edits, but the page's own header slot
    is where Security's parts draw it.
*   **Renaming a heading to avoid a label collision:** a stable id closes it for good.
*   **Host captions and indented parts in Settings** (the first draft of Decision 6): a new
    pattern for labels that already name themselves.
*   **Option-Command part keys:** fail an existing "Command alone" test; revisit on request.
*   **A migration notice in the app:** new stored state for one line; release notes instead.

## Blocked on the owner

1.  Decision 1: Fleet stays its own row (B, recommended: it is what the 2026-12-10 line says) or
    moves into an Overview host (A, which the 2026-12-09 "Fleet Overview retires" can be read
    to ask for). The decision log gets a note either way.
2.  Decision 5: a host with one visible part keeps the host's label; the 2.12 name "Jamf Protect"
    is then not on the sidebar for a Protect-only user.
3.  The group names TODAY and SECURITY, and the host label "Report History", are provisional until
    the width test runs in seven languages.

## Review resolution

Four reviews (design, implementation readiness, code details, zoom-out) were read against the tip.

**Applied**

*   Decision-8 label test cannot pass (design M2, readiness M2, details 1, zoom-out 1): dropped;
    identity rests on group ids; the Settings list no longer mixes host labels with headings.
*   `PartHostView` state carried between hosts (design M1, details 14): `.id(tab.host)`, host in
    both task keys, a test.
*   Step 1 routed screens to a page that drew nothing (design S2, readiness M1): routing and the
    generic page are one step; tests and catalog stay green per step (readiness S1).
*   Generated badge lost (design S3, readiness M3, details 3): `.reportHistory` carries it;
    `badgedTabs` updated.
*   Icons: Security and Compliance shared a symbol (design S6, readiness S7, details 4): each host
    has its own, with a uniqueness test; the rule "first part's symbol" is gone.
*   Part keys (design S4, readiness S4, details 2, zoom-out 3): cut. The collision test is
    `AccessibilityModesTests`, which also requires Command alone.
*   Settings shape (readiness S3, details 7, zoom-out 4): flattened; part rows filter `!isCoreTab`.
*   Managed `hiddenTabs` docs (design S5): added to Step 4.
*   2.12 identifier list (design S7, readiness S8): table with the 28 raw values, via `resolving`.
*   Counts (design S7, details 6, zoom-out 10): 26 / 25 / 25 screens, nine sub-rows (29 rows), the
    ten-group claim removed, "only SYSTEM is one row" at the tip.
*   Citations and wording (details 8, 9, 12, 13, 15 partly): sidebar-brief decision 2, "Security
    spec Decisions 1 and 10", keys list, longest heading CONFIGURAZIONE, Tag every file in the
    plan, test paths.
*   Sibling sweep false positives (design C7, details 10): noted; direct `tab =` writes added
    (design C4).
*   `defaultPart` change (design C2, readiness C5, details, zoom-out 6): deleted; it did nothing.
*   `afterVisibilityChange` runs on a product change only (design C3, details 16): stated and
    flagged.
*   Compliance and Security both have a "Posture" segment (readiness C3): the spoken label is the
    full part label; singular and plural hints.
*   Width tests moved to Step 1 (readiness C4); `SegmentedControl` scrolls rather than clips, so
    "fits" means "does not scroll" (details).
*   Branch overlap (readiness C7): Risks lists the files.
*   Protect-only duplicate screen (zoom-out 9) and TODAY name (zoom-out 8): flagged to the owner.

**Applied differently**

*   Decision 1 (details 11, zoom-out 2, readiness S5, S6, design S1, C1, C5, details 5, 15):
    recommendation changed from A to B. The decision log's newer line says Fleet replaced Fleet
    Overview as a row; A needs a switcher on the first screen, four more header slots, a
    `PartHostView` Overview branch and a home row that does nothing while Fleet is open. A's
    changes are kept as notes in Step 1. The Fleet breadcrumb and Overview's "FLEET" subtitle
    stay.
*   Decision 2 (zoom-out 5): the `PageScaffold` environment slot is the preferred route if all six
    views use `PageScaffold`; checked in Step 1.

**Rejected**

*   Overview loading overlay and drill-down header (design S1, details 15): only applies to A.
*   Keep a per-language label-uniqueness test with a heading-versus-row rule (design M2's first
    option): the sidebar already keys rows by `Tab` id; nothing to protect.
*   Add an `.onChange(of: hiddenTabsRaw)` now (design C3): a separate fix with its own tests;
    flagged.

**Not verified** (still open): everything under Testing; the Option-key point is moot.
