# Data Provenance

Every number in the app comes from somewhere. Understanding the data source helps you
know what a screen shows (live snapshots or a once-per-day digest), when it updates, and
whether a metric includes all devices or just the ones you've collected data for.

The app uses three distinct data tiers. Most screens read one tier; some read two.

## Three data tiers

### Tier 1 — Per-device records

Raw `jamf-cli` API snapshots where each row is a device or device-related object. These
are the most detailed data: you can drill down to a specific device and see what it is.

Tier 1 kinds include:

- `ea-results` — one row per device's Extension Attribute result
- `device-compliance` — one row per device's per-rule compliance failures
- `computers` (device inventory) and `mobile-devices-list` (mobile inventory); `computers`
  also supplies the hardware facts the security policy's hardware rule reads (Apple
  silicon, T2 model identifier)
- `patch-device-failures` and `update-device-failures` — per-device scan failures
- `compliance-devices` — Jamf Platform API per-device control compliance
- `ddm-device-status` — one row per DDM-enabled device's declaration and
  software-update status
- `mdm-command-health` — one row per device's failed and pending MDM command counts

Feeds these screens:

- **Devices** list and device page (what jamf-cli collected; a risk rating counts a Mac
  as stale by your `stale_device_days` and `stale_basis`)
- The workbook's **Fleet Drift** sheet, which compares the `computers` snapshots of two
  different days
- **Groups & Searches** (member counts and descriptions come from the collected groups
  list, the unused flag from the Health Audit's Analyze Groups result)
- The device page's **Refresh from server**, which reads one device again and saves the answer
- Failure drawers in **Patch Compliance** and **OS Updates**
- **Extension Attributes** coverage and value distributions, and the custom EA and EA
  Warnings tabs in the workbook (read from `ea-results`, not from a CSV)
- **Jamf Protect** "Jamf Pro match": `protect-computers` joined to `computers` by hardware
  UUID or serial number, never by name
- **Compliance Benchmarks** (Platform API)
- **Compliance Posture** mSCP/STIG band distributions
- Per-device drill-down in error lists

### Tier 2 — Server-side aggregates

Pre-rolled summary reports from Jamf that return already-aggregated counts, percentages,
or status summaries, not per-device rows. These are real and current but lack the
per-device detail of Tier 1. If you need to see which devices failed, a Tier 2 report
alone won't tell you — you need the paired `--scan-failures` collection (Tier 1) to get
that detail.

Tier 2 kinds include:

- `pro report security` — FileVault, SIP, firewall, Gatekeeper percentages per the fleet
- `patch-status` — per-title compliance percentage and version distribution
- `update-status` — software-update plan summary and state counts
- `profile-status` — configuration-profile deployment status and rollup failures
- `policy-status` — policy configuration findings

Feeds these screens:

- **Security Posture** — FileVault/SIP/firewall/Gatekeeper rates and KPI counts
- **Patch Compliance** title-level compliance percentages
- **OS Updates** plan state and error summary
- **Policies & Profiles** configuration findings and policy counts

### Management settings

`sso-settings`, `client-check-in` and `re-enrollment` each save the group's settings (on/off
switches, the check-in frequency, the SSO configuration type and the MDM queue choice, as Jamf
names them) plus `lastChanged`, the date of the newest entry in the group's change history, and
`historyRead`, whether that history could be read. `log-flushing` saves the hour log flushing
runs and each retention policy's name and period. Never saved: the SSO configuration's
SAML and OIDC details, the group enrollment access name, and the user, note and details of any
history entry. A value of an unexpected type is left out, never shown as off or 0.

`restricted-software` saves `{total}`, the number of restricted-software records the login can
read, and nothing else: the names, process names, ids and messages are not saved. A server with
none saves 0, which shows as "0 records". An answer that is not a list of records saves nothing
and the collect is recorded as failed, so the line reads "Could not be collected", never 0; an
earlier count stays on the line with its date.

