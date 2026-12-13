# Security screens: one Security destination with parts, and a coverage row

*   **Status:** Approved 2026-12-13. Resolved by the controller after the Goldfish review; the
    owner decided all fourteen decisions as recommended. They are listed under Open Questions.
*   **Author:** controller session (EGM draft), for the owner's review.
*   **Date:** 2026-12-13.
*   **Target:** 3.0.
*   **Brief:** the design brief, including its persona panel.
*   **Builds on:** the device work design (`docs/superpowers/specs/2026-12-10-device-work-design.md`,
    built: `FleetDevice`, `FleetDeviceStore`, `DeviceQuery`, the Devices screen and the device
    page) and the Security Cloud design (`docs/superpowers/specs/2026-10-18-security-cloud-and-device-correlation-design.md`).
*   **Depends on, not specified here:**
    *   the 3.0 sidebar design: how a part is drawn (the sidebar brief,
        decision 2). No design exists yet. Its brief's School line ("Jamf
        School gets no Protect part") is superseded here: a School workspace with Protect keeps
        its Protect screen (P11).
    *   the device change-log design (`docs/superpowers/specs/2026-12-13-change-log-design.md`), for "since when"
        (Gap 1, Decision 9).

--------------------------------------------------------------------------------

## Overview

The app reports on Apple devices managed by Jamf Pro or Jamf School, with Jamf Protect and Jamf
Security Cloud as added products. Today security information sits on two screens, Security
Posture and Jamf Protect, and Security Cloud has no screen. This design puts them behind one
sidebar row, **Security**, with up to three parts:

1.  **Posture**: today's Security Posture screen (Jamf Pro inventory: the security score, the
    controls, the Macs with each control off). Covers macOS.
2.  **Jamf Protect**: today's Jamf Protect screen, without the experimental deep dive, plus open
    alerts by age, the agent version spread and a linked count of Macs with no Protect record.
    Covers macOS.
3.  **Jamf Security Cloud** (new): devices by risk category in Jamf's words, the match to
    inventory, and the other collected fields as Jamf reports them. Covers the platforms its
    rows name.

A part is shown only when its product is in the workspace. With one part there is no part
switcher, and the page is that part as it is today. When the workspace has an inventory and at
least one layer that inventory can match, a **coverage row** above the parts says how many Macs
(and, with Security Cloud, mobile devices) have each layer, with the match rate and each
source's collect date beside it. Every count that a device filter can reproduce opens Devices.

Everything here reads data the app collects today. Nothing changes in the collect, the snapshot
formats, `config.yaml`, the daily summary, the workbook, the HTML report or command-line output.

## Terms

| Term | Meaning |
|---|---|
| Destination | One sidebar row. |
| Part | One section of a destination that can be shown or hidden on its own. |
| Host | The `Tab` case a destination's sidebar row uses (`.security`); its parts are other `Tab` cases. |
| Layer | A product that can have a record for a device: management (Jamf Pro or Jamf School), Jamf Protect, Jamf Security Cloud. |
| Has a record | The product's snapshot holds a row that the existing identity rule matches to this device. It does not mean the agent is connected or healthy; those are separate readings. |
| Layer state | Per device and layer: record, no record, no identifier, ambiguous, or not collected with a reason (section 2). |
| Match rate | Of a product's rows that carry an identifier, how many match a device in the inventory (`matchedShare`). It runs product-to-inventory; coverage runs inventory-to-product. |
| Coverage row | The line above the parts that counts layers per device. |
| Risk category | Security Cloud's `riskCategory`, as Jamf writes it. Not a severity and not a score. |
| Severity | A Jamf Protect alert's `severity` (High, Medium, Low, Informational). |
| Security score | The weighted score on Posture (`SecurityScoreCalculator`). |

The last three are three vocabularies. This design never combines them into one scale.

## The Problem

*   **Two screens that do not refer to each other, and a product with none.** Security Posture
    and Jamf Protect sit in different sidebar groups (POSTURE and FLEET,
    `app/Sources/JamfReports/Services/WorkspaceStore.swift:1727-1730`). Security Cloud figures
    appear only as three optional Overview score cards, which open Data Sources
    (`app/Sources/JamfReports/Views/OverviewView+Detail.swift:487-488`).
*   **"Which Macs are missing a layer" has no answer.** The Protect screen lists up to 50 Jamf
    Pro Macs with no Protect record, unlinked
    (`app/Sources/JamfReports/Views/ProtectView.swift:878,919-926`). Security Cloud's match keeps
    counts only, so no device can be named as having or lacking a Security Cloud record
    (`app/Sources/JamfReports/Services/DeviceCorrelation.swift:173-215`).
*   **An experimental deep dive** draws a "Kill-Chain Stage" card from alert event types and a
    per-device alert timeline that joins alerts to devices by host name
    (`app/Sources/JamfReports/Views/ProtectView.swift:311-332,390-440`,
    `app/Sources/JamfReports/Services/ProtectDashboardService.swift:281-299,322-331`). The app's
    identity rule says a name never joins (`app/Sources/JamfReports/Services/DeviceCorrelation.swift:55-56`).
*   **Source dates are read two ways.** Posture and Protect take snapshot dates from file
    modification times (`app/Sources/JamfReports/Services/SecurityPostureService.swift:178-182`,
    `app/Sources/JamfReports/Services/ProtectDashboardService.swift:169-201`); the device store
    uses the filename stamp through `FileManager.snapshotDate(of:)`
    (`app/Sources/JamfReports/Services/FileSystemHelpers.swift:187-202`), which falls back to
    mtime only for a file with no stamp in its name (`:197-201`). A page that puts three dates
    side by side needs one reader.

## Goals

*   **One Security row.** Posture, Jamf Protect and Jamf Security Cloud are parts of it. Check:
    the sidebar shows one row for security in every workspace kind that has at least one part
    (`TabVisibilityTests`, one case per section 9 row).
*   **Existing identifiers keep working.** `securityPosture` and `protectDashboard` still open
    their part from a link, an issues-block row, a Health Audit link or a posted
    `.navigateToTab`; a stored hidden value for either still hides that part. Check: a test
    feeds every stored and posted name through the resolver.
*   **No switcher for one part.** A workspace with only Jamf Pro sees today's Security Posture
    page with no extra control. Check: `PartHostViewTests` asserts no switcher with one
    visible part; the layout test renders it.
*   **A coverage row with its denominators, match rates and dates.** Every count names its N;
    a layer whose source is absent says "Not collected" with the reason, never 0. Check:
    `SecurityCoverageTests` for each not-collected reason.
*   **Counts open Devices** wherever a device filter reproduces the count, and the count is the
    matched total of the query its link opens. Check: `SecurityCoverageTests` asserts each
    figure equals `DeviceQuery.apply(...).total` of its link.
*   **A Security Cloud part** built field by field from the reduced snapshot. Check: each of the
    eight kept keys has a row in section 4 and a test.
*   **Each workspace kind is stated** (section 9). Check: section 9 and `TabVisibilityTests`
    hold the same rows.

*   **Three Jamf Protect sources deferred to this build (owner, 2026-12-13).** `protect-users`,
    `protect-api-clients` and `protect-audit-logs` from epic batch 2 land with this design, not
    before: users and API clients by role are opt-in (they can hold PII) and keep role names as
    `byRole` keys; the audit log reads a fixed 8 weeks and its per-week configuration changes
    belong with the change log's storage.
    The Security destination's Protect part is their reader; the step that adds them is still to
    be written.

## Non-Goals

*   Any new collect, including Security Cloud gateway kinds (device groups, DNS, ZTNA,
    connectors), which need a Platform profile no test tenant has.
*   Changes to the daily summary, alert keys, webhook cards, the workbook, the HTML report, PDF,
    CSV folder output or command-line output. (Epic #421's Security Cloud workbook sheet is its
    own item.)
*   The optional Security Cloud score factor (Decision 6).
*   A combined security scale, grade or score across products.
*   A Security Cloud attention reason on Devices. Devices' "High risk" reason is
    `RiskScoringService`, a different vocabulary; adding a Security Cloud reason beside it is
    flagged, not built.
*   "Since when" a device lacked a layer (Gap 1; the change-log design records it, Decision 9).
*   Jamf School lost mode, passcode or encryption counts: the School collect carries none
    (Premises, P10).
*   Responding to alerts or changing anything in Jamf.
*   How a part is drawn in the sidebar (sub-rows, segmented control or tabs). That is the 3.0
    sidebar design's decision 2; this design fixes the part model and uses the app's segmented
    control at the top of the page until that design says otherwise.
*   Other destinations with parts (Patch & OS Updates, Compliance, Generated and Run History,
    the sidebar brief). The host mechanism here is written for any host
    (Decision 10); only Security uses it in this design.

## Open Questions

Every decision below was decided by the owner on 2026-12-13, as recommended. The options table for
each is in section 6.

| # | Question | Controller default |
|---|---|---|
| 1 | One destination with parts, or three sidebar rows? | A: one row, parts; no switcher for one part |
| 2 | The experimental Protect deep dive | A: drop it; agent versions for everyone |
| 3 | The coverage row now, partly, or after the change log? | A: build it now |
| 4 | A Security Cloud risk filter on Devices | A: in this design |
| 5 | A low Security Cloud match row in Config Doctor | A: add it beside Protect's, held until a tenant collect answers Decision 12 |
| 6 | An optional Security Cloud score factor | A: out of this design |
| 7 | Alert detail shown by default | A: severity, rule, host name, created, status; no new reader or export |
| 8 | Trends | A: add Security Cloud Medium; keep every existing line |
| 9 | Layer presence in the device change log (from the change-log conflict) | Log record / no record per layer; skip source states; Protect versions stay out of 3.0 |
| 10 | Host mechanism: general, or Security only? | General names (`Tab.host`, `Tab.parts`, `PartHostView`), Security its only user |
| 11 | A new saved-format predicate, `layerState` | Add it, as the one new `DevicePredicate` case |
| 12 | Security Cloud's match rate when the risk list holds non-Apple devices | On screen, count only Apple `osType` rows and show the excluded count; Doctor row waits for tenant data |
| 13 | Ship the follow-on pieces here or in a follow-up? | Keep them here, each step tagged with its decision |
| 14 | The coverage headline figure (Gap 2) | "N of M Macs have every layer", only when every layer is collected, readable, not withheld and not low |

Unknowns that need data, not a decision:

*   Real `riskCategory`, `status`, `connectorState` and `deploymentState` values and the unit of
    `lastDnsTraffic` on a tenant (P16).
*   Whether a tenant's risk list holds Android or other non-Apple rows (P17, Decision 12).
*   Whether a jamf-cli release adds user or path keys to flattened alert rows (P9).
*   Whether onboarding can create a workspace with Security Cloud and no inventory or Protect
    (section 9).
*   How the 3.0 sidebar draws parts; this design's segmented control is a placeholder.

## Critical User Journeys

*   **CUJ 1, Jamf Pro only.** Given a workspace with Jamf Pro and no add-on, when the admin opens
    Security, then they see today's Security Posture page: no switcher, no coverage row.
