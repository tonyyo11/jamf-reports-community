# Device work: one device row, one list that every linked count opens, one page

*   **Author:** Tony Young
*   **Status:** Proposed (drafted 2026-12-10; revised after two reviews and one re-audit 2026-12-10; the fixes from the re-audit are not reviewed)
*   **Date:** 2026-12-10

--------------------------------------------------------------------------------

## Overview

The app reports on Apple devices managed by Jamf Pro or Jamf School, with optional Jamf Protect
and Jamf Security Cloud data. It collects on a schedule, keeps the collected data as snapshot
files in the workspace, and keeps one *daily summary* file per collected day.

Today a device appears on at least six screens, and each screen has its own row, its own
columns and its own rule for which devices it lists. A count on a tile often has no list behind
it. This design replaces that with four connected pieces:

1.  One **device row** used wherever devices are listed.
2.  One **device list** over every platform in the workspace, with the platform as a filter.
    Offline Outreach, the Jamf Protect computer list and Recent Activity remain as lists with
    their own purpose; they draw the same row.
3.  **Needs attention** as a filter on that list, and every device count that a filter can
    reproduce linking to the list filtered to those devices.
4.  One **device page** per device.

It also changes the sidebar. Overview stays. Fleet Overview becomes **Fleet** (what the fleet is
made of). Computers, Mobile Devices, the Jamf School Devices screen and Device Lookup become one
entry, **Devices** (find one device or list many).

All of it ships in 3.0. Nothing here changes 2.13, whose design promised to move, rename and
hide no screen.

Two related pieces are separate designs, also for 3.0, and are not specified here:

*   **A per-device timeline** and the change log behind it.
*   **A platform lens** on Overview and Trends, with Trends buttons grouped by platform.

Jamf School and Jamf Pro workspaces get every piece in this design. Where Jamf School collects
less, the design says what a School workspace shows instead; it does not show an empty control.

## Terms

| Term | Meaning |
|---|---|
| Platform | macOS, iPadOS, iOS, tvOS, visionOS or watchOS, as the device reports it. |
| Workspace | One organisation's set of connections and collected data. What it holds depends on the products connected: Jamf Pro or Jamf School (never both in one workspace), or Jamf Protect only (Jamf Protect with no device-management server). Section 11 has the table. |
| Snapshot | A file of collected rows, as jamf-cli printed them, kept in the workspace. |
| Daily summary | One file per collected day holding fleet figures (counts and shares). It holds no per-device rows. Alert rules, webhooks, Trends and both reports read it. |
| Device list | The new all-platform list on the Devices screen. |
| Device row | The new shared row. |
| Device page | The new per-device page a row opens. |
| Last contact | The newest date on which the device is known to have talked to its server. |
| Stale basis | The workspace setting that says which Mac dates count for staleness: last check-in, last inventory update, or both. |
| Stale | A device the workspace's stale rule (a day count, 30 unless changed, and for Macs the stale basis) judges out of contact. In the device list, a Mac with no Jamf binary is not listed as stale; it is listed under "No Jamf binary". |
| Needs attention | A device that matches at least one of the per-device checks the app already has for its platform (section 5). |
| Group by field | A field of the device record that sorts devices into named groups: department, building, site, or a Jamf School location. |
| Not collected | The workspace has no data for a figure or column. Different from zero and from "not reported by this device". |
| Query | The list's whole state as one value: platforms, filters, search text, grouping and sort. A link to the list carries a query. |
| Issues block | The Overview section (since 2.13) that lists fleet figures over a level the admin set. |
| Level | The value at which a fleet figure counts as an issue, set per figure by the admin. |
| Collecting line | The Overview line that says when data was last collected and whether a collect is running. |
| Offline Outreach | The existing screen for contacting the users of Macs that are out of contact. |
| Health Audit | The existing screen of management checks (contact gap, management findings, prestage, command health). |
| Prestage | A Jamf Pro enrollment profile assigned to a device before it is set up. |
| ADE | Automated Device Enrollment. |
| NFR tenant | A not-for-resale Jamf test server. |

Other screen names used here (score cards, "what changed", Recent Activity) are specified in the
2.13 design "Overview morning checks" under `docs/superpowers/specs/`.

## The Problem

*   **Six lists, six shapes.** Computers, Mobile Devices, Jamf School Devices, the Jamf Protect
    Computers list, Offline Outreach and Recent Activity each draw a device their own way. The
    same Mac shows different columns and a different "last seen" on different screens. A person
    has to know which screen holds which platform and which rule.
*   **Counts with no list.** The Jamf School Overview's device-health lines, the per-version
    counts under "Actively Exploited Vulnerabilities", and most issue rows give a number and no
    way to see the devices. A number that cannot be opened cannot be acted on.
*   **Zero, a dash and "Not reported" look the same.** "0.0% on current", "—" and "Not reported"
    sit side by side. A reader cannot tell a real zero from data the workspace never collected
    or a screen that needs an add-on product.
*   **Six words for one idea.** "Stale", "Dormant", "Inactive", "Offline", "Contact gap" and
    "Binary missing" name related states. The stale threshold is not shown on the device
    screens, and last check-in is coloured only when very old.
*   **No grouping the admin's way.** There is no breakdown by department, building, site or
    School location, so "which department is behind" has no answer. On a Jamf School workspace
    many devices are named "iPad" and cannot be told apart in a list.
*   **Every row asks for action.** On a fleet where most devices are long out of contact, every
    row says the same thing. Long tables lead with the oldest or emptiest rows, not with what
    needs action.

Two more problems belong to the two separate designs named in the Overview: the wrong platform
leading on Trends, and no history for one device.

## Goals

*   **One row.** Every screen that lists devices draws them with the same row component: name,
    platform, serial number, OS version, last contact, and the flags that apply to that
    platform. A cell is blank only when the column does not apply to that row's platform; it is
    never a dash. Check: no view outside the row component lays out a device's name, serial and
    last contact itself.
*   **One list that every linked count opens.** The Devices screen lists every device in the
    workspace from collected data, filterable by platform. A workspace with one platform shows
    no platform filter.
*   **Every count a filter can reproduce opens its devices.** Section 7 lists each device count
    in the app with the query it opens, and each count that does not open a list with the
    reason. Check: for each linked entry, the number of rows in the opened list equals the count
    shown, or the list states the difference and its cause in one sentence.
*   **Needs attention is a filter**, not a screen. With the filter on, the list sorts by what
    needs action first and states each row's reason in words. When no device matches, the list
    says so in one line.
*   **Three different words for three different states.** The row and the device page show "0"
    only for a measured zero, "Not reported" only for a device that sent no value, and "Not
    collected" with the reason otherwise.
*   **Last contact reads one way.** Every screen takes a device's stale age from the same
    existing function, and the list's stale filter states the workspace's rule in words, with
    the number of days.
*   **Group by.** One "Group by" control lists only the fields for which the workspace has at
    least two distinct non-empty values. With no such field the control is not drawn. Devices
    with an empty value form a "Not set" group. Each group header shows "n of N" devices.
*   **A device page.** A row opens one page for that device: what is known now, and where each
    value came from and when.
*   **Specified up to about 25,000 devices per source.** That is the size at which one Mac
    snapshot reaches the 256 MB limit the app reads today. Larger fleets are a named follow-up.
*   **Export what is shown.** The list exports the rows as filtered, grouped and sorted, to CSV,
    in English.
*   **Every workspace kind, stated per piece.** Section 11 states what each kind of workspace
    gets. Where one gets less, it says which collected data is missing.
*   **Saved settings resolve.** A saved hidden-screen value that names Mobile Devices, Jamf
    School Devices or Device Lookup is read and dropped. A link or getting-started step that
    names one opens Devices. Devices cannot be hidden. The release notes say that hiding Mobile
    Devices or Device Lookup no longer has an effect.

## Non-Goals

*   Regrouping the rest of the sidebar (Config, Customize, Data Sources, Settings; the 30-plus
    entries). That is the 3.0 sidebar design.
*   Changing the Overview's collecting line or issues block, beyond making their counts open the
    list. They are specified in the 2.13 design "Overview morning checks".
*   **Any change to the daily summary.** Its stale Mac count, its totals and its shares stay as
    they are, so no alert rule, webhook message, Trends line, workbook or HTML report number
    moves.
*   **Any change to share denominators** (FileVault, passcode, activation lock). This design
    links counts; it does not recompute shares.
*   A per-device timeline and its change log; a platform lens and grouped Trends. Separate 3.0
    designs.
*   Links that hand the list a fixed set of device IDs (compliance bands, DDM status, extension
    attribute values, per-title patch failures). Those counts stay unlinked for now.
*   A Devices or Fleet entry for a Jamf Protect-only workspace.
*   Fleets above about 25,000 devices per source.
*   Scores: the security score, the Stability index, and Jamf Protect figures that cover part of
    the fleet reading as fleet-wide.
*   A roll-up across workspaces, and generating reports for many workspaces at once.
*   A first-run checklist.
*   Grouping Jamf School devices by class or device group. The collected data ties no device to
    either: a `school devices list` row has no location, class or group field, and groups and
    classes carry only a member count (`app/Tests/JamfReportsTests/SchoolRows.swift:15-31`). It
    needs a new collect, probed on a School tenant first, and is its own design.
*   New collects of any kind. Everything here reads data already collected.
*   Any change to 2.13.
*   A new per-device rule set, and any new `config.yaml` key.
*   Folding Offline Outreach into the Devices screen. It keeps its sidebar entry and draws the
    shared row.
*   Listing Jamf Protect computers that match no managed device in the Devices list. They stay
    on the Jamf Protect screen.
*   Changes to the layout, wording or numbers of the workbook, HTML report, PDF, command-line
    output or webhook messages. An "audit-evidence export" is not in this design; the list
    export is.
*   Remote actions on a device (lock, wipe, send a command). The app reads; it does not manage.

## Open Questions

*   **Grouped-table speed.** Apple's documentation confirms the control (section 4). How fast a
    grouped table is at 25,000 rows is not measured. If it misses the limit in the
    Non-Functional Requirements, the fallback is an ungrouped table with the group as a column.
*   **Mobile site.** The site ID was absent in the one NFR tenant collect checked, so the match
    to site names is tested against a synthetic row until a tenant with mobile sites is checked.

## Critical User Journeys (CUJs)

### CUJ 1: A count opens its devices

*   **Given**: A Jamf Pro workspace. The Mobile Devices card on the Overview shows "Jailbroken: 3".
*   **When**: The admin clicks the count.
*   **Then**: The Devices screen opens filtered to that reason and lists 3 devices in the shared
    row. The filter is stated in words. Clearing the filter shows the whole fleet.

### CUJ 2: A summary figure and its list differ

*   **Given**: The Overview's issues block shows a stale row with a count of 14. Three of those
    Macs have no Jamf binary.
*   **When**: The admin clicks the count.
*   **Then**: The list shows 11 stale Macs and one sentence: the Overview counts 14, this list
    shows 11, and 3 more are out of contact with no Jamf binary and are listed under that
    reason.

### CUJ 3: What should I act on today

*   **Given**: A fleet where 300 of 500 Macs have been out of contact for months.
*   **When**: The admin opens Devices and turns on Needs attention.
*   **Then**: The list does not lead with 300 identical rows. Devices are grouped by reason, each
    device listed once under its most severe reason, and each group's header shows the number
    of rows under it. Groups over 25 rows open collapsed. With nothing matching, one line says
    so.

### CUJ 4: Which department is behind

*   **Given**: A Jamf Pro workspace whose Macs carry four departments, and whose buildings are
    all empty.
*   **When**: The admin opens Group by.
*   **Then**: Department is offered and Building is not. Choosing Department groups the list,
    with a "Not set" group for Macs that have none, and each header shows "n of N".

### CUJ 5: A workspace with no grouping data

*   **Given**: A workspace where no device has a department, building or site.
*   **When**: The admin opens Devices.
*   **Then**: No Group by control is drawn, and nothing says a feature is missing.

### CUJ 6: Jamf School

*   **Given**: A Jamf School workspace of 400 iPads and two Macs, many named "iPad".
*   **When**: The admin opens Devices.
*   **Then**: The list uses the same row, with serial number and model shown so same-named iPads
    can be told apart. Columns School does not collect are absent. Group by offers Location only
    if ADE data ties devices to at least two locations. The sidebar shows Fleet.

### CUJ 7: One device

*   **Given**: A Mac the admin knows by its user's name.
*   **When**: The admin searches Devices for the user and opens the row.
*   **Then**: The device page shows each current value with its source and the day it was
    collected, the reasons it needs attention, and its groups. "Refresh from server" asks Jamf
    Pro for live values.

### CUJ 8: Zero is not "not collected"

*   **Given**: A workspace that has never collected patch data and has no Jamf Protect.
*   **When**: The admin reads the list and a device page.
*   **Then**: Patch reads "Not collected" with the reason. No Jamf Protect column or section is
    drawn. Nothing reads "0.0%".

### CUJ 9: Upgrade with hidden screens

