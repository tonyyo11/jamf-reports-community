# Jamf School user groups — design

Status: draft mini-spec, 2026-12-17, for epic #421 ("Smaller": Jamf School user groups). Cites
the tree at `development` 943e1e0f. Not reviewed. Nothing was built or tested for it.

Path prefixes: `Engine/`, `Services/`, `Models/`, `Views/` and `App/` are under the app target's
`Sources` folder, and `Tests/...` is the test target folder.

## Overview

`jamf-cli school groups list` returns a Jamf School tenant's user groups. The app does not
collect it today. This change adds it as one more Jamf School source, gated on jamf-cli 1.38.0.
It shows in two places:

- The School Overview's existing "Device health" card gets one neutral row, "User groups with no
  members: N of M groups".
- The School workbook gets a "User Groups" tab, and its Device Health tab gets the same row.

There is no new screen, sidebar row, config key or daily-summary field. The HTML report and the
PDF get nothing. Only a Jamf School workspace collects or shows it.

## Premises checked

| # | Premise | Mark | How |
|---|---|---|---|
| P1 | `school groups list` exists in jamf-cli 1.38.0 with no flags of its own: product `school`, group "Users & Organization", description "List all user groups". | proven | Looked it up in `Tests/.../Fixtures/jamf-cli/commands-1.38.0.json` (python, read-only). |
| P2 | The rows are a top-level array of `{description, id, locationId, modified, name, userCount}`, 22 of them on a test Jamf School tenant. Types: `id`, `locationId` and `userCount` are integers, the rest strings; no row has a null or missing `userCount`, and 7 have 0. | proven | Captured 2026-12-18 under jamf-cli 1.38.0, key names, types and counts only (no values). Earlier: epic #421 text, 2026-11-27 and 2026-12-07. |
| P3 | The command has no location or scope flag, so it returns whatever the API key can see. | proven (flags) / open (what a location-limited login sees) | The P1 lookup. Nothing records how a location-limited School login behaves. |
| P4 | The app's runnable jamf-cli floor is 1.29.0. Nothing shows `school groups list` exists on 1.29–1.37. | read / open | `Services/JamfCLIInstaller.swift:145`. The repo ships only the 1.38.0 catalog. |
| P5 | A School collect runs `ReportEngine.schoolCommandMatrix` with no jamf-cli version gate. Protect sources are gated through `minimumJamfCLI`/`jamfCLISkip`. | read | `Engine/ReportEngine.swift:3273`, and `Engine/ReportEngine+CollectPlan.swift:545`, which takes no version, against `:580`/`:590`. `Engine/ReportEngine+ProtectReduce.swift:38`, `:73`, `:79`. |
| P6 | Several things derive from the matrix, so they need no edit of their own: the Data Sources rows and switches, `collect_skip` validity, the freshness kinds, the demo Data Sources kinds and the help-contract argv check. | read | `Services/CollectSourcesPlan.swift:126-136`, `Engine/ReportEngine+CollectSkip.swift:17`, `Services/DataFreshnessHealth.swift:91`, `Models/DemoData+Admin.swift:192` (its `snapshotBytes` map holds no School kind), `Tests/.../CLIHelpContractTests.swift:87-88`. School kinds are not in `knownCollectKinds` or the tier map, and `planSchoolCollect` gives them the refresh cadence. |
| P7 | A School workspace that has collected before expects every School kind. A new kind with no landing reads stale until it lands. Today School kinds are not filtered by jamf-cli version; Protect kinds are. | read | `Services/WorkspaceStore+Refresh.swift:760-761` against `:737-739`; `Services/DataFreshnessHealth.swift:127-135`. |
| P8 | School API keys allow only the methods chosen for them, so an existing key may refuse the new call. jamf-cli's School client maps both 401 and 403 to one authentication error and exits 1 with no hint, so a refused method cannot be told apart from a bad credential, and `FailureCause.classify` reads a non-zero exit 1 as `.other`, never `.missingPermission`. Under `--output json` the error is a JSON envelope on stdout (`error`, `exitCode`, `exitCodeName`, `message`) with stderr empty; `classify` reads stdout. No refusal was captured: the test key allows every School list command. | read / proven | `docs/wiki/13-Permissions-and-Access.md:15`, `:273-276`; the 401/403 mapping noted against jamf-cli 1.29.0 on 2026-09-15; `Services/FailureCause.swift:281` (non-zero exit is `.other` unless it is a timeout); the stdout envelope and the every-list probe proven 2026-12-18. |
| P9 | In a School collect, a failed source goes to `unlanded`, gets a `FailureCause` (`missingPermission` when stderr shows forbidden) and a failed record, and the next source runs. The comment says the same-day retry leaves a permanent failure (a 403) alone. | read | `Engine/ReportEngine.swift:4778-4790`; `Services/FailureCause.swift:289`. How Run History and alerts show a source failing every day was not traced: **open**. |
| P10 | `SchoolDeviceHealth` is the one School calculator for neutral `{count, of}` figures, and device groups with no members already use it. Its card and the workbook's Device Health tab both iterate `Item`. | read | `Models/SchoolDeviceHealth.swift:11-13`, `:146-151`, `:200-205`. `Views/SchoolDeviceHealthCard.swift:13`, `:33-34`. `Engine/SchoolDashboard.swift:131-139`. |
| P11 | `school overview` already prints a "User Groups" count, and demo data hard-codes it as `"64"`. | read | `Models/DemoData+School.swift:160`. Shown on the "In Jamf School" card: `Views/SchoolOverviewView.swift:69`, `:104`. |
| P12 | School workbook count cells read an absent count as 0, because `intField` returns 0. `Worksheet.writeCount` is the house seam that writes a dash instead. | read | `Engine/SchoolDashboard.swift:736-745` (`intField`), `:754-756` (`countFrom`). Five write sites (`:249`, `:304`, `:306`, `:443`, `:444`) and one sort (`:244`). The seam is `Engine/OOXMLWriter.swift:176-179`. |
| P13 | Tests pin the School tab order, and Blueprints is a precedent for a tab inserted mid-list. Workbook generation runs inside `Localization.english`. | read | `Tests/.../Engine/SchoolDashboardTests.swift:579-587`, `:524-528`, `:611`. `Services/CLIBridge.swift:661-662`. |
| P14 | Neither the card nor the School Overview has a `#Preview`. | read | `rg '#Preview'` over the two view files found nothing. |
| P15 | The two `CLICommand` School cases have no non-test caller; only tests use them. Every School collect argv is a matrix row. | read | `Services/CLICommand.swift:47-51`. `rg 'schoolDepDevicesList\|schoolIBeaconsList'` hits only tests. |
| P16 | Jamf Pro has its own user-group commands (`pro classic-user-groups list`, `pro static-user-groups list`), and the app collects neither. | proven | The P1 lookup, plus `rg 'user-groups\|userGroups\|user_groups'` over the app sources, which found nothing. |
| P17 | `planSchoolCollect` has eight callers: three in sources and five test files. | proven | `rg 'planSchoolCollect\('`: `Engine/ReportEngine.swift:4690`, `Services/CollectSourcesPlan.swift:127`, `App/HeadlessRun.swift:1115` (`school-check`), and `CollectPlanTests`, `SchoolCollectPlanTests`, `SplitCollectTests`, `SchoolDeviceScanTests`, `CLISubcommandTests` (through `schoolSnapshotLines`). |
| P19 | A failed School source always reads Partial: `schoolCollect` appends it to `unlanded`, `reportUnlanded` writes the `[partial]` line, and Run History reads any `[partial]` as a partial run. The Jamf Pro path avoids this for a refusal through `StateFileStore.isAdvisory`, which keys on `notSetUpOnExit4Kinds` (Jamf Pro kinds), and `planSchoolCollect` takes a timeout hold but no advisory hold. | read | `Engine/ReportEngine.swift:4780-4790` (`unlanded.append`), `:4884-4892` (`reportUnlanded`), `:795-799` (`unlandedSourcesLine`), `Services/RunHistoryService.swift:239-241` (`isPartialRun`); `Services/StateFileStore.swift:200-212`; the Pro advisory branch at `Engine/ReportEngine.swift:3699-3703` and its plan hold at `:2652-2654`; `Engine/ReportEngine+CollectPlan.swift:545-549`. |
| P18 | The environment golden tests stub the School collect. The sheet-settings tests are driven by the data they write, so they need no edit. | read | `Tests/.../EnvironmentProfilesGoldenTests.swift:109-122`; `Tests/.../Engine/SheetsSettingsTests.swift:63-99`. `CSVFolderTests` has no School case. |

