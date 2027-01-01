# Scheduling & Automation

Historical reporting is only as good as the cadence behind it. The app runs unattended
work from **one bundled background item** — a single macOS agent, shipped inside the app
itself, that wakes every five minutes and runs whatever schedule is due, as the logged-in
user, never as root.

Every run mode below works from `jamf-cli` data. A workspace with no jamf-cli connection
can't use managed automation, the per-schedule builder, alerts, the dead-man switch, or
webhook digests.

There are two ways to schedule work, and they are mutually exclusive per host:

- **Managed automation** (recommended) — you set one policy and the app derives the
  right schedules from it on every wake, across every profile. This is the primary path.
- **The per-schedule builder** — you hand-build one schedule at a time. This is the
  original flow, kept for operators who want explicit control.

A single master toggle, **Manage automation**, switches between the two. It is **off by
default**: a fresh install manages nothing and schedules nothing until you opt in.

For how to tell whether your automation is actually running — the data freshness strip,
dead-man overdue detection, metric alerts, and webhook notifications — see
[Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).

## Managed automation — set policy, not cron jobs

The **Automation** screen (sidebar: **Automation**) is bound to a single stored policy
(`AutomationPolicy`). Turn on **Manage automation** and, on every wake, the background
item derives up to four schedules from that policy — nothing is installed or removed on
disk, so changing the policy takes effect on the very next wake. Turning the toggle back
off simply means those four schedules stop being derived; if no hand-built schedule is
left either, the background item unregisters itself.

The managed schedules are **all-profiles** jobs: they resolve the current profile set at
run time, so adding or removing a workspace profile is picked up automatically. Profiles
you list under **Excluded profiles** are skipped at run time (the discovered set minus the
exclusions) — useful for a decommissioned or paused tenant.

### The four managed schedules

Enabling the policy can derive up to four schedules, each doing one job. They are staggered
off a single **run time** (default `06:00`) so an on-premise Jamf Pro server is not hit by
all of them at once — and even when more than one lands in the same five-minute wake, the
background item runs them one at a time, never in parallel:

| Schedule | Cadence | What it does | Offset |
|---|---|---|---|
| Freshness | Daily | A light collect — the Refresh and Inventory tiers, everything except the two heavy per-device scans. Writes a daily `summary_<date>.json` per workspace (one trend point/day). | +0 min |
| Scan | Weekly (default Monday) | The two `--scan-failures` fan-outs (patch + update device failures) and the per-device DDM status and MDM command-health scan — the per-device-heavy queries kept off the daily path. | +10 min |
| Reports | Off / Daily / Weekly / Monthly | Generates workbooks for every profile from the already-fresh cache. | +20 min |
| Backup | Weekly (default Sunday) | A `jamf-cli pro backup` of your Jamf Pro configuration objects, plus a `jamf-cli protect backup` when Protect is connected (a Jamf School workspace with Protect backs up Protect alone). On storage other Macs reach, the Jamf Pro part is a per-workspace choice, `backup.pro_on_synced_storage` (see Security and Operational Considerations). | +30 min |

Freshness and Scan collect data; Reports and Backup do not collect (Reports generates from
cache, Backup exports config). Each schedule can be enabled independently — for example,
daily freshness with reports off.

The managed schedules use reserved, fixed labels
(`com.github.tonyyo11.jamf-reports-community.multi.managed-freshness`, `…managed-scan`,
`…managed-reports`, `…managed-backup`). The app only ever treats those four exact labels
as managed — never a name that merely starts with `managed-` — so a hand-built schedule of
your own is never mistaken for one.

## The Automation screen

Beyond the policy controls (the four schedule toggles, weekdays, day-of-month, run time, and
the excluded-profiles list), the Automation screen carries three operational sections.

- **Automation Health** — a dead-man switch. It lists any managed or hand-built schedule
  that is **overdue** (should have fired and produced nothing) or **failing** (its last
  run reported failure, or it cannot run, at all or on its schedule, as one whose time the app cannot read), or reports
  "All scheduled runs on time." If Login Items has the background item off or not
  registered, this collapses to one issue: **Background item disabled** when it is off,
  **Background item**, marked *Not starting*, when it is not set up. An item that is on but has
  stopped waking, or whose record cannot be read or written, adds a **Background item** issue
  (*Not starting* or *Cannot check*) beside the schedules' own —
  see [Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust) for the exact rules.
  The same wording leads the Overview's collecting line, which also says when the next run is
  due or that no schedule is set.
