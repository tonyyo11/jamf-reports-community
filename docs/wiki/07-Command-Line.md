# Command Line

The app ships an included command-line interface, `junco`; `jamf-reports`, its name
before 3.0, keeps working until 4.0. It is the same
binary as the GUI — when you run it with a recognized subcommand it executes
headlessly; with no arguments it opens the app. An unknown first word (one not
starting with `-`) prints an error and exits non-zero; a flag the system adds
(`-psn_…`) still opens the app. The CLI uses the native Swift report engine, so its
output matches what the app produces.

Use it to script report generation, collect snapshots on a schedule of your own,
or wire report generation into other automation.

## Installing the `junco` command

Open **Settings → Command-line tool → Install command-line tool**. The app links
itself into `/usr/local/bin/junco` and `/usr/local/bin/jamf-reports` (on the default
`PATH`). Each name is handled on its own, so one that belongs to another tool is left
alone and the other is still made.

The app must be in `/Applications`, because every account on the Mac runs what that name points at.
From anywhere else the button makes no link and shows no command, and says to move `Junco.app`
there first. On a Mac that several people use, or one under management, install the app with the
package before installing the command.

The app never uses administrator rights. If `/usr/local/bin` isn't writable by
your account, the button shows the exact command to run yourself, one line with a part
for each name, for example:

```sh
sudo mkdir -p '/usr/local/bin' && sudo ln -sn '/Applications/Junco.app/Contents/MacOS/Junco' '/usr/local/bin/junco'; sudo mkdir -p '/usr/local/bin' && sudo ln -sn '/Applications/Junco.app/Contents/MacOS/Junco' '/usr/local/bin/jamf-reports'
```

The app replaces only a link of its own. Anything else at either name is left alone,
and the app says so. It also says when another `junco` or `jamf-reports` may run instead of
the new link: it looks in `/opt/homebrew/bin`, `/opt/homebrew/sbin`, `~/.local/bin` and
`~/bin`, which shell setups often put ahead, then along the system path.

Open a new Terminal window afterward so the updated `PATH` takes effect, then:

```sh
junco --help
```

If Settings reports a different name or a full path as installed, use that in place of `junco`:
a name that belongs to another tool is left alone.

## Commands

Every command operates on a workspace **profile** (the same profiles the app
manages under `~/Jamf-Reports/<profile>/`), except `scaffold`, which writes a
standalone `config.yaml` (its `--csv` is optional — see below).

To point one command at a different workspaces folder than the app's Settings →
Workspace location, use `JRC_WORKSPACES_ROOT`:

```sh
JRC_WORKSPACES_ROOT="$HOME/Library/CloudStorage/OneDrive-Contoso/Team/Junco" \
  junco check --profile prod
```

