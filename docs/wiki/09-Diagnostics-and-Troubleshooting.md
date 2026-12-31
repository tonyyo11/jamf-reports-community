# Diagnostics & Troubleshooting

Most likely failure modes, what they mean, and the recovery path. Walk this list before
opening an issue. The app's **Run History** screen streams full `jamf-cli` output for any
run the app itself scheduled or ran — a schedule built in the Automation screen, or a
manual Collect/Generate from the GUI. A `junco collect`, `generate`, `html` or `backup` run
(`jamf-reports`, its name before 3.0, works until 4.0)
records there as a `cli-collect`, `cli-generate`, `cli-html` or `cli-backup` run; the other CLI
commands (`check`, `device`) and your own cron/launchd wrapper around them do not appear
there, so use `log stream` (below) for those. Copy whichever output applies into an
issue if a failure is not listed here: use **Copy log** where there is one, and read the text and
remove names, hosts and IDs before you post it.

## Diagnostic bundle

To share diagnostics, build a redacted bundle from the app:
**Settings → Diagnostics → Generate diagnostic bundle now**.

It collects recent logs, the last few `summary.json` snapshots, `config.yaml` (its text
values reduced to their length), a
workspace tree listing, and version metadata into a zip under
`~/Library/Logs/JamfReports/diagnostics/<profile>/` (on this Mac only, never in the
workspace, which may be a shared folder), and reveals it in Finder. It removes the credentials and
device details the app recognizes. By default, the hostnames, serials, emails, phone numbers and
device names it recognizes are replaced with stable hash placeholders. The zip can still name
sheets, extension attributes, agents, baselines, schedules, Macs, internal hosts, files, and
folders, and it holds fleet figures. Read it before you post it. macOS's own sentence about a file
error is left out; the error's domain and code stay. Lines that 2.12 wrote do not mark that
sentence, so a bundle that holds them still holds it.

