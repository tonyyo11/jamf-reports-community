# W9: Cleaning up what earlier installs left

*   **Author:** Tony Young
*   **Status:** Approved (Tony, 2026-12-02), after an EGM review and a Fable plan review; built after W7
*   **Date:** 2026-12-02

--------------------------------------------------------------------------------

## Overview

JamfReports 2.0 to 2.12 left files on users' Macs that a 2.13 install does not clean up. The 2.13
review lists them as items R1 to R16, with review-ledger rows L50 and L51 in the same wave. W9 is
the part of the 2.13 release that deals with them. The items, so this document stands on its own:

| ID | What earlier installs left | Handled in |
| --- | --- | --- |
| R1 | Account names and contact fields in snapshots saved before 2.12 | Section 3 |
| R2 | Jamf Pro backups written to a synced workspace before 2.12 | Section 4, row |
| R3 | `computers_*.csv` inventory copies from `charts.archive_current_csv` (2.2-2.10) | Section 4, row |
| R4 | Files in `csv-inbox/` (not read since 2.11) | Section 4, row |
| R5 | Pre-2.8 LaunchAgent plists imported into the schedule store but still loaded | Section 1 |
| R6 | Raw launchd stdout/stderr folders under `~/Library/Logs/JamfReports/` | Section 1 |
| R7 | Diagnostic bundles left in `<workspace>/diagnostics/` (2.2-2.9) | Section 4, row |
| R8 | Run logs written before record-time redaction (2.10) | Section 2 |
| R9 | `config.yaml.bak-*` copies holding a webhook URL in clear (2.9) | Section 2 |
| R10 | A root-level `_archived-launchagents` folder (2.2-2.9) | Section 1 |
| R11 | Folders the permission sweep never reached | Section 1 |
| R12 | Retired snapshot kinds | Non-goal |
| R13 | Full workspace copies under a root the operator moved away from | Section 4, row |
| R14 | Retired preference keys | Non-goal |
| R15 | The Device Lookup cache, written unreduced before 2.12 | Section 3 |
| R16 | Old app copies registered with Launch Services | Non-goal |
| L50 | Small reads on the main actor (the Automation screen's plist listing, the import) | Section 1 |
| L51 | The import removes some plists on first launch without telling the operator | Section 1 |

W9 adds a small set of one-time cleanup passes and Config Doctor rows:

- **Per-Mac passes**, run by the background item (the tick) and at GUI launch. They act on this
  Mac's own files outside every workspace: old LaunchAgent plists, the launchd log folders those
  plists wrote, a root-level `_archived-launchagents` folder, and file modes the permission sweep
  never reached.
- **Workspace passes**, run after the sources of a routed collect (a collect that goes through
  `CollectRouter`, for Jamf Pro, Jamf School or a Protect-only environment). They remove account
  names and contact fields from snapshots saved before 2.12, scrub webhook URLs from
  `config.yaml.bak-*` copies, and redact run logs.
- **Config Doctor rows** for residue the app must not move on its own: Jamf Pro backups, CSV
  inventory copies, `csv-inbox`, old diagnostic bundles, old workspace roots, and old snapshots a
  pass has not finished.

Each pass writes one line with counts: a workspace pass to that workspace's run log, a per-Mac
pass to a new per-Mac log, `~/Library/Logs/JamfReports/legacy-cleanup.log`. All of W9 ships in
2.13 and is built after wave W7 lands.

Two automation modes matter here. With managed automation on, the app derives its schedules from
one policy (the Automation screen) and owns a fixed set of reserved labels for them; with it off
(the default), the operator builds schedules by hand on the Schedules screen. Either way one
background item, the tick, runs every schedule. An imported schedule keeps its legacy launchd
label as its label in the schedule store, which is how the tick's run of a schedule is matched to
the plist that still carries the same label.

## The Problem

Upgrading the app changes how it writes new files but leaves the old ones as they were. Four
kinds of harm follow.

1. **Personal data stays in shared folders.** Before 2.12, every Jamf Pro collect saved user
   names, email addresses, phone numbers and FileVault user lists for every Mac and mobile device
   (`computers`, `mobile-devices-list`, the retired `mobile-device-inventory-details`,
   `profile-status`, `app-status`, `device-enrollment-instances`, and the Device Lookup cache).
   2.12 stopped saving them but did not rewrite what was already on disk, and retention is off by
   default, so those files keep the data indefinitely. Workspaces are often synced team folders, so
   every Mac and the sync provider can read them. On a test Mac, 5 of 16
   `computers` snapshots and 5 of 16 `mobile-devices-list` snapshots in one workspace still carried
   the keys.
2. **Schedules run twice.** 2.0 to 2.7 wrote one LaunchAgent plist per schedule. 2.8 imported
   them into the app's own schedule store, which the tick runs, but left the plists loaded in
   launchd. A schedule that was imported therefore fires from launchd and from the tick. The
   once-a-day guard and the tick lock stop a second full collect, but generate, backup, the webhook
   card and the run record still happen twice. Plists the import refused (scoped to a profile list
   or a name filter) or could not parse keep running outside every guard added since 2.8, and the
   operator is never shown them again. Each launchd run also appends raw, unredacted stdout and
   stderr to `~/Library/Logs/JamfReports/<label>/`, created 0644 and no longer rotated. A test Mac
   held 33 such folders.
3. **Credentials stay in copies nobody reads.** 2.9 `config.yaml.bak-*` copies hold the Teams or
   Slack webhook URL in clear; the app keeps the newest five, so a workspace whose config is rarely
   saved keeps them. Run logs written before record-time redaction (2.10) keep credential patterns
   the recorder now masks; an idle workspace keeps up to 200 of them. Plists archived into
   `_archived-launchagents` before redaction keep `--notify` webhook URLs.
4. **Operators cannot see what is left.** Jamf Pro backups written to a synced folder before 2.12
   made that an explicit choice, CSV inventory copies, files in `csv-inbox`, diagnostic bundles
   made with older redaction, and full copies of a workspace under a root the operator moved away
   from: none of these has a Config Doctor row today, so the operator has no prompt to deal with
   them.

The fix has to respect three facts. Most of these files sit in folders other Macs share, so a
change made on one Mac reaches every peer. Some changes cannot be undone (removing a value from a
file keeps no copy, by the owner's decision, because a copy would keep the exposure). And the app
runs on Macs nobody looks at for weeks, so a pass must be safe with nobody watching.

The owner's rule for shared storage, per kind of change (decision log, 2026-12-02): fleet data in
a shared workspace (R1, R15) is rewritten only through an operator action; removing a credential
(R8, R9, archived plists) and tightening a mode (R11) run automatically on local and shared storage;
the shipped lost-mode rewrite, which already removes four lost-mode text keys from mobile snapshots
at the top of every Jamf Pro collect, on any storage, is a named exception and stays as it is.

## Goals

*   **G1: no imported schedule runs twice.** On a Mac where the tick ran a label successfully, that
    label's legacy plist is archived (credentials redacted), booted out and removed, once, by the
    tick under its own lock. Every other legacy plist gets a Config Doctor warn row naming the file
    and a command sequence that still holds after the next login, whichever automation mode is on.
*   **G2: no orphan launchd log folder is left.** A `~/Library/Logs/JamfReports/<label>/` folder
    goes to the Trash once no `<label>.plist` remains, launchd has no job loaded for the label, and
    no remaining plist that parses writes into it. `diagnostics/`, crash logs, links and the new
    per-Mac log are never touched.
*   **G3: no account names in a local workspace's snapshots.** When every folder the pass writes is
    on storage the app counts as local, every routed collect runs a pass that applies the 2.12
    reducers to every snapshot of the listed kinds, the workspace's own archive and both
    device-cache folders, until every file is checked. The pass runs only when config.yaml decodes
    and the raw `keep_account_names` value is absent or `false`.
*   **G4: shared workspaces are reduced only by an operator action.** On shared storage, and for any
    workspace whose pass is not complete, Config Doctor shows a row whose action runs the same pass
    once, now, on this Mac, under the tick lock and the shared-workspace claim. After a complete
    pass, the row returns when a peer below 2.12 has collected since that pass.
*   **G5: no credential stays in an old copy.** `config.yaml.bak-*` copies are rewritten through
    `ConfigService.scrubbedForBackup`, run logs in `automation/logs` through `LogRedactor.redact`,
    and archived plists through `LaunchAgentService.redactedPlistData`, on local and shared storage,
    keeping each file's modification date, and its mode except an archived plist, which becomes
    0600 (section 1).
*   **G6: the app's own folders get the modes every workspace folder gets.** The permission sweep
    covers the workspace folders themselves and `_archive`, `_archived-launchagents`,
    `_fleet-reports` and `_merged` in the root. `_archived-launchagents` on a local root moves to
    Application Support.
*   **G7: every residue the app does not touch has a Config Doctor row** (R2, R3, R4, R7, R13), with
    its severity on local and on shared storage, computed without opening snapshot contents.
*   **G8: every pass is visible and repeatable.** Each pass that changes anything writes one line
    with counts. Rerunning any pass on a tree it already cleaned changes no byte of the files it
    cleans (its own `state/` records and the per-Mac log are exempt). A pass that stops part way
    (budget, `runStop`, crash) resumes on its next run.
*   **G9: nothing new on the main actor** (L50). The plist listing, the import and the per-Mac
    passes run off the main actor.
*   **G10: no unrecorded removal** (L51). What the import and the retire removed is recorded, with
    counts and the labels that carried a `--notify` webhook, in the per-Mac log and the diagnostic
    bundle.

Success is measured by the W9 test matrix (`fix-plan.md`, section "W9", in the 2.13 review folder,
plus the rows the Detailed Implementation Plan adds), and by one before-and-after check on a test
tree: a manifest of every path, mode, size and SHA-256 under the workspaces root,
`~/Library/LaunchAgents` and `~/Library/Logs/JamfReports`, in which only these paths differ:
reduced snapshots and cache files and their `manifest.json`; the scrubbed `config.yaml.bak-*`
copies; redacted run logs; the new `state/` records; retired plists (gone from
`~/Library/LaunchAgents`, present in `~/Library/Application Support/JamfReports/archived-launchagents/`);
trashed log folders; redacted or moved archived plists; changed modes; and `legacy-cleanup.log`.

## Non-Goals

*   **Copies the app cannot reach.** Sync providers' version history, Time Machine, APFS snapshots
    and peers' offline caches keep earlier versions. The app does not try to reach them, and no
    text the app shows may say the data was "removed" without saying so.
*   **Keeping a copy of reduced data.** No pre-reduce copy is made, on local or shared storage.
*   **Standing consent on shared storage.** One click runs one pass; later files need another click.
*   **Moving or deleting operator data:** Jamf Pro backups, CSV exports, `csv-inbox`, diagnostic
    bundles, old roots (R2, R3, R4, R7, R13). Rows only.
*   **Generated reports** (XLSX, HTML, CSV) from before 2.12, `_merged` and `_fleet-reports`
    contents, and archives that resolve outside the workspace. A Doctor row at most.
*   **R12, R14, R16** (retired snapshot kinds, retired preference keys, Launch Services
    registrations): nothing, or a line in the upgrade guide.
*   **Plists that run another program** (the Python v1 tool): never retired; the Doctor row only.
*   **A Mac with neither a running tick nor a GUI launch.** It gets no per-Mac pass until one runs.
*   **A background walker over idle workspaces.** An idle workspace gets the Doctor row.
*   **A CLI for the reduce.** Recorded under Future Improvements.

## Open Questions

*   **launchctl exit codes and the v2.7 log layout.** Settled by PR 0 (Detailed Implementation
    Plan). Fallback if `bootout` and `print` cannot tell "not loaded" from an error: the retire never
    removes a plist and every one gets the Doctor row.
*   **Callers of `CollectRouter.run` and the tick lock.** The workspace passes run only when the
    run holds the tick lock; a claim that reported `.writeFailed` skips them. Owning PR: 6, which
    lists every caller and confirms it holds the lock or reports `.writeFailed`.
*   **Old jamf-cli shapes.** Snapshots from older jamf-cli versions may spell keys the 2.12 tables do
    not cover. Reports read only the keys the allow-list reducers keep (`purchasing.poDate`,
    `tokenExpirationDate`), so a missed spelling is one no report reads; the fixtures still use
    captured output from the oldest jamf-cli in use. Owning PR: 7.

Dependency, not a question: PR 7 builds on W7's D2 change (how `shared_workspace.enabled` is read
when config.yaml does not decode).

## Critical User Journeys (CUJs)

### CUJ 1: an unmanaged Mac with imported pre-2.8 schedules

*   **Given**: 2.13 installed over 2.7; three hand-built plists were imported into
    `schedules.json` and are still loaded in launchd; one list-scoped plist was refused; the
    background item is enabled.
*   **When**: the tick runs each imported label's schedule and the run succeeds.
*   **Then**: right after that run, still under the tick lock, the tick archives the label's plist
    (webhook redacted, 0600), boots it out, and removes it only if bootout succeeded or launchd
    reports the job not loaded. The per-Mac log gets one line with the count and any label that
    carried `--notify`. Once no plist names it and launchd has it unloaded, the label's log folder
    goes to the Trash on a later tick or GUI launch. The refused plist stays; Config Doctor shows a
    warn row naming the file, the reason and the commands to retire it by hand.

### CUJ 2: a local workspace with snapshots from before 2.12

*   **Given**: a workspace and its data folder on this Mac's internal disk; `keep_account_names`
    absent; 40 `computers` and 40 `mobile-devices-list` snapshots from before 2.12.
*   **When**: a scheduled collect finishes its sources.
*   **Then**: `CollectRouter` runs the account-name pass on the run's remaining budget, newest
    files first. Each reduced file is written 0600 and its manifest entry verifies. The run log gets
    one line with counts. If the run stops for its budget, the checked list records what was
    checked and the next collect continues. A rerun changes no snapshot byte.

### CUJ 3: a shared workspace with a team on mixed versions

*   **Given**: a workspace in a synced folder; one peer still on 2.11.
*   **When**: the operator opens Config Doctor on a 2.13 Mac.
*   **Then**: before any pass, a warn row says the workspace may hold account names (snapshots from
    before 2.12 are present), that reducing them cannot be undone, and that it does not reach the
    provider's version history. Its action runs the pass once, under the tick lock and the
    shared-workspace claim; afterwards the row shows the pass's counts. When the 2.11 peer collects
    again, its host record (the per-Mac file each Mac writes in `automation/hosts/` after a
    coordinated collect) brings the row back, naming that Mac.

### CUJ 4: a workspace whose owner keeps names

*   **Given**: `keep_account_names: yes` in config.yaml (the YAML reader keeps `yes` as text).
*   **When**: any collect runs.
*   **Then**: the pass does not run. Config Doctor's existing value row names the non-boolean
    value, and the account-name row says the pass is off until the value is `true` or `false`.

## Technical Plan (Architecture)

W9 adds four groups of work. Sections 1 and 2 are independent of each other. Section 3's pass
runs after section 2's in the same place. Section 4's plist row reads the same plist classifier as
section 1. PR 1's seams serve sections 1 and 3.

```text
                       per Mac (this user's files)               per workspace
                 ┌────────────────────────────────────┐   ┌───────────────────────────────────┐
  tick wake ───► │ TickLoop.runDue                    │   │ CollectRouter.run, trailing step │
                 │   label L succeeded ──► R5 retire L│   │   ├─ credential pass: R8, R9      │
                 │ after runDue ──► per-Mac sweep     │   │   └─ account-name pass: R1, R15   │
                 │   (R6 logs, R10 archive, R11 modes)│   │        (local storage only)       │
  GUI launch ──► │ per-Mac sweep, off the main actor  │   │ Config Doctor action ──► same     │
                 └───────────────┬────────────────────┘   │   account-name pass, once, under  │
                                 │                        │   tick lock + shared claim        │
                                 ▼                        └───────────────┬───────────────────┘
            ~/Library/Logs/JamfReports/legacy-cleanup.log                 ▼
                                                           <workspace>/automation/logs run log
```

### 1. Per-Mac cleanup (R5, R6, R10, R11, L50, L51)

A new service, `LegacyResidueCleanup`, holds the per-Mac passes. Every outside effect goes through
a `Dependencies` value (the `WorkspaceMergeExecutor.Dependencies` shape): the LaunchAgents folder,
the archive folder (`~/Library/Application Support/JamfReports/archived-launchagents/`), the logs
root, `bootout`, launchd's loaded state, and move to Trash. Tests never touch the real home folder,
the Trash or launchctl.

- **R5 retire.** `TickLoop.runDue` takes one more closure, called once per label after a run whose
  outcome `succeeded` (exit 0, not incomplete), while the tick still holds its lock. The tick runs
  only where the background item is enabled, and in the tick process, whose own label is `.tick`.
  The closure retires that label only when all of these hold:
  - `~/Library/LaunchAgents/<label>.plist` exists and its label is the store record's label;
  - the store record is enabled;
  - the label is not the `.tick` label (a reserved managed label is retired like any other,
    with `includingManaged: true`: the tick ran it, and the import never retries a managed plist
    it failed to remove, because `schedulesImportedV1` is set before its removal);
  - the plist's `ProgramArguments[0]`, symlinks resolved, equals the tick's own executable path,
    symlinks resolved (a Python-era plist is never retired).

  When the hook fires, against `TickLoop.runDue` (`App/Tick.swift:351-379`): it reads the merged
  `outcome`, not `ran`; it fires when that outcome `succeeded`, a Run now included; it does not fire
  while the label's split day is open (a clean budget stop is exit 0 and not incomplete), nor for a
  refused run (`[skip]`, exit 0, recorded as refused); it checks `holdsLock()` again after `perform`.
  Nothing is stored about a retire: a plist laid down again (Migration Assistant, MDM) is retired
  again at the label's next successful run, and the Doctor row shows it until then.

  The retire archives, boots out, and removes the plist only when bootout succeeded or launchd
  answers "not loaded" (codes from PR 0). A timeout or any other answer keeps the plist; the
  failure is logged once per label per local day, and the next successful run tries again.
- **`archiveAndRemove` and `archivePlist`, fixed at the seam.** The removal rule above and the
  archive modes (folder 0700, files 0600, written through `AtomicInstall`, links refused) apply to
  every caller: the R5 retire, the existing managed-label removal in the import, and the
  consolidation card. A plist is never removed while its job may still be loaded. The import's
  shipped managed-label removal keeps running from the GUI and the CLI outside the tick lock; that
  is accepted, because it runs once per Mac and covers only the reserved managed labels, and a
  managed plist it keeps is retired by the tick later. The consolidation card's Retire button runs
  inside `CLIBridge.holdingTickLock`, and is refused with the usual toast while `collectRefusal()`
  answers, so a manual retire cannot boot out a job mid-run either.
- **Per-Mac sweep (R6, R10).** One function, run by the tick after `runDue` and by the GUI at
  launch on a detached task:
  - **R6:** for each `~/Library/Logs/JamfReports/com.github.tonyyo11.jamf-reports-community.*`
    folder that is a real folder, not a link: first, skip it if `<label>.plist` exists (one file
    check); otherwise trash it only when launchd reports `<label>` not loaded and no remaining
    `*.plist` in `~/Library/LaunchAgents` names a `StandardOutPath` or `StandardErrorPath` inside it.
    "Names" is read with a raw property-list read of every plist, Python-era ones included, not
    `LaunchAgentService.parse`, which rejects them. Never `diagnostics/`, `crash_*.log` or the
    per-Mac log. A folder already gone at Trash time (the tick and a GUI sweep raced) is done and
    logs nothing. A failed move leaves the folder and is logged once per folder per local day,
    because `appendLog` empties the log past 1 MB and a line every wake would erase the record.
  - **R10:** on the current root and the default root, rewrite each regular `*.plist` in
    `<root>/_archived-launchagents/`
    through `LaunchAgentService.redactedPlistData` with `AtomicInstall` (0600) when that changes
    anything. Then, on a local root only (`CloudStorage.isSharedStorage(root)` false), move each
    into `~/Library/Application Support/JamfReports/archived-launchagents/` (exclusive create,
    0600). When a file of that name already holds the same bytes, remove the source; when it holds
    other bytes, move the source under a suffixed name (`<name>-2.plist`, `-3`, ...). Remove the old
    folder only if it is empty.
  - No marker: each step finds nothing to do once done, and in steady state the sweep costs a few
    file checks per wake.
- **R11.** `WorkspaceMigration.run` adds the workspace folder itself (0700) and the root's
  `_archive`, `_archived-launchagents`, `_fleet-reports` and `_merged` folders to the sweep. Chmod
  failures are counted and logged but no longer hold back the per-version sentinel, so one EPERM on
  a network root does not rerun the migration on every launch. The tick calls it too, so a Mac whose
  GUI never opens still gets it, but at most once per local day: the tick records the day it last
  tried in `~/Library/Application Support/JamfReports/workspace-migration-tried`, so a marker or
  Spotlight failure that leaves the sentinel unstamped does not rerun the sweep every 300 s.
- **L50.** `applyAutomationPolicy` runs the import and the consolidation listing on a detached
  task, not on the main actor, and awaits the import before it reads the store for `wantsTicker`
  (`Services/WorkspaceStore+Automation.swift:306-308`); otherwise the first launch after an upgrade
  would read an empty store and unregister the background item.
- **L51 and the log.** Each per-Mac step that changed anything appends one line to
  `~/Library/Logs/JamfReports/legacy-cleanup.log` through `FleetReportEmitter.appendLog`, which
  gains a file-name parameter (`O_APPEND|O_NOFOLLOW`, 0600, cut at 1 MB; folder 0700). The line
  names counts and any retired label whose plist carried `--notify`, so a per-schedule webhook the
  import dropped is on record. The file name does not match the plist prefix, so R6 never selects
  it. The diagnostic bundle includes it through `LogRedactor.redactedForSharing`.
- **Retire card.** `ConsolidationCard` stays in `AutomationView` only (owner's choice). Unmanaged
  users get the automatic retire and, for plists it does not cover, the `automation.legacy_plist`
  row with commands.
- **The CLI runs no per-Mac pass.** `bootstrapTickerHeadless` keeps today's import and
  registration and adds nothing.

### 2. Workspace credential pass (R8, R9)

Runs from `CollectRouter.run` in its trailing slot (see "Where the workspace passes run" in
section 3), on every product, on local and shared storage. A per-workspace marker,
`<dataDir>/state/credential-scrub.done`, holds one `yyyy-MM-dd` line and works only as a
once-a-day gate: when it names today, the pass does nothing; otherwise the pass checks every file
and, when it has checked every one it could, writes today. There is no date cutoff: the inputs are
bounded (at most five `.bak` copies and 200 run logs a workspace), scrubbing and redaction return
their input unchanged when they find nothing, and checking every file is the only rule that also
catches a copy a peer's sync delivers late or a peer in another time zone stamps "earlier". A
future or peer-written marker can skip one day at most.

- **R9:** every regular `config.yaml.bak-<yyyyMMdd-HHmmss>` in the workspace goes through
  `ConfigService.scrubbedForBackup` and is rewritten in place only when the bytes change, keeping
  its mode and its modification date. `config.yaml` itself is never touched.
- **R8:** every regular `automation/logs/*.log` goes through `LogRedactor.redact` and is rewritten
  only when the bytes change, keeping its mode and its modification date. The modification date
  matters: `ScheduledRunRecorder.pruneRunLogs` keeps the newest logs by that date
  (`Services/ScheduledRunRecorder.swift:336-353`), and a rewritten old log must not push recent ones
  out. Skipped, and not holding the marker back: a log a recorder holds open
  (`ScheduledRunRecorder.isRunInProgress`), which includes the current run's own log (redacted at
  write time since 2.10 anyway), and any log a remaining plist names as `StandardOutPath` or
  `StandardErrorPath` (an atomic replace would orphan the file launchd still appends to). A log
  over `BoundedFile.documentLimit` is skipped and counted.
- One run-log line with counts when anything changed.

### 3. Account-name pass (R1, R15)

**Shared walker.** The confinement, listing and write steps of `ReportEngine+LostModeRewrite.swift`
move into one helper both passes call, `SnapshotRewriteWalk`; the lost-mode pass keeps its
position at the top of the Jamf Pro collect, its marker and its behaviour (owner's choice: two
walkers sharing one helper, not one folded pass). The helper has two calls, and each pass owns its
own loop (order, stop checks, progress):
- `list(dir:limit:)` returns the candidate files of a confined kind or archive folder (regular
  files, `manifest.json` excluded, sync-conflict copies included) or `folderFailed(reason)` when
  the folder is refused or cannot be listed;
- `rewrite(file:prefilter:reduce:keepModificationDate:) -> Outcome` reads one file through
  `BoundedFile` (a link, a second hard link or an oversize file refused), skips it when the
  pre-filter finds nothing, applies the reducer, and writes. When the original bytes verify against
  the folder's manifest it stamps the reduced bytes' hash first, then writes; if the write fails it
  restores the original hash. A crash between the two leaves an entry the next pass reproduces
  exactly, because the rewrite writes key-sorted bytes. It writes mode 0600 through
  `AtomicInstall.write`, as the lost-mode pass does. `Outcome` is one of `unchanged`, `rewritten`,
  `skippedPermanent(reason)` (link, hard link, oversize, not JSON), `unreadable(errno)`,
  `writeFailed`, `placeholder`.

The lost-mode pass keeps holding its marker on `folderFailed`, `unreadable` and `writeFailed`,
exactly as it does today (`ReportEngine+LostModeRewrite.swift:14-27, 107-115, 181-186`).

**Placeholders.** Before reading a file in a folder on synced storage, the walker `lstat`s it; a
file whose `st_flags` has `SF_DATALESS` set is an evicted cloud placeholder and is reported as
`placeholder` without being read, because reading it would download it.

**Reducer table.** One table, `accountNameReducer(forKind:)`, maps each kind to its reducer and
its pre-filter for the pass. `saveCollectedPayload` keeps its own chain (which also takes
`keepAccountNames`), and a parity test pins the table to the chain with `keepAccountNames: false`,
so the two never disagree (checklist class 1: one calculation in two places).

| Kind | Reducer | Pre-filter (bytes the file must contain to be read) |
| --- | --- | --- |
| `computers` | `reducingComputers` (also cuts `purchasing` to `poDate`) | `computerAccountNameKeys` names, plus `"purchasing"` |
| `mobile-devices-list`, `mobile-device-inventory-details` | `droppingLostModeText(removingAccountNames: true)` | `mobileAccountNameKeys` names, the lost-mode keys, plus `"purchasing"` |
| `profile-status`, `app-status` | `droppingAccountNames(_:table:)` | `"username"` |
| `device-enrollment-instances` | `keepingEnrollmentIdentity` (an allow-list) | none: every file is read |
| Device Lookup cache: `<dataDir>/devices` and `<dataDir>/mobile-devices`, and the pre-2.10 fixed `<workspace>/jamf-cli-data/devices` and `mobile-devices` | `reducingDeviceDetail(_:mobile:keepAccountNames:)` (rows matched by label) | none: every file is read |

An allow-list reducer cannot use a key pre-filter, because what it removes is "everything else".
The four reducers that lack it get a `sortedKeys:` parameter, default false, as
`droppingLostModeText` has (in `reducingDeviceDetail` it also covers the final write at
`ReportEngine.swift:5331`); collect output is unchanged, and the pass passes `true`.

**Gate.** Both modes run only when the keep setting allows it; the automatic mode also needs local
storage.
- *Keep setting.* config.yaml decodes, and the raw `jamf_cli.keep_account_names` value (read
  beside `ConfigLoader.rawValue`, not through the decoder) is absent or `false`. A quoted `"false"`
  reads as false; `true`, `"true"`, `yes`, `1` or any other value turns the pass off. The pass is
  also off (`notBoolean`) when the parse of config.yaml produced any `ParseNote`, or when the file's
  text contains `keep_account_names` while the parsed value is absent (a line the reader skipped,
  or a later `jamf_cli:` block that replaced the first): a typed keep must never read as absent.
  The gate reads config.yaml, so an unconfirmed pin does not change it.
- *Storage (automatic mode only).* Every folder the pass would write is local, each judged after
  `resolvingSymlinksInPath()`: the resolved data folder, the workspace's own archive
  (`retention.archive_dir`, default `<workspace>/_archive`) and the device-cache folders. A folder
  counts as shared when `CloudStorage.sharedStorage` names a provider, a network volume or a sync
  marker, or its volume locality cannot be read; the workspace counts as shared when any folder
  does, when this Mac holds a `SharedConfigPin` file for it, when `shared_workspace.enabled` is
  true, or when config.yaml cannot be read. A peer's `enabled: false` is ignored. This strict test
  (`AccountNameReduceGate`) is used only here, to protect an irreversible write; every Doctor row
  uses the storage test its sibling rows use.

**Checked list and result record.**
- `<dataDir>/state/account-names.checked`:
  `{"version":1,"files":{"<folder>/<name>":{"size":N,"mtime":"<ISO 8601>"}}}`, 0600, through
  `AtomicInstall.write`, written after each folder and when the pass stops. Only `unchanged`,
  `rewritten` and `skippedPermanent` files go on it; a file whose size or date no longer matches its
  entry is checked again; device-cache folders are always checked again. It lives in the workspace
  and moves with it (owner's choice); a peer can forge an entry for a file it can see, which is the
  accepted cost. Entries for files that no longer exist are dropped when the list is written.
- `<dataDir>/state/account-names.result.json`:
  `{"version":1,"startedAt":"<ISO 8601>","completedAt":"<ISO 8601>"|null,"complete":bool,"checked":N,"reduced":N,"skipped":{"permanent":N,"unreadable":N,"writeFailed":N,"placeholder":N,"folderFailed":N},"left":N}`.
  A `startedAt` or `completedAt` in the future reads as now.
- A pass is complete when every candidate file reached `unchanged`, `rewritten` or
  `skippedPermanent`. `unreadable`, `writeFailed`, `placeholder` and `folderFailed` leave it
  incomplete, stay off the checked list, and are retried by the next pass; the row shows their
  count.

**Where the workspace passes run.** `CollectRouter.run` today reaches its trailing code only on
the Jamf School path: a gate stop returns at `CollectRouter.swift:281`, a Protect-only run at
`:309`, and the School scan guard at `:346` returns for every other product. W9 restructures the
end of `run` so that, after the coordination gate's block has closed (claim released) and when it
did not throw, one trailing step runs for every product: the credential pass, then the
account-name pass, then the School scan's existing code (its `stopsRun` check and scan) for Jamf
School only. A gate stop runs neither pass. Both passes are skipped when the run's tick-lock claim
reported `.writeFailed` (`holdingForRun` and `beginHold` run the body unlocked then,
`TickScheduler.swift:848-849`, `CLIBridge+TickLock.swift:128-130`).

**Running.** On local storage the account-name pass runs newest files first. Before each file it
checks `passShouldStop(passStart:now:budget:runStop:)` (`ReportEngine+DeviceScan.swift:253`) with
`ReportEngine.runStop` (so a scheduled run stops when its own `run_budget_minutes` is used) and
`jamf_cli.scan_budget_minutes` from the pass's start as a cap (so a GUI collect, which has no
`runStop`, is bounded too); whichever comes first stops it. It never calls `stopsRun`, which would
log the stopped-early marker and open a split day (the tick's record that a budget-stopped collect
continues later that day). Stopping writes the checked list and a record with `complete: false`.
A device-cache file keeps its original modification date, and its `.meta` sidecar is left as is.
The pass's `state/` writes move the sidebar's "Synced" time (`WorkspaceStore.swift:1148-1152`) like
any collect; that is accepted.

**Doctor row and action.** `snapshots.account_names` (existing row, rewritten):
- *local, pass complete:* silent;
- *local, pass incomplete or never run* (an idle or budget-starved workspace): `warn`, with the
  action (from PR 8; PR 7's text says the next collect continues it);
- *shared, no complete pass:* `warn`, "may hold account names (snapshots from before 2.12 are
  present)", with the action;
- *shared, after a complete pass:* `warn` again when a host record in `automation/hosts/` shows an
  `appVersion` below 2.12, or none readable, with a `lastCollectAt` later than the pass's
  `startedAt` minus `SharedWorkspace.clockSkewTolerance` (a peer that collected during the pass
  counts). The row names that Mac and has the action (owner's choice: host records only). Host
  files are read with a lenient reader of their own, because `HostActivity.appVersion` is a
  non-optional `String` and `SharedWorkspace.otherHosts` drops files that do not decode
  (`SharedWorkspace.swift:247-251, 392-400`); versions compare with
  `JamfCLIInstaller.compareVersions`;
- *value `true` in config.yaml, confirmed on this Mac:* `suggest`, names are kept on purpose;
- *value `true` in config.yaml, not confirmed on this Mac:* `suggest`, the shipped wording that
  names are still removed from new snapshots (`ConfigDoctorService+Products.swift:116-119`), plus
  that the pass is off;
- *value not a boolean, or typed but not read:* `suggest`, the pass is off until the value is
  `true` or `false`;
- *config.yaml does not decode:* no row (`accountNameRows` runs only when it decodes,
  `ConfigDoctorService.swift:111-119`); the pass is off, and the decode error row already shows.

The action is a new `DoctorAction.reduceAccountNames(profile:)`. After a confirmation sheet (the
change cannot be undone and does not reach provider history), it takes the tick lock under a new
`HoldPurpose.reduce` (with its `label`, a `runningHoldRefusal` case and a new `CLIBridgeError` case
that `isCollectRefusal` covers, so it is refused like a collect while another hold runs), then the
shared-workspace claim (operation `reduce-account-names`, TTL and renewal as the merge's `claimTTL`
and `claimRenewal`), and runs the pass with a progress line and a Stop button and no budget. Before
each file it also checks that its hold still holds the tick lock (the heartbeat gives the lock up
after six hours, `TickScheduler.swift:618-630`) and stops as incomplete when it does not, so a tick
cannot collect beside it. It writes the run-log line and releases both. Demo mode disables it.

**Retroactive keep.** A workspace whose key changes from true to false is reduced like any other
(owner's choice: false means do not keep, for old and new files): the checked list holds no entry
for kept files, because the pass never ran while the key was true. The existing row text at
`ConfigDoctorService+Products.swift:115` ("they leave only through retention or by deleting the
files") is rewritten.

### 4. Config Doctor rows (R2, R3, R4, R7, R13, plists)

All rows run only with `includeProbes` (the probes-on Doctor run the Config screen makes; the
headless run skips them), off the main actor, and read directory listings and manifests only,
never snapshot contents. Each row's local-or-shared test is the one its sibling rows already use
(`CloudStorage.isSharedStorage`, or `BackupMaintenance.sharedStorageDescription` for backups).

| Row | Local | Shared |
| --- | --- | --- |
| `backup.pro_on_shared_storage` (R2): backups with a Jamf Pro part while the setting is not "allowed" | none | warn, count and newest date |
| `snapshots.csv_exports` (R3): `computers_*.csv` under `historical_csv_dir` | suggest | warn |
| `workspace.csv_inbox` (R4, existing): says the files are inventory exports | suggest | warn |
| `workspace.old_diagnostics` (R7): `<workspace>/diagnostics/` bundles | suggest | warn |
| R13: the existing continuity family (`evaluateWorkspaceContinuity`) gains one more candidate root | suggest | suggest |
| `automation.legacy_plist` (R5 leftovers): each prefix plist present, with reason and commands | warn | warn |
| `snapshots.account_names` (R1, R15): see section 3 | see section 3 | see section 3 |

R13 extends the existing continuity family (`ConfigDoctorService.swift:1515-1537`), which already
compares the active root with the default root, with one more candidate: the `workspacesRootPath`
key in the pre-2.11 CLI's unbundled preferences domain (`~/Library/Preferences/jamf-reports.plist`),
one bounded directory listing. Its existing silence for a leftover that holds less history than the
live workspace stays (it exists so a finished move does not nag for ever). The plist row's commands are the full sequence that survives
a login: rebuild the schedule in the app if it was refused, `launchctl bootout gui/$UID <path>`,
then move the file out of `~/Library/LaunchAgents`; an unparseable plist is named by file. It
never names the `.tick` label; a reserved managed label that is still present is listed like any other.

## Alternatives Considered

### Keep a copy of each snapshot before reducing it

*   **Pros**: the reduce could be undone.
*   **Cons**: the copy keeps the names in the same place, or on the same share, so the exposure
    stays. A copy kept only on this Mac moves the exposure rather than ending it.
*   **Reason for Rejection**: Rejected by author: no report reads the dropped keys, and Jamf still
    holds the current values. The release notes and Doctor text say what is lost: earlier values
    (past users, devices deleted since) are not in Jamf.

### Standing consent for the reduce on shared storage

*   **Pros**: one click, then every later collect on this Mac reduces new files from older peers.
*   **Cons**: a Mac rewrites a shared folder in the background long after the click.
*   **Reason for Rejection**: Rejected by author: a shared workspace is not rewritten from one Mac
    without an operator action, so each new batch from an older peer needs a new click.

### Record per-Mac passes in Run History or in each workspace's run log

*   **Pros**: the operator sees them where other runs show.
*   **Cons**: the work is per Mac; a line in a shared workspace's log is read by every peer, and a
    line repeated in every workspace appears N times or never (an idle workspace).
*   **Reason for Rejection**: Rejected by author: per-Mac passes log to
    `~/Library/Logs/JamfReports/legacy-cleanup.log`.

### Run the per-Mac passes from the CLI and GUI launch, as the import does today

*   **Pros**: reaches a Mac with no background item.
*   **Cons**: every CLI command runs the import before it parses its arguments
    (`App/HeadlessRun.swift:1109`), so a legacy plist that runs a CLI subcommand could boot itself
    out; a retire outside the tick lock can boot out a sibling job mid-run.
*   **Reason for Rejection**: Rejected by author: a retire that can kill the job running it, or a
    sibling job mid-run, costs more than a Mac with no background item gains. R5 runs only from
    the tick, under its lock; the CLI runs no per-Mac pass.

### One global gate for R6 ("no prefix plist remains")

*   **Pros**: one check.
*   **Cons**: never opens on a Mac that keeps a refused or unparseable plist, which W9 leaves in
    place on purpose.
*   **Reason for Rejection**: Rejected by author: one leftover plist would hold every folder for
    good. Each folder is judged on its own, which costs one file check per folder.

### Fold the lost-mode rewrite into the new account-name pass

*   **Pros**: one walker, one checked list, one set of safety rules.
*   **Cons**: the pass would need a lost-mode-only mode for shared storage; putting a shared
    workspace in the wrong mode applies the irreversible full reduce with no operator action. The
    shipped pass would also move and change timing.
*   **Reason for Rejection**: Rejected by author: the cost of a wrong mode (an irreversible reduce
    with no operator action) outweighs one walker's simplicity. The lost-mode pass stays as
    shipped; the shared `SnapshotRewriteWalk` keeps the safety rules in one place.

### Keep the checked list per Mac in Application Support

*   **Pros**: no peer can write it, and it never makes sync-conflict copies.
*   **Cons**: lost when the workspace moves; each Mac checks every file once for itself.
*   **Reason for Rejection**: Rejected by author: a checked list that follows the workspace when it
    moves, and that peers on 2.13 share, outweighs the forgery risk. It lives in `<dataDir>/state/`;
    entries carry size and modification date to narrow what a stale or forged entry can hide.

### Bring the shared row back from checked-list misses, or from host records plus old stamps

*   **Pros**: checked-list misses catch every new file; old stamps also catch a late-synced pre-2.12 file.
*   **Cons**: checked-list misses bring the row back after every collect by a 2.12 peer, whose files are
    already reduced; old stamps add a listing of every kind folder to each Doctor run.
*   **Reason for Rejection**: Rejected by author: host records only. A late-synced old file and a
    peer below 2.7 (no host record) are known gaps.

### A background walker over idle workspaces

*   **Pros**: idle workspaces get reduced with no click.
*   **Cons**: a new background job that rewrites folders nobody is using, for the case with the least
    exposure.
*   **Reason for Rejection**: Rejected by author: an idle workspace gets the Doctor row and the
    one-time action.

### Leave kept snapshots alone when `keep_account_names` turns false

*   **Pros**: a false set by mistake never removes names without a click.
*   **Cons**: the marker gets a second meaning and the pass more state.
*   **Reason for Rejection**: Rejected by author: one rule and one meaning for the marker outweigh
    protection against a false set by mistake; false means do not keep, for old and new files.

### Run the reduce at the top of collect, where the lost-mode pass runs

*   **Pros**: the least new code.
*   **Cons**: on a large history it uses the whole run budget before any source, every split-collect
    continuation repeats it, it has no limit in a GUI collect, and it never reaches School-only or
    Protect-only collects.
*   **Reason for Rejection**: Rejected by author: fresh data comes before cleanup. The pass runs in
    `CollectRouter`'s trailing step after the sources, on the run's remaining budget.

### A journaled plan in the shape of `WorkspaceMergePlan`

*   **Pros**: a crash resumes from an exact step.
*   **Cons**: more state and code than the work needs.
*   **Reason for Rejection**: Rejected: each file's reduce can be repeated safely and gives the same
    bytes, so the checked list is enough to resume. An in-memory plan stays as the test seam.

### Use `SharedWorkspace.isEffectivelyShared` as the storage gate

*   **Pros**: an existing seam.
*   **Cons**: it obeys `shared_workspace.enabled: false`, which any peer can write.
*   **Reason for Rejection**: Rejected: a peer could switch the irreversible pass on for this Mac by
    writing one key. The reduce's gate ignores `enabled: false`; Doctor rows keep the sibling test.

### A detect-only walk so the shared row can show a count

*   **Pros**: the row could say how many files hold names, and catch late-synced old files.
*   **Cons**: a read pass over every snapshot on shared storage in every collect, with its own
    checked-list writes under the claim, placeholder rules and conflict risk, to fill one number.
*   **Reason for Rejection**: Rejected: it is a background walker in all but name; the row says
    "may hold account names" before a pass and shows counts after one.

### An off switch and a check that reports read the same values after a reduce

*   **Pros**: guards against an allow-list reducer dropping a value under an old key spelling.
*   **Cons**: a second decode of every file through report decoders, and a new setting.
*   **Reason for Rejection**: Rejected: the allow-lists keep exactly the keys reports read
    (`HtmlReport.swift:914` reads only `poDate`; `Models/EnrollmentToken.swift:24` only
    `tokenExpirationDate`), so a missed spelling is one no report reads. `keep_account_names: true`
    stops the pass per workspace; holding PRs 6-8 stops it everywhere.

### Options left unadopted

*   **`--scheduled-run` refusing when the tick has succeeded for its label**, instead of a retire:
    reversible and cannot kill a run, but leaves the plist and its logs in place and does not cover
    Python-era plists. Not adopted.
*   **`launchctl disable` plus bootout as the Doctor command**: survives login and a plist laid down
    again by Migration Assistant or MDM, but leaves the file (and any webhook in it) on disk, and
    whether it works per user without admin rights is not verified. Not adopted.
*   **Tighten modes instead of moving files for R6 and R10**: exposure under `~/Library` is nil for
    other local accounts, but the files stay in backup scope. Not adopted.
*   **Delay the first local reduce by N days** to give an operator who upgraded time to set
    `keep_account_names`: names stay on disk N more days and it delays the automatic local reduce the owner chose. Not adopted.

--------------------------------------------------------------------------------

## Non-Functional Requirements

*   **Security and privacy.** Every pass refuses links and hard links, reads through `BoundedFile`,
    writes through `AtomicInstall`, and stays inside confined folders
    (`WorkspacePaths.confinedFolder`). Log lines carry counts and labels, never file contents,
    host names or webhook URLs. No pass sends anything off the Mac.
*   **Irreversibility.** The credential pass (PR 6) and the account-name pass (PRs 7, 8) remove
    values with no copy. Each is gated (Technical Plan, sections 2 and 3), and a rerun changes no
    byte of the files it cleans.
*   **Cost.** The account-name pass runs on the collect's remaining budget
    (`jamf_cli.scan_budget_minutes`) and checks `passShouldStop` before every file. The per-Mac
    sweep checks for a plist file before it asks launchctl, so in steady state a wake costs a few
    file checks. Doctor rows read listings, manifests and small records only, and only with
    `includeProbes`. Nothing new runs on the main actor.
*   **Rollout and rollback.** There is no flag: each part ships in 2.13. A 2.12 Mac on the same
    shared workspace reads reduced snapshots without change (2.12 writes the same shape), ignores
    the new `state/` files, and keeps the lost-mode marker. Rolling the app back does not restore
    reduced or scrubbed values, which is the accepted cost of the owner's no-copy rule. To stop the
    reduce on one workspace, set `keep_account_names: true` (new collects then keep names too); to
    stop it everywhere, hold PRs 6-8 or ship a point release.

## Risks

| Risk | Mitigation |
| --- | --- |
| Storage judged local when a sync tool leaves no marker, or an external disk moves between Macs | `shared_workspace.enabled: true` counts as shared; the operator sets it for such a folder |
| launchctl answers cannot tell "not loaded" from an error | PR 0 records the codes; if they cannot, the retire never removes a plist and every one gets the Doctor row |
| A rewrite's bytes differ between runs, so a crash leaves a stale manifest entry | The rewrite always sorts keys; a committed fixture test compares a fresh run byte for byte |
| Old jamf-cli versions spelled keys the reducers do not cover | Reports read only the kept keys; fixtures from the oldest jamf-cli in use |
| A late-synced pre-2.12 file on shared storage does not bring the row back | Known gap (host records only); Future Improvements |
| A peer below 2.7, or a synced workspace with `shared_workspace.enabled: false`, writes no host record | Known gap; the row cannot see it |

--------------------------------------------------------------------------------

### Additional Resources

*   2.13 review folder (outside the repo): `legacy-residue.md` (R1-R16), `fix-plan.md` (section
    "W9" and its test matrix), `ledger.md` (L50, L51).
*   The EGM brainstorm brief and review reports for this spec, kept with the 2.13 review notes
    (not in the repo).
*   `docs/superpowers/review-checklist.md`: the recurring defect classes; class 1 is "the same
    calculation in two places".
*   The repo's `decision-log.md`, 2026-12-02 entries for W9.

### Future Improvements

*   **Late-synced pre-2.12 files on shared storage.** A cheap name-and-stamp check could bring the
    row back for them if a team reports one.
*   **A `reduce-account-names` CLI.** If a team reports a shared workspace with no GUI Mac, add a
    CLI equivalent of the Doctor action.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Paths are relative to the repo root. The order is the PR order: each PR builds, tests and reviews
on its own. The three irreversible PRs (6, 7, 8) come last so they can be held back from 2.13
without blocking the rest. Only a suffix can be held (8, 7-8 or 6-8): PR 7's call sits after PR
6's in the trailing step. PRs 0-5 carry no code that only PRs 6-8 call, and only PR 7 depends on
W7's D2 change. Every PR runs `app/scripts/sync-strings.zsh --prune-stale` and
translates its new keys in `app/Localization/Localizable.xcstrings`, adds its CHANGELOG
`Unreleased` bullet, and names its review-ledger IDs.

### PR 0: launchd and v2.7 facts (no product code)

On the CI-parity Tart VMs (macOS 15 with Xcode 16.4, macOS 26 with Xcode 26.0.1), record the exit codes of
`launchctl bootout gui/$UID <path>` and `launchctl print gui/$UID/<label>` for a loaded job, a job
not loaded, and a call that times out. Read the v2.7.0 tag's `LaunchAgentWriter` for what it wrote
into `<workspace>/automation/logs` (`.out.log`/`.err.log`) and whether any of it can exceed
`BoundedFile.documentLimit`. Record the results in this document; PRs 4 and 6 cite them.

#### PR 0 results

**launchctl exit codes.** Observed in the guest's own user session (uid 501) on the CI VMs, with a
`/usr/bin/true` job (`KeepAlive` false) bootstrapped from a temp plist. The results are identical on
both macOS versions.

| Call | macOS 15.7.7 (Xcode 16.4 VM) | macOS 26.6.2 (Xcode 26.0.1 VM) |
|------|------------------------------|--------------------------------|
| `bootstrap gui/$UID <plist>` | 0 | 0 |
| `print gui/$UID/<label>`, job loaded | 0 | 0 |
| `bootout gui/$UID <plist>`, job loaded | 0 | 0 |
| `bootout gui/$UID/<label>`, job loaded | 0 | 0 |
| `print gui/$UID/<label>`, job not loaded | 113 | 113 |
| `print gui/$UID/<label>`, label never known | 113 | 113 |
| `bootout gui/$UID <plist>`, job not loaded | 5 ("Boot-out failed: 5: Input/output error") | 5 (same text) |
| `bootout gui/$UID <path>`, path never bootstrapped | 5 (same text) | 5 (same text) |
| a call bounded at 1 s that runs longer | 124 from the bounding wrapper | 124 from the bounding wrapper |

Findings the later PRs rely on:

*   `bootout` answers 5 both for "not loaded" and for a plist that was never bootstrapped, and 5 is
    also launchd's generic I/O error. `bootout` alone cannot tell "not loaded" from a real failure.
*   `print gui/$UID/<label>` answers 113 when no such service is loaded (the stderr text is
    "Could not find service ... in domain for user gui"), and 0 when it is. The retire therefore
    treats bootout 0, or bootout non-zero followed by `print` 113, as "gone", and keeps the plist for
    every other answer. A `print` that answers anything but 0 or 113 keeps the plist.
*   A real launchctl hang could not be produced. The timeout row shows what the bound gives (124),
    not a launchctl behavior; the retire must treat a bound that fires as "unknown" and keep the plist.

**v2.7.0 log files.** The v2.7.0 tag's writer did not write `.out.log`/`.err.log` into
`<workspace>/automation/logs` for any plist it generated:

*   `LaunchAgentWriter.swift:130-131` and `:485-486` set `StandardOutPath`/`StandardErrorPath` to
    `~/Library/Logs/JamfReports/<label>/stdout.log` and `stderr.log` (dir 0700, lines 110-118 and
    461-469). Those are outside the workspace and launchd appends to them with no rotation or cap
    from the app.
*   The manual multi-profile Run now appended to the same files through `appendHandle`
    (`LaunchAgentWriter.swift:280-281`, `:826-827`, `:1093`); no size limit.
*   The only code naming `<label>.out.log` / `<label>.err.log` under `automation/logs` is
    `expectedStdoutURL`/`expectedStderrURL` (`LaunchAgentWriter.swift:934-945`), whose
    `isExpected*` wrappers (`:948-953`) have no caller at the tag. The names appear to be a legacy
    shape (`ScheduledRunRecorder.swift:27` says legacy `.out.log`/`.err.log` files are never pruned),
    so a workspace can hold such files from a build older than v2.7.0.
*   What v2.7.0 did rotate: `App/main.swift:264-280` runs `LaunchAgentLogRotator.rotateIfNeeded` over
    every `*.log` in `automation/logs` at the start of each scheduled run, past 5 MiB with 3
    generations (`LaunchAgentLogRotator.swift:18,21`). A `.out.log`/`.err.log` there was therefore
    capped near 5 MiB plus one run's output, with `.1` to `.3` generations beside it.
*   `BoundedFile.documentLimit` is `1_048_576` (1 MiB, `BoundedFile.swift:141`). A v2.7.0 `.log` in
    `automation/logs` can exceed it (the rotation cap is 5 MiB), and the `~/Library/Logs/JamfReports`
    files have no cap at all. PR 4 and PR 6 must not read either with `documentLimit`.

### PR 1: the shared walker and the per-Mac log (no change in behaviour)

#### 1. `app/Sources/JamfReports/Engine/SnapshotRewriteWalk.swift` (Create)

*   **Type / Scope**: Engine, file I/O helper.
*   **Proposed Changes**: `static func list(dir: URL, limit: Int) -> Listing` (`files([URL])` or
    `folderFailed(String)`) and `static func rewrite(file: URL, limit: Int, prefilter: (Data) ->
    Bool, reduce: (Data) -> Data?, keepModificationDate: Bool) -> Outcome`, with `Outcome` as in
    Technical Plan section 3, including the `SF_DATALESS` placeholder check and the
    stamp-before-write manifest rule. A `Dependencies` value for the clock and file operations.

#### 2. `app/Sources/JamfReports/Engine/ReportEngine+LostModeRewrite.swift` (Modify)

*   **Type / Scope**: Engine.
*   **Proposed Changes**: its loop calls `list` and `rewrite` with its key-byte pre-filter and
    `droppingLostModeText(_:sortedKeys: true)`. It maps `folderFailed`, `unreadable` and
    `writeFailed` to the tally fields it holds its marker on today. Marker, position, cutoff rule,
    mode 0600 and log lines unchanged.

#### 3. `app/Sources/JamfReports/Services/FleetReportEmitter.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `appendLog(_:in:fileName:maxBytes:)`, `fileName` defaulting to
    `logFileName`. Existing callers unchanged.

#### 4. `app/Sources/JamfReports/Services/LegacyResidueLog.swift` (Create)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `static func append(_ line: String)` and
    `static func appendOncePerDay(key: String, _ line: String)` (a per-Mac day stamp per key in
    `~/Library/Application Support/JamfReports/legacy-cleanup-days.json`), both writing
    `legacy-cleanup.log` through `appendLog` in `~/Library/Logs/JamfReports` (folder 0700). A test
    seam for both folders.

#### 5. `app/Sources/JamfReports/Services/DiagnosticBundleService.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: stage `legacy-cleanup.log` through `LogRedactor.redactedForSharing` when it
    exists.

#### 6. Tests

*   `app/Tests/JamfReportsTests/Engine/SnapshotRewriteWalkTests.swift` (Create): link, hard link,
    oversize, non-JSON are `skippedPermanent`; an unreadable file and a refused folder are reported
    as such; mode 0600; stamp before write; a failed write restores the hash; a mismatched entry is
    left; a crash between stamp and write is reproduced on the next run; a dataless file is
    `placeholder` and is not read.
*   `app/Tests/JamfReportsTests/Engine/LostModeRewriteTests.swift` (Modify): passes unchanged,
    including the marker held on an unlistable folder.
*   `app/Tests/JamfReportsTests/DiagnosticBundleServiceTests.swift` (Modify): the log is staged and
    redacted.

### PR 2: read-only Doctor rows

#### 7. `app/Sources/JamfReports/Services/ConfigDoctorService+LegacyResidue.swift` (Create)

*   **Type / Scope**: Service, Doctor rows.
*   **Proposed Changes**: `backup.pro_on_shared_storage` (R2, backup manifests through `BoundedFile`,
    storage through `BackupMaintenance.sharedStorageDescription`), `snapshots.csv_exports` (R3,
    `historical_csv_dir` through `WorkspacePaths`), `workspace.old_diagnostics` (R7),
    `automation.legacy_plist` (one row per prefix plist present except the `.tick` label, reserved
    labels included; reason from `LaunchAgentService.installedLegacy` and `ScheduleImport.plan`;
    commands from section 4). Storage through `CloudStorage.isSharedStorage` except R2. All gated on
    `includeProbes`, listing-only, capped counts.

#### 8. `app/Sources/JamfReports/Services/ConfigDoctorService.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `run` adds the new rows; `csvInboxRows` takes the storage verdict and says
    the files are inventory exports (warn on shared storage); `evaluateWorkspaceContinuity` adds the
    pre-2.11 CLI domain's `workspacesRootPath` as a candidate root (R13).

#### 9. Tests

*   `app/Tests/JamfReportsTests/ConfigDoctorLegacyResidueTests.swift` (Create): each row on local
    and shared; rows absent without `includeProbes`; the plist row lists a reserved label and never
    `.tick`.
*   `app/Tests/JamfReportsTests/ConfigDoctorServiceTests.swift` (Modify): `csvInboxRows` wording and
    severity on shared storage; the continuity family finds a workspace under the old CLI domain's
    root and stays silent when it holds less history.

### PR 3: R10 and R11

#### 10. `app/Sources/JamfReports/Services/LegacyResidueCleanup.swift` (Create)

*   **Type / Scope**: Service, per-Mac passes, `Dependencies` seam.
*   **Proposed Changes**: `static func sweepPerMac(deps:)` with the R10 step (section 1: redact on the
    current and default roots, move on a local root, suffix on a name collision), logging through
    `LegacyResidueLog`. PR 5 adds R6, PR 4 adds the retire.

#### 11. `app/Sources/JamfReports/Services/WorkspaceMigration.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: chmod each workspace folder itself to 0700 and sweep the four allow-listed
    `_` folders through `WorkspacePermissionHardener`; count chmod failures apart so they do not hold
    back the sentinel. `runIfNeededAtMostDaily(day:)` for the tick, with the attempted-on file from
    section 1.

#### 12. `app/Sources/JamfReports/App/ContentView.swift` and `app/Sources/JamfReports/App/Tick.swift` (Modify)

*   **Type / Scope**: App entry points.
*   **Proposed Changes**: GUI launch calls `sweepPerMac` on a detached task beside
    `WorkspaceMigration.runIfNeeded`; the tick calls `runIfNeededAtMostDaily` and `sweepPerMac`
    after `runDue`, under the lock it holds, through `TickEnvironment` closures.

#### 13. Tests

*   `app/Tests/JamfReportsTests/LegacyResidueCleanupTests.swift` (Create): R10 redacts on a shared
    root and moves nothing; on a local root moves, removes a source whose bytes are already at the
    destination, moves a differing one under a suffixed name, removes the folder only when empty.
*   `app/Tests/JamfReportsTests/WorkspaceMigrationTests.swift` (Modify): workspace folder 0700, the
    four `_` folders swept, an operator `_notes` folder untouched, an EPERM still stamps the
    sentinel, a second tick call on the same day does nothing.

### PR 4: R5 retire, L50, L51

#### 14. `app/Sources/JamfReports/Services/LaunchAgentService.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `archiveAndRemove` takes `bootout` and `loadedState` closures (defaults:
    the real `launchctl` calls with a bounded timeout) and removes a plist only when bootout
    succeeded or the label is not loaded (codes from PR 0); otherwise keeps it and reports it in
    `rejected`. `archivePlist` writes through `AtomicInstall`, folder 0700, file 0600, refusing
    links.

#### 15. `app/Sources/JamfReports/Services/LegacyResidueCleanup.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `static func retireAfterSuccess(label:deps:)` with the conditions in
    section 1 (reserved labels included, `includingManaged: true`; executable compared after
    resolving symlinks), then `archiveAndRemove`, then one log line naming any `--notify` label; a
    kept plist logs through `appendOncePerDay`.

#### 16. `app/Sources/JamfReports/App/Tick.swift` (Modify)

*   **Type / Scope**: Tick loop.
*   **Proposed Changes**: `TickLoop.runDue` takes `retireLegacyPlist: (String) async -> Void`
    (default no-op), called in the loop after the success branch's save and before
    `print(tickResultLine(...))`, when the merged `outcome` `succeeded`, the label's split day is not
    open, the run was not refused, and `holdsLock()` is still true. `TickEnvironment` supplies the
    real closure.

#### 17. `app/Sources/JamfReports/Services/WorkspaceStore+Automation.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `applyAutomationPolicy` runs `importLegacySchedulesIfNeeded` on a detached
    task and awaits it before computing `wantsTicker` (L50). The import's managed-label removal logs
    through `LegacyResidueLog` with counts (L51).

#### 18. `app/Sources/JamfReports/Views/AutomationView.swift` (Modify)

*   **Type / Scope**: SwiftUI.
*   **Proposed Changes**: `refreshConsolidationCandidates`' file reads move to a detached task
    (L50). The card's Retire runs `archiveAndRemove` inside `CLIBridge.holdingTickLock`, refused with
    the usual toast while `collectRefusal()` answers. The card stays in this view only.

#### 19. Tests

*   `app/Tests/JamfReportsTests/TickLoopTests.swift` (Modify): the R5 rows of the case matrix
    (R1-R11) that `runDue` decides.
*   `app/Tests/JamfReportsTests/LegacyResidueCleanupTests.swift` (Modify): the remaining R5 rows:
    reserved label retired, Python-era plist and an executable at another path left, disabled record
    left, bootout timeout keeps the plist and logs once a day, a plist laid down again is retired
    again at the next success.
*   `app/Tests/JamfReportsTests/LaunchAgentServiceTests.swift` (Modify): the removal rule through the
    new closures; archive modes; link refused; the existing archive test updated for 0600.
*   `app/Tests/JamfReportsTests/ApplyAutomationPolicyImportTests.swift` (Create, beside
    `OnboardingAutomationChoiceTests.swift`, which already drives `applyAutomationPolicy`): a first
    launch with only legacy plists keeps the background item registered.

### PR 5: R6

#### 20. `app/Sources/JamfReports/Services/LegacyResidueCleanup.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: the R6 step in `sweepPerMac`: plist file check first, then launchd's state,
    then the output paths from a raw property-list read of every remaining plist; a folder already
    gone is done; a failed move logs through `appendOncePerDay`.

#### 21. Tests

*   `app/Tests/JamfReportsTests/LegacyResidueCleanupTests.swift` (Modify): case matrix rows F1-F7.

### PR 6: R8 and R9 (irreversible; can be held with PRs 7-8)

#### 22. `app/Sources/JamfReports/Engine/ReportEngine+CredentialScrub.swift` (Create)

*   **Type / Scope**: Engine.
*   **Proposed Changes**: `static func scrubCredentials(workspace:dataDir:now:onLine:)`: the `.bak`
    scrub and the run-log redaction from section 2, every file each day the marker allows, keeping
    each file's mode and modification date, skipping held logs and logs a remaining plist names;
    one run-log line.

#### 23. `app/Sources/JamfReports/Services/CollectRouter.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: the trailing-step restructuring from section 3 ("Where the workspace passes
    run"): after the gate block closes without throwing and the lock claim did not report
    `.writeFailed`, call `scrubCredentials` for every product, then (Jamf School only) the existing
    School scan code. List every caller of `CollectRouter.run` and confirm each holds the tick lock
    or reports `.writeFailed`.

#### 24. Tests

*   `app/Tests/JamfReportsTests/Engine/CredentialScrubTests.swift` (Create): case matrix rows
    C1-C9, plus webhook URL scrubbed, `config.yaml` untouched, link skipped.
*   `app/Tests/JamfReportsTests/CollectRouterTests.swift` (Modify): the trailing step runs once for
    Jamf Pro, Jamf School and Protect-only runs, before the School scan, not after a gate stop or a
    thrown block, not when the claim reported `.writeFailed`.

### PR 7: R1 and R15 on local storage (irreversible; can be held with PR 8)

#### 25. `app/Sources/JamfReports/Engine/ReportEngine+AccountNameReducers.swift` (Create)

*   **Type / Scope**: Engine, pure functions.
*   **Proposed Changes**: `static func accountNameReducer(forKind: String) ->
    (reduce: (Data) -> Data?, prefilter: (Data) -> Bool)?`, the table in section 3 with
    `sortedKeys: true` bound in; nil for every other kind. The device cache uses
    `reducingDeviceDetail(_:mobile:keepAccountNames: false, sortedKeys: true)` with an always-true
    pre-filter.

#### 26. `app/Sources/JamfReports/Engine/ReportEngine.swift` (Modify)

*   **Type / Scope**: Engine.
*   **Proposed Changes**: add `sortedKeys: Bool = false` to `droppingAccountNames(_:table:)`,
    `reducingComputers`, `keepingEnrollmentIdentity` and `reducingDeviceDetail(_:mobile:keepAccountNames:)`
    (its final write at `:5331` included). `saveCollectedPayload` is unchanged, so collect output is
    unchanged.

#### 27. `app/Sources/JamfReports/Engine/AccountNameReduceGate.swift` (Create)

*   **Type / Scope**: Engine, pure plus probes.
*   **Proposed Changes**: `static func storage(workspace: WorkspaceID, folders: [URL]) -> local |
    shared(reason)`, the strict rule in section 3, each folder judged after
    `resolvingSymlinksInPath()`, built on `CloudStorage.sharedStorage` and W7's D2 reader for
    `shared_workspace.enabled`; used only by the automatic mode.

#### 28. `app/Sources/JamfReports/Engine/ConfigDecoder.swift` (Modify, `ConfigLoader`)

*   **Type / Scope**: Engine.
*   **Proposed Changes**: beside `rawValue`, `keepAccountNamesSetting(text:) -> absent | false |
    keep | notBoolean`: the raw value read from the parse; `notBoolean` also when the parse produced
    any `ParseNote`, or the text contains `keep_account_names` and the parsed value is absent.

#### 29. `app/Sources/JamfReports/Engine/ReportEngine+AccountNameReduce.swift` (Create)

*   **Type / Scope**: Engine.
*   **Proposed Changes**: `static func reduceAccountNames(workspace:mode:budget:shouldStop:progress:onLine:)`,
    `mode` `automatic` (refuses unless `AccountNameReduceGate` is local) or `operator`; both refuse
    unless `keepAccountNamesSetting` is `absent` or `false`. `shouldStop` is checked before each file
    (the automatic caller passes `passShouldStop` with `runStop` and the cap; the operator caller
    passes Stop and the lock check); `progress` reports counts. Plans files not on the checked list
    or changed, newest first; walks with `SnapshotRewriteWalk` and the table; writes the checked list
    after each folder and on stop, the result record with `startedAt` at the start and the rest at
    the end, one run-log line.

#### 30. `app/Sources/JamfReports/Services/CollectRouter.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: in the trailing step, right after `scrubCredentials`, call
    `reduceAccountNames(mode: .automatic, ...)`.

#### 31. `app/Sources/JamfReports/Services/ConfigDoctorService+Products.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `accountNameRows` reads the result record, the host records (lenient
    reader, `JamfCLIInstaller.compareVersions`), the keep setting and `CloudStorage.isSharedStorage`
    on the data folder (its existing input), and gives the states in section 3, keeping the shipped
    "true but not confirmed on this Mac" state. PR 7's text names no action: "the next collect
    continues it" on local storage, "will be offered" on shared storage. The "only through
    retention" sentence goes.

#### 32. Tests

*   `app/Tests/JamfReportsTests/Engine/AccountNameReducerTableTests.swift` (Create): parity with
    `saveCollectedPayload`'s chain at `keepAccountNames: false`; reducing a reduced file gives the
    same bytes; a committed fixture of each reducer's sorted output matches a fresh run; a file with
    nothing to remove comes back unchanged; per kind, a file holding only allow-list residue (only
    `purchasing` on `computers` and mobile, only non-identity enrollment keys, a flat contact row in
    the cache) passes the pre-filter and is reduced.
*   `app/Tests/JamfReportsTests/Engine/AccountNameReduceGateTests.swift` (Create): case matrix rows
    A5-A8.
*   `app/Tests/JamfReportsTests/Engine/KeepAccountNamesSettingTests.swift` (Create): rows A1-A4 at
    the reader: absent, `false`, `"false"`, `true`, `"true"`, `yes`, `1`, a list, a typed key in a
    skipped line, a second `jamf_cli:` block.
*   `app/Tests/JamfReportsTests/Engine/AccountNameReduceTests.swift` (Create): rows A1-A4, A18-A26.
*   `app/Tests/JamfReportsTests/AccountNamesCollectTests.swift` (Modify): collect output unchanged.
*   `app/Tests/JamfReportsTests/ConfigDoctorServiceTests.swift` (Modify): each `accountNameRows`
    state, A14-A17 included.

### PR 8: the shared R1 action (irreversible)

#### 33. `app/Sources/JamfReports/Services/ConfigDoctorService.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `DoctorAction.reduceAccountNames(profile: String)`; `accountNameRows`'
    text gains the action.

#### 34. `app/Sources/JamfReports/Services/CLIBridge+TickLock.swift` (Modify)

*   **Type / Scope**: Service.
*   **Proposed Changes**: `HoldPurpose.reduce` with its `label`, a `runningHoldRefusal` case and a new
    `CLIBridgeError` case that `isCollectRefusal` covers; a way for the holder to ask whether its
    hold still holds the lock.

#### 35. `app/Sources/JamfReports/Services/WorkspaceStore.swift` and `app/Sources/JamfReports/Views/AuditView.swift` (Modify)

*   **Type / Scope**: Service and SwiftUI.
*   **Proposed Changes**: the action handler beside `confirmSharedConfig`: a confirmation sheet,
    then `CLIBridge.holdingTickLock(purpose: .reduce)`, then
    `SharedWorkspace.acquire(profile:operation: "reduce-account-names", ttl:)` with the merge's
    `claimTTL`, renewed every `claimRenewal` from `progress`, then
    `reduceAccountNames(mode: .operator, ...)` with a progress line and a Stop button in the Doctor
    row, stopping when the hold no longer holds the lock; release both and reload the Doctor.
    Disabled in demo mode. DRAFT for visual verification.

#### 36. Tests

*   `app/Tests/JamfReportsTests/Engine/AccountNameReduceTests.swift` (Modify): rows A9-A13.

### Documentation (in the PR that changes the behaviour)

*   `CHANGELOG.md`: one `Unreleased` bullet per PR, plain words; PRs 7 and 8 say "account names and
    purchasing details", that earlier values are not in Jamf, and that provider history is not
    reached; PR 6 says which copies are scrubbed.
*   `CLAUDE.md`: a "Legacy residue (2.13)" paragraph naming the passes, their hosts, gates, checked
    list, record and log; the `accountNameRows`, `archiveAndRemove` and `CollectRouter` trailing-step
    notes updated.
*   `docs/wiki/05-Scheduling-and-Automation.md`: the retire and the plist row.
*   `docs/wiki/09-Diagnostics-and-Troubleshooting.md`: `legacy-cleanup.log`.
*   `docs/wiki/10-Security-and-Operational-Considerations.md`: the account-name pass, the shared
    action, what it does not reach.
*   `docs/wiki/01-Installation.md`: R16, delete old app copies; R12 and R14 need nothing.

### Verification Plan

*   **Compilation/Build**: `cd app && swift build --build-tests`, and `vm-test` (the repo skill that
    builds and tests a ref inside a Tart VM) on the macOS 15 / Xcode 16.4 VM for every PR, the Swift 6.1
    floor CI builds with.
*   **Unit Tests**: filtered `swift test` per PR; `tip-test` (the repo skill that runs the full suite
    on a ref from a detached worktree) on each PR's tip.
*   **Static Analysis & Linting**: `class-sweep` (the repo skill that lists every sibling site of a
    seam) for each PR's seam (`SnapshotRewriteWalk`, `archiveAndRemove`, the reducer table,
    `AccountNameReduceGate`) before the edit and before the PR, grep in the PR body;
    `xcrun swift-format lint` on touched files as a hint.
*   **Test Coverage Requirement**: every row of the case matrix below and of the fix plan's W9
    matrix has a test that fails without the change; each guard gets a mutation check.
*   **E2E/Integration**: the before-and-after manifest test (Goals, success paragraph) on a test tree
    built from a 2.7 layout, also checking that every rewritten file kept its modification date;
    one Tart VM run of an installed build over a 2.7 install with imported plists. Reviews:
    `reviewer` (Sonnet) per PR, `security-reviewer` (Opus) for PRs 3 to 8.

### Case matrix

From the Fable plan review of this spec. Each row is a test.

**Account-name pass**

| # | Keep value (raw) | Storage | Mode | Claim | State before | Expected |
|---|---|---|---|---|---|---|
| A1 | absent / `false` / `"false"` | local, all folders | automatic | n/a | never run | reduces newest first; record complete; row silent |
| A2 | `true` / `"true"` / `yes` / `1` / list | any | either | any | any | no byte changed; row suggest |
| A3 | typed but skipped by the reader, or parse notes present | local | automatic | n/a | any | no byte changed; row says the pass is off |
| A4 | config undecodable or missing | any | either | any | any | no byte changed; no checked list written |
| A5 | absent | workspace local, `data_dir` under a provider | automatic | n/a | any | refused |
| A6 | absent | workspace or `data_dir` symlinked into a marker or File Provider folder | automatic | n/a | any | refused |
| A7 | absent | local path, pin file exists, or `enabled: true`, or locality unreadable | automatic | n/a | any | refused |
| A8 | absent | provider path, peer wrote `enabled: false` | automatic | n/a | any | refused |
| A9 | absent | shared | operator | free | none | reduces; record complete with `startedAt`; row shows counts |
| A10 | absent | shared | operator | peer live | any | stands down; record and checked list unchanged |
| A11 | absent | shared | operator | peer expired | any | takes over; runs |
| A12 | absent | shared | operator | free | hold given up at 6 h | stops; incomplete; row stays |
| A13 | absent | shared | operator | free | evicted placeholder present | not downloaded; incomplete; counted |
| A14 | absent | shared | n/a | n/a | complete; 2.11 host collected after `startedAt` | row returns, names the Mac |
| A15 | absent | shared | n/a | n/a | complete; host file without `appVersion` | row returns |
| A16 | absent | shared | n/a | n/a | complete; only 2.12+ hosts since | silent |
| A17 | `true` in file, unconfirmed on this Mac | shared | n/a | n/a | any | row says names are still removed from new snapshots; pass off |
| A18 | `true` then `false` | local | automatic | n/a | no checked list | kept files reduced |
| A19 | absent | local | automatic | n/a | budget stop mid-folder | finished files on the checked list; incomplete; next collect resumes; no stopped-early marker, no split day |
| A20 | absent | local | automatic | n/a | crash between stamp and write | next pass writes the same bytes; manifest verifies |
| A21 | absent | local | automatic | n/a | a file fails to write or returns EACCES | not on checked list; incomplete; row shows count |
| A22 | absent | local | automatic | n/a | link, hard link, oversize, not JSON | counted; complete |
| A23 | absent | local | automatic | n/a | enrollment file with only non-identity keys; computers file with only `purchasing` residue | reduced |
| A24 | absent | local | automatic | n/a | 2.12-written file | byte-identical, date unchanged |
| A25 | absent | local | automatic | n/a | lock not actually held (`.writeFailed`) | pass skipped |
| A26 | absent | local | automatic | n/a | Protect-only run; School run; gate stop | runs; runs before the School scan; does not run |

**R5 retire**

| # | Outcome and reason | Label and plist | Bootout answer | Expected |
|---|---|---|---|---|
| R1 | succeeded, fire or catch-up | imported, this app's binary | ok or not loaded | archived 0600, removed, one log line |
| R2 | succeeded, Run now | same | ok | retired |
| R3 | exit 0, open split day | same | n/a | not retired |
| R4 | multi-profile retry, a stored outcome incomplete | same | n/a | not retired |
| R5 | incomplete or failed | same | n/a | not retired |
| R6 | succeeded | same | timeout or other error | plist kept; logged once a day; row shows it |
| R7 | succeeded | reserved managed label | ok | retired |
| R8 | succeeded | `.tick`; Python-era; binary at another path; record disabled | n/a | never retired; row except `.tick` |
| R9 | succeeded, lock given up during run | any | n/a | not retired |
| R10 | succeeded | plist laid down again later | ok | retired again at the next success |
| R11 | succeeded | removal fails after bootout | ok | kept; one log line a day; retried next success |

**R6 per folder**

| # | Case | Expected |
|---|---|---|
| F1 | `<label>.plist` exists | skipped with no launchctl call |
| F2 | no plist, label still loaded | kept |
| F3 | no plist, not loaded, another plist (Python-era included) writes inside | kept |
| F4 | no plist, not loaded, corrupt plist elsewhere | trashed |
| F5 | tick and GUI sweep race | one trashes; the other finds nothing and logs nothing |
| F6 | Trash move fails | folder kept; one log line a day |
| F7 | `diagnostics/`, `crash_*.log`, `legacy-cleanup.log`, a link | untouched |

**Credential pass**

| # | Case | Expected |
|---|---|---|
| C1 | no marker | every file checked; marker written |
| C2 | run's own log held | skipped; marker still advances |
| C3 | a log a remaining plist names | skipped; marker still advances |
| C4 | future or peer-written marker | at most one day skipped; the full check runs the next day |
| C5 | peer file stamped before the last run arrives late | scrubbed on the next day's check |
| C6 | old log rewritten | modification date kept; prune removes it before newer logs |
| C7 | rerun | no byte changes |
| C8 | gate stop or thrown block | not run |
| C9 | log over `BoundedFile.documentLimit` | skipped and counted |

--------------------------------------------------------------------------------

*Drafted with EGM*