- **Notifications** — the active profile's opt-in Teams/Slack webhook: enable, choose the
  provider, paste an `https://` URL, pick a full/minimal detail level, and send a test
  card. Scheduled runs post digests, failure alerts, metric alerts, and overdue notices
  through this webhook, managed or hand-built. The same Notifications card also appears
  on the per-schedule builder (below) — notifications apply to any scheduled run, so
  there's no need to hand-edit the `notify:` block in `config.yaml` either way.
- **Report Groups** — grouping for consolidated fleet reports (below).

### Report Groups and consolidated fleet reports

A **report group** is a named set of profiles that roll up into one consolidated report. A
single org might combine `prod`, `dev`, and `sandbox` into one "fleet" group; an MSP might
make one group per customer. Grouping is an app-level policy setting, not a `config.yaml`
key. Profiles in no group keep reporting on their own, so the default (no groups) preserves
per-profile behavior.

When a report-generating run executes across all profiles, each group emits two artifacts
into `_fleet-reports/` in the workspaces root:

- A `Metric,Current,Previous,Delta` **CSV** (`FleetReportEmitter`) — device-weighted
  percentages, summed counts, and period-over-period deltas (daily 1-day / weekly 7-day /
  monthly 30-day lookback).
- A five-sheet **workbook** (`FleetWorkbookEmitter`): Fleet Summary, Per-Profile Breakdown,
  Security Posture, Compliance, and Fleet Trend, with embedded charts.

Metrics roll up across profiles; compliance bands are summed only within a shared baseline,
never across different frameworks. Missing metrics render as "—" rather than a fabricated
zero.

Both say when a workspace's newest daily summary or summaries folder could not be read, and
which day its figures are from instead or that it is left out, or that a workspace is Protect
only and has none: the
workbook under the Fleet Summary figures, the CSV in `Note:` lines. A run that writes no CSV for
a group says why, in `_fleet-reports/fleet-reports.log` too.

### Retiring schedules imported from an old install

Before 2.8.0 the app scheduled work through one legacy `~/Library/LaunchAgents` file per
schedule. On first launch after upgrading, any of those legacy files are read once and
turned into records the background item runs from now on. Managed ones are archived and
removed straight away — the policy already describes them, so there is nothing to ask about —
under the retire rules below, and the import writes one line with the counts to
`legacy-cleanup.log`. A managed file launchd does not confirm as unloaded stays, and the
background item retires it after its schedule's next successful run.

A hand-built one stays loaded at first: it now runs from the background item, but its old
legacy file is still loaded too, so it can fire twice. From 3.0 the background item retires
it on its own. After it runs that schedule to the end (not a run that was refused, skipped or
stopped at its time budget; for a schedule over several workspaces, every workspace it ran
finished, and a workspace it refuses or skips is not counted), it retires
`~/Library/LaunchAgents/<label>.plist` when:

- the file's `Label` is the schedule's label, and the schedule is turned on;
- the file runs this app: its first program argument, links resolved, is the app the
  background item runs from, links resolved. A file from the Python tool, or one that runs an
  app copy somewhere else, is left alone;
- the file has no `LimitLoadToSessionType`, or only `Aqua` (launchd is asked about your login
  session only, so a file for another session type is kept and logged);
- the file runs at the times the app's schedule does and is started by nothing else, such as a
  watched folder or an interval. A file at other times is kept, so no run time is lost. This
  condition does not apply to a file of a schedule that **Manage automation** runs: the policy
  replaces it.

Of the runs, only the background item's own retires a file: **Run now** never does, and neither
does a run while the item is off in Login Items.

A run cut short by a refresh in the app does not count as finished. A workspace the run stood
down for, because another Mac sharing it was collecting or reporting, counts as skipped, like
one it refused.

