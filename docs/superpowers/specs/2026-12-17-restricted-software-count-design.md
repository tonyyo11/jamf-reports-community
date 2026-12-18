# Restricted software count (epic #421) — mini-spec

Date: 2026-12-17. Base: `development` at 943e1e0f. Status: draft for the owner.

## Overview

Epic #421 lists restricted software under "Smaller": `pro classic-restricted-software list`
answers on Jamf Pro 11.34 with rows of `{id, name}`, and the detail (`get`) costs one call per
record. This spec adds the count only. It becomes a fifth group in the existing management
settings reader (`ManagementSettings`), so it shows on the Health Audit's "Management settings"
card as one line and in the workbook's "Management Settings" tab as one section. It is a
server-state kind (`ReportEngine.serverStateKinds`), so it gets every server-health rule with no
new path: a missing privilege is advice rather than a failure, the 180 s call limit applies,
exit 7 counts as failure, it is skipped on a Platform login, and it is reduced before disk. Only
`{total}` is saved, so no record name, message or scope reaches disk.

## Premises checked

| # | Premise | Mark | How |
|---|---|---|---|
| P1 | The app has no restricted-software code today. | proven | `rg -n -i restricted app/Sources` hits only an unrelated comment at `Services/CLIBridge.swift:2771`. |
| P2 | jamf-cli 1.38.0 has `pro classic-restricted-software list` and `get` (api `pro-classic`). It has no `history` subcommand. The `list` entry has no `privileges` (null) and `gatewayPrivileges: ["restricted-software:read"]`. | proven | Read the committed catalog fixture `app/Tests/JamfReportsTests/Fixtures/jamf-cli/commands-1.38.0.json` with `python3 -I`. Its subcommands are apply, create, delete, get, list, scope, update. |
| P3 | List rows are `{id: int, name}`; NFR answers 2 rows. `get --name` returns `general {delete_executable, display_message, id, kill_process, match_exact_process_name, name, process_name, send_notification, site {id, name}}` and `scope {all_computers, buildings, computer_groups, computers, departments, exclusions}`. | read | The epic #421 text (NFR probe 2026-12-06, by another session). Not re-run here. |
| P4 | The detail leaves out `kill_process`, `delete_executable` and `send_notification` when they are false. | open | The epic contradicts itself. The 2026-11-27 note says false flags are left out (NFR and another server). The 2026-12-06 probe of the same two inert NFR records lists all three keys in `general`. To settle it: re-run `get` on one NFR record with every flag off and one with a flag on, and keep the output. This does not block a count-only build. |
| P5 | An empty answer (a server with no records) looks like `[]` or `null` with exit 0. | open | Unseen: NFR has 2 records. `ReportEngine.listRows(of:)` already reads `null` as `[]` and `{results: [...]}` as the list (`Engine/ServerHealthReduction.swift:215-219`). |
| P6 | The Classic privilege is named *Read Restricted Software*. | read | `docs/wiki/13-Permissions-and-Access.md:193` (the group-hygiene row lists it). The catalog lists no Classic name (P2). |
| P7 | A server-state kind gets the quiet refusal, the 180 s limit, exit 7 as failure, the Platform skip, quiet exit 4 until first landing, and the reduction. | read | `Engine/ReportEngine.swift:2073-2112` (`serverHealthKinds`, `serverStateKinds`, `callTimeout`, `untilFirstLandingKinds`), `Engine/ReportEngine.swift:3935-3945` (reduction at save), `docs/architecture/app-architecture.md:149`. |
| P8 | A server-health kind with no case in `ServerHealthReduction.reduce` saves nothing: the default branch returns nil and the collect logs `[warn] … unexpected payload shape`. | read | `Engine/ServerHealthReduction.swift:9-29`, `Engine/ReportEngine.swift:3937-3944`. |
| P9 | Onboarding's used-when-granted list and Config Doctor's privilege name read only the catalog's own `privileges`. A Classic command, which has none, would be named nowhere. | read | `Services/CommandCatalog.swift:198-204` (`usedWhenGrantedPrivileges`, `supplemental: []`), `:207-211` (`privileges(forKind:)`, `entry.privileges` only), `:214-217` (`optionalPrivileges`, `supplemental: []`). Only `collectPrivileges` (`:221-230`) falls back to `supplementalPrivileges` (`Services/CommandCatalog+Privileges.swift:35`). |
| P10 | `CommandCatalogTests` checks every `supplementalPrivileges` key against the unlisted set of `collectArguments()` only. | read | `app/Tests/JamfReportsTests/CommandCatalogTests.swift:111-120`. A server-state key would fail it, because `collectArguments()` leaves server-state rows out (`Services/CommandCatalog.swift:160-165`). |
| P18 | `bundledCollectPrivileges`, the list shown when no catalog is readable, takes every `supplementalPrivileges` value, and `testBundledPrivilegesMatchTheCapturedCatalog` keeps it equal to the fixture's `collectPrivileges()`. A server-state key in the dictionary would put its name in the required-for-collect list and break that test. | read | `Services/CommandCatalog.swift:237-246` (`supplemental: supplementalPrivileges.values.flatMap { $0 }`), `app/Tests/JamfReportsTests/CommandCatalogTests.swift:156-158`. |
| P11 | No new config key is needed: `jamf_cli.collect_skip` already accepts any source that is not core. | read | `Engine/ReportEngine+CollectSkip.swift:39-43` (`optionalKinds`), `config.example.yaml:113-125`. |
| P12 | The Management settings card and tab show only on Jamf Pro. A Mac-only group is hidden on a mobile-only fleet. | read | `Views/AuditView.swift:694-704`, `Models/ManagementSettings.swift:27-28, 77-80`, `Engine/CoreDashboard+ManagementSettings.swift:30-34`. |
| P13 | The 1.38.0 catalog has no Jamf School command for restricted software. | proven | Filtered the fixture's `school …` commands for restrict, block, app-lock and blacklist: none. |
| P14 | Admin-hygiene rows on the Server and admin health card are opt-in only. | read | `Models/ServerHealth.swift:329-335` (`.filter(optIn.contains)`). |
| P15 | Policy & Profile Health reads `policy-status` and `profile-status` only. Its KPI grid is an `EqualHeightTileGrid`. | read | `docs/architecture/app-architecture.md:82`, `Views/PolicyProfileView.swift:153-192`. |
| P16 | The HTML report's object counts drop a kind whose count is 0. | read | `Engine/HtmlReport+Inputs.swift:283-306` (`count > 0 ? … : nil` at `:302`). |
| P17 | Collected kinds are rows of `collectCommandMatrix`, not `CLICommand` cases. `CLICommand` has five one-off wrappers. | read | `Engine/ReportEngine.swift:3440-3456`, `Services/CLICommand.swift:19-51`. |

