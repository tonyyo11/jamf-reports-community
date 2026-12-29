# Automation Trust

Unattended reporting has a failure mode that silent success can hide: the schedule stops
firing, or fires and fails, and nobody notices because there is no error on screen. This
page covers the four features that tell you your automation is actually running — the
data freshness strip, the dead-man switch, metric alerts, and webhook notifications.

For how to set up schedules in the first place, see
[Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation).

## What counts as a scheduled run

Two of these features — metric alerts and webhook notifications — plus Run History records
fire from **any** run of the report machinery, whether it comes from the app's own
schedules (managed or hand-built, run from the bundled background item) or from the
included `junco` CLI
(`jamf-reports`, its name before 3.0, works until 4.0). A `junco collect` evaluates metric alerts and posts the
notify digest exactly like a snapshot-only scheduled run; a `junco generate` or `html`
posts its digest like a jamf-cli-only run (it generates from cache, so it does not evaluate
alerts), and a complete `backup` posts its own. All record to Run History under a distinct
`cli-collect` / `cli-generate` / `cli-html` / `cli-backup` label,
so a self-scheduled cron/launchd job that calls the CLI is no longer invisible.

Every scheduled run also records **failing config checks** in its own log. A run collects
happily against a broken config and exits 0, so without this the config rots
invisibly for weeks. Only genuine failures surface — warnings are for a human reading
Config Doctor, and putting them here would make every run look broken.