Retiring copies the file, with any webhook address removed, to `archived-launchagents` in the
app's folder under `~/Library/Application Support/JamfReports` (per Mac, never in a shared
workspaces root; folder readable by your user account only, files 0600). It then asks launchd
to unload the job, and removes the file only when launchd says it unloaded the job or does not
have it loaded. A file is never removed through a link, or when it changed since it was copied.
When launchd does not answer, or gives any other answer, the file stays: the next successful
run tries again. Each retire, and each file kept, is a line in
`~/Library/Logs/JamfReports/legacy-cleanup.log`; a kept file is logged at most once a day with
the reason (launchd did not confirm, or the run was refused or did not finish). A file put
back later (Migration Assistant, a profile) is retired again at the schedule's next successful
run.

The Automation screen's **consolidation card**, "Schedules now run by Junco," lists a
legacy file the background item has not retired yet, when it is at `<label>.plist` (the one
name the retire reads; Config Doctor names a file under another name), its schedule is on in the
app and it runs at the same times. Select it and confirm to retire it now. While the background
item is off, the card says to turn it on first; while a collect, a report or a scheduled run is
running, the retire is refused with a notice, so try again when that finishes. If the item is
turned off, or the schedule list can no longer be read, part-way through, the files left are kept
and counted as skipped. A retired file no
longer starts a run at login: the background item catches up a missed run instead.

Config Doctor names each legacy file still there and says why. It gives a command to remove one
only where that is safe: while the background item is off it gives none, unless you turned that
schedule off in the app. For a file it cannot import or read, it says to build the schedule again
first. To restore a retired file, copy it back from `archived-launchagents` to
`~/Library/LaunchAgents`.

## The per-schedule builder (unmanaged mode)

With **Manage automation** off, the Automation tab shows the original **Schedules** screen
— one record per schedule, built by hand. It carries the same **Notifications** card
described above, so the opt-in webhook is configurable here too, without switching to
managed mode.

![The per-schedule builder (unmanaged mode)](images/schedules.png)

A schedule that has not run yet shows a dash and no status.

Each schedule has:

- **Name** — a human-readable label.
- **Profile** — which workspace profile to run (or all profiles).
- **Cadence** — daily, a specific weekday, or monthly, at a chosen time.
- **Run mode** — what the run does (see below).
- **Collection tiers** — which data the run fetches.

Saving a schedule writes one record to `~/Library/Application Support/JamfReports/schedules.json`
and can trigger an immediate first run. "Run now" executes a schedule on demand by spawning
a one-shot background-item run for just that schedule. Both paths run through the same
headless entry point, so an on-demand run and a scheduled run behave identically.

### Run modes

Each run mode is strict — it does exactly one thing:

| Mode | Behavior | Trends updated |
|---|---|---|
| `snapshot-only` | Collect only — refreshes snapshots and writes `summary.json`, no workbook | Yes |
| `jamf-cli-only` | Generate only, from the latest cached snapshots — no collect | Can add today's point, [from older data](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends#known-limit-a-point-built-from-older-data) |
| `jamf-cli-full` | Collect + generate (**Refresh + Generate** in the app) | Yes |
| `backup` | `jamf-cli pro backup` (and `protect backup` when Protect is connected) only — config objects to `backups/`, no collect, no report | No |

The `csv-assisted` mode was retired in 2.11. A schedule saved with it runs as
`jamf-cli-full`, and Run History notes that on each run until you save the schedule again. Adding one from the command line
(`junco schedules add --mode csv-assisted`) is refused with a message that names
`jamf-cli-full`. `jamf-reports`, the command's name before 3.0, keeps working until 4.0.

With `html.with_workbook: true` in the profile's `config.yaml` (the Customize screen's
**Write the HTML report with every workbook**), the three modes that generate also write the
profile's HTML report beside the workbook, and the schedule's artifacts list both. If only the HTML
report fails, the run still succeeds and is not marked Partial; its log has one
`[warn] HTML report not written` line. An HTML report that is written without a damaged
computers list, the audit or,
in a report with the **Audit findings** section, its Platform API checks, the patch or update device failure scan or,
in a Jamf Protect only
workspace, a Protect file does make the run Partial (exit 7). Another file it cannot read, such as
the newest daily summary, does not.

