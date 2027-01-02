# Dashboards

The sidebar has five groups, in the same order in every workspace: **Today** (Overview, Fleet, Devices,
Trends, Health Audit), **Security** (Security, Compliance), **Operations** (Patch & OS Updates, DDM
Blueprints, Policies & Profiles, Extension Attributes, Groups & Searches, Offline Outreach),
**Reports** (Report History, Automation) and **Configuration** (Config, Customize, Data Sources,
Backups, Settings). A row is left out when its product is not in the workspace and never moves.
Four rows hold more than one screen, picked with a switcher at the top of the page: Security
(Posture, Jamf Protect, Jamf Security Cloud), Compliance (Posture, Benchmarks), Patch & OS Updates
(Patch, OS Updates) and Report History (Generated, Run History). The sections below follow the five groups,
and **Where things moved** maps the 2.12 rows to them.
Every non-core screen can be hidden from **Settings → Sidebar Visibility**, which lists each
screen of a switcher row on its own and hides the row when every one of them is hidden; the core
screens (Overview, Devices, Data Sources, Settings) cannot be hidden. The sidebar also
follows the workspace's products: Compliance Benchmarks appears only with a Platform API
profile, and Jamf Protect only with Jamf Protect connected. A switcher row whose workspace has
only one of its screens opens that page alone, under the row's name. Devices is third in the
sidebar, so ⌘] from Overview reaches it in two presses. A Jamf School workspace and a Protect-only workspace show a
shorter list.

Most screenshots here use the app's demo data. The ones captioned "Test server" come from a
Jamf Pro NFR test server with four virtual Macs, so they show what a small real fleet looks
like; serial numbers and user names in them are blurred.

Most dashboards read cached `jamf-cli` snapshots already on disk — opening a dashboard
does not issue new API calls. Data is refreshed by collection (see
[Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation)).

A **health strip** sits above whichever screen you are on. It reports data sources that
have stopped collecting or fallen far behind their schedule, and any overdue or failing
schedule, with a **Collect now** action that re-collects just what is behind — so you do
not have to be on Security Posture to learn that security data stopped landing. It also
lists **Needs attention** items: things you have to act on. Most are warnings a run
logged, such as a webhook that rejected a card (button: Open Automation), a Jamf Protect
backup that was skipped or incomplete (Open Backups), a Jamf School collect that returned
no devices, saved data a report could not read, a large Fleet Drift change or a mobile
device list that could not be saved (each Open Run History). The app finds three more when
it refreshes: a scheduled Jamf Pro backup that has stopped (Open Backups), a workspace that backup
schedules cover, none of them with a time it can read (Open Automation), and a scheduled workspace that nothing can run for
(Open Config Doctor). An item clears itself when the
next run's check passes, or, for those three, when there is a newer backup, the
schedule is added again or `config.yaml` is put right. One about data that could not be read clears only when a later report reads
that data and finds it readable, or finds no file. The one about the extension attribute files is an exception: with no custom extension
attributes left in `config.yaml`, the next Jamf Pro workbook clears it without reading them.
**Dismiss** hides the items the strip names, three at most, on this Mac; the others
are named next. A hidden item
comes back when it clears and happens again. The unreadable schedule time and the workspace
that nothing can run for also come back when what they are about changes.
A stopped backup's item stays hidden while the same backup is still the
newest one kept and the schedule runs as often: more failed runs do not bring it back. It
returns after a newer backup has been kept and the backups stop again. With none kept at all, it
returns four hours after the schedule's next start, if that run keeps none either. See
[Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).

When the strip has nothing else to show, it says that another copy of the app is on this Mac,
and whether that copy can still start scheduled runs (button: Open Automation).

