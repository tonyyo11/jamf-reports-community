# Glossary

Canonical terms for jamf-reports-community and the wider Apple-fleet
ecosystem it operates in. The Apple and Jamf vocabulary overlaps heavily
between products and product generations; this file pins exact meanings
so docs, code comments, and PR discussions stay consistent.

Entries are alphabetical within each section. Cross-references use
`see also: <term>`.

---

## Apple platform

### ABM / ASM — Apple Business Manager / Apple School Manager
Apple's web consoles where organizations enroll devices, assign managed Apple
IDs, and purchase apps for distribution. Pairs with MDM via the ADE token and
VPP service tokens. ABM is for businesses; ASM is the equivalent for
educational institutions (and what Jamf School integrates with).

### Activation Lock
Anti-theft mechanism tying a device to its Apple ID. On managed devices, MDM
can hold a bypass code so IT can recover from a lock state. Surfaces as a
field in the Security section of `pro mobile-devices list`.

### ADE — Automated Device Enrollment
Modern term for what was previously called DEP. Devices purchased through
ABM/ASM auto-enroll into MDM on first setup, with the prestage profile
controlling activation flow. *see also: DEP.*

### APFS
Apple File System. Default macOS volume format since 10.13. Relevant because
FileVault behavior, snapshots, and time-machine semantics differ from HFS+.

### APNs — Apple Push Notification service
The transport Apple uses to wake managed devices for MDM commands. An MDM
push is fire-and-forget; the device next polls the MDM server when it
receives the notification. Pushes can silently fail without surfacing an
error — one reason MDM commands are inherently asynchronous.

### Bootstrap Token
A per-device secret macOS escrows to MDM so the MDM server can authorize
sensitive operations (FileVault, software updates on Apple silicon, MDM
removal). "Bootstrap token missing" is a common compliance finding.

### DDM — Declarative Device Management
Apple's newer device-management protocol where the device autonomously
applies declarations rather than reacting to push commands. Built around
*blueprints* and *declarations*. Coexists with classic MDM commands on the
same device. *see also: Blueprint, MDM command vs declaration.*

### DEP — Device Enrollment Program
Legacy name for ADE. Apple retired the term but it still appears in older
docs, Jamf UI strings, and the `dep-devices` jamf-cli command. *see also:
ADE.*

### FileVault
macOS full-disk encryption. The compliance signal most fleets track first.
Statuses include `Encrypted`, `Not Encrypted`, and `No Partitions Encrypted`
(the canonical "off" value as of the JSS server enum, despite older docs
showing `Not Encrypted`).

### Gatekeeper
macOS subsystem that verifies code signatures before allowing execution.
Enabled by default; reported by Jamf inventory as `On` / `Off` (despite
older docs showing `Enabled` / `Disabled`).

### macOS
Apple's desktop operating system. The app requires macOS Sequoia 15 or
later and runs on subsequent macOS releases.

### MDM — Mobile Device Management
The protocol Apple defines for remote device administration. Jamf Pro,
Jamf School, and Jamf Protect are all MDM-adjacent products that speak
this protocol. *see also: DDM, MDM command vs declaration.*

### MDM command vs declaration
Two different Apple device-management primitives. **MDM commands** are
imperative, server-pushed, transient (`InstallProfile`, `EraseDevice`,
`DeviceLock`). **Declarations** are declarative, device-pulled, persistent
(activations, configurations, assets, management). DDM uses declarations;
classic MDM uses commands. Conflating the two leads to wrong API endpoints
and wrong field names.

### PSSO — Platform Single Sign-On
Apple's enterprise SSO mechanism for macOS. An identity provider (Okta,
Entra, Jamf Connect) issues tokens that satisfy Kerberos, password-sync,
and login flows. Replaces older AD-bind for many use cases.

### Rapid Security Response — RSR
Apple's mechanism for shipping small security updates without a full
OS-version bump (e.g. `15.7.3 (a)`). Surfaces as a separate inventory field
distinct from the major/minor OS version.

### Secure Boot
Apple silicon's boot integrity chain. Reported as `Full` / `Medium` / `Off`
in Jamf inventory; a fleet posture metric in mSCP baselines.

### SIP — System Integrity Protection
Kernel-enforced restrictions on what root can modify. Enabled by default;
disabling it requires Recovery Mode access. mSCP and STIG baselines require
SIP enabled.

### Supervised
A management state set during device enrollment that unlocks additional MDM
capabilities (e.g. enforced auto-erase, supervised-only restrictions).
Always true for ADE-enrolled devices; manual-enrolled devices may be
unsupervised.