With `output.latest_copy: true` the modes that generate also copy each file the run made into the
`Latest` folder inside the reports folder, named without the date. The schedule's artifacts list
only the dated files; a copy that cannot be made is one `[warn] latest copy not written` line and
the run is not marked Partial. A file held open by a sync provider or a spreadsheet app can still
leave a conflict copy, which the app cannot prevent.

> A legacy schedule imported from before run modes existed omits a mode and defaults to
> `jamf-cli-only`. The meaning of `jamf-cli-only` later narrowed to "generate from cache,
> no collect," so a very old imported schedule that used to collect-then-generate now only
> generates. Re-save the schedule from the GUI to migrate it.

## The background item

The app registers one `SMAppService` background agent inside its own signed bundle — no
separate, legacy-style file lives in the user's `~/Library/LaunchAgents` for it, and the
running app never writes there. macOS lists it under **System Settings
→ General → Login Items → Allow in the Background** (on a Mac that ran 2.12 it may still be listed
as **JamfReports**), and posts a one-time "Background Items Added" notification the first time it
registers.

The background item is registered when the app is launched from its bundle. Running the
included CLI also attempts registration and runs the one-time import; if the CLI was
installed as a symlink, confirm under **Login Items › Allow in the Background** that
the app is listed. Registration is idempotent, so an update in place keeps the item, with
no new notification. Keep one copy of the app, in
`/Applications`. After the 3.0 rename,
opening the app from `/Applications` can move the item to the new path, though not while the item
is switched off. With an old copy still installed, either copy can start the
scheduled runs, and both can, so one workspace can get two runs (seen on macOS 26). Removing the
old copy ends that. Where no link is left at the old name, scheduled runs can then stop: open
`Junco.app`, then restart the Mac (seen on macOS 26). See
[Upgrading to 3.0](https://github.com/tonyyo11/jamf-reports-community/wiki/16-Upgrading-to-3.0).

If you turn the item off there — or if macOS has not yet approved it — nothing runs until
you turn it back on. The Overview banner says so directly, with an **Open Automation**
button that leads to the Automation screen; the Automation screen itself has the
**Open Login Items** button that opens System Settings — rather than reporting every
schedule as overdue. Turning it back on takes effect the next time you bring the app to
the foreground.

Turning **Manage automation** off with no hand-built schedules left unregisters the item
entirely, so a Mac with automation fully off carries no background item at all.

Inspect the registration from Terminal:

```bash
sfltool dumpbtm | grep -A12 "jamf-reports-community.tick"
```

This shows one item of type `app`/agent, pointing at
`Contents/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.tick.plist`
inside the installed `.app`.

### Missed and on-demand runs

A wake happens every five minutes. If the Mac was asleep or logged out through one or more
scheduled fires, the next wake catches up:

- `snapshot-only` and `jamf-cli-full` schedules catch up from **any**
  missed fire, however long ago.
- `jamf-cli-only` and `backup` schedules only catch up when the missed fire was within the
  **last 15 minutes** — the same rule these modes have always followed.

**Sleep.** A locked screen does not stop a run, but a Mac that is asleep runs nothing and the
app cannot wake it: the first wake after it comes back catches up as above. A run that has
started now holds the Mac awake until it ends. It asks macOS not to sleep from idleness, and
lets go when the run finishes, fails or is stopped, so a Mac that is awake when an overnight run
starts no longer dozes off partway. The display may still sleep, closing the lid still sleeps a
laptop that is not on power with an external display, and `pmset -g assertions` lists the
request while a run is going. To have an overnight schedule start on a Mac that sleeps, schedule
a wake as an admin step outside the app, a few minutes after the fire (for example
`sudo pmset repeat wakeorpoweron MTWRF 06:05:00` for a 06:00 schedule), so the first background
check after the wake finds the run due. `pmset` keeps one repeating schedule, so this replaces
one set earlier; `pmset -g sched` lists it.

"Run now" (GUI button, or `junco schedules run <label>`) spawns an immediate,
one-shot run for that one schedule under the same lock every wake uses. If another run
holds the lock, the request is queued and the first wake that gets the lock runs it. A
queued request stays on disk until its run actually starts, so a wake that is stopped
partway through an earlier, longer run does not lose it.

The lock only keeps a second run out while the one holding it looks alive. A running
schedule refreshes the lock every five minutes, for up to six hours per schedule. A run
still going after that is treated as hung: once the lock has gone an hour without a
refresh, the next wake takes it over and starts whatever is due, which can be the same
schedule again, as a
[same-day retry](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust)
or a queued Run now. So a run that was merely slow, not hung, can overlap another run of
the same schedule until it finishes.

**Manual collects and the background item.** The app takes the same lock for every collect
you start: Refresh, Collect now, the health strip's action, Generate with fresh data,
Archive now and setup. If a scheduled run holds it, Refresh, Collect now and the health strip's
action ask that run to stop at its next source and wait for it, for up to 30 minutes. They stop
waiting, and say so, if you switch workspace or turn on demo mode. Setting up workspaces from
profiles jamf-cli already has waits too. Generating, **Archive now** and the setup wizard's first
report do not wait. While a scheduled run holds the lock, the Generate sheet turns **Generate**
off, with **Collect fresh data first** ticked or not, and shows "Waiting for: a scheduled run to
finish". **Archive now**, the Overview's **Generate Report** and the first report start nothing and
say "A scheduled run is in progress — try again when it finishes"; the first two add "A report made
while data is collected would mix old and new figures." A
device page's **Refresh from server** reads one device and does not take the lock. A scheduled
run that comes due while you collect waits for the next wake, and the overdue banner does
not call it missed. The app's own automatic re-collects (the hourly repair and the
catch-up on wake) hold the lock too. A manual collect that finishes with a source missing
says "Refresh finished with warnings" in an amber toast, which stays until you dismiss it, switch workspaces or demo mode, or a newer warning or failure
takes its place. It points at Run History, where every collect you start appears as "Manual collect" (at most the last 20
are kept; they never count toward a schedule's 50, and a workspace holds 200 of these run logs in all,
oldest removed first). The `.out.log` and `.err.log` files that schedules from before 2.8 left in
`automation/logs/` are not counted and not removed, so the folder can hold more than 200 logs. A collect that is turned away because a scheduled run
holds the lock leaves no entry, and a manual collect is never counted as a schedule's run.