## Goals and Non-Goals

**Goals**
- Collect `school groups list` as kind `school-user-groups` on a Jamf School workspace with
  jamf-cli 1.38.0 or later, through the same honesty chain as the other School sources.
- Show user groups with no members as a neutral "N of M" figure on the card and on the
  workbook's Device Health tab. It is never graded or coloured.
- Add a "User Groups" workbook tab with three columns: Group Name, User Count and Location ID.
- Keep the demo School workspace consistent with itself: 64 user groups in the list and in the
  overview.

**Non-Goals** (named, not built)
- No daily-summary field, Trends metric, alert key, change-log entry, webhook line, HTML report
  section or PDF content. School device groups have none either, so this needs its own design.
- No user-group membership. The list carries a count, not members.
- No new screen or sidebar row. `Tab.schoolTabs` (`Services/WorkspaceStore.swift:1784`) stays
  as it is.
- No Jamf Pro user groups (P16). That is a separate item.
- `modified` and `description` are saved but not read or shown.
- No config key: `jamf_cli.collect_skip` already turns the source off (P6).
- No location names on School tabs (see D5).

## Decisions

**D1. How the command is issued.**
- (a) Add a row to `schoolCommandMatrix`, as the ten School sources do.
- (b) Add a `CLICommand` case and build the row from it.