*   **CUJ 2, Jamf Pro with both products.** Given Jamf Pro, Protect and Security Cloud collected
    on the same day, when the admin opens Security, then Posture is selected, the switcher shows
    three parts, and the coverage row shows Macs and mobile lines with each layer, its match
    rate and its date.
*   **CUJ 3, Protect-only.** Given a workspace with Protect and no inventory, when the admin opens
    Security, then they see the Jamf Protect part with no switcher and the line "Coverage against
    inventory is not possible: this workspace has no Jamf Pro or Jamf School."
*   **CUJ 4, School + Protect.** Given Jamf School and Protect, when the admin opens Security,
    then the Jamf Protect part is shown and the coverage row counts Macs: Managed and Jamf
    Protect.
*   **CUJ 5, School + Security Cloud.** Given Jamf School and Security Cloud, when the admin opens
    Security, then the Security Cloud part shows counts and "Cannot be matched on Jamf School",
    and no coverage row is drawn.
*   **CUJ 6, upgrade with stored hidden values.** Given a 2.x install with `protectDashboard` in
    the stored or forced `hiddenTabs`, when 3.0 starts, then the Jamf Protect part is hidden,
    the switcher does not offer it, Settings › Sidebar Visibility shows it off under "Security",
    and the coverage figures still count Protect (section 3).
*   **CUJ 7, a count opens Devices.** Given a coverage row reading "Missing a layer: 41", when the
    admin clicks it, then Devices opens with 41 rows and the filter line naming the query.
*   **CUJ 8, low match.** Given 3 of 120 identified Security Cloud Apple rows match, when the admin
    opens Security, then the counts stay, the low-match line explains that "missing" is more
    likely a matching problem, and no "every layer" headline is drawn.
*   **CUJ 9, Cmd-] across parts.** Given Posture is selected, when the admin presses Cmd-], then
    the sidebar moves to the row after Security, not back to Overview.

## Premises checked

Each row is a claim the brief makes or relies on, and what the code shows. Paths are under
`app/Sources/JamfReports/` unless they start with `app/` or `docs/`.

| # | The brief says | The code shows | Verdict |
|---|---|---|---|
| P1 | Jamf Pro collects FileVault, firewall, Gatekeeper, SIP, bootstrap token per Mac, and the score with its factors. | Posture tiles for FileVault, SIP, firewall, Gatekeeper and total (`Views/SecurityPostureView.swift:268-288`); the gap query includes bootstrap token (`:481-485`); the score from `SecurityScoreCalculator` (`:117-120`). | True |
| P2 | Protect matches to Jamf Pro Macs by UDID. | The probe carries Protect's `uuid` as UDID and its serial; the match is by either, never by host name (`Services/DeviceCorrelation.swift:55-56,104-106`; footnote `Views/ProtectView.swift:973-975`). | Partly: UUID or serial |
| P3 | Security Cloud is "one risk row per device (risk level)". | Eight keys reach disk: `guid`, `externalId`, `riskCategory`, `status`, `connectorState`, `deploymentState`, `lastDnsTraffic` and `hardwareSpec.osType` (`Engine/ReportEngine+SecurityCloud.swift:13-16,27-44`). The decoder reads two of them (`Models/SecurityCloudSummaryFigures.swift:23-38`). | Understated |
| P4 | The mockups' connector states and last-DNS buckets were invented. | `connectorState` and `lastDnsTraffic` are collected (P3). What was invented is the mockup's states and bucket names, not the fields. | Partly; see section 4 |
| P5 | Security Cloud appears as "a risk figure on the Overview". | Only as three optional score cards (`Models/Models.swift:1156-1158`), offered when Security Cloud is in the workspace (`Services/WorkspaceStore.swift:308`); each opens Data Sources (`Views/OverviewView+Detail.swift:487-488`). | Overstated |
| P6 | The device page shows the Security Cloud risk for one device. | It draws a Jamf Protect section only (`Views/DevicePageView+Sections.swift:82,106-116`); `FleetDevice` has no Security Cloud field or fact (`Models/FleetDevice.swift:8-38,101-106`). | **False** |
| P7 | Protect additions: agent version spread, Macs in Jamf Pro with no Protect agent. | Agent versions are drawn inside the experimental gate (`Views/ProtectView.swift:216-224,369-388`). Macs without a Protect record are listed, 50 at most and unlinked (`:878,919-926`). | Both exist already |
| P8 | Kill-chain stages are not built. | A "Kill-Chain Stage" card buckets every alert by `eventType`, behind the experimental flag and always in demo mode (`Views/ProtectView.swift:43-45,311-332`; `Services/ProtectDashboardService.swift:281-299`). | **False** |
| P9 | Alert rows can name people and paths. | The decoder keeps `uuid`, `created`, `severity`, `status`, `eventType` and `computer` (the host name) (`Engine/JamfCLIDecoder.swift:1209-1229`). The flattened row also carries `analytics`, a comma-joined list of analytic names (`docs/architecture/jamf-cli-json-shapes.md:127-131`), undecoded on screen but written by the workbook (`Engine/CoreDashboard.swift:2389-2399`) and the HTML report (`Engine/HtmlReport+Sections.swift:654`). No user or path key is decoded or documented; the only alert fixture is synthetic (`app/Tests/JamfReportsTests/Fixtures/README.md`). A host name can contain a person's name. | No user or path today; host names can name people |
| P10 | Jamf School: the device page and Fleet keep passcode, supervision and lost mode. | A School device row carries `isManaged`, `isSupervised`, `lastCheckin`, model, name, OS, serial and UDID (`app/Tests/JamfReportsTests/SchoolRows.swift:16-19`); the per-device scan adds enrolment type, capacity and battery (`Models/SchoolDeviceDetail.swift:8-14`). Supervised counts are on the School Overview (`Views/SchoolDeviceTiles.swift:29-34`) and Fleet (`Views/FleetView+Mobile.swift:204-215`). No passcode or lost-mode reading exists for School. | **False** for passcode and lost mode |
| P11 | Jamf School gets no Security destination. | A School workspace with Protect keeps the Jamf Protect row today (`Services/WorkspaceStore.swift:1790-1793`), and Protect matches School devices (`Services/DeviceCorrelation.swift:130-149`). Following the brief would remove a screen School users have. | **False as a rule**; see 9 |
| P12 | Security Cloud matches to Jamf Pro by UDID. | Against Jamf Pro computers and mobile devices by UDID; never against School, whose devices reach Security Cloud by management ID, which the reduced rows drop (`Services/DeviceCorrelation.swift:168-172,224-233`). | True; mixed inventory |
| P13 | A Protect-only workspace has the Jamf Protect part. | Its Overview is `ProtectView(asOverview: true)` (`App/ContentView.swift:455-458`), and it keeps `.protectDashboard` but not `.securityPosture` (`Services/WorkspaceStore.swift:1794-1796`). Its match card says "Collect Jamf Pro inventory to match…" (`Views/ProtectView.swift:968-972`), advice that cannot apply when there is no Jamf Pro. | True; one wrong line |
| P14 | Medium and High over time come from the daily summary. | The summary keeps `securityCloudRiskCounts` by lower-cased category (`Services/SummaryJSONParser.swift:201-206`). Trends reads only `high` (`Services/TrendStore.swift:443`), through `securityCloudHighRiskCount` (`Models/SecurityCloudSummaryFigures.swift:15-19`). | Medium needs a Trends metric, not new data |
| P15 | A low-match warning exists for Protect in Config Doctor. | `environment.protect_match`: warn when fewer than half of at least five identified Protect computers match, read from the newest summary no older than eight days (`Services/ConfigDoctorService+Environment.swift:125-170`). None for Security Cloud. | True |
| P16 | Risk categories are known. | The fixture's `HIGH`, `MEDIUM`, `SECURE` are invented (`app/Tests/JamfReportsTests/Fixtures/security-cloud/README.md`); the console was seen showing Secured, Low, Medium, High (`docs/superpowers/specs/2026-10-18-security-cloud-and-device-correlation-design.md:95-96`). The values `security risk list` prints on a real tenant are not verified. | Not verified |
| P17 | (Relied on) the risk list holds only Apple devices. | `matchedShare` spans every row (`Services/DeviceCorrelation.swift:183-190`). The environment model puts Manager for Android in the same environment (`docs/superpowers/specs/2026-10-18-security-cloud-and-device-correlation-design.md:100-105,124`). The fixture has only Apple `osType` values. | Not verified; Decision 12 |
| P18 | (Relied on) the mobile device list can join Security Cloud. | The light rows carry no UDID: `MobileDeviceListRow` decodes none (`Engine/JamfCLIDecoder.swift:1157-1170`), and the light converter keys on `fallbackKey` (`Services/FleetDeviceConverters.swift:66-67,102`). Only the rich rows carry `general.udid` (`Services/DeviceCorrelation.swift:231`). | **False** for the light list |

Two defects the premises turned up, in scope because this design shows the affected values:

*   **Recent Alerts caps at 50 sorted by date only** (`Views/ProtectView.swift:604-614`). Review
    checklist class 12 says a capped list sorts by severity before the cap.
*   **Security Cloud "missing" and "unreadable" read the same.** `SecurityRiskRow.load` returns
    nil for no file, an unreadable file and an undecodable one
    (`Models/SecurityCloudSummaryFigures.swift:40-47`), class 16.

## Technical Plan (Architecture)

### What exists and is reused

| Piece | Where | Used for |
|---|---|---|
| Device record and store | `FleetDevice` (`Models/FleetDevice.swift:8`), `FleetDeviceStore` (`Services/FleetDeviceStore.swift`), loaded by `WorkspaceStore.loadFleetDevices()` (`Services/WorkspaceStore+Devices.swift:21`) | Per-device layers; the coverage counts; every match on the page |
| Protect match | `ProtectProCorrelation.build` with `pairs` (`Services/DeviceCorrelation.swift:57-128`), attached by `FleetDeviceConverters.attachProtect` (`Services/FleetDeviceConverters.swift:167-198`) in the verdict pass | Protect layer per device |
| Security Cloud match | `SecurityCloudCorrelation` (`Services/DeviceCorrelation.swift:173-233`) | Extended with pairs (section 2) |
| Query and predicates | `DeviceQuery.apply`, `DevicePredicate`, `DeviceField`, `ReadingState` (`Models/DeviceQuery.swift:18,103-196`) | Every linked count |
| Snapshot date | `FileManager.snapshotDate(of:)` (`Services/FileSystemHelpers.swift:187-202`) | Every date in this design, the two hosted headers included |
| Inventory age rule | `staleInventoryKind` (`Engine/ReportEngine+EnvironmentFinalize.swift:173-185`) | The withheld match (section 2) |
| Match-rate rule | `protectMatchRows` (`Services/ConfigDoctorService+Environment.swift:128-144`) | Moved to `Share.isLowMatch` (section 3) |
| Workspace products and composition | `EnvironmentProducts`, `workspace.environmentComposition` (`Services/WorkspaceStore.swift:339`), `EnvironmentComposition` (`Models/EnvironmentComposition.swift:5-11`) | Which parts are offered |
| Tab routing and visibility | `Tab`, `Tab.resolving`, `TabVisibility.limited(to:)` (`Services/WorkspaceStore.swift:1605-1622,1787-1806`), `ContentView` (`App/ContentView.swift:197-198,455-486`) | Hosting (section 1) |
| Page segmented control | `SegmentedControl<Value>` (`Theme/Components.swift:421`), used for page sections, for example `Views/PolicyProfileView.swift:45-48` | The part switcher |
| Protect agent health | `ProtectAgentsCard`, `ProtectAgentHealth` | Unchanged; already linked to Devices |
| Severity tokens | `Theme.Severity` (`Theme/ThemeSemanticTokens.swift:193`) | Protect severity only |