### Large fleets: a collect split across the day

A scheduled run gives the lock up between sources once it has held it for
`jamf_cli.run_budget_minutes` (45 by default) and logs `stopped early` with what is left. From
3.0 the background item **continues** that collect: at the next wake where the lock is free and
nothing else is due (within about five minutes), it runs again, collecting only the sources still
due, and keeps doing so until everything has landed, or for up to 24 hours after the collect
started. A continuation is not a retry: it does not use the 1, 2 and 4 hour retries kept for
failures, and it is never turned into one, whatever the budget. If a source also failed, those
retries run first; once they are spent, or a daily schedule's day is over, the continuations pick
up the rest.

The Automation screen (and the schedule builder) shows a **Continuing today's collect** card with
"N of M sources done today" and **Continue now**, and the schedule's status reads **In
progress** until the collect is done, unless its last run failed or was partial. A fleet whose
collect fits in the budget never sees any of this. To spread a collect over smaller runs on
purpose, lower `run_budget_minutes`; there is no separate switch.

- **Jamf School** collects are continued too, without forcing past School's 12-hour cadence, so
  only what is still due is fetched (a run that includes the scan re-collects the devices list while
  the weekly device scan is due, so the scan has its input).
- A schedule that collects and writes a report (`jamf-cli-full`) writes it on the collect's first
  run and on the run that finishes it, not on every piece in between.
- **Jamf Protect on its own** (a Protect-only environment) is not continued: its collect has no
  cadence to skip what already landed, so a stopped run keeps the 1, 2, 4 hour retries.