Recommend **(a)**. The CLAUDE.md rule covers new jamf-cli *wrappers*. Every School collect argv
is a matrix row, the two School `CLICommand` cases have no non-test caller (P15), and
`CLIHelpContractTests` already checks the matrix against the catalog (P6).

**D2. Kind name.**
- (a) `school-user-groups`.
- (b) `school-groups`, after the jamf-cli command word.

Recommend **(a)**. It says what the rows are, and it parallels `school-device-groups`. Jamf
Pro's `groups` kind (`Engine/ReportEngine.swift:3398`) holds computer and mobile groups, so a
bare "groups" invites confusion. No legacy underscore name is needed.

**D3. jamf-cli version (P4, P5).**
- (a) No gate. A jamf-cli between 1.29 and 1.37 that lacks the command fails the source on every
  collect.
- (b) Add `school-user-groups: "1.38.0"` to `minimumJamfCLI` and have `planSchoolCollect`
  consult `jamfCLISkip`.

Recommend **(b)**, the existing seam. Nothing is recorded on an older or unknown jamf-cli. Data
Sources already hides the switch for a `needs jamf-cli … or later` reason
(`Services/CollectSourcesPlan.swift:285`). This change also filters the freshness strip's School
kinds through `jamfCLIAllows`, as it already does Protect kinds (P7). 1.38.0 is the only
version the shape was seen on; lower the floor only after a check against an older catalog.

The new parameter is `installedVersion: String?` with **no default**, so each of the eight
callers (P17) says what it passes. It is checked right after `collectSkip` and before the
tier, as `planAddOn` orders them (`:586-590`). Because it sits ahead of every `force` test, a
forced run below 1.38.0 still skips the kind (the command does not exist there); a test pins it.

**D4. Where it shows on School screens.**
- (a) One `SchoolDeviceHealth.Item`, `.userGroupsNoMembers`, right after `.usersNoDevice`.
- (b) A user-group list card on the School Overview.
- (c) A new School screen.

Recommend **(a)**: it reuses the calculator and card (P10), so it inherits their rules:

- A missing snapshot hides the row.
- An unreadable one reads "could not be read".
- A row with no `userCount` leaves the denominator.
- Zero rows give no figure, never 0 of 0.

`CountHelp.schoolHealth` returns nil for it, because it is not a device count, so
`Tests/.../CountLinkParityTests.swift:595` stays as it is. A per-group list belongs to the
workbook.

**D5. Location scoping.**
- (a) The tab writes `locationId` raw as "Location ID", as the Device Groups, Users and Classes
  tabs do.
- (b) Map it to a name through `SchoolFleetService.loadLocations`
  (`Services/SchoolFleetService.swift:267`), with a dash when unmatched.

Recommend **(a)**. One tab with names among siblings that show IDs would be inconsistent. Names
on every School tab are a separate item, found by `rg -n '"Location ID"' Engine/SchoolDashboard.swift`.

The figure counts every row the key returns. The app adds no location filter, because jamf-cli
has none (P3). What a location-limited login returns is Q3.

**D6. Workbook tab position (P13).**
- (a) Insert "User Groups" right after "Users". Existing tabs keep their order relative to one
  another, as with Blueprints.
- (b) Append it after Device Health, as Device Health was appended.

Recommend **(a)**. A reader keyed on tab names does not break, and the tab sits beside Users. It
gets a CHANGELOG **Changed** bullet. The Device Health tab's extra row gets its own Changed bullet.

**D7. Absent counts in the workbook (P12).**
- (a) The new tab writes User Count through `writeCount` (a dash) and sorts rows with no count
  last. Fix the five existing write sites and the sort in the same change: `intField` returns
  `Int?`, and each site writes through `writeCount`.
- (b) Fix only the new tab, and log the siblings to the epic.

Recommend **(a)**. The sites share one class, absent read as zero, and (b) leaves a known bypass
of an existing seam. The grep for the PR body is
`rg -n 'intField\(|countFrom\(' Engine/SchoolDashboard.swift`. It earns a CHANGELOG **Fixed**
bullet: "a count Jamf School did not send shows a dash, not 0".

**D8. Snapshot on disk.**
- (a) Save the rows as jamf-cli returns them, like `school-device-groups`.
- (b) Keep only an allow-list `{id, name, locationId, userCount}`.

Recommend **(a)**. The shape names no person; names and descriptions are admin-typed group
labels, as on device groups. This change adds no log line that carries a group name, so it adds
no redactor seed. Choose (b) if descriptions often carry teacher names (Q5). Before settling on
(a), check that the diagnostic bundle's redactor handles the free-text `description` the same way
it handles `school-device-groups` rows (open; not traced for this spec).

**D9. Two sources for one count (P11).** The "In Jamf School" card prints School's own "User
Groups" total from `school overview`, and the health row's "of" comes from the list.
- (a) No extra caption.
- (b) Caption the health row "per the user group list".

Recommend **(a)**. Both figures come from Jamf School, and each card's title names its source.
If a tenant shows them disagreeing, the 2026-12-14 ruling applies: keep both figures and give
each a source caption.

**D10. A key that refuses the method (P8, P9, P19).**
- (a) An ordinary School source failure: logged `[warn]`, recorded with its cause, with the Data
  Sources switch to turn it off.
- (b) Quiet until first landing, through the existing advisory seam.

Recommended **(b)**, but it cannot be built yet (see the end of D10). Under (a), every upgraded School workspace whose key lacks the method reads
Partial on every collect (P19), with a hand-set switch as the only fix. Under (b):

- `StateFileStore.isAdvisory` also returns true for `school-user-groups` when its newest cause
  is `.missingPermission` and it has never landed. The kind is named in one set beside
  `untilFirstLandingKinds`, not by widening `notSetUpOnExit4Kinds`, so no Jamf Pro rule moves.
- `schoolCollect` checks `isAdvisory` after recording the failure, as the Jamf Pro path does
  (`Engine/ReportEngine.swift:3699-3703`): it logs `advisoryLine` at info and does not append
  the kind to `unlanded`.
