# Source timing — design (mini-spec)

Epic #421, "Time the slow sources (jamf-cli 1.38.0 `-v`)". Tree: `development` at 943e1e0f.
Paths are repo-relative; Swift paths without a folder are under `app/Sources/JamfReports/`.
jamf-cli sources are cited as `jamf-cli@v1.38.0:<path>:<line>`, which means the upstream repository at tag v1.38.0.

## Overview

When a source is slow or hangs, the only diagnosis today is a hand-pasted loop in Terminal. This
change adds a **Time sources** card on Data Sources. The admin ticks up to five of the
workspace's read-only collect commands and starts a run. Each command runs once, exactly as
collect runs it, with jamf-cli's `-v` flag added.

From jamf-cli's stderr the app keeps only the per-call verbose lines. For each HTTP call it
records:

- the method and the path, with IDs templated;
- the status;
- the time to the response headers;
- the total time and the body size.

Stdout (the data) is thrown away. The app writes one JSON record per Mac and workspace to the
per-user diagnostics folder. The card shows that record, and the next diagnostic bundle includes
it as `source-timing.json`.

## Premises checked

Nothing was run for this spec: no jamf-cli, no tests, no build. Every mark is **read** or **open**.

| # | Premise | Mark | How |
|---|---|---|---|
| P1 | `-v` is a persistent count flag (`-v`, `-vv`, `-vvv`), so it is valid before any subcommand. | read | `jamf-cli@v1.38.0:internal/commands/root.go:1100` (`PersistentFlags().CountVarP(&verboseLevel, "verbose", "v", …)`). |
| P2 | At level 1 the Jamf Pro and Classic client prints a request line, a response line and, for a body of unannounced length, a body line. These are `--> METHOD URL[ (req SIZE)]`, `<-- PROTO STATUS (ELAPSED[, resp SIZE])` and `    [resp body SIZE[ read, not drained], ELAPSED total]`. A 429 or 504 that is retried prints `<-- PROTO STATUS, retrying in D (…)`, and a throttle wait of a second or more prints `--- waited D for the gateway rate-limit window`. | read | `jamf-cli@v1.38.0:internal/client/client.go:161-172`, `:262-309`, `:511-528`; `internal/client/wirestats.go:28-80` (`FormatSize`, `FormatElapsed`, `RequestNote`, `ResponseNote`) and its `countingBody.report`. |
| P3 | The Protect, School, Platform and Security Cloud SDK clients print the same shapes through one `verboseTransport`. A retry there prints a fresh request line with ` (retry N, waited D)` appended. | read | `jamf-cli@v1.38.0:internal/commands/pro_platform_helpers.go:87-161`, `:346`; `internal/commands/sdk_retry_client.go:292` (Protect, School); `internal/commands/root.go:2168` (Security Cloud). |
| P4 | `-v` prints no headers and no bodies; `-vv` adds headers and `-vvv` adds bodies. The URL is printed through `redact.URL`, which masks credential-named query values and a userinfo password only. Host, path and every other query value are printed as sent. | read | `pro_platform_helpers.go:120-128` (levels 2 and 3), `client.go:174-176`; `jamf-cli@v1.38.0:internal/redact/redact.go:288-308`. |
| P5 | Sizes are rounded display strings (`512 B`, `1.4 KB`, `2.3 MB`, base 1024). Times are `412ms` under a second and `2.31s` above it. Jamf Pro answers chunked, so its size arrives on the `[resp body …]` line, not on `<--`. | read | `wirestats.go:13-50`, the package comment (wire-checked upstream 2026-11-18). |
| P6 | Response lines carry no URL. Several commands the collect runs fetch in parallel, so their request and response lines interleave. The parallel ones: `pro overview`, `report patch-status`, `report policy-status`, `report update-status`, `protect overview` and `school overview`. | read | `jamf-cli@v1.38.0:internal/commands/pro_overview.go:441`, `pro_report_patch.go:270`, `pro_report_policy.go:254,688`, `pro_report_updates.go:346` (`BoundedParallelFetch`); `protect_overview.go` and `school_overview.go` use `sync.WaitGroup`. |
| P7 | The live stderr of a 1.38.0 `-v` run on a real server has not been seen: no capture exists in the repo, the epic text or the docs. | **open** | The epic item carries no Live tag (#421, "Smaller"); `docs/architecture/jamf-cli-versions.md:124-126` describes `-v` from the release notes only. Step 1 captures it. |
| P8 | The app passes no `-v` today. | read | `docs/architecture/jamf-cli-versions.md:124-126`; `rg '"-v"' app/Sources` finds no jamf-cli argv. |
| P9 | `CLIExecutor.execute` returns stdout only. It drops stderr on exit 0 and throws on any non-zero exit, so it cannot return the `-v` lines of a run that succeeded or timed out. | read | `Services/CLICommand.swift:119-122`, `:172-221`. |
| P10 | Collect limits each Jamf Pro kind through `ReportEngine.callTimeout(for:kindTimeout:)`: the server-health kinds, the deployment kinds and `jamf-pro-version` get `serverHealthTimeout` (180 s), and everything else, `ade-devices` included, gets the run's kind limit, `collectKindTimeout` (60 minutes). The School, Protect and Security Cloud collects use `collectKindTimeout`, which `callTimeout` also returns for their kinds. | read | `Engine/ReportEngine.swift:2092-2102` (`serverHealthTimeout`, `callTimeout`), `:1859` (`collectKindTimeout`), `:4744`, `:4961`; `Engine/ReportEngine+SecurityCloud.swift:85`; `docs/architecture/collect-and-config.md:583-590`. |
| P11 | The tick lock is taken with `CLIBridge.holdingTickLock(purpose:)`, and each `HoldPurpose` has its own refusal. `WorkspaceStore.isAnyCollectInFlight` reads `holdPurpose != nil`, so a new purpose stands manual collects down. The only reader of `collectRunning` is its own definition. | read | `Services/CLIBridge+TickLock.swift:17-40`, `:87-97`, `:165-173`; `Services/CLIBridge+Generation.swift:55-73`, `:118-131`; `Services/WorkspaceStore.swift:1660-1662`. |
| P12 | Cancelling the task terminates the child process. | read | `Services/CLIBridge.swift:336` (`withTaskCancellationHandler` in `runAndCapture`). |
| P13 | The collect commands per product are app-built tables: the Pro matrix, School, Protect and Security Cloud. Collect appends `--no-hints --no-version-check` on a supported binary. | read | `Engine/ReportEngine.swift:3273-3313`, `:3324-3471`, `:3751`, `:4720`; `Engine/ReportEngine+SecurityCloud.swift:18-19`. |
| P14 | Data Sources already lists exactly what this workspace's collect runs, product-gated, through `CollectSourcesPlan`. `Source` carries the display command but no argv. | read | `Services/CollectSourcesPlan.swift:19-27`, `:123-243`, `:318`; `Services/CollectSourcesPlanAssembly.swift:17-71`. |
| P15 | `ade-devices` and `dashboard` are not runnable from their matrix argv alone: collect adds an instance ID or an `--out-file` and Protect flags. The per-device, per-title and SOFA rows have no matrix argv. | read | `Engine/ReportEngine.swift:3450-3453`, `:3470-3474`; `Services/CollectSourcesPlan.swift:173-221`. |
| P16 | `LogRedactor.redactedForSharing(_:profiles:)` seeds scope IDs, server hosts and workspace name forms. It does not seed device names, serials or users from `jamf-cli-data` (`seedFromWorkspace`); the bundle's own redactor does. | read | `Services/LogRedactor.swift:213-243`; `Services/DiagnosticBundleService.swift:833-842`. |
| P17 | The bundle has a "redact" master switch (`options.redact`); off, it stages raw content. | read | `Services/DiagnosticBundleService.swift:7-17`, `:839`. |
| P18 | `collectLogs` bundles every regular file under `automation/logs`, and Run History lists its `.log` files. The workspace may be a shared folder. `WorkspacePaths.diagnosticsDir` is per user, under `~/Library/Logs/JamfReports/diagnostics/<profile>`, outside the workspace. | read | `Services/DiagnosticBundleService.swift:956-993`; `Services/RunHistoryService.swift:40`; `Services/WorkspacePaths.swift:198-216`. |
| P19 | A Jamf Security Cloud login is never a workspace. It is attached to a Jamf Pro or Jamf School environment and collected after the MDM. | read | `Models/JamfCLIProduct.swift:12`; `docs/architecture/collect-and-config.md:429`. |
| P21 | `CollectRouter.runRefusal(profile:operation:config:)` is the run-start refusal every collect entry point calls (a connected or merged-away login, the environment's own refusal). | read | `Services/CollectRouter.swift:745-753`; callers at `App/HeadlessRun.swift:336`, `CLI/ReportCommands.swift:128`, `CLI/ScheduleCommands.swift:130`, `Services/WorkspaceStore+Automation.swift:949`. |
| P20 | The version gate helper is `JamfCLIInstaller.supports(_:installed:)`, and 1.38.0 is already a floor in `minimumJamfCLI`. | read | `Services/JamfCLIInstaller.swift:180-183`; `Engine/ReportEngine+ProtectReduce.swift:38-77`. |

## Goals and Non-Goals

**Goals**

- Time chosen read-only collect commands once, per HTTP call, from a Data Sources card. This covers Jamf Pro, Jamf School, Jamf Protect and Jamf Security Cloud rows.
- Pass `-v` only, never `-vv` or `-vvv`, and refuse to build an argv with any other verbose flag.
- Use the same argv as collect plus `-v`, the same limit per command as collect gives that kind (`ReportEngine.callTimeout(for:kindTimeout: collectKindTimeout)`: 180 s for server-health and deployment kinds, 60 minutes otherwise) and the tick lock.
- Gate the whole feature on jamf-cli 1.38.0.
- Keep only allow-listed fields from allow-listed lines; never store stdout.
- Pass every stored string through `LogRedactor.redactedForSharing`, seeded with every login the run used.
- Include the newest result in the diagnostic bundle.

**Non-Goals** (flagged, not built)

- No snapshot and no `StateFileStore` write: no `.took`, `.fail` or `.timeouts`. A timing run must not feed the timeout hold, slow-last ordering or the due check.
- No Run History record, `AttentionLog` entry, webhook card, alert key or summary field.
- No included-CLI subcommand, and no live timing run inside `diagnostic-bundle`; `DiagnosticBundleService.generate` is synchronous.
- No timing of the Platform API rows, per-device scans, patch-definition walk, SOFA, `dashboard` or `ade-devices` (see D4).
- No copy-to-clipboard of the result; the bundle is the one egress path.
- No new collect kind. The new-source honesty chain (class 3) therefore does not apply.

## Decisions

**D1. What the app keeps from stderr.**
Options:

- (a) Store the redacted stderr lines as they are.
- (b) Parse the allow-listed line shapes (P2, P3) into fields, store only those fields, and count every other line as dropped.

**Recommend (b).** Raw lines keep the host and every query value. That includes `filter=` RSQL, which can name a serial or a user, and path IDs that `redact.URL` leaves alone (P4). With (b) the stored record is the method, a path template, the status, the times, the size text and the retry and wait markers.

- The host and scheme are dropped at parse.
- The query is dropped except the integer `page` and `page-size` values.
- Path segments are default-deny. A segment is kept only when it is lowercase letters and
  hyphens (`computers-inventory`, `api`) or a version (`v1`, `v2`). Every other segment becomes
  `{id}`: digits, UUIDs and hex, but also a name, a serial, a mixed-case word or anything with a
  digit, a dot or an encoded character. Under this rule the Classic root `JSSResource` reads
  `{id}`; whether to keep it as a fixed literal is open question Q1.
- The segment after a Classic selector, `id`, `name`, `serialnumber`, `udid`, `macaddress`,
  `username` or `email` (compared lowercased), is always `{id}`, even when it is letters and
  hyphens, because a device or user name can be (`/computers/name/lab-mac`).
- Then `redactedForSharing` runs on each stored string as a second layer. It does not seed
  device names or serials (P16), so the templating, not the redactor, is what keeps them out.

Report commands fan out to calls whose paths the argv does not determine, so the rule cannot
lean on "matrix argv names no device". This rule is a hypothesis until step 1's capture: no
live `-v` output has been seen (P7). This egress gets a `security-reviewer` pass on the parser
and its tests before the PR, as the depth review the plan review left to that seat.

A line of any other shape, including jamf-cli's own warnings and error envelope text, is counted in `droppedLines` and never stored. The exit outcome is stored as a word, never as stderr text.

**D2. Attributing a response to its request.**
Options:

- (a) Pair by order.
- (b) Pair only while exactly one request is outstanding; otherwise leave the path nil.

**Recommend (b).** P6 shows that six collect commands interleave, so pairing by order would name the wrong slow call. Each response line's elapsed time is measured per request upstream, so per-command aggregates (slowest response, total size, call count) stay right either way. A response with no path shows "path unknown (parallel calls)". A request with no reply by exit is a call with `status: nil`, shown as "no response", not as 0.

- A `<-- …, retrying in` line records a retried attempt and leaves the request outstanding, as in the Jamf Pro client.
- A `[resp body …]` line attaches to the newest call without a size when one request is outstanding; otherwise it counts toward the command total only.

**D3. Where the result lives, and the bundle hook.**
Options:

- (a) A `.log` in the workspace's `automation/logs`. The bundle would pick it up for free, but Run History would list it as a run, and it would sit on shared storage other Macs read (P18).
- (b) `WorkspacePaths.diagnosticsDir(for:)/source-timing.json`, newest run only, written 0600 through `AtomicInstall.write`.
- (c) Run a timing live inside the bundle.

**Recommend (b).** It is per Mac, as the network path is, and per user, outside the workspace (no class 13 surface). `collectLegacyCleanupLog` is the per-Mac precedent for a bundle entry from outside the workspace (`Services/DiagnosticBundleService.swift:913`).

`stageFiles` gains `collectSourceTiming`. It reads the file through `BoundedFile.readLogged` with a 1 MB cap. When redaction is on, it re-applies the bundle's redactor (`redactJSON`), which adds the workspace-literal seeds `redactedForSharing` lacks (P16). With `options.redact == false` the file is staged as written, which is already redacted.

- No file means no manifest entry, as with `doctor.json`.
- A file that is unreadable, a link or oversize gets a `.skipped` entry naming why (class 16).
- (c) is rejected: `generate` is synchronous, and a bundle must not take up to five hours.

**D4. Which rows can be timed.**
Options:

- (a) Every Data Sources row.
- (b) Matrix-backed rows only.

**Recommend (b).** A row can be timed when `CLICommand.timing` can build its kind (D7), it runs today (`skipReason == nil`), is not in the `platformAPI` group and is not `dashboard` or `ade-devices`.

The Platform-only kinds are left out for now. `CollectSourcesPlan.matrix` builds them with the workspace profile, while collect may route them to the Platform slot (`Engine/ReportEngine.swift:3324-3336`, `platformRunsSeparately`), so the argv would not be collect's. No Platform API profile has been probed (#421 header). Including them later means building their argv with `collectCommandMatrix(profile:platformProfile:)`.

**D5. Tick lock purpose.**
Options:

- (a) Reuse `.collect`.
- (b) A new `HoldPurpose.timing` with a new refusal, `CLIBridgeError.timingInProgress`.

**Recommend (b).** A refused Refresh should say "Source timing is running — try again when it finishes", not "A refresh is already running". Adding the purpose touches four sites (P11) and one `L()` string. A timing run takes no `SharedWorkspace` claim, because it writes nothing to the workspace.

**D6. Bound on a run.**
Options:

- (a) No cap.
- (b) At most 5 commands per run, with Stop.

**Recommend (b).** Each command runs under the limit collect gives its kind,
`ReportEngine.callTimeout(for: kind, kindTimeout: collectKindTimeout)` (P10): 180 s for a
server-health or deployment kind, 60 minutes for the rest. Five at the longest limit stay under
the hold's six-hour give-up (`Services/CLIBridge+TickLock.swift:158-160`). Stop cancels the task (P12). A stopped or timed-out command keeps the calls parsed so far, with outcome `cancelled` or `stoppedAtLimit(seconds)`. Calls kept per command are capped at 1,000; the card says "N of M calls", and the slowest response is chosen before the cap is applied (class 12).

**D7. How stderr comes back.**
Options:

- (a) Call `CLIBridge.runAndCapture` from the service.
- (b) Add a `CLIExecutor` requirement, `executeCapturingStderr(_:timeout:) async throws -> CLICapture` (`exitCode`, `stderr: [String]`). It throws only for an invalid profile or a missing binary, and returns the timeout exit (`exitCodeTimedOut`) like any other.

**Recommend (b).** The house rule routes jamf-cli calls through `CLICommand`/`CLIExecutor`. The two test conformers, `CannedDoctorExecutor` and `CannedExecutor`, each get a stub. There is no protocol-extension default, so a new conformer cannot forget it.

The new case is `CLICommand.timing(kind: String, profile: String, staleDays: Int)`. It takes no
argv, so the enum cannot run an arbitrary command. Its `argv` looks the kind up in the four
collect matrices built with that profile (`collectCommandMatrix(profile:staleDays:)`,
`schoolCommandMatrix`, `protectCommandMatrix`, `securityCommandMatrix`), refuses the kinds D4
leaves out, and returns `["-v"] + args + ["--no-hints", "--no-version-check"]`. An unknown or
left-out kind, or an invalid profile, gives an empty argv, which the executor already refuses
(`Services/CLICommand.swift:172-180`). `profile` is the profile and `snapshotKind` is nil. A
test asserts that no kind appears in two matrices, so the lookup is unambiguous, and that no
built argv holds a `-v…` or `--verbose` flag of its own.

**D8. Demo mode.**
Options:

- (a) A canned sample result.
- (b) The card with its rows and a disabled button (`DemoData.liveOnlyHelp`), and no result.

**Recommend (b).** Invented timings agree with nothing else on any screen and would read as measurements. The empty state still renders for class 20.

## What each workspace gets

| Workspace | Rows offered | Notes |
|---|---|---|
| Jamf Pro | The Pro matrix rows that run today, the Protect rows when a Protect login is attached, and the Security Cloud row when one is attached. | Platform API group, `dashboard`, `ade-devices`, device scans, patch walk and SOFA excluded (D4). Each row runs as the login collect uses for it: the workspace profile, `profiles.protect` or `profiles.security_cloud`. |
| Jamf School | The School matrix rows that run today, plus attached Protect and Security Cloud rows. | `school-blueprints` is offered only when its `skipReason` is nil (Platform fields present); it is in the Platform group, so D4 leaves it out as well. The weekly device scan is excluded. |
| Protect-only | The Protect matrix rows (the plan holds nothing else, `Services/CollectSourcesPlan.swift:124`). | No Pro command can be built, because the plan never contains one (class 4). |
| Security Cloud-only | None: no such workspace exists (P19). | The Security Cloud row is timed from the Jamf Pro or Jamf School workspace it belongs to. |
| Demo | The demo plan's rows, button disabled with `DemoData.liveOnlyHelp`, no result (D8). | No jamf-cli call, no file read or write (class 10). |

The card is hidden when no row can be timed. Below jamf-cli 1.38.0, or with no jamf-cli, the rows show, the button is disabled, and the card names the version ("Needs jamf-cli 1.38.0 or later; this Mac has 1.37.0", or "jamf-cli was not found").

The gate is checked twice (class 4):

- on the card, from `workspace.jamfCLIVersion` and the plan the card was drawn from;
- again at run start, because the binary, the config and the attached logins can change while
  the card is open. The service re-reads the version with
  `JamfCLIInstaller.installedVersionOffMain`, calls `CollectRouter.runRefusal(profile:operation:
  "Source timing", config:)` for the workspace (P21), and rebuilds the plan from the current
  config. It runs only the ticked kinds that are still in `timeableSources` of the rebuilt plan,
  each as the login that plan names for it; a ticked kind that dropped out is never run. It is
  stored with outcome `skipped`, and the card shows the rebuilt plan's `skipReason` beside it
  (the record keeps the word only, because that reason is GUI text). A skipped command has no
  calls, and the card shows that reason in place of its counts.

## Record format (English, schema 1)

```
{ "schema": 1, "startedAt": "<ISO8601, the run's one now>", "jamfCLIVersion": "1.38.0",
  "commands": [ { "kind", "product", "command",           // display text, CollectSourcesPlan.command
                  "outcome": "finished" | "stoppedAtLimit" | "cancelled" | "launchFailed" | "skipped",
                  "exitCode": Int?, "wallSeconds": Double?, "callsSeen": Int, "droppedLines": Int,
                  "throttleWaitSeconds": Double?,
                  "calls": [ { "method": String?, "path": String?, "page": Int?, "pageSize": Int?,
                               "status": Int?, "headersMs": Int?, "totalMs": Int?,
                               "size": String?, "approxBytes": Int?, "drained": Bool?,
                               "retry": Int? } ] } ] }
```

Every measured field is Optional until a line reports it (class 2). `size` keeps jamf-cli's text, and `approxBytes` is derived from it; the UI says "about". Neither stands in for the other's absence.

## Testing

All tests use injected stubs. They never run jamf-cli: a stub binary not named `jamf-cli`, per CLAUDE.md "Testing".

- `SourceTimingParserTests`:
  - every P2 and P3 line shape, from the fixture captured in step 1;
  - interleaved parallel lines give nil paths and correct totals;
  - Pro retry and SDK retry;
  - a `[resp body … read, not drained]` line;
  - a `-->` with no reply gives `status == nil`;
  - an unknown line is counted and not stored;
  - a 1,001-call run keeps 1,000 and says 1,001 seen, and the slowest call survives the cap.
- `SourceTimingRedactionTests`:
  - A URL holding a seeded host, a tenant ID in the path, a UDID and a numeric ID, with `filter=serialNumber==…`, stores only `GET /api/v1/{id}/…` with page values. The host, tenant ID, UDID and filter appear nowhere in the encoded JSON.
  - Default-deny: `/JSSResource/computers/name/lab-mac`, `/JSSResource/computers/serialnumber/C02XYZ`, `/JSSResource/users/email/a%40b.example` and a mixed-case segment (`/api/v1/Lab-Mac`) store `{id}` for the name, serial, email and mixed-case segment; `computers-inventory` and `v1` are kept.
  - A Protect and a Security Cloud login's seeds are applied when only those rows ran.
- `CLICommandTests`:
  - `.timing` argv is `-v` first, then the matrix argv for that kind, then the quiet flags.
  - It gives an empty argv for an unknown kind, a D4-excluded kind (`dashboard`, `ade-devices`,
    a Platform-group kind) and an invalid profile.
  - No kind is in two matrices, and no matrix argv holds a verbose flag.
- `CollectSourcesPlanTests`:
  - `timeableSources` holds the matrix, School, Protect and Security Cloud rows that run today,
    and none of the synthetic rows.
  - `timeableSources` excludes `dashboard`, `ade-devices` and the Platform group.
  - The Protect-only and School plans offer only their own rows.
- `SourceTimingServiceTests` (stub executor):
  - The run holds the tick lock (pattern of `ManualCollectTickLockTests`).
  - Each command gets `callTimeout` for its kind: 180 s for a server-health kind, 60 minutes for `computers`.
  - A `runRefusal` at run start runs nothing; a ticked kind missing from the rebuilt plan is not run and is stored with outcome `skipped`.
  - A held lock refuses with `timingInProgress`, and `isCollectRefusal` is true.
  - A timeout outcome keeps the partial calls; cancel stops between and during commands.
  - Nothing is written under `state/`, `automation/logs` or `jamf-cli-data`.
  - A version below 1.38.0 runs nothing.
- `DiagnosticBundleServiceTests`:
  - The `source-timing.json` entry is present when the file exists and re-redacted with redaction on.
  - There is no entry without a file, and a `.skipped` entry for a link or an oversize file.
- `LocalizationCatalogTests` passes after `sync-strings.zsh --prune-stale` and the seven translations. `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` is unaffected, because the record is built from non-`L` strings.
- Visual (class 20):
  - Render the card's `#Preview`s dark at `PageScaffold.minSupportedWidth` with `render-previews`: rows, gated, running and result.
  - Render the demo Jamf Pro and Jamf School workspaces.
  - `JRC_L10N_LAYOUT=1 … LocalizationLayoutTests` for the Sources tab.
  - The commit body says `DRAFT — needs visual verification`.
- `verify` skill: not applicable (no engine, report or CLI change).

## Detailed Implementation Plan

1. **Capture live `-v` output (owner, before any parser code).**
   - Run one Pro list, one parallel Pro report, one Protect list, one School list and the Security Cloud list on NFR and the test School tenant.
   - Scrub hosts to `example.*` and IDs per `app/Tests/JamfReportsTests/Fixtures/README.md`.
   - Commit as `app/Tests/JamfReportsTests/Fixtures/jamf-cli/verbose-1.38.0/<command>.txt`.
   - Each line is the argv collect runs for that kind (the matrix row plus the quiet flags), with
     `-v` in front. The Pro, Protect and School rows carry no `--no-input`, and the Security Cloud
     row does (`Engine/ReportEngine.swift:3273-3297`, `:3381-3382`, `:3750-3752`;
     `Engine/ReportEngine+SecurityCloud.swift:19`). The Pro computers row uses
     `computerInventorySections` (`Engine/ReportEngine.swift:3240-3243`), not one section.
   - Paste-ready block (stdout discarded, stderr bounded):
   ```
   jamf-cli -v -p <nfr-pro-profile> pro computers list --section GENERAL,HARDWARE,OPERATING_SYSTEM,USER_AND_LOCATION,SECURITY,DISK_ENCRYPTION,PURCHASING --output json --no-hints --no-version-check 2>&1 >/dev/null | head -300 > v-pro-computers.txt
   jamf-cli -v -p <nfr-pro-profile> pro report patch-status --output json --no-hints --no-version-check 2>&1 >/dev/null | head -300 > v-pro-patch-status.txt
   jamf-cli -v -p <nfr-protect-profile> protect computers list --output json --no-hints --no-version-check 2>&1 >/dev/null | head -300 > v-protect-computers.txt
   jamf-cli -v -p <school-test-profile> school devices list --output json --no-hints --no-version-check 2>&1 >/dev/null | head -300 > v-school-devices.txt
   jamf-cli -v -p <nfr-security-profile> --no-input security risk list --output json --no-hints --no-version-check 2>&1 >/dev/null | head -300 > v-security-risk.txt
   ```
   - Files: fixtures only.
2. **Timeable rows.**
   - Add `CollectSourcesPlan.timeableSources` (D4): rows with `skipReason == nil` whose kind
     `CLICommand.timing` can build. `Source` gains no argv field; the command derives it (D7).
   - Files: `Services/CollectSourcesPlan.swift`, `app/Tests/JamfReportsTests/CollectSourcesPlanTests.swift`.
3. **Command and executor.**
   - Add the `CLICommand.timing(kind:profile:staleDays:)` case, its matrix lookup and its `profile`.
   - Add `CLICapture` and `executeCapturingStderr(_:timeout:)` on `CLIExecutor` and `DefaultCLIExecutor`, reusing `StderrAccumulator`.
   - Add a stub to the two test conformers.
   - Files: `Services/CLICommand.swift`, `app/Tests/JamfReportsTests/CLICommandTests.swift`, `CLIDoctorServiceTests.swift`, `CapabilityServiceTests.swift`.
4. **Hold purpose.**
   - Add `HoldPurpose.timing` (label "Source timing"), `CLIBridgeError.timingInProgress`, and its entries in `runningHoldRefusal`, `isCollectRefusal` and `errorDescription` (`L()`).
   - Files: `Services/CLIBridge+TickLock.swift`, `Services/CLIBridge+Generation.swift`.
5. **Parser and record.**
   - Add `SourceTiming` (Codable record, `minimumJamfCLI = "1.38.0"`, call cap 1,000, command cap 5).
   - Add `SourceTimingParser.parse(lines:)`, pure: allow-listed shapes, D2 pairing, path templating, page values.
   - Files: `Services/SourceTiming.swift` (new; its caller lands in step 6), `app/Tests/JamfReportsTests/SourceTimingParserTests.swift` (new).
6. **Service.**
   - Add `SourceTimingService.run(profile:sources:executor:now:onProgress:)`.
     - Re-check the version and `CollectRouter.runRefusal`, and rebuild the plan from the current config ("The gate is checked twice").
     - `holdingTickLock(purpose: .timing)`, with commands run one at a time, each at `ReportEngine.callTimeout(for: kind, kindTimeout: ReportEngine.collectKindTimeout)`, cancellation checked between them.
     - Parse off the main actor.
     - Redact each stored string with `LogRedactor.redactedForSharing(_, profiles:)` over every login the rows used.
   - Write through `WorkspacePaths.makeOwnerOnlyFolder` and `AtomicInstall.write` to `diagnosticsDir(for:)/source-timing.json`, mode 0600.
   - Add `SourceTimingService.load(profile:)`, which reads it back through `BoundedFile`.
   - Log one English `AppLogger` line naming the count and outcome, without paths.
   - Files: `Services/SourceTimingService.swift` (new), `app/Tests/JamfReportsTests/SourceTimingServiceTests.swift`, `SourceTimingRedactionTests.swift` (new).
7. **Data Sources card.**
   - Add `SourceTimingCard` and place it after `doctorCard` (`Views/SourcesView.swift:89`).
   - Rows are checkboxes over `timeableSources`, at most 5. The button is "Time selected", which becomes "Stop" while running. A progress line reads "Timing 2 of 3: <command>".
   - Each result row shows the command (`Mono`), outcome, wall time, "N calls" / "N of M calls", the slowest response with its path or "path unknown (parallel calls)", "about X" total size, and the non-2xx and retry counts. Absent values show a dash.
   - The footer reads "Saved on this Mac for the next diagnostic bundle", with **Show in Finder** (`SystemActions.reveal`).
   - The button is disabled in demo (`liveOnlyHelp`), below 1.38.0, and while `CLIBridge.collectRefusalOffMain()` is non-nil.
   - The last result loads in `.task(id:)` off the main actor. It is cleared by `sourceChanged()` (profile switch and demo toggle, class 9) and replaced on run end.
   - `#Preview`s inside `#if DEBUG`.
   - Files: `Views/SourceTimingCard.swift` (new), `Views/SourcesView.swift`.
8. **Bundle entry.**
   - Add `collectSourceTiming` to `stageFiles` (D3); `Sources` gains the file URL.
   - Files: `Services/DiagnosticBundleService.swift`, `app/Tests/JamfReportsTests/DiagnosticBundleServiceTests.swift`.
9. **Strings.**
   - Run `app/scripts/sync-strings.zsh --prune-stale`.
   - Translate the new keys into the six other languages with `app/Localization/glossary.md`, using two whole strings per plural ("1 call" / "N calls").
   - Files: `app/Localization/Localizable.xcstrings`.
10. **Docs.**
    - `docs/architecture/collect-and-config.md`, "Other jamf-cli calls" (`:711`): the timing call, its limit, the hold and that it writes no state (class 7).
    - `docs/architecture/jamf-cli-versions.md:124-126`: the app passes `-v` only in source timing.
    - `docs/architecture/app-architecture.md:94`: the bundle stages `source-timing.json`.
    - `docs/architecture/jamf-reports-community-threat-model.md:295`: what the entry holds and drops.
    - `docs/wiki/09-Diagnostics-and-Troubleshooting.md`: how to time a source and send the bundle.
    - `CHANGELOG.md` Unreleased **Added**: one bullet. No workbook, HTML, config or CLI change, so there is no **Changed** bullet.
    - Epic #421: tick the item with the SHA once pushed.

No config key is added: the cap and the limit are constants, so `config.example.yaml` and `ConfigSchema` are unchanged (class 6).

## Review checklist mapping

| Class | How this design answers it |
|---|---|
| 2 | Every measured field is Optional; "no response" and a dash, never 0. |
| 4 | Rows come only from the product-gated plan; Protect-only offers Protect rows; demo is disabled. |
| 5 | The one file read is outside the workspace and goes through `BoundedFile`. |
| 4 | (also) The run re-checks `CollectRouter.runRefusal` and rebuilds the plan at start. |
| 7 | Each command is limited to `callTimeout` for its kind, as collect limits it; both pipes are drained by `runAndCapture`, and the call is listed in the docs. |
| 8 | Allow-listed fields, `redactedForSharing` with every login's seeds, and bundle re-redaction. |
| 9 | Cleared on profile switch and demo toggle. |
| 10 | Disabled in demo; no read or write. |
| 11 | JSON is encoded by `JSONEncoder`; `Mono` shows text. |
| 12 | "N of M calls"; the slowest call is picked before the cap. |
| 14 | One `now` per run. |
| 16 | Unreadable file → `.skipped`. |
| 17 | Card strings `L()`; the record and log line stay English. |
| 18 | Parse and load run off the main actor. |
| 20 | Rendered previews and the layout test. |

## Size and overlap

**Size: M.**

- About five new or changed source files with roughly 400–500 lines of code: the parser (~150), the service (~120), the card (~180), plus plan, executor, hold and bundle edits.
- Six test files.
- About 20 catalog keys × 7 languages.

**Overlap with in-flight work.**

- Issue 565 (unmanaged exclusion) touches `ReportEngine`, `SummaryJSONParser`, `TrendStore`, `ChartRenderer`, `DeviceInventoryService`, `FleetDeviceStore`, `OverviewView`, `ConfigView` and `CHANGELOG`.
  - The only shared file on that list is `CHANGELOG.md` (an Unreleased line; resolve with `changelog-union`).
  - `app/Localization/Localizable.xcstrings` is not on 565's list but will collide if both add keys. Land one first, then re-run `sync-strings.zsh` on the other.
  - This design does not edit `Engine/ReportEngine.swift`; it only reads its matrices, `callTimeout` and `collectKindTimeout`.
- `Views/SourcesView.swift` has a one-line insertion; check it against the 3.0 UI/UX review batch, which may touch Data Sources.

## Risks

- **Live shape differs from the source read (P7).** A mis-parse would silently drop lines as "unknown". Step 1's capture gates the parser, and `droppedLines` is shown on the card, so a format change shows up as a count, not as silence.
- **A path segment that names something.** Report commands fan out to calls the argv does not determine, so a name, serial or user can reach a path. D1's default-deny templating keeps only lowercase-hyphen words and versions, and always templates the segment after a selector. The residual risk is a device or user name that is itself a lowercase-hyphen word in a position no selector precedes; the step 1 capture and the `security-reviewer` pass check for one.
- **Long lock hold.** Up to five hours with five hung commands. The command cap of five and Stop bound it, and scheduled ticks wait it out as they do a long collect.
- **Large stdout in memory.** A full `computers list` on a large fleet is held in memory and then discarded, exactly as collect holds it. No new peak.
- **Parallel commands give few paths.** For the six interleaving commands, the slowest call's path is often unknown. The card says so; per-command totals still diagnose which command is slow.
- **jamf-cli PR #488 (unreleased) adds timed-out read retries.** It would add `retrying` lines and can run past a kind's limit. The parser already handles retry lines; the limit follows `callTimeout` when collect's limits change.

## Open questions for the owner

- **Q1.** Keep the Classic API root `JSSResource` as a fixed literal in stored paths, so a Classic
  call reads `/JSSResource/computers/{id}` instead of `/{id}/computers/{id}`? It is the one
  mixed-case segment the app's own commands produce, and it names no device. **Recommended:
  yes**, as an exact-match literal beside the lowercase-hyphen rule, after the
  `security-reviewer` pass agrees.

## Review resolution

The plan review of 2026-12-17 (tree 943e1e0f) found two MUST-FIX and two SHOULD-FIX items here,
and one CONSIDER. A first pass applied the four from a copy of the review cut off partway
through the run-start gate item; a second pass checked all five against the whole review
section and the tree. Changed:

- **MUST-FIX, D1 path templating.** The path rule is now default-deny, as the review gave it:
  keep only lowercase-hyphen words and `vN`; template the rest, and always template the segment
  after `id`, `name`, `serialnumber`, `udid`, `macaddress`, `username` or `email`. Keeping
  `JSSResource` readable is not in the review, so it is open question Q1, not built in. A
  `security-reviewer` pass is named for the parser before the PR. Testing and the path-segment
  risk follow. Still a hypothesis until step 1's live capture (P7).
- **MUST-FIX, Goals / D6 / step 6.** P10 now cites `ReportEngine.callTimeout(for:kindTimeout:)`
  (`Engine/ReportEngine.swift:2092-2102`): 180 s for server-health and deployment kinds. Goals,
  D6, step 6, the class 7 row and the #488 risk call it instead of `collectKindTimeout`, and a
  service test pins both limits.
- **SHOULD-FIX, D7.** The case is `CLICommand.timing(kind:profile:staleDays:)`; it derives the
  argv from the four matrices, so it cannot run an arbitrary command. `staleDays` is added to the
  review's `.timing(kind:profile:)` because the Pro matrix needs it
  (`collectCommandMatrix(profile:platformProfile:staleDays:)`, `Engine/ReportEngine.swift:3324-3326`).
  `Source.args` is dropped as no longer needed, and step 2 and the tests follow.
- **SHOULD-FIX, "The gate is checked twice" (class 4).** At run start the service re-checks
  `CollectRouter.runRefusal` (added P21), rebuilds the plan from the current config, and runs
  only ticked kinds still timeable in it. Second pass: a dropped kind was "reported as skipped"
  with no record value for it; the record gains outcome `skipped`, the card shows the rebuilt
  plan's reason, and the service test says so.
- **CONSIDER, step 1 (second pass).** The capture lines now use collect's own argv. The review
  said collect adds no `--no-input`; that holds for the Pro, Protect and School matrices, but the
  Security Cloud row carries it (`Engine/ReportEngine+SecurityCloud.swift:19`), so that line
  keeps it. The Pro computers line also used `--section GENERAL` where collect passes the
  joined `computerInventorySections`; it now passes the same list.