## Goals

- Show how many restricted software records the Jamf Pro login can read. A landed empty list
  is a measured 0 and shows as "0 records".
- Keep every non-value state honest, as the other management settings groups do. Never
  collected hides the line. Otherwise the line or section reads one of: "Not permitted: Read
  Restricted Software", "Not set up on this server", "Could not be collected: <cause>", "Could
  not be read", or the value with "(as of <day>)" when it is stale.
- Tell the admin about the privilege: onboarding's "used when granted" group, Config Doctor's
  `server_health.not_permitted` row, and the wiki permissions table.

## Non-Goals

- Per-record detail (`get`): the kill, delete and notify flags, the process name, the message and
  the scope. See D1. The flag rule for a later detail read is recorded in D4.
- A daily-summary field, an alert key, a Trends metric, an Overview tile, an HTML sentence or an
  HTML object-count row.
- A new config key. `collect_skip` already covers the source (P11).
- Policy & Profile Health changes and Server and admin health card changes.
- A Platform API route. Like every server-state kind it is skipped on a Platform login, although
  the gateway lists `restricted-software:read` (P2).

## Decisions

### D1. Count only, or per-record detail

- **A. Count only:** one `list` call; save `{total}`.
- **B. Detail:** `list`, then one `get` per record, with a walk budget like the volume
  purchasing walk. This would save the flags and the scope.
- **C. Count now, flags later behind a measured need.**

