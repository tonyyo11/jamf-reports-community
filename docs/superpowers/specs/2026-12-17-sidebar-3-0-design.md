# Sidebar regroup: five groups, hosts with parts, one drawing rule for a part

*   **Status:** Draft 2026-12-17. Every decision below is a recommendation for the owner; nothing
    is decided until he says so. Two decisions (1 and 5) need him before any code.
*   **Author:** session draft, for the owner's review.
*   **Date:** 2026-12-17.
*   **Target:** 3.0.
*   **Brief:** the sidebar brief (first draft 2026-12-13, its own persona panel) and the redesign
    brief of 2026-12-09 ("simplify an interface I find busy; fewer, calmer groups").
*   **Builds on:** the Security screens design (`docs/superpowers/specs/2026-12-13-security-screens-design.md`):
    the host mechanism (`Tab.host`, `Tab.parts`, `Tab.defaultPart`, `Tab.landing`,
    `Tab.afterVisibilityChange`, `PartHostView`), built at the tip this spec was written against.
    It settles that design's deferred decision 2 (how a part is drawn).
*   **Evidence tags:** every claim about code, tests and counts is **read** (the tip checked out and
    read, nothing built, run or rendered). Nothing here is **proven**. Symbols are cited, not
    line numbers; the two maps this was drafted from disagreed by a few lines.

--------------------------------------------------------------------------------

## Overview

The sidebar lists 23 rows in 7 groups for a Jamf Pro workspace with every product (26 rows in
2.12.0). The groups are named by kind of thing, and one question ("what needs me today?") is
spread across REPORTS, FLEET and POSTURE. This design:

1.  Regroups the sidebar into **five groups**: TODAY, SECURITY, OPERATIONS, REPORTS, CONFIGURATION,
    **19 rows** for the fullest workspace.
2.  Turns four more destinations into hosts with parts, the way Security already is: Overview
    (Overview, Fleet), Compliance (Compliance Posture, Compliance Benchmarks), Patch & OS Updates
    (Patch Compliance, OS Updates) and Report History (Generated, Run History). Every part keeps
    its `Tab` case, its stored identifier and its own hidden bit.
3.  Draws a part as a **segmented control at the top of the page**, the placeholder Security
    already uses, now a decision (Decision 2).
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

*   **Seven groups, two of them one row.** AUTOMATION holds two rows, SYSTEM holds one, FLEET two.
    An admin who opens the app once a day uses four or five rows and scans past the rest
    (brief).
*   **Names by kind, not by question.** Generated sits under REPORTS beside screens that are not
    reports; Run History is a second answer to "what did the app do"; Compliance Posture and
    Compliance Benchmarks are two rows for one subject; Patch Compliance and OS Updates likewise.
*   **The host mechanism has one user and a placeholder.** Security shows how a merged row works,
    but the switcher's look, the hidden-part rule and Settings' listing were each decided for
    one host (security spec, decisions 1 and 10, and its deferred decision 2).
*   **Two assumptions break with more hosts.** The sidebar and Settings key groups by their
    label (`ForEach(..., id: \.label)`); Settings emits one extra group per host. With five hosts
    that is five extra groups, and a heading can equal a host's label in a caseless language
    (Japanese "セキュリティ" is both the translation of the heading SECURITY and of the row
    Security).

## Goals

*   Five groups, 19 rows at most, in a fixed order that no workspace changes.
*   Each merged destination is one row; each of its parts is reachable from the page and from a
    link.
*   Every stored value reads and writes back unchanged: `hiddenTabs` (stored and managed), the
    values posted on `.navigateToTab`, the 2.12 raw values.
*   A hidden part stays hidden; Settings › Sidebar Visibility keeps one switch per part.
*   A Jamf School workspace, a Protect-only environment and a Security Cloud mix each get a
    sidebar with no empty group and no group of one row that has a longer name than its row.
*   Keyboard: Cmd-[ and Cmd-] step row to row as today; parts have their own keys.
*   Every label (group, row, segment) fits in all seven languages.

## Non-Goals

