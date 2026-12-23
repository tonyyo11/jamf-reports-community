# jamf-cli releases and what they changed for the app

Moved out of `CLAUDE.md` verbatim on 2026-12-08 so the always-loaded file holds rules only. Read the section for the area you change; add new notes for this area here, not to `CLAUDE.md`.

**Spec-derived command names (2.8.0).** jamf-cli 1.29.0 renamed its `pro` resources after
their OpenAPI tags; the old names warn on stderr until 2027-03-09 and the new ones exit 2 on
older binaries. Since 2.11 the runnable floor is 1.29.0, so the gate and the old literals are gone: `collectCommandMatrix` and the device scan's `statusItemsArguments` use only the 1.29 names (`device-enrollments`, `declarative-device-management`), and on-disk kind names (`device-enrollment-instances`, `ddm-status`) never change. `config add-profile` always gets `--no-verify` (onboarding, Reauthenticate, Add environments), so Save stays a local write and the Validate step's `ConnectionCheck`, which also checks the scope ID, remains the connection check. `collect` refuses a jamf-cli known to be older than the floor before any source runs (`ReportEngineError.jamfCLITooOld`, the `floorLine` text); an unknown version still runs.

**The `computers` alias (checked 2026-12-23).** jamf-cli 1.40.0 warns that
`computers-inventory` is a deprecated name that stops working after 2027-03-09. The app runs
`pro computers list`, another alias of `pro computer-inventory list`, and the 1.40.0 capture of
it shows no warning. `computers-inventory` in `SourceTimingParser` is the API path.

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
passes `-v` only in Source timing (`CLICommand.timing`), which reads those lines to time each
call without a proxy. New:
`protect threat-prevention-versions list` (alias `tpv`; the signature versions the tenant
publishes, newest first), collected since 2.13 as `protect-signature-versions` (see **Protect
sources added in 2.13**). Output shapes and exit codes of the commands the app runs are unchanged.
`school groups list` (user groups) is in this catalog; the app collects it as `school-user-groups`
and gates it at this version in `ReportEngine.minimumJamfCLI`, so an older or unknown jamf-cli
skips it with the `[skip]` line and Data Sources lists it with the floor.
The catalog (1,798 rows) adds that command's two rows and lists `--list-file` on 287; it is the
fixture since 2.13 (`commands-1.38.0.json`, replacing `commands-1.35.0.json`).