**Recommendation: A, written so C can follow.** One call stays well within the 180 s server-health
limit. Option B's cost grows with the server: on a server with hundreds of records it is hundreds
of calls under the tick lock. B also brings computer and group names (in `scope`) and the admin's
`display_message` text onto disk, which needs redactor seeds (checklist class 8). And it depends on
the flag semantics that P4 leaves open. A count answers "is restricted software in use here, and
how much". Detail waits until someone asks what it does on Macs.

### D2. Where it shows

- **A. Management settings:** a fifth `ManagementSettings.Group`. That gives one line on the
  Health Audit card and one section in the "Management Settings" tab.
- **B. Server and admin health:** a fourth admin-hygiene row. Those rows are opt-in only (P14),
  and restricted software is neither admin hygiene nor sensitive.
- **C. Policy & Profile Health:** a seventh KPI tile. That needs a new reader on a screen built
  from `policy-status`, plus a layout change at `PageScaffold.minSupportedWidth` (P15).
- **D. Workbook and HTML object counts:** "Environment Stats" reads only the `env-stats` payload,
  and the HTML counts hide 0 (P16).

**Recommendation: A.** The model's job is "how the Jamf Pro server is set up, read as facts". It
already has the loader (`ServerHealth.loadFact`), the gates (Jamf Pro only, Mac-only hidden on a
mobile-only fleet), the tab writer and the card. The new code is a decode branch, a value case
and one card line.

### D3. How the count reads

- **Saved:** `ServerHealthReduction` saves `{"total": N}`, where N is `listRows(of:).count`. So
  `null` and `[]` save `{"total": 0}`, and `{results: [...]}` counts the list. A payload that is
  not a list saves nothing, and the collect records a failure (the existing path, P8). Every row
  counts, whatever its keys, so one odd row cannot fail the list.
- **Read:** `ManagementSettings.decode` for `.restrictedSoftware` reads `total` through the
  existing `wholeCount`. A missing or non-integer `total` returns nil, which reads as "Could not be
  read" (`loadFact` maps a nil decode to `.unreadable`). A missing `total` is never read as 0.
- **Shown:** a new `Value.count(Int)` whose text is two whole strings: `n == 1 ? L("\(n) record")
  : L("\(n) records")`. The card line is also two whole strings: `L("Restricted software: \(n)
  record")` / `L("Restricted software: \(n) records")`.
- **Group traits:** `hasHistory` is false (P2: no history command). The side is `.mac`
  (restricted software applies to computers; the scope keys hold no mobile target, P3). So
  `isServerWide` is false, and both card and tab leave it out on a mobile-only fleet.

### D4. How absent false flags read (for any later detail read; nothing is built now)

- **A.** An absent flag is false.
- **B.** An absent flag is unknown.
- **C.** Present-false and absent both read Off, but only inside a `general` object that
  landed and decoded. A record that was not read reads "not read". A missing `general` reads
  "not reported".

**Recommendation: C, applied only once P4 is settled by a re-probe.** If the re-probe shows Jamf
leaves false flags out, the decoder carries a one-line comment that cites it (checklist class 2
requires a comment saying why absent means false). If the re-probe shows every key is always
present, absent reads as unknown (B).

### D5. CLICommand rule vs the collect matrix

- **A.** A `collectCommandMatrix` row, as every collected kind is (P17).
- **B.** A `CLICommand` case run through `CLIExecutor`.

**Recommendation: A.** The house rule in CLAUDE.md is about new *wrappers*. A collected kind
gets its honesty chain from the matrix and `collectOneKind`: state records, `FailureCause`,
advisory hold, `[plan]`, Data Freshness, `CollectSourcesPlan` and the reduction at save. A
`CLICommand` case would skip all of that (checklist class 3). This is open question Q1.

### D6. The privilege seam

- **A.** Add `"pro classic-restricted-software list": ["Read Restricted Software"]` to
  `supplementalPrivileges`. Then make `usedWhenGrantedPrivileges`, `optionalPrivileges` and
  `privileges(forKind:)` fall back to it for an unlisted command, as `collectPrivileges` does.
- **B.** Hard-code the name in onboarding only.

**Recommendation: A, at all four readers in one change.** They share the class, and it is fixed
at the class level. `optionalPrivileges` has no Classic command today, but it bypasses the seam the
same way. The fourth reader is `bundledCollectPrivileges` (P18):

