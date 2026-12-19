# Undecodable config.yaml in the GUI and shared paths (CLI-only runs, D10, the GUI half)

Spec: `2026-12-18-cli-only-runs-design.md` D10 and S6 decided the CLI sites. This is the rest of
the class: every GUI or shared site that reads config.yaml with `try?` or `fileExists` and then
routes, gates or creates on the answer.

## The class

A read of config.yaml that answers nil for both "no file" and "a file that does not load" routes
as Jamf Pro (`EnvironmentProfiles.resolve(config: nil)` derives the workspace's own profile as
Jamf Pro). A School or Protect workspace with a typo then runs Jamf Pro commands. Second form:
`FileManager.fileExists` follows a link, so a dangling config.yaml link reads as "no file", and
code that creates a missing config.yaml replaces the link.

Seams that already exist: `routingConfig(profile:) throws` (nil only for no file),
`ConfigLoader.loadIfPresent` and `ConfigLoader.isPresent` (lstat-aware). This change adds no
reader. It routes the remaining sites through them, and adds one state, `EnvironmentProfiles
.unreadable`, because `EnvironmentProfiles.read` is a non-throwing reader with 20 callers.

## Decisions

1. **`EnvironmentProfiles.unreadable`.** `read(configURL:)` loads with `loadIfPresent`. On a
   throw it returns the old-shape defaults plus `unreadable` (the decoder's key path and problem,
   `ConfigLoader.displayDetail`, nil when the failure names none; never a path). No redaction
   inside `read`: `LogRedactor` calls `read`, and a key path holds no value.
2. **`refusesProCommand` refuses on it**, with the sentence a collect gives
   (`CLIBridgeError.configLoadFailed(path: "", detail:)`, in English: the refusal is also the
   `[error]` log line, and log lines stay English like every other refusal on this path; no
   new string). The check sits in `refusesProCommand`, not `proCommandRefusal`,
   so `backupProfile` (which calls `proCommandRefusal`) is untouched.
3. **`backup` passes `allowingUnreadable`.** The CLI `backup` already fails an undecodable file
   (D10, `routingConfig`). The exemption is the bridge's own backup (`CLIBridge.backup`), which
   `ProBackupTests` pin (#347): a backup of a Jamf Pro server on local storage does not stop for
   a typo. The exemption needs a positive answer: `resolved(jamfPro)` must say `.pro`. No answer
   (jamf-cli not reachable), School, Protect and Security Cloud keep the unreadable refusal, so a
   School or Protect login on local storage no longer runs `pro backup` through a typo.
4. **`CLIBridge.collect` reads `routingConfig` before `authGuard`**, after the tick-lock
   refusals, so the decode error is the first thing the operator hears. The read after
   `ensureWorkspace` stays: a first School collect has no file before it.
5. **`isPresent`, not `fileExists`, where the answer routes or creates:** `ensureWorkspace` (two
   sites), `CLIBridge.loadConfig`, `ReportEngine.collect`, `ReportEngine.initializeWorkspace`,
   `OnboardingFlow` Platform registration (writes a minimal config; both create it through
   `ScaffoldService.createMinimalConfigIfAbsent`, an exclusive install that keeps whatever a peer's
   sync landed between the check and the write), the Config page's reset
   (`WorkspaceStore` moves the old file aside; a link must move too or the reseed fails),
   `HeadlessRun`'s routing read and refused-run record, `ConfigLoader.read(profile:)`. A review
   found the same form in the siblings that read config.yaml after a failed load or to decide a
   workspace exists: `TrendStore.resolvingStale` (a dangling link recounted history under the
   defaults), `ProfileService.hasWorkspace` and its two listing siblings, `WorkspacePaths
   .configValue`, `ReportEngine.schoolStaleDays` and `CLIBridge.auditStaleDays`. All now use
   `isPresent`/`loadIfPresent`. `isPresent` counts a file absent only when `lstat` says ENOENT or
   ENOTDIR, so a folder this user cannot search is a config.yaml that cannot be read, not no
   config. `AccountNameReduce`'s peer scan uses it too: a peer folder whose config.yaml is a
   dangling link, or that names no data folder, keeps names (the pass is refused), as a peer
   file that cannot be read already did. `CollectSkipConfigWriter` reads through `loadIfPresent`
   and throws on a file that does not load: a source switch is not written into it, since the
   write goes through the YAML codec and would succeed on a file the decoder rejects. `HeadlessRun` no longer logs "treating as Jamf Pro" for a file
   that failed to load, since that run is refused.
6. **The background refresh stands down** (log line, exit 0 so the coordinator backs off) on a
   throw from `routingConfig`, as catch-up and remediation already do.
7. **`WorkspaceStore.refreshEnvironmentProducts`** reads through `EnvironmentProfiles.read`.
   `environmentConfigUnreadable` keeps its meaning, "missing or unreadable": a Protect login's
   folder may have no config.yaml.

## What an error line carries

The refusal text for an undecodable file is `ConfigLoader.undecodableText(error)`: the decoder's
key path and problem (`displayDetail(of:)`), or "the file may be corrupt". It never prints the
error's own description, which names the workspace path (a run record sits in
`<workspace>/automation`, readable by peers on a shared workspace) or quotes a line. Sites:
`CLIBridge.routingConfigOrThrow`, `CLIRun.undecodableConfigText`, `HeadlessRun`'s refused-run
record, stderr line and failure card.

