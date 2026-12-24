# Config reference: notify, retention, display, devices, html, security policy, agents, EAs, charts, branding

Moved out of `CLAUDE.md` verbatim on 2026-12-08 so the always-loaded file holds rules only. Read the section for the area you change; add new notes for this area here, not to `CLAUDE.md`.

### notify config (v2.2.0 — opt-in webhook digest)

```yaml
notify:
  enabled: false        # OFF by default
  provider: "teams"     # teams | slack
  url: ""               # https:// incoming webhook URL
  detail: "full"        # full | minimal (2.6) — minimal sends event facts only
  heartbeat: false      # true: the background tick posts one "still running" card a day
```

Read by `NotifyConfig` (the scheduled-run webhook digest). Editable in-app via
the shared `NotificationsCard` (Views/NotificationsCard.swift), rendered by
both AutomationView (managed mode) and SchedulesView (unmanaged mode, the
per-schedule builder) — notifications apply to any scheduled run, so neither
mode requires hand-editing the YAML. Backed by
`NotifyConfigLoader`/`NotifyConfigWriter` — the AIConfigLoader/Writer pattern: a
scoped read/atomic write of ONLY the `notify:` top-level key, deliberately not
routed through `ConfigService`'s managed-key contract. Report *grouping* is NOT
a config.yaml key — `report_groups` lives on the app-level `AutomationPolicy`
(`@AppStorage`), edited in `AutomationView`.

**Daily heartbeat (unreleased).** `notify.heartbeat` (default false; `NotifyConfig.sendsHeartbeat`)
makes the background tick post one short card per workspace per local day after its due schedules
ran (`ScheduledRunSignals.notifyHeartbeats`, called from the tick's post-run hook in
`App/Tick.swift`; no GUI path sends it, nor a `--tick --now` Run now), so a receiver can alert on a day without one when the Mac
or the background item stops. Facts come from `heartbeatFacts`: Profile and Status ("Background item
ran"), and in `full` detail the date of the newest `summary_*.json` (`SummaryJSONParser.newestSummaryDay`);
never a device count or name, and `minimal` drops the date. In `full` detail a Jamf Pro backup the next
backup would hold back adds a `Jamf Pro backup` fact in fixed English (`ProBackup.cardValue`: no choice made
yet, waiting for confirmation on this Mac, or config.yaml could not be read; the operator's no adds
nothing); the success card (`successFacts`, sent after a collect, generate or snapshot run and after an Ok CLI
`backup`, never for a Partial backup) carries the same fact, and reads Status `Partial` in a warning
tone when the run's outcome is Partial. It sends only for a usable webhook that
`SharedConfigPin.effectiveNotify` allows, with the pinned heartbeat setting standing when the key
drifted (`notify.heartbeat` joins `notify.url` and `notify.detail` in the pin). The card is the plain
digest card from `WebhookNotifier.send`, through `DayMarker.sendOnce` with the stamp under
`AppSupport/heartbeats/<profile>` (per Mac, never in the workspace, only after a confirmed send). A
value that is not a boolean reads as off instead of failing the decode of config.yaml
(`NotifyConfig.init(from:)`), and Config Doctor names it through `fileReadBooleanRows`. The Notifications
card has a "Send a daily heartbeat" switch; `NotifyConfigWriter` writes `false` only where the file already
sets the key. Failure cards are limited to one per local day per schedule label and profile for the
same failure (see the `WebhookNotifier` row).

One case reads differently on a success card and in Run History. A scheduled report whose collect
stood down for another Mac, and which then wrote its report with no failed sheet and nothing
unread, is recorded as skipped, so its card reads Status `Success`. Run History reads a skip from
the log's markers instead: it shows Partial while the `[partial] stood down:` line is within the
log's last 1 KB, and Ok once later lines have pushed it out.

**Webhook egress discipline (2.6).** Cards never contain report files or
device-level rows — only aggregate metrics, statuses, and operational names.
Every card ends with `WebhookNotifier.footer`: "Jamf Reports application notification", `branding.org_name` (through `ConfigSchema.displayText`, full detail only) and the send time in the Mac's zone; Teams cards open with a header band colored by `WebhookNotifier.Tone`. `notify.detail: minimal` reduces every card to event facts (counts/statuses, no
values, no error text, no schedule names) for headless/high-security hosts. The
failure card's error text goes through `LogRedactor.redactedForSharing` with the
profile's tenant and environment IDs before egress; all titles/facts pass
`WebhookNotifier.sanitize` (Slack mention/link escaping), and the Teams cards also
pass `sanitizeForTeams`, because Teams renders Markdown in TextBlock text and in
FactSet titles and values (a backslash goes before a backslash, asterisk, bracket or backtick, before an
underscore that is not between two letters or digits, and before a line-leading `#`, `-`, `+` or
`N.` followed by a space). Fact assembly (and the
minimal-mode reduction) lives at the call sites (`HeadlessRun.swift`,
`WorkspaceStore+Automation`); the `WebhookNotifier` builders stay dumb formatters.