- `bundledCollectPrivileges` takes supplemental names only for keys that are commands of
  `collectArguments()` (their `invocation(of:positionals:).path`), so "Read Restricted Software"
  never lands in the required-for-collect list.
- `bundledUsedWhenGrantedPrivileges` gains "Read Restricted Software" as a supplemental name,
  so the no-catalog list still equals the fixture's `usedWhenGrantedPrivileges()`.
- `usedWhenGrantedPrivileges` filters its supplemental fallback against `required` as it
  already filters `listed`, so a name never shows twice.

Grep for the PR body: `rg -n supplementalPrivileges app/Sources app/Tests` and
`rg -n 'supplemental: \[\]|entry\(for:.*\)\?\.privileges'
app/Sources/JamfReports/Services/CommandCatalog.swift`. The catalog test (P10) checks
supplemental keys against the union of `collectArguments()` and `usedWhenGrantedArguments()`.

## What each workspace gets

- **Jamf Pro:**
  - A login with *Read Restricted Software* gets "Restricted software: N records" on the Health
    Audit's Management settings card, and a "Restricted software" section in the "Management
    Settings" tab (Records | N records; Last changed | No change history for this group).
  - A login without the privilege gets "Restricted software: Not permitted: Read Restricted
    Software" on the card. It never sees `[partial]` or a banner, and Config Doctor names the
    privilege.
  - A mobile-only fleet gets nothing (Mac-only group).
  - A Platform API login gets nothing (the server-state Platform skip). A site-limited login
    counts what it can read (R3).
- **Jamf School:** nothing. No School command exists (P13), and the card is gated on
  `.jamfPro` (P12).
- **Protect-only:** nothing. It is a `pro` matrix row, refused by the existing Protect-only gate
  (`EnvironmentProfiles.proCommandRefusal` / `CollectRouter.runRefusal`). The card is gated on
  `.jamfPro`.
- **Security Cloud-only:** nothing, for the same reason.
- **Demo:** `DemoData.managementSettings` gains a `.restrictedSoftware` value of 3 records.
  - No other screen shows restricted software, so demo data still agrees across screens.
  - The School demo workspace shows nothing.
  - Demo never collects: the Audit loader already skips demo mode (`Views/AuditView.swift:1419-1427`).

## Testing

- **Fixture:** `server-health/restricted-software-list.json`, captured on NFR (step 1), never
  written from the epic text. Add `restricted-software-empty.json` only if a server with no records
  is available.
- **`ServerHealthReductionTests`:**
  - The fixture gives `{"total":2}`.
  - `[]` and `null` give `{"total":0}`.
  - `{"results":[{…}]}` gives 1.
  - `{"id":1}` (not a list) gives nil.
  - A row with extra keys still counts, and no `name` reaches the output.
- **`ManagementSettingsTests`:**
  - A landed `{total:0}` reads "0 records", never a dash.
  - A missing `total` reads "Could not be read".
  - A refusal on the card reads "Restricted software: Not permitted: Read Restricted Software".
  - `shown(mobileOnly: true)` leaves it out.
  - The card line for 1 and for 2 uses the two whole strings.
- **`ManagementSettingsSheetTests`:** the tab holds a "Restricted software" section with "Records"
  and "2 records", in English under a pseudo-localized run.
- **`CommandCatalogTests`:**
  - `privileges(forKind: "restricted-software") == ["Read Restricted Software"]`.
  - `usedWhenGrantedPrivileges()` contains it.
  - `bundledUsedWhenGrantedPrivileges` equals the fixture's again, and holds the name.
  - `bundledCollectPrivileges` does not hold "Read Restricted Software", and
    `testBundledPrivilegesMatchTheCapturedCatalog` still passes.
  - `usedWhenGrantedPrivileges()` holds each name once when a supplemental name is also required
    by collect (a test with a stub entry).
  - The supplemental-key test is widened (D6).
- **`CollectPlanTests`:**
  - The kind is in `serverStateKinds` and `untilFirstLandingKinds`.
  - `callTimeout` is 180.
  - `sourceSides` is `.mac`.
  - The tier is inventory.
  - `minimumJamfCLI` is "1.38.0".
  - It is in `optionalKinds()`.
  - It is planned off on a mobile-only fleet.