Only IPv4 addresses are removed. An IPv6 address, and the paths in the workspace tree listing,
stay visible, so review a bundle before you share it outside your organization. The full list of
what is removed is in
[Security & Operational Considerations](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations#diagnostic-bundle-redaction-scope).

To include how long your sources take to answer, time them first (jamf-cli 1.38.0 or later): on
**Data Sources**, tick up to five commands under **Source timing** (open **Choose commands**) and press the **Time** button. Each
runs once, read-only, and stops at the time limit a collect gives it; leaving the screen stops a
run. No collect starts while it runs. The result stays on this Mac and the next bundle includes the
last result that was saved, as `source-timing.json` (if the card says a run was not kept, the bundle
holds the one before it, or none): per call the method, a path with ids replaced by `{id}`, the integer
`page` and `page-size` values, the status, times and sizes, never the server name or any other query
value. A path keeps only what follows the server's last API root, and each product has its own: Jamf Pro
`/api`, `/uapi` and `/JSSResource`; Jamf School `/api`; Jamf Protect `/app` and `/graphql`, so a
Protect path starts at its last `/app` or `/graphql` word; Security Cloud starts at its last
version, keeping a `/risk` right before it (`/v1/login`, `/risk/v2/devices`), and a call with no
version starts at its last `/risk`. A
word that is another product's root, in front of the API, belongs to the server and is dropped, and
a call with none of its product's roots is stored as `/{id}`. A lowercase word after the root that is
not an id stays as it is. Each command that was started also names the jamf-cli
profile it ran as, shown as a `login-` placeholder when the bundle redacts and as written when it does not;
a command that was skipped, held or failed to start names none, and neither does a result saved by an
older version: the profile reads as unknown there.

The headless equivalent is `junco diagnostic-bundle --profile <profile>` (see
[Command Line](https://github.com/tonyyo11/jamf-reports-community/wiki/07-Command-Line)) — same redaction, no GUI required.

## Logging

Every action logs through the unified `os.Logger` under subsystem
`com.github.tonyyo11.jamf-reports-community`, split across eight categories — `cli`,
`collect`, `report`, `auth`, `schedule`, `webhook`, `platform`, `ui` — so you can filter
to the area you care about in Console.app or the in-app viewer.

**Settings → Logging** shows how logging is set for the app and recent entries:

- **Configuration profile** — whether a profile sets logging for Junco, and whether it
  keeps verbose (`debug`/`info`) entries and private values. Without one, the OS keeps only
  `notice` and above, and interpolated values stay `<private>`.
- **Reveal MDM profile** — reveals the bundled `JamfReports-Debug-Logging.mobileconfig`
  (keeps verbose entries; never `Enable-Private-Data`) for deployment through Jamf.
- **One Mac** — a copyable command for an administrator:
  `sudo log config --subsystem com.github.tonyyo11.jamf-reports-community --mode "level:debug,persist:debug"`,
  and `--reset` in place of `--mode …` to return to the default.
- **Log viewer** — a snapshot of this session's entries, filterable by minimum level, time
  window, and free-text search. **Export** writes a redacted copy.

Earlier builds had **Persist verbose logs** and **Reveal private values** switches. They wrote a
per-user file macOS does not read for logging settings, so they are gone.

To watch logs
live in Terminal:

```bash
log stream --predicate 'subsystem == "com.github.tonyyo11.jamf-reports-community"' --level debug
```

Or open Console.app and filter on the subsystem.

### Legacy cleanup log

From 3.0 the app cleans up files earlier versions left on this Mac, outside every workspace.
The background item does it after its scheduled runs, and the app does it when it opens. Each
cleanup that changes something adds one line with counts, never file contents, to
`~/Library/Logs/JamfReports/legacy-cleanup.log` (readable by your user account only, emptied
when it passes 1 MB). A cleanup that keeps failing writes its line at most once a day.

- **Archived schedule files.** Versions 2.2 to 2.9 archived retired schedule files into
  `_archived-launchagents` in the workspaces folder. Each is copied to
  `~/Library/Application Support/JamfReports/archived-launchagents/` with any webhook address
  removed, and is removed from the old folder only once the copy holds the same bytes. A file of
  the same name with other contents is kept, and the new copy gets a numbered name (`-2`, `-3`).
  On a synced or shared workspaces folder the files stay where they are, with the webhook
  address removed. The old folder is removed only when it is empty.
- **Old launchd log folders.** Before 2.8, each schedule had launchd write its output to
  `~/Library/Logs/JamfReports/<schedule label>/` (`stdout.log` and `stderr.log`, with no size
  limit). Checked once a day, such a folder moves to the Trash, unread, once that schedule's
  file is gone from
  `~/Library/LaunchAgents`, launchd confirms the schedule is no longer loaded, and no schedule
  file left there writes into the folder. A folder holding anything besides those two files
  stays. While a schedule file there cannot be read, or launchd
  does not answer, every folder stays. `diagnostics/`, `crash_*.log` and `legacy-cleanup.log`
  are never touched. To get one back, take it out of the Trash.
- **Folder permissions.** Each workspace folder and the app's own `_archive`,
  `_archived-launchagents`, `_fleet-reports` and `_merged` folders in the workspaces folder are
  made readable by your user account only, with their contents. Other folders, such as your own
  `_notes`, are not touched. The line counts the files and folders changed and any it could not
  change.

The diagnostic bundle includes this log, redacted like a shared log.

## Surfaced errors

Operation failures (collect, refresh, generate, backup) and `jamf-cli` exit codes are
translated into a plain-language cause and remediation rather than a raw error string — for
example, a `401` surfaces as "authentication failed (401) — re-authenticate this profile
from Data Sources." Dashboards that read a snapshot which exists but cannot be parsed show a
distinct **error state with a Retry**, separate from the normal "no data collected yet"
empty state.

## Config Doctor

The Health Audit screen runs the **Config Doctor** — checks that surface
misconfiguration and data-quality issues that would otherwise fail silently.

**Alerts.** When `alerts:` is present in `config.yaml`:

- A malformed rule (unknown metric, unknown comparison, or a missing/non-finite/negative
  threshold) shows as an error naming the rule; the rule is dropped from evaluation rather
  than breaking the whole config.
- `alerts.enabled: true` with no usable webhook (`notify.enabled: true` and an `https://`
  `notify.url`) shows a warning — alerts are configured but cannot be delivered.
- `alerts.rules` with `alerts.enabled` not set shows a warning: no alert is sent until it is
  true, though `below` and `above` rules still set the levels the Overview's issues use.

**Data accuracy.** A family of checks that runs whenever the relevant inputs are present:

- **EA parse health** — flags a custom EA column whose values parse below 90% against its
  configured type, and shows the most common unparseable value shape (letters and digits
  masked, never the real value).
- **Device-count reconciliation** — compares device counts across the cached `computers`
  snapshot and `ea-results`, and warns when the two disagree by more than 10%.
- **EA coverage drift** — compares each EA's device-coverage percentage between the two
  newest `ea-results` snapshot days and warns when one drops more than 15 points. When
  fewer than two comparable days have been collected, the doctor reports "EA coverage
  drift unavailable" rather than a false "stable" result.

**Workspace and storage.** Where the workspace lives, whether it is reachable and
writable, which layout is in effect (reports published to a shared folder, or the whole
workspace shared), and — on a shared workspace — which other Macs write there, when each
last collected, whether their clocks and app versions agree, and any leftover claim or
sync-conflict file.

**Workspace continuity.** Two suggestions for a workspace that is fine but not the one you
expected:

- **More history for this profile exists in another folder** — naming the folder and how
  many daily summaries are in each. Moving the workspace does not move existing data, so
  everything looks empty because it is; the old history is still there, just not being
  read.
- **Settings here are defaults** — this workspace is new, so custom
  extension attributes and thresholds are defaults rather than anything you set
  previously.

Both are suggestions rather than failures, and both stay quiet once the workspace has
history. Only failures reach a scheduled run's log, so neither can turn a healthy run red.

**Hand-edited values.** Warns for each key the app does not read (with the nearest known
key), each line the reader skipped (by line number), and each value you typed that was
replaced, clamped or ignored, saying what the app uses instead; keys it reads that nothing
uses are suggestions. Security policy values it could not read are named with the level
used. These are warnings, never failures, so a typo cannot turn a healthy scheduled run
red.

The same checks run headlessly as `junco check` (and `check --json` for a CI gate)
— see [Command Line](https://github.com/tonyyo11/jamf-reports-community/wiki/07-Command-Line).

## Common failure modes

**`jamf-cli: command not found` / "jamf-cli not detected".** The binary is not installed
or not on the GUI app's `PATH` (Apple-silicon Homebrew installs under `/opt/homebrew`,
not always inherited by apps launched from Finder).

```bash
brew install Jamf-Concepts/tap/jamf-cli
which jamf-cli
```

The app falls back to cached-snapshot mode when jamf-cli is absent and shows a
notice.

**`401 Unauthorized` / token expired.** The OAuth token jamf-cli stored has
expired or been revoked. Re-authenticate from **Data Sources → Connection
health → Update credentials…**, or in Terminal, naming the profile (without
`--profile-name` jamf-cli creates a profile called `default` rather than renewing yours):

```bash
jamf-cli pro setup --url https://your-instance.jamfcloud.com --profile-name <your profile>
```

For a Jamf Platform API profile, use **Update credentials…**, which also checks
the environment or tenant ID, or run `jamf-cli platform setup --profile-name <your profile>`.
A profile on the retired `apigw.jamf.com` host is refused by jamf-cli before any request;
re-run setup with your `us`, `eu` or `apac` `api.jamfcloud.com` host. A Jamf Account integration is valid for six
months; an expired one needs a replacement in Jamf Account first.

**"could not reach the server (network, VPN or DNS)".** The **Generate** sheet and the token
line in **Settings** show this when the server did not answer: a DNS, connection or certificate
failure, or a sign-in request with no reply. The setup check for Jamf School and Jamf Protect
shows it for a DNS, connection or certificate failure. **Add connection** and a connection's ID
check name this cause too, or say instead that the login keychain is locked: then unlock it (open Keychain Access, or run
`security unlock-keychain`) and try again. In both cases your credentials were not checked, so do
not replace them first. For a server that did not answer, check the network, VPN, proxy, server URL
and certificates, then try again. A setup check that gets no answer in 60 seconds says instead that the credentials were
not checked, and carries on.

**Profile name rejected.** The app uses any name jamf-cli accepts (spaces, dots, accented
letters and punctuation included) except one with a line break or tab, one that starts or ends
with a space, or a very long one. jamf-cli has no rename command, so for an existing jamf-cli
profile with such a name, add the same connection again under another name
(`jamf-cli config add-profile <name>`) and remove the old one. A character a folder name can't
hold appears encoded in the workspace folder's name: `a/b` uses the folder `a%2Fb`. Two
profiles whose names differ only by letter case (`Prod` and `prod`, or `Zürich` and `zürich`)
would share one workspace folder on a
case-insensitive volume, so the app uses only one of them: the one that already has a
workspace, or else the lowercase spelling. The first-launch setup screen and Settings →
Connections show which profile is skipped and why, and choosing it from the profile menu says
so. The workspace folder's name is the identity (`jamf_cli.profile` never chooses the profile), so
if a workspace folder belongs to an older spelling of the same server (for example after
re-adding `prod` as `Prod`), use the profile spelling that matches the existing folder, or
rename the folder to the new spelling while the app is closed.

**`no space left on device` / workspace size warning.** Scan-tier inventory archives
accumulate. Check usage and lower `output.keep_latest_runs` in `config.yaml`:

```bash
du -sh ~/Jamf-Reports/<profile>/*
```

**The health strip says a data source is failing or behind.** The strip across the top of
every screen reports a source that failed two or more consecutive collects, or whose last
success is past three times its tier cadence. Press **Collect now** to re-collect just the
tiers behind it, and read the run log in Run History for jamf-cli's own message — a
non-zero exit is reported with its cause, not as a bare number. Sources whose last failure
was a usage/credentials error (exit 2) or a policy refusal (exit 8) stay listed but are
never retried automatically, because they fail identically every time. A separate
**Needs attention** entry is something you have to act on. Most are warnings a run logged
(a rejected webhook, a skipped or incomplete Jamf Protect backup, a Jamf School collect
with no devices, saved data a report could not read, a large Fleet Drift change, or a
mobile device list that could not be saved). The app also lists a scheduled Jamf Pro
backup that has stopped, a workspace where no backup schedule has a time it can read (delete
the schedule and add it again), and a scheduled workspace that nothing can run for. Its button
opens Automation, Backups, Run History or Config Doctor, whichever holds the fix. It
clears once the next run's check passes or the cause is put right; one about unread data
clears only when a later report reads that data or finds no file. The one about the extension attribute files is an exception: with no custom extension
attributes left in `config.yaml`, the next Jamf Pro workbook clears it without reading them.
**Dismiss** hides the items the strip names, three at most, on this Mac; the others
are named next. A hidden item comes back
when it clears and returns. The unreadable schedule time and the workspace that nothing can run
for also come back when what they are about changes.
A stopped backup's item stays hidden while the same backup is still the
newest one kept and the schedule runs as often: more failed runs do not bring it back. It
returns after a newer backup has been kept and the backups stop again. With none kept at all, it
returns four hours after the schedule's next start, if that run keeps none either. See
[Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).

**A run says `[partial]`.** The run completed but did not refresh everything: at least one
source served cached data, the run stood down for another Mac on a shared workspace, or
the day's summary could not be written. The line names which.

**"A scheduled run is in progress".** A background run holds the lock the app takes for
every collect it starts. Wait for it to finish, then try again. Refresh and Collect now instead
ask the run to stop at its next source and wait for it, for up to 30 minutes, and stop waiting if
you switch workspace or turn on demo mode.

**"A refresh is already running".** The app runs one collect at a time, for every profile, so
a second Refresh, Collect now, scan prompt, Generate with fresh data or first collect is turned
away rather than started beside the first, which would double the load on the Jamf server. The
status bar names the collect that is running, except in demo mode. Wait for it to finish, then
try again; nothing is queued, and the click leaves no Run History entry.

**"jamf-cli is being updated".** An update of jamf-cli holds the same lock as a collect, so
neither starts while the other runs and the binary never changes under a collect. Updating from
Settings while a refresh or a scheduled run is going says so and changes nothing; update again
when it finishes.

**The top of a run log says what it will collect.** Every run log starts with `[plan]` lines:
the sources it will fetch (`[plan] profile <name> — collecting N sources: …`), the ones it
leaves alone grouped by reason (`jamf_cli.collect_skip`, a Platform API profile required, tier
not selected, not due, and so on), and whether the per-device scan runs. Each skipped source
still has its own `[skip]` line with the detail, such as when it last ran.

**A run in Run History says Running.** A run whose log has no exit line yet and is still being
written shows a RUNNING pill; press Refresh to update it. A run with no exit line that nothing
is writing any more (the Mac slept through it, or the app was quit) shows WARN, as before. Rows
are dated at the run's start.

**"Refresh finished with warnings".** The collect exited 0 but a source did not land. The toast is
amber, not red, and stays until you dismiss it, switch workspaces or demo mode, or a newer warning
or failure takes its place. Run History has the `[partial]` line under
"Manual collect"; if the run could not be recorded the toast says Settings → Logging instead.

**"config.yaml changed on disk since this screen loaded it".** The file changed after the
Config screen loaded it, so the save was refused. Reload on the Config screen, then repeat
your edit.

**`[skip]` lines in run output.** A sub-step skipped because the cached data it needed
was stale or absent. Normal in the first day after enabling schedules. If `[skip]` lines
persist, force a collection — in the app, "Run now" on a `jamf-cli-full` schedule.

**Health Audit shows red EAs.** A Custom EA's `column:` value does not match the name
`jamf-cli` returns (renamed in Jamf Pro, trailing whitespace, or deleted). Fix the
`column:` value in the Config screen's Custom EAs tab, or remove the EA and add it again
with **Adopt EAs** (Extension Attributes or Data Sources), which lists the names jamf-cli
collected. The EA Warnings sheet in the workbook says whether such an EA is missing from Jamf
Pro or defined there with no values collected, and Config Doctor reports the same.

**Data Sources shows zero devices.** Cached JSON exists but the active profile points at
a different `data_dir`, or the profile was switched without a refresh. Confirm the
sidebar profile chip, check `jamf_cli.data_dir` in `config.yaml`, and regenerate.

**"jamf_cli.data_dir is not used on this Mac".** The folder that setting names breaks a path
rule, and collects for that workspace stop. The sidebar says **Data folder not read** where it
would give the last sync. Overview, Health Audit, Devices, Offline Outreach, OS Updates, Patch
Compliance and DDM Blueprints say the folder is not used, and **Run Audit** and **Analyze Groups**
are off. Config Doctor's `jamf_cli.data_dir` row gives the reason. A Jamf School or Protect-only
workspace, and one with Health Audit hidden, has no Config Doctor: the top of **Data Sources** gives
the reason and the remedy. A usable folder is a path inside the workspace, or an absolute path with
`output.allow_absolute_paths: true`; folders reserved by macOS or holding credentials are always
refused. The app has no field for this setting yet, so whoever set it in `config.yaml`, or in a
shared workspace's file, corrects it there. The same row shows for a line that is typed and not read
as typed, and gives its number. Correct that line in `config.yaml` before you save anything on the
Config screen. On a shared workspace where the absolute-path setting
has not been confirmed on this Mac, **Confirm** on Config Doctor settles it. After the line is
corrected, **Refresh** (⌘R) on **Data Sources**, or on Health Audit with its **Health Audit** or
**Group Hygiene** view showing, reads the folder again. On Health Audit it also starts a new run.

**"config.yaml could not be read, so the data folder is not known".** The same screens say this when
the file itself cannot be read. Config Doctor then reports the file instead and has no
`jamf_cli.data_dir` row; repair what it names. Without Config Doctor, the top of Data Sources says
that the file could not be read.

**"this login sees N of M managed computers".** The jamf-cli login belongs to a Jamf Pro user
account limited to some sites, so lists and reports cover only those sites. Use an API client
(a Platform API or OAuth2 profile) or an account with access to every site. Config Doctor
lists it as `accuracy.site_scope`.

**"Jamf Pro commands are refused" in a Protect-only workspace.** A workspace whose `profiles:`
block has only `protect` collects Jamf Protect alone. Backups, audits and device lookups are
Jamf Pro commands and refuse it. Add a Jamf Pro profile to a workspace that needs them.

**A Platform API or Jamf Protect profile waits for Confirm.** On a shared workspace, a
`profiles.platform` or `profiles.protect` another Mac wrote is not used on this Mac until you
confirm it: Data Sources shows a pill on the Environment card, and Config Doctor has a row with
a Confirm button.

**"The workspace's folder cannot be listed".** This Mac cannot list the workspace's folder, or the
one it is in. Shared settings it cannot check use their safe values, so reports and data go to the
workspace's own folders and no old snapshots are cleaned up. Give your account permission to read
both folders. It ends by itself when the folder lists again. `junco check` reports it as
`shared.folder`. See [Security](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations).

**A merge shows a Resume banner.** The app quit or a step failed part way through merging two
workspaces. Data Sources › Environment card › **Resume** continues from where it stopped;
**Start over** sets the unfinished merge aside. Nothing is deleted either way.

**"Jamf Pro not backed up".** On storage other Macs reach, the Jamf Pro part of a backup is a
per-workspace choice. Choose **Back up Jamf Pro in this folder** on the Backups screen, or set
`backup.pro_on_synced_storage`.

**"The backups folder is not available" or "cannot be read".** The Backups screen says the first
when this Mac cannot reach the folder, as with a share that is not mounted. It says the second
when `backups` is a link, is not a folder or may not be opened by this Mac: no backup can be kept
there, so make it an ordinary folder this Mac can open. **Refresh** looks again. Config Doctor
names the second too, where a backup schedule on this Mac covers the workspace and a Jamf Pro
backup is expected.

**A custom EA sheet is empty or missing.** Custom EA sheets are built from the extension
attribute values jamf-cli collected, not from a CSV (retired in 2.11). Run a collect, then
check the EA Warnings sheet and the Extension Attributes screen: the EA's name must match
the name Jamf Pro shows.

**`csv-inbox` folder.** Reports no longer read it (2.11). Config Doctor suggests deleting the
folder when it still holds files; files already in it are left alone.

**Notarization warning on first launch.** A local build is ad-hoc signed, not
Developer-ID notarized. Right-click the app in Finder, choose Open, and confirm — macOS
remembers the choice.

**"… already points to …, so it was left alone".** **Install command-line tool** replaces only a
link this app made. Look at what is there with
`ls -l /usr/local/bin/junco /usr/local/bin/jamf-reports`. If you do not want the link the message
names, remove it with `sudo rm` and its full path, then install again.

## jamf-cli exit codes

`jamf-cli` returns a typed exit code; the app reacts accordingly:

| Code | Meaning | Handling |
|---|---|---|
| 0 | Success | Continue |
| 1 | General error (network, unexpected) | Warn; use cached data |
| 2 | Bad flags / missing args | Caller bug — logged as an error |
| 3 | Unauthorized (HTTP 401) | Hard fail — re-authenticate |
| 4 | Not found (HTTP 404) | Warn; use cached data |
| 5 | Permission denied (HTTP 403) | Warn; use cached data |
| 6 | Rate limited (HTTP 429) | Warn; use cached data |
| 7 | Partial failure (jamf-cli v1.19+) | Some sub-operations failed but the successful subset's JSON is saved, with a warning |
| 8 | Refused by policy (jamf-cli v1.28+) | The command is outside what this profile's API publishes — warn, keep the source visible, never retry automatically |

Only an unauthorized result (3) aborts a run. Everything else falls back to the most
recent cached snapshot.

Exit 8 means the command was correct but this profile cannot serve it: a Jamf Pro or
Classic command on a Platform gateway profile, or a Platform-only command on an instance
profile. The remedy is a different profile, not another attempt, so the automatic
re-collect leaves that source alone. `jamf-cli commands -o json` lists what the binary in
hand refuses.

### App-level exit codes (junco CLI)

The `junco` command-line tool also returns its own exit codes:

| Code | Meaning |
|---|---|
| 0 | ok, or a scheduled run skipped on purpose |
| 1 | failed, a collect where no source landed included |
| 7 | partial: some sources, sheets, the CSV folder that `--csv-folder` asked for or a scheduled backup's Protect part did not land; what landed is written |
| 75 | Not run — a collect, a report or a scheduled run on this Mac holds the lock. Run it again when that finishes. |

The full table, `backup`'s pass-through codes included, is in
[Command Line](https://github.com/tonyyo11/jamf-reports-community/wiki/07-Command-Line#exit-codes).

Collecting and writing reports share one lock on each Mac, so they never overlap. If you
run `junco collect`, `generate`, `html` or `backup`, or `--scheduled-run`, while the
app or the background item is collecting or writing a report, the command prints one line
and exits 75 without doing anything.

## Report integrity envelope

The workbook, the Jamf School workbook and HTML reports carry a SHA-256 fingerprint, so a recipient
can check that the file still matches it. Anyone who can change the report can write a matching
fingerprint, so a match holds only if you trust where the fingerprint came from.

- **XLSX** — the workbook and the Jamf School workbook are each written with a
  `<basename>.xlsx.sha256` sidecar in `shasum -a 256` format. Verify with
  `shasum -a 256 -c <file>.xlsx.sha256`.
- **HTML** — the report embeds a `report-sha256` `<meta>` tag and a visible verification
  footer; the footer documents how to recompute and check the digest.

In the app, the Generate sheet shows a shortened fingerprint when a run ends, with a button that
copies all of it. Overview's "Report generated" notice shows the shortened one too, except when the
report was written without some of its data: the notice then says that instead. For the Jamf School
workbook, see its `.sha256` file.

- **Run manifest** — every generate run also writes `<name>.manifest.json` beside its files:
  the size and SHA-256 of each file it made. With `output.timestamp_authority` set to an
  `https://` RFC 3161 address, the manifest's SHA-256 is timestamped and the reply saved as
  `<name>.tsr`. `junco verify <manifest>` rechecks every file and the timestamp; see
  [Command Line](https://github.com/tonyyo11/jamf-reports-community/wiki/07-Command-Line).

**Cached snapshots.** Separately, when `jamf_cli.require_manifest: true`, most of the raw Jamf Pro
JSON snapshots a collect saves are recorded in a SHA-256 `manifest.json` in their kind folder. The
check covers most snapshots of a Jamf Pro collect, and none from Jamf School, Jamf Protect or Jamf
Security Cloud. Health Audit checks the newest snapshot of each kind and gives it one of five
states: `verified` (hash matches), `mismatch` (hash does not match — the file differs from what was
recorded, which can mean tampering, damage or a sync collision), `omitted` (the manifest exists but
does not list this file), `corrupt` (the manifest itself is unparseable), or
`absent` (no manifest exists — legacy snapshots, the file was collected before `require_manifest`
was turned on, or the check does not cover that kind). A manifest write failure does not fail the
collect — it appears as a `[warn]` line in Run History naming the affected kind, and that snapshot's
checksum is not saved. The snapshot then usually reads as `omitted` or `absent`. If it replaced a
file of the same name, the old file's checksum is still on record, so it reads as a `mismatch`
unless the two files are the same.
