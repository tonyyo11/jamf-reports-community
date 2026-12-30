# Collect, environments and core config

Moved out of `CLAUDE.md` verbatim on 2026-12-08 so the always-loaded file holds rules only. Read the section for the area you change; add new notes for this area here, not to `CLAUDE.md`.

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
checkpoint (on a shared workspace `resolve` is itself pin-aware for the product, see the shared-config paragraph below, and the platform and protect slots skip on drift), and hands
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
Protect-only lock is `showsProtectOnly` where it is shown or saved and `isConfirmedProtectOnly` in
a run. Data Sources' "jamf-cli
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
**Unmanaged devices and the collect (3.0, `devices.exclude_unmanaged`).** The scope never reaches the collect: `FleetState.presence`, `skippedSides`, the planned device counts, `SiteScope` and device-scan targets read the unfiltered rows, so the switch changes what the app counts after a collect and nothing about what it collects. Snapshots stay raw, which is why a flip applies to the next read with no re-collect. The key, its readers and the history marker are in `config-reference.md` (devices config) and `app-architecture.md` (Fleet scope).
**Contact gap (2.9):** `ContactGap` (`Models/ContactGap.swift`) flags a Mac whose Last Contact is
current (within `stale_device_days`) while its Last Check-in lags Last Contact by more than
`thresholds.contact_gap_days` (default 14, 1-365: "Jamf binary silent", MDM reaches the Mac but the
binary does not) or, with check-in current, its Last Inventory does ("Inventory not updating"). A
Mac with no Last Contact is left out. A check-in that is only a `device-compliance` day count is
measured from the instant the count was true (`DeviceInventoryRecord.checkInDaysAsOf`: the day that
snapshot was collected, or the load's own clock for a count worked out from a date; nil when the
file's date is unreadable, and a count with no time rules nothing out, so the Mac stays listed);
`StaleRule` reads the count as it is. It shows as an app-computed Health Audit card
(`ContactGapSection`, hidden when no Mac has a Last Contact), a Computers filter and the three dates
in the detail panel, a detail table on the workbook's Check-in Health sheet, and Needs attention
lines in the HTML report, whose intervention list holds those Macs with a Reason column (2.10).
Config › Thresholds edits both keys (`StaleBasisControls`, in `Views/ConfigStaleBasisControls.swift`).
**Binary missing (2.10):** `BinaryMissing` (`Models/BinaryMissing.swift`) is a Mac that has never
checked in (on either list: a contact day in `device-compliance` counts) and that Jamf lists as
unmanaged on either list (a Mac the `computers` and `device-compliance` lists disagree on counts as
unmanaged for this check, whichever came first; its Managed column keeps the `computers` value) or
has never inventoried (2.12: MDM-managed, no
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
(`staleSource`: the `device-compliance` file name and the instant, recorded since 2.13, and since
3.0 the `computers` file name, all matched only against the listed files;
without it the newest snapshot by the end of the day within
`jamf_cli.max_cache_age_hours`, an earlier day's only while both rules count the check-in alone),
plus a `computers` one for inventory or contact (the named file, else the newest within the cache
age before that instant), and only when that snapshot gives back the day's recorded count under its
recorded rule. Measurements
are cached per Mac in Application Support with a 10-second budget per load and none on the main
thread (only ages already measured), and a config.yaml that does not load leaves every day as
recorded. Days are recounted from the newest back; the first that cannot be keeps every older
day, so the series changes definition once. A day written before 2.13 counts as measured under
the first rule a later day records (`TrendStore.upgradeStaleRule`), so the upgrade moves no
stale count, and a mobile count from before 2.13 keeps that day's threshold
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
**Active is not "not stale" (3.0).** A Mac is active when its stale age is a day count from 0 to
`stale_device_days` and it is not binary missing (`StaleRule.isActive`), so a Mac with no counted
date and no jamf-cli stale flag, a date in the future or, under a basis without `check_in`, no Jamf
binary is neither active nor stale ("unaged"); with the flag set and no counted date it is stale
(`StaleRule.isStale` falls back to the flag). The two `isStale` forms differ on the last of them
(the summary form counts a binary-missing Mac, `isStale(_:binaryMissing:now:)` does not); do not mix
them. `StaleAgeCounts` keeps its stale buckets and adds three optional overlays: `future` (a subset
of `days["0"]`), `binaryMissing` (a subset of `days` by key; a future binary-missing Mac counts in
`future` only) and `undated` (no counted date, no flag). `active(atDays:)` and `unaged(atDays:)` are nil when an overlay
is absent, the threshold is outside 0 to 1000 or an overlay is larger than its bucket, and a day
that cannot say reads `DailySummary.activeDeviceCount` as the total less the stale Macs, marked
`activeDefinition` `notStale`. Four feeders agree: the summary (`StaleAgeCounts.measure` over the
kept rows), the recount (`TrendStore.measureStaleDays`: a cache entry of the current `StaleAgesStore.version`
is served as it is, one under another version, or none, is measured again unless the load has no
budget left), the workbook's Active Devices, Patch Summary Dashboard, Check-in Health and
Executive Summary tiers (`CoreDashboard.isActive`) and the `checked_in` score factor
(`SecurityScoreInputs`: active passes, stale fails, unaged is left out; its basis word is
`checked_in@2`, which `SecurityScoreFactor.labels(inBasis:)` reads as the same factor). The stale backfill
measures every day from before 2.13 through `StaleAgeCounts.measure`, so each day it can measure again
reads `dated` (the new Active definition) while the snapshot is kept; a day whose snapshot is gone,
or that a development build already backfilled in the old shape, keeps `total - stale` and reads
`notStale`. History
marks the Active definition once: `TrendStore.MetricBasis.definition` (`dated` or `notStale`) for
that metric only, and `TrendStore.endingTheDatedRun` clears the activity fields of every day older
than the first not-stale one. The Devices list already gave a binary-missing Mac no stale age
(`FleetDeviceStore`), so its "Active" link and the verdict list the same Macs. A `stale_basis` that
reads dates only `computers` has, with no `computers` snapshot, counts the check-in alone;
`StaleRule.applied(computers:)` is that fallback for all four feeders, and the workbook's shared
`isStale` helper uses it too. The daily summary takes that fallback only when there is no `computers`
file to read, which includes one older than `max_cache_age_hours`: one that is there and holds no
list (`null`, cut off), or that the app refuses to read (a link, an oversize file, an unusable
folder: `snapshotWasRefused`), gives the day no stale count, ages, rule or source and one `[warn]
stale count not measured: ...` line, so Historical Trends shows a gap, not a check-in-only figure
under a basis that counts more (`buildSummaryFromCLI`; a same-day rebuild keeps an earlier run's
count through `filling`). The score's Checked in factor and the workbook
keep the fallback, with the check-in basis named beside their figure. A screen or report that words the rule reads the newest `computers` dates once
(`SecurityScoreInputs.computerDates(for:dataDir:)`, nil unless the rule needs them) and applies
the rule to them with `StaleRule.applied(computers:)` (the Security Posture and Config scoring
labels, the HTML appendix); an empty list is a snapshot there, as it is in the score. A label
beside a figure read from a stored day (the Overview's Active and Stale cards and the Active
detail, Present's cards, the HTML report's stale sentence, At a glance tile and Devices line)
words `DailySummary.countedRule(orElse:)`, the rule that day recorded; the configured rule only
for a day that records none, and in demo mode. The
Offline Outreach tiers use `StaleDeviceService.Tier.tier(forAge:flagged:)`, the same call the
Executive Summary's tiers make; it returns no tier for an unaged Mac the source does not flag
stale (a flagged one with no counted date is Offline and stays in `totalDevices`; a date in the
future is in no tier flagged or not), and the screen counts the Macs in no tier apart (`Snapshot.undatedDevices`, outside `totalDevices` and the tiles, named in the subtitle,
and given the CSV's Stale Tier `Not counted`), so Recent is exactly the Macs `StaleRule.isActive` gives. `DeviceComplianceRow.isBinaryMissing` reads the `computers` managed
text first and the row's own flag second, as the Devices record does.

**The day device ages are counted to** (3.0, `JudgingDate`). Ages counted from a date (days since
check-in, inventory or contact) run to the date of the newest file that supplies the Macs
(`computers`, `device-compliance`), and for mobile devices the `mobile-devices-list` file's date,
never past the run's own instant; a date after that day is 0 days. A summary takes that instant at
its own write (`emitSummaryJSON(run:)`), after the files are saved, never at the collect's start,
and records the day as `staleSource.measuredAt`. A recount applies the 0-day rule only to a source
that names its `computers` file; an older day keeps the reading it was saved under. The stale and
active counts in the workbook and the daily summary, and the Checked in share, count inventory and
contact to the newer file's date but take days since check-in from the device compliance report,
as of that report's date. The HTML report's At a glance stale count and security score come from
the newest daily summary; Needs attention and the Devices heading show the same count, or the
`computers` rule count when the summary gives none (`HtmlReport.staleFigure`). Its follow-up list,
contact-gap counts and management findings use the newer file's date.

**An unusable snapshot folder (3.0).** The shared pick (`CoreDashboard.newestSnapshot(names:dataDir:)`) lists every spelling of a kind before it picks. A folder that is a link, a plain file or cannot be listed refuses the whole kind: the report, the run log and Needs attention name it as not read (`BoundedFile.noteOtherRefusal`), and no older flat file or other spelling stands in. The exception is a stray entry at an old spelling. The current spelling is the one in `ReportEngine.knownCollectKinds` (`CoreDashboard.currentSpelling`; list order does not say which it is): a link at another spelling is passed over when the current one has a snapshot, a plain file there whenever any other spelling has one, both with their own flat files (`computers_list_<stamp>.json`) and named once in the log (`BoundedFile.noteSkippedFolder`). An old spelling that cannot be listed still refuses. The Devices list (`DeviceInventoryService.latestCachedJSON`) and the School tabs (`SchoolDashboard.loadSchoolJSON`) pick through the same function; a newest file that is a link is the pick and its read is refused. A reader that lists a kind folder itself asks `FileManager.kindFolderProblem` the same way: the extension-attribute tab, the dashboard, the device scan's earlier snapshot and Devices report such a folder as unreadable, not as a kind nobody collected.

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
a config.yaml that is there and does not load (a dangling link too) reads through
`EnvironmentProfiles.read` as the old-shape defaults plus `unreadable`, and `refusesProCommand`
refuses it first with the collect's own `configLoadFailed` sentence, since those defaults call the
workspace Jamf Pro; `backup` alone passes `allowingUnreadable` (a backup of a Jamf Pro server does
not stop for a typo, #347). `CLIBridge.collect` reads `routingConfig` before the auth probe and
again after `ensureWorkspace`; the background refresh stands down on a throw, as catch-up and
auto-remediation do. A routing site asks `ConfigLoader.isPresent` or `loadIfPresent`, never
`fileExists` (which follows a link) or `try? ConfigLoader.load` (which reads a bad file as no
file); the remaining `try?` reads are display reads (a number, a name, a toggle, a webhook);
`CollectRouter.runRefusal` and `backupRefusal` apply it again as the check the schedule and
CLI entry points make before the tick lock and the run record. The shared-config pin's
`protect.profile` value is `profiles.protect` once the block exists, read as the decoder reads
it (`ConfigLoader.textValue`: an unquoted number is its digits) (`SharedConfigPin.current`), so a
peer cannot add it unseen. Under a block the School write changes nothing
(`ConfigService.saveBlock(profilesSlot:)`): it returns when `profiles.jamf_school` already names
that profile, and otherwise throws `ConfigError.profilesBlock`, which for this slot says "Jamf
School uses its own workspace: add one with Settings › Add connection." (for another slot: nothing
was written here, set the login on the Environment card in Data Sources);
the scaffold and the binding's `jamf_cli.profile` still write old keys. Since P2 the only
read of `jamf_cli.profile` is `EnvironmentProfiles.namedOwner` (see **Workspace identity** above).

**Profiles writer, Doctor rows and Environment card (P4).** `ProfilesConfigWriter`
(`Services/ProfilesConfigWriter.swift`) is the one writer of the block: `save(_:to:workspace:appSupport:)`
sets (a name) or clears (nil) one `Slot` through `saveBlock`. The first write on a file without
`profiles:` seeds the block from the slots `EnvironmentProfiles` derives from the old keys, plus
`platform: <workspace>` when the workspace's own profile is a Platform one (the old shape routes
the Platform kinds to it and a block without the slot would not; a School workspace gets none), so
the next run collects the same kinds, and leaves the old keys in place (they are not read once the block
exists; `environment.old_keys` suggests deleting them). When jamf-cli cannot say what that profile
is, a write that would seed the Platform slot from it is refused and the file stays as it was, since
a block is not written from a guess about the login (a Platform slot write sets the slot itself and
asks nothing); a collect never waits on this (it asks nothing of the block). It refuses with a
`WriteError`: `invalidProfile`, `invalidSlotProfile`, `mdmIsTheWorkspace` (the Jamf Pro and Jamf
School slots always name the workspace), `configDoesNotLoad`, `protectHasNoProfile` and
`workspaceAuthUnknown`. The operator's write
confirms the pin for the value it wrote (`SharedConfigPin.confirmWritten`, matched by the written
token), so a peer's edit in between is not confirmed. The Protect writers
(`OnboardingFlow.writeProtectConfig`, `ProtectConnection.disconnect`) write `profiles.protect`
through it when the raw YAML has a `profiles:` mapping (`ProfilesConfigWriter.hasProfilesBlock`,
read from the raw YAML, not the decoder, so an old-shape file that does not decode stays editable
by the old-key writers); otherwise they write `protect.enabled` and `protect.profile` as before.
Config Doctor (`ConfigDoctorService+Environment`) adds these rows, all silent without a
block: `environment.two_mdms` (fail: `jamf_pro` and `jamf_school` both set, which collect
refuses), `environment.no_login` and `environment.other_login` (fail: the other blocks a run
refuses, naming no login or one that is not the workspace's own), `environment.old_keys`
(suggest: old profile keys left beside the block), `environment.unknown_profile` (warn: a
`platform` or `protect` profile jamf-cli does not list; no row when jamf-cli cannot be
asked), `environment.profile_shared` (fail: another local workspace names the same add-on
profile, so rollups count the tenant twice), `environment.profile_shared_unchecked` (warn:
the workspaces folder or another workspace's config.yaml could not be read, or there are
more than 200, so they were not compared) and `environment.platform_host` (warn: a separate
Platform profile reaches another Jamf Pro than `jamf_pro`, with both hosts shown in the
Doctor only). The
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
(`ReportEngine.platformRunsAsPlanPrefix`, written when a Platform kind runs or is not due on it, so
`CollectHonestyWatcher` can tell its not-due skip from a Jamf Pro one) and `collectOneKind`'s `[info] collecting <kind> for <profile>` line names the profile a Platform-only kind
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
non-file, a config.yaml cannot be read, or a source file a step reads has another hard link
(`PlanError.hardLinked`, naming the file by its path from the workspace's folder). One rule for
every copy area (snapshots, chart history, SOFA, reports, `automation/logs` and `*_status.json`;
backup folders are not copied: they stay in the moved source folder, and a journal from 2.12.0 that
lists a `.copyFolder` step for one runs it as a log notice and leaves the folder where it is, though
a 2.12.0 run that had already copied some leaves those copies in the target; the finished sheet of
such a merge counts the folders the target holds and the folders that stayed, and the hidden
`.<name>.tmp-<uuid>` half-copies a crash left in the target's backups folder
(`WorkspaceMergeExecutor.olderBackups(of:)`, read-only: a folder that cannot be listed gives no
count, and nothing removes a half-copy):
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
A half-copy is the one thing the app moves for a person who asks: Config Doctor's "Half-copied backups
from an older merge" row (`workspace.half_copied_backups`, a suggestion, present only when
`HalfCopiedBackups.find` lists something, so `check --json` and the warning count do not change for a
workspace without any) lists every hidden `.<name>.tmp-<uuid>` real folder in the workspace's backups
folder (`AtomicInstall.stagedFolders(in:)`, the same lister `olderBackups` uses by name) that has not
changed for an hour (`minimumAge`, by the status-change time the staging sweep uses: a merge an older
build runs on another Mac may still be writing a newer one). Move is a confirmation, then
`HalfCopiedBackups.move`: it compares the folders and their sizes with the ones shown (a changed list moves
nothing), makes `_merged/<workspace>-half-copies-<stamp>` (0700, refused if it exists or `_merged` is a
link) and renames each folder into it without the leading dot (`AtomicInstall.installExclusive`: an
exclusive rename, so no copy, no delete and no overwrite; another volume stays). A folder that cannot move
stays and is named in the toast; the rest move.
`WorkspaceMergeExecutor` runs inside `CLIBridge.holdingTickLock(purpose: .merge)`
(`CLIBridgeError.mergeInProgress` for a second one) and also takes the shared-workspace claim on
both workspaces (operation `merge`, renewed every `claimRenewal`, 5 minutes, while it runs), refusing before any write when
another Mac holds either. It first judges the workspaces folder with `ConfigService.rejectLinkedWorkspacesFolder`
(`requireSavableRoot`), the function the config save judges it with, since the merge's config steps
save through it: a folder path that goes through a link that sits in or leads to shared storage refuses before
any claim, journal or file is written, with the save's folder advice and the merge's own ending
(`ConfigError.mergeDescription`: "nothing was changed ... merge again", or for a Resume with steps done
"this step did not run ... resume the merge"; the save's "nothing was saved ... save again" is unchanged). A fresh merge writes nothing and leaves no journal; a Resume
whose journal has no step done and none begun on this Mac is refused the same way
(`RunError.notStarted`, no Resume offered); a Resume whose journal has steps done, or has begun (this
Mac recorded the start and the journal file is written), stops before its next step as a failed step
(`RunError.step`, so the sheet keeps its Resume) with the journal and the files as they are, and goes
on once the link is fixed. The same check asks `ConfigService.requireNoneHeld` whether the target's config.yaml
loads and, while its Platform slot does not name the source yet, whether `profiles` can be rewritten; a refusal
has the same two forms.
Start over is not gated: it moves the two journal files into `_merged` under the same folder. The plan
is journaled whole in two files (`WorkspaceMergeJournal`):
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
a target state file or summary that changed after the crash. A step also stops, naming the file
by its path from the workspace's folder (`WorkspaceMergeExecutor.shown`, one helper for every step
refusal), when a file it reads gained another hard link or was swapped for a link after planning, a
state file it replaces is a link, or a `*_status.json` cannot be read; a refusal that comes from a
link above the file says the path contains a link. Copies use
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
Pro commands refuse it (`proCommandRefusal`). A block the app refuses (a slot that names
another login, for one) runs nothing. `isConfirmedProtectOnly(workspace:)` (Protect-only, the block not
refused and `protectAllowed` for its name) is the test for anything that runs or lists the workspace (expected
kinds, backups, `ProfileService.isProtectOnlyWorkspace`). `showsProtectOnly(workspace:)` is the test for
what is shown or built from data already collected (tabs, Data Sources, the workbook): it also counts a
workspace accepted as Protect-only (its record holds that product and the workspace's own name as the Protect login) while the login
waits for a Confirm, and one whose record cannot be read, where the product follows the file. A workspace this Mac accepted as Jamf Pro
stays one until its product is confirmed. `CollectRouter.runRefusal` refuses an unconfirmed login, like a Protect login that jamf-cli knows is another product, as a refused run (`[skip]`,
exit 0, no retry, health `.failing` with the reason; the two automatic collectors stand down before a Run
History record), where `collectProtectOnly` would otherwise throw after the record opened. A config.yaml
that cannot be read with a Protect login reads as Protect-only. A Protect-only workspace keeps the Trends
tab with only the Protect metrics, and shows no Jamf Pro export, Generate template or Health audit, deep
scan, EA card or command matrix (`environmentProducts.has(.jamfPro)`).
`ProfileService.connectedProfileRefusal(of:)` refuses a run for a profile that has no workspace and
that another workspace's environment names (a merged-away Platform profile, a Protect login), so a
stale schedule cannot recreate its folder; `runRefusal` applies it first, so CLI collect and backup,
`schedules add`, the scheduled run and the health reader (`scheduleRunRefusal`, every mode) share it.
`CollectRouter` and the scheduled run refuse an unconfirmed Protect-only block after the pin checkpoint
(its lines and the Needs attention item for an unreadable record are what the person gets) and before
the claim and retention; the failure card is held too when the record cannot be read, since the webhook
is one of the values it holds. The app's automatic collect and CLI `collect` refuse before a run record
opens, so they list the item themselves (`CollectRouter.sayUnreadablePin`). Discovery (`droppingPairedProductProfiles`) lists a Protect-only folder that awaits a
Confirm, so a second Mac on the shared root can open it and confirm; `runnableWorkspaces` still needs
the Confirm. The redactor seeds no MDM slot name from config.yaml and drops a login name `isValid`
refuses, and `DiagnosticRedactor.redactText` masks workspace and login names last, after the
address, serial and seeded-name rules. `CollectRouter` runs the
once-a-day guard and the shared claim (`ReportEngine.environmentGate`) before any product, Jamf Pro, Jamf School
and Protect alike (a School `jamf-cli-full` run still forces its collect past the guard, and a scheduled run or catch-up,
from the background item or `--scheduled-run`, runs with the once-a-day guard off, so each source's cadence and the
shared claim are what limit it). `Product.displayName` is English only: HTML
reports add a "Products: Jamf Pro (Example), ..." header line with profile names, and success and
heartbeat webhook cards add a `Products` fact (product names, never profile names) in `full` detail.

The Protect-only workbook is the Cover and the six Protect tabs: `ReportEngine.generateReportBody` reads `showsProtectOnly(workspace:)` and hands `CoreDashboard(protectOnly:)`, whose plan holds only those tabs, so the Jamf Pro tabs, the EA tabs and the Charts tab are not written (see Workbook sheet settings in `app-architecture.md`). A workspace this Mac has not accepted as Protect-only keeps the full workbook.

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
On a pinned workspace the prefix is a pinned key (`SharedConfigPin.Key.filePrefix`, trust on first
use, so a pin written before the key adopts the file's prefix with nothing to confirm; a Config save
on this Mac confirms its own change). Report names still follow config.yaml; the pin keeps the
prefix in the redactor's seed (`LogRedactor.profileNameForms`).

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

**CSV folder (2.12).** `output.csv_folder` (default false; `OutputConfig.writesCSVFolder`, a value that is not a boolean reads as off and Config Doctor names it through `fileReadBooleanRows`), the Generate sheet's **CSV folder** format (`GenerateOutputType.csvFolder`) and `junco generate --csv-folder` (`jamf-reports`, its name before 3.0, works until 4.0) write one CSV per workbook tab into `<workbook name>_csv` beside the workbook (`ReportEngine.csvFolderURL`), from `ReportEngine.generate` and `schoolGenerate` through `ReportEngine.writeCSVFolder(of:...)`, so a scheduled `jamf-cli-only`/`jamf-cli-full` run follows the key. There is no second renderer: `Workbook.writeCSVFolder` serializes the cells the tabs' writers put on the `Workbook` (`Worksheet.csvText`), after `sheets.only/skip/order` have arranged them, so every tab family (Jamf Pro, EA, Charts excluded as it holds only images, School) is covered by the one step. Cell text was guarded once when written (`CellValue.safe` calls `StaleDeviceService.formulaGuarded`: `=`, `+`, `-`, `@`, tab or CR get a tab prefix, except a whole plain negative number such as `-5` (`isPlainNegativeNumber`), the one guard `csvField` uses too) and the CSV applies only `StaleDeviceService.csvQuoted`; a percentage-format cell reads `83.3%`. Files are named `ProfileName.pathComponent(tab name).csv` (two tabs the volume reads as one name, `ProfileName.folderKey`, get `_2`, `_3`) and staged in a hidden sibling `.<name>.tmp-<uuid>` that `AtomicInstall.installFolder` puts in place whole: what is at the final name (a folder, or a link, which is never written through) is renamed to `<name>.recovered-<stamp>`, the staged folder is renamed in, and the old one is judged and removed. Both renames are exclusive and there is no swap, so every volume takes the same steps, and the old folder never has a `.tmp-` name, which the staging sweep of every version, 2.12.0 included, deletes a day later with whatever came in. For a moment nothing is at the final name; a run stopped there leaves the old folder whole under the visible name. `Workbook.write`, the run manifest, a workspace merge and `AtomicInstall.write` (`config.yaml`) put a file in place with one `rename` (`AtomicInstall.install`); when that fails twice and the old file is no longer seen, the staged one is renamed to `<name>.recovered-<stamp>`, or keeps its hidden name when that is refused too, and `OnlyCopyKept` names it, since a share may have removed the old one before it refused. Every rename of these functions goes through `AtomicInstall.moved`, which takes an error for success when the entry that was at the old name (device and file number) is at the new one; a share that gives a renamed entry a new number still reads as refused. Before a CSV folder is replaced, a folder holding a name the new one does not have (`Workbook.trashIfLosing`, asked of the volume; `.DS_Store` does not count) goes to the Trash through `Workbook.trash` and one `[info]` line names the files; when that fails the folder stays and the new one is not written, never a deletion. The move counts only when the folder has left its place and the system names another (`Workbook.confirmTrashed`). The old folder is judged once more before it is removed, and stays under its visible name, with a `[warn]` line and the reason (`AtomicInstall.Kept`), when a file came in meanwhile (`AtomicInstall.removeReplaced`, which removes a link there and keeps anything else that is not a folder); when the new folder cannot be put in place and the old one cannot go back, `FolderNotInstalled` names it. Reports lists such a folder as "CSV folder (kept)". `moveToArchive` applies the same rule to a CSV folder of that name in the archive (`archiveFolder`): the run's folder is copied there under a staging name, given its owner's write permission when the original has none (macOS 15 does not rename a read-only folder), installed the same way, and removed from the report folder last; a copy that is not used and cannot be removed is a `[warn]` line with its hidden name. Each file's kind, size and modification time are read before the copy; a folder that differs after it is not archived, and the run's folder is renamed to `<name>.recovered-<stamp>` and compared once more before it is removed, this time with each file's bytes against the archive's copy, so both are read once more (`AtomicInstall.removeFolder`: only the compared files, then the empty folder), else put back, or left under that name when its own is taken, with a `[warn]` line. The workbook, the HTML file with its name, those two files' sidecars, the run manifest and its timestamp replace the one in the archive with one rename (`replaceArchived`); for an archive on another volume a staged copy is compared, installed, compared again, and the original removed last, only while the two read the same. What only the run manifest names (a PDF, a CSV, an HTML file with another name), with its sidecars, never replaces an archive entry: one that is there stops the move, and a file goes by `FileManager.moveItem`, to another volume too, with no staged copy and no comparison. `ReportLibrary.isCSVFolder` takes a folder under such a name for a CSV folder, so Reports shows one row and a diagnostic bundle no file names. The card of a scheduled run that follows the key and could not write the folder has the fact "CSV folder: Not written" at every detail level; its outcome stands. `Workbook.trash` throws under XCTest unless a test sets it, since the system call uses the person's real Trash whatever `HOME` says. So do the other small-file writers, through `AtomicInstall.write` (an exclusive `O_EXCL|O_NOFOLLOW` sibling, the mode set or the replaced file's kept, then `install`): `ScheduledRunRecorder.replaceStatusFile` (0600), `StateFileStore` (0600, its folder 0700), `AutomationStateFile` (0600), the daily summary, the shared-workspace claim and host files, the retention and School backfill markers, the backup host stamp, the device cache's `.meta` sidecar and an `html.history_file` inside the workspace (all 0600; new folders are created owner-only through `WorkspacePaths.createFolder`, 0700 inside the workspace and the default outside it, as for a shared `output_dir` or `retention.archive_dir`; the permission sweep tightens existing ones, and a finished merge tightens `_merged`, which no workspace's sweep reaches), `SnapshotManifest` (0600), the SOFA cache and `ConfigService.replace` (which still refuses a link at config.yaml first). `JamfCLIInstaller.replaceDirectBinary` keeps `replaceItemAt`: its target is the person's own jamf-cli on their PATH, not workspace data, and it `lstat`s the target and refuses a link there ("jamf-cli at <path> is a link; update the file it points to") and removes its staged copy if the replace fails. A `[skip]` sheet line is `SheetRegistry.skipLine` for both the Jamf Pro and Jamf School loops (`SheetSkippable` requires `skipReason`, no default), and the School loop logs it to the run log. Every workbook and CSV folder write first removes staging leftovers older than 24 hours (by status-change time) from its folder (`AtomicInstall.removeStaleStaging`: only hidden `.<name>.xlsx.tmp-<uuid>`, `.<name>.manifest.json.tmp-<uuid>` and `.<name>.tsr.tmp-<uuid>` regular files and `.<name>_csv.tmp-<uuid>` real folders, at most 500 hidden entries read, `lstat`-checked, never a link or another tool's `.tmp-` file). `AtomicInstall.stagedURL` is the one staging name every stager builds and `removeStaleStaging(scope:)` reads back; `AtomicInstall.write` runs the same sweep over its own folder with the `.workspace` scope (any staged regular file, so a crashed `.json`, `.last` or config write is cleaned), while the report writers keep the narrower `.reports` scope; `write` sweeps a folder once per process, and keeps only the permission bits `0o777` of a file it replaces. The workbook is built in memory and written once with an exclusive create, and each CSV is created through the staging folder's descriptor (`openat`, `O_EXCL|O_NOFOLLOW`). Each CSV carries its tab's title rows as the workbook has them, has no UTF-8 BOM (as the existing CSV exports), and the folder has no `.sha256` sidecar of its own; the run manifest lists each CSV. A folder is told by its `_csv` name suffix (`ReportEngine.isCSVFolderName`), never an extension, so a profile such as `acme.example.com` works. A failure is one `[warn] CSV folder not written: …` line, as for the companion HTML, and a run that only follows the key (a schedule included) keeps its result. A run that asked for the folder does not: `junco generate --csv-folder` ends partial (exit 7, `CLIRunSignals.finishSuccess(csvFolderMissing:)`, no sheet counted as failed) and the Generate sheet lists the format as failed. `archiveOldRuns` moves the folder with its workbook; a `_csv` folder with no workbook of the same name is never moved. The Reports list shows the folder as one row (`ReportLibrary.isCSVFolder`: a real folder, not a link, kind "CSV folder"), not its files, with no size when it holds more than `ReportLibrary.maxFolderEntriesRead` (500) entries. A scheduled run's status JSON records it as `csv_folder_path` (`ReportEngine.generateReport`/`schoolGenerateReport` return it as `GeneratedReport.csvFolder`). The Generate sheet's "What will be written" adds the folder when `output.csv_folder` is on. Not covered: the HTML, PDF, period and fleet reports, and the standalone CSV exports.

**Latest copy.** `output.latest_copy` (default false; `OutputConfig.writesLatestCopy`, a value that is not a boolean reads as off and Config Doctor names it through `fileReadBooleanRows`; Config › Output has the switch, and `ConfigService` writes the key only when it is on or the file already has it) copies each generated file of a run into `Latest` inside the reports folder under its dated name with the trailing `_yyyy-MM-dd_HHmmss` removed (`ReportEngine.latestCopyName`; `_csv` and the extension stay; a name that is the profile and nothing after it is kept whole, since a profile may end like a stamp). The one step is `ReportEngine.writeLatestCopy` (`ReportEngine+LatestCopy.swift`), called by `sealRun` after the manifest and timestamp step whether or not the manifest was written, so every path that seals passes through it once: `CLIBridge.generateAll`, `RunArtifacts.record` (the standalone steps and the Reports screen's PDF and CSV exports), the included CLI's `generate` and `html` (`ReportCommands`) and the scheduled run (`HeadlessRun`), Pro and School alike. A name is copied only when `ExportNaming.reportNameParts` knows it, and the Reports screen's save-panel exports are sealed with `copiesLatest: false`; a file whose folder is not the reports folder (an explicit output path elsewhere, a Generate-sheet folder) is not copied and one `[warn]` line says how many. Writers that never reach `sealRun` write nothing to `Latest`: the period workbook (`PeriodReportService`), the Outreach stale-device CSV, chart PNGs and the fleet consolidated emitters. `Latest` is `WorkspacePaths.latestFolder(in:)`, `confinedFolder` under the reports folder as `archiveDir` does, made by `WorkspacePaths.createFolder` (owner-only in the workspace, the default mode in a shared `output_dir`), then opened once with `O_NOFOLLOW` and refused when another user owns it or anyone can write to it. Every step after that is by name in that descriptor, never by path: the staged copy (`BoundedFile.copy(from:toName:inFolder:inside:keepingMode:)`: the source is read with a link or second hard link refused, and the mode comes from the open source and goes onto the open copy), the list read and write, each hash (streamed), the check, the move aside, the put back and the removal (`BoundedFile.read(name:inFolder:)`, `sha256Hex(name:inFolder:)`, `entryNames(inFolder:)`, `AtomicInstall.installExclusive(_:as:inFolder:)`, `recover`, `write`, `discard`), so a `Latest` swapped for a link after it was opened changes nothing where the link leads. A CSV folder is staged as a whole folder, its inode checked against the one written to. Only what the app put there is replaced: `Latest/.jamf-reports-latest.json` lists each copy's SHA-256 (a CSV folder by each file in it), and what is at a name is checked where it lies (a CSV folder must hold every listed file and no other) and, when it matches, renamed aside and compared by size and modification time (not the file number, which some shares change on rename), so what is replaced is what was checked; the new copy goes in only if the name is still free. A copy a person edited no longer matches, so it is kept and warned about on each run until it is moved away: that is the intended result. The list is written after each copy lands, in one step, and read through `BoundedFile` (4 MiB at most); a missing, oversized, linked or unparseable list means nothing in `Latest` is the app's, so a lost write between two Macs on a shared workspace leaves copies refused and warned, never removed. Its entries are names in `Latest` or `folder/file` inside it, and any other is dropped. Each run reads each new copy once and each copy it replaces twice to hash it (to check it, and again just before removing it; 512 MiB at most a file), so a CSV folder costs one extra read of the new folder and two of the old. A file or folder that does not match (a hand-made one, an edited copy, a list lost to another Mac's write, an unreadable list) stays where it is with one `[warn]`, and so does one that cannot be read, named as such. A matching old copy is removed once the new one is in place: it is a copy of an earlier run's report, and the Trash is outside retention. Each file is removed only while it is still what was moved aside (size, modification time and file number) and, hashed again just before, still holds the listed content, so one added or changed after the check stays under the aside name, with one `[warn] old latest copy not removed: ...` (`latestLeftoverMarker`). The removal is by name: a writer of the folder that swaps an entry between that last hash and the removal is not seen. Finder's `.DS_Store` and `._` files are neither listed nor compared. The sweep of day-old staging entries goes through the same descriptor (`AtomicInstall.removeStaleStaging(inFolder:)`). A copy that fails is one `[warn] latest copy not written: ...` line (`latestCopyFailureMarker`), logged like a failed CSV folder, never `[partial]`, and the dated files and the manifest stand. `Latest` is not in the manifest (`RunManifest.build` lists the run's own files), not in Reports (`ReportLibrary` lists direct files and `_csv` folders only), not swept by `archiveOldRuns` (top-level `.xlsx` only), not counted by `keep_latest_runs` and not merged (`WorkspaceMergePlan.addReports` skips it); Config Doctor's conflict-copy scan looks in it. A run that writes only some formats leaves the other copies from the run that last wrote them, and a peer-set `latest_copy: true` in a shared `config.yaml` only makes this Mac write extra copies inside its own reports folder, so the key is not pinned.

**Run manifest and timestamp (2.12).** Once a generate run's files are on disk, `ReportEngine.sealRun` (`ReportEngine+RunManifest.swift`) writes `<stem>.manifest.json` named after the workbook, else the run's first file (`RunManifest.manifestURL(for:)`). `CLIBridge.generateAll` seals once after its last format over everything the run wrote, gathered in a `RunArtifacts` (the workbook, its companion HTML and CSV folder, and the HTML, PDF and inventory CSV formats; a folder chosen on the Generate sheet now takes the CSV too, so the run's files share one folder); every step called on its own seals what it wrote through `RunArtifacts.record`: `CLIBridge.generate` and `schoolGenerate` (Overview, onboarding, collect-then-generate) after the companion HTML, and `generateHTML`, `generatePDF` and `exportInventoryCSV` (the Reports screen's PDF and CSV save-panel exports) over their one file; `scheduledRunSingle` and the CLI's `generate` and `html` call `sealRun` themselves. A folder chosen on the Generate sheet takes the School workbook too (`schoolGenerate(outputDir:)`). The manifest (`RunManifest`: `format` `jamf-reports-run-manifest`, `version` 1, `generated_at`, `generator`, `artifacts` of `{name, size, sha256}`, names relative to the folder, a CSV folder's files as `<folder>/<file>`) hashes each file through `BoundedFile.fingerprint(_:inside:)` (the one hash reader, the folder as the root, so a link anywhere below it is refused and no manifest is written); a CSV folder is listed through `RunManifest.entries(of:)` (`FileManager.snapshotFolderEntries`, a linked folder refused, at most 500 entries) with one dot-file rule for `build` and `verify`: only Finder's `.DS_Store` is ignored, any other dot-file is listed. The manifest is staged hidden and installed through `AtomicInstall`. With `output.timestamp_authority` set to an https URL (`OutputConfig.timestampAuthorityURL`; anything else is off, and Config Doctor names a non-https value by host and a non-text one) and confirmed on this Mac for the exact value the run loaded (`SharedConfigPin.timestampAuthorityAllowed(_:profile:)`), `TimestampAuthority.stamp` POSTs an RFC 3161 TimeStampReq (`TimestampToken.request`: version 1, the manifest's SHA-256, a random 64-bit nonce, certReq). What leaves the Mac: that request body, the fixed headers in `TimestampAuthority.headers` (`Content-Type`, `Accept`, `User-Agent: Junco`, `Accept-Language: *`, replacing CFNetwork's build and language defaults) and the ones CFNetwork adds (Host, Accept-Encoding, Content-Length, Connection), over TLS to that host. 15 s for the whole exchange, a redirect followed only to https on the same host and port, the reply read up to `RunManifest.maxReplyBytes` (1 MB). A reply is saved as `<stem>.tsr` (the full TimeStampResp, as `openssl ts` reads it) only when it is granted, its TSTInfo imprint is the manifest's SHA-256, its nonce is the one sent and its CMS signature verifies (`TimestampToken.inspect`, `CMSDecoder`; Security.framework reports an embedded TSTInfo as needing detached content, so the signature is checked over the content the token carries). When no new `.tsr` is saved, one an earlier run of the same name left is removed, so a fixed-name run (`timestamp_outputs: false`) never leaves a reply beside a manifest it does not sign. Any failure is one `[warn] run manifest not written: …` or `[warn] report timestamp not saved: <step>: <reason>` line naming the host, never the URL (it can carry a token), never `[partial]`; the run's result stands. `junco verify <manifest>` recomputes every artifact (OK, CHANGED, MISSING, UNREADABLE; a name with `..`, a leading `/` or an empty component is refused), fails a manifest that lists no artifacts, reports anything in a listed folder that the manifest does not name as EXTRA (each file, an empty subfolder as `<name>/`, links not followed, 500 entries at most), and so is a top-level `<stem>.*` or `<stem>_csv` entry it does not list (`RunManifest.runExtras`; the manifest, its `.tsr` and a listed file's `.sha256`/`.manifest.txt` sidecar excepted), shows every field a manifest or token carries through `ConfigSchema.fullDisplayText`, and, with the `.tsr` beside it, checks that its imprint is the manifest's own SHA-256 and its signature verifies, then prints the authority's signing time (TSTInfo `genTime`), the signer certificate's SHA-256 fingerprint (to compare with the one the authority publishes: the subject text of a self-signed certificate can say anything) and whether the chain validates under this Mac's trust at that time (`kSecPolicyAppleTimeStamping`), always followed by `RunManifest.sealScopeNote` (the token shows the manifest existed by that time, never who wrote it), and a `Warning:` line when `genTime` is more than `RunManifest.maxSealGap` (300 s) from the manifest's `generated_at` (exit code unchanged); a self-signed authority such as FreeTSA prints "not trusted" and still passes. With no `.tsr`, or an untrusted chain, one more line (`RunManifest.untimestampedNote`, `untrustedChainNote`) says the match holds only if the manifest, and the signer fingerprint, come from a source the reader trusts; exit codes are unchanged. Every name and field `verify` prints, the manifest's own file name included, goes through `fullDisplayText`; the CLI's tty escape runs as well. Exit 1 when an artifact differs, an extra file is present or the timestamp does not hold; with `--signer-sha256 <hex>` (`RunManifest.normalizedSignerSHA256`: 64 hex digits, colons and spaces dropped) also when there is no `.tsr`, the token carries no signer certificate, or its SHA-256 is another, and a matching signer prints an `OK` line in place of the untrusted-chain note. School workbooks rotate through the same `archiveOldRuns` (`rotateRuns`). `archiveOldRuns` moves, with an old workbook, the top-level entries its manifest lists that this app's formats write (`RunManifest.listedFiles`: an `.html`, `.pdf` or `.csv` regular file or a real `_csv` folder, `lstat`, no hidden name, never another workbook), and never replaces an archive entry for one of them (`moveToArchive(replacing: false)`: one `[warn]`, both left in place), since the manifest is peer-writable; then the manifest and `.tsr` only when every file of the run moved, else one `[warn] Run manifest … left in the report folder` line; manifests and replies are never counted as runs. Retention never takes them (`SnapshotRetentionService.isSnapshotFile` needs a snapshot stamp); the Reports list does not show them (`ReportLibrary` lists `xlsx`, `html`, `pdf` and `csv`). The address is treated as a credential like `notify.url`: the From config.yaml tab shows `(set)`, a config.yaml backup copy replaces it with `timestamp_authority: ""` and a comment naming the host (`ConfigService.scrubbedForBackup`), the diagnostic bundle's redactor masks it, and its host joins the hosts every shared log and bundle masks (`DiagnosticBundleService.serverHosts`, which config.yaml can only add to, and only a dotted host or a bracketed IPv6 literal, `seedableHostForms`; `seedServerHosts` drops any seed that is a `LogRedactor.commonLogWords` word, so no host can mask `[partial]`). FreeTSA (`https://freetsa.org/tsr`) is a free test service, not a qualified authority. LibreSSL 3.3.6 on macOS 15.7.7 and 27 accepts `-sha256` in `openssl ts -query` (not in its usage text) and `openssl ts -verify -data <manifest> -in <stem>.tsr -CAfile <authority CA>` verifies the reply. Not covered: the chart PNGs (not moved by rotation either) and the period and fleet reports. The test fixture is FreeTSA's real reply, captured once (`Tests/JamfReportsTests/Fixtures/timestamp`, see its README).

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

Because every Mac writes this config.yaml, each Mac pins the folder, retention, Protect-profile and webhook values it was set up with (`SharedConfigPin`) and ignores a later change, from a peer or a hand edit on this Mac, in every context (screens, Generate, exports, scheduled runs, the CLI) until its operator confirms that key in Config Doctor; an absolute folder or file (`branding.logo_path` included) or `retention.mode: delete` already in the file at first sight stays unconfirmed until then. The webhook (with `notify.detail` when it is `full` and `notify.heartbeat` when it is on), a `protect.profile` other than the workspace's own and a `branding.logo_path` kept at first sight work at once and are listed in the pin's `firstSightReview` (not a pinned `Key`; `check` returns the entries still waiting as `Check.review`, Config Doctor shows them as one row with one Confirm, the banner counts them with the held keys) until `SharedConfigPin.acknowledgeFirstSightReview` clears them, which it does only for entries still listed, not held and at the token shown. A first sight made by the scheduled tick (`SharedConfigPin.firstSightOrigin`, set once in `runJamfReports` from `--tick` or `--scheduled-run`; the app and every CLI command are a person, and only `firstPin` reads it) also holds `notify.url` and a `protect.profile` other than the workspace's own, records them in `heldAtUnattendedFirstSight`, and the run logs one `[warn]` for the workspace instead of one line per key. A peer's `shared_workspace.enabled: false` does not switch pinning off. The switch is read by `ConfigLoader.sharedWorkspaceSwitch` (`enabled`, `disabled`, `unreadable`) for the pin, the backup prune scope (`BackupMaintenance`) and Remove account names (`AccountNameReduceGate`): a config.yaml the app cannot read counts as shared for all three. The reason travels with that answer: `SharedConfigPin.reading` returns the `ConfigLoader.LoadError` (the file is read once through `ConfigLoader.loadedText`, the reader `load(from:)` also starts with, so a missing file, a read or encoding failure and a bad top level read the same in both), `sharedCurrent`'s unreadable case holds it and `Check.unreadableConfig` hands it on, while `check` still fabricates a drift per key, so every key stays held. Every screen then says one reason per cause (`ConfigLoader.screenParts`: missing, larger than the app reads, not a regular file, a symbolic or hard link, not UTF-8 or not allowed to read, not valid YAML) and its repair (restore a copy of the file, or, where the Config screen shows its recovery card, Restore default config; a missing file has no card); a place with no room for both joins them (`screenText`), and a sentence about another workspace's file takes the reason alone (`screenReason`). Config Doctor shows its one `config.parse` row with the reason as its detail and the repair as its hint (`check --json`'s `fix`, which every finding carries, null when a row has none), no button (when Doctor's own load read the file and the pin's read then failed, `sharedConfigRows(parseRowShown:)` gives the same row), and builds no `shared_config.drift` row, since there is nothing to confirm (`confirm` and `acknowledgeFirstSightReview` throw `ConfirmError.configUnreadable`); the strip above every screen says "config.yaml could not be read" with the reason, not "Shared config needs confirming"; the run checkpoint writes one `[warn]` line with the reason (`ConfigLoader.unreadableText`: English, no path, the workspace named by `ConfigSchema.displayText`) and no confirm line; `junco check` and `junco school-check` print the same reason as their one `[error]` line and still exit 1; and the export note says the file could not be read. `ReportLogo` reads a relative `branding.logo_path` the way `WorkspacePaths` reads a folder key: one that climbs out of the workspace with `..` is refused, not read.

The record of `retention.mode` holds the limits with it (3.0, `SharedConfigPin.RetentionLimits`: days, count, summaries, read through `RetentionConfig`), and `Key.retentionMode`'s text shows and compares them while the mode is `delete`; there is no key of their own. `effectiveRetention` archives when the mode or the limits differ, also for the value in hand: by the recorded limits when the recorded mode is `delete`, confirmed or only seen at first sight, and by those of config.yaml when it is `archive`, where the recorded limits are not used, or when none were recorded; and `SnapshotRetentionService` says so at the sweep. `pinnedKeys` has the entry `retention.limits` once they were recorded, in any mode: a record without it (2.12 or older) takes the limits of config.yaml once, never the mode, and only while the file holds the recorded mode; one with the entry and no limits (another mode at that look, or a save by an older app since) waits for a Confirm. A limit that does not decode is no limit here either: the row says "limits not recorded", never a default number.

"Could not read" is never "nothing there" for the pin (3.0). `SharedConfigPin.pathOverrides` finds a workspace's profiles by listing the workspaces folder; when that fails every folder key is held (`PathOverrides.unlisted`, `foldersUnlisted`), uncached, so it ends when the folder lists again, and `SnapshotRetentionService.sweepIfDue` sweeps no folder. A workspace nothing marks as shared whose own folder or the workspaces folder cannot be listed reads as `ConfigLoader.LoadError.folderNotListed` (`sharedCurrent`), the state of an unreadable config.yaml: every key held, nothing pinned, Confirm refused. A pin file is absent only on ENOENT or ENOTDIR (`ConfigLoader.isPresent`). The price: a local workspace uses its default folders meanwhile. Its webhook is the one setting not held: `effectiveNotify` sends with `minimal` detail, since its runs go on and one that fails must be told; that card is the failure's one card of the day. `ScheduledRunSignals.noteHeldCard` writes to a failed run's log, before the record closes, that a held webhook gets no card, whatever holds it. `SharedConfigPinListingTests`.

A folder typed and not read is never "none typed" (3.0). `WorkspacePaths.configValue` asks `MistypedPath.find` before the pin's safe value, which is the default folder, and throws `PathError.mistyped`; `refusal(of:)` words it with the line, a screen shows it as `.folderNotUsed`, and `ConfigDoctorService.mistypedPathRows` lists each. It compares what is typed with the shape of the key, line by line and under that key's own section, against what `YAMLCodec` read, and a value that is empty or the default is not lost. `reportsDir` keeps its fallback. `WorkspacePaths.summariesDir(for:)`, which every reader and writer of the daily summaries asks, falls back to `snapshots/summaries` for a mistyped `charts.historical_csv_dir`, and a collect says so in one `[warn]` (`mistypedHistoryLine`), a report once for its charts and once for its summary. A retention sweep stops for the data folder and, in archive mode, for `retention.archive_dir`; it leaves the summaries alone while the history key is mistyped. The lost-mode rewrite and the account-name pass do not count as complete while the archive folder is mistyped (`SnapshotRetentionService.mistypedArchive(in:)`). Not covered: a key in another case, with a hyphen or in a wrong section, and `html.history_file` and `branding.logo_path`. `MistypedPathTests` holds the texts that must keep working.

A folder the app cannot see as shared (File Sharing from this Mac, a sync tool with no marker) looks local and has no pin; `SharedConfigPin.previewTreatAsShared` lists what a first sight would hold and `treatAsShared` saves that first pin on this Mac (Config Doctor's `.treatAsShared` row action behind a confirmation, and `junco treat-as-shared --apply`, `runTreatAsShared`). Both run `check`'s first-sight branch with the shared answer forced (`check(treatingAsShared:)`), so they hold the same keys; a save is refused when the held list changed since it was shown, when this Mac already pins the workspace and when config.yaml cannot be read, and writes this Mac's pin only. `treatAsSharedConsequences` is the one list of what a pin changes besides the held keys (held values in scheduled runs and the command line, Jamf Pro backup held and Protect backup skipped through `BackupMaintenance.sharedStorageDescription(pinnedIsShared:)`, pruning scoped to this Mac's own backups, `AccountNameReduceGate` refusing), shown in the row, the confirmation and the command's printed plan; `SharedConfigTreatAsSharedTests` drives each through the code that applies it. `SharedConfigPin.previewStopTreatingAsShared` and `stopTreatingAsShared` are the way back (Config Doctor's `.stopTreatingAsShared` action on the pinned-here row behind a confirmation, and `treat-as-shared --undo`): they list the held values that would take effect from config.yaml, remove this Mac's pin file only while that list is unchanged, write one log line when they do, and are refused for a folder the app sees as shared (the next `check` would pin it again), for a pin or a config.yaml that cannot be read, for a released value that cannot be shown whole (the same rule as a row's Confirm) and while a peer's switch-off of `shared_workspace.enabled` is unconfirmed. The command line removes the pin only when nothing would be released, since a one-shot `--apply` would release values nobody read; values that wait are reviewed in Config Doctor. `SharedWorkspace.isEffectivelyShared` does not read the pin, so nothing here starts coordination.

The workspace's product is pinned too (`SharedConfigPin.Key.product`, the 25th key; stored as `jamf_pro`, `jamf_school` or `protect_only`, shown as Jamf Pro, Jamf School or Jamf Protect only). It is derived, not typed: `EnvironmentProfiles.Product` comes from the `profiles:` block when there is one and from `school_cli` otherwise, by one calculator (`resolveFile`) that both `resolve` and the pin's raw read of config.yaml (`EnvironmentProfiles.product(fromRaw:workspace:)`) use, so a file the full decode rejects still has a product to compare. On a shared workspace `EnvironmentProfiles.resolve` returns the pinned product while config.yaml says another, so a teammate's edit of `profiles:` or `school_cli` shows as drift in Config Doctor (one row, the existing Confirm) and changes nothing on this Mac until it is confirmed. The pin never overrides a refusal: `refusal(workspace:)` is judged on the file's own slots, and a file that names both MDMs, neither or another workspace's login stays refused. jamf-cli's answer still wins at command time: `CLIBridge.refusesProCommand` and `CollectRouter.runRefusal` ask it for the Jamf Pro slot, so a pinned Jamf Pro on a login jamf-cli reports as Jamf School is refused (a scheduled backup ends as a skipped run, exit 0, never "Backup failed"), until the product is confirmed. `resolve` only reads the pin (`SharedConfigPin.pinnedProduct`, cached by the pin file's stamp so a hot path stats the file and does not read it); `check` is what writes the first pin, so a look at another workspace pins nothing. A pin written before the key existed adopts the product the next `check` sees, with no review entry and no drift. A pin that holds no product (config.yaml named none when it was taken) takes the one the file names later as a first sight, listed once in the first-sight review and not as drift, so every edit after it is held. A caller that rewrites or describes config.yaml (the `profiles:` writer's seed, the merge plan's dropped connections, the unprepared-School test) passes `pinned: false` to read what the file says. A save on this Mac that changes the product (`ProfilesConfigWriter.schoolTakesTheMDMSlot`, `OnboardingFlow.writeProductBlock` for `school_cli`, a workspace made here through `confirmWrittenConfig`) confirms it. A workspace that is not shared has no pin and follows its file. A pin this Mac cannot read (damaged, or a stop's removal marker standing) holds every key and names no product, so the file's own product stands (decision 2026-12-20); `SharedConfigPin.checkpoint` says so once per run and raises `AttentionCode.sharedConfigPinUnreadable`, cleared by the next run that reads a pin. Listing a workspace so a Mac can open it to confirm (`ProfileService.isProtectOnlyWorkspace` with `confirmedOnly: false`) reads the file's own shape, and a Confirm or an acknowledgement in Config Doctor reloads the open workspace's products. A workspace a peer turns Protect-only needs two Confirms on this Mac, `product` and the Protect login: with only the login confirmed this Mac keeps running it as Jamf Pro, and with only the product confirmed the workspace is refused until the login is confirmed too.

A run through a workspaces folder that is a link into shared storage, or a workspace folder
linked inside a shared folder, says so and goes on (`WorkspacePaths.linkedRunWarning`), and its
once-a-day state files stay in each Mac's Application Support, so each Mac may post its own
alert card. The permission sweep skips both cases (`WorkspacePermissionHardener.tighten`): a
link there can be repointed, at the shared folder itself included.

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
**Retries and short limits (jamf-cli 1.40).** jamf-cli sends a read again after its own 120 s
`--timeout` (two retries, 375 s for a request that never answers). A call the app stops sooner
(`serverHealthTimeout`, `deviceCallTimeout`, `patchDefinitionTimeout`, `deviceDetailTimeout`)
runs with `JAMF_CLI_TIMEOUT_RETRIES=0`, so jamf-cli's own error at 120 s arrives first with its
cause (`FailureCause.serverTimeoutMarker`); a collect kind and a backup keep the two retries. The
60 s probes also run with it, but they end before jamf-cli's first 120 s whatever the setting, so
their error is the app's own timeout, not jamf-cli's. `CLIBridge.limiting(retriesFor:in:)` sets it from the child's limit, in
`CLIBridge.run`, `runAndCapture` and `JamfCLIProbe`; a user's own `JAMF_CLI_TIMEOUT*` never
reaches a child.
**Slow sources last (2.12).** `collectOneKind` and the School loop record each attempt's
seconds in `<kind>.took` (`StateFileStore.recordDuration`, `lastDuration(for:)`; best effort,
outside the manifest). `ReportEngine.slowLast` moves the planned sources whose last attempt took
over `slowSourceThreshold` (120 s) to the end, shortest first; everything else keeps the matrix
order, and `slowLastLine` logs `[plan] running last (slow on their last run): …`.
**Refused for size (2.12).** `BoundedFile.readLogged` records a snapshot over its limit as a
`SizeRefusal` (kind, MB, limit; `allSizeRefusals`, reset by `resetSizeRefusals` at the start of
`generate`, `generateHTML`, `generatePDF` and the Jamf School report). `CoreDashboardError`/
`SchoolDashboardError.noCachedData` word the skip line from it ("the ea-results snapshot is 402
MB, over the 256 MB this Mac reads; left out"), `ReportEngine.reportSizeRefusals` logs one `[warn]`
per kind and raises `AttentionCode.snapshotTooLarge`, and the HTML appendix lists it under "Not
included". The `ddm-device-status`, `mdm-command-health` and `school-device-detail`
scans are inventory kinds (256 MB); the patch and update device failure scans are not (64 MB).
**Refused for another reason (3.0).** The two tab loaders read their newest snapshot through
`BoundedFile.readNewestSnapshotLogged`, which records a refusal other than size or a missing file
(a folder where the file should be, a link, a read error) as an `OtherRefusal` under the kind's own
name, the first of the names the loader passes; no other read records one. `Failure.refusalReason`
is its fixed English text (no path, link destination or system message). The same skip line and
`reportSizeRefusals`' `[warn]` carry it; the tab stays skipped, so the run is not `[partial]`,
and `reportSizeRefusals` raises `AttentionCode.snapshotNotRead` ("Not read, so left out of
reports: <kinds>"). Neither item lists a snapshot that the open `eaSnapshotUnreadable` item
names, whichever run raised it: one file, one item. The HTML appendix lists both kinds. A file
that read but is no list is recorded alike by the HTML report's loader and the workbook's `loadLatestJSON`
(`BoundedFile.notAListReason`, or `nullListReason` for a `null` in a kind of
`emptyIsNeverNullKinds`), so both raise the item.
**Cut off (3.0).** An `ea-results` file cut off part way through gives the rows before the cut.
Each figure from it says how many rows were read, the daily summary records none, and the run
raises `AttentionCode.snapshotReadInPart` ("Read only in part: <kinds>").
**Clearing these three (3.0).** One rule for every report (workbook, HTML, PDF, School): a report
drops a name only when it read that kind's newest file and could use it, or looked for one and found
none, and it raises the item for any file it read and could not use. "Found none" is a look it could
make: the data folder was listed and the file is not there. A data folder that is missing (an
unmounted share), a folder that cannot be listed, or a file that is there and cannot be opened keeps
or raises the item. Once no file is left, the report says what it says for data never collected: the
workbook leaves the tab out, and the HTML report lists the section as left out ("no computers
snapshot"). A kind a report does not read keeps its name, and so does one that any report of the
same run could not use. The item clears when no name is left (`keepUnread`). A loader says what it
could use with `AttentionLog.noteReadable`, or `noteNone` when it found no file; one that says
neither leaves the kind's item open.
**A `null` computers list (3.0).** The Jamf Pro computer list is captured printing `[]` for no Macs
(`jamf-cli-json-shapes.md:21`, "An empty list"), so a saved `null` is a damaged file, never a fleet
of no Macs. `ReportEngine.emptyIsNeverNullKinds` holds `computers` under each spelling the app
reads and `duplicate-serials`, and every reader of the Mac list takes it unreadable: the workbook
loader and the typed loader, `ReportEngine.snapshotRows(_:kinds:)` (its `kinds:` has no default, so
a reader names the kind it reads: the fleet scope keys, the drift and recount decodes, the
summary's kept-Mac rows), the Devices load and the match's record read (and its No prestage list,
which is not available, never empty), Stale Devices and the Overview's Recent Activity (each says
the computers snapshot could not be read where it had said no inventory yet, from the one accessor
`DeviceInventorySnapshot.computersUnreadable`, which the Management card and the Devices load read
too; with a compliance report saved beside the file they still draw that report's Macs, and the
Management card says the file could not be read, since those Macs carry no management data), the
HTML Devices headline and Needs attention (`HtmlReport.staleFigure` is nil when neither the day nor
the snapshot gave a count, so no "0 Macs idle" is printed), the change
log's Mac day,
the HTML report's safety net and scope rows, the security score's inputs, the device scan's targets
and the DDM count, the site scope check and the inventory CSV. Under the default template an
admin is told: Device Security State fails (`[fail] Device Security State: unexpected error: The newest computers
snapshot holds null instead of a list`), so the run is `[partial]` and `generate` exits 7;
Management Health logs a `[warn]` and is skipped, or, with the enrollment list collected, is
written from the safety net alone; Fleet Drift is skipped with the reason; the HTML report ends
partial (exit 7) with one `[warn] the computers snapshot was not read: null where a list is
expected`, its Mac
sections say that file was not read (never "no computers snapshot"), and Needs attention names it;
the Devices tab names the file unreadable; the CSV export exits 1 with `[error]
inventory-csv failed: The newest computers snapshot holds null instead of a list` and writes no
file; the change log stores the day as not compared (`undecodable`) instead of every Mac gone and
back. The remaining readers (the score's secure-boot and OS factors, the check-in health fallback,
the contact detail, the site scope, the device scan) leave their figure unknown with no line of
their own, as for a truncated file; a single `[warn]` at the start of a run is flagged, not built.
Left on the default, each for a stated reason: `FleetState`'s side skip (the overview's own count
of 0 decides, the list only confirms it), `SummaryDeviceMaps` and the management summary's Mac
read (Foundation refuses a top-level `null` without fragments, so they read no maps, as for any
file that is not a list), and `EASheets.serialsByName` (a name to serial lookup, not a Mac count).
Any other listing keeps reading `null` as no rows until it is captured printing `[]`.
**A computers file that does not read (3.0).** After the tabs are written, whatever the template,
the run judges the newest computers snapshot once (`CoreDashboard.damagedComputersFailure`). A file
that was read and gives no list of Macs is the run's own failure: `null`, cut off, not JSON, an
object with no `results`, or entries that are not records (the answer of
`ReportEngine.snapshotRows(object:kinds:)`). It prints `[fail] Computers snapshot: <sentence>` in
plain words, not "unexpected error", so the run is `[partial]` and exits 7. Where a tab already
failed on the same file with the same sentence (the default template's Device Security State tab),
that tab's `[fail]` line stands, "unexpected error" wording included, and the run does not print a
second one; the Asset and Executive templates have no such tab, so the `Computers snapshot` line is
the only one (journey rows B13 and B14; B15 is the default template). When `sheets.only` leaves no tab that can be written, the run does not end partial but exits
1 after the `[fail]` line: with `No sheet of this report could be written: <names>` when
listed tabs failed (`Workbook.arrange(by:leavingOut:)`), and with `No cached jamf-cli data
found` when no tab failed and none had data. A file the logged
reader refused (past the size limit, a link, a folder) or a kind folder the picker cannot use is not
this failure: it has its own log lines and the run stays clean (journey rows B1 to B3, B17 and B18).
A refused file also raises a Needs attention item: `snapshotTooLarge` for one past the size
limit (journey row B7), and `snapshotNotRead` for any other: a link (B8), a folder where the
file belongs (`BoundedFile.readNewestSnapshotResult` records it; B3 checks only the refusal) or
an unusable kind folder (`BoundedFile.noteOtherRefusal`). The file is read whole through the logged reader,
sharing bytes and parse with any tab that read it: only a parse tells a cut-off file from a list.
`CoreDashboard.parseSnapshot` raises the same sentence for an unparsable Mac list, so a tab that
failed on the file and the run name it once. No computers file at all is not a failure, and Fleet
Drift keeps its own `[skip]` line.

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
records a per-Mac `TickState.splitDay[label]` (`SplitDay`: the start's local day, `opened` when
its first part began, the workspace of a single-profile run, and per profile, `""` for
single-profile, planned and left names, and `failed`); a stop with no failure counts no retry and
stamps no success. A split stays open (`isOpen`) for 24 hours from `opened`, so one that stops
late continues after midnight; a state written before `opened` keeps the start day only.
`TickScheduler.due` adds one `.continuation` when nothing else is due (an open split, and no
`failed` or its retries over, `retriesOver`), a Run now marker on an open split runs as
`.continuation`, and `retryIsDue` is false for a clean open split, so a continuation is never
turned into a retry. A continuation stamps `lastStarted` only, runs with
`isSameDayRetry`, unforced (Jamf School's `jamf-cli-full` included) and only for the split day's
profiles; a profile the run no longer answers for (`considered`) leaves the split day, and a
continuation whose profiles are all gone runs nothing (never `profilesToRun`'s run-everything
fallback). `failed` is the label's verdict over every stored outcome. One run's phases (Jamf Pro,
Protect, Security Cloud, the scan) add their leftovers to `left`. A run the background item
will continue (`SplitCollect.postsDaySignals(continuedByTick:)`) holds its success card, so a
split posts one, at the run that finishes it; a run nothing will continue (a Run now, a
`--scheduled-run`) that stops with sources left reads Partial, exits 7 and posts its card with a
"Sources not collected" count. Metric alerts still go out (the ledger sends each rule once a day); a continuation that stops again also skips its report (`continuesLater`), while the
day's first part keeps its own. A fire or catch-up replaces the label's split, one that runs past
its day is dropped, and `SplitClose.tell` says what was left first: one Run History line and, for
a schedule that is on, one partial card per workspace (stamps under `split-cards/`). The card is
claimed before it is sent and marked only when the webhook took it. A refused one is sent again
while the split is kept, which is a split left past its day; the split a fire or catch-up replaces,
and a part that is dropped, are not kept for the card. While no stamp can be written nothing is
said and the run waits. A continuation that
stands down for a peer's recent collect judges each source it had left by that source's own
last success (`ReportEngine.notCovered`; the peer's stamp says only that it ran). The SOFA
and patch-release-date feeds need a success since this Mac left them; the device scan a
success or an open round's pass since (Jamf School also the snapshot), and a failed attempt
covers nothing. All covered reads OK, else Partial, with the rest named in Run History and
counted on the run's one card. A run with the scan tier collects `school-devices` regardless of its cadence while the School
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
`CLIExecutorError.nonZeroExit(code: -2, ...)` naming the limit). Left unbounded by decision: backup
diff (local only), the multi-profile command, onboarding and Settings Validate (`config validate`
sends no requests without `--auth` or `--connectivity`, and the app passes neither), the app's own
`--tick` child (every jamf-cli call it makes has its kind's limit) and the two semaphore waits. One unbounded step is not a jamf-cli
call: the move of another copy of the app to the Trash (`RenameUpgrade.remove`), which holds the tick
lock over it; the signature check before it and the registration after it have
`LoginItemsCall.limit`. The
Health Audit's `pro audit` and its Platform checks (`CLIBridge.audit`) take `collectKindTimeout`,
since the launch sweep runs them unattended. Correction (2026-12-22): the group-hygiene run
(`CLIBridge.groupHygiene`) was listed here as unbounded by decision, which held while it held
nothing. It now asks the Mac to stay awake as the audit does, so a hung call would have held it
awake until the app quit; it takes `collectKindTimeout` too, and `RunActivityCallerScanTests`
fails when a read that asks on its own has a jamf-cli call with no `timeout:`, in any call from its request to the next one.

**Source timing (3.0).** Data Sources can time up to five of the rows that run as a plain jamf-cli
command (`CollectSourcesPlan.timeableSources`: `CLICommand.isTimeable` leaves out the Platform API
kinds, the dashboard, `ade-devices`, the School blueprints and the scans). `SourceTimingService.run`
runs the ticked rows one at a time, each as `CLICommand.timing` (the row's collect command with
`-v --no-hints --no-version-check`, the only place the app passes `-v`) through
`CLIExecutor.executeCapturingStderr`, under `CLIBridge.holdingTickLock(purpose: .timing)`, so no
collect, tick or second timing run overlaps it (`HoldPurpose.timing`,
`CLIBridgeError.timingInProgress`). Each command gets the limit a collect gives its kind
(`ReportEngine.callTimeout(for:kindTimeout:)`: `serverHealthTimeout` for server-health and
deployment kinds and `jamf-pro-version`, `collectKindTimeout` for the rest); a timeout is the
outcome `stoppedAtLimit` with the calls read until then, and Stop records the rest as `cancelled`.
The gate is checked on the card and again at run start (jamf-cli 1.38.0 or later,
`CollectRouter.runRefusal`, the plan rebuilt): a ticked kind the rebuilt plan no longer runs is
stored as `skipped` and never run, and a plan that cannot be built because `config.yaml` does not
decode is a refusal (`routingConfig`), not the default settings. Each Protect or Security Cloud row asks the
shared-config pin again just before it runs (`Dependencies.loginAllowed`), as collect asks at each step.
stderr is reduced line by line to an allow-list
(`SourceTimingParser`: method, templated path, integer `page` and `page-size`, status, times,
sizes); no line is stored, the configured server URL's own path comes off first (`basePaths`), the host and every path
segment that is not a plain lowercase word, a version or the Classic root become `{id}`, as does
the segment after a selector word (a name, serial, UDID, user, group, `match`) and, in a Classic
path (`/JSSResource`), every second segment after the resource, by position. A path starts at
the last API root of the row's product (Jamf Pro `api`, `uapi`, `JSSResource`; School `api`; Protect
`app`, `graphql`; Security Cloud `risk`) and keeps 16 segments from there, so a long server path
cannot push the root out; a word in front of the API that is another product's root belongs to the
server and goes with the rest. The start is found on the raw segments, so a server word that reads like a selector cannot hide the
root; a value that equals a root word only shortens the path. A call with no root becomes `/{id}`,
except on a Security Cloud row, which starts at its last version, taking a `risk` right before it
(`/v1/login`, `/risk/v2/devices`). In a Classic path the position rule counts from the
`JSSResource` the path starts at. Then `LogRedactor.redactedForSharing` runs over each stored path.
A `[resp body …]` line is given to a call only while no earlier body is
still owed. The record (`SourceTiming`) is `source-timing.json` under `WorkspacePaths.diagnosticsDir`:
newest run only, 0600 through `AtomicInstall.write` inside the hold, so a second run cannot write
between this run's last command and its write; per Mac and outside the workspace; a run that measured
nothing leaves the last file. Each command that was started stores `login`, the `--profile` it ran as (the name config.yaml
holds for the row's product). It is absent for a command that was never started (skipped, held because
the login changed mid-run, cancelled before its turn), for any command that ended `launchFailed` (a
launch failure was not started as the login, whether the launcher refused the name or the executor threw),
for a name `ProfileService.isValid` refuses, and in a file saved before the field, which reads as unknown,
never as the workspace's login. The bundle
replaces it with a `login-` placeholder when it redacts, and `LogRedactor.workspaceNameSeeds` adds every
login the file names (`SourceTimingService.loginForms`, two characters and up, a log word such as `warn`
left out as the config seed leaves it out, so no `[warn]` marker turns into a placeholder), so a
run log that is copied, exported or bundled hides it as it hides the workspace name. The two plan lines
that print a login (`[plan] profile <login> — collecting …` and `ReportEngine.platformRunsAsPlanPrefix`)
are also masked by their shape in `DiagnosticRedactor.redactText`, with the workspace placeholder, so
a login no seed holds (the Platform login, a workspace never timed, a replaced result) is hidden there too. A saved file whose `wallSeconds` or `throttleWaitSeconds`
is negative, not finite or over a day (the calls' millisecond times are not checked), or
whose login `ProfileService.isValid` refuses, reads as
unreadable (`SourceTiming.isWithinBounds`); a run whose record is out of bounds keeps the last
file (`Saved.notKept`). The record is cut to fit the 1 MB `BoundedFile` read cap, the fastest calls
dropped first (`callsSeen` still counts them all). `SourceTimingService.remove(profile:)` removes
the file before a workspace folder goes (`ProfileService`; a failure stops the removal, so a reused name
never picks the file up) and when a workspace merge removes its source workspace
(`WorkspaceMergeExecutor`); removing a login alone leaves the file, which
keeps that login's name until the next run replaces it. stderr is read to at most 200,000 lines or
32 MiB (`DefaultCLIExecutor.stderrLineCap`, `stderrByteCap`); a line past either is counted in
`droppedLines`, never kept. The run writes no snapshot, state file or run log,
and the card is cleared by `sourceChanged()`.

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
suggests the setting while backups leave Protect out (`protect.backup_synced_storage`). `manifest.json` carries `products.pro` for every backup, and `products.protect`
(`BackupProductResult`: `state` ok, partial, failed or skipped; `exit_code`; `reason`;
`object_counts` per resource folder; `failures_file`); a manifest without `products` reads as
before. jamf-cli's exit 0 beside a `_failures.yaml` or `.json` in the root is read as exit 7
(`CLIBridge.backupRun`; Failed, one card), and `products.pro` is partial for exit 7. `ProtectBackup.result` classifies the run: exit 0 with objects and no `_failures.yaml` is ok; a
non-zero exit (7, or any exit with a `_failures.yaml`) that left files, or exit 0 with a
`_failures.yaml` or with no objects exported (reason "no objects exported"), is partial; everything else, a timeout included, is failed and its files are
removed. A part partial only because a clean run exported nothing (`isEmptyExport`) is reported
as backed up: an `[ok]` line, the attention item cleared, no `[partial]`. A partial or failed
Protect part never costs the Jamf Pro backup, but beside one that stood it makes the run partial and exit `7` (`RunOutcome.backup`): the run logs a `[warn]` line
(naming `protect/_failures.yaml` when present) and a `[partial]` line that says how the Jamf Pro
part ended (`ProtectBackup.proBackupClause`), so `CollectHonestyWatcher.incomplete` is true and Run History reads the run as Partial
(the scheduled backup's completion line is itself a `[partial]` line, inside the 1 KB log tail
Run History reads). Backup mode is not a collect mode (`runsAtLoad` false), so Partial triggers no
same-day retry. `BackupMaintenance.pruneScheduledBackups` leaves a backup whose Protect part is partial or failed out of its candidates (neither counted toward the newest 10 nor removed) until a newer candidate, under the same host scoping, has a complete Protect part; it is then counted and pruned like any other, and a backup whose Jamf Pro part failed or was skipped is not counted among them, so a run of these cannot push out real Jamf Pro backups. A Jamf School backup (`pro.state: skipped` with `BackupProductResult.noJamfProReason`) is the exception: it is counted like any other, so after a workspace moves to Jamf School its newer School backups push out its older Jamf Pro ones. The others have `keep` places of their own (3.0; before, each went as soon as a newer Protect part was complete, so a workspace that declined Jamf Pro kept one): once released, one is removed when `keep` newer ones like it with files (`isRecoveryPoint`) exist, held ones included, when it has no files itself, or when it is older than the `keep`-th kept recovery point of the ordinary count (Jamf School backups included), and only when the folder holds nothing but `protect/`, `manifest.json` and dotfiles (`BackupMaintenance.holdsOnlyProtectPart`; otherwise it is kept, out of both counts, with a `[warn]`). At most `max(keep, BackupMaintenance.maxHeldBackups)` (10) are held, the newest; older held backups are released the same way, so a Protect part that fails every run cannot keep every backup.
Retention then removes nothing that is the newest complete Jamf Pro backup
(`BackupMaintenance.jamfProContent`: `products.pro` ok, no `_failures.yaml` or `.json`, at least as
many files in the whole backup, `protect/` included, as the manifest's `file_count`, and at least
one outside `protect/` whose name does not start with `_`; a count, not a check of which files are
there) or the newest whose Protect part is ok with as many objects on disk as its manifest recorded
(at least one), so partial backups cannot push either out. A backup newer than the newest complete
one (any, while there is none) that cannot be judged (no mark, files missing, a folder that cannot
be listed) is kept too: it may be the newest that restores. Such backups come from an earlier
version, from damage, or from an export that succeeded with no files; every other backup whose
`manifest.json` this version wrote is marked and counted, so they do not pile up run after run. A
backup whose `manifest.json` could not be written (a `[warn]` line in the run's log; the failed
write does not change how the run ends) has no label, so clean-up neither judges, counts nor removes
it: delete it by hand, once a newer backup has finished without errors and none is running or
syncing.
The folders are read again as they are removed, since one still syncing reads short and then
whole: a backup newer than the newest complete one that now reads complete is kept, and so is a
Protect part marked ok and newer than the newest whole one.
A new backup is still refused, with a failure card, when the volume is nearly full
(`BackupSpace.shortfall`). Neither Jamf Pro rule applies once the newest ten (the run's `keep`)
all record no Jamf Pro, so one mistaken run does not end them. The pruner returns the sentence
a partial backup's log and card add, scheduled or `jamf-reports backup` (`failureDetail`) ("Newest complete ... backup on this Mac: ...").
A part that is partial only because a clean run exported nothing (`BackupProductResult.
isEmptyExport`: exit 0, no `_failures.yaml`, no objects) stays a candidate, so a Protect tenant
with nothing to export does not keep every scheduled backup (`keepsBackupFromPruning`).
jamf-cli's 0600 on credential files survives the rename into the final folder, and
`WorkspacePermissionHardener` only tightens (0600 files, 0700 folders). The Backups screen shows
the latest backup's Protect result in a banner (`BackupProductResult.protectSummary`); the diff
(`pro diff`) stays Jamf Pro only and its sheet says Protect is not compared. `protect restore`
is never offered.

**Jamf Pro on synced storage (2.12).** `pro backup` writes configuration that can hold secrets, so on storage other Macs reach (`BackupMaintenance.sharedStorageDescription`, the test Protect uses) the Jamf Pro part is the operator's per-workspace choice, `backup.pro_on_synced_storage` (`BackupConfig`; absent means not chosen yet, a non-boolean or a non-mapping `backup:` reads as false and Config Doctor names it), pinned per Mac in `SharedConfigPin` (`proBackupOnSyncedStorage`, the Protect rule: a change to false applies at once, a true waits for a Confirm). `ProBackup.plan` decides inside `CLIBridge.backup` before `pro backup` runs (`SharedConfigPin.proBackupSetting`: notChosen, declined, allowed, awaitingConfirmation; shared storage here also counts a workspace this Mac holds a pin for, `sharedStorageDescription(pinnedIsShared:)`): local storage runs as before; true runs with one `[info]` line; false and a true waiting for a Confirm skip; a config.yaml the app cannot read (a link, not UTF-8, not a mapping, an unreadable `shared_workspace.enabled`, over the size limit, or rejected by the full decode) counts as shared storage on any volume (`BackupMaintenance.sharedStorageDescription`, `ProBackup.syncedStorageChoice` and the Protect part all read it so), so the Jamf Pro part skips as `SkipKind.unreadable`: not a decision, so Partial, with `proBackupChoiceNeeded` raised with fixed text that names config.yaml and Config Doctor (never a path) and no grace counted, cleared by the first run that can read the file; a workspace with no config.yaml still runs as local; absent skips for a new workspace, but a workspace where this Mac stamped a scheduled backup with a Jamf Pro part and its own `TickState` records a backup schedule covering the workspace succeeding (`BackupMaintenance.hasScheduledJamfProBackup`, `.jrc-host`; a peer can forge the stamp, not the state) runs `BackupMaintenance.graceRunsBeforeAsking` (3) more scheduled or command-line backups (`junco backup` takes the `scheduled-` label, so it counts; counted per Mac in `ProBackupGrace`, Application Support; an unreadable count reads as used up; New Backup does not use one; seeing any explicit value exhausts it; the run is counted before jamf-cli starts, under a name of its own in the record's one `run` field, and handed back, `CLIBridge.giveBackGraceRun`, when there is no room, or the export fails or throws with no file in staging, but only while that name is still there: an unreadable record, a choice or a later run leaves the count as it is, and a killed run keeps its count; 2.12 wrote and reads only `runs`) with `AttentionCode.proBackupChoiceNeeded` open, then skips. A skip logs one `[warn] Jamf Pro not backed up: <reason>` (never `[error]`, no failure record, backup mode never retries), exits 0, still runs the Protect part. With Protect objects it writes the folder with `products.pro.state: skipped` and a fixed reason; with none it writes no folder at all (the staging folder is discarded and one `no backup written` line, `[warn]` when the run is Partial, replaces the closing line), since an empty folder only held back retention. `CLIBridge.backupRun` returns the folder it finished (`BackupRun.folder`, nil for none) and the scheduled run and the CLI pass it to `BackupMaintenance.performPostSuccessHousekeeping(justFinished:)`, which stamps that folder and nothing else (a nil folder stamps nothing, so a peer's newer folder is never claimed). It also logs one `[partial]` line, so the run reads as Partial, when nobody has chosen (the item is raised then), a true waits for a Confirm, or config.yaml cannot be read (`SkipKind.unreadable`, its own wording on the line); an explicit false is the operator's decision, not Partial. A scheduled or CLI run reads config.yaml before it routes the command, so for one that does not decode it stops there (exit 1, the failure card) and never reaches this plan; the Backups screen's New Backup does. `BackupProductResult.leavesNoJamfProBackup` (failed or skipped) is the one test for a backup with no Jamf Pro files: retention (`holdsOnlyProtectPart`), Diff and `BackupRecord.lacksJamfPro` use it. `BackupChoiceConfigWriter` writes either key through `saveBlock`; the Backups screen shows both switches in one card and Config Doctor suggests the setting while Jamf Pro is skipped (`backup.pro_synced_storage`). Its raw `shared_workspace.enabled: true`, read as the pin reads it (`SharedConfigPin.current`), counts as shared too; the Needs attention banner shows the fixed unreadable text through `LShown` (`shownKeys`), while every other attention message stays English. On jamf-cli 1.40 a Jamf Pro backup includes the action log with its names, as a full copy of the server's configuration and logs does by design; the Action Logs tab saves counts only, and the backup is not covered by that claim.

**A block nothing can run for (3.0).** `EnvironmentProfiles.refusalReason` names the three `profiles:`
shapes (`twoMDMs`, `noLogin`, `otherLogin`); `refusal` is its English sentence for logs. Config
Doctor has a `.fail` row for each (`cannotRunRows`), and `EnvironmentAttention` lists the workspace
under Needs attention (`AttentionCode.environmentCannotRun`, opens Config Doctor) when an enabled
schedule on this Mac would run it (`Schedule.runs(for:)`; cached-only runs need no login). Like
`backupStale` it is read at each refresh, not logged by a run. `ProfilesConfigWriter.refusal` keeps
the app from making such a block out of a Protect-only one.

A backup that did not fail and lacks a part (`CLIBridge.BackupRun.missing`, a `MissingPart` built by
`missingPart(pro:protect:keptFolder:)`) is told by `ScheduledRunSignals.notifyMissingPart`, from the
scheduled run and `CLIRunSignals.finishBackup` alike. A standing part (a skip, or a Jamf Pro choice
still open beside a kept Protect part) is stamped with its reason and no day, in one folder for the
workspace, so it is told once whichever schedule or command meets it (once more in full after a
`minimal` card); every backup without such a reason gives the stamp back (`giveBackPartStamp`), Back
up now and a failed one included. A failed backup sends its failure card only, which names the part
too (`failureText`). A Protect part that failed, and a backup that kept nothing while Jamf Pro waits
for a choice or on a Jamf School workspace, keep one card a day. With the Jamf Pro part turned off
(a value that is not true or false reads as off) and Protect held back or not connected every backup
keeps nothing, which is a standing part too. A Jamf Pro part the operator turned off beside a kept
Protect part, and a Protect export with nothing in it, are not missing. Exit codes do not follow the
card.

**Backups that stopped arriving (3.0).** `BackupFreshness.item` is read at each refresh, for every
workspace whichever is open, and shown under Needs attention as `AttentionCode.backupStale`; no run raises it and it is not in the
workspace's `AttentionLog`. It judges the backups kept in the folder
(`BackupMaintenance.keptJamfProBackups`: any Mac's, with a Jamf Pro part, not a failed or
skipped one), not run records, against the most frequent enabled backup schedule on this Mac that
covers the workspace (`backupSchedules(covering:in:)`): stale after two of its longest gaps, or,
with none kept, `noneKeptGrace` after the schedule last started. A monthly schedule, one scoped by
a group filter, a workspace with no Jamf Pro or
whose operator declined Jamf Pro backups on shared storage, a config.yaml that cannot be read and
a workspace that is not there raise nothing; a backup with no files or dated ahead is not one kept (`isRecoveryPoint`); a folder that is missing
reads as none kept. One that is a link, not a folder, or may not be opened (`BackupMaintenance.backupsFolder(for:)`, `.unusable`) has an item and a card of its own (`AttentionCode.backupsFolderUnread`), a Config Doctor row where a backup is expected, and its own text and no rows on the Backups screen; any other error reads as `.away` and raises nothing. When no covering schedule's time can be read, the item is `backupTimeUnread`
instead. The folder is judged first: while `backups/` is unusable only `backupsFolderUnread` is raised, and
`backupTimeUnread` appears once the folder is readable, or is missing while the workspace is there. `ScheduledRunSignals.notifyStaleBackups` sends one webhook card for each
stale spell from the background item, so it does not need the app open. A schedule time or a backups folder that cannot be read is a `StaleBackupMark.Standing`, one card each until it is put right, kept beside the newest backup a card was sent for. `StaleBackupMark` (this Mac's
Application Support, one per workspace) keeps the day it last looked, so it looks once a day, and the
newest backup kept at the last card; only a newer one ends the spell, and deleted later it starts a new one. A look made too early to tell is not the day's look. It is written before the send,
and a mark that cannot be read or written sends nothing; a card held with its webhook leaves a line in the output and is not counted as sent; a card that was not delivered is tried again
the next day. The look reads files only. The item speaks for this Mac's schedules only and says "this Mac": another Mac on
the workspace judges its own, and a Mac that is off tells nobody until it wakes.

**One same-day retry of a failed backup (3.0).** A fire whose backup timed out, met a locked login
keychain or did not reach the server (`RunFailureCause.backupRetryCouldHelp`; the last from jamf-cli's
own text, since `pro backup` in 1.40 exits 1 for that as for a rejected sign-in; a run that says both,
or wording the app does not know, plans no retry) plans one more try an hour after the failure, on the
local day the schedule's run started (`BackupRetry.time`, `RunProgress.scheduleStart`). The run decides it where it sends the failure
card, so the card's "Next" line is there only when the retry was saved; a run of several workspaces sends each card at once, without it. `TickState.backupRetry[label]` keeps
the time and the profiles that failed, and only those run (`DueRun.onlyProfiles`). It goes when the
retry or the next fire starts, or a Run now ends OK; `backupRetriedOn` keeps a second fire on
the same day from planning another. A retry that cannot be saved is recorded in Run History, since the
card promised it. The state is per Mac: on a shared workspace the Mac whose run failed tries again. A
Run now, a CLI backup and a run that is Partial plan none. A Run now that failed the same way earlier
that day has used the day's card, so the fire's retry then runs without one. A promised retry is lost
when the Mac stays off, or when the same run's other workspaces keep it going past midnight; the next
scheduled day, the stale-backup item and its card cover that.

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
reasons, and a skipped kind is still recorded nowhere. `schoolCollect` and `protectCollect` log the same collecting line for their fixed lists (School's lists `sofa` when it is fetched); a source of either that does not land logs the Pro loop's `[partial] … did not land` line and records a failure in the state files. A School run where every source fails, a launch failure included (`launchFailureExitCode`, as in the Pro loop), throws `collectDead`, unless a source was skipped as not due and every failed kind never landed: the always-due kind that fails alone (a key that does not allow a method) then reads Partial, as in the Pro loop, and School logs the per-kind `[skip] <kind>: not due (last: …)` line `CollectHonestyWatcher` reads as proof the server answered. A kind that landed before and now fails keeps the run dead, because School has no 401 probe. A `state` folder either collect refuses logs one `[warn]` through `confinedFolderOrWarn`. A School devices snapshot that lands empty logs `[warn] Jamf School returned 0 devices`, never `[partial]`. The profile name is written as the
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

**Protect sources added in 2.13 (wave E, E1a).** `protectCommandMatrix` adds
`protect threat-prevention-versions list` → `protect-signature-versions` and
`protect downloads summary` → `protect-installer`. Neither is saved raw:
`ReportEngine.reducingProtect` (`ReportEngine+ProtectReduce.swift`, Security Cloud's rules) keeps
`id` and `created` of each published version and the `installerVersion` alone (the downloads
summary's one object becomes a one-row array; its URLs and `has*` flags are dropped); `null` or
`[]` lands an empty snapshot; any other shape is not saved (`[warn] <kind> not saved: unexpected
shape`, a failed attempt with the permanent `FailureCause.unexpectedOutput`, which every
"output is not JSON" site records too, not landed). `school overview` and `protect overview`
exit 0 with `N/A` for every figure when nothing they call answers, so such a file is not saved
(`ReportEngine.isUnreadOverview`; School's "Platform" rows are not counted) and is recorded as a
failed attempt that a retry may fetch. A Protect-only run is dead, and writes no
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
collect_skip, the gate, forced, hold, cadence), `planSchoolCollect(installedVersion:)` (collect_skip,
the gate, tier, hold, cadence; the first source gated in School is `school-user-groups`, 1.38.0),
`WorkspaceStore.expectedKinds(jamfCLIVersion:)` (its Jamf Pro, Protect and School sites) and
`CollectSourcesPlan` follow it. `protectCollect` reads the version itself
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
**Forwarding, retention and freeze (2.13).** `protect data-forwarding get`, `data-retention get`
and `config-freeze get` are three more optional Protect kinds (`protect-data-forwarding`,
`protect-data-retention`, `protect-config-freeze`; `ReportEngine.protectSettingsKinds`), gated at
jamf-cli 1.38.0 and always reduced before disk by `reducingProtectSettings` (objects, not lists, so
not `reducingProtectSets`). Forwarding saves `{s3, sentinel, sentinelV2}` Booleans from each
destination's `enabled` under `forward` (a destination with no real Boolean is left out; the
bucket, role, Sentinel key and customer ID, Azure IDs, endpoint and `uuid` never reach disk);
retention saves the `numberOfDays` and `recordCount` whole numbers and `updated` only when it
parses as a date (it was `""` on the test server); freeze saves `{configFreeze}`. Any other shape
is not saved. The "Protect Settings" tab (`SheetID.protectSettings`, after Protect Plans, also in
the Jamf School workbook with Protect) shows the three sections; a kind that did not land reads
"Not collected", a figure the payload left out "Not reported", and the tab is skipped when none
landed. No summary field, alert or config key.
**Per-Mac sections (2.13).** `pro computers list --section CERTIFICATES`, `LOCAL_USER_ACCOUNTS`
and `STORAGE` are three Jamf Pro kinds (`computer-certificates`, `computer-local-accounts`,
`computer-storage`; `ReportEngine.inventorySectionKinds`), matrix rows after `computers`, scan tier
(weekly; one list call each, not in `expensivePerDeviceKinds`), `.mac`, jamf-cli 1.38.0, optional
in `collect_skip`, nothing on Jamf School, privilege Read Computers as `computers`. Separate kinds,
not more sections on `computers`, so `reducingComputers` and `keep_account_names` never touch them:
`MacSectionReduction` always runs in `saveCollectedPayload`. Rows keep `id` (as text) and `udid`,
plus certificates `{expirationDate (ISO8601Time.strictText), identity, lifecycleStatus,
certificateStatus}`, accounts `{accounts, admins, adminsWithoutFileVault}` (no counts when an
`admin` is not a Boolean; no `adminsWithoutFileVault` when an admin's `fileVault2Enabled` is not)
and storage `{bootDriveAvailableSpaceMegabytes, bootPartitionSizeMegabytes, bootPercentUsed}` from
the first `BOOT` partition; the `disks` list, names, usernames, serials, fingerprints and home
folders never reach disk. A `null` section saves the row's IDs only (not reported). A payload that
is not a list of objects each with an `id` is not saved: `[warn] <kind>: unexpected payload shape`.