*   **Given**: An install where the user hid Mobile Devices and kept Computers.
*   **When**: The app updates.
*   **Then**: The sidebar shows Devices, listing Macs and mobile devices. The saved hidden value
    for Mobile Devices is read without error and has no effect. The release notes say so.

### CUJ 10: Export

*   **Given**: The list filtered to stale iPads, grouped by department.
*   **When**: The admin exports.
*   **Then**: A CSV holds exactly those rows, in that order, with a column for the group, English
    headers, and the collected date.

### CUJ 11: Jamf Protect only

*   **Given**: A workspace with Jamf Protect and no device-management server.
*   **When**: The admin opens the app.
*   **Then**: The sidebar has no Devices and no Fleet entry. The Jamf Protect screen lists every
    Protect computer in the shared row, with no 50-row cap.

## Technical Plan (Architecture)

Paths are under `app/Sources/JamfReports/` unless they start with `app/` or `docs/`. The first
and last subsections are unnumbered: they frame the numbered ones.

### What exists and is reused

| Piece | Where | Used for |
|---|---|---|
| Mac record and its merge | `DeviceInventoryRecord` (`Models/Models.swift:498`), `DeviceInventoryService.load` (`Services/DeviceInventoryService.swift:21`) | Source of Mac devices |
| Jamf Pro mobile rows | `MobileDeviceInventoryItem` (`Engine/JamfCLIDecoder.swift:1008`), `MobileFleetService.load` (`Services/MobileFleetService.swift:511`) | Source of mobile devices |
| Jamf School rows | `SchoolFleetService.Device`, `DEPDevice` (`Services/SchoolFleetService.swift:19,53`), `SchoolDeviceDetail` | Source of School devices; ADE location |
| Jamf Protect rows and their match | `ProtectComputerRow` (`Engine/JamfCLIDecoder.swift:1207`), `ProtectProCorrelation.build` over `DeviceCorrelation` (`Services/DeviceCorrelation.swift:8,87`), `ProtectAgentHealth` | Protect facts on a matched device; the Protect screen's list |
| Stale rule | `StaleRule.age(of:now:)`, `isStale(_:now:)`, `wholeDays(from:to:)`, `StaleInputs`, `StaleAge` (`Models/StaleRule.swift:128-165`) | The one stale judgment (section 3) |
| Mac states | `ContactGap`, `BinaryMissing`, `NeverInventoried`, `ManagementHealth` (`figures[finding].records`), `RiskScoringService` | Attention reasons |
| Mobile findings | `MobileFinding` (`Models/MobileFinding.swift:9`) | Attention reasons |
| Readings already decided elsewhere | `SecurityControlPolicy.reading`, `OSVersionName.isMeasured`, `PatchStatusService` | The state of a reading (section 2) |
| Mac filters | `DeviceFilter` and `buildRows` (`Views/DevicesView.swift:74`, `Views/DevicesView+List.swift`) | Become predicates of the query |
| Change links | `ChangeFilter` (`Models/ChangeFilter.swift:64`), `ChangeFilterResolver.resolveAll` | Stay; become one predicate of the query |
| Link delivery | `.navigateToTab` handling in `App/ContentView.swift`, `TabVisibility.navigationRefusal` | Carries a query instead of four pending values |
| ID-to-name match for department and building | `resolvingLocationNames` (`Engine/HtmlReport.swift:963-992`) | Moved to a shared function (section 6) |
| Platform classification | `DevicePlatformBreakdown`, `classifyFormFactor`, `PlatformOverview` | Platform of a device |
| Live device detail | `CLIBridge.deviceDetailWithProvenance`, `mobileDeviceDetailWithProvenance`, `DeviceDetail` | Device page "Refresh from server" |
| Product gate for a live Jamf Pro call | `EnvironmentProfiles.proCommandRefusal` | "Refresh from server", "Look up on the server" |
| Sidebar by workspace kind | `TabVisibility.limited(to:)` (`Services/WorkspaceStore.swift:1771-1791`) | No Devices or Fleet entry for Jamf Protect only |
| Cached search index | `DeviceLookupIndex` (`Services/DeviceLookupIndex.swift:22`) | Replaced by search over the device store; its ID fallback is kept |
| CSV helpers | `StaleDeviceService.csvField`, `csvQuoted`, `formulaGuarded`; `Localization.english` | Export |
| Bounded reads | `BoundedFile.inventoryLimit`, 256 MB (`Services/BoundedFile.swift:148`) | The size ceiling |

### 1. One device record

A new value type, `FleetDevice`, in `Models/FleetDevice.swift`. The row, the list, the device page
and the export see only this type. Each source converts its own record into it; the source
records keep their shape.

```text
FleetDevice
  key            one tagged identifier per source, matched exactly:
                 "udid:<lowercased>" for Macs and Jamf Pro mobile, "serial:<lowercased>" for
                 Jamf School, "id:<source>:<server ID>" when the preferred value is absent
                 (Jamf Pro numbers computers and mobile devices apart, so a server ID alone
                 can name a Mac and an iPad); a key already taken in the list gains "#2",
                 "#3" (rows with no usable ID, a serial listed twice)
  source         jamfProComputer | jamfProMobile | jamfSchool
  platform       macOS | iPadOS | iOS | tvOS | visionOS | watchOS | unknown
  name, serial, model, osVersion, user, assetTag, enrollmentMethod
  lastContact    date, and which date it is (check-in, inventory)
  staleAge       StaleAge from the existing function (section 3): days, never, or nil when the
                 source gives nothing to judge or the Mac has no Jamf binary
  managed, supervised
  readings       per-platform facts, each a Reading (section 2):
                 Mac:    FileVault, SIP, firewall, Gatekeeper, bootstrap token, patch failures
                 mobile: passcode, data protection, activation lock, jailbreak, shared iPad
                 School: enrol type, battery, capacity
  protect        when a Jamf Protect computer matches: connection, plan, signatures, agent version
  groups         department, building, site, location (each a name or nil)
  reasons        attention reasons that apply (section 5), most severe first
  sourceID       the server's ID, for links and the live call
  collected      the date of the snapshot this device came from
```

`staleAge` and `reasons` are verdicts: they depend on the workspace's rules as well as on
collected facts. The store keeps the two apart.

```text
FleetDeviceStore   (Services/FleetDeviceStore.swift, @MainActor, @Observable)
  devices        [FleetDevice]
  macRecords     [DeviceInventoryRecord], the Mac records the devices were built from, kept so
                 the existing risk scorer, management checks, change match and prestage
                 check can run on them
  collected      newest snapshot date per source
  notCollected   reason per fact the workspace has no data for (section 2)
  unreadable     per source, the loader's refusal when its snapshot could not be read (over
                 the read limit, or not JSON); the other sources still list their devices
  state          idle | loading | loaded | failed(message)
  load(workspace:rules:)   async; reads off the main actor; does nothing when the snapshot
                           stamps and the rules are both unchanged
  resolve(query)           async; the device keys a `change` or `noPrestage` predicate
                           names (section 4)
  clear()                  called on profile switch and on the demo-mode toggle

DeviceRules      the stale rule, the contact-gap days, the security policy, the certificate
                 warning days, the security-agent setting, and the issues-block levels
```

Collected facts are cached by workspace and by the snapshot stamps read. Verdicts are derived
from the facts and a `DeviceRules` value, and are derived again when that value changes (a
config save), without reading files again. `DevicesView`'s existing row cache and its tests
show the pattern.

Sources by what the workspace holds:

| Workspace holds | Devices come from | Protect |
|---|---|---|
| Jamf Pro | Mac records, mobile rows | Matched onto Macs by `ProtectProCorrelation` |
| Jamf School | School rows (every platform) | Matched onto School Macs the same way |
| Jamf Protect only | None: there is no Devices screen (section 11) | The Jamf Protect screen lists them |

A Jamf Protect computer that matches no managed device is not a row. The Jamf Protect screen
keeps its "Not in Jamf Pro" list. Reason: the list's total would otherwise exceed the fleet
total shown everywhere else.

Platform comes from the classification the Overview's platform bar already uses, so the list and
the bar cannot disagree. A device whose type cannot be classified is `unknown` and is listed
under "Other".

### 2. Zero, not reported, not collected

```text
Reading<Value>
  value(Value)                 the device reported it
  notReported                  the source was collected; this device sent no value
  notCollected(Reason)         the workspace has no data for this fact
Reason
  neverCollected | turnedOff | needsProduct(name) | needsPlatformAPI
  | unreadable(why) | collectFailed(when)
```

*   A row cell shows `value` or the words "Not reported". It never shows a dash. A cell is blank
    only when the column does not apply to that row's platform; its accessibility text is "Does
    not apply to this platform".
*   A column whose reading is `notCollected` for every listed device is not drawn. The list shows
    one line under the filter bar instead: "Not collected in this workspace: Patch (never
    collected), Jamf Protect (needs Jamf Protect)".
*   `unreadable` (the snapshot exists but could not be read, for example over the size limit)
    and `collectFailed` are shown on that line as warnings, not as an ordinary absence.
*   The state of a reading is not decided again here. Each converter wraps the result of the
    seam that already decides it: `SecurityControlPolicy.reading` for Mac security controls,
    `OSVersionName.isMeasured` for the OS version, `NeverInventoried` for a Mac with no
    inventory, `PatchStatusService` for patch failures. Sentinel text a source uses for "no
    value" ("N/A", "passcode not required") maps to `notReported`.
*   The reason comes from what the app already knows: the collect plan's skip reasons
    (`CollectSourcesPlan`), the workspace's products, whether a snapshot of the kind exists, and
    whether the last read of it failed.

This is the repo's "absent is not zero" rule applied at the record. A converter may not turn a
missing key into `false` or `0`.

### 3. Last contact and stale: the existing function, everywhere