- **Localization:** `app/scripts/sync-strings.zsh --prune-stale`, then translate the new keys
  into all seven languages with `app/Localization/glossary.md`. `LocalizationCatalogTests` must
  pass, and so must `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog`.
- **Visual:** the `render-previews` skill on `ManagementSettingsSection`'s preview, dark, demo, at
  `minSupportedWidth`. Also `JRC_L10N_LAYOUT=1 … swift test --filter LocalizationLayoutTests` for
  the Audit tab. The commit body is marked `DRAFT — needs visual verification`.
- **End to end:** the `verify` skill (the CLI on committed fixtures), and `format-diff` against
  943e1e0f to confirm the only workbook change is the new section.
- **Not run while writing this spec:** `swift test`, because another run holds the test lock.

## Detailed Implementation Plan

1. **Capture the fixture.** On the NFR profile with jamf-cli 1.38.0 or later, run
   `pro classic-restricted-software list --output json` and keep stdout. Re-run `get` on both NFR
   records for P4, kept for the record but not committed as a fixture. Files:
   `app/Tests/JamfReportsTests/Fixtures/server-health/restricted-software-list.json`, and the
   README in that folder.
2. **Register the kind** as `ReportEngine.restrictedSoftwareKind = "restricted-software"`:
   - `Engine/ReportEngine+ManagementSettings.swift`: the constant.
   - `Engine/ReportEngine.swift`: add it to `knownCollectKinds` after `computer-prestage-scope`
     (`:2017`), add it to `serverStateKinds` (`:2079-2083`), and add the matrix row
     `["-p", profile, "pro", "classic-restricted-software", "list", "--output", "json"]` after
     `:3455`.
   - `Engine/ReportEngine+ProtectReduce.swift`: `minimumJamfCLI` "1.38.0".
   - `Engine/ReportEngine+FleetSides.swift`: `sourceSides` `.mac`.
   - `Services/CollectionTier.swift`: `tierMap` `.inventory`.
3. **Reduction:** add a `restrictedSoftwareKind` case to `Engine/ServerHealthReduction.swift`
   that returns `{total}`, as `lapsPending` does (`:138-143`).
4. **Privileges (D6):** add the supplemental entry in `Services/CommandCatalog+Privileges.swift`,
   and the fallback in `usedWhenGrantedPrivileges` (filtered against `required`),
   `optionalPrivileges` and `privileges(forKind:)` in `Services/CommandCatalog.swift`. Limit
   `bundledCollectPrivileges` to supplemental keys that are `collectArguments()` commands, and add
   "Read Restricted Software" to `bundledUsedWhenGrantedPrivileges`. Update
   `app/Tests/JamfReportsTests/CommandCatalogTests.swift`.
5. **Model:** in `Models/ManagementSettings.swift`, add `Group.restrictedSoftware` with `name`
   `LK("Restricted software")` and `hasHistory` false, a `decode` branch, `Value.count`, and its
   `text`. Update the type's doc comment. In `Models/ServerHealth.swift`, add
   `sourceName` → `L("Restricted software")` for Config Doctor and the `[plan]` naming.
6. **Card:** in `Views/ManagementSettingsSection.swift`, for this group with values, append the
   count line to `other`, ahead of the no-history branch. It never feeds the unchanged count.
7. **Tab:** `Engine/CoreDashboard+ManagementSettings.swift` needs no logic change (the generic
   writer handles a no-history group). Update the doc comment that names the four groups.
8. **Demo:** `Models/DemoData+ManagementSettings.swift` gains the group value (3 records) and the
   doc line.