### 1. Hosting the parts

**Model.** A host is a `Tab` case whose sidebar row stands for several part cases. The mapping
is written for any host (Decision 10); Security is its only user here.

| Part | `Tab` case | rawValue | Label | Symbol | Kicker | Today |
|---|---|---|---|---|---|---|
| (the row) | `security` (new) | `security` | "Security" | `checkmark.shield` | none (never on screen, see Routing) | New sidebar row |
| Posture | `securityPosture` | `securityPosture` | "Security Posture" (unchanged) | `lock.shield` | "SCORE & CONTROLS" | Unchanged identifier; was a sidebar row |
| Jamf Protect | `protectDashboard` | `protectDashboard` | "Jamf Protect" (unchanged) | `shield.lefthalf.filled` | "ALERTS & AGENTS" | Unchanged identifier; was a sidebar row |
| Jamf Security Cloud | `securityCloud` (new) | `securityCloud` | "Jamf Security Cloud" | `cloud` | "RISK & MATCH" | New |

The part labels stay full names because they appear in `navigationRefusal`
(`Services/WorkspaceStore.swift:1779-1781`) and in Settings › Sidebar Visibility. The switcher
uses the short segment names "Posture", "Jamf Protect", "Jamf Security Cloud".

*   **Mapping.** `Tab.host: Tab` returns `.security` for the three part cases and `self` for
    every other case. `Tab.parts: [Tab]` returns the part cases of a host in switcher order
    (Posture, Jamf Protect, Jamf Security Cloud) and `[]` for every other case.
*   **Single source of truth.** `ContentView`'s `tab` always holds a part case while Security is
    on screen, never `.security`. The switcher writes `tab`; `PartHostView` reads its selected
    part from `tab` and keeps no local selection state. A link that lands while Security is on
    screen changes `tab`, and the page follows.
*   **Routing.** `ContentView` routes the three part cases to one `PartHostView(selection: $tab)`.
    Selecting the `.security` sidebar row, or a posted `.navigateToTab` naming `.security`, sets
    `tab` to the default part before routing (`App/ContentView.swift:209` resolves through
    `Tab.defaultPart(...)` first).
*   **Title and kicker.** `navigationTitle` reads `tab.host.label` ("Security"); the subtitle
    reads the part's kicker (`App/ContentView.swift:163,317-347`). The title and kicker change
    with the switcher because both read `tab`.
*   **Sidebar.** `Tab.navGroups` lists `.security` once in place of `.securityPosture` (POSTURE
    group) and drops `.protectDashboard` from FLEET. The final group and position belong to the
    3.0 sidebar design; this design needs only that `.security` appears once. The sidebar
    highlights the row whose case equals `tab.host`.
*   **Keyboard navigation.** `nextVisibleTab` and `previousVisibleTab` map `current` through
    `.host` before looking it up in `sidebarOrder` (`Services/WorkspaceStore.swift:1848-1864`),
    so Cmd-] from any part moves to the row after Security. Landing on `.security` resolves to
    the default part.
*   **Default part.** The first visible offered part in the order Posture, Jamf Protect, Jamf
    Security Cloud; when `environmentComposition` is `.mobileOnly` and Security Cloud is offered,
    Security Cloud. While the composition is `.unknown` (the trend store has not loaded,
    `Services/WorkspaceStore.swift:339-343`), the first visible offered part. The default is
    chosen once, when `.security` is resolved; a later change of composition does not move an
    open page. The choice is not stored (the app stores no "last open screen").
*   **Offered.** Posture: the workspace has Jamf Pro. Jamf Protect: it has Protect. Security
    Cloud: it has Security Cloud. `TabVisibility.limited(to:)` makes a part case unavailable when
    its product is absent (see Workspace kinds).
*   **Visibility rules in `TabVisibility`** (`Services/WorkspaceStore.swift:1699-1711,1762-1836`):
    *   `isCoreTab`: `.security` and `.securityCloud` are non-core, as the two existing parts.
    *   `isAvailable(host)` is true when any of `host.parts` is available; `isVisible(host)` is
        true when any of `host.parts` is visible. Both are derived, never stored.
    *   `init(hidden:)` drops any case whose `parts` is non-empty, so `parse` of a stored or
        forced `security` keeps no hidden bit for it.
    *   `toggle(host)` does nothing.
    *   `navigationRefusal(to: .security)` refuses only when no part is available or visible,
        with today's words and the host's label.
*   **Settings › Sidebar Visibility.** `toggleableGroups` (`Views/SettingsView.swift:1286-1293`)
    expands a host into its available part rows, labelled with the part labels, under the host's
    label "Security". No `.security` row is listed.
*   **Hidden values.** Each part case keeps its own hidden bit in `hiddenTabs`. A stored
    `securityPosture` hides Posture; a stored `protectDashboard` hides Jamf Protect. A workspace
    whose only offered part is hidden has no Security row, which is what hiding that screen did
    before. A forced (managed) `hiddenTabs` keeps working because the stored strings do not
    change. Hiding a part removes its switcher segment and its Sidebar Visibility tick only; it
    never changes a coverage figure (section 3; owner ruling).
*   **Workspace kinds in `limited(to:)`** (`Services/WorkspaceStore.swift:1787-1806`):
    *   Jamf School keeps `.security`, and `.protectDashboard` and `.securityCloud` each when its
        product is present (today it adds `.protectDashboard` with Protect, `:1792-1793`); never
        `.securityPosture`.
    *   Protect-only (`isProtectOnly`, `Models/EnvironmentProducts.swift:59`, which is also true
        for Protect + Security Cloud with no inventory) keeps `.security` and `.protectDashboard`,
        and `.securityCloud` when Security Cloud is present.
    *   The Jamf Pro branch adds `.securityCloud` to the unavailable set without Security Cloud,
        and `.securityPosture` without Jamf Pro. A workspace with Security Cloud alone takes this
        branch today (`:1797-1802`) and keeps every other tab available; that is existing
        behaviour, flagged, not changed here.
*   **Resolver.** `Tab.resolving` needs no new mapping: `securityPosture` and `protectDashboard`
    stay valid raw values. A test feeds the stored and posted names through it.
*   **Link sites that name a part** and stay as they are, because the identifier still resolves:
    `Models/IssueRules.swift:77,82`, `Views/OverviewView+Detail.swift:466-497`,
    `Views/AuditView.swift:1973,1987`, `Views/ProtectView.swift:67` (`omitLinks`). The Security
    Cloud score cards change from `.sources` to `.securityCloud`
    (`Views/OverviewView+Detail.swift:364-365,487-488`). Not `Tab`: `Models/Models.swift:1521`
    and `Engine/Templates/*` name `SheetID.securityPosture`, a workbook sheet.
*   **Switcher.** With two or more visible parts, `SegmentedControl(selection:options:)`
    (`Theme/Components.swift:421`) at the top of the page, as the app's other page-section
    switchers use it (`Views/PolicyProfileView.swift:45-48`). With one part, none. The part's own
    `PageHeader` stays.
*   **Page layout.** Each part owns a `PageScaffold` today (`Views/SecurityPostureView.swift:23`,
    `Views/ProtectView.swift:48`), and `PageScaffold` takes one content closure
    (`Theme/PageScaffold.swift:23-38`). Each part view gains a `header: AnyView?` parameter,
    default nil, drawn first inside its scaffold's content, above its `PageHeader` and above its
    `ScreenLoadingCard` (as `ProtectView(asOverview:)` draws the collecting line and issues
    block inside its scaffold, `Views/ProtectView.swift:49-70`). `PartHostView` fills it with the
    switcher and the coverage row; drawn alone, the slot is nil and the page is unchanged.

```text
+--------------------------------------------------------------------------------------------+
| Security                                                              SCORE & CONTROLS     |
| [ Posture | Jamf Protect | Jamf Security Cloud ]                     (only with 2+ parts)  |
| Macs 412 · Managed 410 · Jamf Protect 398 of 409 · Jamf Security Cloud 377 of 410          |
|   Every layer: 369 of 408 · Missing a layer: 39 > · Cannot be matched: 3 >                 |
|   Protect match 398 of 401 Protect computers · Security Cloud match 377 of 512 (all         |
|   platforms)                                                                               |
|   Jamf Pro Dec 9 · Jamf Protect Dec 9 · Jamf Security Cloud Dec 7                          |
|   Collected on different days. A Mac enrolled or removed in between can read as missing a  |
|   layer.                                                                                   |
|   Counts are as of each date. When a Mac lost a layer is not recorded yet.                 |
+--------------------------------------------------------------------------------------------+
| <the selected part, as today>                                                              |
+--------------------------------------------------------------------------------------------+
```

The figures are illustrative but consistent: Every layer 369 plus Missing a layer 39 is its
denominator 408.

### 2. The layers on the device record

*   **`SecurityRiskRow`** decodes all eight kept keys: `guid`, `externalId`, `riskCategory`,
    `status`, `connectorState`, `deploymentState`, `lastDnsTraffic` and `hardwareSpec.osType`,
    each per field so one odd value does not fail the row (`try?` per key, as today). The
    reduced snapshot keeps any scalar per key (`Engine/ReportEngine+SecurityCloud.swift:24,34-41`),
    so `lastDnsTraffic` decodes as a number (Unix milliseconds) or an ISO 8601 string; any other
    value is "Not reported". The unit is not verified on a tenant (P16).
*   **A read that says why.** `SecurityRiskRow.read(dataDir:) -> SecurityRiskRead` calls
    `BoundedFile.read(_:limit:followSymlinks: false, inside: dataDir)`
    (`Services/BoundedFile.swift:33-35`), which throws a `BoundedFile.Failure` with the reason;
    `readLogged` returns only `Data?` (`:260-263`). Outcomes: `.rows([SecurityRiskRow])`, or
    `.notCollected(NotCollectedReason)` with `.neverCollected` for no file and
    `.unreadable(reason)` for a read failure or a decode failure, the reason in words. `load`
    keeps its signature, returns rows only for `.rows`, and logs the reason as `readLogged` does,
    so the summary path does not change.
*   **`SecurityCloudCorrelation` gains `pairs`** (row index, record index) and
    `ambiguousRecords: Set<Int>`; `ProtectProCorrelation` gains `ambiguousRecords` too. The
    counts both report today do not change; the summary keeps calling `build`. For this,
    `DeviceCorrelation.Match.ambiguous` carries the candidate record positions (`[Int]`) instead
    of their count; its two callers (`Services/DeviceCorrelation.swift:117,210`) and one test
    (`app/Tests/JamfReportsTests/DeviceCorrelationTests.swift:53`) change with it.
*   **Which row wins a device** (Security Cloud). Rows are visited newest `lastDnsTraffic` first,
    then file order, so a device with an old HIGH row and a current SECURED row reads SECURED.
    The visit order changes only which row is paired; `matched` and `duplicates` stay the same
    counts.