### VPP — Volume Purchase Program
Apple's app-distribution mechanism for businesses and schools. Apps are
purchased through ABM/ASM and assigned to devices or users. VPP service
tokens have their own renewal cadence separate from MDM-push certificates.

### XProtect
Apple's built-in malware scanner. Definitions update silently in the
background; "XProtect definitions current" is a common compliance signal.

---

## Security frameworks and compliance

### Audit plist
The `org.<your_org>_*.audit.plist` files mSCP writes to
`/Library/Managed Preferences/` containing per-rule pass/fail results.
Junco reads these via an Extension Attribute that greps for the
configured prefix. *see also: mSCP, EA.*

### CIS Benchmarks
Center for Internet Security baselines. mSCP can generate CIS-aligned
baselines for macOS. Less common in U.S. government deployments than NIST
or STIG; more common in commercial enterprise.

### Compliance Band
Junco's bucketing of per-device failure counts into Pass / Low (1–10)
/ Med-Low (11–30) / Medium (31–50) / High (>50) / No Data tiers. Used in
the Compliance Posture dashboard's donut chart. *see also: Risk Score,
Security Score.*

### mSCP — macOS Security Compliance Project
Apple's open-source project for generating, deploying, and auditing
security compliance baselines (NIST, STIG, CIS, custom). Outputs include
config profiles, audit scripts that drop a results plist, and remediation
scripts. Junco's compliance dashboards assume mSCP-style audit plists
as the data source. Repo: github.com/usnistgov/macos_security.

### NIST 800-53
National Institute of Standards and Technology Special Publication 800-53,
a federal security-control framework. Revision 5 ("r5") is the current
version. Tailored baselines (subset of controls applied to a tenant)
are typical. mSCP can generate a baseline tied to a specific 800-53
control set.

### STIG — Security Technical Implementation Guide
DISA's hardening standard for DoD and federal systems. mSCP generates a
DISA-compliant baseline for macOS. STIG audits typically produce a much
larger compliance failure list than NIST baselines.

---

## Jamf products

### Jamf Connect
Identity/account management product. Synchronizes local macOS accounts
with cloud IdPs and provides nFactor-style login experiences. Not used
directly by Junco.

### Jamf Pro
Jamf's primary MDM product, on-prem or SaaS. Provides classic MDM commands,
the modern Platform API, policies, smart/static groups, patch management,
Extension Attributes. Junco's primary data source.

### Jamf Protect
Jamf's endpoint security product. Has its own GraphQL API (not REST), its
own OAuth2 credentials, and its own concepts (plans, alerts,
analytics). The Protect dashboard in Junco reads cached snapshots
from `protect overview / alerts / computers / plans`.

### Jamf School
Jamf's education-focused MDM (a separate product from Jamf Pro, not just a
mode). Collected rows are flat lowerCamelCase arrays, API key auth (not OAuth2), and
its own resource model. Junco's school reports cover devices, groups,
users, user groups, classes, apps, profiles, and locations.

---

## Jamf Pro concepts

### Blueprint
A DDM unit that bundles declarations (configurations, assets, activations)
into a deployable package. Replaces config-profile-style imperative
delivery for tenants on DDM. *see also: Config Profile, DDM, Scope vs
Target.*

### Classic API
Jamf Pro's older XML-based REST API at `/JSSResource/...`. Authenticates
with HTTP Basic Auth (legacy) or a bearer token. Still required for some
endpoints not yet ported to the Pro API. *see also: Pro API, Platform API.*

### Config Profile
A `.mobileconfig` payload describing settings to apply to a device.
Delivered via classic MDM `InstallProfile` commands. Distinct from
*blueprint* (DDM). *see also: Blueprint.*

### EA — Extension Attribute
A custom inventory field defined per-tenant. Can be populated by a script
run on the device during `recon`, by a value the admin sets, or by an LDAP
lookup. Junco's Custom EA dashboard sheets are driven entirely by
`config.yaml` mappings. *see also: ea-results, recon.*

### Integration (Jamf Account)
The credential record behind a Platform API profile, created under
**Integrations** in Jamf Account. It has one scope level, the environments or
tenants it applies to, permissions picked per capability (for example
*Inventory > Devices: Read*), and a client ID and secret. The secret is
shown once, and an integration is valid for six months. Distinct from a Jamf
Pro API client, whose access comes from an API role. *see also: Platform
API, Scope level.*

### Patch Policy
A Jamf Pro automation that updates a software title across a scope on a
schedule. Distinct from a *patch title* (the software) and a *patch
definition* (the version metadata).