- **A collect you start in the app** still stops whatever scheduled run holds the lock, between sources. A
  refresh of every tier of the same workspace, such as the toolbar's **Refresh all**, takes that
  run's place, so it is not continued; a refresh of another workspace, or of only some
  tiers, such as a freshness banner's **Collect now**, leaves the stopped run to be continued.
  With **Skip expensive collections** on, Refresh all leaves out the per-device commands, and the run
  it stopped is still not continued. To have Refresh all collect them, turn the setting off first (a
  configuration profile can hold it on), or run `junco collect --profile <name> --force`,
  which does not apply the setting.
  That run reads Partial, exits 7 and, where a webhook is set up, says on its card how many
  sources were not collected. The background item tries the schedule again, usually an hour after
  the run started, whether or not that refresh ran or succeeded; the retry does not apply **Skip
  expensive collections** and collects what is still due (on a workspace several Macs share, it
  stands down if another Mac collected recently or is collecting). A schedule that runs every day
  is retried only on the same local day, so after a run that started late in the evening, what was
  missed can wait for the next scheduled time. A run started with **Run now** adds no retry of its
  own unless the schedule was already due, and a run your own scheduler starts with
  `--scheduled-run` gets none.
- A scheduled run that stops with sources still to collect, and that nothing will continue (a
  **Run now**, `junco schedules run`, a `--scheduled-run` from your own scheduler), reads Partial
  in Run History and exits 7.
- If a collect that stopped early can no longer be finished (the schedule was switched off, a
  later run replaced it, or its 24 hours ran out), Run History says how many sources were not
  collected. A schedule that is still on also posts a "Scheduled collect stopped early" card,
  where a webhook is set up.
- On a workspace several Macs share, only the Mac that started the collect continues it. When it
  finds that another Mac collected recently, it checks each source it had left. If all were
  collected, the run reads OK (Skipped while another Mac is writing the report). If not, it reads
  Partial, Run History names the ones missed and a webhook card counts them.
- The app's own automatic collects (background refresh, the hourly repair, catch-up on wake) also
  stop at the budget but are not continued; the scheduled collect is.

A development build (`swift run JamfReports`) has no bundled agent, so registration is
skipped and the Automation screen shows "Ticker unavailable in this build" — `JamfReports
--tick` still runs from any binary, which is how scheduling is tested locally.

### Logs

A scheduled run logs to **per-run logs** at `~/Jamf-Reports/<profile>/automation/logs/` —
one file per run, read by the **Run History** screen (pruned to the most recent 50 per
schedule and 200 per workspace, so a schedule that runs several times a day never pushes another
schedule's history out). There is no separate `launchd` stdout/stderr file per schedule any more; the
background item's own diagnostics (lock contention, import, registration, a schedule
skipped because its start could not be recorded) go to Console.app under the
`com.github.tonyyo11.jamf-reports-community` subsystem.

## Collection cadence

Collection is split into three tiers by API cost, each with a fixed cloud cadence — there
is no on-prem/cloud/custom preset picker (removed in 2.3.0):

| Tier | What it fetches | Cadence |
|---|---|---|
| Refresh | Overview, security, policy-status summaries — seconds per run | Every 12 hours |
| Inventory | Device lists, profiles, apps, EA data — tens of seconds | Every 2 days |
| Scan | The patch and update failure scans and the per-device DDM and MDM command scan — minutes on large fleets | Every 7 days |

These cadences gate the app's own background refresh: opening a dashboard that already has
data within its tier's window does not re-fetch. A tier counts as due up to an hour early, so a
scheduled run that starts a few minutes earlier than the last one still collects it instead of
waiting a whole extra cycle. To force fresh data on demand:

- **Refresh all** — the toolbar refresh button re-collects every tier now, without the per-device
  commands while **Skip expensive collections** is on.
- **Collect now** — each dashboard's freshness banner re-collects just that page's tier(s). With
  **Skip expensive collections** on, it leaves out the per-device commands, and so does the health
  strip's **Collect now**: both use the same collect as **Refresh all**.
- **Catch-up on wake** — when managed freshness is on, launching or waking the Mac after a
  missed scheduled run collects that day's freshness snapshot if it hasn't happened yet
  (a no-op if it already ran today). This is a GUI-only backstop, separate from the
  background item's own catch-up above. If a collect you start in the app stops it, the catch-up
  does not run again that day unless the app is relaunched.