*   **`FleetDevice.securityCloud: SecurityCloudFacts?`**: risk category (as written), status,
    connector state, deployment state, last DNS traffic (`Date?`), OS type; nil when no row
    matches. `DeviceField.securityCloudRisk` reads the category from here, trimmed and
    lower-cased, as `riskCounts` keys it (`Models/SecurityCloudSummaryFigures.swift:54`). No
    `DeviceFact` is added for the category: the column reads the field, and its absence reads
    from the layer state.
*   **Layer state, one per device and layer, set at attach time.** `FleetDevice` has no UDID
    field (`Models/FleetDevice.swift:9-20`), so whether a device could be matched is known only
    while the correlation runs. `FleetDevice.layers: [SecurityLayer: LayerState]`.
    *   States: `record`, `noRecord`, `noIdentifier`, `ambiguous`, `notCollected(NotCollectedReason)`.
    *   Precedence, decided in this order: not collected (the layer's source is absent,
        unreadable or withheld, or the layer cannot apply); no identifier (the device lacks
        every identifier the layer matches on); record (a pair names the device); ambiguous (the
        device is in `ambiguousRecords`); no record.
    *   Identifiers per layer: Jamf Protect matches on UDID or serial
        (`Services/DeviceCorrelation.swift:121-124`); Security Cloud on UDID only (`:196-199`).
        The attach step reads them from the record list the correlation was built from.
    *   Platforms: Jamf Protect is set on Macs only; Security Cloud on Macs and Jamf Pro mobile
        devices. A device of another platform has no entry for the layer.
    *   This replaces today's case where a Mac whose Protect row also matched another Mac reads
        as having no record. The existing `protectConnection`, `protectSignatures` and
        `protectAgent` readings do not change.
