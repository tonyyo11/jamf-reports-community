# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

This file orients AI coding assistants working on this project. Read it before making
any changes.

> **Note:** `AGENTS.md` is a symbolic link to this file, for OpenAI-compatible agents. Edit
> `CLAUDE.md` only.

> **Note:** Deferred review findings out of scope for the current change are tracked as
> category-epic issues on GitHub; `BACKLOG.md` at the repo root is the index. Check the
> relevant epic before starting work — you may be picking up an item already triaged.
> When you fix an item, check it off in its epic issue and reference the issue in the
> commit. When you defer a new finding, add it to the matching epic rather than leaving
> a TODO.

---

## What This Project Is

This project is a native macOS app (`app/`) — a SwiftUI GUI (macOS 15+, Swift 6) for fleet
reporting against Jamf Pro and Jamf School. It collects data from `jamf-cli` (or a Jamf Pro
CSV export, or cached snapshots), generates multi-sheet Excel workbooks and self-contained
HTML reports, schedules unattended runs from one bundled background item, tracks run
history, and surfaces a
Historical Trends screen built on archived `summary.json` snapshots. It also generates Jamf
School reports from `jamf-cli school` data.

All report generation is performed by a native Swift engine (`ReportEngine`); there is no
Python in the report-generation path. Diagnostic bundles are produced natively by
`DiagnosticBundleService` and the in-app Settings → "Generate diagnostic bundle now" button.
The app is config-driven: users map their CSV column names to logical field names in
`config.yaml` (edited through the GUI), with no code changes needed for normal use. It is a
SwiftPM project (`app/Package.swift`), not a hand-rolled `.xcodeproj`.

The same binary also ships an included `jamf-reports` command-line interface (a recognized
subcommand runs headlessly; no arguments opens the GUI), so reports, collection, backups,
and diagnostics can be scripted. See **Included CLI** below.

Target audience: Mac/iPad admins at any organization running Jamf Pro or Jamf School.
The code must not contain any org-specific values.

---

## Anti-churn discipline

This branch absorbed substantial AI-assisted churn during its initial build,
including 2,171 lines of scaffolded dashboards deleted as "dead code" three
days after landing and a same-day SwiftUI layout self-revert 75 minutes
after merge. The rules below exist to keep that from recurring. Read them
before the first edit of every session.

**The GitHub epic issues (indexed in `BACKLOG.md`) are the authoritative live
inventory of valid-but-out-of-scope findings.** Read the relevant epic before
any change adjacent to a flagged area. Fix only items in the current PR's
scope; log all others to the matching epic issue per protocol. When you fix an
item, check it off in its epic issue and reference the issue in the commit.

**Branch-history check before edit.** Before editing any file, run
`git log --oneline origin/main..HEAD -- <path>` and state the count in
the conversation. If the file has ≥3 commits on this branch, articulate
explicitly: "I've touched this file N times on this branch. Today's
change is X. This is not undoing my prior work because Y." If you can't
write Y, reconsider whether the change is necessary. A `PreToolUse` hook
auto-surfaces this history for every `Edit`/`Write` call — don't ignore
the output.

**Fix the class, not the site.** A bug that bypasses a seam the code already has (a
shared reader, validator, timeout, product gate, redactor, escape, calculator) is fixed at
every sibling site in the same PR, with the grep in the PR body; one site of a known class
is an incomplete fix. `docs/superpowers/review-checklist.md` lists the nineteen classes that
recurred from 2.8.0 to 2.12.0 and the check for each; reviewers read it first. Every review,
a local `/code-review` included (it reads this file, not `REVIEW.md`), follows `REVIEW.md`:
the review order, the MUST-FIX / SHOULD-FIX / CONSIDER tags and what is out of scope.

**Agent loop.** `docs/superpowers/agent-loop.md` says which work gets a subagent (parallel fresh
context, independent verification, or reading far more than the loop needs) and which stays in the
main loop; the controller reads small, plain fix diffs instead of dispatching a re-review. The
recurring controller steps are project skills in `.claude/skills/`: `review-package`,
`class-sweep`, `changelog-union`, `bundle-wave`, `stack-adopt` (person-started), `tip-test`,
`loop-eval`, which scores a wave against the committed baseline, `wave-review`, which runs a
wave's one-shot reviewer seats as one workflow (`.claude/workflows/wave-review.js`), and `verify`,
which runs the included CLI on the committed fixtures before a change is called done.

**No scaffolding without wiring.** Do not add a new
Service/View/Model/Engine file unless a caller for it lands in the same
PR. A button, a tab, a route, or a test that exercises it — something
concrete. "I'll wire it up next session" is not acceptable scope. If the
natural change requires scaffolding ahead of consumption, split into two
PRs: caller-first (with stub or empty state), then the real
implementation.

**SwiftUI layout-primitive changes require visual verification.** Before
committing any change to `HStack`, `VStack`, `LazyVGrid`, `frame`,
`layoutPriority`, `Spacer`, padding, or spacing values, launch the app
or describe explicitly how you verified the layout at
`PageScaffold.minSupportedWidth`. "Looks reasonable in the code" is not
verification. If you can't visually verify in the session, mark the
commit body `DRAFT — needs visual verification` and ask the user to
verify before merging.

**No same-session self-reverts without explanation.** If you find
yourself editing a file you authored a commit on earlier in the same
session, stop. State why the prior commit was incomplete and why the
new approach won't repeat the cycle. Commit message bodies should
reference the SHA of the commit being revised.

---

## Architecture

The report engine and every workflow live in the native macOS app — see
**Swift App Architecture** below. The shared `config.yaml` schema is documented in the next
section.

---

## Config System — Critical Rules

`config.example.yaml` is the **canonical, working example** of the config structure — the
same key names the app reads, no extras. The app's config defaults and decoding
(`ConfigDecoder` and the per-service config readers in `app/Sources`) are the source of
truth for which keys exist and their defaults.

**Never add a key to `config.example.yaml` that is not read by the app.** Phantom keys
mislead users and are difficult to audit.

When adding a new config key:
1. Give it a sensible default in the app's config decoding/defaults.
2. Read it from config in the relevant service.
3. Document it in `config.example.yaml` with a comment.
4. Update `README.md` if it's user-facing.

### Actual key names (common source of confusion)

The config uses these names — use them exactly:

| Section | Key | Not |
|---------|-----|-----|
| `jamf_cli` | `profile` | `jamf_profile` |
| `security_agents` | `connected_value` | `installed_value` |
| `compliance` | `failures_count_column` | `failed_count_column` |
| `compliance` | `failures_list_column` | `failed_list_column` |
| `custom_eas boolean` | `true_value` | `compliant_value` |
| `custom_eas percentage` | `warning_threshold` / `critical_threshold` | `high_threshold` |
| `custom_eas version` | `current_versions` (list) | `min_version` |
| `custom_eas date` | `warning_days` | `warn_within_days` |
| `thresholds` | `stale_device_days` | `inactive_device_days` |
| `output` | `output_dir` | `directory` |
| `output` | `keep_latest_runs` | `max_runs` |
| `charts` | `historical_csv_dir` | `snapshot_dir` |

### jamf_cli config

```yaml
jamf_cli:
  data_dir: "jamf-cli-data"   # where JSON snapshots are stored
  profile: ""                 # jamf-cli -p/--profile name (for multi-tenant use)
  use_cached_data: true       # fall back to latest cached JSON on live failures
  collect_skip: []            # optional sources to turn off (Data Sources switches)
```

When using multiple Jamf Pro instances, set `data_dir` to a profile-specific path so
snapshots from different tenants don't overwrite each other.

**Workspace identity (2.12, environment model P2).** A workspace is a `WorkspaceID`
(`Models/WorkspaceID.swift`): the name its folder encodes under the workspaces root, by the
`ProfileName` rules, so every workspace made before 2.12 keeps its folder, labels and file names.
`WorkspacePaths.workspaceURL(for:)` builds the folder from it (`ProfileService.workspaceURL(for:)`
goes through it). Every folder `ReportEngine` reads or writes comes from the caller's
`ReportEngine.workspace` (generate, HTML, PDF, the School workbook, `resolveOutputURL`), never
from config.yaml; an engine with none (tests) resolves no workspace folder. Every `-p` comes from
`EnvironmentProfiles`: `CollectRouter.run(workspace:)` resolves it once, before the pin
checkpoint (no pin-aware re-resolve follows: the MDM slot equals the workspace and cannot drift, and the platform and protect slots already skip on drift), and hands
`ReportEngine.collect(workspace:profile:)` and `schoolCollect` the workspace for folders and the
slot's profile for `-p`; a backup takes `jamfPro` (`CLIBridge.backupProfile(for:)`), and the
product check (`CLIBridge.refusesProCommand`) probes that same Jamf Pro slot. `jamf_cli.profile`
names neither: `ReportEngineError.profileMismatch` and `runProfile` are gone, and a differing
value is kept as `EnvironmentProfiles.namedOwner` alone, which the copied-folder test
(`localOnlyWorkspaces`), the binding (`reconcileConfigProfile`), the backup's `[warn]` and Config
Doctor read. A folder's owner is its own case-preserved name (`workspaceFolderNames`), never
config.yaml, so a peer cannot make a case variant the owner; the binding, the router and backup
refuse a workspace whose existing folder is spelled differently
(`ProfileService.caseVariantWorkspace`), and discovery marks the same names unusable
(`unusableProfiles`).
Config Doctor's `config.profile_mismatch` row (`profileOwnerRows`) fails for a `profiles:` MDM
slot naming another profile (still refused) and warns for any old-key name, a case variant
included, which is ignored. Schedules (`ScheduleRecord.workspace`, `allWorkspaces`,
`excludedWorkspaces`), `AutomationPolicy.excludedWorkspaces`, `ReportGroup.workspaces`, the pin file
(`SharedConfigPin.storeURL(workspace:)`) and schedule labels (`WorkspaceID.labelComponent`) key on
the workspace with their old JSON keys and names, so a 2.11 file decodes to the same values
(`WorkspaceKeyedStoresTests`).

`collect_skip` accepts any source the app collects except the core ones (2.12,
`ReportEngine.optionalKinds`, `isCoreKind`): Jamf Pro's `overview`, `security`,
`inventory-summary`, `device-compliance` and `computers` (the daily summary's inputs: the Mac
count, the stale count, the inventory, the site-scope check), `mobile-devices-list` on a
mobile-only fleet (see **Fleet-aware collecting**),
Jamf School's `school-devices`, and in a Protect-only environment `protect-computers`; beside an
MDM every Protect source is optional. Underscores and hyphens are interchangeable; a core name or
anything that is no source is ignored (Config Doctor's value row names it). The same lenient list read (`StringOrIgnored`, `lenientStrings`) covers `sheets.only`, `sheets.skip`, `sheets.order`, a custom EA's `current_versions` and `platform.compliance_benchmarks`: a non-text item is skipped and the rest kept, a value that is no list reads as unset, and Config Doctor names either (`textListRows`: `.notList`, `.dropped`).
`ReportEngine.listedSkipKinds` normalizes the list (trimmed, lowercased, narrowed to the
optional kinds) and `collectSkipKinds` adds the dependents (`patch-status` off also turns off
`patch-release-dates` and `patch-device-failures`). Code never reads the key directly: the one
reader is `SharedConfigPin.collectSkip(configured:profile:protectOnly:)` (`collectSkipList` for
the list, whether it drifted and the pinned text), which on a pinned workspace returns the PINNED
list (see the `SharedConfigPin` row), also while config.yaml cannot be read (only an unreadable pin
file turns nothing off), so a peer's edit turns nothing off or on here until Confirm. Every path
honours it through its planner with the `.collectSkip` reason, the `[plan]` grouping and the
`[skip] <kind>: listed in jamf_cli.collect_skip` line, recording nothing: the Jamf Pro matrix
(`planCollect`), the after-matrix sources, the Jamf Pro device scan (`planDeviceScan`, per call
type: a turned-off type makes no call and writes nothing; both off is `.listedInCollectSkip`),
the School matrix (`planSchoolCollect`), the School device scan, Protect (`planAddOn` through
`protectCollect(collectSkip:)`, which `CollectRouter` passes) and Security Cloud;
`WorkspaceStore.expectedKinds` and `CollectSourcesPlan` read the same set, and so do the launch
audit sweep (`audit` off: no sweep), the dashboard's Protect (every Protect source off: one `[warn]
dashboard: Protect left out: …`), and the daily summary, which reads a turned-off kind as absent
(`ReportEngine.turnedOffKinds`; its figures and score factor drop out, never last week's data as
today's). A Jamf Pro scan round records the kinds off when it started (`DeviceScanRound.turnedOff`)
and is not continued across a change, and a pass never reads an off kind's snapshot. The
Protect-only lock is `isConfirmedProtectOnly` everywhere. Data Sources' "jamf-cli
· live" card has a switch per source (`CollectSourcesPlan.switchState`: locked for a core
source, none for one skipped for another reason, off-and-held for a `patch-status` dependent);
`CollectSkipConfigWriter.setCollecting` writes it (through `saveBlock`, the file's list now, other
entries as typed, sorted, the key removed when empty; it refuses a core kind, an unknown name, a
write while the key has drifted, and, inside the write, a file whose list no longer matches the pin,
so a peer's edit is never confirmed by this one) and confirms only a value it wrote
(`confirmWritten`). While the list waits for a Confirm the card shows one line with Review. Skipping SOFA leaves the cached feed in use;
without cache, the OS-current and XProtect-current score factors have no data
(dropped from the weights, never 0).

**Fleet-aware collecting (2.12).** A Jamf Pro fleet with no mobile devices does not collect the
mobile sources, and one with no computers does not collect the Mac sources, until `pro overview`
counts one. `ReportEngine.sourceSides` (`Engine/ReportEngine+FleetSides.swift`) classifies every
Jamf Pro matrix kind, both device-scan kinds and both after-matrix kinds as Mac, mobile or both
(a test keeps it total; a source that is not certainly one side is `.both`, since a wrong side would skip it on a fleet that has only the other: `profile-status`, `app-status`, `ddm-status`, `blueprint-status` and the Compliance Benchmark kinds are `.both`). `FleetState.load(dataDir:now:)` reads the newest `overview` snapshot
when readable and stamped within 48 hours: computers = Fleet › Managed Computers + Unmanaged
Computers, mobile = Managed Devices + Unmanaged Devices (exact section and resource, whole numbers
through `SiteScope.fleetTotal`; anything else is unknown, and unknown skips nothing). A side is
skipped (`FleetState.skipped`) only when its count is 0 AND the newest snapshot of its own list
(`computers`, `mobile-devices-list`) exists, is readable, holds no rows and is under 7 days old, so
each side is still collected once a week as a check, and a new workspace collects everything.
Forced runs follow it. `planCollect` gives the reason `.noDevices(side)` (`[plan] skipping N
sources (no mobile devices in Jamf Pro)`, `[skip] <kind>: no mobile devices in Jamf Pro
(overview); checked again weekly`), the device scan is `.noComputers` with the Mac side, and
`patch-release-dates` follows; nothing is recorded, never `[partial]`, `expectedKinds` leaves the
side out, and the daily summary reads a skipped side's kinds as absent, so a mobile-only fleet
writes `mobileOnlySummary`. The core set is dynamic (`ReportEngine.isCoreKind(_:protectOnly:fleet:)`,
the one answer for the writer, the planner, Data Sources and Config Doctor): `overview` always; the
Mac core (`security`, `inventory-summary`, `device-compliance`, `computers`) unless the Mac side
is skipped; `mobile-devices-list` only on a mobile-only fleet (on a mixed or unknown fleet it is
optional). Data Sources shows "No computers in Jamf Pro" / "No mobile devices in Jamf Pro" on a
skipped row, with no switch. Jamf School (one device list for every platform), Protect and
Security Cloud are not affected. Known limit: a login limited to some sites sees a server-wide
overview, so it may keep collecting a list that is empty for its sites.

Every decoded key has a reader. 2.9 wired two keys that had none and removed six:
`thresholds.checkin_overdue_days` is the Check-in Health sheet's overdue cut-off (a Mac whose
last contact is more than that many days ago, through `DeviceComplianceRow.isStale(atDays:)`;
a row with no day count falls back to jamf-cli's `stale` flag), and
`charts.compliance_trend.enabled: false` leaves the mSCP/STIG band trend chart out of the Charts
tab (absent is on; 2.10: it gates that chart, since the band chart it once gated is gone). `jamf_cli.enabled`, `jamf_cli.allow_live_overview`, `charts.os_adoption.enabled`,
`branding.accent_dark`, `platform.enabled` and `thresholds.profile_error_critical` are gone,
with the Config screen's Accent dark field, Platform API switch and Profile error critical
field. A config.yaml that still holds one loads as before. The app wrote five of them itself,
so each is a retired key (`ConfigSchema.retiredKeys`: key path to the release that stopped
reading it; add a key there when its reader goes; it also lists the keys earlier builds read
or wrote and later removed: `collect_cadence` 2.3.0, `output.export_pptx` 2.4.0,
`ai.lock_on_device` 2.7.0, `protect.data_dir` and
`school_columns` 2.8.1, `ai.external` 2.9, `charts.compliance_trend.bands` 2.10, `columns` (which held `warranty_expires` from 2.6.1),
`mobile_columns`, `charts.archive_current_csv` and `exceptions.control_id` 2.11, `html.section_limits.insights_drift_snapshots` 2.12; `school_columns` and `output.export_pptx` were written
but never read by the engine): Config Doctor words it "No longer read
since 2.9" as a suggestion, not an unknown-key warning, and the From config.yaml tab lists it
with the same note. A save that rewrites the block holding one removes it
(`ConfigService.dropRetiredKeys`): `ConfigService.save` for `thresholds`, `platform`,
`branding` and `jamf_cli`, `ChartsConfigWriter` through `saveBlock` for `charts`. It copies
the file to `config.yaml.bak-<date-time>` first and names the keys in
`ConfigSaveReport.removedRetiredKeys`/`notes`. A retired key in a block no writer rewrites
stays, and the Doctor hint says to delete the line. Never add a key the app does not
read. `thresholds.profile_error_warning` is read by the Profile Status sheet: a failing profile's
errors cell turns yellow at that many errors or more. That sheet and App Status read the
`{summary, failures}` envelope of the `profile-status` and `app-status` snapshots (one row per
profile or app that errored); `classic-macos-profiles` is only `{id, name}` and is not a source.
When adding a key: it joins `ConfigSchema` from its `CodingKeys`; a key read outside
the decoder must also be added to `ConfigSchema.tree` by hand.

The six `thresholds` counts and `output.keep_latest_runs` decode through `WholeNumberSetting` (2.10.1, `KeyedDecodingContainer.wholeNumber`): a value that is not a whole number reads as unset, so its default applies, Config Doctor names it (`wholeNumberRows`, `.number`), and a Config screen save leaves it as the file has it unless the user typed a new one (`ConfigService.notAWholeNumber(in:file:)`, which refuses a newly typed non-number); a blank field removes the key.

`thresholds.stale_device_days` is the one stale cut-off (2.9): a Mac is stale when its last
contact is MORE THAN that many days ago, on every screen and report the app computes (the daily
summary, Overview, Computers, Offline Outreach, the workbook's Active Devices, Compliance Posture,
Device Compliance and Patch Summary Dashboard, the HTML report, the `checked_in`
score factor), from the row's day count (`DeviceComplianceRow.isStale(atDays:)` and
`DeviceInventoryRecord.isStale(atDays:)`, both `>`), so a Mac exactly at the threshold is not
stale. The Health Audit's stale finding is jamf-cli's (`pro audit --days N`, a calendar-date
filter) and can include a Mac at exactly N days.
**Which dates count is the organization's (2.9):** `thresholds.stale_basis` lists `check_in`
(`general.lastCheckIn`), `inventory` (`general.reportDate`) and `contact` (`general.lastContact`,
Jamf Pro 11.30: the binary, MDM or DDM); default `[check_in]`, so a workspace that sets nothing
counts as before. `StaleRule` (`Models/StaleRule.swift`) is the one rule: the stale age is the
largest whole-day age among the listed dates that are known, stale when it is more than
`stale_device_days`; a missing check-in or inventory date counts as never only where the source
dates every Mac (the `computers` snapshot, a blank CSV cell), a missing Last Contact is unknown, and
all-unknown falls back to jamf-cli's `stale` flag. Device-compliance rows carry only the check-in
day count, so with `inventory` or `contact` listed the summary joins them to the `computers` dates
(`ComputerDates`, Jamf ID then serial). Every stale count and age goes through it: the summary,
Overview, Computers, Offline Outreach tiers and age columns, Fleet Drift, the workbook, the HTML report and the `checked_in` score factor, whose label names the basis.
**Contact gap (2.9):** `ContactGap` (`Models/ContactGap.swift`) flags a Mac whose Last Contact is
current (within `stale_device_days`) while its Last Check-in lags Last Contact by more than
`thresholds.contact_gap_days` (default 14, 1-365: "Jamf binary silent", MDM reaches the Mac but the
binary does not) or, with check-in current, its Last Inventory does ("Inventory not updating"). A
Mac with no Last Contact is left out. It shows as an app-computed Health Audit card
(`ContactGapSection`, hidden when no Mac has a Last Contact), a Computers filter and the three dates
in the detail panel, a detail table on the workbook's Check-in Health sheet, and Needs attention
lines in the HTML report, whose intervention list holds those Macs with a Reason column (2.10).
Config › Thresholds edits both keys (`StaleBasisControls`, in `Views/ConfigStaleBasisControls.swift`).
**Binary missing (2.10):** `BinaryMissing` (`Models/BinaryMissing.swift`) is a Mac that has never
checked in and that Jamf lists as unmanaged or has never inventoried (2.12: MDM-managed, no
`general.reportDate` and no OS version, `NeverInventoried`; the "DEP - <serial>" records: enrolled,
no Jamf binary), read from the managed flag and the data, never the name; an unknown managed state
with an inventory is not flagged (the record carries `neverInventoried`, set from the `computers`
item; no grace period for a new Mac, which corrects itself the next day). It is not
stale and not a contact gap: Computers (own filter and detail section with the three remediations),
Offline Outreach, the HTML intervention list and Needs attention, and the Check-in Health sheet
list it apart. The daily summary's `stale_count` and jamf-cli's percentages are unchanged. Since
2.13 the summary records the rule it counted under (`staleRule`) and the Macs by stale age
(`staleAges`, `StaleAgeCounts`; `mobile.staleDays`/`staleAges` for mobile devices), and every
summary loader (`TrendStore.readSummaries`, the HTML report, the workbook charts, the School
workbook) runs `TrendStore.resolvingStale`: a changed threshold recounts each day from its ages,
a changed basis re-measures the day from the `device-compliance` snapshot its summary read
(`staleSource`: the file name and the instant, recorded since 2.13 and matched only against the
listed files; without it the newest snapshot by the end of the day within
`jamf_cli.max_cache_age_hours`, an earlier day's only while both rules count the check-in alone),
plus a `computers` one within the cache age before that instant for inventory or contact, and
only when that snapshot gives back the day's recorded count under its recorded rule. Measurements
are cached per Mac in Application Support with a 10-second budget per load and none on the main
thread (only ages already measured), and a config.yaml that does not load leaves every day as
recorded. Days are recounted from the newest back; the first that cannot be keeps every older
day, so the series changes definition once. A day written before 2.13 counts as measured under
the first rule a later day records (`TrendStore.upgradeStaleRule`), so the upgrade moves no
history, and a mobile count from before 2.13 keeps that day's threshold
(`assumingMobileStaleDays`); a day that cannot be counted again keeps its count and reads as
"Measured differently" (`DailySummary.staleComparable` for the alerts, period report, HTML glance
and fleet rollups). Once per Jamf Pro workspace, after a collect (the workspace passes in
`CollectRouter`, skipped while a peer holds the claim, stopped at the scan budget),
`ReportEngine.backfillStaleHistoryOnce` adds `staleRule` and `staleAges` to each summary from
before 2.13 that the same selector and check can recount (marker `state/stale-history-backfill.done`,
written only when every day was tried and written; the file gains the two keys and nothing else),
so a threshold change still recounts it after retention removes the snapshot. Jamf School days
are not backfilled. Not recounted: the score's `checked_in`
factor, `lastSeenBuckets` and the `changes` stale transitions. jamf-cli's own `stale` flag is a 14-day cut and is
used only for a row with no day count. The Compliance Posture table shows each Mac's day count
and lists the longest silence first.

**Site-limited login (2.12).** A Jamf Pro user account limited to some sites reaches jamf-cli only through a `token` profile; its lists and reports then cover those sites alone, exit 0, while `pro overview`'s Fleet counts stay server-wide. `SiteScope.evaluate` (`Models/SiteScope.swift`) compares Fleet › Managed Computers / Managed Devices (exact section and resource, whole numbers; anything else is nil) with the managed rows of the `computers` and `mobile-devices-list` payloads (`DeviceInventoryService.managedFlag(ofComputer:)`, `MobileSummary.device`; a row of unknown state makes that type nil): fewer rows than the total is `limited`, `oauth2`, `platform`, `apikey` and `security` logins are `notApplicable` (an API client has no site), a nil auth method is `unknown`. `collect` judges it once, after `finalizeCollect`, for an API-client, Platform, School or Security Cloud login always (`notApplicable`, whatever was saved), and for any other login only when the run saved `computers` and `overview` was saved this run or is stamped the same local day (overview is the 12 h tier, computers the 48 h one); the mobile half needs `mobile-devices-list` saved this run, and keeps the verdict in `state/site-scope.json` (`SiteScopeRecord`, `AtomicInstall.write` 0600, read through `BoundedFile`; missing, unreadable or a link reads `unknown`). A run that cannot judge, a nil auth method and an `unknown` verdict leave the file and the item as they are; `whole` and `notApplicable` clear the item only after the file is saved. Report-time code reads the file and never re-derives it. `limited` logs one `[warn] this login sees N of M managed computers in Jamf Pro (a site-limited user account); reports cover only what it sees` (never `[partial]`), raises `AttentionCode.siteLimitedLogin` and adds Config Doctor's `accuracy.site_scope` warn row; `whole` and `notApplicable` clear the item. Every consumer reads that file: the HTML report's first Needs attention sentence (also with no daily summary), row 3 of every workbook tab (`Worksheet.siteScopeNote`, set once by `ReportEngine.generate` and written by `writeSheetHeader`; Cover writes row 2; Fleet Drift's large-change note follows the sentence in the same cell; the Charts tab has no header and carries none), a `Scope` fact on the success digest and metric-alert cards (full detail only), a note per limited profile below the metrics on the fleet workbook's summary sheet (the fleet CSV keeps its plain shape), and a line on the period report's About sheet.

### profiles config (2.12, environment model P1)

```yaml
profiles:
  jamf_pro: "Example"        # the Jamf Pro profile; always this workspace's own (D17)
  platform: "Example-API"    # runs the Platform-only kinds (P3)
  jamf_school: ""            # never with jamf_pro
  protect: "Example-Protect" # collected after the MDM collect, as protect.profile was
  security_cloud: ""         # collected after the MDM collect (P12, slice 1)
```

Decoded by `ProfilesConfig` (`ConfigSchema` from its `CodingKeys`; a slot decodes like
`jamf_cli.profile`). `EnvironmentProfiles.resolve(config:workspace:)`
(`Services/EnvironmentProfiles.swift`) is the one answer to which jamf-cli profile serves which
product; it replaced `ConnectedProducts`, and `ProfileProductType.detect`, `CollectRouter` (run,
`runRefusal`, `backupRefusal`), the dashboard's `--include-profile`, `ProtectBackup`, the
Protect workbook tabs and HTML sections (`EnvironmentProfiles.runsProtect`), the Protect Doctor
rows, `CLIBridge.backupProfile(for:)`, discovery (`connectedProfiles`) and the screens read
it. Without the block it derives the slots from the old keys, so a workspace collects with the
same command lines as before (`EnvironmentProfilesGoldenTests`, hashes taken before the block
existed): `jamf_pro` = the workspace ID (P2; `jamf_cli.profile` only sets `namedOwner`),
`jamf_school` instead when `school_cli` is primary, `protect` =
`protect.profile` when `protect.enabled` (blank sets `protectWithoutProfile`, the "protect.profile
is blank" warning), a foreign `school_cli.profile` in `foreignSchool`. With the block the old keys
are not read for profiles, a blank slot is a product the environment does not have, and
`EnvironmentProfiles.refusal(workspace:)` refuses with one `[error]` when both MDM slots are
set, none of `jamf_pro`, `jamf_school` and `protect` is, or the first filled of them names another
profile than the workspace; a block with `protect` and neither MDM slot is a Protect-only
environment (`isProtectOnly`), which collects Protect and, through the environment finalize (see
**Environment fields in the daily summary**), writes a daily summary, but refuses every Jamf Pro command
through `proCommandRefusal`, which also refuses a School environment from config.yaml
(`isConfirmedProtectOnly`, below, is the test where behaviour depends on it) (commands take `-p`
from the slots since P2; the MDM slots are not pinned because `refusal` requires each to name the
workspace itself, while `profiles.protect` and `profiles.platform` are, so a peer's edit of an MDM
slot cannot point this Mac at another tenant). Every Jamf Pro entry point applies it through
`CLIBridge.refusesProCommand`, before the product check: collect (`CollectRouter.run`, which also
checks the config it was handed, for School), backup, backup diff, Health audit, group analysis,
device and mobile device lookup and the CLI `device` command (`CLIBridgeError.wrongProduct`);
`CollectRouter.runRefusal` and `backupRefusal` apply it again as the check the schedule and
CLI entry points make before the tick lock and the run record. The shared-config pin's
`protect.profile` value is `profiles.protect` once the block exists, read as the decoder reads
it (`ConfigLoader.textValue`: an unquoted number is its digits) (`SharedConfigPin.current`), so a
peer cannot add it unseen. The School write refuses under a block
(`ConfigService.saveBlock(profilesSlot:)`, `ConfigError.profilesBlock`, "edit profiles.<slot>");
the scaffold and the binding's `jamf_cli.profile` still write old keys. Since P2 the only
read of `jamf_cli.profile` is `EnvironmentProfiles.namedOwner` (see **Workspace identity** above).

**Profiles writer, Doctor rows and Environment card (P4).** `ProfilesConfigWriter`
(`Services/ProfilesConfigWriter.swift`) is the one writer of the block: `save(_:to:workspace:appSupport:)`
sets (a name) or clears (nil) one `Slot` through `saveBlock`. The first write on a file without
`profiles:` seeds the block from the slots `EnvironmentProfiles` derives from the old keys, plus
`platform: <workspace>` when the workspace's own profile is a Platform one or its auth cannot be
read (the old shape routes the Platform kinds to it and a block without the slot would not; a
School workspace gets none), so the next run collects the same kinds, and leaves the old keys in place (they are not read once the block
exists; `environment.old_keys` suggests deleting them). It refuses with a `WriteError`:
`invalidProfile`, `invalidSlotProfile`, `mdmIsTheWorkspace` (the Jamf Pro and Jamf School slots
always name the workspace), `configDoesNotLoad` and `protectHasNoProfile`. The operator's write
confirms the pin for the value it wrote (`SharedConfigPin.confirmWritten`, matched by the written
token), so a peer's edit in between is not confirmed. The Protect writers
(`OnboardingFlow.writeProtectConfig`, `ProtectConnection.disconnect`) write `profiles.protect`
through it when the raw YAML has a `profiles:` mapping (`ProfilesConfigWriter.hasProfilesBlock`,
read from the raw YAML, not the decoder, so an old-shape file that does not decode stays editable
by the old-key writers); otherwise they write `protect.enabled` and `protect.profile` as before.
Config Doctor (`ConfigDoctorService+Environment`) adds five rows, all silent without a block:
`environment.two_mdms` (fail: `jamf_pro` and `jamf_school` both set, which collect refuses),
`environment.old_keys` (suggest: old profile keys left beside the block), `environment.unknown_profile`
(warn: a `platform` or `protect` profile jamf-cli does not list; no row when jamf-cli cannot be
asked), `environment.profile_shared` (fail: another local workspace names the same add-on profile,
so rollups count the tenant twice) and `environment.platform_host` (warn: a separate Platform
profile reaches another Jamf Pro than `jamf_pro`, with both hosts shown in the Doctor only). The
unknown-profile and host rows run jamf-cli, so they run only when `includeProbes` is true; the
headless `recordConfigHealth` passes false, which also leaves out the EA and accuracy rows and the
folder, product and twin rows. `platform.twin`'s hint (D21, P7) points to the merge
(see **Workspace merge**). Data Sources
shows an Environment card under the header (`EnvironmentCard`, `Views/EnvironmentCard.swift`; rows
from `EnvironmentCardState`, which is pure and reset on a workspace switch): one row per slot the
environment can hold (Jamf Pro or Jamf School, Platform API, Jamf Protect) with the product,
profile, auth method and, for a Platform profile, its level (environment, tenant, organization), the
date of the newest snapshot of the slot's kinds (`EnvironmentCardState.kinds(for:)`) and a pill when
that slot's pin needs confirming. Check runs `CLIDoctorService` for the row's profile (disabled on an
organization-level Platform row); Remove (Platform and Protect only, after a confirmation) clears the slot
through `ProfilesConfigWriter.save` and names the `config.yaml.bak-` copy the save made; Add and Change open today's Add sheet (the Protect connect sheet for Protect); the Add sheet's Platform API add-on can also connect a new profile there, through `PlatformSlotConnectModel`, see the `ExistingCLISetupFlow` row).

**Platform route (P3).** `EnvironmentProfiles.platformRoute(platformPinAllows:)` (`PlatformRoute`) is the
one answer to who collects `ReportEngine.platformOnlyKinds`: without a block, the workspace's own profile,
skipped by its auth method as before; under a block, the `platform` slot's profile
(`collectCommandMatrix(platformProfile:)`, the benchmark listing too), or none, with the reason as the
`[skip]`/`[plan]` text (`CollectSkipReason.platformUnavailable`): no slot, a slot `SharedConfigPin` holds
(`profiles.platform` is pinned with `profiles.protect`, held at first sight when it is not the workspace's
own profile; `platformAllowed(profile:name:)` allows only the name the run will use, and only when it is
the confirmed pinned value, so a name a peer wrote and reverted after the run loaded its config is held;
a quoted bool-like value stays a string, `ConfigDecoder.nodeToJSONObject`),
or a slot whose profile reaches another Jamf Pro than `jamf_pro` (`PlatformHostCheck.lookup` asks the server
first, `PlatformTwin.learnJamfProURL`, and uses the `Connection` member's stored `jamfProURL` only when the
probe gives none; a `jamf_pro` that is itself a Platform profile is compared by its learned URL;
`PlatformTwin.invalidateCache()` runs beside every `ProfileAuthMethod.invalidateCache()`). A mismatch skip
reason and `[warn]` name the two profiles, never the hosts (`profiles.platform (<p>) reaches a different
Jamf Pro than profiles.jamf_pro (<j>)`); an unknown answer logs one `[warn]` and collects. The D18 exemption (the workspace's own name needs no
Confirm) compares the slot with the workspace name, never with the file's `jamf_pro`. Config Doctor's
host probe (`platformHostRows`) runs only for a name `platformAllowed` confirms.
`EnvironmentProfiles.platformInputs(route:workspace:workspaceAuth:resolve:)` is the one helper that turns the
route into the auth and skip reason for `WorkspaceStore.expectedKinds(profile:)` and Data Sources
(`CollectSourcesPlan.routedAuth`, Jamf Pro only: a Jamf School workspace never reads the `platform` slot;
`CollectSourcesPlan.Inputs` carries `platformUnavailable`). In `collect`, which takes the
environment `CollectRouter` resolved and refused or allowed from the task-local `ReportEngine.routedEnvironment`
(set around the Jamf Pro or School run like `landedSources`; a direct caller falls back to the loaded
config), a private `resolvePlatformRun` (`PlatformRun`) holds the route, the Platform profile's auth and level, the organization-level refusal and
the host check, which runs only for a separate platform profile that resolves as usable (Platform auth or
unresolved, not organization-level). `[plan] Platform API kinds run as <profile>` names a separate profile
and `collectOneKind`'s `[info] collecting <kind> for <profile>` line names the profile a Platform-only kind
ran as. The dead verdicts judge only the outcomes that ran as `jamf_pro` (`ReportEngine.jamfProGroup`), so
a dead Platform credential is Partial and a dead Jamf Pro credential is `authExpired` even when Platform
kinds landed; the device scan follows that verdict, and today's summary is not written when nothing landed at
all or when Jamf Pro sources were attempted and none landed (`matrixLandedNothing`, two halves).
`DiagnosticBundleService.serverHosts` also seeds the host forms of every `ConnectionStore` member's
`jamfProURL`. `DiagnosticBundleService.scopeIDs(profile:)` seeds the environment and tenant IDs of every login the environment names (`EnvironmentProfiles.connectedProfiles`, the Platform-only reports run as the `profiles.platform` login and jamf-cli echoes its ID in errors) and of the `Connection` members sharing a credential with them; config.yaml is peer-writable, so reading it there only adds redaction. `LogRedactor.profileNameForms` seeds those login names as the other-workspace rule does (4 characters or more, never a `commonLogWords` word), so a peer's `profiles.platform: "partial"` cannot mask `[partial]` in every shared copy; the workspace's own name keeps the bundle's rule.

**Platform audit checks (unreleased).** `pro audit` runs its `platform` checks only as a Platform API login, and an OAuth2 login answers `--checks platform` with exit 0, nothing on stdout and "All checks passed". `audit-platform` (`ReportEngine.platformAuditKind`, refresh tier, in `platformOnlyKinds`) is `pro audit --checks platform` as `profiles.platform`, collected only when the Platform kinds run as another profile than the workspace's (`PlatformRoute.runsSeparately`; the planner's `platformRunsSeparately`, `CollectSkipReason.platformChecksInAudit` otherwise, and the same rule in `expectedKinds` and `CollectSourcesPlan`): a Platform API workspace's own `audit` already holds them. `CLIBridge.audit` with no category (Health Audit, Generate, Overview, the launch sweep) runs it too, through `resolvePlatformRun`, unless `jamf_cli.collect_skip` (the pinned list) turns the source off (`[skip] audit-platform: …`, checked before the host probe), and with `collectKindTimeout`; a failure is one `[warn] Platform audit checks not saved: <exit>, <cause>` and records nothing (screen audits never write collect state). `AuditRows` is the one reader: `includesPlatform` takes the `audit-platform` snapshot only while the route runs separately and the source is not turned off, `merged` appends the rows `audit` lacks (category and name), and `drift` reads a finding as resolved only when neither kind holds it now (a merged Platform API workspace's `audit` snapshots hold the Platform rows) and as new only against an earlier snapshot of its own kind, so the first `audit-platform` one is not read as new. `AuditRows.platformSource` says where the Platform checks come from (`inAudit`, `turnedOff`, `snapshot`) and `platformFindings` maps it for `drift`: turned off, or a `snapshot` source whose file is missing or unreadable, is `platform: nil`, so their rows and the `platform`-category rows of the earlier audit are unknown, never resolved; only the unread case is said, by each reader (`AuditRows.platformNotReadNote`: a banner on the Health Audit, a row under the Audit Summary table, a note in the HTML findings); an empty `audit-platform` (`[]`) is the checks all passing. The Health Audit screen, the workbook's Audit Summary and the HTML report read through it. The screen reads its snapshots through `CLIBridge.cachedJSONSnapshots`, which applies the pickers' rules (`FileManager.isSelectableSnapshot`: no `manifest.json`, sync-conflict copy or `.partial`; newest by the filename stamp) and dates each by that stamp. `pro audit` with no findings (exit 0, empty stdout, `FailureCause.noAuditFindingsStderrMarker` on stderr) lands `[]` for both kinds (`ReportEngine.auditKinds`, `CLIBridge.auditPayload`).

**Workspace merge (unreleased, environment model P7).** The Environment card's "Merge another
workspace into this one" (Data Sources, the only entry point; no CLI or headless path) folds a
Platform API workspace into the Jamf Pro workspace for the same server. `WorkspaceMergeCandidates`
offers only that twin shape (the target's own profile is not a Platform one, the source's is) and
the merge needs `PlatformHostCheck.verdict` to be `.same`: an unknown answer refuses, unlike the
slot write, which fails open, because a merge copies one fleet's history into another's folder and
cannot be undone cleanly. A target whose `platform` slot names another profile is refused.
`WorkspaceMergePlan.make` lists both workspaces and decides every file before anything is written,
and refuses (unreadable) when either reports folder is refused, a target path has a link or a
non-file, or a config.yaml cannot be read. One rule for every copy area (snapshots, chart history,
SOFA, reports, `automation/logs` and `*_status.json`; backups copy the whole folders the target lacks, only the scheduled ones the target's prune would keep of both folders together, since copying every one would make its next scheduled backup remove its own oldest):
the target lacks the name, so copy; same name and same SHA-256, so skip; same name with other bytes,
so keep the target's and copy the source's into the archive. A copied `*_status.json` loses its open attention items (`attention`, `attention_at`), since `AttentionLog` reads the newest file's set and would replace the target's. Of the source's run logs, only those
among the newest `ScheduledRunRecorder.maxWorkspaceRunLogs` (200) of both folders together (by mtime) are copied,
since the recorder would prune the rest at the target's next run; the others stay in the moved
source folder. Snapshots are never renamed (a suffix would fail `CloudStorage.snapshotTimestamp`). A
day's summary both sides hold is the target's filled from the source's
(`DailySummary.filling(from:)`, both originals archived). State has its own rule: the side with the
newer `<kind>.last` supplies every `<kind>.*` file; when the source is newer the target's files of
that kind go to the archive, and when the target is newer the source's stay in the moved source
folder. The source's other `profiles` slots and settings are not carried over; the sheet lists the
top-level config keys that differ and the source's Protect, Security Cloud and Jamf School logins the target
lacks (`droppedConnections`), and the source folders it reads from outside its own folder (an
absolute `data_dir`, `output_dir` or `historical_csv_dir`) are copied from, not moved. Coordination
files (claim, `hosts/`, day markers, the alert ledger) stay with the source.
`WorkspaceMergeExecutor` runs inside `CLIBridge.holdingTickLock(purpose: .merge)`
(`CLIBridgeError.mergeInProgress` for a second one) and also takes the shared-workspace claim on
both workspaces (operation `merge`, renewed every `claimRenewal`, 5 minutes, while it runs), refusing before any write when
another Mac holds either. The plan is journaled whole in two files (`WorkspaceMergeJournal`):
`<target>/automation/.merge-plan.json`, written once when a merge starts, compact and read up to
`BoundedFile.snapshotLimit` (a large workspace plans thousands of steps), and `.merge-journal.json`,
the step count, the plan file's SHA-256 and the merged folder, saved after every step. Both sit in a
folder a peer can write, so a merge is this Mac's only when its own `Started` record in Application
Support (`merge-started-<target>.json`: plan SHA-256, step count, merged folder; written before the plan
file, removed when the start fails or the journal is retired) names the same plan hash: Resume starts at
the smaller of the journal's and the record's count. A file that cannot be read, or two that do not
match, read as unreadable, and a pair with no matching record reads as foreign (`.foreign`; started on
another Mac, or edited): the card offers only Start over for either, a new merge is refused
(`RunError.unreadableJournal`, `.foreignJournal`), and nothing is overwritten. Every path a plan names
must lie inside the workspaces root (`WorkspaceMergePlan.requireConfined`, checked before a step runs, a
journal is retired or Start over moves files). Steps run in order and
never re-plan: a quit or a failed step leaves the journal and the Environment card shows a Resume
banner, and a resume re-reads the journal from disk, refusing (a step error) rather than overwriting
a target state file or summary that changed after the crash. Copies use
`AtomicInstall.installExclusive` and never replace a file; a state replace and a summary fill do
replace, after archiving the target's file. A copy whose destination the target gained after
planning (a scheduled collect before Merge, or between a crash and Resume) falls back to the rule
above: the source's file goes to the archive, and a day's summary is filled; a state replace
archives a target file that appeared. A fresh merge is refused while another merge's journal is
pending (`RunError.pendingMerge`), and a refusal before the journal is written
(`RunError.notStarted`) shows as refused, like a held lock or a peer's claim, with no Resume. The
banner offers Resume and Start over, which runs under the merge hold and the target's claim and
moves both files into the merged folder this Mac recorded (a folder under `_merged` only, never the
journal's own copy; otherwise `_merged/<target>-unfinished-<stamp>`; for a foreign plan it moves just
those two files) as `merge-plan.json` and `merge-journal.json`; a finished
journal left behind is retired the same way. The target's `platform` slot is set to the source's
profile through `ProfilesConfigWriter.save(.platform, ...)`; schedules are retargeted keeping their
labels, the policy's report groups name the target, an exclusion of either workspace is dropped
unless both were excluded (the target then stays excluded; decided when the plan is made and stored in
it, so a rerun of the step leaves the same lists), `platform.compliance_benchmarks` is
copied when the target has none, and the source's pin file is removed last, after the move, so a failed
move leaves a live source with its pin. Then the source folder moves
to `<root>/_merged/<source>-<yyyyMMdd-HHmmss>/workspace/`, with everything the merge replaced or
took out of the target under `.../archive/<area>/<relative path>`; nothing is deleted, except the
source's per-Mac pin file. The journal is kept as `<merged>/merge-plan.json` and
`<merged>/merge-journal.json`. Discovery ignores `_merged` (no top-level `config.yaml`, and a
leading `_` is no canonical profile folder name). A finished merge shows a toast with the merged
folder. Config Doctor's `platform.twin` hint points to this button.

**Products and the Protect-only environment (2.12, environment model P8).** `EnvironmentProducts`
(`Models/EnvironmentProducts.swift`) is the set of products an environment holds, from
`EnvironmentProfiles` (a set slot is a product; the old keys add Platform only for a Platform-auth
workspace profile), with the device composition. `WorkspaceStore.environmentProducts` feeds the tab
rules (`TabVisibility.limited(to:)`). A workspace with `profiles: {protect: <name>}` and no MDM slot
is Protect-only (`EnvironmentProfiles.isProtectOnly`): it collects Protect alone, the environment
finalize writes its summary (`totalDevices` 0, every other figure nil, then the Protect figures), and Jamf
Pro commands refuse it (`proCommandRefusal`). `isConfirmedProtectOnly(workspace:)` (Protect-only and
`protectAllowed` for its name) is the test for anything that changes this Mac's behaviour (tabs, expected
kinds, backups, `ProfileService.isProtectOnlyWorkspace`); an unconfirmed `profiles.protect` leaves the
workspace as it was, `WorkspaceStore.environmentProducts` shows Jamf Pro, and `CollectRouter.runRefusal`
refuses it, like a Protect login that jamf-cli knows is another product, as a refused run (`[skip]`,
exit 0, no retry, health `.failing` with the reason; the two automatic collectors stand down before a Run
History record), where `collectProtectOnly` would otherwise throw after the record opened. A config.yaml
that cannot be read with a Protect login reads as Protect-only. A Protect-only workspace keeps the Trends
tab with only the Protect metrics, and shows no Jamf Pro export, Generate template or Health audit, deep
scan, EA card or command matrix (`environmentProducts.has(.jamfPro)`).
`ProfileService.connectedProfileRefusal(of:)` refuses a run for a profile that has no workspace and
that another workspace's environment names (a merged-away Platform profile, a Protect login), so a
stale schedule cannot recreate its folder; `runRefusal` applies it first, so CLI collect and backup,
`schedules add`, the scheduled run and the health reader (`scheduleRunRefusal`, every mode) share it.
`CollectRouter` refuses an unconfirmed Protect-only block before the pin checkpoint, the claim and
retention. Discovery (`droppingPairedProductProfiles`) lists a Protect-only folder that awaits a
Confirm, so a second Mac on the shared root can open it and confirm; `runnableWorkspaces` still needs
the Confirm. The redactor seeds no MDM slot name from config.yaml and drops a login name `isValid`
refuses, and `DiagnosticRedactor.redactText` masks workspace and login names last, after the
address, serial and seeded-name rules. `CollectRouter` runs the
once-a-day guard and the shared claim (`ReportEngine.environmentGate`) before any product, Jamf Pro, Jamf School
and Protect alike (a School `jamf-cli-full` run still forces its collect past the guard). `Product.displayName` is English only: HTML
reports add a "Products: Jamf Pro (Example), ..." header line with profile names, and success and
heartbeat webhook cards add a `Products` fact (product names, never profile names) in `full` detail.

**Jamf Security Cloud (2.12, environment model P12, slice 1).** An operator who ran `jamf-cli security setup` in Terminal attaches that login to a Jamf Pro or Jamf School environment: Data Sources' "Profiles not in an environment" card offers **Add to this environment** for a `.securityCloud` login (`UnassignedProfilesCard`, enabled by `EnvironmentCardState.acceptsSecurityCloud`, off in demo mode), which writes `profiles.security_cloud` through `ProfilesConfigWriter.save(.securityCloud, ...)` and confirms it in `SharedConfigPin` (`Key.securityCloudProfile`, `SharedConfigPin.securityCloudAllowed`; held unconfirmed at first sight like `profiles.platform` (D18), also in a pin that predates the key, and a later change is a Config Doctor confirm row; until Confirm the collect is skipped with one `[skip] Jamf Security Cloud not collected` line; attaching from Data Sources confirms it). The login is still never a workspace (`isNeverAWorkspace`; `ExistingCLISetupFlow.securityCloudReason` says where to add it), and the app has no in-app `security setup`. `CollectRouter` runs `ReportEngine.securityCollect` after the MDM collect under Protect's rules (after `.collected` or a collect verdict failure, never after a stand-down or `.alreadyCollected`, never in a Protect-only environment; a failure is a `[partial] … did not land` line or `securityCollectFailedMarker` and never replaces the MDM error): `-p <slot> --no-input security risk list --output json` with `collectKindTimeout`, the only Security Cloud command the app runs (never `risk override`, `device-lifecycle purge`, `stream`, `verification trigger` or any write). A login `securityCloudRefusal` knows to be another product gets one `[warn] Jamf Security Cloud not collected: …`; an unresolved or unknown one runs. The rows are reduced before they reach disk (`reducingSecurityRisk`): only `guid`, `externalId`, `riskCategory`, `status`, `connectorState`, `deploymentState`, `lastDnsTraffic` and `hardwareSpec.osType` are saved, never the user, phone number, location, device name, connector payload or app objects; a kept key holds only a string, number or boolean, and a top-level `null` reads as an empty list; an empty array lands an empty `security-risk` snapshot. `security-risk` is optional in `jamf_cli.collect_skip` (`ReportEngine.optionalKinds`), `DataFreshnessHealth.securityCloudKinds` (refresh tier), `expectedKinds` (only where the collect would run) and `CollectSourcesPlan` ("Jamf Security Cloud" group). Slice 2 (below) adds the device match and the summary fields.

### output config

`output.allow_absolute_paths` (default `false`) gates any output path outside the
workspace. It is what makes a shared team folder reachable at all:
`~/Library/CloudStorage/*` is carved out of the `~/Library` deny-list in
`WorkspacePaths.isSensitiveAbsolutePath` because that is where macOS mounts every
sync provider. The deny-list (2.9) matches case-insensitively, checks a path that does not
exist yet by resolving its deepest existing ancestor, and also refuses `/Applications` and
every dot-entry directly under home (`~/.zshrc`, `~/.netrc`, ...); `workspaceRoot: true`
(`WorkspaceRootStore`) keeps 2.8.3's rule (only `.ssh`, `.config`, `.aws`, `.gnupg`, `.kube`)
so a root stored in another dot-folder still resolves.
`output.output_dir`, `output.archive_dir` and `retention.archive_dir` also refuse `/Users/Shared`
and `~/Public`, which every local account can read (`WorkspacePaths.isWorldReadableSharedFolder`,
refused even with the opt-in); the fallback and the `[warn]` ("every account on this Mac can read
it") are as for any refused folder. A workspace root, `jamf_cli.data_dir`, a save panel and a CLI
path are not affected, so a workspace with data in one of those folders is not orphaned.
**Publish and relocate are both supported as of 2.7.0** — publish
(workspace local, `output_dir` shared) stays the narrowest option, while
relocating the whole workspace is what `WorkspaceRootStore` + `SharedWorkspace`
exist to make safe. `ConfigDoctorService.evaluateCloudStorage` reports which
layout is in effect; `docs/wiki/10-Security-and-Operational-Considerations.md`
has the operator-facing version.

```yaml
output:
  output_dir: "Generated Reports"
  timestamp_outputs: true        # append date/time to output filenames
  archive_enabled: true          # move older runs to archive_dir
  archive_dir: ""                # defaults to "archive" next to output file
  keep_latest_runs: 10           # how many timestamped runs to keep in output_dir
  file_prefix: "jamf"            # starts every generated report's name (2.12)
```

`output.file_prefix` (2.12, default `jamf`, Config › Output) names every generated report:
`<prefix>_report_`, `<prefix>_school_report_`, `<prefix>_inventory_` (`ExportNaming.reportKind`;
engine and CLI writers pass `ReportConfig.filePrefix`, screens `ExportNaming.filePrefix(profile:)`).
`ExportNaming.validFilePrefix` allows 1-24 ASCII letters, digits or hyphens; anything else reads
as `jamf` and Config Doctor warns. `ExportNaming.reportNameParts` is the one reader of a report
name: any prefix and the pre-2.12 names with none (`report_`, `school-report_`, `inventory_`), so
Reports lists them and `archiveOldRuns` rotates runs of a profile whatever prefix wrote them.

Paths are read ONE way (2.9). `WorkspacePaths` reads `output.output_dir`,
`output.archive_dir`, `jamf_cli.data_dir`, `charts.historical_csv_dir` and
`output.allow_absolute_paths` through `ConfigLoader.rawMapping`, so a value has the type the
decoder gives it (a path is a string; a folder setting holding a number, `true` or a quoted
`null` uses the default folder) and a repeated key reads as its last value.
`allow_absolute_paths` opts in for `true`, `yes`, `on` or `1` (any case, quoted or not;
`WorkspacePaths.optIn`), and Config Doctor suggests writing `true`; any other value reads as
false and is warned. Reports (workbook, HTML, PDF, CSV) are written to
`WorkspacePaths.reportsDir(for:onLine:)`: `output_dir` with `~` expanded, an absolute folder
outside the workspace only with the opt-in, system and credentials folders never; a refused
folder falls back to `Generated Reports` in the workspace with one `[warn]` line naming it
and why (`refusal(of:)`); that fallback goes through `confinedFolder`, so a link planted at its
name is refused too (one `[warn]`, `reportsDir` returns nil and nothing is written there), as is a
link at the default `archive` folder below `output_dir` (`archiveDir` throws
`symlinkedSubfolder`). `retention.archive_dir` follows the same rule through
`SnapshotRetentionService.typedArchiveRoot` (falls back to `_archive`); a relative `../`
path that leaves the workspace is refused. The Reports screen follows the same folder: the
library lists what is in `WorkspacePaths.readableReportsDir` (`reportsDir` with symlinks
resolved; a `Generated Reports` fallback that is a symlink lists nothing)
and its archive, dropping any file that resolves outside the workspace and that folder; the
header, its Reveal in Finder button, the PDF and CSV save panels and the Generate sheet's
"Output folder" name it, and `SystemActions` opens it for the profile (see its row). An
`archive_dir` set outside both is not listed (open finding). `keep_latest_runs` below 1 is
read as 1. `ReportEngine.archiveOldRuns` counts workbooks as runs; a workbook that moves takes
its companion HTML (the same name with `.html`, from `html.with_workbook`) and the sidecars of
both with it. An HTML with no workbook of that name is never moved.

**CSV folder (2.12).** `output.csv_folder` (default false; `OutputConfig.writesCSVFolder`, a value that is not a boolean reads as off and Config Doctor names it through `fileReadBooleanRows`), the Generate sheet's **CSV folder** format (`GenerateOutputType.csvFolder`) and `jamf-reports generate --csv-folder` write one CSV per workbook tab into `<workbook name>_csv` beside the workbook (`ReportEngine.csvFolderURL`), from `ReportEngine.generate` and `schoolGenerate` through `ReportEngine.writeCSVFolder(of:...)`, so a scheduled `jamf-cli-only`/`jamf-cli-full` run follows the key. There is no second renderer: `Workbook.writeCSVFolder` serializes the cells the tabs' writers put on the `Workbook` (`Worksheet.csvText`), after `sheets.only/skip/order` have arranged them, so every tab family (Jamf Pro, EA, Charts excluded as it holds only images, School) is covered by the one step. Cell text was guarded once when written (`CellValue.safe` calls `StaleDeviceService.formulaGuarded`: `=`, `+`, `-`, `@`, tab or CR get a tab prefix, except a whole plain negative number such as `-5` (`isPlainNegativeNumber`), the one guard `csvField` uses too) and the CSV applies only `StaleDeviceService.csvQuoted`; a percentage-format cell reads `83.3%`. Files are named `ProfileName.pathComponent(tab name).csv` (two tabs the volume reads as one name, `ProfileName.folderKey`, get `_2`, `_3`) and staged in a hidden sibling `.<name>.tmp-<uuid>` that `AtomicInstall.install` (`renamex_np` swap, or exclusive rename when nothing is there; renamed aside where the volume has no swap) puts in place whole, replacing a link at the final name instead of writing through it and removing what it swapped out after an `lstat`; `Workbook.write` installs the workbook the same way. So do the other small-file writers, through `AtomicInstall.write` (an exclusive `O_EXCL|O_NOFOLLOW` sibling, the mode set or the replaced file's kept, then `install`): `ScheduledRunRecorder.replaceStatusFile` (0600), `StateFileStore` (0600, its folder 0700), `AutomationStateFile` (0600), the daily summary, the shared-workspace claim and host files, the retention and School backfill markers, the backup host stamp, the device cache's `.meta` sidecar and an `html.history_file` inside the workspace (all 0600; new folders are created owner-only through `WorkspacePaths.createFolder`, 0700 inside the workspace and the default outside it, as for a shared `output_dir` or `retention.archive_dir`; the permission sweep tightens existing ones, and a finished merge tightens `_merged`, which no workspace's sweep reaches), `SnapshotManifest` (0600), the SOFA cache and `ConfigService.replace` (which still refuses a link at config.yaml first). `JamfCLIInstaller.replaceDirectBinary` keeps `replaceItemAt`: its target is the person's own jamf-cli on their PATH, not workspace data, and it `lstat`s the target and refuses a link there ("jamf-cli at <path> is a link; update the file it points to") and removes its staged copy if the replace fails. A `[skip]` sheet line is `SheetRegistry.skipLine` for both the Jamf Pro and Jamf School loops (`SheetSkippable` requires `skipReason`, no default), and the School loop logs it to the run log. Every workbook and CSV folder write first removes staging leftovers older than 24 hours (by status-change time) from its folder (`AtomicInstall.removeStaleStaging`: only hidden `.<name>.xlsx.tmp-<uuid>`, `.<name>.manifest.json.tmp-<uuid>` and `.<name>.tsr.tmp-<uuid>` regular files and `.<name>_csv.tmp-<uuid>` real folders, at most 500 entries read, `lstat`-checked, never a link or another tool's `.tmp-` file). `AtomicInstall.stagedURL` is the one staging name every stager builds and `removeStaleStaging(scope:)` reads back; `AtomicInstall.write` runs the same sweep over its own folder with the `.workspace` scope (any staged regular file, so a crashed `.json`, `.last` or config write is cleaned), while the report writers keep the narrower `.reports` scope; `write` sweeps a folder once per process, and keeps only the permission bits `0o777` of a file it replaces. The workbook is built in memory and written once with an exclusive create, and each CSV is created through the staging folder's descriptor (`openat`, `O_EXCL|O_NOFOLLOW`). Each CSV carries its tab's title rows as the workbook has them, has no UTF-8 BOM (as the existing CSV exports), and the folder has no `.sha256` sidecar of its own; the run manifest lists each CSV. A folder is told by its `_csv` name suffix (`ReportEngine.isCSVFolderName`), never an extension, so a profile such as `acme.example.com` works. A failure is one `[warn] CSV folder not written: …` line (never `[partial]`), as for the companion HTML. `archiveOldRuns` moves the folder with its workbook; a `_csv` folder with no workbook of the same name is never moved. The Reports list shows the folder as one row (`ReportLibrary.isCSVFolder`: a real folder, not a link, kind "CSV folder"), not its files, with no size when it holds more than `ReportLibrary.maxFolderEntriesRead` (500) entries. A scheduled run's status JSON records it as `csv_folder_path` (`ReportEngine.generateReport`/`schoolGenerateReport` return it as `GeneratedReport.csvFolder`). The Generate sheet's "What will be written" adds the folder when `output.csv_folder` is on. Not covered: the HTML, PDF, period and fleet reports, and the standalone CSV exports.

**Run manifest and timestamp (2.12).** Once a generate run's files are on disk, `ReportEngine.sealRun` (`ReportEngine+RunManifest.swift`) writes `<stem>.manifest.json` named after the workbook, else the run's first file (`RunManifest.manifestURL(for:)`). `CLIBridge.generateAll` seals once after its last format over everything the run wrote, gathered in a `RunArtifacts` (the workbook, its companion HTML and CSV folder, and the HTML, PDF and inventory CSV formats; a folder chosen on the Generate sheet now takes the CSV too, so the run's files share one folder); every step called on its own seals what it wrote through `RunArtifacts.record`: `CLIBridge.generate` and `schoolGenerate` (Overview, onboarding, collect-then-generate) after the companion HTML, and `generateHTML`, `generatePDF` and `exportInventoryCSV` (the Reports screen's PDF and CSV save-panel exports) over their one file; `scheduledRunSingle` and the CLI's `generate` and `html` call `sealRun` themselves. A folder chosen on the Generate sheet takes the School workbook too (`schoolGenerate(outputDir:)`). The manifest (`RunManifest`: `format` `jamf-reports-run-manifest`, `version` 1, `generated_at`, `generator`, `artifacts` of `{name, size, sha256}`, names relative to the folder, a CSV folder's files as `<folder>/<file>`) hashes each file through `BoundedFile.fingerprint(_:inside:)` (the one hash reader, the folder as the root, so a link anywhere below it is refused and no manifest is written); a CSV folder is listed through `RunManifest.entries(of:)` (`FileManager.snapshotFolderEntries`, a linked folder refused, at most 500 entries) with one dot-file rule for `build` and `verify`: only Finder's `.DS_Store` is ignored, any other dot-file is listed. The manifest is staged hidden and installed through `AtomicInstall`. With `output.timestamp_authority` set to an https URL (`OutputConfig.timestampAuthorityURL`; anything else is off, and Config Doctor names a non-https value by host and a non-text one) and confirmed on this Mac for the exact value the run loaded (`SharedConfigPin.timestampAuthorityAllowed(_:profile:)`), `TimestampAuthority.stamp` POSTs an RFC 3161 TimeStampReq (`TimestampToken.request`: version 1, the manifest's SHA-256, a random 64-bit nonce, certReq). What leaves the Mac: that request body, the fixed headers in `TimestampAuthority.headers` (`Content-Type`, `Accept`, `User-Agent: JamfReports`, `Accept-Language: *`, replacing CFNetwork's build and language defaults) and the ones CFNetwork adds (Host, Accept-Encoding, Content-Length, Connection), over TLS to that host. 15 s for the whole exchange, a redirect followed only to https on the same host and port, the reply read up to `RunManifest.maxReplyBytes` (1 MB). A reply is saved as `<stem>.tsr` (the full TimeStampResp, as `openssl ts` reads it) only when it is granted, its TSTInfo imprint is the manifest's SHA-256, its nonce is the one sent and its CMS signature verifies (`TimestampToken.inspect`, `CMSDecoder`; Security.framework reports an embedded TSTInfo as needing detached content, so the signature is checked over the content the token carries). When no new `.tsr` is saved, one an earlier run of the same name left is removed, so a fixed-name run (`timestamp_outputs: false`) never leaves a reply beside a manifest it does not sign. Any failure is one `[warn] run manifest not written: …` or `[warn] report timestamp not saved: <step>: <reason>` line naming the host, never the URL (it can carry a token), never `[partial]`; the run's result stands. `jamf-reports verify <manifest>` recomputes every artifact (OK, CHANGED, MISSING, UNREADABLE; a name with `..`, a leading `/` or an empty component is refused), fails a manifest that lists no artifacts, reports anything in a listed folder that the manifest does not name as EXTRA (each file, an empty subfolder as `<name>/`, links not followed, 500 entries at most), and so is a top-level `<stem>.*` or `<stem>_csv` entry it does not list (`RunManifest.runExtras`; the manifest, its `.tsr` and a listed file's `.sha256`/`.manifest.txt` sidecar excepted), shows every field a manifest or token carries through `ConfigSchema.fullDisplayText`, and, with the `.tsr` beside it, checks that its imprint is the manifest's own SHA-256 and its signature verifies, then prints the authority's signing time (TSTInfo `genTime`), the signer certificate's SHA-256 fingerprint (to compare with the one the authority publishes: the subject text of a self-signed certificate can say anything) and whether the chain validates under this Mac's trust at that time (`kSecPolicyAppleTimeStamping`), always followed by `RunManifest.sealScopeNote` (the token shows the manifest existed by that time, never who wrote it), and a `Warning:` line when `genTime` is more than `RunManifest.maxSealGap` (300 s) from the manifest's `generated_at` (exit code unchanged); a self-signed authority such as FreeTSA prints "not trusted" and still passes. With no `.tsr`, or an untrusted chain, one more line (`RunManifest.untimestampedNote`, `untrustedChainNote`) says the match holds only if the manifest, and the signer fingerprint, come from a source the reader trusts; exit codes are unchanged. Every name and field `verify` prints, the manifest's own file name included, goes through `fullDisplayText`; the CLI's tty escape runs as well. Exit 1 when an artifact differs, an extra file is present or the timestamp does not hold; with `--signer-sha256 <hex>` (`RunManifest.normalizedSignerSHA256`: 64 hex digits, colons and spaces dropped) also when there is no `.tsr`, the token carries no signer certificate, or its SHA-256 is another, and a matching signer prints an `OK` line in place of the untrusted-chain note. School workbooks rotate through the same `archiveOldRuns` (`rotateRuns`). `archiveOldRuns` moves, with an old workbook, the top-level entries its manifest lists that this app's formats write (`RunManifest.listedFiles`: an `.html`, `.pdf` or `.csv` regular file or a real `_csv` folder, `lstat`, no hidden name, never another workbook), and never replaces an archive entry for one of them (`moveToArchive(replacing: false)`: one `[warn]`, both left in place), since the manifest is peer-writable; then the manifest and `.tsr` only when every file of the run moved, else one `[warn] Run manifest … left in the report folder` line; manifests and replies are never counted as runs. Retention never takes them (`SnapshotRetentionService.isSnapshotFile` needs a snapshot stamp); the Reports list does not show them (`ReportLibrary` lists `xlsx`, `html`, `pdf` and `csv`). The address is treated as a credential like `notify.url`: the From config.yaml tab shows `(set)`, a config.yaml backup copy replaces it with `timestamp_authority: ""` and a comment naming the host (`ConfigService.scrubbedForBackup`), the diagnostic bundle's redactor masks it, and its host joins the hosts every shared log and bundle masks (`DiagnosticBundleService.serverHosts`, which config.yaml can only add to, and only a dotted host or a bracketed IPv6 literal, `seedableHostForms`; `seedServerHosts` drops any seed that is a `LogRedactor.commonLogWords` word, so no host can mask `[partial]`). FreeTSA (`https://freetsa.org/tsr`) is a free test service, not a qualified authority. LibreSSL 3.3.6 on macOS 15.7.7 and 27 accepts `-sha256` in `openssl ts -query` (not in its usage text) and `openssl ts -verify -data <manifest> -in <stem>.tsr -CAfile <authority CA>` verifies the reply. Not covered: the chart PNGs (not moved by rotation either) and the period and fleet reports. The test fixture is FreeTSA's real reply, captured once (`Tests/JamfReportsTests/Fixtures/timestamp`, see its README).

### shared_workspace config (2.7.0 — multi-machine coordination)

```yaml
shared_workspace:
  enabled: true                   # omit for auto (on when the workspace is synced)
  claim_ttl_minutes: 45           # clamped 5–720
  min_collect_interval_hours: 12  # 0 disables the freshness check
```

Lives in the workspace's `config.yaml` **because every machine sharing the folder
must agree on it**. The workspace root itself does not — that is per-machine, in
preferences, via `WorkspaceRootStore`. `enabled` is tri-state: absent means decide
from the storage (`CloudStorage.isSharedStorage`), explicit values force it either way (a share the provider
detection misses, or a local folder that merely sits under a synced path).
Consumed by `ReportEngine.coordinationGate` — one decision covering freshness
AND the claim. A config.yaml that does not decode still coordinates when its raw `enabled` is true (`SharedConfigPin.current`), else by the storage; a raw false is not honoured there. Since 2.12 (environment model P8) the once-per-day guard and that gate run in
`CollectRouter` (`ReportEngine.environmentGate`, after the pin checkpoint and before any product),
not inside `collect`, so a stand-down or the guard stops Jamf Pro, Jamf School and Jamf Protect
alike; "should I collect" still sits ahead of "can I collect", so a peer mid-collect is a reason to
stand down whether or not this Mac has the binary. It returns `.standDown(reason)` or
`.proceed(state, notes:)`; the router takes `.stop(disposition)` or `.proceed(holdsClaim:)` from
`environmentGate` and releases the claim when the run returns or throws, renewing it until then every `SharedWorkspace.claimRenewal` (5 minutes, at most half the TTL; `SharedWorkspace.ClaimHold`, whose `end()` stops the renewal before the release, so none lands after it; a renewal touches only this Mac's own claim and stops, with one log line, on finding another Mac's or none; the scheduled generate holds its claim the same way), as the merge renews its own. `holdsClaim` is false for
a forced run proceeding alongside a live peer, which is what stops that run releasing someone
else's lease. The router also stamps this Mac's activity (`SharedWorkspace.recordActivity`) after
a run on shared storage. `CollectRouter.run(gate:)` is the test seam.
Also consumed by the Config Doctor's cloud family, and by `HeadlessRun.swift`'s
scheduled generate (`operation: "generate", checkFreshness: false` — "has someone collected recently" governs collecting, not rendering).

Because every Mac writes this config.yaml, each Mac pins the folder, retention, Protect-profile and webhook values it was set up with (`SharedConfigPin`) and ignores a later change, from a peer or a hand edit on this Mac, in every context (screens, Generate, exports, scheduled runs, the CLI) until its operator confirms that key in Config Doctor; an absolute folder or `retention.mode: delete` already in the file at first sight stays unconfirmed until then, and a peer's `shared_workspace.enabled: false` does not switch pinning off.

`collect` takes a `locateJamfCLI` seam so the whole collect body is reachable
in tests; a stub must NOT be named `jamf-cli`, since `CLIBridge.codesignGate`
keys on exactly that filename. `DailySummary.collectedByHost` records which
machine produced a day's data, written only when the data folder is shared storage
(`CloudStorage.isSharedStorage`, `ReportEngine.collectingHostLabel`).

**Platform-only kinds (2.7.0).** `ReportEngine.platformOnlyKinds` —
`compliance-devices`, `compliance-rules`, `ddm-status`, `blueprint-status` — are
served only by the Jamf Platform API. `collect` resolves the profile's auth
method once per run (`ProfileAuthMethod.resolve`) and skips them when
`ReportEngine.nonPlatformAuthMethod` returns a method, logging
`[skip] <kind>: requires a Platform API profile (auth-method is <method>)`.
Nothing is recorded for a skipped kind: a command the profile's API cannot serve
is not a failure, so it must not advance a failure counter, reach
`degradedKinds`/`[partial]`, or count toward the outage guard. The rule fails
toward collecting — an unknown auth method (no jamf-cli, probe failed, profile
absent from its config) skips nothing, because "we could not ask" must never be
read as "not platform". A tenant-level Platform API profile (`tenant-id` set and no
`environment-id` in `jamf-cli config list`) also skips
`ReportEngine.environmentLevelKinds` (`compliance-rules`, `compliance-devices`,
`blueprint-status`), logging `[skip] <kind>: needs a platform environment integration`,
because Jamf Account does not offer those permissions at that level. `ddm-status` is
still collected: the gateway still answered tenant requests to DDM reporting on
2026-09-04.

**Compliance Benchmarks (2.8.1).** `pro report compliance-rules` and `compliance-devices` take a
benchmark title. `ReportEngine+ComplianceBenchmarks` lists benchmarks once per run
(`pro compliance-benchmarks list`), narrows them to `platform.compliance_benchmarks` when set
(empty collects every benchmark on the tenant; configured titles are trimmed and deduplicated,
and jamf-cli matches them exactly; a title two benchmarks share is skipped), runs both reports per
title and saves one snapshot per kind whose rows carry `benchmark`. The workbook's Compliance Rules sheet ends with a Rule ID column (`ruleId`, 2.11; Pass Rate stays text, since a reader set up on one layout breaks when a column's type or place changes), and the Overview's Top failing rules shows the rule title, the ID only for a row with none. A tenant with no benchmarks
lands empty snapshots. A failed listing fails both kinds with its exit code. Configured titles of
which none can be collected fail both kinds with the permanent `.noConfiguredBenchmark` cause,
whose hint lists the tenant's titles, and save nothing, so the last snapshot stays the newest.

**Failure causes (2.8.1).** `recordUnlandedAttempt` classifies a jamf-cli attempt that exits
non-zero or returns no data with `FailureCause.classify` (the JSON envelope on stdout, or what
`StderrSignalWatcher` saw on stderr for commands that exit 0 without data: a
`permission denied (HTTP 403)` line is a missing permission, `ddm-status`'s
`No DDM declaration data found.` is `.noDeclarationData`, which cannot tell an environment with
no declarations from refused device reports, and `update-status`'s 503 naming the Managed
Software Update Plans toggle is `.softwareUpdatePlansOff`), stores it in
`state/<kind>.cause.json` (removed on landing, outside the manifest), and appends
` — cause: … — hint: …` (each part only when known) to the Run History warning line.
`blueprint-status`'s `No blueprints found.` with exit 0 lands an empty snapshot instead,
because a failed listing exits non-zero. A
`patch-device-failures` document with a `fetch_error` records `FailureCause.fetchError` (a 403
is a missing permission). `isCollectDead` asks whether any kind landed, not whether any
exited 0.

**Collect timeouts (2.10).** Every jamf-cli call `collect` makes has a limit, so a call
that accepts a request and never answers cannot hold the tick lock until its 6-hour give-up:
`ReportEngine.collectKindTimeout` (60 minutes; Pro kinds through `invokeWithRetry`, the
dashboard, each benchmark title, and the School and Protect loops), `deviceCallTimeout` and
`patchDefinitionTimeout` (180 s), `authProbeTimeout` (60 s). `collect(kindTimeout:)` is the test
seam. A stopped call returns `CLIBridge.exitCodeTimedOut` and lands as an ordinary failed attempt
(see the exit-code table); `ReportEngine.exitText` words it "timed out" in the Run History line,
`FailureCause.label` and `explainExit` say the same, and it is outside `retryableExitCodes`. Each
kind's duration is logged as `[info] <kind> took Ns`, so the limit can be judged against real
runs. The auth confirmation probe returns `AuthProbeResult` (`alive`, `rejected`, `unconfirmed`;
a Bool literal reads as the first two): a probe that timed out is `unconfirmed`, which logs a
`[warn]` and is not auth-dead, so it never throws `authExpired`. In the device scan,
`ReportEngine.deviceTimeoutStopThreshold` (3) consecutive timed-out calls of one call type stop
that call type for the run (`[warn] stopped <kind>: 3 calls in a row timed out after 180 s`) and
record the kind failed with exit -2 like the exit 5/6/8 stops (the `[partial]` line reads
"stopped after repeated timeouts"); any other result resets the count, and -2 stays retryable.
The patch-definition walk (`patch-release-dates`) stops the same way. `DeviceCallLimits`
(timeout, threshold) is the test seam, passed through `collect(deviceLimits:)` and
`collect(patchDefinitionLimits:)`. `StateFileStore` keeps the number of consecutive timeouts per
kind in `<kind>.timeouts` beside the `.fail` file (an older build reads only the two- and
three-field `.fail` forms, so the count is not in it; a missing file reads as 0), and
self-remediation and the tick's same-day retry (`lastFailureRepeatsOnRetry(countingRepeatedTimeouts:)`)
leave a kind alone after `WorkspaceStore.repeatedTimeoutsBeforeBackoff` (2) in a row; Collect now
and the next day's run still try it. jamf-cli's own give-up on a server that never answers
(exit 1, message containing `FailureCause.serverTimeoutMarker`, "the server did not answer in
time") counts toward that streak (`FailureCause.serverTimedOut`, `isTimeout`) and is not retried
inside the run (`invokeWithRetry`): jamf-cli already waited out its limit at every page size.
Its cause carries the app's hint (`FailureCause.serverTimeoutHint`), not jamf-cli's, which names
`--page-size`, `--section` or `--filter`, flags the app chooses (jamf-cli #476).
The planner holds the same streak: `StateFileStore.timeoutHoldUntil(report:)` is 20 hours
(`timeoutHold`, under a daily schedule's cycle since the failure is stamped with its run's start)
after the last failure once two in a row timed out, and `planCollect` and
`planSchoolCollect` (`timeoutHold:`) skip the kind until then with
`CollectSkipReason.repeatedTimeouts` unless `force`, because the due check reads the last
success only and a kind that never landed is otherwise due in every collect of its tier.
**Slow sources last (2.12).** `collectOneKind` and the School loop record each attempt's
seconds in `<kind>.took` (`StateFileStore.recordDuration`, `lastDuration(for:)`; best effort,
outside the manifest). `ReportEngine.slowLast` moves the planned sources whose last attempt took
over `slowSourceThreshold` (120 s) to the end, shortest first; everything else keeps the matrix
order, and `slowLastLine` logs `[plan] running last (slow on their last run): …`.
**Refused for size (2.12).** `BoundedFile.readLogged` records a snapshot over its limit as a
`SizeRefusal` (kind, MB, limit; `allSizeRefusals`, reset by `resetSizeRefusals` at the start of
`generate` and `generateHTML`). `CoreDashboardError`/`SchoolDashboardError.noCachedData` word the
skip line from it ("the ea-results snapshot is 402 MB, over the 256 MB this Mac reads; left
out"), `ReportEngine.reportSizeRefusals` logs one `[warn]` per kind and raises
`AttentionCode.snapshotTooLarge` (cleared by a workbook run with none), and the HTML appendix
lists it under "Not included". The per-device scan kinds are inventory kinds (256 MB).
**Early summary (2.12).** Before the first slow source and before a due device scan, `collect`
writes today's summary once (`writeEarlySummary`), only when every source attempted so far
landed, so the dead-run verdicts at the end still decide a run with a failure; the end of the
run rebuilds it (`freshSummaryIsBetter`). Config Doctor's `retention.data_folder_size` (probe
runs only) suggests retention when the data folder passes `dataFolderSuggestionBytes` (20 GB)
with retention off.
**Stopping between sources (2.12).** `ReportEngine.runStop` (task-local, set through
`stoppingBetweenSources(profile:)` by `scheduledRunSingle` and by the app's automatic collects:
`recordingAutomaticCollect` for self-repair and catch-up, `runBackgroundRefresh`; the budget is
per workspace, so a multi-profile schedule gets one each) is asked before each source of the Jamf Pro, School, Protect and Security
Cloud loops, before the device scans and before the after-matrix sources (`stopsRun`).
`RunStop.evaluate` answers `.manualRefresh` while `ManualRefreshRequest.pending()` is not `.none` (a per-Mac
file in Application Support the app posts, 35-minute lifetime) and `.budgetUsed` once the run has
held the lock for `jamf_cli.run_budget_minutes` (default 45, clamped 10-240;
`scan_budget_minutes`, default 30, is decoded for the scan passes). A stop logs
`ReportEngine.stoppedEarlyMarker` with what is left, records nothing for those sources, is never
`[partial]` (a summary it could not write yet is `[info] summary not written yet:`), and `CollectHonestyWatcher` reads the marker as `retryCouldHelp` (Run History and the GUI).
**Split collect (2.13, spec `2026-11-25-split-collect-design.md`).** The tick reads the stop as
values, not log text: a scheduled run binds `ReportEngine.runProgress` (`RunProgress`: planned
names from `collectPlanLines`, left names and the `RunStop` from `stopsRun`), and `runSchedule`
puts `SplitCollect.continuableStop` (a budget stop, or `manualRefresh(sameWorkspaceFull: false)`;
never a Protect-only environment or a non-collect mode), `planned`, `left` and
`failureRetryCouldHelp` (`retryCouldHelp(countingStop: false)`) on the outcome
(`ProfileOutcome` keys `stop`, `planned`, `left`, `failure_retry_could_help`). `TickLoop.runDue`
records a per-Mac `TickState.splitDay[label]` (`SplitDay`: the start's local day, per profile,
`""` for single-profile, planned and left names, and `failed`); a stop with no failure counts no
retry and stamps no success. `TickScheduler.due` adds one `.continuation` when nothing else is due
(an open split day today, and no `failed` or the retry backoffs spent), a Run now marker on an
open split day runs as `.continuation`, and `retryIsDue` is false for a clean open split day, so
a continuation is never turned into a retry. A continuation stamps `lastStarted` only, runs with
`isSameDayRetry`, unforced (Jamf School's `jamf-cli-full` included) and only for the split day's
profiles; a profile the run no longer answers for (`considered`) leaves the split day, and a
continuation whose profiles are all gone runs nothing (never `profilesToRun`'s run-everything
fallback). `failed` is the label's verdict over every stored outcome. One run's phases (Jamf Pro,
Protect, Security Cloud, the scan) add their leftovers to `left`. A run that stops at its budget
(`stoppedAtBudget`) posts no success card (`SplitCollect.postsDaySignals`), so a split day posts one, at the run
that finishes it, and none when its later part never runs; metric alerts still go out (the ledger sends each rule once a day); a continuation that stops again also skips its report (`continuesLater`), while the
day's first part keeps its own. A fire or catch-up clears the label's split day; nothing continues
past midnight. A run with the scan tier collects `school-devices` regardless of its cadence while the School
scan is due (`planSchoolCollect`), so a continuation hands the scan its input.
`ManualRefreshRequest` names its workspace and `full`; an older one-line file reads as a full
refresh of the run's own workspace. The schedule pill reads In progress while a clean split day
is open (`WorkspaceStore.withLastRuns`, from `RunHistoryService.newestFinishedRuns`, filled by
`refreshAutomationHealth`), and `SplitCollectCard` (Automation and Schedules) shows N of M and
Continue now. `ScheduledRunRecorder` keeps 50 logs per label and 200 per workspace. `WorkspaceStore.manualCollectMayStart` (the
three GUI collect paths) posts the request when a scheduled run in another process holds the
lock or an automatic collect runs in this app (`automaticCollectsRunning`), waits up to `manualRefreshWait` (30 minutes; 0 under XCTest) polling the lock, then
collects; `manualCollectMustWait` still refuses for an in-process collect or a jamf-cli update.
**Add-on products (2.12).** `planAddOn` plans `protectCommandMatrix` and `security-risk`: unforced
(`ReportEngine.addOnCollectForced` false, set by `CollectRouter.run` from `force`) a source waits
the refresh cadence, but only within the local day it last landed (the daily summary takes these
figures from the run that landed them), and the timeout hold; a Protect-only environment always collects everything.
**Patch titles one at a time (2.12).** When `pro report patch-status` ends in a timeout (the
app's limit, or `FailureCause.serverTimedOut`), `collectPatchStatusByTitle`
(`ReportEngine+PatchByTitle.swift`) runs in the same collect: `pro classic-patch-titles list` for
the ids (the same ids the report uses), then `pro patch-software-title-configurations
patch-summary <id>` for each, 4 at a time under `patchDefinitionLimits`, stopping after three
timeouts in a row (the app's limit or jamf-cli's own "did not answer in time", through
`FailureCause.exitCountingServerTimeout`, which the device scan and the release-date walk use
too), on exit 3, 5, 6 or 8, or when `runStop` answers (then nothing is recorded and the run
logs the stop marker). A walk that fails after the report's own timeout records nothing more,
so the report's timeout streak and hold stand, unless the walk timed out too (the title list or
three titles in a row): that is a second timeout in the run, so the hold starts at once. A streak
of `StateFileStore.chronicTimeouts` (4) holds for `chronicTimeoutHold` (7 days) instead of 20 hours. `patchStatusRow` builds the report's row
(`compliance_pct` rounded as jamf-cli rounds it, `N/A` with no devices). The snapshot is saved
only when every title answered; otherwise the kind records a failure and nothing is written. A
walk that lands after the report timed out writes `state/patch-status.by-title` (a walk inside
the period does not renew it), and for `patchByTitlePeriod` (7 days,
`StateFileStore.patchByTitleUntil`) `collect` skips the report and goes straight to titles, forced
or not; the report landing again clears it. While it is in effect `timeoutHoldUntil` holds
`patch-device-failures`, which has no per-title form.
Kinds that start with the same request share one streak and one hold
(`StateFileStore.sharedRequestKinds`: `patch-status` and `patch-device-failures`, both the
patch-title list), and `collectSkipKinds` adds `patch-device-failures` when `patch-status` is listed.
`patch-release-dates` walks the `patch-status` snapshot and records nothing without one, so
`evaluateFreshness` leaves it out until `patch-status` has landed, and `collectSkipKinds` adds it
whenever `patch-status` is listed.
`runAndCapture` and `run` also stop waiting for pipe EOF (one routine, `ProcessCompletion.processExited`)
`CLIBridge.eofGraceAfterExit` (3 s) after a normal exit, so a process the child left running
cannot hold the call; it returns what was read.

**Other jamf-cli calls (2.10).** Three more calls that can run under the tick lock have
limits: the `pro auth token` probe in `CLIBridge.authGuard` (`CLIBridge.tokenProbeTimeout`, 60 s;
`probeToken` tells a timeout from a rejection, and a timeout logs one `[warn]` and lets the command
run, as `collect` does for `AuthProbeResult.unconfirmed`, never the re-authenticate error),
`CLIBridge.backup` (`backupTimeout`, 2 hours; `CLIBridge.run` takes the same `timeout:` as
`runAndCapture`; a timeout logs one `[error]` naming the limit, removes the staging folder like any
failed exit, and returns -2, which `backupOutputIsPrunable` refuses), and `DefaultCLIExecutor`
(`defaultTimeout`, 60 s, `execute(_:timeout:)` per call; a timeout throws
`CLIExecutorError.nonZeroExit(code: -2, ...)` naming the limit). Left unbounded by decision: the
group-hygiene run from its screen, backup diff (local only), the multi-profile command,
onboarding Validate and the two semaphore waits. The Health Audit's `pro audit` and its Platform
checks (`CLIBridge.audit`) take `collectKindTimeout`, since the launch sweep runs them unattended.

**Jamf Protect in backups (2.11).** A Jamf Pro workspace with `protect.enabled` and a
`protect.profile` backs up Protect with every `CLIBridge.backup` (the Backups screen, the
`backup` command and the scheduled `backup` mode): after `pro backup` (2.11: whether it succeeds, exit 0 or 7, or fails; a failed Pro part's files are removed first) and before the staging folder is renamed, `backupProtect` runs `-p <protect profile> --no-input
protect backup --output <staging>/protect` (`ProtectBackup.arguments`; the file format is
jamf-cli's default), so one backup folder holds both products. When the Pro part failed and Protect left objects, the folder is kept with `products.pro` failed, stamped with this Mac's host ID, and the run still fails with Pro's exit; `pro diff` refuses it (`CLIBridgeError.backupWithoutPro`), and the Backups screen marks it (`BackupRecord.proFailed`: a list line, a banner for the latest, no Diff); otherwise staging is removed as before. It has its own limit
(`ProtectBackup.timeout`, equal to `backupTimeout`; `backup(protectTimeout:)`), run through the
same timed `run`. **Jamf School (2.12):** a School workspace with a Protect profile
(`EnvironmentProfiles.isSchoolWithProtect`, `protect != nil`; the predicate `backupRefusal`,
`backupProfile`, the scheduled `backup` guard, `plan` and `syncedStorageChoice` share) backs up
Protect alone: `backupProfile` returns nil, `pro backup` never runs and `products.pro` is
skipped with the fixed `BackupProductResult.noJamfProReason` (`isNoJamfPro`), not Partial, with no
Jamf Pro synced-storage choice. A failed Protect part's exit is the run's, and a partial one
that exits non-zero reads as exit 7, so the kept folder is stamped and pruned; a skipped Protect part writes no folder and logs a `[partial]` line
(`CLIBridge.nothingKeptLine`). Retention counts such a backup like any other (a
`noJamfProReason` record is not `proMissing`), the Backups tab shows for it, the screen drops the
"Jamf Pro part skipped" line and banner (`BackupRecord.noJamfPro`), and Diff stays off
(`leavesNoJamfProBackup`; Diff Selected and Diff Latest are disabled for any backup that
`lacksJamfPro`). A School workspace without Protect is refused as before, and a
Protect-only environment still is. `ProtectBackup.plan` decides first: not connected (no Protect,
or a School workspace without a Protect profile) changes nothing, not even the manifest, and evaluates neither check below; a config.yaml
that exists but does not decode skips Protect with one `[warn]` line naming the decode error (the scheduled
backup adds none of its own) and a skipped manifest result; with
Protect connected it skips with one `[warn] Jamf Protect not backed up: <reason>` line when
`SharedConfigPin.protectAllowed` is false for the environment's Protect name (`protect.profile` drifted, or not the pinned name), when `protect.profile` is
blank or unusable, when it resolves to a known product other than Jamf Protect (`ProfileAuthMethod.protectRefusal`), or when the workspace is on shared storage (`BackupMaintenance.
sharedStorageDescription`: a provider path, a folder a File Provider syncs such as iCloud
Desktop & Documents, a non-local volume, a sync marker or
`shared_workspace.enabled: true`), because the credential-bearing files jamf-cli writes (HTTP
action configs' request headers, data forwarding) would sync to every Mac, unless
`protect.backup_on_synced_storage` is true as this Mac may use it
(`SharedConfigPin.protectBackupOnSyncedStorage`; a non-boolean reads as false and Config Doctor
warns), in which case the run logs one `[info] backing up Jamf Protect to synced storage` line
naming the place and the setting: the organization's storage policy decides, so the skip line
names the concern and the setting (`ProtectBackup.syncedStorageReason`), the Backups screen shows it beside a "Back up Jamf
Protect in this folder" switch (`ProtectBackup.syncedStorageChoice`, written by
`BackupChoiceConfigWriter` through `saveBlock` and confirmed on this Mac), and Config Doctor
suggests the setting while backups leave Protect out (`protect.backup_synced_storage`). `manifest.json` then carries `products.pro` and `products.protect`
(`BackupProductResult`: `state` ok, partial, failed or skipped; `exit_code`; `reason`;
`object_counts` per resource folder; `failures_file`); a manifest without `products` reads as
before. `ProtectBackup.result` classifies the run: exit 0 with objects and no `_failures.yaml` is ok; a
non-zero exit (7, or any exit with a `_failures.yaml`) that left files, or exit 0 with a
`_failures.yaml` or with no objects exported (reason "no objects exported"), is partial; everything else, a timeout included, is failed and its files are
removed. A part partial only because a clean run exported nothing (`isEmptyExport`) is reported
as backed up: an `[ok]` line, the attention item cleared, no `[partial]`. A partial or failed
Protect part never costs the Jamf Pro backup or changes its exit: the run logs a `[warn]` line
(naming `protect/_failures.yaml` when present) and a `[partial]` line that says how the Jamf Pro
part ended (`ProtectBackup.proBackupClause`), so `CollectHonestyWatcher.incomplete` is true and Run History reads the run as Partial
(the scheduled backup's completion line is itself a `[partial]` line, inside the 1 KB log tail
Run History reads). Backup mode is not a collect mode (`runsAtLoad` false), so Partial triggers no
same-day retry. `BackupMaintenance.pruneScheduledBackups` leaves a backup whose Protect part is partial or failed out of its candidates (neither counted toward the newest 10 nor removed) until a newer candidate, under the same host scoping, has a complete Protect part; it is then counted and pruned like any other, and a Pro-failed backup is removed rather than counted (only when the folder holds nothing but `protect/`, `manifest.json` and dotfiles, `BackupMaintenance.holdsOnlyProtectPart`; otherwise it is kept, out of the count, with a `[warn]`), so a run of Pro failures cannot push out real Jamf Pro backups. At most `max(keep, BackupMaintenance.maxHeldBackups)` (10) are held, the newest; older held backups are released the same way, so a Protect part that fails every run cannot keep every backup.
A part that is partial only because a clean run exported nothing (`BackupProductResult.
isEmptyExport`: exit 0, no `_failures.yaml`, no objects) stays a candidate, so a Protect tenant
with nothing to export does not keep every scheduled backup (`keepsBackupFromPruning`).
jamf-cli's 0600 on credential files survives the rename into the final folder, and
`WorkspacePermissionHardener` only tightens (0600 files, 0700 folders). The Backups screen shows
the latest backup's Protect result in a banner (`BackupProductResult.protectSummary`); the diff
(`pro diff`) stays Jamf Pro only and its sheet says Protect is not compared. `protect restore`
is never offered.

**Jamf Pro on synced storage (2.12).** `pro backup` writes configuration that can hold secrets, so on storage other Macs reach (`BackupMaintenance.sharedStorageDescription`, the test Protect uses) the Jamf Pro part is the operator's per-workspace choice, `backup.pro_on_synced_storage` (`BackupConfig`; absent means not chosen yet, a non-boolean or a non-mapping `backup:` reads as false and Config Doctor names it), pinned per Mac in `SharedConfigPin` (`proBackupOnSyncedStorage`, the Protect rule: a change to false applies at once, a true waits for a Confirm). `ProBackup.plan` decides inside `CLIBridge.backup` before `pro backup` runs (`SharedConfigPin.proBackupSetting`: notChosen, declined, allowed, awaitingConfirmation; shared storage here also counts a workspace this Mac holds a pin for, `sharedStorageDescription(pinnedIsShared:)`): local storage runs as before; true runs with one `[info]` line; false, a config.yaml that does not decode, and a true waiting for a Confirm skip; absent skips for a new workspace, but a workspace where this Mac stamped a scheduled backup with a Jamf Pro part and its own `TickState` records a backup schedule covering the workspace succeeding (`BackupMaintenance.hasScheduledJamfProBackup`, `.jrc-host`; a peer can forge the stamp, not the state) runs `BackupMaintenance.graceRunsBeforeAsking` (3) more scheduled runs (counted per Mac in `ProBackupGrace`, Application Support; an unreadable count reads as used up; a manual backup does not use one; seeing any explicit value exhausts it) with `AttentionCode.proBackupChoiceNeeded` open, then skips. A skip logs one `[warn] Jamf Pro not backed up: <reason>` (never `[error]`, no failure record, backup mode never retries), exits 0, still runs the Protect part. With Protect objects it writes the folder with `products.pro.state: skipped` and a fixed reason; with none it writes no folder at all (the staging folder is discarded and one `no backup written` line, `[warn]` when the run is Partial, replaces the closing line), since an empty folder only held back retention. `CLIBridge.backupRun` returns the folder it finished (`BackupRun.folder`, nil for none) and the scheduled run and the CLI pass it to `BackupMaintenance.performPostSuccessHousekeeping(justFinished:)`, which stamps that folder and nothing else (a nil folder stamps nothing, so a peer's newer folder is never claimed). It also logs one `[partial]` line, so the run reads as Partial, only when nobody has chosen (the item is raised then) or a true waits for a Confirm; an explicit false or an undecodable config.yaml is the operator's decision or unknowable, not Partial. `BackupProductResult.leavesNoJamfProBackup` (failed or skipped) is the one test for a backup with no Jamf Pro files: retention (`holdsOnlyProtectPart`), Diff and `BackupRecord.lacksJamfPro` use it. `BackupChoiceConfigWriter` writes either key through `saveBlock`; the Backups screen shows both switches in one card and Config Doctor suggests the setting while Jamf Pro is skipped (`backup.pro_synced_storage`). A config.yaml that does not decode does not make local storage count as shared for this decision, but its `shared_workspace.enabled: true`, read from the raw file as the pin reads it (`SharedConfigPin.current`), still does.

**Per-device scan phase (2.8.0).** `ReportEngine+DeviceScan.runDeviceScanPhase`
runs at the end of `collect` — after `enforceCollectVerdicts`, before
`finalizeCollect` — for the scan tier only, and is skipped by
`skipExpensive`. It walks the `computers` snapshot (`id` top-level,
`managementId`/`declarativeDeviceManagementEnabled` under `general`) with at
most `deviceScanConcurrency` (4) jamf-cli processes and writes
`ddm-device-status` and `mdm-command-health` through `saveSnapshot`, so
manifest, retention and freshness counters apply unchanged. Rules: a 404 on
status items is `ddmReported: false`, never an error; exit 5, 6 or 8 on a
device stops the affected call type for the rest of the run (one log line
naming the privilege, the rate limit, or the refusal). Exit 3 first runs one
`pro auth token --refresh` check (`defaultAuthConfirmationProbe`, shared by
every device rejected at the same moment) and retries that call once when a
fresh token is issued; a failed check or a second exit 3 stops both call
types. A stopped kind records failed WITH the stopping exit code, so a policy
refusal (exit 8) or a credentials stop (exit 3) picks up the matching
`DataFreshnessHealth` remediation exclusion exactly like a stopped collect
kind. Strictly more than
25% of devices failing a call type records the kind failed and writes
nothing; otherwise the snapshot lands with `[partial] <kind>: N of M devices
did not respond`. A kind that is not written, stopped or over that budget,
logs a `[partial]` line so Run History reads the run as Partial. A fleet with
zero DDM-enabled Macs still lands an EMPTY `ddm-device-status` snapshot rather
than none, so "scanned, nobody has DDM on" stays distinguishable from "never
scanned." A failed attempt still advances the phase's own cadence floor (a
credentials failure, exit 3, does not) — the `!force` due-check considers the
newer of a kind's last success and last failure, so self-remediation's hourly
retry cannot turn a chronically failing kind into an hourly full fan-out; manual
Collect now (`force: true`) still runs it immediately. A dead run still runs the scan when every failure that counts toward the verdict carries a cause showing Jamf answered (`ReportEngine.causesShowingJamfAnswered`: a missing permission, Managed Software Update Plans off, no configured benchmark; `deadRunAllowsDeviceScan`), because the scan reads the cached `computers` snapshot, not those reports; `enforceCollectVerdicts` returns the dead error instead of throwing and `collect` throws it after the scan (`deadAfterScan`). An outage, an auth-dead run (exit 3) or a mix with another failure still stops before the scan. This is the app's first
per-device fan-out inside `collect` — the jamf-cli feature request for
server-side equivalents is what retires it. The DDM screen is no longer
Platform-only: it unlocks from the per-device snapshot or from inventory
saying DDM is enabled; the Blueprints sections remain Platform-gated and are
absent, not locked, on-prem. **Passes (2.12, large-fleet L3):** each row carries an ISO 8601
`scannedAt` (a row an older build wrote takes its file's snapshot stamp, `DeviceScanPasses.scanDate`;
the snapshot stays a bare array). An unforced pass takes the Macs not yet attempted this round in
`DeviceScanPasses.passOrder`: one site's Macs before the next (`general.site.id`, compared as
numbers; "-1" or absent last), then oldest `scannedAt` first, never scanned first. It stops
starting Macs after `jamf_cli.scan_budget_minutes` (default 30, 5 to 240) or when
`ReportEngine.runStop` answers (`passShouldStop`); calls in flight finish. A forced scan (Collect
now) scans the whole fleet. The saved snapshot is this pass's rows plus the newest earlier row of
every other current target, a Mac whose call failed included, scanned within
`DeviceScanPasses.rowAgeLimit` (21 days) (`merged`); a Mac gone from `computers` (or no longer
DDM-enabled) is dropped. An earlier snapshot that is there but cannot be read skips the pass with
one `[warn] device scan: <kind> snapshot could not be read; pass skipped` (a forced scan takes the whole fleet and replaces the file instead) and records nothing. The
round lives in `state/device-scan.round` (`DeviceScanRound`: start, last pass, the ids attempted
this round, how many are left, attempts and failures per call type; outside the manifest), read as
untrusted through `DeviceScanPasses.round(in:now:)`: a start or last pass more than
`SharedWorkspace.clockSkewTolerance` ahead, or a start older than 21 days, reads as no round, and
`attempted` is intersected with the current targets (a round that covers them all starts afresh).
While a round is open any unforced run, whatever its tiers, takes one pass a local day
(`planDeviceScan`), honouring Skip expensive collections. A pass that leaves Macs for later records
nothing (no `.last`, no failure, failures included) and logs one `[info] device scan: scanned N of
M Macs this pass; K left for the next pass`, never `[partial]`; a pass that attempts no Mac writes
nothing and leaves the round as it was. The pass that attempts the last Mac ends the round: a call
type with more than a quarter of the round's attempts failed records its kind failed with the
round's totals, otherwise the kind lands (the device-gap `[partial]` line gives the round's
totals). A stopped call type (exit 3, 5, 6, 8, three timeouts) ends the round and records the
failure as before. `WorkspaceStore.evaluateFreshness` leaves the two kinds out while
`DeviceScanPasses.scanInProgress` (an open round whose last pass is within 2 days). The DDM screen
and the Audit's command-health card show "Scan in progress: N of M Macs scanned this round"
(`roundProgress`: the round's attempts among the de-duplicated, safe-id targets, the DDM-eligible
ones on the DDM screen) only while a round is open, and both workbook tabs end with a Scanned
column. The Jamf School scan takes passes too (see **Jamf School device scan**).

**Collect plan (2.9).** `ReportEngine.collect` decides every skip once, before its first
jamf-cli command (`ReportEngine+CollectPlan`: `planCollect` over the matrix, `planDeviceScan`
for the scan phase) and the loop follows that list, so the log says what the run then does. The
top of every run log (GUI, tick, `--scheduled-run`, the CLI) carries `[plan]` lines:
`[plan] profile <name> — collecting N sources: a, b, …`, one
`[plan] skipping N sources (<reason>): …` per reason (Settings' per-device switch,
`jamf_cli.collect_skip`, Platform-only, tenant level, jamf-cli older than the dashboard,
`tier <t> not selected`, `not due`; a kind is listed under the first reason that applies, in the
loop's old order) and `[plan] device scan: due | not due (last attempt: …) | turned off (…) |
not selected (…)`. SOFA and `patch-release-dates`, fetched after the matrix on the tier set
alone (`sourcesAfterMatrix`), are in the collecting list. Lists wrap onto `[plan]   ` lines
under 200 characters. The per-kind `[skip]` lines keep their wording, built from the same
reasons, and a skipped kind is still recorded nowhere. `schoolCollect` and `protectCollect` log the same collecting line for their fixed lists (School's lists `sofa` when it is fetched); a source of either that does not land logs the Pro loop's `[partial] … did not land` line and records a failure in the state files. A School run where every source fails, a launch failure included (`launchFailureExitCode`, as in the Pro loop), throws `collectDead`. A `state` folder either collect refuses logs one `[warn]` through `confinedFolderOrWarn`. A School devices snapshot that lands empty logs `[warn] Jamf School returned 0 devices`, never `[partial]`. The profile name is written as the
`[info] collecting <kind> for <profile>` lines write it. Neither
`ExistingCLISetupFlow.ingest` nor Run History's status reads these lines.

**Collect honesty (2.7.0).** A kind whose jamf-cli process fails to launch at
all — not a non-zero exit, the process never starting — now records a
sentinel outcome (`ReportEngine.launchFailureExitCode`, -1) instead of no
outcome at all, so `isCollectDead` and the `[partial]` summary line can see
it; before this, a launch failure for every kind in a run produced an empty
outcome set, which is not dead, so the run fell through to a summary built
entirely from stale cache and still exited 0. A shared-workspace stand-down
now emits a `[partial] stood down: …` log line
(`ReportEngine.standDownMarker`), and `scheduledRunSingle` (`HeadlessRun.swift`)
suppresses the "Trends updated" claim, the success webhook, and metric alerts
for that run. When today's summary is not written for any reason,
`ReportEngine.finalizeCollect` emits `[partial] summary not written: …`
(`ReportEngine.summaryNotWrittenMarker`) instead of letting the run claim
Trends advanced. A collect that attempted sources but landed none
(`nothingLanded`, judged before the device scan adds its kinds) writes no summary
at all, with the reason "no source landed this run", rather than dating cached
numbers today. A fleet with mobile devices and no Macs still gets a summary
(`ReportEngine.mobileOnlySummary`: `totalDevices` 0, `mobileDeviceCount` set, every Mac figure nil),
so a mobile-only fleet is not Partial; a fleet with neither writes none, and a run that read no Macs
never replaces a same-day summary that counted them (`freshSummaryIsBetter`). A later same-day collect
that lands at least one of the digest's input sources (`collectionSources` has a `live`
entry) rebuilds today's summary from the newest snapshots (`freshSummaryIsBetter`); one that
lands none leaves the file untouched unless it offers a data upgrade (real mSCP for the proxy,
bands, a measured stale or mobile count, the EDR figure). The rebuild keeps every value the
earlier summary had that this run cannot measure (`DailySummary.filling(from:)`: a figure moves
with its basis, and real mSCP compliance is never replaced by the proxy), and `mergedSources`
keeps `live` for sources the earlier run collected, and the earlier status for a source this
run cannot read. `CollectHonestyWatcher.incomplete` is true after any
`[partial]` line except the freshness stand-down (a peer collected recently; not incomplete, but `retryCouldHelp(profile:)` is true for it while the profile has no summary for today (`freshnessStandDown`, 2.11), so the tick keeps retrying until the peer's data is older than the window or it collects; a stand-down for a peer's live claim, `liveClaimStandDownSuffix`, is incomplete and retryable), a report's sheet-failure marker
and a device scan that landed with a few devices missing
(`deviceScanGapsMarkerSuffix`, whose kind landed and whose retry would find the
scan not due); the same-day retry keys on `ScheduleRunOutcome.retryCouldHelp`, which is `CollectHonestyWatcher.retryCouldHelp(profile:)`: false when the `[partial]` lines only name sources whose last failure a retry repeats (`WorkspaceStore.lastFailureRepeatsOnRetry(_:in:countingUnauthorized: false)`: exit 2, exit 8 or a permanent `FailureCause`; exit 3 still retries once someone re-authenticates). Run History still reads such a run as Partial. `ReportEngine.unlandedSourcesMarker` names the kinds in the `[partial]` line, and `noSourceLandedReason` is the "no source landed this run" text. A Protect or School source that fails records a `FailureCause` as a Pro kind does, so a permanent one (exit 5, 8) is left to the next day; a Protect collect that throws logs `[partial] protect collect failed: …` (`ReportEngine.protectCollectFailedMarker`), names no source, and never makes the retry worthwhile by itself.
`StateFileStore`'s `.fail` files carry the last exit code as
a third field (`recordFailure(exitCode:)`); `lastFailureExitCode(for:)` reads
it back and is what lets self-remediation tell a retryable failure from a
usage/credentials-gate one (see `DataFreshnessHealth`).
The GUI collects use the same signal: `WorkspaceStore.collectCompletedToast` turns
an exit-0 collect that logged any `[partial]` line
(`CollectHonestyWatcher.incomplete`) into "Refresh finished with warnings — see Run
History", in the amber `.warning` toast style (`Theme.Colors.warn`; `.danger` stays for
failures), or "— see Settings › Logging" when the run's record could not be opened.
Every GUI collect (first collect, tier and heavy-tier refreshes, and the banner's Collect
now through `runTierRefresh`) goes through `WorkspaceStore.recordingCollect`: its lines feed
the watcher (`Self.observing(_:then:)`), `LogBuffer` and a `ScheduledRunRecorder` under
`appCollectRunLabel`, `<prefix>.manual-collect`. That label has no profile part, so no
schedule label equals it and no schedule's status file, overdue check or retry reads it;
Run History names it "Manual collect". `keptAppCollectRuns` (20) bounds its logs per
workspace (the recorder keeps 50 per label and 200 per workspace). A collect the tick lock refuses
(`manualCollectMustWait` or `CLIBridgeError.tickLockHeld`) records nothing:
`ScheduledRunRecorder.discard()` removes the log and leaves the last status file alone. The "Report
generated successfully" toasts on Overview and Reports still read as success when
the collect step logged `[partial]` (open finding).

**Spec-derived command names (2.8.0).** jamf-cli 1.29.0 renamed its `pro` resources after
their OpenAPI tags; the old names warn on stderr until 2027-03-09 and the new ones exit 2 on
older binaries. Since 2.11 the runnable floor is 1.29.0, so the gate and the old literals are gone: `collectCommandMatrix` and the device scan's `statusItemsArguments` use only the 1.29 names (`device-enrollments`, `declarative-device-management`), and on-disk kind names (`device-enrollment-instances`, `ddm-status`) never change. `config add-profile` always gets `--no-verify` (onboarding, Reauthenticate, Add environments), so Save stays a local write and the Validate step's `ConnectionCheck`, which also checks the scope ID, remains the connection check. `collect` refuses a jamf-cli known to be older than the floor before any source runs (`ReportEngineError.jamfCLITooOld`, the `floorLine` text); an unknown version still runs.

**v1.30.0 (2026-09-16) — Classic scope by ID, Jamf Pro 11.32.** `pro classic-*` commands
now accept scope as an integer `id` and expose per-resource `categories`; the change is marked
breaking (`feat!`) in the upstream changelog. The `list` commands used in
`collectCommandMatrix` (`classic-computer-groups`, `classic-mobile-device-groups`,
`classic-macos-config-profiles`, `classic-mobile-config-profiles`, `classic-policies`)
do not pass scope parameters — their invocation and JSON output shape are unaffected. A new
`pro open` command opens a product's web UI at a named section; not used by the app. SDK
upgraded to ingest Jamf Pro 11.32 — no breaking shape changes for fields the app reads.

**v1.31.0 (2026-09-18) — MCP server and HTML fleet dashboard.** jamf-cli now ships an MCP
server (`jamf-cli mcp`) and can generate cross-product HTML fleet dashboards. The app keeps
its own `HtmlReport` engine and embeds that dashboard in the report, open, right after
"Needs attention" (see **jamf-cli dashboard (2.9)** below). No changes to existing command flags or JSON output shapes.

**v1.31.1 (2026-09-18) — Pagination, blueprint YAML, group-tools resilience.** Patch fixes:
a list command's `--all` now respects each endpoint's max page size (was hardcoded 100);
blueprint YAML export rendering corrected; `group-tools` skips unscoped blueprints instead of
failing; group member counts in `group-tools` and `audit` read from the correct collection
object. No code change: the app's only `--all` is `pro report ea-results --all`, where it
includes devices with empty EA values rather than paging. The app runs `pro group-tools analyze
--unused` and `pro audit` (`CLIBridge`), whose member counts are correct from 1.31.1.
**v1.32.0 (2026-10-03) — Security hardening, MCP catalog, identifier resolution.** Breaking
changes: `--set` refuses credential fields in Pro, Platform, and Security Cloud update commands;
device secrets are kept off the command line and out of `-vvv`/`--dry-run` output; JCDS
downloads refuse server file names that escape the target directory; `--computer`/
`--mobile-device` scope flags now resolve to an ID before being sent. No code change: the app
never uses `--set` on device records (read-only data collection), never embeds credentials in
jamf-cli arguments (PTY stdin only; setup writes keychain references through jamf-cli), and the
per-device scan addresses computers by the numeric `id` field from the inventory snapshot —
ID-based addressing is unaffected by name-resolution changes. The MCP catalog additions
(`list_commands`, `run_command`) are not used by the app.

**v1.33.0 (2026-10-09) — Bulk operations move to their resources, narrower `standard` scope,
blueprint import rework.** Breaking changes: `pro bulk add-to-group`/`remove-from-group`/
`enable-policies`/`disable-policies`/`send-command` are deprecated in favour of
`classic-computer-groups`/`classic-mobile-device-groups add-members`/`remove-members` and
`classic-policies enable`/`disable`; most `send-command` MDM commands now exit 8 and device
actions exit 7 on a partial failure; `pro setup --scope standard` withholds privileges that grant
privileges or logins (a role created before 1.33 keeps its old set until re-run);
`blueprints import-profile` replaces `--legacy` with `--convert`; MCP `run_command` refuses
login-changing writes; verbose HTTP output is reformatted (`<-- HTTP/2.0 200 OK`); Platform SDK
1.3.0. No code change: the app runs none of these commands, passes no verbose flag, and matches
none of the changed stderr text; `pro report *`, `--section`, `dashboard --out-file`,
`doctor --output json`, `config add-profile --no-verify`, `pro auth token --refresh` and
`pro audit --days` are untouched, as are exit codes 2-8 for the commands the app runs. Also from
1.32.0, not recorded above: the response-header timeout rose from 60 s to 120 s, a timed-out
request is never retried, and `--all` halves `--page-size` on a page that times out (stderr
`page of N timed out; continuing at --page-size M...`), so `pro report ea-results --all` against
a stalled on-prem server finishes more slowly instead of failing.

**v1.34.0 (2026-10-23) — Keychain items trust jamf-cli, Remote ad-hoc policies left out, gateway
rate pacing.** No code change. `pro report policy-status`, `pro audit`, `pro overview` and
`dashboard` drop Casper/Jamf Remote ad-hoc policy rows (named `<date> at <time> | <user> | N
Computer`), so `total_policies`, the `no_scope` findings and the dashboard's count fall once on a
server that has them; `pro classic-policies list` still returns them, so `HtmlReport`'s catalog
"Policies" count can exceed Policy Health's (shown only without the dashboard), and the note
jamf-cli prints is suppressed by `--no-hints`. Keychain items are re-created on first read
through Security.framework (#431): a signed release, Homebrew's included, reads without a
prompt, a source build prompts after each rebuild, and a 1.33 binary prompts after the migration.
`config validate` reports credential rows as `set` (`validationVerdict` acts only on `fail`) and
still fails `apikey`; its new `--auth` requests a token for every profile, ignoring `-p`, so the
app does not use it. `config add-profile` prints one line before `Client ID:` (prompt order
unchanged). Gateway profiles pace on `x-ratelimit-*` per process, so fewer exit 6. Output shapes
and exit codes of the commands the app runs are unchanged; `pro environment-type` is removed.

**v1.35.0 (2026-10-29) — Backup file modes, terminal-safe output, single-page projection.** No
code change. `pro backup` writes every file 0600 and directory 0700 through a temporary file and a
rename (a link at the destination is replaced, not written through) and ends with a stderr
`WARNING:` naming the resources that carried a credential; `WorkspacePermissionHardener` already
set those modes, and the warning is a plain run-log line (only the app's own `[partial]` marker
makes a run Partial). Server-supplied control characters print as `\xNN` in table and detail
output, in error text and hints, and on a terminal only for plain, CSV and `--field` output: a
pipe or `--out-file` is byte for byte as before, so every `-o json` collect is unchanged; the
onboarding PTY (`config add-profile`, `protect setup`, `school setup`) can now show `\xNN` in
server text. A single `--page` is unwrapped only with `--select`, `--compact` or `--field`, none
of which the app passes (its one `--page-size`, the patch-definition walk, has none). The
catalog (`commands-1.35.0.json`, 1,783 rows) keeps every command and flag the app builds
(`CLIHelpContractTests`); six write commands lost flags the app does not use.

**v1.36.0 (2026-11-06) — SMB package uploads, log flush, blueprint takeover opt-in.** No code
change. New write commands the app does not run: `pro classic-logflush` (computer, policy),
`pro packages smb-setup` and `upload-multiple`; `packages upload`/`delete`/`delete-multiple` gain
`--distribution-point`, and `blueprints import-profile` takes over the installed profile only with
`--takeover`. A profile in jamf-cli's config file may hold a nested `smb-credentials:` map
(password a `keychain:`/`env:`/`file:` reference), which `ProfileService.parseConfigFile` skips as
it skips every nested key, and `config list -o json` rows may carry `smb-distribution-points`,
which `JamfCLIConfigList` ignores. The catalog (1,788 rows) adds five rows and reorders some
`pro cloud-*` aliases; every command and flag the app builds is unchanged, and the fixture stays
`commands-1.35.0.json`.

**v1.37.0 (2026-11-12) — Prevent list sets, 504 retries, platform list paging.** No code change.
New Protect commands the app does not run (`protect prevent-list-sets`); `protect overview` adds a
`prevent_list_sets` row, which the Protect Overview tab writes like any other, `protect plans list`
rows gain `preventListSets` (not read), and `protect backup` writes a `prevent-list-sets/` folder,
which `ProtectBackup.result` counts like any resource folder. Generated Platform lists
(`benchmark-reports`, `blueprints list`, `platform-devices list`, `school blueprints list`) gain
`--all`/`--page`/`--page-size`/`--limit`; `--all` defaults to true, so the default call still
returns every row. A response body is read up to 256 MB instead of being cut at 10 MB (which
failed as a parse error), and a read that gets a 504 is retried up to three times with backoff
(not a page of a walk, which shrinks instead): behind the Platform gateway, which answers 504
after 90 s, one per-device scan call can now pass `deviceCallTimeout` (180 s) and read as timed
out. The catalog (1,796 rows) adds thirteen rows and drops `--convert` from `blueprints
import-profile`; every command and flag the app builds is unchanged, and the fixture stays
`commands-1.35.0.json`.

**v1.38.0 (2026-11-19) — List files, timeout hints, verbose call stats, Protect signatures.**
No code change. Lists of records move to `--list-file` (one entry per line, `#` comments, `-` for
stdin) on every namespace, and `get` gains it on every Pro and Classic command with a name lookup
and on `protect computers get`/`school devices get`; `--from-file` is now a request body only, and
a command that took a list through it keeps it as a hidden, deprecated alias until 2027-05
(`multi --from-file` included). The app passes neither flag: `CLIBridge`'s `multi` call uses
`--filter`/`--profiles`, and the single-ID `get`, `patch-summary` and `definitions` calls send the
same request as before. A server timeout keeps its message ("the server did not answer in time",
which `FailureCause.serverTimeoutMarker` matches) and exit 1; only the hint changes, now naming
the narrowing flags the command declares or saying to retry later, and the app replaces it with
`FailureCause.serverTimeoutHint` anyway (jamf-cli #476). `-v` adds request and response body sizes
and per-attempt response times, and `-vvv` no longer cuts SDK-transport bodies at 64 KB; the app
passes no `-v`, but `-v` on a reporter's diagnostic now times each call without a proxy. New:
`protect threat-prevention-versions list` (alias `tpv`; the signature versions the tenant
publishes, newest first), collected since 2.13 as `protect-signature-versions` (see **Protect
sources added in 2.13**). Output shapes and exit codes of the commands the app runs are unchanged.
The catalog (1,798 rows) adds that command's two rows and lists `--list-file` on 287; it is the
fixture since 2.13 (`commands-1.38.0.json`, replacing `commands-1.35.0.json`).

**Protect sources added in 2.13 (wave E, E1a).** `protectCommandMatrix` adds
`protect threat-prevention-versions list` → `protect-signature-versions` and
`protect downloads summary` → `protect-installer`. Neither is saved raw:
`ReportEngine.reducingProtect` (`ReportEngine+ProtectReduce.swift`, Security Cloud's rules) keeps
`id` and `created` of each published version and the `installerVersion` alone (the downloads
summary's one object becomes a one-row array; its URLs and `has*` flags are dropped); `null` or
`[]` lands an empty snapshot; any other shape is not saved (`[warn] <kind> not saved: unexpected
shape`, a failed attempt with the permanent `FailureCause.unexpectedOutput`, which every
"output is not JSON" site records too, not landed). A Protect-only run is dead, and writes no
summary, unless one of `protectReportKinds` landed; the Environment card dates the Protect row
from those four. They are optional Protect kinds like the
others (`DataFreshnessHealth.protectKinds` derives from the matrix) and are not in
`knownCollectKinds`. **jamf-cli version gate:** `ReportEngine.minimumJamfCLI` is the one table of
sources an older jamf-cli cannot serve (`dashboard` 1.31.0, `protect-signature-versions` 1.38.0,
`protect-installer` 1.35.0, the oldest catalog that lists the command); `jamfCLIAllows`,
`jamfCLISkip` and `JamfCLIInstaller.supports(_:installed:)` (which replaced `supportsDashboard`)
read it. Below the version, or with the version unknown, the source is skipped with
`CollectSkipReason.needsJamfCLI` (`[skip] <kind>: needs jamf-cli <v> or later (installed: …)`),
also on a forced run, recording nothing; `planCollect`, `planAddOn(installedVersion:)` (order:
collect_skip, the gate, forced, hold, cadence), `WorkspaceStore.expectedKinds(jamfCLIVersion:)`
(both its sites) and `CollectSourcesPlan` follow it. `protectCollect` reads the version itself
(`readVersion`, default `JamfCLIInstaller.installedVersionOffMain` on the binary it located; tests
inject it), only when a gated kind would run, so `CollectRouter` is unchanged. The dashboard's
"every Protect source off" rule reads `ReportEngine.protectReportKinds`, the four original
kinds. **Agent health (E1b).** `ProtectAgentHealth` (`Models/ProtectAgentHealth.swift`) is the one
calculator: `evaluate(computers:published:installer:now:)` gives one `MacStatus` per computer row
and three `Finding`s (`{met, of}` or a typed `Unavailable` reason, never 0, with a
`BaselineLabel`): signatures behind the highest published `id` created at least `grace` (24 h)
before `now` (a `signaturesVersion` that is not whole is left out; no usable list is not
evaluated, never a fleet comparison: `signatureLag` is gone); agent behind the installer version
once it was first seen `grace` ago (`dottedVersion` is strict: every dot-separated part digits;
an installer that is no version, or a Mac's, is not evaluated); disconnected when not
`ProtectDashboardService.isConnected` and `lastDisconnection` (now decoded on
`ProtectComputerRow`) is more than `grace` before `now`, reasons counted over those Macs
(`ReasonCount`, capped at `ManagementHealth.maxShownValues`), a time that does not parse counted
in `disconnectedTimeUnknown` (kept in `of`; its own `MacStatus` is not evaluated, so the workbook
cell is blank). A finding no row reports is `.noMacReports`, never 0 of 0.
`ProtectAgentHealthLoader.load(dataDir:computers:computersFile:)` takes `now` from the
`protect-computers` file's filename stamp alone, clamped to this Mac's clock (no stamp: every finding
`.noCollectionTime`), reads the newest published list and installer through
`BoundedFile.readSnapshotLogged` (missing is `notCollected`, present but unreadable is
`unreadable` and joins `unreadableKinds`), and finds the installer's first-seen time as the stamp
of the oldest stamped snapshot holding that version (stamps after `now` read as `now`, unstamped
files skipped, at most `maxInstallerFiles` (400) read). `ProtectDashboardService.load(dataDir:)`
sets `Snapshot.agentHealth` (compared by `==`) and the two kinds' `sourceDates`; the Protect
screen shows `ProtectAgentsCard`, which words the reasons in the app's language (`englishText`
is the reports' form); demo data carries a published list and installer. **Reports (E1c).** The
workbook measures once per report (`CoreDashboard.protectAgentHealth`, a `OnceCache`) on the
`protect-computers` file its own picker chose (folder or flat `<kind>_*.json`), decoded from the
same bytes the tab writes; the Protect Computers tab appends Signatures Behind, Agent Behind and
Disconnected Over 24 h from `macs`, only when they line up with the rows; Protect Overview appends a
"Protect agents" block (`reportRows`, `reportNotes`, `heldBackNote`, all English) and is written
for the block alone when there is no overview snapshot. The HTML report's `SectionID.protectAgents`
(Security and compliance group, after Protect alerts; Full Instance, Security Posture and a Custom
report with a Protect sheet) reads `Inputs.protectAgents` (`HtmlReport.loadProtectAgents`, its own
picker, with not configured, not collected, unreadable and no computers apart), and Needs
attention gets one sentence per finding above zero (`protectAgentSentences`, anchor
`protect-agents`). **Summary, alerts, Trends (E1d).** `DailySummary` records
`protectSignaturesBehind`, `protectAgentBehind` and `protectDisconnected` (`{met, of}`).
`ReportEngine.protectAgentFigures` (in `protectSummaryFigures`) fills
`ProtectSummaryFigures.agent` from the snapshot's `agentHealth` only when `protect-computers`
landed this run: disconnected always, signatures and agent only when their own kind also landed
and is readable; a landed empty computers list measures all three as absent (nil), so the earlier
day's shares do not stand beside a count of 0. A `Measured` share with `of == 0` is nil, never `{0, 0}`. `withEnvironment` sets
each finding this run measured (nil included) and keeps the earlier value of one it did not;
`filling`, `freshSummaryIsBetter` and `numbersAreInRange` (`met <= of`) cover them. Alert keys
`protect_signatures_behind_count`, `protect_agent_behind_count`, `protect_disconnected_count` read
`met` (absent never fires); Trends and the Overview's score card picker offer the metrics
`protectSignaturesBehind`, `protectAgentBehind`, `protectDisconnected` (counts, lower is better)
through `TrendSeries.Metric.protectMetrics`; the demo history ends on the Protect screen's
figures (`DemoData.protectFigures`). **Plan configuration (E2).**
`ProtectConfiguration.counts(plans:)` (`Models/ProtectConfiguration.swift`) counts the plans with no
USB control set and no prevent list as neutral `{met, of}` (blank or absent is unset; jamf-cli
leaves `usbControlSet` out when unset and always sends `preventListSets` from 1.37, so when no
row carries `preventListSets` that count is nil, "not reported", never N of N; the same holds for
`usbControlSet` when no plan carries the key (nil, shown "Not reported by this jamf-cli", apart from "Could not be read" for a field that is there but not text, `reportsUSBControl`); `ProtectPlanRow`
decodes both). The Protect screen's Plans card ends with them and the Protect Plans tab appends
them as rows after a blank row; no summary, alert or Trends figure.
**Sets used by no plan (2.13).** `protect analytic-sets list`, `removable-storage-control-sets list`
and `prevent-list-sets list` are three more optional Protect kinds (`protect-analytic-sets`,
`protect-storage-control-sets`, `protect-prevent-list-sets`; `ReportEngine.protectSetKinds`), gated
at jamf-cli 1.38.0 in `minimumJamfCLI` (where the `plans` column on a set row was captured) and
reduced before disk by `reducingProtectSets` to one `{attached: Bool}` row per set (`plans` is a
comma-joined list of plan names, left out or `""` for a set no plan uses; no set or plan name
reaches disk, and any other shape is not saved, as for the other reduced kinds).
`ProtectSetAttachment` (`Models/ProtectSetAttachment.swift`) reads the three newest snapshots into
`{met, of}` per list (`notCollected`, `unreadable` and a measured `of: 0` stay apart) for
`ProtectDashboardService.Snapshot.setAttachment`, the Plans card's neutral rows (a list never
collected has no row) and rows appended to the Protect Plans tab after the plan counts. No summary
field, alert or Trends metric yet.

### notify config (v2.2.0 — opt-in webhook digest)

```yaml
notify:
  enabled: false        # OFF by default
  provider: "teams"     # teams | slack
  url: ""               # https:// incoming webhook URL
  detail: "full"        # full | minimal (2.6) — minimal sends event facts only
  heartbeat: false      # true: the background tick posts one "still running" card a day
```

Read by `NotifyConfig` (the scheduled-run webhook digest). Editable in-app via
the shared `NotificationsCard` (Views/NotificationsCard.swift), rendered by
both AutomationView (managed mode) and SchedulesView (unmanaged mode, the
per-schedule builder) — notifications apply to any scheduled run, so neither
mode requires hand-editing the YAML. Backed by
`NotifyConfigLoader`/`NotifyConfigWriter` — the AIConfigLoader/Writer pattern: a
scoped read/atomic write of ONLY the `notify:` top-level key, deliberately not
routed through `ConfigService`'s managed-key contract. Report *grouping* is NOT
a config.yaml key — `report_groups` lives on the app-level `AutomationPolicy`
(`@AppStorage`), edited in `AutomationView`.

**Daily heartbeat (unreleased).** `notify.heartbeat` (default false; `NotifyConfig.sendsHeartbeat`)
makes the background tick post one short card per workspace per local day after its due schedules
ran (`ScheduledRunSignals.notifyHeartbeats`, called from the tick's post-run hook in
`App/Tick.swift`; no GUI path sends it, nor a `--tick --now` Run now), so a receiver can alert on a day without one when the Mac
or the background item stops. Facts come from `heartbeatFacts`: Profile and Status ("Background item
ran"), and in `full` detail the date of the newest `summary_*.json` (`SummaryJSONParser.newestSummaryDay`);
never a device count or name, and `minimal` drops the date. It sends only for a usable webhook that
`SharedConfigPin.effectiveNotify` allows, with the pinned heartbeat setting standing when the key
drifted (`notify.heartbeat` joins `notify.url` and `notify.detail` in the pin). The card is the plain
digest card from `WebhookNotifier.send`, through `DayMarker.sendOnce` with the stamp under
`AppSupport/heartbeats/<profile>` (per Mac, never in the workspace, only after a confirmed send). A
value that is not a boolean reads as off instead of failing the decode of config.yaml
(`NotifyConfig.init(from:)`), and Config Doctor names it through `fileReadBooleanRows`. The Notifications
card has a "Send a daily heartbeat" switch; `NotifyConfigWriter` writes `false` only where the file already
sets the key. Failure cards are limited to one per local day per schedule label and profile for the
same failure (see the `WebhookNotifier` row).

**Webhook egress discipline (2.6).** Cards never contain report files or
device-level rows — only aggregate metrics, statuses, and operational names.
Every card ends with `WebhookNotifier.footer`: "Jamf Reports application notification", `branding.org_name` (through `ConfigSchema.displayText`, full detail only) and the send time in the Mac's zone; Teams cards open with a header band colored by `WebhookNotifier.Tone`. `notify.detail: minimal` reduces every card to event facts (counts/statuses, no
values, no error text, no schedule names) for headless/high-security hosts. The
failure card's error text goes through `LogRedactor.redactedForSharing` with the
profile's tenant and environment IDs before egress; all titles/facts pass
`WebhookNotifier.sanitize` (Slack mention/link escaping), and the Teams cards also
pass `sanitizeForTeams`, because Teams renders Markdown in TextBlock text and in
FactSet titles and values (a backslash goes before a backslash, asterisk, bracket or backtick, before an
underscore that is not between two letters or digits, and before a line-leading `#`, `-`, `+` or
`N.` followed by a space). Fact assembly (and the
minimal-mode reduction) lives at the call sites (`HeadlessRun.swift`,
`WorkspaceStore+Automation`); the `WebhookNotifier` builders stay dumb formatters.

### retention config (v2.2.0 — admin-controlled snapshot lifecycle)

```yaml
retention:
  enabled: false           # OFF by default — raw snapshots kept indefinitely
  mode: "archive"          # archive (move to archive_dir) | delete
  snapshot_keep_days: 365  # age horizon (<=0 disables the age rule)
  snapshot_keep_count: 0   # newest-N floor per kind (0 = none)
  include_summaries: false # leave the durable trend summaries alone
  archive_dir: ""          # default <workspace>/_archive (distinct from output.archive_dir)
```

Raw `jamf-cli-data/<kind>/` snapshots are a reporting input (per-device
day-over-day history), so retention is **off by default** — nothing is removed.
When enabled, a file is kept if EITHER the age horizon or the count floor
protects it. Non-snapshot subdirs (`state`, `sofa`) and `_`-prefixed dirs are
never swept, and within a swept folder only files named with the app's own snapshot stamp
(`SnapshotRetentionService.isSnapshotFile`) or a canonical `summary_yyyy-MM-dd.json` are
candidates (2.9), so a `data_dir` aimed at another folder moves or deletes nothing else.
The age and newest-N rules go by the date in the snapshot's name (`CloudStorage.snapshotTimestamp`,
`CloudStorage.summaryDate`), clamped to now, never by mtime, which a sync provider restamps on
download; a name with no valid date falls back to mtime.
Swift: `SnapshotRetentionService.sweepIfDue` runs in `CollectRouter`, once per run that
passes the environment gate and before any product collects (once/day via a `.retention-last`
marker at the workspace root, OUTSIDE the swept tree), so Jamf Pro, Jamf School and
Protect-only workspaces all sweep, on every collect path including headless scheduled runs; the old RefreshCoordinator delete-at-90d sweep was removed.
**Behavior change:** existing app users move from auto-pruned-at-90d to keep-everything.
Per-device raw-history *rendering* (reading dated raw snapshots, not just
summaries) is a planned follow-up; retention makes the raw durable for it.

### display config (2.12 — percentage precision)

```yaml
display:
  percent_decimals: 1   # 1 (default) or 0; anything else reads as 1, Config Doctor names it
```

`PercentFormat` (`Models/PercentFormat.swift`) is the one way a percentage is printed:
`text(_:)` rounds half away from zero to `decimals` and never prints 0% or 100% for a share
strictly between them; `text(_:beside:)` adds a decimal when rounding would reach the threshold
the figure is printed against; `points(_:)` and `changeNumberText(_:)` print changes, which
`TrendChange` and the other change sites take between the figures as printed. Only display
rounds: stored figures, thresholds and alert comparisons keep full precision. The engine reads
`config.percentFormat` (CoreDashboard, SchoolDashboard, HtmlReport, `Workbook(percentFormat:)`,
whose `0.0%`/`0%` numFmt and CSV-folder text follow it); views read `\.percentFormat`, set at
the root from `WorkspaceStore.percentFormat` (`DisplayConfigLoader`, `.standard` in demo mode);
alert cards, the AI inputs (`FleetInsightInput.percentFormat`, `ReportNarrativeInput`) and the
period report take the workspace's format; the cross-workspace fleet CSV and workbook keep
`.standard`. Customize › Percentages writes it through `DisplayConfigWriter` (`saveBlock`).
Already-whole labels (pie labels, the Trends hero, compact cells) use `PercentFormat.whole`.
`PercentFormatTests.testNoPercentageIsPrintedOutsideTheFormatter` fails on a hand-built
percentage outside the allow-list; axis ticks, SVG coordinates and jamf-cli's own strings are
not routed.

### html config (2.9 — HTML report with every workbook)

```yaml
html:
  with_workbook: false   # write the HTML report beside every report workbook
  track_history: false   # read by HtmlReport, outside the decoder
  history_file: ""       # likewise
```

`html.with_workbook` (default off) is decoded by `HTMLReportConfig` (`writesWithWorkbook`).
A value that is not a boolean reads as off instead of failing the decode of config.yaml, and
Config Doctor names it through `fileReadBooleanRows`, as for `track_history`. When on,
`ReportEngine.writeHTMLWithWorkbook(besideWorkbook:template:aiNarrative:onLine:)`
(`ReportEngine+HTMLWithWorkbook.swift`) is the one implementation: it writes the profile's HTML
report beside a finished workbook, named as the workbook is with `.html`
(`ReportEngine.htmlURL(besideWorkbook:)`; run rotation moves it with its workbook), from the same template's `htmlSections`, through
`generateHTML`, so the strict-manifest pre-flight, the manifest, the `[ok] sha256:` line and
`html.track_history` apply as for any HTML report. `html.history_file` must end in `.json`, follows the report-folder rule (`WorkspacePaths.resolve(reportsFolder: true)`: never `/Users/Shared`, `~/Public` or `/tmp`, even with the opt-in) against the profile's workspace (`HtmlReport.workspaceURL`: the workspace of the profile the caller names when it has a config.yaml, else the parent of `dataDir`, which is wrong for a non-default `data_dir`), is pinned in `SharedConfigPin`, and is read through `BoundedFile` (8 MB, regular file only; a bigger or non-regular file is left as it is with one `[warn]`), and
`HtmlReport.resolvedHistoryPath` appends only to a file that is absent or already holds the
history array; anything else logs a `[warn]` and is not written. Its callers, each straight after
`engine.generate`: `CLIBridge.generate` (every GUI generate: the Overview, onboarding's first
generate, the Generate sheet's XLSX), `scheduledRunSingle` (`HeadlessRun.swift`; the HTML joins the
run's artifacts, so the status JSON carries `html_report_path`) and the included CLI's
`generate` (before the workbook path is printed, which stays stdout's last line).
`CLIBridge.generate(htmlWithWorkbook:)` is `false` only from `generateAll` when `.html` is among
its formats, so that run's one HTML comes from the HTML step, named `jamf_report_…`. A failure
logs one `[warn] HTML report not written: <reason>` line (`htmlWithWorkbookFailureMarker`) and
nothing else: never `[partial]`, which Run History reads as Partial and the tick answers with a
same-day retry no retry could fix. The workbook, the exit code and the run's success stand. Not
covered: `schoolGenerate` (there is no School HTML report), `FleetWorkbookEmitter` and the
period report. The Customize screen's **HTML report** card writes the key through
`HTMLReportConfigWriter` (a scoped `saveBlock` like `ChartsConfigWriter`; turning it off where
the file never set it writes nothing) and `HTMLReportConfigLoader` reads it for the card and for
the Generate sheet, whose "What will be written" list adds the HTML file when
`GenerateSheetState.writesHTMLWithWorkbook` (XLSX ticked, HTML not, not the School template).

### security_policy config (2.9 — per-workspace security-gap policy)

```yaml
security_policy:
  controls:
    filevault: fail      # fail | warning | ignore
    sip: fail
    firewall: fail
    gatekeeper: fail
  filevault_off_hardware_encrypted: warning   # optional; omit to use the filevault level
  edr_agent: "CrowdStrike Falcon"             # optional; the security_agents entry the EDR card shows; omit for the first
  on_values:                                  # optional: values that read as on, per control
    firewall: ["Pass", "Compliant"]
  off_values:                                 # optional: values that read as off, per control
    firewall: ["Fail", "Non-Compliant"]
  score_factors:                              # optional; what the score counts, defaults below
    - factor: filevault                       # filevault | sip | firewall | gatekeeper
      weight: 15                              # 0-100
    - factor: os_current                      # also secure_boot, bootstrap_token,
      weight: 15                              # xprotect_current, patch_compliance, checked_in
      grace_days: 30                          # os_current 30, xprotect_current 14 by default
    - factor: mscp                            # baseline: <name>; default the first
      weight: 10
    - factor: agent                           # one per security_agents entry
      agent: "CrowdStrike Falcon"
      weight: 5
```

What counts as a security gap, for one workspace, on every screen, report and scheduled run.
Absent block, or absent key: every control `fail`, no hardware rule, the default score
factors. `SecurityControlPolicy` (`Models/SecurityPolicy.swift`) decodes it and
never throws (the `AlertRule` pattern: a wrong shape or value falls back to that part's
default instead of failing the whole config.yaml decode). `SecurityControlLevel.parse` is
the one reader of a typed level: trimmed, case-insensitive, `_` and `-` read as spaces;
`fail`/`failure`/`gap`, `warning`/`warn`, `ignore`/`ignored`/`not counted`/`skip`. A level
is `fail` (a gap: P0/P1 action items, per-device gap count, risk points, score, red),
`warning` (amber, not a gap, scores as compliant) or `ignore` (not evaluated; an ignored
control's score factor is left out). The percentages (FileVault on, SIP on, ...) are facts and
never change.
`score_factors` (2.9) is the Security Score: a list of `{factor, weight}` entries, plus `agent`
(an `agent` entry's `security_agents` name), `baseline` (an `mscp` entry's baseline; default the
first) and `grace_days` (`os_current` 30, `xprotect_current` 14). Absent, the score counts
`SecurityScoreFactor.defaults`: the ten native factors (FileVault 15, SIP 10, Firewall 10,
Gatekeeper 5, Secure Boot 5, bootstrap token 5, macOS current 15, XProtect current 5, patch
compliance 10, checked in 5), `mscp` at 10 with a baseline, and one `agent` at 5 per named agent.
Listed, it is exactly what is scored (an empty list scores nothing). The decoder skips an entry it
cannot use (unknown factor, weight not 0-100, an agent entry with no name), keeps the last of a
repeated factor, and uses the default for a bad `grace_days`;
`SecurityControlPolicy.resolvedScoreFactors(agents:baselines:)` (`ReportConfig.resolvedScoreFactors`)
then drops a control at `ignore`, an agent no `security_agents` entry names and a baseline the
workspace lacks. `score_weights` is retired (`ConfigSchema.retiredKeys`, 2.9; no released build
read it). See the `SecurityScoreCalculator` row for what each factor measures.
`SecurityControlPolicy.reading(_:for:)` is the one reader of a control's VALUE (on / off /
nil): it replaced `SecurityValueState`, `RiskScoringService`'s `looksAffirmative`/
`looksNegative` and `DeviceInventoryRecord.statusLooksBad`, so Computers, risk, the workbook
and the summary agree. It applies the workspace's `on_values`/`off_values` (below) and then
the built-in vocabulary, which the static `reading(_:)` holds alone for a value that is not
one of the four controls (the bootstrap token). A value Jamf did not collect (`not collected`, `not available`, `not applicable`, `pending`,
`some partitions`) or a FileVault state that is mid-transition (ENCRYPTING, OPTIMIZING,
INELIGIBLE, RESTART_NEEDED) reads nil: never a gap. Off, none, inactive, missing,
decrypting, decrypted, `encrypting paused` and "No Partitions Encrypted" read off; the CSV's
`n/m` partition count is on only when `n == m > 0`; `Running`, `Connected` and the
firewall's "Block all incoming" read on, `Disconnected`/`Unconnected` off.
`filevault_off_hardware_encrypted` is the level for FileVault off on a Mac whose internal
volume is hardware-encrypted (Apple silicon, or a T2 Intel Mac, see `HardwareEncryption`); a
typed level applies as typed, stricter or not, but is a no-op when it equals FileVault's
level or FileVault is `ignore` (`usesHardwareRule`).
`on_values` and `off_values` map a control (`filevault`, `sip`, `firewall`, `gatekeeper`) to
the values an organization's own EA or CSV column uses for on and off: a list of strings or
one string. A number, a mapping, a non-string list item or an empty string is not used (a
quoted `"True"` arrives as a boolean and is kept as its text). The cell and each configured
value go through `SecurityControlPolicy.normalizedValue` (trim, lowercase, `_` and `-` as
spaces) and match as a WHOLE value, never a substring, so `Non-Compliant` is not read as
`Compliant`. Order: `off_values`, then `on_values` (a value in both reads off), then the
built-in vocabulary; absent keys read as before. The sets are stored normalised and never
empty, so a blank cell never matches. They apply to every per-device reading of that control:
Computers (gap count, risk, the FileVault share and hardware-rule count), Overview Recent
Activity, Compliance Posture's device rows, the FileVault hardware rule in
`SecurityFleetCounts.build`, and the CSV Security Controls (an `ignore`d control keeps them)
and Device Security State sheets. They do NOT change the on-counts jamf-cli's own summary
carries, which `SecurityFleetCounts.build` starts from (jamf-cli's fixed vocabulary), and the
jamf-cli device row's firewall is already a boolean. Consumers, all through
`verdict(for:reading:hardwareEncrypted:)`: the daily summary's P0 (FileVault+SIP+Firewall
fails), P1 (Gatekeeper fails) and score (`SecurityFleetCounts`); Security Posture;
Compliance Posture and the summary's compliance proxy
(`CompliancePostureService.deviceGapCount(_:policy:hardwareEncrypted:)`); Computers
(`DeviceInventoryRecord.securityGapCount(policy:)`,
`RiskScoringService.risk(for:agentCheck:policy:)`); the workbook (Executive Summary,
Compliance Posture, Device Security State, CSV Security Controls) and the HTML tiles; the
Overview and Trends SIP, Firewall and Gatekeeper score cards
(`TrendSeries.Metric.isOffered(under:)`, hidden for an `ignore`d control without editing the
stored selection); the AI posture insight. A policy edit reaches the daily summary only with
the next day's first collect (a same-day collect rebuilds it only through
`freshSummaryIsBetter`). `ConfigDoctorService.securityPolicyRows` warns for each typed level,
`score_factors` entry or on/off value the app did not use as written (a value that is not text, an empty
one, an `on_values` one that `off_values` also lists), a block of the wrong shape, and a
hardware rule with no `computers` snapshot yet, plus (`scoreFactorRows`) an empty
`score_factors` list and a factor whose agent or baseline matches nothing configured; a key the
app does not read is left to the unknown-key rows so it is reported once.

### security_agents format

`security_agents` is a **list**, not a dict. `connected_value` is a case-insensitive
substring match, except that a value saying the agent is absent or off ("Not Installed",
"Uninstalled", "not running", "Disconnected", "Inactive") never matches: the match
refuses any value `SecurityControlPolicy.reading` reads as off, unless `connected_value`
itself reads that way. A blank `connected_value` counts any non-empty value.
`RiskScoringService.SecurityAgentCheck` is the one comparison; the Overview card, the
summary's EDR figure, Computers, the workbook's Security Agents sheet, the HTML Agent Health
section and the period report's agent count all go through it:

```yaml
security_agents:
  - name: "CrowdStrike Falcon"
    column: "CrowdStrike Falcon - Status"
    connected_value: "Installed"
```

### custom_eas format

`custom_eas` is a **list**, not a dict:

```yaml
custom_eas:
  - name: "FileVault Status"
    column: "FileVault 2 - Status"
    type: boolean
    true_value: "Encrypted"
```

### Custom EA type reference

| Type | Behavior | Key config fields |
|------|----------|-------------------|
| `boolean` | Pass/fail counts, optional "Unknown" row | `true_value` |
| `percentage` | Distribution table, color-coded rows | `warning_threshold`, `critical_threshold` |
| `version` | Version distribution, optional status coloring | `current_versions` (list) |
| `text` | Value frequency table | — |
| `date` | Days-until-expiry, color-coded by proximity | `warning_days` (or `thresholds.cert_warning_days`) |

**Where the tabs come from (2.11).** `EASheets` (`Engine/EASheets.swift`) writes each `custom_eas` tab and the EA Warnings tab from the newest `ea-results` snapshot (rows `{definition_id, device, ea_name, value}`, matched to `column` by `ea_name`, trimmed and case-insensitive), so a workbook needs no CSV for them; `EASheetWriter` holds the five typed layouts. The date tab's Serial column is filled from the newest `computers` snapshot by a computer name only one Mac has, blank otherwise. An entry with no rows gets an EA Warnings row: "Not defined in Jamf Pro" (no match in the `computer-extension-attributes` snapshot), "Defined in Jamf Pro, no values collected", "No values collected" (no definitions snapshot) or "No column configured". A snapshot that exists but cannot be read is a `[warn]` line naming the kind and, for each EA without rows, a warning row "snapshot unreadable: <kind> — <reason>" (never "No values collected"). With neither results nor definitions, no EA tab is written. Config Doctor checks each EA against the same snapshots: `custom_ea.<name>.ea_results` rows (`customEAResultRows`: pass, or warn for an undefined or empty EA, never fail), and the accuracy family's parse health assesses each EA's collected values against its type.

### Charts config

```yaml
charts:
  enabled: true
  save_png: true
  embed_in_xlsx: true
  historical_csv_dir: "snapshots"   # dated CSV snapshots for trend charts
  os_adoption:
    per_major_charts: true          # OS adoption chart on the Charts tab (on when absent)
  compliance_trend:
    enabled: true                   # false leaves the mSCP/STIG band trend out (on when absent)
  device_state_trend:
    enabled: true                   # managed/unmanaged + stale counts over time
```

Charts require `columns.operating_system` (OS adoption) and `compliance.baselines` or
`compliance.failures_count_column` (the mSCP/STIG donuts and band trend, which charts the first
baseline with data from dated `ea-results` snapshots through `MSCPChartDataBuilder`).

**Retired 2.10:** `charts.compliance_trend.bands` and the "Compliance Band Distribution" chart it
drove are gone. That chart tested each day's compliance percentage against failure-count bands and
plotted 1.0 for the band it landed in, so it never showed device counts; the mSCP/STIG band trend
covers it with fixed bands. `bands` is a retired key (`ConfigSchema.retiredKeys`), so `ChartsConfigWriter`
drops it on the next Customize save.

**Chart images (2.12).** `ChartRenderer` draws every workbook chart and PNG from one `Layout` per
chart (title, legend rows wrapping downward, y-axis title, plot, x labels, footnote; no two share a
band). `lineChart` and `barChart` take a required `ChartYAxis` (`.count`: whole round steps with
room above; `.percent`: 0–100, growing only past 100); x labels are calendar days in the summaries'
own zone (`chartCalendar`), one label per day; one day of history draws as points or a column with a
note. The OS chart is `OSAdoptionChart`: majors named from the cached SOFA feed, an unreported
version as its own bar, and "on the latest release" by `SOFAFeedService.isCurrent`, so it agrees
with the OS-current figure. `ChartRendererTests` checks the layout for overlaps and decodes PNGs;
`JRC_CHART_PREVIEW_DIR=<folder> swift test --filter ChartRendererTests` writes one of each chart.

### branding config (2.9)

`BrandingConfig.sanitizedAccentColor` is the one accent every
report uses (the workbook, all three `HtmlReport` builders and Config Doctor): `#RRGGBB` or
`#RGB`, ASCII hex checked per character, anything else becomes `#2D5EA2`, so a typed value
cannot break the workbook's styles XML or the report's CSS;
`Workbook.rgbFromHex` widens `#RGB`. `HtmlReport.sanitizedHexColor` was removed.

`branding.logo_path` (`ReportLogo.load`, placed by `ReportEngine.generate` on the workbook's first tab after `sheets` has ordered them; before 2.11 it sat on the CSV tabs) is tilde expanded and, when relative, the workspace's; it is read through `BoundedFile` up to `maxLogoBytes` (2 MB), which opens it non-blocking and requires a regular file on that descriptor (no FIFO, device or directory), and must be a PNG. A logo the workspace names (a relative path, or an absolute one inside it) must also resolve inside it, so a symlink swapped in for it is refused. Outside the workspace it is refused in the `isSensitiveAbsolutePath` folders (system and credential folders, `/tmp`), but needs no `allow_absolute_paths`, since logos have always been read from anywhere. A value the shared-config pin holds back is no logo. A warning prints the value through `ConfigSchema.displayText`.

---

### Swift App Architecture

The macOS app lives in `app/`: every source file is in the `JamfReports` library target, and the
`JamfReports` executable is the three-line `JamfReportsMain` target that calls `runJamfReports()`.
The split exists for SwiftUI previews, which Xcode 27 does not render from an executable target in a
package; the `JamfReportsKit` library product only gives Xcode a scheme to preview with.
Build target: macOS Sequoia 15 or later, Swift 6 strict concurrency, Apple silicon only —
the shipped `.app`/`.pkg`/`.dmg` are arm64-only; Intel Macs build from source.

#### Key services

| Service | Purpose |
|---------|---------|
| `WorkspaceStore` | `@Observable` per-profile state. Sidebar chip switches the active profile; every screen re-routes to that workspace's data. The status bar shows `statusLine`, which is `globalStatus` (a screen's own message, set and cleared by that screen) else `collectStatus` (set by `beginCollect(for:status:)` for the tier refresh, heavy-tier refresh, first collect, self-remediation and catch-up, cleared when the last collect ends), so a screen finishing cannot blank a running collect's line. A reload from disk (Fleet Overview) writes neither the line nor a toast. **Fleet Overview (unreleased)** shows the active workspace only (`WorkspaceStore.loadFleetOverview`, `FleetWorkspaceOverview`): its issues (`fleetProfileIssues`), tiles, stability trend and summary details, read from that profile's summaries alone, reloaded when `fleetOverviewLoadKey` (demo mode and the sidebar profile) changes. Its platform sections (`PlatformOverview`, `PlatformOverviewSection`; also on the School Overview, from the School summaries) draw one card per platform word in the newest summary's `osMajorCounts`: devices reporting a version, the OS breakdown and each major's share of its platform per day over the last 12 weeks (no point on a day the map or the platform is missing, 0 for a major absent on a day the platform was measured, the newest 4 majors drawn and the rest pooled as Other; the version bars end in one "<platform> N or older" bar holding the same pooled majors), and for macOS the model families, `osCurrentPct` and `actionItemsP0`; `mobile.osCurrent` and `jailbroken` cover every mobile device and show once, in their own card. "View all" opens Computers or Mobile Devices, or School Devices on School, unfiltered. `FleetDeviceMapTile` now draws only the two last-seen tiles. Two workspaces can be different Jamf Pro servers, so no screen lists, averages or drills into several; cross-workspace figures exist only in the report-group exports (`FleetReportEmitter`, `FleetWorkbookEmitter`). "Open in Jamf Pro" links come from `consoleURL`; a Platform API profile has none (`consoleServer`: auth method `platform` or a `*.api.jamfcloud.com` host), because its URL is the gateway, not a console. |
| `CLIBridge` | `Process`-based async wrapper for `jamf-cli` and `ReportEngine`. Streams stdout/stderr live to the Runs screen. All report generation uses the native Swift engine; no Python subprocess calls. The GUI "Run now" button goes through `TickRunner.spawnNow`, which spawns `JamfReports --tick --now <label>` detached under the tick lock and streams its output back. `collect` runs inside the tick lock (`CLIBridge+TickLock`), and `CLIBridgeError.tickLockHeld` replaced `csvMissing`. `explainExit(_:operation:)` (nonisolated static) maps a jamf-cli exit code to a plain-language cause + remediation (3→re-auth/401, 5→privileges/403, 6→throttled/429, 4→404, 1→network/per-command); used by every view that surfaces a non-zero exit instead of a bare number. In DEBUG, `ExecutableLocator.locate("jamf-cli")` (top of `CLIBridge.swift`) returns nil in an XCTest process, so no test launches the jamf-cli installed on the Mac running it, matching CI, which has none; other binaries resolve as before. Pipe output is rebuilt into whole lines (`UTF8LineSplitter`, one `PipeLineReader` per pipe) before `onLine`: CRLF splits with the CR stripped, invalid UTF-8 becomes U+FFFD, and a line over 1 MB is emitted in chunks. The binary's fingerprint is its size, inode, mtime and ctime from one `stat()` (`JamfCLIIdentity`), checked again right before the onboarding PTY launches. |
| `CLIBridge+TickLock` | (2.9) Every GUI collect holds the tick lock (#226 5c), so a `--tick` wake and a manual collect never overlap. `CLIBridge.collect` runs inside `holdingTickLock`, which `claim()`s `.tick.lock` (a kernel `flock`; the `TickLockHold` descriptor lives in the hold), heartbeats it every 5 minutes (`TickLockHold.heartbeat`, which gives the lock up after 6 hours), and releases it when the hold ends; if another live process holds it, it throws `CLIBridgeError.tickLockHeld` before the auth probe and nothing is queued ("A scheduled run is in progress — try again when it finishes", shown as an info toast, not a failure: `WorkspaceStore.collectFailureToast`). Report runs also hold the lock (`HoldPurpose.generate`, `CLIBridge.holdingGenerate`): `runCollectThenGenerate` takes one hold across collect, narrative and every format, refusing with `CLIBridgeError.generateInProgress` when another hold is active ("A report is being generated — try again when it finishes", the same refusal wording and count as a collect refusal; `RefreshCoordinator` and automatic collectors apply the same gate). **One collect runs at a time in the app, for any profile** (2.9): `holdPurpose` (`collectRunning`, `holdsTickLock`) records the hold, checked and set with no suspension between, so a second `holdingTickLock` throws `CLIBridgeError.collectInProgress` ("A refresh is already running — try again when it finishes", the same info toast and no Run History entry; `CLIBridgeError.isCollectRefusal` is the one test for both refusals). Nothing nests a hold, so a hold inside another is refused too. A jamf-cli install or update (`JamfCLIInstaller.update`, purpose `.toolUpdate`) holds the same lock: it is refused with the reason in `UpdateResult.refused` while a collect runs here or a scheduled run holds the lock, every collect is refused with `.toolUpdateInProgress` ("jamf-cli is being updated") while it runs, and a tick queues behind it. No button is disabled while a collect runs: each view's in-flight flag covers only its own button, so a refused click shows the toast. A lock file that cannot be written logs and runs the collect anyway (a tick needs the same file). Read-only commands (`device`) take no hold; writing commands (`collect`, `generate`, `html`, `backup`, `--scheduled-run`) take it via `CLIRun.exclusively`, and `--tick` takes it via `runScheduleExclusively`, exiting `TickRunner.queuedExitCode` (75) when held. The automatic collectors (`defaultRemediationCollector`, `defaultCatchUpCollector`) wrap their `CollectRouter.run` in `holdingTickLock`; `runTierRefresh`, `runHeavyTierRefresh` and `runFirstCollect` (and so the health strip's Collect now) ask `manualCollectMustWait()` first, which reads `CLIBridge.collectRefusal()` and the store's own in-flight marks for every profile (`isAnyCollectInFlight`), so a refused button touches no state and records no Run History entry; `automaticCollectMustWait` stands down for a collect on another profile too, and self-remediation and catch-up do so before claiming their hour or day; `RefreshCoordinator` treats any collect refusal as nothing attempted (no backoff); `ExistingCLISetupFlow`, Device Lookup, the Generate sheet, Overview Generate and Trends Archive reach the same refusal through the bridge. A generate run that has not reached its collect does not count as one. `tickLockHeldRecently(now:)` (held, or released less than one wake plus a minute ago) keeps `refreshAutomationHealth` from calling a schedule the held lock turned away overdue. `CLIBridge.tickLock` is injectable so no test touches the real lock file. |
| `WorkspacePaths` | Typed, profile-validated path constants under `~/Jamf-Reports/<workspace>/`. All path construction goes through here, starting at `workspaceURL(for: WorkspaceID)` (2.12). A fixed subfolder (`automation/logs`, `backups`, `_archive`, `automation/hosts`, and `state`, `sofa` and `summaries` under the data and chart-history folders) goes through `confinedFolder(_:under:)`: the root is resolved first, then each component is `lstat`-checked and a symlink is refused (`PathError.symlinkedSubfolder`), so a peer on a shared folder cannot redirect it; `confinedFolderOrWarn` logs one `[warn]` naming the folder. `runHistoryDir`, `stateDir`, `summariesDir`, `ScheduledRunRecorder`, `DayMarker`, `MetricAlertLedger`, `SharedWorkspace`, `BackupMaintenance`, the backup run, retention's default `_archive`, the sofa cache, the snapshot kind folders (`saveSnapshot`, `saveJSONSnapshot`, `writePatchReleaseDates`), the `Generated Reports` fallback and the default `archive` folder use it. The same helper confines `_fleet-reports` (under the workspaces root), the per-kind folders below an archive root (checked only when a snapshot is due, so a protected folder neither warns nor holds back the day's retention marker), and the device-detail cache (under the data folder, so it follows `jamf_cli.data_dir`; a refused cache folder still gives a live lookup with no cache read or written, and a cache under the old fixed `jamf-cli-data/<kind>` folder is read, never written, when the new one has none); a refused one logs one warning and writes nothing, and the fleet log opens with `O_NOFOLLOW|O_NONBLOCK` and refuses anything but a regular file. A `DayMarker` or ledger whose `automation/` folder is refused keeps its file in `Application Support/automation-fallback` instead (`AutomationStateFile`: named by a SHA-256 of the resolved workspace path and the file name, 0600, atomic), so the overdue card, the hourly re-collect and the metric alerts run once per day or hour, neither muted nor repeated on every pass; Config Doctor warns (`automation.folder_refused`) and the health banner says so (`AutomationHealthModel.automationFolderRefused`, below shared config), and Run History logs are still not written through the link. |
| `ProfileService` | Validates profile names (`isValid`: every name jamf-cli accepts except those `ProfileName.problem(with:)` names — empty, a control character, a leading or trailing space, or too long; jamf-cli names are free text and have no rename), marks profiles the app cannot use (`unusableProfiles(in:)`: unsupported names, and a spelling that shares a `ProfileName.folderKey` with an existing folder of another spelling, or, with no folder yet, with the lowercase or first-listed spelling; the folder rule is `caseVariantWorkspace`'s, so discovery never offers what collect refuses), resolves workspace URLs (`workspaceURL(for:)` validates the name into a `WorkspaceID`), discovers local profiles by decoding folder names; a folder's owner is its own name and the copy test reads `EnvironmentProfiles.namedOwner` (2.12). `discoverLocal` drops a profile only named as another workspace's `protect.profile` (`droppingPairedProtectProfiles`: it has no `config.yaml` of its own and is not in `keeping`), so the sidebar, schedules, catch-up and all-profiles runs never see a Protect connection as a workspace; Jamf School profiles stay listed, since `school_cli` makes the recording workspace the School one. `EnvironmentProfiles.read` is the one reader of `profiles:` (and of `protect`/`school_cli` without it) for the Data Sources card; `droppingPairedProductProfiles` drops its `connectedProfiles`. **Product (unreleased):** `JamfCLIProfile.product` (`JamfCLIProduct`: pro, protect, school, securityCloud, unknown) comes from `derivedProduct`, first answer wins: the profile's `product:` key in jamf-cli's config file (`config list -o json` has none; `security` on a `platform` profile is Jamf Pro, since `security setup` on a Platform API profile keeps its auth method and jamf-cli still serves `pro`), then the auth method (`apikey` is School, `security` is Security Cloud, `platform` is Pro), then the host (`*.protect.jamfcloud.com`, `*.jamfschool.com`), then Pro when the file was read, else `.unknown` (handled as Pro). The file is read by `readConfigFile` (`ProfileService.jamfCLIConfigFileURL`: `$XDG_CONFIG_HOME/jamf-cli/config.yaml` when that variable is absolute, else `~/.config/jamf-cli/config.yaml`; `BoundedFile` 1 MB, relative indentation, only name/url/auth-method/product/scope-ID keys kept, none logged; nil in a test process). `droppingPairedProductProfiles` drops a Protect or Security Cloud login even when it has a folder or is active, except a Protect login that is the Protect-only environment of its own folder (`ProfileService.isProtectOnlyWorkspace`, P8; `neverAWorkspace` is the one test at discovery, `runnableWorkspaces`, the Add sheet, all-profile runs and Config Doctor) (the folder is never touched; `WorkspaceStore.activeProfile` moves to the workspace whose slots (`connectedProfiles`: Platform API, Protect, Security Cloud) name it, and Config Doctor's `protect.profile_folder` suggests removing the folder, and its `protect.profile_product` warns when `protect.profile` names a known non-Protect login); `runnableWorkspaces` never runs one and, since P5 (D24), runs any profile only once it has a workspace folder; the sidebar menu lists workspaces only (`WorkspaceStore.workspaceMenuProfiles`, plus the active profile), while `WorkspaceStore.profiles` keeps every discovered profile for first-launch routing. A single-profile schedule that names a Protect login by hand is not checked. `JamfCLIProfile.platformLevel` (environment, tenant, organization) comes from the `config list` IDs and, for organization, is confirmed against the file. **Profiles not in an environment (P5):** `UnassignedProfilesCard` (`Views/UnassignedProfilesCard.swift`, Data Sources after the Environment card; hidden in demo mode and when empty) lists `AddSheetDiscovery.load(currentWorkspace:).unassigned` (read off the main actor, reloaded in `sourceChanged()`) and adopts nothing itself: its button posts `.showAddSheet`, whose "Profiles jamf-cli already has" section does the setup (R2). |
| `ProfileName` | (2.8.3) The one mapping from a jamf-cli profile name to disk. `pathComponent` (folders and file names) percent-encodes only `%`, `/`, `:`, control characters and a leading `.` or `_`; `labelComponent` (schedule labels) encodes everything outside ASCII letters, digits, `_` and `-`, so a `.` in a label is always a separator (S-03). Both are unchanged for names valid before 2.8.3, so no workspace folder, label or status file moved; report file names changed only for a name with `--` or a trailing `-`, which the old `ExportNaming.sanitize` rewrote. `name(fromPathComponent:)`/`name(fromLabelComponent:)` accept only the canonical encoding; `folderKey` is case-folded NFC (APFS folds `ß` to `ss`); `name(fromListElement:)` reads `%2C` in comma lists; `shellWord` quotes a name for copyable commands and `profileOption` writes `--profile=<name>` for a dash-leading one. Never put a raw profile name into a path, file name, label, displayed path or shell hint. `ProfileService.localOnlyWorkspaces` skips a folder whose config records another profile (a copy). |
| `LaunchAgentService` | (2.8.0: writes nothing — see `ManagedAutomation`/the ticker below) `parse`/`installedLegacy` read a legacy `~/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.*.plist` for one-time import into `ScheduleStore`; `lastScheduledFireDate` steps a cadence's calendar-interval entries backward to the most recent fire before a given time (used by both the tick's due check and the dead-man switch); `healthInputs(schedules:statusProfile:now:)`/`filterHealthInputs` build the dead-man switch's per-schedule inputs from each schedule's status file; `archiveAndRemove(labels:includingManaged:in:archiveDir:bootout:loadedState:accept:)` is the one removal of a legacy plist (the R5 retire, the import's managed labels, the consolidation card): it opens the folder once with `O_DIRECTORY|O_NOFOLLOW` (a link there refused) and `<label>.plist` exactly through it (`openat`, `O_NOFOLLOW`, a regular file with one link, read from that descriptor up to `documentLimit`), requires its `Label` to be the label and `accept` to take the bytes (else `declined`), keeps one whose `LimitLoadToSessionType` is present and not `Aqua` alone (`launchctl print gui/<uid>` answers for no other domain), refuses the ticker's own label always and a reserved managed label unless `includingManaged`, copies it (webhook URLs scrubbed, `notifyLabels` names them) to `AppSupport/archived-launchagents` (`archivedAgentsDir()`; 0700 through `makeOwnerOnlyFolder`, a link refused; the file 0600 through `AtomicInstall.write(exclusive:)` and read back, or an earlier copy of the label with the same bytes reused; per Mac, never under a possibly shared workspaces root; earlier builds wrote `<workspaces root>/_archived-launchagents`, which the 2.13 per-Mac sweep moves here (see **Legacy residue (2.13, W9)**)), then removes it with `unlinkat` on the held folder only when `bootout` answered 0 or `loadedState` (`launchctl print`) answered `notLoadedExit` (113; bootout answers 5 both for not loaded and for a real error, W9 PR 0), the held folder is still at its name and the file there is still the one opened (`fstatat` device and inode) holding the bytes read. A call that timed out (`LaunchctlCall` nil) or any other answer keeps it, in `rejected`, with the cause it hit in `causes`. The defaults are `LaunchAgentService.launchctl` (30 s, nil in a test process). |
| `LaunchAgentWriter` | (2.8.0: no plist writing, no `launchctl` — see the ticker below) `label(for:)`/`isValidLabel`/`isValidComponent`/`sanitizedSlug` compute and validate the reserved label format — `isValidLabel` also gates every legacy plist during one-time import (`LaunchAgentService.parse` rejects a `Label` that fails it); `calendarIntervals(for:)` parses a cadence string ("Daily 06:20", "Mon 07:00", "Weekdays 09:00", "Day 15 06:20") into calendar-interval entries, shared by the tick's due check, `jamf-reports schedules add`'s validation, and the dead-man switch's expected-fire computation. |
| `ScheduleStore` / `ScheduleRecord` | (2.8.0) Per-machine JSON file at `~/Library/Application Support/JamfReports/schedules.json` (0600, atomic writes) holding hand-built schedules — never in the workspace, which may be a synced team folder. `ScheduleRecord` is a lenient (`decodeIfPresent`) Codable projection of `Schedule` (mode/tiers stored as raw strings so an unknown future value decodes and is skipped rather than failing the whole file); `toSchedule()` converts back. Its `workspace`, `allWorkspaces` and `excludedWorkspaces` (2.12) keep the JSON keys `profile`, `allProfiles` and `excludedProfiles`. Managed schedules are never stored — `ScheduleRecord.init?(schedule:)` returns nil for a label `ManagedAutomation.owns`. `load`/`save`/`upsert`/`remove` each re-read the file, so the GUI and the tick process never clobber each other's edits with a stale copy. |
| `Connection` / `ConnectionStore` | (2.10) One Jamf Platform API credential and the jamf-cli profiles registered from it. jamf-cli holds one environment (or tenant) ID per profile, so reaching several environments with one Jamf Account integration is one profile per ID sharing the client ID and secret, and `config list` does not show which profiles share one. The app records the grouping itself in `AppSupport.directory()/connections.json` (per Mac, 0600, atomic, lenient `decodeIfPresent`, every method re-reads; a corrupt file is moved to `connections.json.broken-<stamp>`), never in a workspace. A `Connection` is `id`, `name`, `region` (`us`/`eu`/`apac`/`other`), `level` (`environment`/`tenant`), `members` (`profile`, `scopeID`, `label`, `product` `pro`/`school`/`unknown`), `createdAt` and `unconfirmedProfiles` (names Add environments registered that the check did not confirm, `ConnectionStore.noteUnconfirmedProfile`, cleared by `addMember`; decoded leniently, so an older file reads as none); it holds no secret and no client ID. Collect, pins, schedules and Run History stay keyed by profile name; a profile is in one connection. Scope IDs are sensitive like tenant IDs: never logged, and `connections.json` is not bundled; `DiagnosticBundleService.scopeIDs(profile:)` adds the IDs of the profile's sibling members to the redactor seed. `OnboardingFlow.applyConnectionCheck` records the profile on a validated Platform API setup (`accepted` is `pro`, `noJamfPro` is `unknown`; an existing member keeps its connection and label). `ProfileService.connectionGrouping(profiles:connections:)` is the one pure grouping: a member whose profile is no longer discovered is left out (the store keeps it), sections follow `createdAt`, profiles in none come last. `WorkspaceStore.connectionGrouping` feeds the sidebar workspace menu (a `Section` per connection, items show the member label). Demo mode reads no store and groups two demo profiles (`DemoData.connections`). **Connection card (Data Sources).** `ConnectionCard` (`Views/ConnectionCard.swift`, in `SourcesView` after the health card) shows for a member of a connection and, through `ConnectionCardState.resolve`, for a Platform API profile in none ("Start a connection": `ConnectionStarter.start` records it as the first member, taking the region from the profile's server and the ID and level from jamf-cli's config text through `DiagnosticBundleService.platformScope`, else a blank ID that Update credentials for all skips). It lists each member (label, profile, product, whether a workspace exists) with Add environments, Update credentials for all, Rename (`ConnectionStore.rename`: display only, the profiles and workspaces keep their names) and a per-member Remove (`removeMember(profile:)`: only the grouping changes, the jamf-cli profile and workspace stay). `ConnectionCredentialsModel` (`Services/`) is the one engine behind Add environments and Update credentials for all, over `ConnectionCredentialsSheet`; every outside effect (jamf-cli lookup, registration, `ConnectionCheck`, workspace creation, the store) is a `Dependencies` closure, so tests launch no jamf-cli (`liveDependencies` is the real set). Registration is onboarding's: `OnboardingFlow.registerPlatformProfile` (the PTY `config add-profile`, stdin wiped, output redacted of the secret and client ID) is what `registerPlatformGatewayProfile` calls too, `createWorkspaceFolders(for:)` is what `createWorkspace` calls, and `createJamfCLIOnlyWorkspace` writes the "skip CSV mapping" minimal config.yaml and confirms its keys in `SharedConfigPin` (a config.yaml already there is kept). `ConnectionEnvironments` is the pure half: `parse` (one `<id> [label]` per line), `slug`/`profileName` (`<connection-slug>-<label-slug>`), and `plan`, which refuses an ID that is unusable as a flag value, listed twice or already a member, and a name that is invalid, exists, differs from a profile or workspace only by case, or repeats within the paste. Per ID the sheet registers, then runs `ConnectionCheck`: `accepted` creates the workspace and adds the member (product `pro`; a failed workspace still adds the member and says so), `noJamfPro` adds nothing and offers Add Jamf School workspace, `rejectedID` and `undecided` add nothing. Only a profile in `unconfirmedProfiles` (and in no connection, with no workspace, Platform) is registered again with the same label (`isLeftoverPlatformProfile`); any other existing name, a Terminal-made profile included, is refused as not made by this app. The app has no remove-profile call, so a profile registered for an ID that was not added stays in jamf-cli and the row names `jamf-cli config remove-profile <name>`. The secret lives in the model from `setSecret` until the run ends or the sheet closes (`clearSecret` overwrites it; the sheet cannot close while a run is in progress), is never logged and is never stored. Update credentials for all re-registers each member with its own ID and the connection's region and level, then checks it; `accepted` refreshes the member's product, and a member with no recorded ID is skipped with a reason. In demo mode the card shows the demo connection and every action is disabled with `DemoData.liveOnlyHelp`. |
| `TickScheduler` / `TickState` / `TickLock` | (2.8.0) `TickScheduler.due(schedules:state:runNowLabels:now:)` is the pure "what should run now" decision covering managed, hand-built, and legacy-imported schedules alike: a schedule is due when its most recent calendar fire (the same backward-stepping matcher the dead-man switch uses, see `LaunchAgentService` above) is later than its last recorded start, gated by the `runsAtLoad` catch-up rule (`snapshot-only`/`jamf-cli-full` catch up from any missed fire; `jamf-cli-only`/`backup` only within the last 15 minutes) — plus any label with a run-now marker, and a same-day retry for a collect-mode schedule whose run failed or came back incomplete (`ScheduleRunOutcome`: `incomplete` is what Run History reads as Partial, `retryCouldHelp` decides the retry and defaults to it; `succeeded` is exit 0 and not incomplete, `endsRetries` is exit 0 and nothing a retry could fetch): 1 h, then 2 h, then 4 h after the previous start, then hourly until local midnight while `summaryMissingToday` (2.11; `summaryMissing(for:profiles:now:)` in `App/Tick.swift`: a collect-mode schedule whose tiers include refresh or inventory, or every tier, with a Jamf Pro or Jamf School workspace that has no `summary_<today>.json`, `SummaryJSONParser.hasSummary`) says today's summary is missing, unless the last run's `retryCouldHelp` was false (`TickState.retryWouldRepeat`; for a run that exited non-zero, `CollectHonestyWatcher.retryCouldHelp(profile:exitCode:since:)` is false only when every source that failed since the run started failed in a way a retry repeats), so a laptop off the VPN until 14:00 still gets its day; a new fire resets the sequence. **Daily catch-up (2.11):** a `runsAtLoad` schedule with a daily cadence (no weekday or day-of-month entry) pays a local day when a fire, catch-up or retry starts on it (the `startOfDay` of `lastStarted`, so DST-safe; one payment a day), and is due while today is unpaid and either the day of its latest fire is unpaid (`Reason.fire`) or this wake is the first after the Mac was off (`Reason.catchUp`, stamped as a fire): `TickScheduler.wasOff(lastTick:refusals:now:)`, more than `TickScheduler.offGap` (15 min) from `TickState.lastTick`, the previous wake that took the lock (`runTick` writes it after the decision), to the first wake since (the first refusal `.tick.blocked` records, else this wake), between two refusals (a run held the lock through a night's sleep), or from the latest refusal to this wake (a lid closed during a run); `TickLock.noteBlocked` writes `TickLock.Refusals` one per line, atomically: the first refusal, the latest, and the first after the last gap between two of them (a stamp from an earlier build has no gap). A stamp ahead of now reads as absent, and no `lastTick` (a file from before it) is no gap before the refusals. The non-catch-up window is measured from the first refusal since the last gap (`TickScheduler.nonCatchUpAnchor(refusals:now:)`; this wake when it follows a gap), so a refusal from the evening before cannot let a morning backup run late. A Mac on 08:00-17:00 with an 18:00 fire runs at 08:00, one asleep 23:00-07:00 runs at 07:00 (the tick cannot tell sleep from shutdown, and losing a day is worse), an always-on Mac waits for its fire. A daily schedule's retries never cross local midnight; a weekly or monthly one keeps its three backoffs across it. A Run now writes nothing to `TickState` (it pays no day and ends no retry); a marker whose label is due anyway runs under the due reason, and `TickLoop.runDue(runNowLabels:)` clears it once the start is saved, whichever reason runs. Every other schedule is due when its latest fire is later than its last scheduled start. A retry of a multi-profile schedule runs only the profiles whose last outcome says a retry could fetch something (2.12; `TickState.profileOutcomes`, one `ProfileOutcome` per profile: `exit`, `incomplete`, `retry_could_help`, `started`, `finished`, from `runSchedule`'s per-profile watcher; `DueRun.skipProfiles` is the rest: with any profile a retry could help, the others; with none, the clean ones, so the backoffs still retry a failure that repeats; `TickScheduler.runProfiles` is the loop and runs everything when the skip set would leave none; a profile with no outcome runs; a run's outcomes drop any profile it did not consider (removed, excluded, no jamf-cli profile); a Run now, a fire and a catch-up run every profile, and a fire or catch-up clears the outcomes before its run so a run that dies cannot leave yesterday's to decide today's retry; an outcome that does not decode reads as none; a retry's outcome is judged over all profiles, merged with the ones it did not run, so the label's stamps and retry count stay per label); the outcomes are per Mac in `tick-state.json`, not in the workspaces' status files, which a peer Mac sharing the folder also writes; a retry runs `collect` with the once-a-day full-collect guard off (`ReportEngine.isSameDayRetry`, set by the tick); a `lastStarted` more than `SharedWorkspace.clockSkewTolerance` ahead of now reads as never started. `TickState.dayFirstStarted[label]` is the first scheduled start of the local day `lastStarted` is on (retries and continuations restamp `lastStarted`; absent reads as it): `TickScheduler.fireAnsweredFrom` returns the earlier of the fire and that start for a daily collect whose fire's day a start paid, and the health reader measures a finish from it, so a finish before the paying start never answers for the day; the due decision does not read it. `TickState` persists per-label "last started" and "last succeeded" stamps plus the retry count at `tick-state.json` (the spec called for the status file, which has no start time). `TickLoop.runDue` (`App/Tick.swift`) runs the due list: a start stamp that cannot be written skips only that schedule and is rolled back in memory so a later save cannot record it, a success stamp that cannot be written is logged, neither stops the schedules after it or the overdue digest, and either makes the tick exit 1 (logged to the `schedule` category, since the agent's stderr goes nowhere) and records a failed "Background item" run in Run History that says why. `TickLock` is a kernel lock on `.tick.lock` (2.9): `claim()` opens it (`O_NOFOLLOW`, 0600), takes `flock(LOCK_EX|LOCK_NB)` and returns `.acquired(TickLockHold)`, whose open descriptor IS the lock, so two claimers can never both win, the kernel frees it when the holder exits, and a Mac that slept mid-run keeps its lock on wake (mtime no longer decides). A held lock is `.heldElsewhere`, so a 300-second wake never piles a second run on top of a long collect; a file that cannot be opened or written (a symlink included) is `.writeFailed`, not "held": the tick exits 1 with an `[error]` line and records a failed "Background item" run in every workspace's Run History. The file is never unlinked (a second inode would give a second lock); `TickLockHold.release()` empties it and closes the descriptor. The holder's pid is still written there so `isHeldByAnotherLiveProcess()`, the read-only probe the automatic collectors and the toast guard check (`CLIBridge.tickLockHeldElsewhere()`), can answer without acquiring; `staleAfter` is only that probe's "assume stale" heuristic. The probe also tells a reused pid from the holder: `claim` writes the holder's process start time (`sysctl` `KERN_PROC_PID`, `kp_proc.p_starttime`; `proc_pidinfo` is private API and answers 0 for another user's process) into the extended attribute `TickLock.startAttribute` through the held descriptor, before the pid, as `"<pid> <sec> <usec>"`, and `release()` removes it; the probe reads it with `getxattr(XATTR_NOFOLLOW)` and reads a pid with no process, a zombie (`p_stat == SZOMB`, which still answers `kill(pid, 0)`), or one that started at another time, as not the holder. A file with no attribute (written by 2.9.0), an attribute naming another pid than the text, or a start time that cannot be read keeps the pid-plus-`kill`-plus-`staleAfter` answer. The file text stays a bare pid, since a running 2.9.0 parses the whole file as one. `TickLockHold.keepingAlive`/`heartbeat(every:limit:)` touch the mtime every 5 minutes and, at 6 hours, give the lock up (release) so a wedged live run cannot silence the ticker, and the tick passes `onGiveUp` (`exitAfterLockGiveUp`, 2.11), which stops the jamf-cli it was waiting on (`CLIBridge.terminateRunningChildren`: SIGTERM, `timeoutKillGrace`, then SIGKILL; a child launched during the exit is stopped by its own launch site through `TimedProcessBox.isClosing`), records the reason in every workspace's Run History and exits 1, so a jamf-cli call that never answered ends with the process instead of running beside the next wake. A `--tick` or `--scheduled-run` run also hands jamf-cli the System Settings HTTPS proxy and bypass list as `HTTPS_PROXY`/`NO_PROXY` (`SystemProxy`, read once at start; a variable already in the environment wins; never in the GUI or the included CLI) (each collect kind runs once per run, so there is no repeat per kind to cap; the 60-minute `collectKindTimeout` per kind is what can add up past six hours); `CLIBridge.holdingTickLock` takes the same lock for every GUI collect (see `CLIBridge+TickLock`), and `wakeInterval` is the agent's 300 s. |
| `TickerRegistrar` | (2.8.0) Seam over `SMAppService.agent(plistName:)` (`register`/`unregister`/`status`/`openLoginItems`) so the tick loop, `WorkspaceStore`, and the dead-man switch run against `StubTickerRegistrar` in tests; `SMAppServiceRegistrar` is the real implementation, exercised only by an installed build (`isBundled` checks the running bundle actually ships the agent plist — a `swift run` binary reports `.unavailable`, not `.notRegistered`). `TickerStatus` is `enabled`/`requiresApproval`/`notRegistered`/`unavailable`. |
| `ScheduleImport` | (2.8.0) One-time (`UserDefaults` key `schedulesImportedV1`) move of legacy plists into `ScheduleStore`, run from `WorkspaceStore.applyAutomationPolicy`. Pure `plan(installed:unparseable:)` separates a parsed legacy `Schedule` into an importable `ScheduleRecord`, a managed label (the caller archives and removes those without asking — the policy already describes them), or leaves it reported as unparseable by name. A multi-profile plist scoped to a profile list or a name filter is refused (`Result.refused`, each with a reason, logged as a warning; the plist stays in `~/Library/LaunchAgents`), because the store keeps only "all profiles" and importing it would run it against every profile; `LaunchAgentService.parse` reads a `--profiles` flag whose names are all invalid as list-scoped, not as all. An existing store record always wins over an imported plist with the same label, so an operator's edit is never undone by a stale plist; a failed write leaves the flag unset so the next launch retries. |
| `TickRunner` | (2.8.0) Shared Run-now plumbing for the GUI and the CLI. `requestRunNow(label:)` drops a marker file under `~/Library/Application Support/JamfReports/run-now/` (the spec called for a workspace `automation/` dir; per-machine Application Support is what the run-now marker actually needs) so a run-now request is never lost if the current tick already holds the lock — the next wake consumes it. `pendingRunNowLabels()` lists the queued labels without deleting them; the tick drops a marker that names no schedule up front and clears each other one with `clearRunNowMarker(label:)` once that run's start is stamped and before it begins — never after it ends, since a run-now label is due unconditionally and a run that crashed the process would otherwise repeat on every wake. `spawnNow(label:wait:)` spawns `JamfReports --tick --now <label>` detached, either firing-and-forgetting (health-row button) or streaming its output and awaiting its exit code (GUI "Run now", `jamf-reports schedules run`). |
| `AppSupport` | (2.8.0) `directory()` resolves and creates (0700) `~/Library/Application Support/JamfReports` — the one place for everything that is per-machine state, never workspace data: the schedule store, the tick-state and run-now marker files, and the tick lock. In DEBUG, a test process with no `JRC_TEST_WORKSPACES_ROOT` and the real home gets its own `jrc-app-support-<uuid>` temp directory (`resolved(home:)`), one per process, so no test can read or take the real tick lock, schedule store or run-now markers. |
| `OnboardingFlow` | Orchestrates first-run: jamf-cli auth via PTY-driven `stdin`, profile creation, workspace init, first collect/generate run. Supports four connection flows: Jamf Pro OAuth2 (`config add-profile`), Platform Gateway (`config add-profile --auth-method platform`; the recommended connection for Jamf Cloud and no longer experimental, so the Compliance Benchmarks and DDM Blueprints screens unlock on the active profile's auth method alone (`WorkspaceStore.activeCLIProfile?.auth`) and `ExperimentalFeatureService` lists only Protect; the first-launch chooser's "Connect with Jamf Account" card sets `OnboardingFlow.pendingProConnectionType` to open on it; the gateway is one of three hosts, `GatewayRegion` (us, eu, apac; onboarding and Update credentials show a region picker, and a stored URL that is none of them shows as Other and is kept); the pre-GA `{region}.apigw.jamf.com` is retired and jamf-cli 1.28 refuses it by name — and the scope picker sends `--environment-id` (GA default) or `--tenant-id` (legacy); organization level is not offered because it reaches no data the app collects, and environment scope is the default (1.28+, below the floor)), Jamf Protect (`protect setup`), Jamf School (`school setup`; unreleased, experimental: the School step and Update credentials' School form hold the switch "Do you also have Platform API configured for Jamf School?" (`SchoolPlatformFields`, off by default) with a `GatewayRegion` picker, Tenant ID (`ConnectionEnvironments.isUsableID`), Client ID and a `SecureSecretField` secret; `schoolStdin` then answers jamf-cli's "Configure Platform API access for blueprints?" with `y`, the region number (`GatewayRegion.setupChoice`: 1 US, 2 EU, 3 APAC), tenant ID, client ID and secret instead of `n`, `schoolRedactedOutput` also removes the tenant ID, client ID and secret, and `clearSchoolSecrets` wipes the secret with the API key. Jamf School's Platform API is never a profile of its own: `school setup` is the only command that writes those fields onto a School profile, and it rebuilds the whole profile, so `config add-profile` and `platform setup` are never run on one. After a setup that sent them, `SchoolPlatformCheck` runs; see its row). Both `protect setup` and `school setup` save without trying the credentials and make the new profile jamf-cli's default, so `ProductSetupChecks` then runs `config set-default` back to the previous default, read from jamf-cli's config file (a note naming the command when it cannot, or when the file cannot be read) and one read the collect also makes (`protect plans list`, `school locations list`): a read that fails records no connection and shows jamf-cli's message, a timeout, a rate limit or a missing permission records it with a note. Protect is an optional "Add Products" addition (also reachable post-onboarding from SourcesView via `ProductConnectSheetView`, which is Protect-only); success wires `protect.enabled/profile` into config.yaml. Jamf School is never added to a Jamf Pro workspace (it gets its own, so both entry points show a line saying so): only the School onboarding path writes `school_cli`, with the workspace's own profile. Secrets: PTY stdin only, redacted output, cleared after use; every secret (both client secrets, the Protect secret, the School API key and Platform secret, `ConnectionCredentialsModel.clientSecret`) is held as `Data` and zeroed in place on every clear path (`Data.wipe()`), redaction matches its bytes without making a String (`OnboardingFlow.redacting(_:in:)`), and `OnboardingView` clears them when it goes away (a new Connect from the Add sheet rebuilds it); `SecureSecretField` reports a has-text Bool (never content) so the Continue button enables while typing. `runWithPTY` gives the child 120 s (`timeout:`) before it terminates it and throws `FlowError.processFailed("jamf-cli did not finish within N s")`, and writes `stdin` one line at a time, each after the child has printed something since the previous line or `ptyPromptGrace` (2 s) has passed, in the caller's order (not matched to prompt text). On first launch (`OnboardingView(onStartOver:)`, set by `ContentView`) Start over returns to the chooser: `startOver()` clears secrets and the chooser handoffs, removes the jamf-cli profiles the run added (`createdProfiles`, a name `config list` already had is never recorded, nor is one when the listing could not be read: `ProfileLister` returns nil, `ProfileService.listJamfCLIProfiles` is nil when neither `config list` nor the config file can be read, and `isNewProfile` then answers false) with `config remove-profile` and their connection record, and trashes the workspace folders it created (`createdWorkspaces`, `ProfileService.trashLocalWorkspace`); anything left is named in the error banner and setup stays open. **Finish choices (unreleased):** the First report step (every path: Jamf Pro OAuth, Platform Gateway, Jamf School; no new step) holds a "Run automatically" card, `AutomationChoiceFields` shared with `ExistingCLISetupView`, over `AutomationSetupChoice` (`automation`, on by default; `applied(to:)` is also what `ExistingCLISetupFlow.configuredPolicy` uses) and an optional webhook (`webhookProvider`, `webhookURL`, empty). `finishSetup(in:)` is async and, after leaving demo mode, writes the `notify:` block through `NotifyConfigWriter.save` (which confirms it in `SharedConfigPin`) only when `isWebhookUsable` (`NotifyConfig.isUsable`: https), then, when the choice is on and the stored policy is not already managed, stores `automation.applied(to:)` and runs `applyAutomationPolicy()` + `warnIfTickerNeedsApproval()`; an already-managed policy is left exactly as it is and an unticked choice changes nothing. A store in demo mode applies neither (the card is disabled); the URL is never logged. |
| `ConfigService` | Reads and writes `config.yaml` within a profile workspace. `save` rewrites only `managedTopLevelKeys`, as before, and since 2.9 also: (1) it keeps what it can read back, a security agent or custom EA entry is the entry as read with the editor's values set on it (`source`), so its other keys, their order and an earlier copy of a repeated key survive, and the blank lines and `#` comments between top-level blocks stay (`endOfTopLevelBlock`); (2) a `custom_eas` or `security_agents` value that is not a list is left as typed and named in the returned `ConfigSaveReport.keptBlocks`; (3) a save that would drop a `#` comment or a line the reader did not read inside a block it rewrites first copies the file to `config.yaml.bak-<yyyyMMdd-HHmmss>` (`backUp`, newest five kept, a copy with the same bytes is reused) and names it in `ConfigSaveReport`; onboarding and `jamf-reports scaffold --out` back up the file they replace the same way, and every copy is scrubbed (`scrubbedForBackup`): `notify.url` and `output.timestamp_authority` read `url: ""` / `timestamp_authority: ""` plus a comment naming the host (no scheme, so no webhook pattern matches it; the `https://<host>/…` form 2.10 to 2.12 wrote is left as it is, so a scrubbed copy scrubs to the same bytes), any other copy of either URL text becomes `<removed>` (only for an http(s) address with a host, so `url: "none"` removes nothing else), and the dedupe compares the scrubbed text, so a restore needs both entered again (`backupOmissions` names what was left out for the `scaffold --out` note); (4) `load` returns a `ConfigFileStamp` (modification date, size, SHA-256 of the text) and `save(ifUnchangedSince:)` throws `ConfigError.changedOnDisk`, writing nothing, when the file no longer matches it (a sync provider that only restamps the mtime still matches by digest); the Config screen offers Reload; (5) it writes LF, not doubled CRLF. `columns` and `mobile_columns` are retired top-level blocks (2.11; the Columns tab is gone and `ConfigState` holds no column mapping): a save removes every whole-block retired key (`ConfigSchema.retiredKeys` paths of one segment: `columns`, `mobile_columns`, `school_columns`, `collect_cadence`) through `dropRetiredKeys` and `YAMLCodec.encode(removingTopLevelKeys:)`, after the `config.yaml.bak-` copy, and names them in `ConfigSaveReport.removedRetiredKeys`. Int-typed custom-EA keys are omitted when empty or non-numeric, never `key: ""`, and a key a type does not use is removed from the entry. `WorkspaceStore.saveConfig` returns the report. |
| `ConfigEAAdopter` | Appends proposed Extension Attributes (`ProposedEA`, with `EATypeGuess.guess`, the one type guess, in `Services/EATypeGuess.swift`) into `config.yaml` as `custom_eas` and/or `security_agents` in one load/save (`adopt(eaProposals:agentProposals:connectedValues:)`); per-section case-insensitive column de-dup. `adopt` returns `(eas, agents, report: ConfigSaveReport)` and reports 0 added for a `custom_eas`/`security_agents` block left as typed (not a list). Backs the "Adopt as" picker of `CSVEAWalkthroughSheet` (2.11), which lists the EAs jamf-cli collected (`CollectedEACandidates`) from Extension Attributes › Adopt EAs… and Data Sources; a `ProposedEA`'s `column` is then the EA name `ea-results` rows carry. A CSV is a one-time import from the same sheet (an open panel; `csv-inbox` is no longer read) and only proposes columns. |
| `CollectedEACandidates` | (2.11) Pure: one `CollectedEACandidate` per EA name from the newest `ea-results` and `computer-extension-attributes` snapshots (newest by filename stamp, conflict copies excluded, `FileManager.newestJSONFile`). Carries values only, never a device name. Type: a DATE definition is `date`; an INTEGER is `percentage` when every value fits 0-100, else `text`; a string goes through `EATypeGuess.guess` over the values alone (the name would misread "Enrolled Via DEP" as a date). `sampleValue` is the most common value (the default `true_value` and connected value). A definition with no rows is `hasNoValues`; `alreadyTracked` compares the name with `custom_eas`/`security_agents` columns case-insensitively and the sheet leaves those out. |
| `ConfigSchema` | (2.9) The keys the app reads, taken from the decoder's own `CodingKeys` (a key the decoder learns is known here with no second list), plus the keys read outside the decoder, listed by hand in `tree`: `output.allow_absolute_paths` (`WorkspacePaths`), and `html.track_history`/`history_file` (`HtmlReport`). `unknownKeys(in:)` walks `ConfigLoader.rawMapping` depth first and returns each key the app does not read as an `UnknownKey` with the one known key within two edits (case-sensitive; nil on a tie), after `misnames`, a table of the wrong names CLAUDE.md's "Actual key names" lists (`os_version` → `operating_system`, ...; keep the two in step). The walk does not descend into an unknown key or a value of the wrong shape. `displayText` is the one filter for text taken from the file (control and format characters removed, 60 characters / 240 scalars), used by every row and screen that shows file text; a value is never shown for an unknown key. Config Doctor lists each unknown key (capped at 20) and the From config.yaml tab lists them all; a key in `retiredKeys` is an `UnknownKey` with `retiredSince` set, worded as retired (see the jamf_cli config section), not as unknown. A new `CodingKeys` case needs no edit here; a key read outside the decoder does. |
| `ConfigEditedKeys` / `ConfigFileSections` | (2.9) The Config screen's read-only **From config.yaml** tab (`ConfigTab.fromFile`, `ConfigFromFileTab`). `ConfigEditedKeys.paths` is the set of key paths the app's screens write, read off the code that writes them (`ConfigService.apply` on a probe state, and the `apply` of `ChartsConfigWriter`, `HTMLReportConfigWriter`, `NotifyConfigWriter`, `AIConfigWriter` and `SecurityPolicyConfigWriter`), so a key added to an editor joins the set with no second list. `ConfigFileSections.build(fromYAML:)` returns what the file holds that those writers do not: `fileOnly` (keys the app reads that no screen edits, by top-level key, last copy of a repeated key, capped at 200 rows), `unknown` (`ConfigSchema.unknownKeys`) and `skipped` (the `YAMLCodec` parse notes, as `Line N: …`), each capped at 50. A value under a key whose path contains `url`, `token`, `secret`, `password`, `key` or `webhook` shows `(set)` or `(empty)`; nothing else is shown beyond `displayText`. `ConfigFileReading.read` reads the file itself, never in demo mode, and the tab re-reads on Reload and when selected; the other tabs keep what they loaded. |
| `ConfigDoctorService+LegacyResidue` | (W9 PR 2, unreleased) Read-only rows for what earlier installs left, built only when `includeProbes` is true and never `.fail`: `backup.pro_on_shared_storage` (warn: backups whose manifest has a Jamf Pro part, on shared storage while `backup.pro_on_synced_storage` is not allowed; count and newest date), `snapshots.csv_exports` (`computers_*.csv` under `historical_csv_dir`), `workspace.old_diagnostics` (`<workspace>/diagnostics/`), each suggest on local and warn on shared storage, and `automation.legacy_plist.N` (warn, one per prefix plist in `~/Library/LaunchAgents` except the `.tick` label, reserved labels included; reason from `ScheduleImport.plan`, and a `launchctl bootout gui/$UID <path>; mv <path> ~/.Trash/` hint). They list through bounded folder reads (500 entries, `N+` when cut) and write nothing. `csvInboxRows(workspace:shared:)` warns on shared storage and calls the files inventory exports; `workspaceContinuityInputs` also takes the `workspacesRootPath` of the pre-2.11 CLI's `jamf-reports.plist` domain as a candidate root. |
| `ConfigDoctorService` continuity family | (2.7.0) `evaluateWorkspaceContinuity` — the only doctor family about a *valid* workspace rather than a broken one. Reports when more history for the profile sits under another root (the shape of a workspace move), and when a workspace is new so settings are defaults. Both `.suggest`: only `.fail` rows reach the run log, so neither can turn a healthy scheduled run red. Silent on an established workspace, and silent about a leftover folder holding *less* history than the live one — otherwise it nags forever after a successful move. |
| `ConfigDoctorService` unknown-key / reader / value rows | (2.9) Three families that read config.yaml whether or not it decodes (a misspelled required key is the likeliest reason it does not). `unknownKeyRows` (`config.unknown_key.N`, warn, capped at 20; the value is never shown, it can be a webhook URL), `readerRows` (`config.parse_note.N`, warn, capped at 20, plus `output.allow_absolute_paths`, `html.track_history`, `html.with_workbook` and `notify.heartbeat` when typed as something other than a boolean), and, for a config that decodes, `valueRows` (`ConfigDoctorService+Values`): each typed value the app replaced, clamped or ignored, saying what was typed and what the app uses (notify provider and detail, an unusable webhook, retention that can never remove anything or an archive folder it refuses, shared-workspace and HTML limits clamped, `collect_skip` entries that cannot be skipped, sheet names that match no tab, dates not `yyyy-MM-dd`, thresholds at or below 0 or inverted, custom EA keys that do not fit the EA's type, alert rules that are off or have a non-numeric lookback, colours that are not hex, an unknown `ai` tier). All warn, never fail: a typo must not turn a healthy scheduled run red. `securityPolicyRows` is the security_policy section's. Text from the file reaches a row only through `ConfigSchema.displayText`. |
| `ReportPeriod` | (2.7.0) Resolves a reporting window against snapshot dates that exist. Two kinds: rolling (4/12/26/52 weeks) and calendar (last full month/quarter, or explicit). Each boundary records the date it resolved to and how far it moved; drift past `driftThresholdDays` (3) is marked, presentation-only. Returns nil when no snapshot falls in the window. `lastFullQuarter` is the CALENDAR quarter — a fiscal year shifts a quarter's number, not its boundaries, and the report never prints the number. |
| `PeriodMetricCatalog` | (2.7.0) Discovers what a profile can report on: `DailySummary` fields with data somewhere in the period, plus every EA present in `ea-results`. Nothing is declared in source — EAs are the most org-specific data in Jamf, so an org with none sees fleet metrics and nothing looks broken. A configured EA (`custom_eas.true_value` / `security_agents.connected_value`) becomes a match count; an unconfigured one a distribution. `looksLikeIdentifier` flags near-one-value-per-device attributes, requiring 8 reporting devices so a tiny fleet is not flagged by coincidence. |
| `PeriodReportModel` / `PeriodEAReader` | (2.7.0) Pure aggregation into start/end/change rows carrying real boundary dates. Percentage change is in PERCENTAGE POINTS (`+2.0 pp`); counts are signed integers. A metric unmeasured at a boundary reports no value, never 0. Distributions cap at `maxDistinctValues` (25), keep the most common, and record `omittedValueCount` — a shortened table that does not say so reads as the whole picture. |
| `PeriodReportEmitter` / `PeriodReportService` | (2.7.0) Four sheets: Summary (paste-ready, no caveats so a rectangular selection copies cleanly), Daily detail, Value distributions (only when an unconfigured EA is selected), About (drift and truncation notes). Filename carries the period via `ExportNaming`. Service is the thin IO shell; `defaultSelection` is fleet-metrics-only, so EAs are opt-in — their values can be usernames or serials and the workbook is meant to be forwarded. `cardinality(period:)` evaluates the identifier advisory at BOTH period boundaries (an attribute can be identifier-shaped at the start of the window and status-shaped at the end, or vice versa), ranking flagged-status first and the distinct/device ratio only as a tiebreak between two readings that agree on flagged-ness; before a period has resolved it falls back to the newest snapshot. `PeriodReportSheet`'s EA section caption names the sync provider when `output_dir` resolves under one, since an unselected EA's values can identify a device. |
| `ChartsConfigLoader` / `ChartsConfigWriter` | (2.7.0; in `Services/ChartsConfigStore.swift`) Scoped load/save of the two chart options the Customize screen exposes — `charts.save_png` and `charts.os_adoption.per_major_charts`. Same scoped-write pattern as `NotifyConfigLoader`/`Writer`, deliberately outside `ConfigService.managedTopLevelKeys`. `charts:` is a nested block (bands, `historical_csv_dir`, three sub-blocks), so the writer reads the existing mapping and sets individual keys — replacing the block would discard everything the screen does not model. Both options default to true so a workspace with no `charts:` block keeps pre-2.7.0 behaviour; `ReportEngine.renderChartSheet` reads an absent `per_major_charts` from `ChartsOptions.defaults` too (2.9), so the report draws the OS adoption chart exactly when the Customize screen shows the switch on. Before 2.7.0 both switches were view state only, and `save_png` had no consumer at all. |
| `SecurityPolicyConfigLoader` / `SecurityPolicyConfigWriter` | (2.9) `load(profile:)` is the best-effort read behind `WorkspaceStore.securityPolicy` (an undecodable config.yaml logs a warning and yields `.default`); `issues(profile:)` re-reads the file and returns a `SecurityPolicyIssue` for each typed level, weight, on/off value, block shape or key the decoder did not use as written (`used` comes from the decoded policy, so the two cannot disagree; an empty `used` is a key the app does not read). The writer is a scoped write like `ChartsConfigWriter`, outside `ConfigService.managedTopLevelKeys`, and writes ONE setting (`level(_:for:)`, `hardwareLevel(_:)`, `scoreFactors(_:)`) from what the file holds now, never from the caller's copy, so a stale copy, or one that fell back to `.default` because something else did not decode, cannot overwrite a hand-typed value; `edr_agent` (`edrAgent(_:)`; nil removes the key) names the `security_agents` entry the Overview's EDR card and `crowdstrikePct` follow, and `ConfigDoctorService.edrAgentRows` warns for a name that matches no agent (the loader's `issues` report a non-text value); `score_factors` is written as the whole list the Scoring tab edits (nil removes it, so the defaults apply; the save drops a retired `score_weights`), a save that changes nothing leaves the file and its comments alone, and a level write keeps `on_values`/`off_values` as typed (a comment inside the rewritten block is dropped, with a backup copy). Config › Scoring's "Security Score Factors" card (`ScoreFactorsCard`, `Views/ConfigScoreFactorsCard.swift`) lists the factors with today's share (`ScoreFactorsSnapshot`, loaded off-main and reloaded only when the list changes), their part of the score, a weight, Remove, "Add factor" and "Use defaults". |
| `ScaffoldService` | (2.11) Writes the minimal `config.yaml` a new workspace starts from (`writeMinimalConfig`: `jamf_cli`, `thresholds`, `output`, `charts`, empty `security_agents`/`custom_eas`; no `columns`, no `compliance`) and reads a CSV once for the one-time EA import: `readSample` and `proposeEAs` feed `CSVEAWalkthroughSheet`, and `jamf-reports scaffold --csv` writes the proposals as `custom_eas` (`writeConfig(to:eas:profile:)`) with no column mapping. Onboarding's workspace step writes the minimal config (`OnboardingFlow.createJamfCLIOnlyWorkspace`, a config.yaml already there is kept) and creates no `csv-inbox/`; there is no CSV mapping step. So does every other new workspace: `ReportEngine.initializeWorkspace` (from `CLIBridge.ensureWorkspace`, the existing-profiles setup and the Overview's Initialize) writes the same file, never `config.example.yaml`, which the app bundle no longer carries; agents, EAs and compliance come from setup and Config Doctor.  |
| `TrendStore` | Loads `summary.json` snapshots from `snapshots/computers/summaries/`; feeds the Trends screen charts. `.managedDevices` is labelled "Computers" (the raw value stays; "Managed Computers" until 2.13, though it counts every computer record, managed or not): the Mac count (`totalDevices`) only, no value on a day with no Macs, one series; mobile devices are their own metrics (`mobileManaged` and the rest, see **Mobile summary and Trends (2.11)**). Every device-count metric (`Metric.isDeviceCount`: Computers, active, stale, and the mobile counts) gets a y-axis fitted to its data (`TrendsView.deviceCountAxisTop`, top at least 10). The hero and the metric pills read a change through `TrendChange`: percentage points with one decimal for a share or score, whole devices (with the relative change, hero only) for a count, coloured by `Metric.polarity` and not at all when the change rounds to nothing. **Per-agent history (2.9):** after `apply`, `backfillAgentCoverage(profile:)` (a second phase, so the first paint does not wait) runs `resolvingAgentCoverage` off-main: a summary without `securityAgentCoverage` takes it, and `crowdstrikePct` when that is missing, from the newest `ea-results` snapshot stamped that local day (sync-conflict copies and manifests excluded, a snapshot salvaged from a truncated file not used), as a share of that day's `totalDevices`. Nothing is read when no agent is configured or nothing is missing; only the newest `agentBackfillMaxDays` (21) such days are read; each snapshot is decoded once per app session (`AgentBackfillCache`, keyed by profile, day, file name and the agents' configuration). A real snapshot can be about 13 MB and decodes in about 0.5 s in a debug build (about 0.1 s of it the coverage pass). |
| `DeviceInventoryService` | Reads cached jamf-cli JSON snapshots from the workspace; it reads no CSV (2.11: a dropped `csv-inbox/` export is no longer merged). `parseDate` is the one reader of a device timestamp (ISO 8601 with or without a fraction of any length, then the older date forms): Computers, `StaleDeviceService` and Offline Outreach's Last Contact all use it (jamf-cli writes `.712`, `.71` and `.7` fractions; a second parser that rejected them left Last Contact "Unknown" beside a real Days Since). `DeviceRecordMerger.upsert` also normalises each record's macOS version through `OSVersionName`. **Identity (2.9):** rows join on stable identifiers, never a name alone: a row joins a record when they share a Jamf ID, management ID, UDID, Platform ID or serial and no identifier both carry differs (one serial on two Jamf records stays two, as does one Jamf ID with two serials); among several fits a shared non-serial identifier wins, then the name, else the row is left out. A row with no identifier joins the one record with its name, is kept as its own Mac when none has it, and is left out when several do; left-out rows are counted per source in a Computers warning (counts only). The `computers` snapshot supplies `id`, `udid`, `general.managementId` and the serial. `ea-results` rows carry only a device name, so the joins that read them by name (mSCP per device, the period report's EAs, Overview recent activity, risk's agent check) cannot tell two same-name Macs apart (open finding). Its private `latestFile` picker excludes `manifest.json` — `ReportEngine` writes the manifest *after* the snapshot, so it always sorts newest and enabling `jamf_cli.require_manifest` would otherwise resolve every kind to it and read zero devices. Only `DevicesView` and `StaleDeviceService` read this. **2.7.0:** snapshots are ordered by the filename stamp with the same sync-conflict filter as `newestJSONFile` (`FileManager.newestSnapshot`) — mtime only tiebreaks files that carry no stamp at all. `sourceDates` (the Computers freshness chip row) uses the filename stamp. |
| `DeviceCorrelation` / `ProtectProCorrelation` | (unreleased, epic #283) Places a row from another product on a Jamf Pro computer by identifier, for the Protect screen's "Jamf Pro match" card. `DeviceCorrelation(records:).match(_:)` takes a probe record carrying only identifiers and applies `DeviceRecordMerger`'s rule without merging: a candidate shares an identifier and no identifier both carry differs; a value on more than `maxRecordsPerSharedIdentifier` records joins nothing; a strong (non-serial) fit beats a serial-only one; one fit is `matched`, none `unmatched`, several `ambiguous` (not counted), no identifier `noIdentifier`; a name never decides. `ProtectProCorrelation.build(protect:pro:)` maps Protect's `uuid` to `udid` (unverified against a tenant) and `serial`, counts the four outcomes and lists the Protect computers not in Jamf Pro and the Jamf Pro Macs no matched row claimed; each Jamf Pro Mac is claimed once, and a later row that matches a claimed Mac is counted in `duplicates` (2.12), not `matched`, and leaves `matchedShare`'s denominator, while an ambiguous row claims nothing, so its candidates stay in `proWithoutProtect`; `ProtectComputerRow.osString` is built from jamf-cli's `osMajor`/`osMinor`/`osPatch` (it sends no `osString`), as the Protect Computers sheet does, and `computers_captured.json` is a fixture in the captured row's shape; `load` reads the newest `computers` snapshot alone (`DeviceInventoryService.cachedComputerRecords`; nil when none, demo mode uses `DemoData.outreachRecords`). On a Jamf School workspace (2.11, Experimental) `load(school: true)` matches against the newest `school-devices` snapshot instead (`build(protect:school:)`: `udid`, then `serialNumber`, through the same rule, identifiers compared lowercased; nil when there is none), sets `inventory` to `.jamfSchool`, and lists only Macs (`os` starting `macOS`) as School devices without Protect, since iPads cannot run it; the card reads "Jamf School match" with an Experimental line, and "Jamf Pro match" on Jamf Pro. Design: `docs/superpowers/specs/2026-10-18-security-cloud-and-device-correlation-design.md`. |
| `OverviewLayout` / `OverviewCustomizeSheet` | (2.8.1) Which Overview sections show and in what order: `OverviewSection` (AI insight, managed devices, score cards, macOS distribution, mobile devices, top failing rules, security agents, recent activity, workspace status; raw values are persisted, never rename one), persisted app-wide as JSON under `com.jamfreports.overviewLayout` beside the score-card selection (`com.jamfreports.selectedScoreCards`). `parse` is lenient: an unknown section is dropped, a section added later joins a saved layout at the end, shown, and garbage falls back to `.standard` (declaration order). `rows(_:pairable:)` pairs adjacent half-width sections (macOS distribution, mobile devices, top failing rules) only when both have content. **Composition (2.12, mobile spec M4):** `EnvironmentComposition` (`Models/EnvironmentComposition.swift`: macs only, mobile only, mixed, unknown) is read from the newest daily summary (`totalDevices > 0` is Macs; the `mobile` object or a `mobileDeviceCount` above 0 is mobile devices; an absent count is no evidence, never a count of 0; a day with no Macs reads as mobile only only when the summary before it (from everything loaded, `TrendStore.newestTwoSummaries`, not the range) had none either, as mixed when it had Macs, and as unknown on a first day, because the writer also gives `totalDevices` 0 to a mixed fleet on a day its Mac sources are past `max_cache_age_hours` (limit: two such days running read as mobile only; the durable fix is the writer leaving `totalDevices` unmeasured); neither is `unknown`, which keeps every Mac section offered and draws no mobile one). `OverviewSection.availability(in:)` returns `.shown` or `.leftOut(reason)`: on a mobile-only environment macOS distribution, top failing rules, security agents and recent activity are left out ("No Macs in this environment."), the Mobile Devices section is left out where the latest summary has no mobile devices, and the Overview does not draw a left-out section, read its data or show an Unavailable notice for it; Customize lists it greyed with "Left out: <reason>". `Metric.isOffered(under:in:)` offers a Mac card unless the environment is mobile only and a mobile card only where mobile devices exist (never in demo mode, whose history has no mobile series). `OverviewScoreCards.shown` is the cards the Overview draws (`WorkspaceStore.shownScoreCards`): the saved selection that is offered, or on a mobile-only environment where none of a non-empty selection is, the mobile defaults (`mobileOSCurrent`, `mobilePasscode`, `mobileSupervised`, `mobileDataProtection`); the stored selection is never rewritten by filtering, and the first edit made while the defaults stand in (`setScoreCard`, `moveScoreCard`) adopts them into it. The `mobileDevices` section (`MobileOverviewCard`, from `MobileSummary.overviewTiles`) is the spec's four lines and nothing more (M-D1): Devices (every mobile device by type from the summary's `mobileFormFactorCounts`; a summary without the map shows the managed count), OS current and Passcode compliant (share plus `met of of`), and Needs attention (jailbroken + unmanaged + update errors, each absent part contributing nothing, left out at 0), which opens the Health Audit (M5 gives it an anchor on the Audit mobile card). A share no device reports is a dash with "Not reported", never 0%. The header button opens Mobile Devices. The section reads the newest summary, not `OverviewLiveData`; the live reads wait for the trend store to load (`WorkspaceStore.summariesLoaded`), so a mobile-only workspace never starts the Mac reads. On a mobile-only environment the last shown score card's switch is held on (`OverviewScoreCards.isLastOnMobileOnly`, refused by `setScoreCard` before anything is adopted, with a note to turn off Show Score Cards under Sections instead), so the defaults never stand in again behind the person's back. Demo mode derives the section from the same 25 devices the Mobile Devices screen lists (`DemoData.mobileSummary`). `FleetInsightInput.fleet` adds the mobile facts when the summary has the `mobile` object. The sheet (Overview header "Customize", or the pointer card on Customize Reports) edits both lists; it hides the AI card on a Mac that cannot run it and says why a section or score card has nothing on the active profile. `OverviewUnavailable` carries that reason plus the screen that fixes it, which the Overview renders as a notice with a button and a Hide action instead of an empty or invented card. The sheet also lists one card per configured agent that is not the EDR agent (`WorkspaceStore.agentMetrics`). A metric drill-down with no values says "No data yet" and shows no previous figure or change (`MetricDetailFigures`), never 0.0%. |
| `OverviewLiveData` / `OverviewLiveDataLoader` | (2.8.1) What the Overview's data-driven sections show on a live profile; demo mode keeps `DemoData`. `load` is a nonisolated `async throws` function that runs off the main actor in the view's `.task(id:)`; a profile or section change cancels it between section reads (`CancellationError`) and a read whose profile or sections went out of date is dropped. It reads only the visible sections: macOS distribution from the newest `inventory-summary` (versions counted through `OSVersionName`, so `26.7` and `26.7.0` are one row) plus SOFA currency (nil share without a feed, not 0%); top failing rules from Compliance Benchmarks (the first benchmark only, never summed across benchmarks) or else the configured baseline's failures-list EA in `ea-results` (read through `FailedRuleList`; each rule counted once per Mac; the subtitle counts the Macs the card read, `failingRulesReportingMacs`, which leaves out a Mac whose cell holds a status instead of a list); security agents via `SecurityAgentCoverage`, as a share of the latest summary's device count; recent activity from `DeviceInventoryService`, most recent check-in first, with a failed-rules count only from the failures-count EA (a record without one shows a dash, never PASS). Each section missing its input gets an `OverviewUnavailable` naming the collect or config step. It also reloads after the Overview's Refresh, first collect, heavy-tier refresh and generate, and on the app-wide refresh-active-tab notification. |
| `SecurityAgentCoverage` | (2.8.1) Per-agent coverage from `ea-results`: Macs whose value contains `connected_value` (case-insensitive) and does not read as off ("Not Installed" is not connected; see the security_agents format section) over Macs reporting any value. A row with a computer id or serial counts once per id; a row with neither (jamf-cli's `{definition_id, device, ea_name, value}` rows) counts as its own Mac, so Macs that share a computer name are no longer merged. A blank `connected_value` counts any value as connected, here and in `RiskScoringService.SecurityAgentCheck`. The Overview card's share is over the latest summary's device count, the denominator of the summary's EDR figure (`OverviewLiveDataLoader.agents(_:overFleet:)`), and reads "N of M Macs"; until a summary loads it is over the Macs ea-results knows about. The single definition behind the Overview's Security Agents card, the daily summary's EDR figure and the HTML report's Security Agent Health section: `ReportEngine`'s summary builder now writes `crowdstrikePct` from the first `security_agents` entry with a name, over the whole fleet (a Mac with no value counts as not connected), and leaves it nil when no Mac reports the column (2.9: the agent is the one the score counts as EDR, and every named agent's coverage is recorded beside it as `securityAgentCoverage`). Before 2.8.1 the jamf-cli writer left it nil, so the EDR score card and Trends series were empty on every jamf-cli profile. |
| `FleetInsightInput` / `AIInsightCard` | (2.9) One seam for every on-device insight. `FleetInsightInput` (`title`, `focus`, `facts`, `notes`) is what a screen hands the generator: aggregates only, never a device, user or host name. A `Fact` is a state phrase with a `Value` (`percent`, `count`, `number`, `text`), an optional `prior`, a `Polarity` (`higherIsBetter`, `lowerIsBetter`, `neutral`) and, for a device share, a `complement` ("not encrypted"), so a share always reads with its other side. A change reads in words, "up 0.1 pp vs prior, better" (percentage points for shares, whole numbers for counts, one decimal for numbers; "better" or "worse" only for a fact with a good direction), and is taken between the rounded figures the line prints, so equal printed figures read "unchanged vs prior"; `FleetInsight.tenths` is the one rounding. `FleetInsightInput.instructions` (ungated, so tests read it) is the session text: severity follows a line's own better/worse verdict, never the direction of a number (fewer stale devices is a downward trend and an improvement), and the model names only the metrics the lines list (no device age). A builder whose facts carry no `prior` sends `FleetInsightInput.noEarlierDataNote` so one snapshot is not read as a trend: `.fleet` without a previous summary, `.posture` always, `.audit` without a previous audit. `promptContext(maxApproxTokens: 1_500)` renders title, focus, one line per fact, then the notes, cut on a line boundary (4 characters a token); `fieldLimit` caps any one field at 200 characters; dates pass `safeDate`. Builders, one per screen: `.fleet(current:previous:)` (Overview), `.trends(metrics:points:label:)` (`TrendStore.swift`, Trends, over the screen's own series and range), `.audit(findings:drift:)` (`AuditView.swift`, severities, categories, up to 10 findings by check name only, and what changed since the previous audit; resolved findings counted, not named), `.posture(.security / .compliance)` (`CompliancePostureService.swift`, the counts the asking screen shows, following the workspace policy so a hardware-encrypted Mac with FileVault off reads as a warning, never as unencrypted; the warning definition is sent only when a warning fact is, and the per-macOS rows name the oldest and newest major in the fleet). `TrendSeries.Metric.polarity` is the one good direction per metric, read by both `.trends` and the Trends colours (`TrendChange`); `.trends` words the stale count as "devices with no recent check-in". `AIInsightCard(title:idleText:provenanceText:input:)` is the one view: it hides itself where `AIInsightCard.isOffered(demoMode:)` is false (not macOS 27, or demo mode) and while `ai.enabled` is off, so an absent card adds no gap. A finished stream's last bullet is cut back to its last complete sentence (`FleetInsight.endingOnSentence`; streamed partials show as they arrive), and the corner label is `AIInsightCard.badgeText`, plain text because `Kicker` upper-cases. |
| `ReportLibrary` | Lists generated reports from the folder `WorkspacePaths.readableReportsDir` returns for the profile (`output.output_dir`, or `Generated Reports` in the workspace when that is refused), plus its archive. A file is listed only if it resolves inside the workspace or that folder. |
| `GenerateSheet` / `GenerateSheetState` | (2.9) The Reports screen's **Generate…** button (`ReportsView.showGenerate`) opens `GenerateSheet(profile:bridge:onGenerated:)`, which replaced the Generate HTML button; the view had no presenter before. It picks a template (Full Instance, Executive, Operational, Compliance, Asset, Security Posture, School, or Custom with any `SheetID`s, `CustomSheetGroup.allGroups` lists every `SheetID` once), formats (XLSX, HTML, PDF, CSV, CSV folder), an output folder, Collect fresh data (off by default when the snapshots are fresh: `applySnapshotFreshness` uses `SnapshotFreshness.evaluate`, a choice the user made stands) and an optional Health Audit first. `request()` reads the controls once into a `Request`; `perform(_:profile:onLine:collect:narrative:generateAll:)` runs `CLIBridge.runCollectThenGenerate` (collect when asked, then the AI narrative, which reads the snapshots that collect wrote, then every format; a refused or failed collect generates nothing and says why). `CLIBridge.generateAll` no longer takes `collectFresh` and no longer falls back to cached data after a failed collect. The School template routes the workbook to the School generator and skips the narrative. With `html.with_workbook` on, ticking XLSX also writes the HTML report (see the html config section); ticking HTML as well writes that one only. The CSV folder format (2.12; see the output config section) runs the workbook step and writes the workbook with it, also on a School workspace. Files go to `WorkspacePaths.reportsDir` (see the output config section), through `CLIBridge.reportFileURL`. The sheet cannot be closed while a run is in progress (`canDismiss`). A run starts only when `WorkspaceStore.generateRefusal()` is nil (no collect in this process for any profile, no tick holding the lock, no jamf-cli update), as the Overview's Generate Report checks too: a report made mid-collect read the day's summary beside replaced snapshots. There is no schedule form (the footer's "Save as schedule…" and `onSchedule` are gone). Demo mode disables the button. |
| `RunHistoryService` | Reads run logs from `automation/logs/`. A log's tail and the per-run summary beside it are read through `BoundedFile` (`readTail`, `read` with the link refused): a link, FIFO or oversize file at the name reads as no log, never blocks. `LaunchAgentService` reads a schedule's status file, summary and log tail the same way (`BoundedFile.documentLimit`, 1 MB), as `cachedJSONSnapshots` (`snapshotLimit`, 64 MB), the device-detail cache (`deviceDetailLimit`, 16 MB) and retention's `.retention-last` (`stateText`) do. Every other read of a snapshot, summary, cache or status file the picker chose is `BoundedFile.readLogged` (a link or a second hard link refused; the limit is the file's kind, `BoundedFile.limit(for:)`: `inventoryLimit` for `ea-results`, `computers` and the mobile kinds, `snapshotLimit` otherwise, `documentLimit` or `maxSummaryFileBytes` for status files and summaries; `inside:` takes the data folder as the caller holds it and refuses a kind folder that is a link): nil means not read, never an empty snapshot, with one event naming the file through `ConfigSchema.displayText` (none for a missing file). The newest-snapshot pickers return `dir` as given plus the entry's name, never the resolved target, and every listing of a kind folder (`FileManager.snapshotFolderEntries`, which the pickers use too) refuses a folder that is a link; retention skips a linked kind folder with one `[warn]`. A screen whose newest file is there but unreadable says so (`ProtectDashboardService.Snapshot.unreadableKinds`, the mSCP banner, the DDM header's dash, the HTML section's omission reason) instead of reading it as empty. `BoundedFile.openChecked` is the one opener for a reader that needs a handle (the report library's zip reads) and `BoundedFile.sha256Hex` hashes a report in chunks through it, once, for the manifest, the sidecar and the log line. The `Data(contentsOf:)` and `String(contentsOf:)` left are the app's own temp and staging files (the print job, jamf-cli's `--out-file`, a report's HTML before the PDF), the jamf-cli download, per-Mac state in Application Support, the bundled resources and the seed config a person names; legacy LaunchAgent plists read through `BoundedFile.read` (`documentLimit`, links followed). `BoundedFile.read(_:limit:followSymlinks:inside:)` (2.11) opens a trusted root (its own links, `/var` or a linked workspace, are followed), then the path below it with `O_NOFOLLOW_ANY` when not following links, and checks with `F_GETPATH` that the file it opened is inside the root, so a folder swapped for a link after validation is refused; a read that refuses links also refuses a file with a second hard link (`unreadable(EMLINK)`, logged by name); Devices snapshot reads and `StateFileStore` (root: the folder above `state`) pass one. Daily summaries (2 MB), the Backups manifest (read off the main actor), snapshot manifests (16 MB, `SnapshotManifest.maxManifestBytes`) and `ScheduledRunRecorder.isRunInProgress` (non-blocking, regular file only) read the same way. A row is dated at the run's start (the stamp in the log name, else the log's last write) and ordered by it. A log with no exit footer is `isRunning` while a recorder holds it open (`ScheduledRunRecorder.isRunInProgress`), shown as a RUNNING pill; with no footer and no holder it is interrupted, WARN as before. |
| `SnapshotArchiveService` | Manages dated CSV snapshot archives. |
| `SystemActions` | `NSWorkspace` file open/reveal, strictly bounded to allowed paths: the workspaces root, the default root, `~/Library/LaunchAgents` and `~/Library/Logs/JamfReports`, plus, when the caller passes a `profile` (`reveal`, `open`, `openFolder`, `isURLAllowed`), the folder `WorkspacePaths.readableReportsDir` resolves for it, so a report in a shared `output.output_dir` opens. That folder is read only for a path no fixed parent covers, and `reportsDir` never returns a system or credentials folder. A refused reveal/open (path outside the allow-list, or a non-web link) posts `.systemActionDenied` with a user-facing `userInfo["message"]`; `ContentView` observes it once and shows a toast, so a blocked action is never silently swallowed. |
| `YAMLCodec` | The reader and writer for `config.yaml`; one parse feeds the Config screen, the report engine's decoder (`ConfigLoader`, through JSON) and every scoped writer. Reader rules (2.9): any indentation, 2, 3, 4 spaces or a mix, reads as a 2-space file; a tab in the indentation reads as that many spaces; a key repeated in one mapping is read as its LAST value everywhere (`YAMLMapping.value(for:)`, `set`), and a Config screen save changes only that last copy; a list item written as a bare `-` with its contents underneath is read; `'It''s'` reads as `It's`; CRLF and a byte-order mark are dropped; a quoted `"true"`, `"false"` or `"null"` reads as a boolean or null, except where the decoder wants text (`true_value`), which `decodeConfig` re-reads as text and retries (at most `ConfigLoader.maxTextRetries`, 256, values, and fewer for a large file: about `maxRetryBytes`, 16 MB, of decoding in all, never fewer than `minTextRetries`, 8; past that the decode fails naming the next key). Not supported, and reported rather than guessed: a `|` or `>` block value (reads as the indicator, the lines under it are skipped), a `[` or `{` not closed on its line, list items with no key above them, a line indented differently from its block, a line with no `key: value`, a `---` after the first content line. Each becomes a `ParseNote(line:kind:)`, whose text never carries what the line said, shown by Config Doctor (`config.parse_note.N`, capped at 20) and the From config.yaml tab. `ConfigLoader.rawMapping(fromYAML:)` and `rawValue(at:in:)` give the typed document the decoder sees, which `WorkspacePaths`, `HtmlReport` and Config Doctor read instead of a second scanner. `\n` and `\t` are still not decoded inside double quotes (open finding), so the writer saves a value holding VT, FF, U+0085, U+2028 or U+2029 with a space in its place, since the reader would split the line there. Nesting deeper than `YAMLCodec.maxNestingDepth` (64) is kept as text or skipped with a `nestingTooDeep` note (2.9), and every read of a workspace's config.yaml (`ConfigLoader.load` and the readers in `WorkspacePaths`, `SharedConfigPin`, `ConfigService`, `HtmlReport`, Config Doctor and the diagnostic bundle) goes through `ConfigLoader.readData(at:)`/`readText(at:)`, which call `BoundedFile.read`: one descriptor opened non-blocking and checked to be a regular file (`LoadError.notRegularFile`, so a FIFO at the name cannot hang the read), read up to `ConfigLoader.maxConfigBytes` (4 MB) plus one byte (`LoadError.fileTooLarge`), the `config.yaml.bak` copies included, so a planted or growing file cannot overflow the stack or fill memory; each reader keeps its own failure handling. |
| `AppUpdateCheck` / `AppUpdateModel` | (unreleased) Reports a newer stable release of the app; never downloads or installs. `AppUpdateModel.checkIfDue` runs from `ContentView`'s launch task and `WorkspaceStore.startPeriodicRecheck`'s 30-minute loop, also in demo mode (GUI only: the tick, `--scheduled-run` and the CLI never check), at most once per `checkInterval` (24 h, `appUpdateLastCheck`), one ephemeral GET to `latestReleaseURL` (`api.github.com/repos/tonyyo11/jamf-reports-community/releases/latest`, which leaves out drafts and pre-releases), 15 s timeout, read through `collect` up to `maxResponseBytes` (1 MB), refused unless the answer came from `api.github.com` with HTTP 200. `release(from:)` also refuses `prerelease`, `draft` and any tag that is not plain `v<major>.<minor>[.<patch>]` (`stableVersion`); the release page is built from that version (`Release.page`), never taken from the answer. The comparison is `JamfCLIInstaller.compareVersions`, so a beta of the next version is offered that version's release, never the older stable one. `AppUpdateBanner` (under `GlobalHealthBanner`, also in demo mode) offers View release and Skip this version (`appUpdateSkippedVersion`); Settings → App updates has the switch (`checkForAppUpdates`, on when absent; `isForcedByProfile` shows a configuration-profile value as managed) and Check now. A failed check is a `[notice]` and a Settings line, never a banner. |
| `JamfCLIInstaller` | Auto-update check and installation via Homebrew. `update()` (Settings and the launch auto-update) runs inside `CLIBridge.holdingTickLock(purpose: .toolUpdate)`, so the binary never changes under a collect and no collect or tick starts under the install (see `CLIBridge+TickLock`). In DEBUG, `homebrewLinkedJamfCLI(using:)` returns nil in an XCTest process, so `currentInstallation()` launches neither `brew --prefix jamf-cli` nor the linked binary. A pre-release ranks below its release (`1.31.0-rc1` is below 1.31.0, so the version gates treat it as older); the final download host is checked after redirects, so a redirect off GitHub's hosts is refused; `checkForUpdate` and `performUpdate` probe off the main actor, and so do the version reads after a Homebrew upgrade or a GitHub install (`installedVersionOffMain`). Every brew, tar and unzip child runs through `runProcess`/`runProcessSync` with a limit (`brewTimeout` 300 s, `archiveToolTimeout` 60 s; `TimedProcessBox`): a child past it is terminated and the result reads "<command> did not finish within N s" (`failureText`), so a hung `brew update` cannot hold the tick lock for hours. After the exit, `ProcessPipeDrainer.finish` reads what is already in each pipe without waiting for EOF (a process the child left running holds the pipe open), up to `CLIBridge.timeoutKillGrace`. |
| `SecurityScoreCalculator` | (2.9) The weighted Security Score: Σ(weight × share) / Σ(weight) over the listed factors (`SecurityScoreFactor`, `security_policy.score_factors`) that have data, one decimal, graded by `SecurityScore.Grade`. `score(factors:measures:)` takes `SecurityScoreMeasure`s (passing over evaluated) keyed by `SecurityScoreFactor.key`; a factor with no measure, or one that judged no Mac, is `missing` and its weight drops out, and a weight of 0 is neither scored nor missing. `SecurityScore.parts` carries each scored factor's share, `points(of:)` its points. **Measures:** `SecurityScoreInputs.measures(for:fleet:sources:config:now:)` is the one place a factor is measured, for the daily summary, the Security Posture screen (`SecurityPostureService.Snapshot.scoreFactors`/`scoreMeasures`), the workbook's Executive Summary (a row per factor) and Config › Scoring: FileVault, SIP, Firewall, Gatekeeper from `SecurityFleetCounts.scoreMeasure(for:)` (a warning passes; not reported and the hardware rule's `ignore`d Macs are left out); Secure Boot (full security; not supported left out), bootstrap token (escrowed) and XProtect from the `computers` snapshot (`ComputerScoreFacts`, a lean decoder that never throws); `os_current` (at least the newest release of its major that came out `grace_days` or more ago) and `xprotect_current` (at least SOFA's newest, or that release younger than `grace_days`) against the cached macOS SOFA feed (`SOFAScoreFeed`, which reads every release's date and `XProtectPlistConfigData`; no feed is no data; a release dated more than a day ahead of now is ignored, since the feed is trusted on TLS alone: a major with only future-dated releases is unknown, and a future-dated XProtect release gives no grace); patch compliance from `PatchStatusService.fleetComplianceCounts`; checked in from `device-compliance` rows under `DeviceComplianceRow.isStale(atDays:)` (rows with neither a day count nor a stale flag left out); `mscp` from the named (or first) baseline's `MSCPComplianceService` pass share; each `agent` from `SecurityAgentCoverage` over the whole fleet (no data when no Mac reports it). `SecurityScoreInputs.load(dataDir:factors:)` reads only the snapshots the factors need; the summary writer passes the ones it already decoded. The summary also records `secureBootPct`, `bootstrapPct` and `xprotectPct` whether or not the score lists them, so alert rules on them can fire. `DailySummary.securityScoreBasis` is `SecurityScoreFactor.basis`: `id=weight` per scored factor in list order (`,`, `=` and `%` in a name percent-encoded), so a weight change is a definition change; a summary from before has the old metric names (`fileVault,sip,firewall,crowdstrike,mscp`), and one with none was scored on FileVault, SIP and Firewall alone. Two scores compare only on equal bases: `MetricAlertEvaluator.sameBasis` skips a `security_score` `drops_more_than` rule across a change, the period report withholds the change (`securityScoreDefinitionNote`), the HTML glance's change needs equal bases, the Overview card says "Not comparable" (`TrendStore.latestSecurityScoresComparable`), and Trends measures the pill's and the hero's change over the newest same-basis run (`TrendStore.comparableSecurityScores`) and names the date the definition changed (`TrendStore.securityScoreDefinitionNote`, labels from `SecurityScoreFactor.labels(inBasis:)`). |
| `SecurityFleetCounts` | (2.9) The one fleet count of the four controls under a policy: behind summary.json's P0/P1 and security score and the Security Posture screen. `build(totalDevices:onCounts:devices:hardware:policy:)` starts from jamf-cli's own summary counts (`on`; `notOn = total - on` is split by the device rows): the summary is the count and the rows only say which of its non-on Macs move. A Mac whose row reads neither on nor off for a control (NOT_COLLECTED, a blank, FileVault mid-transition, a firewall boolean the row never carried) is `notReported`, not a failure; rows measured off take their share of `notOn` first, then `notReported = min(unreported rows, what is left)`, and the rest lands in `fail`, `warning` or neither, by level. With no device rows nothing is unreported, and a fully measured fleet counts as it always did. Device rows then move hardware-encrypted Macs with FileVault off to the hardware level, capped at the measured-off count, so rows never override the summary. `p0` is nil without a FileVault count, as it always was. `scoreMeasure(for:)` counts a warning as passing; Macs the hardware rule drops at `ignore` leave FileVault's share, and when that is every Mac FileVault has no share that run (an `ignore`d control's factor is dropped by `resolvedScoreFactors`). `notReported` leaves that control's denominator in the score and in `nonFailingPct(_:)`, the share the workbook and HTML grade red/amber/green (a control with no Mac left has no share), and stays information only at `ignore`; `p0NotReported`/`p1NotReported` sum it for the controls P0 and P1 add up. "not reported: N" shows, only when N is above zero, on the Security Posture KPI sub-lines and Action Items captions, the Security Posture, Executive Summary and Compliance Posture sheets, the HTML security tiles and the posture AI insight. summary.json carries no field for it: P0, P1 and the score come from these counts and the per-control percentages stay the on share of every Mac. Computers, Device Security State and the CSV Security Controls sheet read the same rows and show the value neutral, so every screen now agrees. **Never inventoried (unreleased):** a Mac enrolled in MDM that has never sent inventory (`NeverInventoried`, `Models/NeverInventoried.swift`: a security or device-compliance row whose `os_version` is present and blank, or a `computers` item with no `general.reportDate` and no OS version; a row without the key is no evidence) still counts as a Mac and reports no control: `SecurityDevice.reading(of:)` is nil for all four, so it is `notReported` and the compliance proxy has nothing to judge; jamf-cli's summary counts such a Mac as Gatekeeper enabled, so when the fleet has one `build` caps each `on` at `total` minus those Macs minus the rows that read off (the one case rows override the summary; a fleet without one keeps jamf-cli's counts exactly). `onCount(_:reported:)` and `summaryPct(_:reported:reportedOn:)` give every reader of jamf-cli's on-counts (summary.json's four percentages, the Security Posture screen's KPIs, the workbook's Security Posture, Executive Summary and Compliance Posture sheets, the HTML security tiles) the capped count, nil (a dash) when no Mac reported the control; a percentage the cap does not change stays jamf-cli's. `recordFromComputer` blanks the four controls and the bootstrap token (Computers, risk), the Device Security State sheet shows its row with blank cells, and a device-compliance row of such a Mac (`DeviceComplianceRow.isNeverInventoried`: blank `os_version` and `last_contact`, no day count) is stale with age never (`staleInputs` sets `carriesDates`), overruling jamf-cli's `stale: false`, so the summary's stale count, Active Computers, the Check-in Health sheet and the `checked_in` factor agree with Computers, which already read a missing check-in in the `computers` snapshot as never. |
| `HardwareEncryption` | (2.9) Whether a Mac's internal volume is hardware-encrypted, for `filevault_off_hardware_encrypted`. `isHardwareEncrypted(appleSilicon:modelIdentifier:architecture:)`: a virtual machine (`VirtualMac`/`VMware`/`Parallels` identifier) is nil; then Apple silicon (`hardware.appleSilicon`, `arm64`, `Apple M…`), then `t2ModelIdentifiers` (a fixed list checked 2026-10-01), then a known Intel Mac is false; an Intel Mac with no model identifier stays nil (it could be a T2). `index(computers:)` keys `s:<serial>` and `n:<name>` and stores a key only when it is unambiguous (a name one computer has; a serial whose records all agree, since a logic-board swap leaves two records on one serial); `lookup` goes by serial when the row has one, by name only for a row with none. `index(dataDir:for:)` returns empty, and never reads `computers`, unless the policy uses the rule; a missing snapshot logs at info, an unreadable one warns. `DeviceInventoryRecord.merge` sets `hardwareEncrypted` to nil when two sources disagree. Every nil means the control's own level applies. |
| `RiskScoringService` | v3.5-parity 13-factor per-device risk scorer (2.11: the boot-drive factor is gone, since jamf-cli data carries no boot-drive figure; the mSCP failure count has no jamf-cli source here, so those factors are not fed from a record). Bands: Critical ≥20, High ≥15, Medium ≥10, Low >0, Clean = 0. Triggered factors carry remediation strings rendered in the DevicesView detail panel. `RiskScoringService.risk(for:agentCheck:policy:staleRule:)` is the one rating of a Mac: the Computers Risk pill, the detail panel, the Priority filter, the CSV Risk column and the inventory sort all read it (staleness is its `staleOffline` factor, judged by the workspace's `StaleRule` — `thresholds.stale_device_days` and `stale_basis` — not a fixed 30 days; patch failures have their own column and filter). |
| `ComplianceBandingService` | Buckets per-device failure counts into Pass / Low (1–10) / Med-Low (11–30) / Medium (31–50) / High (>50) / No Data. Reuses `ComplianceBand` from Models.swift. |
| `SecurityPostureService` | Reads `pro security report` snapshots into a single Snapshot the SecurityPostureView renders. |
| `CompliancePostureService` | Same data source as SecurityPostureService but derives per-device control-gap counts (0–4) for the compliance band donut. Honest "proxy for true mSCP failure count — configure an EA for full banding" callout in the view. |
| `PatchStatusService` | Reads `patch-status/` + `patch-device-failures/` snapshots; aggregates fleet compliance and groups failures by title for PatchView. `complianceCSV` renders a standalone Patch Compliance CSV matching the workbook sheet (formula-injection-neutralized). `parseCompliancePct` is the one parser of a title's "83%" text and returns nil for "N/A" or blank (never 0): the Patch screen shows a dash and sorts it last (`sortsBefore`), the workbook's Days Behind skips it, and the HTML patch chart and queue read the share through `patchTitlePct`, which drops it.  |
| `UpdateStatusService` | Reads the newest `update-status/` summary plus the newest `update-device-failures/` scan (2.8.0 — before that the scan directory was never read, so the failure tables stayed empty and the chip said "never" on jamf-cli-only workspaces). Totals come from the summary, failure arrays from the scan. A scan is told from a summary by either `error_devices` or `failed_plans` being present, `null` included: jamf-cli prints an empty list as `null` (a real server's scan has `"error_devices": null` on every run), and `UpdateFailuresReport` reads a `null` list as empty. A strict array made the whole scan undecodable, so the screen fell back to the summary shape ("Failure scan not run", chip "never"). Provides plan-state donut data, error device list, failed plans list for UpdatesView. The HTML report's Recent Failures reads the same snapshot through `HtmlReport.updateFailureRows`, which flattens the envelope into its failure rows; rows with no readable date sort after dated ones. |
| `PolicyHealthService` | Reads `policy-status/` + `profile-status/`; surfaces config findings grouped by severity and profile assignment failures for PolicyProfileView. |
| `ExtensionAttributeService` | Reads `ea-results/` + `computer-extension-attributes/`; computes per-EA devices-reporting counts and top-10 value distributions (EA data is custom and often legitimately sparse — the UI shows neutral counts, never a coverage %). Returns `.empty` Snapshot for empty content, nil only when no input URLs given. `Snapshot.definedEAs` (the definitions) and `reportingEAs` (names with a result row) are separate figures, because Jamf defines attributes `ea-results` never returns; the tiles and the header name each. |
| `StaleDeviceService` | Buckets DeviceInventoryService records into Recent (0–30d) / Offline (31–90d) / Inactive (91–180d) / Dormant (180d+) for OutreachView. |
| `ProtectDashboardService` | Reads `protect-overview/` + `protect-alerts/` + `protect-computers/` + `protect-plans/`: jamf-cli's flattened rows (see **jamf-cli JSON Shapes**), which the Protect row types in `JamfCLIDecoder` decode field by field, so a value of an unexpected type costs that field rather than the whole list. `isDetected` flag is true when at least one file decoded successfully (even to an empty array) — distinguishes "tenant doesn't run Protect" from "tenant runs Protect, just no current data". The severity counts are over open alerts only (`ProtectAlertRow.isOpen`: not Resolved or AutoResolved, a missing status counts as open), the rule the daily summary, the HTML Protect alerts section and the workbook's Protect tab colours share. `isConnected` matches Protect's `Connected` status exactly and backs both the connected KPI and the ProtectView rows. Plans (`ProtectPlanRow`, `telemetry` holding the configuration's name) surface in the ProtectView "Plans" card. `ProtectComputerRow` composes the screen's OS from jamf-cli's `osMajor`/`osMinor`/`osPatch` ("macOS 15.7.3", "macOS 15.7" at patch 0), else `osString`, else nil ("Unknown OS"); the workbook's Protect tab keeps its own "x.y.z" text. |
| `CLIDoctorService` | Runs `jamf-cli doctor --output json` for the active profile (v1.18+) and decodes `CLIDoctorReport` (resolved profile, credential-resolution state, HEAD connectivity probe). Derives a health verdict (healthy / credentials-unresolved / unauthorized / unreachable / no-profile). Mirrors `CapabilityService` (`@MainActor @Observable`, injected `CLIExecutor`, pure `nonisolated static parse`). Powers the SourcesView "Connection health" card. Distinct from `ConfigDoctorService`/`DoctorReport`, which diagnose `config.yaml`. |
| `CommandCatalog` | (2.12) Reads jamf-cli's own command list (`jamf-cli commands -o json`: one row per command path with its long flags, the Jamf Pro privileges it needs, `api`, `scopes`, `destructive` and `preview`), leniently: every field optional, a row that does not decode dropped, `aliases` and `flags` comma-separated text. `entry(for:)` finds a path by its own name, else by the one row whose segments match through aliases (`pro computers list` is `pro computer-inventory list`); two alias matches are no answer. A row's `flags` are the command's own long flags; jamf-cli's global flags (`--output`, `--no-input`, ...) are not in them. A row's `privileges`, `scopes` and `destructive` are Optional: nil is "lists none" or unknown (a malformed `destructive` is nil, never safe), and `privilegesListed(for:)` is nil for every `pro report` and `pro classic-*` row. `CommandCatalog.invocation(of:positionals:)` is the one reader of an argv (path, then long flags; `-p <name>` skipped, a bare `--` ends the flags). A decode failure is `CatalogError.notAnArray(reason:)`. **Help contract:** `CLIHelpContractTests` checks every command path and long flag the app issues against `Fixtures/jamf-cli/commands-1.38.0.json` (captured by `app/scripts/capture-jamf-cli-catalog.zsh`, refreshed by hand when the floor moves; tests never run jamf-cli). Its `AppCommand` enum lists each place that builds an argv, its `invocations` switch has no `default`, and `testArgvShapedLinesMatchTheEnumeration` pins, per source file, the count of lines outside the command matrices that look like an argv (`"pro", "<word>"` pairs; an argv whose command words come from a variable is missed), so a new builder fails until it is enumerated; a new builder goes through a static argument function, not an inline array. The `CLICommand` cases are enumerated through a test-local `CommandKind` whose `make` and `kind(of:)` switch without a default. The `--version` and `commands -o json` argvs are shared constants (`JamfCLIProbe.versionArguments`, `CommandCatalog.fetchArguments`). `pro device` runs on 1.38.0 but is missing from the catalog (`missingFromCatalog`, checked still absent). **Setup text:** the Jamf Pro privileges box in onboarding lists `collectPrivileges()` (`proPrivileges` over `collectArguments()`: the collect matrix, the benchmark listing, the device scan and the patch-definition walk; rows with product `pro` that the Platform API does not serve, so `compliance-benchmarks:read` is left out; it returns what the catalog `listed`, the commands with none `unlisted` and any path `missing` from the catalog, so a renamed command is not skipped silently) from `CommandCatalog.installed()` (runs `commands -o json` once per process through `JamfCLIProbe` after the codesign gate, 60 s limit, nil when jamf-cli is absent and always in a test process), else `bundledCollectPrivileges`, which a test keeps equal to the fixture's. The catalog lists no privileges for report and Classic commands, so for each such command the box adds `CommandCatalog.supplementalPrivileges` (hand-kept from the by-report table in `docs/wiki/13-Permissions-and-Access.md`; a test fails when a key's row gains its own list, and pins the few commands left unmapped on purpose), and every name is labelled by source (`Privilege.Source`: "jamf-cli" or "Jamf Reports"; a name both give is jamf-cli's). `ReportEngine.environmentLevelKinds` is still a hand-kept list; it moves to the `scopes` column with the environment-scope work (2.3). |
| `DuplicateSerialService` | (2.6.0) Reads the `duplicate-serials` snapshot (`pro report duplicate-serials`, jamf-cli 1.23+): records sharing a serial number, grouped per serial with record IDs, names, and last contact. `isDetected` distinguishes "never collected" (older jamf-cli or no collect yet) from "collected, zero duplicates". Powers the AuditView "Duplicate serials" data-integrity section. |
| `DDMDeviceStatusService` | (2.8.0) Reads the `ddm-device-status` snapshot written by the per-device scan phase: one row per DDM-enabled Mac with its declarations (identifier/active/valid) and software-update facts, reduced from `pro ddm-status status-items` through an allow-list of keys — push tokens, server tokens and certificate lists never reach disk. Aggregates per identifier (active/inactive/invalid/mixed, mixed = both states on one device; only invalid is a failure, `IdentifierSummary.failures`, while inactive and mixed are neutral states), pending versions, failure reasons; `fleetDDMCounts` reads "enabled N of M" from `computers` alone. Powers the DDM screen on ANY profile, the Computers panel and the "DDM Device Status" sheet. |
| `MDMCommandHealthService` | (2.8.0) Reads the `mdm-command-health` snapshot: per Mac, failed/pending counts, failed command names and the oldest pending age, reduced from `pro classic-computer-history get <id> --subset commands` (`failed`/`pending`/`completed` are `""` when empty and an object otherwise; a lone `command` is a bare object — see `ComputerHistoryCommands`). Powers the Audit "Command health" findings (7-day pending threshold, fixed), the Computers panel and the "MDM Command Health" sheet. Once a scan exists, `withoutSupersededRows` drops `pro audit`'s "Failed MDM commands" row (jamf-cli counts every errored command in Jamf Pro's history and grades it CRITICAL above 100) from the findings table and the "Devices with failed MDM commands" finding carries its command count, so one condition shows once, in devices, at one severity. The Audit summary tile counts findings (`[AuditFinding].openCount`), not a sum of `affected`, which mixes commands, policies, groups and devices. `pro audit` runs with `--days` set to `thresholds.stale_device_days` (`ReportEngine.auditArguments`, from both `CLIBridge.audit` and the collect matrix); jamf-cli's own default is 14. |
| `MobileFleetService` | Reads the one mobile device kind, `mobile-devices-list/` (`deviceKind`: `pro mobile-devices list` with `--section GENERAL --section HARDWARE --section SECURITY --section USER_AND_LOCATION`, `ReportEngine.mobileInventorySections`; APPLICATIONS is left out, about 20 KB a device for a count nothing shows, so managed apps show a dash), and `classic-ios-profiles/`. `mobile-device-inventory-details` is retired from the collect matrix, `knownCollectKinds` and `CollectionTier`; `legacyInventoryKind` is still read, only when newer than the list snapshot for a workspace that has not collected since (`inventorySource(among:)`, `carriesInventory`: the flat list older jamf-cli wrote decodes into rows with every field nil and is not inventory). `load(dataDir:)` is the seam tests use. Surfaces iOS/iPadOS KPIs, OS distribution and the passcode, activation-lock, jailbreak and data-protection counts (nil, shown as unknown, when no device carries the field). The workbook's mobile sheets read the same snapshot and the same serial/model/family rules. `collect` saves the list without the lost-mode text keys (`ReportEngine.lostModeTextKeys`: `lostModePhoneNumber`, `lostModeLocation`, `lostModeMessage`, `lostModeFootnote`, removed at any depth by `droppingLostModeText` in `saveCollectedPayload`; `lostModeEnabled` stays), since nothing reads them and the snapshot can sit in a shared folder. **Health Audit findings (2.12):** `MobileFinding` (`Models/MobileFinding.swift`) is the one rule for the seven mobile findings of mobile spec 5 (jailbreak detected, not managed, passcode not compliant, data protection off, OS behind the current release, software update errors, stale by last inventory): it judges a `MobileSummary.Device` (`MobileSummary.device`, the reading the daily summary counts with, and `MobileSummary.isStale`), so a device that does not report the field is nil, never failing. `MobileFleetService.Snapshot` carries what the rules need (`latestByFeed` from `SOFAFeedService.mobileLatestByMajor`, each mobile feed's majors by slug, `updateErrorKeys` from the newest `update-device-failures` scan, one key per non-computer device, serial else name) and `findingCounts`/`devices(_:affectedBy:context:)` (`MobileFleetService+Findings.swift`) give the card its count and the Mobile Devices table its filter from the same predicate. `mobileDevicesFindings` (`Views/MobileDevicesSection.swift`) builds the Audit's "Mobile Devices" card like `contactGapFindings`: hidden with no mobile devices, a finding no device reports left out (never 0), OK when none shows it, the count a button that opens Mobile Devices with the filter (`.navigateToTab` userInfo `mobileFilter`, held in `WorkspaceStore.pendingMobileFilter` until the snapshot is in), and the change against the newest earlier daily summary that carries `mobile` (`MobileFinding.previous`). The table's "Needs attention" menu offers the same filters. Update errors count devices, not scan rows (`ReportEngine.mobileUpdateErrorCount`), since one device can fail for two products. `passcodeCompliant(of:)` is the one passcode reading: `security.passcodePresent == false` is not compliant whatever `passcodeCompliant` says (Jamf calls a device compliant when no profile requires a passcode), nil stays nil; `MobileSummary`, `MobileFinding`, the workbook and the HTML report read it.  |
| `SchoolFleetService` | (2.11) What a Jamf School workspace's snapshots say about its devices today: the newest `school-devices`, `school-dep-devices` and `school-overview` files (jamf-cli's flattened lowerCamelCase rows; a field of an unexpected type reads as unknown, a device in School's trash is counted apart, not listed, and the workbook's device and user tabs apply the same rule through `partitionFleet`). `Snapshot` gives managed, unmanaged and supervised counts, counts per platform (the first word of `os`) and `staleCount(atDays:)` under `thresholds.stale_device_days` (more than N days; an unknown check-in is not stale). Read by `SchoolOverviewView` (the School Overview: device tiles, School's own resource counts from `school overview`, the Getting Started steps School has), `SchoolDevicesView` (`Tab.schoolDevices`, label "Devices", sidebar Fleet group; shown only on a School workspace and hidden on every other: filters All/Managed/Unmanaged/Stale, search, DEP devices below) and the Protect match (`ProtectProCorrelation.build(protect:school:)`, by `udid` then serial). History is the School daily summary, not these counts. |
| `GroupInventoryService` | (2.11 additions) Backs `GroupsView` ("Groups & Searches", `Tab.groupInventory`). Besides the Classic group lists and `advanced-mobile-device-searches` it reads three snapshots the app already holds: `groups` (member count and description per Classic id), `group-tools-analyze` (computer groups no policy or profile uses; written only by the Health Audit's Analyze Groups, so `unusedGroupCount` is nil until one ran and mobile groups are never analysed) and `policy-status` (`unscopedPolicyCount`, the `no_scope` findings). Every `GroupDetail` field is nil when its source has no answer, so the view shows a dash, never 0; `emptyGroupCount` is nil without a `groups` snapshot. Saved mobile searches list their criteria and are no longer capped at 30. |
| `DiagnosticBundleService` | Native port of Python `cmd_diagnostic_bundle`. Stages recent logs, last-N summaries, redacted config, a workspace tree, and version metadata into a zip under `~/Library/Logs/JamfReports/diagnostics/<ProfileName.pathComponent>/` (`WorkspacePaths.diagnosticsDir`; both folders 0700; per user and outside the workspace, which may be a team folder every Mac reads; `~/Library/Logs/JamfReports` is already on `SystemActions`' allow-list, so `reveal` accepts it). `makeSources` reads logs and summaries through `WorkspacePaths.runHistoryDir` and `summariesDir`: a folder that is a symlink is left out and listed as a skipped manifest entry, and the workspace tree lists a symlinked folder by name without walking it (`lstat`). Never executes the bundled script. `DiagnosticRedactor` reproduces the Python redaction behavior: always-on credential patterns, exact-key JSON redaction, and HMAC-SHA256 `<kind>-<8hex>` PII placeholders (per-instance random salt — stable within one bundle only, by design). Also stages this Mac's `~/Library/Logs/JamfReports/legacy-cleanup.log` when it exists (`LegacyResidueLog`, `Sources.legacyCleanupLog`), through `LogRedactor.redactedForSharing(_:profiles:)` seeded with every profile jamf-cli lists (`macProfileSeeds`, each with its scope IDs and server) plus the bundle's own, and so every local workspace name, since the log is per Mac; and a redacted `doctor.json` (`collectDoctor` runs `jamf-cli doctor` for the workspace profile; pure `stageDoctorJSON` parses + redacts — the server hostname is the only PII, stripped via `redactJSON`; best-effort, skipped if the binary/profile is absent or the run fails). The redactor also removes the workspace profile's tenant and environment IDs (`seedScopeIDs`, read from jamf-cli's config file by `DiagnosticBundleService.scopeIDs`) before the serial pattern, including the ID jamf-cli repeats in "Environment not found" errors; deliberately no general UUID rule. A bundle also replaces the workspace's profile name, often the organisation's, with a `workspace-` placeholder (`seedWorkspaceNames`: the name as typed, its folder, label and slug forms, 2 characters or more, whole words; every other local workspace's name, a folder with a config.yaml, is seeded too through `LogRedactor.localWorkspaceNameForms()`, from 4 characters, at most 200 folders, and only when a profile is named, so demo mode seeds none) in every file's text, the staged log file names and the zip's own name; the local `diagnostics/<profile>` folder keeps it. The webhook failure card is seeded the same way (`failureFacts` uses `LogRedactor.redactedForSharing`); the on-device explainer's prompt still builds `DiagnosticRedactor()` without those seeds (open finding; it never leaves the Mac). Powers SettingsView's "Generate diagnostic bundle now". The staged config.yaml (2.12, `reducingFreeText`) is written afresh from the parse: keys, booleans (yes/no/on/off too), numbers, `yyyy-MM-dd` dates and short values under `vocabularyKeys` (`provider`, `detail`, `mode`, `type`, `tier`, `level`, `when`, `metric`, `factor`, `stale_basis`, `collect_skip`, and the levels under `security_policy.controls`) as written, every other string `<string N chars>`, the Keep usernames option included; before that it replaces `exceptions[].signed_off_by`, `description` (2.9), `id` and `linked_finding` (2.10) with placeholders in every copy of a repeated `exceptions:` block, and drops every `#` comment (`YAMLCodec.removingComments`, which opens a quote only at the start of a scalar, so `Don't stop # note` loses its comment, as it does for the reader (`stripInlineComment` delegates to the same scan)). Run History's Copy/Export log and the Logging export go through `LogRedactor.redactedForSharing` (LogRedactor, then a `DiagnosticRedactor` seeded with the profile's scope IDs), so a shared log loses the Jamf host and tenant/environment IDs; the screen shows the raw text. The Logging export seeds every discovered profile (`redactedForSharing(_:profiles:)`), off the main actor, and every `redactedForSharing` also seeds the profile name in its typed, path and label forms (`seedWorkspaceNames`, 2.11), since the in-app buffer mixes their lines (2.11). The same redactor is seeded with the profile's configured server (`DiagnosticBundleService.serverHosts`, since 2.11 the `url` of every profile in jamf-cli's config file, read by `ProfileService.readConfigFile`, never chosen through the workspace's peer-writable config.yaml; matched before the generic host patterns, and the bare `jamfcloud` pattern takes any number of labels; `seedServerHosts`, `host:port` and `host`, any case, with or without a scheme), because a bare on-prem host is in no snapshot and the URL and `jamfcloud` patterns miss it; the host is never logged. The bundle's zip step runs `ditto` through `JamfCLIInstaller.runProcessSync` (30 s). Both redactors mask Teams Workflows/Power Automate URLs from one list (`LogRedactor.webhookURLPatterns`). Bundled logs go through `LogRedactor.redact` and then `DiagnosticRedactor.redactText`, which also masks quoted-JSON secret keys, the three last-reported-IP keys, any IPv4 address and any phone number (`+` and 7 to 15 digits, or `NNN-NNN-NNNN` with `-`, `.`, space or parentheses; the `phone` JSON keys use a `phone-` placeholder with no keep-flag), and matches seeded names as whole words; `general.name` is seeded as a device name. The keys of a map keyed by an identifier (`DiagnosticRedactor.identifierKeyedJSONKeys`: `serialsByPrestageId`, the `computer-prestage-scope` serial map) are seeded too, and `redactJSON` replaces them with placeholders; a new snapshot map keyed by an identifier joins that table. The doctor and version probes run through `JamfCLIProbe`. The three `jamf-cli --version` readers (`Provenance`, this service, `JamfCLIInstaller.installedVersion`) share that runner and the codesign gate and differ only in how they word the result, so they stay separate. |
| `ScheduledRunRecorder` | (v2.2.0) Writes the per-run artifacts the Run History screen and Schedules "Last Run" column read: `automation/logs/<label>.<timestamp>.log` + `automation/<label>_status.json`. Used by the headless `--scheduled-run` path, which both launchd and the GUI "Run now" button invoke. The status file holds this profile's own last run only; which profiles a multi-profile retry re-collects is `TickState.profileOutcomes` (see the `TickScheduler` row), never read from here. Prunes its own logs at 50 per label and 200 per workspace (2.13); never touches legacy `.out.log`/`.err.log` files. Holds an advisory `flock` on its log while the run is open, which the kernel drops if the process dies: that is how Run History tells a running run from a killed one (a filesystem without `flock` leaves the run unproven, so it reads as interrupted). Also records every GUI-started collect (`WorkspaceStore.recordingCollect`, label `appCollectRunLabel`); `discard()` removes the log of a run that never began. `record()` applies `LogRedactor.redact` before the write, so credentials are masked in the file itself (markers are untouched). The status file also carries the workspace's open attention items (`attention`, `attention_at`; see **Needs attention (2.11)**), which `finish` keeps when it rewrites the file. |
| `ExportNaming` | (v2.2.0) Single filename convention for exports and engine reports: `<kind>-<profile>-<yyyy-MM-dd_HHmmss>.<ext>`. Used by every CSV/PNG export site and `ReportEngine.resolveOutputURL` (reports become `jamf_report_<profile>_<timestamp>.xlsx`, School `jamf_school_report_…`; `ExportNaming.legacyReportKinds` keeps the pre-2.12 names readable and rotating). |
| `BackupMaintenance` | (v2.2.0) Housekeeping for `backups/`: keeps the newest 10 scheduled backups (manual backups never pruned — identified by the `scheduled-` manifest label prefix) and sweeps abandoned `.tmp-*` staging dirs older than 24h. **2.7.0:** on a synced volume the prune is scoped to this machine via the `.jrc-host` stamp written beside each backup (`performPostSuccessHousekeeping(justFinished:)` stamps the folder the run wrote, nil when it wrote none, before the prune; no caller can ask for "the newest folder", which on shared storage may be a peer's); an unstamped backup — pre-2.7.0, or another Mac's — is never auto-removed, because we only delete what we can prove is ours. Shared means `CloudStorage.sharedStorage` (a sync-provider path, a folder a File Provider syncs such as iCloud Desktop & Documents, a non-local volume (`volumeIsLocal`), or a sync-daemon marker in the folder or an ancestor), `shared_workspace.enabled: true`, or a config.yaml that exists but will not decode (keeping more is the safe failure); the staging-dir sweep skips shared storage too. Local storage keeps the original unscoped behaviour, since scoping it would silently stop pruning every existing single-Mac install. **2.11:** a backup whose manifest records a partial or failed Jamf Protect part (`BackupProductResult.keepsBackupFromPruning`; a part partial only because it exported no objects does not count) is held out of the prune until a newer backup's Protect part completes (see **Jamf Protect in backups**). |
| `SnapshotFreshness` | Decides fresh / stale / no-snapshots for a data dir by newest-file mtime. Gates the Overview "skip collect when fresh" path and the launch freshness sweep. |
| `ProfileAuthMethod` | (2.7.0) Resolves a jamf-cli profile's `auth-method` via `config list --output json`, cached per profile for the process lifetime. Tri-state on purpose — `nil` means "could not ask", never "not platform" — the headless reader (collect, tick, CLI, Config Doctor). The GUI reads the same fact from `WorkspaceStore.profiles` (`JamfCLIProfile.auth`, `platformLevel`), which profile discovery fills from the same command; both parse it through `JamfCLIConfigList` and type it as `JamfCLIAuthMethod` (2.10), matched as jamf-cli matches it: exactly, after trimming, so a hand-typed `Platform` is `.other`, as it is to jamf-cli. An unusable profile carries its reason in `unusableReason`, never in `authMethod`. `WorkspaceStore.credentialsChanged()` clears this cache and rediscovers profiles after a credential save. Unknowns are never cached, so one failed probe cannot freeze the app on "unknown" until relaunch; `invalidateCache()` runs from `WorkspaceStore.credentialsChanged()`. The probe runs through `JamfCLIProbe.run` (both pipes drained, 60 s), so a hung `config list` cannot freeze a collect. `Resolved.isOrganizationLevel` (a platform profile with neither ID, confirmed against the config file) and `Resolved.product` (`JamfCLIProduct`, through `ProfileService.derivedProduct` from the `config list` row and jamf-cli's config file, which is read on every resolve because Protect and Jamf Pro OAuth both list as `oauth2`; `.unknown` when the file lacks the profile) feed the one product check, `Resolved.proRefusal(profile:operation:)` (`ProfileAuthMethod.refusal(profile:operation:)` resolves first): "<operation> is a Jamf Pro command; '<profile>' is a <product> profile" for School, Protect or Security Cloud, or an organization-level profile; nil for Jamf Pro, `.unknown` and an unresolved profile, so a test (no jamf-cli, no config file) always runs. jamf-cli never checks a profile against the command namespace, so the app does. `CLIBridge.refusesProCommand` (detached, one `[error]` line; `resolved:` is the seam) guards backup, backup diff, audit, group analysis and device lookup (before `authGuard`); `CollectRouter.run` does it first, before `SharedConfigPin.checkpoint`, for a workspace that routes to Jamf Pro (a `school_cli` workspace is School collect and not refused) and throws `CLIBridgeError.wrongProduct` (`ReportEngine.collect` no longer checks organization level itself; the router is its only caller). Entry points that name a profile refuse before they create anything in its workspace through `CollectRouter.runRefusal(profile:operation:config:)`: a scheduled run (`scheduledRunSingle`, except `jamf-cli-only`, which reads the cache; a config.yaml that exists but does not decode fails a collect run with the decode error and a Run History record instead of reading as Jamf Pro, while a backup runs as Jamf Pro with a `[warn]` line, and its failure card and the overdue digest read the `notify:` block alone, `NotifyConfigLoader.scoped(at:)`) logs one `[skip]` line to stderr and `AppLogger.schedule` and exits 0, so the tick does not retry it, and posts a failure card when notify is usable (`ScheduledRunSignals.notifyScheduledRunFailure`, below), and, in a folder with a config.yaml, leaves a one-line run record marked `refused` (exit 0; Run History and the Schedules pill read it as a warning, and the health reader counts it as no run, so the schedule stays failing with the refusal until the profile is excluded; an older build on a shared workspace reads it as a success until then); CLI `collect` exits 1; `schedules add` refuses a base profile of another product. `authGuard`, `tokenStatus` and `skipsProAuthProbe` skip `pro auth token` for API-key auth or any product but Jamf Pro; when `config list` cannot be read they also skip it for a School workspace (`school_cli` in config.yaml) or an `apikey` entry in jamf-cli's config file, so a failed probe cannot read working School credentials as rejected. Generate reads the cache and is not checked. Adoption refuses an organization-level profile and Config Doctor fails it (`platform.organization_level`). `Resolved.protectRefusal(profile:)` is the same check for `protect.profile` ("'<profile>' is a <product> profile, not a Jamf Protect profile"; only for a product an explicit signal names, so a hand-made Protect login with no `product:` key and a plain host, which derives Jamf Pro from the default, still runs: `Resolved.productIsDefaulted`, from `ProfileService.explicitProduct`; `proRefusal` does not look at it), used by `CollectRouter`, `ProtectBackup.plan`, the dashboard's `--include-profile` (`ReportEngine.dashboardProtect`), Config Doctor's `protect.profile_product` warn row and `CollectSourcesPlan`. The `refusesProCommand` callers other than the router throw `CLIBridgeError.wrongProduct`, and `explainOperationError` returns its sentence unchanged. |
| `DataFreshnessHealth` | (2.7.0) Per-kind twin of `AutomationHealth`: given each snapshot kind's last success and consecutive-failure count (both from `StateFileStore`), reports kinds that are `.failing` (>= 2 consecutive failures) or `.stale` (past 3x their tier cadence, or never landed on a workspace that has collected; `neverCollected` marks a kind with no success and no failure, which `GlobalHealthBanner` words as "not collected yet"). `.failing` wins over `.stale` so the operator sees the cause, not the symptom. Pure; `WorkspaceStore.refreshDataFreshness` supplies the I/O and publishes to `AutomationHealthModel.freshnessIssues`, which `GlobalHealthBanner` renders above every screen. `tiersToRemediate` scopes the automatic re-collect. Automatic collects (self-remediation and catch-up) stand down without claiming their hour or day marker while `WorkspaceStore.isCollectInFlight` sees another collect in this process (a GUI collect, a generate run, or the refresh coordinator) or `CLIBridge.tickLockHeldElsewhere()` sees a tick mid-run; the two automatic collectors (`defaultRemediationCollector`, `defaultCatchUpCollector`) run inside `holdingTickLock`, and `runTierRefresh`, `runHeavyTierRefresh` and `runFirstCollect` stop at `manualCollectMustWait()` with a toast. `refreshAutomationHealth` drops `.overdue` while `CLIBridge.tickLockHeldRecently()` (held, or released less than one wake plus a minute ago). Self-remediation (`WorkspaceStore.remediateStaleDataIfNeeded`) issues one `CollectRouter.run` call PER TIER rather than the full tier set at once — passing every tier together equals `CollectionTier.allCases`, which trips `ReportEngine.collect`'s once-per-day full-collect guard and silently no-ops. It also skips any kind whose last recorded failure exit code was `CLIBridge.exitCodeUsage` (2) — a usage or credentials-gate error (e.g. the jamf-cli 1.24–1.27 Security Cloud gate on `pro report security`, fixed in 1.28.0) — `CLIBridge.exitCodeUnauthorized` (3), credentials the server rejected, which only a re-authentication fixes — `CLIBridge.exitCodeRefusedByPolicy` (8, jamf-cli 1.28+), a command outside the profile's published API, or a permanent recorded `FailureCause` (rejected scope ID, unknown environment ID, endpoint not served, missing permission); all fail identically on retry, and that kind stays in the banner but is left out of the re-collect. Collect now and the tick's same-day retries still reach an exit-3 kind once credentials are fixed, and the device scan's exit-3 cadence carve-out (`lastAttemptDate`) is unchanged. The banner's own action is **Collect now** (`WorkspaceStore.collectFailingNow` → `manualCollectTiers` → `runTierRefresh`, which records a Run History entry like every GUI collect), which unlike self-remediation applies no hourly limit and no exit-2/3/8 or permanent-cause exclusion — a person clicking has usually just fixed the thing that made a retry pointless; "Open Automation" remains the action for schedule-only issues, since `InlineBanner` renders one button. Every GUI collect path (`runTierRefresh`, `runHeavyTierRefresh`, `runFirstCollect`) calls `refreshDataFreshness()` when it finishes, so the strip describes the run that just happened rather than holding its launch-time verdict. `WorkspaceStore.expectedKinds` decides which kinds may be reported at all (2.11: a Jamf Pro workspace with Protect connected, `EnvironmentProfiles.protect`, also expects `DataFreshnessHealth.protectKinds`, the `protect-*` kinds `protectCommandMatrix` names; they are not in `CollectionTier.tierMap`, so `DataFreshnessHealth.tier(forKind:)` judges them on the refresh tier's cadence and remediates them with `.refresh`, after which `CollectRouter` runs Protect; a Pro workspace without Protect expects none; a School workspace expects `DataFreshnessHealth.schoolKinds`, which `tier(forKind:)` judges on the refresh tier `planSchoolCollect` uses, and a Protect-only environment, `profiles:` with `protect` and no MDM slot, expects the Protect kinds alone (none while its `profiles.protect` is unconfirmed on this Mac, and none for a workspace whose config.yaml cannot be read and whose login jamf-cli knows is School or Protect), #305 P8): it drops the expensive per-device kinds when the Settings toggle is on, the kinds listed in `jamf_cli.collect_skip`, and `ReportEngine.platformOnlyKinds` when the profile's auth method is positively non-platform — the latter regardless of the `.fail` counters on disk, since a workspace that ran for months before the collect-side skip has a standing pile of them. `WorkspaceStore.lastFailureRepeatsOnRetry` is the one rule for a failure a retry repeats; self-remediation counts exit 3 as repeating, the tick's same-day retry does not, and the Overview's heavy-tier prompt skips such kinds. `expectedKinds(profile:jamfCLIVersion:auth:)` is read by both `evaluateFreshness` and the heavy-tier stale prompt (the probe-kind lists are gone), so the prompt ignores kinds turned off by `collect_skip` or the skip-expensive toggle. The `protect-*` kinds are expected only where `collect` would run Protect: `protect.profile` set, `SharedConfigPin.protectAllowed` for the name it resolved, and that login's `Resolved.protectRefusal` nil (resolved off the main actor; a login that cannot be resolved still counts as Protect). |
| `FailureCause` | (2.8.1) Pure classifier for why a jamf-cli call failed (connection-access spec §9.2): scope rejected (including a request with no scope header, `REQUEST_CONTEXT_NOT_PROVIDED`), unknown environment, gateway edge block, not served, missing permission (names parsed from jamf-cli's hint), no DDM declaration data, Managed Software Update Plans turned off, no configured benchmark (recorded by the benchmark collect, never classified), other. `JamfCLIErrorEnvelope` decodes `error`/`message`/`hint` from stdout. `isPermanent` drives the remediation exclusion and `ReportEngine.deadRunCause` reads `kind`; `label` feeds Run History and the health banner. `StderrSignalWatcher` reads stderr for commands that exit 0 without data: a 403 line, `No blueprints found.` (a real empty answer), `No DDM declaration data found.` (`.noDeclarationData`, permanent because an hourly retry repeats one refused request per device), the 503 body naming the Managed Software Update Plans toggle (`.softwareUpdatePlansOff`, permanent until the setting is turned on) and `No managed software update data found.` with no `WARNING: failed to fetch` line (unreleased: a real empty answer; `ReportEngine.emptyUpdateReport` lands an empty `update-status` or `update-device-failures` report, the latter keeping the two scan lists, and OS Updates reads it through `UpdateStatusService.Snapshot.collectedWithNoData`; jamf-cli prints the same line after both fetches fail, which the warning tells apart). `fetchError` classifies a `--scan-failures` `fetch_error`. `retiredGateway` (2.10): jamf-cli's exit-2 refusal of `apigw.jamf.com` (message contains `is the retired Jamf Platform gateway`) is permanent, with a fixed hint to re-run setup with the `api.jamfcloud.com` host; `INVALID_REQUEST_CONTEXT_TYPE` is a `scopeRejected` with a default hint (jamf-cli's own hint wins). |
| `CollectSourcesPlan` | (2.10) What a full collect runs for one workspace, for Data Sources' "jamf-cli · live" card: the command matrix through `ReportEngine.planCollect` (every tier, no cadence, so only Settings, the profile's API or scope, `collect_skip` and the jamf-cli version skip), the device scan, `patch-release-dates` and SOFA, `protectCommandMatrix` when `EnvironmentProfiles` names a Protect profile (each turned-off source carries the `collect_skip` reason; `Inputs.collectSkipList` is the list `SharedConfigPin.collectSkipList` returns and `collectSkipInFile` the file's while it drifted, which `switchState(for:)` turns into each row's switch: locked, hidden, on, off, follows `patch-status`, and changed on another Mac), (listed as skipped with `Inputs.protectRefusal` when that profile is another product's login), or `schoolCommandMatrix` for a School workspace (then `protectCommandMatrix` when Protect is connected, 2.11). Grouped by product (Jamf Pro, Platform API for `platformOnlyKinds`, Jamf Protect, Jamf School, Other); a skipped source carries the run log's skip wording. The card reads each kind's newest snapshot off the main actor once per reload (`SourcesView.newestSnapshots`), and a School workspace hides the command matrix card and shows Additional Products with an Experimental line (`SourcesView.schoolProtectNote`: Protect is collected, reported and, from 2.12, backed up alone). |
| `ConnectionCheck` | (2.8.1) Checks a Platform API profile's environment or tenant ID when it validates, because the gateway issues a token before reading the scope header: `pro jamf-pro-version list` (`jamf-pro-versions` before 1.29), then after a bare 404 a `platform-devices list` filter that matches nothing. Verdicts accepted / rejected ID / no Jamf Pro (including an environment with no tenant, `TENANT_NOT_FOUND`) / missing permission / undecided. A plain HTTP 403 (exit 5, not `OWNERSHIP_FORBIDDEN`, which stays a rejected ID) on the version call is `.missingPermission(names:)`: the gateway read the scope and let the ID through, `FailureCause`'s parsed permission names go in the message (empty reads "a permission the check needs"), and it neither blocks nor suggests Jamf School. A permission error on the second call, after the version call's bare 404, stays no Jamf Pro (the gateway resolves scope before capability, so the ID is known and holds no Jamf Pro). `OnboardingFlow.applyConnectionCheck` validates only an accepted ID: a rejected ID blocks setup, no Jamf Pro (probably a Jamf School tenant) blocks it and the banner offers "Set up Jamf School" (`ConnectionCheckBanner.onSetUpSchool`, which restarts onboarding on the School path), and Continue without validating is offered only when undecided or missing a permission (`ConnectionCredentialsModel.Outcome.missingPermission` adds nothing to the connection and words the same text). Runs through `CLIBridge.runAndCapture` rather than `CLIExecutor`, which drops stdout on a non-zero exit. Each probe call gives up after `ConnectionCheck.timeout` (60 s) and returns `CLIBridge.exitCodeTimedOut` (-2, a local sentinel, not a jamf-cli exit code); a timed-out call is undecided, so setup offers Continue without validating. `ExistingCLISetupFlow` names why a profile failed (a workspace the app could not create is not blamed on sign-in) and, when no workspace was created, stays on the screen with the causes and Skip. |
| `SchoolPlatformCheck` / `SchoolPlatformRow` | (unreleased, experimental) Checks the Platform API fields `school setup` wrote onto a Jamf School profile with `-p <profile> --no-input school blueprints list --output json`, through `ConnectionCheck`'s `Runner` (injectable, `ConnectionCheck.timeout` 60 s): exit 0 is `accepted` with the blueprint count, a `missingPermission` cause (exit 5) names `blueprints:read`, a `scopeRejected` or `unknownEnvironment` cause is `rejectedTenant` ("The Jamf Account gateway does not accept this tenant ID"; the profile is kept and the School API key still works), anything else is `undecided` with the reason. It runs after onboarding's School connect and Update credentials' School save, and the result shows inline. Data Sources on a School workspace shows a Platform API card: `SchoolPlatformRow.state` is configured when `config list` gives the profile a tenant ID (`ProfileAuthMethod.Resolved.isTenantLevel`), rejected when this session's check said so, not configured, or unknown when `config list` could not be read; there is no config.yaml key and the tenant ID is never shown. Its Add or Update opens Update credentials on the School form with the switch on (Network ID and API key are needed too, since jamf-cli rebuilds the profile), which re-runs `school setup --profile-name <same> --url <stored URL>` over the PTY and then `WorkspaceStore.credentialsChanged()`. Update credentials opens with the switch on for a profile that has the fields (`ReauthenticateSheet.prefillSchool`), saving needs them filled in, and turning the switch off, or a profile whose fields could not be read, shows a warning that saving removes that access (`platformRemovalWarning`); before this, re-authenticating answered `n` and dropped it. Disabled in demo mode. |
| `ExistingCLISetupFlow` / `PlatformTwin` | (2.10; proposals 2.12, environment model P6) Adoption of profiles jamf-cli already holds. `EnvironmentProposal.propose` (row below) decides what is offered: the flow keeps the first-paint proposal (`proposal`), and `resolveProposal` (from the view's `.task`; Run waits for it, `proposalResolved`) first reads jamf-cli's whole listing (`ProfileService.listJamfCLIProfiles`, off the main actor; the app's own list has dropped every Protect and Security Cloud login), then asks each platform profile for its Jamf Pro URL through `PlatformTwin.learnJamfProURL` (`pro jamf-pro-server-url get --output json`, read-only, `JamfCLIProbe` 60 s, success cached per process) and proposes again, so a Platform profile folds into the oauth2 twin whose host it shares. The twin is no longer unticked or added to `excludedWorkspaces` (`twinsLeftOut` and the policy loop are gone): it is the workspace, and the Platform profile is written to its `profiles.platform` slot (`ProfilesConfigWriter`, off the main actor, after `ConnectionCheck`; the pairing itself is the learned host, so no `PlatformHostCheck` runs; a failure is a note on the card, not a failed workspace). The card's Remove (`removePlatform(from:)`) leaves that profile unassigned. Each Protect login has an environment picker (`protectAssignment`, preselected to its name suggestion, "Suggested by name", which goes to the first login by name when two suggest one environment, and the picker leaves out an environment another login holds; nil leaves it out) and is written through `writeProtect`; a login assigned to an unticked environment is Not now. A hand-ticked selection survives `resolveProposal` (`setSelected`). `refusals` and `scopeRefusal` still keep Security Cloud logins (`securityCloudReason`), organization-level platform profiles and unusable names out, with the reason; a Jamf School login is initialized and then gets `school_cli` written (`configureSchool`). The learned URL goes to `Connection.Member.jamfProURL` (`recordLearnedURLs`; also the Open in Jamf Pro link for a platform profile). Config Doctor's `platform.twin` is a `.suggest`. The Add sheet notes a twin on a profile row too: `AddSheetPlan.twinNotes` (over `PlatformTwin`) notes an unassigned oauth2 profile beside a Platform workspace, and `suggestionNotes` notes a Platform profile suggested for another workspace. Its list loads with stored Jamf Pro URLs only, then a second pass probes (`AddSheetDiscovery.load(probeTwins:)`) and replaces the rows and, while the choice is untouched, the opening choice; Set up workspace stays available. `AddSheetPlan.discovery` is the pure half of `load`: a Platform profile whose learned host is known and is neither the current workspace's suggestion nor on its Jamf Pro host is never an add row (`platformSuggestedElsewhere`). Its Platform API add-on (`AddSheetPlan.addOnRows`, `currentAcceptsPlatform`: a `jamf_pro` slot and no `platform` slot) adds an existing profile through `PlatformSlotGate` (`platformHostRefusal` refuses a different Jamf Pro), and **Connect new** (`PlatformSlotConnectModel`, `PlatformSlotConnectForm`; D25) registers a new Platform profile through `OnboardingFlow.registerPlatformProfile` (its name checked against jamf-cli's whole listing, `AddSheetDiscovery.allProfileNames`), runs `PlatformSlotGate.evaluate`, then `ProfilesConfigWriter.save` off the main actor; adding a listed profile runs the same gate (`ConnectionCheck` first, a rejected ID or an environment with no Jamf Pro refusing, an undecided or missing-permission answer going ahead with a note; then the host check), so the listing no longer names a profile Connect new would have refused; no workspace is made for it (D24), the secret is `Data` wiped on every path, and the sheet cannot close while it runs; the copyable `jamf-cli config remove-profile -- <name>` hints (Connect new, Protect connect, Update credentials) carry `--`, as the Start over argv does, so a name starting with `-` is not read as a flag. Re-check (`AddSheetPlan.recheck`, `suggestionNotes`) reads the suggestions as "<profile> reaches the same Jamf Pro as <workspace>. Add it?" and opens Add to current when one is for the current workspace. |
| `EnvironmentProposal` | (2.12, environment model P6) Pure: what adoption and the Add sheet offer from jamf-cli's profiles, with every effect an argument (`profiles`, `learnedJamfProURLs`, `existingWorkspaces: [name: EnvironmentProfiles]`, `unusable: [name: explanation]`). Result: `environments` (one per workspace, D17: an oauth2 or Platform profile, or a School login; `platform` holds a Platform profile other than the workspace itself that reaches the same Jamf Pro host, found by `PlatformTwin`), `extensions` (a Platform profile for a workspace that already exists and has no `platform` slot), `protectChoices` (each Protect login with the environment or workspace its name suggests, or nil) and `unassigned` (profile to reason: unusable, out of scope, Security Cloud, two Platform profiles on one host, or a workspace that already has a Platform profile). Protect and Security Cloud are never paired automatically beyond the suggestion. The suggestion is the longest environment name that prefixes the login's name, without case, followed by a character that is not a letter or digit (`Example-Protect` goes to `Example`, `ExampleCorp-Protect` does not; `Example-Dev-Protect` goes to `Example-Dev`). Names that share a folder key (`ProfileName.folderKey`) are placed once. It takes no `connections`: a proposed environment holds at most one Platform profile. |
| `WorkspaceRootStore` | (2.7.0) Owns where `~/Jamf-Reports` actually lives. Resolution order: `JRC_TEST_WORKSPACES_ROOT` (DEBUG) → a `workspacesRootPath` a configuration profile forces (2.11; a set `JRC_WORKSPACES_ROOT` is then ignored and logged once) → `JRC_WORKSPACES_ROOT` (env; usable by the included CLI) → the stored preference → `~/Jamf-Reports`. **Per-machine on purpose** — a sync provider mounts the same team folder under each user's home, so the path is not shareable and cannot live in `config.yaml`. An unreachable stored root is NOT silently replaced with the default (that would start a second, empty history beside the real one); it is returned as configured and `ConfigDoctorService` explains why nothing reads. A managed `workspacesRootPath` (2.11) makes `set` throw `RootError.managed` before writing anything. `set(_:)` validates against `WorkspacePaths.isSensitiveAbsolutePath` and creates the folder if absent but never moves existing workspaces. `set(_:)`/`validate` also refuse a root the current user does not own, that is group- or world-writable, or that carries an ACL (`ownershipProblem`), except under `/Volumes` and `~/Library/CloudStorage` (`skipsOwnershipChecks`; there Config Doctor warns `cloud.root_ownership_unchecked` instead, 2.11); a stored root that fails keeps being used and Config Doctor's `cloud.root` row reports it. A root move needs no rewrite of anything on disk (2.8.0), since the tick reads this same preference directly on every wake. `ProfileService.workspacesRoot()` and `SystemActions.allowedParents()` both derive from it. |
| `SharedWorkspace` | (2.7.0) Coordination for a workspace several Macs write to. `Host` identity is the hardware UUID (`gethostuuid`) with the hostname as display text only. Pure `decide(existing:me:now:)` arbitrates the advisory claim at `automation/.workspace-claim.json` (own claim always re-acquired; another host's live claim blocks; an expired one is taken over, which is how a Mac that slept mid-run stops wedging the folder). Pure `freshness(...)` gates a collect on *other* hosts only — same-host repeats stay governed by the router's once-per-day guard — and treats a future timestamp as recent rather than infinitely old. Per-host activity lives at `automation/hosts/<host-id>.json`, one file per machine, so this state can never generate sync-conflict copies. **The claim is advisory, not a lock**: sync is eventual, and nothing downstream needs mutual exclusion for correctness (snapshot writes are additive and uniquely stamped; readers order by filename). `decide` also treats a peer claim whose `startedAt` is more than `clockSkewTolerance` (300s) in the future as expired and takes it over — an unusable timestamp fails toward collecting, the same direction `freshness` fails when it sees a future timestamp. `isEffectivelyShared` (the coordination test) is `shared_workspace.enabled` when set, else `CloudStorage.isSharedStorage`; `SharedConfigPin` and `BackupMaintenance` use the same storage test but ignore `enabled: false`. `Claim` sanitises `host.name` and `operation` at decode (control characters stripped, length capped) because both are peer-written free strings that reach Run History and Doctor notes verbatim. |
| `SharedConfigPin` | (2.9) Per-Mac pin of the config.yaml values a peer on a shared workspace could use against this Mac: `output.allow_absolute_paths`, `output.output_dir`, `output.archive_dir`, `jamf_cli.data_dir`, `charts.historical_csv_dir`, `retention.enabled`, `retention.mode`, `retention.archive_dir`, `shared_workspace.enabled`, `protect.profile`, `notify.detail`, `notify.heartbeat`, `notify.url` (its `host[:port]` plus a SHA-256 of the full URL; the URL is never stored), `output.timestamp_authority` (pinned the same way, but unconfirmed at first sight like an outside folder, since it is an address this Mac sends to; a run sends only when the value it loaded is the confirmed pinned one, `timestampAuthorityAllowed(_:profile:)`, which is true without a pin only for a local workspace, `Check.isLocal`, else the run manifest is written and nothing is sent), `html.history_file`, `branding.logo_path`, `jamf_cli.collect_skip` (every typed name, normalized and sorted, narrowed to the optional kinds only when read; trust on first use, but a pin that learns the key takes only the names 2.11 honoured, `legacyCollectSkipKinds`, so another entry waits for a Confirm; until Confirm every collect path, `expectedKinds` and `CollectSourcesPlan` use the pinned set, `collectSkip(configured:profile:)`) and `protect.backup_on_synced_storage` (on only while the file says true and that matches a confirmed pin: a change to false applies at once and is pinned with no Confirm, so a later true is drift again; a change to true and a `true` at first sight wait for a Confirm). A drifted `html.history_file` reads as blank (the history goes beside the report) and a drifted `branding.logo_path` as no logo, both through `safePathValue` (`HtmlReport.htmlConfig`, `ReportLogo.load`), found by the workspace the caller names (`ReportEngine.workspace`, `HtmlReport.workspace`, the `workspace` of a PDF) and never by the `jamf_cli.profile` in config.yaml, which a peer can edit; an absolute `html.history_file` outside the workspace is unconfirmed at first sight like the folders, a logo is trust-on-first-use, and a Config screen save that changed the logo re-pins it (`changedBrandingKeys`). Stored in `AppSupport` as `shared-config-pin-<ProfileName.pathComponent>.json` (0600, atomic; every field `decodeIfPresent`). `pinnedKeys` lists the keys the pin holds a value for: a key it lacks (the app learned it later) is pinned at its first sight (`adoptingMissingKeys`, with the unconfirmed rule) instead of reading as changed. Applies (`appliesTo`) when `shared_workspace.enabled` is true, the workspace is on shared storage (`CloudStorage.isSharedStorage`: a provider, a folder a File Provider syncs such as iCloud Desktop & Documents, a non-local volume, a sync-daemon marker), or a pin file already exists; an `enabled: false` in the file never switches an existing pin off (a peer could write it), unlike `coordinationGate`'s `SharedWorkspace.isEffectivelyShared`. A local workspace is never pinned. `check(profile:)` pins on first sight (only a missing file is a first sight; an unreadable pin marks every key drifted and is not overwritten, and so does a config.yaml that cannot be read now, gone, oversized or not a file, on a workspace the pin applies to, so every effective value fails closed and Confirm confirms nothing) and otherwise returns the `Drift`s from the pure `diff`. At first sight an absolute folder outside the workspace, `retention.mode: delete`, a `profiles.platform` other than the workspace's own and a `protect.profile` naming the workspace itself (a Protect-only environment a peer can plant as a folder) are pinned as unconfirmed (`firstPin`): they count as drifted, with safe values, until one Confirm. `checkpoint(profile:onLine:)` runs in `CollectRouter.run` (Pro, School and Protect), `scheduledRunSingle` and `CLIRun.loadProfile`: one `[warn] shared config changed <key>: confirm on this Mac (Config Doctor)` per drifted key (once per scheduled run through `announcingOnce`; never `[partial]`; a pin that cannot be saved warns too). The safe path values apply on every read in every context, a person's own GUI action included (`pathOverrides(workspace:)`, read by `WorkspacePaths.configValue` through `safePathValue`): a drifted folder reads as its default and `allow_absolute_paths` as false, so a hand edit of a pinned key on this Mac reads as drift until one Confirm. The result is cached per workspace by a SHA-256 of config.yaml's bytes (an in-place edit that keeps the size and restores the time still misses) and the pin file's stamp. The profile is found by resolving each folder under the workspaces root to the workspace, so a profile folder that is a symlink to a folder of another name keeps its pin; a candidate with a pin file wins over one without; it never writes the pin (`check(persist: false)` judges a workspace with no pin as its first sight would), `checkpoint` and Confirm drop the entry, and a folder that is not a profile's workspace has none. A refused absolute folder names the unconfirmed opt-in (`WorkspacePaths.refusal(of:workspace:)`). Every GUI generate runs the checkpoint (`CLIBridge.generate` and `generateAll`; `announcingOnce` reuses an enclosing run's scope, so a run names each drift once), and the Period report and Outreach export raise a warning toast when the pin replaced their folder (`outputFolderNote`). `effectiveRetention` (in `sweepIfDue`, every context) archives on a drifted mode, keeps the pinned `enabled`, and reads a drifted `archive_dir` as `_archive`; `effectiveNotify` gates every webhook send (none on a drifted URL, `minimal` on a drifted detail); `protectAllowed(profile:name:)` and `platformAllowed(profile:name:)` take the name the caller will send as `-p` and allow it only when its key is not drifted and the name is the confirmed pinned value (`timestampAuthorityAllowed`'s shape; with no pin file, only for a local workspace): Protect (`CollectRouter.collectProtect`, `collectProtectOnly`), the dashboard's `--include-profile` (`dashboardProtectProfile`, from the routed environment), the Protect backup, the freshness strip, the Platform route and `EnvironmentProfiles.isConfirmedProtectOnly` ask it with the name they resolved. `ConfigDoctorService.sharedConfigRows` is one `.warn` row with a block (`DoctorRowItem`) per drifted key, each with its own Confirm (`DoctorAction.confirmSharedConfig([drift])`) that re-pins that key only while config.yaml still holds the shown value; a pin that cannot be read has no per-key answer, so the row keeps one Confirm all. A block is monospaced and selectable and shows the pinned and current value as typed (`ConfigSchema.fullDisplayText`: control and format characters removed, no 60-character cap, cut at 1024 with "(truncated)"), for a folder where it lands and whether that is inside the workspace (`WorkspacePaths.destination(of:workspace:)`, the `resolvedForPolicy` resolution), and for the webhook its host and fingerprint only; a first-sight or unreadable-pin note is marked on the `Drift` (`pinnedIsNote`), never recognised by its text. `Drift.currentToken` is what Confirm compares; when no shown value still matches, Confirm throws `changedSinceShown` and the row says it was not confirmed, and a value holding hidden (control or format) characters is labelled and gets no Confirm (`ConfigSchema.hasHiddenCharacters`) (the webhook's full URL hash; the row shows an 8-hex fingerprint). A Config screen save re-pins `output_dir`/`archive_dir`, and `NotifyConfigWriter.save` the webhook and detail, only for a value that save changed (`changedFolderKeys`, `changedNotifyKeys`); onboarding, workspace initialization and `scaffold --out` confirm every key against the file they wrote (`confirmWrittenConfig`), unset keys included, each only while config.yaml still holds what was written, and connecting Protect confirms the name it wrote, matched by its token so a peer's edit in between is not confirmed (`confirmWritten`). `AutomationHealthModel.sharedConfigKeys` (refreshed in `refreshDataFreshness`) feeds a `GlobalHealthBanner` entry, "Shared config needs confirming on this Mac", below failing collects and above stale data; its Review button opens Audit on Config Doctor. |
| `CloudStorage` | Cloud-sync awareness shared by the path guards, the `newest*` file helpers and the Config Doctor. `snapshotTimestamp`/`isCanonicalSummaryFilename` require our own canonical filename stamps — a whitelist, so a provider's conflict copy (`… 2.json`, `… (1).json`) is rejected without maintaining a per-provider blacklist. `syncProvider(for:)` is the provider name `sharedStorage` finds (nil for a network volume or a marker), behind Config Doctor's cloud family (`CloudStorageInputs.providerOf`, whose coordination flag is `SharedWorkspace.isEffectivelyShared`), the Settings workspace-location label, the shared-folder consent title and the period report's caption; `provider(for:)` stays the path-only test. `trustedSnapshotTimestamp(of:now:)` is `snapshotTimestamp` read as nil when the stamp is more than 26 hours plus `clockSkewTolerance` ahead of now (stamps are local time with no zone, so another zone can write one a day ahead); `FileManager.isOlderSnapshot`, `snapshotDate(of:)` and `TrendStore.datedSnapshots` use it, so a lying peer's file is not the newest; `datedSnapshots` and `MSCPChartDataBuilder.sortedBySnapshotDate` date a file by the trusted stamp only and drop one with none, `FleetSides` and `newestSnapshotDate` use the same `futureStampLimit` for a stamp (an mtime keeps `clockSkewTolerance`), and `SummaryJSONParser.parseDirectory` drops a summary dated past tomorrow. `isLikelySyncConflict` runs as a filter in every snapshot picker (`FileSystemHelpers.newestJSONFile`/`newestSnapshotFile`, `MSCPChartDataBuilder`, `PatchVelocityBuilder`, `EAParseHealthService`, `DeviceInventoryService`, `CoreDashboard.loadLatestJSONData`, `HtmlReport.loadJSONList`) — a conflict copy is dropped before ordering, not just ranked. `provider(for:)` recognises `~/Library/CloudStorage/*`, iCloud, legacy `~/Dropbox`/`~/Box` and `/Volumes/*`. `sharedStorage(for:volumeIsLocal:syncProbe:)`/`isSharedStorage(_:)` (2.9) is the one test for "other Macs can write this folder": a provider path, a folder a File Provider syncs (2.11, `SyncProbe`: the folder or an ancestor below home carries `com.apple.file-provider-domain-id`, read with `XATTR_NOFOLLOW`, or `isUbiquitousItem` is true; a CloudDocs domain or ubiquity is `.iCloudDesktopAndDocuments`, "iCloud Desktop & Documents", another domain `.otherFileProvider`; only a positive signal counts, and the attribute is kernel-protected, so tests inject the probe), `volumeIsLocal == false` (SMB/NFS, so a network home counts), or a sync-daemon marker in the folder or any ancestor (Syncthing `.stfolder`/`.stignore`, Nextcloud/ownCloud `.sync_*.db`, `._sync_*.db`, `.nextcloudsync.log`, `.owncloudsync.log`, Resilio `.sync`; read with `readdir`, since `FileManager` hides `._` names). A tool that leaves no marker, or File Sharing from this Mac, is not found; `shared_workspace.enabled: true` covers it. |
| `BackupDiffModel` | Pure collapse of `jamf-cli pro diff --output json` into what actually changed: a recursive two-sided leaf diff, then grouping of objects whose change is identical. **Arrays are compared as multisets, never by index** — Jamf version lists are newest-first, so a new release prepends an element and an index-wise diff reported one added version as four hundred modified ones. Backs the Backups → Diff sheet's Summary mode. Deliberately not a model summary: these are numbers an operator acts on. Credential-shaped leaf values are redacted (`<redacted>`, path kept) across modified, added/removed and array branches — keys in `DiagnosticRedactor.sensitiveJSONKeys` (incl. `password_sha256`, `institutional_recovery_key`) or ending in a compound `_key`/`-key`/`secret`/`password`/`token`/`psk` suffix, with a bare `key` and `product_key` exempt. Redaction applies to the Summary view and to the Copy button in both modes (`redactedRawText` masks credential-shaped keys at any depth, reads the JSON strings in `old_value`/`new_value`, and masks the values of a credential-shaped `field`; JSON with nothing to mask is returned byte for byte; non-JSON text goes through `LogRedactor.redactedForSharing` with the profile's scope IDs). **The Raw view itself is unredacted by design**: it is the whole payload for scripting against, and its text stays selectable for a deliberate copy as received. |
| `SOFAFeedService` | Reads/writes the shared `jamf-cli-data/sofa/` cache (URLSession fetch, atomic writes). Feeds the OS Currency sheet/section, UpdatesView latest-version card, and ReportEngine.collect (refresh tier; kinds `sofa` + `patch-release-dates` in knownCollectKinds). `latestByMajor`/`isCurrent` (2.8.1) are the one definition of "on the current release" (the newest release of the Mac's own major version): `ReportEngine.osCurrentPercent` and the Overview's macOS distribution both use them. `isCurrent` returns nil for a major the feed does not list, so an untracked version is unknown rather than behind. It fetches five SOFA v2 feeds (`allPlatforms`: macOS, iOS, tvOS, watchOS, visionOS). `mobileLatestByMajor` keys each mobile feed's majors by slug (`ios`, `tvos`, `visionos`), since iOS, tvOS and visionOS share major numbers; `isCurrent(_:feed:in:)` is nil when that feed is not cached or does not list the major, and `mobileFeed(platform:)` maps a platform word to its feed. |
| `PatchReleaseDateService` | Reads the merged `patch-release-dates` snapshot (`[{title_id, title, latest_version, release_date}]`, written by the engine's collect). Latest-definition matching: exact version → absoluteOrderId 0 → first. Feeds Patch Compliance sheet + PatchView Released/Days Behind columns. **`patch-version-dates` (2.13, wave B1):** the definitions walk also keeps every definition (`PatchVersionDate`: `title_id`, `title`, `version`, `release_date`, `absolute_order_id`, `stale_since`, `no_versions`; nil keys omitted) in a sidecar of `patch-release-dates`, not a collect kind (not in `knownCollectKinds`, `CollectionTier` or `expectedKinds`). The pure `patchVersionDatesUpdate` merges a walk's answers with the newest sidecar (a title still in `patch-status` that did not answer keeps its rows with `stale_since`, the stamp of the file they came from, kept on later carries; a title gone from `patch-status` is dropped; `[]` is one `no_versions` marker row), sorts and encodes with sorted keys, and `ReportEngine.updatePatchVersionDates` writes a new file (stamped at write time) only when the bytes differ, the newest is absent or unreadable, or it is older than `patchVersionRefreshInterval` (half the effective `snapshot_keep_days`, at most 7 days, 7 when retention is off), so a sweep never empties the folder; a stopped walk writes none, and a failed write is one `[warn]`. Both patch files are written through `AtomicInstall.write` at 0600. `versionDates(dataDir:)` returns `VersionDatesRead` (`absent`, `unreadable`, `rows`); `ReleaseDateLookup` keys (title ID, else lower-cased name) plus the trimmed version, preferring an answered dated sidecar row, then the newest dated `patch-release-dates` row, then a carried row. Dated `patch-release-dates` files older than 180 days (`releaseFileDays`) are not searched for older versions' dates; the newest file is always read, and the sidecar dates older versions; of each local day only the newest file is read. A definitions answer whose entries all lack a version carries the earlier rows; only `[]` is a `no_versions` marker. `PatchVelocityBuilder.computeWithVersions` is the one entry point (Patch Velocity, the workbook tabs through a `CoreDashboard` cache, the HTML section and the Patch screen): it reads the sidecar once and returns it with the velocities and windows. jamf-cli 1.38.0 pages `definitions` itself (NFR, 2026-11-25); 1.29-1.37 are unverified, and a title with exactly 100 definitions reads "the 100 newest versions" on the card. |
| `MSCPComplianceService` | (v2.2.0; rule-count bound + `crossCheck` added 2.5.0) Derives real per-device mSCP/STIG compliance band distributions from `ea-results` snapshots. Reads per-baseline failure counts, buckets devices into Pass/Low/Med-Low/Medium/High/No Data bands, and computes pass percentage. A failure count above the baseline's configured `rule_count` is treated as invalid data (No Data), not a real High band. `crossCheck` cross-references the failure-count column against a configured failures-list column (rule IDs counted through `FailedRuleList`; a Mac whose list cell holds a status such as "No Baseline Set", and a Mac with an invalid count such as -1, are not compared) and flags devices where the two disagree, feeding the Config Doctor's "Data accuracy" family. Replaces the four-control proxy when configured via `compliance.baselines`. Every baseline sees the same device universe (`totalDevices`, the distinct devices in ea-results) but evaluates only the devices with a valid count in its own column (`devicesWithData`; a negative count or a value above `rule_count` is No Data), so the evaluated counts differ per baseline. The screen says which denominator each number uses: the compliance rate is `passCount` of `devicesWithData`, the donut shares are of `totalDevices` with No Data included, and the subtitle (`evaluatedSummary`) gives the range when the baselines disagree. Used by CompliancePostureView donut and MSCPChartDataBuilder for trend charting. |
| `FailedRuleList` | (2.9) The one reader of a failures-list cell (`compliance.baselines[].failures_list_column`), used by Top Failing Rules and the count-vs-list check. `rules(in:)` splits on newline, `\r`, tab, `|`, `,` and `;`, trims, drops empties and repeats, and keeps only tokens shaped like a rule ID (letters, digits, `_`, `.`, `-`). Blank is an empty list; `nil` means "no list": a whole-cell status ("No Baseline Set", "Multiple Baselines Found", "None", "Pass", "N/A") or text with no rule ID in it. Real mSCP lists are one rule ID per line (no pipes), and a Mac with no scored baseline carries a status in the list column and -1 or -2 in the count column. |
| `OSVersionName` | (2.9) The one spelling of a macOS version for anything that counts Macs by version: `isMeasured(_:)` is the one test for a version Jamf did not measure (blank or a literal `Unknown`, any case): `merged(_:)`, the Overview's `osDistribution`, the posture, HTML history and workbook OS counts, and `ReportEngine.osCurrentPercent` (numerator and denominator) leave such a Mac out, so every OS-current share has one denominator; Jamf reports a release as both `26.7` and `26.7.0`, and `normalized(_:)` drops a zero third component (`26.7.0` to `26.7`, `27.0.0` to `27.0`; `26.7.1` and any non-numeric text are left as written). Used by the Overview's macOS distribution (`OverviewLiveDataLoader.osDistribution`), `DeviceRecordMerger.upsert` (Computers table, legend and filter), and, through `merged(_:)` (counts and shares add), the Security Posture donut, the workbook's Security Posture OS table and the HTML OS chart. `percent(_:)` reads jamf-cli's `"41.2%"`. SOFA currency compares version tuples and was never affected. Mobile device OS versions are counted through it too (`MobileFleetService.Snapshot.osDistribution`, the workbook's Mobile Fleet Summary and OS Currency sheets). |
| `MSCPChartDataBuilder` | (v2.2.0; per-baseline series added 2.5.0) Builds historical mSCP/STIG compliance band time-series — one independent series PER baseline, never summed across frameworks — by merging dated `ea-results` snapshots and `summary.json` daily mscpBands. Matches a summary to a baseline by exact name first, then by stable EA-column identity (so renaming a baseline's display name doesn't fork its history), then a single-baseline lone-key coalesce. Feeds TrendsView's compliance band stackplot AND the baseline picker (shown only when more than one baseline is configured). Removing a baseline from `compliance.baselines` stops it being charted going forward — the underlying `ea-results`/`summary.json` data on disk is untouched. |
| `CollectRouter` | (v2.2.0) Dispatches a collect run to the right engine function(s) by profile **product type** (`ProfileProductType.detect(from:profile:)`, over `EnvironmentProfiles`): Jamf School (`profiles.jamf_school`, or `school_cli.enabled` with a blank or the workspace's own `school_cli.profile`; a foreign profile there, as earlier builds wrote into Pro workspaces, routes Jamf Pro and Config Doctor warns `school_cli.profile`; `droppingPairedProductProfiles` also hides that login as a workspace) → `ReportEngine.schoolCollect`; Jamf Pro → `ReportEngine.collect`; either is then followed by `protectCollect` when the environment has Protect (`profiles.protect`, or `protect.enabled`; Protect augments Pro, and School too from 2.11, Experimental: `detect` sets `runsProtect` for both; its failure is non-fatal). Before any product the router asks `ReportEngine.environmentGate` (2.12): `.stop(.stoodDown)` (a peer holds the shared-workspace claim) or `.stop(.alreadyCollected)` (the once-per-day guard, which a School collect now meets too: a second full, unforced School collect on one day is skipped; Refresh and `forcesCollect` force it) runs no Pro or School collect, and Protect is then skipped with its `[skip] protect:` line, because Protect has no claim or cadence of its own; a taken claim is released when the run returns or throws. The one exception: a Pro or School collect that fails as a whole (`ReportEngineError.authExpired`, `.collectDead`; `isCollectVerdict`) still runs Protect, which has its own login, and then rethrows that error, which a Protect failure never replaces; a preflight refusal (`wrongProduct`, case conflict, profile mismatch, no jamf-cli, `tickLockHeld`, `collectInProgress`) stops before Protect. Protect is skipped with one `[warn] Jamf Protect not collected: …` when `protect.profile` is blank (`EnvironmentProfiles` reads blank as not connected; before, `invalidProfile` read as `[partial] protect collect failed` every run) or `Resolved.protectRefusal` names a known other product for it (`ProfileAuthMethod.protectRefusal(profile:resolved:)`: School, Jamf Pro or Security Cloud; `.protect`, `.unknown` and an unresolved profile run). A Protect-only environment skips the product probe and, behind the same gate, runs Protect directly (`collectProtectOnly`): a refusal, a throw or no landed source fails the run (`collectDead`), and a landed source gets its summary from the environment finalize (`protectOnlySummary`: `totalDevices` 0, every other figure nil, then the Protect figures; a same-day summary with Macs or mobile devices is kept). `ReportEngine.protectCollect` returns the kinds that landed (they become the summary's `collectionSources`); `skipsProAuthProbe` and the launch audit sweep skip a Protect-only workspace, and a scheduled backup of one is the same quiet exit-0 skip a School workspace gets (#213, R13: no refused record, no failure card, no retry, no `pro` command), while an explicit backup (CLI, Backups screen, `schedules add --mode backup`) is refused through `proCommandRefusal`. Closures default to the real statics; tests inject spies; the Pro and School closures take the `WorkspaceID` (folders) and the slot's profile (`-p`) apart (2.12, `run(workspace:)`). The claim is held through the Protect collect, and this Mac's activity is stamped after it (`EnvironmentGate.proceed(coordinating:)`). The scheduled-run path and catch-up-on-wake both route through it. |
| `ManagedAutomation` | (v2.2.0; on-disk reconcile removed 2.8.0) Derives the four managed schedules (freshness/scan/reports/backup) from `AutomationPolicy` on every tick — `desiredSchedules(for:baseProfile:)` — and owns the reserved label set (`owns(_:)` exact membership, NEVER a prefix match, so a hand-built multi-schedule can't collide with it). Pure, and there is nothing left to install or remove: the legacy plist-writing, `launchctl`-calling reconcile and its signature are gone — a policy edit takes effect on the next tick simply because `desiredSchedules` computed something different. `bundleLocationWarning()` (kept; unrelated to reconcile) still feeds the Automation screen banner when the running bundle is outside /Applications or ~/Applications — the Config Doctor's own row for it is gone with the plists. |
| `WebhookNotifier` | (v2.2.0) Opt-in scheduled-run webhook digest. Pure Teams adaptive-card and Slack Block Kit payload builders + a thin best-effort `URLSession` send that never throws into the run; gated on `NotifyConfig.isUsable` (enabled + https URL). Posts after a successful snapshot-only collect and after a successful generate in the scheduled-run path, and, with `notify.heartbeat` on, one "background item ran" card a day from the tick (see **Daily heartbeat**). A configured `notify.url` that does not parse (`endpoint(for:)`) is a failed send, logged under `webhook`, so the overdue day marker and the alert ledger retry instead of recording a send that never happened. A non-2xx answer is logged at `.error` with the status and provider, never the URL; `send` and `sendFailed` take a `DeliveryFailure` that holds the same text, which the failure card's and the heartbeat's "notification failed" lines (stderr, and the run record for the card) append and log under `webhook` at `.error`. Every scheduled-run failure card (`ScheduledRunSignals.notifyScheduledRunFailure`: a refused run, an undecodable config.yaml, a jamf-cli below the floor, a failed collect, generate or backup) goes out once per local day per schedule label and profile for the same failure: the stamp (`DayMarker` `failure-card`, `<day>-<fingerprint>`) lives under `AppSupport/failure-cards/<label>` per Mac, never in the workspace, is written only after a confirmed send (a failed send retries on the next pass), and `failureFingerprint` is a SHA-256 prefix of the credential-redacted reason with digit runs flattened, so a changed number is the same failure and a different reason posts. One stamp holds the latest failure, so A, B, A posts A twice. |
| `FleetRollup` | (v2.2.0) Pure aggregator of a report group's per-profile `DailySummary` KPIs into consolidated metrics with period-over-period deltas. Percentages are **device-weighted** (Σ(pct × devices) / Σ(devices)); counts are summed. The caller passes one latest summary per profile plus the matching prior-period summary; patch compliance and the security score carry no prior across a change of `patchPctBasis` or `securityScoreBasis`. |
| `FleetReportEmitter` | (v2.2.0) Emits a `ReportGroup`'s consolidated report as a `Metric,Current,Previous,Delta` CSV (formula-injection-safe by construction; group name only in the filename) under `_fleet-reports/` in the workspaces root. `priorSummary` selects the delta baseline by lookback (daily 1d / weekly 7d / monthly 30d). `HeadlessRun.swift`'s all-profiles **reports** run emits one CSV per group after the per-profile loop (and a rich workbook via `FleetWorkbookEmitter`). |
| `FleetWorkbookModel` | (2.4.0) Pure aggregator behind the consolidated fleet **workbook**: builds the universal aggregate (via `FleetRollup`, compliance excluded), per-profile rows, baseline-grouped mSCP bands (summed only within a shared baseline — never across frameworks), and a date-aligned trend. Universal KPIs are device-weighted; nil metrics render "—". |
| `FleetWorkbookEmitter` | (2.4.0) Renders a `FleetWorkbookModel` into a 5-sheet `.xlsx` (Fleet Summary / Per-Profile Breakdown / Security Posture / Compliance / Fleet Trend) with embedded `ChartRenderer` PNGs via `OOXMLWriter`, written beside the CSV under `_fleet-reports/`. Pure `workbook(for:)` + thin `emit` IO, mirroring `FleetReportEmitter`; percentages render as `"%.1f%%"` strings (the `CoreDashboard` convention). |
| `CLIInstaller` | (2.4.0) Symlinks the in-bundle executable to `/usr/local/bin/jamf-reports` so the GUI binary doubles as the included CLI (the `code`/`subl` pattern). No privilege escalation: writes the symlink only when the target dir is app-writable, otherwise returns the exact `sudo mkdir -p && ln -sf` command. Inspects the destination first — replaces a stale symlink, never clobbers a real file. `source`/`targetDir`/`fileManager` are injectable for tests. Powers SettingsView's "Install command-line tool". Distinct from `JamfCLIInstaller` (which installs the `jamf-cli` dependency). |
| `DebugLoggingService` | (2.4.0; reworked 2.11) Reads a deployed `com.apple.system.logging` profile for the subsystem through `UserDefaults(suiteName:)`'s managed layer (`managed()`: verbose and private-data state) and locates the bundled `JamfReports-Debug-Logging.mobileconfig` (`bundledProfileURL`; os_log(5)'s `Level {Enable, Persist}` layout under `DEFAULT-OPTIONS`, never `Enable-Private-Data`). It writes nothing: the 2.4.0 switches wrote `~/Library/Preferences/Logging/Subsystems/`, which os_log does not read, and were removed (a file they left is not read or deleted). Powers SettingsView's Logging panel: the profile state, Reveal MDM profile, and copyable `sudo log config --subsystem … --mode "level:debug,persist:debug"` and `--reset` commands. |
| `LogBuffer` | (2.4.0, reworked 2.5.0) In-memory ring buffer (cap 2000, oldest dropped) of this session's diagnostic events. Fed two ways: `AppLogger.event` tees every logged event into it, and `CLIBridge.bufferingOnLine` mirrors the live collect stream from `WorkspaceStore+Refresh`'s GUI-triggered collects (first-collect, heavy-tier refresh, tier refresh). Replaced `LogStoreReader`/`OSLogStore`, which threw a generic "error 0" in signed Hardened-Runtime builds. Powers `LogViewerView`; entries are `LogRedactor`-scrubbed at display/export time, not at capture time. |
| `EAParseHealthService` | (2.5.0) Pure data-accuracy diagnostics for custom EA columns: `assess`/`assessIntCount` grade a column's parse health against the report engine's real type semantics (stricter for percentage/version) and return PII-safe value skeletons (letters→x, digits→9, capped) for the top unparseable values; `coverageDrift` computes per-EA device-coverage change between the two newest decodable `ea-results` snapshot days (files whose decode was salvaged from a truncated snapshot are skipped — a truncated day fabricates drift). Backs the Config Doctor's "Data accuracy" family and the EA-view coverage-drift callout. |
| `MetricAlertEvaluator` | (2.6) Pure evaluator behind the opt-in `alerts:` config block (`AlertsConfig`/`AlertRule` in ConfigDecoder): rules name a `DailySummary` metric key (`filevault_pct`, `patch_pct`, `stale_count`, …), an operator (`below` / `above` / `drops_more_than`), a threshold, and an optional `lookback_days` (default 7, drops rules only). `evaluate(rules:current:prior:)` returns `MetricAlertHit`s; a nil metric never fires (absent data is the dead-man switch's job, not an alert), and a `compliance_pct` drop is skipped when `complianceIsProxy` differs between the compared summaries (a proxy→real basis change is not a fleet regression). The scheduled-run path (`HeadlessRun.swift` `notifyMetricAlerts`) evaluates after any run that collected, skips when the newest summary isn't today's, warns loudly (Console + Run History) when alerts are enabled without a usable webhook or when `resolvedRules` dropped a malformed rule (also surfaced as Config Doctor "Alerts" rows), and posts one `WebhookNotifier.sendAlert` card per day per tripped rule — `MetricAlertLedger` (`<workspace>/automation/.metric-alerts-ledger.json`) dedups so a second same-day collect doesn't re-card, while a rule tripping for the first time later the same day still alerts. The read (`pendingKeys`) and the write (`record`) are deliberately separate and the caller sends between them — the day is claimed ONLY after a confirmed send, so a transient webhook failure retries next run instead of silencing the rule (same discipline as `DayMarker` for the overdue digest). |
| `AutomationHealth` | (2.6; ticker-aware 2.8.0) Dead-man switch for scheduled runs (WorkspaceStore+Automation.swift), covering managed, hand-built, and imported-from-legacy-plist schedules alike. Pure `evaluate(inputs:tickerStatus:wantsTicker:now:)` (`tickerStatus` and `wantsTicker` default to `.enabled` and `true` so pre-2.8.0 call sites still compile) turns per-schedule `LaunchAgentService.ScheduleHealthInput` (a schedule whose profile `CollectRouter.scheduleRunRefusal` refuses, since `scheduledRunSingle` ends it without a record, carries `refusal` and is a `.failing` issue with that sentence as `reason`, never `.overdue`, so the headless overdue digest leaves it out and nothing is written to the workspace; expected fire from `lastScheduledFireDate`, stepped backward across a capped 35-day window; last run from `<label>_status.json` — for a multi/all-profiles schedule the reader falls back to the newest per-profile `<workspace>/automation/<label>_status.json`, so a managed schedule never reads as permanently overdue) into `.overdue`/`.failing` issues with a 60-minute grace — a fire before `ScheduleHealthInput.activeSince` (the workspace directory's creation date) is never overdue — a daily collect whose fire's local day this Mac's `TickState` shows a start on is answered from the start of that day (`TickScheduler.fireAnsweredFrom`, the rule the tick's due check uses, so a morning catch-up that paid the evening fire does not read Overdue after it; the finish is still required, and a peer's or external run, which stamps no local state, is judged from the fire as before) — UNLESS something is scheduled (`wantsTicker`) and `tickerStatus` is `.requiresApproval` or `.notRegistered`, in which case no per-schedule state can be trusted and this collapses to one `.tickerDisabled` issue ("Background item disabled") instead of every schedule reading overdue. `AutomationHealthModel.shared` (@MainActor @Observable) publishes issues computed after `WorkspaceStore.applyAutomationPolicy` at launch and re-evaluated on `willBecomeActive` and by the 30-minute `startPeriodicRecheck` loop; OverviewView shows a summary banner ("Open Automation" action), AutomationView shows an Automation Health section. The once-daily overdue webhook digest is two separate mechanisms sharing one on-disk `DayMarker(name: "overdue-notify")` (`<workspace>/automation/.overdue-notify-last`), stamped only after a successful send so a failed delivery retries: the GUI's private `WorkspaceStore.maybeNotifyOverdue` (called from `refreshAutomationHealth`) is the only one that can carry the `.tickerDisabled` fact, since it evaluates with the app's real `tickerStatus`; `notifyOverdueSchedulesHeadless` (`App/HeadlessRun.swift`), called once per wake from `App/Tick.swift` after any due schedules run, and once per external `--scheduled-run` invocation, always evaluates with the default `tickerStatus: .enabled` and filters to `.overdue` only — a disabled ticker never runs a tick, so that fact never applies there by construction. It evaluates every profile but routes through `OverdueDigestRouting.route`: each profile's overdue schedules go to that profile's own `notify:` webhook, a fleet-wide (`isMulti`) schedule to every usable one, and a profile with no usable webhook gets a `[warn]` line and is never cross-posted to another channel. Only the run's own profiles are routed (another profile's schedule belongs to its own run); profiles sharing one webhook URL get one card holding the union of their issues. Each card is gated by its profiles' `DayMarker`s and, after a confirmed send, stamps all of them. Both senders go through `DayMarker.sendOnce` (2.10): an `O_CREAT|O_EXCL|O_NOFOLLOW` claim (`.overdue-notify-sending`, beside the marker or in the `AutomationStateFile` fallback) for every workspace on the card, so the GUI and a tick cannot both post; a claim younger than `DayMarker.claimStaleAfter` (10 minutes) makes the other sender skip, and the skip is logged (`AppLogger.webhook`, plus stderr headless); an older claim, or one dated more than `SharedWorkspace.clockSkewTolerance` ahead, is taken over; a folder at the claim name is never entered or removed, so that workspace sends without a claim and logs one `[warn]`; and a failed send leaves neither claim nor stamp. `AutomationHealthModel.attentionItems` (2.11) holds the active profile's open attention items, read off the main actor in `refreshDataFreshness`, newest first, less the dismissed ones; `GlobalHealthBanner` shows them as one "Needs attention" entry (see **Needs attention (2.11)**). |
| `PatchVelocityBuilder` | (2.6) Pure adoption-velocity engine: reads every dated `patch-status` snapshot (one decode per file, one point per LOCAL calendar day — the day-bucket zone must match `dateFromSnapshotFilename`'s local-time parsing, manifest.json excluded), joins `PatchReleaseDateService` release dates (id-first, name fallback), and emits `TitleVelocity` per title: adoption series, `daysBehind`, and `daysTo50`/`daysTo90` — nil unless the threshold crossing was actually OBSERVED in the series (never estimated; a series that starts above threshold reports nil). Feeds the PatchView velocity card (5 slowest titles + adoption chart) and the "Patch Velocity" xlsx sheet. Per-OS-version adoption HISTORY is the deferred 2.7 half. **Version history (2.13, wave B1):** `versions(days:lookup:)` splits each title's series into version windows (a window opens on the first day Jamf's `latest` names the version and closes when another non-blank `latest` appears; a returning version opens a new one; a blank `latest`, a missing day or `total == 0` adds no point; a window with no points is dropped), each with an outcome from its series alone (`VersionWindow.Outcome`: reached 90%, already at 90%, superseded, open, whose English `label` the workbook and HTML print and the screen shows through `LShown`) and days to 50%/90% from its release date by `daysToThreshold`'s rules. `summary(_:periodDays:now:)` is the fleet figure, counted in windows: nearest-rank median and 90th percentile of days to 90% over crossed windows with a release date (at least 5), with no-release-date, superseded, not-yet and already-at-90% counted apart. `compute` takes each title's release date, days behind and days to 50%/90% from its latest window (`latestWindowByTitle`, used only when its version is the one Jamf named on the newest day that named one, else the whole series; the newest `patch-release-dates` date for the title when the version string does not match), so Patch Velocity and Version History are one calculator; `computeWithVersions` gives every reader both, and the sidecar read, from one read of the history. |
| `SnapshotManifest` (writer) | (2.6) `record(snapshotFile:data:)` writes/updates the per-kind `manifest.json` (schema v2, SHA-256, atomic staged write; a corrupt existing manifest is replaced, never thrown). Called from `ReportEngine.saveSnapshot` when `jamf_cli.require_manifest` is true, so `verify`'s `.mismatch` state is reachable for app-collected snapshots (previously only the retired Python collector wrote manifests). A manifest-write failure logs and never fails collect. SOFA / patch-release-dates / `.last` state files write through other paths and are not yet stamped (follow-up). |

**Intelligence layer (2.5.0 — opt-in, macOS 27+, off by default).** `AIConfig` decodes the `ai:` config.yaml block on every toolchain/OS (parsing is independent of FoundationModels availability); `enabled` gates all model use and `tier` has one value, `on_device`; `pcc` and `external` read as `on_device`, and the next Settings save drops them (`saveBlock` through `ConfigSchema.retiredKeys`, with a `config.yaml.bak-` copy first) along with the `external:` block and `lock_on_device`. **Apple Foundation Models is on-device only** — the `fm` CLI lists exactly one model ("system — On-device Apple Foundation Model") — so as of 2.7.0 the app carries no Private Cloud Compute code at all: the `pcc` tier, `PCCEntitlement`, `PrivateCloudComputeLanguageModel` construction, the `lock_on_device` override that existed to refuse PCC, and the Settings model picker are all gone. PCC was never reachable for this app anyway (its entitlement is Apple-granted and tied to App Store distribution, which a Developer ID build cannot obtain). Backward compatibility is free rather than a shim: `resolvedTier`'s unknown-value fallback lands a legacy `tier: pcc` on `.onDevice`, a stale `lock_on_device` key is ignored by the decoder, and the next Settings save normalises the file. `AIConfigLoader`/`AIConfigWriter` read/write the `ai:` block directly through `ConfigLoader`/`YAMLCodec`, deliberately NOT through `ConfigService`'s managed-key editor contract (that surface owns a fixed key list for the Config tab). Every real model call goes through a seam protocol (`FleetInsightGenerator`, `RunFailureExplaining`, `ReportNarrativeGenerating`) with an ungated `StubXxx` conformer (disabled/unavailable/pre-27 toolchain) and a `#if canImport(FoundationModels) && compiler(>=6.4)`-gated `FoundationModelsXxx` conformer (real model, macOS 27 only) — the gate compiles out entirely on the default toolchain. `ModelAvailability` collapses the compile-time gate, the `@available(macOS 27)` runtime check, and `SystemLanguageModel`'s own availability into one renderable enum. UI surfaces are hidden entirely on pre-27 hosts via the synchronous `ModelAvailability.platformSupported` (2.6). **Managed AI policy (2.11):** the `AIPolicy` preference (`Intelligence/AIPolicy.swift`; `off` or `onDevice`, any other value reads as `off`, absent leaves each workspace's `ai:` block in charge) is applied by `AIConfigLoader.load(profile:defaults:)` through `AIConfig.effective(policy:)`, the one reader every insight card, the run-failure explainer, the report narrative and Settings use; `off` turns AI off whatever config.yaml says (Settings' AI switches locked, `AIConfigWriter.save` refuses `enabled: true`), `onDevice` allows only the on-device tier (`AIPolicy.allows`). Headless paths never read AI settings. `AIInsightCard` renders the seam's output on five screens (Overview, Trends, Audit, Security Posture, Compliance Posture); each passes a `FleetInsightInput` (see the `FleetInsightInput` row). The run-failure explainer (`RunFailureExplainer.swift`, RunsView "Explain this run") is on-device-ONLY: `RunFailureInput`'s initializer is private; the only constructor, `build(...)`, fully redacts (`LogRedactor` + `DiagnosticRedactor`) and tail-truncates a log excerpt before it can exist as a value, and the only model the real explainer constructs is `SystemLanguageModel.default`, so a log excerpt has no off-box path whatever `tier` says (`runFailureGeneratorKind`/`GeneratorKind` were removed). `ReportNarrative.makeForGUIGenerate` (`ReportNarrativeGenerator.swift`) writes an aggregates-only exec-summary paragraph only when `ai.include_in_reports` is true as well as `ai.enabled` (`AIConfig.writesReportSummary`, 2.10; off when absent, so the insight cards can be on while reports keep to the figures), called ONLY from GUI generate flows (OverviewView/GenerateSheet `runGenerate`) — headless/CLI/scheduled paths never call it, so `aiNarrative` stays nil there; generation is raced against a 10-second timebox and the model's output is HTML-escaped before it lands in a report.

**Managed automation model (v2.2.0 — "set policy, not cron jobs"; on-disk mechanism replaced by the ticker in 2.8.0).** `AutomationPolicy` (Models/AutomationPolicy.swift) is a single app-level `@AppStorage` JSON value (key `automationPolicy`, lenient `decodeIfPresent` so a new field never wipes a saved policy). `isManaged` is the master switch and **defaults off**. On or off, the schedule set is never stored for managed automation — `ManagedAutomation.desiredSchedules` derives it fresh from the policy every time the bundled agent's `--tick` (or an external scheduler's `--scheduled-run`, sharing `runSchedule`) evaluates what is due, so adding or removing a workspace profile is picked up automatically with no schedule to rewrite; `excludedProfiles` is enforced as a run-time exclusion (all workspaces, minus excluded — never a positive `--multi-profiles` list). `WorkspaceStore.applyAutomationPolicy` (launch, and whenever the policy changes) imports any legacy plist into `ScheduleStore` once, registers or unregisters the one `SMAppService` agent depending on whether anything is scheduled, and re-evaluates the dead-man switch. `report_groups` (a `[ReportGroup]` on `AutomationPolicy`, NOT in config.yaml) drives the consolidated fleet report. The opt-in webhook digest lives in config.yaml's `notify:` block (`NotifyConfig`). Catch-up-on-wake (`WorkspaceStore.catchUpCollectIfNeeded`, launch + `willBecomeActive` + the 30-minute re-check) is a GUI-only backstop that collects the day's freshness snapshot for managed automation if it hasn't happened yet, gated by the per-kind cadence filter in `ReportEngine.collect` (`force: false`) — separate from, and narrower than, the tick's own catch-up rule (`TickScheduler.due`), which covers every schedule (managed and hand-built) whether or not the GUI is open. NOTE: the once-per-day guard in `collect` applies ONLY to a FULL-tier collect; the GUI backstop passes `[.refresh, .inventory]`, so that guard never fires here — the cadence filter is the real dedupe.

**Management health (2.12).** `ManagementFacts` (`Models/ManagementFacts.swift`) is one Mac's management fields from the `computers` row (MDM profile expiry, Jamf binary version, user-approved MDM, MDM capable, supervised, Automated Device Enrollment, attestation, Recovery Lock, Activation Lock, external boot, auto-login, Remote Desktop, Lockdown Mode, battery), every field Optional and decoded per field; it is built only in `DeviceInventoryService.recordFromComputer` and rides on `DeviceInventoryRecord.management` (records that merge with differing facts get nil). `ManagementHealth` (`Models/ManagementHealth.swift`) is the one calculator every surface reads: `figures` per `Finding` (the matching Macs and the number that reported the field; a finding no Mac reports has no figure), `toggles` (neutral on/off counts), `values(_:)` (per-value breakdowns, Jamf's strings as given), `needsAttention(_:)` (a gap or warning finding). Unmanaged and binary-missing Macs are in no finding. An expiring MDM profile (inside `thresholds.cert_warning_days`, 90) is split by `StaleRule` into still checking in (a warning), also stale (a neutral count: the stale list already holds it) and check-in unknown; "binary behind" compares with the newest major.minor in the fleet and is neutral. `EnrollmentTokenSnapshot` (`Models/EnrollmentToken.swift`) reads `tokenExpirationDate` (date-only, a local day) from the newest `device-enrollment-instances` snapshot. Surfaces: the Health Audit card (`ManagementHealthSection`, built off-main in `AuditView.loadCached` through `ManagementCard`), the Computers `.management` filter and detail section, the "Management Health" workbook tab (`SheetID.managementHealth`, after Check-in Health), and HTML "Needs attention" sentences plus intervention rows. A snapshot whose rows carry none of the fields (`judgedAnything` false) gives no card, tab or HTML rows, never an all-clear; an unreadable `computers` snapshot reads "could not be read" on the card and is a `[warn]` and a skipped tab in the workbook. Per-value breakdowns are capped in one place (`cappedValues`: the five most common, "N of M values", each through `ConfigSchema.displayText`), since the values come from a snapshot a peer can write; numbers from snapshots go through `wholeInt` (out of range is not reported). Nothing is in the daily summary, Trends or alerts yet (#421). Protect's `signaturesVersion` and `lastDisconnectionReason` are decoded on `ProtectComputerRow` and shown on the Protect screen and tab. Design: `docs/superpowers/specs/2026-11-15-management-health-design.md`. **Enrollment safety net (2.13, amendment part 1).** `ade-devices` (`pro device-enrollments devices <id>` per instance of today's `device-enrollment-instances` snapshot, ids through `ReportEngine.isNumericID`, and one unusable id skips the walk; `collectADEDevices` in `ReportEngine+ADEDevices.swift`: every instance must answer, a `totalCount` that differs from the rows fails the kind, a timeout stops the walk at once, exit 4 on an instance is an ordinary failure, nothing is saved unless all answered; a missing or other-day instances snapshot is a `[skip]` recording nothing; `.followsEnrollmentInstances` in Data Sources) and `computer-prestage-scope` (`pro computer-prestages scope`) are `serverStateKinds` (1.38.0, `.mac`, inventory tier, `ade-devices` outside `callTimeout`), planned in any run that plans `computers` (`planCollect`) and with `ade-devices` after the instances under `slowLast`. `ServerHealthReduction` keeps `{instances, rows}` of `serialNumber`, `model`, `profileStatus`, `profilePushTime`, `prestageId` and the instance id, and `{serialsByPrestageId}`. `EnrollmentSafetyNet` (`Models/EnrollmentSafetyNet.swift`) reads both through `ServerHealth.loadFact` with the `computers` records and judges only when the three are from one local day, the `computers` snapshot could be read (nil records: not judged, never an empty fleet), and `state/site-scope.json` is `notApplicable` (an API-client login, which has no site; the writer leaves `computersCompared` unset there) or `whole` with `SiteScopeRecord.computersCompared` true (absent reads as not compared, so a `whole` from the mobile side alone judges nothing); otherwise it says why. Serials match through `HardwareEncryption.serialKey`; a device row is a Mac when its model starts with Mac or iMac. Finding A is an enrolled, managed Mac with the binary whose serial no prestage holds; finding B (`setupStarted`) is a Mac not in inventory whose `profileStatus` is `PUSHED` with a `profilePushTime` (`ISO8601Time.parse`) within `setupWindowDays` (30) calendar days of the device list's stamp, judged only when the `computers` snapshot is no older than the push (else the row is not counted), listed with no Computers link; the facts count Macs assigned and never enrolled (a row with no model is a Mac when inventory holds its serial), Macs not on the ADE list (only when every instance answered) and devices not judged as not Macs. Surfaces: an "Enrollment safety net" section on the Management health card (`ManagementCard.safetyNet`, Jamf Pro only), the chip-only Computers filter `.noPrestage` (rebuilt from the three snapshot stamps carried as `EnrollmentSafetyNet.Stamps`), rows after the Management Health tab's own, and one Needs attention sentence. Design: `docs/superpowers/specs/2026-12-07-enrollment-patch-settings-amendment-design.md`.

**Jamf School device health (2.12).** A School workspace gets none of Management health (it reads the Jamf Pro `computers` snapshot); its equivalent is `SchoolDeviceHealth` (`Models/SchoolDeviceHealth.swift`), one calculator over snapshots School already collects: Automated Device Enrollment devices not enrolled (a `school-dep-devices` serial, trimmed and case-folded, that no `school-devices` row outside the trash holds), with breakdowns by DEP `status` (as School gives it) and enrollment profile, users with no device, device groups with no members (smart and normal apart), and classes with no devices, students or teacher. Every figure is a neutral `{count, of}`, never a gap, warning or colour: on a real district most users have no device and most groups are empty. A figure whose snapshot is missing is absent; one whose snapshot is present but undecodable is in `unreadable` (`SchoolFleetService.Snapshot.unreadable`) and reads "could not be read"; a wrong-type field leaves the denominator. Breakdowns use `ManagementHealth.maxShownValues` and `ConfigSchema.displayText`. Surfaces: the "Device health" card on the School Overview (`SchoolDeviceHealthCard`) and a "Device Health" tab appended last in the School workbook (after the Protect tabs; skipped with no figure). Not yet: School figures in the daily summary, DDM reports (#421).

**Server and admin health (2.13).** `ServerHealth` (`Models/ServerHealth.swift`) is the one reader of the server-health snapshots, behind the Health Audit's "Server and admin health" card (`ServerHealthSection`), the workbook tab "Server and Admin Health" (`SheetID.serverAdminHealth`, Full Instance and Operational; "Deployment Health" follows it as the last core tab) and the HTML Needs attention sentences. The sources are the built-in CA's expiry (`certificate-authority`, `pro certificate-authority active`, inventory tier) and Jamf Pro's notifications (`jamf-pro-notifications`, refresh tier, counted by type, only what this login sees), both jamf-cli 1.38.0 and later (rows in `ReportEngine.minimumJamfCLI`, the version table wave E added; below it or with the version unknown, `CollectSkipReason.needsJamfCLI`), on a Jamf Pro workspace whose own login is not Platform auth (`.serverHealthNotOnGateway`). `ReportEngine.serverHealthKinds` is the set the shared seams read: a 180 s per-call limit, exit 7 as a failure, and `ServerHealthReduction`, an allow-list reduction that saves only the figure a screen needs (`notAfter`, one `{type}` per notification, or the opt-in counts) whatever `keep_account_names` says. A refusal (exit 5, a missing permission, with no landing yet) or exit 4 (`FailureCause.notConfiguredOnServer`) is advice: `StateFileStore.isAdvisory` holds the kind for `advisoryHold` (7 days, `.notPermitted`, `.notConfigured`), Data Sources and Config Doctor (`server_health.not_permitted`, `.suggest`) say so, and it is never `[partial]` or a banner; a refusal after a landing is an ordinary failure, and Collect now probes at once. `CredentialExpiry` (`Models/CredentialExpiry.swift`) is the one expiry calculator (an ISO instant or a `yyyy-MM-dd` day, whole calendar days on the Mac's calendar, `thresholds.cert_warning_days` as the warning window) shared with the ADE token. The daily summary gains `serverCredentialExpiries` (by key `ca`, `ade:<id>`, as text, so every Mac writes the same value), `jamfProNotificationCount` and `lapsPendingCount`, each nil unless measured: expiries carry from the newest snapshot within `max_cache_age_hours`, the counts only when their kind landed this run (`ServerHealthSummaryFigures`, `withEnvironment`, `filling(from:)`); `serverCredentialSoonestDays` is computed from the stored text. Alert metrics `server_credential_days_left` (below only, one card per credential at the threshold and again when it expires, `evaluateCredentials`), `jamf_pro_notification_count` and `laps_pending_count`; Trends offers `serverCredentialSoonestDays`, `jamfProNotifications` and `lapsPending` on a Jamf Pro workspace whose summaries carry them. **Admin hygiene is opt-in.** `laps-pending-rotations` (`pro local-admin-password pending-rotations`), `admin-accounts` (`pro accounts list`) and `api-integrations` (`pro api-integrations list`) are in `ReportEngine.serverHealthOptInKinds`: the planner skips them with `.notOptedIn` unless `jamf_cli.collect_opt_in` lists them (an item that is not text is dropped and the rest kept, as the pin reads it; the writer compares with the pin through `collectOptInText`), `optionalKinds` leaves them out (no `collect_skip` switch; `CollectSkipConfigWriter.setCollecting` throws `.optInSource`), and `expectedKinds`, `CollectSourcesPlan` (`SourceSwitch.optIn`) and `CommandCatalog` (`collectArguments` leaves their argvs out, `optionalPrivileges` lists *Read Accounts*, *Read API Integrations*, *View Local Admin Password*, shown in setup as optional with the LAPS warning, as *View Local Admin Password* can also read the passwords LAPS holds) follow. The one reader is `SharedConfigPin.collectOptIn(configured:profile:)`: the pin holds the CONFIRMED set (`Key.collectOptIn`), a source is on only while the file lists it AND this Mac confirmed it, a removal drops out of the effective list and the confirmed set at once (`repinningBackupOptOuts`), and an addition, at first sight or from a peer, waits for a Confirm; `CollectSkipConfigWriter.setOptedIn` writes a removal even while a peer's addition waits and refuses an addition then. The reductions save counts only (`{totalCount}`; accounts `{total, fullAccessLocal, fullAccessFederated, withFailedLogins, passwordOlderThanYear, passwordAgeUnknown}`, with `lastPasswordChange` read as UTC; API clients `{total, disabled, enabledWithTokenOverOneDay}`), so no username, name, email, client ID or display name reaches disk. Config Doctor adds `server_health.opt_in_unknown` and `server_health.laps_privilege` (both `.warn`). **Volume purchasing and ADE syncs.** `volume-purchasing-locations` (`pro volume-purchasing-locations list`, inventory tier) and `device-enrollment-syncs` (`pro device-enrollments syncs`, refresh tier) are two more `serverHealthKinds` (1.38.0, *Read Volume Purchasing Locations*, *Read Device Enrollment Program Instances*). A list row that lacks `tokenExpiration` or a licence count (one 11.34 server leaves them off) is filled by `pro volume-purchasing-locations get <id>` (`ReportEngine+VolumePurchasing.swift`, `fillingVolumePurchasingDetails`): at most `maxVolumePurchasingDetails` (20) calls, an id sent only when it is safe in a positional slot, `runStop` asked before each call (a stop saves and records nothing), no call started past `volumePurchasingWalkBudget` (a TaskLocal, `serverHealthTimeout`; the rest land not reported, one `[info]` line), exit 4 on one location drops that row, any other failure fails the kind, and only the walk's own outcome records its duration. The reduction keeps `{id, locationName, tokenExpiration, totalPurchasedLicenses, totalUsedLicenses}`, never the Apple ID, email or app list. ADE syncs keep the newest row per instance as `{instanceId, syncState, timestamp}` (`ADESyncTime.parse`: a time with no zone is read as UTC, `+0000` accepted), failing instances first, then newest, at most `maxADESyncInstances` (50); `ServerHealth.ADESync.isFailing(state:)` is the one rule (any trimmed state but `SUCCESSFUL`; absent or blank is not reported), and instance names come from the `device-enrollment-instances` snapshot. Each volume purchasing token is a credential row keyed `vpp:<id>` (`vpp#<index>` for an id unsafe as a key; `ServerHealth.isVolumePurchasingKey`) in `serverCredentialExpiries`, capped with `ReportEngine.capped` at 20 per prefix, and the alert card names the kind of credential, never the location. The card shows "ADE syncs" and one row per failing instance, then "Volume purchasing licences"; the workbook tab has an "ADE syncs" section between Credentials and Notifications and "Volume purchasing licences" after Notifications; the HTML report adds one sentence per failing instance. The daily summary records `adeSyncFailingCount` only when the kind landed this run; alert key `ade_sync_failing_count`, Trends metric `adeSyncFailing` (lower is better, Jamf Pro only). **Server version.** `jamf-pro-version` (`pro jamf-pro-version list`, `ReportEngine.jamfProVersionKind`, inventory tier, both sides, optional in `collect_skip`) is NOT a server-health kind: the Platform API serves it, so a Platform login collects it and a refusal is an ordinary failure; it shares only the 180 s limit (`callTimeout`). `ManagementHealth.serverVersion(dataDir:)` reads the newest snapshot at any age (Jamf Pro is not downgraded, so an old one can only undercount) through `ConnectionCheck.jamfProVersion`; `ManagementHealth(serverVersion:)` judges every Mac reporting a binary against the server's major.minor (`BinaryVersion` drops the `-t` suffix), and without it keeps the fleet comparison (two or more distinct versions). `ManagementHealth.binaryBaseline` (`.server` or `.fleet`) gives the one title the card and the workbook print; the finding stays neutral. A 2.12 Mac sharing the workspace drops the new summary fields when it rewrites a summary. Design: `docs/superpowers/specs/2026-11-24-server-expiry-admin-health-design.md`.

**Deployment and patch policy health (2.13).** Two Jamf Pro kinds, `ReportEngine.deploymentKinds`: `app-installers-deployments` (`pro app-installers-deployments list`) and `patch-policies` (`pro patch-policies list`), on the refresh tier, both optional (`jamf_cli.collect_skip`), `.mac` in `sourceSides`, collected from jamf-cli 1.35.0 (rows in `ReportEngine.minimumJamfCLI`; older or unknown is `CollectSkipReason.needsJamfCLI`, recording nothing), and on a Platform API profile too (jamf-cli's catalog and Jamf's Platform API reference list `applications:read` and `patch-policies:read`; not yet run through a gateway). They share wave A's 180 s call limit and its exit-7-as-failure rule, but not its Platform skip or missing-permission quiet path: a refusal is an ordinary failure. `DeploymentSourceReduction` saves each row through an allow-list with strict JSON types (whole numbers 0...`SummaryJSONParser.maxSummaryNumber`), never a site, group or category name. Exit 4 is "not set up on this server" for the kinds in `ReportEngine.notSetUpOnExit4Kinds` (wave A's kinds and `app-installers-deployments`); for those in `untilFirstLandingKinds` (App Installers) only until the kind has landed once, after which exit 4 is an ordinary failure; `StateFileStore.isAdvisory` holds it for `advisoryHold` and Data Sources says so. `DeploymentHealth` (`Models/DeploymentHealth.swift`) is the one calculator: per row, in order, not enabled, unmeasured, nothing in scope, under `minimumInScope` (10 Macs), critical, warning, below; the fleet is each row's own scope (App Installers: installed + available + in progress + failed; `unqualified`, Macs assigned to another deployment, is a column and never in scope; patch policies: completed + deferred + failed + pending), and shares compare in integers, so exactly a level is at it. The levels are `thresholds.deployment_failure_warning_percent` and `deployment_failure_critical_percent` (10 and 25), read only through `ThresholdsConfig.resolvedDeploymentLevels` (a value outside 1-100 takes its default; a warning above critical takes both defaults); Config Doctor names either case (`thresholds.<key>`, `.order`). App Installers rows also show whether the deployed version is pinned (`MANUAL`) or lagging the latest. Surfaces: the Health Audit card (`DeploymentHealthSection`, Jamf Pro and not mobile-only), the "Deployment Health" workbook tab after "Server and Admin Health" (`SheetID.deploymentHealth`, Full Instance and Operational), the HTML "Deployments and patch policies" section in the Patching group and its Needs attention sentences. The daily summary gains `appInstallersHealth` and `patchPolicyHealth` (`DeploymentSummaryGroup`: judged, at warning, at critical, and the levels and floor used), written by `ReportEngine.deploymentSummaryFigures` from `finalizeEnvironmentSummary` only for a kind that landed this run (a landed empty list is a measured zero; unreadable or not set up writes none), kept per group by a later run and by `filling(from:)`, decoded leniently and range-checked with the other environment fields; `CollectRouter` passes the configured levels. Trends offers `appInstallersAtLevel` and `patchPoliciesAtLevel` (never score cards, not School, not demo), compares a change only within one basis (levels and floor) and shows `TrendStore.deploymentLevelsNote` for the newest basis change. No alert keys yet. Design: `docs/superpowers/specs/2026-11-25-deployment-and-patch-policy-health-design.md`. **Cannot patch (2.13 amendment, part 2):** `patch-title-configurations` (`pro patch-software-title-configurations list`, `ReportEngine.patchTitleConfigurationsKind`) joins `serverStateKinds` (so the server-health rules apply, the Platform skip included), refresh tier, jamf-cli 1.38.0, `.mac`, and is collected on each day's first run as the deployment kinds are (`ReportEngine+CollectPlan.swift`). Its reduction keeps `id`, `softwareTitleName`, `patchSourceEnabled` and `packages[].version`. Each patch-policy `Row` gains `titleConfigurationId` and `targetPackage` (`TargetPackageState`: `hasPackage`, `noPackage`, or `notJudged` with the reason: not a patch policy, enabled not reported, disabled, titles not collected, not read (unreadable, planted or failed with no snapshot) or not from the same local day, no title configuration, title not found, a title ID listed more than once, packages not reported (any package without a string version drops the list in the reduction), no target, not a version such as "Latest"; versions compare trimmed and exact), set in `DeploymentHealth.load` outside `judge` from one read of the title snapshot (`loadWithTitles`, `PatchTitlesState`, `titleLookup`), so the levels, `DeploymentSummaryGroup` and the Trends basis do not move. `patchTitleFacts` gives the titles with `patchSourceEnabled == false` (absent is not off), only from a current snapshot (`staleDate`: failed since or past `max_cache_age_hours` leaves it out). The tab's "Target package" cell is English (`targetPackageText`). The card lists "Cannot patch" rows first and the patch-source-off count; the tab appends a "Target package" column and lists the patch-source-off titles after the section; the HTML report adds one Needs attention sentence (`cannotPatchSentence`) for a current snapshot.

**Management settings (2.13 amendment, part 3).** `ReportEngine.serverStateKinds` (`sso-settings`, `client-check-in`, `re-enrollment`, `log-flushing`) is unioned into `serverHealthKinds`, so every server-health rule applies with no new path: the quiet refusal and 7-day hold, the 180 s call limit, exit 7 as failure, the Platform skip and the reduction before disk. `untilFirstLandingKinds` is `app-installers-deployments` plus `serverStateKinds`: exit 4 reads "not set up" only until the kind first lands. Inventory tier, jamf-cli 1.38.0 (`minimumJamfCLI`), optional in `collect_skip`, not opt-in; `client-check-in` is `.mac`, the others `.both`. The matrix row runs `get` (`log-flushing list`); for the three in `settingsHistoryKinds`, `collectOneKind` then runs one `history --sort date:desc --limit 1` (`fillingSettingsHistory`, as the volume purchasing walk does; best effort: once, no retry, its jamf-cli output kept out of the run log, skipped when `runStop` answers, its time counted in `<kind>.took`) and hands `{get, history, historyError}` to `saveCollectedPayload`. That call records nothing in `state/` and never changes the outcome: a failed one saves `historyRead: false` and logs `[info] <kind>: change history not read (<cause>)`; jamf-cli's `null` for an empty history is read. `ServerHealthReduction.settingsFields` is the allow-list (typed; a value of another type is left out), plus `historyRead` and `lastChanged` (the newest row's date, kept only when it parses; a newest row with no readable date is not read). Never saved: the SSO `samlSettings`, `oidcSettings`, `enrollmentSsoConfig` and `groupEnrollmentAccessName`, every history row's `username`, `note`, `details` and `id`, and `sso-settings failover` (never run). `ManagementSettings` (`Models/ManagementSettings.swift`) reads each group through `ServerHealth.loadFact` (now internal; `ServerHealth.Fact.settings`), labels in one table (`LK`, English, shown through `LShown`), and judges no value; `changedRecently` is within 30 calendar days before now, inclusive. `Group.isServerWide` is `ReportEngine.sourceSides` saying `.both`. Surfaces: the Health Audit's "Management settings" card (`ManagementSettingsSection`, after the Deployment health card, any Jamf Pro environment, server-wide groups only on a mobile-only one; changed groups, then "N groups unchanged in 30 days", then each other group's state; no values) and the "Management Settings" tab (`SheetID.managementSettings`, the last core tab, Full Instance and Operational; skipped when no group was collected; a Mac-only group is left out when `FleetState` skips the Mac side). No HTML sentence, summary field, alert or Trends metric. `CommandCatalog.collectArguments()` leaves the `serverStateKinds` rows out; `usedWhenGrantedArguments()`/`usedWhenGrantedPrivileges()` (less every required privilege; `bundledUsedWhenGrantedPrivileges`) feed onboarding's "Used when granted; the app works without them" group. Config Doctor's `server_health.not_permitted` row is titled "Some server sources are not permitted" and, when jamf-cli names no privilege, names the catalog's (`CommandCatalog.privileges(forKind:)`, with probes only). Design: `docs/superpowers/specs/2026-12-07-enrollment-patch-settings-amendment-design.md`.

**Jamf School device scan (2.12).** `ReportEngine.runSchoolDeviceScanStep` (`Engine/ReportEngine+SchoolDeviceScan.swift`) runs one `school devices get <udid>` per device and saves `school-device-detail` (`schoolDeviceDetailKind`): rows are an allow-list, `{udid, serialNumber, batteryLevel, deviceEnrollType, totalCapacity}`, a wrong-type value left out per field, no device name. It is a step of its own in `CollectRouter.run`, after the coordination gate's block has closed (the School collect, Protect, Security Cloud and `finalize()` done, the shared-workspace claim released) and after the trailing credential and account-name passes (see **Legacy residue (2.13, W9)**), still inside the tick lock; it never throws out of the router or changes the collect's result. `planSchoolDeviceScan` decides once, in the router, and the plan rides on `LandedSources.schoolScanPlan`: the run's tiers hold `.scan`, `jamf_cli.collect_skip` does not list the kind, the state folder is available, and the last attempt is 7 days old (`schoolDeviceScanInterval`, through `CadenceResolver.isDue`, so the tick's tolerance applies; a stamp ahead of now reads as absent). `force` never bypasses it (every GUI collect passes it, so it cannot mean "a person asked"). **Passes (2.12, large-fleet L3, as for Jamf Pro):** each row carries `scannedAt` (`SchoolDeviceDetailRow: DeviceScanRow`, keyed by lowercased UDID; a row without it takes its file's stamp); the round is the Jamf Pro one's `state/device-scan.round` (`DeviceScanRound`, `history` tally only; a workspace is never both), read through `DeviceScanPasses.round(in:now:)`. While a round is open, any run takes one pass a local day, whatever its tiers, unless the round's last pass or the attempt stamp is today. A pass takes the devices not yet attempted this round, never scanned first, then the oldest `scannedAt` (`schoolPassOrder`; not by location: the captured `school-devices` rows carry none), and stops starting devices after `jamf_cli.scan_budget_minutes` (router: `SchoolDeviceScanLimits.budget`) or when `runStop` answers. Every pass writes one whole-fleet snapshot (`DeviceScanPasses.merged`: devices gone from `school-devices` and rows older than 21 days dropped, a failed device keeps its earlier row). A pass that leaves devices for later records the round, no failure, and puts the earlier stamp back, so the cadence does not advance; the pass that attempts the last device lands the kind. The 25% rule counts the round's earlier failures over the round's whole fleet. An earlier snapshot that cannot be read is replaced only by a scan of every device, which then ignores the budget (School has no forced scan). The Device Health card says "Scan in progress: N of M devices scanned this round" while a round is open (`SchoolFleetService.Snapshot.deviceScanRoundAttempted`). The attempt stamp is written when the scan starts (a peer sees it as not due) and restored when the scan is cancelled. Its input is the `school-devices` bytes this run landed (`LandedSources.schoolDevices`), never a re-read; with none it logs `[skip] school-device-detail: school-devices did not land this run`. A scan-only School run (`[.scan]`) collects `school-devices`, ignoring its 12-hour cadence, only when the scan is due, and is otherwise the no-op it was. The loop is School's own (four at a time, `deviceCallTimeout` per call, no Jamf Pro token probe; it shares only `run` with the Jamf Pro scan) and stops, writing nothing and ending the round, when the round's failures pass 25% of its devices, when a pass's first min(20, devices) calls all fail, or on exit 3, 5, 6 or 8 (the 60-minute deadline is gone: the budget ends a pass instead). It never logs `[partial]` (a not-written scan is `[warn] school-device-detail not written: …`, gaps are `[info]`), so Run History stays OK and the tick's same-day retry is never triggered. The kind is in neither `knownCollectKinds` nor `CollectionTier`, so no workspace expects it in Data Freshness; `CollectSourcesPlan` lists it and `CommandCatalog` knows the command. `SchoolFleetService.loadDeviceDetail` reads it (joined to devices by lowercased UDID) and `SchoolDeviceHealth` adds its figures: enrollment type and storage breakdowns with their denominators, "battery 1 to 20% when scanned" (`lowBatteryPercent`) and "battery reported as 0" apart, and the last scan or a failed last attempt. The card and the workbook show them (four columns appended to "Device Inventory": Enrollment, Storage (GB), Battery (%) when scanned, Scanned; rows on Device Health); the School Devices screen has no columns for it yet (#421). Design: `docs/superpowers/specs/2026-11-15-school-device-scan-design.md`.

**Account names in saved snapshots (2.12).** `saveCollectedPayload` removes, before a snapshot is saved, the account names and contact details no reader opens: `ReportEngine.reducingComputers` (purchasing cut to `poDate`, plus `computerAccountNameKeys`), `droppingLostModeText(removingAccountNames:)` (`mobileAccountNameKeys`) and `keepingEnrollmentIdentity` (`id`, `name`, `serverName`, `tokenExpirationDate`); a top-level `null` or `[]` is an empty answer and is saved as it is; a payload that cannot be reduced is not saved and a failure is recorded. `userAndLocation.username` and `email` stay (Offline Outreach). Also removed: `remoteManagement.managementUsername`, and `username` from the `device_failures`/`device_pending` rows of `app-status` and `profile-status` (the patch and update failure reports keep theirs, which screens read). The Device Lookup cache is written through `reducingDeviceDetail` (the flat `pro device` rows by label, a mobile lookup by its `location` layout); the screen gets the live data. An array payload with a non-object element is not cached. Snapshot services read through `BoundedFile.readSnapshotLogged`, rooted at the data folder, so a kind folder replaced by a link is refused (2.12). `SnapshotManifest` reads and verifies manifests through `readManifest`, rooted the same way, `record` refuses a linked kind folder, and `JamfCLIDecoder`'s `rows(at:logging:)` uses the rooted read. `jamf_cli.keep_account_names` (boolean, absent is false, a non-boolean reads as false and Config Doctor names it) keeps them; `collect` resolves it once through `SharedConfigPin.keepAccountNames`, which follows the `protect.backup_on_synced_storage` rule: false applies at once, true (also at first sight, or when an existing pin learns the key) waits for a Confirm on this Mac. Config Doctor's `accountNameRows` say which applies and warn when names are kept on shared storage. Snapshots saved before 2.12 are reduced by the 2.13 account-name pass on local storage, and on shared storage by Config Doctor's Remove account names action (see **Legacy residue (2.13, W9)**); the reducers take `sortedKeys` (off in collect).

**Needs attention (2.11).** An actionable warning that used to reach only the run log also
opens an attention item (`AttentionItem`, `Models/AttentionItem.swift`): a persisted `AttentionCode`
(`webhookRejected`, `schoolZeroDevices`, `eaSnapshotUnreadable`, `fleetDriftLargeChange`,
`protectBackupSkipped`, `protectBackupPartial`, `lostModeStripFailed`), a short message with no
device data, URL or secret (`sanitized`: `LogRedactor.redactedForSharing`, URLs removed, 160
characters), `first_seen`, `last_seen`, `count`, the profile and the run's log name. The emit
site calls `AttentionLog.raise` beside its `[warn]` line and the check that passes calls
`AttentionLog.clear`: a confirmed webhook send (success digest, failure card, heartbeat, metric
alert, and the GUI's and the tick's overdue digest, the tick's for every profile on the card)
clears `webhookRejected`, and any of them that fails opens it with the HTTP status or network
error; a School collect that lands devices, readable EA snapshots (or no custom EAs), a Fleet
Drift without a large change, a mobile list whose lost-mode text was removed, and a Protect backup
that ran (ok clears both Protect codes, partial or failed opens `protectBackupPartial`; Protect
not connected clears both) close theirs. `AttentionLog` is bound to the task (`current`,
`recording(profile:)`): `scheduledRunSingle` (records only once its recorder opens, so a run
refused before that writes nothing), `recordingCollect`, `CollectRouter.run`, `CLIBridge.generate`,
`CLIBridge.backup`, each heartbeat target and each profile on a tick overdue card
(`postOverdueDigest`); an inner `recording` for the same profile joins the
run. A commit merges the run's changes into the workspace's open set (the `attention` array of the
`automation/*_status.json` with the newest `attention_at`): a code seen again keeps `first_seen`
and counts up, a cleared one is removed; the result goes into the run's status file, else the app
record (`appCollectRunLabel`'s), stamped `max(now, newest attention_at + 1 ms)` so a peer whose
clock runs ahead cannot make this Mac's later commit read as older. It never creates `automation/`. Items decode leniently: a file
without the keys is no record, an unknown code is skipped. A peer can write these files, so a
record stamped past `AttentionLog.maxAttentionAt` (the year 3000) is not read, a decoded `count`
is held to 1...`AttentionItem.maxCount`, and counting up stops there instead of overflowing. The banner entry ranks below failing
collects and the Doctor-driven entries, above stale data ("2 things need attention: …"); its
button follows the newest item's code (`AttentionCode.destination`: Automation for the webhook,
Backups for Protect, Run History on that run's log, `openRunLogRequested`, for the rest), and
its Dismiss hides the items on this Mac until each one clears and opens again, keyed by profile,
code and `first_seen`, so an hourly or daily repeat stays hidden (`AttentionDismissals`,
UserDefaults). No 2.11 code routes to Config Doctor. Demo mode shows none;
the included CLI records none.

**Tile grids (2.8.1).** `Theme/TileGrid.swift`'s `EqualHeightTileGrid` is a `Layout` that fits as many columns as the width allows (never more than there are tiles) and gives every tile in a row the row's tallest height; a `StatTile` passes `fillsHeight: true` to use it. The Overview score cards and agents use it, so a tile with a longer sub-line no longer leaves its neighbours short. `TileGridMetrics` holds the pure arithmetic the tests cover.

**Header controls (2.9).** `PageHeader(wrapsTrailing: true)` with a `WrappingRow` as its trailing
view puts the controls beside the title when they fit and wraps them under it when they do not
(`ViewThatFits`; `WrappingRowMetrics.lines` is the line breaking). Backups and Reports use it; the
other headers keep one row, and Run History still scrolls its buttons sideways (open finding).
A `Table` in a `PageScaffold` takes `.pageTableHeight(rows:)` (`PageTableMetrics`): its rows when
they fit the visible page, else one screenful that scrolls inside. Outreach, Patch titles, Policy
findings and EA definitions use it; the Profiles table, Patch recent failures and others still
use a fixed `minHeight` (open finding).

**Demo mode (2.8.1).** `WorkspaceStore.demoMode` puts every screen on `DemoData` (`Models/DemoData*.swift`). `DemoData.swift` holds the shared fleet facts — 524 Macs, `securityControls`, `osDistribution`, `complianceBands`, `scheduledRuns`, `referenceDate` — and `+Config`, `+Operations`, `+Security` and `+Admin` hold per-screen data derived from them (`fleetMacs` is the 524 named Macs). The rules: a demo screen never reads or writes a workspace (the demo profile's name can match a real one), never runs jamf-cli and never opens a real path — a control that would is disabled with a note (`DemoData.liveOnlyHelp` unless the screen says more) and its action returns early too; demo dates fall on or before `referenceDate`, ages are measured from it rather than `Date()`, and headers pass `lastModified: nil`; every demo number is derived from the shared facts or asserted against them in a `DemoData*Tests` suite, so no two screens disagree. `WorkspaceStore.setDemoMode(false)` removes what older builds left under the demo profile's name unless jamf-cli lists a real profile called that.

**Tab visibility model.** Every non-core sidebar tab is toggleable via SettingsView → Sidebar Visibility. Backed by `@AppStorage("hiddenTabs")` parsed/serialized through `TabVisibility`. Core tabs (`Tab.isCoreTab` — Overview, Computers, Sources, Settings, Onboarding) are filtered out at the toggle UI level and protected at the model level (toggling a core tab is a no-op). Sidebar groups with all-hidden contents auto-collapse so the layout never shows orphan headers. Visibility is a per-user UX preference, not workspace-bound. On top of it, the active environment's products limit the tabs: `EnvironmentProducts` (`Models/EnvironmentProducts.swift`: the set of `jamfPro`, `jamfSchool`, `platform`, `protect`, `securityCloud` that `EnvironmentProfiles` names, plus the `EnvironmentComposition`; `.demo` in demo mode) is `WorkspaceStore.environmentProducts`, re-read with the config and when Data Sources connects or disconnects a product. A School profile whose config.yaml cannot be read is still School, and a workspace without `profiles:` gets `platform` from its live discovered auth method. `TabVisibility.limited(to:)` leaves out every tab outside `Tab.schoolTabs` on a Jamf School environment (plus Jamf Protect and, from 2.12, Backups with `protect`), keeps only Overview, Jamf Protect, Trends, Reports, Automation, Run History, Config, Data Sources, Settings and Onboarding on a Protect-only one (its Overview is the Protect screen), and on a Jamf Pro one hides School Devices, Compliance Benchmarks without `platform`, Jamf Protect without `protect` and Mobile Devices on a Macs-only composition; it overrides the core-tab rule and is never serialized. `ConfigTab.offered` and the Platform screens read the same value; the sidebar and Cmd-[ / Cmd-] read `WorkspaceStore.tabVisibility(hiddenRaw:)`, and `ContentView` moves off a tab the switch removed. A School workspace also expects no Jamf Pro kinds (`expectedKinds` returns the School kinds `schoolCollect` records, `DataFreshnessHealth.schoolKinds`, less `school-blueprints` and `collect_skip`, plus `sofa` and, when Protect is connected and would run, the Protect kinds, for `ProfileProductType.detect == .jamfSchool`; a Protect-only environment expects the Protect kinds alone), skips the launch `pro audit` sweep, opens Generate on the School template with the workbook only (`GenerateSheetState.schoolWorkspace`), hides the Reports PDF and CSV exports, and raises no Fleet Overview summary issues; the Protect screen reads `EnvironmentProfiles` and offers Connect Jamf Protect when it is not connected.

**School daily summary (2.11).** A `schoolCollect` that landed `school-devices` writes `summary_<today>.json` (`ReportEngine.writeSchoolSummary`, `schoolSummary(from:)`, `ReportEngine+SchoolSummary.swift`) from the newest `school-devices` snapshot through `SchoolFleetService`: Macs (`os` starting `macOS`) are `totalDevices`, every other platform is `mobileDeviceCount` (nil when none), `staleCount` counts the Macs with a check-in more than `thresholds.stale_device_days` ago (30 when config.yaml will not load, with a `[warn]`; no check-in is not stale, as on the School Devices screen) and is nil on a fleet with no Macs, as `mobileOnlySummary` writes it, so it never mixes in mobile devices (School records Mac staleness only until the mobile spec's M2 `mobile` object), and every Mac security figure stays nil. `collectionSources` is `school-devices: live`, `source` is `jamf-cli`. Protect on a School workspace (2.11) adds nothing to it, as on Jamf Pro: the `protect-*` snapshots land beside the School ones for the Protect screen and the workbook's Protect tabs. A later same-day School collect that lands devices replaces the file; one that lands none, or a fleet with no devices, writes and changes nothing (a fleet with no devices logs `[info]`, never `[partial]`). A summary that cannot be written logs `summaryNotWrittenMarker` as the Pro path does. `Tab.schoolTabs` includes Trends; `WorkspaceStore.availableMetrics` is `TrendSeries.Metric.schoolMetrics` (Managed Devices, and Stale once a summary has Macs) on a School workspace, and the Trends Security Posture comparison card is hidden there. Managed Computers is not offered on a history with no Macs; the mobile metrics cover it.

**Mobile summary and Trends (2.11, mobile spec M2/M3).** `DailySummary.mobile` (`MobileSummary`, `Models/MobileSummary.swift`) holds the day's figures for every device that is not a Mac, apart from the Mac fields: `managed`, `unmanaged`, and `{met, of}` shares (`supervised` over managed devices that report it, `passcode`, `dataProtection`, `activationLock`, `osCurrent`; unreleased: `osCurrent` judges each device against its own platform's SOFA feed, `MobileSummary.Device.os` carrying the version and feed: Jamf Pro takes the platform from `classifyFormFactor` through `SummaryDeviceMaps.mobilePlatform`, a device nothing places is judged as iOS, Jamf School from the `os` word; an Apple TV against tvOS, a Vision Pro against visionOS, never a bare major; `MobileFinding.osBehind` and the Mobile Devices filter read the same `latestByFeed`; `MobileSummary.osCurrentBasis` is `per-platform-feed` beside every written `osCurrent`, absent on an earlier file, which judged iOS and iPadOS only, and it moves with the share in `filling(from:)`; `MobileSummary.osCurrentComparable` is the one test: the `mobile_os_current_pct` `drops_more_than` alert, `TrendStore.comparablePoints` for `mobileOSCurrent` and the AI digest's prior treat a difference as not comparable, as for `securityScoreBasis`), plus `stale`, `jailbroken` and `updateErrors` counts; a share or count no device reports is absent, never 0, and the object is absent with no mobile devices. Jamf Pro fills it from `mobile-devices-list` through `MobileFleetService` (stale by last inventory, `updateErrors` from the scan's non-computer rows); Jamf School from `school-devices` (`inTrash` left out; managed, supervised, stale by last check-in and `osCurrent` only; Mac figures stay in the Mac fields, which School now also fills with `osCurrentPct` against the macOS SOFA feed). `osCurrent` and the School Mac `osCurrentPct` need a cached SOFA feed in that data folder: `schoolCollect` fetches it as the Jamf Pro collect does (`fetchSOFAIfPlanned`, refresh tier, before the summary is written; `collect_skip: sofa` skips it and keeps the cache; a failed fetch logs `[warn]` and is never `[partial]`), and a School workspace now expects the `sofa` kind in Data Freshness unless `collect_skip` lists it. The summary step, `mobileOnlySummary`, `writeSchoolSummary` and the School history backfill write it (the backfill without OS currency); `filling(from:)`, `freshSummaryIsBetter` and `numbersAreInRange` (`met <= of`) include it. Alert keys `mobile_os_current_pct`, `mobile_passcode_pct`, `mobile_supervised_pct`, `mobile_data_protection_pct`, `mobile_stale_count`, `mobile_jailbroken_count` (an absent pair never fires). Trends offers the mobile metrics (raw values `mobileManaged`, `mobileOSCurrent`, `mobilePasscode`, `mobileSupervised`, `mobileDataProtection`, `mobileStale`, `mobileJailbroken`) only when the loaded summaries carry them, and a Mac metric only when they carry Macs; they join the Overview's score card picker where the environment has mobile devices (M4; none is in the default selection). `TrendStore.backfillHistory` (was `backfillAgentCoverage`) also fills `mobile` for a Jamf Pro day from that local day's newest `mobile-devices-list` snapshot (newest 21 days, per-session cache, never `osCurrent`). The School workbook has a Trends tab (one row per daily summary, newest first; Mac and mobile columns apart, blank where a type has no figure). **History backfill:** the first `schoolCollect` of a workspace, before its own commands (`ReportEngine.backfillSchoolHistoryOnce`, `ReportEngine+SchoolBackfill.swift`), writes `summary_<day>.json` for each local day (newest first, at most 400 days with a snapshot) that has a dated `school-devices` snapshot and no summary, from that day's newest snapshot that decodes, through `schoolSummary(from:)` with the snapshot's own stamp as `now` and the same stale cut-off; an existing summary is never replaced, conflict copies, manifests and unstamped files are not candidates, a snapshot stamped on a day after today is skipped and counted in one `[warn]`, and snapshots that do not decode are counted in one `[warn]`. Backfilled summaries carry no marker of their own (`collectedByHost` nil). `state/school-history-backfill.done` records a finished pass (written only when no summary failed to write), so later collects only check it; a refused `state` folder warns and skips the pass. It logs `[info] backfilled N days of Jamf School history`.

**Environment fields in the daily summary (2.12, environment model P9).** `DailySummary` gains optional fields, all absent (never 0) when nothing measured them: `products` (the slot names of the products whose sources landed, `jamf_pro`, `jamf_school`, `platform`, `protect`, `security_cloud`, unioned with the earlier summary's; `platform` counts when the Platform-only kinds ran through `profiles.platform`, also when that slot names the workspace's own profile, `ReportEngine.platformSlotApplies`), the Protect figures `protectComputerCount`, `protectMatched` (`{met, of}`, Protect computers matched to this environment's inventory over the identified ones, those with a UUID or serial; `ProtectProCorrelation.matchedShare`, the one calculator the Protect screen also uses), `protectOpenAlerts` (alerts whose status is not Resolved or AutoResolved; a missing status counts as open) and `protectAlertCounts` (open alerts by lower-cased severity, left out when none carries one), and four aggregate maps: `osMajorCounts` (`"macOS 26"`, `"iPadOS 26"`: platform and major version), `modelFamilyCounts` (`MacBook Air`, `MacBook Pro`, `Mac mini`, `Other`, ...; a Mac with no model is left out), `mobileFormFactorCounts` and `lastSeenBuckets` (`computers` and `mobile` halves of `underOneDay`, `underSevenDays`, `sevenDaysOrMore`, `never`). `SummaryDeviceMaps` builds the maps from the snapshots the MDM summary writers already read: the Jamf Pro summary and `mobileOnlySummary` (all four; a mobile device's platform comes from its form factor first, since Jamf reports an iPad's `deviceType` as iOS), the School summary and its history backfill (`osMajorCounts` and `lastSeenBuckets` only). `CollectRouter` makes one `finalizeEnvironment` call per routed run that passed the gate (also after a Jamf Pro or School collect that failed as a whole, so Protect's result lands) through `ReportEngine.finalizeEnvironmentSummary`: it adds `products` and the Protect figures to today's summary and creates a summary only for a Protect-only environment, so a failed MDM collect never reads as a Trends day; a summary the MDM step did not write (`LandedSources.mdmSummaryUnwritten`) gets its figures without the "will reflect this run" `[ok]` line. `LandedSources`, bound for the run (`ReportEngine.landedSources`), collects the kinds each product landed; a Protect group is written only when its own kind landed this run (`protect-computers` for the computer count and match, `protect-alerts` for the alert figures) and its snapshot is readable, and a group the run did not measure keeps the earlier value (`DailySummary.withEnvironment`), so an older snapshot never stands in for a failed fetch. The match is left out for a Protect-only environment (no inventory) and when the inventory snapshot is past `jamf_cli.max_cache_age_hours` (the summary builder's rule); on a Jamf School environment it matches `school-devices`. A Protect-only summary's `collectionSources` list the landed `protect-*` kinds as live. `filling(from:)` and the same-day rebuild merge per half: `lastSeenBuckets` per `computers` and `mobile` half, `osMajorCounts` per platform group (Mac keys start `macOS`), `products` by union, the Protect groups by value, the Protect alert pair (`protectOpenAlerts`, `protectAlertCounts`) and the Security Cloud count and risk pair as groups. Alert keys `protect_computer_count`, `protect_matched_pct` (the pair's percentage to one decimal), `protect_open_alert_count` and `protect_high_alert_count` (0 when open alerts are recorded and none is high; an absent figure never fires), and from 2.13 the agent counts (see **Protect sources added in 2.13**). Trends offers the Protect metrics (raw values `protectComputers`, `protectMatched`, `protectOpenAlerts`) where the environment has Protect (Jamf Pro, Jamf School or Protect-only; not in demo mode) and the Overview's score card picker lists them too. Config Doctor's `environment.protect_match` row (`ConfigDoctorService+Environment.protectMatchRows`) reads the newest summary's `protectMatched` pair, with no snapshot decode or probe, and warns when `of` is 5 or more and `met` is under half of `of` (counts, never a rounded percentage); it is silent for a Protect-only environment, a workspace with no Protect, one with no summary and one whose newest summary is more than a week old.

**Jamf Security Cloud in the daily summary (2.12, environment model P12, slice 2).** `SecurityCloudCorrelation` (`Services/DeviceCorrelation.swift`) matches each `security-risk` row's `externalId` to the environment's devices by UDID through `DeviceCorrelation`, the identity rule Protect uses (identifiers compare lowercased, since Security Cloud writes the UDID lowercase and Jamf Pro uppercase; a name never joins; a row with no `externalId` is `noIdentifier` and leaves the denominator; an ambiguous row is not counted). On Jamf Pro the inventory is the `computers` snapshot plus the mobile devices' `general.udid` (`mobile-devices-list`; Protect's match stays computers only); a Jamf School environment gets no match: School devices reach Security Cloud by management ID, which the reduced rows do not keep. `matchedShare` is the one calculator (`{met, of}`, matched over rows with an `externalId`, each device counted once and a repeat counted in `duplicates`, as for Protect; nil with no inventory or no identified row), which the Security Cloud screen will reuse. `DailySummary` gains `securityCloudDeviceCount`, `securityCloudMatched` and `securityCloudRiskCounts` (rows by lower-cased `riskCategory`, left out when no row has one), all absent (never 0) when not measured, and `products` gains `security_cloud`. `CollectRouter` records what `securityCollect` landed in `LandedSources`, and `ReportEngine.securityCloudSummaryFigures` (`finalizeEnvironmentSummary`) reads them only when `security-risk` landed this run and its newest snapshot decodes; an unmeasured group keeps the earlier value (`withEnvironment(securityCloud:)`), and a landed empty list is a measured 0 with no match and no categories. The match is left out when any inventory snapshot it would read (computers and mobile devices, or School's devices) is past `jamf_cli.max_cache_age_hours`, so a stale mobile snapshot also withholds it. `filling(from:)`, `freshSummaryIsBetter` and `numbersAreInRange` (`met <= of`, no category above the device count) cover the fields. Alert keys `security_cloud_device_count`, `security_cloud_matched_pct` (the pair's percentage to one decimal) and `security_cloud_high_risk_count` (`DailySummary.securityCloudHighRiskCount`: 0 when risk counts are recorded and none is high; an absent figure never fires). Trends offers `securityCloudDevices`, `securityCloudMatched` and `securityCloudHighRisk` where the environment has Security Cloud and a summary carries them (never in demo mode), and the Overview's score card picker lists them (devices neutral, matched higher is better, high-risk lower is better). Not yet: a Security Cloud screen and the site-scope flag on match cards, workbook and HTML sections, the risk pill, the score factor, the Platform half.

**Report templates.** `Engine/Templates/` defines the `ReportTemplate` protocol plus the shipping templates (Full Instance Report, Executive, Operational, Compliance, Asset, Security Posture, School, Custom), resolved by `TemplateResolver`. Each template lists its `includedSheets` (`SheetID` raw values must match `CoreDashboard.sheetPlan` names exactly) `htmlSections` (the `SectionID`s the HTML report holds; see **HTML report layout (2.9)** below) and `htmlOpenSections` (the sections whose detail group starts open; a protocol requirement with an empty default). **`FullInstanceTemplate` (`full-instance`) is the default** for the Overview's Generate and for engine-level `generateAll`/`generate` calls; it includes every sheet and section. `GenerateSheet`, opened by **Generate…** on the Reports screen, starts on Full Instance each time it opens. `CustomTemplate` (`custom`) lets users select any subset of sheets for single-sheet or focused reports; the selection is stored in `UserDefaults` key `generateSheetCustomSelection` (not `@AppStorage`: `GenerateSheetState` is `@Observable` and writes through `didSet`). Adding a new sheet/section: add the enum case, register the builder (a sheet in `CoreDashboard.sheetPlan`; an HTML section in `HtmlReport+Layout.detailBlock` and one `HtmlDetailGroup.members`), and add it to FullInstanceTemplate (a test asserts FullInstanceTemplate covers all SectionID cases and that every detail section is in exactly one group).

**HTML report layout (2.9).** `HtmlReport` renders in a fixed order whatever order a template lists its sections: header, AI summary, `.atAGlance`, `.needsAttention`, `.jamfDashboard`, the detail groups, `.auditAppendix`. The detail groups are `HtmlDetailGroup` (Security and compliance, Patching, Computers needing intervention, Policies and profiles, Trends, Recent failures, Breakdowns, Mobile devices); each is one `<details>` in a `<section>` whose `<summary>` holds the group name and its headline numbers (`groupSummary`), open when the template lists one of its sections in `htmlOpenSections` or when `expandAll` is set. `HtmlReport.loadInputs` reads every snapshot once into `Inputs` (with the date each came from, for the appendix); each detail builder returns an `HtmlBlock`, either markup or the reason it has none, and a section with nothing to show is not drawn but listed in the appendix's "Not included" with that reason (empty, not configured, shown in the dashboard). With the dashboard embedded the report leaves out `.osAdoptionChart`, `.auditEvidence` and `.orgInfo` (`dashboardDuplicateReason`), which it repeats; a template that does not list the dashboard keeps them. `.atAGlance` reads the newest `DailySummary` against `FleetReportEmitter.priorSummary(lookbackDays: 7)`, words each change with `TrendChange` as the Trends screen does, and shows no change for a figure whose basis differs between the two summaries (patch definition, proxy vs benchmark compliance); P0 and stale come from the summary on the tile, the attention list and the group headline alike, so the top of the report cannot disagree with itself. `.needsAttention` is `attentionItems`: one sentence per rule while its count is above zero, linked (`attentionAnchor`) only to a block or group the report has. Lists go through `HtmlSectionFormatters.renderCappedTable`, ten rows and the rest behind "Show all N" (up to `maxTableRows`, 500, with a count of the rest that the workbook holds). There is no full-device table in the HTML report (the Asset Map and its section are gone): the workbook has the inventory. The security tiles carry a capped table of the Macs behind P0 (2.10, `HtmlReport+SecurityGaps`), which says how much of the P0 figure its rows account for. The stale tile, the first stale "Needs attention" sentence and the Devices group headline all come from the daily summary (`HtmlReport.staleFigure`; the `computers` snapshot's rule count only when there is no summary), which counts the Macs without the Jamf binary; where the `computers` snapshot names some, the tile's sub-line, the sentence and the headline say "includes N without the Jamf binary, listed apart" (`binaryMissingNote`, `staleSentence(includingBinaryMissing:)`), nothing when N is 0 or the snapshot is absent. Agent Health ends with a capped table (`maxAgentGapRows`, 100) of the Macs without each configured agent, from `SecurityAgentCoverage.missing`, which uses `SecurityAgentCheck`, the one comparison the coverage counts use: ea-results rows carry a device name and sometimes a serial or computer ID, a row with neither is marked "name only", and a Mac named only by a row of another attribute is listed only when it has an ID or serial, never matched by name. The Mobile devices group (`.mobileFleet`, `HtmlReport+Mobile`) reads `MobileFleetService.load(dataDir:)` (the `mobile-devices-list` snapshot, the legacy inventory kind when newer) for form-factor, managed, supervised, passcode and Activation Lock counts (Unknown, never 0, when no device carries the field) and the OS versions as CSS bars, with no device table; it is in Full Instance, Asset and a Custom report that picks a mobile sheet, and with no snapshot it is listed in "Not included" as "No mobile device data collected", plus `StateFileStore.cause(for:)` when the last attempt failed. "Needs attention" also has one sentence per `MobileFinding` while its count in the newest summary's `mobile` figures is above zero (`MobileFinding.sentence`, linked to `#mobile-fleet` when the report has the group), the same counts the Health Audit card shows; an absent pair gives no line. The script opens every `<details>` before print and restores them after, opens the groups around a clicked `#link`, and drives **Expand all**/**Collapse all**; the PDF path (`generatePDF`) sets `expandAll`, which writes every `<details open>` and leaves the buttons out, because the PDF renderer runs no script. The two charts, patch compliance and OS versions, are CSS bars (`HtmlSectionFormatters.renderPercentBars`, `renderBars`), so the report loads no chart library and the PDF draws them too. `applyPagination` names `main > section`, the top-level blocks, so a nested section never takes a page break. The template header fields come from `HtmlReport.templateName`, `jamfCLIVersion` (the installed jamf-cli, else the newest summary's recorded one) and the profile (`jamf_cli.profile` when the caller names none). A fact the app lacks is left out of the header. `html.track_history` now acts through the Trends group (`buildHistorySection`); before the layout rewrite its code ran only on the `sections: nil` path no production caller used. `PDFExporter` prints the page through WebKit's print operation (`WKWebView.printOperation`, run modally for a window that is never shown, which is the only way WebKit runs it; AppKit calls its completion on another thread) to US Letter pages with half-inch margins, so the PDF holds the whole report and `applyPagination`'s page breaks apply: `.sectionPerPage` (Full Instance's since 2.10, as well as Compliance and Security Posture) breaks before each detail group, not the dashboard note, so At a glance, Needs attention and that note share the first pages. Backgrounds print (`shouldPrintBackgrounds`), which the bars and severity pills need; the print CSS also sets `print-color-adjust: exact` on them for a browser's own print, and drops the footer's bottom padding, which could start an empty last page. Print rules for WebKit, which ignores `break-after: avoid` (2.10): an `h2`, `h3` or group `<summary>` is unbreakable and takes 9rem of bottom padding that the next element overlaps (a negative margin), so a heading with no room for what follows moves to the next page with it; `.block` does not clip (`overflow: visible`), table text is 0.8rem, and a cell word over 20 characters carries `<wbr>` after `.`, `_`, `/` and `@` (`escapeHTMLLongWords`), so a long email address wraps inside the page. With `expandAll` a capped list prints as one table with no "Show all" label (`renderCappedTable`, `renderCappedRows`, `showAll`).

**Patch compliance definition (2.9).** One figure everywhere: `PatchStatusService.fleetCompliancePct(_:)` is `Σ on_latest / Σ total * 100` over titles with `total > 0` (each title's `on_latest` held between 0 and its `total`; nil, never 0, when no title has devices). The daily summary, Trends, the workbook's Compliance Posture and Executive Summary sheets and the Patch screen used three different calculations before. `DailySummary.patchPctBasis` (`"device"`, `DailySummary.deviceWeightedPatchBasis`) records the definition; a summary without it was written under the old unweighted per-title mean. `TrendStore.readSummaries(profile:)` is the one loader of a profile's daily summaries for the Overview, Trends, Fleet Overview, the Overview insight, the fleet rollup and workbook, the period report and the metric alerts: through `TrendStore.resolvingPatch` (off-main, skipped when no summary lacks the basis) it re-derives each such day from the newest `patch-status` snapshot stamped that local day, rounded to a tenth, and returns the day on the device basis with `DailySummary.withDeviceWeightedPatch`, so `patchPct` and `stabilityIndex` are the same figure on every screen. The workbook's Charts tab resolves the summaries it reads the same way. A day with no snapshot keeps its recorded value, never 0. The two bases still do not compare for a day nothing could resolve, so `MetricAlertEvaluator.sameBasis` skips a `patch_pct` `drops_more_than` rule across the change (as it does `compliance_pct` across proxy and real), and `PeriodReportModel` shows no change for patch compliance when the ends differ in basis and says so on the About sheet (`patchDefinitionNote`).

**Fleet Drift (2.11).** The jamf-cli workbook tab "Fleet Drift" (`SheetID.fleetDrift`, `CoreDashboard.writeFleetDrift`, `SnapshotFleetDrift`) compares the newest `computers` snapshot with the newest one stamped on an earlier local calendar day (a same-day collect is not a baseline; sync-conflict copies are excluded), so it needs no CSV. Macs join by Jamf ID, then serial (`ComputerDateIndex`), never by name; a Mac with neither is left out and counted in a note. Joined and left go by every identifier, shared ones included (`ComputerDateIndex.contains`); a Mac whose identifier more than one record of the other snapshot holds is neither, and is counted in the same note (`ambiguous`). When either snapshot has no check-in or inventory date at all (collected without `general`), the stale sections read "Not compared" (`staleNotCompared`) instead of aging every Mac as never. It lists Macs that joined or left, macOS changes (through `OSVersionName`) and Macs that became or stopped being stale under the workspace's `StaleRule`, each snapshot judged as of its own collection time. Joined and left Macs are always listed, however many (a School district enrolls and retires hundreds before a new year). When joined plus left is more than max(20, 25% of the smaller snapshot), or the smaller snapshot is under half the larger (`SnapshotFleetDrift.largeChangePercent`, the share of the larger), the header's blank row 2 holds a "Large change: …" note asking to check the last collect finished, and the generate run logs it once as `[warn] Fleet Drift: …` (`CoreDashboard.onLine`; never `[partial]`). The tab name, the section rows and the columns do not move: a report tool pointed at the newest workbook breaks when they do. With no earlier-day snapshot the sheet is skipped like any sheet with no input.

**Since last collect (2.13, wave B2a).** `SnapshotFleetDrift` also lists matched Macs whose FileVault turned off or stopped reporting (`fileVaultChange`, the spec's transition table through `SecurityControlPolicy.verdict`: on or warning to a gap is turned off, a reported value to none is stopped reporting, an unreadable value or `ignore` on either side is no change; nil lists when either snapshot carries no FileVault value, `ComputerSnapshot.fileVaultReported`). `FileVaultValue.raw(computer:)` is the one FileVault reader (partition state, `fileVault2Status`, `fileVault2Enabled`; String, Bool or number), used by Computers, the Device Security State tab (which keeps the raw value for the verdict and maps only its cell, `CoreDashboard.fileVaultCell`) and `ComputerDates`. `BenchmarkRuleDrift` lists Compliance Benchmark rules that went from 0 failing to failing (key benchmark + rule ID, else title; unknown counts, one-sided benchmarks, current-only rules and repeated keys counted in `notCompared`). Fleet Drift appends "FileVault changes" and "Benchmark rules newly failing" (absent with no `compliance-rules` file, "Not compared (one compliance-rules day)" without an earlier day); the existing sections do not move. A routed collect (`ReportEngine.landedSources` bound) records the `computers` file it saved (`LandedSources.noteSaved`: stamp, date and URL, nothing decoded on the collect's hot path), which the finalize reads once through `SnapshotPair.read`, and the `compliance-rules` stamp, and the finalize `emitSummaryJSON(changes:)` stores `DailySummary.changes` (`FleetChangeSummary`: `computers` `ComputerChanges`, `benchmarks` `BenchmarkChanges`) built against `SnapshotFleetDrift.baseline` (the newest earlier-day file); a baseline over `BoundedFile.inventoryLimit` or that will not decode stores `baseline_unreadable` with its reason and no counts. Each part decodes with `try?` and `validated()` drops an impossible one; `filling(from:)` keeps a part a later same-day run did not measure, and a run with a part replaces the morning's summary. `filevault_rule` is `SecurityControlPolicy.fileVaultFingerprint`. The early summary, generate and an unrouted collect store none. The Overview's `.changes` section (`OverviewChanges`, `OverviewChangesCard`; Jamf Pro with Macs, `availability(in:hasJamfPro:)`) reads the newest summary with `changes` from `TrendStore.overviewChanges` and agent coverage as shares between the two newest summaries that carry it; demo mode reads `DemoData.overviewChanges`. The success card adds an English `Changes` fact in full detail when the newest summary is today's (`ScheduledRunSignals.digestChanges`, `changesText`). **Patch policy failures (B2b).** `PatchFailureDrift` compares this run's `patch-device-failures` scan with the newest one from an earlier local day, keyed by trimmed Jamf ID and policy ID (first row of a repeated key kept, never by name): `startedFailing`, and `noLongerListed` only for a Mac in the computers index (`ReportEngine.patchComputerIndex`: this run's landed snapshot, else the newest file at or before the scan; nil, and no part, when none is readable), with `leftOut` (empty-ID rows of both scans) and `notInComputers`. jamf-cli lists a failure only once it is FAILED (a download still retrying is PENDING and left out), so a dropped pair is "No longer listed as failed", never fixed; the stored key stays `stopped_failing`. `patchDeviceFailurePayload` returns `PatchFailurePayload` (`.rows`, `.noDeviceSection`, `.unreadable`): output with no device-failures section is recorded failed with a `FailureCause.fetchError` cause instead of being saved as `[]`. Fleet Drift adds "Patch policy failures since the last scan"; the Overview reads each change part from the newest summary that has it (a patch part only within `OverviewChanges.patchMaxAgeDays`, 8). Captured NFR fixture: `Tests/JamfReportsTests/Fixtures/patch/`. **Opening the Macs (B2c).** A count above 0 on the Overview card is a button (`OverviewChanges.Row.filter`, `ChangeFilter.from`; benchmark rules open Compliance Benchmarks) that posts `.navigateToTab` with a `ChangeFilter` as JSON (`WorkspaceStore.pendingChangeFilter`): the kind, both snapshot stamps and the rule the count was taken under; a patch part needs `computers_stamp` (the `computers` file `patchComputerIndex` used), so a summary from before has no patch button. Computers rebuilds the set off the main actor (`WorkspaceStore.resolveChangeFilter`, `ChangeFilterResolver.resolveAll`: each file found by listing and its exact stamp, read through `BoundedFile`; `fileGone` for a missing file, `unreadable` over the limit or undecodable), one comparison per pair cached for the session and emptied on a profile switch, and keeps only the Macs it names (`ChangeMatch`, `ComputerDateIndex` rules: Jamf ID, then serial, never name; patch kinds by Jamf ID). `DevicesChangeFilterBanner` says what the list is and where it differs from the count: Macs not in today's list, a rule changed since (only the rule a kind depends on), a policy failure count for patch kinds, the removed Macs as a list from the baseline. A segment, a tile, a chip, a workspace switch or Show all computers ends it. Demo mode reads no disk (`DemoData.changeFilterResult`, the counts taken from `demoChangeMacs`). A `benchmarks` or `patch` part whose file is there but cannot be read stores `baseline_unreadable` and its reason, as `computers` does (`SnapshotPair.read`, `SnapshotReadFailure`), the Overview row reads "Could not be read" and the collect logs one `[warn] change counts:` line; the three earlier-day pairings share `SnapshotPair`. Patch rows count policy failures (Mac and policy pairs), the list they open shows the Macs. The Computers list takes the stale rule and policy from the loaded inventory (the collect's config), and on shared storage a missing snapshot is not cached. A refused `jamf_cli.data_dir` is never swapped for `<workspace>/jamf-cli-data`: a reader reads nothing and words why through `WorkspacePaths.dataDirRefusal` (`dataDirOrLog` for a reader with no log of its own), never the raw path error, which carries config.yaml text; only `WorkspaceStore.workspaceHoldsCollectedData` keeps the default folder, because it guards a demo-workspace delete. One report run reads the patch history once and measures it against one "now" (`PatchHistoryShare`, bound by `ReportEngine.generateReport` and `writeHTMLWithWorkbook`).

**School blueprints (2.11, Experimental).** `school-blueprints` (`school blueprints list`, `ReportEngine.schoolBlueprintsKind`, the last entry of `schoolCommandMatrix`) is the one School source that reaches the Platform API, so it works only when the School profile also holds Platform fields. `planSchoolCollect(platformFieldsMissing:)` skips it with `CollectSkipReason.schoolNoPlatform` ("the Jamf School profile has no Platform API fields (Data Sources › Add Platform API)") when `ProfileAuthMethod.resolve` answers and the profile names no `tenant-id` (`Resolved.hasTenantID`; the environment ID is irrelevant for School, unlike `isTenantLevel`); an unresolved profile collects, as everywhere. A skip records nothing: no failure, no `[partial]`, no banner; a collect that runs and fails records the normal failure and its `FailureCause`. `CollectSourcesPlan` lists it under Platform API for a School workspace with the same wording and the note "Experimental: Jamf School blueprints through the Platform API". `SchoolDashboard` writes a "Blueprints" tab (`writeSchoolBlueprints`: Name, State, Last deployed, Created, Updated, from `BlueprintOverview` rows; `description` and `lastDeployment` are optional) after iBeacons; `SchoolDashboard.sheetNames`, `sheetPlan` and `ConfigDoctorService.schoolSheetNames` list it, and no existing tab was renamed.

**Workbook sheet settings (2.9).** The five Protect tabs are written only while `protect.enabled` is on (`CoreDashboard.gatedOnProtect`, `protectSheetPlan`; the Jamf School workbook appends the same tabs under the same names and gate, 2.11; the registry logs `[skip] Protect Overview: protect.enabled is off`), as the HTML report's Protect sections are, so a workspace that turned Protect off keeps no stale Protect tabs. `sheets.only`, `skip` and `order` apply to EVERY report workbook: the Jamf Pro tabs (`registry.writeSelected(template:sheets:)`), the custom EA tabs and EA Warnings (`EASheets.writeAll(sheets:)`), the Charts tab (`ReportEngine.chartsSheetName`) and the Jamf School tabs (`SchoolDashboard`); the period and fleet workbooks do not read them. The report template chooses its sheets first and the lists work on what it chose, so `only` never adds one. `SheetsConfig.applyTo` drops a name in `skip` first, treats an empty or absent `only` as no restriction (the shipped example has `only: []`; before 2.9 it produced a workbook with no tabs), and ignores an `order` name that matches no tab. `ReportEngine.sheetSettings` ignores an `only` that names no tab of this workbook, with one `[warn]` line, so a typo never leaves a workbook empty. `Workbook.arrange(by:)` then orders the finished tab list, so `order` can put an EA tab ahead of the Jamf Pro tabs; names are matched against the tab label as written (long EA names are cut to 31 characters the way `addSheet` cuts them). A non-empty `only` drops Charts unless "Charts" is listed, though the PNG files are still written while `charts.save_png` is on. A run with nothing left to write throws `noCachedData`. Config Doctor warns for sheet names that match no tab and for `sheets` on a Jamf School profile with names no School tab has.

**Snapshot key contract (Swift HTML report).** `HtmlReport` loads cached snapshots by the canonical on-disk names that `ReportEngine.collect` writes — `computers`, `policies`, `smart-computer-groups`, `patch-device-failures` — with the older alternate names kept as fallback aliases in `loadJSONList(kinds:)` calls. When adding a section that reads a new kind, the kind must also be added to the collect command matrix and `knownCollectKinds` in `ReportEngine.swift` (and `CollectionTier` if it should participate in tiered collection); otherwise the section is silently left out, and listed in the audit appendix as empty, forever. Protect is no exception: its sections read the `protect-alerts` kind dir under the same `jamf_cli.data_dir` as everything else. Jamf removed the Compliance feature from Jamf Protect on 2026-11-03, so since 2.12 the app collects, shows and reports no Protect insights; an old `protect-insights` snapshot folder stays on disk, unread. `protect.data_dir` was removed in 2.8.1 — it named a directory nothing ever wrote. The report's facts come from the snapshot that carries them: the security controls' gap sentence from `SecurityFleetCounts` (`HtmlReport.securityGapSentence`, the counts behind the tiles), failing configuration profiles and apps from the `profile-status` and `app-status` envelopes (`classic-macos-profiles` lists `{id, name}` only, so it supplies the count of healthy profiles and nothing else), audit findings from `pro audit`'s `{name, category, severity, affected, recommendation}` rows, Security Agent Health from `ea-results` through `SecurityAgentCoverage`, and department and building names from the `departments` and `buildings` snapshots (`resolvingLocationNames`: `computers list` carries only `departmentId` and `buildingId`). device-compliance rows carry no failure count, so the compliance hero tile appears only for rows that do.

**jamf-cli dashboard (2.9).** `dashboard` is the one kind saved as `.html`: jamf-cli 1.31.0's
top-level `dashboard` command writes one self-contained page of fleet aggregates (Jamf Pro, the
Platform API, Protect, Security Cloud; no device names, serials or usernames).
`ReportEngine+Dashboard.collectDashboard` runs it with `--out-file` into a staging file and
saves the page with `saveSnapshot(fileExtension: "html")`; `--output json` only makes the error
envelope on stdout JSON for `recordUnlandedAttempt`. Inventory tier. `collect` skips it, recording
nothing, below 1.31.0 or when the version is unknown (`ReportEngine.minimumJamfCLI`, see **Protect
sources added in 2.13**), and `WorkspaceStore.expectedKinds(jamfCLIVersion:)` agrees. When `protect.enabled` names another
profile it rides along as `--include-profile=<name>` (left out with `[warn] dashboard: Protect left out: …` when that profile is a known other product); if that stops jamf-cli before it collects
anything (exit 1 or 2, empty page), one more run goes without it. Exit 7 lands the page, whose
own banner names the missing sections, with a `[warn]` line quoting jamf-cli's message.
`HtmlReport+Dashboard` embeds the newest page (`FileManager.newestHTMLSnapshot`) as the
`.jamfDashboard` section, an open `<details>` after "Needs attention", in a
`sandbox="allow-scripts"` srcdoc iframe, never same-origin (`dashboardState()` says whether the
page is embedded, too large to embed, or absent; only an embedded page makes the report drop
the sections it repeats, see below). It adds
CSS showing the `.section` cards and `.ring` fills (jamf-cli reveals both by animation, and its
own print CSS disables animations without restoring them), a script posting the page height,
which the report accepts only from that frame, and one taking the report's `data-theme` from the
report alone: the report is light unless the reader picks dark while the page follows the Mac,
so the report's switch drives the frame and the page's own switch is hidden. Print shows a note
instead, because a frame does not break across pages. Pages over `maxEmbeddedDashboardBytes` are
named, not embedded. The report carries its own CSP meta right after `<meta charset>`
(`HtmlReport.reportContentSecurityPolicyMeta`: `default-src 'none'`, inline style and script,
`data:` images, no `<base>` or form posts), which the `srcdoc` frame inherits, and
`dashboardPageForEmbedding` prefixes the same policy at byte 0 of the page, behind
`<!DOCTYPE html>`: a meta policy ignores what precedes it, so a regex-found `<head>` could be
fooled by a comment or a leading script. The regex now only places the style and script
additions. A frame can still navigate itself (accepted, threat model T-24).

**Computer inventory sections (2.8.0).** `collect` passes `--section` with
`ReportEngine.computerInventorySections` (General, Hardware, Operating System, User and
Location, Security, Disk Encryption, Purchasing) to `pro computers list`. `saveCollectedPayload`
keeps only `purchasing.poDate` (`keepingOnlyPODate`), which the report's Purchase cohorts read;
price, PO number and vendor never reach the snapshot. Without the flag jamf-cli returns
the first three only, so `DeviceInventoryService.recordFromComputer` read every device as
Unassigned with no email and no security state on jamf-cli-only workspaces. The flag is on
every supported jamf-cli (verified live on 1.18.0 and 1.29.0). When Jamf holds the address in
Username and leaves Email blank, the record's email falls back to the address-shaped username
so Offline Outreach has something to mail. The mobile twin: `collect` passes
`--section GENERAL --section HARDWARE --section SECURITY --section USER_AND_LOCATION`
(`ReportEngine.mobileInventorySections`) to `pro mobile-devices list`; APPLICATIONS is left out.
The flag is on 1.18 through 1.29; the layout on 1.18 was not verified.

**Compliance benchmark label.** UI surfaces never hardcode a benchmark name. `TrendSeries.Metric.compliance`'s default label is "Compliance Benchmark"; `WorkspaceStore.complianceBenchmarkLabel` overrides it from `compliance.baseline_label` or the first `platform.compliance_benchmarks` entry in the workspace config. mSCP baseline identifiers and the framework preset pickers keep real benchmark names — those are data/user choices, not labels the app asserts. `ConfigState.defaultState.baselineLabel` is blank, so before config.yaml loads and for a workspace that never set one the card shows the generic title (not a name that changes when the config arrives); `ConfigService.apply` writes no `baseline_label` for a blank label and removes a blank one. The Overview's compliance score card holds its title to one line (`OverviewView.scoreCardLabelLineLimit`), since the label is often a raw audit-plist file name; every other score card keeps two, and the tile's tooltip carries the whole title.

**EDR agent label (v2.2.0).** Same rule for security-agent vendor names. `TrendSeries.Metric.edrAgent` defaults to "EDR agent coverage"; `WorkspaceStore.edrAgentName` overrides with the agent the EDR card follows (`security_policy.edr_agent` when it names a `security_agents` entry, case-insensitively, else the first named one: `SecurityScoreInputs.edrAgentIndex`, the one rule behind `crowdstrikePct`, the Overview and the Scoring tab's "Agent the EDR card shows" picker, which appears with two or more agents; a name that matches no agent shows the first and Config Doctor warns). The score counts agents through `score_factors`, one `agent` factor each. The score card and Trends label read "<agent name> coverage". It keeps the legacy `"crowdstrike"` raw value for persisted-selection and summary.json schema compatibility — do not rename the raw value or the `crowdstrikePct` JSON field. The value comes from the same agent through `SecurityAgentCoverage` (2.8.1). **Every other configured agent is tracked too (2.9):** the daily summary's `securityAgentCoverage` records each named agent's coverage by name (`SecurityAgentCoverage` over `totalDevices`, an agent no Mac reports absent), `TrendSeries.Metric.agent(name)` (raw value `agent:<name>`, `%`/`,` escaped, since a saved selection is comma-separated) is the Overview score card and Trends series for each agent other than the EDR agent (`WorkspaceStore.agentMetrics`, `isOffered`; none in demo mode), and a saved selection keeps a key for an agent that is no longer offered without showing it. Each also counts toward the score as its own `agent` factor when `score_factors` lists it (the default list has one per named agent). The agent match is `SecurityAgentCoverage`'s, through `RiskScoringService.SecurityAgentCheck`: a case-insensitive substring of `connected_value` that a value reading as off ("not running") never satisfies.

**Background refresh (2.12, #368).** `RefreshCoordinator` takes its collect as a closure: `WorkspaceStore.runBackgroundRefresh` runs it under `beginCollect` and `recordingCollect` with `appRefreshRunLabel` (Run History: "Background refresh", `keptAppRefreshRuns` logs, 10), then `refreshDataFreshness`. The collect is unforced (`backgroundRefreshForces`, unreleased), as self-remediation and catch-up are: the coordinator starts it only once the probe snapshot is past its cadence, so cadence skips only fresh sources and the timeout hold (`timeoutHoldUntil`) applies; Collect now still forces. Exit 0 with the data still stale counts as a failure, so `RefreshPolicy` backs off (the count is per app launch; the first `maxFailures` runs do not wait). Staleness reads `overview`, or `school-devices` on a School workspace (`RefreshCoordinator.probeKind`). Self-remediation and catch-up record under the same label; Device Lookup's refresh, the Generate sheet's and the Overview's collect and onboarding's first report record as "Manual collect". A refresh refused at the start (`generateRefusal`) changes no status line. The Generate sheet's footer re-reads `generateRefusal` every 2 s (`TimelineView`), since a hold and a scheduled run's lock are not observable; it says what is running (`GenerateSheetState.waitingMessage`) and disables Generate until it ends, and the click-time check stays the backstop.

**Main-thread work and signposts (2.12).** `WorkspacePermissionHardener` and `WorkspaceMigration` are not `@MainActor`: a caller on the main actor uses `tightenOffMain(profile:)` (a sweep of 6,910 files froze the window for 3.9 s), the migration starts detached from `ContentView`'s launch task, and a sweep calls chmod only on an entry whose mode is wrong. Run History lists and reads logs through `ScreenLoad.paint`. `AppLogger.signpost(_:_:)` records a Points of Interest interval for Instruments (the permission sweep, screen loads, profile discovery, jamf-cli probes, the device inventory load); it takes a static name only, never a profile, path or device.

**Legacy residue (2.13, W9).** One-time cleanups of what 2.0 to 2.12 left on a Mac; design in `docs/superpowers/specs/2026-12-02-w9-legacy-residue-design.md`. Per-Mac passes clean this Mac's own files outside every workspace and log one line of counts (never contents or paths) per step that changed something to `~/Library/Logs/JamfReports/legacy-cleanup.log` (`LegacyResidueLog`; a step that only failed logs once a local day, `appendOncePerDay`), which the diagnostic bundle stages redacted. Hosts: the tick after `TickLoop.runDue`, under the lock it holds and only while `hold.isHeld`, inside its heartbeat, never on a Run now (`--now`) (`TickEnvironment.perMacCleanup`, a no-op in a test process unless injected, since `WorkspaceRootStore.defaultRoot` is the real `~/Jamf-Reports` there), and the GUI launch on the detached task beside `WorkspaceMigration.runIfNeeded`; the CLI runs none. `LegacyResidueCleanup.sweepPerMac(deps:)` (every effect in `Dependencies`; `.live` lists no root in a test process) holds R6 and R10. R6 is `trashLaunchdLogs(deps:)`: `logsDir` (`~/Library/Logs/JamfReports`) is opened with `O_DIRECTORY|O_NOFOLLOW` and listed through that descriptor (500 entries); a candidate is a real folder (`fstatat` `AT_SYMLINK_NOFOLLOW`, never a link or file) whose name passes `LaunchAgentWriter.isValidLabel` and is not the ticker's label, so `diagnostics/`, `crash_*.log` and `legacy-cleanup.log` never are. Past those file checks the step runs at most once a local day (`claimDay("r6-launchd-logs")`, taken at the first candidate; a day it cannot stamp skips the step). Gates in order: anything at `<agentsDir>/<label>.plist` (one `lstat`, a failing check included) keeps it with no launchctl call; the folder must hold only regular files named `stdout.log`, `stderr.log`, `.DS_Store` or `status.json` (the old Python multi-profile runner's; `holdsOnlyLaunchdLogs`, opened `O_NOFOLLOW`; nothing in 2.0-2.7 rotated these files), else it stays with one `r6-contents-<label>` line a day; `loadedState` (`launchctl print gui/<uid>/<label>`) and then `userLoadedState` (`print user/<uid>/<label>`, a job a Background or ssh session loaded) must both answer `notLoadedExit` (113), any other answer keeps it, and no answer (nil) or `maxLaunchctlCalls` (20 a sweep) ends the step for that day (30 s a call under the tick lock) with one `r6-launchctl` line a day for no answer; then the `StandardOutPath`/`StandardErrorPath` of every `*.plist` left in `agentsDir`, read raw (Python-era included) once per sweep through `BoundedFile.read` (`documentLimit`, no link, no second hard link), `~` read as `Dependencies.home` (in the path and in `WorkingDirectory`, which is always a folder) and relative to `WorkingDirectory`, compared with the folder as written and links resolved, with and without `/private`, case-folded, keep a folder they name or lie inside. A plist read but not a property list names nothing (F4); one that cannot be read, or an `agentsDir` listing over 500 entries, holds every folder for that sweep (`r6-held`, once a day). The folder is moved, never read, by `trash` (`FileManager.trashItem`) only while the entry at its name is still the folder judged (device and inode); a move that fails leaves it, logged once a day per label (`r6-kept-<label>`), unless the folder is gone (a racing sweep moved it: done, no line). One counts line names how many moved. R10: on the current and the default root, the folder is opened once with `O_DIRECTORY|O_NOFOLLOW` (a link at its name refused) and listed through that descriptor (500 entries read); each regular `*.plist` (`documentLimit`, read `inside:` the root, so a link at any component and a second hard link are refused) is redacted in place by a staged `openat` and `renameat` in the held folder through `LaunchAgentService.redactedPlistData(_:)` (0600, its date kept; an already-redacted `--notify` value is no change, so a rerun writes nothing); a folder path step (the rewrite, the unlink, the `rmdir`) first checks the folder at the name is still the one held; when `CloudStorage.isSharedStorage` calls the folder itself local, each is then written exclusively into `AppSupport/archived-launchagents` (0700) under the first name that is free or already holds its bytes (`a.plist`, `a-2.plist`, ... to 100), and the source is unlinked (`unlinkat` on the held folder) only when both sides hash the same (`BoundedFile.fingerprint`); the folder is removed with `rmdir` only, so only when empty. A shared folder is only redacted, and at most once a local day (`LegacyResidueLog.claimDay`, a key per folder in the stamp file `appendOncePerDay` keeps). R5 is `retireAfterSuccess(label:enabled:deps:)`: `TickLoop.runDue` calls its `retireLegacyPlist(schedule, keptBecause)` closure (`TickEnvironment.retireLegacyPlist`, a no-op in a test process unless injected, inside the heartbeat) after the stamps are saved, a Run now included, when the merged outcome `succeeded`, nothing stopped (this run's `stop`, a profile's, or an open split day) and `holdsLock()` is still true: to retire when this run's `ScheduleRunOutcome.ranToEnd` is true, else to keep with `notRetiredReason`. Both come from `ScheduleRunOutcome.retireVerdict` over each profile's `RunEnd` (`RunProgress.runEnd`): `finished` only where `scheduledRunSingle` completes (a backup that exited 0, a snapshot, a report) and nothing stopped it (`RunProgress.stop`, also a stop the tick does not continue: a manual refresh, any Protect-only stop); a snapshot or generate that stood down for a peer is `refused`, collecting or rendering nothing; `refused` for a refusal, a quietly skipped backup or a workspace with no jamf-cli profile (`RunProgress.refused`), else `unfinished`. A refused profile is not attempted: a multi-profile run retires when every profile it attempted finished, and one that attempted none does not. The retire needs the schedule enabled, not the ticker's label, `<label>.plist` present (one `lstat`), and its `ProgramArguments[0]`, links resolved, equal to `ownExecutable` (`Bundle.main.executableURL`), links resolved, checked by `accept` on the bytes archived; reserved labels are retired (`includingManaged: true`). A retire logs one line naming the label and whether it carried `--notify`; a kept plist (the cause `archiveAndRemove` names, or the run's `keptBecause` reason, said only for a plist the retire would otherwise take) logs through `appendOncePerDay` (`r5-kept-<label>`). Nothing is stored, so a plist laid down again is retired at the next success. L50: `applyAutomationPolicy` runs the import (`WorkspaceStore.importLegacySchedules`, a seam defaulting to `importLegacySchedulesIfNeeded`) on a detached task, single-flight (`legacyImportTask`: an overlapping call awaits the one in flight), and reads the store on another before `wantsTicker`; `AutomationView` lists the consolidation candidates on a detached task (`ScheduleConsolidation.stillLoaded` offers only a plist at `<label>.plist`, the one name the retire reads; Config Doctor names the rest), and its Retire is `ScheduleConsolidation.retire`, inside `CLIBridge.holdingTickLock(purpose: .retire)` (its own purpose, so it never passes through a report's hold as a collect would; others are refused with `CLIBridgeError.retireInProgress`), refused with `collectFailureToast`. L51: the import logs one line with the imported count and the managed plists removed and kept, naming `--notify` labels. R11 is in `WorkspaceMigration.run`: each workspace folder itself goes to 0700 through an `O_NOFOLLOW` descriptor and the root's `_archive`, `_archived-launchagents`, `_fleet-reports` and `_merged` (exact names, real folders only; an operator's `_notes` is never touched) are swept with `tighten(directory:)`; chmod failures are counted in `RunResult.chmodFailures` and no longer keep the per-version sentinel unstamped (marker, Spotlight and enumeration still do). The tick calls `runIfNeededAtMostDaily(day:)`, which records the local day in `AppSupport/workspace-migration-tried` before it runs and skips a day it cannot record. R8 and R9 are a workspace pass (skipped, marker unwritten and one `[info]` line, while another host's live shared-workspace claim is on disk when the trailing slot reaches it), `ReportEngine.scrubCredentials(workspace:dataDir:now:agentsDir:onLine:)` (`Engine/ReportEngine+CredentialScrub.swift`), the first step of `CollectRouter.run`'s trailing slot: after the gate's block has closed without throwing, for every product (a Protect-only run included), never after a gate stop, and only while `TickLock.bodyHoldsLock`, also asked before each write (the `stillHolds` default, so a direct call with no hold writes nothing) (`TickLock.bodyHold`, the hold bound by `holdingForRun` and `CLIBridge.holdingTickLock`/`holdingGenerate` when they hold the lock, and by the tick around each due run; nil on `.writeFailed` and outside those, so a direct caller runs no pass, and no longer held once the heartbeat gave it up). `<dataDir>/state/credential-scrub.<host id>.done` (`SharedWorkspace.fileStem(for: currentHost)`, one per Mac, so a peer collecting first does not keep this Mac's pass off) holds the local day and is only a gate: when it names today the pass does nothing, otherwise every file is checked (no date cutoff, so a copy a peer's sync delivers late is cleaned the next day). Each `config.yaml.bak-<yyyyMMdd-HHmmss>` in the workspace goes through `ConfigService.scrubbedForBackup`, and each `automation/logs/*.log` through `LogRedactor.redact` one line at a time (`redactedLog`; bytes that are not UTF-8 are left), both through `SnapshotRewriteWalk` (its `list` takes a name filter; it writes through a descriptor on the listed folder, staging with `openat` and swapping with `renameatx_np` (`RENAME_SWAP`), then checking the entry swapped out is still the file read, by device, inode, size and date, and swapping it back otherwise (`.fileChanged`), only while `Dependencies.mayWrite` agrees; the rewrite reads below the workspace with no link followed, up to `ConfigLoader.maxConfigBytes` for a backup and `documentLimit` for a log, checks the folder's device and inode, and here keeps the file's mode and its modification date, which `pruneRunLogs` orders by, set on the staged file; no manifest). A file is rewritten only when the bytes change; `config.yaml` is never touched. Each folder pass first sweeps staging leftovers a day old by status-change time, not mtime, which the rewrite sets to the old date and the swap does not (`AtomicInstall.removeStaleStaging`, `stagingAgeStamp`, `.workspace`; an interrupted swap leaves the original there with its own date), and a `<name>.recovered-<stamp>` copy a failed swap-back left is scrubbed like `<name>` (`unrecoveredName`). A log line that is not UTF-8 is redacted as decoded and keeps its bytes when nothing was found. Left alone without holding the marker: a log modified within `TickLock.heartbeatLimit` (6 h) of the run, which a peer may still be writing, a log a recorder holds open (`ScheduledRunRecorder.isRunInProgress`), a log a remaining plist in `agentsDir` names as its output (`LegacyResidueCleanup.remainingOutputPaths`, compared in every `forms(of:)`), a link, a hard link, a non-regular file, an evicted placeholder and a file over its limit (counted), and, named in the line, a folder that is a link, cannot be listed or holds over 500 entries, and every log while a remaining plist cannot be read (no log is rewritten then). Held back (the next collect tries again): an unreadable file, a failed write, a folder that changed mid-pass. The workspace URL is resolved once (a linked workspace folder works); `agentsDir` defaults to `credentialScrubAgentsDir`, which is no folder in a test process. The `.bak` name rule is `ConfigService.isBackupName`, shared with `backUp`. One run-log line of counts, `[info]` or `[warn]`, never `[partial]`. R1 and R15 are the account-name pass, `ReportEngine.reduceAccountNames(workspace:mode:...)` (`Engine/ReportEngine+AccountNameReduce.swift`), the trailing slot's second step, right after `scrubCredentials`, in `.automatic` mode: `shouldStop` is `passShouldStop` with `runStop` and `jamf_cli.scan_budget_minutes` from the pass's start (never `stopsRun`, so no stopped-early marker or split day). It writes nothing and returns nil unless `stillHolds` (`TickLock.bodyHoldsLock`, also `mayWrite`), config.yaml decodes and `ConfigLoader.keepAccountNamesSetting(text:)` is `absent` or `notKept` (the raw value: `true`/`false` any case, quoted or not; anything else, any `ParseNote`, the key in the text (comments aside, case and `-`/`_` folded) with no parsed value, or another spelling of it beside the key is `notBoolean`), and no other workspace under the root whose data folder resolves to the same one has a keep value other than absent or false (or an unreadable config.yaml); `.automatic` also needs `AccountNameReduceGate.storage` to be `.local`: config.yaml readable, `shared_workspace.enabled` absent or false as typed (a peer's false is ignored), no `SharedConfigPin` file on this Mac, and the workspace and every folder the pass would write that exists (data folder, `state`, each kind and archive folder, the cache folders) with no provider, File Provider domain, sync marker, unknown or non-local volume, or dangling link, judged where links lead, and, when a folder lies under home, no sync marker, File Provider domain or ubiquity on home itself (`CloudStorage.homeIsSynced`; `sharedStorage` stops below home). The table is `accountNameReducer(forKind:)` (`computers`, `mobile-devices-list`, `mobile-device-inventory-details`, `profile-status`, `app-status`, `device-enrollment-instances`; the 2.12 reducers with `sortedKeys: true` and a byte pre-filter of the keys they remove, none for the enrollment allow-list) and `deviceCacheReducer(mobile:)` for `<dataDir>/devices|mobile-devices` and the pre-2.10 `<workspace>/jamf-cli-data/devices|mobile-devices`; `AccountNameReducerTableTests` pins it to `saveCollectedPayload`'s chain and to committed sorted output. It walks the kind folders, `<archive root>/jamf-cli-data/<kind>` when the retention archive root resolves inside the workspace, and the cache folders, newest first (filename stamp, else date), each file through `SnapshotRewriteWalk.rewrite` keeping its modification date (`SnapshotFreshness` reads dates), staging leftovers swept and `.recovered-` copies included. `<dataDir>/state/account-names.checked` (`{version, files: {"<label>/<name>": {size, mtime}}}`, bounded, another version reads as empty, entries for files gone dropped) lists files that ended unchanged or rewritten (a file the pass cannot use, a link, hard link, oversize or not JSON, is counted as `skipped.permanent` and stays off the list, so every pass reports it), plus the `computers` snapshot this run's collect saved (`savedThisRun`, from `LandedSources.computerFile`, not read again); its version is `accountNameReducerVersion` (raise it when a reducer changes, and every file is checked again); it is saved every 50 files and at the end; a size or whole-second date that no longer matches is checked again, and cache files are checked on every pass. `account-names.result.json` (`AccountNameReduceRecord`: `startedAt`, `completedAt`, `complete`, `checked`, `reduced`, `skipped` {permanent, unreadable, writeFailed, placeholder, folderFailed}, `left`) is written with `complete: false` at the start (only when the pass has files to check) and again at the end, `completedAt` being the pass's own clock; complete means nothing left and no retry (unreadable, failed write or changed file, evicted placeholder, refused or unlistable folder). One line of counts when something was reduced, skipped or left. Config Doctor's `snapshots.account_names` (`accountNameRows`, inputs from `accountNamePass(profile:)`: the setting as typed, the record through `accountNameReduceRecord(dataDir:now:)` with future dates read as now, and `accountNameReduceStorage`, the same folder set and gate the pass uses) follows the `workspaceRoot` it is given, says when another workspace using the same data folder keeps names (`accountNameSharedFolderKeeps`, the pass's own refusal; a suggest), names the files a complete pass skipped for good (a warn), is otherwise silent on local storage once a pass completed, and a warn while one has not ("the next collect continues it"); on storage `CloudStorage.isSharedStorage` calls shared, or that the strict gate refuses, a warn until a pass completed (the record's `complete` trusted only beside this Mac's own copy, `ReportEngine.trustedAccountNameRecord`), and after one a warn naming the first peer whose host record in `automation/hosts` (`accountNamesOlderPeer`: every file read leniently through `snapshotFolderEntries`, `Host.display`, this Mac left out) shows a collect after the pass's `startedAt` minus `clockSkewTolerance` with an `appVersion` below 2.12 or none; a kept value confirmed on this Mac keeps the "kept" suggest (and the shared warn), and a true not confirmed or a value that is not a boolean is the "removed" suggest saying the pass is off. Each of the three warns carries `DoctorAction.reduceAccountNames(profile:)` (W9 PR 8), the Doctor row's **Remove account names…**; the keep and not-boolean suggests never do. `WorkspaceStore.requestAccountNameReduce(profile:)` only sets `pendingAccountNameReduce` (`PendingAccountNameReduce`: the workspace and its data folder, read off the main actor; cleared by `setProfile` and `setDemoMode`), which shows the confirmation dialog: its title names the workspace, its message the data folder, says it cannot be undone and changes files other Macs read, lists what the reducers remove (account names and purchasing details) and that the assigned user's username and email stay; its destructive button calls `runConfirmedAccountNameReduce(profile:)`, the only caller of `ReportEngine.reduceAccountNamesForOperator` (`Engine/ReportEngine+AccountNameReduceOperator.swift`); both return at once in demo mode. That runs, in order: `CLIBridge.holdingTickLock(purpose: .reduce)` (refused like a collect while another hold or a tick holds the lock; while it runs every other hold is refused with `CLIBridgeError.reduceInProgress`, an `isCollectRefusal`); nothing more unless `TickLock.bodyHoldsLock` (`.lockNotHeld`) and `ReportEngine.accountNameReduceRefusal` is nil (`.refused(AccountNameReduceRefusal)`: no data folder, config.yaml unreadable, kept, not a boolean, another workspace on the data folder keeps names, or for `.automatic` shared storage; the toast names it), so a refused pass takes no claim; `SharedWorkspace.acquire` with operation `reduce-account-names` and the merge's `claimTTL` (a live peer claim is `.peerClaim(host:)`, nothing written); `reduceAccountNames(mode: .operator)` the claim then held through `SharedWorkspace.ClaimHold` (renewed on its own timer every `claimRenewal`, never recreated; its new `onLost` runs when the claim is no longer this Mac's); the pass with no budget, `shouldStop` true on the row's Stop (`AccountNameReduceRun.requestStop`), and `stillHolds` false once the heartbeat gave the lock up or `onLost` ran, so nothing more is written to the workspace under a peer's claim; then the claim is released. This Mac's own record is written to `AppSupport/account-names-<workspace>.json` (`ownAccountNameRecord`) before the first file, started and not complete, and updated when the run ends, so a crash leaves it incomplete; on storage the strict gate does not call local, `accountNamePass` trusts the workspace record's `complete` only when that copy is complete and started in the same second, since a peer can write the workspace record. Once `stillHolds` turns false the pass writes no checked list and no final record. The pass's line of counts (worded for Config Doctor, not the next collect) goes to `AppLogger.event` (the in-app log), not a run log; the row polls `AccountNameReduceRun.record` for its progress line and the Doctor reloads when the run ends.

**Logging & observability (2.4.0, log viewer reworked 2.5.0).** `AppLogger` emits through eight OSLog categories under subsystem `com.github.tonyyo11.jamf-reports-community` — `cli`, `collect`, `report`, `auth`, `schedule`, `webhook`, `platform`, `ui` (each filterable in Console.app and, for this session's events, the in-app viewer). The level convention lives in `AppLogger.swift`'s header (`.error` actionable · `.warning` degraded-but-continuing · `.notice` significant · `.info` milestone · `.debug` verbose trace); debug/info persist only when verbose logging is on. **Privacy (2.12):** `AppLogger.event` sends the message to the unified log as `.private`, and every explicit `privacy: .public` is a static or non-identifying value (kind, tier, provider, count, exit code, timeout); profile names, labels, paths, hosts, file names and error text are `.private`. Console.app and `log show` therefore show `<private>` for dynamic values unless a logging profile enables private data; the bundled `.mobileconfig` deliberately does not, and stays as it is. `LogBuffer` keeps the raw text, so the in-app viewer and the redacted export are unchanged, and nothing else reads the unified log (no `OSLogStore` in the app; two test helpers read it, for a static message and an explicit `.public` marker). Settings → **Logging** shows the logging profile state and the `sudo log config` commands (`DebugLoggingService`), an embedded `LogViewerView` (snapshot+refresh over the in-app `LogBuffer`, not the macOS log store — reading `OSLogStore` failed with a generic error in signed builds; redacted export via `LogRedactor`), a "Reveal MDM profile" affordance for the bundled `.mobileconfig`, and copy-paste `log stream`/Console instructions for anything outside this session's buffer. Operation failures route through `CLIBridge.explainOperationError` → `explainExit` (cause + remediation) instead of a raw `localizedDescription`. `Theme/ErrorStateView` (sibling of `EmptyStateView`, with a Retry action) surfaces **true** dashboard read-failures only where a service distinguishes a corrupt/unreadable snapshot from "no data yet" (`SecurityPostureService`/`CompliancePostureService` `Snapshot.loadError`; DevicesView's warnings-with-empty-devices) — legitimate empty states keep `EmptyStateView` (no mislabeling).

**Convention:** New jamf-cli command wrappers go through the `CLICommand` enum and `CLIExecutor` protocol (`Services/CLICommand.swift`), not bespoke `CLIBridge` methods. Existing helpers (`generate`, `collect`, `audit`, `deviceDetail`, …) stay as-is (the hybrid scope: only new wrappers use the enum).

#### Schedule mode contract (PR-20 / PR-21; backup added in v2.2.0)

`Schedule.RunMode` has four cases; each is strict and operationally distinct.
The bundled agent's `--tick` and an external scheduler's `--scheduled-run`
share `runSchedule` (`HeadlessRun.swift`), which for a single-profile schedule calls
`scheduledRunSingle`, the one implementation of this contract.
`csv-inbox/` is not read by any report since 2.11 (workbooks have no CSV tabs); Config Doctor
suggests deleting it when it holds files (`ConfigDoctorService.csvInboxRows`). `InventoryCSV`
(`Services/InventoryCSV.swift`) is the one reader of the CSV the one-time EA import and
`scaffold --csv` take: it reads through `BoundedFile.read` and stops at `InventoryCSV.maxBytes`
(256 MB); a path a person typed or chose follows links, one found in a folder does not.

| Mode (`Schedule.RunMode`)         | Behavior                                                                    | Trends updated? |
|------------------------------------|-----------------------------------------------------------------------------|------------------|
| `.snapshotOnly` (`snapshot-only`)  | `ReportEngine.collect` only — emits `summary.json`; no workbook            | Yes              |
| `.jamfCLIOnly` (`jamf-cli-only`)   | `ReportEngine.generate` only — uses cached snapshots; NO collect            | No (no collect)  |
| `.jamfCLIFull` (`jamf-cli-full`)   | collect + generate                                                          | Yes              |
| `.backup` (`backup`)               | `jamf-cli pro backup` (and `protect backup` when Protect is connected; on Jamf School with Protect, `protect backup` alone) only — config objects to `backups/`; no collect, no report | No          |

`csv-assisted` was retired in 2.11 and is no mode: every reader of a stored or typed mode goes
through `Schedule.RunMode.init(stored:)`, which reads it as `jamf-cli-full` (`ScheduleStore`
load, the `--scheduled-run` parser, `LaunchAgentService.parse`), never the `jamf-cli-only`
default, which would stop the schedule collecting. Each run of such a schedule (`Schedule.retiredCSVAssisted`)
logs `[info] schedule <label>: csv-assisted mode was retired in 2.11; ran as jamf-cli-full`
into its run record until the schedule is saved again, and `schedules add --mode csv-assisted`
is refused naming `jamf-cli-full`.

With `html.with_workbook` on (see the html config section), the two modes that generate
(`jamf-cli-only`, `jamf-cli-full`) also write the profile's HTML report beside
the workbook; a failure there is a `[warn]` line, not a `[partial]` one, and the run still
succeeds.

A Jamf School `jamf-cli-full` run forces its collect past School's 12 h cadence
(`Schedule.RunMode.forcesCollect(for:)`), so the workbook is built from data collected in that
run; `snapshot-only` and every Jamf Pro schedule keep their cadence and once-a-day guard.

A workspace whose jamf-cli profile does not exist (a setup left part way, a profile removed in
Terminal: `ProfileService.workspacesMissingJamfCLIProfile`, empty when jamf-cli's list could not be
read) is skipped by every mode but `jamf-cli-only`, with one `[warn]` and an
`AttentionCode.jamfCLIProfileMissing` item that the health banner shows, named, whichever workspace
is open; a run of it clears the item once the profile exists. `collect` and `schoolCollect` throw
`ReportEngineError.profileNotFound` before any command when `resolve` is nil and `config list` does
not name the profile (`ProfileAuthMethod.isAbsent`). A test stub must list its profile in `config
list` (`[{"name":"<profile>"}]`; no auth method keeps "could not ask").

Legacy plists imported from `~/Library/LaunchAgents` (written before PR-20)
omit `--mode`; both the legacy-plist parser (`LaunchAgentService.parse`,
still used for one-time import) and `HeadlessRun.swift`'s `scheduledRun` parser
default to
`.jamfCLIOnly` so an imported schedule keeps working verbatim — but the
meaning of `.jamfCLIOnly` changed at PR-21, so a pre-PR-20 plist that
previously collected before generating now only generates from cache.
Re-save the schedule from the GUI to migrate.

`ReportEngine.collect` (static) now emits `summary.json` at the end of the
collection loop in addition to `ReportEngine.generate` — that's how
`.snapshotOnly` updates Trends without producing a workbook. If
`summary_<today>.json` already exists with the three required keys, a collect that landed
none of the digest's input sources leaves it in place and logs
`[info] summary_<today>.json already exists`; one that landed at least one rebuilds it and
logs `[info] summary_<today>.json rebuilt with fresher data` (see `freshSummaryIsBetter`,
"Collect honesty").

#### jamf-cli exit codes

Named constants in `CLIBridge`. Reference: jamf-cli Error Handling & Exit Codes spec.

| Code | Constant | Meaning | App behavior |
|------|----------|---------|--------------|
| 0 | — | Success | Continue normally |
| 1 | — | General error (network failure, unexpected) | Warn; use cached data |
| 2 | `exitCodeUsage` | Bad flags / missing args | Indicates a caller bug — log as error |
| 3 | `exitCodeUnauthorized` | HTTP 401 — invalid or expired credentials | Hard fail; `authGuard` blocks live calls |
| 4 | `exitCodeNotFound` | HTTP 404 — resource does not exist | Warn; use cached data |
| 5 | `exitCodePermissionDenied` | HTTP 403 — account lacks required API privileges | Warn with specific message; use cached data |
| 6 | `exitCodeRateLimited` | HTTP 429 — server throttling | Warn with specific message; use cached data |
| 7 | `exitCodePartialFailure` | Partial failure (v1.19.0+) — some sub-operations failed, stdout contains valid JSON for the successful subset | Warn; save the returned partial data |
| 8 | `exitCodeRefusedByPolicy` | Refused by policy (v1.28.0+) — correctly invoked, but the command is outside what this profile's API publishes (a Jamf Pro/Classic command on a Platform gateway profile, or a Platform-only command on an instance profile) | Warn; keep the kind in the health banner; **never** auto-retry — the remedy is a different profile, not another attempt |
| -2 | `exitCodeTimedOut` | Local sentinel: the call hit its timeout and was terminated | Treat as undecided/failed; never a jamf-cli code. A collect kind (60 min, `ReportEngine.collectKindTimeout`), a per-device scan call or patch-definition call (180 s), the auth probes (60 s) and `pro backup` (2 hours) that hit it record a failed attempt like exit 1: not permanent, not auth-dead, counted by the outage guard, not retried inside the run, retried by the next one (self-remediation backs off after two in a row); the log line reads "timed out" |

With `--output json`, a failing exit (any code, 7 included) prints jamf-cli's error envelope on stdout after whatever the command printed (`FormatError` in jamf-cli's `main.go`), so a partial result is two JSON values. `ReportEngine.jsonPayload(from:)` returns the data and forgives an envelope after it (`jsonValues(in:)`, `isErrorEnvelope`), and `JamfCLIErrorEnvelope.parse` reads the last value; every reader of jamf-cli stdout goes through one of them. The `authGuard` function probes `pro auth token` before any live API command. It skips the probe for Jamf School profiles (`skipsProAuthProbe` falls back to the workspace's `school_cli` and jamf-cli's config file when `config list` is unreadable) because School uses API key auth rather than OAuth2, and for any profile known to belong to another product (`ProfileAuthMethod.skipsProAuthProbe`). `exitCodeUnauthorized` (3) is the only code that causes a hard abort — all others warn and fall back to cached data. Exit code 7 counts as a success for the auth-dead verdict (auth was accepted; only some sub-operations failed). From jamf-cli 1.28.0 a Platform command's HTTP 403 exits 5 rather than 1, so it lands in the privileges branch instead of the generic one; note the grant it names is a Jamf Account capability permission on a gateway profile and a Jamf Pro API-role privilege on an instance profile.

#### Key views (a map, not a list; `Views/` and `Tab.navGroups` in `WorkspaceStore.swift` are the current set)

Core: `Sidebar`, `Titlebar`, `OverviewView`, `FleetOverviewView` (the sidebar workspace only),
`DevicesView` (label "Computers" since 2.11), `DeviceLookupView`, `TrendsView`, `ReportsView`,
`BackupsView`, `AutomationView`, `RunsView`, `ConfigView`, `CustomizeView`, `SourcesView`,
`AuditView`, `OnboardingView`, `SettingsView`. A Jamf School workspace swaps in
`SchoolOverviewView` for the Overview and adds `SchoolDevicesView` (see `SchoolFleetService`).

The `Tab.schedules` case (label "Automation") routes to `AutomationTab`, which shows
`AutomationView` (the "set policy" screen bound to `AutomationPolicy`) when managed automation
is on and `SchedulesView` (the per-schedule builder) otherwise, and always in demo mode
(`Views/AutomationView.swift`).

Newer screens and cards, by file: `ComplianceBenchmarksView`, `DDMBlueprintView`,
`MobileFleetView` with `MobileOverviewCard` and `MobileDevicesSection`, `SchoolOverviewView`,
`SchoolDevicesView`, `EnvironmentCard`, `UnassignedProfilesCard`, `ConnectionCard`,
`WorkspaceMergeSheet`, `AddSheet`, `GenerateSheet`, `PeriodReportSheet`, `OverviewCustomizeSheet`
and `LogViewerView`.

Posture group: `SecurityPostureView` (weighted score ring + per-control KPIs +
P0/P1/P2 action items + OS donut), `CompliancePostureView` (compliance band
donut + control-gap bars + per-OS breakdown), `OutreachView` (stale tier cards
+ devices table + clipboard mail-merge).

Operations group: `PatchView` (titles table with CSV + PNG export, Compliant and Failing tiles that filter it, velocity card, recent failures card),
`UpdatesView` (plan state donut + failed-plans table + error-devices table),
`PolicyProfileView` (two-tab segment: Policies findings + Profiles status),
`ExtensionAttributesView` (coverage grid + value-distribution chart).

Fleet group (sidebar order: Computers, School Devices, Mobile Devices, Device Lookup, Jamf
Protect, Groups & Searches, directly under the Reports group): `MobileFleetView` (label "Mobile
Devices" since 2.11; iPad/iPhone breakdown + iOS version distribution + devices table),
`ProtectView` (alerts/computers/plans or explicit "Protect not detected" empty state; its
"Jamf Pro match" card reads "Jamf School match" with an "Experimental" note on a School
workspace), `GroupsView` (Groups & Searches, `GroupInventoryService`).

Utilities: `DashboardChartExport`, `GenerateSheet`, `SecureSecretField`.

DevicesView gains a `.priorityAction` filter + per-device "Priority Risk"
section in the detail panel — driven by `RiskScoringService`, which also rates the list's Risk
pill. The detail panel sits beside the table only when the page leaves the table
`minInventoryTableWidth` (`DevicesView.detailFitsBeside`, a 1130 pt page, about a 1360 pt window
with the expanded sidebar); narrower, it sits under the table.

TrendsView's metric picker auto-includes `.securityScore` once any summary
file (legacy import or live run) populates that field.

#### Security model

- **Path allow-list:** `SystemActions` file open/reveal is bounded to `~/Jamf-Reports`,
  `~/Library/LaunchAgents` (to reveal a legacy plist before it is imported or archived),
  and standard user folders, plus, for a report, the one folder the named profile's
  `output.output_dir` resolves to (`WorkspacePaths.readableReportsDir`, so only with
  `output.allow_absolute_paths` and never a system or credentials folder). Paths are
  canonicalized with a trailing-`/` prefix check to prevent symlink traversal.
- **Profile names:** any name jamf-cli accepts is valid except those
  `ProfileName.problem(with:)` names (empty, control characters, a leading or trailing space,
  too long). Paths, file names and labels never take the raw name: `ProfileName.pathComponent`
  encodes `/` and the leading `.` of `.`/`..`, so a name is always one folder under the root,
  and `labelComponent` keeps `.` out of a label's profile part. Two jamf-cli profiles can differ
  only by case (accents included, `ProfileName.folderKey`) and share one folder on a
  case-insensitive volume. Three layers keep them
  apart: discovery marks all but one spelling `.error` (`ProfileService.unusableProfiles`;
  the spelling of the existing folder wins, never config.yaml, else lowercase); an `.error`
  profile never
  becomes active (`WorkspaceStore.setProfile`, `initialProfile`) or a run target
  (`ProfileService.runnableWorkspaces`, catch-up), because Audit and Refresh write for the
  active profile without binding its workspace; and the binding, collect, backup, every CLI
  subcommand (`CLIRun.requireValidProfile`, exit 1) and a scheduled run of any mode (the
  refused-run convention: `[skip]`, exit 0, no retry, a `refused` record only in a folder named
  exactly as the profile, never the other spelling's), `schedules add`, the
  health reader (`CollectRouter.scheduleRunRefusal`: `.failing` with the reason, never overdue)
  and every webhook target (`notifyTargets`, the GUI overdue digest; a case variant gets no
  digest, heartbeat or failure card) refuse a profile whose existing folder is spelled
  differently
  (`ProfileService.caseVariantWorkspace`/`caseVariantRefusal`, in `CLIBridge.ensureWorkspace`,
  `CollectRouter.run`, `CLIBridge.backupProfile` and `scheduledRunSingleBody`), judged by the
  folder's own name and never by config.yaml.
- **jamf-cli signature (2.9):** `CodeSignVerifier.verify` checks a designated requirement
  (`anchor apple generic and certificate leaf[subject.OU] = "<team>"`, strict validation), not
  the team ID an ad-hoc signature can carry; `JamfCLIIdentity` fingerprints the
  symlink-resolved binary by its size, inode, mtime and ctime, all from one `stat()`, and
  `OnboardingFlow.runWithPTY` launches the path `JamfCLIIdentity.verifiedLaunchURL` fingerprinted and
  verified, immediately before `process.run()` (an injected `verify` is its test seam). `CLIBridge.run`, `runAndCapture` and `JamfCLIProbe` do the same at the
  launch (`JamfCLIIdentity.verifiedLaunchURL`; the two runners through `CLIBridge.verifiedLaunch`,
  `codesignGate` with the URL, whose refusal logs the `[fatal]` line once) and launch the resolved file they verified, so a
  link repointed after a caller's gate runs nothing. The fingerprint is an `lstat` of that
  resolved path (a regular file only), taken before and after the signature check; only a
  match is cached. Every jamf-cli child but the onboarding PTY gets
  `/dev/null` stdin; `JamfCLIProbe` (60 s, both pipes drained) runs the version probes and, through
  `runOutcome` (which tells a timeout from a launch failure), the `pro device` lookup with a
  180 s limit (`deviceDetailTimeout`: one request may wait 120 s and the lookup makes several),
  after which it returns `exitCodeTimedOut`, emits one `.fail` line and `singleDeviceDetail`
  falls back to the cached copy; device detail stages `--out-file` in a private temp file; backup passes the
  environment's Jamf Pro profile as `-p` (`CLIBridge.backupProfile(for:)` refuses a case variant
  and ignores another old-key name with a `[warn]`).
- **No persisted credentials in app:** During onboarding the secret is passed to `jamf-cli`
  via `stdin`, redacted from failure output, and cleared immediately. Setup has `jamf-cli`
  write `keychain:` references; jamf-cli's config may also use `file:` or `env:` references, and
  `env:` credentials and `JAMF_*` variables do not reach jamf-cli, which the app starts with a
  cleaned environment (`PATH`, `HOME`, `LANG`, `TMPDIR`, proxy variables, and an absolute
  `XDG_CONFIG_HOME`; `CLIBridge.environmentForJamfCLI` is the one builder).
- **One background item, no user-agent writes (2.8.0):** the app ships a single
  `SMAppService` agent inside its own signed bundle
  (`Contents/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.tick.plist`);
  the running app never writes to `~/Library/LaunchAgents` itself — a legacy plist found
  there is only ever read once, to import its schedule, then archived and removed by the
  background item after it runs that schedule to the end, or when the operator retires it
  (see **Legacy residue (2.13, W9)**).
  No `sudo`, no daemons.
- **Atomic writes:** Configuration and plist updates use `replaceItem(at:withItemAt:)` to
  prevent corruption on power loss or crash.
- **Tick agent spawn constraint (2.12):** when `build-app.sh` signs with a real identity it adds a
  `SpawnConstraint` (`team-identifier`, `signing-identifier`) to the copied tick plist before
  sealing the bundle, so launchd starts `Contents/MacOS/JamfReports` for the tick only if its
  signature has the release's team and the app's bundle ID; the plist in `app/LaunchAgents` stays
  unconstrained. The team ID is the OU of the identity's certificate (`TEAM_ID` if that cannot be
  read) and the build stops if the signed executable does not match
  (`scripts/lib/spawn-constraint.zsh`, tested by `scripts/test-spawn-constraint.zsh`);
  `release.sh` builds with the team of its `DEVELOPER_ID_APP`, and `sign-release.sh` re-checks
  the constraint after re-signing, so two Developer ID certs cannot disagree. An ad-hoc
  build gets none, so a source build with its own team or none still runs its tick; a
  re-signed build under another team needs `build-app.sh` run again. Honored from macOS 14.
- **Hardened Runtime + entitlements:** The release bundle is built with Hardened Runtime
  enabled. `app/JamfReports.entitlements` holds `app-sandbox` false and `allow-jit` false (the
  default) only: the file, bookmark, network-client and inherit keys it once listed are App
  Sandbox entitlements that do nothing in an unsandboxed app, and no code uses
  security-scoped bookmarks.

#### Included CLI (2.4.0)

The same binary is both the GUI and a `jamf-reports` command-line tool.
`runJamfReports()` (`App/HeadlessRun.swift`, called by the three-line
`JamfReportsMain/main.swift`) dispatches on the arguments: `--tick` is the bundled
background item's own entry point; `--scheduled-run` is the same headless
path for an external scheduler — see "Schedule mode contract" above;
`JamfReportsCLI.routesToCLI(argv[1])` routes a known subcommand, or any word that does
not start with `-`, to the CLI, so an unknown or removed command (`school-scaffold`)
prints an error and exits non-zero instead of opening the app; `-psn_…`, `-NS…` and
`-Apple…` (and a double-click launch) still open the GUI.

The CLI lives in `Sources/JamfReports/CLI/` and uses `swift-argument-parser`
(the second and only other dependency, after ZIPFoundation). `JamfReportsCLI`
is the `AsyncParsableCommand` root; each of the 12 subcommands is a thin shell
over an already-tested engine entry point — `generate`/`html`
(`ReportEngine.generate`, which `generate` follows with `writeHTMLWithWorkbook` and
`sealRun`, and `generateHTML`; `generate` routes a Jamf School workspace to
`ReportEngine.schoolGenerate`, ignoring `--template` and writing no HTML, and `html` refuses
one), `collect`
(`CollectRouter.run`, after `runRefusal`, so School collects School and a Protect-enabled
Pro or School workspace also collects Protect),
`backup`/`device` (`CLIBridge`, MainActor hop), `scaffold` (`ScaffoldService`),
`check`/`school-check` (the `runCheck`/`runSchoolCheck` helpers in `HeadlessRun.swift`),
`capabilities` (`CapabilityService` + `DefaultCLIExecutor`), `diagnostic-bundle`
(`DiagnosticBundleService`), and
`schedules` (2.8.0; `ScheduleStore`/`TickRunner` — `list`/`add`/`remove`/`run`
over hand-built schedules; managed ones are policy-derived and not editable
here), and `verify <manifest>` (2.12; `RunManifest.verify`, read-only, no lock or profile,
exit 1 when anything differs).
`CLIRun` holds the shared helpers (`loadProfile`, `resolveTemplate`, tier
parsing, log-line stream routing).

**Product guard (2.11).** A Jamf Pro command never runs on another product's profile. `collect`
(`CollectRouter.runRefusal`), `backup` (`CollectRouter.backupRefusal`: a School workspace by
`school_cli`, which holds with no readable jamf-cli, unless it has a Protect profile (2.12),
then `runRefusal`), `device`
(`CLIBridge.refusesProCommand` with no `onLine`) and `schedules add` (a per-profile schedule,
and `--mode backup` on a School workspace without Protect) refuse BEFORE the tick lock, the run record or any
workspace write, print the reason once on stderr through `CLIRun.fail` and exit 1; passing the
bridge's own `onLine` as well would print it twice, and a refusal that falls through to the bridge
reaches ArgumentParser as `Error: …`. `school-check` refuses a workspace without `school_cli`
the same way. `--scheduled-run` and the tick instead log `[skip]` and exit 0, so nothing
retries. Only exit codes the bridge returns (`backup` passes jamf-cli's) reach the shell;
an error thrown out of `run()`, `ReportEngine.authExpired` included, exits 1, never 3.
`schedules list` prints the effective mode (`Schedules.List.effectiveMode`).

**xlsx + HTML only — no PDF.** PDF generation uses `WKWebView`, which needs an
AppKit run loop a headless CLI lacks; it stays a GUI feature.

**Started through the link (2.11).** Through `/usr/local/bin/jamf-reports` the process has no bundle identifier, so `UserDefaults.standard` would read a domain named `jamf-reports`; the entry point's first step re-execs the resolved in-bundle executable (`CLIInstaller.relaunchPath`: only with no bundle identifier and a real path inside `.app/Contents/MacOS/`; `execv`, same arguments, environment and streams; a failed `execv` warns and carries on), so the CLI reads `com.tonyyo.jamfreports` and its profiles. Nothing may print before it. `--tick` (in the bundle) and a `swift run` binary (outside any `.app`) are not re-execed.

**Dispatch gotcha — do not "simplify" it.** CLI dispatch goes through the
`@available`-annotated `runIncludedCLI()` helper, NOT a bare
`JamfReportsCLI.main()` at top level. ArgumentParser's async `main`/`run`
overloads are `@available(macOS 10.15, *)`-gated; in unannotated top-level code
overload resolution binds to the synchronous overloads, which refuse to run an
async root (they print help and exit 0). The `@available` wrapper supplies the
context that makes the async overloads win. `JamfReportsCLI` carries the same
annotation.

`school-check` is first-class; School feedback comes through GitHub issues.
`school-scaffold` was removed after 2.8.0: the `school_columns` block it wrote had
no reader. Install the `jamf-reports` symlink via `CLIInstaller` (Settings →
"Command-line tool"). User guide: `docs/wiki/07-Command-Line.md`.

#### Building the app

```bash
cd app
swift build                        # validate compilation
swift run JamfReports              # launch (debug)

# Produce a runnable .app bundle (ad-hoc signed, local dev use)
./build-app.sh release             # → app/build/JamfReports.app

# A public release (vs a beta): set RELEASE=1
RELEASE=1 ./build-app.sh release   # stamps JRReleaseChannel=release
```

For distribution to other Macs, `./build-app.sh release` signs with a Developer ID
Application identity from the keychain (`TEAM_ID` picks one, `SIGNING_IDENTITY` names it),
then notarizes and staples with `xcrun notarytool` and `xcrun stapler`, using the
`JamfReports-Notary` keychain profile or `NOTARY_KEY_PATH`/`NOTARY_KEY_ID`/`NOTARY_ISSUER`.
With no Developer ID identity a beta build falls back to ad-hoc signing and skips notarization,
and a `RELEASE=1` build refuses to continue (ad-hoc, whether missing or set by hand, would only fail
later at notarization); `SKIP_NOTARIZE` skips it on purpose. `release.sh` passes the notary profile
to `package-dmg.sh` under the name that script reads, and `sign-release.sh` requests a secure
timestamp on every call. `build-pkg.sh` passes `pkgbuild` a component plist (`BundleIsRelocatable` false, version checked, strict identifier) and fails when the expanded `PackageInfo` lacks an empty `<relocate/>`, so the install always lands in `/Applications`, whichever macOS builds the package.

**Version model.** `MARKETING_VERSION` in `build-app.sh` is the single source of
truth for the user-facing semver (`CFBundleShortVersionString`); keep it in sync with
`AppVersionState.fallbackVersion` (`AppVersionDriftTests` enforces this). `CFBundleVersion`
is always a monotonic integer (git commit count) — never set it to the marketing version.
Release-vs-beta is signalled by `RELEASE=1` → `JRReleaseChannel` in `Info.plist`, which
`build-pkg.sh` reads to decide artifact naming (`-betaN` suffix for betas).
The channel, build-number and artifact-naming rules live in `app/scripts/lib/versioning.zsh`
(sourced by `build-app.sh`, `build-pkg.sh` and `package-dmg.sh`), and CI runs
`app/scripts/test-versioning.zsh` against them on every push; only the `Info.plist` stamp
and its `PlistBuddy` read-back still need a Mac build to exercise.
To bump: change `MARKETING_VERSION`, roll `CHANGELOG.md`, tag `vX.Y.Z`; the build number
takes care of itself. `.jamf-cli-tracked-version` is a separate axis (the jamf-cli
dependency floor), unrelated to app versioning.

#### Localization (2.12)

The GUI ships in English, French, Spanish, German, Brazilian Portuguese, Italian and Japanese (best effort: machine translated, reviewed by nobody fluent). A language with more plural forms than one and other (Polish, Russian) needs catalog plural variations first. `app/Localization/Localizable.xcstrings` lives outside the SwiftPM target, and `build-app.sh` compiles it into `Contents/Resources/<lang>.lproj`, so there is no `Bundle.module` and `Text` and `String(localized:)` find it in `Bundle.main` although the code is in the library target. `swift run` and tests have no table and show English.

`L("text \(n)")` (`Services/Localization.swift`) returns a `String`, so house components and models keep `String` APIs; its `String.LocalizationValue` parameter is what `swiftc -emit-localized-strings` extracts. Numbers format under POSIX (no separator in a port, year or exit code). Plurals are two whole strings, `n == 1 ? L("\(n) device") : L("\(n) devices")`; never a suffix or a sentence built from fragments.

**Stays English:** workbook tabs and columns (a reader set up on their names breaks when they change), the HTML report, PDF, CSV, CLI output, log lines and their `[partial]`/`[warn]` markers, webhook cards, AI model input, diagnostic bundles, jamf-cli's own messages, demo data (it stands in for tenant data). Headless runs read a table that does not exist, and `Localization.english { }` does the same around report generation, collect, CSV exports and AI input.

**Never wrap a string that is also a value:** matched against jamf-cli output, compared, switched on, parsed, stored in a file or used as a key. English tests cannot catch it, because `L` returns English under test. A fixed English value shown on screen uses `LK("All")` to put it in the catalog and `LShown(value)` to display it.

After adding strings: `app/scripts/sync-strings.zsh --prune-stale`, then translate the new keys to every language using `app/Localization/glossary.md`. `LocalizationCatalogTests` fails on a missing or empty translation, a format specifier mismatch, a lost product name or config key, and a source literal not in the catalog. `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` proves the report path stays English, and `JRC_PSEUDO_L10N=1 swift test` marks all `L` text for a wider look (most failures are tests asserting English wording). `JRC_L10N_LAYOUT=1 JRC_PREVIEW_OUT=<folder> swift test --filter LocalizationLayoutTests` renders every tab in demo mode under each language at `PageScaffold.minSupportedWidth` and fails on a page wider than both that and its English self. Until fluent reviewers take part, the `gt-check` project skill gives a second opinion from General Translation on the keys added since a ref, before an RC; it reports and never writes the catalog.

#### Swift code conventions

- Swift 6 strict concurrency (`@MainActor`, `Sendable`, `async/await` throughout).
- `@Observable` for state; no `ObservableObject` / `@Published`.
- User-visible GUI text goes through the catalog (see **Localization** below). A literal in `Text`, `Button` and other `LocalizedStringKey` views localizes itself; anything that becomes a `String` first is wrapped in `L("...")`.
- No `UIKit` — SwiftUI only.
- All new services must validate paths through `ProfileService.workspaceURL(for:)` before
  constructing any file paths.
- **Never bind `$array[index]` inside `ForEach(array.indices, id: \.self)`** for an
  editable/removable list — the disappearing row's binding is re-read with a stale index
  during SwiftUI's removal diff and traps ("Array index out of range"). Use
  `safeElementBinding(_:_:default:)` (ConfigView) or a binding-to-element `ForEach($array)`.
- Status colors (ok, warn, danger) are for status only, never for a data series.
- Test targets live in `app/Tests/JamfReportsTests/`.

---

## jamf-cli JSON Shapes (v1.18.0)

The Swift engine parses these exact shapes. Minimum supported jamf-cli is **v1.29.0** (2.10;
`JamfCLIInstaller.minimumSupportedVersion`); since 2.11 it is also the oldest the app runs (one floor; `minimumRunnableVersion` is gone).
Older versions are not supported — older fallback branches were removed in W21 (patch-status
`installed/total` shape). The `update-status` older shape is preserved pending live
verification against a tenant with active update plans.

The floor was bumped to 1.16.1 (from 1.14.0) on 2026-05-08 to pick up the platform-section
nil-guard in `pro device <id>` (PR #185). v1.15 added URL normalization at all entry points,
which complements `WorkspaceStore.consoleURL`'s defensive scheme prepend. JamfCLIInstaller
surfaces a Settings notice when the detected jamf-cli is below the supported floor, and a scheduled collect or backup below it stops with one `[error]` line (`JamfCLIInstaller.floorLine`); any collect does (see Spec-derived command names). 2.10 raised the supported floor
to 1.29.0 for environment-scope Platform profiles (1.28), the spec-derived resource names (1.29)
and `pro report security`, which 1.24–1.27 sent to the Security Cloud gate. 2.11 moved the runnable floor to 1.29.0 and deleted the 1.28 and 1.29 gates (epic #226); the version gates that remain are the
`ReportEngine.minimumJamfCLI` table (2.13).

**`pro report security --output json`**
```json
[
  {"section": "summary", "data": {"total_devices": N, "filevault_encrypted": N,
    "gatekeeper_enabled": N, "sip_enabled": N, "firewall_enabled": N}},
  {"section": "device", ...},
  {"section": "os_version", "os_version": "15.7.3", "count": N, "pct": "N%"}
]
```

**`pro report policy-status --output json`**
```json
[{"summary": {"total_policies": N, "enabled": N, "disabled": N,
              "config_findings": N, "warnings": N, "info": N},
  "config_findings": [{"severity": "...", "policy": "...", "policy_id": "...",
                       "check": "...", "detail": "..."}]}]
```

**`pro report patch-status --output json`**
```json
[{"title": "Firefox", "id": "123", "on_latest": 100, "on_other": 20,
  "total": 120, "latest": "130.0", "compliance_pct": "83%"}]
```

`on_latest` / `on_other` is the canonical shape on v1.14. The pre-v1.4
`installed`/`total` legacy shape is no longer supported.

**`pro report patch-status --scan-failures --output json`** (jamf-cli 1.29.0+)
```json
[{"section": "title_compliance", "data": [ ...the patch-status rows... ]},
 {"section": "policy_failures", "data": [ ... ], "fetch_error": ""},
 {"section": "device_failures", "fetch_error": "",
  "data": [{"policy": "Firefox 130.0", "policy_id": "42", "device": "MacBook-001",
            "device_id": "123", "status_date": "2026-04-01", "attempt": 3,
            "last_action": "Retrying", "serial": "ABC123",
            "os_version": "15.7.3", "username": "jdoe"}]}]
```

One document of labelled sections; `fetch_error` is `""` on success and always present.
jamf-cli 1.24–1.28 printed the same three arrays as a `── heading ──` stream instead.
`ReportEngine.patchDeviceFailurePayload` reads both and stores only the `device_failures`
rows (one per failing device × patch policy) as the `patch-device-failures` snapshot; a
non-empty `fetch_error` is recorded as not landed, never as zero failures, with the error as
its cause (a 403 is a missing permission). `last_action` is
fetched from `/v2/patch-policies/{id}/logs/{deviceId}/details` (highest attempt, highest
action order). Feeds PatchStatusService, the CoreDashboard "Patch Failures" sheet and the
HTML report.

`attempt` arrives as a string (`"3"`) on jamf-cli 1.28–1.29; `PatchFailureRow` accepts either form.

**`pro report update-status --output json`**
```json
[{"total": N,
  "status_summary": [{"status": "PENDING", "count": N}, ...],
  "plan_total": N,
  "plan_state_summary": [{"state": "Activated", "count": N}, ...]}]
```

`error_devices` and `failed_plans` only appear with `--scan-failures`.

**`pro report update-status --scan-failures --output json`**
```json
[{"total": N,
  "status_summary": [{"status": "...", "count": N}],
  "error_devices": [{"name": "...", "serial": "...", "device_type": "...",
                     "os_version": "...", "username": "...", "status": "...",
                     "product_key": "...", "updated": "..."}],
  "plan_total": N,
  "plan_state_summary": [{"state": "...", "count": N}],
  "failed_plans": [{"name": "...", "serial": "...", "device_type": "...",
                    "os_version": "...", "username": "...", "state": "...",
                    "action": "...", "version": "...", "error": "...",
                    "last_event": "..."}]}]
```

A list or both lists may be `null` when empty (jamf-cli prints an empty Go slice as `null`).
Used by `JamfCLIBridge.update_device_failures()` → CoreDashboard "Update Failures" sheet.
API-expensive: fetches full computer and mobile inventory plus per-plan events in parallel.
v1.7 server-side now drops devices Jamf considers stale before returning the failure list,
so totals match the live console rather than including never-checked-in records.

**`pro advanced-mobile-device-searches list --output json`** (v1.18)
```json
{"totalCount": N,
 "results": [{"id": "211", "name": "...",
              "criteria": [{"name": "...", "priority": 0, "andOr": "and",
                            "searchType": "...", "value": "...",
                            "openingParen": false, "closingParen": false}],
              "displayFields": ["..."], "siteId": "-1"}]}
```

A `{totalCount, results}` envelope (not a bare array). `id`/`siteId` are strings; `siteId`
`-1` means "All Sites". Used by `JamfCLIBridge.advanced_mobile_device_searches_list()` →
CoreDashboard "Advanced Mobile Searches" sheet.

**`pro classic-computer-groups list --output json`** / **`pro classic-mobile-device-groups list --output json`** (v1.18)
```json
[{"id": 1, "is_smart": true, "name": "..."}]
```

Classic API: a flat array with snake_case `is_smart` (absent → treated as static). Returns
BOTH smart and static groups — the static-group visibility the modern smart-groups API omits.
Used by `JamfCLIBridge.classic_computer_groups_list()` → CoreDashboard "Computer Group
Inventory" sheet and `JamfCLIBridge.classic_mobile_device_groups_list()` → "Mobile Device
Groups" sheet.

**`protect alerts|computers|plans list`** / **`school <resource> list`** (`--output json`)

Not the SDK structs: each prints jamf-cli's own `flatten*` rows, a bare array with lowerCamelCase
keys, where a nested SDK object arrives as a string and an unset field is absent rather than null.
Protect: an alert's `computer` is a host name and `analytics` a comma-joined list; a computer's
`hostname`, `fullDiskAccess` (an enum string) and `plan` (a plan name) are strings, and
`signaturesVersion` is a number; a plan carries `name`, `logLevel`,
`autoUpdate` and the names of its `actionConfig`/`telemetry`/`usbControlSet`. A plan has no
`uuid`. An alert's `severity` is High, Medium, Low or Informational (there is no
Critical) and its `status` is New, InProgress, Resolved or AutoResolved. School: a device carries `os` ("macOS 14.3"), `isManaged`, `isSupervised`
and `lastCheckin` ("yyyy-MM-dd HH:mm:ss"); a device group carries `members` and `locationId`.
The School shapes were captured on 2026-10-28 from jamf-cli 1.33.0 (`school <resource> list
--output json`, a read-only tenant; keys and JSON types only, no values): ten kinds, each a bare
array. `school-ibeacons` returned no rows, and `school-blueprints` exits 1 without Platform fields,
so neither has a captured row shape. `app/Tests/JamfReportsTests/SchoolRows.swift` holds the
captured keys and types, and School test rows come from it, never from documentation.
`protect overview` and `school overview` print `{section, resource, value}` rows. The keys are the
same at 1.18.0 and 1.29.0, except a plan's `unifiedLoggingFilterSets`, which 1.18.0 lacks.

---

## Code Conventions

### Swift App

- Swift 6. All code compiles with strict concurrency enabled.
- Functions ≤100 lines. Cyclomatic complexity ≤8.
- 100-character line length.
- No force-unwrap (`!`) in production paths — use `guard let` / `if let`.
- macOS names follow Apple's current form, `macOS <Name> <major>`: `macOS Golden Gate 27`,
  `macOS Tahoe 26`, `macOS Sequoia 15`. Bare `macOS 27` is fine where space is short; a name
  without its number, `macOS 27 Golden Gate`, or `macOS 15 (Sequoia)` is not.
- Services must be `@MainActor` or explicitly `Sendable`.
- Test new services and business logic in `app/Tests/JamfReportsTests/`.

---

## Testing

### Swift App

Run the Swift test suite from the `app/` directory:

```bash
cd app
swift test
```

Tests live in `app/Tests/JamfReportsTests/`, with engine-layer suites under
its `Engine/` subdirectory — one suite per service or feature area.

All new services and business-logic functions should have corresponding test files.
Follow the same naming convention: `<ServiceName>Tests.swift`.

Tests never run jamf-cli: under XCTest in a debug build the locator and the Homebrew
lookup find none, and profile discovery without `_testBinaryOverride` returns no profiles
and reads no `~/.config/jamf-cli/config.yaml`. A local run therefore finds no jamf-cli,
as on CI, whatever the Mac has installed. A test that needs a jamf-cli injects a stub
that is not named `jamf-cli`, since `CLIBridge.codesignGate` keys on that filename
(`ProfileServiceCodesignGateTests` covers all three guards).

Verify the app compiles before committing any Swift change:

```bash
cd app && swift build 2>&1 | tail -20
```

**Pre-push CI parity (PR-9.5):** CI pins Xcode to `16.4` via
`maxim-lobanov/setup-xcode@v1` in `.github/workflows/ci.yml` — that
gives a bundled Swift 6.1.x. Local Swift 6.3+ (Xcode 17+) relaxes
`@MainActor` enforcement and will silently compile code that fails on
CI. Before pushing, run:

```bash
cd app && swift build --build-tests 2>&1 | grep "error:" || echo "OK"
```

`.githooks/pre-push` runs the same check before every push once enabled with
`git config core.hooksPath .githooks`; `git push --no-verify` skips it for one push.

To catch isolation errors locally, install Xcode 16.4 alongside your
current Xcode (Apple's older-releases page) and `sudo xcode-select -s
/Applications/Xcode_16.4.app` before running `swift build`. SwiftUI
`View`-conforming types are MainActor-isolated; their tests must use
class-level `@MainActor` (not just method-level) for Swift 6.1
compatibility.

### Dummy profile testing

The dummy profile (`jamf_cli.profile: "dummy"`) uses pre-saved JSON from
`jamf-cli-data/dummy/` for fully offline testing without a live Jamf Pro connection.
Set `profile: "dummy"` in `config.yaml` and point `data_dir` to a directory containing
the cached JSON files.

---

## Files

```
jamf-reports-community/
├── config.example.yaml         # Annotated example config — the canonical config schema
├── CHANGELOG.md                # User-visible changes between commits and releases
├── README.md                   # End-user setup and usage guide
├── CLAUDE.md                   # This file
├── AGENTS.md                   # Link to CLAUDE.md, for OpenAI-compatible agents
├── BACKLOG.md                  # Index of deferred-findings epic issues (GitHub)
├── LICENSE                     # MIT — canonical; mirrored to app/Sources/JamfReports/Resources/
├── NOTICE.md                   # Trademark/affiliation notice — canonical; mirrored to Resources
├── THIRD_PARTY_NOTICES.md      # Third-party attribution — canonical; mirrored to Resources
├── docs/wiki/                  # GitHub Wiki source files
├── app/                        # Native macOS SwiftUI app
│   ├── Package.swift           # SwiftPM manifest (library + thin executable, macOS 15+, Swift 6)
│   ├── JamfReports.entitlements
│   ├── build-app.sh            # Produces app/build/JamfReports.app with ad-hoc signing
│   ├── LaunchAgents/            # Bundled tick.plist — copied into Contents/Library/LaunchAgents/
│   ├── iconset/                # App icon source and build script
│   ├── Sources/JamfReportsMain/ # main.swift only: `await runJamfReports()`
│   ├── Sources/JamfReports/
│   │   ├── App/                # runJamfReports() entry, ContentView, CLI/GUI dispatch
│   │   ├── CLI/                # Included jamf-reports CLI (root + subcommands)
│   │   ├── Models/             # Data models + DemoData
│   │   ├── Services/           # Business logic, CLIBridge, workspace management
│   │   ├── Theme/              # Design tokens, shared components
│   │   └── Views/              # SwiftUI screens + shared components
│   └── Tests/JamfReportsTests/ # Swift XCTest suite
└── .gitignore                  # Excludes config.yaml, Generated Reports/, jamf-cli-data/
```

`config.yaml` is gitignored. The app creates it during onboarding, or copy
`config.example.yaml`. Never commit a real `config.yaml` — it will contain column names
that reveal org-specific EA naming conventions.

`CHANGELOG.md` tracks user-visible changes. Update `Unreleased` whenever a change affects
end users, and roll those notes into a versioned section when cutting a release tag.

**Changelog and release-notes style:** plain-language summaries of what changed for the
user — a one-line framing paragraph, then grouped concise bullets (Added/Fixed/Security).
No SHAs, file paths, or class names unless the user needs them to act; technical detail
belongs in commit messages. GitHub release notes follow the same voice with themed
sections and a downloads table. A tag push creates the release as a draft with no notes
(`release.yml`); add them with `gh release edit --notes-file`, attach the signed assets,
then publish the draft. Never @-mention the maintainer or contributors.
The v2.2.1 CHANGELOG section and release page are the reference examples
(style modeled on Macjutsu/super).

---

## Stacked pull requests (dev branches)

Two or more PRs headed for the same `dev/*` branch back to back go up as one GitHub stack, not as
separate PRs that each wait for the last to merge and then rebase their CHANGELOG line. Each layer
is built on the one below it, so their CHANGELOG lines stack without a conflict. Needs the
extension (`gh extension install github/gh-stack`, gh 2.90 or later). Unrelated PRs that touch
different files still go up on their own, against the dev branch.

- **Build:** `gh stack init --base dev/2-11-0 <branch>`, commit, then `gh stack add <branch>` for
  each further layer, then `gh stack submit` to push every layer and open or update its PR. Each
  PR shows only its own layer's diff, and CI runs on every push and every PR.
- **Merge:** `gh stack merge <stack> --squash --yes` lands every layer in the dev branch in one
  all-or-nothing step, one squash commit per PR; `gh stack merge <pr>` lands up to that PR. Not
  `gh pr merge` on an upper PR: its base is the layer below, so it would squash into that branch.
  When a lower PR merges alone, GitHub retargets and rebases the ones above. Then
  `gh stack sync --prune` from a checked-out branch (it refuses a detached HEAD, and keeps the
  branch checked out).
- **Change a lower layer:** commit on that branch, `gh stack rebase`, `gh stack push`. This
  force-pushes the stack's own branches, the one case where a pushed branch is rewritten; never
  `dev/*` or `main`. A conflict stops the rebase at that layer: resolve it, `git add`,
  `gh stack rebase --continue` (or `--abort` to restore every branch).
- **Not into `main`:** the Protect Main ruleset requires a code-owner review, and only a stack's
  bottom PR can merge by bypassing it, so `main` takes one PR at a time (dev into main is one PR).
- The stack's local state is the shared git folder's `gh-stack` file, so every worktree sees it.
  A `.git/worktrees/<name>` folder with no `gitdir` file (a deleted worktree iCloud left behind)
  makes every `gh stack` command fail; `git worktree prune --dry-run -v` names it.

---

## What Not to Do

### Swift App

- Do not add Swift Package dependencies without a strong justification. Each dependency
  increases build time, maintenance surface, and binary size.
- Do not construct file paths by string interpolation — always use `ProfileService.workspaceURL(for:)`
  and `WorkspacePaths` typed constants.
- Do not add `UIKit` imports or `AppKit` patterns that bypass SwiftUI — use `NSViewRepresentable`
  only when SwiftUI has no equivalent.
- Do not add Xcode project files (`.xcodeproj`, `.xcworkspace`) — the project is SwiftPM-only.
  (Using Xcode as your IDE is fine and encouraged: it opens `app/Package.swift` natively, with
  SwiftUI previews, Instruments, and the Xcode agentic assistant. This rule bans the project
  *format*, not the editor.)
- Do not request `sudo` or install LaunchDaemons. The security model is user-agent-only.