## Where the operator sees the error

The collect toast (`configLoadFailed`), a refused command's `[error]` line, the Device page's
disabled-action help, and Config Doctor's "Config could not be parsed". No new view and no new
string. The automatic paths (background refresh, catch-up, remediation) write a log line and
nothing else (a peer who writes a broken config.yaml into a shared workspace stops this Mac's
background refresh the same way): there is no Needs-attention item for an unreadable config.yaml
(`AttentionCode`), and adding one is its own design (it needs a clear rule, as
`protectBackupSkipped` has). Named, not built.

## Per site

Routing, fixed here: `EnvironmentProfiles.read` (143), `CLIBridge.refusesProCommand` (1046), its
callers (Device lookup 1262, Mobile device lookup 1285, Backup diff 1510, Health audit 1810,
Group analysis 1924, `DevicePageView.gate`), `CLIBridge.collect`, `CLIBridge.ensureWorkspace`
(2813, 2834), `loadConfig` (568), `ReportEngine.collect` (2716), `initializeWorkspace` (5356),
`OnboardingFlow+PlatformRegistration` (67), `WorkspaceStore` reset (888), `HeadlessRun` (308),
`WorkspaceStore.runBackgroundRefresh`, `refreshEnvironmentProducts`, `ConfigLoader.read(profile:)`.

Routing, already done by the CLI half: `CollectRouter.run`/`scheduleRunRefusal`, `catchUpOne`,
`remediateOne`, `auditPlatformChecks` (skips with `[skip] audit-platform`; `audit` now refuses
first, so it is the second line of defence), `Device.refusal`, `Backup.refusal`.

Kept as they are, for a stated reason (`try? ConfigLoader.load`, 38 sites; the default is a
number, a name, a toggle or a webhook, never a product):
- Freshness and health display: `RefreshCoordinator.probeKind`, `WorkspaceStore.expectedKinds`
  (nil with a School or Protect login already drops the Jamf Pro kinds), `+Refresh` collect-skip
  read (the audit then refuses), `SourcesView` plan, `FleetOverview`, `OverviewLiveData`,
  `SecurityPostureService`, `CompliancePostureView`, `AuditView`, `ConfigScoreFactorsCard`,
  `SecurityCloudPartView`.
- Per-Mac values: `CLIBridge.keepsAccountNames` (false keeps nothing), `FleetDeviceStore` (cache
  age), `ReportEngine.stoppingBetweenSources` (budget), `schoolCollectSkip`, `schoolStaleDays`
  (warns; `isPresent`), `ReportEngine` shared-workspace coordination (`SharedConfigPin` backs the raw value).