### retention config (v2.2.0 — admin-controlled snapshot lifecycle)

```yaml
retention:
  enabled: false           # OFF by default — raw snapshots kept indefinitely
  mode: "archive"          # archive (move to archive_dir) | delete
  snapshot_keep_days: 365  # age horizon (<=0 disables the age rule)
  snapshot_keep_count: 0   # newest-N floor per kind (0 = none)
  include_summaries: false # leave the durable trend summaries alone
  archive_dir: ""          # default <workspace>/_archive (distinct from output.archive_dir)
```

Raw `jamf-cli-data/<kind>/` snapshots are a reporting input (per-device
day-over-day history), so retention is **off by default** — nothing is removed.
When enabled, a file is kept if EITHER the age horizon or the count floor
protects it. Non-snapshot subdirs (`state`, `sofa`) and `_`-prefixed dirs are
never swept, and within a swept folder only files named with the app's own snapshot stamp
(`SnapshotRetentionService.isSnapshotFile`) or a canonical `summary_yyyy-MM-dd.json` are
candidates (2.9), so a `data_dir` aimed at another folder moves or deletes nothing else.
The age and newest-N rules go by the date in the snapshot's name (`CloudStorage.snapshotTimestamp`,
`CloudStorage.summaryDate`), clamped to now, never by mtime, which a sync provider restamps on
download; a name with no valid date falls back to mtime.
Swift: `SnapshotRetentionService.sweepIfDue` runs in `CollectRouter`, once per run that
passes the environment gate and before any product collects (once/day via a `.retention-last`
marker at the workspace root, OUTSIDE the swept tree), so Jamf Pro, Jamf School and
Protect-only workspaces all sweep, on every collect path including headless scheduled runs; the old RefreshCoordinator delete-at-90d sweep was removed.
**Behavior change:** existing app users move from auto-pruned-at-90d to keep-everything.
Per-device raw-history *rendering* (reading dated raw snapshots, not just
summaries) is a planned follow-up; retention makes the raw durable for it.

### display config (2.12 — percentage precision)

```yaml
display:
  percent_decimals: 1   # 1 (default) or 0; anything else reads as 1, Config Doctor names it
```

`PercentFormat` (`Models/PercentFormat.swift`) is the one way a percentage is printed:
`text(_:)` rounds half away from zero to `decimals` and never prints 0% or 100% for a share
strictly between them; `text(_:beside:)` adds a decimal when rounding would reach the threshold
the figure is printed against; `points(_:)` and `changeNumberText(_:)` print changes, which
`TrendChange` and the other change sites take between the figures as printed. Only display
rounds: stored figures, thresholds and alert comparisons keep full precision. The engine reads
`config.percentFormat` (CoreDashboard, SchoolDashboard, HtmlReport, `Workbook(percentFormat:)`,
whose `0.0%`/`0%` numFmt and CSV-folder text follow it); views read `\.percentFormat`, set at
the root from `WorkspaceStore.percentFormat` (`DisplayConfigLoader`, `.standard` in demo mode);
alert cards, the AI inputs (`FleetInsightInput.percentFormat`, `ReportNarrativeInput`) and the
period report take the workspace's format; the cross-workspace fleet CSV and workbook keep
`.standard`. Customize › Percentages writes it through `DisplayConfigWriter` (`saveBlock`).
Already-whole labels (pie labels, the Trends hero, compact cells) use `PercentFormat.whole`.
`PercentFormatTests.testNoPercentageIsPrintedOutsideTheFormatter` fails on a hand-built
percentage outside the allow-list; axis ticks, SVG coordinates and jamf-cli's own strings are
not routed.