9. **Strings:** `app/Localization/Localizable.xcstrings` through sync-strings, with seven
   languages. Add the term "restricted software" (Jamf's UI name) to `app/Localization/glossary.md`.
10. **Tests:** as listed under Testing, in `ServerHealthReductionTests.swift`,
    `ManagementSettingsTests.swift`, `Engine/ManagementSettingsSheetTests.swift`,
    `CommandCatalogTests.swift` and `CollectPlanTests.swift`.
11. **Docs:**
    - `docs/architecture/app-architecture.md`: the management settings paragraph, `:149`.
    - `docs/architecture/jamf-cli-json-shapes.md`: the list shape.
    - `docs/wiki/13-Permissions-and-Access.md`: the used-when-granted row, `:190`.
    - `docs/wiki/11-Data-Provenance.md`: what is saved, `{total}` only.
    - `CHANGELOG.md` Unreleased: an Added bullet (the count on the card and the tab), and a Changed
      bullet ("The Management Settings tab gains a Restricted software section").
12. **After the commit exists:** tick the epic #421 item with the SHA, saying "count only; detail
    deferred, D4".

## Size and overlap

**Size: S.** About 120–180 source lines, plus strings in seven languages, tests and one
captured fixture.

**Overlap with issue 565** (unmanaged exclusion):
- `Engine/ReportEngine.swift`, registry lines only: `knownCollectKinds`, `serverStateKinds` and
  one matrix row. These are far from the summary and inventory code 565 touches, so a textual
  conflict is unlikely.
- `CHANGELOG.md` Unreleased: resolve with the `changelog-union` skill.

None of 565's other files are touched: `SummaryJSONParser`, `TrendStore`, `ChartRenderer`,
`DeviceInventoryService`, `FleetDeviceStore`, `OverviewView` and `ConfigView`.
`Views/AuditView.swift` is not edited.

## Risks

- **R1. Privilege test coupling (D6).** Widening the supplemental-key test could mask a real
  collect-side regression. Keep the existing collect assertion, and add the used-when-granted one
  next to it rather than replacing it.
- **R2. Empty-answer shape unseen (P5).** If jamf-cli prints `{}` or an error body for none, the
  reduction saves nothing and the card says "Could not be read" on a server that has no records.
  Mitigation: capture an empty answer on any server without records before release. Until then,
  the `null` and `[]` paths are covered by tests on literals, which are not fixtures.
- **R3. Site-limited login.** A Classic list may answer only the records visible to the login's
  site, so the count is "what this login can read". The card does not say so. Q4 asks whether it
  should.
- **R4. jamf-cli floor.** The command is verified only in the 1.38.0 catalog. An older binary skips
  it with `needsJamfCLI` and records nothing, which is honest but hides the line.
- **R5. Flag semantics (P4).** These do not affect this build. If detail is built later without
  the re-probe, a wrong "Off" would claim that Macs are not protected.

## Open questions for the owner

- **Q1.** CLAUDE.md asks for new jamf-cli calls to go through `CLICommand`/`CLIExecutor`. Every
  collected kind is a `collectCommandMatrix` row (D5). Should this source be a matrix row?
  Recommended: yes, a matrix row. The `CLICommand` rule covers one-off wrappers, and a case there
  would skip the honesty chain.
- **Q2.** Count only, with detail deferred (D1)? Recommended: yes.
- **Q3.** Should it show on the Management settings card and tab (D2), not on Policy & Profile
  Health or Server and admin health? Recommended: Management settings.
- **Q4.** Should the card or tab say the count covers only what this login can read (R3)?
  Recommended: no for now. Server-state kinds say nothing about site limits today. Revisit with
  the site-limited login work if a report comes in.
- **Q5.** Should the HTML report's object counts gain a "Restricted Software" row? Recommended:
  no. That list hides 0 (P16), and 0 is the common case.

## Review resolution

The plan review of 2026-12-17 (tree 943e1e0f) found one MUST-FIX and one SHOULD-FIX. Changed:

- **MUST-FIX, D6 / step 4.** Added P18: `bundledCollectPrivileges` is a fourth reader of
  `supplementalPrivileges` that the spec missed. D6 now limits it to keys that are
  `collectArguments()` commands and adds the name to `bundledUsedWhenGrantedPrivileges`. Step 4,
  the Testing list and the PR-body grep (`rg -n supplementalPrivileges app/Sources app/Tests`)
  follow. Checked against `Services/CommandCatalog.swift:237-255` and
  `CommandCatalogTests.swift:156-158`.
- **SHOULD-FIX, D6.** `usedWhenGrantedPrivileges` now filters its supplemental fallback against
  what collect requires, as it filters `listed` (`Services/CommandCatalog.swift:198-204`). A test
  covers it.
- **CONSIDER, D3 / R2** (empty-answer capture before release) was already R2's mitigation; no
  change.