The **dead-man switch is the exception** — it can only track a *schedule* the app itself
knows about (managed, hand-built, or imported from a legacy plist). It measures "overdue"
against a schedule's own expected fire time, and a cron job or a hand-written `launchd`
plist you wrote yourself is not one of those — there is no schedule record for the app to
compare against. So if you drive the CLI from your own cron/launchd, you still get alerts,
webhooks, and Run History, but the dead-man switch cannot tell that your timer stopped. For
dead-man coverage, add the schedule to the app instead — the Automation screen, or
`junco schedules add` — or add an external monitor
(see [The honest limitation](#the-honest-limitation)).

## The data freshness strip

The dead-man switch asks whether the schedule fired. This asks a different question:
**did the data actually land?** A run can fire, exit 7 (partial), and leave one source
months stale: the run log names the source, and the exit code says only that something did
not land. Before 2.7.0 that degradation was only visible on whichever screen happened to read
that source.

The strip sits across the top of the window on **every** screen, so you no longer have to
open Security Posture to discover that security data stopped landing five weeks ago. It
reports two conditions, worst first:

- **Failing** — the source failed **two or more consecutive** collect attempts. One blip
  is a transient server hiccup, and the in-run retry below already absorbs those.
- **Stale** — the source's last success is past **three times its tier cadence**: 36 hours
  for Refresh, 6 days for Inventory, 21 days for Scan. A source that has never landed on a
  workspace that has collected counts as stale too.

A source is reported once. Failing wins over stale, because a repeatedly-failing source is
stale *for a known reason* and the cause is the useful thing to show. On a brand-new
workspace where nothing has collected yet, the strip stays quiet rather than raising an
alarm per source. Once a workspace has collected anything, a source that has never been
attempted shows as **not collected yet**, as information rather than a warning, and the
next collect fetches it.

### It tries to fix it

- **Collect now.** The strip's button force-collects the tiers behind the reported
  sources and re-evaluates, so a red banner is somewhere to act rather than a dead end.
  When the only issue is a schedule one, the button is **Open Automation** instead.
- **Automatic re-collect.** While the app is open, a source that is behind is re-collected
  at most **once an hour**, and only the sources actually behind — healthy sources in the
  same tier are left alone. The rate limit survives a relaunch, so a crash loop cannot
  hammer an on-premise server. It looks at launch, when the app comes to the front, and
  every 30 minutes while the app stays open. It never starts while another collect is
  running — Initialize, Collect now, a refresh, or the background item — and simply tries
  again on its next pass.
- **In-run retry.** Within a single run, a source that fails on a general/network error or
  an HTTP 429 rate limit is retried once after a short pause, rather than waiting for its
  next scheduled turn — which on the weekly scan tier could be another seven days.
  Authentication and permission failures are **never** retried: they cannot succeed on a
  second attempt, and repeated attempts risk locking the account out. The per-device scan
  is the one exception for authentication: jamf-cli can reject a call because its token
  expired mid-request while the credentials are fine, so the scan first asks jamf-cli for a
  fresh token and retries that call once. It stops if no fresh token can be issued or the
  retried call is rejected again, and once credentials are fixed the next pass scans.
- **Same-day retries while the app is closed.** The background item retries a collect
  schedule that failed or came back incomplete — a source did not land — one hour after it
  started, then two hours after that, then four, and then waits for the schedule's next
  time. A schedule that runs every day is retried only on the same local day, so a run that started
  late in the evening gets fewer of these retries, or none. A retry only re-collects what is still
  due, so sources that already landed are not fetched again.
  If today's daily summary is still missing after those three retries, the
  collect keeps retrying every hour until midnight, so a laptop that was off the VPN until
  the afternoon still gets its day; it stops sooner when every source failed in a way another
  try repeats (see the next item). It also stops once the day has
  a summary, which an Excel report can write from older data: during a long outage the schedule
  can then be left with its three retries (about seven hours) until its next time
  ([known limit](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends#known-limit-a-point-built-from-older-data)). Report-from-cache schedules
  are not retried. A backup is tried once more the same day, at least an hour later, when it timed
  out, the login keychain was locked or the server could not be reached; the failure card says so, except for
  a schedule that covers several workspaces.
- **A Mac that is on only part of the day.** A daily collect runs at its scheduled time or,
  after the Mac was off or asleep, at its first background check after waking; that run is
  the day's run, so the scheduled time does not repeat it. **Run now** never moves or
  cancels the scheduled run.
- **One failure card a day.** A scheduled run that fails the same way again posts its
  failure card once a day per schedule and profile, not on every hourly retry. A different
  failure still posts, and a card that could not be sent is tried again.
- **Some failures are never retried automatically.** They fail identically every time until
  something outside the app changes:
  - a usage or credentials-gate error (exit 2)
  - credentials the server rejected (exit 3 — re-authenticate the profile)
  - a refused-by-policy error (exit 8 — the command is outside what this profile's API
    publishes)
  - a missing permission, which the strip names
  - a scope ID or environment ID the gateway rejects
  - an endpoint the connection does not serve
  - no DDM declaration data
  - Managed Software Update Plans turned off in Jamf Pro (OS update status and failures)
  - Compliance Benchmark titles that match none on the tenant

  Those sources stay in the strip so you can see them, but the hourly repair skips them,
  and so does the background item's same-day retry. That retry still tries a source whose
  credentials the server rejected (exit 3), so it lands once you re-authenticate. A run
  whose only missing sources fail this way still shows as Partial in Run History; it is
  just not retried. Pressing **Collect now** yourself does try them, on the assumption
  that you have just fixed the cause.

The strip re-evaluates after any manual refresh, not only at launch, so a collect you just
ran is reflected immediately.

### Sources that are skipped, not failing

On a Jamf Pro profile without Platform API access, four data sources — compliance devices,
compliance rules, DDM status and blueprint status — are served only by the Platform API.
Which profile runs them follows the workspace: with a `profiles:` block it is the `platform`
slot (no slot, an unconfirmed one, or one that reaches a different Jamf Pro skips them, with
the reason in the run log); without one it is the workspace's own profile. They are skipped rather than attempted, failed and reported every day, and the run log
says so. They never appear in the strip and the hourly repair never retries them. A
profile whose authentication method cannot be determined is *not* skipped: "we could not
ask" is never read as "not platform".

Sources you turn off on **Data Sources** (each source has a switch; they are written to
`jamf_cli.collect_skip`) are handled the same way: never attempted, even by **Collect now**,
never counted as failures, and left out of the strip. Any source can be turned off except the
ones the daily summary is built from. On a shared workspace, a source another Mac turned off or
on is collected as before here until you confirm the change in Config Doctor.

### Where the state lives

Per-source success and consecutive-failure counts are kept in the workspace, so "failing
for three runs" always describes now rather than history — a source that recovers clears
its own count. A run where any source did not land records a `[partial]` line in its log,
visible in Run History, and so does a device scan that could not write its data.

A collect where every source it tried failed writes no trend point for the day, rather than one
built from cached snapshots and dated today; an Excel report made that day can still add one
([known limit](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends#known-limit-a-point-built-from-older-data)). The next run that lands data writes it. A later
run that collects a source the day's point had to take from cache rebuilds that point, and
sources an earlier run collected keep counting as collected today. In a Jamf Pro workspace a
later run does not rebuild a point that counted Macs when it read none itself, or, with
**Leave unmanaged devices out** on, when it cannot work out which Macs are unmanaged
([Historical Trends](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends)).

## The dead-man switch

The dead-man switch treats the **absence** of a run as signal. It looks at every schedule
the app knows about — managed, hand-built, or imported from a legacy plist — and flags two
conditions:

- **Overdue** — the schedule is enabled, it should have fired at some past time, that
  expected fire plus a **60-minute grace window** has elapsed, and no run has recorded a
  finish at or after the expected fire. In short: it should have run and produced nothing.
- **Failing** — a run did record, and its most recent result reported failure. A schedule
  the app will not run at all, because it refuses the workspace or cannot read the
  schedule's time, is listed as failing too, with the reason.

A schedule can be both; overdue takes precedence, so you see the more urgent "nothing ran"
state first. Disabled schedules never raise an issue. The grace window absorbs a slow wake,
a slow collect, and clock skew without hiding a genuinely missed run. A scheduled time that
passed before the workspace existed is not a missed run either, so a brand-new workspace
does not open with every schedule overdue.

The expected fire time is computed backward from the schedule's cadence string; the
last-run result comes from the per-run status records the scheduled-run body writes
(`<label>_status.json` and the per-profile run status for all-profiles schedules).

### When the background item itself is off

If Login Items has the app's background item turned off (on a Mac that ran 2.12 it may be listed
as JamfReports), or it was never approved,
no per-schedule state can be trusted — nothing is firing at all. Rather than reporting every
schedule as overdue one at a time, this collapses to a single issue, **Background item
disabled**, with an **Open Login Items** button that takes you straight to the toggle. Turn
it on and the per-schedule state resumes on the next check. This applies only when something
is scheduled: with managed automation off and no hand-built schedules, the background item
is unregistered on purpose and nothing is reported.

An item that Login Items reports as not registered collapses the same way, to a **Background
item** issue marked *Not starting*, with the same button; it says to open the app. An item that is
on but has stopped waking leaves the schedules' rows in place and adds a **Background item**
issue, *Not starting*,
once the app has watched it for ten minutes: restart the Mac, then open the app. A record of the
last run that cannot be read or written adds a *Cannot check* issue, with no advice to restart.

### Where it surfaces

- **Overview collecting line** — when any schedule is overdue or failing (or the background
  item is off, not set up, stopped or cannot be checked), the Overview's one-line collecting status says so, with an **Open
  Automation** action. It keeps saying so while a collect runs or when no data has been
  collected yet, as a second sentence after that status.
- **Automation Health section** — the Automation screen lists each overdue/failing schedule
  with its expected-fire and last-run detail, or "All scheduled runs on time."

### When it re-evaluates

The health state is recomputed:

- At **app launch**, on the same pass that registers the background item and applies the
  automation policy.
- When the app **returns to the foreground** (Mac wake / app focus).
- **Every 30 minutes** while the app stays open, even without a foreground event.
- On the **Overview screen's refresh** (its collecting line recomputes with the tab's data).
- On **every wake of the background item itself** — every five minutes, whether or not the
  app is open, right after any due schedules run.

### Headless coverage

The background item is the primary checker now, not the GUI: every wake evaluates the whole
set of schedules and can post the overdue digest, whether or not the app has ever been
opened on that Mac. An external scheduler calling `--scheduled-run` directly also triggers
the same check at the end of its own run, so a self-written cron/launchd job that drives the
CLI still contributes to the digest — it just cannot itself be measured for overdueness (see
[What counts as a scheduled run](#what-counts-as-a-scheduled-run)).

The once-per-day marker for the overdue digest is a file in the workspace
(`overdue-notify`), shared across every wake and the GUI, so the digest is sent at most once
per calendar day no matter which one notices first. The app's "Automation is off" card has
its own marker (`ticker-off-notify`), so it still goes out on a day the digest already has.

### The honest limitation

Nothing reports by itself a background item that does not run (off, not set up or stopped) on a
Mac where nobody opens the app or runs a command. The app, `junco check` and
`schedules list` can tell, but someone or something has to run them, and a stopped item sends
no webhook card. For that case use an **external monitor**: the `check` script on
[Deploy with Jamf Pro](https://github.com/tonyyo11/jamf-reports-community/wiki/15-Deploy-with-Jamf-Pro),
a heartbeat check, or a report-freshness alert on the output directory. An MDM extension
attribute on Background Task Management state can also find an item that is off or not set
up. It misses a stopped one, because Login Items can show the item as enabled while it is
never started: for that case rely on one of the other three. While the item runs, the
dead-man switch runs every five minutes whether or not the app is open, so the gap is the
one thing that runs everything else not running.

The same gap opens when nobody is logged in. The background item is a per-user launch agent
and the dead-man switch runs inside it, so a Mac at the login window runs nothing and reports
nothing. Set `notify.heartbeat: true` and alert on a day with no heartbeat card; that is the
only signal that works when the Mac cannot speak.

## Metric alerts

Metric alerts watch the numbers in the daily summary and fire when a threshold is crossed.
They are configured in the `alerts:` block of `config.yaml` and are **off by default**.

Each rule names a metric, a comparison, a threshold, and (for `drops_more_than`) an optional
lookback:

```yaml
alerts:
  enabled: true
  rules:
    - {metric: "filevault_pct", when: "below", threshold: 90}
    - {metric: "patch_pct", when: "drops_more_than", threshold: 5, lookback_days: 7}
    - {metric: "stale_count", when: "above", threshold: 50}
```

**Comparisons (`when`):**

- `below` — fires when the value is below the threshold.
- `above` — fires when the value is above the threshold.
- `drops_more_than` — fires when the value fell by more than the threshold (percentage
  points for percentage metrics) versus a prior summary. `lookback_days` (default 7, 1 to
  3650) sets how far back the prior is read; a rule outside that range is ignored and Config
  Doctor names it. `below`/`above` do not read it.

**Metric keys.** 42 in all: 23 are percentages or 0–100 scores and 19 are
whole-number counts (one, `server_credential_days_left`, counts whole days and is evaluated once per credential, `below` only). The mobile, Jamf Protect and Jamf Security Cloud keys never fire for a
workspace that has no such data.

| Group | Percentages / scores | Counts |
|---|---|---|
| Macs | `filevault_pct`, `compliance_pct`, `os_current_pct`, `patch_pct`, `sip_pct`, `firewall_pct`, `gatekeeper_pct`, `secure_boot_pct`, `bootstrap_pct`, `xprotect_pct`, `cve_pct`, `mscp_score_pct`, `security_score` | `stale_count`, `action_items_p0`, `total_devices` |
| Mobile devices | `mobile_os_current_pct`, `mobile_passcode_pct`, `mobile_supervised_pct`, `mobile_data_protection_pct` | `mobile_stale_count`, `mobile_jailbroken_count` |
| Jamf Protect | `protect_matched_pct` | `protect_computer_count`, `protect_open_alert_count`, `protect_high_alert_count`, `protect_signatures_behind_count`, `protect_agent_behind_count`, `protect_disconnected_count` |
| Jamf Security Cloud | `security_cloud_matched_pct` | `security_cloud_device_count`, `security_cloud_high_risk_count` |
| Jamf Pro server health | | `server_credential_days_left`, `jamf_pro_notification_count`, `laps_pending_count`, `ade_sync_failing_count` |
| Deployments and patch policies | | `app_installers_at_level_count`, `patch_policies_at_level_count` |
| Management health | `mdm_profile_not_expired_pct`, `user_approved_mdm_pct`, `automated_enrollment_pct`, `attested_pct` | |

A management share counts Macs, not report rows: each managed Mac is one record, built from its
`computers` and `device-compliance` rows together as the Devices screen builds it, and it is
in a share only when it reports the field (a Mac whose two rows disagree on it is in none).

### How and when alerts fire

- **Only on runs that collect.** Alerts evaluate after a run that produced a fresh summary
  — `snapshot-only` or `jamf-cli-full`. A `jamf-cli-only` run generates
  from cache and never evaluates alerts.
- **A rule whose metric has no data that day never fires.** Missing data is not an alert —
  that gap is the dead-man switch's job, not an alert's.
- **`drops_more_than` needs history.** It only fires when a prior summary at least
  `lookback_days` old exists. It also deliberately skips a `compliance_pct` comparison that
  spans a measurement-basis change (the four-control proxy versus a real mSCP failure
  count), so switching on `compliance.baselines` does not fabricate a large false drop, and a `patch_pct` comparison across the 2.9 change from a per-title mean to the device-weighted figure.
- **Once per day per rule.** A second same-day run does not re-card a rule that already
  fired, but a rule that trips for the first time later the same day still alerts.
- **One card per run.** When at least one rule trips, a single attention-styled card is
  posted with a fact per tripped rule.

Metric alerts reuse the `notify:` webhook and add no URL of their own, so they require
`notify:` to be enabled with an `https://` URL. If alerts are enabled but no usable webhook
is configured, the run warns loudly (Console and Run History) rather than going silent.

A rule with an unknown metric or comparison, or a missing/invalid threshold, is ignored
rather than failing the whole config — and each ignored rule is surfaced in the in-app
**Config Doctor** (the Alerts checks), in the logs, and in Run History, so a typo is
visible rather than a quiet no-op.

### Alert rules and the Overview's issues

Separately from the webhook, a `below` or `above` rule on FileVault, patch compliance, stale
Macs, the mobile figures or the three Jamf Protect counts also sets the level the Overview's
issues block judges that figure by, in place of the built-in one, whether or not
`alerts.enabled` is true. `alerts.enabled` only governs whether a card is sent. A
`drops_more_than` rule and a rule on any other figure are not shown in the block; they keep
working for the webhook.

## Webhook notifications

All of the above — plus routine run digests — reach you through one opt-in webhook per
profile. Configure it in the `notify:` block of `config.yaml`, or in the **Notifications**
section of the Automation screen (enable, choose Microsoft Teams or Slack, paste the
`https://` incoming-webhook URL, pick a detail level, and send a test card):

```yaml
notify:
  enabled: false
  provider: "teams"   # teams | slack
  url: ""             # https:// incoming webhook URL
  detail: "full"      # full | minimal
  heartbeat: false    # true: one "background item ran" card a day
```

Five kinds of card are posted:

- **Run digest** — after a successful scheduled run (report name, status, profile).
- **Failure** — a run that errored, or a backup that lacks a product's part, in a red/attention
  style.
- **Metric alert** — a tripped threshold, in an attention style with ⚠️.
- **Overdue** — the dead-man digest when a schedule missed its run.
- **Heartbeat** — with `notify.heartbeat: true` (off by default; the Notifications section's
  **Send a daily heartbeat**), one short card a day from the background item saying it ran, so
  a receiver can alert on a day with none. It carries no device counts or names.

### Egress discipline

Cards are a doorbell, not a data channel. They carry aggregate metrics, statuses, and
operational names (profile, schedule name, run status) only — **never report files or
device-level rows**. Failure text is redacted before it leaves the host. The webhook URL
must be `https://`; an `http://` URL is refused and the Notifications panel warns that
nothing will send.

For a high-security or headless deployment, set `detail: "minimal"`. Minimal reduces every
card to event facts — counts and statuses such as "2 alert rules tripped", "run failed",
"CSV folder: Not written", or "1 schedule overdue" — with no metric values, no error text, and no
schedule names. The card becomes a signal that something happened, with the detail kept on the host.

## See also

- [Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation) — managed automation, the
  per-schedule builder, run modes, and collection cadence.
- [Security & Operational Considerations](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations) —
  the webhook egress model and the background item's threat model.
- [Diagnostics & Troubleshooting](https://github.com/tonyyo11/jamf-reports-community/wiki/09-Diagnostics-and-Troubleshooting) — the Config Doctor
  and Run History.