`patch-title-configurations` saves each patch title's ID and name, whether its patch source is
on, and the version of each package it holds, so a patch policy's target version can be checked
against them. Package names, publishers, categories and sites are not saved. A target is
checked only against title configurations from the same day as the patch policies, and not after a
later collect of them failed.

### Enrollment safety net

`ade-devices` saves, for each device an Automated Device Enrollment instance assigns to this
server, its serial, model, profile status, profile push time, prestage ID and instance ID, plus
how many instances there are. `computer-prestage-scope` saves the serials each computer prestage
holds, by prestage ID. Never saved: asset tags, descriptions, colours, assignment dates, sync
state or record IDs. A value of an unexpected type is left out.

### The change log (device Timeline)

The device page's Timeline and the Devices Changed menu read the **change log**, which is not
a collected kind. After each collect the app compares the newest kept snapshot of each source
(Jamf Pro computers and mobile devices, Jamf School devices) with the one before it and writes
the differences to a per-Mac index in Application Support, outside the workspace. In scheduled
and headless runs it also builds older days from kept snapshots, newest first, until the run's
time budget is used; a collect started in the app records today only. History therefore reaches
back no further than the snapshots kept, and a day with no snapshot, or one over the read limit,
shows as a gap with its reason. It records what the Devices list shows (name, user, OS version,
groups, managed, supervised, security controls and the stale verdict under the day's stale
rule), not last contact, serial or any account name beyond the username. The stale verdict of a
rebuilt day uses the rule that day's summary recorded; a day with none has no stale line.

The build runs only in a scheduled or headless run, after that run's collect, and stops when
the scan budget (`jamf_cli.scan_budget_minutes`, 30 minutes by default) is used, a refresh is
waiting in the app, or the run's own budget ends; it is skipped while another Mac holds the
shared-workspace claim, and a later run continues where it stopped. A collect started in the
app or with the included CLI records today only. Jamf School's build runs after its device
scan.

The log is stored in the app's Application Support folder, never in the workspace, in a
folder for each workspace and a file for each month. Folders are owner-only (0700) and files
0600, and the folder is excluded from Time Machine. It is not in a diagnostic bundle, a
backup, a webhook or the AI Fleet Insight's input. It holds about 10 bytes per device per
day (150 KB a month for 500 devices, 7.5 MB for 25,000) and is pruned to the kept snapshots;
a device that has left the source has its lines removed.

### Tier 3 — Daily digest

Once per collection run, the app writes one `summary_<date>.json` file of aggregated fleet
metrics for that day: total devices, compliance percent, patch percent, FileVault percent,
stale device count, security score, and related rolled-up numbers. It also carries, where the
environment has them, a `mobile` object (managed, supervised, passcode and OS-current figures
for devices that are not Macs), Jamf Protect and Jamf Security Cloud figures (computers,
matched share, alerts, risk categories), the `products` that landed, each security agent's
coverage, and four aggregate maps (macOS major version, model family, mobile form factor and
last-seen buckets). A figure nothing measured is absent, never 0. The
first collect/generate run of a given day writes the summary; a later run the same day
replaces it when it collected a source afresh, measured a metric the first run could not
(stale count, real mSCP bands instead of the proxy), or ran after **Leave unmanaged devices
out** was changed. A run that read no Macs never replaces a day that counted them. With
that setting on, a run that cannot work out which Macs are unmanaged (for example, it read neither
the computers list nor the compliance rows) does not rebuild such a day's summary, even right
after the setting was changed. In a workspace with Jamf Protect or Jamf Security Cloud, the figures that
run collected from them are still added to the day's summary, so its open Protect alert count, for
one, can change. One caveat: a
generate-time rewrite does not know which inputs were fetched live, so an upgraded
summary may omit the `collectionSources` map the morning collect recorded.

