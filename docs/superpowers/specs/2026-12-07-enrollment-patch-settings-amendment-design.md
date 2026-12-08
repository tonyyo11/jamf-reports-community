# Enrollment safety net, patch policies that cannot patch, and management settings (2.13 amendment)

*   **Author:** Tony Young
*   **Status:** Approved
*   **Date:** 2026-12-07
*   **Amends:** [Server and admin health (wave A)](2026-11-24-server-expiry-admin-health-design.md) and [Deployment and patching (wave C)](2026-11-25-deployment-and-patch-policy-health-design.md)

--------------------------------------------------------------------------------

## Overview

Jamf Reports 2.13 gains three read-only checks of a Jamf Pro server, collected through jamf-cli 1.38.0. All three are part of epic #421.

1.  **Enrollment safety net.** An Automated Device Enrollment (ADE) Mac that is wiped and powered on is forced to enroll again. That holds only while two things are true: Apple Business Manager assigns the Mac's serial to this server, and a computer prestage holds it. The app lists the Macs for which that no longer holds, as a section of the Management health card and tab.
2.  **Patch policies that cannot patch.** An enabled patch policy whose target version has no package in its patch title can never install anything. Jamf Pro refuses every edit to such a policy, yet still lists it as enabled. The app flags it on wave C's patch-policy rows.
3.  **Management settings.** The server's SSO, check-in, re-enrollment and log-retention settings are recorded as facts on their own Health Audit card and workbook tab. Each group shows the date the server last recorded a change to it, and a group changed in the last 30 days is listed first on the card. No setting value is graded: each is the organization's own choice, and no HTML sentence is written for a change.

This amendment revisits five earlier decisions. The Alternatives section restates each one.

*   **Reversed: wave C's Alternative B.** Wave C rejected the enrollment pipeline because no source carried a date. The ADE device list now supplies the dates.
*   **Built: wave C's Alternative A.** Wave C deferred "patch titles that cannot patch" until it could be built on `softwareTitleConfigurationId`. This amendment builds it.
*   **Reversed for four sources: wave A's Alternative E.** Wave A called settings "configuration, not health". This amendment shows four settings sources, in a card and tab apart from the health checks.
*   **Stands: wave A's Alternative B.** It kept server facts off the per-Mac Management health card. Part 1 is about Macs, so it sits on that card in a section of its own.
*   **Stands: wave C's Alternative J.** It kept App Installers out of wave A's set; this amendment's sources join that set on purpose.

A Jamf School workspace gets none of this: jamf-cli 1.38.0 has no ADE, prestage, patch-policy or settings commands for Jamf School.

### Terms

Wave A's "Terms used in this document" (collect tiers and their cadences, jamf-cli exit codes, run outcomes, the screens) apply here too. In addition:

