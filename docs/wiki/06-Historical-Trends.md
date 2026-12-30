# Historical Trends

Jamf Pro shows you current state. A reporting program needs point-in-time history. The
project's model is simple: save a snapshot every run, then build timelines from those
snapshots later. Jamf will not reconstruct past state for you on demand.

**Who takes the snapshot.** A daily schedule under Automation takes it: the Freshness schedule,
which the **Keep data fresh automatically** switch in setup turns on (it is on by default) and
which you can also turn on later under Automation. It runs from the bundled background item
whether or not the app is open, as long as the Mac is awake and logged in. If the Mac was asleep
at the scheduled time, its next wake takes that day's snapshot (see
[Missed and on-demand runs](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation#missed-and-on-demand-runs));
a day the Mac stayed off has none. **Refresh all** in the toolbar takes one too. A shared team
folder pools the history of several Macs: see
[Shared workspace: several Macs, one history](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations#shared-workspace-several-macs-one-history)
and
[Adding another Mac](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations#adding-another-mac).

## The Trends screen

![Historical Trends](images/historical-trends.png)

The app's **Trends** screen plots fleet metrics over time — compliance, FileVault, SIP,
firewall and Gatekeeper rates, patch posture, device counts, and a weighted stability
index. A metric picker switches the hero chart; comparison charts stack compliance bands
and overlay multiple series. The **Security Posture · Compared** chart draws up to four
percentage figures side by side, FileVault, Firewall, macOS current and patch compliance by
default; its **Figures** menu picks others, on this Mac only (reports are not affected). Each
line has its own colour and point shape, and breaks where its figure started being measured
differently.

Patch compliance is the share of devices on the latest version. Days recorded before 2.9
used a per-title average; where the daily patch snapshots exist the app works those days
out again, so the line does not step at the upgrade.

Stale counts follow the stale rule you have now. Change `thresholds.stale_device_days` or
`stale_basis` and every past day is counted again: from the summary itself for a new
threshold, from that day's snapshots for a new set of dates while they are kept. A day that
cannot be counted again keeps its number, and the chart marks where the rule changed.

The trend range defaults to four weeks and is configurable in **Settings → Data &
Charts** (up to roughly a year of history, or **All**).

Title-level patch adoption speed (days to 50%/90% adoption after a release) is a
separate view on the Patch screen, not a Trends metric; see
[Patch Velocity](https://github.com/tonyyo11/jamf-reports-community/wiki/06b-Patch-Velocity).

Trends is for looking. When you need the same history as *figures to quote* — a start, an
end, and the change over a quarter or any other window — generate a
[period report](https://github.com/tonyyo11/jamf-reports-community/wiki/06c-Period-Reports)
from the Generated screen instead. It reads the same daily summary files described
below, plus your collected extension attributes.

## Mobile devices

When the workspace has mobile devices, Trends also offers their series: managed, supervised,
stale (last inventory on Jamf Pro, last check-in on Jamf School) and on the current OS, plus
passcode compliant, data protection and jailbreaks where Jamf Pro reports them. Macs and mobile
devices are never added together into one figure. A figure the product does not report is left
out, not drawn as 0. Each share is counted over the devices that report the field.

The Macs series is **Managed Computers** (it was Managed Devices): its figure and chart count
Macs only, and mobile devices have their own **Managed mobile devices** series. Device-count
charts scale to the data, so a small fleet no longer sits flat at the bottom of a 0 to 1,000
axis. Alert rules can watch the mobile figures too; the metric names are in
`config.example.yaml` under `alerts`. A `below` or `above` rule also sets the level Fleet
Overview's issues block uses for that figure, which says since which measured day the figure
has been over it.

## Jamf Protect and Security Cloud

Where the environment has them, Trends also offers Jamf Protect series (computers, the share
matched to inventory, open alerts) and Jamf Security Cloud series (devices, matched share,
high-risk devices, medium-risk devices). A Protect-only workspace keeps the Trends tab with the Protect figures only.

## Compliance band history

When `compliance.baselines` (see [Configuration & Templates](https://github.com/tonyyo11/jamf-reports-community/wiki/04-Configuration-and-Templates))
configures more than one mSCP/STIG baseline, the compliance band chart shows a
baseline picker — each baseline keeps its own independent band series, and counts are
never summed across frameworks. Compliance figures assume that each Mac has its own computer
name.

Some `ea-results` snapshot files are recovered from a truncated download rather than
decoded whole. A day recovered this way is marked on the band chart with a warning
triangle and a caption explaining it, so a partially-recovered day is never read as a
real change in fleet compliance. Salvaged days are also excluded from the Extension
Attributes screen's coverage-drift comparison for the same reason — a truncated
snapshot would otherwise look like a genuine coverage drop.

## Daily summary files

Every collect or generate run writes one `summary_<date>.json` file to:

```
~/Jamf-Reports/<profile>/snapshots/summaries/
```

(The `snapshots` part follows `charts.historical_csv_dir`.)

Each file is a per-day aggregate — date, total devices, compliance percentage, FileVault
percentage, patch percentage, and related metrics. The Trends screen reads this directory;
one file equals one point on the timeline. The first run of a given day writes that day's
summary; a later run the same day replaces it when it collected a source afresh, measured something the
first run could not, or ran after **Leave unmanaged devices out** was changed. A run that read
no Macs never replaces a day that counted them. With that setting on, a run that cannot work out
which Macs are unmanaged does not rebuild such a day's summary, whatever it collected and even
right after the setting was changed. In a workspace with Jamf Protect or Jamf Security Cloud, the figures that
run collected from them are still added to the day's summary, so its open Protect alert count, for
one, can change.
The replacement keeps the day's Security Score when that run could not measure a factor the score
had counted, unless a change to **Leave unmanaged devices out** between them changed which Macs the
score counts. When it keeps the score, the run log says so in a `[warn]` line. See [Data Provenance](https://github.com/tonyyo11/jamf-reports-community/wiki/11-Data-Provenance)
for details on where each metric comes from.

Because the cadence determines the granularity, **build the collection cadence first**
(see [Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation)). Weekly collection produces
weekly trend points; irregular collection produces irregular timelines. An Excel report on a day
with no collection can add a point too (see the known limit below).

### Known limit: a point built from older data

In a Jamf Pro workspace, a day can get its point, and its daily summary, from data saved earlier.

- **A report while collecting fails.** When collecting brings nothing in and an Excel report is
  made that day anyway, the report can add the point from the last data collected, and nothing on
  the point says that it is old. With the default `jamf_cli.max_cache_age_hours` (`168`) that data
  can be up to seven days old; `0` sets no limit.
- **A report before the day's collection.** No failure is needed: an Excel report made before
  anything has been collected that day can add the point the same way.
- **A stopped collection.** A scheduled collection, or one the app starts by itself, that is
  stopped before it has fetched anything, for example by a refresh you start, can add the point
  too. Overview and Trends then mark the
  figures as cached while that day is the newest. A later collection that day that brings in
  data the point is built from replaces them. It does not when it reads no Macs (their saved data
  is missing or older than `jamf_cli.max_cache_age_hours`) and the point counted Macs, even if it
  brought in mobile device data. Nor does it, with **Leave unmanaged devices out** on, when it
  cannot work out which Macs are unmanaged. A point that nothing replaces that day stays.

What follows from such a point:

- Overview dates the last collection, and Trends its freshness banner, from when the newest daily
  summary was written. Overview can say the last collection was moments ago, and the banner can
  clear, although nothing was collected then.
- A scheduled **Refresh + Generate** run judges its metric alerts on today's point, also when that
  point came from saved data. A Generate-only run judges none.
- Later that day, a collection of every tier that is not forced is skipped as already collected:
  `junco collect --profile <name>` (`jamf-reports`, its name before 3.0, works until 4.0) with
  neither `--tiers` nor `--force`, for one. So an early report can make that day's later `junco
  collect`, or a **Run now** (`junco schedules run`) of a schedule that collects every tier, skip
  its collection. The background item's scheduled runs, catch-ups and retries, and
  `--scheduled-run` from your own scheduler, are not stopped by this check.
- The background item stops its hourly retries: see
  [Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).

To collect anyway, use **Refresh all** in the window toolbar, or run
`junco collect --profile <name> --force`. The **Refresh** button on Overview or Fleet
only re-reads what is on disk. **Data Sources** shows the date of each source's newest saved copy.

## Two historical stores

Trend data uses two on-disk stores, kept separate on purpose:

- **Daily summaries** (`snapshots/summaries/`) — one `summary_<date>.json` per day. The
  Trends screen is built from these. Since 2.11 nothing reads or writes dated CSV exports
  here (`archive_current_csv` is retired).
- **jamf-cli JSON history** (`jamf-cli-data/`) — cached API responses. The trend source
  for API-native summaries: OS adoption from `inventory-summary`, device-state trend from
  `device-compliance`, security posture from `security`.

The app's Trends screen reads these daily summary files. If the newest one cannot be read, Trends
shows the newest day it can read and does not say that a newer one was not. Treat `snapshots/`
and `jamf-cli-data/` as append-only — generated workbooks and PNGs are disposable output,
not the historical record.

## HTML report timeline

The self-contained HTML report has a **Trends** group: a chart of FileVault, SIP and
compliance from the daily summaries, with the daily values in a block of their own under
"Daily values". With `html.track_history: true` the group also appends each run's OS-version
snapshot to the history file and draws the OS adoption trend once two or more snapshots
exist for the same instance.