The CLI, the app and its scheduled runs all read the Settings → Workspace location
setting, so the variable is needed only to point one command at a different folder. A
configuration profile that sets the workspace location wins over the variable (see
[Managed Preferences](https://github.com/tonyyo11/jamf-reports-community/wiki/14-Managed-Preferences)).

`--profile` takes the jamf-cli profile name exactly as jamf-cli spells it. Quote a
name with spaces or shell characters (`--profile 'Acme Prod'`), and join a name that
starts with `-` with an equals sign (`--profile=-lab`), since a separate value that
starts with `-` reads as another option. In `--exclude` lists, write a comma inside a
name as `%2C` and a percent sign as `%25`.

| Command | What it does | Key options |
|---------|--------------|-------------|
| `generate` | Generate an `.xlsx` workbook from cached snapshots (and the HTML report beside it when `html.with_workbook` is `true`); a Jamf School workspace gets the School workbook | `--profile`, `--output <path>`, `--template <id>`, `--csv-folder` |
| `collect` | Collect fresh `jamf-cli` snapshots (Jamf Pro, Jamf School, and Jamf Protect when connected) | `--profile`, `--tiers refresh,inventory,scan`, `--force` |
| `html` | Generate the self-contained HTML report (the Full Instance layout: figures and attention list first, collapsed detail groups, audit appendix); refuses a Jamf School workspace | `--profile`, `--output <path>` |
| `backup` | Back up Jamf Pro config objects (`jamf-cli pro backup`), and Jamf Protect's (`jamf-cli protect backup`) when the workspace has Protect connected and is not on shared storage; a Jamf School workspace with Protect backs up Protect alone. On storage other Macs reach, the Jamf Pro part runs only when `backup.pro_on_synced_storage: true` was chosen | `--profile` |
| `scaffold` | Write a minimal jamf-cli-only `config.yaml`; with a Jamf Pro CSV export, also add its extra columns as `custom_eas` (read once) | `--csv <path>` (optional), `--out <path>` |
| `check` | Run every config, data-accuracy and workspace check, with a fix for each finding | `--profile`, `--json` |
| `capabilities` | Report which `jamf-cli` commands are available | `--json` |
| `diagnostic-bundle` | Build a diagnostic zip; recognized credentials and device details are replaced | `--profile` |
| `device` | Print one device's detail JSON (Jamf Pro profiles only) | `--profile`, `--id <serial-or-id>` |
| `school-check` | Validate a Jamf School workspace; refuses a profile that is not one | `--profile` |
| `schedules` | List, add, remove, or run hand-built schedules (managed ones come from the Automation policy and are not editable here) | `list`, `add …`, `remove <label>`, `run <label>` |
| `treat-as-shared` | List what this Mac would hold if it treated a workspace as shared, for a folder the app cannot see is shared (File Sharing from this Mac, a sync tool with no marker); saves this Mac's first pin only with `--apply`, and changes nothing in `config.yaml`; with `--undo` it lists what removing that pin releases and, with `--apply`, removes it only when no held value would take effect (review those in Config Doctor), for a folder the app does not see as shared | `--profile`, `--apply`, `--undo` |
| `verify` | Check a report run's manifest: every file's size and SHA-256, and the RFC 3161 timestamp beside it when there is one; exits `1` when anything differs | `<stem>.manifest.json`, `--signer-sha256 <hex>` |

`diagnostic-bundle` prints the zip's path on standard output, and on standard error: "The zip can
still name Macs, internal hosts, files and other things in your organization. Read it before you
post it."

### Gating a job on config health

`check` runs every validation the app has, not just "does `config.yaml` parse":
baselines pointing at extension attributes
nobody collects, tracked extension attributes with no collected values, malformed alert rules, data accuracy, and the state of the
workspace folder — including whether more history for the profile sits in
another folder, and whether this is a new workspace still on default settings.
On a shared workspace it also lists the other Macs writing there. Each finding
carries a concrete fix.

`check --json` emits the same findings as a structured document. `passed` and the
exit code always agree, so either can drive a CI step or a monitoring probe:

```sh
junco check --profile prod --json > check.json || echo "config needs attention"
```

The document carries `profile`, `passed`, a `counts` object
(`pass`, `suggest`, `warn`, `fail`), and a `findings` array whose entries have
`id`, `severity`, `title`, `detail`, the same `fix` text a human sees, and `reason`, which is
`null` except on the `automation.background_item` finding (see
[Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro)).
When something that lists names to hide (a workspaces folder or a file) could not be read, or
there are more than 200 workspaces, the document also carries `notes`, saying why some names
may not be hidden; the text output of `check`,
`school-check` and `treat-as-shared` prints the same as a `[warn]` line.

`check`, `check --json` and `school-check` hide what the app knows to hide in what they print:

- passwords, tokens and keys, private keys included;
- webhook URLs;
- the Jamf hosts the app knows, a proxy's host, and the webhook and time-stamp authority hosts
  from `config.yaml` or this Mac's saved settings;
- the host in a web address, and `jamfcloud` names;
- environment and tenant IDs;
- the workspace's other jamf-cli logins, the prefix its report files start with and the profile
  name inside a schedule's label;
- the other workspaces' names, and the other Macs' names that a shared workspace's rows print;
- the user name in a home folder path, the organization part of a synced folder's name and the
  folder names in folder warnings;
- email addresses, IPv4 addresses, phone numbers and serial numbers;
- macOS's own file-error sentences, cut to the error code.

This hides the common forms, not every secret. A name it cannot tell from any other word, such as
an extension attribute called `Payroll`, stays readable in the `id` and in the title, so read the
output before you keep it in a CI log or paste it into an issue. `treat-as-shared` lists values
from `config.yaml` for you to review, so read its output before you share it.

A finding's `id` keeps its fixed words (`shared_config.drift`) and hides the name it is about, an
extension attribute, security agent or baseline name, when the app knows to hide that name. The
placeholder that takes its place is new on every run, on purpose: two outputs shared apart cannot
be matched to one name. The fixed words name a kind of finding, not one finding: two Boolean
extension attributes both give `custom_ea.<name>.true_value`. A script that picks findings by kind
matches on the `id`'s fixed words, and cannot tell two findings of one kind apart by their `id`.

Only genuine failures set a non-zero exit. Warnings are reported but do not fail
the run — a warning is something to look at, not a reason to break a pipeline.
Scheduled runs record failing checks in their own run log too, so a run that
collected happily against a broken config does not look clean in Run History.


Run `junco help <command>` (or `junco <command> --help`) for the
full option list of any command.

A few behaviors worth knowing:

- With `html.with_workbook: true` in `config.yaml`, `generate` also writes the HTML report
  beside the workbook, with the same name and a `.html` extension and the template's HTML
  sections. The HTML report's own log lines print before the workbook path, which stays the
  last line on stdout. If the HTML report cannot be written, that alone does not change the
  exit code: the workbook is kept and a `[warn] HTML report not written: …` line goes to stderr. An HTML report
  that is written without a damaged computers list, the audit or,
  in a report with the **Audit findings** section, its Platform API checks, the
  patch or update device failure scan or, in a Jamf Protect only workspace, a
  Protect file makes `generate` exit `7`, even when
  every tab of the workbook is whole; another file it cannot read, such as the
  newest daily summary, does not. The `[partial]` line says that the lines above name what is
  missing. The Full Instance, Compliance and Security Posture templates have the **Audit
  findings** section, and so does Custom with the Audit Summary tab; Executive does not. A
  workbook's Audit Summary tab counts the Platform API checks in any template. `html` is a separate command and always writes one HTML report.
- `generate --csv-folder` (or `output.csv_folder: true` in `config.yaml`, which scheduled runs
  follow) also writes one CSV per workbook tab into a folder beside the workbook, named like
  it with `_csv` added. It holds the rows the workbook tabs hold, honours `sheets.only`,
  `skip` and `order`, and moves to the archive with its workbook. A failure prints a
  `[warn] CSV folder not written: …` line and leaves the workbook as it is. With `--csv-folder`
  the run is then partial and exits `7` (2.12 exited `0`); with only the setting, that
  failure does not make the run partial.
- Every workbook run (`generate`, the app, a schedule) and every Generate run in the app also
  writes `<name>.manifest.json`, named after the workbook (else the run's first file): the size
  and SHA-256 of the workbook, its HTML report, each CSV in its CSV folder, and the HTML, PDF
  and CSV formats the Generate run wrote with it. Chart PNGs and the period and fleet reports
  are not listed; `junco html` and the Reports screen's PDF and CSV exports write a
  manifest for their one file. `junco verify <manifest>` prints `OK`, `CHANGED`, `MISSING` or
  `UNREADABLE` for each, `EXTRA` for a file added to a listed folder (Finder's `.DS_Store`
  excepted) and for a file named after the run that the manifest leaves out (a workbook, an
  HTML or PDF, a CSV folder), and exits `1` unless all match. A manifest that lists no files
  fails. With `output.timestamp_authority: "https://…"`
  the manifest's SHA-256, a random nonce and fixed request headers (`User-Agent: Junco`)
  are sent to that RFC 3161 time-stamp authority, nothing else, and its signed reply saved as
  `<name>.tsr`; `verify` then checks the reply signs this manifest and prints the authority's
  time, its certificate's SHA-256 fingerprint and whether this Mac trusts its certificate
  chain, then a note that the timestamp shows the manifest existed by that time, not who wrote
  it: a public authority signs any file for anyone. It warns when the authority's time is more
  than five minutes from the time the manifest says it was written, which points to a run
  sealed again later. Compare that fingerprint with the one the authority publishes: a self-signed
  certificate can name itself anything. With no `.tsr`, or an untrusted chain, `verify` adds a
  note: anyone who can write the folder can write a matching manifest, so a match holds only if
  you trust where the manifest (and the signer fingerprint) came from. For a script or an
  audit, pass the authority's published fingerprint as `--signer-sha256 <hex>` (64 hex digits;
  colons and spaces, as `openssl x509 -fingerprint -sha256` prints them, are accepted): `verify`
  then exits `1` when the run has no `.tsr` or another certificate signed it, and prints `OK`
  for the signer instead of the note. A failed request is a `[warn] report timestamp not
  saved: …` line; the reports stand. On a shared workspace the address is used on a Mac only
  once it is confirmed there (Config Doctor). `https://freetsa.org/tsr` is a free test service,
  not a qualified authority. To check a reply without this app, macOS's own LibreSSL (3.3.6,
  macOS 15 and later) does it:
  `openssl ts -verify -data <stem>.manifest.json -in <stem>.tsr -CAfile <authority CA>.pem`.
- A full `collect` is skipped when that day's summary is already written, Jamf Pro and Jamf
  School alike; an earlier collect or a report run may have written it. The skipped run
  exits successfully without collecting. Pass `--force` to override it. `--force` also
  fetches every source whether or not it is due; without it, a partial run (`--tiers`) still
  fetches a Jamf School source at most every 12 hours.
- `generate` on a Jamf School workspace (`school_cli.enabled: true`, or `profiles.jamf_school` in a config with a `profiles:` block) writes the School
  workbook and ignores `--template`; `html.with_workbook` writes no HTML beside it, since
  there is no School HTML report. `html` refuses a School workspace with a message that points
  at `generate`.
- Product guard (2.11): a Jamf Pro command never runs on a profile that belongs to another
  product. `backup` and `device` refuse a Jamf School, Jamf Protect or Security Cloud
  profile and an organization-level Platform API profile (`backup` takes a Jamf School
  workspace that has a Jamf Protect profile and backs up Protect alone, 2.12); `collect` refuses a Jamf Protect or
  Security Cloud profile and an organization-level one (a School workspace collects School
  data), and `schedules add` refuses them for a per-profile schedule, as well as `--mode backup`
  for a School workspace without Jamf Protect. Each prints
  the reason once on stderr and exits `1`, before any lock, Run History record or workspace
  file is created. `school-check` refuses a workspace that is not a Jamf School one the same way.
  `collect`, `backup`, `device` and `schedules add` also refuse a `profiles:` block the app
  will not run, such as one that names another login. Config Doctor says what to change.
  A scheduled run of such a profile (`--scheduled-run` or the background item) instead prints a
  `[skip]` line and exits `0`, so nothing retries it and no failure webhook is sent.
- A `config.yaml` that exists but does not decode, or a `config.yaml` link that leads nowhere,
  fails `collect`, `backup`, `device` and `schedules add` with exit `1` and the decode error, before any lock, Run History record or card, and fails a
  scheduled run with its record and card: without the file the product cannot be told, and a Jamf
  School profile would run as Jamf Pro. A missing `config.yaml` still collects (the first collect
  creates it). Error text on stderr is redacted, including an error a command throws that the
  argument parser prints.
- A shared-config change (another Mac edited `config.yaml`) is shown by `check` with the line
  `confirm in the app: Config Doctor`. The command line has no confirm: the pin is the look at the
  values, and a script that could confirm would take it away.
- On storage other Macs reach (a sync provider, a network volume, a shared workspace), the
  Jamf Pro part of `backup` runs only when `backup.pro_on_synced_storage: true`. Without it the
  command prints `Jamf Pro not backed up: <reason>`, exits `0`, and writes no folder when
  there is no Protect part either; see
  [Security & Operational Considerations](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations).
- `backup` also backs up Jamf Protect into the same backup folder when the workspace has
  Protect connected.
  When only the Protect part falls short, the Jamf Pro backup stands: the command prints
  warnings and exits `7` (partial). On a Jamf School workspace (2.12) the backup is the Protect part
  alone, `products.pro` in `manifest.json` reads skipped ("no Jamf Pro"), and the command
  exits with Protect's own exit code when that part failed or came back partial.
- `scaffold` **overwrites** the `--out` file if it already exists — it's an
  initial-setup command. It copies the existing file to `<out>.bak-<date-time>`
  first and prints the path on stderr. To add extension attributes to an existing
  `config.yaml`, use **Adopt EAs** in the app, which keeps your other settings. This applies
  whether or not `--csv` is given.
- `scaffold --csv <path>` reads the export once and writes only `custom_eas` for its
  columns Junco does not already know. No `columns` mapping is written, and the CSV is
  not read again by `generate`, `collect` or any schedule.
- `collect` on a profile with no workspace creates it, as the app does: the folders, a
  minimal `config.yaml` for what jamf-cli says the profile is (Jamf Pro or Jamf School), and
  the never-index marker. `generate` and `html` require a `config.yaml` to exist and fail
  without it. `scaffold --out <path>` inside `~/Jamf-Reports/<profile>/` creates the
  workspace the same way; any other folder it creates is owner-only (0700). Every
  command that writes in a workspace (`collect`, `generate`, `html`, `backup`) leaves it
  owner-only (0700 folders, 0600 files) when it ends, including a workspace an older
  `scaffold` left at 0755. `scaffold --out <path>` with
  `--csv` omitted writes a minimal jamf-cli-only `config.yaml` — the same starting
  point the GUI onboarding's Workspace step writes — so a `config.yaml` can
  be created headlessly with no CSV export at all.
- `collect`, `generate`, `html` and `backup` surface the app's automation-trust signals. A
  successful `collect` evaluates metric alerts and posts the `notify:` webhook digest (just
  like a snapshot-only scheduled run); `generate` and `html` post their digest like a
  jamf-cli-only run (from cache, so no alerts); a complete `backup` posts its digest, one
  that lacks a product's part posts a card that says which and why, and one that kept nothing
  by your own choice (no Jamf Pro part and no Protect part) is recorded as skipped; it posts
  a card once when Jamf Protect is held back or not connected, and none otherwise. All four
  record to Run History under a `cli-collect` / `cli-generate` / `cli-html` / `cli-backup`
  label, and a failure, or a collect where no source landed, posts the failure card. A `config.yaml` that does not decode stops `html` and `backup` before the record opens,
  so they write no record and post no card; `generate` and `html` print the decode error. A
  scheduled backup that kept nothing is recorded as skipped too. A `backup` where
  Protect fell short beside a Jamf Pro backup that stood is partial and exits `7`. These
  signals are best-effort and additive — a webhook or recording failure never changes the exit
  code or the command's stdout.
- A reader that goes away (`junco collect … | head`) does not end the run: output
  written after it is dropped, and the run finishes, records its outcome and gives the lock
  back, where it used to die with exit `141` mid-run.
- Every `junco` subcommand except `verify` first does the background-item setup an app
  launch does: the one-time import of schedules from an older install's
  `~/Library/LaunchAgents` files (archiving and removing the managed ones), then registering the
  background item if **Manage automation** is on or a hand-built schedule exists. Read-only
  subcommands like `check` and `capabilities` do it too. `verify`, help (`help`, `--help`,
  `-h`), `--version` and a mistyped first word register nothing. A command never unregisters
  the item, and never turns one back on that was switched off under **Login Items › Allow in
  the Background**.
- `junco` refuses to run as root, on every command, and exits 1. Its workspaces,
  credentials and background item belong to a user. Only `help`, `--help`, `-h` and `--version`
  as the first word are allowed, so a version extension attribute still works. From a Jamf
  policy, run it as the logged-in user, by the program's full path, since a Mac that got only
  the package may have no `junco` command: `launchctl asuser <uid> sudo -H -u <user>
  /Applications/Junco.app/Contents/MacOS/Junco …` (`-H` sets `HOME` to that user's, which
  jamf-cli reads). `sudo junco schedules --help` is refused, because `schedules` is the first
  word.

### Templates

`generate --template <id>` selects which sheets to include. The default is
`full-instance` (every sheet). Available ids: `full-instance`, `executive`,
`operational`, `compliance`, `asset`, `security-posture`, `school`.

### Jamf School commands

`school-check` validates a Jamf School workspace and exits `1` on a profile that is not one.
`collect` and `generate` handle a School workspace as described above. If you run Jamf School,
please [open an issue or pull request](https://github.com/tonyyo11/jamf-reports-community/issues)
with feedback.

### Hand-built schedules from the command line

`junco schedules` reads and writes the same store the Schedules screen shows,
so a schedule added here appears there and vice versa. Managed schedules (from the
Automation policy) are derived, not stored, and are not editable through this command.

```sh
# List every hand-built schedule
junco schedules list

# Add a daily snapshot-only schedule for one profile
junco schedules add --name "Prod daily" --profile prod \
  --mode snapshot-only --cadence "Daily 06:20"

# Add a weekly, all-profiles backup, skipping one profile
junco schedules add --name "Weekly backup" --profile prod --all-profiles \
  --exclude sandbox --mode backup --cadence "Mon 07:00"

# Remove a schedule by the label `schedules list` prints
junco schedules remove com.github.tonyyo11.jamf-reports-community.prod.prod-daily

# Run a schedule (hand-built or managed) right now and wait for it to finish
junco schedules run com.github.tonyyo11.jamf-reports-community.multi.managed-freshness
```

`--cadence` accepts four forms: `"Daily 06:20"`, `"Mon 07:00"` (any weekday name),
`"Weekdays 09:00"`, and `"Day 15 06:20"` (a day of the month).

`--mode` takes `snapshot-only`, `jamf-cli-only`, `jamf-cli-full` or `backup`. The retired
`csv-assisted` mode (2.11) is refused with a message that names `jamf-cli-full`; a schedule
saved earlier with it runs as `jamf-cli-full`, and `schedules list` prints it as
`jamf-cli-full (was csv-assisted)`. See
[Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation)
for what each mode does. A schedule added this way is
picked up by the bundled background item on its next wake, gets the same missed-run
catch-up as one built in the GUI, and shows up in the dead-man switch.

`schedules add` prints `[info] background item: <status>`, followed by `; first wake expected
within 5 minutes` when the status is `enabled`, and `schedules list` and `capabilities` print one
`ticker:` line, all on stderr, so the tab-separated list on stdout is unchanged. The line names the
last time the background item woke; a wake that a long run holding the lock turned away counts,
a Run now (`schedules run`) that it turned away does not. `[warn]` means one of these:

- **Stopped:** the item is on, its last wake is more than ten minutes old (or none is recorded
  and nothing else has run the schedules), and neither the stored schedules nor the item's setup
  is newer than that. A run you started yourself does not stand in for a wake once one is
  recorded. Restart the Mac, then open Junco.
- **Off** in Login Items: turn Junco on under Login Items › Allow in the Background.
- **Not set up:** open Junco. If the line stays, check that Junco is on under Login Items, then
  restart the Mac.
- **Cannot be checked:** Login Items did not answer, the record of the last run cannot be read
  or written, or, with nothing above to report, `schedules.json` cannot be read. The line says
  which, and gives no advice.

When `schedules.json` cannot be read, `schedules list` stops before that line: it prints
`error:` with the reason on stderr, prints no list and exits 1. With **Manage automation**
off, a `[warn] schedules.json cannot be read; …` line comes first. Neither starts with
`[warn] ticker:`, so a script that watches for that should also treat a non-zero exit as a
failure. `capabilities` still prints its `ticker:` line.

`check` and `schedules list` do not wait as the app does, so just after a start or a wake they
can warn about a run that is only not due yet: act when two runs at least fifteen minutes apart
both warn. With no hand-built schedule and managed automation off, nothing needs the item, so
the line is only its status.

## Examples

```sh
# Collect everything, then generate the default workbook
junco collect --profile prod
junco generate --profile prod

# Collect only the fast refresh tier
junco collect --profile prod --tiers refresh

# Generate just the executive summary to a specific path
junco generate --profile prod --template executive --output ~/Desktop/exec.xlsx

# Self-contained HTML report
junco html --profile prod

# What can the installed jamf-cli do? (machine-readable)
junco capabilities --json

# Validate a profile before scheduling it
junco check --profile prod
```

## Exit codes

Every command and scheduled run ends with one outcome (ok, partial, failed or skipped), and the
exit code says which:

| Code | Meaning |
|---|---|
| 0 | ok, or skipped (a scheduled run that its configuration says not to do: another product's profile, a peer collected recently, a School backup with no Protect part) |
| 1 | failed (a collect where no source landed included), or a direct command refused for another product or for a `profiles:` block the app will not run, or run as root |
| 2-6, 8 | `backup` only: jamf-cli's own code (3 = expired or invalid credentials; re-authenticate the profile) |
| 7 | partial: some sources, sheets, the CSV folder that `--csv-folder` asked for or a backup's Protect part (`backup` or a scheduled backup) did not land, and what did land is written. A scheduled run that stopped with sources left, and that nothing will continue, is partial too. From a backup, 7 can also be jamf-cli's partial export (its own 7, or success beside a list of what it could not export), which is recorded as failed because it is not a restore point; `schedules run` of a backup names both. |
| 64 | usage |
| 75 | not run: another collect, report or scheduled run holds the lock (`schedules run`: queued for the next wake) |

A partial run prints a `[partial] …` line on stderr. `collect` prints `[ok] collect complete for
<profile>` on stdout only when it is ok or skipped. A failed run prints `error: …` with the
cause and, for expired credentials, the re-authentication command; a `backup` that timed out
exits `1`. Usage errors (`64`) are a mistyped `--word`, an unknown `--tiers` token on `collect`
or `schedules add`, and, on `--scheduled-run`, a missing `--profile` or a `--mode`, `--tiers`,
`--label` or `--exclude-profiles` value that does not parse. `junco --version` prints the
version and exits `0`.

`collect`, `generate`, `html`, `backup` and `--scheduled-run` take the lock and exit `75` when it
is held. `schedules run` prints a "queued" line and exits `75`; the run happens at the background
item's next wake. `schedules run <label>`, `--scheduled-run` and `--tick --now <label>` exit with
the run's own code. A plain `--tick` wake keeps `0`, `1` (a tick-state stamp could not be written)
and `75`, since launchd is its only reader. Read-only commands such as `check` and `device` take
no lock.

Every run with a record also writes `outcome` to `<workspace>/automation/<label>_status.json`,
and the last line of its log ends with `outcome=<value>`. Scripts that need more than the code
read `outcome`, not `success`.

Run a report after a collect that landed something, partial included:

```sh
junco collect --profile my-tenant; rc=$?
[ "$rc" -eq 0 ] || [ "$rc" -eq 7 ] && junco generate --profile my-tenant
```

From a Jamf policy, which runs as root, run the CLI as the logged-in user with
`launchctl asuser <uid> sudo -H -u <user>
/Applications/Junco.app/Contents/MacOS/Junco …` and exit with its code. A `7` then
shows as a failed policy with the `[partial]` line in the policy log; that is intended. A
script that wants partial to pass maps `7` to `0` itself.

## Scheduling

The app's built-in **Automation** schedules unattended runs from one bundled background
item (see [Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation))
rather than through the CLI. The CLI is for interactive use, for building your own
automation, and — via `junco schedules` above — for editing the very same hand-built
schedules the background item runs. PDF output is GUI-only; the CLI produces `.xlsx` and
HTML.

A schedule added with `junco schedules add` behaves exactly like one built in the
GUI: the background item picks it up on its next wake, gives it the same missed-fire
catch-up, and covers it with the dead-man switch.

The background item is registered when something is scheduled: **Manage automation** is
on, or a hand-built schedule exists. Launching the app from its bundle registers or
unregisters it to match; a `junco` or `jamf-reports` command only ever registers it, as noted above.
If the CLI was installed as a symlink, confirm under **Login Items › Allow in the
Background** that the app is listed (on a Mac that ran 2.12 it may be listed as JamfReports).

The background item is a per-user launch agent: it runs only while that person is logged in,
and the dead-man switch runs inside the same process. A Mac sitting at the login window runs
no schedule and reports nothing. Turn on `notify.heartbeat: true` and have the webhook
receiver alert when a day's heartbeat card is missing; it is the one signal that still works
when the Mac cannot speak.

An organisation that runs its own agent instead of the bundled item calls
`/Applications/Junco.app/Contents/MacOS/Junco --tick` (not `--scheduled-run`) every five
minutes. That gets the item's own catch-up, overdue digest and heartbeat.
The agent must be a per-user LaunchAgent, not a LaunchDaemon: the
app's workspaces and credentials belong to a user, not to root. `--scheduled-run` sends no heartbeat, since it would fire on
every run of every schedule and answer "the scheduler ran" rather than "the app's own
scheduler is alive". A schedule you instead build yourself
around the CLI — a `launchd` job or `cron` entry calling `collect`/`generate` directly —
**does** get most of the app's automation-trust machinery: metric alerts (collect only),
the `notify:` webhook digests, and Run History under a `cli-collect`, `cli-generate`,
`cli-html` or `cli-backup` label.
The one exception is the **dead-man switch**, which can only measure "overdue" against a
schedule the app itself knows about; a cron/launchd job you write yourself is not one, so it
cannot tell that your own timer stopped. Likewise, an external scheduler calling
`--scheduled-run` directly gets Run History and webhooks but not the tick's catch-up, since
only the background item's own wake evaluates missed fires. See
[Automation Trust → What counts as a scheduled run](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust#what-counts-as-a-scheduled-run)
for the exact boundary. If you want dead-man coverage and catch-up without touching the GUI,
use `junco schedules add` instead of a self-written cron/launchd job.
