# jamf-cli releases and what they changed for the app

Moved out of `CLAUDE.md` verbatim on 2026-12-08 so the always-loaded file holds rules only. Read the section for the area you change; add new notes for this area here, not to `CLAUDE.md`.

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
fixture stays `commands-1.38.0.json` and `.jamf-cli-tracked-version` stays at v1.38.0.