**v1.39.0 (2026-12-10) — Flag help text and shell completion.** No code change. Flag help on the
generated Pro and Platform commands now shows flags (`--section GENERAL --section HARDWARE`) where
it showed URL query strings (`section=GENERAL&section=HARDWARE`), and `--section` on the computer
and mobile device inventory commands completes its allowed values in the shell (jamf-cli #484);
`platform audit --actor` help says to pass the value as is. The app reads no help text and no
completion output. The other change bumps the Go MCP SDK used by `jamf-cli mcp`, which the app
does not run. No command or flag is renamed, and output shapes, exit codes and error wording of
the commands the app runs are unchanged. The catalog was not regenerated for this release: the
fixture stays `commands-1.38.0.json`.

**v1.40.0 (2026-12-22) — Timeout flags, a timed-out read is sent again, Jamf Pro 11.35.** No
command, flag, output shape or exit code the app runs changed; one behaviour needs a decision
(below). `--timeout` (`JAMF_CLI_TIMEOUT`, 10 s to 30 m, default 120 s) is how long one request
waits for the server to start answering; a write waits 200 s, or `--timeout` when that is longer.
`--timeout-retries` (`JAMF_CLI_TIMEOUT_RETRIES`, 0 to 5, default 2) is how many times a GET, HEAD
or OPTIONS that timed out is sent again, 5 s then 10 s later. A write is never sent again, and
neither is a page of an `--all` walk, which still halves its page size. Both flags apply to `pro`
and `platform` commands and the gateway-served `security` ones; Protect, School and Security
Cloud's direct commands keep their 60 s whole-request limit. Four things the app can see:
- The wait is per request, not per command, and covers only the response headers. A request that
  times out every time costs 3 x 120 s plus the 5 s and 10 s pauses, 375 s, before jamf-cli stops;
  a 429 or a 504 retry has a budget of its own and adds to that. The Platform client lost its
  whole-request limit, so a body that stalls after its headers is bounded by nothing but the
  caller's own limit (the Pro client already behaved so).
- Each retry prints one stderr line, `no answer to GET <path> after 2m0s; sending it again in 5s
  (retry 1 of 2)` (`--quiet` silences it). `StderrSignalWatcher` and
  `FailureCause.mentionsTimeout` look for other words and ignore it. Under `-v` the request line
  prints once, the notice follows, and the `<--` line carries only the last attempt's time;
  `SourceTimingParser` reads the notice (`parseNotice`), counts the retry on the call it names
  and adds the silence and the pause to `Call.retryWaitMs`, so the call's time (`elapsedMs`) runs
  from the first request line. The notice names the path without the query (`-v` of a paged
  read: the request has `?page=1&page-size=5`, the notice does not), so it attaches only when one
  open request has that method and path; with several (pages of one list, parallel reads of one
  path) it counts as an unread line, not a guess.
- A request that never answers still ends with exit 1 and the error `the server did not answer in
  time: ... timeout awaiting response headers after 2m0s`, so `FailureCause.serverTimeoutMarker`
  still matches. A read that answers on a later attempt exits 0.
- `CLIBridge.jamfCLIAllowedEnvKeys` passes only the proxy variables, so a `JAMF_CLI_TIMEOUT` in
  the user's shell never reaches a child. The app sets one thing itself: `JAMF_CLI_TIMEOUT_RETRIES=0`
  on a child whose own limit is under 375 s (`CLIBridge.limiting(retriesFor:in:)`), so a kill at
  180 s never lands in the middle of a retry; a collect kind, a backup and a call with no limit keep
  jamf-cli's two.

The app's limits against 375 s: the 60 min collect kind limit and the 2 h backup limit are far
above it, and the 60 s probes (`ConnectionCheck`, `JamfCLIProbe`, the token probe, the Security
Cloud check) end before jamf-cli's first 120 s, as before. Four 180 s limits do not:
`serverHealthTimeout` (server-health, deployment-health and `jamf-pro-version` calls, and Source
timing's call of them), `deviceCallTimeout` and `patchDefinitionTimeout` (per-device scan and
patch-definition calls) and `deviceDetailTimeout` (the `pro device` lookup). Their 180 s was
chosen so jamf-cli's own error, at 120 s, arrives first. With the retry the second attempt starts
at 125 s, so the app stops the call mid-retry: it is recorded as `exitCodeTimedOut` ("timed
out"), not as exit 1 with `FailureCause.serverTimeoutHint`. Both count as a timeout
for the streaks and the backoff. The app now sends `JAMF_CLI_TIMEOUT_RETRIES=0` (the variable,
since a jamf-cli older than 1.40 ignores an unknown variable and rejects an unknown flag) to every
child it stops sooner than 375 s, so jamf-cli's own error arrives at 120 s with its cause and a
person waiting on a device lookup does not wait 375 s. One seam decides:
`CLIBridge.limiting(retriesFor:in:)` (`Services/CLIBridge+RetryBudget.swift`), applied in
`CLIBridge.run`, `runAndCapture` and `JamfCLIProbe`, by the call's limit (below
`CLIBridge.jamfCLIRetryWaitCeiling`, 375 s), not by kind name, so a fifth short-limit call needs
nothing. The 60 s probes and `DefaultCLIExecutor`'s 60 s calls also fall under it, which changes
nothing since the app stops them before the first attempt ends. A collect kind (60 min) and a
backup (2 h) keep jamf-cli's two retries: a read that answers on its second attempt beats a
failed kind. `CLIBridgeRetryBudgetTests` and `CLIBridgeRetryBudgetScanTests` pin it.

Jamf Pro 11.35 and the Platform SDK 1.14.0 specs add 19 catalog rows (1,817) and drop none:
`pro action-logs` (list, get, devices), `pro directory-cache` (list, group, user),
`pro sso-flow-protocols` (list, patch), `pro remote-administration list`,
`pro team-viewer-remote-administration sessions-create` (the TeamViewer paths moved from
`/preview` to `/v1`), `security security-devices` (search, group, group-assignment) and
`platform audit list-transactions`. The only flag a catalog row gains is `--division-id` on
`pro groups list`; the other changed generated files are help text (`--section` and `--sort` now
show flags, as in 1.39.0). `pro backup` writes four more resource folders (`action-logs`,
`directory-cache`, `remote-administration`, `sso-flow-protocols`), which `CLIBridge.backup`
counts as files in `manifest.json` like any other, and `computer-inventory-collection-settings`
and `jamf-pro-account-preferences` lose their older-version fallback path in that backup. The
catalog fixture moved to `commands-1.40.0.json` with the action logs slice (1,817 rows, not 1,798),
and `CLIHelpContractTests` passes whole against it, so every command and flag the app builds
exists in 1.40.0. `pro backup` exits 1 both when it reached no server and when the sign-in was
refused; only its `WARNING: failed to list …` lines on stderr differ, and
`FailureCause.unreachableServerMarkers` reads them. `BackupRetryTests` holds the lines captured from
1.40.0: capture them again (an empty home folder, a made-up host, dummy credentials) when the floor
moves.