- **Collect now on the health strip** — when a data source is failing or far behind its
  cadence, the strip across the top of every screen offers to collect just the tiers
  behind it. See
  [Automation Trust → The data freshness strip](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).

While the app is open it also re-collects a source that has fallen behind on its own, at
most once an hour and only the sources actually behind.

A scheduled run or catch-up from the background item, and `--scheduled-run` from your own
scheduler, run even when that day's summary is already written, whether by an earlier collect, a
manual one included, or by a report run. Each source is fetched again only when it is due, except
on a Protect-only workspace and a Jamf School **Refresh + Generate** schedule, which fetch
everything. **Run now** and `junco schedules run` are unchanged.

The app does not throttle `jamf-cli` — it inherits whatever limits your tenant enforces.
Persistent HTTP 429s in the logs mean you should stagger profiles or lean on the weekly
scan cadence rather than forcing scans more often.

## Several Macs, one workspace

When the workspace is a shared folder (**Settings → Workspace location**), scheduled
collects coordinate rather than duplicating each other. A scheduled collect **stands
down** when another Mac collected inside `shared_workspace.min_collect_interval_hours`,
naming which machine and when, and each run publishes a short claim so a second machine
can see one is already working. A run that stood down because another Mac holds a live claim is recorded as a partial run;
one that stood down because a peer collected recently is not, though the tick keeps retrying
while the day has no summary. Either way a run that only collects does not update Trends, send a
success notification, or evaluate metric alerts, because nothing new landed. In a Jamf Pro
workspace, a **Refresh + Generate** run that stood down because a peer collected recently still
makes its report when the shared folder holds data: the report can add today's point to Trends,
the run sends its success notification if notifications are on, and metric alerts stay held.

A collect you start in the app, such as **Refresh all** in the toolbar or **Collect now** on a banner,
is not held back by the freshness window, and beside another Mac's live claim it goes ahead with a
warning. The **Refresh** buttons that reload a screen, such as the ones on Overview and Fleet, collect
nothing. Coordination covers every product of the environment: the shared-workspace claim runs before
any product, and so does the once-a-day check that a full, unforced `collect` command or **Run now**
gets, so a stand-down stops Jamf Pro, Jamf School and Jamf Protect together. Each Mac keeps its own
background item and its own `schedules.json` — see [Security & Operational
Considerations](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations)
for the layout choices and what a shared folder costs you, and [Configuration &
Templates](https://github.com/tonyyo11/jamf-reports-community/wiki/04-Configuration-and-Templates) for
the `shared_workspace` keys.

**Run schedules on one Mac.** Turn automation on for one Mac per shared workspace and leave
it off on the others. Coordination keeps two Macs from collecting the same data twice; it
does not stop the rest of a schedule running on both:

- A scheduled report run defers only to a Mac that is writing at that moment, not to one
  that generated earlier. Two Macs that both schedule reports both write them, and both send
  the success notification when `notify` is set.
- Each Mac runs its own scheduled backup, so the folder gets one backup per Mac each cycle.
- Automation Health on a Mac watches only that Mac's schedules.

A Mac without schedules still notices when the scheduling Mac stops. The data freshness
strip reads the workspace, so every Mac shows a source that has stopped landing. While the
app is open it re-collects sources that fell behind, at most once an hour and only when no
other Mac has collected inside `min_collect_interval_hours`. To move scheduling to another
Mac, turn automation off on the old one before turning it on for the new one.
[Adding another Mac](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations#adding-another-mac)
has the setup steps.

## See also

- [Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust) — dead-man detection, metric alerts, and
  webhook notifications: knowing your automation is actually running.
- [Historical Trends](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends) — what the daily `summary.json` snapshots feed.
- [Command Line](https://github.com/tonyyo11/jamf-reports-community/wiki/07-Command-Line) — `junco schedules` for scripting hand-built schedules.
- [Security & Operational Considerations](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations) —
  the background item's threat model and the webhook egress model.