- Notify and stores: `WorkspaceStore.loadReportConfig` (the webhook; an unreadable file posts
  nothing), `NotifyConfigStore`, `ChartsConfigStore`, `DisplayConfigStore`,
  `HTMLReportConfigStore`, `AIConfigLoader`, `ExportNaming`, `ReportNarrativeGenerator`,
  `PeriodReportService`, `HeadlessRun` 218 (`scoped` webhook fallback), `WebhookNotifier`,
  `MetricAlertEvaluator` (reports unreadable), `SnapshotRetentionService`, `SharedConfigPin`,
  `ConfigDoctorService+Environment`, `TrendStore` (+ backfills),
  `ScheduledRunSignals.begin` (runs after the command decoded the file), `ProfileAuthMethod`
  (an unreadable file answers nothing; nil falls to the profile's own product).
- `fileExists` on config.yaml that only discovers, plans or displays: `ProfileService` (187, 340,
  359 and `WorkspacePaths` 558 are now `isPresent`; 483 is a folder), `WorkspaceMergeExecutor`/`Journal`, `WorkspacePaths` 360, `ConfigService`,
  `ConfigFileSections`, `ConfigView` (175, 418), `ProfilesConfigWriter` 160 and `ConfigService`
  364 and 422 (all three are writers, and `saveBlock` rejects a symlink destination, so a dangling
  link is refused there), `DiagnosticBundleService`, `HtmlReport+Document`,
  `ReportEngine+AccountNameReduce` (a peer folder's file), `SnapshotRetentionService`, the Jamf
  School and Protect data services, `HeadlessRun` 1016 and 1132 (the
  `jamf-reports` headless subcommands, which say "config.yaml not found" and exit 1 for a
  dangling link too).
- `EnvironmentProfiles.read` callers other than the Pro gate read slots for display, ownership or
  planning (diagnostics, merge plan, add sheet, discovery, Protect screen, HTML report, redaction
  names, `skipsProAuthProbe`): an unreadable file reads as the old shape, as before.

`CLIBridge.reconcileConfigProfile` still rewrites `jamf_cli.profile` in a file that parses but
does not decode (`ConfigService.saveBlock` copies it first; `ProfileSlugCaseTests` pin the
refusal wording). Left, not part of this class: it never routes.

The CLI `scaffold --out` (`UtilityCommands`, `keepCopy`) checks `fileExists` and overwrites by
design: a dangling link at `--out` is not copied aside and is replaced. It is an initial-setup
command that names its target, so it is flagged here, not changed.

`CLIBridge.reconcileConfigProfile` still puts `config.path` in its `[error]` line. That is the
GUI's own log, not a run record a peer reads; named, not changed.

## Tests (`UndecodableConfigGUITests`)

- `read` marks an undecodable file and a dangling link unreadable; a good file, no file, not.
- The Pro gate refuses with the decode error and one `[error]` line; `allowingUnreadable` lets
  `backup` through; the Device page's gate carries the detail.
- `audit` refuses before anything runs and saves no snapshot (no `audit-platform`).
- The manual collect throws `configLoadFailed` before the auth probe (no jamf-cli in tests).
- `runBackgroundRefresh` stands down: exit 0, no auth probe, no snapshot, no Run History folder.
- `runSchedule` on an undecodable file fails with one card, lands no snapshot, and its run log
  names the key path and no workspace path (the log assertion is what this change adds; the
  refusal itself already held through the CLI half). A dangling link's run log says "the file
  may be corrupt" and names no path; that test fails if `HeadlessRun` prints the error's text.
- A link loop and a link to a folder read unreadable; a source switch is refused on an
  undecodable file; the minimal config is created only where nothing is, and an unsearchable
  folder is present, not absent.
- `ensureWorkspace`, `ReportEngine.initializeWorkspace` and the Platform-registration workspace
  leave a dangling link in place; the Config page's reset moves it aside; `ConfigLoader
  .read(profile:)` marks it unreadable; `hasWorkspace` counts it; `schoolStaleDays` warns;
  `TrendStore.resolvingStale` leaves history as recorded (`StaleRecountTests`).
- `CLIProductGuardTests` and `UndecodableConfigGUITests` pin that `backup`'s `allowingUnreadable`
  passes a Pro answer and refuses no answer, School, Protect and unknown.
- The three `ProBackupTests` that pin #347 now supply the Pro answer; with none, the scheduled
  backup of an undecodable config on local storage backs up nothing.

Not covered by a test that fails on revert: `HeadlessRun`'s dangling-link routing read (a run
on a link fails without jamf-cli either way), `ReportEngine.collect`'s `isPresent` (its config
path needs a full engine run), `CLIBridge.loadConfig`, `CLIBridge.auditStaleDays` and
`refreshEnvironmentProducts` (its flag is private). The `[skip] audit-platform` line in
`auditPlatformChecks` is reachable only by a change between the gate and the read.