- `planSchoolCollect` gains `advisoryHold`, defaulted like `timeoutHold`, and `schoolCollect`
  passes the store's `advisoryHoldUntil`, as the Jamf Pro plan does (`:2652-2654`). A refused
  key is re-probed weekly, not on every collect.
- Once the kind has landed, a refusal is an ordinary failure again: a key that lost a method
  it had is a fault to fix.
- How the freshness strip treats a refused kind that never lands is **open**: P7 says a new
  kind reads stale until it lands, so a quiet refusal may still show as stale there. Trace
  `DataFreshnessHealth` against `isAdvisory` before step 3a, and leave the kind out of the
  expected set while it is advisory if it does.

Step 1 was to capture a refusal on a key without the method. That settled it the other way
(P8, 2026-12-18): jamf-cli reports a School 403 as the same exit 1 authentication error as a bad
credential, so `classify` never gives `.missingPermission`, and keying (b) on that error would also
hide a broken credential. **Build (a) now**: the refusal stays an ordinary failure, and (b) waits
until jamf-cli tells a School 403 apart (log it to #421 with this paragraph). Steps 3a and the
`StateFileStore` and plan-hold tests below are skipped until then.
The CHANGELOG and wiki still say to allow the user-groups method on the School API key.

## What each workspace gets

- **Jamf Pro.** Nothing. The command is School-only (P1, product `school`). A Jamf Pro collect
  never runs `schoolCommandMatrix`, the School Overview is routed only when `isSchoolWorkspace`
  (`App/ContentView.swift:481-482`), and the Jamf Pro workbook has no School tabs. Jamf Pro user
  groups have commands of their own (P16) and are a separate item.
- **Jamf School.** On jamf-cli 1.38.0 or later: the collect row and its switch on Data Sources,
  the card row, the "User Groups" tab and the Device Health tab row. A School environment with
  Protect or Security Cloud attached gets the same.
- **Protect-only.** Nothing. There is no School collect and no School Overview
  (`App/ContentView.swift:483`).
- **Security Cloud-only.** Nothing. Security Cloud attaches to a Jamf Pro or Jamf School
  environment; in a School environment, the School part gets the feature as above.
- **Demo.**
  - meridianedu gets `DemoData.schoolUserGroupCount = 64` user groups. Group `i` has no users
    when `i % 5 == 4` (12 groups), so the card reads 12 of 64 groups.
  - The overview row uses the same constant in place of the literal `"64"`.
  - The demo Data Sources list picks up the row from the matrix. Its switch follows the
    `jamfCLIVersion` the plan is given, as the Protect sources already gated at 1.38.0 do. What
    demo shows with no jamf-cli installed is open (Q8).
  - The Jamf Pro demo workspaces get nothing.
  - No demo read touches disk.

## Testing

Tests never run jamf-cli. Rows come from `SchoolRows`, which carries the captured key-and-type
shape, so step 1 comes first.

- **`SchoolRows.swift`**: a `school-user-groups` shape from the capture. Update
  `SchoolCapturedShapeTests.swift:73-76` and classify each key as read (`name`, `userCount`,
  `locationId`) or ignored (`id`, `description`, `modified`).
- **`SchoolDeviceHealthTests`**:
  - Counts 0, 4 and absent read 1 of 2.
  - A missing snapshot gives no figure.
  - An unreadable one puts the item in `unreadable`.
  - Zero rows give no figure.
  - A bool or negative `userCount` leaves the denominator.
- **`SchoolDashboardTests`**:
  - The tab writes name, count and Location ID, with an absent count as a dash, sorted last.
  - `:579-587` gets "User Groups" inserted after "Users", and `sheetNames == sheetPlan` still
    holds.
  - The Device Health tab carries the new row.
  - Each D7 site writes a dash for an absent count.
- **`SchoolCollectPlanTests`**:
  - The helper passes `installedVersion: "1.38.0"`, so `:86` reads "skipping 12 sources (tier
    inventory not selected)".
  - On "1.37.0" and on nil, the new kind is skipped with `needsJamfCLI`, even with `force`, and
    the other eleven are unchanged.
  - An `advisoryHold` that returns a reason skips the kind; with none it runs.