### devices config (3.0 — leave unmanaged devices out)

```yaml
devices:
  exclude_unmanaged: false   # default; true leaves Jamf-unmanaged devices out of the figures
```

A population choice, not a threshold or a display format. The key is absent from a config that
does not set it: `ConfigService.apply` writes it only when it differs from the file, and turning
it off removes the key and an empty `devices:` block, so on-then-off leaves the file as it was.
Readers: `DevicesConfig` in `Engine/ConfigDecoder.swift` (a non-boolean reads as off),
`ConfigSchema` (`devices` is a known block), `ConfigState.excludeUnmanaged` and `ConfigService`,
`FleetScope.load(profile:)` for engine-adjacent code and screens (the saved `config.yaml` only,
never an unsaved edit; nil when the file cannot be read, so a caller says the scope is unknown
instead of counting every device), Config Doctor (`switches`, which names a non-boolean such as
`yes`) and `ConfigEditedKeys`. The key is not in `SharedConfigPin`: on a shared workspace one
peer's flip changes every Mac's figures from its next run, and each day's `fleetScope` marker
names the basis it was counted under. Config > Output > Device scope edits it, for Jamf Pro and
Jamf School workspaces only (`ConfigView.offersDeviceScope`, the `SecurityCoverage.hasInventory`
gate); Protect-only and Security Cloud-only workspaces have no device record with a managed flag.
See "Fleet scope" in `app-architecture.md` for what it changes.

### html config (2.9 — HTML report with every workbook)

```yaml
html:
  with_workbook: false   # write the HTML report beside every report workbook
  track_history: false   # read by HtmlReport, outside the decoder
  history_file: ""       # likewise
```