*   **Finding**: gets one "Needs attention" sentence in the HTML report and is counted on its card, as wave A and wave C findings are.
*   **Fact**: a neutral count or value with no sentence and no warning colour.
*   **Advisory**: wave A's quiet handling of a refused or not-set-up source. An `[info]` line is logged, the run is never Partial, there is no retry for 7 days, and Data Freshness does not expect the source.
*   **Lands**: a collect saves the source's snapshot.
*   **In inventory**: the serial appears in the newest `computers` snapshot. Every serial compared in part 1 (inventory serials, ADE device-list serials and the prestage scope map's keys) goes through `HardwareEncryption.serialKey` (trimmed, upper-cased).
*   **NFR**: Jamf's not-for-resale Jamf Pro test server used by this project. It may be changed for captures and checks.
*   **Peer**: another Mac that writes the same synced workspace, and so can write the snapshots this Mac reads.

## The Problem

The enrollment guarantee, patch policies and server settings all fail quietly. Nothing in Jamf Pro calls attention to any of them.

**Enrollment.** Organizations rarely clean Apple Business Manager, and they do not need to: what matters is that an assigned Mac which powers on is forced back into management. Two things break that without notice:

*   A Mac is removed from every prestage, or its prestage assignment is removed, while it stays enrolled. After its next wipe it sets up as an unmanaged Mac.
*   Setup Assistant starts on a Mac but enrollment never finishes, and Jamf Pro never gets a record of it.

Jamf Pro shows each device's prestage and profile status one device at a time. It has no list of the Macs whose guarantee has lapsed. Checks during design on one server showed what matters:

*   `profileStatus` does not tell whether a Mac enrolled. Some `PUSHED` devices had no inventory record, and some `ASSIGNED` ones had one.
*   `prestageId` stayed set on a device whose prestage assignment had been removed. Only the prestage scope map showed it had left.

So the app must join three lists: the ADE device list, the prestage scope map, and inventory.

**Patch policies.** Removing a package from a patch title leaves every policy that targets that version unable to patch. Jamf Pro then refuses every update to such a policy with HTTP 409, "No packages are associated for target version …", including a change that only disables it; the policy can only be deleted. It still lists as enabled. On one server checked during design, about a third of the enabled patch policies targeted a version with no package. Such a policy never offers an install, so no Mac reports a failure.

**Settings.** Settings such as SSO bypass, check-in hooks, re-enrollment flushes and log retention decide how managed a fleet stays. They change rarely, often without a record that an auditor sees. Jamf Pro keeps a history of changes for three of the four groups. The app reads only the newest date from it, so a report can show "SSO settings last changed on <date>" without saving who changed them or how.

## Goals

*   **Evidence first.** Every new command has a fixture captured from a real server before its kind's code merges: real keys, nesting and JSON types, with every value replaced. Two captures are still open (see Open Questions):
    *   `profilePushTime` on a `PUSHED` row, which blocked PR 3b (finding B); resolved 2026-12-08 (see Open Questions);
    *   a non-empty `packages` entry on a title configuration, which blocks PR 2.
*   **Part 1, Macs only:**
    *   **Finding A:** a serial on this server's ADE device list that is in inventory but absent from the computer prestage scope map.
    *   **Finding B:** a device whose profile status is `PUSHED`, that is not in inventory, and whose profile push was within the last 30 days. Its wording says the record may also have been deleted on purpose, since nothing tells the two apart.
    *   **Facts:** "assigned, never enrolled", one count; and "enrolled, not on this server's ADE list". The second is worded apart from Management health's existing "not enrolled through ADE" fact.
    *   **Completeness:** each rule is judged only when its own inputs are present and from the same local day (the table in Part 1), and only when the login is known to see every computer.
*   **Part 2:**
    *   **Finding:** "no package for the target version", for enabled patch policies only. It is a flag beside wave C's pinned and lagging, outside wave C's row judgement, so wave C's summary basis and Trends are unchanged.
    *   **Fact:** "patch source off" for a title.
*   **Part 3:** four settings groups as facts, each with the date its server history last records a change. The card lists a group changed in the last 30 days first. Log retention has no history command, so it shows current values only.
*   **Nothing from a person or a sign-in reaches disk:**
    *   no usernames, notes or change details from the history commands;
    *   no asset tags, descriptions or colours from the ADE list;
    *   no group names or SAML/OIDC blocks from SSO;
    *   never the SSO failover URL.
*   **A refused read stays quiet.** It follows wave A's advisory rule, with one Config Doctor hint naming the privilege. A source that has landed before and is later refused or fails is reported like any failing source, and its last values read "as of <date>".
*   **Every new privilege is a Read privilege** (from jamf-cli's 1.38.0 command catalog). None is a write privilege.

## Non-Goals

*   **Mobile devices for part 1.** The mobile prestage scope map was empty on every server checked, so mobile membership cannot be confirmed.
*   **A "forgotten Mac" judgement.** Assigned-but-never-enrolled is stock or retired hardware far more often than a problem, so it stays a fact.
*   **ADE sync state.** The `syncState` object on each device row is not saved; the VPP/ADE-sync build owns sync state.
*   **Inventory preload records.** No server checked had any, and reading them needs a privilege over personal and purchasing data.
*   **The SSO failover URL.** It is a sign-in that bypasses SSO, and Jamf is expected to retire it.
*   **Grading settings.** No setting value is good or bad here, and no setting has an alert, a Trends series or an HTML sentence.
*   **"Last ran" for patch policies.** Deferred to 2.14 (Follow-ups).
*   **Daily-summary fields, Trends series and alert keys for any of the three parts.** None is added.
*   **Changes to the VPP/ADE-sync build's server-health card or kinds.**
*   **Jamf School.**
*   **Platform API workspaces.** All of these sources are skipped there, as wave A's are, until a gateway profile is tested.
*   **Any write to Jamf Pro.**

## Open Questions

*   **A non-empty `packages` entry.** Every captured title configuration had an empty `packages` list. The entry keys (`packageId`, `version`, `displayName`) come from the input notes and Jamf's API reference. PR 2 waits for one real non-empty entry, captured on NFR by adding a package to a title. If `list` never fills `packages` even for a title that has one, part 2 is dropped from 2.13 rather than flagging every enabled policy.
*   **`syncStatus` values.** One masked value was seen on both servers. It is not saved, so it is not blocking.
*   **Platform gateway.** Whether these commands are served through a Platform API profile is untested. Skipped there for now.

**Resolved**

*   **`profilePushTime` on a `PUSHED` row** (2026-12-08). A masked capture through jamf-cli 1.38.0 showed the field filled on every `PUSHED` row, as ISO 8601 with a UTC offset (`yyyy-MM-ddTHH:mm:ss±hh:mm`), the same form as the other two ADE dates; the statuses seen were `ASSIGNED`, `PUSHED`, `REMOVED` and `EMPTY`. Finding B is built (PR 3b), with `ade-devices-pushed.json` as its fixture.
*   **A real "cannot patch" row.** The policies seen in this state during design were deleted, so the 409 answer is the only record. The fixture is built from the captured title-configuration and patch-policy shapes, so it blocks nothing. A row can be reproduced on NFR if a live check is wanted.

## Critical User Journeys (CUJs)

### CUJ 1: A Mac drops out of every prestage

*   **Given**: A Jamf Pro workspace whose login can read ADE instances and computer prestages, and whose site scope has been judged whole (or does not apply to an API client). An enrolled Mac's serial is on the ADE list and absent from the prestage scope map.
*   **When**: The inventory-tier collect (every 48 hours) lands the ADE device list, the prestage scope and inventory on the same local day.
*   **Then**: The Management health card's "Enrollment safety net" section lists the Mac: "Enrolled, in no prestage: a wipe will not bring it back under management". The workbook's Management Health tab lists it with its serial, model and profile status as Jamf names it. The HTML report gets one "Needs attention" sentence.

### CUJ 2: Setup started, never finished

*   **Given**: A device whose profile status is `PUSHED`, pushed 4 days ago, with no inventory record.
*   **When**: The collect runs, inventory is from the same local day as the device list and no older than the push, and the login's site scope is judged whole or does not apply.
*   **Then**: The section lists it under "Setup started in the last 30 days, no Jamf Pro record (enrollment did not finish, or the record was deleted)". After 30 days it moves to the "assigned, never enrolled" count.

### CUJ 3: An enabled patch policy cannot patch

*   **Given**: An enabled patch policy targets a version whose package was removed from its title.
*   **When**: The day's first collect lands both the patch policies and the title configurations.
*   **Then**: Wave C's Deployment health card and tab mark the policy "No package for target version". The HTML report gets one "Needs attention" sentence. The policy's warning or critical level, and wave C's Trends counts, are unchanged.

### CUJ 4: SSO bypass is turned on

*   **Given**: An admin enabled SSO bypass on the server 3 days ago.
*   **When**: The collect lands the SSO settings and their history date.
*   **Then**: The Management settings card lists "SSO changed on <date>" first. The Management Settings tab shows every SSO value with its last-changed date. The HTML report gets no sentence.

### CUJ 5: A login without the new privileges

*   **Given**: A 2.12 workspace whose API role lacks Read Computer PreStage Enrollments and Read SSO Settings.
*   **When**: The first 2.13 collect runs.
*   **Then**: The run is OK, not Partial. Config Doctor shows one hint naming each missing privilege. In part 1's section, finding A reads "Not permitted: Read Computer PreStage Enrollments"; finding B and the facts still show. The SSO group reads "Not permitted: Read SSO Settings". A weekly quiet re-probe picks up a privilege added later, and Collect now picks it up at once.

### CUJ 6: Jamf School

*   **Given**: A Jamf School workspace.
*   **When**: Any collect, report or Health Audit runs.
*   **Then**: None of these commands runs, and the sections, card and tab do not appear.

## Technical Plan (Architecture)

### Base and order

This amendment merges after the VPP/ADE-sync build (`feat/2-13-vpp-ade-syncs`). That build edits `serverHealthKinds`, `ReportEngine.minimumJamfCLI`, `ServerHealthReduction`, `ServerHealth` and its card. This amendment adds to the first three and makes two small edits to `ServerHealth.swift`: seven `sourceName` cases, and `loadFact` made internal. It does not touch the server-health card or `ServerHealthSummaryFigures`.

PR 0 holds the fixtures. PR 1 is part 3, PR 2 is part 2, and PRs 3a and 3b are part 1. Each part can merge on its own once PR 0's fixtures and that part's open capture are committed.

### New sources

Every new source joins one new named set, `ReportEngine.serverStateKinds`, which is added to the existing union that forms `serverHealthKinds`. For the matrix kinds, every rule already keyed on `serverHealthKinds` then applies with no new path:

*   **Quiet refusal:** `StateFileStore.isAdvisory`, `advisoryHoldUntil` and `advisoryCauses` (7-day hold, `[info]` line, never Partial).
*   **Call limit:** `callTimeout` gives 180 s per call. `ade-devices` is the exception: its answer is the size of the fleet, so it uses the run's kind limit.
*   **Partial answers:** exit 7 is a failure and saves nothing.
*   **Platform API profiles:** the sources are skipped there.
*   **Reduction:** done before any byte reaches disk, in `ServerHealthReduction`, whatever `jamf_cli.keep_account_names` says.

One rule is narrowed. Joining `serverHealthKinds` also puts a kind in `notSetUpOnExit4Kinds`, which would read exit 4 as "not set up on this server" even after the kind has landed. So `untilFirstLandingKinds` becomes `["app-installers-deployments"].union(serverStateKinds)`: a new kind reads exit 4 as "not set up" only until it first lands, and after that exit 4 is an ordinary failure (wave C's rule).

The two kinds that run more than one command (`ade-devices` and the three settings kinds with history) apply the same seams themselves; the next section says how.

Each source is also a row in `minimumJamfCLI` at 1.38.0, the only version on which the commands were run. Each is optional in `jamf_cli.collect_skip`, default on, and not opt-in. In `sourceSides`, `sso-settings`, `re-enrollment` and `log-flushing` are server-wide and `.both`, like wave A's server facts; `client-check-in`, `ade-devices`, `computer-prestage-scope` and `patch-title-configurations` are `.mac`.

| Kind | Command(s) | Tier | Saved (allow-list) |
|---|---|---|---|
| `ade-devices` | `pro device-enrollments devices <instance id>`, once per instance | inventory | `{instances, rows}`: per row `serialNumber`, `model`, `profileStatus`, `profilePushTime`, `prestageId`, `deviceEnrollmentProgramInstanceId` |
| `computer-prestage-scope` | `pro computer-prestages scope` | inventory | `{serialsByPrestageId}` (serial to prestage ID, both strings) |
| `patch-title-configurations` | `pro patch-software-title-configurations list` | refresh, and each day's first run | per row `id`, `softwareTitleName`, `patchSourceEnabled`, `packages[].version` |
| `sso-settings` | `pro sso-settings get`, then `pro sso-settings history --sort date:desc --limit 1` | inventory | the six booleans and `configurationType`; `lastChanged`, `historyRead` |
| `client-check-in` | `pro client-check-in get`, then its `history` the same way | inventory | `checkInFrequency` and the eight booleans; `lastChanged`, `historyRead` |
| `re-enrollment` | `pro re-enrollment get`, then its `history` the same way | inventory | the five booleans and `flushMDMQueue`; `lastChanged`, `historyRead` |
| `log-flushing` | `pro log-flushing list` | inventory | `hourOfDay`; per policy `displayName`, `qualifier`, `retentionPeriod`, `retentionPeriodUnit` |

Every kept value has a stated JSON type. A value of another type is left out of its row, never coerced (the pattern `DeploymentSourceReduction` uses).

Never saved:

*   `assetTag`, `description`, `color`, `deviceAssignedDate`, `profileAssignTime`, `id` and `syncState` (ADE rows);
*   `groupEnrollmentAccessName`, `samlSettings`, `oidcSettings` and `enrollmentSsoConfig` (SSO);
*   the history rows' `username`, `note`, `details` and `id`;
*   every other title-configuration key.

`profileStatus`, `configurationType`, `flushMDMQueue` and `retentionPeriodUnit` are kept as Jamf sends them and shown as open text. The app never matches them against a fixed list, except `PUSHED` for finding B. Text from these snapshots (`model`, `profileStatus`, `displayName`) passes `ConfigSchema.displayText` when shown, since a peer can write the snapshots.

`patch-title-configurations` is collected on each day's first run, as wave C's `patch-policies` is (the first-run-of-day condition in `ReportEngine+CollectPlan.swift` is widened to include it), so both land on the same local day. Its call has the 180 s limit; a timeout is an ordinary failure, and part 2 then judges nothing that day.

### Kinds that run more than one command

The matrix loop in `ReportEngine.collect` already sends a few kinds to their own collect function. The benchmark collect (`ReportEngine+ComplianceBenchmarks.swift`) is the pattern for a kind that runs more than one call:

1.  each call goes through `invokeWithRetry` with its limit;
2.  a call that does not land goes to `recordUnlandedAttempt` with its exit and stderr signals;
3.  the merged raw payload goes to `saveCollectedPayload`, so the reduction, the save and `record(.landed)` stay one seam.

Both new functions follow it.

**`collectADEDevices`** (`Engine/ReportEngine+ADEDevices.swift`):

1.  It reads the newest `device-enrollment-instances` snapshot through `BoundedFile.readSnapshotLogged`. When that snapshot is missing, unreadable, turned off in `collect_skip` or not from the same local day, it logs `[skip] ade-devices: <reason>`, saves nothing and writes no `.last`. Part 1 then reads "Not judged: <reason>".
2.  It keeps each instance ID only when `ReportEngine.isNumericID` accepts it (1 to 20 ASCII digits), because a peer can write that snapshot and an ID goes into a command line.
3.  It runs one call per instance, one after another, with the run's kind limit. Each answer is read through `ReportEngine.listRows(of:)` (the captured `{totalCount, results}` envelope, a bare array, or `null`).
4.  When every instance answered and each answer's `totalCount` equals its row count, it hands `{instances: n, results: [...]}` to `saveCollectedPayload`. A readable, same-day instances snapshot that lists no instances saves `{instances: 0, results: []}`, which part 1 reads as "No Automated Device Enrollment instances on this server".

Otherwise:

*   A failed instance call fails the kind and saves nothing. Exit 7 is a failure. A per-instance exit 4 (an instance deleted since the snapshot) is an ordinary failure, never "not set up". Exit 5 on the first call before the kind has landed goes through the advisory rule.
*   A `totalCount` that differs from the row count fails the kind with a named cause.
*   The walk stops on the first timeout: a list the size of the fleet that timed out will time out again, and each call has the run's kind limit (60 minutes), so waiting for more would hold the tick lock for hours, and a GUI collect has no `runStop` budget. The kind is recorded failed with the timeout cause and nothing is saved.
*   It also stops on exit 3, 5, 6 or 8, or when `runStop` answers.

The matrix row for `ade-devices` comes after `device-enrollment-instances`, and `slowLast` never moves it ahead.

**`collectSettingsKind`** (`Engine/ReportEngine+ManagementSettings.swift`), for `sso-settings`, `client-check-in` and `re-enrollment`:

1.  It runs `get` through `invokeWithRetry` with `callTimeout`.
2.  When `get` exits 0 with a payload, it runs one `history --sort date:desc --limit 1` call (180 s).
3.  It hands `{get: <raw>, history: <raw or null>, historyError: <cause or null>}` to `saveCollectedPayload`. The kind's reducer reads that merged shape, keeps the `get` allow-list, and adds `lastChanged` (the first history row's `date`, only when it is a non-empty string) and `historyRead`.

The history call records nothing in `state/` and never changes the kind's outcome:

*   A failed or refused history call saves the snapshot with `historyRead: false`, and logs one `[info] <kind>: change history not read (<cause>)` line.
*   Because its refusal is not tracked separately, it is tried again on each inventory-tier run (every 48 hours). That costs one small call.
*   Each `history` command uses its group's own Read privilege.

`log-flushing` is an ordinary matrix row: it has no history command.

### Read side

```text
snapshots (newest of each kind, read through ServerHealth.loadFact, rooted at the data folder)
  ├─ ade-devices + computer-prestage-scope + computers + state/site-scope.json
  │     └─► EnrollmentSafetyNet.load ──► Management health card section, Management Health tab rows, HTML sentences
  ├─ patch-policies + patch-title-configurations
  │     └─► DeploymentHealth.load (one new field per patch row) + loadPatchTitles ──► Deployment health card, tab, HTML sentence
  └─ sso-settings + client-check-in + re-enrollment + log-flushing
        └─► ManagementSettings.load ──► Management settings card, Management Settings tab
```

`ServerHealth.loadFact` (made internal) already turns a kind's state files and newest snapshot into a state: not collected, not permitted, not set up, failed, unreadable, or a value with an "as of" date when the kind has failed since landing or is past `jamf_cli.max_cache_age_hours`. It also rejects planted files and clamps future stamps. Both new models read every kind through it, so a source that landed and later fails shows its last values "as of <date>", never as current.

### Part 1: `EnrollmentSafetyNet` (`Models/EnrollmentSafetyNet.swift`)

This is a new pure model, the only place part 1 is judged.

`EnrollmentSafetyNet.load(dataDir:records:maxCacheAgeHours:now:) -> EnrollmentSafetyNet`. `records` is the `DeviceInventorySnapshot` that `ManagementCard.load` already holds; unmanaged and binary-missing Macs are left out of finding A through `BinaryMissing`, as `ManagementHealth.init` leaves them out of every finding. The result carries a section state, and for each rule its state, rows and count.

**Mac rows only.** A device row is a Mac when its `model` starts with "Mac" or "iMac". Other rows are counted once as "not Macs, not judged" and never listed.

**Section state**, the first that applies, in this order:

1.  The `ade-devices` state from `loadFact`: not collected, not permitted, not set up, failed, unreadable or stale wins, and nothing is judged. A landed `{instances: 0}` reads "No Automated Device Enrollment instances on this server".
2.  The newest `computers` snapshot is not from the same local day as the device list: "Not judged: inventory is from <date>".
3.  Site scope does not show that the login sees every computer: "Not judged: <reason>". `state/site-scope.json` is written once per collect by `ReportEngine+SiteScope.swift`. Part 1 judges only on `whole`, or `notApplicable` for an API client (which has no site), and only when the record shows the computer side was compared. `SiteScopeRecord` does not record that today, so PR 3a adds `computersCompared: Bool?`, written by `ReportEngine+SiteScope.swift`. A record without the field (written by an older build, or by a peer Mac on 2.12), or with it false, reads as unknown, so a `whole` that came from the mobile side alone judges nothing. `unknown`, a missing file (`SiteScopeRecord.load` cannot tell it from `unknown`, so both share one sentence) and `limited` judge nothing, because a site-limited login whose scope has not been judged yet would list other sites' Macs as having no Jamf Pro record.

**Inputs per rule.** Every input must be from the same local day as the device list. To keep them in phase, `planCollect` treats `ade-devices` and `computer-prestage-scope` as due in any run that plans `computers` (they also keep their own inventory-tier cadence), so after a failure, a hold or a newly granted privilege the three land together on the next run that collects inventory.

| Item | Kind | Needs | Rule |
|---|---|---|---|
| Enrolled, in no prestage | finding A | device list, prestage scope, inventory, site scope | serial in inventory, serial not a key of `serialsByPrestageId` (keys normalised through `serialKey`, as inventory serials are) |
| Setup started, no Jamf Pro record | finding B | device list, inventory, site scope | `profileStatus == "PUSHED"`, serial not in inventory, `profilePushTime` parsed and within the last 30 days of the device list's stamp, and the `computers` snapshot no older than `profilePushTime` |
| Assigned, never enrolled | fact | device list, inventory, site scope | serial not in inventory and not finding B; one count |
| Enrolled, not on this server's ADE list | fact | every instance answered, inventory, site scope | a `computers` serial absent from the device list |

A rule whose own inputs are missing, refused or stale reads "Not judged: <reason>" while the other rules still show. For example, a refused prestage scope leaves finding A "Not permitted: Read Computer PreStage Enrollments" and judges B and both facts.

**Details:**

*   A blank or `-1` `prestageId` is consistent with finding A, but is not the test. The scope map is.
*   Dates are parsed with `ISO8601Time.parse`, which reads the captured `±hh:mm` offsets. A `PUSHED` row whose push time does not parse is not finding B and is counted under "assigned, never enrolled", never 0.
*   "Within 30 days" means 30 calendar days on this Mac's calendar, inclusive: a push exactly 30 days before the device list's stamp counts, and one 31 days before does not.
*   The fact "enrolled, not on this server's ADE list" is worded apart from Management health's existing "Not enrolled through Automated Device Enrollment", which says how a Mac last enrolled, not whether it is assigned now.

**Surfaces:**

*   **Card:** `ManagementCard` gains a `safetyNet` field, counted in `isEmpty` and loaded only when `AuditView` passes that the environment has Jamf Pro. `ManagementHealthSection` shows it as an "Enrollment safety net" section after the ADE token rows, with its own header and wording: devices, not "N of M Macs", since some are not in inventory. Finding lists show the first 10 serials, then "N of M". Finding A opens Computers with a filter; finding B is listed only, since those Macs have no inventory record. The facts are counts.
*   **Computers filter:** a chip-only `DeviceFilter` case, `.noPrestage`, kept out of the segment bar. `.navigateToTab` carries the stamps of the `ade-devices`, `computer-prestage-scope` and `computers` snapshots as JSON, as `ChangeFilter` does. Computers rebuilds the list through `EnrollmentSafetyNet`; when a stamp no longer resolves it shows "The data this list came from has been replaced; showing today's".
*   **Workbook:** rows written by their own step after the Management Health tab's existing rows, under a heading "Enrollment safety net", so a fleet with no computers still gets them. Finding rows list serial, model, profile status as Jamf names it, the finding and, for finding B, the push date. The facts are counts. The CHANGELOG announces the added rows.
*   **HTML report:** one "Needs attention" sentence per finding while its count is above zero. The facts get no sentence.
*   **Diagnostics:** no change. A diagnostic bundle stages no snapshots, and `DiagnosticRedactor.seedFromWorkspace` already harvests serial values from every JSON file in the data folder, so `ade-devices` serials are masked in the logs a bundle carries. PR 3a adds a test that proves it.

### Part 2: one field and one fact on wave C's patch rows

`DeploymentHealth.load` reads the newest `patch-title-configurations` snapshot beside `patch-policies`. Each `Row` gains:

*   **`titleConfigurationId: String?`**, read from the reduced patch-policy snapshot (it already keeps `softwareTitleConfigurationId`).
*   **`targetPackage: TargetPackageState`:**
    *   `hasPackage`;
    *   `noPackage`;
    *   `notJudged(reason)`, when any of the following holds:
        *   the row is an App Installers row (`notPatchPolicy`);
        *   the policy is disabled;
        *   the title configurations are not from the same local day as the patch-policy snapshot;
        *   the title configuration ID is missing, or its title row is not found;
        *   the target version is blank, or is not a version (for example "Latest", `notAVersion`).

    Versions compare trimmed and exact.

`DeploymentHealth.judge`, the levels and `DeploymentSummaryGroup` do not change, so wave C's Trends basis is unchanged. Patch source off is a per-title fact held apart from the rows: `DeploymentHealth.loadPatchTitles(dataDir:) -> PatchTitleFacts` lists titles with `patchSourceEnabled == false` (an absent key is not false).

**Surfaces:**

*   **Card:** the Deployment health card's patch-policy section lists "Cannot patch: no package for the target version" rows first, each "name: target <version>", and shows "Patch source off: N titles".
*   **Workbook:** the Deployment Health tab's patch-policy section gains one column, "Target package", added at the end of the row. Patch-source-off titles are listed after the section.
*   **HTML report:** one sentence when any enabled policy has `noPackage`.

### Part 3: `ManagementSettings` (`Models/ManagementSettings.swift`)

This is a new pure model over the four settings snapshots, each read through `ServerHealth.loadFact`. Each group:

*   has the state `loadFact` gives (not collected, not permitted, not set up, failed, unreadable, or values with an "as of" date when stale);
*   holds its saved values as an ordered list of `(label, value)` pairs, labels in English for reports and localized on screen;
*   holds `lastChanged: Date?` and `historyRead: Bool`.

`changedRecently` is true when `lastChanged` falls within 30 calendar days before the report's `now`, inclusive. The model judges no value.

**Surfaces:**

*   **Card:** a "Management settings" card (`ManagementSettingsSection`) after the Deployment health card on the Health Audit:
    *   groups changed in the last 30 days first, "<group> changed on <date>";
    *   then one line counting the groups whose history was read and shows no change: "N groups unchanged in 30 days";
    *   then each other group's line: "Change history not read", "No change history for this group" (log retention), or its state when it is not readable.

    The card shows on any Jamf Pro environment. On a mobile-only environment it shows the `.both` groups (SSO, re-enrollment, log retention).
*   **Workbook:** a "Management Settings" tab (`SheetID.managementSettings`) after "Deployment Health", in Full Instance and Operational. One section per group: every saved value, then "Last changed", "Change history not read" or "No change history for this group".
*   **HTML report:** none. The card and tab show the change date.

### Product, privilege and onboarding

All sources are Jamf Pro matrix rows, so a Jamf School workspace and a Protect-only environment never run them. Part 1 is gated on the Management card's load (above); the other surfaces check `environmentProducts.has(.jamfPro)`.

The new Read privileges are:

*   Read Computer PreStage Enrollments;
*   Read SSO Settings;
*   Read Computer Check-In;
*   Read Re-enrollment;
*   Read Retention Policy.

Read Device Enrollment Program Instances and Read Patch Management Software Titles are already required by existing sources.

The catalog builds the required list from every matrix row that is not opt-in, so the new rows need their own list:

*   `CommandCatalog.collectArguments()` leaves out the `serverStateKinds` rows.
*   New `usedWhenGrantedArguments()` and `usedWhenGrantedPrivileges()` cover those rows and the per-call argvs (`history`, `device-enrollments devices <id>`). `usedWhenGrantedPrivileges()` subtracts every privilege already in the required list (so Read Device Enrollment Program Instances and Read Patch Management Software Titles never appear twice). A `bundledUsedWhenGrantedPrivileges` constant is kept equal to it by a test.
*   Onboarding gets a second optional group, "Used when granted; the app works without them", above the admin-hygiene group.

Config Doctor's `server_health.not_permitted` row names each refused kind through `ServerHealth.sourceName`, which gains the seven names (Copy, PR 1 and PR 3a). Its title becomes "Some server sources are not permitted". When jamf-cli's error names no privilege, the row names the catalog's privilege for the kind's command.

## Risks and Mitigations

| # | Risk | Mitigation |
|---|---|---|
| 1 | The ADE device list is the size of the fleet and could exceed a call limit. | `ade-devices` uses the run's kind limit, not 180 s. Worst case added per inventory-tier run: one call per ADE instance, each bounded by the kind limit, stopped on the first timeout, so one run waits at most one kind limit (60 minutes) on it. |
| 2 | A deliberately deleted Jamf Pro record reads the same as a failed enrollment (finding B). | The wording names both causes, and the 30-day window ends the finding. |
| 3 | `list` may never fill `packages`, which would flag every enabled policy. | PR 2 waits for a captured non-empty entry. If `list` never fills it, part 2 is dropped from 2.13. |
| 4 | A peer can write the instance snapshot. | IDs are validated before use, a missing or unreadable snapshot is never read as "no instances", and a per-instance failure is an ordinary failure. |
| 5 | Part 1's three inputs drift onto different days (a failure, a timeout hold, a privilege granted mid-cycle), leaving part 1 "Not judged". | `ade-devices` and `computer-prestage-scope` are due whenever `computers` is planned, so the next inventory run lands all three together. |
| 6 | Extra calls per run. | Per inventory-tier run: one call per ADE instance, the prestage scope, three `get` and three `history` calls, and the log-retention list. Per day: one title list. Each settings call is small. |

## Alternatives Considered

Alternatives A, B, C, D and M revisit decisions in the two specs this one amends. Each says what is reversed, built or kept.

### Alternative A: Keep wave C's Alternative B (no enrollment pipeline)

*   **Pros**: No new privilege, no new per-instance walk.
*   **Cons**: Leaves the two cases that matter unseen: a Mac in inventory that has dropped out of every prestage (it would not be rebuilt by Automated Device Enrollment after a wipe), and setup that started in the last 30 days with no record in Jamf Pro.
*   **Reason for Rejection**: Rejected by author: wave C's reasons applied to "assigned but never enrolled", which this spec does not judge. The two findings here are defined by state, not by age: one needs the Mac to be in inventory, the other a profile push inside 30 days. "Assigned, never enrolled" stays a count, because organizations rarely clean Apple Business Manager. The prestage shape is now captured. Inventory preload stays out: it still needs a privilege that reads personal and purchasing data, and nothing here uses it. **Reverses wave C's Alternative B.**

### Alternative B: Keep wave C's Alternative A deferred

*   **Pros**: No new kind in 2.13.
*   **Cons**: An enabled patch policy that targets a version with no package never offers an install, so no Mac reports a failure, and nothing in the app says why it does nothing.
*   **Reason for Rejection**: Rejected by author: wave C deferred it to be built on `softwareTitleConfigurationId`, which this spec does. It judges enabled policies only. The weaker form wave C rejected, "titles with no packages", stays rejected: a server that patches through App Installers or only reports has no packages on any title. **Builds wave C's Alternative A.**

### Alternative C: Keep wave A's Alternative E for every settings source ("configuration, not health")

*   **Pros**: The server-health card stays about credentials and admin counts.
*   **Cons**: SSO bypass, check-in and re-enrollment behaviour, and log retention decide whether a Mac can drop out of management or lose its history, and an admin has no way to see when one changed.
*   **Reason for Rejection**: Rejected by author for the four sources in this spec (`sso-settings`, `client-check-in`, `re-enrollment`, `log-flushing`): each is read with a Read privilege and shown as a fact, never graded. The first three show their last-changed date. `log-flushing` has no change history: it is kept because log retention decides how much history Jamf Pro keeps for an audit, and it is shown as current values only, with "No change history for this group". The LAPS settings stay rejected: reading them still needs a write privilege on a read-only login. **Reverses wave A's Alternative E for these four sources only.**

### Alternative D: Part 3 on the Management health card (wave A's Alternative B)

*   **Pros**: One card fewer.
*   **Cons**: Management health is per-Mac; server settings mixed into it make both harder to read.
*   **Reason for Rejection**: Rejected by author: part 3 gets its own card and tab. Part 1 does join the Management health section, because its findings are per-Mac and sit beside the ADE token rows already there. **Wave A's Alternative B stands.**

### Alternative E: "Forgotten Mac" by age since assignment as a finding

*   **Pros**: One rule, no prestage call.
*   **Cons**: Age measures stock and retired hardware still in Apple Business Manager, not risk.
*   **Reason for Rejection**: Rejected by author: organizations rarely clean Apple Business Manager, and a Mac that comes on still enrolls through its prestage. "Assigned, never enrolled" is one count.

### Alternative F: Prestage membership from `prestageId` instead of the scope call

*   **Pros**: One call fewer and one privilege fewer.
*   **Cons**: Captures showed `prestageId` still set on a device that had left every prestage.
*   **Reason for Rejection**: Rejected after capture: only the prestage scope map tells a device that has left every prestage. A blank or `-1` `prestageId` only confirms it.

### Alternative G: Settings changes from snapshot differences

*   **Pros**: No history call.
*   **Cons**: Retention, the 48-hour inventory cadence, the empty first run and snapshots a peer can write make the date unreliable.
*   **Reason for Rejection**: Rejected by author: the server's history commands give the date of the change itself.

### Alternative H: A "changed since last collect" line

*   **Pros**: Reuses the existing change seam.
*   **Cons**: That seam compares with the previous day only, so a rare change shows for one day and is gone.
*   **Reason for Rejection**: Rejected by author: a 30-day window from the server's history date.

### Alternative I: One kind for all settings

*   **Pros**: One source, one row in Data Sources.
*   **Cons**: Four privileges; one refusal would hide the other three groups.
*   **Reason for Rejection**: Rejected by author: one kind per group, each refused or landed on its own.

### Alternative J: The SSO failover URL

*   **Pros**: Completes the SSO picture.
*   **Cons**: It puts a sign-in bypass address into a reporting tool's output, its 400 answer needs its own handling, and it is expected to go away.
*   **Reason for Rejection**: Rejected by author: not collected in 2.13.

### Alternative K: "Cannot patch" inside wave C's row judgement

*   **Pros**: One state per row.
*   **Cons**: It would change what `DeploymentSummaryGroup` counts, so Trends would compare days judged under two rules without a basis change to show it.
*   **Reason for Rejection**: Rejected by author: a separate row field outside `judge`.

### Alternative L: Patch source turned off as the same finding

*   **Pros**: One sentence for both.
*   **Cons**: It is a title-level setting with a different fix.
*   **Reason for Rejection**: Rejected by author: shown as a title fact.

### Alternative M: The new kinds in a named set of their own, outside `serverHealthKinds`

*   **Pros**: Follows wave C's Alternative J, which kept App Installers out of wave A's set.
*   **Cons**: The behaviours wave A's set switches on are ones these sources need: the quiet refusal, the 180 s limit, the exit-7 rule and the Platform skip. A second set would copy each check. (The 1.38.0 gate is a per-kind row in `minimumJamfCLI`, not set membership.)
*   **Reason for Rejection**: Rejected by author: `serverStateKinds` is unioned into `serverHealthKinds`, and the one behaviour these sources must not inherit, exit 4 read as "not set up" after landing, is narrowed through `untilFirstLandingKinds`. Whether the Platform skip is right for these sources is an Open Question. **Wave C's Alternative J stands for App Installers.**

## Follow-ups

*   **"Last ran" for patch policies (2.14).** Deferred from 2.13. As reviewed: model it on `patch-release-dates` (a tier row, a Data Sources row, a `collect_skip` dependency on `patch-policies`, landed and failed state, its own folder through `writePatchKind`). Gate it at 1.38.0 and off Platform. Run it in `finalizeCollect` with the run's day. Reuse `patchSummaries` and `repeatingTitleExits`. A per-policy failure reads "Not read". Read `statusDate` with `CredentialExpiry.parse`'s rule (zone-less text with a fraction, read as UTC), tested on the captured string.
*   **Finding B, if the `profilePushTime` capture shows the field is null.**
*   **Mobile prestage membership,** once a server with a non-empty mobile prestage scope map is captured.
*   **SSO failover URL,** if Jamf keeps it: an opt-in that saves only whether one exists and its age.
*   **Platform gateway test** for every source here.

## Detailed Implementation Plan

Paths are relative to `app/` unless they start with `docs/` or `/` (the repo root). Every PR:

*   builds with tests (`swift build --build-tests`) and runs the suites it touches;
*   adds its CHANGELOG `Unreleased` bullets;
*   runs `app/scripts/sync-strings.zsh` (with `--prune-stale` only from a worktree that has built once) and translates its new keys into the six other languages through `app/Localization/glossary.md`;
*   marks its commit body `DRAFT — needs visual verification` when it changes SwiftUI layout; Tony reviews visuals once before the RC.

Argvs are built from literal words, one builder per kind, so `CLIHelpContractTests`'s argv-shaped line counts see them.

### PR order

| PR | Contents | Depends on |
|---|---|---|
| PR 0 | Fixtures and the NFR `packages` capture | the VPP/ADE-sync build merged into `dev/2-13-0` |
| PR 1 | Part 3: `serverStateKinds`, the shared seams, the four settings kinds, `ManagementSettings`, card, tab | PR 0 |
| PR 2 | Part 2: `patch-title-configurations`, `targetPackage`, the patch-source-off fact and their surfaces | PR 1, and the `packages` capture |
| PR 3a | Part 1: `ade-devices`, `computer-prestage-scope`, `EnrollmentSafetyNet` with finding A and the two facts, its surfaces | PR 1 |
| PR 3b | Part 1: finding B | PR 3a, and the `profilePushTime` capture |

PR 2 and PR 3a touch different files apart from `ReportEngine.swift`'s set and matrix lines, `minimumJamfCLI`, `ServerHealthReduction`, `CommandCatalog`, `CLIHelpContractTests`, `HtmlReport+Glance.swift`, the three wiki pages and CHANGELOG. They go up as one `gh stack` on `dev/2-13-0` so those lines stack without conflicts.

### PR 0: fixtures

*   **`Tests/JamfReportsTests/Fixtures/server-health/`**: copies of the design-time captures, already synthetic (real keys and JSON types, made-up values), named after their kind so `testEveryServerHealthKindInTheMatrixHasAFixture` finds them:
    *   `ade-devices-list.json`, `ade-devices-empty.json`
    *   `computer-prestage-scope-list.json`, `computer-prestage-scope-empty.json`
    *   `patch-title-configurations-list.json`
    *   `sso-settings-get.json`, `sso-settings-history.json`, `sso-settings-failover-never-read.json` (only so a test can prove it is never read)
    *   `client-check-in-get.json`, `client-check-in-history.json`
    *   `re-enrollment-get.json`, `re-enrollment-history.json`
    *   `log-flushing-list.json`
*   **`patch-title-configurations-with-package.json`**: one title row with a non-empty `packages` list, captured on NFR after adding a package to one title, then scrubbed the same way.
*   **`Fixtures/server-health/README.md`**: extended with jamf-cli 1.38.0, the date, and that every value is synthetic and no server name or count from a capture is in them. Before the copy, each file is checked with `rg` for host names, serials and user names that look real.
*   No source change. PR 0 can merge into `dev/2-13-0` on its own.

**Files:** the 14 fixtures and `Tests/JamfReportsTests/Fixtures/server-health/README.md`.

### PR 1: part 3, management settings

**Engine**

*   **`Sources/JamfReports/Engine/ReportEngine.swift`**:
    *   add `serverStateKinds: Set<String>` (starting with `sso-settings`, `client-check-in`, `re-enrollment`, `log-flushing`) and union it into `serverHealthKinds`;
    *   `untilFirstLandingKinds = ["app-installers-deployments"].union(serverStateKinds)`;
    *   add the four matrix rows (inventory tier) to `collectCommandMatrix`, and the kinds to `knownCollectKinds` (`optionalKinds` derives from it; no edit);
    *   route `sso-settings`, `client-check-in` and `re-enrollment` to `collectSettingsKind` in the matrix loop, beside the benchmark branch;
    *   add `isNumericID(_:)` (1 to 20 ASCII digits), used by PR 3a.
*   **`Sources/JamfReports/Engine/ReportEngine+ManagementSettings.swift`** (new): `collectSettingsKind`, as in the Technical Plan. Argvs:
    *   `-p <profile> --no-input pro sso-settings get --output json`
    *   `-p <profile> --no-input pro sso-settings history --sort date:desc --limit 1 --output json`
    *   and the same for `client-check-in` and `re-enrollment`.
*   **`Sources/JamfReports/Engine/ReportEngine+ProtectReduce.swift`**: four rows in `minimumJamfCLI` at 1.38.0.
*   **`Sources/JamfReports/Engine/ReportEngine+FleetSides.swift`**: `sso-settings`, `re-enrollment`, `log-flushing` as `.both`; `client-check-in` as `.mac`. The totality test fails without them.
*   **`Sources/JamfReports/Services/CollectionTier.swift`**: the four kinds on the inventory tier.
*   **`Sources/JamfReports/Engine/ServerHealthReduction.swift`**: allow-list reducers for the four kinds, keyed by kind, following `DeploymentSourceReduction`'s typed allow-list. The three history kinds read the merged `{get, history, historyError}` shape and add `lastChanged` and `historyRead`; history rows keep only `date`. `sso-settings` drops `groupEnrollmentAccessName`, `samlSettings`, `oidcSettings` and `enrollmentSsoConfig`. A payload that is not the captured shape is not saved (the existing reduction failure).
*   **`Sources/JamfReports/Models/ServerHealth.swift`**: `loadFact` made internal; `sourceName` gains "SSO settings", "Check-in settings", "Re-enrollment settings" and "Log retention".

**Model and surfaces**

*   **`Sources/JamfReports/Models/ManagementSettings.swift`** (new): the model in the Technical Plan. `load(dataDir:maxCacheAgeHours:now:)` reads each kind through `ServerHealth.loadFact`. English labels per key live in one table, so the tab and the localized card read one list.
*   **`Sources/JamfReports/Views/ManagementSettingsSection.swift`** (new): the card. Built off the main actor in `AuditView.loadCached` like `DeploymentHealthSection`; dates in the app's date style; labels through `L()`, Jamf's own values through `LShown`.
*   **`Sources/JamfReports/Views/AuditView.swift`**: the card after the Deployment health card, on any Jamf Pro environment; on a mobile-only environment only the `.both` groups.
*   **`Sources/JamfReports/Engine/Templates/ReportTemplate.swift`**: `SheetID.managementSettings = "Management Settings"` after `deploymentHealth`. No new `SectionID`.
*   **`Sources/JamfReports/Engine/Templates/FullInstanceTemplate.swift`** and **`OperationalTemplate.swift`**: include the sheet.
*   **`Sources/JamfReports/Models/Models.swift`**: `CustomSheetGroup` "System" lists the sheet.
*   **`Sources/JamfReports/Engine/CoreDashboard+ManagementSettings.swift`** (new) and **`CoreDashboard.swift`**: the tab writer, registered in `sheetPlan` after Deployment Health, and its one-line description in the sheet-description dictionary. Skipped with a `[skip]` line when no group has a snapshot.
*   **`Sources/JamfReports/Models/DemoData+ManagementSettings.swift`** (new): one group changed 12 days before `referenceDate`, the rest unchanged, one `notPermitted`. Demo reads no disk.
*   **`Sources/JamfReports/Services/CommandCatalog.swift`**: `collectArguments()` leaves out `serverStateKinds` rows; new `usedWhenGrantedArguments()`, `usedWhenGrantedPrivileges()` and `bundledUsedWhenGrantedPrivileges` (the four settings privileges).
*   **`Sources/JamfReports/Views/OnboardingView.swift`**: the "Used when granted; the app works without them" group above the admin-hygiene group.
*   **`Sources/JamfReports/Services/ConfigDoctorService+ServerHealth.swift`**: the row title "Some server sources are not permitted"; when jamf-cli's error names no privilege, the catalog's privilege for the kind's command.

**Copy (PR 1)**

| Where | English |
|---|---|
| Group names | "SSO", "Check-in", "Re-enrollment", "Log retention" |
| Boolean values | "On", "Off" |
| `checkInFrequency` | "Every N minutes" |
| `hourOfDay` | "Runs at HH:00" |
| Retention | "N <unit as Jamf names it>" |
| Card | "<group> changed on <date>"; "1 group unchanged in 30 days" / "N groups unchanged in 30 days"; "Change history not read"; "No change history for this group" |
| Tab columns | "Setting", "Value", "Last changed" |
| Onboarding | "Used when granted; the app works without them" |
| Config Doctor | "Some server sources are not permitted" |

**Tests** (in `Tests/JamfReportsTests/`)

*   `ManagementSettingsTests.swift` (new): each state from `loadFact`, including failed and "as of"; `changedRecently` at 29, 30 and 31 days; history not read; no change history; an unreadable snapshot is `unreadable`, never values.
*   `ServerHealthReductionTests.swift`: each reducer against its fixture keeps exactly the allow-list; wrong-type values dropped; the SSO sub-objects and the history `username`, `note` and `details` absent from the output bytes; the failover fixture is never read. `testEveryServerHealthKindInTheMatrixHasAFixture` passes with the new kinds.
*   `Engine/ManagementSettingsCollectTests.swift` (new): with a stub jamf-cli (not named `jamf-cli`), `get` lands and history adds `lastChanged`; history refused leaves `historyRead: false`, writes no `state/` file and does not change the outcome; `get` refused before landing is advisory with no `[partial]`; exit 4 after landing is an ordinary failure.
*   `CollectPlanTests.swift`: the four kinds below 1.38.0 skip with `needsJamfCLI`; on a Platform profile they skip as the set's kinds do; `collect_skip` turns each off.
*   `CLIHelpContractTests.swift`: `AppCommand` cases for the get and history argvs; the pinned argv-shaped line counts updated.
*   `CommandCatalogTests.swift`: the four privileges are in the used-when-granted list and not the required one; `bundledUsedWhenGrantedPrivileges` equals the fixture's.
*   `ServerHealthTests.swift` (where the `server_health.not_permitted` row is tested): the row names "SSO settings", not `sso-settings`, and the new title.
*   `Engine/ManagementSettingsSheetTests.swift` (new): tab rows and the skip.
*   `Engine/CoreDashboardTests.swift`: the last-core-tab assertion becomes Management Settings, in both templates and `sheetPlan`.
*   `GenerateSheetStateTests.swift`: the Custom picker offers the new sheet.
*   `DemoDataManagementTests.swift`: demo figures derive from the demo facts.

**Docs**

*   `CHANGELOG.md`: Added bullets for the card, the tab and the four sources, naming the four used-when-granted privileges.
*   `/CLAUDE.md` (`AGENTS.md` is a link to it): a paragraph under **Server and admin health (2.13)** for `serverStateKinds`, `untilFirstLandingKinds` and part 3.
*   `docs/wiki/13-Permissions-and-Access.md`: the four privileges, used when granted.
*   `docs/wiki/03-App-Dashboards.md`: the Management settings card.
*   `docs/wiki/11-Data-Provenance.md`: what each settings snapshot keeps and what it never saves.

**Files:** `ReportEngine.swift`, `ReportEngine+ManagementSettings.swift`, `ReportEngine+ProtectReduce.swift`, `ReportEngine+FleetSides.swift`, `CollectionTier.swift`, `ServerHealthReduction.swift`, `ServerHealth.swift`, `ManagementSettings.swift`, `ManagementSettingsSection.swift`, `AuditView.swift`, `ReportTemplate.swift`, `FullInstanceTemplate.swift`, `OperationalTemplate.swift`, `Models.swift`, `CoreDashboard+ManagementSettings.swift`, `CoreDashboard.swift`, `DemoData+ManagementSettings.swift`, `CommandCatalog.swift`, `OnboardingView.swift`, `ConfigDoctorService+ServerHealth.swift`, `Localization/Localizable.xcstrings`; the tests above; `CHANGELOG.md`, `/CLAUDE.md`, the three wiki pages.

### PR 2: part 2, patch policies that cannot patch

**Engine**

*   **`Sources/JamfReports/Engine/ReportEngine.swift`**: `patch-title-configurations` added to `serverStateKinds`, the matrix (refresh tier) and `knownCollectKinds`. Argv: `-p <profile> --no-input pro patch-software-title-configurations list --output json`.
*   **`Sources/JamfReports/Engine/ReportEngine+CollectPlan.swift`**: the first-run-of-day condition includes `patch-title-configurations`.
*   **`ReportEngine+ProtectReduce.swift`**, **`ReportEngine+FleetSides.swift`**, **`CollectionTier.swift`**: the new kind's rows (1.38.0, `.mac`, refresh).
*   **`Sources/JamfReports/Engine/ServerHealthReduction.swift`**: the title-configuration reducer (`id`, `softwareTitleName`, `patchSourceEnabled`, `packages[].version`).
*   **`Sources/JamfReports/Models/ServerHealth.swift`**: `sourceName` gains "Patch title configurations".

**Model and surfaces**

*   **`Sources/JamfReports/Models/DeploymentHealth.swift`**: `TargetPackageState` with its `notJudged` reasons; `titleConfigurationId` and `targetPackage` on `Row`; `load` reads the title configurations; `loadPatchTitles(dataDir:) -> PatchTitleFacts`. `judge`, the levels and `DeploymentSummaryGroup` untouched.
*   **`Sources/JamfReports/Views/DeploymentHealthSection.swift`**: "Cannot patch" rows first in the patch-policy section; the patch-source-off count.
*   **`Sources/JamfReports/Engine/CoreDashboard+DeploymentHealth.swift`**: "Target package" at the end of the patch-policy rows; patch-source-off titles listed after the section.
*   **`Sources/JamfReports/Engine/HtmlReport+DeploymentHealth.swift`** and **`HtmlReport+Glance.swift`**: the one sentence, appended as `(text, nil)` when `.needsAttention` is in the template.
*   **`Sources/JamfReports/Models/DemoData+Deployments.swift`**: one enabled demo policy with no package for its target, and one title with its patch source off.

**Copy (PR 2)**

| Where | English |
|---|---|
| Card row | "Cannot patch: no package for the target version"; "<name>: target <version>" |
| Card count | "Patch source off: 1 title" / "Patch source off: N titles" |
| Tab column | "Target package"; values "Has package", "No package", "Not judged: <reason>" |
| HTML | "1 enabled patch policy targets a version its title has no package for, so it can never install." / "N enabled patch policies target a version their title has no package for, so they can never install." |

**Tests**

*   `DeploymentHealthTests.swift`: each `TargetPackageState` case and each `notJudged` reason (App Installers row, disabled, day mismatch, missing ID, title not found, blank target, "Latest"); `judge`'s output byte-identical before and after (a golden of `DeploymentSummaryGroup` from wave C's fixture); `loadPatchTitles` with an absent key not counted as off.
*   `DeploymentHealthBoundaryTests.swift`: the memberwise `Row` gains the two fields.
*   `ServerHealthReductionTests.swift`: the reducer against both title fixtures; every other title key absent.
*   `Engine/DeploymentHealthSheetTests.swift`: the column at the end; existing columns unmoved.
*   `CollectPlanTests.swift`: the kind is collected on a day's first run when its 12-hour cadence says it is not due; below 1.38.0 and on Platform it is skipped.
*   `CLIHelpContractTests.swift`: the `list` argv.
*   `DemoDataDeploymentTests.swift`: the demo policy and title derive from the demo facts.

**Docs**

*   `CHANGELOG.md`: Added (cannot-patch rows, the patch-source-off count, the sentence) and Changed (one column appended to the Deployment Health tab's patch-policy section).
*   `/CLAUDE.md`: the **Deployment and patch policy health (2.13)** paragraph gains the field and the title fact.
*   `docs/wiki/03-App-Dashboards.md`, `docs/wiki/11-Data-Provenance.md`.

**Files:** `ReportEngine.swift`, `ReportEngine+CollectPlan.swift`, `ReportEngine+ProtectReduce.swift`, `ReportEngine+FleetSides.swift`, `CollectionTier.swift`, `ServerHealthReduction.swift`, `ServerHealth.swift`, `DeploymentHealth.swift`, `DeploymentHealthSection.swift`, `CoreDashboard+DeploymentHealth.swift`, `HtmlReport+DeploymentHealth.swift`, `HtmlReport+Glance.swift`, `DemoData+Deployments.swift`, `Localization/Localizable.xcstrings`; the tests above; `CHANGELOG.md`, `/CLAUDE.md`, two wiki pages.

### PR 3a: part 1, sources, finding A and the facts

**Engine**

*   **`Sources/JamfReports/Engine/ReportEngine.swift`**: `ade-devices` and `computer-prestage-scope` added to `serverStateKinds`, the matrix (inventory tier, `ade-devices` after `device-enrollment-instances`) and `knownCollectKinds`; `ade-devices` routed to `collectADEDevices` and left out of `callTimeout`; `slowLast` keeps `ade-devices` after `device-enrollment-instances`. Argvs: `-p <profile> --no-input pro device-enrollments devices <id> --output json` and `-p <profile> --no-input pro computer-prestages scope --output json`.
*   **`Sources/JamfReports/Engine/ReportEngine+ADEDevices.swift`** (new): the walk in the Technical Plan.
*   **`ReportEngine+ProtectReduce.swift`**, **`ReportEngine+FleetSides.swift`**, **`CollectionTier.swift`**: the two kinds' rows (1.38.0, `.mac`, inventory).
*   **`Sources/JamfReports/Engine/ServerHealthReduction.swift`**: the ADE reducer (reads `{instances, results}`, keeps the allow-list) and the scope reducer (`serialsByPrestageId` only, string to string).
*   **`Sources/JamfReports/Engine/ReportEngine+CollectPlan.swift`**: `ade-devices` and `computer-prestage-scope` are due in any run that plans `computers`.
*   **`Sources/JamfReports/Models/SiteScope.swift`** and **`Engine/ReportEngine+SiteScope.swift`**: `SiteScopeRecord.computersCompared: Bool?`, written when the computer side was compared; decoded leniently, absent reads as not compared.
*   **`Sources/JamfReports/Models/ServerHealth.swift`**: `sourceName` gains "ADE device list" and "Computer prestage scope".

**Model and surfaces**

*   **`Sources/JamfReports/Models/EnrollmentSafetyNet.swift`** (new): the model, section state, inputs per rule and rules in the Technical Plan, without finding B: until PR 3b, every device row not in inventory counts under "assigned, never enrolled", and no finding B row or placeholder is shown.
*   **`Sources/JamfReports/Models/ManagementCard.swift`**: the `safetyNet` field, counted in `isEmpty`, loaded only for a Jamf Pro environment.
*   **`Sources/JamfReports/Views/ManagementHealthSection.swift`**: the "Enrollment safety net" section after the ADE token rows.
*   **`Sources/JamfReports/Views/AuditView.swift`**: passes the products to `ManagementCard.load`.
*   **`Sources/JamfReports/Views/DevicesView.swift`**, **`DevicesView+List.swift`**: the chip-only `.noPrestage` filter, rebuilt from the three stamps.
*   **`Sources/JamfReports/Engine/CoreDashboard+ManagementHealth.swift`**: the safety-net rows as their own step after the existing rows.
*   **`Sources/JamfReports/Engine/HtmlReport+Inputs.swift`** and **`HtmlReport+Glance.swift`**: load `EnrollmentSafetyNet` when `.needsAttention` is in the template; the finding A sentence, appended as `(text, nil)` beside `managementSentences`.
*   **`Sources/JamfReports/Models/DemoData+Management.swift`**: demo safety-net rows from `DemoData.fleetMacs` serials (two in no prestage), and a demo "assigned, never enrolled" count.
*   **`Sources/JamfReports/Services/CommandCatalog.swift`**: Read Computer PreStage Enrollments in `bundledUsedWhenGrantedPrivileges`.

**Copy (PR 3a)**

| Where | English |
|---|---|
| Section header | "Enrollment safety net" |
| Finding A | "Enrolled, in no prestage: a wipe will not bring it back under management" |
| Facts | "Assigned, never enrolled: N devices"; "Enrolled, not on this server's ADE list: N Macs"; "Not Macs, not judged: N devices" |
| States | "No Automated Device Enrollment instances on this server"; "Not judged: <reason>"; "Not judged: inventory is from <date>" |
| Computers | chip "No prestage"; "The data this list came from has been replaced; showing today's" |
| HTML | "1 enrolled Mac is in no prestage, so a wipe will not bring it back under management." / "N enrolled Macs are in no prestage, so a wipe will not bring them back under management." |

**Tests**

*   `EnrollmentSafetyNetTests.swift` (new): finding A and both facts; the section-state order; each rule's missing input (a refused prestage scope leaves A not permitted and judges B's facts); inventory from another local day; site scope `whole`, `notApplicable`, `unknown`, missing, `limited`, and a `whole` from the mobile side alone; Mac-row detection ("Mac", "iMac", an iPad left out); a blank or `-1` `prestageId` with the serial in the scope map is not finding A; unmanaged and binary-missing Macs left out of finding A; serials matched through `serialKey` on all three lists, including a scope-map key in lower case or with surrounding spaces; `ISO8601Time.parse` on the fixture's `-05:00` form.
*   `Engine/ADEDevicesCollectTests.swift` (new): two instances both answer and the snapshot lands; one fails and nothing saves; a per-instance exit 4 is an ordinary failure; a `totalCount` mismatch fails the kind; an ID with a non-digit is dropped; a missing or unreadable instances snapshot skips with no `.last`; a readable snapshot with no instances lands `instances: 0`; the envelope, a bare array and `null` all read; a timeout stops the walk at once, records the kind failed with the timeout cause and saves nothing.
*   `ServerHealthReductionTests.swift`: the two reducers; `syncState`, `assetTag`, `description`, `color`, `deviceAssignedDate`, `profileAssignTime` and `id` absent from the output bytes.
*   `ManagementHealthReportsTests.swift`, `ManagementHealthHtmlTests.swift`, `ManagementCardTests.swift`: the appended rows (also with no computers), the sentence, the card section and its list cap; existing rows unmoved.
*   `ManagementProductGateTests.swift`: no section on Jamf School or Protect-only.
*   `DiagnosticBundleServiceTests`: with an `ade-devices` snapshot in the data folder, a log line holding one of its serials is masked.
*   `CollectPlanTests.swift`: both kinds skip below 1.38.0 and on Platform; `ade-devices` stays after `device-enrollment-instances` under `slowLast`; both are planned in a run that plans `computers` even when their own cadence says not due.
*   `SiteScopeTests`: `computersCompared` written true only when the computer side was compared; a record without it decodes as not compared.
*   `CLIHelpContractTests.swift`, `CommandCatalogTests.swift`: the two argvs; the privilege in the used-when-granted list.
*   `DemoDataManagementTests.swift`: the demo rows derive from the demo facts.

**Docs**

*   `CHANGELOG.md`: Added (the section, the filter, the two sources) and Changed (rows appended to the Management Health tab).
*   `/CLAUDE.md`: the **Management health (2.12)** paragraph gains the safety net.
*   `docs/wiki/13-Permissions-and-Access.md`, `docs/wiki/03-App-Dashboards.md`, `docs/wiki/11-Data-Provenance.md`.

**Files:** `ReportEngine.swift`, `ReportEngine+ADEDevices.swift`, `ReportEngine+CollectPlan.swift`, `SiteScope.swift`, `ReportEngine+SiteScope.swift`, `ReportEngine+ProtectReduce.swift`, `ReportEngine+FleetSides.swift`, `CollectionTier.swift`, `ServerHealthReduction.swift`, `ServerHealth.swift`, `EnrollmentSafetyNet.swift`, `ManagementCard.swift`, `ManagementHealthSection.swift`, `AuditView.swift`, `DevicesView.swift`, `DevicesView+List.swift`, `CoreDashboard+ManagementHealth.swift`, `HtmlReport+Inputs.swift`, `HtmlReport+Glance.swift`, `DemoData+Management.swift`, `CommandCatalog.swift`, `Localization/Localizable.xcstrings`; the tests above; `CHANGELOG.md`, `/CLAUDE.md`, the three wiki pages.

### PR 3b: part 1, finding B

*   **Fixture:** `Tests/JamfReportsTests/Fixtures/server-health/ade-devices-pushed.json`, from the masked `profilePushTime` capture, with a `PUSHED` row.
*   **`Sources/JamfReports/Models/EnrollmentSafetyNet.swift`**: finding B's rule turned on.
*   **Surfaces:** the card, tab and HTML lines for finding B (`ManagementHealthSection.swift`, `CoreDashboard+ManagementHealth.swift`, `HtmlReport+Glance.swift`), and one demo device with its own serial, set up 5 days before `referenceDate` (`DemoData+Management.swift`).

**Copy (PR 3b)**

| Where | English |
|---|---|
| Finding B | "Setup started in the last 30 days, no Jamf Pro record (enrollment did not finish, or the record was deleted)" |
| HTML | "1 device started setup in the last 30 days and Jamf Pro has no record of it (enrollment did not finish, or the record was deleted)." / "N devices started setup …" |

**Tests:** `EnrollmentSafetyNetTests.swift`:
*   push at 29, 30 and 31 days;
*   a `computers` snapshot older than the push leaves the row unjudged;
*   `profileStatus` other than `PUSHED` (including `EMPTY`) is never finding B;
*   an unparseable push time is counted as "assigned, never enrolled".

Plus the matching sheet, HTML and demo test cases.

**Docs:** `CHANGELOG.md` (Added: finding B).

**Files:** the fixture, `EnrollmentSafetyNet.swift`, `ManagementHealthSection.swift`, `CoreDashboard+ManagementHealth.swift`, `HtmlReport+Glance.swift`, `DemoData+Management.swift`, `Localization/Localizable.xcstrings`, the tests above, `CHANGELOG.md`.

### This branch (spec only)

*   `docs/superpowers/specs/2026-12-07-enrollment-patch-settings-amendment-design.md`: this spec, after review.
*   `docs/superpowers/specs/2026-11-24-server-expiry-admin-health-design.md` and `2026-11-25-deployment-and-patch-policy-health-design.md`: one dated line under each revisited alternative pointing here ("2026-12-07: reversed by …" or "built by …"). The decisions themselves are not edited.
*   The project decision log (kept outside the repo): the reversals, the build of wave C's Alternative A, and what stands, beside the 2026-11-25 entries.

### Verification before each PR is called done

*   `swift build --build-tests` on the host and on the Swift 6.1 CI floor (macOS 15, Xcode 16.4).
*   The suites named above, then the full suite through `/tip-test` on the stack tip.
*   `/verify` on the committed fixtures: a workbook with the new tab, column or rows, and an HTML report with the sentences.
*   `/class-sweep` for each seam the PR uses (the reduction, `loadFact`, the product gate, the absent-is-not-zero rule), with the grep in the PR body.
*   A collect against NFR with a login that has the new privileges and one that lacks them: the first lands every kind, the second logs `[info]` lines only, the run is not Partial, and Config Doctor names the missing privileges.

--------------------------------------------------------------------------------

*Drafted with EGM*