- **`StateFileStoreTests`** (D10): `isAdvisory("school-user-groups")` is true for a
  `missingPermission` failure that never landed, false once it has landed, and false for any
  other School kind.
- **A School collect test** with a stub that refuses the new kind: no `[partial]` line, an info
  advisory line, and a failed state record with its cause.
- **The other `planSchoolCollect` callers** (P17) pass a version. `school-check` prints the new
  kind as skipped, not missing, below 1.38.0.
- **`CollectSourcesPlanTests`**: on 1.37.0 the School row's switch is hidden.
- **A freshness test**: a School workspace on 1.37.0 does not expect `school-user-groups`.
- **`DemoDataAdminTests`**:
  - `userGroups?.count == schoolUserGroupCount`.
  - The overview's "User Groups" equals it.
  - The figure is 12 of 64.
- **Localization**: `LocalizationCatalogTests` and
  `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` cover the new string.
- **Visual**:
  - Add a `#Preview` for `SchoolDeviceHealthCard` on `DemoData.schoolSnapshot`, inside
    `#if DEBUG` (P14).
  - Render it dark at `PageScaffold.minSupportedWidth` with `render-previews`.
  - `JRC_L10N_LAYOUT=1 … LocalizationLayoutTests` must still pass on the School demo workspace.
  - The commit body carries `DRAFT — needs visual verification`.
- **`verify` skill**: the CLI fixtures hold no School data, so it says nothing here; the PR says so.

## Detailed Implementation Plan