### Patch Title
A software product Jamf knows how to patch (e.g. "Firefox", "Microsoft
Edge"). Each title has versions; the latest version is what compliance
percentages measure against.

### Platform API
Jamf's API gateway at `https://{region}.api.jamfcloud.com` (US, EU or APAC).
It authenticates with OAuth 2.0 client credentials from an integration created
in Jamf Account (`auth-method = platform` in jamf-cli profiles). It serves
Platform-only APIs and, when the integration's environment includes a Jamf Pro
tenant, that tenant's Pro and Classic APIs too — so one Platform API profile
can feed most reports without a direct Jamf Pro connection, given the right
permissions. Four Junco data sources are served only by this API —
compliance devices, compliance rules, DDM status and blueprint status — and
are skipped on a profile that authenticates any other way. *see also:
Integration (Jamf Account), Platform environment, Scope level, Pro API,
Classic API, Refused by policy.*

### Platform environment
A group of tenants an organization has across Jamf products, defined in Jamf
Account. Compliance Benchmarks and blueprint status need an integration at
this level (DDM status also answers at tenant level), so it is the level to
create a Junco integration at. The ID travels in the
`X-Environment-Id` header; copy it by clicking the environment pill in the
integration's details panel in Jamf Account. *see also: Scope level.*

### Policy
A Jamf Pro automated workflow that runs on devices (install a package, run
a script, lock the screen, etc.) based on trigger + scope. Different from
*patch policy* (a specialized policy for software updates).

### Pro API
Jamf Pro's REST/JSON API at `/api/v2/...` (and earlier `/api/v1/...`).
Authenticates with OAuth2 client credentials. The primary API Junco
uses through `jamf-cli pro <subcommand>`. *see also: Classic API,
Platform API.*

### Recon
The `jamf recon` command devices run (manually or on a schedule) to push
their current inventory to Jamf Pro. EA scripts execute during recon. A
device that hasn't reconned in N days can be *stale* when `inventory` is in `thresholds.stale_basis`.
*see also: stale device.*

### Scope level (Platform API)
The level a Jamf Account integration is created at, which its credential is
locked to: **organization** (Jamf Account administration only, nothing
Junco reads), **platform environment** (recommended), or **tenant** (a
single tenant, the legacy level). An ID of the wrong kind fails every
request: an environment ID the gateway does not know answers 404
`ENVIRONMENT_NOT_FOUND`, and a tenant ID it will not accept answers 403
`OWNERSHIP_FORBIDDEN`. Unrelated to a policy's *scope*. *see also: Platform
environment, Scope vs Target.*

### Scope vs Target
Two related but distinct Jamf concepts. **Scope** (Pro): who a policy or
configuration profile applies to — a smart group, a static group, a site,
or "all computers." **Target** (Platform / DDM): the device set a blueprint
or declaration applies to. The fields have different schemas and different
API endpoints; conflating them is a common bug. *see also: Smart Group,
Static Group, Site.*

### Self Service
Jamf Pro's end-user macOS/iOS app where users opt into policies their
admin has scoped to them. Self Service-scoped policies don't run
automatically — they require user action.

### Site
Jamf Pro's tenant-subdivision mechanism. A multi-team Jamf deployment can
partition policies, scope, and EAs by site so each team only sees its own
resources. Distinct from *building* and *department* (organizational
metadata fields on a device record).

### Smart Group vs Static Group
**Smart groups** are dynamic — membership is computed from a criteria
expression (e.g. "FileVault Status = Encrypted AND OS Version >= 15"). New
devices that match the criteria join automatically. **Static groups** are
manual lists of devices. Junco surfaces smart-group membership in
several dashboards.

---

## jamf-cli

### Cached snapshot
JSON output from a jamf-cli command saved to disk under
`~/Jamf-Reports/<profile>/jamf-cli-data/<kind>/` so the GUI can render
without re-hitting the API. Most Junco dashboards read these
snapshots, not live data.

### ea-results
The `pro report ea-results --all` command output — a per-(device, EA)
table of values. Expensive to fetch: scales as `O(devices × EAs)`, so
54,000 rows is common on mid-sized fleets. Collected on the Scan tier.

### jamf-cli
The Jamf-Concepts CLI for the Jamf Pro / Platform / Protect / School APIs.
Open source at github.com/Jamf-Concepts/jamf-cli. The native engine that
Junco composes for every API call.

### jamf-cli profile
A saved set of tenant connection settings (URL, client ID, and a reference to
the secret) keyed by slug. Lives in jamf-cli's own configuration file; the
secret itself is in the keychain, an environment variable or a file, as the
reference says. A jamf-cli profile is not a workspace: a workspace is named for one
Jamf Pro or Jamf School profile and can also hold a Platform API, a Jamf Protect and a Jamf
Security Cloud profile. *see also: Environment, Profile slug.*

### Namespaces
jamf-cli's subcommand groups: `pro` (Jamf Pro), `protect` (Jamf Protect),
`school` (Jamf School), `classic` (legacy classic-API endpoints).
Junco's `CoreDashboard` consumes `pro` and `protect`;
`SchoolDashboard` consumes `school` (both are internal engine modules, not sidebar
screens).

### Refused by policy
jamf-cli exit code 8 (v1.28.0+): the command was invoked correctly but is
outside what the profile's API publishes — a Jamf Pro or Classic command on a
Platform gateway profile, or a Platform-only command on an instance profile.
The remedy is a different profile, never a retry, so Junco keeps the
source visible in the health strip but never re-collects it automatically.
`jamf-cli commands -o json` lists the refusals for the binary in hand.

---

## jamf-reports-community

### AI Fleet Insight
The Overview's insight card, which turns the current daily-summary digest into a plain-language
headline and severity-tagged findings using Apple's on-device Foundation Model. Opt-in,
off by default, and hidden entirely below macOS 27. Trends, Audit, Security Posture and
Compliance Posture have their own insight cards, alongside the Run History failure explainer
and the report executive-summary narrative.

### Background item (ticker)
The one macOS `SMAppService` agent (2.8.0) the app ships inside its own signed bundle —
listed under **Login Items → Allow in the Background** (on a Mac that ran 2.12 it may still be
listed as "JamfReports"). It wakes every
five minutes (`Junco --tick`) and runs whatever managed or hand-built schedule is
due, catching up a missed fire on the next wake. Replaces the legacy per-schedule
*LaunchAgent (historical)* mechanism. *see also: LaunchAgent (historical), Dead-man
switch.*

### Binary missing
A Mac that has never checked in and that Jamf lists as unmanaged (on either the devices list or the
compliance list) or has never inventoried (an enrolled Mac, such as a "DEP - <serial>" record, with
no Jamf binary). A contact day on either list counts as a check-in. It is not stale and
not a contact gap; Devices, Offline Outreach and the HTML report list it apart. *see also:
Contact gap, Stale device.*

### Change log
The per-Mac index of what changed on each device from one collected day to the next, built from the snapshots a workspace already keeps and stored in the app's Application Support folder, never in the workspace. It feeds the device page's Timeline and the Devices Changed menu. See also: Timeline, History build.

### Changed (filter)
The Devices menu that lists the devices that changed in the last 7 or 30 days, for any change or one kind (OS version, FileVault, name, user, managed, stale or newly recorded). It reads the change log, so a window that starts before the first recorded day is disabled and the list says where history starts. *see also: Change log, Rollout.*

### Claim
A short lease a run publishes to a shared workspace
(`automation/.workspace-claim.json`) naming the host, the operation and an
expiry, so another Mac can see one is already working. **Advisory, not a lock**
— sync is eventual, so two machines starting seconds apart can both proceed;
you then usually get two collects. An expired claim is taken over, which is what
stops a Mac that slept mid-run wedging the folder. *see also: Shared workspace,
Stand-down.*

### Collection tier
One of three per-report cadence tiers — **Refresh**, **Inventory**, and
**Scan** — modeled by `CollectionTier`. Each report is assigned a tier, and the tier
sets how often it is re-fetched: Refresh every 12 hours, Inventory every 2 days, Scan
every 7 days. These are fixed cloud cadences — the On-prem/Cloud/Custom preset picker was
removed in 2.3.0. *see also: Refresh tier, Inventory tier, Scan tier.*

### Config backup
`config.yaml.bak-<date-time>`: the copy the app makes beside config.yaml before
onboarding, `junco scaffold --out`
(`jamf-reports`, its name before 3.0, works until 4.0) or a Config screen save drops comments
or unreadable lines from it. The newest five are kept.

### Contact gap
A Mac whose Last Contact (any contact, MDM included) is current while its Last Check-in, or its
Last Inventory Update, is more than `thresholds.contact_gap_days` (default 14) behind it: MDM
reaches the Mac and the Jamf binary does not, or does not for inventory. Measured from Last
Contact, not from today. *see also: stale device.*

### Custom EA
A `custom_eas:` config entry that drives a dedicated sheet in generated
reports. Five EA types: `boolean`, `percentage`, `version`, `text`, `date`.
*see also: EA.*

### Dashboard
A screen in the app sidebar. Screens are grouped into Reports, Posture,
Operations, Fleet, Automation, Configuration, and System. Each non-core
screen is toggleable in Settings → Sidebar Visibility; the core screens
(Overview, Devices, Data Sources, Settings) cannot be hidden.

### Days-to-50 / Days-to-90
For a patch title, the number of days from its release date to the first day its
adoption was actually observed crossing 50% / 90% in the fleet's `patch-status` history.
Nil, never estimated, when the recorded series never crossed the threshold or started
above it already. *see also: Patch velocity.*

### Dead-man switch
The automation-health check that treats a missing scheduled run as the signal, not just
a failed one. A schedule that should have fired (past its expected time plus a 60-minute
grace window) with no recorded run is flagged overdue; a schedule that ran but reported
failure is flagged failing. Surfaces on the Overview banner and the Automation screen's
Automation Health section.

### Device page
One device's page, opened by double-clicking it in Devices: its readings with their source
and date, its attention reasons, its groups, Jamf Protect, **Open in Jamf Pro** and, for a
Jamf Pro device, **Refresh from server**. A Jamf Pro Mac's page adds What to do, its failed
patch titles and the DDM and MDM command lines from the device scan. *see also: Devices.*

### Devices
The one list of every device in a workspace, on every platform (it replaces the separate
Computers, Device Lookup, Mobile Devices and Jamf School Devices screens). Search, filter by
platform or attention reason, group, sort and export to CSV. *see also: Device page, Fleet,
Needs attention.*

### Environment
What one workspace is: a Jamf Pro or Jamf School profile plus the add-on profiles named in the
`profiles:` block of `config.yaml` — a Platform API profile for the same Jamf Pro, a Jamf
Protect login and a Jamf Security Cloud login. A workspace with only a Protect login is a
Protect-only environment. The Data Sources **Environment card** shows and edits the slots, and
**Merge another workspace into this one** folds a Platform API workspace for the same server
into the Jamf Pro one. *see also: Workspace.*

### Fleet
The screen that shows what the fleet is made of: device count and platform bar, a section for
each platform, encryption, supervision, enrollment method and last-seen tiles. Each count
opens Devices filtered to the devices it counts. It replaces Fleet Overview; the issues list
and score cards are on the Overview. *see also: Devices.*

### Freshness chip
A per-kind indicator (Patch Compliance, Security Posture, OS Updates) showing
the age of the newest on-disk snapshot for a raw jamf-cli kind that screen reads. A kind
the screen expects but has never collected shows a distinct red "never" chip rather than
silently vanishing.

### From config.yaml
The Config screen's read-only tab listing the settings no other tab edits, the
keys the app does not read, and the lines of config.yaml it skipped.
*see also: Config Doctor.*

### Hardware-encrypted Mac
A Mac whose internal volume is encrypted by hardware: any Apple silicon Mac, or
an Intel Mac with the T2 chip. With FileVault off it still encrypts, and unlocks
without a password. The security policy can treat FileVault off on such a Mac as
a warning or not count it.
*see also: Security policy, FileVault.*

### Health strip
The banner above every screen reporting data sources that are **failing** (two or
more consecutive collect failures) or **stale** (past three times their tier
cadence), plus any overdue or failing schedule. Offers **Collect now** for the
tiers behind, and re-evaluates after any manual refresh. The twin of the
dead-man switch: that asks whether the schedule fired, this asks whether the data
landed. *see also: Dead-man switch, Freshness chip.*

### History build
The pass that fills the change log backwards from older kept snapshots, newest day first, in scheduled and headless runs until the scan budget is used or the run is asked to stop. The device page says "Building history" with the days done and left. A collect started in the app or with the included CLI records today only.

### Inventory tier
The mid-cost collection tier — device lists, configuration profiles,
apps, and EA coverage. Pageable bulk queries; tens of seconds per run.
*see also: Collection tier.*

### LaunchAgent (historical)
Before 2.8.0, a macOS user-scoped scheduled job the app wrote, one per schedule, at the
legacy path `~/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.*.plist`.
2.8.0 replaced these with the single bundled **Background item (ticker)**; a
legacy plist found on first launch of that version is imported once into a schedule
record, then archived and removed by the background item after it runs that schedule to
the end, or when the operator retires it. Never installed system-wide
LaunchDaemons or requested `sudo`, and still doesn't. *see also: Background item
(ticker).*

### Left out (unmanaged devices)
With Config › Output › Device scope › **Leave unmanaged devices out** on (`devices.exclude_unmanaged`),
a Mac or mobile device whose Jamf managed flag is false is left out of the app's totals, shares,
charts and tiles, and each place says how many. A device with no readable managed state is kept
and counted apart. The Devices list, Binary missing and the enrollment safety net still see every
device, and so do the figures that read Jamf's own aggregate: the Overview's OS distribution, the
workbook's Inventory Summary and Hardware Models tabs, the OS adoption chart, the macOS
adoption chart in Present (the same summary) and the Security Posture
version distribution. *see also: Binary missing.*

### Measured day
A day whose daily summary holds a figure. The Overview's issues block counts "3 measured
days" over the days that measured the figure, so a day that did not measure it is skipped, not
counted as fine. When the day before a run was measured a different way, the row reads
"measured differently before". *see also: Metric alert.*

### Metric alert
An opt-in `alerts:` config rule that compares a daily-summary metric (e.g. `patch_pct`,
`stale_count`) against a threshold using `below`, `above`, or `drops_more_than`, and
posts a webhook card the first time it trips in a day. A malformed rule is dropped and
flagged in Config Doctor rather than breaking the config. A `below` or `above` rule on a
figure the Overview's issues block watches also sets that figure's level there.

### Multi-baseline (compliance)
Support for charting more than one mSCP/STIG `compliance.baselines` entry
independently — one compliance-band series per baseline, never summed across
frameworks. The Trends screen shows a baseline picker only when more than one baseline
is configured. *see also: mSCP, Compliance Band.*

### Needs attention
An item in the health strip for something you have to act on: usually a warning a run
logged, such as a rejected webhook or a skipped Protect backup, and also a scheduled
backup that has stopped, a workspace that backup schedules cover, none of them with a time that can be read, or a
workspace that nothing can run for. Most clear when the next
run's check passes; one about data that could not be read clears only when a later report
reads that data or finds no file. The one about the extension attribute files is an exception: with no custom extension
attributes left in `config.yaml`, the next Jamf Pro workbook clears it without reading them.
**Dismiss** hides the items the strip names, three at most, on this Mac until
each one clears and happens again; the last two also return when what they are about changes.
A stopped backup's item stays hidden while the same backup is still the newest one kept and the
schedule runs as often: more failed runs do not bring it back. With none kept at all, it returns
four hours after the schedule's next start, if that run keeps none either.
In Devices, **Needs
attention** is a filter: the devices with at least one attention reason (stale, no Jamf
binary, jailbroken, a management finding and so on), which you can narrow to one reason.

### Notify detail
The `notify.detail` config setting (`full` | `minimal`) controlling how much a webhook
card reveals. `full` (default) includes metric names/values, error text, and schedule
names; `minimal` reduces every card to event facts — counts and statuses only — for
headless or high-security deployments.

### Percent decimals
`display.percent_decimals`: whether every percentage prints with one decimal (the default,
`56.7%`) or as a whole number (`57%`). Only the display rounds; stored figures, thresholds and
alerts keep full precision. Set under Customize › Percentages.

### Patch velocity
Per-title patch-adoption speed, built from every dated `patch-status` snapshot on disk:
an adoption-over-time series, days-behind-latest, and the observed days-to-50/90-percent
crossings. *see also: Days-to-50 / Days-to-90.*

### Period report
A workbook covering a window rather than a moment: a start figure, an end figure
and the change for each selected metric, generated from the Generated screen.
Windows are rolling (4/12/26/52 weeks) or calendar (last full month, last full
quarter, custom dates). Every figure carries the date the snapshot actually came
from, percentage changes are in percentage points, and extension attributes are
opt-in. *see also: summary.json, TrendStore.*

### Profile (workspace profile)
The name of a workspace: its Jamf Pro or Jamf School jamf-cli profile. The profile gets its
own `~/Jamf-Reports/<slug>/` directory, its own `config.yaml` and its own cached snapshots.
Switching workspaces in the sidebar re-routes every screen. *see also: Environment, Workspace.*

### Profile slug
The string identifier for a workspace: its jamf-cli profile name, used exactly as jamf-cli
spells it. Any name jamf-cli accepts works except one that is empty, has a control
character, starts or ends with a space, or is very long. Folders, file names and schedule
labels use an encoded form, so no name can reach outside the workspace root (security
invariant). Examples: `prod`, `Dev`, `Acme Prod`.

### Run manifest
The `<name>.manifest.json` every generate run writes beside its files: each file's size and
SHA-256. With `output.timestamp_authority` set, an RFC 3161 reply is saved beside it as
`<name>.tsr`. `junco verify` rechecks both. *see also: Snapshot manifest.*

### Refresh tier
The cheapest, most frequent collection tier — the `overview`, `security`,
and `policy-status` summary endpoints, seconds per run. A `snapshot-only`
scheduled run collects this tier only. *see also: Collection tier.*

### ReportEngine
The native Swift engine that generates XLSX, HTML, and PDF reports from
cached jamf-cli JSON.

### Risk Score
A per-device multi-factor weighted score producing a Critical / High /
Medium / Low / Clean band. Factors configurable in Config → Scoring. *see
also: Security Score, Stability Index, Compliance Band.*

### Rollout
One change (the same fact, from the same value to the same value) made by 20 or more devices on one day, such as an OS update. The Timeline reads "one of 461 Macs that day" for it, and the Changed filter's note names it. Rollouts are found when the log is read, never stored. *see also: Change log, Timeline.*

### Salvaged
A snapshot recovered from a truncated jamf-cli JSON file by keeping only its last
complete top-level array element. A salvaged day is excluded from EA coverage-drift
comparisons in Config Doctor so a partial day is never misread as a real coverage change.

### Security Cloud (Jamf Security Cloud)
A Jamf product whose device risk list the app can collect (`security risk list`) once a
`jamf-cli security setup` login is attached to an environment. Only a few status fields per
device are kept; devices are matched to the environment's inventory by UDID.

### Security policy
The `security_policy` block of a workspace's config.yaml: for each of FileVault,
SIP, Firewall and Gatekeeper, whether being off is a failure, a warning or not
counted, plus the hardware-encrypted FileVault level, the Security Score
weights and the words your own data uses for on and off. Applies to every
screen, report and scheduled run of the workspace.
*see also: Security Score, Hardware-encrypted Mac.*

### Security Score
A fleet-level 0–100 weighted share of Macs passing each of a list of
factors: by default FileVault, SIP, Firewall, Gatekeeper, Secure Boot,
bootstrap token, macOS and XProtect currency, patch compliance and check-in,
plus mSCP and each security agent when configured. A factor with no data
drops out and the rest are rescaled. A later run on the same day keeps that
day's score when it cannot measure a factor the score counted, unless a
change to **Leave unmanaged devices out** changed which Macs it counts.
The kept score is the one in that day's saved history,
which Trends reads. The Security Posture screen and the workbook's **Executive Summary** work the
score out again from what they can read, so they can show a different one.
Configurable in Config → Scoring; the
list is saved in the workspace's `security_policy.score_factors`. *see also: Risk Score, Stability
Index.*

### Shared workspace
A workspace folder several Macs point at, so they build one pooled history
instead of a private copy each. Chosen per Mac in Settings → Workspace location;
what the machines must agree on lives in the workspace's own `shared_workspace:`
config. Coordination turns itself on when the folder is synced. Everyone with
folder access can read the raw device data it holds — that decision is the
operator's, not the app's. *see also: Claim, Stand-down, Workspace.*

### Site-limited login
A jamf-cli login whose Jamf Pro user account is limited to some sites, so lists and reports
cover only those sites while the server's totals stay server-wide. The app compares the two
and warns that a report covers only what the login sees. *see also: Config Doctor.*

### Snapshot manifest
The sibling `manifest.json` SHA-256 file written next to most collected Jamf Pro snapshots when
`jamf_cli.require_manifest: true`, used to check the newest file of each kind before the workbook,
HTML, PDF or Jamf School report is made. Verification states are `verified`, `mismatch`,
`omitted`, `corrupt`, and `absent`.

### Stability Index
A management-level health score derived from compliance, patch posture,
and inverse stale-device pressure. Distinct from Risk and Security scores;
it's a quick "is the fleet trending up or down" pulse. Appears in Trends.

### Stale device
A device with a date older than the configured stale threshold
(`thresholds.stale_device_days` in `config.yaml`, default 30). Which dates count is
`thresholds.stale_basis`: `check_in` (Last Check-in), `inventory` (Last Inventory Update) and
`contact` (Last Contact), default `[check_in]`. The device is stale when any listed date is more
than the threshold old, in whole days; a device at exactly the threshold is not stale. A date a
device has never had counts as older than any number of days, except Last Contact, which is
ignored when missing. The Overview counts stale Macs from compliance data, including Macs
with no Jamf binary; Devices counts from the device inventory and lists a Mac with no binary
under its own reason, so the two figures can differ.
Outreach dashboard tiers further bucket by that stale age into Recent / Offline / Inactive /
Dormant: up to the threshold, up to 3 times it, up to 6 times it, and beyond (0–30d / 31–90d /
91–180d / 181d and over at the default of 30). *see also: contact gap, recon.*

### Stand-down
A scheduled collect declining to run because another Mac collected the same shared workspace
inside `shared_workspace.min_collect_interval_hours`, or holds a live claim. A `collect`
command or **Run now** that collects every tier, and is not forced, is also skipped when
that day's summary is already written. The summary is the day's point for Trends; an earlier
collect can write one whatever its tiers, and so can a report run, so the earlier run need
not have collected everything. One limited to some tiers (`--tiers`, or a snapshot-only
schedule, which collects the Refresh tier unless it names others) or run with `--force` is
not. The background item's scheduled runs, catch-ups and retries are never stopped by this
check, nor is a `--scheduled-run` from your own scheduler. A stand-down stops every product
of the environment together. The run log names which machine and when. A stand-down for a
live claim is recorded as partial; one for a recent collect is not, though the tick keeps
retrying while the day has no summary. Either way a run that only collects does not update
Trends, send a success notification, or evaluate metric alerts, because nothing new landed.
A Jamf Pro Refresh + Generate run that stood down for a recent collect still makes its
report, which can add today's point, and sends its success notification; metric alerts stay
held. A collect you start in the app (such as Refresh all or Collect now) is not held back.
A split collect that is being continued stands down too. After a stand-down for a recent
collect it then checks each source it had left: the run reads OK when another Mac collected
them all, and Partial, naming the ones missed, when not. After a stand-down for a live claim
it makes no such check and is recorded as partial, like any other. *see also: Claim, Shared
workspace.*

### summary.json
The per-day summary file, `summary_<date>.json`, under
`~/Jamf-Reports/<profile>/snapshots/summaries/` (the `snapshots` part follows
`charts.historical_csv_dir`), containing aggregate metrics (date, total devices, compliance %,
FV %, patch %, etc., plus mobile, Protect and Security Cloud figures where the environment has
them). `TrendStore` reads these to build historical trend charts.
Each `generate`/`collect` run emits one.

### Timeline
The device page section that lists one device's changes, newest first and grouped by day, from the change log. A day marked "rebuilt" came from the history build rather than from that day's collect; a change "seen in one collect so far" has not yet been kept by a second collect. See also: Change log.

### TrendStore
The `@Observable` Swift service that reads `summary.json` files for the
active profile and exposes the points the Trends and Overview dashboards
chart against. Range defaults to 4 weeks (configurable in Settings).

### Scan tier
The most expensive collection tier — the per-device failure scans (`patch-status
--scan-failures`, `update-status --scan-failures`) and the per-device DDM status and MDM
command-health scan. Minutes on large fleets; schedule it overnight on rate-limited tenants.
*see also: Collection tier.*

### Workspace
One environment's on-disk root at `~/Jamf-Reports/<slug>/`, named for its Jamf Pro or Jamf
School profile. Contains `config.yaml`, `jamf-cli-data/`, `snapshots/`, `Generated Reports/`
(and its `archive/`), `backups/`, `automation/logs/`. Path construction goes through
`WorkspacePaths.dataDir(for:)` — never raw string interpolation. *see also: Environment.*

---

## UI primitives

### Card
The bordered content section used as the building block for every screen.
Defined in `Theme/Components.swift`.

### Kicker
The small uppercased monospaced label above a title (e.g. "INVENTORY",
"POSTURE"). Used in `PageHeader` and `SectionHeader`.

### PageHeader
The top-of-screen component bundling a kicker, optional breadcrumbs,
title, subtitle, last-modified timestamp, and trailing actions. Every
dashboard starts with one.

### Pill
A small rounded label used for status/category (e.g. "Encrypted", "Stale",
"Critical"). Color-coded via `Pill.Tone` (gold / teal / muted / warn /
danger / ok).

### PNPButton
The standard button primitive. Has `style` (neutral / gold / danger) and
`size` (sm / md) variants. Every button needs `.accessibilityLabel` and
`.help`.

### SectionHeader
The "Section title — trailing-text" pattern inside a Card. Supports a
short trailing kicker for counts like "50 of 200 shown".

### Sidebar
The app's navigation rail. Groups: Reports, Posture, Operations, Fleet,
Automation, Configuration, System. Core screens (Overview, Devices, Data
Sources, Settings) are pinned and cannot be hidden.

### StatTile
The KPI tile primitive. Label, value, sub-text, optional trend indicator.
Used in every dashboard's KPI row.

---

## Operational tools (third-party)

### MHC — Mac Health Check
A swiftDialog-based compliance UI for end-user-visible mSCP audit
results. Developed by Dan Snelson (open source). Not part of
Junco, but cross-referenced in some operational workflows where
compliance findings drive user-facing prompts.

### swiftDialog
Open-source command-line tool for showing native macOS dialogs from
scripts (Bart Reardon). Common building block for MHC-style end-user
compliance UI.

---

## See also

- [App Onboarding](https://github.com/tonyyo11/jamf-reports-community/wiki/02-App-Onboarding) — the guided first run.
- [Dashboards](https://github.com/tonyyo11/jamf-reports-community/wiki/03-App-Dashboards) — every screen in the app.
- `docs/architecture/` in the repository — design decisions and the
  threat model.
