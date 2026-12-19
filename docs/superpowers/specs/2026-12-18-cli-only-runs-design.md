# CLI-only and unattended runs: run-outcome contract and the gaps around it (3.0 mini-spec)

**Epic / issue:** none yet. File one before the first step lands and reference it in every commit.
**Status:** Draft 2026-12-18, revised after the plan review and the security review (see "Review
resolution" at the end). Five owner questions, each with a recommendation; the rest of the
document is written to those recommendations.
**Tree:** the review read code at `80608c0b`. This spec was checked against `a638923f`, the tip of
`development` after the unmanaged-exclusion merge (issue 565), and **every line number below is at
`a638923f`**. Of the files cited, `Engine/ReportEngine.swift`, `Engine/ConfigDecoder.swift`,
`Services/ScheduledRunSignals.swift` and `Views/AuditView.swift` differ between the two commits
(proven: `git diff --name-only 80608c0b a638923f -- app/Sources/JamfReports`, filtered to the
cited files); their lines are at `a638923f`.
**Paths:** under `app/Sources/JamfReports/` unless written from the repo root.
**Evidence:** the CLI-only review of 2026-12-18. That is a capability matrix, three code readers
with a critic, and a run on two macOS Sequoia 15.7.7 test Macs:
- Mac A had its Background Task Management database moved aside and was rebooted before the run.
- Mac B was a clean clone.

The run installed a pkg built from `80608c0b` itself (the build number was set by hand, so it is
not the commit count; the matrix's version-skew note is withdrawn).

**Marks:**
- **proven:** a command was run for this spec and its output read (greps and counts).
- **read-code:** the code was read at `a638923f`, not run.
- **read-reviewer:** a reviewer read it; not reopened for this spec.
- **read-log:** shown in the review's run log. Its exit codes were captured with zsh's
  `${pipestatus[1]}`, so they are the binary's own exit status. Not rerun.
- **open:** not checked.

## Overview

The app has five headless entries:
- the included CLI commands
- `schedules run`
- `--scheduled-run`, for an external scheduler
- `--tick`, the bundled background item
- `--tick --now <label>`, which `schedules run` and the GUI's Run now spawn

Each entry decides for itself what "it worked" means. It then reports that decision in three
places that can disagree: the process exit code, the `<label>_status.json` record (`success`,
`exit_code`) and the log tail that Run History reads.

The review found the three disagreeing in four ways:
- A scheduled collect in which 11 of 11 sources failed recorded `success: true`.
- `schedules run` exits 0 on a failed run.
- `generate` exits 1 while its record says exit 0.
- CLI `collect` exits 0 on a partial run.

A Jamf policy or a wrapper script that runs the CLI cannot tell ok, partial, failed and skipped
apart.

This spec gives every entry one outcome value. The value is decided once, where the record is
finished, carried to the process boundary on the value the tick already passes around, written to
the record and mapped to one documented exit code. That is gap 1, the centre of the spec. The
other ten MUST-FIX and SHOULD-FIX gaps from the matrix are smaller:
- 2: first registration
- 3: root
- 4: no login session
- 5: workspace creation
- 6: config loaded with `try?`
- 7: shared-config confirm
- 8: run signals
- 9: argv routing
- 10: managed automation key
- 11: heartbeat

## Premises checked

| # | Premise | Mark | How |
|---|---|---|---|
| P1 | `--tick` exits 0 unless a tick-state stamp cannot be written (1) or the lock is held (75). Per-schedule outcomes never reach its exit code. | read-code | `App/Tick.swift:72-74` doc, `:101`, `:449` (`return failed ? 1 : 0`, where `failed` is set only on a stamp-save failure) |
| P2 | `schedules run` returns the `--tick --now` child's code, so it exits 0 on a failed run. When the lock is held it prints "queued" and exits 0. On any other non-zero code it prints `error: schedule exited N` and exits N. | read-code, read-log | `CLI/ScheduleCommands.swift:190-199`. Log: a backup run that failed with jamf-cli exit 2, and a run whose config did not decode, both printed `tick: … exit N (failed)` and `exit=0`. |
| P3 | The snapshot-only scheduled path always finishes the record at exit 0 and returns 0, including when no source landed. | read-code, read-log | `App/HeadlessRun.swift:596-638` (`recorder?.finish(exitCode: 0)` at `:634`, `return 0` at `:638`). Log: 11 of 11 sources plus patch-release-dates failed with exit 2, then `[partial] summary not written: no source landed this run`, then `[ok] scheduled snapshot complete`, and the record read `"exit_code":0,"success":true`. |
| P4 | That run did not throw `collectDead`, because `isCollectDead` leaves exit 2 out of its failure evidence on purpose, for a too-new command on an old binary. A real 401 (exit 3) throws `authExpired`, and a real outage (exit 1 everywhere) throws `collectDead`. Both of those already exit 1. | read-code | `Engine/ReportEngine.swift:2302` and the doc comment above it. The test run's exit 2 came from jamf-cli with no config file at all ("authentication required"), not from a 401. |
| P5 | `CollectHonestyWatcher` already recognises the "no source landed" summary line, but only to keep it from counting as an unexplained partial. It sets no flag of its own. | read-code | `Services/ScheduledRunSignals.swift:676-690` (match at `:682`). `ReportEngine.noSourceLandedReason` is at `Engine/ReportEngine.swift:813`; its one emitter is the Jamf Pro collect at `:2993-2996`. |
| P6 | CLI `collect` closes its record at exit 0 even when the run was partial, and exits 0. | read-code | `CLI/ReportCommands.swift:169-170`; `Services/ScheduledRunSignals.swift:907-934` (`finish(exitCode: 0, …)` at `:932`) |
| P7 | `generate` exits 1 when any sheet failed to write, while `finishSuccess` records exit 0 plus a `[partial]` marker. | read-code | `CLI/ReportCommands.swift:37-40` (`CLIRun.fail(…, code: 1)`), `:105`, `:107` |
| P8 | `--scheduled-run` exits as follows. | read-code | `App/HeadlessRun.swift:340-357`, `:401-413`, `:468-470`, `:521`, `:645-646`, `:670-673`, `:746-751`, `:752-766`, `:834-836` |
| | • 0 for a product refusal (`[skip]`), a School backup skip, a stand-down, `continuesLater` and a generate with sheet failures | | |
| | • 1 for a config that does not decode, a jamf-cli version below the floor, or a throw | | |
| | • jamf-cli's own code for a backup | | |
| | • 75 when the lock is held | | |
| P9 | The tick runs schedules in process (`runSchedule`), so `ScheduleRunOutcome.exitCode` is an internal value. `succeeded` and `endsRetries` read it, and through them the retry verdict, `noteSucceeded` and legacy-plist retirement. Changing what the run body returns would change retries. `scheduledRun` sees only `outcome.exitCode` (`App/HeadlessRun.swift:827-831`). | read-code | `Services/TickScheduler.swift:282-369`; `App/Tick.swift:395-449` |
| P10 | `noteSucceeded` runs on `endsRetries` (exit 0 with nothing a retry could fetch). A refusal, a stand-down and the exit-2 run in P3 all stamp `lastSucceeded`. | read-code | `Services/TickScheduler.swift:97-101`; `App/Tick.swift:411-412` |
| P11 | `lastSucceeded` has two readers: `retryIsDue`, which needs "retries ended", and `BackupMaintenance.thisMacRanABackupSchedule`, which reads it as "a backup succeeded here". The second is also gated on a `scheduled-*` folder carrying this Mac's host stamp and a Jamf Pro part, so a skip alone does not make it true. | read-code (first reader); the second carried from the draft, not reopened (open) | `Services/TickScheduler.swift:601-623`; `Services/BackupMaintenance.swift:261-296` |
| P12 | The record writer has one shape: `finish(exitCode:sheetFailures:artifacts:refused:)` writes `success: exitCode == 0`, `exit_code`, `sheet_failures`, and `refused: true` only when refused. `refused` also writes `refusedLine` ("run refused by the product guard; nothing ran") into the log before the footer. | read-code | `Services/ScheduledRunRecorder.swift:35`, `:174-186`, `:217-230` |
| P13 | The record and log readers: | read-code | `Services/LaunchAgentService.swift:896-935`, `:996-1017`; `Services/RunHistoryService.swift:55-66` |
| | • `LaunchAgentService.lastStatus` maps refused to warn, `success` plus sheet failures or `[partial]` to partial, and otherwise `success ? ok : fail`. An absent `refused` key reads as false. | | |
| | • `RunHistoryService` maps exit 0 plus the refused line to warn, exit 0 plus `[partial]` to partial, and otherwise ok or fail. | | |
| | Both would turn a partial run with a non-zero exit code into FAIL. | | |
| P14 | The GUI's Run now waits on `spawnNow` and shows `exit N`, or "queued" for 75. The health-row Run now does not wait and treats 0 and 75 as accepted. | read-code | `Views/SchedulesView.swift:630-640`; `Services/WorkspaceStore+Automation.swift:1009-1013` |
| P15 | jamf-cli's exit 7 means "partial failure", and `backup` already passes it through. The scheduled backup records it as a failure on purpose: "an incomplete backup is not a restore point, and the row should stay red", and posts the failure card. | read-code | `Services/CLIBridge.swift:847`; `CLI/UtilityCommands.swift:42-46`; `App/HeadlessRun.swift:485-492`, `:500-518` |
| P16 | A backup that times out passes the local sentinel -2 to `exit()`, which the shell sees as 254, not a jamf-cli code. | read-code (254 is POSIX truncation, not run) | `Services/CLIBridge.swift:853`; `CLI/UtilityCommands.swift:44-46` |
| P17 | Wiki 07 documents the current exit codes, the `collect && generate` gate pattern and the 0 for "queued". It says every command bootstraps the background item, "`--version` included". | read-code | `docs/wiki/07-Command-Line.md:274-292`, `:194-199` |
| P18 | Bootstrap: `bootstrapTickerHeadless` returns silently on `.requiresApproval`, calls `register()` otherwise and prints only when it throws. It never reads `status` after registering. `schedules add` prints `saved <label>`. `runIncludedCLI` skips the bootstrap only when the first argument is `verify`, `help`, `--help` or `-h`, so `--version`, a mistyped word and `schedules --help` all bootstrap. | read-code | `Services/WorkspaceStore+Automation.swift:308-327`; `CLI/ScheduleCommands.swift:160-161`; `App/HeadlessRun.swift:1137-1145` |
| P19 | First registration fails on macOS 15.7.7, on both test Macs: | read-log | the run log for each Mac's first registration and reboot |
| | • BTM records the item as enabled, then logs `effectiveDisposition … fullPath is nil`. | | |
| | • launchd reports `The specified path is not a bundle: Contents/MacOS/JamfReports`, last exit 78 (EX_CONFIG), "spawn failed". | | |
| | • `schedules add` has already printed `saved` and exited 0. | | |
| | • After a reboot with auto-login, the agent ran on its own (last exit 0) on both Macs. | | |
| P20 | `TickState.lastTick` is stamped on every tick, `--tick --now` included, so a `schedules run` refreshes it and hides an agent that never woke. | read-code | `App/Tick.swift:141`; the `--now` check guards only the heartbeat and cleanup (`:191`, `:199`) |
| P21 | No entry checks the effective uid. | proven (grep), read-log | `rg -n 'geteuid\|getuid\(' app/Sources` finds only `WorkspaceRootStore.swift:239` (an ownership check) and `LaunchAgentService.swift:1193` (a launchctl domain). |
| | Under `sudo -i` with `HOME=/var/root`: | | |
| | • `generate` failed with "config.yaml not found at /var/root/…". | | |
| | • `scaffold` refused the sensitive path. | | |
| | • `schedules add` saved a schedule and registered under root. | | |
| | • `diagnostic-bundle` with `HOME` kept wrote under `/var/root/Library/Logs`. | | |
| | • `sudo -n` kept the caller's `HOME`. | | |
| P22 | The matrix's "`[error] config.yaml not found` beside `exit=0`" is not a finding. That line ran `… \| head -4; echo exit=$?` in bash, so it is `head`'s status. Dropped. | read-log | the run script for that step |
| P23 | With nobody logged in, nothing ran. The test Mac was rebooted with auto-login off and its disk was read from the host after 10 minutes: no new run logs, `lastTick` unchanged, and the probe schedule had not fired. | read-log | no-login test section |
| P24 | `scaffold` creates the workspace folder with default permissions (0755 on the test Mac), writes no Spotlight marker and does not go through `ReportEngine.initializeWorkspace`. `initializeWorkspace` creates six folders at 0700 and drops the never-index marker on a new folder. It has no case-variant check; `ensureWorkspace` does (`Services/CLIBridge.swift:2788`), and `scaffold` checks only `isValid`. | read-code, read-log | `CLI/UtilityCommands.swift:65-75`; `Engine/ReportEngine.swift:5308`. Log: `drwxr-xr-x` on the root and workspace folders after `scaffold`. |
| P25 | CLI `collect` calls `CollectRouter.run` directly. It skips `CLIBridge.collectHoldingTickLock`'s `authGuard`, `ensureWorkspace` (the path to `initializeWorkspace`) and `tightenOnSuccess`. It reads its routing config (`:133`) before anything could create the workspace. `ensureWorkspace` runs jamf-cli `config list` to learn a new profile's kind. | read-code | `CLI/ReportCommands.swift:131-168` versus `Services/CLIBridge.swift:731-770`, `:2779-2815` |
| P26 | `collectRoutingConfig` reads config.yaml with `try?`, so a file that does not decode routes as Jamf Pro. It has five callers: CLI `collect`, `backup`'s product refusal, `schedules add`'s refusal, `CollectRouter.scheduleRunRefusal` and `ProfileAuthMethod`. `CLIBridge.collect` has its own copy of the fallback, which logs a warning. `CLIBridge.auditPlatformChecks` reads config with `try?` for the Platform route. | proven (grep), read-code | `rg -n 'collectRoutingConfig' app/Sources`: `CLI/ReportCommands.swift:8`, `:133`; `CLI/UtilityCommands.swift:13`; `CLI/ScheduleCommands.swift:125`; `Services/CollectRouter.swift:805`; `Services/ProfileAuthMethod.swift:170`. Copies: `Services/CLIBridge.swift:748-757`, `:1864` |
| P27 | The scheduled path fails a run whose config.yaml does not decode, in every mode except jamf-cli-only and backup, with a redacted message and a failure card that uses `fallbackNotify` read from the raw file. | read-code | `App/HeadlessRun.swift:315`, `:398-413` |
| P28 | `CLIRunSignals.Kind` has two cases, collect and generate. `cliLabel`, `mode(for:)`, `announcesSuccess` and `evaluatesAlerts` are `kind == .collect ? … : …`. `html` and `backup` open no record and post no card. `finishFailure` passes no `fallbackNotify`. | read-code | `Services/ScheduledRunSignals.swift:807`, `:822-850`, `:941-952`; `rg -n 'CLIRunSignals.begin' app/Sources` finds `CLI/ReportCommands.swift:64` and `:152` only |
| P29 | Only `--tick` ignores SIGPIPE. | proven (grep) | `App/HeadlessRun.swift:1177`; `rg -n SIGPIPE app/Sources` |
| P30 | The root command declares no `version:`, yet `--version` routes to the CLI, which fails with exit 64 after the bootstrap has run. | read-code, read-log | `CLI/JamfReportsCLI.swift:15-23`, `:35-37`; `App/HeadlessRun.swift:1142-1143`; log: "Error: Unknown option '--version'", exit 64 |
| P31 | Any first argument that starts with `-` and is not a known one opens the GUI. That includes `--scheduled-run` with no `--profile`, because `:1181` needs `profileArgument` and the call falls through. | read-code | `CLI/JamfReportsCLI.swift:43-45`; `App/HeadlessRun.swift:1181-1195` |
| P32 | `--scheduled-run` silently falls back to jamf-cli-only on an unknown `--mode` and silently drops an invalid `--label`. | read-code | `App/HeadlessRun.swift:776-781`, `:802-811` |
| P33 | Managed automation is the JSON string default `automationPolicy`. The repo's managed-preferences README lists it under "Not for management". Turning it on with a plain user-domain `defaults write` ran managed freshness, and the next wake posted an overdue card for a schedule that had never been due. | read-code, read-log | `Models/AutomationPolicy.swift:57`, `:136-139`; `application_management/README.md:61-67`; log: the managed automation step |
| P34 | The heartbeat fires only on a tick's own wake. `--scheduled-run` posts the overdue digest but no heartbeat. | read-code, read-log | `App/Tick.swift:187-193`; `App/HeadlessRun.swift:839` |
| P35 | The only caller of `SharedConfigPin.confirm(drifts:)` for a drift is the GUI's Config Doctor. CLI `scaffold` also confirms, through `confirmWrittenConfig`, but only the values it just wrote, so it is not a bypass. The first pin on a CLI-only Mac is taken by a headless run (`checkpoint`). | read-code | `Services/SharedConfigPin.swift:644-680`, `:1100`; `Views/AuditView.swift:445`; `CLI/UtilityCommands.swift:80`, `:90`; `CLI/JamfReportsCLI.swift:165` |
| P36 | "No source landed this run" prints whenever the Jamf Pro collect attempted something and nothing landed, whether or not other kinds were skipped as not due. A residue-only run (healthy kinds not due, a chronically failing kind attempted) prints it too. | read-code | `Engine/ReportEngine.swift:2993-2996`; the not-due reason is built at `Engine/ReportEngine+CollectPlan.swift:61` and printed as `[skip] <kind>: not due (…)` |
| P37 | Older footer readers tolerate a suffix after the duration. `RunHistoryService` matches `exit\s+(-?\d+)(?=\s+after\b)` and `(?<=after )\d+s`, and `LaunchAgentService` matches `exit\s+(-?\d+)`. Neither is anchored to the whole footer line. | read-code | `Services/RunHistoryService.swift:217-230`, `:245-251`; `Services/LaunchAgentService.swift:1142-1145` |
| P38 | The record writer has 18 call sites. | proven (grep) | `rg -nU 'finish\(\s*exitCode' app/Sources` (a single-line grep misses `HeadlessRun.swift:746` and the signals' `:932`) |
| | • `--scheduled-run`: 11 sites in `App/HeadlessRun.swift`, at `:349`, `:407`, `:427`, `:468`, `:508`, `:528`, `:634`, `:645`, `:670`, `:746` and `:757` | | |
| | • the GUI manual collect: `Services/WorkspaceStore+Refresh.swift:533`, `:540` | | |
| | • the existing-CLI setup collect: `Services/ExistingCLISetupFlow.swift:429`, `:433` | | |
| | • the tick's failure log: `App/Tick.swift:504` | | |
| | • the CLI signals: `Services/ScheduledRunSignals.swift:932` (`finishSuccess`), `:948` (`finishFailure`) | | |
| P39 | The School backup skip finishes its record with `finish(exitCode: 0)` and without `refused: true`, so Run History shows it as OK, not as the refused row. A refusal for another product passes `refused: true`. A stand-down passes neither and its `[partial]` stand-down line makes it PARTIAL. All three set `progress.refused`. | read-code | `App/HeadlessRun.swift:349-351`, `:468-469`, `:634-637`, `:661-672` |
| P40 | The scheduled backup path does not fail on a config that does not decode (P27). It reads the product from `EnvironmentProfiles.resolve(config: nil, …)`. Whether that resolves a School workspace correctly from the jamf-cli profile alone is open. | read-code, open | `App/HeadlessRun.swift:335`, `:444-456` |
| P41 | `--scheduled-run` drops unknown `--tiers` tokens and invalid `--exclude-profiles` names silently, the same class as P32. `CLIRun.parseTiers` does the same for `collect --tiers` and `schedules add --tiers`: unknown tokens are dropped, and when none parse it falls back to every tier. | read-code | `App/HeadlessRun.swift:786-797`; `Services/ProfileService.swift:429-431`; `CLI/JamfReportsCLI.swift:53-59` |
| P42 | Three CLI sites write to stderr with `FileHandle.standardError.write`, and `CLIRun.write` itself writes with `FileHandle.write`. Those raise an exception on EPIPE once SIGPIPE is ignored. | read-code; the EPIPE exception is documented Foundation behaviour, not run (open) | `CLI/UtilityCommands.swift:99`, `:266`; `CLI/JamfReportsCLI.swift:69-72`, `:112` |
| P43 | `ProfileOutcome` is `Codable` and stored per Mac in `tick-state.json`; `ScheduleRunOutcome.init(over:)` merges the stored ones with this run's. | read-code | `Services/TickScheduler.swift:130-160`, `:28`, `:349-360` |
| P44 | The School collect has no nothing-landed marker. When every School source fails with codes `isCollectDead` does not count (exit 2), it prints `[partial] N of N …` and goes on. A Protect-only collect with no report kind landed already throws `collectDead` (exit 1). A Security Cloud-only config is refused before any collect (`EnvironmentProfiles.refusal`), so it has no route (read in S7). | read-code | `Engine/ReportEngine.swift:4938-4960`, `:818-820`; `Services/CollectRouter.swift:585-598` |
| P45 | `CLIRun.fail` writes its message without `LogRedactor.redact`. The scheduled twin of a decode failure redacts (`App/HeadlessRun.swift:402-404`). Whether a YAML decode error quotes the offending line is open. | read-code, open | `CLI/JamfReportsCLI.swift:112-115`; `Engine/ConfigDecoder.swift:1516-1520` (read-reviewer) |
| P46 | No CLI command tightens workspace permissions. The scheduled path does after a run (`App/HeadlessRun.swift:583`, `:725`), and so does GUI generation. | proven (grep) | `rg -n 'WorkspacePermissionHardener' app/Sources/JamfReports/CLI` finds nothing; `Services/CLIBridge+Generation.swift:257` |
| P47 | jamf-cli inherits the parent's `HOME` (`Services/CLIBridge.swift:2750`). Under `sudo -u <user>` from a policy with `HOME=/var/root`, jamf-cli would look for its config under `/var/root`. | read-code, open (not run) | `Services/CLIBridge.swift:2745-2755` |

## Goals

- One outcome (ok, partial, failed, skipped) per run, decided in one function.
- The outcome is written to the record and the log footer, carried to the process boundary on
  `ScheduleRunOutcome`, and mapped to one exit code at every entry.
- The exit-code contract is written down in wiki 07 as a table, with a recipe for a wrapper and
  one for a Jamf policy.
- The CLI says when the background item is registered but has never woken.
- The CLI refuses to run as root and names the supported way.
- Every CLI command that changes a workspace creates it through the same seam, leaves it at 0700,
  and fails on a config.yaml that does not decode.

## Non-goals (flagged, not built)

- Root or LaunchDaemon support. The security model is user-agent-only.
- Runs with nobody logged in. These are documented (gap 4), not built.
- Headless PDF or inventory CSV, unregistering the item on remove, pruning diagnostic zips,
  tilde expansion of the root path, serializing two users on one root, and the pkg not installing
  the `jamf-reports` command link. These are the matrix's CONSIDER items, out of scope. Raw
  jamf-cli text such as "internal argument error" for a missing credential is also out of scope.
- `authGuard` for the CLI (its exit 3 without a throw). The engine's own 401 handling
  (`authExpired`, exit 1) already covers the CLI.
- `generate` on a workspace with no snapshots writes a workbook of skipped sheets and exits 0.
  A report of an empty workspace is a real artifact, so this stays ok.
- A scriptable shared-config confirm (gap 7). This spec decides it is not built; see D11.
- A new GUI string for a partial Run now. `SchedulesView` keeps showing `exit 7`.

## Decisions

### D1. Where the outcome is decided (gap 1)

Options:
- (a) Change what each run body returns.
- (b) Keep every internal value as it is, add one pure `RunOutcome.decide(…)`, call it once where
  the record is finished, and carry its result to the process boundary.

**Recommend (b).** P9 shows that the tick reads the body's exit code for retries, success stamps
and legacy-plist retirement. A partial run returning 7 internally would never end its retries.

`enum RunOutcome: String, Codable { case ok, partial, failed, skipped }` lives in
`Services/ScheduledRunRecorder.swift`, next to the record it describes. `decide(exitCode:
sheetFailures:incomplete:nothingLanded:skipped:)` takes the first rule that applies:
1. `skipped` gives **skipped**. This is `RunProgress.refused`, the broad flag the scheduled body
   already sets for a product refusal, a stand-down and a School backup skip (P39). It is not the
   recorder's narrow `refused:` parameter (D2). A CLI run has no `RunProgress`; its
   `finishSuccess` passes `honesty.stoodDown`. After a report rendered, both go through
   `CollectHonestyWatcher.reportOutcome(sheetFailures:)`, which passes `skipped` only when no
   sheet failed to write: a stand-down skips the collect, never sheets that failed.
2. A non-zero exit code gives **failed**. That includes a backup's jamf-cli 7 (P15, Q5).
3. `nothingLanded` gives **failed**. That is a collect in which no source landed (P3, P5) and no
   kind was skipped as not due (P36). A not-due skip of a kind that ran as the Jamf Pro login is
   recent proof that the server and the login work, so a residue-only run stays partial. A
   Platform kind that runs as a profile of its own proves only that profile: the engine's verdict
   leaves it out of `judgedNotDue` (`isCollectDead`'s veto), and the watcher does too.
4. `incomplete`, the honesty watcher's partial flag, or `sheetFailures > 0`, gives **partial**.
5. Anything else gives **ok**.

`nothingLanded` is a new flag on `CollectHonestyWatcher`. It is set from the line the watcher
already matches at `ScheduledRunSignals.swift:682`, and only for `noSourceLandedReason`, not for
`noJamfProSourceLandedReason`. When Platform kinds land, the run brought something back. That
gives partial. The watcher also reads the `[skip] <kind>: not due (` lines. A line for a Platform-only
kind sets `sawPlatformNotDue`, a Jamf Protect or Jamf Security Cloud kind (`ReportEngine.addOnKinds`:
each runs as a login of its own, and the engine's verdict never counts it) sets nothing, any
other kind sets `sawNotDue`, and the line
`[plan] Platform API kinds run as <profile>` (`ReportEngine.platformRunsAsPlanPrefix`) sets
`platformRunsApart`. `nothingLanded` holds only when `sawNotDue` is false and, unless the Platform
kinds run apart, `sawPlatformNotDue` is false too. The engine writes the plan line whenever a
Platform kind runs or is not due on a profile of its own; a log with no such line has no Platform
kind that could prove another login.

A Jamf School collect prints its not-due `[skip]` lines only when every source it plans to
attempt never landed (`vetoable` in `schoolCollect`), and `isCollectDead` reads the same value: a source
that landed before and now fails keeps the run failed, as a revoked key would, whatever its exit
code, instead of the other sources' recent landings rescuing it as partial. The skips stay in the
`[plan]` lines, which the watcher ignores.

School (P44): `schoolCollect` gains the same marker. After `reportUnlanded`, when the run attempted
at least one command and `schoolSaved` is empty, it prints `ReportEngine.summaryNotWrittenMarker`
plus `noSourceLandedReason`, through the existing constants. It duplicates nothing: with no
devices landed, `writeSchoolSummary` returns `.nothingToSummarize` without a line
(`Engine/ReportEngine+SchoolSummary.swift:72-73`). The line also sets the watcher's
`summaryFailed`, which suppresses the success card, as it does for Jamf Pro. This is one line in
`Engine/ReportEngine.swift`; `isCollectDead` and every verdict stay untouched, so the retry verdict
for an exit-2 run does not change (P4). Protect-only already fails with `collectDead`. The
Security Cloud-only route was read in S7: there is none. A `profiles:` block naming only
Security Cloud is refused by `EnvironmentProfiles.refusal` before any collect, so a scheduled run
is skipped (exit 0, a `refused` record, WARN row) and a direct command exits 1 with no record. It
needs no marker.

A run whose outcome is failed for nothing landed posts the failure card, through the existing
one-per-day `cardKey` throttle. Today it posts no card at all (P3).

**Carrier to the process boundary.** The body records the decided outcome in
`progress.outcome`, a new optional on `ReportEngine.RunProgress`
(`Engine/ReportEngine+CollectPlan.swift:246`), beside `ranToEnd` and `refused`, which it already
carries for the same reader. `runSchedule` copies it into:
- `ProfileOutcome.outcome`, an optional. `tick-state.json` written by an older build decodes it as
  nil, and nil reads as derived: non-zero exit code is failed, `incomplete` is partial, else ok
  (class 2: absent is never ok by default for a failure). Older builds ignore the new key.
- `ScheduleRunOutcome.outcome`. `init(over:)` merges worst-of: failed, then partial, then ok,
  then skipped.

A path that returns before any finish site (an invalid profile name, `App/HeadlessRun.swift:287`)
leaves `progress.outcome` nil, and the derived rule gives failed for its exit 1.

### D2. The record (gap 1)

Options:
- (a) Change what `success` and `exit_code` mean for every outcome.
- (b) Add `"outcome"` to `<label>_status.json` and an `outcome=<value>` token to the log footer,
  and leave `success` and `exit_code` as they are.
- (c) (b), and for **failed** also write the real code: `exit_code` is the process exit code (1,
  or a backup's jamf-cli code) and `success: false`. ok, partial and skipped keep `exit_code: 0,
  success: true`.

**Recommend (c).** That is Q4. Older builds on a shared workspace and users' own scripts read
`success`. Under (b) the headline finding (`success: true` on 11 of 11 failed) stays true for any
script that reads it. Under (c) old readers show the nothing-landed run as FAIL, which is right,
and partial still reads as PARTIAL through `sheet_failures` or the `[partial]` line. Wiki 07 tells
scripts to read `outcome`.

The table every other part of this spec agrees with:

| Outcome and cause | Value passed to the tick (P9) | Record `exit_code` / `success` / `refused` | Footer | Process exit | Row, old reader | Row, new reader | Card |
|---|---|---|---|---|---|---|---|
| ok | 0 | 0 / true / absent | `exit 0 … outcome=ok` | 0 | OK | OK | success, as today |
| partial: sources, sheets, Protect short | 0 | 0 / true / absent | `exit 0 … outcome=partial` | 7 | PARTIAL | PARTIAL | as today |
| failed: a throw, a decode error, a floor, a backup's jamf-cli code | the code, as today | the code / false / absent | `exit N … outcome=failed` | 1, or a backup's jamf-cli code (-2 gives 1) | FAIL | FAIL | failure, as today |
| failed: nothing landed (P3) | **0, unchanged** | **1 / false** / absent | `exit 1 … outcome=failed` | 1 | **FAIL** (today PARTIAL) | FAIL | **failure** (today none) |
| skipped: product refusal (`:349`) | 0 | 0 / true / true | `refusedLine`, `exit 0 … outcome=skipped` | 0 | WARN | WARN | refusal card, one a day, as today |
| skipped: stand-down (`:634`, `:670`) | 0 | 0 / true / absent | `exit 0 … outcome=skipped` | 0 | PARTIAL | PARTIAL (today's rule) | none, as today |
| skipped: School backup with no Protect part (`:468`) | 0 | 0 / true / absent | `exit 0 … outcome=skipped` | 0 | OK | OK (today's rule) | none, as today |

New readers read `outcome` first: ok gives `.ok`, partial `.partial`, failed `.fail`. Skipped gives
`.warn` only when `refused` is set; any other skipped falls back to today's rules, so a stand-down
stays PARTIAL and a School skip stays OK. A record or log with no `outcome`, or an `outcome` value
the reader does not know, falls back to today's rules, never to ok.

The seam is `ScheduledRunRecorder.finish`. Its `exitCode:`-only signature is removed and replaced
by `finish(outcome:exitCode:sheetFailures:artifacts:refused:)`. `refused:` keeps today's meaning:
it is true only at `HeadlessRun.swift:349`, and only it writes `refusedLine`. The record's
`exit_code` is `exitCode` for failed (1 when the caller passes 0, the nothing-landed case) and 0
otherwise. The compiler then lists every site. Grep: `rg -nU 'finish\(\s*exitCode' app/Sources`
finds the 18 sites in P38.

What each site gets:
- **`HeadlessRun.swift`**:
  - `:349` gives skipped with `refused: true`.
  - `:468` (School skip) and `:670` (generate stand-down) give skipped without it.
  - `:645` (`continuesLater`) gives ok.
  - `:634`, `:508` and `:746` give the decided outcome. At `:634` a stand-down decides skipped.
  - `:407`, `:427`, `:528` and `:757` give failed.
- **`WorkspaceStore+Refresh.swift:533`/`:540`**: the GUI manual collect already observes the
  honesty watcher, so it gets the decided outcome, or failed.
- **`ExistingCLISetupFlow.swift:429`/`:433`**: this collect has no watcher. It gets ok or failed
  from the exit code. Its first collect's partial is not tracked, which is the existing behaviour.
- **`Tick.swift:504`**: failed.
- **`ScheduledRunSignals.swift:932`/`:948`**: the decided outcome, or failed.

**Reading the footer.** The JSON is the primary source. The log footer's `outcome=` token is
accepted only from the log's last non-empty line, and only as a whole-line match on the
recorder's own footer form, `^\[info\] exit -?\d+ after \d+s( outcome=(ok|partial|failed|skipped))?$`.
Log lines carry tenant text (device names, jamf-cli errors) with only control characters
flattened, so a run killed before its footer could otherwise read a device named `outcome=ok` as
its outcome. The two existing `exit N` regexes (P37) are unanchored the same way; both readers
move to one `RunFooter.parse(line)` with this pattern in the same change. Grep:
`rg -n 'exit\\s\+' app/Sources/JamfReports/Services`.

The exit sites are a second grep:
`rg -n 'CLIRun.fail\(|ExitCode\(|exit\(code|exit\(exitCode' app/Sources/JamfReports/CLI app/Sources/JamfReports/App`.
Each process exit in D4 goes through one `RunOutcome.exitCode(passthrough:)`. The exceptions are a
plain `--tick` and the usage, root and lock codes, which keep their own sites.

### D3. The exit-code mapping (gap 1)

The mapping is the same at every entry except a plain `--tick` wake. That wake is the
scheduler's own process, and launchd is its only reader, so it keeps 0 / 1 / 75.

| Outcome | Exit code | Notes |
|---|---|---|
| ok | 0 | |
| partial | **7** | jamf-cli's own "partial failure" code. |
| failed | 1 | `backup` keeps passing jamf-cli's own code (2-8, 7 included under Q5). A timeout (-2) maps to 1 instead of 254 (P16). |
| skipped | 0 | The run did what its configuration says: another product's profile, a stand-down because a peer collected, a School workspace's weekly backup that has no Jamf Pro part. |
| not run: lock held | 75 | Unchanged for every command. `schedules run` changes from 0 to 75, and its "queued" line stays. |
| refused direct command | 1 | Unchanged, and still no record. A person asked for the wrong product. That is not a skip. |
| usage | 64 | Unchanged. Adds an unknown `--mode`, `--label`, `--tiers` token or `--exclude-profiles` name and a missing `--profile` on `--scheduled-run`, an unknown `--tiers` token on `collect` and `schedules add`, and any mistyped `--word` (D13). |
| run as root | 1 | New refusal (D7). |

Why partial is non-zero: a Jamf policy, launchd and most wrappers see only the exit code. With
partial at 0, the 11-of-11 failure that started this review would still look like a success to
all of them, apart from the new nothing-landed rule. This is Q1, because it breaks the documented
`collect && generate` chain on any partial collect.

Under Q5's recommendation, 7 from `backup` is jamf-cli's partial export, recorded as failed. Exit 7
from any other command is partial. Wiki 07 says both.

### D4. The entries

| Entry | Today | After |
|---|---|---|
| `collect` | 0 ok and partial; 1 failed (a 401 throws `authExpired`, exit 1); 1 refused; 75 | `finishSuccess` returns the outcome. The command exits 0, or 7 with a `[partial] …` line on stderr. A nothing-landed run exits **1** (today 0). 1 failed and 1 refused as today. |
| `generate` | 0; **1** on sheet failures with the record saying 0; 1 failed; 75 | Sheet failures give partial: record `outcome: partial`, exit **7**. The workbook is still written and its path still printed. |
| `html` | 0; 1; 1 refused (School); 75; no record | Gets a record and card in S8. 0 / 1 / 75. A School refusal stays 1. |
| `backup` | 0; jamf-cli's code (7 included); 1 refused; "Jamf Pro not backed up" gives 0; 75; no record | S7: -2 gives 1, every other code passes through as today. S8 adds the record, the card and the honesty watcher: "Jamf Pro not backed up" with no Protect part gives skipped, exit 0; Protect falling short beside a Jamf Pro backup that stood gives partial, exit **7** (today 0). |
| `schedules run <label>` | the child's code: 0 on a failed run, 0 queued | The named label's outcome code, through `--tick --now` (below). 0 prints nothing new. 7 prints `[partial] schedule '<label>' finished partial; its Run History names what is missing` on stderr and exits 7. 75 prints the "queued" line on stdout and exits 75. Any other code prints `error: schedule exited N` as today and exits N. |
| `--scheduled-run` | P8 | `scheduledRun` returns `outcome.outcome.exitCode(passthrough: outcome.exitCode)` (P9: today `outcome.exitCode`). `continuesLater` gives ok for the slice that ran, exit 0, as today. |
| `--scheduled-run --mode backup`, and `schedules run` of a backup | jamf-cli's code (`HeadlessRun.swift:521`); 0 on a School skip; 0 when Protect fell short | jamf-cli's code passes through as today, with -2 giving 1. The School skip gives skipped, exit 0, and so does a backup that kept nothing (the CLI's rule, `RunOutcome.backup`). Protect short beside a Jamf Pro backup that stood gives partial, exit **7** (today 0); the scheduled path already has the watcher, so this lands in S7. |
| multi-profile (`--all-profiles`, managed) | `ScheduleRunOutcome(over:)` gives exit 1 if any profile failed | The worst outcome across profiles: failed, then partial, then ok, then skipped. Failed+ok gives 1, partial+ok 7, ok+skipped 0, all skipped 0 (a run that ran no profile is skipped, `ScheduleRunOutcome(over:)`). Each profile's record has its own. |
| `--tick` (a wake) | 0 / 1 / 75 | Unchanged. The per-schedule outcome goes to each record and to the `tick:` line (`App/Tick.swift:455-462`), which keeps its form but prints the mapped code and a verdict from the outcome: `exit 7 (incomplete)`, `exit 1 (failed)`, `exit 0 (skipped)`. Today a nothing-landed run prints `exit 0 (incomplete)`. |
| `--tick --now <label>` | 0 / 1 / 75 | `runDue` returns `failed ? 1 : labelCode`, where `labelCode` is the named label's mapped outcome code. A stamp-save failure on the same wake (today 1) wins, because the tick's own state is wrong. A disabled label runs, as today (`Services/TickScheduler.swift:467-469`), and returns its code. A label with no schedule keeps today's `failed ? 1 : 0`. Other due schedules that ran on the same wake report only through their records. |

The choice for `schedules run` was between two options:
- (a) The child, `--tick --now`, exits with the label's code.
- (b) `schedules run` reads the label's record after the child returns, with a `finished_at`
  freshness check.

**Recommend (a).** The outcome is decided where the run happened, with no race against a second
writer of the record. It reaches two callers (P14):
- `SchedulesView` shows "exit 7" or "exit 1" where today it says "exit 0" after a failed run.
  That string does not change, so there is no new catalog key.
- The health row passes `wait: false` and is unaffected.

### D5. `lastSucceeded` (gap 1 sibling)

The options:
- (a) Rename the field.
- (b) Stop stamping a skip as succeeded.
- (c) Keep the stamp as the retry-ender it is, and say so.

**Recommend (c), plus one guard.** `retryIsDue` is right to end retries for a skip or a run that
would repeat. The only reader that means "a backup succeeded here" is
`thisMacRanABackupSchedule`, and it is already gated on a real folder (P11). The guard is a test
pinning that a skipped backup schedule leaves `hasScheduledJamfProBackup` false. That does not
need a code change unless the test fails. The sweep is `rg -n 'lastSucceeded' app/Sources`.

### D6. First registration (gap 2): reproduce first, then detect

What is proven (P19, read-log):
- On macOS 15.7.7 the first CLI-only registration leaves the item enabled in BTM, while launchd
  cannot spawn it until a reboot and login.
- The CLI says `saved` and exits 0.
- This happened on a Mac whose BTM database had been moved aside and on a clean clone.

What is open:
- the cause (BTM logs `fullPath is nil` in the same register call that created the app record)
- whether `SMAppService.status` reads `.enabled` in this state; only launchctl and `sfltool`
  were checked
- whether opening the app once first avoids it (matrix column B)
- whether a logout and login is enough without a reboot
- macOS Tahoe 26 and macOS Golden Gate 27
- whether the `jamf-reports-background-item.mobileconfig` Managed Login Items profile avoids it

The repro run, to run before any fix, on fresh clones of each floor (15, 26, 27) with the pkg
built from the same commit:
1. As the logged-in user: `scaffold`, then `schedules add`.
2. Capture three things:
   - `launchctl print gui/$UID/<tick label>`: last exit code and job state
   - the item's `sfltool dumpbtm` entry
   - `log show --predicate 'subsystem == "com.apple.backgroundtaskmanagement" OR process == "smd"' --last 5m`
3. Read `SMAppService.status` from the app's own bundle. There is no CLI surface for it, so step
   S2 adds one (the `ticker:` line), or a debug build prints it.
4. Repeat on a new clone with one GUI launch before step 1.
5. Repeat on a new clone with a logout and login, not a reboot, after step 1.
6. Repeat on a new clone with the Managed Login Items profile installed first.

If `status` reads `.enabled` while launchd reports spawn failed, a status read cannot detect the
fault. Detection then has to come from the app's own evidence that it woke, which is the
recommendation below either way.

The detection options:
- (a) Print `TickerStatus` after registering.
- (b) Parse `launchctl print` for exit 78.
- (c) Stamp a new `lastWake` in `tick-state.json` only on a wake without `--now`.

**Recommend (c).** On (a): the matrix's critic showed that it prints "enabled" in exactly this
case. On (b): it is not an API, and its output format changes between releases. On (c):
`lastTick` alone cannot be used, because every `schedules run` stamps it (P20).

What the CLI does with `lastWake`. "Stale" means older than two intervals (StartInterval 300, so
ten minutes).
- `schedules add`, after `saved`, prints `[info] background item: <status>; first wake expected
  within 5 minutes`.
- `schedules list` and `capabilities` print one `ticker:` line:
  - `ticker: <status>, last wake <time>` when `lastWake` is fresh.
  - `[warn] ticker: <status>, no wake recorded` or `[warn] ticker: <status>, last wake <time>`
    only when all three hold: `lastWake` is nil or stale, `lastTick` is nil or stale (read only
    while `lastWake` is nil: a Run now stamps `lastTick` and no wake), and
    `schedules.json` (`ScheduleStore.defaultURL`) was last modified more than two intervals ago.
    The warn names the fix: log out and in, or reboot.
  - Otherwise `ticker: <status>, no wake recorded yet`, with no warn.
  - Just `ticker: <status>` when no hand-built schedule exists and managed automation is off
    (`WorkspaceStore.wantsTicker`): removing the last schedule does not unregister the item, so
    its silence is no fault.
  - A Run now that a held lock turns away does not stamp `.tick.blocked`, as it does not stamp
    `lastWake`: only a plain wake counts as the agent waking.
- Why `lastTick` is in the rule: after an upgrade `lastWake` is nil while old schedules exist. A
  working agent's wakes keep `lastTick` fresh, so the first `schedules list` after an upgrade does
  not warn falsely. It is read only while `lastWake` is nil: a `schedules run` and a Run now stamp
  `lastTick` and no wake, so once a wake is recorded they never silence the warning.
- Why the store's age: `ScheduleRecord` has no created time, and a brand-new schedule has had no
  chance to wake.
- A managed-only Mac has no `schedules.json` (managed schedules are derived, never stored). There
  the warn needs a stale `lastWake` and a `lastTick`, both recorded; `lastTick`'s age is not
  read. With no wake recorded it prints the no-warn line, because nothing dates when automation
  was turned on.
- All of these lines go to **stderr**. `schedules list`'s tab-separated stdout, which scripts read,
  is unchanged. This is still an output change, so it gets a **Changed** bullet and a wiki 07 line
  in S2.

The seam is `TickState`, the tick's own record of what it did. The grep is
`rg -n 'lastTick' app/Sources`. Its only reader is `TickScheduler.wasOff`, which keeps reading
`lastTick`, so the off-gap check sees every run, a Run now included, as it does today.

No fix to registration itself is specified until the repro run names the cause. Any later fix
keeps the CLI's respect for `.requiresApproval` (`Services/WorkspaceStore+Automation.swift:317`)
and never unregisters, re-registers or `launchctl bootstrap`s over the operator's choice in Login
Items.

### D7. Root (gap 3)

Options:
- (a) Refuse euid 0 at every entry.
- (b) Refuse only the commands that write.

**Recommend (a).** Every entry under root resolves the workspace root and AppSupport for root.
Even `diagnostic-bundle` with `HOME` kept wrote under `/var/root` (P21).

The guard is one check in `runJamfReports()`, after the re-exec (the re-executed process runs the
same guard) and before all four branches: `--tick`, `--scheduled-run`, the CLI and the GUI.
Launch Services never starts the GUI as root, so guarding it costs nothing, and
`sudo …/MacOS/JamfReports` with no arguments or a one-dash argument no longer reaches
`JamfReportsApp.main()` as root.

It prints `error: jamf-reports runs as the logged-in user, not root. From a Jamf policy, run it
with: launchctl asuser <uid> sudo -H -u <user> jamf-reports …` and exits 1. `-H` sets `HOME` to
the user's, because jamf-cli inherits `HOME` (P47); whether a policy without it fails is open, so
the recipe carries it either way.

One predicate, `JamfReportsCLI.isHelpOrVersion(argv[1])`, true for `help`, `-h`, `--help` and
`--version`, on `argv[1]` only:
- It exempts the guard. A policy author can read the usage, and the Jamf extension attribute
  that reports the app version (EAs run as root) keeps working.
- It skips the bootstrap. `runIncludedCLI` bootstraps only when `argv[1]` is in
  `JamfReportsCLI.subcommandNames` and is not `verify` (P18), so help, `--version`, a mistyped word
  and `verify` register nothing.
- `sudo jamf-reports schedules --help` is refused, because `argv[1]` is `schedules`. Today it
  registers the item as root (security review 1).

The sweep is `rg -n 'geteuid|getuid\(' app/Sources`. Its two hits are unrelated (P21), so this is
the first euid check. The euid is read through one injectable function so the test never runs
as root.

### D8. No login session (gap 4)

Docs only. The background item is a per-user launch agent (`app/LaunchAgents/tick.plist`). It
runs only while that user is logged in, and the dead-man switch runs inside the same process. So
a Mac sitting at the login window runs nothing and reports nothing (P23).

Wiki 07 (Scheduling), wiki 15 (Deploy with Jamf Pro) and wiki 05b ("The honest limitation") each
get a short paragraph saying this. Each recommends `notify.heartbeat: true`, with the receiver
alerting when a day's heartbeat card is missing. That is the only signal that works when the
Mac cannot speak.

### D9. Workspace creation (gap 5)

`scaffold` and CLI `collect` create a workspace through `ReportEngine.initializeWorkspace`, the
seam the GUI and `CLIBridge.ensureWorkspace` use (P24, P25).

- `scaffold --out` inside the workspace root first calls `CLIRun.profileRefusal` for the profile
  named by the folder, because `initializeWorkspace` has no case-variant check (P24). Then it
  calls `initializeWorkspace` and writes its config over the minimal one, which keeps today's
  overwrite and `.bak` behaviour. `confirmWrittenConfig` runs after the final write, with the
  final text.
- `scaffold --out` outside the root keeps `createDirectory`, but at 0700.

For CLI `collect` there are two options:
- (a) Route it through `CLIBridge.collect`.
- (b) Call `ensureWorkspace` alone.

**Recommend (b).** `ensureWorkspace` goes from `private` (`Services/CLIBridge.swift:2779`) to
`internal`. CLI `collect` then runs in this order: validate the profile, the product refusal on the
config as it stands, the tick lock, `ensureWorkspace`, re-read the routing config, the refusal
again, route. With no config.yaml the first refusal lets a Jamf School login through
(`beforeWorkspaceSetup`): nothing local says which product it is until `ensureWorkspace` writes
its School config, and reading it as Jamf Pro refused every first School collect. A Protect or
Security Cloud login with no config.yaml is still refused first, so no folder is created for it.
`schedules add`, a schedule's first run (`HeadlessRun`) and the Schedules screen's refusal
(`CollectRouter.scheduleRunRefusal`) pass the same flag, since each reads a nil config before a
workspace exists and the run asks again once it does.
The refusal after the re-read decides School. Without the re-read, a first collect of a School profile would route nil as Jamf Pro
into a workspace `ensureWorkspace` has just written as School (class 4). `ensureWorkspace` runs
jamf-cli `config list` to learn a new profile's kind, inside the lock. A collect that creates
config.yaml for a new profile is new behaviour: a **Changed** bullet and a wiki 07 line in S5.

Option (a) would also bring in two behaviours this spec does not want as side effects:
- the GUI's `skipExpensiveCollections` default, which `collectHoldingTickLock` documents as
  affecting manual GUI refreshes only
- `authGuard`'s exit 3 without a throw (a non-goal)

**Permissions.** After the body of each CLI command that writes in a workspace (`collect`,
`generate`, `html`, `backup`) returns or throws, the command calls
`WorkspacePermissionHardener.tightenOffMain(profile:)`, as the scheduled path does
(`App/HeadlessRun.swift:583`, `:725`), before it exits. It has none of `authGuard`'s side effects.
A workspace `scaffold` made at 0755 before this change becomes 0700 on the next CLI write: a
**Changed** bullet in S5. Grep: `rg -n 'WorkspacePermissionHardener' app/Sources`.

This step calls `initializeWorkspace`. It does not edit it.

The sweep is `rg -n 'createDirectory\(' app/Sources/JamfReports/CLI`, which finds
`UtilityCommands.swift:65`. The diagnostic bundle's directory is under `~/Library/Logs`, not a
workspace, and is out of scope.

### D10. Config that does not decode (gap 6)

`collectRoutingConfig` becomes the seam, renamed `routingConfig(profile:) throws -> ReportConfig?`.
A file that does not exist returns nil, as today, because wiki 07 documents `collect` tolerating a
missing config.yaml. A file that exists and does not decode throws `ConfigLoader`'s error.

Each site, decided now:
- **CLI `collect` and `schedules add`** fail with exit 1 and the decode error, through
  `CLIRun.fail`. `collect` fails before `CLIRunSignals.begin`, so it leaves no record and posts no
  card, as a product refusal does today. Wiki 07 says so.
- **`backup`** keeps reading an undecodable file as nil, as the scheduled backup does (P40). A
  backup of a Jamf Pro server does not stop for a typo in config.yaml. S6 reads
  `EnvironmentProfiles.resolve(config: nil, …)` first and then takes one of two paths:
  - If nil resolves School as Jamf Pro, CLI and scheduled backup both fail on an undecodable file.
    They are one sibling pair, fixed together.
  - If it resolves School correctly, both stay as they are.
- **`CollectRouter.scheduleRunRefusal`** (`Services/CollectRouter.swift:805`) is a refusal gate.
  On a decode error it returns nil, so the scheduled body's own decode check
  (`App/HeadlessRun.swift:401`) fails the run with its record, its redacted line and its card.
- **`ProfileAuthMethod`** (`Services/ProfileAuthMethod.swift:170`) answers a Bool, whether the
  login can be a Jamf Pro one. It keeps `try?`, with a one-line comment: an unreadable file
  answers nothing, and nil falls to the jamf-cli profile's own product.
- **`CLIBridge.collect`'s copy** (`Services/CLIBridge.swift:748-757`) fails the GUI collect with
  the decode error instead of logging and continuing as Jamf Pro: a **Changed** bullet.
- **`CLIBridge.auditPlatformChecks`** (`Services/CLIBridge.swift:1864`) skips the Platform audit
  with `[skip] audit-platform: config.yaml does not decode` instead of routing on nil (class 16).
- **`WorkspaceStore+Automation.swift:898-904` and `:1255-1262`** feed the catch-up and remediation
  collects. They already check that the file exists; they fail the same way as the GUI collect.

`CLIRunSignals.begin`'s `try?` (`ScheduledRunSignals.swift:865`) stays as it is. By the time it
runs, the command has already failed or decoded the config.

`CLIRun.fail` passes its message through `LogRedactor.redact`, which covers its call sites,
including the decode errors above (P45). The Jamf policy recipe turns CLI stderr into a policy log
stored on the Jamf Pro server.

The other `try? ConfigLoader.load` sites, 47 in all (proven: `rg -c 'try\? ConfigLoader.load'
app/Sources`), are display reads, where a default on an unreadable file is the documented
behaviour. They are out of this change. Class 16's question was asked of each routing and gate
site above, and each answers "unreadable must not read as Jamf Pro".

### D11. Shared-config confirm from the CLI (gap 7)

Options:
- (a) Add `jamf-reports config confirm --profile`.
- (b) Leave confirm GUI-only, and have `check` print each drift with the line "confirm in the
  app: Config Doctor".

**Recommend (b).** The pin exists so that a peer who can write the shared config.yaml cannot
redirect this Mac's output, retention or webhook without this Mac's operator looking at the
values (P35). A CLI confirm that a script can call takes that look away.

The cost is larger than one GUI session per drift (Q3). On a CLI-only Mac the first pin is taken
by a headless run, and the webhook host is trusted on first use. Every key in `unconfirmedKeys`
(`Services/SharedConfigPin.swift:246-287`, read-reviewer) waits for a GUI Confirm before it takes
effect: absolute folders, delete retention, the synced-storage backups, kept account names,
opt-ins, the timestamp authority, and the Platform and Security Cloud profiles. So a shared
workspace driven only by the CLI needs one GUI session per Mac at first sight, and one per drift
after that.

`check` reuses Config Doctor's `sharedConfigText` (`Services/ConfigDoctorService+SharedConfig.swift:39`,
private today), which shows the host and a fingerprint, never the URL, and refuses hidden
characters (the behaviour is read-reviewer).

If Q3 is decided the other way, the CLI confirm takes one key and the token `check` printed,
keeps the shown-token compare, offers no `--all`, and adds no keyed confirm. The reviewer names a
DEBUG-only `confirm(keys:)`; `rg -n 'confirm\(keys' app/Sources` finds none, so that is open.

### D12. Run signals for `html` and `backup` (gap 8)

`CLIRunSignals.Kind` gains `html` and `backup`. `cliLabel`, `mode(for:)`, `announcesSuccess` and
`evaluatesAlerts` become exhaustive switches (P28), so a new kind cannot fall into a ternary's
else:

| Kind | Label | Digest mode | Success card | Alerts |
|---|---|---|---|---|
| collect | `cli-collect` | snapshot-only | `producedFreshSnapshot` | yes |
| generate | `cli-generate` | jamf-cli-only | not stood down | no |
| html | `cli-html` | jamf-cli-only | not stood down; the HTML file is the artifact | no |
| backup | `cli-backup` | backup | outcome ok | no |

Each opens its record in `begin` and finishes it with the D1 outcome. `startedAt` comes from
`begin` for every kind (class 14). `backup` gets the honesty watcher through `teeing`, which is
what lets its Protect-short case read partial.

Cards go only through `notifyScheduledRun` and `notifyScheduledRunFailure`, which already apply
the pinned webhook (`effectiveNotify`), `redactedForSharing` and `detail: minimal`
(read-reviewer). A backup failure's error text is jamf-cli's stderr; the recorder already redacts
at write time (`Services/ScheduledRunRecorder.swift:106-112`). `finishFailure` passes
`fallbackNotify: NotifyConfigLoader.scoped(at:)` when the config did not decode, as the scheduled
path does (`App/HeadlessRun.swift:315`, `:411`), so a CLI failure with an undecodable config still
posts its card.

In the same change, `signal(SIGPIPE, SIG_IGN)` moves from the `--tick` branch to the top of
`runJamfReports()`'s headless branches, before any of them runs. A CLI piped into `head` then gets
EPIPE on its next write instead of dying at 141 mid-collect with the lock held. The sweep is
`rg -n 'SIGPIPE' app/Sources`, which finds one site.

A non-throwing `FileHandle.write` raises an exception on EPIPE, so with SIGPIPE ignored it would
turn a quiet exit 141 into a crash. `CLIRun.write` (`CLI/JamfReportsCLI.swift:69-72`) is the
CLI's output seam, and it uses `stream.write(Data(…))` itself. So the seam changes first: it
writes with POSIX `write(2)` on the stream's descriptor, ignoring EPIPE, and keeps `terminalSafe`
for a terminal. Then the three direct sites in P42 move onto it. The grep is
`rg -n 'FileHandle.standard(Output|Error).write|\.write\(Data\(' app/Sources/JamfReports/CLI app/Sources/JamfReports/App`.

### D13. argv and help (gap 9)

- The root `CommandConfiguration` gets `version:` from `AppVersionState.currentVersion`
  (`Models/AppVersionState.swift:14`). `--version` prints it and exits 0, registers nothing, and
  runs as root (D7).
- `--scheduled-run` with no `--profile` exits 64 with `error: --scheduled-run needs --profile
  <slug>`, instead of opening the GUI.
- On `--scheduled-run`, a `--mode` value that does not parse exits 64. A missing `--mode` keeps
  the jamf-cli-only fallback for plists older than 2.8. A `--label` that fails `isValidLabel`
  exits 64, and so do an unknown `--tiers` token and an invalid `--exclude-profiles` name (P41).
  The app writes all four flags itself, so a bad value means a hand-written caller, and a usage
  error is the honest answer. A fixture of a pre-2.8 plist's arguments is tested against the new
  64s and still runs.
- `CLIRun.parseTiers` throws a `ValidationError` (exit 64) on any token that is not a tier, for
  `collect --tiers` and `schedules add --tiers`, instead of dropping it or falling back to every
  tier (P41).
- `routesToCLI` keeps opening the GUI for Launch Services arguments (`-psn_`, `-NS`, `-Apple`).
  Any other leading `--word` routes to the CLI, so ArgumentParser rejects it with 64, and D7's
  predicate keeps it from bootstrapping first. The test is `firstArgument.hasPrefix("--")`,
  because Launch Services sends one dash. Checked: `rg -n 'arguments.contains\("--' app/Sources`
  finds only `--now` in `App/Tick.swift`, so no GUI launch flag uses two dashes.
- Seam: `scheduledRun(profile:)`'s argument parsing at `App/HeadlessRun.swift:770-812`, the one
  parser for the flags the app writes into a schedule, and `CLIRun.parseTiers` for the CLI. The
  grep is `rg -n 'args.firstIndex\(of: "--|parseTiers' app/Sources/JamfReports`.
- Wiki 07 documents `--scheduled-run --profile <slug> --mode <mode> [--label] [--tiers]
  [--all-profiles] [--exclude-profiles]` and `--tick` (gap 11).

### D14. Managed automation key (gap 10)

Options:
- (a) Document `automationPolicy` as managed.
- (b) A supported managed key `ManagedAutomation` (a dictionary with the same fields), read
  ahead of the stored policy.
- (c) Stay GUI-only.

**Recommend (b).** The JSON default's format can change between releases, and the repo already
tells admins not to manage it (P33).

On the first wake that sees managed automation turn on, the new schedules' baseline is seeded
from that wake, so none reads as overdue before its first due time. That removes the false card
in P33.

This changes a managed-preferences contract, an `application_management/` example and a schema,
so it gets its own spec. It is named here and not built in this change. See Q2. That spec must
also hold three rules from the security review:
- `ManagedAutomation` is honoured only when `ManagedPreference.isForced`, as
  `Services/WorkspaceRootStore.swift:94` does. P33 was a plain user-domain `defaults write`.
- The key sets nothing the shared-config pin gates and does not override `excludedWorkspaces`.
- A forced key makes `wantsTicker` true (`Services/WorkspaceStore+Automation.swift:277`), so every
  CLI command registers the item. The spec says so.

### D15. Heartbeat from an external scheduler (gap 11)

Docs only. An organisation that runs its own agent instead of the bundled item calls
`jamf-reports --tick` (not `--scheduled-run`) every five minutes. It then gets catch-up, the
overdue digest and the heartbeat, which are the background item's own behaviour. That agent must
be a per-user LaunchAgent: after D7 a LaunchDaemon calling `--tick` exits 1 on every wake.

A heartbeat from `--scheduled-run` would fire on every run of every schedule. It would also
answer "the scheduler ran" rather than "the Mac is alive and the app's own scheduler is
running". That is the wrong signal, so `--scheduled-run` gets no heartbeat.

## What each workspace gets

| | Jamf Pro | Jamf School | Protect-only | Security Cloud-only | Demo |
|---|---|---|---|---|---|
| Outcome contract (gap 1) | All four outcomes, every entry | `collect` and `generate`: the same contract. Every School source failing with exit 2 gives failed through the new School marker (D1). A scheduled backup with no Protect part is **skipped**, exit 0, row OK as today. A direct `html` or `backup` refusal stays exit 1. | Every source failing already throws `collectDead`: failed, exit 1. Otherwise the same contract. `generate` from cache: same. | No route: the config is refused before a collect (D1). A scheduled run is skipped, exit 0, `refused` record, WARN row; a direct command exits 1 with no record. | No headless runs. The GUI's Run now is off in demo mode. |
| Registration detect (gap 2) | `ticker:` line | Same | Same | Same | Not shown. Nothing registers in demo. |
| Root refusal (gap 3) | Yes | Yes | Yes | Yes | n/a |
| Workspace seam (gap 5) | `scaffold` and `collect`, 0700 | `scaffold` and a first `collect` write the School scaffold through `initializeWorkspace(kind:)`, and `collect` routes on the re-read School config | The kind `NewWorkspace.of(profile)` resolves; the scaffold contents are unchanged | Same | n/a |
| Undecodable config (gap 6) | Fails | Fails, instead of collecting as Jamf Pro (the case being closed) | Fails, instead of routing to Jamf Pro | Same | n/a |
| `html` and `backup` records (gap 8) | Both | `backup` only when it has a Protect part. `html` refuses before any record, as today. | `backup` refuses. `html` writes from Protect data. | `backup` refuses | n/a |

## Record and footer format

```json
{"label":"…","finished_at":"…","exit_code":1,"success":false,"outcome":"failed","sheet_failures":0,"attention":[]}
```

That is the nothing-landed run of P3 under Q4's recommendation. `refused: true` appears only on a
product refusal, as today.

The log's last line is the footer: `[info] exit 1 after 42s outcome=failed`. Readers accept
`outcome=` only from a whole-line match on that line (D2). A footer without the token is read as
today.

## Wiki 07 "Exit codes", after

| Code | Meaning |
|---|---|
| 0 | ok, or skipped (a scheduled run that its configuration says not to do: another product's profile, a peer collected recently, a School backup with no Protect part) |
| 1 | failed, or a direct command refused for another product, or run as root |
| 2-6, 8 | `backup` only: jamf-cli's own code (3 = re-authenticate) |
| 7 | partial: some sources, sheets or a backup's Protect part did not land, and what did land is written. From `backup` alone, 7 can also be jamf-cli's partial export, which is recorded as failed because it is not a restore point. |
| 64 | usage |
| 75 | not run: another collect, report or scheduled run holds the lock (`schedules run`: queued for the next wake) |

Every run with a record also writes `outcome` to `<workspace>/automation/<label>_status.json`.
Scripts that need more than the code read `outcome`, not `success`.

Wrapper recipe:

```sh
jamf-reports collect --profile my-tenant; rc=$?
[ "$rc" -eq 0 ] || [ "$rc" -eq 7 ] && jamf-reports generate --profile my-tenant
```

Jamf policy recipe: the policy runs as root, so it uses `launchctl asuser <uid> sudo -H -u <user>`,
and the script exits with the CLI's code. 7 shows as a failed policy with the `[partial]` line in
the policy log; that is the intended effect. A script that wants partial to pass maps 7 to 0
itself.

## Testing

Tests never run jamf-cli. Stubs as in `ProfileServiceCodesignGateTests`. Every suite named below
exists today (proven: `ls -R app/Tests/JamfReportsTests`) except `RunOutcomeTests`, which is new.

| Case | Expected | Test |
|---|---|---|
| `decide` rules and ties (skipped plus non-zero, 7 plus nothing landed, nothing landed plus not-due) | the D1 order | `RunOutcomeTests` |
| each outcome × `collect`, `generate`, `html`, `backup`, `--scheduled-run`, `--tick --now`, `schedules run` | D3 code; record `outcome`; D2 table's `exit_code`/`success` | `RunOutcomeTests`, `CLISubcommandTests`, `RunTickTests` |
| multi-profile: failed+ok, partial+ok, ok+skipped, all skipped | 1, 7, 0, 0 | `TickLoopTests` |
| stored `ProfileOutcome` with no `outcome` key | decodes; derived outcome; never ok for a non-zero code | `TickLoopTests` |
| stand-down (collect, generate; CLI and scheduled) | skipped, 0, no `refusedLine`, row PARTIAL as today | `RunHistoryServiceTests` |
| product refusal | skipped, 0, `refused: true`, `refusedLine`, row WARN | `ScheduledRunProductGuardTests` |
| School backup skip | skipped, 0, no `refused`, row OK as today | `ScheduledRunProductGuardTests` |
| nothing landed, no not-due | failed, record 1/false, failure card, retry verdict and `endsRetries` unchanged | `CollectHonestyTests`, `ScheduledRunFailureCardTests`, `TickLoopTests` |
| nothing landed with a not-due skip | partial, 7 | `CollectHonestyTests` |
| nothing landed; the only not-due skips are Platform kinds that run as their own profile | failed, 1; the plan line is in the log even when every Platform kind is not due | `RunOutcomeTests`, `PlatformRouteCollectTests` |
| `nothingLanded` set by `noSourceLandedReason`, not by `noJamfProSourceLandedReason`; a line built by the engine's own not-due reason clears it | as stated | `CollectHonestyTests` |
| School, every source failed with exit 2 | the School marker; failed | `SchoolProtectCollectHonestyTests` |
| Protect-only, every source failed | `collectDead`, failed, 1 | `SchoolProtectCollectHonestyTests` |
| backup jamf-cli 7; -2; Protect short beside Jamf Pro | 7 recorded failed (Q5); 1; partial 7 | `ProBackupTests`, `ProtectBackupTests` |
| new record read by an old-format reader; old record by the new reader; unknown `outcome` value | as today; never ok by default; today's rules | `LaunchAgentServiceTests`, `RunHistoryServiceTests` |
| a tenant line containing `outcome=ok` in a log with no footer | not read as ok | `RunHistoryServiceTests` |
| `outcome` and footer token written; old fields per the D2 table | as stated | `ScheduledRunRecorderTests` |
| `--now` label ok, stamp save failed | 1 | `RunTickTests` |
| `--now` on a disabled label; on an unknown label; lock held | the label's code; today's 0/1; 75 | `RunTickTests`, `ScheduleCommandsTests` |
| `schedules run` for 7 and 75 | the `[partial]` stderr line and 7; "queued" and 75 | `ScheduleCommandsTests` |
| plain wake with a failed schedule | 0 | `RunTickTests` |
| `tick:` line for a nothing-landed run and a stand-down | `exit 1 (failed)`; `exit 0 (skipped)` | `RunTickTests` |
| Run now text for 7 and 1 | `exit 7`, `exit 1` | `SchedulesViewExitCodeTests` |
| skipped backup schedule stamped in `lastSucceeded` | `hasScheduledJamfProBackup` false (D5) | `BackupMaintenanceTests` |
| first collect, no workspace, School profile | School config, School route, folders 0700 | `CLIProductGuardTests` |
| first collect, no config.yaml, School login | the check before `prepared` passes; the check after still refuses a School login read as Jamf Pro; a Protect or Security Cloud login is refused before any folder exists | `CLIWorkspaceSeamTests` |
| config missing / undecodable × `collect`, `schedules add`, `backup`, GUI collect | collects / 1 with a redacted message, 1, D10, fails | `CLIProductGuardTests` |
| `scheduleRunRefusal` on an undecodable file | nil; the body fails the run | `ScheduledRunProductGuardTests` |
| `scaffold` inside the root: case variant; new folder | refused; 0700 with the never-index marker, `confirmWrittenConfig` on the final text | `CLIScaffoldTests` |
| a CLI write on a 0755 workspace | 0700 afterwards | `CLISubcommandTests` |
| `generate` with a stubbed sheet failure | 7, `outcome: partial` | `CLISubcommandTests` |
| `lastWake` nil after upgrade with fresh `lastTick`; nil with a new store; both stale with an old store; managed-only with neither; `--now` | no warn; no warn; warn; no warn; not stamped | `RunTickTests` |
| euid 0 × `--tick`, `--scheduled-run`, CLI, GUI, `--help`, `--version`, `schedules --help` | 1, 1, 1, 1, allowed, allowed, 1 and nothing registered | root guard test through an injected euid, in `CLIParsingTests` |
| `--version`, a mistyped `--foo`, `verify` | nothing registered | `CLIParsingTests` |
| `--foo`, `-psn_0_1`, `--scheduled-run` with no profile, bad `--mode`, `--tiers`, `--label`, `--exclude-profiles`; `collect --tiers bogus`; pre-2.8 plist arguments | 64, GUI, 64 ×6, 64; runs | `CLIParsingTests`, `CLIHelpContractTests` |
| stdout closed mid-run | no crash, record finished, lock released | new, on the `CLIRun.write` seam, in `CLISubcommandTests` |
| `html` and `backup` record label, card mode and `startedAt`; failure with an undecodable config | `cli-html`, `cli-backup`; card through `fallbackNotify` | `CLIAttentionTests` |
| `LocalizationCatalogTests` | no new GUI strings; CLI output stays English | existing |

Before calling it done:
- the `verify` skill: `collect`, `generate` and `html` on the committed fixtures, with exit codes
  and records read back.
- a final run of the D6 repro run on each OS floor, and a rerun of the review's scenario-A
  script on a build of the merged change, so the read-log facts above become proven.

## Detailed implementation plan

Every step carries its own CHANGELOG bullet and wiki line; none waits for S7 to document it.

1. **S1, docs (gaps 4, 11).**
   - Files: `docs/wiki/07-Command-Line.md` (Scheduling, `--tick`, and the bootstrap sentence),
     `docs/wiki/15-Deploy-with-Jamf-Pro.md`, `docs/wiki/05b-Automation-Trust.md`.
   - The bootstrap sentence is corrected to what is true before S4: `verify` and help register
     nothing; every other first argument does, `--version` and a mistyped word included, and
     `--version` then fails with 64.
   - The LaunchAgent-not-LaunchDaemon line for an organisation's own agent (D15).
   - No code, no CHANGELOG.
2. **S2, gap 2 detection.**
   - Files: `Services/TickScheduler.swift` (`TickState.lastWake`), `App/Tick.swift` (stamp it
     when there is no `--now`), `CLI/ScheduleCommands.swift`, `CLI/UtilityCommands.swift`
     (`capabilities`), tests.
   - CHANGELOG **Changed**: the `ticker:` stderr lines. Wiki 07.
   - Run the D6 repro run on this build before deciding anything about registration itself.
3. **S3, root guard (gap 3).**
   - Files: `App/HeadlessRun.swift` (`runJamfReports`, `runIncludedCLI`'s bootstrap predicate),
     `CLI/JamfReportsCLI.swift` (`isHelpOrVersion`), tests.
   - CHANGELOG **Changed**: every entry refuses root with exit 1; `--help` and `--version` stay
     allowed; help, `--version`, `verify` and a mistyped word no longer register the item.
     Wiki 07 and 15 (with `sudo -H -u`).
4. **S4, argv (gap 9).**
   - Files: `CLI/JamfReportsCLI.swift` (`version:`, `routesToCLI`, `parseTiers`),
     `App/HeadlessRun.swift` (`scheduledRun` argument parsing, `:1181`), tests.
   - CHANGELOG **Changed**: `--version` prints the version and exits 0; a mistyped `--word`,
     bad `--scheduled-run` arguments and unknown `--tiers` tokens exit 64. Wiki 07, including the
     bootstrap sentence S1 wrote, now that `--version` works.
5. **S5, workspace seam (gap 5).**
   - Files: `CLI/UtilityCommands.swift` (`Scaffold`, `Backup`'s tighten), `CLI/ReportCommands.swift`
     (`Collect` order and `ensureWorkspace`, tighten after `collect`, `generate`, `html`),
     `Services/CLIBridge.swift` (`ensureWorkspace` becomes internal), tests.
   - CHANGELOG **Changed**: `collect` creates a new profile's workspace and config.yaml;
     `scaffold` creates folders at 0700 with the never-index marker; CLI writes leave the
     workspace at 0700, so a 0755 workspace from an older `scaffold` changes. Wiki 07.
6. **S6, config seam (gap 6).**
   - Files: `CLI/ReportCommands.swift` (`routingConfig`), its callers,
     `Services/CollectRouter.swift:805`, `Services/ProfileAuthMethod.swift:170`,
     `Services/CLIBridge.swift:748-757`, `:1864`, `Services/WorkspaceStore+Automation.swift`,
     `CLI/JamfReportsCLI.swift` (`CLIRun.fail` redacts), tests.
   - Gap 7's `check` line (D11) rides here.
   - CHANGELOG **Changed**: an undecodable config.yaml fails CLI `collect`, `schedules add` and
     the GUI collect instead of collecting as Jamf Pro; CLI error text is redacted. Wiki 07.
7. **S7, outcome contract (gap 1).** This step touches `ScheduledRunSignals.swift` and adds one
   line to `ReportEngine.swift` (the School marker).
   - Files: `Services/ScheduledRunRecorder.swift` (`RunOutcome`, `finish(outcome:…)`),
     `Engine/ReportEngine+CollectPlan.swift` (`RunProgress.outcome`),
     `Services/TickScheduler.swift` (`ProfileOutcome.outcome`, `ScheduleRunOutcome.outcome`,
     `init(over:)`), `Services/ScheduledRunSignals.swift` (`nothingLanded`, `sawNotDue`,
     `finishSuccess` returns the outcome), `Engine/ReportEngine.swift` (School marker),
     `App/HeadlessRun.swift` (record and exit), `App/Tick.swift` (`--now` label code),
     `CLI/*.swift`, `Services/LaunchAgentService.swift` and `Services/RunHistoryService.swift`
     (`outcome` first, `RunFooter.parse`), `Services/WorkspaceStore+Refresh.swift`,
     `Services/ExistingCLISetupFlow.swift`, tests.
   - Read the Security Cloud-only route first (D1) and correct the workspace table.
   - Docs: the wiki 07 exit-code table, `docs/wiki/05b-Automation-Trust.md:23`, `:40`,
     `docs/wiki/09-Diagnostics-and-Troubleshooting.md:317`, `.claude/skills/verify/SKILL.md:14`.
   - CHANGELOG **Changed**: the D3 mapping (below).
8. **S8, run signals and SIGPIPE (gap 8).** This step touches `ScheduledRunSignals.swift`.
   - Files: `Services/ScheduledRunSignals.swift` (`Kind`, switches, `fallbackNotify`),
     `CLI/ReportCommands.swift` (`Html`), `CLI/UtilityCommands.swift` (`Backup` and its watcher),
     `CLI/JamfReportsCLI.swift` (`CLIRun.write` on `write(2)`), `App/HeadlessRun.swift` (SIGPIPE),
     tests.
   - CHANGELOG **Changed**: `html` and `backup` record to Run History and post cards; CLI
     `backup` exits 7 when Protect fell short beside a Jamf Pro backup (today 0); a CLI whose
     reader goes away keeps running to the end instead of dying with 141 and the lock held.
     Wiki 07.
9. **Out of this change:** gap 10's own spec (D14), and gap 7's GUI-only decision (D11), which
   needs only the `check` line in S6.

S7's **Changed** bullet:
- partial exits 7
- `generate` sheet failures exit 7, not 1
- a collect where no source landed exits 1, not 0, shows FAIL in Run History and posts the
  failure card
- a failed run's record says `success: false` and its exit code (Q4); every record gains
  `outcome`, and the log footer an `outcome=` token
- a scheduled backup whose Protect part fell short beside a Jamf Pro backup exits 7, not 0
- a `backup` that timed out exits 1, not 254
- `schedules run` exits the run's code, and 75 when queued
- `--scheduled-run` and `--tick --now` exit the run's outcome code
- the `tick:` line prints the mapped code and the outcome's verdict

There are no **Fixed** bullets: each gap's change is user-visible behaviour and is listed under
Changed in its own step.

## Review checklist mapping

| Class | Where it applies |
|---|---|
| 2 Absent read as zero | A record without `outcome`, an unknown value, and a stored `ProfileOutcome` without one fall back to today's rules or a derived outcome, never ok (D1, D2) |
| 4 Jamf Pro assumed | Gap 6: undecodable config routes as Jamf Pro; every routing site is decided in D10. D9's re-read after `ensureWorkspace` keeps a first School collect off the Jamf Pro route. |
| 7 Unbounded child | Unchanged: `spawnNow` is bounded as today. `ensureWorkspace`'s `config list` runs inside the lock, bounded as in the GUI path. |
| 8 Unredacted egress | The new cards go through `notifyScheduledRun`/`notifyScheduledRunFailure`; `CLIRun.fail` redacts; the `write(2)` seam keeps `terminalSafe`; the `ticker:` lines carry no tenant text |
| 9 Launch-time verdict | Gap 2: registration reads enabled at add time. Detection comes from later evidence (`lastWake`, `lastTick`). |
| 13 Peer-writable on shared storage | D11 keeps the per-Mac pin out of reach of a script |
| 14 A run's day | `startedAt` from `begin` for `html` and `backup` (D12) |
| 16 Unreadable is not empty | D10, at the routing and gate sites; the Platform audit skip names the unreadable file |
| 17 Localization leaks | All new output is CLI text and stays English. `SchedulesView`'s existing string is unchanged. |

Gap 5 (workspace creation) is not class 5, which is about reads. It is the general fix-the-class
rule applied to the `initializeWorkspace` seam.

Run `class-sweep --changed <base>` before the PR and paste its block.

## Size and overlap

- S7 is the largest step: about 350 to 450 source lines across about 13 files, plus tests.
- S1 to S6 and S8 are each under about 150 lines.
- 565 is merged, so there is no conflict wait. Steps that touch `ScheduledRunSignals.swift` and
  `ReportEngine.swift` are still ordered last, so the independent fixes land and are reviewed
  first.
- The only other open spec that touches the same files is the source-timing spec of 2026-12-17,
  which edits `CollectHonestyWatcher`. Land whichever is ready first, and rebase the other's
  watcher change by hand.

## Risks

- A non-zero partial makes nightly Jamf policies show Failed on tenants with one source
  permanently forbidden. That is Q1.
- Moving SIGPIPE to every headless branch changes what a CLI does when its reader goes away: it
  gets EPIPE, which Swift's `print` ignores, so it keeps running to the end. A pipeline that
  relied on the old kill to stop early would now wait for the run to finish.
- `--tick --now` returning a label's code changes the GUI's Run now text from a misleading
  "exit 0" to the run's code, and a partial reads as a bare "exit 7". That is visible in the
  visual pass.
- Tightening on every CLI write changes folders other tools may read (a sync client or a backup
  agent running as another user).
- The registration fault may be a macOS 15 BTM defect that no app change fixes. Detection is
  then the whole fix.
- `nothingLanded` reads log lines, so a reworded not-due or summary line silently turns failed
  back into partial. The watcher tests build both lines with the engine's own constants and
  functions. It also reads the `[plan] Platform API kinds run as` line to tell a Platform skip
  from a Jamf Pro one: without it a Platform skip counts as proof and a failed run reads partial.
  A `PlatformRouteCollectTests` case runs the engine and feeds its log to the watcher.

## Open questions for the owner

**Decided 2026-12-18 (owner): all five as recommended.** Partial exits 7; the managed automation key gets its own spec; shared-config confirm stays GUI-only; a failed run's record writes `success: false` and its real exit code; a backup's jamf-cli 7 stays failed.

- **Q1. Partial exits 7 (recommended) or 0?** 7 matches jamf-cli and makes the exit code alone
  enough for a policy. Cost: it breaks the documented `collect && generate` chain on any partial
  collect, and a Jamf policy shows Failed.
- **Q2. A supported `ManagedAutomation` key in its own spec (recommended), or document the raw
  `automationPolicy` default?** Cost of the key: a new managed-preferences contract, schema and
  example to maintain. Cost of the raw default: admins tied to a JSON format that can change.
- **Q3. Shared-config confirm stays GUI-only (recommended)?** Cost: a CLI-only shared workspace
  needs one GUI session per Mac at first sight (every `unconfirmedKeys` key waits) and one per
  drift after that.
- **Q4. A failed run's record writes `success: false` and its real exit code (recommended), or
  keeps 0/true and relies on `outcome`?** Cost: a script or older build reading `exit_code` sees
  1 on a run the tick still treats as exit 0 for retries; partial records still say 0 while the
  process exits 7.
- **Q5. A backup's jamf-cli 7 stays failed, FAIL row and failure card as today (recommended), or
  becomes partial?** The code says an incomplete backup is not a restore point. Cost: exit 7 means
  two things, partial for every other command and a failed partial export for `backup`.

## Review resolution

Plan review (verdict: ready with changes) and security review, each finding with where it went.

| Finding | Resolution |
|---|---|
| Plan 1: skipped written as `refused` | Applied. `refused:` keeps its meaning (`:349` only); `decide` takes `RunProgress.refused` under the name `skipped`; readers map skipped to warn only with `refused`. Rows stay as today (D2 table). No owner question: no row change is proposed. |
| Plan 2: no carrier to the process boundary | Applied. `RunProgress.outcome` → `ProfileOutcome.outcome` (optional, P43) → `ScheduleRunOutcome.outcome`, worst-of in `init(over:)`; `runDue` returns `failed ? 1 : labelCode`. `TickScheduler.swift` and `ReportEngine+CollectPlan.swift` added to S7. |
| Plan 3: D6 warn rule has no data | Applied, with a managed-only rule the review did not cover. "Since <registered time>" dropped. |
| Plan 4: D9(b) ordering | Applied: validate, refusal, lock, `ensureWorkspace`, re-read, refusal, route; collect creating config.yaml is a Changed bullet in S5. |
| Plan 5: School and Protect-only nothing-landed | Read (P44). School gets the marker (one line in `ReportEngine.swift`; `writeSchoolSummary` prints nothing of its own in that case); Protect-only already fails; Security Cloud-only has no route (refused first), read in S7. |
| Plan 6: record disagrees with exit | Applied as D2 (c) and Q4. |
| Plan 7: backup exit 7 row and card | Made Q5; recommendation keeps today's FAIL row and failure card, because the code says so (P15). No Changed bullet for it under the recommendation. |
| Plan 8: S7 before S8 | Applied. CLI backup's Protect-short row and bullet moved to S8; the scheduled backup's stays in S7, where the watcher already exists. |
| Plan 9: `Kind` ternaries, `fallbackNotify` | Applied (D12 table, exhaustive switches, `fallbackNotify`). |
| Plan 10: D10 siblings | Applied. Each site decided in D10, including `CLIBridge.swift:1864`; count corrected to 47 (proven); collect failing before `begin` leaves no record, stated; GUI collect failing is a Changed bullet. |
| Plan 11: `parseTiers` | Applied in D13 and S4. |
| Plan 12: fact errors | Applied: disabled Run now runs (D4); P38 is 18 sites with `rg -nU`; `schedules run` text for 7 defined. |
| Plan 13: Changed bullets | Applied: each step carries its own; SIGPIPE, the nothing-landed row, collect creating a workspace, GUI collect failing and the 0700 change are listed. S1 corrects the bootstrap sentence to today's behaviour; S4 updates it when `--version` works. |
| Plan 14: sibling docs | Applied to S7's doc list. |
| Plan CONSIDER: `--version` registers | Applied through security 1's predicate. |
| Plan CONSIDER: checklist mapping | Applied: gap 5 is not class 5; classes 8 and 14 added. |
| Plan CONSIDER: legacy plists | Applied: pre-2.8 fixture in D13 and the test table. |
| Plan CONSIDER: symlink non-goal | Applied. |
| Plan CONSIDER: bare "exit 7" | Kept: no new catalog key in this change; listed in Non-goals and Risks. |
| Plan test matrix | Applied as the Testing table, with rows changed to match plan 1 (stand-down and School skip rows as today) and Q5. |
| Security 1: `--help` exemption registers as root | Applied: one `argv[1]` predicate for the guard and the bootstrap; bootstrap only for subcommands other than `verify`; `--version` allowed under root for the version EA; test that `schedules --help` as euid 0 registers nothing. |
| Security 2: CLI files at default permissions | Applied (D9, S5), with the Changed bullet for existing 0755 folders. |
| Security 3: CLI error output not redacted | Applied: `CLIRun.fail` redacts (S6). The three direct `standardError.write` sites carry app text and a path; they move onto `CLIRun.write` in S8. Whether a YAML error quotes the line stays open (P45). |
| Security 4: root recipe | Applied: `sudo -H -u` in the refusal, wiki 07 and 15; D15 says the org agent is a per-user LaunchAgent. Whether `-H` is needed stays open (P47). |
| Security 5: html/backup labels and card path | Applied (D12). |
| Security 6: loose `outcome=` parse | Applied: last line, whole-line match, unknown value falls back. The existing `exit N` regexes move onto the same `RunFooter.parse` (fix-the-class). |
| Security 7: scaffold skips the case-variant check; collect routes on nil | Applied (D9). |
| Security 8: GUI branch unguarded | Applied: the guard sits before all four branches. |
| Security 9: D11 premise and Q3 cost | Applied: P35 corrected, Q3 cost restated, the guard rules for the other answer recorded, `check` reuses `sharedConfigText`. |
| Security 10: D14 rules | Applied as three rules the D14 spec must hold. |
| Security 11: future registration fix | Applied at the end of D6. |