*   No change to any page's content. A part is today's screen with a switcher above it.
*   No rename or removal of a `Tab` raw value, and no new setting or flag.
*   No collapsing groups, no titlebar platform scope, no saved views (brief, decided).
*   The brand block's text ("Jamf Reports · v…") belongs to the 3.0 rename; flagged, not
    designed here.
*   A School OS Updates part (iPadOS versions by school): no screen exists; flagged.
*   A fixed shortcut for Devices and launch-on-Devices: flagged under Decision 7.
*   Folding Customize into Settings or Config: the panel was split (one of six); not done.

## Decisions

Each carries a recommendation; the owner decides.

### Decision 1: what happens to Fleet (needs the owner)

Two sources disagree. The redesign brief (2026-12-09) and the 3.0 release plan say Fleet
Overview "retires into Overview". The owner's acceptance on 2026-12-10 reads "sidebar Overview /
Fleet (composition cards, replaces Fleet Overview) / Devices", and the sidebar brief lists
"Fleet stays its own screen" as decided from the device-work design. The tip has Fleet as its
own row.

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Fleet is a part of an Overview host | New host case `.overviewHost` (label "Overview"); parts `.overview`, `.fleet` | One host case; a switcher on Overview and Fleet | A hidden `fleet` value must keep Fleet hidden: it does, since `.fleet` keeps its bit (tested) |
| B. Fleet stays a row under TODAY | No change | 20 rows instead of 19 | Does not do what the brief says |
| C. Fleet's cards move onto the Overview page | Content change | Overview gets longer | Breaks the non-goal and the release test (a 2.12 screen unreachable; a hidden `fleet` value has nothing to hide) |

Recommendation: **A**. `.overview` must stay a plain part, not a host: it is the first tab at
launch, the fallback in `landing` and `afterVisibilityChange`, and the target of many links
(the Fleet breadcrumb, the issues block, getting started). A host that is also its own first
part would make a link to `.overview` keep the open Fleet part (`landing` keeps the current
part of the same host). A separate host case avoids that. The 2026-12-10 line then needs a
decision-log correction beside it.

### Decision 2: how a part is drawn

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Segmented control at the top of the page | `PartHostView` and `SegmentedControl` (built) | A header slot on each part view | A host with more parts than fit at 640 pt (the widest has three) |
| B. Sub-rows under the host | Indented rows in the sidebar | 10 more rows: 29 instead of 19, undoing goal 1 | Compact mode (64 pt, icons only, no headings) has nowhere to put them; the 142.5 pt label budget loses the indent; Cmd-[ and Cmd-] would step through every sub-row |
| C. Native tabs in the toolbar | `TabView` or toolbar picker | New chrome | Duplicates the segmented control with a second visual language |

Recommendation: **A**, and the control stops being a placeholder. The panel favoured it (three
of six, none against); it works in compact mode because the sidebar never shows a part; and it
keeps one row per destination. Keep the switcher inside the page content (the header slot the
Security parts already take), not pinned above the page: pinned would need no change to the part
views but moves Security's decided placement.

### Decision 3: the five groups and their order

TODAY (Overview, Devices, Trends, Health Audit), SECURITY (Security, Compliance), OPERATIONS
(Patch & OS Updates, DDM Blueprints, Policies & Profiles, Extension Attributes, Groups &
Searches, Offline Outreach), REPORTS (Report History, Automation), CONFIGURATION (Config,
Customize, Data Sources, Backups, Settings). By question, as four of six panelists chose.

*   OPERATIONS, REPORTS and CONFIGURATION keep their present headings and translations. TODAY and
    SECURITY are new keys; FLEET, POSTURE, AUTOMATION and SYSTEM are retired. German
    "SICHERHEITSSTATUS" (POSTURE) was the longest heading; the longest left is "KONFIGURATION".
*   Settings joins CONFIGURATION: a group of one row (SYSTEM) is the oddity the brief names.
*   The order is the same in every workspace: a row is absent when its product is absent and
    never moves or changes group (panel gap, rule).