1. **Capture the shape and a refusal (owner, on the test Jamf School tenant).** One bounded
   command that prints key/type pairs, no values:
   `jamf-cli -p <school-profile> school groups list --output json | jq -c '[.[] | to_entries | map({key, t: (.value|type)})] | add | unique'`.
   Then the same call on a key without the user-groups method, keeping the exit code and the
   first lines of stderr (in zsh: `2>&1 >/dev/null | head -5; echo "exit ${pipestatus[1]}"`,
   since `$?` would be `head`'s status). Put the shape in
   `SchoolRows.shapes`, and record the refusal in the README beside it for D10. *Files:*
   `Tests/.../SchoolRows.swift`, `Tests/.../SchoolCapturedShapeTests.swift`.
2. **Collect row.**
   - Add `static let userGroupsKind = "school-user-groups"` beside the other kinds
     (`Services/SchoolFleetService.swift:14-16`).
   - Add `(["-p", profile, "school", "groups", "list", "--output", "json"], SchoolFleetService.userGroupsKind)`
     after the users row (`Engine/ReportEngine.swift:3279`).

   *Files:* `Engine/ReportEngine.swift`, `Services/SchoolFleetService.swift`.
3. **Version gate (D3).**
   - Add the kind at `"1.38.0"` to `minimumJamfCLI` (`Engine/ReportEngine+ProtectReduce.swift:38`).
   - Give `planSchoolCollect` the `installedVersion` parameter, with no default, checked after
     `collectSkip`.
   - In `schoolCollect`, read the version once before planning: move the read at
     `Engine/ReportEngine.swift:4716` above `:4690` and reuse it for `quiet`.
   - Pass `inputs.installedVersion` at `Services/CollectSourcesPlan.swift:127`.
   - Pass the installed version in `schoolSnapshotLines` (`App/HeadlessRun.swift:1115`).
   - Filter the School branch at `Services/WorkspaceStore+Refresh.swift:761` through `jamfCLIAllows`.

   *Files:* `Engine/ReportEngine+ProtectReduce.swift`, `Engine/ReportEngine+CollectPlan.swift`,
   `Engine/ReportEngine.swift`, `Services/CollectSourcesPlan.swift`, `App/HeadlessRun.swift`,
   `Services/WorkspaceStore+Refresh.swift`, and the five test files in P17.
3a. **Refusal (D10). Skipped until jamf-cli tells a School 403 apart (D10).** When it does, add the kind to `isAdvisory` through its own set, the `isAdvisory` check
   in the `schoolCollect` failure branch, and the `advisoryHold` parameter on
   `planSchoolCollect`, passed from `schoolCollect`. If step 1's stderr is not classified as
   `missingPermission`, stop and settle D10 with the owner before building this step. *Files:*
   `Services/StateFileStore.swift`, `Engine/ReportEngine.swift`,
   `Engine/ReportEngine+CollectPlan.swift`.
4. **Reader.** Add `struct UserGroupRow { let members: Int? }` and
   `var userGroups: [UserGroupRow]?` on `Snapshot`, and a `read(userGroupsKind)` in `load`
   after `:175`, through the existing `count($0, "userCount")`. *Files:*
   `Services/SchoolFleetService.swift`.
5. **Figure.**
   - Add `.userGroupsNoMembers` after `.usersNoDevice`: title `L("User groups with no
     members")`, unit `L("groups")`, kinds `[SchoolFleetService.userGroupsKind]`.
   - Add `addUserGroups`, calling `set(.userGroupsNoMembers, groups.map { $0.members.map { $0 == 0 } })`.

   *Files:* `Models/SchoolDeviceHealth.swift`.
6. **Workbook.**
   - Add `writeSchoolUserGroups`: Group Name, then User Count through `writeCount`, then Location
     ID, sorted by count descending with nil last.
   - Insert it after "Users" in `sheetPlan` and `sheetNames` (`Engine/SchoolDashboard.swift:76-104`).
   - Make `intField` return `Int?`, and route the D7 sites through `writeCount`.
   - English literals only; generation runs inside `Localization.english` (P13).

   *Files:* `Engine/SchoolDashboard.swift`.
7. **Demo.** Add `schoolUserGroupCount` and `schoolUserGroups` (D4's predicate), set
   `snapshot.userGroups`, and replace the `"64"` at `:160`. *Files:* `Models/DemoData+School.swift`.
8. **Preview.** Add a `#Preview` in `Views/SchoolDeviceHealthCard.swift` inside `#if DEBUG`,
   pinned `.preferredColorScheme(.dark)`.
9. **Strings.** Run `app/scripts/sync-strings.zsh --prune-stale`, then translate "User groups
   with no members" into the six languages per `app/Localization/glossary.md`. *Files:*
   `app/Localization/Localizable.xcstrings`.
10. **Tests** as listed under Testing.
11. **Docs and CHANGELOG.**
    - `docs/wiki/13-Permissions-and-Access.md:15`: add user groups to the School row.
    - `docs/architecture/app-architecture.md`: the `SchoolFleetService` row and the "Jamf School
      device health" paragraph.
    - `docs/architecture/jamf-cli-json-shapes.md`: the School shapes paragraph and the capture date.
    - `docs/architecture/jamf-cli-versions.md`: a 1.38.0 note for the gate.
    - `CHANGELOG.md` Unreleased, plain words:
      - Added: School user groups on the Device health card, and a User Groups tab.
      - Changed: the tab sits after Users; the Device Health tab has one more row.
      - Fixed: absent School counts show a dash.
      - A note to allow the user-groups method on the School API key, or turn the source off.
12. **Close-out.**
    - Run `class-sweep --changed development` before the PR.
    - Tick the #421 item with the SHA once the code is pushed.

## Size

**S** for the feature itself: the row, reader, figure, tab and demo, about 60 source lines. **M**
with the version gate (six source files, eight callers), the D10 advisory path and the D7 sweep
(three existing tabs): about 130 source lines and 200 test lines, plus one catalog key in seven
languages.

Overlap with issue 565 (unmanaged exclusion) is two files:

- `Engine/ReportEngine.swift`: one matrix row and the version read in `schoolCollect`. Both are
  School-only functions, away from the Jamf Pro collect and summary paths 565 changes.
- `CHANGELOG.md`: resolve it with `changelog-union`.

It touches none of `SummaryJSONParser`, `TrendStore`, `ChartRenderer`, `DeviceInventoryService`,
`FleetDeviceStore`, `OverviewView` and `ConfigView`. The School Overview is `SchoolOverviewView`.

## Risks

- **API key refusal (P8, P9, P19, D10).** Without D10's advisory path, every upgraded School
  workspace whose key lacks the method would read Partial on every collect. D10 keeps it quiet
  until first landing and re-probes weekly. The remaining risk is that School stderr is not
  classified as forbidden, which step 1's capture settles.
- **Upgrade day (P7).** On a workspace that has collected before, the new kind reads stale in the
  freshness strip until its first landing, which is the next refresh collect.
- **Unknown types (P2).** If `userCount` arrives as a string, `count()` reads nil and the figure
  disappears instead of being wrong. Step 1 removes this.
- **Location-limited login (P3).** If a login sees only some locations, the figure covers those
  alone, and the "In Jamf School" total may differ (D9).
- **A gate that is too strict (D3).** On jamf-cli 1.29–1.37 the source is skipped even if the
  command works there. That is safe but quiet.
- **Tab insertion (D6).** A reader that addresses School tabs by position, not name, shifts by
  one. The Changed bullet announces it.
- **Translated row width.** The German title may widen the card at `minSupportedWidth`. The
  layout test and the render catch it.

## Open questions for the owner

Each question has a recommended answer.

- **Q1. Types.** Will you run step 1's command on the test School tenant and paste the
  key/type pairs? *Recommended:* yes, before the build, because fixtures come from real output.
- **Q2. Version floor.** Gate at 1.38.0? *Recommended:* yes. It is the only version the shape
  was seen on.
- **Q3. Location scope.** Does a School API key or admin limited to one location see only that
  location's user groups? *Recommended:* build without a filter (D5). If you can, compare the
  `school overview` "User Groups" value with the row count on a location-limited login.
- **Q4. D7 sweep.** Fix the five sibling count sites and the sort in this change? *Recommended:*
  yes, with the grep in the PR body.
- **Q5. Snapshot on disk.** Save rows as returned, or keep `{id, name, locationId, userCount}`
  only? *Recommended:* as returned, like device groups, unless descriptions carry teacher names.
- **Q6. Refusal.** Treat a key that refuses the method as quiet until first landing, through
  the advisory seam? *Recommended:* yes (D10): an ordinary failure marks every run Partial
  (P19). Needs step 1's refusal capture to confirm the cause is classified.
- **Q7. Tab position.** Insert "User Groups" after "Users"? *Recommended:* yes, with a Changed
  bullet (D6).
- **Q8. Demo with no jamf-cli.** Should the demo School Data Sources row show as collected even
  with no jamf-cli installed? *Recommended:* follow whatever the Protect 1.38.0 sources do in
  demo today. Change both together if that looks wrong.
- **Q9. Matrix row against the `CLICommand` rule.** Is a matrix row acceptable? *Recommended:*
  yes (D1).
- **Q10. Daily summary and Trends.** Out of scope for this change? *Recommended:* yes.
  Device-group figures are not in the summary either.

## Review resolution

The plan review of 2026-12-17 (tree 943e1e0f) found one MUST-FIX and one SHOULD-FIX. Changed:

- **MUST-FIX, D10 / Q6.** Added P19, the chain that makes a failed School source read Partial
  (`unlanded` → `reportUnlanded` → `[partial]` → `RunHistoryService.isPartialRun`), checked
  against the tree. D10 now recommends quiet until first landing through `isAdvisory`, an
  `advisoryHold` on `planSchoolCollect` and an `isAdvisory` check in `schoolCollect`. Step 1 also
  captures a refusal; new step 3a builds the path; Testing, Risks, Q6 and Size follow. Whether
  `FailureCause.classify` sees forbidden in School stderr stays open.
- **SHOULD-FIX, D3 / step 3.** D3 now says the version gate sits ahead of every `force` test,
  so a forced run below 1.38.0 still skips the kind, and a test pins it (the Testing list
  already carried the case).
- **CONSIDER, D8.** D8 now names the redactor check on `description` as open before choosing (a).