*   **New `NotCollectedReason` cases**, worded in `DeviceListText.reasonText`
    (`Views/DeviceListText.swift:166-176`), the one switch over the type:
    *   `cannotMatch(String)`: "cannot be matched: <why>". Used for Security Cloud on Jamf School
        ("Jamf School devices reach Security Cloud by management ID, which is not collected")
        and for mobile devices when the store holds only the light list ("the mobile device list
        carries no UDID").
    *   `inventoryOlderThanSource(hours: Int)`: "not matched: the inventory is more than N hours
        older than this list".
*   **The store.** `FleetDeviceStore.Source` gains `securityCloud: Bool` and `maxCacheAgeHours`
    (from `jamf_cli.max_cache_age_hours`), so a changed limit reads the facts again
    (`Services/FleetDeviceStore.swift:52-58,113`). `stampKinds` gains `security-risk`. `Facts`
    gains `securityCloudRead: SecurityRiskRead`, the Security Cloud correlation, the Security
    Cloud date and `mobileUDIDs: [String?]`, filled from `general.udid` in the rich loop
    (`:418-424`) in `facts.mobile` order.
*   **Building the match.** As for Protect (`Services/FleetDeviceStore.swift:426-429`), the store
    calls `SecurityCloudCorrelation.build` over a record list it builds itself, never `load`: its
    own `macRecords`, then one UDID record per entry of `mobileUDIDs`. A pair's record index then
    maps to a device by position. With `richDevices` empty the mobile list has no UDIDs, and the
    mobile Security Cloud layer is `notCollected(.cannotMatch(...))` (P18).
*   **Attach in the verdict pass.** `attachSecurityCloud` runs in the verdict pass beside
    `attachProtect`, where the Mac devices are rebuilt (`Services/FleetDeviceStore.swift:484-485,606-614`).
*   **Withheld match, both layers.** `staleInventoryKind` becomes internal and is called for the
    Protect and the Security Cloud attach in the store, as the summary withholds both
    (`Engine/ReportEngine+EnvironmentFinalize.swift:113-123,173-185,211-222`). **(choice)** The
    store judges age without a clock: the inventory snapshot's stamp against the layer's own
    snapshot stamp, both from `snapshotDate(of:)`, so the verdict is fixed by the stamps the
    facts are cached on and is re-judged when they change. The summary judges against the
    collect's `now`; the layer's stamp is that collect's time, so the two agree for a collect
    and differ only when the layer snapshot is older than the run. A withheld layer is
    `notCollected(.inventoryOlderThanSource(hours:))` on every device of its platforms.
*   **Jamf School.** A Jamf School workspace without Security Cloud lists no Security Cloud layer,
    as for Protect (`Services/FleetDeviceStore.swift:490-492`). With Security Cloud the layer is
    `notCollected(.cannotMatch(...))` (P12). When the data folder cannot be read, `readFacts`
    marks every `DeviceFact` unreadable (`:336`); it marks the layers unreadable only for the
    layers the workspace has.
*   **Demo mode.** A new demo risk list drives the part and the layers, matched to demo Macs and
    mobile devices, so it can be rendered (class 20). Demo mode does not offer Security Cloud
    metrics today (`docs/architecture/app-architecture.md:205`); this design adds Security Cloud
    to the demo's products, which turns on `securityCloudMetricsOffered`
    (`Services/WorkspaceStore.swift:308`), so the demo summaries gain Security Cloud figures for
    the existing metrics and the new Medium one.
*   **Change log.** The change-log design logs layer presence from `layers` (Decision 9): a
    transition between `record` and `noRecord` is a device change; the other states describe
    the source, not the device, and write no line that day.

### 3. The coverage row

**When it is drawn.** The workspace has an inventory (Jamf Pro or Jamf School) and at least one
layer that inventory can match: Protect for either inventory, Security Cloud for Jamf Pro only.
It sits above every part, so it reads the same whichever part is selected. On Jamf School,
Security Cloud is never a layer of the row; with Security Cloud present the row (or, without
Protect, the Security Cloud part) shows one caption: "Jamf Security Cloud cannot be matched on
Jamf School."

**Which layers count.** Every layer whose product is in the workspace and collected, whatever
Sidebar Visibility hides. Two admins of one workspace quote the same figures. A hidden part
loses only its switcher segment and its sidebar entry (owner ruling; device-work
Alternative J, `device-work-design.md:840-847`).

**Macs line.** Over the Macs in the device store (`platform == .macOS`, source Jamf Pro
computers or Jamf School). Each figure is the total of the query in the third column, and the
same query is its link (section 7). `L` is each counted layer; `rec(L)` is
`layerState(L, .record)`, `none(L)` is `layerState(L, .noRecord)`.

| Figure | What it counts | Query (with platforms `[.macOS]`) |
|---|---|---|
| Macs | all Macs in the store | none; the N every other Mac figure names |
| Managed | Macs whose `managed` reading is on, "of" the Macs whose reading is on or off (`Services/FleetDeviceConverters.swift:32`); "Not reported: n" beside it when some have none | `reading(.managed, .on)`; of: `anyOf([reading(.managed, .on), reading(.managed, .off)])` |
| Jamf Protect | Macs with a Protect record, "of" Macs in state record or no record | `rec(.protect)`; of: `anyOf([rec(.protect), none(.protect)])` |
| Jamf Security Cloud | Macs with a Security Cloud record, "of" Macs in state record or no record | `rec(.securityCloud)`; of: `anyOf([rec(.securityCloud), none(.securityCloud)])` |
| Every layer | Macs that are managed and have a record for each counted layer, "of" the Macs that report managed and are in state record or no record for each counted layer | denominator `D` = `anyOf([reading(.managed,.on), reading(.managed,.off)])` + for each L `anyOf([rec(L), none(L)])`; numerator = `D` + `reading(.managed, .on)` + each `rec(L)` |
| Missing a layer | the rest of the denominator | `D` + `anyOf([reading(.managed, .off)] + each none(L))` |
| Cannot be matched | Macs in state no identifier or ambiguous for any counted layer | `anyOf` of `layerState(L, .noIdentifier)` and `layerState(L, .ambiguous)` for each L; never in Missing a layer |

Every layer plus Missing a layer equals the denominator, because the predicates are ANDed and
`anyOf` is a plain OR (`Models/DeviceQuery.swift:20-23,131`) and each Mac in `D` is either
managed with every record or matches one branch of the `anyOf`. A Mac whose `managed` is not
reported, or that is not collected, no identifier or ambiguous for a counted layer, is in
neither. Every layer and Missing a layer are not drawn (a dash with the reason) when any counted
layer is not collected for every Mac.

**Mobile line** (Jamf Pro with mobile devices and Security Cloud): Mobile devices, Managed,
Jamf Security Cloud, Every layer, Missing a layer, Cannot be matched, defined as above with
platforms every value but `.macOS` and source Jamf Pro mobile. Never a Protect column: Protect is
Mac only. Jamf School mobile devices get no mobile line: Security Cloud cannot match them.

**Beside the counts.**

*   **Match rate, the other direction.** "Protect match: m of n Protect computers" from the
    store's `ProtectProCorrelation.matchedShare`; "Security Cloud match: m of n devices" from the
    store's `SecurityCloudCorrelation.matchedShare`, which is over Security Cloud's Macs and
    mobile devices together, so the line says "(all platforms)". Each names its own N. For the
    non-Apple rows, see Decision 12.
*   **Low match.** `MobileSummary.Share.isLowMatch`: of at least 5, met under half, the rule moved
    from `protectMatchRows` (`Services/ConfigDoctorService+Environment.swift:128-144`) so Config
    Doctor and this row share it. When a product's share is low, one line under the row: "Only m
    of n Security Cloud devices match this inventory, so "missing a layer" is more likely a
    matching problem than a missing product." The counts stay; no headline is drawn (Gap 2).
*   **Dates.** Jamf Pro (or Jamf School) inventory, Jamf Protect computers and Security Cloud
    risk list, each from `FileManager.snapshotDate(of:)` of the newest file of the kind the
    layer reads (`computers` through the store's existing date, `protect-computers`,
    `security-risk`). When two dates fall on different local days, one line: "Collected on
    different days. A Mac enrolled or removed in between can read as missing a layer." The
    Posture and Protect headers move to the same reader (Steps 7 and 8), so the page shows one
    time per source.
*   **Since when.** One caption: "Counts are as of each date. When a Mac lost a layer is not
    recorded yet." It is shown only while the change log has no layer history for a counted
    layer (Gap 1, Decision 9).

**Calculator.** One pure function, `SecurityCoverage.compute(devices:protect:securityCloud:dates:)`,
in a new `Services/SecurityCoverage.swift`. It builds each figure's `DeviceQuery` and counts it
with `DeviceQuery.count(in:resolved:)`, a new filter-only path that shares `apply`'s filter
(`Models/DeviceQuery.swift:18-23`) and does not sort, so a count and its list cannot disagree.
It is not written to the daily summary: no Trends line, alert or report reads it.

**Why the page can differ from Config Doctor and Trends.** The page's matches come from the
device store, which matches over `DeviceInventoryService.load` (computers merged with device
compliance, `Services/DeviceInventoryService.swift:21-50`) and judges inventory age by stamps.
Config Doctor and Trends read the daily summary, whose match runs over `cachedComputerRecords`
(`:971-983`) at the collect's time. On a workspace whose compliance data adds or drops Macs, the
two can differ by those Macs. The Protect part's match card carries one line saying so.

**Loading.** The row reads `workspace.fleetDevices`, the store Devices uses, through
`WorkspaceStore.loadFleetDevices()` (`Services/WorkspaceStore+Devices.swift:21`), called when
`PartHostView` appears. Until the store lands, the row shows the shared loading line in its place
and the part below draws as it does today. `compute` runs off the main actor, keyed on
`fleetDevices.revision`, and the row draws the last result.

### 4. The Security Cloud part, field by field

Shown when Security Cloud is in the workspace. Platforms covered: the ones `hardwareSpec.osType`
names, listed in the header ("Covers: macOS, iOS, iPadOS", in Jamf's words). The part reads the
store's `securityCloudRead`, correlation and devices; it has no loader of its own.

| Field | Shown | How |
|---|---|---|
| `guid` | No | Row identity only |
| `externalId` | No | The join key. Its result is the match card: matched, not matched, no identifier, ambiguous, repeated, as the Protect match card words them (`Views/ProtectView.swift:983-1003`) |
| `riskCategory` | Yes, the lead card | Rows counted by `SecurityRiskRow.riskCounts` (`Models/SecurityCloudSummaryFigures.swift:49-58`), the calculator the summary, Trends and alert keys use: trimmed and lower-cased, blanks not counted. One row per key present, labelled with the first spelling seen in the snapshot, with its count "of N rows"; rows with no category as "No risk category: n". Known keys first in a fixed order (high, medium, low, secured, secure), others after in alphabetical order. Never mapped to a number (`docs/superpowers/specs/2026-10-18-security-cloud-and-device-correlation-design.md:95-96`). Beside each row count, "m matched devices": the devices whose `securityCloud` category is that key, after the winning-row rule (section 2). The "m matched devices" figure opens Devices for those m (Decision 4) |
| `status`, `connectorState`, `deploymentState` | Yes | One table, "Other fields as Jamf reports them": a row per field and value with its row count. No grouping or rename. A field is promoted to its own card only after a real tenant collect shows its values (P16) |
| `lastDnsTraffic` | On the device page only | The date, "Last DNS traffic"; no age bands on the part (brief lines 27-28 rule out invented buckets) |
| `hardwareSpec.osType` | Yes | The header's platform list, and a row per value in the "Other fields" table |

*   **Over time.** The brief puts Medium and High over time on this part; this design moves the
    lines to Trends (Decision 8) and keeps one line here: "High: h · Medium: m on <date>", with
    "Open Trends". No chart on the part.
*   **Unmatched rows** are a count only. The reduced row keeps no device name, so they cannot be
    listed, and they are not in Devices.
*   **Colours.** Risk category rows carry the word; High and Medium use the status tones with a
    glyph and the word, because a category is a status. They do not use `Theme.Severity`, which
    is Protect's alert severity.

### 5. Protect part changes

| Change | From | Data it reads |
|---|---|---|
| Drop the deep dive: kill-chain card, per-device timeline, locked card, experimental badge | `Views/ProtectView.swift:19-20,43-45,56,93,106-109,216-224,285-332,390-440` | — |
| Agent versions shown to everyone | The deep dive's card (`:369-388`); counts per `version`, "Unknown" kept. It keeps its 8-row cap and adds "Showing 8 of M versions" as Recent Alerts does (`:609-610`). Its bar view, `killChainBar` (`:335`, used at `:382`), is kept and renamed `distributionBar` | `protect-computers` |
| Open alerts by age | New card beside "Open Alerts by Severity"; rules below | `protect-alerts` `created` and `status` |
| Macs with no Protect record: a linked count | The capped list (`:919-926`) becomes "n Jamf Pro Macs have no Protect record" opening Devices with `[.macOS]` + `layerState(.protect, .noRecord)`; the "Not in Jamf Pro" list stays (those computers are not in Devices) | The store's layer states |
| Match card from the store | The card (`:195,919-923,988`) reads the store's Protect correlation, not `ProtectProCorrelation.load`, so it equals the coverage row's Protect match. "Cannot be matched: n" is its own line | `workspace.fleetDevices` |
| Recent Alerts: open first, then severity, then newest, before the 50 cap | `:612-614` | — |
| Rule column (Decision 7) | Each alert row shows `analytics` as "Rule"; `eventType` moves to the second line | Decode `analytics` |
| Protect-only match card | "Collect Jamf Pro inventory…" becomes "This workspace has no Jamf Pro or Jamf School, so Protect computers are not matched to inventory." | `isProtectOnly` |
| Header date | Reads `FileManager.snapshotDate(of:)` for `protect-computers` | — |

**Open alerts by age.** An alert is open by `ProtectAlertRow.isOpen`
(`Engine/JamfCLIDecoder.swift:1235-1242`). `created` is a `String` (`:1215`), parsed with
`ISO8601DateFormatter` with fractional seconds, then without. The age is the alerts snapshot's
`snapshotDate(of:)` minus `created` (class 14, never today). Bands are `[lower, upper)`: up to 24
hours, 1 to 7 days, 7 to 30 days, 30 days or more. A `created` after the snapshot date counts in
"up to 24 hours"; an unparseable or missing `created` counts in "No date". With no snapshot date
the card reads "Not collected" with its reason.

**Severity order** (Recent Alerts sort and the severity card): High, Medium, Low, Informational,
then any other value in alphabetical order, then no severity. Compared trimmed and
case-insensitively; shown as written.

Alert counts open nothing: an alert carries a host name and no serial or UUID
(`Services/ProtectDashboardService.swift:322-323`), and a name never joins.

### 6. Decisions and the panel's gaps

#### Decision 1: one destination with parts, or three sidebar rows

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. One row, parts | Section 1 | Two new `Tab` cases, a host mapping, a switcher | A workspace with one product sees a part switcher (avoided: none for one part) |
| B. Three rows under a Security heading | Keep both rows, add `securityCloud` as a row | Smallest change | The coverage row has no single home; Protect stays apart from Posture |
| C. One screen, no parts, all products stacked | One long page | No switcher | Long pages; hiding one product's section is a new setting |

Decided (owner, 2026-12-13, as recommended): A, with no part switcher when one part is visible.

#### Decision 2: the experimental Protect deep dive

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Drop it; keep agent versions for everyone | Delete the kill-chain card, the timeline and the flag | Removes one experimental feature | Someone relied on the timeline; Recent Alerts and the workbook still list alerts by host |
| B. Move the timeline to the device page | Match alerts to the device by host name | One section | It breaks the identity rule (a name never joins); renamed or same-named Macs get the wrong alerts |
| C. Keep it behind the flag | No change | None | "Kill-Chain Stage" keeps labelling event types as kill-chain stages |

Decided (owner, 2026-12-13, as recommended): A. With `Feature.protect` gone the enum has no case; the
service, its test (`app/Tests/JamfReportsTests/ExperimentalFeatureServiceTests.swift`), the
Settings card (`Views/SettingsView.swift:18,77,1186-1243`) and `ExperimentalBadge`
(`Theme/Components.swift:883`, used only at `Views/ProtectView.swift:56` and
`Views/SettingsView.swift:1242`) are removed. The stored `experimentalFeatures` default is then
left unread; nothing deletes it. Docs that name the flag are found with
`rg -n "protect-deep-dive|Experimental Features" docs`.

#### Decision 3: the coverage row

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Build it now | Sections 2 and 3 | Pairs on the Security Cloud match; one calculator; one view | A low match makes "missing" look like exposure (mitigated by the match line and Gap 2) |
| B. Protect only now, Security Cloud later | Uses existing pairs | Less code | The row changes shape in a later release |
| C. Wait for the change log | — | None now | "It's the point" for four panel types goes unanswered |

Decided (owner, 2026-12-13, as recommended): A.

#### Decision 4: a Security Cloud risk filter on Devices

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. In this design | `DeviceField.securityCloudRisk`; a "Security Cloud risk" menu on Devices listing the categories present; a column when the workspace has Security Cloud | One field, one menu, one column | Categories differ by tenant (menu lists what is present) |
| B. In the device follow-up | — | None now | Risk counts on the part have nothing to open |

Decided (owner, 2026-12-13, as recommended): A.

#### Decision 5: a low Security Cloud match warning in Config Doctor

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Add it beside Protect's | `environment.security_cloud_match`, same rule (`Share.isLowMatch`) and summary read as `environment.protect_match` | One function, one row | On Jamf School: no match exists, so no row. With non-Apple rows on the list, it can warn daily (Decision 12) |
| B. Only the coverage row's line | — | None | An admin who never opens Security does not learn of it |

Decided (owner, 2026-12-13, as recommended): A, held until a tenant collect answers Decision 12.

#### Decision 6: an optional Security Cloud score factor

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Out of this design | — | None | — |
| B. Here, never in the defaults | A factor over matched Macs | Touches the score's calculator and its readers | Mixes Security Cloud's vocabulary into the Posture score |

Decided (owner, 2026-12-13, as recommended): A; it stays a separate item.

#### Decision 7: alert detail

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Severity, rule (`analytics`), device (host name), created, status by default; no user or path reader; no new alert export | Decode `analytics`; nothing else | One decoded field | A host name that is a person's name is shown, as today and as the workbook already exports |
| B. As A, plus host names hidden behind a switch | A display setting | A setting and its reader | The workbook still exports Host (frozen by the brief's Decided line) |

Decided (owner, 2026-12-13, as recommended): A. User and path stay unread: they are not in the
decoded or documented row, and if a later jamf-cli adds them, no reader picks them up. The
screen's only alert export is the severity chart PNG, which holds counts.

#### Decision 8: Trends

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Add Security Cloud Medium beside High; keep every existing line | Add `securityCloudMediumRisk`, read by a new `DailySummary.securityCloudMediumRiskCount` beside the High reader, with the same rule: a measured 0 once risk counts are recorded, absent before (`Models/SecurityCloudSummaryFigures.swift:15-19`). High exists (`Services/TrendStore.swift:443`); Security Cloud Devices and Matched, and the six Protect metrics (`Models/Models.swift:1151-1158`), stay. No `AlertMetric` is added: alert keys are frozen (`Services/MetricAlertEvaluator.swift:206-208`) | One metric | A tenant spells medium otherwise (the metric reads the lower-cased key "medium") |
| B. Medium and High only: add Medium, retire Security Cloud Devices and Matched | As A, minus two metrics | One metric added, two removed; saved score-card picks and Trends selections naming them drop | Someone charted the match rate |
| C. Also coverage over time | — | Needs the coverage row in the summary | The brief rules out summary changes |

Decided (owner, 2026-12-13, as recommended): A. The panel's "Medium and High over time only" is read
as the only new security lines, not as removing lines that ship today. In the platform lens
design this sits in the Jamf Security Cloud group.

#### Decision 9: layer presence in the device change log

From the conflict with the change-log draft:
that draft left every Jamf Protect fact out of the 3.0 log, and Gap 1 needs layer presence.

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Log presence, not versions | Two facts per device, `layer.protect` and `layer.securityCloud`, read from `FleetDevice.layers`; a change between `record` and `noRecord` is a `chg` line under the 20-device rollout rule; any other state skips that day's line. Protect connection, signature and agent versions stay out of 3.0 | Per-file readers for `protect-computers` and `security-risk` in the change-log step 2 (today `ProtectDashboardService.load(dataDir:)` reads the newest file only, `Services/FleetDeviceStore.swift:339`) | History starts the day the layer states exist; a day with no Protect or Security Cloud snapshot writes no layer line |
| B. No Protect facts in 3.0 | The change-log draft as written | None | "Since when" stays unanswered in 3.0 |

Decided (owner, 2026-12-13, as recommended): A. This design's section 2 lands before the change-log
step that writes layer lines; the log adds no second matcher. Jamf School: no Security Cloud
layer line; Protect only where the workspace pairs it.

#### Decision 10: the host mechanism

Hosting screens as parts is a 3.0 mechanism, not a Security one (owner ruling;
the sidebar brief).

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. General names, one user | `Tab.host`, `Tab.parts`, `PartHostView`, the visibility rules over `parts` (section 1); only Security has parts | No more code than B; names only | A later host needs a coverage-like header of its own (the `header` slot covers it) |
| B. Security only | `Tab.sidebarRow`, `SecurityView` | None now | The next merged destination copies the host or reworks Security |
| C. Move hosting to the sidebar design | — | Security waits for that design | Security cannot ship without it |

Decided (owner, 2026-12-13, as recommended): A.

#### Decision 11: the `layerState` predicate

`DevicePredicate` is `Codable` and part of saved and posted queries (`Models/DeviceQuery.swift:103-116`);
a new case is an owner decision (`.fieldMissing` is awaiting the owner).

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. One new case, `layerState(SecurityLayer, LayerState.Kind)` | Every coverage figure and its link (section 3); "no Protect record" is `layerState(.protect, .noRecord)`. The draft's `missingLayer` is dropped as the same test | One Codable case; an older build cannot open a saved query that uses it | A saved query is shared with an older build |
| B. Layer facts as readings | Two `DeviceFact` cases read as on/off, with not reported for no identifier or ambiguous | No predicate | "No identifier" and "ambiguous" collapse, and the reading's on/off reads as a value, not a match state |
| C. No link for layer counts | Counts only | None | The row's counts open nothing, against the Goals |

Decided (owner, 2026-12-13, as recommended): A.

#### Decision 12: Security Cloud match with non-Apple rows

`matchedShare` spans every risk-list row (P17). Android or BYOD rows would lower it for good,
fire the low-match line, suppress the headline and make Decision 5's row warn daily.

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. On screen, Apple rows only | The row's Security Cloud match and its low-match judgement count rows whose `osType` is macOS, iOS, iPadOS, tvOS or visionOS (compared case-insensitively), and show "n other-platform rows not counted" beside the rate | One filter on the store's rows | The screen's rate differs from the summary's, which counts all rows; the "Why the page can differ" line names it |
| B. Every row, as the summary | No change | None | A mixed tenant reads as a matching problem every day |

Decided (owner, 2026-12-13, as recommended): A. The summary does not change. Decision 5's Doctor row,
which reads the summary, waits for a tenant collect that shows whether such rows appear.

#### Decision 13: scope

Several pieces have their own callers and could ship apart: the Devices risk menu, column and
export column (Decision 4), the Config Doctor row (Decision 5), the Trends Medium metric
(Decision 8), the Rule column (Decision 7) and the alert-age card.

| Option | Mechanism | Cost | When it fails |
|---|---|---|---|
| A. Keep them here, tagged | Each step names the decision it depends on, so dropping one decision drops its step only | A larger change | Review covers more at once |
| B. Move them to one named follow-up | This design keeps hosting, the Security Cloud part, the coverage row, the deep-dive removal, the linked "no Protect record" count and the Recent Alerts sort fix | Two changes | The part's risk counts open nothing until the follow-up (Decision 4) |

Decided (owner, 2026-12-13, as recommended): A. The risk field stays with the part in either case,
because the part's counts link through it.

#### Gap 1: "Since when" (panel gap)

Answered by the change log's layer facts once it ships (Decision 9); until then the caption
stays. The caption "When a Mac lost a layer is not recorded yet" is shown only while the log has
no layer history for a counted layer. Every figure on this page is as of its snapshot.

#### Gap 2: the headline figure (panel gap)

Decided (owner, 2026-12-13, as recommended): "N of M Macs have every layer" is the coverage row's lead
figure, drawn only when every counted layer was collected and readable, no match is withheld, and
no match is low. Otherwise the row leads with the separate layer counts and no combined figure.
It is a count with its N and dates, not a score, and it goes nowhere else.

#### Gap 3: evidence for an insurer or auditor (panel gap)

The figures exist in exports that do not change:

*   **Workbook "Security Posture" sheet**: Total Computers and each control as "on (share)",
    for example "170 (100%)" (`Engine/CoreDashboard.swift:256-289,3945-3949`), in the "Security
    Posture" report template with the Protect sheets (`Engine/Templates/SecurityPostureTemplate.swift:11-37`).
*   **HTML report "Security controls" block** (`Engine/HtmlReport.swift:225-234`).
*   **Per-device evidence**: Devices filtered to a control off, exported to CSV.

Posture gets one footnote naming the three. No export is added or changed.

#### Gap 4: Jamf School unsupervised and lost mode (panel gap)

Supervised and managed counts are on the School Overview tiles
(`Views/SchoolDeviceTiles.swift:23-34`) and Fleet (`Views/FleetView+Mobile.swift:204-215`), as
"n of managed devices reporting"; the unsupervised devices are the rest, and Devices lists them
with `reading(.supervised, .off)`. Lost mode is not collected for Jamf School (P10); counting it
needs a new collect and is out of scope. The School Security destination (section 9) does not
repeat these counts.

### 7. What each count opens

| Count | Query it opens | Filter exists? |
|---|---|---|
| Coverage: Macs | `[.macOS]` | Yes |
| Coverage: Managed, not managed | `[.macOS]` + `reading(.managed, .on/.off)` | Yes |
| Coverage: each layer, record and no record | `[.macOS]` + `layerState(L, .record/.noRecord)` | **New** (Decision 11). `reading(.protectConnection, .notReported)` also matches a paired Mac with a blank status (`Services/FleetDeviceConverters.swift:172-176,191-192`), so it is not used |
| Coverage: Every layer, Missing a layer | the queries in section 3 | New cases inside existing combinators |
| Coverage: Cannot be matched | the query in section 3; help: "These devices carry no identifier to match on, or match the same product row as another device." | New |
| Security Cloud risk category, matched devices | all platforms + `field(.securityCloudRisk, key)`, carrying the shown figure as `ShownFigure.other` (`Models/DeviceQuery.swift:284-289`) | **New** (Decision 4) |
| Security Cloud other fields, OS type | none; help: "Counts Security Cloud rows, some of which match no device." | — |
| Protect: no Protect record | `[.macOS]` + `layerState(.protect, .noRecord)` | New (as above) |
| Protect: agent versions | none; same help as above | — |
| Protect: alerts by severity or age | none: alerts are not devices | — |
| Protect agent health rows | as today (`Views/ProtectAgentsCard.swift:42-45`) | Yes |
| Posture tiles and exposure rows | as today (`Views/SecurityPostureView.swift:282-285,306,488-491`) | Yes |

When a list from a linked count differs from the shown figure, the list's existing sentence
applies (device work section 7).

### 8. Empty and "not collected" states

| Product | State | What the part shows |
|---|---|---|
| Jamf Pro (Posture) | Loading, unreadable, no snapshot | As today (`Views/SecurityPostureView.swift:33-37,61-72,173-183`) |
| | `environmentComposition == .mobileOnly` | One line: "This workspace has no Macs. Posture covers Macs; mobile readings are on Fleet and Devices." Not the "No security snapshot yet" state |
| Jamf Protect | Not connected, connected with nothing collected, unreadable, data | As today (`Views/ProtectView.swift:74-99,234-283`) |
| Jamf Security Cloud | In the workspace, held until Confirm (`SharedConfigPin`) | "Jamf Security Cloud is not collected until its profile is confirmed in Config Doctor." |
| | Turned off in `jamf_cli.collect_skip` | "Turned off in collect_skip." |
| | Never collected | "No Jamf Security Cloud data yet. It arrives with the next collect." with the collect action |
| | Unreadable or undecodable | "The Security Cloud risk list could not be read: <reason>." with Refresh. Never "no data" (class 16) |
| | Collected, empty list | "Jamf Security Cloud returned no devices on <date>." A measured 0 |
| | Collected, inventory more than N hours older than the list | The part shows the counts; the match and the Security Cloud layer read "Not matched: the inventory is more than N hours older than this list" |

Coverage row: a layer whose source is in any state but "collected" shows the state's short
form in place of its count, and Every layer and Missing a layer are not drawn.

### 9. What each workspace sees

| Workspace | Security row | Parts | Coverage row |
|---|---|---|---|
| Jamf Pro only | Yes | Posture; no switcher; today's page | No |
| Jamf Pro + Protect | Yes | Posture, Jamf Protect | Macs: Managed, Jamf Protect |
| Jamf Pro + Security Cloud | Yes | Posture, Jamf Security Cloud | Macs and mobile: Managed, Security Cloud |
| Jamf Pro + both | Yes | All three | Macs: all three layers; mobile: Managed, Security Cloud |
| Jamf Pro, mobile only | Yes | Posture with the one-line state; Security Cloud first when present | Mobile line only, with Security Cloud |
| Protect only | Yes | Jamf Protect; no switcher. The Overview stays `ProtectView(asOverview: true)` | No: "Coverage against inventory is not possible: this workspace has no Jamf Pro or Jamf School." on the Protect part |
| Protect + Security Cloud, no inventory | Yes | Jamf Protect, Jamf Security Cloud | No: the same line on both parts |
| Security Cloud only | Yes (if onboarding allows the kind; not verified) | Jamf Security Cloud; no switcher | No: "Coverage against inventory is not possible: this workspace has no Jamf Pro or Jamf School." |
| Jamf School, no add-on | No (as today) | — | — |
| Jamf School + Protect | Yes | Jamf Protect (as today, now under Security) | Macs: Managed, Jamf Protect |
| Jamf School + Security Cloud | Yes | Jamf Security Cloud: counts only, match "Cannot be matched on Jamf School" | Not drawn: no layer the inventory can match |
| Jamf School + both | Yes | Jamf Protect, Jamf Security Cloud | Macs: Managed, Jamf Protect; caption "Jamf Security Cloud cannot be matched on Jamf School." |
| Demo mode | Yes | All three, from demo data | Yes |

The Security row never changes group or position between workspaces; it is absent only when no
part is offered or every offered part is hidden.

### 10. The device page

*   A **Jamf Security Cloud** section when `device.securityCloud` is set: risk category, status,
    connector state, deployment state, last DNS traffic, each as Jamf reports it, with the
    collect date.
*   On a device whose layer state is `noRecord`, the layer's section reads one line, "No Jamf
    Protect record for this Mac" (or "No Jamf Security Cloud record for this device"), instead
    of being absent. A device in state no identifier, ambiguous or not collected says that, with
    the reason's words.

### What does not change

One list, for the whole design: the collect and every snapshot format, `config.yaml`, the daily
summary and every number in it, alert keys, webhook cards, the workbook, the HTML report, PDF,
CSV folder output, command-line output and AI model input. The Posture part is today's Security
Posture screen except for the mobile-only state, one footnote and its header date reader.

## Risks

*   **A join problem reads as exposure.** Mitigation: match rates beside the row, the low-match
    line and Doctor row, "Cannot be matched" as its own count, and no lead figure when a match is
    low (Gap 2).
*   **Dates days apart.** Mitigation: each date shown; a line when they differ by day.
*   **A hidden screen reappears.** Mitigation: the part cases keep their stored identifiers and
    hidden bits; tests cover every stored name, including forced values.
*   **Sidebar row moves with the summary.** `environmentComposition` changes from day to day
    (`Models/EnvironmentComposition.swift:13-25`); it chooses only the default part, never
    whether the row is shown.
*   **Snapshot dates from mtime (a class, flagged).** Many screens read snapshot dates from file
    modification times:
    `rg -n "contentModificationDate" app/Sources/JamfReports/Services app/Sources/JamfReports/Views app/Sources/JamfReports/Models`
    finds 102 lines, some of them for backups and caches where mtime is correct. This design
    moves the Posture and Protect headers it hosts to `FileManager.snapshotDate(of:)`; the other
    sites need their own change and their own review of which are snapshot dates.
*   **Risk vocabulary unknown.** The category order is a display order over what is present; an
    unknown value is shown as written. The Medium metric reads the key "medium".
*   **Protect-only and School users lose the "Jamf Protect" row name.** Mitigation: the release
    notes say Jamf Protect moved under Security; links and hidden values keep working.
*   **Dropping the deep dive removes something someone used.** Mitigation: release notes; agent
    versions stay; alerts stay in Recent Alerts and the workbook.

## Alternatives Considered

### Alternative A: Reuse `Tab.securityPosture` as the row

*   **Pros:** no new `Tab` case for the row; its raw value already resolves.
*   **Cons:** Protect-only and Jamf School with Protect keep `.protectDashboard` without
    `.securityPosture` (`Services/WorkspaceStore.swift:1790-1796`).
*   **Reason for Rejection:** the row would be unavailable exactly where only Protect is present.

### Alternative B: A part setting stored apart from `hiddenTabs`

*   **Pros:** the row and its parts could have separate hidden values.
*   **Cons:** it duplicates `hiddenTabs`, needs a migration of stored and forced values, and is a
    second reader for one idea.
*   **Reason for Rejection:** the part cases already carry the hidden bits users stored.

### Alternative C: Protect missing as `reading(.protectConnection, .notReported)`

*   **Pros:** no new predicate.
*   **Cons:** a matched Mac with a blank connection status matches it too
    (`Services/FleetDeviceConverters.swift:191-192`).
*   **Reason for Rejection:** the count and the list would disagree.

### Alternative D: A second Security Cloud matcher for the device store

*   **Pros:** the store would not change `SecurityCloudCorrelation`.
*   **Cons:** two calculators for one match (class 1).
*   **Reason for Rejection:** the existing one gains pairs at the cost of two fields.

### Alternative E: Write coverage to the daily summary

*   **Pros:** gives Trends, alerts and "since when" with no more work.
*   **Cons:** changes the daily summary, which this design keeps unchanged (Non-Goals). The brief
    freezes the workbook, HTML report and command-line output (brief lines 30-31) but says nothing
    of the summary.
*   **Reason for Rejection:** a summary field is a stored format other readers would come to
    rely on, and "since when" belongs to the change log (Decision 9).

### Alternative F: Age bands for `lastDnsTraffic`

*   **Pros:** a quick view of devices that went quiet.
*   **Cons:** the bands would be invented.
*   **Reason for Rejection:** brief lines 27-28 rule out invented buckets; the date is on the
    device page.

## Non-Functional Requirements

### Privacy

*   **Shown by default** in Recent Alerts (Decision 7): severity (the `Theme.Severity` pill,
    unchanged), rule (`analytics`, newly decoded, comma-joined names as Protect writes them),
    device (the alert's `computer` host name, as today), created, status. `eventType` moves to
    the second line.
*   **Not read:** user, path, process or file fields. None is decoded today
    (`Engine/JamfCLIDecoder.swift:1209-1229`) or documented in the flattened row
    (`docs/architecture/jamf-cli-json-shapes.md:127-131`), and this design adds no reader, so a
    later jamf-cli that adds them shows nothing new.
*   **Exports:** the part adds no alert export. The severity chart PNG holds counts only
    (`Views/ProtectView.swift:537-548`). The workbook's alert sheet already writes Host and
    Analytics (`Engine/CoreDashboard.swift:2389-2399`) and is frozen by the brief.
*   **Host names** can contain a person's name. They are shown on screen as today; no new place
    receives them (no Devices link, no webhook, no AI input).

### Performance

*   **Budget.** `SecurityCoverage.compute` runs up to 14 counts. Budget: 50 ms at 6,000 devices,
    120 ms at 15,000 and 200 ms at 25,000, measured in a test over the large-fleet synthetic
    workspace's shape. Each count goes through `DeviceQuery.count`, which filters without
    sorting.
*   **Off the main actor.** `compute` runs in a detached task keyed on `fleetDevices.revision`;
    the row draws the last result.
*   **Store re-reads.** Adding `security-risk` to `stampKinds` means a Security Cloud collect
    reads the facts again (`Services/FleetDeviceStore.swift:108-118`), as a Protect collect does
    today. Opening Security waits on the store load where Devices already does; until then the
    part draws and the row shows the loading line.

### Localization

*   New strings go through `L()` and the catalog (Step 12). Product names, Jamf's category,
    status, connector and deployment values, and `analytics` names are shown as written and not
    translated. The layout test renders the page in each language at
    `PageScaffold.minSupportedWidth`.

### Rollout

*   Ships in 3.0 with the sidebar design. No setting, no flag.
*   Release notes: Security Posture and Jamf Protect are parts of a new Security row, with a new
    Jamf Security Cloud part; hidden settings and links keep working; the experimental Protect
    deep dive is removed and agent versions are shown to everyone.
*   Visual pass on the RC before merge to main (DRAFT items below).

## Detailed Implementation Plan

Paths are under `app/Sources/JamfReports/` unless they start with `app/` or `docs/`. Each step
lands with its caller or a test that exercises it, and names the decision it depends on in
brackets. Before each Swift commit: `swift build --build-tests`; before the PR: the
`class-sweep` skill over the diff.

### Declarations

```text
// Models/FleetDevice.swift
enum SecurityLayer: String, Codable, Hashable, Sendable   { protect, securityCloud }
enum LayerState: Sendable, Equatable                      { record, noRecord, noIdentifier, ambiguous,
                                                            notCollected(NotCollectedReason) }
extension LayerState { enum Kind: String, Codable, Hashable, Sendable
                       { record, noRecord, noIdentifier, ambiguous, notCollected }
                       var kind: Kind }
struct SecurityCloudFacts: Sendable, Equatable
    riskCategory, status, connectorState, deploymentState, osType: String?   // as written
    lastDnsTraffic: Date?
struct FleetDevice   // adds
    securityCloud: SecurityCloudFacts?
    layers: [SecurityLayer: LayerState]       // no entry: the layer does not apply
enum NotCollectedReason   // adds
    cannotMatch(String), inventoryOlderThanSource(hours: Int)

// Models/SecurityCloudSummaryFigures.swift
struct SecurityRiskRow   // adds guid, status, connectorState, deploymentState, osType: String?;
                         //      lastDnsTraffic: Date?
    static func read(dataDir: URL) -> SecurityRiskRead
enum SecurityRiskRead: Sendable, Equatable { rows([SecurityRiskRow]), notCollected(NotCollectedReason) }
extension DailySummary { var securityCloudMediumRiskCount: Int? }   // [D8]

// Services/DeviceCorrelation.swift
enum DeviceCorrelation.Match   // ambiguous([Int]) replaces ambiguous(Int)
struct ProtectProCorrelation    { ambiguousRecords: Set<Int> }       // adds
struct SecurityCloudCorrelation { pairs: [Pair]; ambiguousRecords: Set<Int> }   // adds
    struct Pair: Sendable { let rowIndex: Int; let recordIndex: Int }

// Models/DeviceQuery.swift
indirect enum DevicePredicate   // adds layerState(SecurityLayer, LayerState.Kind)   [D11]
enum DeviceField                // adds securityCloudRisk                              [D4]
struct DeviceQuery { func count(in: [FleetDevice], resolved: DeviceQueryInputs) -> Int }

// Models/MobileSummary.swift
extension MobileSummary.Share { var isLowMatch: Bool }   // of >= 5 && met * 2 < of

// Services/WorkspaceStore.swift
enum Tab   // adds security, securityCloud
    var host: Tab            // .security for the three parts, else self
    var parts: [Tab]         // [.securityPosture, .protectDashboard, .securityCloud] for .security
    static func defaultPart(of host: Tab, visibility: TabVisibility,
                            composition: EnvironmentComposition) -> Tab?

// Services/SecurityCoverage.swift
struct SecurityCoverage: Sendable, Equatable
    struct Figure: Sendable, Equatable { count: Int; of: Int?; query: DeviceQuery? }
    macs: Line?; mobile: Line?            // nil: line not drawn
    struct Line { devices, managed, protect?, securityCloud?, everyLayer?, missing?,
                  cannotMatch: Figure?; notCollected: [SecurityLayer: NotCollectedReason] }
    protectMatch, securityCloudMatch: MobileSummary.Share?
    otherPlatformRows: Int                // [D12]
    dates: [String: Date]; differentDays: Bool
    static func compute(devices: [FleetDevice], protect: ProtectProCorrelation?,
                        securityCloud: SecurityCloudCorrelation?, dates: [String: Date])
        -> SecurityCoverage

// Views/PartHostView.swift
struct PartHostView: View   { init(selection: Binding<Tab>) }
// Views/SecurityPostureView.swift, Views/ProtectView.swift, Views/SecurityCloudPartView.swift
//   each init adds header: AnyView? = nil, drawn first inside the PageScaffold content
// Views/SecurityCoverageRow.swift
struct SecurityCoverageRow: View { init(coverage: SecurityCoverage?) }   // nil: loading line
```

### Step 1: Security Cloud rows and their match carry devices [D3]

*   `Models/SecurityCloudSummaryFigures.swift` (Modify): decode the eight kept keys per field,
    `lastDnsTraffic` as a number or a string; add `read(dataDir:)` and `SecurityRiskRead`; `load`
    calls it. Why: the part and the store need the fields; class 16.
*   `Services/DeviceCorrelation.swift` (Modify): `Match.ambiguous([Int])`;
    `SecurityCloudCorrelation.pairs`, `ambiguousRecords` and the winning-row visit order;
    `ProtectProCorrelation.ambiguousRecords`. Why: per-device layer without a second calculator.
*   Tests:
    *   `SecurityCloudSummaryTests` (Modify): existing figures unchanged for the fixture.
    *   `SecurityCloudCorrelationPairsTests` (Create): pairs, duplicates counted once, a
        two-row device paired with its newest row, ambiguous not paired and in
        `ambiguousRecords`, Macs and mobile in one inventory, no pair on School.
    *   `SecurityRiskRowReadTests` (Create): missing, linked, oversize and undecodable file, and
        a non-string `lastDnsTraffic`. Fixture rows from `Fixtures/security-cloud/risk-list.json`,
        not new invented shapes.
    *   `DeviceCorrelationTests.swift:53` (Modify): the ambiguous case carries positions.

### Step 2: The device record gets both layers [D3]

*   `Models/FleetDevice.swift` (Modify): the declarations above.
*   `Services/FleetDeviceStore.swift` (Modify): `Source.securityCloud`, `Source.maxCacheAgeHours`,
    `stampKinds` + `security-risk`, `Facts.mobileUDIDs` in the rich loop (`:418-424`), the
    Security Cloud read and correlation over the store's own record list, both attaches in the
    verdict pass, both withheld by the stamp rule.
*   `Engine/ReportEngine+EnvironmentFinalize.swift` (Modify): `staleInventoryKind` internal.
*   `Services/FleetDeviceConverters.swift` (Modify): `attachSecurityCloud`, the Protect pattern;
    `attachProtect` also sets `layers[.protect]` by the precedence in section 2.
*   `Views/DeviceListText.swift` (Modify): `reasonText` words the two new reasons (`:166-176`).
*   `Models/DemoData+SecurityCloud.swift` (Create) and the demo environment's products: demo
    risk rows matched to demo Macs and mobile devices. Why: demo renders (class 20); demo reads
    never touch the Mac (class 10).
*   Tests: `FleetDeviceStoreTests` (Modify): each layer state, the precedence, School, the light
    mobile list, demo, and withholding at fixed stamps (inventory 49 hours older than the list
    with a 48-hour limit is withheld; 47 is not).

### Step 3: Predicate, field and count path [D11, D4]

*   `Models/DeviceQuery.swift` (Modify): `DevicePredicate.layerState`, `DeviceField.securityCloudRisk`
    (compares trimmed and lower-cased), `DeviceQuery.count(in:resolved:)` sharing `apply`'s
    filter; Codable round-trip.
*   `Views/DeviceListText.swift` (Modify): the filter line's words for the new predicate and field.
*   Tests: `DeviceQueryTests` (Modify) for each case, including a paired Mac with a blank Protect
    status (state record) and a device with no identifier (not no record); `count` equals
    `apply(...).total` for every case.

### Step 4: Hosting [D1, D10]

*   `Services/WorkspaceStore.swift` (Modify): `Tab.security`, `Tab.securityCloud`, their labels,
    symbols and `isCoreTab` (non-core); `host`, `parts`, `defaultPart`; `navGroups`; `schoolTabs`
    unchanged; `limited(to:)` per section 1; `TabVisibility` host rules; `nextVisibleTab` and
    `previousVisibleTab` map through `host`.
*   `App/ContentView.swift` (Modify): routes the part cases to `PartHostView`; resolves `.security`
    to its default part at `:209` and on sidebar selection; title from `tab.host.label`; kicker
    for `.securityCloud`.
*   `Views/PartHostView.swift` (Create): switcher, header slot fill; hosts `SecurityPostureView`,
    `ProtectView` and `SecurityCloudPartView`.
*   `Views/Sidebar.swift` (Modify): highlight `tab.host`.
*   `Views/SettingsView.swift` (Modify): `toggleableGroups` expands a host into its part rows.
*   `Views/OverviewView+Detail.swift` (Modify): Security Cloud cards open `.securityCloud`.
*   Tests, new cases:
    *   `TabVisibilityTests`: one case per section 9 row; stored and forced hidden values for
        both old identifiers; a stored `security` keeps no bit; `toggle(.security)` does
        nothing; `isVisible(.security)` follows its parts.
    *   `LegacyTabTests`: `Tab.resolving` for every name; `navigateToTab` to a hidden or
        unavailable part refused with today's wording.
    *   `KeyboardNavigationTests`: Cmd-[ and Cmd-] from each part.
    *   `SidebarVisibilityListTests`: three part rows under "Security", no `.security` row.
    *   `PartHostViewTests` (Create): no switcher with one visible part; a segment per visible
        part otherwise.
*   Existing tests that change (`rg -n "Tab\.allCases|sidebarOrder" app/Tests`, outside
    `_quarantine/`):
    *   `KeyboardNavigationTests.swift:143-147`: the invariant becomes "every Tab except
        `.onboarding` and the part cases".
    *   `LegacyTabTests.swift:20,29`: unchanged loop; the hidden filter excludes hosts.
    *   `SidebarVisibilityListTests.swift:12`: hideable excludes hosts and includes the parts.
    *   `TabVisibilityTests.swift:11,105`: the all-visible loops include the two new cases.
    *   `EnvironmentProductsTests.swift:9,72`: expected sets per kind gain `.security` and lose
        `.securityCloud` where Security Cloud is absent.
    *   `DemoDataEnvironmentTests.swift:72-75`: demo keeps every case.
    *   `SchoolWorkspaceTests.swift:51,64`: the Jamf Pro workspace sees every case; School sets
        gain `.security` only with an add-on.
    *   `LocalizationSidebarWidthTests.swift:25`: the two new labels fit.
    *   `LocalizationLayoutTests.swift:117-121`: renders each part through the host.
    *   `GettingStartedChecklistTests.swift:86`: raw values gain two.
*   DRAFT, needs visual verification (layout primitives change).

### Step 5: Coverage row [D3, D12, D14]

*   `Services/SecurityCoverage.swift` (Create): the calculator (section 3); dates through
    `FileManager.snapshotDate(of:)`.
*   `Models/MobileSummary.swift` (Modify): `Share.isLowMatch`, the rule moved from
    `protectMatchRows`.
*   `Views/SecurityCoverageRow.swift` (Create): the row; links; captions; percentages through
    `PercentFormat`.
*   Tests: `SecurityCoverageTests` (Create): every figure equals `apply(...).total` of its link;
    Every layer plus Missing a layer equals the denominator; an unmanaged, ambiguous Mac and a
    Mac with `managed` not reported are in neither; hiding a part changes no figure; Every layer
    absent when a layer is not collected; cannot-be-matched kept out; dates on different days;
    School and mobile lines; low match; non-Apple rows left out of the match; the row's Protect
    match equals the Protect part's card; the performance budget.
*   DRAFT, needs visual verification.

### Step 6: Security Cloud part [D3]

*   `Views/SecurityCloudPartView.swift` (Create): section 4; empty states (section 8); reads the
    store; drawn through `ScreenLoad.paint` (class 18).
*   Tests: `SecurityCloudPartTests` (Create): category order and unknown values; blank category;
    matched devices per category after the winning-row rule; empty list is 0, missing file is
    not; unreadable state.
*   DRAFT, needs visual verification.

### Step 7: Protect part [D2; D7 for the Rule column; D13 for the age card]

*   `Views/ProtectView.swift` (Modify): section 5; delete `:285-332` and `:390-440`, keep
    `killChainBar` as `distributionBar`; `header` slot; match card from the store; header date.
*   `Engine/JamfCLIDecoder.swift` (Modify): `ProtectAlertRow.analytics`.
*   `Services/ProtectDashboardService.swift` (Modify): drop `killChainBuckets` and
    `alertTimeline`; add open-alert age bands and the severity order; snapshot date through
    `FileManager.snapshotDate(of:)`.
*   `Services/ExperimentalFeatureService.swift` (Delete), `Views/SettingsView.swift` (Modify:
    remove `:18,77,1186-1243`), `Theme/Components.swift` (Modify: remove `ExperimentalBadge`).
*   Tests:
    *   `ExperimentalFeatureServiceTests.swift` (Delete).
    *   `ProtectViewTests.swift` (Modify: the cases at `:5-55` built around
        `ExperimentalFeatureService` become agent-versions-shown cases).
    *   `ProtectDashboardServiceTests.swift` (Modify: `:383-453` kill-chain and timeline cases
        removed; age bands at fixed dates across each edge, a future date, an unparseable date,
        no snapshot date; recent-alert order before the cap; severity order with unknown
        values).
    *   `DemoDataSecurityTests.swift` (Modify: `:266,289` no longer read the deep dive).
    *   Protect-only match line; "Showing 8 of M versions".
*   DRAFT, needs visual verification.

### Step 8: Posture part [D1]

*   `Views/SecurityPostureView.swift` (Modify): mobile-only state; evidence footnote; the
    `header` slot; "Covers: macOS" in the header.
*   `Services/SecurityPostureService.swift` (Modify): snapshot date through
    `FileManager.snapshotDate(of:)` (`:179-182`).
*   Tests: mobile-only composition shows the line, not the empty state; the header date from the
    stamp.

### Step 9: Device page and Devices [D4, D13]

*   `Views/DevicePageView+Sections.swift` (Modify): section 10.
*   `Views/DeviceListView+Filters.swift`, `Views/DeviceListView+Table.swift`,
    `Models/DeviceColumns.swift` (Modify): the risk menu and column.
*   `Services/DeviceExport.swift` (Modify): the column in the list export, in English.
*   Tests: page sections per layer state; filter round-trip; export column.

### Step 10: Config Doctor [D5, D12, D13]

*   `Services/ConfigDoctorService+Environment.swift`, `Services/ConfigDoctorService.swift`
    (Modify): `securityCloudMatchRows`, using `Share.isLowMatch`; Protect's row uses it too.
*   Tests: the Protect row unchanged; the Security Cloud row fires and stays quiet at the edges;
    no row on Jamf School.

### Step 11: Trends [D8, D13]

*   `Models/SecurityCloudSummaryFigures.swift`, `Models/Models.swift`, `Services/TrendStore.swift`,
    `Engine/ChartPalette.swift`, `Models/OverviewLayout.swift`, `Views/OverviewView+Detail.swift`
    (Modify): `securityCloudMediumRiskCount`, `securityCloudMediumRisk`, lower is better, offered
    with the other Security Cloud metrics. No `AlertMetric`.
*   Tests: series from summaries with and without risk counts; 0 once recorded with no "medium".

### Step 12: Strings and documents

*   `app/scripts/sync-strings.zsh --prune-stale`; translate new keys with
    `app/Localization/glossary.md`. Product names and Jamf's values are not translated.
*   `CHANGELOG.md` (Unreleased: Changed, Removed), `docs/architecture/app-architecture.md`, and
    the wiki pages that describe these screens, found with
    `rg -ln "Security Posture|Jamf Protect" docs/wiki`.

### Verification Plan

*   **Static Analysis:** `swift build --build-tests` on the host and in the macOS 15 / Xcode 16.4
    VM; the `class-sweep` skill over the diff before the PR.
*   **Test Coverage:** the tests named in each step; filtered `swift test` per step; the full
    suite before the PR.
*   **Layout:** `JRC_L10N_LAYOUT=1 … swift test --filter LocalizationLayoutTests`: Security with
    one, two and three parts, dark, demo mode and the School demo, at
    `PageScaffold.minSupportedWidth`.
*   **Integration:** the `verify` skill: the workbook and HTML report are unchanged for the
    committed fixtures.
*   **Manual:** every coverage count opened in Devices equals its figure; each workspace kind in
    section 9; CUJs 1-9.

--------------------------------------------------------------------------------

*Draft by the controller session, 2026-12-13. See the review.*