*   Devices is second, in every workspace that has it. In 2.12 and at the tip it is sixth.
    This changes Cmd-] muscle memory; see Decision 7.

### Decision 4: Compliance, Patch & OS Updates, Report History

*   Compliance: one host, two parts (labels in the switcher "Posture" and "Benchmarks", full
    names everywhere else). The panel split (Solo and Security two rows; MSP and Manager one). One
    row is the recommendation because both names stay reachable and visible as segments; where the
    Platform API is absent Benchmarks is unavailable and the row has one part.
*   Patch & OS Updates: one host, two parts (decided in the sidebar brief).
*   Report History: one host, two parts, Generated and Run History (Solo, School, Security and
    Manager favoured one row). Automation stays its own row beside it: it configures, the
    others report. The host label "Report History" avoids the group's own name REPORTS (see
    Decision 8). Provisional until the width test runs.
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
| A. Host label always | Predictable layout; the page kicker names the part | The 2.12 name "Jamf Protect" is not on the sidebar for a Protect-only user; the release test says every 2.12 screen is reachable "under its name" |
| B. The lone part's own label | The 2.12 name stays | The row's name changes when a product is added or a part hidden, so the sidebar moves between workspaces |

Recommendation: **A**, as decided for Security, with the release notes saying where each row
went. This is the call that reads against the release test, so it is the owner's.

### Decision 6: Settings › Sidebar Visibility

Today a host adds a group named for itself before the group that held it. With five hosts the
list would have ten groups. Recommendation: **one group per sidebar group**; a host with two or
more toggleable parts appears inside its group as a caption (not a switch) with its part
switches indented under it; a host with one toggleable part (Overview host: only Fleet is
hideable, Overview is core) shows that part as a plain row. Part switches keep writing the same
hidden bits. This corrects the security spec's wording ("a group named for the host") for the
class; the correction is logged beside the original in the decision log.

### Decision 7: keyboard

*   Cmd-[ and Cmd-] step through rows (`sidebarOrder` holds hosts only), as for Security today. A
    host is one stop.
*   Parts: two new menu commands, Previous Part and Next Part, enabled when the open host has at
    least two visible parts. Recommended keys Option-Command-[ and Option-Command-]. **Open**:
    that no system or other app shortcut claims them is not checked; `AppShortcut`'s collision
    test covers ours only. Fallback if one collides: the switcher alone, which Tab-navigates.
*   Cmd-1 to Cmd-9 switch workspaces; no Devices shortcut is proposed. Devices being second means
    Cmd-] from Overview reaches it in one press, in every workspace that has it.