The one function already exists. `StaleRule.age(of:now:)` takes a `StaleInputs` value (up to
three dates and the source's own stale flag), honours the workspace's stale basis, takes the
oldest of the counted dates, and returns `.never` when a counted source has no date.
`StaleRule.isStale` falls back to the source's flag when no counted date exists. This design
adds no age function. It routes the two callers that do their own arithmetic through it, and
adds one function for age bands. `DeviceInventoryRecord.isStale` already leaves out a Mac whose
Jamf binary is missing (`Models/Models.swift:678-680`), and the list uses that. `staleAge` has
no such check (`:688-690`), so the Mac converter sets `FleetDevice.staleAge` to nil for a Mac
with no Jamf binary; the age bands and the stale reason then agree.

| Stale producer or consumer | Today | In this design |
|---|---|---|
| `DeviceInventoryRecord.staleAge`, `isStale` (Macs; leave out Macs with no Jamf binary) | `StaleRule.age(of:now:)` | Unchanged; the Mac converter copies the result |
| `DeviceInventoryRecord.stale` (set by `Services/DeviceInventoryService.swift:129,484,526,528`) | The fallback flag `staleInputs` passes to the rule; also read directly by some screens and reports | Unchanged. The property is too widely read to rename safely, and it is an input to the rule. The device list never reads it; it reads `isStale` |
| `MobileSummary.isStale` (`Models/MobileSummary.swift:71-73`) | Own day arithmetic, future dates count as 0 | Calls `StaleRule.wholeDays`, clamped at 0 |
| `SchoolFleetService.Device.daysSinceCheckin` (`Services/SchoolFleetService.swift:41-43`) | Own day arithmetic, future dates count as 0 | Calls `StaleRule.wholeDays`, clamped at 0 |
| `SummaryDeviceMaps` private `wholeDays` (`Services/SummaryDeviceMaps.swift:215-217`) | Own day arithmetic, clamped at 0 | Calls `StaleRule.wholeDays`, clamped at 0 |
| `StaleDeviceService.Tier` boundaries (Offline, Inactive, Dormant) | Constants in the service | Read from the new band function |
| The daily summary's Mac stale count (`Engine/ReportEngine.swift:953-989`), `StaleAgeCounts.measure`, the recount (`Services/TrendStore+StaleRecount.swift`) | Counts `device-compliance` rows; includes Macs with no Jamf binary | Unchanged (Non-Goal) |
| Workbook and HTML report stale lists (`Engine/CoreDashboard.swift:876-878,1985-1986`, `Engine/HtmlReport+Sections.swift:160`), the HTML binary-missing note | Their own readers | Unchanged |
| `Models/ManagementHealth.swift:207`, `Services/SecurityScoreInputs.swift:158-159` | Read `record.stale` | Unchanged |

| Source | Last contact shown | Column secondary text |
|---|---|---|
| Mac | The last check-in, as the Computers screen shows today; the last inventory update when there is no check-in. The stale verdict and the colour come from `isStale`, separately | none for check-in; "inventory" when it is the inventory date |
| Jamf Pro mobile | `general.lastInventoryUpdateDate` (the only date collected) | "inventory" |
| Jamf School | `lastCheckin` | none |

The column header is "Last contact" on every list.

*   **As of when.** Each device is judged against the date of the snapshot it came from
    (`FleetDevice.collected`), not the clock. The filter line names one date when the sources
    were collected together ("as of Dec 9") and each date when they differ ("Macs as of Dec 9,
    mobile as of Dec 7"). The Overview's collecting line already tells the reader how old the
    data is.
*   **In words.** The stale filter states the rule per platform: "Macs: no check-in or
    inventory update for more than 30 days" (worded from the stale basis), "Mobile: no
    inventory update for more than 30 days", "Jamf School: no check-in for more than 30 days".
*   **One set of words.** "Stale" is the rule. Offline Outreach's Offline, Inactive and Dormant
    become age bands inside the stale filter ("30 to 90 days", "90 to 180 days", "over 180
    days"), with boundaries at one, three and six times the workspace's day count, computed the
    way they are today (over 1x up to 3x, over 3x up to 6x, over 6x). "Contact gap" (check-in and inventory disagree) and "No Jamf binary"
    stay separate states, each with a one-line definition in the filter's help. "Dormant",
    "Inactive" and "Offline" no longer appear as labels.
*   **Colour.** Last contact is coloured warn when stale and danger at six times the stale
    setting, on every screen, by the row component.
*   **The summary is not changed.** The Overview's stale figures keep coming from the daily
    summary, because alert rules and reports use the same number. The summary counts Macs from
    compliance rows and includes Macs with no Jamf binary; the list counts collected inventory
    and leaves them out. A link from a summary figure carries the figure shown, and the list
    states any difference (section 7).

### 4. The Devices screen

```text
+--------------------------------------------------------------------------------+
| Search: name, serial, user, ID            [Platform v] [Needs attention] [...]  |
| Filters in force, in words: "Stale: Macs: no check-in ... as of Dec 9"          |
| Not collected in this workspace: ...                       [Group by v] [Export]|
+--------------------------------------------------------------------------------+
| Name        Platform  Serial   OS     Last contact   <platform flags>  Reason   |
| ...shared rows, or collapsible groups with "n of N" headers...                  |
+--------------------------------------------------------------------------------+
```

*   **Query.** `DeviceQuery` (`Models/DeviceQuery.swift`, `Codable`, `Sendable`): platforms,
    predicates, search text, group field, sort, and an optional shown figure (section 7). The
    screen's state is one query. A link carries a query. `WorkspaceStore.pendingDevicesFilter`,
    `pendingMobileFilter`, `pendingChangeFilter` and `pendingSafetyNetStamps` become one
    `pendingDeviceQuery`.
*   **Predicates.** One enum, `DevicePredicate`. A device matches a query when its platform is
    one of the query's platforms (or the set is empty), every predicate matches, and the search
    text matches.

    | Case | Matches |
    |---|---|
    | `needsAttention` | A device with at least one reason |
    | `reason(AttentionReason)` | A device with that reason (stale, contact gap, no Jamf binary, never inventoried, each management finding, high risk, each mobile finding, unmanaged, each Jamf Protect state) |
    | `ageBand(overDays, upToDays?)` | A device whose `staleAge` in days is over the first and up to the second; `.never` matches only with no upper bound |
    | `anyOf([DevicePredicate])` | A device that matches at least one of the listed predicates (any management finding; any security control off) |
    | `reading(fact, state)` | A device whose reading of a fact is in a state (FileVault off; patch failures some; managed no; supervised yes; Jamf Protect connected) |
    | `field(name, value)` | OS version, model, model family or enrolment method equal to a value |
    | `change(ChangeFilter)` | The Macs a "since last collect" row names (as today); a Mac is matched by Jamf ID, then serial, as `ChangeMatch` does today |
    | `noPrestage(stamps)` | Macs with no prestage, with the enrolment stamps the Health Audit link carries today |

    The Mac cases of `DeviceFilter` map onto these; `DeviceFilter` is deleted. There is no
    predicate that takes a fixed set of device IDs (Non-Goal).
*   **Applying a query** is one pure function, `DeviceQuery.apply(to: [FleetDevice], resolved:
    DeviceQueryInputs) -> DeviceQueryResult` (matched rows in order; groups with their rows and
    "n of N" when grouped; the matched total). It takes no date: each device carries its own.
    The list, the count links and the export all call it. Two predicates need device sets that
    are worked out elsewhere: `change` (the comparison `ChangeFilterResolver` runs) and
    `noPrestage` (today's enrolment safety net, compared with the stamps the link carries).
    `FleetDeviceStore.resolve(query)` works them out from its kept Mac records, with the same
    functions the Computers screen calls today (`WorkspaceStore.resolveChangeFilter`,
    `EnrollmentSafetyNet.load`), and returns the device keys in `DeviceQueryInputs`; the list
    view passes them to `apply`. While a set
    a predicate needs is still being resolved, that predicate matches nothing and the list
    shows today's "comparing" state. Every other predicate ignores the inputs.
*   **Columns.** A column is shown when at least one listed platform has it. With one platform
    listed, only that platform's columns are shown. Name, platform, serial, OS and last contact
    are always present; platform is dropped when the workspace has one platform.
*   **Platform filter.** Lists the workspace's platforms with counts. Not drawn for one platform.
*   **Search.** Over name, serial, user, asset tag and the server's ID, in the loaded devices.
    With no match on a workspace with Jamf Pro, the screen offers "Look up <text> on the
    server", which runs Device Lookup's existing ID fallback and opens the device page. This is
    what remains of Device Lookup as a separate idea.
*   **Sort.** Every column sorts. The default sort is name. With Needs attention on, the default
    is by reason (section 5).
*   **The table.** A SwiftUI `Table`. Grouping uses `DisclosureTableRow` (macOS 14 and later),
    which gives a collapsible group inside a table. Its header row must be the same row type as
    its content rows, so the table's row is a two-case value: a group header (name, count) or a
    device. The app sorts the devices inside each group by the chosen column; group order is
    fixed by the grouping (section 5 or 6).
*   **Size.** Specified up to about 25,000 devices per source. When a snapshot is over the read
    limit, the list shows the app's existing refusal ("the snapshot is N MB, over the 256 MB
    this Mac reads") for that source and lists the other sources; it does not show an empty
    list.
*   **Demo mode** reads the same store filled from `DemoData`. "Look up on the server",
    "Refresh from server" and export are disabled there with the standard live-only help text.

### 5. Needs attention

A device needs attention when at least one reason applies. The reasons are the checks the app
already has; none is new. This table is the single list of reasons, in severity order, most
severe first. That order is the order of the groups in the list. The last column is the
`IssueFigure` case (`Models/IssueRules.swift:6-8`) whose level can move the reason up; the
issues block has nine figures, so most reasons have none.

| Reason | Platforms | Existing check | Issues-block figure |
|---|---|---|---|
| Jailbroken | Jamf Pro mobile | `MobileFinding` | `jailbroken` |
| No Jamf binary | Mac | `BinaryMissing.isMissing` | none |
| Agent disconnected | Macs with Jamf Protect | `ProtectAgentHealth` | `protectDisconnected` |
| High risk | Mac | `RiskScoringService`, as the Priority filter uses it today | none |
| Management finding (each kind) | Mac | `ManagementHealth.figures[finding].records` | none |
| Unmanaged | Jamf Pro mobile, Jamf School | `MobileFinding`; `isManaged == false` | none |
| Passcode, Data protection | Jamf Pro mobile | `MobileFinding` | none |
| Never inventoried | Mac | `NeverInventoried.isNeverInventoried` | none |
| Contact gap | Mac | `ContactGap.of` | none |
| Stale | all | Section 3 | `staleMacs` for Macs, `staleDevices` for mobile |
| Signatures behind, Agent behind installer | Macs with Jamf Protect | `ProtectAgentHealth` | `protectSignaturesBehind` for signatures; none for the agent |
| OS behind, Update errors | Jamf Pro mobile | `MobileFinding` | none |

*   **Order.** With the filter on, rows are grouped by reason. A device is listed once, under
    its first reason in the order above, and its Reason cell lists its other reasons. A group's
    header shows the reason in words and the number of rows under it. A reason whose
    issues-block figure is over its level moves ahead of the reasons that are not; within each
    of those two sets the table's order holds.
*   **Many devices, one reason.** A group opens collapsed when it holds more than 25 devices, so
    300 stale Macs are one line until opened.
*   **Nothing to do.** "No device needs attention" is shown only when every reason for the
    workspace's platforms could be judged. Otherwise the line reads "No device needs attention
    among the checks that ran. Not checked: …" with the reason for each, including a snapshot
    that could not be read.
*   **Jamf School** devices get Stale and Unmanaged, because the collected School row carries
    nothing else to judge, plus the Jamf Protect reasons on a School Mac that a Protect computer
    matches.

### 6. Group by

| Field | Sources | Where the value comes from |
|---|---|---|
| Department | Mac, Jamf Pro mobile | Mac: `userAndLocation.departmentId` matched to the `departments` snapshot. Mobile: `userAndLocation.department` |
| Building | Mac, Jamf Pro mobile | Mac: `buildingId` matched to `buildings`. Mobile: `userAndLocation.building` |
| Site | Mac, Jamf Pro mobile | Mac: `general.site.name`. Mobile: `general.siteId` (decoded by this design) matched to the `sites` snapshot |
| Location | Jamf School | `school-dep-devices` rows matched to devices by serial, then the row's `locationId` matched to `school-locations` names. Both are decoded by this design: `DEPDevice` has no `locationId` today, and `school-locations` is read only by the workbook |

*   **A defect this fixes.** The collected Mac row carries only `departmentId` and `buildingId`.
    Only the HTML report matches them to names; `DeviceInventoryService` reads
    `userAndLocation.department`, which is absent, so Department and Building are empty for Macs
    on every screen today. The match moves into one function, `LocationNames.resolve`, called by
    the HTML report and by the Mac converter. Matching a mobile site ID to a site name is new
    logic in the same file.
*   **Offer rule.** A field is offered when the workspace's devices hold at least two distinct
    non-empty values for it. It is computed over the whole workspace, not the filtered rows, so
    the control does not change as filters change. With no field offered the control is not
    drawn.
*   **Not set.** Devices with no value form a "Not set" group, listed last. For Location this
    includes every School device that is not in ADE; the group header says so ("Not set: not in
    Automated Device Enrollment or no location").
*   **Headers.** Each group header shows its name and "n of N", N being the rows the query
    matched. With Needs attention on, grouping by a field replaces grouping by reason, and the
    Reason cell carries the reasons.

### 7. Counts and what they open

**Who computes what.** The device list is the calculator for device counts that are computed
from device rows on screen (the tiles of today's Computers, Mobile Devices and Jamf School
Devices screens, and Fleet). Those are computed by `DeviceQuery.apply`, so the count and the
opened list are the same function over the same data. The daily summary stays the calculator
for every share, every trend, the score cards, the issues block, both reports and alert rules.
A figure that comes from the summary keeps showing the summary's number. The owner confirmed this after review.

**When a summary figure links.** Its query carries the figure shown: the number and which
summary figure it is. When the list's matched count differs, the list shows one sentence under
the filter line, chosen by the figure:

| Summary figure | Sentence when the counts differ |
|---|---|
| Stale Macs | "The Overview counts {shown} from compliance data, including Macs with no Jamf binary. This list shows {listed} stale Macs from the device inventory. {noBinary} more are out of contact with no Jamf binary and are listed under that reason." `{noBinary}` is the number of Macs for which `isBinaryMissing` is true and the stale rule alone would say stale. The three numbers are shown even when they do not add up, because the two are counted from different collected data. |
| A Fleet count | "Fleet shows {shown}, counted when data was collected. This list shows {listed} from the device inventory." For a Mac last-seen band it adds "{noBinary} more have no Jamf binary and are listed under that reason.", where `{noBinary}` counts the Macs with no Jamf binary in that band (the summary counts them, the list does not). Added 2026-12-12. |
| Any other | "The Overview shows {shown}, counted when data was collected. This list shows {listed} from the device inventory." |

**Linked.**

| Count | Query it opens |
|---|---|
| Overview Devices tile, header counts, platform bar segments, platform cards "Devices" and version rows | platform; platform + `field(osVersion)` |
| Score cards and issues-block rows: stale (Macs, mobile, School) | platform + `reason(stale)`, with the shown figure |
| FileVault, SIP, firewall, Gatekeeper counts (Overview, Security Posture) | Mac + `reading(fact, off)`, with the shown figure; the share beside them is not changed |
| Patch issues count (Overview) and Patch Compliance "Devices With Failures" | Mac + `reading(patchFailures, some)`, with the shown figure |
| Mobile card: managed, supervised, passcode, activation lock, jailbroken, per-finding counts, enrolment method, OS versions | platform + the matching `reading`, `reason` or `field` |
| "Since last collect" Mac rows | `change(ChangeFilter)` (as today) |
| Fleet: platform cards, OS versions, supervision, enrolment method, encryption, last-seen bands | platform + `field`, `reading`, `ageBand` or `neverSeen` |
| Actively Exploited Vulnerabilities, per version | Mac + `field(osVersion)` |
| School tiles: managed, supervised, stale | School + `reading` or `reason(stale)` |
| Health Audit: contact gap, each management finding, no prestage | Mac + `reason` or `noPrestage(stamps)`; a management row opens that row's Macs, not the union of all findings |
| Jamf Protect tiles and agent-health counts, on a Jamf Pro or Jamf School workspace | `reason` or `reading` on the Protect facts |
| Offline Outreach tiers | Not linked to Devices: each tile already shows that tier in the screen's own table, which lists the same Macs |

**Not linked.** The count's help text gives the reason, in these words.

| Count | Help text |
|---|---|
| Compliance bands; Compliance Benchmarks failing and passing devices; DDM status buckets; Extension Attribute values; OS Updates "Error Devices"; Health Audit command health and duplicate serials; Patch Compliance per-title "Failures" | "This count cannot open a device list yet." |
| "ADE devices not enrolled" | "These are purchased devices that have not enrolled, so they are not in the device list." |
| "Since last collect" mobile rows | "A difference between two days' totals. The devices behind it are not recorded." |
| Per-rule failing counts on the benchmark path | "Collected data holds each device's total, not which rules it failed." |
| Patch titles "On Latest n / N", Fleet Compliance % | "Counts device-and-title pairs, not devices." |
| Security Posture action items P0 and P1; Fleet platform cards "Security gaps" | "Counts failed checks. A Mac with two gaps counts twice." |
| Health Audit "Affected" from the server audit | "The server returns a number, not devices." |
| Deployment health, blueprint rows, group member counts, Jamf School "In Jamf School" tiles | "A total from the server. No device rows are collected for it." |
| Classes, users, groups, plans, alerts, titles; Fleet platform cards "Model families" | none: they are not device counts |

### 8. The Fleet screen

Fleet answers "what is the fleet made of". It holds, from what Fleet Overview and the device
screens show today: the platform bar, one card per platform (devices, model families, OS
versions), supervision, enrolment method, encryption, and the last-seen bands. Every count on it
is linked (section 7). Its shares are drawn as they are today.

*   **Leaves Fleet:** the issues block (it is on the Overview since 2.13), the Stability tile
    and its trend card (Stability stays a Trends figure), the Stale and Patch tiles (they
    are Overview score cards), and the Summary Details card (its shares are the Overview's
    score figures). The Macs tile stays only while the platform bar is hidden (fewer than two
    platforms), so a Mac-only workspace keeps its total. Decided 2026-12-12.
*   **Jamf School** gets Fleet. `PlatformOverview` already builds from a School summary; the
    School-only cards (supervision, managed) read the device store.
*   A Jamf Protect-only workspace has no Fleet entry.
*   The platform cards from the Jamf Pro Overview stay on the Overview; Fleet is where the full
    set lives.

### 9. The device page

A row opens the device's page inside the Devices screen; the list's query is kept and "Back"
returns to it. The page replaces today's Mac side panel, the mobile inline card, and Device
Lookup's result.

| Part | Content |
|---|---|
| Header | Name, platform, model, serial, user; "Open in Jamf Pro" where the server is Jamf Pro |
| Now | Each reading with its state (section 2), the source it came from and the collected date |
| Attention | The reasons that apply, each in words |
| Groups | Department, building, site or location, where set |
| Jamf Protect | Agent facts when a Protect computer matches |
| Refresh from server | Jamf Pro devices only: the existing live call, shown in the existing sections, with the cached-copy banner when the server cannot be reached |

"Refresh from server" and "Look up on the server" are offered only when
`EnvironmentProfiles.proCommandRefusal` allows a Jamf Pro command for the workspace, and are
disabled in demo mode. Jamf School devices have no live call; the page shows collected data. A
timeline of changes is a separate design; this page leaves room for it below "Now" and draws
nothing there.

### 10. Export

`DeviceExport.csv(devices:query:)` writes the rows the query matched, in the shown order, with
the shown columns plus Group (when grouped), Reason (when Needs attention is on) and Collected.
It runs inside `Localization.english`, uses the existing CSV field helpers (moved from
`StaleDeviceService` to a shared file, with one-line forwards left behind), and replaces
`DevicesView.exportFilteredCSV`. Offline Outreach's own export stays.

### 11. What each workspace gets

| Piece | Jamf Pro | Jamf School | Jamf Protect only |
|---|---|---|---|
| Shared row | Macs and mobile | All School devices; serial and model always shown | Jamf Protect computers, on the Jamf Protect screen |
| Devices screen | All platforms | All platforms | No entry |
| Needs attention | Section 5's Mac, mobile and Protect reasons | Stale, Unmanaged; Protect reasons on a matched Mac | Not applicable; the Jamf Protect screen keeps its agent-health counts |
| Group by | Department, building, site | Location, ADE devices only | Not applicable |
| Count links | Section 7 | School tiles | None |
| Fleet screen | Yes | Yes | No entry |
| Device page | With "Refresh from server" | Collected data only | Not applicable |
| Export | Yes | Yes | Not applicable |

Missing for Jamf School, by collected data: any tie from a device to a class or device group;
a location for devices outside ADE; passcode, encryption and jailbreak readings.

### 12. Sidebar and saved values

| `Tab` case | 3.0 |
|---|---|
| `overview` | Unchanged |
| `fleet` | Label "Fleet"; added to `schoolTabs` |
| `devices` | Label "Devices"; the new screen; stays a core tab (cannot be hidden); added to `schoolTabs`; not in the set `TabVisibility.limited(to:)` keeps for a Jamf Protect-only workspace |
| `mobileFleet`, `schoolDevices`, `deviceLookup` | Removed from the enum |
| `outreach`, `protectDashboard` | Unchanged entries; their device lists draw the shared row; the Protect list's 50-row cap is removed |

*   **Old identifiers.** One function, `Tab.resolving(legacy:)`, maps `mobileFleet`,
    `schoolDevices` and `deviceLookup` to `devices`. The three places that turn a stored or
    passed name into a `Tab` use it: the `hiddenTabs` parse (`Services/WorkspaceStore.swift:1813`),
    the `.navigateToTab` handler (`App/ContentView.swift:198`) and the getting-started steps
    (`Views/OverviewView.swift:262`). These three are the complete set today; the app stores no
    "last open screen". A test scans those three files and fails if `Tab(rawValue:` appears
    outside `Tab.resolving(legacy:)`.
*   **Hidden values.** `hiddenTabs` entries for the three removed screens are read and dropped.
    A forced (managed) `hiddenTabs` that names them is accepted without error. The stored
    string is not rewritten until the user next changes the setting.
*   **Recent Activity** on the Overview draws the shared row and its "View all" opens Devices.
*   **Width.** New screens are checked at `PageScaffold.minSupportedWidth`, which is 640.

### What does not change

The collect, every snapshot format, `config.yaml`, the daily summary and every number in it, and
the layout, wording and numbers of the workbook, HTML report, PDF, CSV folder output,
command-line output, webhook messages and AI model input. The HTML report calls the moved
name-match function, with the same output. 2.13 is untouched.

## Risks and Mitigations

*   **A 3.0 list that is slower than today's Computers screen.** One table now holds every
    platform. Mitigation: the store is loaded once per collect; `apply` and the grouped table
    are measured at 25,000 rows; the limits are part of the verification plan, with a stated
    fallback for grouping.
*   **A count and its list disagree.** A summary figure and the device inventory are counted
    from different collected data. Mitigation: the link carries the shown figure and the list
    states the difference; a test per linked row asserts the list's count equals the figure or
    that the sentence is shown.
*   **An admin reads the Overview's stale figure and the list's as the same number.**
    Mitigation: the sentence in section 7; the release notes; "Count stale Macs the same way in
    the daily summary" is a named follow-up.
*   **Judging stale as of the snapshot date** makes a device look less stale than the calendar
    says when data is old. Mitigation: the filter states the date; the collecting line states
    the data's age.
*   **An organisation that forced Mobile Devices hidden sees mobile rows after the update.**
    Accepted by the owner; the release notes state it.
*   **Jamf School users expect grouping by class.** Mitigation: the "Not set" header and the
    School help text say what the data lacks; the new collect is a named follow-up.
*   **Mobile last contact is an inventory date, not a check-in.** A mobile device can be in
    contact and still look stale. Mitigation: the cell says "inventory" and the filter's words
    say "no inventory update".
*   **A fleet above the read limit.** Mitigation: the list shows the existing size refusal for
    that source, not an empty list; a row-by-row reader is a named follow-up.

## Alternatives Considered

The alternatives for the change log (summaries as the source, comparing snapshots on demand, no
backfill, daily copies, SQLite, one file per device, the log inside the workspace folder) moved
with that piece to its own design.

### Alternative A: Change the daily summary's stale count to match the list

*   **Pros**: The Overview's stale figure and the list always agree, with no sentence needed.
*   **Cons**: The summary counts compliance rows, which do not say whether a Mac has the Jamf
    binary, so the summary would have to read a second snapshot on every run. The marker that
    tells Trends two days were counted differently records only the day count and the basis,
    so it would need a new field. Alert rules, webhook messages, Trends, the workbook and the
    HTML report would all shift on the first 3.0 collect.
*   **Reason for Rejection**: Rejected by author: a screen redesign should not move a number
    that alert rules and reports depend on. The list states the difference instead, and the
    summary change is a named follow-up.

### Alternative B: New share denominators on screen

*   **Pros**: A FileVault share would count only Macs that reported a FileVault value.
*   **Cons**: Screens would show one share and the reports another for the same day, unless the
    reports changed too, which is a report-visible change outside this design.
*   **Reason for Rejection**: Rejected by author: this design links counts and leaves shares to
    the calculator the reports use.

### Alternative C: Support 50,000 devices with a row-by-row snapshot reader

*   **Pros**: No ceiling on the list.
*   **Cons**: A second way to read a snapshot, beside the bounded whole-file read every other
    screen uses, with its own limits to set, secure and test. No fleet of that size is known to
    use the app.
*   **Reason for Rejection**: Rejected by author: about 25,000 devices per source covers the
    sizes asked for (6,000 and 15,000). The reader is a named follow-up.

### Alternative D: The change log, the timeline, the platform lens and grouped Trends in this design

*   **Pros**: One document for all device work.
*   **Cons**: The review found the change log needed its own format, call site, pruning and
    privacy decisions, and limits that can only be set after a measurement. The lens touches
    Trends and the Overview, not the device list.
*   **Reason for Rejection**: Rejected by author: each is its own design, still for 3.0, so this
    one can be built without waiting on them.

### Alternative E: Links that hand the list a fixed set of device IDs

*   **Pros**: Compliance, DDM, extension attribute and per-title patch counts could open their
    devices.
*   **Cons**: Each of those screens holds its own kind of ID. An ID that is not in the collected
    inventory has no row to show, so the list would need a rule for the leftover IDs, and the
    count and the list could still differ.
*   **Reason for Rejection**: Rejected by author: deferred until the ID kinds and the leftover
    rule are designed. Those counts say they cannot open a list yet.

### Alternative F: A Devices screen for a Jamf Protect-only workspace

*   **Pros**: Every workspace has the same sidebar entry.
*   **Cons**: Devices and the Jamf Protect screen would list the same computers, with two sets
    of attention rules to keep the same.
*   **Reason for Rejection**: Rejected by author: the Jamf Protect screen lists them in the
    shared row with no cap.

### Alternative G: A protocol or an enum over the existing record types

*   **Pros**: No copying of device data into a new type. Each source keeps its own record.
*   **Cons**: The query, the export and the column sort comparators would each need a case per
    source record, and a new source would touch all of them.
*   **Reason for Rejection**: Rejected by author: one
    concrete device type serves the query, the export and the sort comparators, and the table's
    row wrapper holds it. The copy is a few hundred bytes per device.

### Alternative H: Unmatched Jamf Protect computers as rows in the Devices list

*   **Pros**: Every computer any product knows about is in one place.
*   **Cons**: The list's total exceeds the fleet total shown on Overview and Fleet, and a
    matched and an unmatched record of the same Mac could both appear.
*   **Reason for Rejection**: Rejected by author: a list
    whose total is larger than the fleet total breaks "a count opens exactly its devices" for
    the Devices tile.

### Alternative I: Ship the parts that move no screen in 2.13

*   **Pros**: The shared row, count links and Group by reach users sooner.
*   **Cons**: The row is fitted into three screens that 3.0 then removes. 2.13 grows after its
    design was reviewed.
*   **Reason for Rejection**: Rejected by author: the row would be built twice, once for
    screens that are about to be removed, and 2.13's reviewed scope would change.

### Alternative J: A hidden Mobile Devices screen keeps mobile rows out of the list

*   **Pros**: Nothing a user or organisation hid reappears after the update.
*   **Cons**: The list is silently incomplete. A count on the Overview that includes iPads would
    open a list without them, unless every count also followed the hidden setting.
*   **Reason for Rejection**: Rejected by author: hiding a screen tidied the sidebar and was
    never access control; the same devices are in every report. A count and its list
    disagreeing is the worse failure.

### Alternative K: A new "Platforms shown" setting that organisations can force

*   **Pros**: A clear, named control going forward.
*   **Cons**: On update day it behaves like ignoring the old values, until someone sets the new
    key. It is a new setting to document and manage.
*   **Reason for Rejection**: Rejected by author: it costs a new managed setting and does not
    change what happens on update day.

### Alternative L: Needs attention derived from the issues block

*   **Pros**: Honours the admin's levels. A fleet under every level shows "nothing to do".
*   **Cons**: Three Macs with FileVault off never appear while the fleet share is above its
    level. Figures with no per-device rows cannot list anything.
*   **Reason for Rejection**: Rejected by author: it hides individual devices that need action.
    The issues block only decides which reasons sort first.

### Alternative M: A per-device rule set in `config.yaml`

*   **Pros**: Admins choose which checks count.
*   **Cons**: A fourth rule set beside alert rules, the HTML report's list and mobile findings.
    It asks admins to edit a config file by hand.
*   **Reason for Rejection**: Rejected by author: four rule sets that can disagree, and a
    hand-edited file as the only way to set one.

### Alternative N: A separate attention-queue screen

*   **Pros**: A single place named for the task.
*   **Cons**: A seventh device list with its own row and rules.
*   **Reason for Rejection**: Rejected by author: it adds the kind of separate list this design
    exists to remove.

### Alternative O: Judge stale against today's date in the list

*   **Pros**: It is what the screens do today, and "stale" then means stale now.
*   **Cons**: A count taken at collect time and the list opened two days later differ.
*   **Reason for Rejection**: Rejected by author: the count on a tile and the rows it opens
    would drift apart with every day since the collect.

### Alternative P: Fold Offline Outreach into the Devices screen now

*   **Pros**: One fewer device list and sidebar entry.
*   **Cons**: Outreach has its own purpose (contacting users, with manager and email columns and
    its own export). Folding it in widens this design.
*   **Reason for Rejection**: Rejected by author: it keeps its entry and draws the shared row; a
    later design can fold it in.

### Alternative Q: "Inventory" or "Dashboard" as sidebar names

*   **Pros**: Familiar words.
*   **Cons**: "Inventory" is Jamf's word for the per-device record. "Dashboard" says nothing
    about content.
*   **Reason for Rejection**: Rejected by author: "Inventory" would be confused with Jamf's
    per-device record, and "Dashboard" does not say what the screen holds.

### Alternative R: Group Jamf School devices by class or device group

*   **Pros**: It is what School admins asked for: teachers report by room.
*   **Cons**: No collected data ties a device to a class or a group. It needs a new collect,
    whose shape is unknown until probed on a School tenant.
*   **Reason for Rejection**: Rejected by author: a named follow-up design. This design offers
    Location for ADE devices.

### Alternative S: Ask the server whenever a device page opens

*   **Pros**: The page always shows live values, as Device Lookup does today.
*   **Cons**: Every row opened is a server call. The page waits, or changes under the reader
    when the answer arrives. Jamf School pages have no live call, so the page would behave
    differently by workspace.
*   **Reason for Rejection**: Rejected by author: the page shows collected values with their
    date, and asks the server when "Refresh from server" is pressed or when a search finds
    nothing. A setting for it was also rejected: a preference for a difference of one click.

### Alternative T: Collect more so every count can link

*   **Pros**: "Every count links to its devices" holds without exception.
*   **Cons**: New collects (per-rule device lists, group memberships), new server load and new
    stored data, in a design that otherwise adds no collect.
*   **Reason for Rejection**: Rejected by author: counts with no device rows stay unlinked and
    say why. Removing those counts was also rejected: a member count is useful without a list.

--------------------------------------------------------------------------------

## Non-Functional Requirements

*   **Privacy.** This design stores nothing new on disk. The export and the list show nothing
    that the Computers and Mobile Devices screens do not show today.
*   **Performance.** Limits, with the values measured on synthetic Jamf Pro workspaces in an
    optimised build (`-c release` with the test seams compiled in), the median of three runs
    each in its own process. The store load first missed (3.49 s at 6,000 devices); it meets
    the limits after the loader converts computers across the cores, reads each management
    section once, and the store stops reading each Mac's controls twice. First rows on screen
    are `apply` plus the table hosted until its `NSTableView` has built a row view (one run per
    fleet); expanding one group of 20,000 rows took 0.39 s.

    | Measure | 6,000 devices | 15,000 devices | 25,000 devices |
    |---|---|---|---|
    | Store load after a collect (off the main actor) | 2 s (1.81 s) | 5 s (4.34 s) | 8 s (7.39 s) |
    | Applying a query (four queries, three runs) | 20 ms (4–17 ms) | 50 ms (8–39 ms) | 100 ms (11–62 ms) |
    | First rows on screen once the store has loaded | 1 s (0.36 s) | 2 s (0.33 s) | 3 s (0.37 s) |
    | Peak memory added by the store | 250 MB (217–219 MB) | 600 MB (518 MB) | 1 GB (916–918 MB) |

    Nothing but the table runs on the main actor. One figure is measured: a 6,000-Mac snapshot
    is 58 MB and takes 0.27 s and about 220 MB to parse (a Python script standing in for the
    app). The 15,000 and 25,000 rows scale from it (about 145 MB and 240 MB per snapshot).
*   **Headless runs.** Nothing in this design runs in the background item or the command line.
*   **Localization.** Every new label goes through the catalog in all seven languages. Values
    that are also data (predicate names in a query, CSV headers) stay English and are shown
    through `LK`/`LShown`.
*   **Rollout.** 3.0. There is no switch: the old screens are removed in the same release.
    `hiddenTabs` values written by 3.0 never contain a name 2.13 cannot read, because 3.0 only
    removes names.
*   **Floors.** macOS 15; the build passes under Swift 6.1, 6.2 and 6.4. No new package
    dependency.

--------------------------------------------------------------------------------

## Additional Resources

*   `docs/superpowers/specs/`: the 2.13 design "Overview morning checks", whose issues block,
    collecting line and "what changed" section this design links from.
*   `docs/architecture/jamf-cli-json-shapes.md` and
    `app/Tests/JamfReportsTests/SchoolRows.swift`: the collected row shapes this design relies on.
*   `docs/superpowers/review-checklist.md`: the defect classes the verification plan sweeps for.
*   Apple's documentation for `DisclosureTableRow` and `TableRowContent`
    (`/documentation/swiftui/disclosuretablerow`, `/documentation/swiftui/tablerowcontent`).

## Future Improvements

*   **Count stale Macs the same way in the daily summary**, so the Overview's figure and the
    list agree without a sentence.
*   **Share denominators that count only devices reporting a value**, changed where the reports
    compute them.
*   **Links by a fixed set of device IDs**, so compliance, DDM, extension attribute and
    per-title patch counts open their devices.
*   **A row-by-row snapshot reader** for fleets above about 25,000 devices per source.
*   **Per-rule device lists for compliance benchmarks.** A new collect so a rule's failing count
    can open its devices.
*   **Jamf School classes and device groups per device.** A new collect, probed on a School
    tenant first.
*   **Fold Offline Outreach into Devices** as the stale filter with its contact columns.
*   **An audit-evidence export**: pass rates, encryption, firewall and patch counts with the
    device list and a timestamp, in one file.
*   **A cross-workspace roll-up** of devices needing attention.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Paths are relative to the repository root; `Sources/` means `app/Sources/JamfReports/` and
`Tests/` means `app/Tests/JamfReportsTests/`. The build goes in the six groups below, in order.
Groups 1 to 4 only add or repoint; the old screens stay in place and compile until Group 5
removes them in one step. Each group compiles, passes its tests and leaves the app usable.

Every group from 1 to 5 that adds user-visible text also modifies
`app/Localization/Localizable.xcstrings` (after `app/scripts/sync-strings.zsh --prune-stale`,
translated to all seven languages) and `app/Localization/glossary.md`. A test file may be
modified in more than one group; each group lists it for the change that group forces.

### Declarations

```text
// Sources/Models/FleetDevice.swift
struct FleetDevice: Sendable, Equatable, Identifiable   // id == key
    key: String; source: DeviceSource; platform: DevicePlatform
    name, serial, model, osVersion, user, assetTag, enrollmentMethod: String?
    lastContact: LastContact?          // date: Date, kind: checkIn | inventory
    staleAge: StaleAge?                // derived; nil for a Mac with no Jamf binary
    readings: [DeviceFact: Reading<String>]
    riskLevel: DeviceRisk.Level?       // derived by the store, Macs only (RiskScoringService)
    riskScore: Int?                    // the same call's score, for the risk badge
    managementFindings: Set<ManagementHealth.Finding>   // derived by the store, Macs only
    protect: ProtectFacts?
    groups: DeviceGroups
    reasons: [AttentionReason]         // derived, most severe first
    sourceID: String; collected: Date
    staleInputs: StaleInputs           // kept so verdicts can be derived again
    binaryMissing: Bool
enum DeviceSource: String, Codable    { jamfProComputer, jamfProMobile, jamfSchool }
enum DevicePlatform: String, Codable  { macOS, iPadOS, iOS, tvOS, visionOS, watchOS, unknown }
enum DeviceFact: String, Codable      { managed, supervised, fileVault, sip, firewall, gatekeeper,
                                        bootstrapToken, patchFailures, passcode, dataProtection,
                                        activationLock, jailbreak, sharedIPad, enrolType, battery,
                                        capacity, protectConnection, protectSignatures,
                                        protectAgent }
// the next five are all Sendable, Equatable
enum Reading<Value: Sendable & Equatable> { value(Value), notReported,
                                            notCollected(NotCollectedReason) }
enum NotCollectedReason               { neverCollected, turnedOff, needsProduct(String),
                                        needsPlatformAPI, unreadable(String), collectFailed(Date) }
struct LastContact                    { date: Date; kind: Kind }   // Kind: checkIn, inventory
struct ProtectFacts                   { connection, plan, signatures, agentVersion: String?
                                        disconnected, signaturesBehind, agentBehindInstaller: Bool }
struct DeviceGroups                   { department, building, site, location: String? }
struct DeviceRules: Sendable, Equatable
    staleRule: StaleRule; contactGapDays: Int; securityPolicy: SecurityControlPolicy
    certWarningDays: Int                   // thresholds.cert_warning_days, for management findings
    securityAgents: the security-agent setting DevicesView.agentCheck(for:) reads today
    overLevel: Set<IssueFigure>            // the issues block's crossed figures
    var reasonOrder: [AttentionReason]     // AttentionReason.order(overLevel:)

// Sources/Models/AttentionReason.swift
enum AttentionReason: Codable, Hashable     // severity order given by `allInOrder`
    jailbroken, noJamfBinary, agentDisconnected, highRisk,
    management(ManagementHealth.Finding), unmanaged, passcode, dataProtection,
    neverInventoried, contactGap, stale, signaturesBehind, agentBehindInstaller, osBehind,
    updateErrors
    static var allInOrder: [AttentionReason]
    static func reasons(for facts: FleetDevice, rules: DeviceRules) -> [AttentionReason]
        // highRisk reads facts.riskLevel; management reads facts.managementFindings
    func issueFigure(for source: DeviceSource) -> IssueFigure?
        // stale: .staleMacs for jamfProComputer, .staleDevices for jamfProMobile, nil for School
        // jailbroken: .jailbroken; agentDisconnected: .protectDisconnected
        // signaturesBehind: .protectSignaturesBehind; every other reason: nil
    static func order(overLevel: Set<IssueFigure>) -> [AttentionReason]

// Sources/Models/DeviceQuery.swift
struct DeviceQuery: Codable, Sendable, Equatable
    platforms: Set<DevicePlatform>; predicates: [DevicePredicate]; search: String
    group: DeviceGroupField?; sort: DeviceSort; shown: ShownFigure?
    func apply(to: [FleetDevice], resolved: DeviceQueryInputs) -> DeviceQueryResult
    func navigationUserInfo() -> [String: Any]    // adds key "deviceQuery": the query as a
    init?(userInfo: [AnyHashable: Any]?)          // JSON string, beside the existing tab key;
        // a decoded ChangeFilter passes the stamp checks of ChangeFilter.init?(json:) or the
        // whole query is nil
indirect enum DevicePredicate: Codable, Hashable
    needsAttention, reason(AttentionReason), ageBand(overDays: Int, upToDays: Int?),
    reading(DeviceFact, ReadingState), field(DeviceField, String), anyOf([DevicePredicate]),
    change(ChangeFilter), noPrestage(EnrollmentSafetyNet.Stamps)
struct DeviceQueryInputs: Sendable
    changeKeys: [ChangeFilter: Set<String>]              // a filter being resolved is absent
    changeResults: [ChangeFilter: ChangeFilterResult]    // for the change banner
    notInList: [ChangeFilter: Int]                       // Macs the change names, not listed
    noPrestageKeys: Set<String>?
    reasonOrder: [AttentionReason]                       // DeviceRules.reasonOrder
enum ReadingState: String, Codable    { on, off, some, noneOf, notReported, notCollected }
enum DeviceField: String, Codable     { osVersion, model, modelFamily, enrollmentMethod }
enum DeviceGroupField: String, Codable { reason, department, building, site, location }
struct DeviceSort: Codable, Equatable { column: String; ascending: Bool }
    // column is one of: name, platform, serial, os, lastContact, reason, user, model, or a
    // DeviceFact raw value
struct ShownFigure: Codable, Equatable { count: Int; figure: Figure }
    enum Figure: String, Codable, Equatable { staleMacs, other }
struct DeviceQueryResult              { rows: [FleetDevice]; groups: [DeviceGroup]?; total: Int }
struct DeviceGroup                    { name: String; rows: [FleetDevice]; of: Int }

// Sources/Models/StaleRule.swift (added members of StaleRule; they use the rule's own `days`)
enum StaleBand                        { recent, stale, older, oldest }
func band(forDays: Int) -> StaleBand
    // recent: days <= 1x; stale: > 1x and <= 3x; older: > 3x and <= 6x; oldest: > 6x
    // (the ends StaleDeviceService.Tier.contains uses today)
func band(for age: StaleAge?) -> StaleBand?     // .never is oldest; nil has no band (Outreach
    // counts such a Mac in its Recent tile, which has no list and no link)
func bounds(of: StaleBand) -> (over: Int, upTo: Int?)

// Sources/Services/LocationNames.swift
enum LocationNames
    struct Maps { departments, buildings, sites: [String: String]; static let empty }
    static func load(dataDir: URL?, root: URL) -> Maps
        // ID to name from the newest `departments`, `buildings` and `sites` snapshots, read
        // with DeviceInventoryService's existing latestCachedJSON and jsonArray (the snapshot
        // names the HTML report already uses); a missing or unreadable snapshot gives an
        // empty map
    static func resolve(departmentID: String?, buildingID: String?,
                        departments: [String: String], buildings: [String: String])
        -> (department: String?, building: String?)
    static func siteName(id: String?, sites: [String: String]) -> String?

// Other signatures
FleetDeviceStore.load(workspace: String, rules: DeviceRules) async
FleetDeviceStore.resolve(_ query: DeviceQuery) async -> DeviceQueryInputs
DeviceInventoryService.recordFromComputer(_:source:..., locations: LocationNames.Maps = .empty)
ProtectProCorrelation.pairs: [Pair] = []     // Pair { protect: ProtectComputerRow; recordIndex: Int }
DeviceExport.csv(devices: [FleetDevice], query: DeviceQuery, resolved: DeviceQueryInputs)
    -> String
    // headers: Name, Platform, Serial, OS, Last contact, User, Model, then each shown fact,
    // then Group (when grouped), Reason (when Needs attention is on), Collected
Tab.resolving(legacy: String) -> Tab?
    // the three removed names give .devices; any other known name gives its tab; an unknown
    // name gives nil, so each of the three call sites keeps its own fallback
DeviceQuery.init(legacy filter: DeviceFilter?, change: ChangeFilter?,
                 stamps: EnrollmentSafetyNet.Stamps?)       // temporary, Groups 2 to 4
```

### Target Files to Create/Modify

#### Group 1: the record, the rules and the query (additive)

##### 1. `Sources/Models/FleetDevice.swift`, `Sources/Models/AttentionReason.swift`, `Sources/Models/DeviceQuery.swift` (Create), `Sources/Models/ManagementHealth.swift`, `Sources/Services/WorkspaceStore.swift` (Modify)

*   **Type / Scope**: Swift models.
*   **Proposed Changes**: The declarations above. `ManagementHealth.Finding` gains `Codable`
    (it has a `String` raw value, so the conformance needs no code). `AttentionReason.reasons`
    calls the existing checks named in section 5; it adds no rule and copies no calculator:
    `highRisk` reads the `riskLevel` and `management` the `managementFindings` that the store
    set from the existing services (item 3). `WorkspaceStore` gains a stored
    `fleetDevices: FleetDeviceStore` and calls its `clear()` where it clears its other
    per-workspace caches on a profile switch and on a demo-mode change.
    `DeviceQuery.apply` is pure. Needed first because the store, the converters and every
    later group use these types.

##### 2. `Sources/Services/FleetDeviceConverters.swift` (Create), `Sources/Services/DeviceCorrelation.swift` (Modify)

*   **Type / Scope**: Swift services (pure functions).
*   **Proposed Changes**: One converter per source: from `DeviceInventoryRecord`, from
    `MobileDeviceInventoryItem` (and `MobileDeviceListRow` for the light shape), from
    `SchoolFleetService.Device` with its `SchoolDeviceDetail` row and ADE location. Each wraps
    the seams of section 2 and maps a missing key to `notReported`, never to `false` or `0`.
    The Mac converter sets `lastContact` to the check-in date, or the inventory date when
    there is none, and sets `staleAge` to nil when `isBinaryMissing`.
    Both `ProtectProCorrelation.build` overloads (`DeviceCorrelation.swift:87,120`) also fill
    the new stored `pairs` (Protect row, position of the matched record in the list `build`
    was given); the return type does not change, so no caller changes. On a duplicate the
    first Protect row in file order is the pair and the others stay counted as duplicates, as
    today. A function here attaches `ProtectFacts` from those pairs; the store passes the
    records in the order it converts them.

##### 3. `Sources/Services/FleetDeviceStore.swift` (Create)

*   **Type / Scope**: Swift service, `@MainActor`, `@Observable`.
*   **Proposed Changes**: The members in section 1. Loads through `DeviceInventoryService.load`,
    `MobileFleetService.load` and `SchoolFleetService.load` off the main actor, and passes the
    loaded Mac records to `ProtectProCorrelation.build` (not `load`, which would read the
    inventory again). Keeps the Mac records. For each Mac it calls
    `RiskScoringService.risk(for:agentCheck:policy:staleRule:now:)` and the `ManagementHealth`
    figures (with `certWarningDays`) and stores `riskLevel` and `managementFindings`; the
    agent check is built as `DevicesView.agentCheck(for:)` builds it today, moved here
    unchanged. `now` is the current date, or `DemoData.referenceDate` in demo mode, taken
    each time verdicts are derived. `resolve(_:)` works out the two key sets: for `change` it
    calls `WorkspaceStore.resolveChangeFilter(_:rule:policy:)`
    (`Services/WorkspaceStore+ChangeFilter.swift:17`) and keeps the keys of the Mac records
    `ChangeMatch.contains` accepts; for `noPrestage` the code at
    `Views/DevicesView.swift:1670-1691` moves here unchanged (`EnrollmentSafetyNet.load` over
    the Mac records, `DemoData.safetyNet` in demo mode) and it keeps the keys of the records
    whose serial key is in `noPrestageKeys`. One private function gives a Mac record's
    `FleetDevice.key`. Maps `CollectSkipReason` cases, the workspace's products and a failed
    or refused read to `NotCollectedReason` by a table in this file (a case with no closer
    match maps to `turnedOff`; a test fails when a `CollectSkipReason` case is not in the
    table). Derives verdicts from `DeviceRules`. In
    demo mode fills from `DemoData`. Paths come from `ProfileService.workspaceURL(for:)`.

##### 4. `Sources/Models/StaleRule.swift`, `Sources/Services/StaleDeviceService.swift` (Modify)

*   **Type / Scope**: Swift model and service.
*   **Proposed Changes**: Add `StaleBand`, the two `band` functions and `bounds(of:)`.
    `StaleDeviceService.Tier.contains` calls them; its tiers and output do not change. No age
    function is added.

##### 5. `Sources/Services/DeviceInventoryService.swift` (Modify); `Sources/Models/Models.swift` (no change)

*   **Type / Scope**: Swift service.
*   **Proposed Changes**: Where the service builds a Mac record from a collected row
    (`DeviceInventoryService.swift:467-468` reads `userAndLocation.department` and `building`,
    which the row does not carry), it also reads `departmentId` and `buildingId` and, when the
    name is empty, fills the record's existing `department` and `building` through
    `LocationNames.resolve`. `recordFromComputer` (`:439`) is a per-row function with no data
    folder, so it takes the maps as a new last parameter with an empty default (its test
    callers are unchanged); its two callers that build records from disk, `loadFromDisk`
    (`:37`) and `cachedComputerRecords` (`:893-903`), load the maps once with
    `LocationNames.load` and pass them. The Offline Outreach tiers already leave out
    Macs with no Jamf binary (`StaleDeviceService.swift:132-133`), so their counts match the
    list. The HTML report and workbook do not read this record's department or building, so
    no report output changes. No field is added to
    `DeviceInventoryRecord`: `stale`, `staleInputs`, `staleAge` and `isStale` stay as they
    are. Every screen and export that already shows a Mac's department or building gets the
    names.

##### 6. `Sources/Models/MobileSummary.swift`, `Sources/Services/SchoolFleetService.swift`, `Sources/Services/SummaryDeviceMaps.swift` (Modify)

*   **Type / Scope**: Swift model and services.
*   **Proposed Changes**: `MobileSummary.isStale`, `SchoolFleetService.Device.daysSinceCheckin`
    and `SummaryDeviceMaps`'s private `wholeDays` (`:215-217`) call
    `StaleRule.wholeDays(from:to:)` and clamp a negative result to 0, as they do today.
    `SchoolFleetService.DEPDevice` gains `var locationId: String? = nil` (the default keeps
    `DemoData+School.swift:132` compiling). `SchoolFleetService` gains
    `loadLocations(dataDir:) -> [String: String]`, a bounded read of the `school-locations`
    snapshot that returns ID to name (snapshot names `school-locations`, `school_locations`, as
    `Engine/SchoolDashboard.swift:370` reads).

##### 7. `Sources/Services/LocationNames.swift` (Create), `Sources/Engine/HtmlReport.swift`, `Sources/Engine/JamfCLIDecoder.swift` (Modify)

*   **Type / Scope**: Swift service; report engine; decoder.
*   **Proposed Changes**: The department and building match in `resolvingLocationNames`
    (`HtmlReport.swift:963-992`) moves into `LocationNames.resolve`; the HTML report's function
    calls it and its output does not change. `LocationNames.siteName` is new logic.
    `MobileDeviceGeneral` (`JamfCLIDecoder.swift:1070-1088`) gets a hand-written `init(from:)`
    that decodes its existing fields as today and a new `var siteId: String? = nil` through
    `lenientText(forKey:)` (`:1429`), so a numeric site ID does not fail the row. The
    initialiser goes in an extension so the struct keeps its memberwise initialiser.

##### 8. `Sources/Models/DemoData+Devices.swift` (Create)

*   **Type / Scope**: Demo data.
*   **Proposed Changes**: Demo `FleetDevice` values for every platform, with departments on some
    and none on others, built from the existing demo Mac, mobile and School data so the demo
    counts on other screens still match.

##### 9. Tests for Group 1

*   **Create**: `Tests/FleetDeviceConvertersTests.swift` (each source; a missing key becomes
    `notReported`; School rows from `SchoolRows`; ADE location; a Mac with no Jamf binary has
    no stale age); `Tests/FleetDeviceStoreTests.swift` (sources per workspace kind; Protect
    pairs, with a duplicate; risk level and management findings equal the existing services'
    results; `resolve` for a change and for no-prestage; no reload on unchanged stamps; verdicts derived again on a rules change; cleared on
    profile switch; a refused read becomes `unreadable`); `Tests/StaleRoutingTests.swift` (the
    Mac converter's verdict equals `DeviceInventoryRecord.isStale` on the existing fixtures;
    mobile, School and device-map day counts unchanged, including a future date; band ends at
    exactly 1x, 3x and 6x; a Mac with no age has no band); `Tests/DeviceQueryTests.swift` (each predicate; predicates joined
    with "and"; `anyOf`; `change` and `noPrestage` with resolved, empty and nil sets; grouping;
    "Not set"; the offer rule; sort; encode and decode); `Tests/AttentionReasonTests.swift`
    (reasons per platform; severity order; reasons over their level first; one group per
    device; the "nothing to do" line);
    `Tests/LocationNamesTests.swift` (IDs to names; a Mac record gets its names; mobile site by
    numeric and text ID; an unknown ID stays unset; a missing snapshot; the HTML report's
    output unchanged).
*   **Modify**: `Tests/StaleRuleTests.swift`, `Tests/StaleDeviceServiceTests.swift` (bands),
    `Tests/MobileSummaryTests.swift`, `Tests/SchoolFleetServiceTests.swift` (routed day counts,
    `locationId`, the locations loader).

#### Group 2: the row, the Devices screen, the page and the export (beside the old screens)

##### 10. `Sources/Views/DeviceRow.swift` (Create)

*   **Type / Scope**: SwiftUI view.
*   **Proposed Changes**: The shared row's cells (name with model, platform, serial, OS, last
    contact with its colour and secondary text, readings, reason) as small views usable inside
    a `Table` column and inside a plain stack. Holds copies of `DevicesView.riskPillText`,
    `riskTone` and `priorityRiskBadgeText`. The last-contact cell carries the accessibility
    value `SchoolDevicesTable.checkinAccessibilityValue` gives today. `#Preview` in `#if DEBUG`, dark, at
    `PageScaffold.minSupportedWidth`.

##### 11. `Sources/Views/DeviceListView.swift`, `Sources/Views/DeviceListView+Filters.swift`, `Sources/Views/DeviceListView+Table.swift` (Create)

*   **Type / Scope**: SwiftUI views.
*   **Proposed Changes**: The Devices screen of section 4. The table's row type is
    `enum DeviceTableRow { header(DeviceGroup), device(FleetDevice) }`; groups are
    `DisclosureTableRow`s. The view calls `FleetDeviceStore.resolve(query)` and passes the result to `apply`. Shows
    the difference sentence of section 7 when the query carries a shown figure. Bodies kept
    small for the Swift 6.1 type-checker.

##### 12. `Sources/Views/DevicePageView.swift`, `Sources/Views/DevicePageView+Sections.swift` (Create)

*   **Type / Scope**: SwiftUI views.
*   **Proposed Changes**: The page of section 9. Holds copies of Device Lookup's ID fallback
    and "Open in Jamf Pro" URL builder, and of `DevicesView.sourceRowLabel`, `contactText` and `timestampText`
    (`Views/DevicesView.swift:1229,1629,1634`; `contactText` is the page's Jamf Pro Last
    Contact row, which is a different date from the list's check-in cell), and of
    `DeviceLookupView.refreshRefusalToast`, `staleSince` and `cliCommand`; the originals are deleted in Group 5. "Refresh from
    server" calls `CLIBridge.deviceDetailWithProvenance` or
    `mobileDeviceDetailWithProvenance` behind `EnvironmentProfiles.proCommandRefusal`.

##### 13. `Sources/Services/DeviceExport.swift`, `Sources/Services/CSVFields.swift` (Create), `Sources/Services/StaleDeviceService.swift` (Modify)

*   **Type / Scope**: Swift services.
*   **Proposed Changes**: `DeviceExport.csv(devices:query:)` in `Localization.english`.
    `CSVFields` holds `csvField`, `csvQuoted` and `formulaGuarded`, moved from
    `StaleDeviceService` with `isPlainNegativeNumber`, which keeps one-line forwards so its other callers are untouched.

##### 14. `Sources/Services/WorkspaceStore.swift`, `Sources/App/ContentView.swift`, `Sources/Views/DevicesChangeFilterBanner.swift`, `Sources/Models/DeviceQuery.swift` (Modify)

*   **Type / Scope**: Store, app shell, banner, query.
*   **Proposed Changes**: Add `pendingDeviceQuery`. The `devices` route shows `DeviceListView`,
    and its label reads "Devices". `schoolTabs` gains `devices`, so a Jamf School workspace
    can open the new list and School links work in Groups 3 and 4. The old School tab is
    already labelled "Devices" (`WorkspaceStore.swift:1630`) and is not relabelled, so until
    Group 5 a School sidebar shows two entries with that label; this exists only between
    commits on the development branch and never ships. The
    `.navigateToTab` handler sets `pendingDeviceQuery` when the user info carries a query. So
    that links still sending the old Mac values keep working until Group 3 repoints them,
    `DeviceQuery` gets the temporary `init(legacy:change:stamps:)`: `.management` maps to
    `anyOf` over every `reason(.management(finding))`, `.security` to `anyOf` over
    `reading(control, off)` for the four controls; `all` to no predicate; `stale` to
    `reason(stale)`; `contactGap` to `reason(contactGap)`; `binaryMissing` to
    `reason(noJamfBinary)`; `patch` to `reading(patchFailures, some)`; `priorityAction` to
    `reason(highRisk)`; `noPrestage` to `noPrestage(stamps)`. Its one call site is the
    `.navigateToTab` handler: when the user info carries no query and the destination is
    `devices`, it builds the query from the old values it still sets. The banner is used
    with its existing memberwise initialiser and keeps `notInList` and `onClear`. The Mobile Devices
    and Device Lookup screens are untouched in this group.

##### 15. Tests for Group 2

*   **Create**: `Tests/DeviceExportTests.swift` (rows, order, headers, Group and Reason columns,
    English under another language, CRLF and quotes by scalar);
    `Tests/DeviceListLayoutTests.swift` and `Tests/DevicePageRenderTests.swift` (render at
    `PageScaffold.minSupportedWidth` in demo mode for each workspace kind);
    `Tests/DeviceLegacyLinkTests.swift` (each `DeviceFilter` case maps to a query that matches
    the same Macs `buildRows` matched, including the two unions).
*   **Modify**: `Tests/SchoolWorkspaceTests.swift` and `Tests/TabVisibilityTests.swift` (a School
    workspace now has `devices`; the label at `:111`); `Tests/QolFleetDrillDownTests.swift`
    (`:84`) and `Tests/ScreenLoadTests.swift` (`:475`) for the label;
    `Tests/ChangeFilterRenderTests.swift` (it renders the `devices` route, now the new list).

#### Group 3: count links and the shared row on other screens

One row per count. Each change replaces a `DeviceFilter`, a `Tab.mobileFleet` or
`Tab.schoolDevices` link, or adds a link where none exists.

| Count | File | Query |
|---|---|---|
| Issues-block device figures | `Sources/Models/IssueRules.swift` (`:81`), `Sources/Views/IssuesBlock.swift` | Per figure; stale carries the shown figure |
| Overview Devices tile, header counts | `Sources/Views/OverviewView+Header.swift`, `Sources/Views/OverviewView+Sections.swift` (`:83`) | platform |
| Score cards | `Sources/Models/ScoreCardFigures.swift`, `Sources/Views/OverviewView+Cards.swift` | per section 7, with the shown figure |
| Platform bar and cards | `Sources/Views/DevicePlatformBar.swift`, `Sources/Views/PlatformOverviewSection.swift` (`:33-34`) | platform; platform + `field(osVersion)` |
| Mobile card and its tiles | `Sources/Views/MobileOverviewCard.swift`, `Sources/Models/MobileOverviewTile.swift`, `Sources/Views/MobileDevicesSection.swift` (`:143`); `Sources/Models/MobileFinding.swift` gains a function that gives each finding's query (its old `navigationUserInfo` at `:221,227` stays until Group 5) | platform + predicate |
| "Since last collect" rows | `Sources/Views/OverviewChangesCard.swift`, `Sources/Models/OverviewChanges.swift`, `Sources/Services/WorkspaceStore+ChangeFilter.swift` | `change(ChangeFilter)`; senders call the query's `navigationUserInfo()`; `ChangeFilter.swift` itself is not edited until Group 5 |
| Overview detail rows | `Sources/Views/OverviewView+Detail.swift` (`:397`) | per row |
| School tiles | `Sources/Views/SchoolOverviewView.swift` (`:160`), `Sources/Views/SchoolDeviceHealthCard.swift`, `Sources/Models/SchoolDeviceHealth.swift` | School + predicate; "ADE devices not enrolled" gets its help text |
| Security Posture counts | `Sources/Views/SecurityPostureView.swift` (`:464`) | Mac + `reading(fact, off)`; "any gap" uses `anyOf` |
| Actively Exploited Vulnerabilities, per version | `Sources/Views/SecurityPostureView.swift` (`:360`) | Mac + `field(osVersion)` |
| Patch Compliance "Devices With Failures" | `Sources/Views/PatchView.swift` | Mac + `reading(patchFailures, some)` |
| Health Audit rows | `Sources/Views/AuditView.swift` (`:1948`), `Sources/Views/ContactGapSection.swift`, `Sources/Views/ManagementHealthSection.swift` (`:83,155`) | `reason`; "any finding" uses `anyOf`; `noPrestage(EnrollmentSafetyNet.Stamps(devices:scope:computers:))` built from the stamps the row holds |
| Jamf Protect counts | `Sources/Views/ProtectAgentsCard.swift`, `Sources/Views/ProtectView.swift` | `reason` or `reading`, only on a Jamf Pro or Jamf School workspace |
| Fleet last-seen and encryption counts | `Sources/Views/FleetOverviewView.swift` (`:322`) | `ageBand` with the shown figure (the summary's buckets do not leave out Macs with no Jamf binary, the list does), `reading` (the rest of Fleet is Group 4) |
| Unlinked counts (help text only) | `Sources/Views/CompliancePostureView.swift`, `Sources/Views/ComplianceBenchmarksView.swift`, `Sources/Views/UpdatesView.swift`, `Sources/Views/DDMBlueprintView.swift`, `Sources/Views/ExtensionAttributesView.swift`, `Sources/Views/GroupsView.swift`, `Sources/Views/DeploymentHealthSection.swift`, `Sources/Views/PatchView.swift`, `Sources/Views/AuditView.swift` | none; the strings of section 7 |

##### 16. The files in the table above (Modify)

*   **Type / Scope**: Overview, School, posture, patch, audit and Protect models and views.
*   **Proposed Changes**: As the table states. Every link goes to `Tab.devices` with a query.
    The old `pending(from:destination:)` functions on `ChangeFilter` (`:148`), `MobileFinding`
    and `EnrollmentSafetyNet.Stamps`, and `ChangeFilter.navigationUserInfo()` (`:141`), stay
    until Group 5, because `App/ContentView.swift:208,210,212` and the old views still call them.
    After this group no sender uses `DeviceFilter` or the four old pending values.

##### 17. `Sources/Views/OutreachView.swift`, `Sources/Views/ProtectView.swift`, `Sources/Views/OverviewView+Layout.swift`, `Sources/Views/OverviewView.swift`, `Sources/Views/OverviewView+Cards.swift`, `Sources/Services/OverviewLiveData.swift` (Modify)

*   **Type / Scope**: SwiftUI views and their data.
*   **Proposed Changes**: Offline Outreach draws `DeviceRow` cells for name, platform, serial, OS
    and last contact and keeps its own contact columns, its export and its tier tiles'
    action (each shows that tier in the screen's own table; the tiles do not link to Devices). The Jamf Protect computer
    list draws `DeviceRow` cells from `ProtectComputerRow` values (converted for display only;
    they do not enter the store) and loses its two 50-row caps (`ProtectView.swift:614,734`). Recent Activity draws
    `DeviceRow` from the store's devices, newest last contact first, and `OverviewLiveData`
    stops building its own rows; `RecentDeviceRow` (`OverviewLiveData.swift:6`) is removed, and its use
    at `OverviewView.swift:34` and `OverviewView+Cards.swift:297` (`RecentDeviceRow.ID`)
    becomes `FleetDevice.ID`; "View all"
    opens Devices.

##### 18. Tests for Group 3

*   **Create**: `Tests/CountLinkParityTests.swift`: one case per linked row of section 7 on
    fixtures, asserting the list's count equals the figure shown or the difference sentence is
    produced; one case per unlinked row asserting its help text; the Jamf Protect list shows
    every row of a 120-computer fixture; a fixture with a Mac that has no Jamf binary, for the
    Fleet last-seen bands (difference sentence); Offline Outreach and Recent Activity rows render
    through `DeviceRow`.
*   **Modify**: `Tests/IssueRulesTests.swift`, `Tests/MobileFindingsTests.swift`,
    `Tests/ClickThroughTests.swift`, `Tests/QolFleetDrillDownTests.swift`,
    `Tests/ChangeFilterTests.swift`, `Tests/ChangeFilterRenderTests.swift`,
    `Tests/ChangeFilterStoreTests.swift`, `Tests/OverviewLiveDataTests.swift`,
    `Tests/ManagementCardTests.swift`, `Tests/SecurityPostureServiceTests.swift` (each for the
    link it asserts).

#### Group 4: the Fleet screen

##### 19. `Sources/Views/FleetOverviewView.swift` → `Sources/Views/FleetView.swift` (Rename and Modify), `Sources/Views/FleetView+Mobile.swift` (Create), `Sources/Views/FleetDeviceMapsSection.swift`, `Sources/Services/WorkspaceStore+FleetOverview.swift`, `Sources/Services/WorkspaceStore.swift`, `Sources/App/ContentView.swift`, `Sources/Models/DemoData+Mobile.swift`, `Sources/Models/DemoData+Security.swift`, `Sources/Views/MobileFleetView.swift` (Modify)

*   **Type / Scope**: SwiftUI views, their model, the tab table, demo data.
*   **Proposed Changes**: Fleet holds the platform bar, platform cards, supervision, enrolment
    method, encryption and last-seen bands. The issues block, Stability tile and trend card,
    and the Stale and Patch tiles are removed from it. `FleetView+Mobile` holds copies of the
    supervision and enrolment cards from `MobileFleetView` and the School managed and
    supervised cards from `SchoolDevicesView`, reading `FleetDeviceStore`, together with
    `supervisionColor`, `supervisionPill`, `tableHeight` and the row-height constants.
    `MobileFleetView.makeDemoSnapshot()`, `makeDemoDevice` and `makeDemoProfiles` move to an
    extension of `DemoData` in `DemoData+Mobile.swift`; the renamed view type is `FleetView`;
    `stabilityWord`, `stabilityPillText` and `stabilityAccessibilityLabel`
    (`FleetOverviewView.swift:359-378`) go with the Stability tile; their only other caller is
    `FleetOverviewStabilityTests`. `makeDemoSnapshot`'s callers
    (`DemoData+Mobile.swift:17,29,40`, `DemoData+Security.swift:482`,
    `DemoData+Devices.swift:16`, `MobileFleetView.swift:153`) call it in its new place. The label of `fleet` is "Fleet"; `schoolTabs`
    gains `fleet`. Every count links.
*   **Added after Group 3 (2026-12-12)**: a per-reason filter on the Devices list. Grouped by
    reason, Needs attention lists each device under its first reason only, so the full set for
    one reason opens today only from that reason's Overview tile. Design it with this group's
    links; Group 3 left it out.

##### 20. Tests for Group 4

*   **Create**: `Tests/FleetViewRenderTests.swift` (Fleet in demo mode for a Jamf Pro and a Jamf
    School workspace at `PageScaffold.minSupportedWidth`; the mobile and School cards read the
    store; a Jamf Protect-only workspace has no Fleet tab).
*   **Delete**: `Tests/FleetOverviewStabilityTests.swift` (the tile it tests is removed from
    Fleet; the Overview's stability figure is separate and untouched).
*   **Modify**: `Tests/FleetOverviewActiveWorkspaceTests.swift`, `Tests/PlatformOverviewTests.swift`,
    `Tests/FleetDeviceMapTileTests.swift`, `Tests/Engine/ChartPaletteTokenTests.swift`,
    `Tests/PageTableMetricsTests.swift`, `Tests/DemoDataOperationsTests.swift`,
    `Tests/OverviewMobileSectionTests.swift`, `Tests/MobileFleetServiceTests.swift`,
    `Tests/MobileFindingsTests.swift` (`makeDemoSnapshot` at `:467`),
    `Tests/PercentFormatTests.swift` (its path allow-list names the renamed file),
    `Tests/LightModeRenderTests.swift`, `Tests/ChartsA11yTests.swift`,
    `Tests/SchoolWorkspaceTests.swift` (a School workspace now has `fleet`).

#### Group 5: remove the old screens (one step)

##### 21. `Sources/Views/SchoolDeviceTiles.swift` (Create); `Sources/Views/DevicesView.swift`, `Sources/Views/DevicesView+List.swift`, `Sources/Models/DeviceSortRow.swift`, `Sources/Views/MobileFleetView.swift`, `Sources/Views/SchoolDevicesView.swift`, `Sources/Views/DeviceLookupView.swift`, `Sources/Services/DeviceLookupIndex.swift` (Delete)

*   **Type / Scope**: SwiftUI views, model, service.
*   **Proposed Changes**: Deleted, except that `SchoolDeviceTiles`
    (`SchoolDevicesView.swift:251`) moves unchanged to the new `SchoolDeviceTiles.swift`,
    because `SchoolOverviewView.swift:47` and `PresentView+Steps.swift:12` use it; neither
    needs an edit. `SchoolDevicesTable` (`:303`) is deleted. `DeviceFilter` goes with
    `DevicesView.swift`. Fate of the helpers tests still call:

    | Helper | Fate |
    |---|---|
    | `DevicesView.evaluationDate`, `.Figures` | Replaced by the store's evaluation date and derived fields; cases move to `FleetDeviceStoreTests` |
    | `DevicesView.fileVaultTileValue` | Dropped with the Computers tiles, and its cases with it |
    | `DevicesView.exportCSV` | Replaced by `DeviceExport.csv`; cases move to `DeviceExportTests` |
    | `DevicesView.riskPillText`, `.riskTone`, `.priorityRiskBadgeText` | Already copied to `DeviceRow.swift` (item 10) |
    | `DeviceLookupView.refreshRefusalToast`, `.staleSince`, `.cliCommand` | Already copied to the device page (item 12) |
    | `DevicesView.scanSectionModel` (per-Mac DDM and MDM lines) | Moved to the device page before the deletion (`DevicePageView+Scan.swift`); not copied in item 12 |
    | `SchoolDevicesView.Filter`, `.filtered` | Replaced by `DeviceQuery`; cases move to `DeviceQueryTests` |
    | `SchoolDevicesTable.checkinAccessibilityValue` | On `DeviceRow`'s last-contact cell (item 10) |
    Correction (built tree): `contactText`, `timestampText`, `sourceRowLabel` and
    `refreshRefusalToast` have no copy on the device page, and their tests go with them; the
    ID fallback and the URL builder are on the device page (item 12), and the mobile and School
    cards and statics in `FleetView+Mobile.swift` (item 19). `changeKeep` is replaced by
    `DeviceQueryInputs.changeKeys` and `buildRows` by `DeviceQuery.apply`; they have no copy.

##### 22. `Sources/Services/WorkspaceStore.swift`, `Sources/App/ContentView.swift`, `Sources/Models/DeviceQuery.swift`, `Sources/Models/ChangeFilter.swift`, `Sources/Models/MobileFinding.swift`, `Sources/Models/EnrollmentSafetyNet.swift`, `Sources/Views/SettingsView.swift`, `Sources/Views/Sidebar.swift`, `Sources/Views/OverviewView.swift` (Modify)

*   **Type / Scope**: Store, app shell, models, settings, sidebar.
*   **Proposed Changes**: `Tab` loses `mobileFleet`, `schoolDevices` and `deviceLookup`; add
    `Tab.resolving(legacy:)` and use it at the three `Tab(rawValue:)` sites
    (`WorkspaceStore.swift:1813`, `ContentView.swift:198`, `OverviewView.swift:262`).
    `schoolTabs` loses `.schoolDevices`. In `TabVisibility.limited(to:)`
    (`WorkspaceStore.swift:1771-1791`) the Jamf Pro branch loses its `.schoolDevices` and
    `.mobileFleet` lines; the Jamf Protect-only keep-set is unchanged (it has neither
    `devices` nor `fleet`). `isCoreTab`, `navGroups` and the icon table are updated.
    `pendingDevicesFilter`, `pendingMobileFilter`, `pendingChangeFilter` and
    `pendingSafetyNetStamps` (`ContentView.swift:206-213`, `WorkspaceStore.swift:88-94`) are
    removed, with the three removed routes, the temporary `DeviceQuery.init(legacy:)`, and the
    old `pending(from:destination:)` functions on `ChangeFilter`, `MobileFinding` and
    `EnrollmentSafetyNet.Stamps`, `ChangeFilter.navigationUserInfo()` and
    `MobileFinding.navigationUserInfo()` (`:220`). `devices` stays a core tab, so a stored
    hidden Mobile Devices or Device Lookup does not hide Devices. Sidebar Visibility
    (`SettingsView.swift:1247`) lists the 3.0 screens; a forced `hiddenTabs` naming a removed
    screen shows no error. The sidebar's device count reads the store.

##### 23. Tests for Group 5

*   **Create**: `Tests/LegacyTabTests.swift` (the three old names resolve to `devices`; an unknown
    name gives nil; a `hiddenTabs` string with the old names parses; `Tab(rawValue:` appears in
    the three known files only inside `Tab.resolving(legacy:)`; a Jamf Protect-only workspace
    has no Devices or Fleet tab).
*   **Delete**, with where their cases go:

    | Deleted test file | Cases move to |
    |---|---|
    | `Tests/DevicesViewListCacheTests.swift`, `Tests/SchoolDevicesRowCacheTests.swift` | `FleetDeviceStoreTests` |
    | `Tests/DeviceSortRowTests.swift`, `Tests/DevicesDeepLinkTests.swift` | `DeviceQueryTests` |
    | `Tests/DevicesLayoutTests.swift`, `Tests/DevicesScanSectionsTests.swift` | `DeviceListLayoutTests`, `DevicePageRenderTests` |
    | `Tests/DevicesRiskRatingTests.swift`, `Tests/DevicesSourceRowLabelTests.swift` | `FleetDeviceStoreTests` (the rating, through the service), `DevicePageRenderTests` |
    | `Tests/DeviceLookupIndexTests.swift`, `Tests/DeviceLookupCommandHintTests.swift`, `Tests/DeviceLookupViewURLTests.swift` | `DevicePageRenderTests`; index cases are dropped with the index |
    | `Tests/DeviceLegacyLinkTests.swift` (from Group 2) | dropped with the adapter |

*   **Modify** for the removed `Tab` cases, pending values, views and helpers:
    `Tests/TabVisibilityTests.swift`, `Tests/SidebarVisibilityListTests.swift`,
    `Tests/SidebarDeviceCountTests.swift`, `Tests/ScreenLoadTests.swift`,
    `Tests/EnvironmentProductsTests.swift`, `Tests/DemoDataEnvironmentTests.swift`,
    `Tests/DemoDataManagementTests.swift`, `Tests/DeviceSecurityStateTests.swift`,
    `Tests/JamfCLIUpdateGuardTests.swift`, `Tests/ManualCollectTickLockTests.swift`,
    `Tests/OneCollectAtATimeTests.swift`, `Tests/ManagementProductGateTests.swift`,
    `Tests/QolOpsScreensTests.swift`, `Tests/StaleDataBannerTests.swift`,
    `Tests/SchoolDeviceScanTests.swift`, `Tests/LocalizationValueTests.swift`,
    `Tests/LocalizationLayoutTests.swift`, `Tests/DataFolderRefusalTests.swift`,
    `Tests/ContactGapFindingsTests.swift` (`contactText` now on the device page),
    `Tests/SchoolWorkspaceTests.swift`, `Tests/SchoolFleetServiceTests.swift`,
    `Tests/ClickThroughTests.swift` (`.schoolDevices`), `Tests/LightModeRenderTests.swift`,
    `Tests/MobileFleetServiceTests.swift`, `Tests/ChangeFilterTests.swift` (`changeKeep` cases
    move to `DeviceQueryTests`), `Tests/ManagementCardTests.swift` (`buildRows` cases move to
    `DeviceQueryTests`; `timestampText` now on the device page),
    `Tests/QolFleetDrillDownTests.swift`, `Tests/MobileFindingsTests.swift`
    (`MobileFinding.pending`, `Tab.mobileFleet` at `:338-345`),
    `Tests/AccessibilitySweepTests.swift` (the check-in accessibility value, now on
    `DeviceRow`). No golden file changes: no report number moves.

#### Group 6: documents

##### 24. `CHANGELOG.md`, `README.md` (Modify)

*   **Type / Scope**: User documents.
*   **Proposed Changes**: 3.0 notes: the Devices and Fleet screens; removed screens; hiding
    Mobile Devices or Device Lookup no longer has an effect; Department and Building now filled
    for Macs; the Overview's stale figure and the list can differ and why; the Jamf Protect
    list is no longer capped at 50.

##### 25. `docs/architecture/app-architecture.md`, `docs/wiki/03-App-Dashboards.md`, `docs/wiki/08-Jamf-School.md`, `docs/wiki/11-Data-Provenance.md`, `docs/wiki/14-Managed-Preferences.md`, `docs/wiki/Glossary.md` (Modify)

*   **Type / Scope**: Architecture reference, wiki source.
*   **Proposed Changes**: The device record, store and query in the Key services table and key
    views; screen names and screenshots; what Jamf School gets and lacks; zero, not reported
    and not collected; the `hiddenTabs` names that no longer apply; the stale words.

##### 26. `docs/superpowers/specs/2026-12-10-device-work-design.md` (Create)

*   **Type / Scope**: Design record.
*   **Proposed Changes**: This document, copied by hand by the owner once approved, dated the
    day it is copied.

### Verification Plan

*   **Compilation/Build**: `cd app && swift build --build-tests`, on the host (Swift 6.4) and in
    both CI-parity toolchains (Swift 6.1 and 6.2) before each group is called done.
*   **Unit Tests**: `cd app && swift test`, one run at a time; the full suite at the end of each
    group, with executed and failed counts reported.
*   **Static Analysis & Linting**: the `class-sweep` skill over each group's diff (stale
    routing, absent-is-not-zero, unreadable-is-not-absent, product gates, path building,
    `Localization.english`), with its block kept for the record; `swift-format lint` on touched
    files as a hint only.
*   **Test Coverage Requirement**: every predicate, every reason and every row of section 7's
    two tables has a test; no percentage target.
*   **E2E/Integration**:
    *   The `verify` skill (the included CLI on committed fixtures) after Group 1, to show the
        workbook and HTML report are unchanged.
    *   `JRC_L10N_LAYOUT=1 swift test --filter LocalizationLayoutTests` for the new screens in
        seven languages.
    *   `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` unchanged and
        passing.
    *   Measurements with a release build on synthetic 6,000, 15,000 and 25,000-device
        workspaces (the 15,000 and 25,000 ones are generated for this with the owner's
        existing large-fleet generator, which is kept outside the repository; any generator
        that gives the same device count per source, the same share of Macs with a department
        and the same share with Jamf Protect can stand in): store load, `apply`,
        first rows, peak memory, and the grouped table with one group of 20,000 rows. Each is
        compared with the limits in the Non-Functional Requirements, and the numbers are
        written into this document. A miss on the grouped table takes the fallback in the Open
        Questions.
    *   A workspace whose Mac snapshot is over 256 MB shows the size refusal on Devices.
    *   Upgrade check: a 2.13 install with Mobile Devices hidden and a custom Overview layout
        opens 3.0 with Devices and Fleet in the sidebar and no error.
    *   The owner's visual pass at `PageScaffold.minSupportedWidth` for Devices, the device
        page and Fleet, on a Jamf Pro NFR tenant workspace, a Jamf School workspace, a
        Protect-only workspace and demo mode. Layout commits are marked DRAFT until then.

--------------------------------------------------------------------------------

*Drafted with EGM*