Every screen on this page reads jamf-cli data. With no jamf-cli connection, or no collect
yet, most of them have nothing to show. See [App Onboarding → Running without jamf-cli credentials](https://github.com/tonyyo11/jamf-reports-community/wiki/02-App-Onboarding#running-without-jamf-cli-credentials) for how a
Jamf School-only setup gets through onboarding. A Jamf School workspace has its own
Overview, Devices and Trends screens and a workbook of its own; see
[Jamf School](https://github.com/tonyyo11/jamf-reports-community/wiki/08-Jamf-School).

## Where things moved

| In 2.12 | In 3.0 |
|---|---|
| Overview, Fleet, Trends, Health Audit, Devices | The same rows, under **Today** |
| Device Lookup, Mobile Devices, School Devices | **Devices** (one list for every platform) |
| Security Posture | **Security**, Posture |
| Jamf Protect | **Security**, Jamf Protect |
| Compliance Posture | **Compliance**, Posture |
| Compliance Benchmarks | **Compliance**, Benchmarks |
| Patch Compliance | **Patch & OS Updates**, Patch |
| OS Updates | **Patch & OS Updates**, OS Updates |
| Generated | **Report History**, Generated |
| Run History | **Report History**, Run History |
| Automation | **Automation** row, under **Reports** |
| DDM Blueprints, Policies & Profiles, Extension Attributes, Groups & Searches, Offline Outreach | The same rows, under **Operations** |
| Config, Customize, Data Sources, Backups, Settings | The same rows, under **Configuration** |

A switcher row shows its screens as segments only when two or more are visible. A workspace with
only Jamf Protect (no Jamf Pro) has a **Security** row holding that one screen, with no switcher;
it does not show a row called "Jamf Protect". Links and bookmarks that name a 2.12 screen still
open that screen in its new place.

## Today

Overview, Fleet, Devices, Trends and Health Audit: where the fleet stands and how it is changing.

![Overview](images/overview.png)

- **Overview** — the fleet home screen: headline KPIs and score cards (including SIP,
  Firewall and Gatekeeper, chosen with Customize), an OS-distribution donut, top
  failing compliance rules, security-agent coverage, and recent activity. Where the environment has mobile
  devices, a **Mobile Devices** section shows the managed count, the OS-current and passcode
  shares and a Needs attention count that opens the Health Audit; a workspace with no Macs
  leaves the Mac sections out. A **Since last collect** section counts the Macs that
  enrolled, left, went stale, started checking in again, turned FileVault off, stopped
  reporting FileVault or changed macOS version since the newest collect on an earlier day,
  plus Compliance Benchmark rules newly failing, patch policy failures since the last weekly
  patch scan, and each security agent's coverage change. Where two days carry mobile
  figures, a **Mobile devices** part names both days and says how the managed count (and
  the count of iPhones, iPads, Apple TVs and Vision Pros), stale devices, jailbroken devices
  and the share on a current OS moved between them; a figure only one day has reads "Not
  measured", and one counted under a different rule on each day reads "Not comparable".
  The part is not shown once the newest mobile figures are more than eight days older than
  the newest daily summary.
  These rows are counts from the daily summaries, so they open no device list, and a
  workspace with mobile devices and no Macs gets the section too. A patch failure that drops off the
  list reads "No longer listed as failed", not fixed: Jamf Pro leaves out a download that is
  still retrying.
  The counts are stored in each day's summary, so they match the Fleet Drift tab of that
  day's workbook; a count the collect could not take reads "Not measured". Click a count
  to open those Macs in Devices: the list is rebuilt from the same two snapshots, removed
  Macs show as a list above the table, and a note says when a Mac is no longer listed, the
  rule has changed since or a snapshot is gone. Newly failing benchmark rules open Compliance
  Benchmarks. One
  line under the title says what is happening with collecting: collecting now, no data
  collected yet, a scheduled run that is overdue or failing, data that is days old, no
  schedule set, or collecting on schedule. Behind it are the facts: when the last collect
  was (taken from when the newest daily summary was written, which can be a
  [summary built from older data](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends#known-limit-a-point-built-from-older-data)), the day the figures are from, how many sources came from cache or are missing, when
  the next run is due, and, on a shared workspace, when another Mac is mid-run, so Refresh
  appearing to do nothing reads as "someone else is working" rather than a bug. Its buttons
  are Collect now and Open Automation, shown only where they help. The same line sits on the
  Jamf School and Jamf Protect-only Overviews. On a
  macOS 27+ host with AI insights enabled, an AI Fleet Insight card turns the same daily
  digest into a plain-language summary — see [AI Insights](https://github.com/tonyyo11/jamf-reports-community/wiki/03b-AI-Insights). The collecting line also says when a scheduled run should have fired but didn't — see
  [Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).
  Under the last section, a **Not shown here** list gives one line for each section the page
  does not draw, with the reason (for example "No mobile devices in the latest daily summary"),
  and "Your layout turns it off" for a section you hid in Customize Overview.
  Data source: daily summary digest (tier 3) — see [Data Provenance](https://github.com/tonyyo11/jamf-reports-community/wiki/11-Data-Provenance).
- **Issues** — on every Overview, an **issues** block lists every watched figure that is over its level: FileVault, patch
  compliance, stale Macs, stale and jailbroken mobile devices, mobile OS currency and the three
  Jamf Protect counts (open high-severity alerts, agents disconnected, Macs with signatures
  behind), each against a built-in level. A `below` or `above` rule you set under `alerts:` on
  one of these figures replaces the built-in level, whether or not alerts are switched on. Each
  row says since when ("since Nov 7 · 3 measured days", or "since at least Nov 8" when the
  history does not go back to the start), and links to the screen behind it. A figure the
  latest day did not measure is listed as **not measured**, and one the workspace has never
  collected is named as **not collected**, so a quiet block is never mistaken for an all clear.
  It shows at the top of every Overview: below the collecting line on the Jamf Pro
  Overview and above its sections (it is not one of the sections you arrange in Customize
  Overview), under the collecting line on the Jamf School Overview, and above the page on
  the Overview of a Jamf Protect-only workspace, where Jamf Protect rows do not link back to
  the page you are on. Two workspaces can be different Jamf Pro servers, so their figures are
  never averaged or listed together; figures across workspaces are in the report-group fleet
  CSV and workbook.
  Data source: daily summary digest (tier 3).
- **Fleet** — what the fleet is made of: the device count with a platform bar, a section for
  each platform, encryption (FileVault on Macs, data protection on mobile devices),
  supervision and enrollment method for mobile devices, and the last-seen tiles. Each row, bar
  segment and count opens Devices filtered to the devices it counts. A Jamf School workspace
  has Fleet and Devices too.
  The Overview's stale figure and the Devices list can differ: the Overview counts stale Macs
  from compliance data, including Macs with no Jamf binary, and the list counts from the
  device inventory and lists those Macs under their own reason. The list says so when you open
  it from the figure.
  Data source: the collected inventory of every platform (tier 1).
- **Devices** — every device in the workspace on every platform (Macs, iPhone, iPad, Apple TV,
  Vision Pro), one row each. Search by name, serial, user, asset tag or ID; filter by platform,
  Needs attention and one attention reason (each shows its device count); group by reason,
  department, building, site or location; sort by any column; export the list to CSV (its
  shown columns, plus Department when a listed device has one); right-click a row to copy its
  name or serial number. Lines
  above the list say which sources could not be read and what reading the Mac inventory
  skipped. Links from other screens (Fleet rows and Since last collect counts, for example)
  open the list already filtered, and **Show all devices** clears it.
  **Changed** lists the devices that changed in the last 7 or 30 days, for any change or one
  kind (OS version, FileVault, name, user, managed, stale or newly recorded), from the change
  log; a window that starts before the first recorded day is disabled, and under the bar the
  list says where history starts and names any rollout (a change on 20 or more devices in one
  day) in the window.
  Data source: the collected inventory of every platform (tier 1); the table shows what
  jamf-cli collected, and no CSV export is merged in.
  With **Leave unmanaged devices out** on (Config › Output › Device scope), a count that follows
  the switch opens the list with a removable "Unmanaged devices left out" filter; remove it to
  see the unmanaged devices, which the list never hides.
- **Device page** — double-click a device. It shows the device's readings with their source and
  date, a **Timeline** of what changed on it and when (see Data Provenance), its attention reasons, its groups, Jamf Protect, **Open in Jamf Pro** and, for a Jamf
  Pro device, **Refresh from server**, which reads that device again and saves the answer.
  A Jamf Pro Mac's page adds **What to do** (each risk factor with its points and remediation,
  the steps for a Mac without the Jamf binary, and management fields with certificate and
  contact-gap steps), its failed patch titles, and the DDM and MDM command lines from the
  device scan. When the security policy sets
  `fileVault_off_hardware_encrypted` to warning or not counted (lower than FileVault's own
  level), FileVault off on a hardware-encrypted Mac reads "Off (hardware-encrypted)" and
  adds no risk points; otherwise it reads plain "Off". A value Jamf
  did not collect shows neutral, not red.
- **Trends** — historical charts over archived snapshots, including SIP, firewall and
  Gatekeeper lines and, on macOS 27, an AI Trend Insight card that summarises how the
  offered metrics moved over the selected range. See
  [Historical Trends](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends).
  Data source: daily summary digest (tier 3) over time; see Data Provenance for metric
  definitions.
![Health Audit on a test server](images/live/health-audit.png)
*Test server: a Jamf Pro NFR server with four virtual Macs.*

![Config Doctor on a test server](images/live/config-doctor.png)
*Test server: a Jamf Pro NFR server with four virtual Macs.*

- **Health Audit** — instance health findings plus computer-group hygiene (empty and
  unused smart/static groups). Also hosts the Config Doctor's checks — config drift,
  Alerts rule validation, and Data accuracy (EA parse health, device-count
  reconciliation, EA coverage drift) — see [Diagnostics & Troubleshooting](https://github.com/tonyyo11/jamf-reports-community/wiki/09-Diagnostics-and-Troubleshooting).
  On macOS 27 an AI Audit Insight card suggests which findings to work first and what
  changed since the previous audit.
  A **Mobile Devices** card lists seven mobile findings (jailbroken, unmanaged, passcode not
  compliant, data protection off, OS behind, update errors, stale); each count opens
  Devices filtered to those devices, and Devices' **Needs attention** filter offers the same
  reasons.
  A **Management health** card shows how well each Mac is managed: MDM profile expiry,
  approval, attestation, battery and when each Automated Device Enrollment token expires. See
  **Management health** below.
  A **Management settings** card lists which of the server's SSO, client check-in,
  re-enrollment and log retention settings changed in the last 30 days, and when; it judges no
  setting. It also counts the server's restricted-software records (when the login can read
  them). The workbook's **Management Settings** tab has every saved value. On a fleet with no
  Macs the card leaves out check-in and restricted software.
  A **Server and admin health** card (Jamf Pro workspaces, jamf-cli 1.38.0 or later) shows the
  server's own credentials with the days left: the built-in certificate authority, the SSO
  signing certificate and each volume purchasing token, marked **EXPIRING** inside
  the warning window (`thresholds.cert_warning_days`) and **EXPIRED** once its date has passed. It also shows each Automated Device
  Enrollment instance's newest sync (a failing one is listed with its state and date), the
  volume purchasing licences, and the server's notifications. A row for a source that was
  never collected is left out, and the card is absent until a source has been tried. Admin
  hygiene rows (LAPS rotations pending, admin accounts and API clients, as counts only) appear
  only when you turn them on in Data Sources; see
  [Permissions & Access](https://github.com/tonyyo11/jamf-reports-community/wiki/13-Permissions-and-Access).
  A source the login cannot read says so instead of showing a figure.
  The **Deployments and patch policies** card lists, first, each enabled patch policy that
  cannot patch: its target version has no package in its title, so it can never install (and
  Jamf Pro refuses edits to it). It also counts the patch titles whose patch source is turned
  off, and the policies whose target package was not checked, apart from those not enabled, for
  example because the title configurations could not be collected or read, are from another day
  or have no answer for the policy, or because the policy's target is not a version number. A
  workspace whose patch titles are never collected (a Platform API profile, jamf-cli 1.35 to
  1.37, or the source turned off), with none saved and no failed collect of them, always shows
  "Target package not checked: patch titles are not collected" in place of the count while one
  of its collected patch policies is on. None of this changes a policy's warning or critical
  level. The workbook's Deployment Health tab gives the reason for each policy.
  Data source: `pro audit` (instance-config checks, fetched by the Run Audit button)
  and group lists (tier 1); the Management health card reads the `computers` snapshot.

### Management health

Management health reports how well each Mac is managed, from data a collect already saves. It
needs no extra permission and no new collect. Unmanaged Macs and Macs without the Jamf binary
are left out; they have their own lists.

Where it shows:

- **Health Audit**: a Management health card with a count for each finding below, out of the
  Macs that reported that field.
- **Devices**: the management findings are attention reasons you can filter on, and a Jamf Pro Mac's page lists its own.
- **Workbook**: a **Management Health** tab after Check-in Health. The tabs after it move one
  place to the right.
- **HTML report**: Needs attention gets a sentence for Macs with an expired MDM profile and
  one for an Automated Device Enrollment token that has expired or is about to.

What each finding means:

| Finding | What it means | What to do |
|---------|---------------|------------|
| MDM profile expired | MDM can no longer manage the Mac | Re-enroll the Mac |
| MDM profile expiring, still checking in | The profile expires inside the warning window. It renews when the Mac checks in, so a Mac that checks in and still shows here is not renewing | Look at why renewal fails on that Mac before the profile expires |
| MDM profile expiring, also stale | The profile is about to expire on a Mac that has stopped checking in | Nothing extra: the stale list already holds this Mac, and the profile cannot renew until it checks in. This is a count, not a warning |
| MDM profile expiring, check-in unknown | The profile is about to expire and the Mac has no check-in date | Check the Mac's record in Jamf Pro |
| MDM not user-approved | Some MDM features are unavailable on the Mac | Approve the MDM profile in System Settings › Privacy & Security › Profiles |
| Not MDM capable | The Mac cannot take MDM commands | Re-enroll the Mac |
| Attestation problem | The Mac's device attestation did not succeed. A Mac whose hardware cannot attest is not counted | Check the Mac's record in Jamf Pro |

The card also has plain counts with no judgement attached: attested and attestation pending,
battery needs service and battery capacity under 80%, Jamf binary versions behind the newest
in the fleet, supervised, enrolled through Automated Device Enrollment, Recovery Lock,
Activation Lock, external boot level, automatic login, Remote Desktop and Lockdown Mode.

Two more things to know:

- The warning window is `thresholds.cert_warning_days` in `config.yaml` (90 days when unset).
  Each Automated Device Enrollment token is shown with its expiry day and the days left, and
  is marked Expiring inside the same window.
- A field no Mac reports is left out, never shown as 0. If the inventory carries none of these
  fields, there is no card, tab or report line at all.

The card ends with an **Enrollment safety net** section, from jamf-cli 1.38.0, built from the
devices each Automated Device Enrollment instance assigns and the serials each computer prestage
holds:

- **Enrolled, in no prestage**: enrolled Macs no computer prestage holds, so a wipe will not
  bring them back under management. The first 10 serials show, then "N of M"; the count opens
  Devices with a **No prestage** filter. If the data behind the count has since been replaced,
  the list says so and shows today's.
- **Setup started in the last 30 days, no Jamf Pro record**: Macs Jamf pushed the enrollment
  profile to in the last 30 days that have no Jamf Pro record, because enrollment did not finish
  or the record was deleted. They are listed, not linked, since Devices has no record of them.
  A Mac is listed only when the inventory was saved at least an hour after the push, since a
  newer push may be a Mac that is still enrolling. Until then it is in none of these counts, so
  the card can show 0 Macs there and the workbook can still say that no Mac shows a finding. The app collects the inventory every two
  days unless you refresh it, so a Mac that did not finish enrolling can take about two days to
  appear, or longer when collects run less often.
- Counts with no judgement: Macs assigned and never enrolled, enrolled Macs not on this
  server's Automated Device Enrollment list, and devices that are not Macs.

It judges only when the device list and the inventory are from the same day and could be read,
and the login sees every computer; the no-prestage check also needs the prestage scope from that
day. Otherwise it says why it did not judge. The workbook's Management Health tab ends with the
same rows, and the HTML report's Needs attention names the Macs in no prestage.

A Jamf School workspace gets a Device health card instead; see
[Jamf School](https://github.com/tonyyo11/jamf-reports-community/wiki/08-Jamf-School).

### Present

**View › Present** opens a window for showing the fleet in a meeting. The menu item is
unavailable until the app has a workspace or demo mode is on. Present reads aggregate figures
from the saved summaries once, when it opens, and keeps them in memory; it writes nothing to
disk. With no collect yet it says "Present needs at least one collect" and covers nothing.
Once it finds a collect, the app's main windows are covered by a "Presenting in another window"
placeholder and minimized, so no sidebar, device list or sheet shows on a shared screen.
Workspace switching and demo mode are off while presenting, and a change of workspace or demo
mode ends the Present session.

Move between the steps with **Next** and **Back** or the right and left arrow keys; the footer
says which step you are on. The steps that have nothing to show drop out.

1. **Where we stand**: figures only, with no links. A Jamf Pro workspace follows the Overview's
   layout: the **Devices** count, the score cards you chose, the macOS adoption chart and the
   mobile figures, each only where the Overview would show it. A Jamf School workspace shows
   its device counts; a Jamf Protect-only workspace and other add-on workspaces show the
   figures they collect. Trend lines are never drawn, whatever the Settings switch says.
2. **What changed**: the Overview's **Since last collect** card, with rows that open nothing.
   It needs a Jamf Pro workspace with Macs and daily summaries from at least two days.
3. **Over time**: the Trends chart for one metric, with a **Metric** menu and a range switch.
   Changing the range here does not change the range on Trends. It needs daily summaries from at least two days.

Under the adoption chart and the step 3 chart, **Save image for slide** writes a PNG (the save
panel opens on the Desktop, named by the chart and its date) and **Copy description** copies a
text description of the chart. Both are in English.

**Figures only.** Present shows aggregates and never a device, user, host, tenant or credential
name. What it leaves out is listed under **Not shown here**, each with a reason: "This
workspace can't show it", "Your layout turns it off" or "Not shown while presenting".
Sections left out on purpose are the AI insight (generated text), the top failing rules and
security agents (device-level data), recent activity (it lists devices) and the sections that
show this Mac's folders and connection.

**Esc** or **Close** closes the Present window. The main windows stay covered until you
choose **Stop presenting** on one of them.

## Security

Security and Compliance. Each row holds its screens behind a switcher: Security has Posture, Jamf Protect and Jamf Security Cloud; Compliance has Posture and Benchmarks.

**Security coverage.** At the top of every Security part, a row counts the Macs that have each
layer (management, Jamf Protect, Jamf Security Cloud) with each layer's match rate and the date of
its snapshot, and every count opens Devices on exactly those devices. A layer whose data is not
collected, or is newer than the inventory by more than the limit it names, shows the reason in
place of a figure. There is no combined figure.

**Jamf Security Cloud.** A part for a workspace with a Security Cloud profile: the devices by the
risk category Jamf reports, how many of them match a device in your inventory, and the other
collected fields (platform, status, connector and deployment state) with the values as Jamf
writes them. A row for a platform that is not Apple's is counted apart and never as a Mac.

![Security Posture](images/security-posture.png)

- **Security Posture** — a weighted Security Score ring, per-control KPIs (FileVault,
  SIP, firewall, Gatekeeper), prioritized action items, an Actively Exploited Vulnerabilities
  card, and an OS-version donut. The vulnerabilities card counts the Macs whose macOS
  version a later release of the same version fixed an actively exploited vulnerability in,
  from the cached SOFA feed (CVE IDs and the newest release of that macOS version to update to).
  A Mac with no reported macOS version, or one whose fixes the feed does not list, is not judged:
  the card says how many, and counts the Macs behind a fix out of the Macs judged. Where the feed
  lists no release or could judge no Mac, the card says exposure is not known. Where a later
  release was not read in full, a count or a row's list of IDs says "at least", and a Mac for
  which nothing can then be named is counted as not judged. Known limit: a SOFA feed with a
  future-dated entry that names no version can leave Macs on the newest release as not judged.
  The rest follows the workspace's security policy (Config → Scoring): a control set to warning
  is not a P0 or P1 gap, an ignored one is left out, hardware-encrypted Macs with
  FileVault off are counted apart, and Macs that did not report a control are left out
  of its counts with a "not reported: N" note. On macOS 27 an AI Posture Insight card says which
  control to work first. Freshness chips show the age of the underlying data source.
  Data source: `pro report security` (tier 2) aggregates, device inventory and, for the
  hardware rule, the `computers` snapshot (tier 1).

![Jamf Protect on a test server](images/live/jamf-protect.png)
*Test server: a Jamf Pro NFR server with four virtual Macs.*

- **Jamf Protect** — Protect alerts, open alerts by age (under 24 hours, 1 to 7 days, 7 to 30 days,
  30 days or more, and "No date" where an alert has none), agent versions, and plans. Recent
  Alerts lists open alerts first, then by severity, before the 50-alert cut, with a Rule column.
  A **Jamf Pro match** card
  shows which Protect computers match a Jamf Pro computer (by hardware UUID or serial
  number, never by name), which have no Jamf Pro record, and which Jamf Pro Macs have no
  Protect record. The computers table shows each computer's signatures version and last
  disconnection reason, and a line above it says how many computers are behind the newest
  signatures in the tenant (the newest version any computer reports). A **Protect agents**
  card counts the computers whose signatures are behind, whose agent is behind the installer
  and that have been disconnected for more than a day, each as "N of M computers", or "Not
  evaluated" and the reason. The signatures and agent counts name the version they were
  compared with; the disconnected count does not. Below it, the disconnect reasons are
  counted. A count opens Devices filtered to those Macs, except in a Jamf Protect-only
  workspace, which has no device list. An agent on a plan with automatic updates off can be
  held back on purpose, so the card says so once the agent count is evaluated. Shows an explicit
  "Protect not detected" state for tenants that do not run Jamf Protect.
  Data source: Jamf Protect GraphQL API (separate OAuth2 credentials, tier 2).

- **Compliance Posture** — a compliance-band distribution donut (Pass / Low / Med-Low /
  Medium / High / No Data), control-coverage gaps, and a per-OS breakdown. When
  `compliance.baselines` configures more than one mSCP/STIG baseline (for example, one per
  OS or one per framework), each baseline gets its own donut; a device whose failure count
  exceeds that baseline's configured rule count is treated as No Data rather than a real
  High band. [Historical Trends](https://github.com/tonyyo11/jamf-reports-community/wiki/06-Historical-Trends) gains a matching baseline picker on
  its compliance-band chart once more than one baseline is configured. Control-coverage
  gaps follow the same policy; the legend under the bars explains warnings and
  not-counted controls. On macOS 27 the AI Posture Insight card also names the macOS
  version that accounts for most of the gap.
  Data source: per-device EA results for mSCP/STIG baselines (tier 1) and device inventory
  (tier 1).
- **Compliance Benchmarks** — per-benchmark compliance rates and device counts from the
  Jamf Platform API. Appears only when the environment has a Platform API profile; the screen shows a locked
  state for a Platform profile at tenant level or one with no data yet.
  Data source: Jamf Platform API `compliance-devices` (tier 1) and device inventory (tier
  1).

## Operations

Patch & OS Updates (Patch, OS Updates), DDM Blueprints, Policies & Profiles, Extension Attributes, Groups & Searches and Offline Outreach.

![Patch Compliance](images/patch-compliance.png)

- **Patch Compliance** — per-title patch compliance with a failures drawer; a "Days
  Behind" column and a Patch Velocity card chart how quickly titles reach adoption once
  released — see [Patch Velocity](https://github.com/tonyyo11/jamf-reports-community/wiki/06b-Patch-Velocity). Freshness chips show the age of
  the underlying data. Exports to CSV and PNG.
  Data source: `pro report patch-status` per-title (tier 2); per-device failures from
  `--scan-failures` (tier 1); title release dates from `pro patch-software-title-configurations
  definitions` (tier 2).
- **OS Updates** — managed software-update plan state, failed plans, and devices in an
  error state. **Update Statuses** and **Total Plans** show a dash when the newest summary counts
  fewer than the failures listed. Freshness chips show the age of the underlying data sources.
  Data source: `pro report update-status` plan summaries (tier 2); per-device failures
  from `--scan-failures` (tier 1).
- **DDM Blueprints** — Declarative Device Management status. On any Jamf Pro
  profile: DDM enabled N of M Macs, how many have reported, declarations by
  identifier with the Macs where each is inactive or invalid, and pending or
  failed DDM software updates — all from the weekly per-device scan. On a
  Platform API profile the blueprint deployment sections appear as well. Per-Mac
  detail is on the device page in Devices; failed and stuck MDM commands are in Health Audit →
  Command health.
  Data source: per-device `pro declarative-device-management status-items` (`pro ddm-status`
  before jamf-cli 1.29) (tier 1); Jamf Platform API
  blueprint definitions where available (tier 2).
- **Policies & Profiles** — a two-tab screen: policy configuration findings, and
  configuration-profile deployment status. A count that cannot be read shows a dash, not 0.
  Data source: `pro report policy-status` (tier 2) and `pro report profile-status` (tier
  2).
- **Extension Attributes** — a neutral per-EA browser: how many devices report each EA
  (not a coverage percentage — EAs are custom and often legitimately sparse, so the
  screen never grades them against 100%) and top-value distributions. A drift callout
  flags EAs whose device count dropped sharply since the previous collect, comparing an
  EA against its own prior value rather than an absolute target. **Adopt EAs…** lists the
  EAs jamf-cli collected, with a guessed type for each, and adds the ones you pick to
  `config.yaml` as tracked EAs or security agents; it can also import a CSV export once.
  Data source: per-device EA results (tier 1) and device inventory (tier 1).
- **Groups & Searches** — computer and mobile-device group inventory (smart vs. static)
  with each group's member count and description. Empty groups are flagged, and so are
  computer groups no policy or profile uses (from the Health Audit's **Analyze Groups**; mobile
  groups are not analysed), and a summary row also counts policies with no scope. Saved advanced mobile-device searches spell out their
  criteria, and the list is not cut off.
  Data source: Classic API computer/mobile-device group lists (tier 1, same as the group
  lists in Health Audit above), advanced mobile-device searches, and the latest Analyze
  Groups result.
- **Offline Outreach** — stale devices bucketed into outreach tiers (31–90 / 91–180 /
  180+ days) by stale age (the oldest date `thresholds.stale_basis` lists, by default the
  check-in) with a one-click clipboard mail-merge of the affected users.
  Data source: per-device last-check-in dates from device-compliance (tier 1) and device
  inventory (tier 1).

## Reports

Report History (Generated, Run History) and Automation.

- **Generated** — the library of reports already produced, with **Generate…** (a sheet:
  a template or your own sheets, the formats XLSX, HTML, PDF, CSV and CSV folder (one CSV per workbook tab), whether to collect
  fresh data first, and whether to run a Health Audit first), Export PDF, an inventory CSV
  export, and a **Period report** button that builds a
  start/end/change workbook for a rolling or calendar window — see
  [Period Reports](https://github.com/tonyyo11/jamf-reports-community/wiki/06c-Period-Reports).
  In a Protect only workspace (Jamf Protect, with no Jamf Pro or Jamf School) reports hold
  Jamf Protect data only, and the inventory CSV and the Period report cannot be made.
  Data source: generated report catalog (no single tier; see [Data Provenance](https://github.com/tonyyo11/jamf-reports-community/wiki/11-Data-Provenance) for report composition).

![Run History on a test server](images/live/run-history.png)
*Test server: a Jamf Pro NFR server with four virtual Macs.*

- **Run History** — streamed output from past collect and generate runs, including an
  "Explain this run" AI action on failed runs. A collect you start in the app (the first
  collect, Refresh, the Overview prompt, Collect now) is listed as "Manual collect"; at most
  the last 20 are kept. One the background item turned away because it was running records
  nothing — see [AI Insights](https://github.com/tonyyo11/jamf-reports-community/wiki/03b-AI-Insights).
  Data source: no tier (local log files, not API data).

- **Automation** — when the managed automation policy is on, this tab shows a single policy toggle that determines what the bundled background item runs for
  unattended collection and reporting, an Automation Health section (overdue/failing
  schedules), a Notifications section (Teams/Slack webhook configuration), and
  report-group management for consolidated multi-profile reports. When managed
  automation is off, it's the manual schedule editor instead. See
  [Scheduling & Automation](https://github.com/tonyyo11/jamf-reports-community/wiki/05-Scheduling-and-Automation) and
  [Automation Trust](https://github.com/tonyyo11/jamf-reports-community/wiki/05b-Automation-Trust).
  Data source: no tier (configuration and schedule management).

## Configuration

Config, Customize, Data Sources, Backups and Settings.

- **Config** — the `config.yaml` editor, with a read-only From config.yaml tab for what no
  other tab edits. See
  [Configuration & Templates](https://github.com/tonyyo11/jamf-reports-community/wiki/04-Configuration-and-Templates).
  Data source: no tier (configuration only).
- **Customize** — the chart options generated workbooks use: whether to save chart images,
  and one OS chart per major macOS version, plus a switch to write the HTML report with every
  workbook, and **Percentages**, whether percentages print with one decimal (the default) or as
  whole numbers. The Overview's Generate makes the Full Instance
  report; **Generate…** on Generated Reports, and `junco generate --template`
  (`jamf-reports`, its name before 3.0, works until 4.0), make
  the others. Overview score cards
  and sections are chosen on the Overview itself.
  Data source: no tier (user preferences).
- **Data Sources** — the inputs surface: cached `jamf-cli` data, **Adopt EAs**, and
  snapshot status. The **Environment card** at the top lists the products the workspace holds
  (Jamf Pro or Jamf School, Platform API, Jamf Protect) with each one's profile, sign-in
  method and newest data, and a pill when a profile another Mac wrote needs **Confirm** on
  this Mac. **Check**, **Remove** (Platform API and Protect, after a confirmation), **Add** and
  **Change** work per row. **Profiles not in an environment** lists jamf-cli profiles no
  workspace uses; a Jamf Security Cloud login set up in Terminal is attached from there with
  **Add to this environment**. When the login can see only some sites, the card says it sees N
  of M managed computers and reports cover only those.
  **Merging two workspaces:** when a Platform API workspace and a Jamf Pro workspace reach the
  same Jamf Pro server, open the Jamf Pro one and choose **Merge another workspace into this
  one** on the Environment card. The sheet lists what will be copied, what stays as it is and
  any folders read from outside the workspace, then merges. History from both is kept: a file
  only one side has is copied, an identical one is skipped, and when both have a file with the
  same name but different contents the target's stays and the source's goes to an archive. A
  damaged run record is not copied: it stays in the moved source folder, and the sheet does
  not name it. The
  source's profile becomes the target's Platform API profile, and the source folder moves to
  `_merged/<name>-<date>/workspace`, and the merge deletes nothing. When the two workspaces have
  different settings for account names, the sheet says before you merge whether a later removal
  takes them out of the copied files, and whether they stay in the moved source folder. The app's
  clean-up of older saved files covers the moved folder too: see [What saved snapshots
  hold](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations#what-saved-snapshots-hold).
  If the app quits or a step fails, a Resume button on the card continues from where it stopped.
  Known limit: if the target's
  `config.yaml` does not load when the merge comes to add the Platform API profile to it, the merge
  stops there and the sheet says which step failed and why. Nothing is lost: the source workspace
  stays in place, and the merge leaves that file as it is. Fix the file, then choose **Resume**. The
  Environment card, with **Resume** and **Start over**, is hidden while Data Sources finds that the
  file does not load, and comes back once it loads.
  Data source: no tier (local workspace cache status).
- **Backups** — snapshot and compare Jamf Pro configuration backups. **Diff Selected**
  compares two backups: the **Summary** view collapses objects taking the same change into
  one line, and objects that changed the same field to different values into one card with
  a line each, instead of printing every changed object in full. **Raw** is the whole
  jamf-cli payload, one click away, and **Copy** takes the diff to the clipboard. The
  Summary, and what **Copy** takes from either view, hide the common forms of passwords,
  keys and tokens. A hidden change still shows which field changed, as `<redacted>`. The
  **Raw** view on screen is not redacted, and text you select there is copied as it is.
  Hiding is best effort: read a copy before you share it. A workspace with Jamf
  Protect connected backs Protect up in the same backup folder (under `protect/`); a banner
  above the table says what the latest backup holds for Protect: object counts per
  resource, or that the Protect part is incomplete, failed or skipped, and why. On shared
  storage, where Protect is skipped by default, the banner explains what a Protect backup
  holds and offers **Back up Jamf Protect in this folder** for organizations whose storage
  policy allows it (`protect.backup_on_synced_storage`). The Jamf Pro part is a choice on
  shared storage too: the same banner holds **Back up Jamf Pro in this folder**
  (`backup.pro_on_synced_storage`). On a Mac where a backup schedule that covers this
  workspace has succeeded, and `backups/` still holds a scheduled or command-line backup that
  this Mac made with its Jamf Pro part, the next three scheduled or command-line backups that write files there still run,
  while Needs attention asks, then Jamf Pro is skipped until you choose. Each Mac counts its own,
  A `junco backup` you type counts too, **New Backup** does not, and a run stopped hard
  after it was counted keeps its count. A run that writes no file gets its turn back if the app can list the run's
  folder in full. It keeps its count if another backup was counted meanwhile or the count cannot be read or saved; its log then says so.
  Elsewhere, including a workspace backed up here only by the command, Jamf Pro waits for your
  choice from the first run. Setting it to false
  skips Jamf Pro without marking the run Partial. A backup whose Jamf Pro part was skipped is
  marked in the table and has no diff. A backup that is dated more than a day ahead, was not
  finished or has a record file that does not read says so under its name, is listed after the
  others (a sort by Backup, Files or Size can place it higher) and is never the latest one. **New Backup** refuses a label that begins with
  `scheduled-`, which is how the clean-up knows a scheduled backup. Diff
  compares Jamf Pro objects only, and its sheet says Protect is not compared.
  A Jamf School workspace with Jamf Protect shows Backups too and backs up Protect alone.
  Data source: `jamf-cli pro backup` and `jamf-cli protect backup` exports (tier 2).

- **Settings** — app preferences: the jamf-cli install/update check, **App updates** (whether
  Junco checks GitHub once a day for a new stable release; it never downloads one),
  connections,
  **Workspace location** (point every profile at a shared team folder — see
  [Security & Operational Considerations](https://github.com/tonyyo11/jamf-reports-community/wiki/10-Security-and-Operational-Considerations)),
  diagnostics, and Sidebar Visibility.
  The **Data & Charts** card holds the default trend range, **Skip expensive collections** and
  two display switches, both on by default. **Group small macOS versions** draws the macOS
  donuts on Overview and Security Posture with the six versions that have the most Macs and
  the newest release, and puts the rest in one grey Other slice; the details still list every
  version. **Show trend lines on cards** draws a small line on each Overview card and in each
  metric button on Trends; off leaves the figure and its change, and the cards still open
  their details. An organization can set both with a configuration profile; see
  [Managed Preferences](https://github.com/tonyyo11/jamf-reports-community/wiki/14-Managed-Preferences).
  Data source: no tier (app configuration).

### Keyboard shortcuts

| Shortcut | Menu | What it does |
|----------|------|--------------|
| ⌘0 | View › Cycle Sidebar | Steps the sidebar from full to icons only to hidden. In a narrow window it alternates between icons and hidden. |
| ⌘[ and ⌘] | View › Previous Tab, Next Tab | Moves to the previous or next row the sidebar shows; a switcher row is one stop. |
| ⌘1 to ⌘9 | View › Switch to *name* | Switches to the workspace in that place in the workspace menu. |
| ⌘R | File › Refresh | Refreshes the screen you are on. |
| ⌘F | File › Find… | Puts the cursor in the screen's search field: Devices, Health Audit, Generated, Automation and the log viewer in Settings. |
| ⌘D | App menu › Enable or Disable Demo Mode | Turns demo mode on or off. |
| ⌘? | Help | Opens this wiki in your browser. |

While Present covers the app's windows, every shortcut in this table except ⌘? is off. Present itself has no shortcut.

## Language

The app is in English, French, Spanish, German, Brazilian Portuguese, Italian and Japanese. It
follows your Mac's language, or the one set for Junco in System Settings › General ›
Language & Region › Applications. The translations are machine-made and best effort. Reports,
workbooks, logs, webhook cards and the command-line tool stay in English, so a report reads the
same whichever language the person who made it uses.