*   Cmd-[ on an open device page still closes the page first (`previousTabStep`).
*   Launch on Devices with search focused (the help-desk gap) is flagged, not built.

Recommendation: accept the order change (Devices from sixth to second) and the two part keys.

### Decision 8: group ids and the label collision

Give `NavGroup` a stable id (an enum, not the translated label) and use it in the sidebar's and
Settings' `ForEach`. Add a test that, for every language in the catalog, group labels and host
labels are unique after case folding when they are shown in the same list. Headings are not
renamed to dodge collisions: SECURITY over a row "Security" is accepted, and Japanese shows the
same string in both places by nature of the language.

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

Four new `Tab` cases, as `.security` was: `.overviewHost` (label "Overview"), `.compliance`,
`.patchUpdates`, `.reportHistory`. Every existing case stays as a part. `Tab.parts` becomes a
switch over the five hosts:

| Host | Parts, in switcher order | Segment labels |
|---|---|---|
| `.overviewHost` | `.overview`, `.fleet` | Overview, Fleet |
| `.security` | `.securityPosture`, `.protectDashboard`, `.securityCloud` | Posture, Jamf Protect, Jamf Security Cloud (as built) |
| `.compliance` | `.compliancePosture`, `.complianceBenchmarks` | Posture, Benchmarks |
| `.patchUpdates` | `.patch`, `.updates` | Patch, OS Updates |
| `.reportHistory` | `.reports`, `.runs` | Generated, Run History |

Part labels (`Tab.label`) stay the full names, because `navigationRefusal` and Settings use them.
`Tab.host` stays the reverse lookup. Everything else the Security work built applies unchanged
and is read, not rewritten: `TabVisibility.isAvailable` and `isVisible` derive a host from its
parts, `init` strips a hidden bit from a host or core tab, `toggle` refuses a host,
`defaultPart` takes the first visible part, `landing` keeps the current part of the same host,
`afterVisibilityChange` moves a hidden part to its host's default part, and `nextVisibleTab` and
`previousVisibleTab` position by `host`.

One change inside `defaultPart`: its Security Cloud preference for a mobile-only fleet is keyed
to the host `.security`, not applied to every host.

### Groups

`NavGroup` gains `id` (stable enum: today, security, operations, reports, configuration).
`Tab.navGroups`, in `sidebarOrder`:

1.  TODAY: `.overviewHost`, `.devices`, `.trends`, `.audit`
2.  SECURITY: `.security`, `.compliance`
3.  OPERATIONS: `.patchUpdates`, `.ddmBlueprints`, `.policyProfile`, `.extensionAttributes`,
    `.groupInventory`, `.outreach`
4.  REPORTS: `.reportHistory`, `.schedules`
5.  CONFIGURATION: `.config`, `.customize`, `.sources`, `.backups`, `.settings`

`.onboarding` stays unlisted. A group with no visible row is not drawn (as `Sidebar.visibleGroups`
does today).

### Before and after

Counts are rows and groups, read from `navGroups` and `limited(to:)` at the tip and at the
2.12.0 tag. "Proposed" is this design. Parts are in brackets.

**Jamf Pro workspace, every product (Platform API, Protect, Security Cloud)**

| | 2.12.0 (26 rows, 7 groups) | Tip (23 rows, 7 groups) | Proposed (19 rows, 5 groups) |
|---|---|---|---|
| 1 | REPORTS: Overview, Fleet Overview, Trends, Health Audit, Generated | REPORTS: Overview, Fleet, Trends, Health Audit, Generated | TODAY: Overview [Overview, Fleet], Devices, Trends, Health Audit |
| 2 | FLEET: Computers, Mobile Devices, Device Lookup, Jamf Protect, Groups & Searches | FLEET: Devices, Groups & Searches | SECURITY: Security [Posture, Jamf Protect, Jamf Security Cloud], Compliance [Posture, Benchmarks] |
| 3 | POSTURE: Security Posture, Compliance Posture, Compliance Benchmarks, Offline Outreach | POSTURE: Security [3 parts], Compliance Posture, Compliance Benchmarks, Offline Outreach | OPERATIONS: Patch & OS Updates [Patch, OS Updates], DDM Blueprints, Policies & Profiles, Extension Attributes, Groups & Searches, Offline Outreach |
| 4 | OPERATIONS: Patch Compliance, OS Updates, DDM Blueprints, Policies & Profiles, Extension Attributes | OPERATIONS: the same five | REPORTS: Report History [Generated, Run History], Automation |
| 5 | AUTOMATION: Automation, Run History | AUTOMATION: Automation, Run History | CONFIGURATION: Config, Customize, Data Sources, Backups, Settings |
| 6 | CONFIGURATION: Config, Customize, Data Sources, Backups | CONFIGURATION: the same four | |
| 7 | SYSTEM: Settings | SYSTEM: Settings | |

Screens reachable: 25 in all three columns (rows plus parts), so the proposed 19 rows hold 6
parts (Fleet, Jamf Protect, Jamf Security Cloud, Compliance Benchmarks, OS Updates, Run
History). 2.12.0 also listed Computers, Mobile Devices and Device Lookup, merged into Devices
before this tip.

**Jamf School workspace** (`Tab.schoolTabs`, plus Protect and Security Cloud when present)

| | 2.12.0 (9 rows, 5 groups) | Tip (10 rows, 5 groups) | Proposed (8 rows, 3 groups) |
|---|---|---|---|
| Groups | REPORTS: Overview, Trends, Generated; FLEET: Devices; AUTOMATION: Automation, Run History; CONFIGURATION: Config, Data Sources; SYSTEM: Settings | REPORTS: Overview, Fleet, Trends, Generated; FLEET: Devices; AUTOMATION: Automation, Run History; CONFIGURATION: Config, Data Sources; SYSTEM: Settings | TODAY: Overview [Overview, Fleet], Devices, Trends; REPORTS: Report History [Generated, Run History], Automation; CONFIGURATION: Config, Data Sources, Settings |
| With Protect | adds Jamf Protect (FLEET), Backups | adds Security, Backups | adds SECURITY: Security [Jamf Protect]; Backups in CONFIGURATION: 10 rows, 4 groups |

**Protect-only environment** (Overview is the Protect overview; no Devices, Fleet or Jamf Pro rows)

| | 2.12.0 (9 rows, 5 groups) | Tip (9 rows, 5 groups) | Proposed (8 rows, 4 groups) |
|---|---|---|---|
| Groups | REPORTS: Overview, Trends, Generated; FLEET: Jamf Protect; AUTOMATION: 2; CONFIGURATION: Config, Data Sources; SYSTEM: Settings | REPORTS: Overview, Trends, Generated; POSTURE: Security [Jamf Protect]; AUTOMATION: 2; CONFIGURATION: 2; SYSTEM: 1 | TODAY: Overview, Trends; SECURITY: Security [Jamf Protect]; REPORTS: Report History [Generated, Run History], Automation; CONFIGURATION: Config, Data Sources, Settings |
| With Security Cloud | Security Cloud had no screen | Security gains a part | Security shows two segments (Jamf Protect, Jamf Security Cloud) |

**Security Cloud with Jamf Pro and no Protect or Platform:** Security [Posture, Jamf Security
Cloud] and Compliance [Posture] (one part: no switcher). The layout is the full Pro table: a host
row stays while one part is available.

**Demo mode.** The demo has four workspaces (read from the demo environment table): one with
Jamf Pro, the Platform API, Protect and Security Cloud; one Jamf School; one Jamf Pro alone; one
Jamf Pro with Protect. The first reads as the full Pro table above (19 rows, 5 groups); Jamf
School reads as the School table; Jamf Pro alone and Jamf Pro with Protect also show 19 rows,
with Security holding fewer parts and Compliance holding one part (no Platform API). There is no
demo Protect-only workspace, so the Protect-only column is shown by a test over
`TabVisibility.limited(to:)` and a preview that injects the visibility, not by the demo (see
Demo).

### The page of a host

`PartHostView` becomes the generic host page: it shows the selected part, draws the segmented
control above it when two or more parts are visible, and nothing extra when one is. The
Security-only work (the coverage row, loading the device store, the notice line) moves under a
check that the host is `.security`; it is not rewritten. `ContentView` routes every part of the
five hosts, and the hosts themselves, to `PartHostView`; the window title is `tab.host.label`;
the kicker stays per part. Each part view takes `header: AnyView? = nil` and draws it first in its
content, as the three Security parts do. The ten views affected: `OverviewView`,
`SchoolOverviewView`, `ProtectView` (as the Protect-only overview), `FleetView`,
`CompliancePostureView`, `ComplianceBenchmarksView`, `PatchView`, `UpdatesView`, `ReportsView`,
`RunsView`.

### The sidebar

Highlight stays `activeTab.host == item`. A host row's accessibility hint lists its visible
parts ("Security, 3 sections"). Compact mode is unchanged (icons, tooltips, no headings). A host
row's icon is its first part's symbol; the visual pass may change it.

### Saved values

*   `hiddenTabs`: nothing renamed, nothing retired. A stored `fleet` hides the Fleet part; a stored
    `patch` hides Patch Compliance and leaves OS Updates; a stored host value (never written by the
    app) is dropped by `TabVisibility.init`, as `security` is today.
*   `.navigateToTab` and `Tab.resolving`: every raw value still resolves; a post of a host raw value
    lands on that host's default part through `landing`. The three Devices aliases keep resolving.
*   The selected tab is not persisted anywhere, so nothing needs migrating (read: the selected tab
    is `@State` in `ContentView`; the only stored navigation value is `hiddenTabs`).
*   Managed `hiddenTabs` (forced preference) keeps its meaning part by part.

## School

A School workspace gets the same five groups with the empty ones dropped, not a grouping of its
own: the panel's rule is that a row never moves or changes group between workspaces, and the
result is already calm (three groups, eight rows). It keeps Fleet as a part of Overview (Fleet is
in `schoolTabs`). SECURITY appears only with Protect or Security Cloud, with one or two parts.
OPERATIONS never appears (none of its screens read School data). A School OS Updates part has no
screen to host and is flagged. School data reaching each part is unchanged, and any part view the
design touches (Overview, Fleet, Report History) already adapts to School.

## Demo

*   Every part and host must render in demo mode from the demo data that already exists; this
    design adds no demo content, because it adds no screen content.
*   The sidebar's footer in demo mode shows a fixed "Synced" line; unchanged.
*   Verification (Testing, Plan step 9): render the previews, run the app in demo mode in a
    Tart VM (the CI-parity images) and look at each demo workspace at the minimum width, in two
    languages.
*   A Protect-only demo workspace would help the owner see that layout; it is a demo-data change
    and is flagged, not built.

## Localization

*   New keys: the headings TODAY and SECURITY; the host labels "Patch & OS Updates", "Compliance",
    "Report History"; the segment labels "Posture", "Benchmarks", "Patch", "OS Updates",
    "Generated", "Run History", "Overview", "Fleet" where a catalog key for the short form does not
    exist; the host accessibility hint. "Overview" the host and "Overview" the part are one key.
*   Retired headings (FLEET, POSTURE, AUTOMATION, SYSTEM) are pruned by `sync-strings.zsh
    --prune-stale`.
*   Translate every new key to the six languages with the glossary; run the `gt-check` skill before
    the RC (reports only).
*   Width: `LocalizationSidebarWidthTests` covers every `Tab.label`, which includes the four new
    host labels. It does not cover group headings or segment labels. Two tests are added:
    headings at the sidebar's heading font and width, and each host's visible segment labels
    side by side at `PageScaffold.minSupportedWidth`, in all seven languages, with all parts
    visible. If a language fails, shorten the translation; do not widen the sidebar or shrink the
    font (decision log, 2026-11-13).
*   `LocalizationLayoutTests` already renders every tab per language at the minimum width; it
    renders each part through its host.

## Testing

All **open** until run.

*   `TabVisibilityTests`: one case per host: availability follows parts; a host never holds a
    hidden bit; `toggle` of a host does nothing; every 2.12 raw value (literal list from the
    2.12.0 enum) parses, and its `host` is in `sidebarOrder` or is `.onboarding`.
*   `LegacyTabTests`: `Tab.resolving` for every 2.12 name; `navigateToTab` to a hidden or
    unavailable part is refused with today's wording.
*   `KeyboardNavigationTests`: the invariant becomes "`sidebarOrder` holds each host once and no
    part"; Cmd-[ and Cmd-] from each part and host; part keys step within a host and do nothing
    at one visible part.
*   `SidebarVisibilityListTests`: five groups, caption plus indented part rows for hosts with two
    or more toggleable parts, a plain row for one, no core row, no host switch.
*   A new `SidebarGroupsTests`: for each of Pro with every product, Pro alone, School, School
    with Protect, Protect-only, Protect with Security Cloud: the visible groups and rows equal
    the tables above; no empty group; group ids unique; labels unique per language.
*   `PartHostViewTests`: no switcher at one visible part; a segment per visible part; the
    Security header logic unchanged.
*   `GettingStartedChecklistTests`, `EnvironmentProductsTests`, `SchoolWorkspaceTests`,
    `DemoDataEnvironmentTests`, `AppShortcut` collision test: raw-value and set expectations
    gain the four host cases and the two part commands.
*   `swift build --build-tests` on the host and in the Xcode 16.4 VM before any push (SwiftUI
    bodies type-check differently on Swift 6.1).

## Detailed Implementation Plan

Paths are under `app/Sources/JamfReports/` unless they start with `app/` or `docs/`. Each step lands
with a caller or a test that exercises it. Before each Swift commit: `swift build --build-tests`;
before the PR: the `class-sweep` skill over the diff, and the grep below in the PR body. A step
marked DRAFT changes layout: it carries a `#Preview` inside `#if DEBUG`, is rendered with the
`render-previews` skill at `PageScaffold.minSupportedWidth`, and its commit body says `DRAFT —
needs visual verification`.

The class this change closes is "code that assumes one host or a label as an identity". The
sweep: `rg -n "Tab\.allCases|sidebarOrder|navGroups|\.parts\b|\.host\b|id: \\\\\.label" app/Sources
app/Tests` (outside `_quarantine/`). Siblings to expect: `Sidebar` (ForEach by label), `SettingsView`
(`toggleableGroups`, ForEach by label), `AcknowledgementsView` (iterates `Tab.allCases`),
`LocalizationLayoutTests`, `LocalizationSidebarWidthTests`, `GettingStartedChecklistTests`.

### Step 1: host cases, parts table, group ids [D1, D3, D4, D8]

*   `Services/WorkspaceStore.swift` (Modify): four cases; their `label`, `sfSymbol`, `isCoreTab`
    (non-core), and any exhaustive switch the compiler names; `parts` as a switch over five hosts;
    `defaultPart`'s Security Cloud rule keyed to `.security`; `NavGroup.id`; `navGroups` as above.
    `schoolTabs` and `limited(to:)` list part cases only and are checked, not changed: a host is
    available while a part is.
*   `App/ContentView.swift` (Modify): the exhaustive subtitle and `TabPage.body` switches route the
    four hosts and every part of them to `PartHostView`; `.overview`, `.fleet`, `.compliancePosture`,
    `.complianceBenchmarks`, `.patch`, `.updates`, `.reports`, `.runs` are no longer drawn directly.
*   Tests: `TabVisibilityTests`, `LegacyTabTests`, `KeyboardNavigationTests`,
    `SidebarGroupsTests` (new), plus the expectation updates listed under Testing.
*   Not DRAFT (no layout).

### Step 2: generic `PartHostView` and the header slot [D2] DRAFT

*   `Views/PartHostView.swift` (Modify): `page` switches over all parts; the coverage and store
    loading run only for `.security`; `segmentLabel` covers every part; `headerChoice` keeps its
    signature for Security.
*   The ten part views (Modify): `header: AnyView? = nil`, drawn first in the page content; each
    gets a `#Preview` in `#if DEBUG` where it has none, pinned dark at the minimum width, with the
    switcher shown.
*   `Views/SecurityCoverageRow.swift`: unchanged.
*   Tests: `PartHostViewTests` extended.

### Step 3: sidebar drawing [D3, D8, D9] DRAFT

*   `Views/Sidebar.swift` (Modify): `ForEach` by group id; host row hint; no other layout change.
    Previews: Pro with every product, School, Protect-only (injected visibility), and compact.
*   Test: `SidebarGroupsTests` (Step 1) asserts the visible rows per environment.

### Step 4: Settings › Sidebar Visibility [D6] DRAFT

*   `Views/SettingsView.swift` (Modify): `toggleableGroups` returns the five groups with host
    captions and indented part rows; row and group identity by id; the "Core tabs (…)" help text
    is built from `isCoreTab` and goes through `L()` (it is a non-localized literal with a
    hard-coded list today; this section is being rewritten).
*   Preview of the section with a host caption, a lone part and the "Show all" button.
*   Decision log: correction beside the security spec's "group named for the host".

### Step 5: keyboard [D7]

*   `App/AppShortcuts.swift`, `App/JamfReportsApp.swift`, `App/ContentView.swift` (Modify): Previous
    Part and Next Part (cases, menu items, notification names, receivers calling `land`), disabled
    while Present covers the windows; `Tab.adjacentPart(of:in:)` pure, in `WorkspaceStore.swift`.
*   Tests: `KeyboardNavigationTests`, the shortcut collision test.
*   Live check of both keys in the running app, both directions (open).

### Step 6: localization [D3, D4, D8]

*   `app/Localization/Localizable.xcstrings`, via `app/scripts/sync-strings.zsh --prune-stale`; six
    translations per the glossary; `LocalizationCatalogTests` green.
*   `Tests/JamfReportsTests/LocalizationSidebarWidthTests.swift` (Modify): headings and the host
    segment rows.

### Step 7: documentation and changelog

*   `CHANGELOG.md`: Changed bullets for the five groups, the four merged rows, Devices' new place,
    the part keys; a plain "where things moved" table in the 3.0 release notes.
*   `docs/architecture/app-architecture.md` (sidebar, hosts, key views) and the wiki pages that name
    the old groups (`docs/wiki/03-App-Dashboards.md`, the Glossary).
*   Screenshots of the sidebars are re-rendered from the previews, not reused (the 2.12 and earlier
    tip pictures show the old groups).

### Step 8: verification

*   `render-previews` over the changed views; `LocalizationLayoutTests` with
    `JRC_L10N_LAYOUT=1`; `vm-test` of the full build and the filtered suites on the Xcode 16.4 and
    Xcode 26 images; the app run in demo mode in a VM, each demo workspace at the minimum width in
    English and German (or Japanese). PNGs go to the DRAFT visual item for the owner's pass.

## Risks

*   **A hidden screen reappears.** Part cases keep their own bit and hosts hold none. Tests cover
    every 2.12 raw value and a forced managed value per host.
*   **Keyboard order moves.** Devices goes from sixth to second; Cmd-] muscle memory changes. The
    release notes say so.