This is not live data. It holds the newest data saved when it was written, which is not always data
collected that day ([known limit](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends#known-limit-a-point-built-from-older-data)).

The Devices list and the device page never show a missing value as zero or off. A reading
is one of three things: a value the device reported (On, Off, or the value itself), **Not
reported** (the source was read and this device gave nothing for it), or **Not collected**
(the workspace holds no data for it: never collected, turned off, needing a product or the
Platform API, unreadable, or a failed collect). A real 0 is a reported value.

Feeds these screens:

- **Overview** — all KPI cards and donut charts
- **Trends** — all timeline charts
- **Overview issues block** — the selected workspace's health signals, judging the latest
  measured day against the history of measured days; a figure a day
  did not measure is shown as "not measured", never as 0
- **Stability index** on the Overview

Do not expect these screens to update immediately when a device changes. They reflect the
most recent collection run, which may be hours or days old depending on your schedule.

## Without a jamf-cli connection

None of the three tiers above populate without a jamf-cli connection. A workspace with
jamf-cli missing or never authenticated shows only what an earlier collect left in its
cache; every screen in this document stays empty until jamf-cli is connected and
collecting. There is no CSV mode (retired in 2.11): a CSV export is no longer merged into
**Devices** or read for workbook tabs, and the `csv-inbox` folder is ignored. See
[App Onboarding → Running without jamf-cli credentials](https://github.com/tonyyo11/jamf-reports-community/wiki/02-App-Onboarding#running-without-jamf-cli-credentials)
for how onboarding works before real credentials exist.

## Summary field derivations

This table shows where each Overview KPI number comes from:

| Metric | Data source | Tier |
|--------|-------------|------|
| Total Devices | Security report; falls back to inventory-summary | 2 |
| FileVault % | Security report FileVault encrypted / total | 2 |
| SIP % | Security report SIP enabled / total | 2 |
| Firewall % | Security report firewall enabled / total | 2 |
| Gatekeeper % | Security report Gatekeeper enabled / total | 2 |
| Compliance % | EA results (real mSCP/STIG bands) OR 4-control proxy from security report — the summary's `complianceIsProxy` field says which | 1 or 2 |
| Patch % | Share of devices on the latest version: sum of devices on latest / sum of devices, over titles that have devices; from `patch-status` | 2 |
| Stale Count | Device-compliance rows whose oldest counted date is more than `stale_device_days` days old; the dates are `thresholds.stale_basis` (default the last check-in; inventory and contact come from the `computers` snapshot) | 1 (+ 2 for inventory or contact) |
| OS Currency % | Share of Macs on the newest release of their own macOS major version, per the SOFA feed; Macs with no known version are left out of both numerator and denominator; can be disabled via `jamf_cli.collect_skip: [sofa]` | SOFA + 2 |
| Security Score | Weighted share of Macs passing each factor in `security_policy.score_factors` (Config → Scoring; by default the native Jamf Pro factors, plus mSCP and each security agent when configured), over the factors with data, under the workspace's security policy | 2 + config |
| Action items P0 / P1 | Security report counts under the security policy: P0 = FileVault, SIP or Firewall failing, P1 = Gatekeeper failing, over the Macs that reported the control | 2 + config |
| mSCP Bands | Pass/Low/Med-Low/Medium/High/No Data distribution from EA results per device | 1 |

## Zero vs. unknown

A metric that cannot be computed is shown as "—" (em-dash) and is excluded from the
Stability index and other aggregates. It does not count as 0%.

Examples:

- If you have not collected `ea-results` yet, Compliance % shows "—".
- If you have not collected `patch-status` yet, Patch % shows "—".
- If a device-compliance row has no day count and jamf-cli does not flag it stale, it does not
  count toward Stale Count. With `stale_basis` listing `inventory`, a Mac the `computers`
  snapshot dates but that has no inventory date counts as never inventoried: stale.

This is intentional: missing data does not drag down your health scores. When you add that
data source to your collection schedule, the metric appears and the index recalculates.

## Freshness

A strip above every screen reports data sources that are **failing** (two or more
consecutive collect failures) or **stale** (past three times their tier cadence), so a
source that stopped collecting is visible wherever you are working rather than only on the
screen that reads it. Per-source success and failure counts are kept in the workspace's
state files. See
[Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).

**Patch Compliance, Security Posture and OS Updates** each show a row of
per-kind freshness chips — one per raw jamf-cli kind that screen reads, showing the age of
the newest on-disk snapshot for that kind. A kind the screen expects but has never
collected renders a distinct red "never" chip rather than silently omitting it, so a
data source that stopped being collected is visible rather than invisible. A kind you have
turned off via Settings' **Skip expensive collections** toggle is not "expected" and does
not get a "never" chip.

**`jamf_cli.max_cache_age_hours`** (default `168`, i.e. 7 days) governs how the Tier 3
digest treats old cache: past this age, the daily digest reports the kind as absent
instead of serving the old snapshot as if it were current. Within the limit an older snapshot is
used, also on a day when nothing new was collected
([known limit](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends#known-limit-a-point-built-from-older-data)). This only applies to the
digest — the xlsx/HTML report sheets still render whatever cache exists, with their own
"data as of" subtitles, because a stale-but-complete report is more useful than an empty
one. Set the value to `0` or below to disable the age check and keep cache forever.

Both the digest's age check and its "which file is newest" pick are based on the
**timestamp encoded in the snapshot's filename**, not the file's modification time on
disk — so a cloud-sync provider (iCloud, SharePoint) re-stamping mtimes on sync cannot
make a fresh snapshot look old, or vice versa.

A snapshot recovered from a truncated file (a "salvaged" day) is excluded from the EA
coverage-drift comparison in Config Doctor — a partial day would otherwise be
misread as a real coverage change.

## Collection tiers and the "Collect now" button

Collection is split into three API-cost tiers. The per-device kinds (ea-results,
patch/update device failures, device-compliance) are expensive, so the app gates them
behind collection-tier prompts.

See [Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation) for the full collection
mechanics and presets.

The **Collect now** buttons in the app (on the health strip above every screen and on a
screen's stale-data banner) re-collect the tiers that are behind, ignoring cadence limits and
freshness checks. On the Overviews the stale-data banner is the collecting line, whose Collect
now runs every tier (on a Jamf Protect-only Overview, the Jamf Protect collect), and the line also carries the summary date, the cached and missing source
counts and their tooltip. Other screens keep their own banner and date chip. Use them when you need
the latest numbers right away.

## Report-only kinds

Many kinds are collected for the Excel and HTML reports but do not appear in any app
screen. These include:

- Policies, scripts, packages — excel **Policies** and **Scripts** sheets
- Sites, buildings, departments — excel demographic slicing
- Categories, app-status, software-installs — excel app-centric sheets
- Group lists (smart-computer-groups, classic-mobile-device-groups) — excel and HTML
  group hygiene analysis
- Audit and patch release dates — supporting data for trend calculations
- jamf-cli's dashboard (jamf-cli 1.31.0 or later) — one page of fleet-wide totals across
  Jamf Pro and, where the profile reaches them, the Jamf Platform API, Jamf Protect and
  Jamf Security Cloud. It is saved as `.html` under `jamf-cli-data/dashboard/` every two
  days and shown, open, in the HTML report right after the Needs attention list. With it in
  the report, the report drops the OS distribution, audit findings and catalog counts it
  repeats. Add `dashboard` to `jamf_cli.collect_skip` to stop collecting it.

This is intentional. The app focuses on device posture and compliance; detailed policy
audit trails and app inventories are report outputs, not interactive screens.

## Cross-reference: Historical Trends and period reports

The **Trends** screen reads `summary.json` snapshots. See
[Historical Trends](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends) for details on how these files are managed and
how the trend timeline is built from them.

A [period report](https://github.com/tonyyo11/jamf-reports-community/wiki/06c-Period-Reports)
reads the same Tier 3 summaries between two dates, plus your collected `ea-results`, and
prints the real snapshot date beside every figure — so a start date the fleet has no
snapshot for is stated rather than assumed.