`html.with_workbook` (default off) is decoded by `HTMLReportConfig` (`writesWithWorkbook`).
A value that is not a boolean reads as off instead of failing the decode of config.yaml, and
Config Doctor names it through `fileReadBooleanRows`, as for `track_history`. When on,
`ReportEngine.writeHTMLWithWorkbook(besideWorkbook:template:aiNarrative:onLine:)`
(`ReportEngine+HTMLWithWorkbook.swift`) is the one implementation: it writes the profile's HTML
report beside a finished workbook, named as the workbook is with `.html`
(`ReportEngine.htmlURL(besideWorkbook:)`; run rotation moves it with its workbook), from the same template's `htmlSections`, through
`generateHTML`, so the strict-manifest pre-flight, the manifest, the `[ok] sha256:` line and
`html.track_history` apply as for any HTML report. `html.history_file` must end in `.json`, follows the report-folder rule (`WorkspacePaths.resolve(reportsFolder: true)`: never `/Users/Shared`, `~/Public` or `/tmp`, even with the opt-in) against the profile's workspace (`HtmlReport.workspaceURL`: the workspace of the profile the caller names when it has a config.yaml, else the parent of `dataDir`, which is wrong for a non-default `data_dir`), is pinned in `SharedConfigPin`, and is read through `BoundedFile` (8 MB, regular file only; a bigger or non-regular file is left as it is with one `[warn]`), and
`HtmlReport.resolvedHistoryPath` appends only to a file that is absent or already holds the
history array; anything else logs a `[warn]` and is not written. Its callers, each straight after
`engine.generate`: `CLIBridge.generate` (every GUI generate: the Overview, onboarding's first
generate, the Generate sheet's XLSX), `scheduledRunSingle` (`HeadlessRun.swift`; the HTML joins the
run's artifacts, so the status JSON carries `html_report_path`) and the included CLI's
`generate` (before the workbook path is printed, which stays stdout's last line).
`CLIBridge.generate(htmlWithWorkbook:)` is `false` only from `generateAll` when `.html` is among
its formats, so that run's one HTML comes from the HTML step, named `jamf_report_…`. A failure
logs one `[warn] HTML report not written: <reason>` line (`htmlWithWorkbookFailureMarker`) and
nothing else: never `[partial]`, which Run History reads as Partial and the tick answers with a
same-day retry no retry could fix. The workbook, the exit code and the run's success stand. An
HTML that was written without one of the sources it counts (a damaged computers snapshot, the
audit or, in a report with the Audit findings section, its Platform API checks, a patch or update device failure scan, or a Protect file in a Protect-only workspace) is
different: the helper returns its `unreadSources` beside the file, and the three callers end the run partial (exit 7) and name them,
as for an HTML report on its own, with no same-day retry. Not
covered: `schoolGenerate` (there is no School HTML report), `FleetWorkbookEmitter` and the
period report. The Customize screen's **HTML report** card writes the key through
`HTMLReportConfigWriter` (a scoped `saveBlock` like `ChartsConfigWriter`; turning it off where
the file never set it writes nothing) and `HTMLReportConfigLoader` reads it for the card and for
the Generate sheet, whose "What will be written" list adds the HTML file when
`GenerateSheetState.writesHTMLWithWorkbook` (XLSX ticked, HTML not, not the School template).

### security_policy config (2.9 — per-workspace security-gap policy)

```yaml
security_policy:
  controls:
    filevault: fail      # fail | warning | ignore
    sip: fail
    firewall: fail
    gatekeeper: fail
  filevault_off_hardware_encrypted: warning   # optional; omit to use the filevault level
  edr_agent: "CrowdStrike Falcon"             # optional; the security_agents entry the EDR card shows; omit for the first
  on_values:                                  # optional: values that read as on, per control
    firewall: ["Pass", "Compliant"]
  off_values:                                 # optional: values that read as off, per control
    firewall: ["Fail", "Non-Compliant"]
  score_factors:                              # optional; what the score counts, defaults below
    - factor: filevault                       # filevault | sip | firewall | gatekeeper
      weight: 15                              # 0-100
    - factor: os_current                      # also secure_boot, bootstrap_token,
      weight: 15                              # xprotect_current, patch_compliance, checked_in
      grace_days: 30                          # os_current 30, xprotect_current 14 by default
    - factor: mscp                            # baseline: <name>; default the first
      weight: 10
    - factor: agent                           # one per security_agents entry
      agent: "CrowdStrike Falcon"
      weight: 5
```

What counts as a security gap, for one workspace, on every screen, report and scheduled run.
Absent block, or absent key: every control `fail`, no hardware rule, the default score
factors. `SecurityControlPolicy` (`Models/SecurityPolicy.swift`) decodes it and
never throws (the `AlertRule` pattern: a wrong shape or value falls back to that part's
default instead of failing the whole config.yaml decode). `SecurityControlLevel.parse` is
the one reader of a typed level: trimmed, case-insensitive, `_` and `-` read as spaces;
`fail`/`failure`/`gap`, `warning`/`warn`, `ignore`/`ignored`/`not counted`/`skip`. A level
is `fail` (a gap: P0/P1 action items, per-device gap count, risk points, score, red),
`warning` (amber, not a gap, scores as compliant) or `ignore` (not evaluated; an ignored
control's score factor is left out). The percentages (FileVault on, SIP on, ...) are facts and
never change.
`score_factors` (2.9) is the Security Score: a list of `{factor, weight}` entries, plus `agent`
(an `agent` entry's `security_agents` name), `baseline` (an `mscp` entry's baseline; default the
first) and `grace_days` (`os_current` 30, `xprotect_current` 14). Absent, the score counts
`SecurityScoreFactor.defaults`: the ten native factors (FileVault 15, SIP 10, Firewall 10,
Gatekeeper 5, Secure Boot 5, bootstrap token 5, macOS current 15, XProtect current 5, patch
compliance 10, checked in 5), `mscp` at 10 with a baseline, and one `agent` at 5 per named agent.
Listed, it is exactly what is scored (an empty list scores nothing). The decoder skips an entry it
cannot use (unknown factor, weight not 0-100, an agent entry with no name), keeps the last of a
repeated factor, and uses the default for a bad `grace_days`;
`SecurityControlPolicy.resolvedScoreFactors(agents:baselines:)` (`ReportConfig.resolvedScoreFactors`)
then drops a control at `ignore`, an agent no `security_agents` entry names and a baseline the
workspace lacks. `score_weights` is retired (`ConfigSchema.retiredKeys`, 2.9; no released build
read it). See the `SecurityScoreCalculator` row for what each factor measures.
`SecurityControlPolicy.reading(_:for:)` is the one reader of a control's VALUE (on / off /
nil): it replaced `SecurityValueState`, `RiskScoringService`'s `looksAffirmative`/
`looksNegative` and `DeviceInventoryRecord.statusLooksBad`, so Computers, risk, the workbook
and the summary agree. It applies the workspace's `on_values`/`off_values` (below) and then
the built-in vocabulary, which the static `reading(_:)` holds alone for a value that is not
one of the four controls (the bootstrap token). A value Jamf did not collect (`not collected`, `not available`, `not applicable`, `pending`,
`some partitions`) or a FileVault state that is mid-transition (ENCRYPTING, OPTIMIZING,
INELIGIBLE, RESTART_NEEDED) reads nil: never a gap. Off, none, inactive, missing,
decrypting, decrypted, `encrypting paused` and "No Partitions Encrypted" read off; the CSV's
`n/m` partition count is on only when `n == m > 0`; `Running`, `Connected` and the
firewall's "Block all incoming" read on, `Disconnected`/`Unconnected` off.
`filevault_off_hardware_encrypted` is the level for FileVault off on a Mac whose internal
volume is hardware-encrypted (Apple silicon, or a T2 Intel Mac, see `HardwareEncryption`); a
typed level applies as typed, stricter or not, but is a no-op when it equals FileVault's
level or FileVault is `ignore` (`usesHardwareRule`).
`on_values` and `off_values` map a control (`filevault`, `sip`, `firewall`, `gatekeeper`) to
the values an organization's own EA or CSV column uses for on and off: a list of strings or
one string. A number, a mapping, a non-string list item or an empty string is not used (a
quoted `"True"` arrives as a boolean and is kept as its text). The cell and each configured
value go through `SecurityControlPolicy.normalizedValue` (trim, lowercase, `_` and `-` as
spaces) and match as a WHOLE value, never a substring, so `Non-Compliant` is not read as
`Compliant`. Order: `off_values`, then `on_values` (a value in both reads off), then the
built-in vocabulary; absent keys read as before. The sets are stored normalised and never
empty, so a blank cell never matches. They apply to every per-device reading of that control:
Computers (gap count, risk, the FileVault share and hardware-rule count), Overview Recent
Activity, Compliance Posture's device rows, the FileVault hardware rule in
`SecurityFleetCounts.build`, and the CSV Security Controls (an `ignore`d control keeps them)
and Device Security State sheets. They do NOT change the on-counts jamf-cli's own summary
carries, which `SecurityFleetCounts.build` starts from (jamf-cli's fixed vocabulary), and the
jamf-cli device row's firewall is already a boolean. Consumers, all through
`verdict(for:reading:hardwareEncrypted:)`: the daily summary's P0 (FileVault+SIP+Firewall
fails), P1 (Gatekeeper fails) and score (`SecurityFleetCounts`); Security Posture;
Compliance Posture and the summary's compliance proxy
(`CompliancePostureService.deviceGapCount(_:policy:hardwareEncrypted:)`); Computers
(`DeviceInventoryRecord.securityGapCount(policy:)`,
`RiskScoringService.risk(for:agentCheck:policy:)`); the workbook (Executive Summary,
Compliance Posture, Device Security State, CSV Security Controls) and the HTML tiles; the
Overview and Trends SIP, Firewall and Gatekeeper score cards
(`TrendSeries.Metric.isOffered(under:)`, hidden for an `ignore`d control without editing the
stored selection); the AI posture insight. A policy edit reaches the daily summary only with
the next day's first collect (a same-day collect rebuilds it only through
`freshSummaryIsBetter`). `ConfigDoctorService.securityPolicyRows` warns for each typed level,
`score_factors` entry or on/off value the app did not use as written (a value that is not text, an empty
one, an `on_values` one that `off_values` also lists), a block of the wrong shape, and a
hardware rule with no `computers` snapshot yet, plus (`scoreFactorRows`) an empty
`score_factors` list and a factor whose agent or baseline matches nothing configured; a key the
app does not read is left to the unknown-key rows so it is reported once.

### security_agents format

`security_agents` is a **list**, not a dict. `connected_value` is a case-insensitive
substring match, except that a value saying the agent is absent or off ("Not Installed",
"Uninstalled", "not running", "Disconnected", "Inactive") never matches: the match
refuses any value `SecurityControlPolicy.reading` reads as off, unless `connected_value`
itself reads that way. A blank `connected_value` counts any non-empty value.
`RiskScoringService.SecurityAgentCheck` is the one comparison; the Overview card, the
summary's EDR figure, Computers, the workbook's Security Agents sheet, the HTML Agent Health
section and the period report's agent count all go through it:

```yaml
security_agents:
  - name: "CrowdStrike Falcon"
    column: "CrowdStrike Falcon - Status"
    connected_value: "Installed"
```

### custom_eas format

`custom_eas` is a **list**, not a dict:

```yaml
custom_eas:
  - name: "FileVault Status"
    column: "FileVault 2 - Status"
    type: boolean
    true_value: "Encrypted"
```

### Custom EA type reference

| Type | Behavior | Key config fields |
|------|----------|-------------------|
| `boolean` | Pass/fail counts, optional "Unknown" row | `true_value` |
| `percentage` | Distribution table, color-coded rows | `warning_threshold`, `critical_threshold` |
| `version` | Version distribution, optional status coloring | `current_versions` (list) |
| `text` | Value frequency table | — |
| `date` | Days-until-expiry, color-coded by proximity | `warning_days` (or `thresholds.cert_warning_days`) |

**Where the tabs come from (2.11).** `EASheets` (`Engine/EASheets.swift`) writes each `custom_eas` tab and the EA Warnings tab from the newest `ea-results` snapshot (rows `{definition_id, device, ea_name, value}`, matched to `column` by `ea_name`, trimmed and case-insensitive), so a workbook needs no CSV for them; `EASheetWriter` holds the five typed layouts. The date tab's Serial column is filled from the newest `computers` snapshot by a computer name only one Mac has, blank otherwise. An entry with no rows gets an EA Warnings row: "Not defined in Jamf Pro" (no match in the `computer-extension-attributes` snapshot), "Defined in Jamf Pro, no values collected", "No values collected" (no definitions snapshot) or "No column configured". A snapshot that exists but cannot be read is a `[warn]` line naming the kind and, for each EA without rows, a warning row "snapshot unreadable: <kind> — <reason>" (never "No values collected"). With neither results nor definitions, no EA tab is written. Config Doctor checks each EA against the same snapshots: `custom_ea.<name>.ea_results` rows (`customEAResultRows`: pass, or warn for an undefined or empty EA, never fail), and the accuracy family's parse health assesses each EA's collected values against its type.

### alerts config (level rules also set the Overview's levels, 2.13)

`alerts.rules` entries with `below` or `above` on `filevault_pct`, `patch_pct`, `stale_count`,
`mobile_stale_count`, `mobile_os_current_pct`, `mobile_jailbroken_count`,
`protect_high_alert_count`, `protect_disconnected_count` or `protect_signatures_behind_count`
also set the levels the Overview's issues block judges those figures against
(`IssueRules.resolve`, `Models/IssueRules.swift`), whether or not `alerts.enabled` is true: that
switch governs only the webhook. A figure with one or more such rules uses them in place of its
built-in level, one row each. The two stale figures judge a share of devices by default; a rule
on them is a count, so the row then shows the count against the count. `drops_more_than` rules
and rules on other figures are not read by the block. If `config.yaml` cannot be decoded the
block uses the built-in levels and says so.

### Charts config

```yaml
charts:
  enabled: true
  save_png: true
  embed_in_xlsx: true
  historical_csv_dir: "snapshots"   # dated CSV snapshots for trend charts
  os_adoption:
    per_major_charts: true          # OS adoption chart on the Charts tab (on when absent)
  compliance_trend:
    enabled: true                   # false leaves the mSCP/STIG band trend out (on when absent)
  device_state_trend:
    enabled: true                   # managed/unmanaged + stale counts over time
```

Charts require `columns.operating_system` (OS adoption) and `compliance.baselines` or
`compliance.failures_count_column` (the mSCP/STIG donuts and band trend, which charts the first
baseline with data from dated `ea-results` snapshots through `MSCPChartDataBuilder`).

**"As of" line.** Every Charts-tab image (and its saved PNG) starts its footnote with `As of
yyyy-MM-dd` (POSIX digits), dated by the data it was drawn from: the newest point a trend line
draws, the band trend's newest point, patch velocity's newest point, and for the macOS adoption bars
and the mSCP donuts the date of the raw file read (`ReportEngine.loadLatestSnapshot`; the adoption
fallback that reads no file takes the newest summary's date). An unparsed date gives no line.
Fleet workbook charts mix workspaces and pass no date. `ChartRenderer`'s `asOf: nil` gives the
text and image it gave before.

**Retired 2.10:** `charts.compliance_trend.bands` and the "Compliance Band Distribution" chart it
drove are gone. That chart tested each day's compliance percentage against failure-count bands and
plotted 1.0 for the band it landed in, so it never showed device counts; the mSCP/STIG band trend
covers it with fixed bands. `bands` is a retired key (`ConfigSchema.retiredKeys`), so `ChartsConfigWriter`
drops it on the next Customize save.

**Chart images (2.12).** `ChartRenderer` draws every workbook chart and PNG from one `Layout` per
chart (title, legend rows wrapping downward, y-axis title, plot, x labels, footnote; no two share a
band). `lineChart` and `barChart` take a required `ChartYAxis` (`.count`: whole round steps with
room above; `.percent`: 0–100, growing only past 100); x labels are calendar days in the summaries'
own zone (`chartCalendar`), one label per day; one day of history draws as points or a column with a
note. The OS chart is `OSAdoptionChart`: majors named from the cached SOFA feed, an unreported
version as its own bar, and "on the latest release" by `SOFAFeedService.isCurrent`, so it agrees
with the OS-current figure. `ChartRendererTests` checks the layout for overlaps and decodes PNGs;
`JRC_CHART_PREVIEW_DIR=<folder> swift test --filter ChartRendererTests` writes one of each chart.

### branding config (2.9)

`BrandingConfig.sanitizedAccentColor` is the one accent every
report uses (the workbook, all three `HtmlReport` builders and Config Doctor): `#RRGGBB` or
`#RGB`, ASCII hex checked per character, anything else becomes `#2D5EA2`, so a typed value
cannot break the workbook's styles XML or the report's CSS;
`Workbook.rgbFromHex` widens `#RGB`. `HtmlReport.sanitizedHexColor` was removed.

`branding.logo_path` (`ReportLogo.load`, placed by `ReportEngine.generate` on the workbook's first tab after `sheets` has ordered them; before 2.11 it sat on the CSV tabs) is tilde expanded and, when relative, the workspace's; it is read through `BoundedFile` up to `maxLogoBytes` (2 MB), which opens it non-blocking and requires a regular file on that descriptor (no FIFO, device or directory), and must be a PNG. A logo the workspace names (a relative path, or an absolute one inside it) must also resolve inside it, so a symlink swapped in for it is refused. Outside the workspace it is refused in the `isSensitiveAbsolutePath` folders (system and credential folders, `/tmp`), but needs no `allow_absolute_paths`, since logos have always been read from anywhere. A value the shared-config pin holds back is no logo. A warning prints the value through `ConfigSchema.displayText`.