*   **A Protect-only or Platform-less user loses the old row name** (Decision 5). Release notes.
*   **A part with three segments does not fit in German or Japanese at 640 pt.** The new segment
    width test fails before the RC, not after.
*   **Group id collision in a caseless language.** Closed by the stable group id.
*   **Ten part views gain a header parameter at once.** A mistake shows as a part with a switcher
    drawn twice or not at all; the previews and `PartHostViewTests` cover it.
*   **Option-Command-[ and Option-Command-] may be claimed elsewhere.** Open; fallback in Decision 7.
*   **`Tab.host` is a linear scan over `allCases`.** Five hosts make it slightly slower; not a
    hot path. Not changed unless a profile says so.
*   **A Security Cloud-only workspace** (no Protect, no School, no Jamf Pro) takes the Jamf Pro
    branch of `limited(to:)`, which hides only three tabs; flagged, out of scope (open: whether
    that environment can exist).
*   **Protect-only keeps no Devices row** although Devices is a core tab (the unavailable set
    overrides core). Unchanged; flagged.
*   **The brand block text** carries the product name the 3.0 rename touches; unchanged here.
*   **Collect-time mtime and other classes** the Security design flagged are not touched.

## Alternatives Considered

*   **Sub-rows under a host** (Decision 2 B): 29 rows, no compact mode, narrower labels.
*   **Native tabs** (Decision 2 C): second visual language.
*   **Overview as its own first part** (Decision 1): breaks links to `.overview` and the
    initial and fallback tab.
*   **A School-only grouping:** rows would change group between workspaces.
*   **Seven groups kept, names changed:** does not address "fewer, calmer".
*   **Pinned switcher through `safeAreaInset`:** fewer view edits, but moves Security's decided
    placement.
*   **Renaming a heading to avoid a label collision:** a test and a stable id close it for good.
*   **A migration notice in the app:** new stored state for one line; release notes instead.

## Blocked on the owner

1.  Decision 1: Fleet inside Overview (A, recommended by the brief's wording) or its own row (B,
    the 2026-12-10 line). The decision log gets a correction either way.
2.  Decision 5: a host with one visible part keeps the host's label; the 2.12 name "Jamf Protect"
    is then not on the sidebar for a Protect-only user.
3.  The group names TODAY and SECURITY, and the host label "Report History", are provisional until
    the width test runs in seven languages.
