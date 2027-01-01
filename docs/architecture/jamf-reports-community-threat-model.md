# Threat Model — jamf-reports-community

Repository: `jamf-reports-community` (native macOS Swift app)
Original model: 2026-05-12
Refreshed: 2026-05-17 (post PR-1..PR-9 backlog-burndown sequence)
Refreshed: 2026-05-20 (post PR-16..PR-26 — tiered collection, xlsx-corruption fix, Patch CSV export)
Refreshed: 2026-05-20 (v2.0.0 release prep — §7/§9 reconciled: T-11/T-12/T-13 confirmed closed by PR-10/11/12; diagnostic-bundle PII redaction hardened)
Refreshed: 2026-06-18 (single-engine — standalone Python CLI removed; native Swift `ReportEngine` is the sole engine; Python-specific threat surface dropped)
Refreshed: 2026-10-10 (2.9.0: SMAppService background item, shared workspaces, jamf-cli trust chain, Swift manifest writer, issue-triage workflow; new entries T-23..T-27)
Refreshed: 2026-11-12 (2.12: docs review pass — T-23, T-26, T-13 and §9 corrected to the shipped state; new entries T-28..T-33)
Refreshed: 2026-11-15 (against `dev/2-12-0` at 531bafb8: §1, §2 (TB-6, TB-9), §3, §4, §5, T-1, T-5, T-8, T-12, T-13, T-15..T-19, T-21..T-23, T-28, T-31, §7..§12 corrected to the code; new entries T-34..T-38)

Refreshed: 2026-12-13 (against `development` at c81d59bf, the 3.0 beta: new entries T-39..T-42 for the legacy launchd cleanup, the in-place credential scrub and account-name reduce, the operator reduce action and the Present window; TB-5, TB-12, TB-13, §1, §5, T-6, T-15 (renamed), T-31, §7..§10 updated. Written from the code read at that commit; nothing was run)

Scope basis: full repo (`app/`, CI workflows, scripts)

Operator-facing version of the controls below: [Security & Operational Considerations](../wiki/10-Security-and-Operational-Considerations.md) (wiki page 10). Working architecture reference: [`CLAUDE.md`](../../CLAUDE.md).

---

## 1. Scope and System Model

### In scope
- Native macOS app under `app/` (Swift 6, SwiftPM, macOS 15+).
- Build/release tooling: `app/build-app.sh`, `app/build-pkg.sh`, `app/scripts/` (sign/notarize/package).
- GitHub Actions workflows in `.github/workflows/`.
- Per-profile workspaces at `~/Jamf-Reports/<profile>/`.
- The one `SMAppService` background item (`--tick`) that ships inside the signed app bundle, and the per-Mac schedule store it reads (`~/Library/Application Support/JamfReports/schedules.json`). The app writes no plist to `~/Library/LaunchAgents`; a legacy plist found there is read once for import and then archived, and one a successful schedule run supersedes is unloaded, archived and removed (T-39).
- Workspaces shared by several Macs through a sync provider (2.7.0), and the GitHub issue-triage workflow (`.github/workflows/issue-triage.yml`).
- **(2026-05-17 addition)** Planned external distribution: notarized DMG **and** PKG installer for delivery to other organizations running their own Jamf Pro / Jamf School deployments.

### Out of scope (referenced, not modeled here)
- The external `jamf-cli` binary (Go, separate repo) — treated as a trusted external dependency once code-signature verification passes (`CodeSignVerifier.verify` against a designated requirement, run through `CLIBridge.codesignGate` / `JamfCLIIdentity.ensureVerifiedJamfCLI` at every site that launches `jamf-cli`, and `OnboardingFlow.signatureGate` on the onboarding PTY path). See T-1.
- Jamf Pro / School / Protect servers themselves.
- Recipient-org Jamf tenant compromise that is not initiated through this app — covered only at the trust boundary.

### Components and runtime
| Component | Where | Runtime role |
|---|---|---|
| `JamfReports` (GUI) | `app/Sources/JamfReports/App` | User-facing SwiftUI app; spawns `jamf-cli` |
| `HeadlessRun.swift` (headless modes) | `app/Sources/JamfReports/App/HeadlessRun.swift`, `app/Sources/JamfReportsMain/main.swift`, `App/Tick.swift` | Entry for `--tick` (the bundled background item, woken every 300 s), `--scheduled-run` (external scheduler) and the `junco` CLI (also `jamf-reports` until 4.0); collects + generates |
| `ReportEngine` (native engine) | `app/Sources/JamfReports/Engine/*` | Reads cached JSON, writes XLSX/HTML/CSV |
| `CLIBridge` | `app/Sources/JamfReports/Services/CLIBridge*.swift` | `Process`-based async wrapper for `jamf-cli`; environment hardening; codesign gate (`codesignGate`) |
| `LogRedactor` | `app/Sources/JamfReports/Services/LogRedactor.swift` | Free-text + JSON credential redaction (`LogRedactor.patterns` plus webhook URL patterns) |
| `SnapshotManifest` | `app/Sources/JamfReports/Engine/SnapshotManifest.swift` | SHA-256 manifest reader/verifier (PR-7) and writer (`record`, 2.6, active when `jamf_cli.require_manifest` is true) for most snapshots of a Jamf Pro collect in `jamf-cli-data/<kind>/` |
| Background item | `Contents/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.tick.plist` inside the signed app bundle, registered through `SMAppService` (`TickerRegistrar`) | Runs `Junco --tick` every 300 s. `TickScheduler.due` decides which schedules run (managed ones derived from `AutomationPolicy`, hand-built ones from `ScheduleStore`, legacy imports). `TickLock` (a kernel `flock` on `.tick.lock`; the pid file only feeds a read-only probe) keeps one run at a time; `TickRunner` run-now markers live in Application Support. macOS lists the item in Login Items and Extensions and can require approval (BTM). |
| `ScheduleStore` | `~/Library/Application Support/JamfReports/schedules.json` (0600, directory 0700) | Per-Mac JSON of hand-built schedules. Never in the workspace, which may be a synced folder. |

### Data stores
- `~/Jamf-Reports/<profile>/jamf-cli-data/<kind>/<kind>_<stamp>.json` — cached snapshots (0600). Some are recorded in a SHA-256 `manifest.json` in their kind folder when `jamf_cli.require_manifest` is true (writer since 2.6). The check covers most snapshots of a Jamf Pro collect, and none from Jamf School, Jamf Protect or Jamf Security Cloud. It compares the newest file of each kind only. Not stamped, among others: the SOFA cache, `patch-release-dates`, and the `summaries/` directory.
- `~/Jamf-Reports/<profile>/jamf-cli-data/state/<kind>.last` — per-kind last-success timestamps read by the cadence filter in `ReportEngine.collect`. Listed in a `state/manifest.json` of SHA-256 hashes written beside them (`StateFileStore.rewriteManifest`). The manifest is unkeyed, so it detects corruption, not tampering by a writer — see T-21.
- `~/Jamf-Reports/<profile>/Generated Reports/*.{xlsx,html}` — outputs. A Jamf Pro workbook gets a `.sha256` sidecar and a `.manifest.txt`, an HTML or PDF report the `.manifest.txt`, and a Jamf School workbook the sidecar; each generate run writes a `<stem>.manifest.json` and, when a time-stamp authority is configured, a `<stem>.tsr`. These sit in the same folder as the reports, so they detect damage and give a recipient a check; they do not stop someone who can write the folder (T-13, T-28).
- `~/Jamf-Reports/<profile>/snapshots/summaries/summary_<date>.json` (the folder follows `charts.historical_csv_dir`) — trend history. **Not** manifest-covered (see T-2, T-12).
- `~/Jamf-Reports/<profile>/jamf-cli-data/state/` also holds `site-scope.json` (whether the collecting login was site-limited, T-37) and the School device scan's attempt stamp (T-35). Both are peer-writable on a shared workspace.
- `~/Jamf-Reports/<profile>/automation/logs/` — per-run logs. Credential patterns are redacted when the line is written (`ScheduledRunRecorder.record`) and again at display and export (`RunHistoryService.loadLog`, `RunsView.exportLogFile`, `LogRedactor.redactedForSharing`).
- `~/Jamf-Reports/<profile>/config.yaml` — the `profiles:` block (the workspace's own profile is its folder name; `jamf_cli.profile` only names an owner for a mismatch warning), thresholds, output and retention settings, `notify.url`, `shared_workspace`. On a shared workspace this file is the one every Mac reads (see T-23).
- macOS Keychain (managed by `jamf-cli`, not this app) — long-term Jamf API client secret.
- **(2026-05-17 addition)** Release artifacts in GitHub Releases (`*.dmg`, `*.pkg`, SHA-256 of each).

---

## 2. Trust Boundaries

| # | Boundary | Mechanism / controls observed |
|---|---|---|
| TB-1 | User UI ↔ on-disk workspace | `ProfileService.isValid` accepts every jamf-cli name except an empty one, control characters, a leading or trailing space, or an over-long name (2.8.3; capitals from 2026-09). No path, file name or label takes the raw name: `ProfileName.pathComponent` percent-encodes `%`, `/`, `:`, control characters and a leading `.`/`_`, so `..` and `a/b` stay one folder under the root, and `ProfileName.labelComponent` keeps `.` out of a label's profile part, which closes S-03's label ambiguity without the PR-3 dotted-slug rejection. A workspace recorded for a case-variant spelling (`ProfileName.folderKey`, accents included) is never rebound or collected into, since both names resolve to one folder on a case-insensitive volume; `WorkspacePaths` typed constants; `SystemActions.canonicalize` resolves symlinks then a `hasPrefix(root + "/")` check. |
| TB-2 | App ↔ `jamf-cli` subprocess | `CLIBridge.environmentForJamfCLI()` pins a minimal env (`PATH`, `HOME`, `LANG`, `TMPDIR`, plus the `jamfCLIAllowedEnvKeys` proxy variables). `CLIBridge.codesignGate` verifies the code signature before every launch of a binary named `jamf-cli`, at every site (see T-1). |
| TB-3 | App ↔ Jamf Pro/School/Protect servers (over network) | TLS via `jamf-cli`; `CLIBridge.authGuard` probes `pro auth token` before live calls; School profiles skip probe (API-key auth). |
| TB-4 | App ↔ macOS Keychain | Indirect — only `jamf-cli` reads/writes; secret passed by app via PTY stdin during onboarding (`OnboardingFlow.registerJamfCLIProfile`) with `resetBytes` zeroing after dispatch. |
| TB-5 | Background item ↔ app headless mode | One `SMAppService` user agent declared inside the signed bundle; it only runs `--tick`. The app writes no plist and calls `launchctl` only in the legacy-residue and retire paths: `print` to ask whether an old job is loaded, `bootout` to unload a pre-2.8 plist it is retiring (TB-12); no LaunchDaemons, no `sudo`. Per-Mac state (`schedules.json`, `tick-state.json`, run-now markers, `.tick.lock`) lives in Application Support, outside any workspace. |
| TB-6 | Generated HTML report ↔ downstream readers | Centralized escaping via `HtmlSectionFormatters.escapeHTML` — every dynamic insertion in `HtmlReport` routes through it. HTML output is self-contained (no remote `<script src>`). PR-3 added landmarks + table captions; PR-3 follow-up added keyboard navigation. Carries an embedded `report-sha256` meta tag and footer, and each run writes a manifest beside the reports (optionally time-stamped). None of these is a signature: anyone who can edit the file can recompute the embedded hash, and anyone who can write the folder can replace the manifest (T-13, T-28). |
| TB-7 | Build pipeline ↔ shipped artifacts | SwiftPM dependency graph pinned by `Package.resolved` (currently two dependencies: ZIPFoundation and, as of 2.4.0, swift-argument-parser); ad-hoc-signed dev builds; Developer-ID signing, notarization and packaging run on the maintainer's Mac through `app/scripts/release.sh` (see [`app/scripts/README.md`](../../app/scripts/README.md)), not in CI. |
| TB-11 | **(2.4.0)** App ↔ `/usr/local/bin` (CLI install) | `CLIInstaller` symlinks the in-bundle binary into a PATH dir on user request. No privilege escalation — writes only when the target dir is already user-writable, otherwise returns a `sudo` command for the user to run. Inspects the destination first: replaces a stale symlink, refuses to clobber a real file. It makes two names, `junco` and `jamf-reports`, each judged alone; the package can add `junco` too (T-17). |
| TB-8 | Repo CI workflows ↔ release artifacts and maintainer credentials | `.github/workflows/{ci,release,issue-triage}.yml`. Every third-party action is pinned to a commit SHA. `release.yml` builds a source zip only; it holds no signing material. `issue-triage.yml` is the one workflow that feeds untrusted text (issue title and body from anyone) to a model; what bounds it is in T-27. |
| TB-9 | **(NEW)** Build host ↔ external recipient | Notarized DMG and PKG installer downloaded by other-org Mac admins via GitHub Releases (the app has no Homebrew cask or tap; only jamf-cli is installed through Homebrew, see T-19). Integrity hint via GitHub-served SHA-256 only; no signed manifest of releases. See "External Distribution Annex" §11. |
| TB-10 | **(NEW)** PKG installer pre/post-install scripts ↔ recipient root | Privilege boundary. The package runs one `preinstall` as root (T-17), which may also create the `junco` command link, the app's own file at a fixed path. A package script may run as root to install or repair the app's own files at fixed paths; the app itself never asks for elevation and installs no daemon. |
| TB-12 | **(3.0)** App ↔ files outside the workspace that earlier builds wrote (`~/Library/LaunchAgents`, `~/Library/Logs/JamfReports`, `<root>/_archived-launchagents`) | `LegacyResidueCleanup` (R5, R6, R10), run by the tick and at GUI launch, never by the CLI. Opens folders with `O_DIRECTORY\|O_NOFOLLOW`, judges entries with `fstatat(AT_SYMLINK_NOFOLLOW)` and checks device and inode again before it moves or removes one. Moves folders to the Trash, archives a plist before it removes it, and logs counts (a retire also names the label), never contents or paths. See T-39. |
| TB-13 | **(3.0)** Present window ↔ a shared screen, projector or recording | `PresentSnapshot` holds aggregate figures only and is built from summaries passed through `forPresenting()`; every main window is replaced by a cover while Present is up. See T-42. |

---

## 3. Assets

| Asset | Why it matters |
|---|---|
| Jamf API client secret (OAuth2) | Most sensitive secret. Lives in macOS Keychain via `jamf-cli`; transits the app only over stdin during onboarding. Compromise → full Jamf Pro tenant read/write per role. |
| Jamf bearer tokens | Cached on disk by `jamf-cli`; short-lived. Compromise → tenant access until expiry. |
| Jamf School API key | Long-lived static key (no OAuth refresh). Used by `school-*` commands. Compromise → School tenant access. |
| Device inventory + compliance JSON | Whole fleet's hardware IDs, serials, users, OS state, compliance/STIG failures. Sensitive in regulated/government environments. The newest file of each kind is checked against an unkeyed SHA-256 manifest, for most snapshots of a Jamf Pro collect, only when `jamf_cli.require_manifest` is on (off by default) — see T-2 and T-11. Some account names and contact fields are removed before disk by default; usernames and email addresses stay (T-31). |
| Generated reports (XLSX/HTML) | Inherit sensitivity of inventory data. May be shared off-host (user confirmed "unknown / varies"). Hash sidecars, an embedded hash and a per-run manifest (optionally RFC 3161 time-stamped) detect damage and give a recipient a check; none is a signature, and all sit beside the reports — see T-13 and T-28. |
| `config.yaml` | Reveals org-specific EA names + Jamf URL; pre-onboarding bootstrap values. Also steers output folders, retention mode and the webhook URL (see T-23). |
| Change log (`~/Library/Application Support/JamfReports/change-log/`) | Per device: name, user, OS version, groups and security control states, by day, from the kept snapshots (3.0). Holds what the Devices list holds and no more (no real name, phone or position). Owner-only (0700/0600), excluded from Time Machine, never in the workspace, a diagnostic bundle, a backup, a webhook or AI input (tests pin each). A device's lines are removed when it leaves the source, and the log is pruned to the kept snapshots. A writer to Application Support can edit it but already has user-level access; on a shared workspace it is as trustworthy as the peer-writable snapshots it is built from. |
| `schedules.json` and the bundled background item | A writer to `~/Library/Application Support/JamfReports/` can change which schedules the tick runs, but already has user-level execution. The agent plist inside the bundle is covered by the bundle signature. |
| App binary itself | Hardened-Runtime, ad-hoc-signed for local builds; release signing and notarization are scripted (`release.sh`) and run locally. |
| **(NEW)** Developer ID signing certificate + notarization App Store Connect API key | Used during release build; compromise → ability to ship malicious updates that pass macOS Gatekeeper. Stored outside repo. |

---

## 4. Attacker Capabilities

### 4a. Current state — one user per Mac; a workspace may be local or shared

The model covers two layouts. Rule for reading §6: wherever a threat has A1 writing a workspace file, P1 can do the same on a shared workspace, without code execution on this Mac.
- **Local workspace:** one trusted user per Mac, no co-resident accounts; the workspace sits under that user's home (the default `~/Jamf-Reports`).
- **Shared or synced workspace (2.7.0):** the workspace folder is on a sync provider, a network volume or another folder other Macs reach. Any peer Mac, anyone with write access to that folder, or a compromised sync account (P1 below) can write **any** file in the workspace: `config.yaml`, snapshots, state files, manifests, status files, run logs and reports. The per-Mac state in Application Support (pins, schedules, tick state, the per-Mac `Started` records) is outside the folder and is not peer-writable.

**Realistic:**
- A1. Local non-privileged process running as the same user (malware, malicious npm/brew package, drive-by RCE in another app) with read/write to `$HOME`.
- A2. Person with brief unattended physical access to the unlocked Mac.
- A3. Network attacker on the same LAN, no Jamf TLS interception (`jamf-cli` validates certs).
- A4. Compromised upstream — Homebrew tap or `jamf-cli` GitHub release replaced with a malicious binary.
- A5. Recipient of a generated HTML/XLSX report (downstream — content-injection vector if a Jamf-side field was attacker-controlled).
- A6. Attacker who can submit a malicious PR or compromise a maintainer account on GitHub.
- P1. On a shared workspace only: a peer Mac, another member of the team folder, or a compromised sync account that can write any file in the workspace folder but has no code execution on this Mac (T-23, T-25, T-29, T-30, T-34..T-37, and T-39..T-41 where a pass rewrites or removes files on a shared root).

**Explicit non-capabilities:**
- Not root / not in `admin` group; the app never requests `sudo` and installs nothing system-wide.
- No remote unauthenticated network surface — the app exposes no listeners; no inbound sockets.
- Not assumed to have Keychain access (would require user auth or a prior privilege escalation).
- Not assumed to have access to a co-resident user account on the same Mac. Other Macs reach this Mac only through a shared workspace folder (P1).

### 4b. Post-release / external-distribution capabilities (NEW, per 2026-05-17 scope expansion)

When the app is shipped to external organizations via notarized DMG or PKG installer, the threat model extends with:

- **A7. Recipient-side attacker (different physical host).** Same A1-style capabilities but on a Mac the maintainer doesn't control. Threat model bounds at the trust boundary — we cannot make assumptions about recipient's EDR, FileVault, or login posture.
- **A8. Distribution channel attacker.** A party who can replace a release artifact in transit (GitHub Releases CDN — low likelihood given HTTPS + GitHub's controls; a re-hosted copy or typosquat repo; user-side MITM with self-signed cert — relevant for under-managed Macs). The app is not distributed through Homebrew; jamf-cli is (T-19).
- **A9. Compromised maintainer signing key.** Attacker exfiltrates the Developer ID certificate from the build host. Can re-sign and re-notarize malicious updates. Catastrophic; mitigated only by signing-host isolation + key revocation.
- **A10. Downgrade attacker.** Recipient is tricked into installing an older signed version with known vulnerabilities (e.g., pre-PR-7 manifest, pre-PR-9 codesign coverage). All older versions remain validly signed/notarized.

---

## 5. Entry Points

| Entry point | Component | Notes |
|---|---|---|
| GUI invocation (`Junco.app`) | App | Trusted; same-user only |
| CLI subcommand invocation (`junco <cmd>`) | `HeadlessRun.swift` → `JamfReportsCLI` (`CLI/`) | Same-user, same trust as GUI; thin shells over existing engine entry points, args parsed by `swift-argument-parser`. Profile slugs validated via `ProfileService.isValid`; user-supplied `--output`/`--out` paths run through the same `WorkspacePaths.isSensitiveAbsolutePath` deny-list the GUI uses (`CLIRun.requireSafeOutput`), so a CLI write can't clobber `~/.ssh`/`~/Library`. No new privileged operation |
| Headless invocation by the bundled background item or an external scheduler | `HeadlessRun.swift`, `App/Tick.swift` | `--tick` (the background item) and `--scheduled-run` (an external scheduler); `--tick --now <label>` is how the GUI and `junco schedules run` start a schedule immediately |
| `config.yaml` parsing | `YAMLCodec` (Swift) | Untrusted-ish: user-edited, but could be replaced by A1 |
| Cached JSON parsed by `ReportEngine` | `app/Sources/JamfReports/Engine/*` | Source-of-truth originates from Jamf, but file is replaceable by A1; **integrity-checked against manifest** (PR-7) for the newest file of each kind, for most snapshots of a Jamf Pro collect, when `jamf_cli.require_manifest` is true |
| Run status: `automation/logs/<label>.<stamp>.log` tails and `automation/<label>_status.json` | `RunHistoryService`, `LaunchAgentService` | Peer-writable on a shared workspace; neither is manifest-covered (T-12) |
| Daily summaries `summary_<date>.json` | `SummaryJSONParser.decode` (`numbersAreInRange`), the HTML history and report-library readers | Peer-writable on a shared workspace (T-36) |
| One-time EA import from a Jamf Pro CSV export (the CSV report pipeline was removed in 2.11) | `InventoryCSV`, `ScaffoldService` | Read through `BoundedFile` up to 256 MB; proposes EAs only; cell values neutralized by `OOXMLWriter.sanitizeString` before write |
| jamf-cli stdout (JSON) | `CLIBridge.runAndCapture`, then `ReportEngine.saveCollectedPayload` | Parsed; trusted as jamf-cli's output because the binary is codesign-verified at every launch. Once saved it is a workspace file, so on a shared workspace a peer can replace it (T-34, T-36) |
| Onboarding stdin (client ID + secret) | `OnboardingFlow` PTY setup | Untrusted user input, passed straight to `jamf-cli` |
| `schedules.json` and run-now markers (read-back) | `ScheduleStore`, `TickRunner` | Could be attacker-modified by A1; a synced `schedules.json` is an operator error the wiki warns against |
| Legacy LaunchAgent plist (one-time import) | `LaunchAgentService.parse`, `ScheduleImport` | Read once, label checked with `LaunchAgentWriter.isValidLabel`, then archived with webhook URLs scrubbed |
| Legacy residue sweep (`~/Library/LaunchAgents`, `~/Library/Logs/JamfReports`, `<root>/_archived-launchagents`) | `LegacyResidueCleanup`, from `App/Tick.swift` and `ContentView` | Files an earlier build or the operator left on this Mac; entries are judged without following links (T-39) |
| Lost Mode, credential and account-name passes over saved snapshots, `config.yaml` copies and run logs | `ReportEngine.catchUpLostModeText`, `scrubCredentials`, `reduceAccountNames`, called from `CollectRouter`; `reduceAccountNamesForOperator`, from Config Doctor's Remove account names action | Rewrite files in place after a collect, on a workspace that may be shared, and in the folders a workspace merge keeps (`SavedCopyFolders`; T-40, T-41) |
| Present window (View › Present) | `PresentController`, `PresentView`, `PresentCoverView` | Reads aggregate summaries once; covers the main windows; saves a PNG only through the save panel (T-42) |
| Peer Macs writing the shared workspace | `SharedWorkspace`, `ConfigLoader` | A peer can write `config.yaml`, snapshots and claims through the sync provider (T-23) |
| SOFA feed response | `SOFAFeedService` | HTTPS fetch from `sofafeed.macadmins.io` (T-26) |
| GitHub issue text | `issue-triage.yml` | Written by anyone; reaches a model (T-27) |
| GitHub Actions triggers | `.github/workflows/` | PRs from outside collaborators |
| **(NEW)** DMG mount + drag-install | macOS Finder + Gatekeeper | Recipient-side; Gatekeeper enforces notarization |
| **(NEW)** PKG installer execution | `/usr/sbin/installer` | Recipient-side; installs as an administrator and runs the one `preinstall` as root (T-17) |
| jamf-cli Homebrew install (dependency, not the app) | `brew install Jamf-Concepts/tap/jamf-cli`, or the app's own updater (`JamfCLIInstaller`) | Recipient-side; the app has no cask or tap. Whatever installed jamf-cli, the app checks its signature before every launch (T-1, T-19) |
| App update check | `AppUpdateCheck` → `api.github.com` | Reports a newer stable release; downloads and installs nothing (T-18, T-33) |

---

## 6. Threats (abuse paths)

For each: **goal → path → assets → likelihood × impact → priority**, with file evidence where applicable. Mitigations split into **existing** vs **recommended**. T-1..T-10 updated to reflect PR-1..PR-9 work; T-11..T-15 added from post-PR review batch; T-16..T-20 are post-release (see §11); T-21 added 2026-05-20 for the PR-22 tiered-collection surface; T-23..T-27 added 2026-10-10 (shared workspaces, dashboard frame, custom workspace root, SOFA feed, issue triage); T-28..T-33 added 2026-11-12; T-34..T-38 added 2026-11-15 (linked snapshot folders, the Jamf School device scan, peer-written numbers and strings, peer-written run records, the on-device AI layer; account names in snapshots extend T-31). T-16..T-20 stay in the §11 annex. Numbers are never reused.

### T-1. Malicious shim in place of `jamf-cli` exfiltrates onboarding secret or command-time data
- **Goal:** Steal the Jamf API client secret during onboarding, or hijack a later routine command to receive credentials / corrupt collected data.
- **Path:** A1 (local same-user malware) replaces the `jamf-cli` binary in a directory the app searches (`/usr/local/bin`, `/opt/homebrew/bin`), or A4 backdoors the Homebrew tap or release package.
- **Assets:** API client secret → full Jamf tenant compromise. Also: live inventory data → ability to fabricate compliance posture.
- **Existing mitigations:**
  - **Onboarding gate:** `OnboardingFlow.signatureGate` runs before the secret is written to stdin. The resolved binary path is verified again immediately before `process.run()` in the PTY launch, on both auth paths (see T-14).
  - **Install gate:** `JamfCLIInstaller` re-verifies after an install or update.
  - **Routine-command gate (PR-2 M-01 + PR-6 + PR-9):** every site that launches a binary named `jamf-cli` goes through `CLIBridge.codesignGate`, which calls `JamfCLIIdentity.ensureVerifiedJamfCLI`: `CLIBridge.run`, `runAndCapture`, `runDeviceDetailProcess`, the version probes (`Provenance`, `JamfCLIInstaller`), `ProfileService.discoverJamfCLIProfiles`, `ProfileAuthMethod` and the diagnostic bundle's `doctor` and `--version` probes.
  - **What the gate checks:** `CodeSignVerifier.verify` builds a designated requirement, `anchor apple generic and certificate leaf[subject.OU] = "<team>"`, and checks the binary against it with strict validation. A self-made or ad-hoc signature that only carries the Team ID string fails. The Team ID is pinned in `JamfCLIIdentity.expectedTeamID`; `JamfCLIInstaller.expectedJamfTeamID` holds a second copy and the two must agree.
  - **Cache:** a per-process set keyed on `JamfCLIIdentity.Fingerprint`: symlink-resolved path, size, inode, mtime and ctime, read with one `stat()`. ctime cannot be set from userland, so an in-place rewrite that restores mtime with `utimes` still invalidates the entry. A failed verify is never cached. It throws `CLIBridgeError.codesignRejected`, writes a `[fatal] jamf-cli signature verification failed` line to the run feed and spawns nothing.
  - **Stdin scrubbing:** Stdin buffer zeroed via `resetBytes(in:)` after dispatch.
  - **Pinned env:** `environmentForJamfCLI` is the default for all `CLIBridge.run` / `runAndCapture` (S-02, PR-2). Allow-listed: `PATH/HOME/LANG/TMPDIR` plus proxy variables.
- **Likelihood:** Low (4 stacked defenses; M-01 fully closed).
- **Impact:** Critical (full tenant secret + data integrity).
- **Priority: LOW.** M-01 closure removed the routine-command exposure window at every launch site. Residual = T-14 (TOCTOU, the fork-and-exec bypass of a post-launch check, no revocation checking) and upstream compromise (A4) producing a validly signed malicious binary.
- **Residual risk:** see T-14 for the accepted gaps in the check itself.
- **Recommended mitigations:**
  - Document and review `JamfCLIIdentity.expectedTeamID` and `JamfCLIInstaller.expectedJamfTeamID` (`"483DWKW443"`) for changes in PRs (CODEOWNERS rule).
  - When `jamf-cli` is auto-updated via `JamfCLIInstaller`, log the post-update signing certificate fingerprint to `automation/logs/` so a silent identity flip is auditable.

### T-2. Tampered cached JSON leads to misleading reports / charts shared with management
- **Goal:** Cause incorrect compliance/inventory data to be reported.
- **Path:** A1 modifies `~/Jamf-Reports/<profile>/jamf-cli-data/*.json` between collect and generate.
- **Assets:** Integrity of generated reports → operational/compliance decisions.
- **Existing mitigations:**
  - **SHA-256 manifest verify (PR-7):** Swift `SnapshotManifest.verify` /
    `scanWorkspace` / `scanFlatDir` verify a file's hash against the sibling
    `manifest.json`; `scanWorkspace` compares the newest file of each kind only.
    AuditView shows a warning card for a mismatch or a manifest that does not parse, in
    snapshots and in state files (T-21). `jamf_cli.require_manifest: true` stops the
    workbook, HTML, PDF and Jamf School reports on either in the newest snapshot of a kind
    (`ReportEngine` strict pre-flight).
  - **Producer (2.6):** `SnapshotManifest.record(snapshotFile:data:)` is called from
    `ReportEngine.saveSnapshot` for a Jamf Pro collect when `jamf_cli.require_manifest` is
    true and stamps the kind's `manifest.json`, so those snapshots verify as `.verified`.
    The check covers most snapshots of a Jamf Pro collect, and none from Jamf School, Jamf
    Protect or Jamf Security Cloud. A manifest-write failure logs and does not fail the
    collect. Not stamped, among others: the SOFA cache, `patch-release-dates` and the
    `summaries/` directory. With `require_manifest` off (the default) nothing is stamped
    and a new snapshot reads as `.absent`, or `.omitted` where an earlier manifest is still
    there.
  - `WorkspacePermissionHardener.tighten()` sets snapshot files to 0600 and directories to 0700.
  - Generation is idempotent and re-runs against fresh API data via `collect`.
- **Likelihood:** Low (with manifest); Medium (when `require_manifest` is off, the default; see T-11).
- **Impact:** Medium (no credential loss; downstream decisions distorted).
- **Priority: LOW–MEDIUM** (was MEDIUM; downgraded for manifest-covered files; T-11 / T-12 / T-13 / T-21 cover residual integrity gaps).
- **Recommended mitigations:**
  - Stamp the remaining producers (among them the `summaries/` directory, the SOFA cache, `patch-release-dates`, and the Jamf School, Jamf Protect and Jamf Security Cloud snapshots) so every cached input has a hash to verify against.
  - Add a UI banner in the Sources screen showing the last-verified-manifest timestamp.
- **Residual (accepted — Epic #103 item 14):** The writer keeps the
  entries of a `manifest.json` it can read and parse, and adds the new file's. Otherwise it
  starts a new one with only that entry. The check compares the
  newest file of each kind only, not the older files kept for history. Accepted because: (1) it requires A1 —
  local write access to `jamf-cli-data/`; (2) the manifest is unsigned, so an A1
  attacker can already rewrite it wholesale; (3) the manifest is a tamper-*detection* aid against
  non-A1 actors and accidental corruption, not a tamper-*prevention* mechanism
  against A1. `require_manifest` remains available for deployments that want
  the workbook, HTML, PDF and Jamf School reports to stop when the newest file of a kind
  does not match, or its manifest does not parse. On a shared workspace leave it off (wiki 10 explains the case of two Macs that write the same file name).

### T-3. HTML report content-injection via attacker-controlled Jamf fields
- **Goal:** Pop XSS / launch URL handlers when a sysadmin opens a shared HTML report in a browser.
- **Path:** A6 (or a malicious user controlling a device record) injects HTML/JS into a device name, EA value, or policy name.
- **Existing mitigations:**
  - Swift `HtmlSectionFormatters.escapeHTML` wraps every dynamic insertion in `HtmlReport` (see `HtmlReport+Sections.swift:9` — "All user-controlled strings MUST go through `escapeHTML`").
  - HTML output is self-contained — no remote `<script src>`.
  - The report carries a CSP meta (`default-src 'none'`, no requests, frames, fonts or `<base>`, images only as `data:`), and the embedded jamf-cli dashboard page runs in a sandboxed frame under the same policy (T-24).
  - **PR-3 added landmarks + table captions** for a11y, no XSS regression.
- **Likelihood:** Low — escaping is centralized.
- **Impact:** Medium.
- **Priority: LOW–MEDIUM.**
- **Recommended mitigations:**
  - The report's CSP allows inline script and style, because the report ships one inline script (Expand all / Collapse all, print handling, theme switch) and inline styles. It stops an injected script from sending data out or loading anything, not from running; a policy that also stopped inline script would need a hash or nonce for the report's own script.
  - Add Swift malicious-payload tests over the HTML/CSV sinks (`<script>`, `"><img onerror>`, `=SUM`, `+1+1`, etc.) — the prior Python `test_sanitization.py` corpus was removed with the Python engine.
  - Lint/regex check that any new `HtmlReport` interpolation site routes through `escapeHTML`.

### T-4. CSV/spreadsheet formula injection in generated XLSX or CSV exports
- **Goal:** When a recipient opens a generated XLSX or CSV in Excel/Numbers, a leading `=`, `+`, `-`, `@`, or `\t` triggers `WEBSERVICE` / `HYPERLINK` / DDE.
- **Path:** A6 / a device record or patch title with attacker-controlled metadata.
- **Existing mitigations:**
  - Swift `OOXMLWriter.sanitizeString` prepends a tab to any cell beginning with `=+-@` — the documented XLSX invariant (CLAUDE.md), verified clean in the PR-26 security review.
  - **2.12 exception:** `StaleDeviceService.formulaGuarded`, the one guard every workbook cell and CSV field now uses, leaves a whole plain negative number (`-`, digits, at most one `.` and digits: `-5`, `-2.5`) unprefixed, because every spreadsheet reads it as a number and Jamf uses such values for unresolved IDs and "no baseline" counts. Any other value starting with `-` (`-1+1`, `-1e9`, `-5 `) is still prefixed; `SafeWriteTests.testOnlyAWholePlainNegativeNumberSkipsTheGuard` pins both sets.
  - **PR-25 Patch Compliance CSV export:** `StaleDeviceService.csvField` neutralizes the same formula-injection prefixes before RFC 4180 quoting; covered by `testComplianceCSVNeutralizesFormulaInjection`. This was a MUST-FIX caught in the PR-26 security review and folded into PR-25 before merge.
- **Likelihood:** Low.
- **Impact:** Medium.
- **Priority: LOW–MEDIUM.**
- **Recommended mitigations:**
  - Per-run counter + end-of-run summary of how many cells `OOXMLWriter.sanitizeString` truncated / sanitized (BACKLOG N-13 — formula-injection silent truncation).
  - Treat any new structured-data export (CSV/XLSX/clipboard sink) as required to route through a neutralizing escaper; add a lint or test that fails a new export path lacking one.

### T-5. Symlink/traversal escape in `SystemActions` open/reveal
- **Goal:** Trick the app into opening or revealing an attacker-chosen path outside the allowed folders.
- **Path:** A1 plants a symlink inside `~/Jamf-Reports/<profile>/Generated Reports/` pointing to e.g. `~/Library/Keychains/login.keychain-db`.
- **Existing mitigations:**
  - `SystemActions.canonicalize` resolves symlinks then `resolvedPath == root || resolvedPath.hasPrefix(root + "/")` against the allow-list (`SystemActions.allowedParents`): the workspaces root, the default root, `~/Library/LaunchAgents` and `~/Library/Logs/JamfReports`, plus, for a call that names a profile, the reports folder that profile's `output.output_dir` resolves to, and, for Run History, the `automation/logs` folder of a workspace that is a link and the `.log` files in it.
  - `/tmp` removed from allow-list to avoid macOS shared-tmp TOCTOU.
  - Screens reveal or open reports, run logs, backups and `config.yaml`. `SystemActions.reveal`, `open` and `openFolder` each check the resolved path of a file or folder against the allow-list above first; a refusal opens nothing and shows a message.
- **Likelihood:** Low.
- **Impact:** Low–Medium.
- **Priority: LOW.**
- **Recommended mitigations:**
  - Regression test for prefix-without-slash case (`~/Jamf-ReportsX/`).
  - Reject paths where any intermediate component is a symlink (currently only the final resolve is checked).

### T-6. Background item or schedule store takeover persists attacker-chosen runs as the user
- **Goal:** Persist runs that fire on every tick, or change what a schedule does.
- **Path:** Three variants:
  - **T-6a (schedule store):** A1 edits `~/Library/Application Support/JamfReports/schedules.json` or drops a run-now marker. A related operator error is syncing `schedules.json` through a cloud folder, which would let a cloud-account compromise change schedules on every Mac that syncs it.
  - **T-6b (label-parsing confusion, closed):** Previously the validator allowed `.` in profile slugs and the label parser split ambiguously.
  - **T-6c (legacy plist, import only):** a pre-2.8.0 plist in `~/Library/LaunchAgents` is attacker-modified before the one-time import.
- **Existing mitigations:**
  - The background item is one `SMAppService` agent whose plist sits inside the signed bundle (`Contents/Library/LaunchAgents/...tick.plist`), so editing it breaks the bundle signature. The app writes no plist, installs no LaunchDaemon and runs `launchctl` only to ask about, and unload, a pre-2.8 job during the legacy cleanup or a retire (T-39). macOS shows the item in Login Items and Extensions and can require approval (BTM); `AutomationHealth` raises a `.tickerDisabled` issue when it is not enabled.
  - `ScheduleStore` is a 0600 JSON file in a 0700 directory, written atomically, and each operation re-reads it. Managed schedules are never stored; `ManagedAutomation.desiredSchedules` derives them from the policy on every tick.
  - `TickLock` is a kernel `flock` on `.tick.lock` (2.9): the descriptor is the lock, so the kernel frees it when the holder exits and a Mac that slept mid-run keeps it on wake; the holder's pid and start time are written only so a read-only probe can answer without acquiring. A run-now marker that names no schedule is dropped before anything runs.
  - **S-03 / 2.8.3:** `ProfileName.labelComponent` encodes everything outside ASCII letters, digits, `_` and `-`, so a `.` in a label is always a separator. This replaced the PR-3 rule that rejected dotted slugs.
  - **Legacy import:** `LaunchAgentService.parse` rejects a label that fails `LaunchAgentWriter.isValidLabel`; an imported plist is read once, then archived to `archived-launchagents` under Application Support (per Mac, never a shared root) with webhook URLs scrubbed.
- **Likelihood:** Low for T-6a (assumes A1, who already has user-level execution); Negligible for T-6b and T-6c.
- **Impact:** Medium for T-6a; Low for T-6b and T-6c.
- **Priority: LOW.**
- **Residual:** `schedules.json` is trusted without a write-permission check. The wiki tells operators never to sync it (wiki 10, "Per-machine scheduling state is never safe to sync").

### T-7. Onboarding secret leakage via process arguments / logs
- **Goal:** Read the client secret from a debug log, crash dump, or process-listing.
- **Path:** A1 or a debugging mistake.
- **Existing mitigations:**
  - Secret passed via **stdin only**, not argv.
  - Stdin buffer zeroed after dispatch.
  - **LogRedactor:** the credential patterns in `LogRedactor.patterns` (`client_secret`, `client_id`, `Bearer <token>`, JWT, `access_token`, `refresh_token`, `password`, `api_key`/`apikey`, HTTP Basic, `webhook_url`) plus the Slack, Teams, Teams Workflows and Power Automate URL patterns. A text that leaves the app (`redactedForSharing`) also loses private keys and the values of names the backup comparison takes for a credential (`DiagnosticRedactor.hidingNamedCredentials`); `app-architecture.md`, *Which rule a text gets*, lists the places. A pattern that could not read a text to its end withholds the rest as `REDACTED_REST` (`RedactionScan`). Run logs are redacted when `ScheduledRunRecorder.record` writes each line, so the file on disk no longer holds those secrets, and again at display and export (`RunHistoryService.loadLog`, `RunsView.exportLogFile`, `LogRedactor.redactedForSharing`, which also removes the Jamf host and tenant and environment IDs, the logins a workspace's config.yaml and its last Source timing result name, and the login on the two `[plan]` lines that print one). Status markers such as `[partial]` are left readable.
  - **Diagnostic bundle** (`DiagnosticBundleService` + `DiagnosticRedactor`): credential patterns including secrets in quoted JSON (`"client_secret": "..."`), exact-key JSON values (the IP-address keys `lastIpAddress` and `lastReportedIp` are among them), IPv4 addresses, and HMAC-SHA256 PII placeholders. Seeded literals (server host, tenant and environment IDs, device names) are matched as whole words, so a seed that is also an ordinary word is not cut out of unrelated text. The `doctor.json` capture strips the server hostname via `redactJSON`. The staged `config.yaml` (2.12) is written afresh from the parse with every text value replaced by `<string N chars>`, except numbers, `yyyy-MM-dd` dates and short values under the vocabulary keys (`DiagnosticBundleService.reducingFreeText`), so sheet, EA, agent, profile and folder names, which no pattern can find, are not in the staged config.yaml; keys stay. Residual: the staged daily summaries still name configured agents (the `securityAgentCoverage` keys) and baselines, and run logs name sheets and EAs in their `[skip]`/`[warn]` lines. Default-on.
  - `source-timing.json` (Source timing, 3.0) holds, per command, the calls jamf-cli's `-v` stderr reported, reduced to a method, a templated path, integer `page` and `page-size` values, a status, times and sizes. It drops the host, the scheme, every other query value, every path segment that is not a plain lowercase word of at most 64 characters or a version (`{id}`; the segment after a name, serial, UDID, MAC address, user, group, `match`, `email`, `id`, `username`, `groupname` or `application` selector always, and in a Classic path every second segment after the resource by position; a path keeps 16 segments), the configured server URL's own path (a self-hosted `/acmecorp`, taken off at a whole segment before the rest is read), everything in front of the last API root of the call's product (Jamf Pro `/api`, `/uapi`, `/JSSResource`; School `/api`; Protect `/app`, `/graphql`; Security Cloud `/risk`; a Security Cloud call starts at its last version, keeping a `/risk` right before it, and any call with none of its product's roots is `{id}`), every request word that is not an HTTP method and every stderr line that is not an allow-listed shape (counted, never kept). The file is written 0600 outside the workspace, cut to fit the 1 MB `BoundedFile` read cap (the fastest calls go first; `callsSeen` still says how many there were) and, in the bundle, decoded into the record and passed through `redactJSON` when the bundle redacts. Each started command also names its `login`, the jamf-cli profile it ran as (only a name the launcher accepts, and none for a command whose launch failed, else unknown), which the bundle replaces with a `login-` placeholder whenever it redacts. Residual: a lowercase word that follows the last known API root is kept, so a name written that way, away from a selector segment, shows unless the redactor's seeds match it.
- **Residual:** profile slugs and schedule labels are not redacted and appear in a bundle's file names and tree listing (documented in `README.md`).
- **Likelihood:** Very Low.
- **Impact:** Critical (if leaked).
- **Priority: LOW.**
- **Recommended mitigations:**
  - Canary-in-logs regression test (insert known fixture secret value, assert it appears nowhere in `automation/logs/` / clipboard / file export / diagnostic bundle).
  - Audit any NEW credential pattern that may flow through logs (e.g., Jamf School API key new shapes) and add the matching pattern to `LogRedactor`.

### T-8. `jamf-cli` exit-code mishandling causes silent data corruption
- **Goal:** Get the app to silently fall back to stale cached data after an auth or permission change.
- **Path:** Auth expires (exit 3) or role privilege revoked (exit 5). Only exit 3 hard-aborts; 4/5/6 warn-and-fall-back-to-cached.
- **Existing mitigations:**
  - `authGuard` probes the token before each live call.
  - Run logs in `automation/logs/` record warnings.
  - **Collect timeouts (2.10):** every jamf-cli call a collect makes has a limit: 60 minutes per kind (`ReportEngine.collectKindTimeout`), 180 s per device-scan and patch-definition call, 60 s for the auth probes (`authProbeTimeout`, `CLIBridge.tokenProbeTimeout`) and 2 hours for `pro backup` (`CLIBridge.backupTimeout`). A call that hits its limit is terminated and recorded as a failed attempt, so a stalled server shows as a failure instead of holding the tick lock. Not verified at this refresh: the full list of calls left unbounded on purpose.

  - **PR-7 stale banner** on the device page (was `DeviceLookupView` before 3.0) surfaces last-fetched-X-ago via `RelativeDateTimeFormatter` when live calls fall back to cache.
  - **PR-8 partial-status pill:** `Schedule.LastStatus.partial` case rendered with distinct icon (`exclamationmark.triangle.fill`) in `RunsView` + `SchedulesView`. Run History and the schedule list both derive it from the run log (`RunHistoryService.runStatus`). T-12 describes how, and its limits.
- **Likelihood:** Medium (auth/privilege drift is common).
- **Impact:** Low–Medium.
- **Priority: LOW–MEDIUM.**
- **Recommended mitigations:**
  - Extend stale-data banner pattern to TrendsView / the Devices list / Posture dashboards (BACKLOG: T-15 broader application, deferred per anti-churn rule).
  - Audit the Swift summary builders (`ReportEngine`) for decode-failure zero-fill (the Python summary-builder zero-fill items N-09 / N-20 are retired with that engine; confirm the native path omits rather than zero-fills `patchPct` on failure).

### T-9. Supply-chain: malicious dependency or PR
- **Goal:** Bundle backdoored code into a release.
- **Path:** A6 introduces a malicious commit that bumps a SwiftPM dependency to a compromised version (or edits `Package.swift` / `Package.resolved`), or backdoors the build/release scripts.
- **Existing mitigations:**
  - **Minimal dependency graph:** the app has two external SwiftPM dependencies, ZIPFoundation and swift-argument-parser (2.4.0), pinned by `app/Package.resolved` (revision + version). A bump requires a `Package.resolved` change visible in the diff. Both, and the bundled IBM Plex Mono fonts, are listed in `THIRD_PARTY_NOTICES.md`.
  - jamf-cli is verified against its designated requirement at every launch (T-1); a malicious bumped binary still has to pass that gate.
  - Every third-party GitHub Action is pinned to a commit SHA.
  - Dependabot proposes a SwiftPM or Actions release only once it is seven days old (`cooldown` in `.github/dependabot.yml`, 2.12), so a compromised version pulled within days never reaches a PR.
  - The jamf-cli updater refuses an archive whose extracted tree holds a link (`JamfCLIInstaller.findExtractedJamfCLI`, 2.12), on top of the name pre-check for `..`, absolute paths and control characters.
  - CODEOWNERS file present.
- **Likelihood:** Low.
- **Impact:** High (signed/notarized release would ship the payload).
- **Priority: LOW–MEDIUM.**
- **Recommended mitigations:**
  - Branch protection on `main` + required CODEOWNERS reviews for any change to `Package.swift`, `Package.resolved`, the `app/scripts/` release tooling, and `JamfCLIIdentity.expectedTeamID`.
  - Pin SwiftPM dependencies to exact revisions in `Package.resolved` and review every bump.

### T-10. `YAMLCodec` parsing of a hostile `config.yaml`
- **Goal:** Code execution or path escape via crafted YAML.
- **Path:** A1 swaps `config.yaml` for a malicious file.
- **Existing mitigations:**
  - Swift `YAMLCodec` is a minimal hand-rolled reader/writer — it parses only the scalar/map/sequence subset the GUI exposes, with no tag/anchor/constructor machinery that could instantiate arbitrary objects. Nesting past `YAMLCodec.maxNestingDepth` (64) is kept as text or skipped, and `ConfigLoader.load` refuses a file over 4 MB.
- **Likelihood:** Low.
- **Impact:** Low–Medium.
- **Priority: LOW.**
- **Recommended mitigations:**
  - Property-based / fuzz tests against `YAMLCodec` for malformed input.

### T-11. Snapshot manifest absence treated as silent pass (NEW, defense evasion)
- **Goal:** Bypass PR-7's SHA-256 integrity control by deleting the manifest itself.
- **Path:** A1 modifies a snapshot AND deletes the matching `manifest.json` entry (or the whole file). Swift `SnapshotManifest.verify` returns `.absent` when the manifest is missing, `.omitted` when it has no entry for the file and `.corrupt` when it does not parse. `verify` only returns the result; stopping a report is left to `require_manifest` (`ReportEngine.preflightStrictManifestCheck`). AuditView says when a snapshot has no checksum on record, so it is not silent.
- **Existing mitigations:** **Surfaced by PR-10.** `jamf_cli.require_manifest: true`
  (and the "Require snapshot manifest" toggle in Configuration → jamf-cli Cache)
  hard-fails generation on a mismatch or a manifest that does not parse
  (`.mismatch`/`.corrupt`) via `ReportEngine`'s strict pre-flight; a missing manifest
  (`.absent`) or a file with no entry (`.omitted`) is tolerated, not hard-failed.
  AuditView shows a warning card for a mismatch or a corrupt manifest, and one plain line
  when snapshots have no checksum on record, regardless of the config setting, so
  manifest absence is visible rather than a silent pass.
- **Producer (2.6):** a Jamf Pro collect writes the per-kind `manifest.json`
  (`SnapshotManifest.record`) for most of its snapshots when `jamf_cli.require_manifest`
  is true, so with the option on, those snapshots can be checked. With it off, nothing is
  stamped and new JSON snapshots have no entry; AuditView still says so in one line. The
  state-file manifest (T-21) and report-artifact sidecar (T-13) are separate Swift
  writers.
- **Likelihood:** Low (manifest absence is surfaced, not silent).
- **Impact:** Defeats T-2 control. Medium.
- **Priority: LOW — surfaced by PR-10** (was HIGH); the 2.6 writer closed the producer gap the single-engine change opened for most Jamf Pro snapshots.
- **Residual:** A workspace that never enables `require_manifest` still renders
  tampered data, but AuditView makes the unverified state visible.

### T-12. Run status read from peer-writable files (revised 2026-11-15, after #425)
- **Goal:** Make a Partial or failed run read as OK, by editing one file.
- **Closed by #425 (2.12):** Run History and the schedule list no longer read a per-run `summary_<label>.<stamp>.json`. No Swift code wrote that file (its writer was the removed Python engine), and a planted one decided Partial before the `[partial]` marker was read. `RunHistoryService.runStatus(exitCode:logText:)` now decides for both, from the log alone: the outcome on the log's last line first, and the `[partial]` marker (`isPartialRun(logTailText:)`) when that line names no outcome or says skipped.
- **How status is derived today:**
  - **Run History** (`RunHistoryService`) reads the tail of each `automation/logs/<label>.<stamp>.log`: the outcome on the recorder's last line gives OK, Partial or Fail. When that line names none or says skipped, the exit code gives OK or Fail, and an exit-0 run is Partial when the tail holds a `[partial]` line. A run refused before it started, or a log with no ending line and no failure line, gives Warning.
  - **Schedule list "Last Run"** (`WorkspaceStore.withLastRuns`, also `junco schedules list`) shows the status of the schedule's newest finished run in Run History, so the two judge a run the same way. While a collect split across the day is open in that workspace and has not failed, the list shows In progress instead, unless that run's status is Failed or Partial. For an all-profiles schedule the app shows the active workspace's status, and `junco schedules list` shows the worst status across the workspaces the schedule runs for.
  - **Overdue and failing schedules** (`LaunchAgentService.healthInputs`) read `automation/<label>_status.json`, written by `ScheduledRunRecorder`: `finished_at`, `success`, `exit_code`, `failure_cause` and `refused`.
- **Path (residual):** A1, or P1 on a shared workspace, edits `<label>_status.json` (`success`, `exit_code`, `failure_cause`) or the log tail itself; `failure_cause` decodes only to one of eleven closed words, so the peer's value picks which of eleven fixed sentences a failing schedule shows and can never put its own text on screen (a forged `signInRejected` can send an admin to check an API secret that is fine, the same reach as a forged `exit_code` of 3, and a Protect-only run reads its dead verdict's cause back from the state store's `.fail` records, so a peer who writes exit 3 there reaches the same word); all are plain files in the workspace's `automation/` and `state/` folders.
- **Existing mitigations:** Reads are bounded and refuse a link at the file (`BoundedFile.read(followSymlinks: false)`). The log tail and status file carry no integrity check, and none is claimed.
- **Likelihood:** Low (needs A1 or P1). **Impact:** Low (an operator misses a Partial run; collected data is unchanged, and `DataFreshnessHealth` and the health banner judge freshness from the state files, not from this status).
- **Priority: LOW (residual accepted).**

### T-13. Generated reports (XLSX/HTML) carry integrity checks, not signatures (revised 2026-11-15)
- **Goal:** Tamper with a leadership-bound report between generation and recipient open.
- **Path:** No code execution required — `open -e report.html`, change "FileVault: 100%" to "FileVault: 60%", save, send. Or modify a row in the XLSX.
- **Existing mitigations (PR-12, 2.12):**
  - A Jamf Pro workbook gets a `<file>.sha256` sidecar in `shasum -a 256` format (`ReportEngine.writeSHA256Sidecar`) and a `<file>.manifest.txt` (file name, SHA-256, time, generator, profile, template; `ReportEngine.writeManifestStatic`). An HTML or PDF report gets the `.manifest.txt` only, and a Jamf School workbook the sidecar only. A failed write is reported on standard error and never stops the report.
  - The HTML report embeds its SHA-256 in a `report-sha256` meta tag and footer. The footer itself says what this proves: "Integrity check, not a signature … it detects damage or a partial copy, not a deliberate edit (anyone who edits the file can recompute it)" (`HtmlReport+Document.swift`, `integrityNote`).
  - Generation emits `[ok] sha256: <hash> <file>` for a Jamf Pro workbook, an HTML report and a PDF, but not for a Jamf School workbook: the Generate sheet shows it, and a scheduled run, `junco generate` or `junco html` records it in its run log under `automation/logs/`. Not every such run leaves a copy of the line there, and where reports are written to that folder the line is not outside the report folder. A report generated in the app, not by a schedule, has no run log, and a PDF is made only that way. An HTML report's footer names a scheduled run's log as one place that holds a copy; a PDF's footer asks for a copy kept outside the report folder. On a shared workspace `automation/logs/` is peer-writable too (P1), so the log line is an outside reference only against someone who can write the report folder but not the workspace.
  - Since 2.12 every generate run (GUI, scheduled, CLI) writes `<stem>.manifest.json` over all the run's files, and `junco verify` rechecks it, with an optional RFC 3161 reply (`<stem>.tsr`). See T-28 for exactly what that proves.
- **Likelihood:** Low that a recipient is fooled when they compare against a copy of the hash they got from a trusted channel; otherwise Medium.
- **Impact:** Medium (cross-trust-boundary: recipient acts on tampered data).
- **Priority: LOW–MEDIUM (partially mitigated).** Earlier versions of this document marked T-13 closed; that overstated it. Every check above except the run-log line sits in or beside the file it covers, so anyone who can edit the report, or write its folder, can make those agree; anyone who can write the workspace can change the run-log line too. They detect accidental damage and an edit made without updating the hashes; they do not authenticate the author.
- **Recommended:** a recipient who needs authorship needs the hash delivered out of band (a scheduled run's log line, or a manifest whose time-stamp they check with `--signer-sha256`); a signature with an organization key would be a new design.

### T-14. Codesign-gate stat/exec TOCTOU and bypasses of the check (accepted)
- **Goal:** Swap or modify a verified binary between the signature check and the exec, or run a different binary than the one checked.
- **Path:** Race window between `JamfCLIIdentity.ensureVerifiedJamfCLI` (one `stat()` for the fingerprint, then the requirement check) and `process.run()`. On the onboarding PTY path the window used to be wider: the gate ran at the top of setup, ahead of a version probe (up to 60 s) and the PTY setup, with the launch on an unresolved path. The resolved path is now re-verified immediately before `process.run()` on both auth paths, so the window matches the routine path.
- **Existing mitigations:** The gate sits directly before exec at every site. The fingerprint includes inode and ctime from the same `stat()` as size and mtime, so an in-place overwrite followed by `utimes`, or a same-content replacement, invalidates the cached approval. The install-time gate raises the cost of the initial swap.
- **Accepted residuals:**
  - The check and the exec are not atomic on POSIX (no `fexecve` path in Foundation).
  - A pid-based `SecCode` check after launch (verify the running process instead of the file) is not used. It is sound against pid reuse but bypassable: a swapped binary can fork a helper that keeps the PTY fd, then exec the real jamf-cli, so the pid being checked is clean while the helper holds the descriptor.
  - `kSecCSEnforceRevocationChecks` is not set. It fails outright when the Mac cannot reach OCSP, which includes air-gapped on-prem deployments. Revocation of Jamf's certificate is therefore not detected by this check.
- **Likelihood:** Very Low (requires precise timing + same-user write to the binary path).
- **Impact:** Critical (same as T-1).
- **Priority: LOW (ACCEPTED).**
- **Documented:** if Apple exposes a verify-then-exec-from-handle API, revisit.

### T-15. Device page cache: forged freshness and contents of a peer-writable cache
- **Goal:** Hide a stale device-page result by forging the cache file's mtime, or read personal data from the cache.
- **Path:** The device page (Refresh from server and Look up on the server) caches each `pro device` / `pro mobile-devices get` answer under `jamf-cli-data/<cache folder>/` and, when a live call fails, shows the cache with a "last fetched" age. A1 (or P1 on a shared workspace) runs `touch -t` on the cache, or edits it; `RelativeDateTimeFormatter` then reads the forged time.
- **Existing mitigations (updated Epic #103 / PR-7):**
  - Per-cache `.meta` sidecar (`<cache>.json.meta`) written atomically by
    `CLIBridge.writeDeviceDetailFreshnessSidecar` on every successful live-data refresh.
    The sidecar holds `{"generated_at": "<ISO-8601 UTC>"}` and is removed before each
    fresh write so a forged-old-timestamp sidecar cannot survive a live refresh.
  - `freshnessTimestamp(for:)` (the device page, since 3.0) prefers the sidecar over mtime.
    It falls back to `contentModificationDate` only when the sidecar is absent (caches
    written before this fix) or unparseable (truncated write).
  - **Reduced before it is written (2.12):** the live answer goes to the screen unchanged; the cached copy goes through `ReportEngine.reducingDeviceDetail` first (the snapshot reduction of T-31, plus the flat contact and logged-in-user rows `pro device` prints, outside the MDM-command and policy history sections). When the reduction fails, nothing is cached and a warning is logged (`CLIBridge.swift`, `deviceDetail`). With `jamf_cli.keep_account_names` confirmed on this Mac, names are kept as for snapshots.
  - The sidecar is read with `BoundedFile.readLogged` (bounded, link at the file refused) but not rooted, so a linked parent folder is followed (T-34).
  - The sidecar uses `.meta` extension (not `.json`) so it is invisible to all services

    that scan `jamf-cli-data/` with `pathExtension == "json"` filters
    (DeviceLookupIndex before 3.0, CompliancePostureService, PolicyHealthService, PatchStatusService).
    `SnapshotManifest` was intentionally not extended — an optional Decodable field with
    no reader is unwired scaffolding; the device-detail cache is a Swift on-demand write,
    never manifested.
- **Residual:** An attacker with write access to both the cache file and its `.meta` sidecar
  can rewrite both. This fix specifically defeats the metadata-only `touch -t` scenario;
  it does not help if the attacker can craft valid JSON.
- **Likelihood:** Low (specific tool needed; assumes A1 same-user write access).
- **Impact:** Low (decision quality only).
- **Priority: LOW (partially mitigated).** The sidecar defeats the metadata-only
  `touch -t` attack; an A1 attacker who can also write valid JSON content retains
  the capability — see Residual above.

### T-21. Tiered-collection state file forged to suppress a scheduled fetch (NEW)
- **Goal:** Freeze the fleet data the app shows by making the collect cadence filter believe a report is fresh when it is not.
- **Path:** A1 writes a recent (or future) timestamp into `jamf-cli-data/state/<kind>.last`. The per-kind cadence check in `ReportEngine.collect` then skips that kind's fetch; dashboards keep rendering the last-collected JSON while the schedule appears to run normally.
- **Assets:** Freshness/integrity of inventory + compliance data → operational decisions made on stale data.
- **Existing mitigations:** `StateFileStore.rewriteManifest` writes `state/manifest.json`, a list of SHA-256 hashes of the `.last` files (schema v2), and AuditView's "Saved files failed the integrity check" card scans the `state/` directory. The manifest is unkeyed and sits beside the files it covers. It detects corruption and a partial or stale edit; a writer who can change a `.last` can rewrite the manifest to match, so it does not stop tampering by A1. Run logs record `[skip] <kind>` lines and `DataFreshnessHealth` flags kinds that have not landed, which makes an unexpectedly never-fetched kind visible.
- **Likelihood:** Low (assumes A1; a single-file edit that the manifest does not stop).
- **Impact:** Low–Medium (no credential loss; decision quality degraded).
- **Priority: LOW (accepted).** The same limit as T-2's residual: the manifest is not a defence against a local writer.
- **Recommended mitigations:** None planned. `DataFreshnessHealth` and the Run History `[skip]` lines are the detection path. The Jamf School device scan's attempt stamp is the same class with no manual override (T-35).


---

### T-22. Unified-log store and the debug-logging profile as a local data surface (revised 2026-11-15, accepted)
- **Goal:** Read sensitive fleet data (serials, hostnames, usernames) from the local unified-log store, or widen what is captured.
- **Path:** os_log reads logging settings only from a deployed `com.apple.system.logging` configuration profile, the app's Info.plist and the system's own folders. An administrator who deploys such a profile with `Enable-Private-Data` makes values the app logs as private readable through `log`/Console.app on that Mac. The `log config` commands the app shows set level and persistence only.
- **What the app does (2.11 rework):** the Settings → Logging panel writes nothing. `DebugLoggingService` reads, through the managed-preferences layer, whether a deployed logging profile sets verbose persistence or private data for the app's subsystem and shows that state; it shows copyable `sudo log config --subsystem … --mode "level:debug,persist:debug"` and `--reset` commands for an administrator to run; and it reveals the bundled `JamfReports-Debug-Logging.mobileconfig`, which sets persist-verbose only. The 2.4.0 per-user Subsystems plist and the private-data switch are gone (os_log never read that file); a file an older build left is neither read nor deleted.
- **Existing mitigations:** `AppLogger.event` logs every dynamic string as `.private`, so the unified log shows `<private>` unless a profile enables private data. Some direct `Logger` calls mark fixed vocabulary (kind names, counts, provider names, timeout values) `.public`; this refresh did not audit every such site for personal data. The bundled profile carries no `Enable-Private-Data` (`DebugLoggingProfileTests` asserts it). The in-app log viewer reads only this session's in-memory `LogBuffer`, not the system log store, and its export goes through `LogRedactor`.
- **Likelihood:** Low (needs an administrator to deploy a private-data profile or run `log config`).
- **Impact:** Low (data is local and already on the Mac; nothing leaves it).
- **Priority: LOW (accepted).** An administrator who can enable private data can already read the same data through other local means.

### T-23. Shared-workspace peer trust: a peer's `config.yaml` steers every Mac (NEW, 2.9.0)
- **Goal:** Redirect reports, delete data or exfiltrate aggregates by changing settings that every Mac sharing a workspace reads.
- **Path:** The workspace lives in a synced folder (2.7.0, Settings → Workspace location). Anyone who can write that folder, or a compromised cloud account, can edit `config.yaml`. The file is the one place every Mac must agree on (`shared_workspace`), so each Mac reads it at its next run. Values that matter: `output.allow_absolute_paths` and `output.output_dir` / `output.archive_dir` (where finished reports go), `retention.mode` and `retention.snapshot_keep_days` (a `delete` mode with a short horizon purges raw snapshots), and `notify.url` (where the digest cards go).
- **Assets:** Fleet reports and raw snapshots (PII), snapshot history, aggregate metrics in webhook cards.
- **Existing mitigations:** The documented layouts are local-only or a folder shared with the reporting team only; wiki 10 lists everyone-with-access-can-read-PII as the main cost of a shared workspace and asks for a deliberate decision. Output folders pass `WorkspacePaths` deny-lists: system and credentials folders, `/Applications`, dot-folders under home, `/Users/Shared` and `~/Public` are refused and the run falls back to `Generated Reports` in the workspace with a `[warn]` line. Absolute output paths need `allow_absolute_paths`. Retention is off by default, `archive` moves rather than deletes, and ranking and ageing use the date in the snapshot's own file name. The webhook must be `https://`, an unparseable URL counts as a failed send, and `notify.detail: minimal` limits cards to counts. The workspace root itself, `ScheduleStore` and the tick state are per Mac and not in the folder.
- **Likelihood:** Low (needs write access to the shared folder or the sync account).
- **Impact:** Medium (reports and aggregates leave to a chosen location; retention can destroy local history).
- **Priority: LOW–MEDIUM.**
- **Existing mitigations (`SharedConfigPin`, 25 keys, `SharedConfigPin.Key`):** On a shared workspace each Mac pins, in its own Application Support (0600), the values a peer could abuse: `output.allow_absolute_paths`, `output.output_dir`, `output.archive_dir`, `jamf_cli.data_dir`, `retention.enabled`, `retention.mode`, `retention.archive_dir`, `shared_workspace.enabled` (so a peer cannot opt the pin off), `charts.historical_csv_dir`, `protect.profile`, `profiles.platform`, `profiles.security_cloud`, `notify.detail`, `notify.url` (host:port plus a hash of the URL), `notify.heartbeat`, `html.history_file`, `branding.logo_path`, `protect.backup_on_synced_storage`, `backup.pro_on_synced_storage`, `jamf_cli.keep_account_names` (2.12, T-31), `output.timestamp_authority`, `jamf_cli.collect_skip`, `jamf_cli.collect_opt_in`, `output.file_prefix` and the workspace's product (Jamf Pro, Jamf School or Protect only, derived from `profiles:` or `school_cli`; a peer's edit that switches it is drift, and this Mac keeps the pinned product until a person confirms). Scheduled runs, the CLI and automatic GUI collects use the safe value for a drifted key (workspace folders, archive not delete, no webhook send, minimal detail, no borrowed Protect profile) and log one `[warn]` per key; an unreadable pin fails closed, and so does a config.yaml that cannot be read (every key stays held and nothing is offered to confirm: Config Doctor names the reason in one row, with the repair, and no button). First sight pins what it finds, but an absolute folder or file outside the workspace (an absolute `html.history_file` or `branding.logo_path` included), `retention.mode: delete`, a `profiles.platform` other than the workspace's own profile, any `profiles.security_cloud`, a `protect.profile` naming the workspace itself, an `output.timestamp_authority` address and a `true` for either backup choice or for `jamf_cli.keep_account_names` stay unconfirmed, and so safe, until confirmed. The webhook (with `notify.detail` when it is `full` and `notify.heartbeat` when it is on), a `protect.profile` other than the workspace's own and a `branding.logo_path` inside the workspace work from the first run and are listed in the pin's `firstSightReview` until one Confirm in Config Doctor, which clears an entry only while its value is still the one shown. When the scheduled tick (`--tick`, `--scheduled-run`) is the first to see the workspace, the webhook and a `protect.profile` other than the workspace's own are also held until confirmed, and the run logs one `[warn]` for the workspace. Onboarding confirms exactly the keys it wrote on this Mac; a Config or notification save confirms only a key that save changed; Config Doctor lists drifts with a Confirm action that re-pins only what it showed, and a health-banner entry points at it.
- **Writes this Mac makes (2.12):** Setting up a workspace and `scaffold --out` confirm only the values in the text this Mac wrote (`SharedConfigPin.confirmWrittenConfig`, through the token-matching `confirm`), so a peer that replaces config.yaml straight after the write is never confirmed. A CSV folder run replaces an existing `<stem>_csv` folder only when it holds nothing but CSV files (`AtomicInstall.installFolder(_:at:unless:)`), so a run cannot delete a folder someone else put at that name.
- **Profile and automation folder (after the 2026-10-11 re-score; reshaped in 2.12):** every folder the engine reads or writes comes from the caller's workspace, never from config.yaml, and every `-p` comes from `EnvironmentProfiles`, so a peer cannot point a shared workspace's report or commands at another workspace. `jamf_cli.profile` is only an owner hint for a mismatch warning (the `profileMismatch` error is gone from the code); the two MDM slots of `profiles:` must name the workspace itself (S1). A symlinked `automation/` no longer reads as "already sent": day markers and the metric-alert ledger move to a per-workspace file in Application Support, so alerts, the overdue digest and self-remediation neither go silent nor repeat, and Config Doctor warns (S2).
- **Folders the app cannot see as shared:** File Sharing from a Mac and a sync tool that leaves no marker look local, so no pin applies. "Treat this workspace as shared on this Mac" (a Config Doctor row and `junco treat-as-shared --apply`) saves the first pin through `check`'s first-sight path (`SharedConfigPin.treatAsShared`): it lists what would be held, is refused when that list changed since it was shown or when config.yaml cannot be read, writes this Mac's pin only, confirms nothing and names every consequence (held values, the Jamf Pro and Protect backups, pruning, account names) where it asks. Stopping (`SharedConfigPin.stopTreatingAsShared`, the pinned-here row's button and `treat-as-shared --undo`) removes this Mac's pin file for a folder the app does not see as shared, lists the held values it then releases and is refused when that list changed, the folder is seen as shared, a released value cannot be shown whole or a peer's switch-off of `shared_workspace.enabled` is unconfirmed (a peer could otherwise make the folder look local and have the pin removed); the command line removes the pin only when nothing would be released, so the one-shot form never releases a value nobody read; like the pin itself it is this Mac's own action, so a peer's file cannot trigger it. It is not coordination (`SharedWorkspace.isEffectivelyShared` does not read it) and each Mac does it for itself.
- **Residual:** At first sight a Mac pins the values it finds and uses the listed ones until a person confirms them. A peer can still write the files the pin does not cover: snapshots and state (T-34, T-36, T-37), status files and run logs (T-12), attention items and the site-limited login record (T-37), and manifests (T-28).
 Keys judged a nuisance rather than abuse (`output.timestamp_outputs`, `keep_latest_runs`, `notify.enabled`/`provider`, `sheets`, the retention counts) are not pinned. While an automatic collect runs, GUI reads of that workspace see the safe folders. Limit write access to the folder to the reporting team regardless (wiki 10, "Configuration Integrity").

### T-24. Embedded jamf-cli dashboard frame (NEW, 2.9.0, accepted)
- **Goal:** Use script in the jamf-cli dashboard page to leave the frame, reach the report or send data out.
- **Path:** `HtmlReport+Dashboard` embeds the newest `dashboard` snapshot (a page jamf-cli 1.31+ writes) in an `<iframe srcdoc>` with `sandbox="allow-scripts"`. A hostile page, from a replaced snapshot (A1) or from attacker-influenced names in the tenant, would run script inside the frame.
- **Existing mitigations:** No `allow-same-origin`, so the page cannot read the report, its file or storage. The report itself carries a CSP meta right after `<meta charset>` (`default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'`), which the `srcdoc` frame inherits, and the same meta is prefixed at byte 0 of the page (after `<!DOCTYPE html>`) before embedding, so no content of the page can precede it: no requests, frames or fonts, no `<base>`, no form posts. Probed in WKWebView and Chrome: a page that hides a fake `<head>` in a comment no longer gets past it. The report accepts a `postMessage` only from that frame, for its height. Pages over 4,000,000 bytes are not embedded. The payload is fleet aggregates and admin-set names; jamf-cli's page holds no device names, serials or usernames. The print path shows a note instead of the frame.
- **Likelihood:** Low.
- **Impact:** Low (aggregates only).
- **Priority: LOW (accepted).**
- **Residual:** A sandboxed frame may always navigate itself, and no sandbox token or CSP directive stops that (`navigate-to` never shipped). A hostile page could replace its own content or show a misleading one. Dropping `allow-scripts` would stop script but would lose the height and theme sync, collapse and filters. Upstream's `dashboard_html.go` (jamf-cli v1.33.0, `internal/commands/dashboard_html.go`) imports `html/template` and has no `template.HTML`, `JS`, `URL` or `CSS` casts, so tenant-supplied names are escaped at the source (epic #207, K17 answered; a code read of one tag, so the CSP stays).

### T-25. Custom workspace root with weak ownership or permissions (NEW, 2.9.0)
- **Goal:** Read or alter workspace data by placing the workspace where another account can write.
- **Path:** The operator picks a root other than `~/Jamf-Reports` (`WorkspaceRootStore.set`), for example a folder another local account owns, or one that is group- or world-writable or carries an ACL. Snapshots, logs and `config.yaml` there would be writable by that account.
- **Existing mitigations:** `WorkspaceRootStore.validate` refuses a sensitive path, a missing or non-directory path and an unwritable one, and also a root the user does not own, one that is group- or world-writable, or one with an ACL. Folders under `/Volumes` and `~/Library/CloudStorage` are exempt because a share or sync provider reports ownership and modes its own way. `set(_:)` throws for a rejected root and nothing moves. A stored root that later becomes unreachable is not silently replaced by the default (that would start a second, empty history); Config Doctor explains why nothing reads. `WorkspacePermissionHardener` still sets 0600 files in 0700 directories.
- **Likelihood:** Low.
- **Impact:** Medium.
- **Priority: LOW.**
- **Residual:** On `/Volumes` and CloudStorage the permission checks are skipped, so those locations rely on the provider's access control (T-23 for shared folders).

### T-26. SOFA feed as an external input (NEW, 2.9.0)
- **Goal:** Skew the macOS-current, XProtect-current and Security Score figures by serving false release data.
- **Path:** `SOFAFeedService` fetches `https://sofafeed.macadmins.io/v2/<platform>` during collect, caches it under `jamf-cli-data/sofa/` and `SOFAScoreFeed` reads release dates and the XProtect version from it. A compromised feed host, or a modified cache file (A1), could report a release as newer, older or released in the future.
- **Existing mitigations:** TLS only (an ephemeral `URLSession`); there is no signature on the feed, so the connection is the only integrity check. Each feed is read up to `SOFAFeedService.maxFeedBytes` (8 MB, 2.12); a bigger answer is a failed fetch and the cached feed stays in use. Releases dated more than a day ahead are ignored, so a future date cannot skew the `os_current` or `xprotect_current` factors. The factors that depend on it have no data, not 0, when no feed is available. `jamf_cli.collect_skip: [sofa]` stops the fetch for a network that must not reach a third-party host; the last cached feed stays in use. This is the only unauthenticated third-party data feed the app reads. The app's other egress is `api.github.com` (update checks for the app and, on request, jamf-cli), a configured RFC 3161 time-stamp authority (T-28) and a configured Teams or Slack webhook.
- **Likelihood:** Low.
- **Impact:** Low (two score factors and the OS-currency sheets; no credentials involved).
- **Priority: LOW.**
- **Residual:** A feed that lies within the accepted range is believed. The cache is not manifest-stamped (T-2).

### T-27. Issue-triage workflow: prompt injection through issue text (NEW, 2.9.0)
- **Goal:** Make the triage model act on instructions hidden in an issue, or reach secrets in the runner.
- **Path:** `issue-triage.yml` runs `anthropics/claude-code-action` on newly opened issues and on the `claude` label. `allowed_non_write_users: "*"` is set on purpose, because the reporters it serves have no write access, so the issue title and body are fully attacker-controlled input to a model.
- **Existing mitigations:** The model has no tool that writes anywhere. Its allow-list is `Read`, `Grep` and `Glob`; no `Edit`, `Write`, `Bash`, git or `gh` of any kind. The issue's number, title and body come from the event and sit in the prompt between untrusted-text markers, so the model needs no tool to fetch them (the action scrubs tokens from subprocesses, so `gh` could not authenticate there anyway) ; a deny rule on a command prefix cannot be made to bind, since `--body-file=x`, `-Fx` and reordered flags pass it. It returns one comment as `structured_output` (`--json-schema`, a single `comment` string), and a second job, `post`, that runs no model and has no checkout, posts it: the banner line is added by the shell, the text is capped at 20,000 bytes, a comment matching a GitHub or Anthropic token pattern is refused, and a run with no comment fails visibly. The post job reads the output from `env:`, never from an inline `${{ }}` in the script. The model's job has `contents: read` and `issues: read` only, so the token in its environment cannot write; only `post` holds `issues: write`. Both use the auto-generated `GITHUB_TOKEN` (expires when the job ends, never a PAT), and the checkout does not persist credentials. The only other secret is the model OAuth token. `Read` is denied for `/proc` and `/tmp` (where the action's process environment, with both tokens, is readable) and for the runner's own work, runner and config folders. The prompt tells the model to treat issue text as data. Epics, bot-filed issues and non-`claude` label events are skipped; runs are serialised, capped at 25 turns and 20 minutes, and every action is pinned to a commit SHA.
- **Likelihood:** Medium that someone tries; Low that it works.
- **Impact:** Low (a wrong or misleading comment on one issue; no code, label or release access).
- **Priority: LOW.**
- **Residual:** No per-author rate limit (concurrency serialises runs but does not cap how many a person can open). The model can still be talked into a misleading comment, and `Read` stays open for the public checkout, so it can paste a readable file into that comment (Info: on a hosted runner those files are public). The Read denies assume the Ubuntu hosted-runner layout; a self-hosted runner needs its own paths. Anyone adding a tool to the allow-list, a write permission or another secret to this job widens the blast radius and needs review.

### T-28. Run manifest and RFC 3161 timestamp (NEW, 2.12)
- **Goal:** Pass off an altered report as genuine, or learn which reports a Mac makes.
- **Path:** Every generate run writes `<name>.manifest.json` (file names, sizes, SHA-256). A peer-writable folder can hold a replaced manifest or `.tsr`; with `output.timestamp_authority` set, each run POSTs the manifest's SHA-256, a nonce and fixed headers to that host.
- **Existing mitigations:** The manifest is staged hidden and installed atomically; hashing refuses links. A reply is saved only when granted, the imprint and nonce match and the CMS signature verifies; the request goes over https only, 15 s, redirects only to the same host, reply at most 1 MB. The address is pinned per Mac and unconfirmed at first sight, masked in config copies and shared logs. `verify` prints the signer fingerprint and takes `--signer-sha256` so a self-signed authority can be pinned; with no `.tsr` it says the match holds only if the manifest came from a trusted source.
- **Likelihood:** Low. **Impact:** Low (aggregate hash leaves the Mac; no device data). **Priority: LOW.**
- **What `verify` proves, in its own words (`RunManifest.swift`):** with no `.tsr`, "a match shows only that the files equal this manifest; it holds only if you trust where the manifest came from" (`untimestampedNote`); with a valid token, "the timestamp shows this manifest existed by the time above; it does not show who wrote the manifest or the files" (`sealScopeNote`); with an untrusted chain, it holds only if the signer fingerprint is the one the authority publishes and the manifest's source is trusted (`untrustedChainNote`). `--signer-sha256` with no `.tsr` fails.
- **Residual:** A manifest and its sidecars sit in the same folder as the reports, so an attacker who controls the folder can replace all of them; the timestamp proves existence at a time, not authorship. A public authority signs any hash for anyone.


### T-29. Workspace merge journal and `_merged` folder (NEW, 2.12)
- **Goal:** Steer a merge on a shared workspace into copying, replacing or moving files the operator did not intend.
- **Path:** `.merge-plan.json` and `.merge-journal.json` sit in the target's `automation/` folder, which a peer can write.
- **Existing mitigations:** A merge is this Mac's only when its own `Started` record in Application Support names the same plan hash; anything else reads as foreign and only Start over is offered. Every path a plan names must lie inside the workspaces root, copies never replace a file (an exclusive install), everything replaced goes to an archive, nothing is deleted, and the merge holds the tick lock and the shared-workspace claim on both workspaces. The source's pin file is removed last.
- **Likelihood:** Low. **Impact:** Medium. **Priority: LOW.**

### T-30. Jamf Pro backup on synced storage (NEW, 2.12)
- **Goal:** Read secrets that a configuration backup carries from a shared or synced folder.
- **Path:** `pro backup` writes LDAP, SMTP and API-client configuration and scripts that can hold secrets, and from jamf-cli 1.40 the action log with names; on a synced folder every Mac and the provider can read them.
- **Existing mitigations:** On shared storage the Jamf Pro part runs only when `backup.pro_on_synced_storage` was chosen and, on a shared workspace, confirmed per Mac; an unset key asks (three grace runs where `hasScheduledJamfProBackup` holds, that is, a backup schedule succeeded on this Mac and a backup folder it stamped with a Jamf Pro part is still there; then it skips). Files are written 0600 in 0700 folders. Protect backups follow the same rule through `protect.backup_on_synced_storage`. A planted backup folder is not trusted for pruning (only folders stamped by this Mac are removed).
- **Likelihood:** Low. **Impact:** Medium. **Priority: LOW–MEDIUM.**
- **Residual:** The operator's storage policy decides; a Mac that confirmed `true` backs up there.

### T-31. Data minimisation in snapshots and logs, including account names (NEW, 2.12; extended 2026-11-15)
- **Goal:** Keep sensitive fields out of snapshots, logs and shared bundles, which can sit in a synced folder (T-23).
- **Path:** A reader of the workspace folder (P1, a sync provider, a backup of the folder) reads personal data jamf-cli returned and no report needs.
- **Existing mitigations (what is removed before disk, by default):** the first five in `ReportEngine.saveCollectedPayload`, before `saveSnapshot`; a payload that cannot be reduced is not saved, the kind is recorded failed and a `[warn]` line names it. The Security Cloud reducer runs in its own collect step (`ReportEngine+SecurityCloud.swift`) before the save, and saves nothing when the reduction fails.
  - `computers` (`ReportEngine.reducingComputers`): `purchasing` cut to `poDate`; and, unless account names are kept, `mdmCapable.capableUsers`/`userManagementInfo`, the three `general.lastLoggedInUsername*` fields, `diskEncryption.fileVault2EnabledUserNames`, `remoteManagement.managementUsername`, and `userAndLocation` real name, phone, position and room (`computerAccountNameKeys`).
  - `mobile-devices-list` (`droppingLostModeText(removingAccountNames:)`): the four lost-mode text keys always; unless names are kept, `general.lastLoggedInUsernameSelfService`, the same contact fields under `userAndLocation` and `location`, `phoneNumber` wherever it is in the row, every `purchasing` key, and Shared iPad user lists (`mobileAccountNameKeys`).
  - `app-status` and `profile-status`: `username` in failing and pending device rows (`statusReportAccountNameKeys`), unless names are kept.
  - `device-enrollment-instances` (`keepingEnrollmentIdentity`): each row cut to `id`, `name`, `serverName`, `tokenExpirationDate`, unless names are kept.
  - `scripts` and `computer-extension-attributes` (`scriptBodyKinds`, always): the script text, `scriptContents`.
  - Jamf Security Cloud `security-risk` (`reducingSecurityRisk`, always): rows cut to seven scalar keys plus `hardwareSpec.osType`.
  - The device page cache: `reducingDeviceDetail` (T-15).
  - Logs and bundles: `AppLogger.event` logs dynamic text as `.private` (T-22); diagnostic bundles and shared logs mask the profile name, server host, tenant and scope IDs and every connection's IDs (T-7).
- **What deliberately stays:** `userAndLocation.username` and `email` in `computers` and `mobile-devices-list` (Offline Outreach reads them); the `username` column of `patch-device-failures` and `update-device-failures` (the patch and update failure reports show it; only `app-status` and `profile-status` are in `statusReportKinds`); device names and serials everywhere; EA values as Jamf returns them. Jamf School `school-users` (`SchoolFleetService.usersKind`): the 2.12 design names it for the same sweep; this refresh found no reducer for it (`rg` for `usersKind` and `"school-users"` shows only the collect command and readers), so it is treated as saved as jamf-cli returns it. So the default does not make snapshots free of personal data.
- **Jamf School free text, saved as returned:** `school-device-groups`, `school-user-groups`, `school-classes` and `school-profiles` keep the admin-typed `description` in the snapshot, though no report reads it (spec 2026-12-17, D8). None of it reaches the diagnostic bundle, which stages no snapshot contents. If a review finds personal data in those descriptions, one School keep-list reduces all four kinds beside `reducedProtectKinds`, never one kind alone.
- **The opt-in (`jamf_cli.keep_account_names`, 2.12):** absent or false removes the fields above; true keeps them as jamf-cli returned them. The value is resolved once at collect start through `SharedConfigPin.keepAccountNames`, so one run never mixes both. It is a pinned key (T-23): a change to false applies at once; a change to true, a `true` at first sight, or a `true` met when an existing pin learns the key waits for a Confirm on this Mac, so a peer cannot switch another Mac to writing names. Tests: `AccountNamesCollectTests` (an unconfirmed `true` on a shared workspace still removes names; a confirmed one keeps them).
- **Residual:** snapshots saved before 3.0 keep their script text (wiki 16, "Script text in older saved files"). Snapshots saved in their kind folders by earlier builds lose their account names after a collect on local storage (T-40) and, on shared storage, only when a person runs Config Doctor's Remove account names action (T-41); until then, and while one of the conditions in T-40 holds the removal back, they still hold the names. Both cover the folders a workspace merge keeps, except one whose names are kept. Neither reaches a file directly in the data folder, an archive outside the workspace, a data or archive folder set earlier (the app's default ones aside), or a copy in a sync provider's version history or a backup. Lost Mode text saved by earlier builds leaves mobile snapshots and saved mobile lookups in those same folders after a collect that finishes, whatever the keep setting and on shared storage too; a file stored only in the cloud is checked once it is on the Mac that collects, and while a workspace's collects fail its older files can keep the text. A Mac whose operator confirmed `true` writes names into a folder every peer reads. The fields that stay are personal data in their own right.
- **Likelihood:** Low. **Impact:** Low–Medium. **Priority: LOW.**


### T-32. System proxy handed to the background item (NEW, 2.12)
- **Goal:** Redirect jamf-cli traffic through an attacker proxy.
- **Path:** A `--tick` or `--scheduled-run` run passes the System Settings HTTPS proxy and bypass list to jamf-cli as `HTTPS_PROXY`/`NO_PROXY`; the GUI and CLI do not.
- **Existing mitigations:** Read once at start from the user's own System Settings (a change there already needs user-level control); a variable already in the environment wins; jamf-cli is otherwise started with a cleaned environment. TLS still protects the Jamf server.
- **Likelihood:** Low. **Impact:** Low. **Priority: LOW (accepted).**

### T-33. Update checks, tick spawn constraint and webhook redirects (NEW, 2.12)
- **Goal:** Make the app act on a forged release answer, run a swapped executable as the background item, or send a card to another host.
- **Existing mitigations:** The app update check reads only `api.github.com`, accepts HTTP 200 from that host, ignores drafts, pre-releases and any tag that is not plain `vX.Y[.Z]`, builds the release page from the version itself, and never downloads or installs. A release build adds a `SpawnConstraint` (team identifier and signing identifier) to the tick plist so launchd starts the executable only when its signature matches. A webhook request follows a redirect only to the same host, and a non-2xx answer is logged by status without the URL.
- **Likelihood:** Low. **Impact:** Low. **Priority: LOW.**

### T-34. Snapshot folder or file replaced by a link on shared storage (NEW, 2026-11-15)
- **Goal:** Make this Mac read a file outside the workspace as a snapshot, or write a snapshot or manifest through a link to somewhere else.
- **Path:** P1 (or A1) replaces `jamf-cli-data/<kind>/`, a snapshot inside it, `sofa/`, `state/` or a cache folder with a symbolic link, replaces a workspace's `config.yaml` with one, or adds a second hard link to a file elsewhere.
- **Existing mitigations:**
  - Fixed subfolders (`state`, `sofa`, `summaries`, `automation/logs`, the snapshot kind folders, the device-detail cache, `backups`, `_archive`) are resolved through `WorkspacePaths.confinedFolder`, which `lstat`s each component and refuses a link (`symlinkedSubfolder`).
  - Snapshot reads go through `BoundedFile.readSnapshotLogged`, which roots the read at the data folder: the path below it is opened with `O_NOFOLLOW_ANY` and the opened file's real path (`F_GETPATH`) must lie inside the root, so a kind folder swapped for a link after validation is refused. `SnapshotManifest.readManifest` reads `manifest.json` the same way. Every `BoundedFile` read refuses a FIFO or device and anything over its size limit, and a read that refuses links also refuses a file with a second hard link (`EMLINK`); the refusal is logged by name and reads as unreadable, not as empty.
  - `SnapshotManifest.record` throws `ELOOP` when the kind folder has become a link since `saveSnapshot` confined it, so a manifest is never written through one. Tests: `WorkspaceConfinementTests.testASymlinkedSnapshotKindFolderTakesNoWrites`, `BoundedReadsTests.testEveryKindFolderListingRefusesALinkedKindFolder`, `DeviceInventoryLinkTests`, `PlantedSnapshotTests`.
  - A workspace's `config.yaml` replaced by a link, or given a second hard link: `ConfigLoader.readData` is the read every loader of the file goes through (`readText`, `load`, `loadIfPresent`, the best-effort reads). It opens the name with `O_NOFOLLOW`, checks the opened descriptor for a regular file with one link, reads at most 4 MB, and refuses a link (a dangling one too), a second hard link, a folder and a FIFO (`LoadError.linked`, `.notRegularFile`), so the text read is the file at the name. The screens' own reader, `DeviceInventoryService.configMapping`, answers unreadable for the same files, and no caller asks to follow a link (`rg -n 'followSymlinks: *true|followingLink' app/Sources` finds one doc comment). A save refuses a `config.yaml` that is a link (`ConfigService.ConfigError.symlinkDestination`). A workspace folder that is itself a link is read through on purpose, so a moved or synced folder works; a save, a copy or a rewrite under shared storage refuses it (`ConfigService.rejectLinkedWorkspaceFolder`), as it does a workspaces folder reached through a link into shared storage (`rejectLinkedWorkspacesFolder`). Tests: `ConfigLinkRefusalTests`, `FleetScopeConfigTests.testALinkedConfigIsAnUnreadableScopeAsTheLoaderRefusesIt`, `LinkedWorkspaceFolderCallSiteTests`, `LinkedWorkspacesRootCallSiteTests`.
- **Readers still not rooted** (the ones named at the 2026-11-15 refresh, checked again for 3.0): `freshnessTimestamp(for:)` in `DevicePageView.swift` (the device-detail `.meta` sidecar), `ReportLibrary.deviceCount` and `SummaryJSONParser.newestDeviceCount` (a daily summary for a report row's device count and the sidebar badge), and two in `DiagnosticBundleService` (JSON files walked to seed the redactor, and summaries copied into a bundle; the copied file itself is checked for a link). The SOFA cache reads are rooted since 3.0. The unrooted reads use `followSymlinks: false`, so a link or second hard link at the file itself is refused; a parent folder replaced by a link after it was resolved is followed. Direct `BoundedFile.read` calls (for example the run-status reads in T-12) were not all audited at this refresh.
- **Likelihood:** Low. **Impact:** Low–Medium (wrong figures or a misleading device count; no write outside the workspace was found through these readers). **Priority: LOW.**
- **Residual:** the unrooted readers above; a link planted between `confinedFolder` and the read is followed by them.

### T-35. Jamf School per-device scan (NEW, 2.12)
- **Goal:** Use the scan to run many jamf-cli processes, write data the scan should not keep, or suppress the scan on another Mac.
- **Path:** `Engine/ReportEngine+SchoolDeviceScan.swift`: after a Jamf School collect (and its Protect and Security Cloud add-ons, `finalize()` and the shared-workspace claim release), `CollectRouter` runs one `school devices get <udid>` per device in the run's device list. It is a new fan-out of jamf-cli processes. The design places it inside the tick lock that wraps `CollectRouter.run` on every path; that was not traced for every caller at this refresh.
- **Existing mitigations:**
  - Bounds: four calls at a time (`deviceScanConcurrency`); each call has the 180 s per-call limit (`DeviceCallLimits`); the scan stops when more than 25% of the devices to scan have failed (`DeviceScanBuilders.exceedsFailureBudget`: `failed * 4 > total`), when the first 20 calls all fail (`schoolDeviceScanFirstCalls`), or on exit 3, 5, 6 or 8; no further calls are admitted after any stop or a cancelled run. It runs in passes: a pass normally stops starting devices once `jamf_cli.scan_budget_minutes` (30 by default) is used up, and later runs take the devices left. Some scans take the whole fleet without this budget; the call and failure limits above still apply to them, and so do a cancelled run and the stop of a scheduled or automatic run. A new scan starts at most once every 7 days per workspace (`schoolDeviceScanInterval`), only when the run's tiers include the scan tier, `school-devices` landed in this run, and `collect_skip` does not list `school-device-detail`; an unfinished one goes on whatever the run's tiers are.
  - Input: the device rows this run landed, not a re-read of the newest file (which on a shared folder could be a peer's). Devices in School's trash, rows with no UDID and UDIDs that fail `CLIBridge.isSafeDeviceIdentifier` are not called; a UDID listed twice is called once.
  - Output: each answer is reduced to an allow-listed row (`reduceSchoolDeviceDetail`: UDID, serial, battery level 0–100, enrolment type, total capacity ≥ 0; numbers through `wholeInt`, wrong types dropped per field) and saved through `saveSnapshot`.
  - It never throws out of the router, never emits `[partial]` and never changes the collect's result or exit code; a failure is a `[warn]` line and a recorded failure for its own kind.
  - Tests: `SchoolDeviceScanTests` (failure budget, first-20 rule, time budget, exit 3, allow-list, future stamp, force does not bypass the cadence, never changes the result).
- **The attempt stamp:** written in the workspace's `state/` folder when the scan starts, so a peer Mac sees it as not due. A stamp ahead of now (a peer's clock) reads as absent. A peer that writes a recent, not future, stamp suppresses the scan on every Mac sharing the workspace for up to 7 days, and nothing a person does in the app overrides it: `force` does not bypass the cadence (`testForceDoesNotBypassTheCadence`), and there is no Scan now control in 2.12. This is the same class as T-21 (a forged cadence state file), with no manual override; the only consequence is missing scan data (battery, capacity, enrolment type), not a changed collect.
- **Likelihood:** Low. **Impact:** Low. **Priority: LOW (accepted).**

### T-36. Peer-written numbers and strings in snapshots and summaries (NEW, 2.12)
- **Goal:** Crash a run or a screen, or put misleading text in a report, by writing values into a snapshot or daily summary that jamf-cli would never return.
- **Path:** P1 (or A1) writes NaN, infinity, `1e30`, negative counts or very long or control-character text into a snapshot or `summary_<date>.json`. Swift's `Int(_:)` traps on a non-finite or out-of-range `Double`, which ends the process.
- **Existing mitigations:**
  - `wholeInt` (`Engine/JSONCoercion.swift`) returns nil for NaN, infinity and anything outside `Int`'s range; `asInt` and the decoders use `Int(exactly:)`. `wholeInt` is used in `TrendStore`, `FleetReportEmitter`, `SchoolDeviceDetail`, `ManagementDetail`, the accessibility descriptors, `JamfCLIDecoder` and the School scan; commit 676e0c23 added it and changed `JamfCLIDecoder` and `ManagementDetail`. Tests include `ProtectSignaturesTests.testWholeIntRefusesNaNInfinityAndOutOfRange`, `FleetRollupTests.testCountFormattingNeverTrapsOnANonFiniteOrHugeValue` and `PatchComplianceDefinitionTests.testPatchSummaryDashboardSkipsAPlantedSnapshotWithHugeTotals`.
  - A daily summary read through `SummaryJSONParser.decode` is refused unless `DailySummary.numbersAreInRange`: every share and count finite and within ±1,000,000,000, mobile shares with met ≤ of, environment counts not negative and matched pairs consistent. The HTML history reader and the report library read summaries directly but convert with `Int(exactly:)`.
  - Text: the management-health breakdowns show at most five values (`ManagementHealth.cappedValues`), each through `ConfigSchema.displayText` (control and format characters removed, length capped), with a count of the distinct values. Reports escape at the sink (T-3, T-4).
- **Residual:** this refresh did not audit every `Int(…rounded())` site; several in `TrendsView` convert values that come from summaries, which are range-checked only when they were loaded through `SummaryJSONParser.decode` (not verified for every path). A value inside the accepted range is believed.
- **Likelihood:** Low. **Impact:** Low (a crashed run or screen, a wrong figure). **Priority: LOW.**

### T-37. Peer-written run records: attention items and the site-limited login record (NEW, 2.11/2.12)
- **Goal:** Hide or invent "Needs attention" items, or hide the warning that a report was collected by a site-limited login.
- **Path:** Attention items (2.11) are written into `automation/*_status.json` (`attention`, `attention_at`); the newest file by `attention_at` is the workspace's open set. The site-limited verdict (2.12) is `state/site-scope.json` (`SiteScopeRecord`), which report-time code reads rather than re-deriving it; the report surfaces that carry the note were not traced individually at this refresh. On a shared workspace a peer can write both.
- **Existing mitigations:** attention items decode leniently (an unknown code is skipped), a record stamped more than a day ahead of this Mac is shown, and the next commit writes the merged set with the real time into its own file and into that one, `count` is held to 1…`AttentionItem.maxCount`, and messages are cleaned when written and again when read (`AttentionItem.cleaned`: redacted for sharing, URLs removed, 160 characters; the app's own `AttentionItem.fixedMessages` are left as they are). On writing, `AttentionItem.sanitized` also withholds the whole text when a name to hide went unread. A commit stamps `max(now, newest + 1 ms)` (`AttentionLog.commit`) so a peer whose clock runs ahead cannot make this Mac's later record read as older. `site-scope.json` is read rooted (`SiteScopeRecord.load`, `inside:`); a missing, unreadable, oversized or linked file reads as unknown.
- **Residual:** a peer can still write an `attention` array with a newer `attention_at` that clears this Mac's open items until each check raises its own again, or a `site-scope.json` that says `whole` so the next report omits the site-limited note until this Mac's next collect rewrites it.
- **Likelihood:** Low. **Impact:** Low (an operator misses a warning; data is unchanged). **Priority: LOW (accepted).**

### T-38. On-device AI layer (NEW, 2.5.0; managed policy 2.11)
- **Goal:** Get fleet data or a run log off the Mac through the AI features, or put model-written text in a report.
- **What the code does:** the `ai:` block is off unless `ai.enabled` is true (`AIConfig.isEnabled`, absent reads as false). Every model call constructs `SystemLanguageModel.default`, Apple's on-device model; `rg` over `app/Sources` finds no Private Cloud Compute or external-model code. The insight cards are hidden where `ModelAvailability.platformSupported` is false (a system before macOS 27, or a build without Foundation Models) and in demo mode (`AIInsightCard.isOffered`).
 An organization can set the `AIPolicy` preference by configuration profile: `off` turns AI off whatever any workspace says (any unrecognised value also reads as `off`), `onDevice` allows only the on-device tier. Headless paths (tick, scheduled run, CLI) read no AI settings and never call the model.
- **Inputs:** the insight cards receive a `FleetInsightInput` of aggregates (counts, shares, check names), never a device, user or host name. The run-failure explainer's `RunFailureInput` can only be built through `build(…)`, which redacts the log excerpt (`LogRedactor` and `DiagnosticRedactor`) and truncates it; the excerpt goes to the on-device model only.
- **Output that leaves the Mac:** only with `ai.include_in_reports` also true (`writesReportSummary`), a GUI-generated report carries one model-written paragraph built from aggregates; it is HTML-escaped (`HtmlReport+Sections.swift`), and anyone the report is sent to reads it. Model output can be wrong.
- **Residual:** the explainer's excerpt gets the redaction of a shared log, seeded with the run's profile: its scope IDs, server, logins and workspace names (`RunFailureInput.redactedExcerpt`). That redaction finds known patterns and listed names only (T-7). The excerpt stays on the Mac.
 Not verified at this refresh: that every builder of `FleetInsightInput` omits names.
- **Likelihood:** Low. **Impact:** Low. **Priority: LOW.**

### T-39. Legacy launchd cleanup removes or moves files outside the workspace (NEW, 3.0)
- **Goal:** Make the cleanup remove, move or unload something that is not 2.0 to 2.12 residue: an operator's own plist or log folder, a file a link points to, or a job the operator runs on purpose.
- **Path:** R5 (`retireAfterSuccess`) runs after a schedule's run succeeds, under the tick's lock, never on a Run now and only while the background item is on: it retires the pre-2.8 `~/Library/LaunchAgents/<label>.plist` of that schedule (archives the plist, then removes it once the job is unloaded). The per-Mac sweep (R6, R10) runs after the tick's due schedules, never on a Run now, and at GUI launch on a detached task; the CLI runs none. R6 (`trashLaunchdLogs`) moves `~/Library/Logs/JamfReports/<label>/` folders to the Trash. R10 (`moveArchivedPlists`) redacts the plists earlier builds archived in `<root>/_archived-launchagents`, and on a local root moves them into Application Support. A1 (or P1 on a shared root) puts a link, a folder of other files, a plist that runs another program, or a swap between the check and the move where a step looks.
- **Existing mitigations (read in `LegacyResidueCleanup.swift`; the architecture notes are `app-architecture.md`, "Legacy residue (2.13, W9)"):**
  - R5 retires a plist only when the schedule is enabled, the label is not the ticker's, and `ProgramArguments[0]` with links resolved is the running app's own executable. Anything else (a Python-era plist, one that runs another program, a disabled schedule) stays and is named in Config Doctor. The plist is archived (0700 folder, 0600 file) before anything else, and removed only when `bootout` answered 0 or `launchctl print` said the job is not loaded and the file at the name is still the one read (device and inode); otherwise it stays, with the cause logged once a day.
  - R6 opens `~/Library/Logs/JamfReports` with `O_DIRECTORY|O_NOFOLLOW` and lists through that descriptor (500 entries). A candidate is a real folder whose name passes `LaunchAgentWriter.isValidLabel`, holds only `stdout.log`, `stderr.log`, `.DS_Store` or `status.json`, has no plist at `<agentsDir>/<label>.plist`, is named by no remaining plist's output paths, and whose job both launchd domains report as not loaded. It is moved with `trashItem`, not deleted, only while the entry at its name is still the folder judged. At most 20 `launchctl` calls and one pass a day; no answer ends the step. `diagnostics/`, `crash_*.log` and `legacy-cleanup.log` are never candidates.
  - R10 opens the archive folder without following a link, redacts each plist through a staged `openat` and `renameat`, and removes the source only when a copy with the same bytes exists in Application Support. A shared root is redacted and kept, once a day.
  - `legacy-cleanup.log` holds one line per step that changed something: counts, and for a retire the label and whether it carried `--notify`, never contents, paths or a webhook; the diagnostic bundle stages it redacted. A test process lists no workspace root unless one is injected.
  - Tests: `LegacyResidueCleanupTests` (`testAPlistThatRunsAnotherProgramIsNeverRetired`, `testAFolderSwappedForALinkAfterListingIsNotFollowed`, `testAFolderSwappedAfterItWasJudgedIsNotMoved`, `testAFolderWithOtherFilesIsKeptAndTheyAreNotTouched`, `testLaunchctlCallsAreCappedPerSweep`, `testASharedRootIsRedactedInPlaceAndNothingMoves`).
- **Residual:** A1 who can write `~/Library/LaunchAgents` already has user-level persistence; the cleanup only lets A1 cause a log folder A1 made (log files only, a valid label) to go to the Trash, or a plist that runs the app itself to be retired. R6's Trash move leaves a copy only until the Trash is emptied. The GUI launch and the tick can race; a folder another sweep already moved counts as done. The `launchctl` answers are exercised through injected stubs; a live answer was not checked at this refresh.
- **Likelihood:** Low. **Impact:** Low. **Priority: LOW.**

### T-40. In-place rewrite of snapshots, backups and run logs on possibly shared storage (NEW, 3.0)
- **Goal:** Make a collect's trailing passes destroy or corrupt saved history, write through a link outside the workspace, or run on storage whose owner did not agree to a rewrite.
- **Path:** After a collect that did not stop with an error, only while the run holds the tick lock and no peer holds a live shared-workspace claim: `catchUpLostModeText`, under the collect's own claim on a shared workspace, removes the four Lost Mode text keys from mobile snapshots and saved mobile lookups, on shared storage too; `scrubCredentials` (R8, R9) redacts `config.yaml.bak-*` copies and `automation/logs/*.log` for every product, on shared storage too; `reduceAccountNames` in `.automatic` mode (R1, R15) applies the T-31 reducers of six kinds to the snapshots in the folders named for those kinds (older folder names included), to the same folders in the retention archive and to both device-page cache folders, on storage `AccountNameReduceGate` calls local. All three also take the folders under `_merged` that `SavedCopyFolders` calls ready. At its start a Jamf Pro collect also runs `rewriteLostModeTextOnce` over the mobile snapshots dated since that pass last completed; it goes through the same walk, but downloads an evicted file and does not keep the modification date. P1 or a sync provider replaces a folder or file with a link or a hard link, appends to a file mid-rewrite, plants a `credential-scrub.<host>.done` marker, an `account-names.checked` list or a result record, or sets `jamf_cli.keep_account_names`.
- **Existing mitigations (read):**
  - Every rewrite goes through `SnapshotRewriteWalk` (read in `Engine/SnapshotRewriteWalk.swift`): the folder is opened without following a link and checked by device and inode, the file is read with no link followed and bounded, the reduced bytes are staged with `openat` and swapped in with `renameatx_np(RENAME_SWAP)`, and the entry swapped out must still be the file read (device, inode, size, date) or it is swapped back. A snapshot's manifest entry that verifies against the original is restamped with the reduced bytes' hash before the write and put back if the write fails; an entry that does not verify is left as it is, so the rewrite does not hide an earlier change (the manifest is unkeyed, T-2, so a writer can still restamp). A link, a hard link, a non-regular file, an oversize file and an evicted cloud placeholder are skipped and counted. A rewritten snapshot is 0600 and keeps its modification date; a scrubbed backup or log keeps its mode and date too. `mayWrite` is asked before each write, so a lost lock or claim stops the pass.
  - The account-name pass writes nothing unless `jamf_cli.keep_account_names` is absent or false as typed, config.yaml decodes, and no other workspace that keeps snapshots in the same folders (data or archive, configured or default) has a keep value other than absent or false. A line the reader skips, the key under `jamf_cli` written with hyphens or capitals (also beside the correct key), or the key only outside `jamf_cli`, counts as such a value, in this workspace and in another. Another workspace also stops it when its config.yaml cannot be read or gives no usable data folder, and, with such a keep value, when its config.yaml does not decode or its `retention.archive_dir` is not read as typed; so does a workspaces folder that cannot be listed. `.automatic` also needs `AccountNameReduceGate.storage == .local`: no `shared_workspace.enabled`, no `SharedConfigPin` on this Mac, no provider, File Provider domain, sync marker, unknown volume or dangling link on any folder it would write, and none on home itself. A peer's `shared_workspace.enabled: false` is ignored.
  - The snapshot and settings folders of a merged folder (`SavedCopyFolders.find`) are reached through `WorkspacePaths.confinedFolder` below the workspaces folder. All of them wait while another Mac holds a live claim on a workspace there or a merge record cannot be used; one waits while an unfinished merge names it, or while it is a link or cannot be listed. Account names stay in one whose own settings keep them, give a value that is no boolean (a skipped line counts as one), cannot be read, or disagree (with no config.yaml of its own, the workspace of that name and the newest other merged folder of it decide, and the names stay when there is neither), in one where a workspace that keeps names, or may, keeps snapshots, and in all of them while the config.yaml of a workspace in use cannot be read or does not decode. The Lost Mode and credential passes do not ask the keep setting.
  - The `config.yaml` of a workspace in use is not changed. In a merged folder the credential pass rewrites `config.yaml` and its `config.yaml.recovered-<number>` copy too, unless a workspace's folder is a link to the folder they are in; the account-name pass of another workspace leaves the snapshots in such a linked folder alone. `config.yaml.broken-*` files and copies under other names, apart from the dated backups, are left as they are. A file is rewritten only when its bytes change, so a rerun writes nothing. Logs a recorder holds open, logs modified within the heartbeat limit and logs a remaining plist names are left for a later pass. Staging leftovers older than a day are removed.
  - The account-name pass has a budget (`jamf_cli.scan_budget_minutes`, counted from the start of the Lost Mode pass), and the Lost Mode pass half of it, five minutes at most on a shared workspace. Neither opens a split day or writes a stopped-early marker; each logs one line of counts, `[info]` or `[warn]`, never `[partial]`.
  - Tests: `AccountNameReduceTests`, `AccountNameReduceGateTests`, `SnapshotRewriteWalkTests` (`testAFileChangedRightBeforeTheSwapIsPutBack`, `testLinkIsSkippedPermanentlyAndItsTargetIsUntouched`, `testNoWriteOnceTheCallerMayNoLongerWrite`), `CredentialScrubTests` (`testALinkIsNeverFollowed`, `testNoWriteOnceTheLockIsNoLongerHeld`, `testByDefaultNothingIsWrittenWithoutAHold`), `AccountNameReduceArchiveTests`, `LostModeRewriteTests`.
- **Residual:** The removal cannot be undone and keeps no copy; a copy in a sync provider's version history, Time Machine or another backup is not reached. The Lost Mode and credential passes run on shared storage, so a provider propagates their rewrites to peers. A change to a file that was already checked can go unnoticed. An archive folder that was set earlier, or one refused now, is not recognised as a workspace's own. A peer on an older build writes names again, and the next pass removes them. The day marker, the checked lists and the result record are peer-writable gates: a forged one can keep a pass from running or checking a file (names or secrets stay), and cannot make it rewrite more; Config Doctor reports the pass's state (T-41 for how it trusts the record). The stale-history backfill (`backfillStaleHistoryOnce`) that runs in the same trailing slot was not read for this refresh.
- **Likelihood:** Low. **Impact:** Medium (a rewrite that goes wrong damages saved history; the intended effect cannot be reversed). **Priority: LOW–MEDIUM.**

### T-41. Operator-started account-name removal on a shared workspace (NEW, 3.0)
- **Goal:** Make one Mac rewrite a shared workspace's snapshots while peers collect or merge, or make Config Doctor report a pass complete that was not.
- **Path:** A person confirms Config Doctor's Remove account names action (`ReportEngine.reduceAccountNamesForOperator`), the one route to the pass on shared storage. P1 plants or holds a claim, writes a result record that says complete, or changes `keep_account_names` while the pass runs.
- **Existing mitigations (read):**
  - The confirmation says the removal cannot be undone, that Jamf does not keep the earlier values, and that copies in a sync provider's history or a backup are not reached. When merged folders that do not keep names are ready, it says that they change too; of the merged folders the run changes only those, and one that becomes ready later is counted as waiting.
  - The pass takes the tick lock under `HoldPurpose.reduce` (refused like a collect while a collect, report or tick holds it, and a collect is refused while the reduce runs), checks `accountNameReduceRefusal` before it takes any claim, then takes the shared-workspace claim (`reduceClaimOperation`, the merge's TTL) and is refused while another Mac holds a live one. `ClaimHold` renews the claim; a renewal that finds it no longer this Mac's stops the pass and writes nothing further. An expired peer claim is taken over.
  - The same refusals as the automatic pass apply (a kept or non-boolean `keep_account_names`, another workspace that keeps snapshots in the same folders with a keep value other than absent or false, other workspaces that cannot all be checked, a config.yaml that does not decode); the storage gate is the only one `.operator` skips, because a person chose it. There is no budget; Stop ends it before the next file.
  - This Mac's own record lives in Application Support (`account-names-<workspace>.json`), since a peer can plant one in the workspace. A shared record counts as complete only when this Mac's own record is complete, started in the same second and was written by the current version of the pass or a later one (`trustedAccountNameRecord`, `accountNameReducerVersion`).
  - Tests: `AccountNameReduceOperatorTests` (`testA10APeerLiveClaimChangesNothing`, `testARenewalThatFindsAPeerStopsThePassAndWritesNothing`, `testARefusedPassTakesNoClaim`, `testOnlyThisMacsOwnRecordMakesASharedPassComplete`, `testACollectIsRefusedWhileTheReduceRuns`).
- **Residual:** A claim is a file on the shared storage. Claims are advisory files: a peer that does not check them, such as an older build, is not stopped from writing during the pass. A peer can hold a forged live claim and so keep the pass from starting (a refusal, with the peer named). The rewrite is irreversible and reaches every Mac that reads the folder. The action needs a person; nothing starts it unattended.
- **Likelihood:** Low. **Impact:** Medium. **Priority: LOW.**

### T-42. Present window: data on a shared screen or off the Mac (NEW, 3.0)
- **Goal:** Show device-, user-, host-, tenant- or credential-level data, or the rest of the app, on a projector, a video call or a recording while presenting; or have Present save data the person did not choose to save.
- **Path:** The operator opens View › Present for a meeting. A summary field that names a Mac, host or credential reaches a tile or chart; another window, a sheet or a workspace switch appears on the shared screen; a figure added later carries a name; the saved image or copied description is shared on.
- **Existing mitigations (read):**
  - Present reads one `PresentSnapshot` (`PresentController.load`, off the main actor) and never `OverviewLiveData`, which holds device rows. Its fields are aggregates; each summary passes through `DailySummary.forPresenting()`, which clears `collectedByHost`, `provenance` and `staleSource` and renames `serverCredentialExpiries` keys to `credential-1…n`. Its trend store is private and holds the fixed token `present`, never the profile name. A figure is not in Present until someone adds it. `DailySummaryPresentingTests` classifies every stored summary field; `PresentSnapshotTests.testNoSerialDeviceNameUserHostTenantOrTokenReachesTheSnapshot` and `testNoChangeRowOfAnySnapshotNavigates` cover the snapshot and its rows.
  - Tiles are inert, no row links to a device list, and trend lines are never drawn. Sections that show devices, generated text, security agents or this Mac's folders and connection are left out and listed under Not shown here.
  - Opening Present puts a cover (`PresentCoverView`) over every main window, the launch screens included, and minimizes them as a convenience; the cover stays when the Present window closes until Stop presenting. The tab, workspace, refresh, find and demo-mode menu items are disabled, and a workspace or demo-mode change ends the session. The window is never restored and not in the Window menu. Tests: `PresentControllerTests`, `PresentCoverContainerTests`.
  - Present writes nothing to disk. The one write is a PNG the person saves through the save panel (Save image for slide, named by chart and date); Copy description puts an English text description of a chart on the clipboard.
- **Residual:** The cover is a placeholder in the app's own windows, not a screen lock, and the Acknowledgements window is outside it (it shows licence text only). Present does not stop screen capture of the figures it shows, and a count can be sensitive (the operator chooses to show it). A saved PNG and the clipboard leave the app's control. The allow-list holds only while each new figure is reviewed against it. The window and its cover were not run at this refresh.
- **Likelihood:** Low. **Impact:** Low–Medium. **Priority: LOW.**

### T-43. The app acts on app bundles after the rename (NEW, 3.0)
- **Goal:** Have the app move an app to the Trash, or register the background item from a place, that the person did not mean.
- **Path:** `Services/RenameUpgrade.swift` does three things. The Automation screens offer Move to Trash for another copy of the app. The app unregisters and registers the background item again, after that move and at a launch after the rename. That launch also removes the link the package left at `/Applications/JamfReports.app`. A1 puts a bundle with this app's identifier where LaunchServices lists it, swaps the copy between the check and the click, or puts something else at the old name.
- **Existing mitigations (read):**
  - A copy is named and offered only when it is a real bundle, not a link, with this app's bundle identifier, and passes a strict signature check against the running app's Team ID (`isOurCopy`, `CodeSignVerifier.verify`). A build with no Team ID offers nothing. The running app, `/Applications/Junco.app`, a copy on a mounted volume and one in the Trash are never offered, and only an app running from `/Applications` or the user's Applications folder looks. Outside those two folders a copy is named only when root or this account owns it: any account can leave one in a shared folder, and it would sit in this account's warnings.
  - A copy is offered and moved only when every folder on the way to it is a real folder, root's or this account's, where no other standard account can replace what is in it (`isReachedThroughOurFolders`); the click checks that again.
  - Nothing moves without the person's click. The check runs again at the click, on what is at the path then, and what fails it is left. It does not compare that with the copy first offered, so another build that passes the same check is moved in its place. The move is `NSWorkspace.recycle` with the account's own rights and no elevation, so a copy the account cannot move, such as one a package installed, stays. A moved copy can be taken back out of the Trash.
  - The rename step's registration takes the tick lock, so its `unregister()` does not kill a run under way; while a run holds the lock it moves at a later launch. It gives the lock back after 20 seconds (`LoginItemsCall.limit`) even if the Login Items call has not answered, and goes on with no hold when the lock file cannot be written. Neither case is protected. Move to Trash does nothing while a run holds the lock, and keeps it over its signature check, which is waited on for the Login Items limit, and over the move, which has no limit. The registration after the move is waited on for 20 seconds, so a call still pending then has no lock, and a lock file that cannot be written leaves the move with no hold. That step registers nothing from a process started through the old name, and nothing registers over an item that waits for approval.
  - At launch the old name is removed only when it is a link that resolves to the running app, with `unlink`, which removes the link and not what it points to. It stays while another account may use the app, while the command link at `/usr/local/bin/jamf-reports` reads through it, and while a `.plist` in this account's `~/Library/LaunchAgents` names it or cannot be read; the link's text is read again just before the removal.
  - Tests: `RenameUpgradeTests` (`testOnlyAnotherCopySignedAsThisOneIsReported`, `testTheCopyThePackageInstallsIsNeverOfferedForRemoval`, `testALinkOrAnotherIdentifierIsNeverOurCopy`, `testOnlyTheCheckedCopyIsRemovedAndOneAlreadyGoneStillCounts`, `testOnlyACopyThisAccountCanWriteCanBeTrashed`, `testARunUnderWayKeepsTheOtherCopy`, `testARunUnderWayKeepsTheBackgroundItem`, `testTheLinkStaysWhileAnotherAccountHasUsedTheApp`, `testTheLinkStaysWhileAnOldScheduleFileStartsTheAppByIt`, `testTheLinkStaysWhileAScheduleFileCannotBeRead`, `testTheLinkStaysWhileTheCommandLinkReadsThroughIt`).
- **Residual:** Any genuine signed build of this app, an older one included, passes the check and can be offered. The checks run before the move and are not held over it. A signature check that has not answered within the Login Items limit leaves the copy, and the banner says so. A registration that fails after the move is shown with a Retry; one that fails at launch is logged. A relative or two-hop command link that ends at the old name, and a job outside this account's `LaunchAgents`, are not seen: they stop when the link goes.
- **Likelihood:** Low. **Impact:** Medium. **Priority: LOW (PROPOSED, for the maintainer's 3.0 beta threat-model review).**

---

## 7. Priority Summary (current state)

All runtime threats, highest priority first. None is marked closed: T-13, which earlier refreshes marked closed, is an integrity check rather than a signature and is listed as partially mitigated.

| Threat | Priority | Notes |
|---|---|---|
| T-9 Supply-chain (SwiftPM deps / scripts) | LOW–MEDIUM | Two pinned deps (ZIPFoundation, swift-argument-parser via `Package.resolved`); Dependabot cooldown; CODEOWNERS present, required review not verified — see §9 |
| T-3 HTML XSS in shared report | LOW–MEDIUM | Centralized `escapeHTML`; Swift sink tests still recommended; the report's CSP blocks outbound requests but allows inline script (a hash or nonce would close that) |
| T-4 XLSX formula injection | LOW–MEDIUM | `StaleDeviceService.formulaGuarded` + Patch CSV escaper; whole plain negative numbers pass unprefixed (2.12) |
| T-8 Exit-code silent fallback | LOW–MEDIUM | Stale banner + PARTIAL pill; the pill's own inputs are T-12 |
| T-2 Tampered cached JSON | LOW–MEDIUM | Swift verify + writer (2.6, with `require_manifest`, off by default) + AuditView surfacing; unkeyed manifest; most snapshots of a Jamf Pro collect, the newest file of each kind only; not stamped, among others: summaries, SOFA and patch-release-dates |
| T-12 Run status from peer-writable files | LOW (residual) | The per-run summary read is gone (#425); the log tail and status JSON stay peer-writable with no integrity check |
| T-13 Report integrity checks | LOW–MEDIUM (partial) | `.sha256` sidecar, `.manifest.txt`, HTML `report-sha256` meta, run-log hash line; detects damage, not a deliberate edit |
| T-23 Shared-workspace peer trust | LOW–MEDIUM | Local-or-team-only layout, output deny-list; per-Mac pin and Confirm (`SharedConfigPin`, 25 keys) |
| T-30 Jamf Pro backup on synced storage | LOW–MEDIUM | Per-workspace choice, per-Mac Confirm, 0600/0700 |
| T-1 Secret exfil via shim/upstream | LOW | Every launch site gated by `CLIBridge.codesignGate`: designated requirement + fingerprint with ctime |
| T-5 Symlink/traversal | LOW | Trailing-`/` enforced; report, run-log, backup and `config.yaml` paths checked against the allow-list |
| T-6 Background item / schedule store takeover | LOW | Signed-bundle `SMAppService` item; `schedules.json` 0600; T-6b closed |
| T-7 Secret + PII leakage via logs/bundle | LOW | `LogRedactor` at log write and at display/export; `DiagnosticBundleService`/`DiagnosticRedactor` |
| T-10 YAML parser abuse | LOW | Minimal hand-rolled `YAMLCodec` (no tags/anchors/constructors) |
| T-14 Codesign TOCTOU and check bypasses | LOW (ACCEPTED) | No `fexecve`; pid-based post-launch check bypassable; no revocation checking |
| T-15 Device page cache | LOW | `.meta` sidecar defeats `touch -t`; cache reduced before it is written (2.12); content-editing attacker residual |
| T-21 State-file forged to suppress a fetch | LOW (accepted) | `state/manifest.json` is unkeyed: detects corruption, not a writer |
| T-11 Manifest absence silent pass | LOW (surfaced, PR-10) | `require_manifest` gate + AuditView line or card; writer since 2.6 |
| T-22 Unified log and logging profile | LOW (accepted) | The app writes no logging settings; `.private` by default; bundled profile has no private data |
| T-24 Dashboard frame | LOW (accepted) | Sandbox without same-origin, CSP; self-navigation not preventable |
| T-25 Custom workspace root | LOW | Owner, mode and ACL checked except under `/Volumes` and CloudStorage |
| T-26 SOFA feed | LOW | TLS only; future dates ignored; `collect_skip: [sofa]` |
| T-27 Issue-triage workflow | LOW | Model job holds a read-only token and has no write tool (a model-free job posts the comment), SHA-pinned actions |
| T-28 Run manifest and timestamp | LOW | Atomic manifest, verified reply, https/same-host only, pinned per Mac; proves time, not authorship |
| T-29 Merge journal | LOW | `Started` record per Mac, confined paths, exclusive copies, nothing deleted |
| T-31 Snapshot and log minimisation, account names | LOW | Reducers before disk; `keep_account_names` pinned; username, email and failure-report usernames stay; account names in old snapshots removed by the T-40 and T-41 passes, except where T-31 says they stay; `school-users` not reduced |
| T-32 Proxy handed to tick | LOW (accepted) | User's own System Settings, environment wins |
| T-33 Update check, spawn constraint, webhook redirect | LOW | Stable-tag-only, `SpawnConstraint`, same-host redirects |
| T-34 Linked snapshot folders | LOW | Rooted snapshot and manifest reads; `record` refuses a linked kind folder; some readers still unrooted |
| T-35 School device scan | LOW (accepted) | Bounded fan-out, allow-listed rows, never changes the result; a peer's recent stamp suppresses it for up to 7 days |
| T-36 Peer-written numbers and strings | LOW | `wholeInt`, `numbersAreInRange`, capped values through `displayText`; not every conversion audited |
| T-37 Attention items, site-limited record | LOW (accepted) | Bounded, sanitized; a peer can clear items or hide the site-limited note until the next run |
| T-38 On-device AI layer | LOW | Off by default, on-device only, `AIPolicy`, aggregates only; report paragraph only with `include_in_reports` |
| T-39 Legacy launchd cleanup | LOW | Links never followed, entries re-checked by device and inode, plist archived before removal, folders go to the Trash, `launchctl` calls capped; live `launchctl` answers not checked |
| T-40 In-place rewrite of snapshots, backups and logs | LOW–MEDIUM | `SnapshotRewriteWalk` swap-and-verify, lock and claim gates, automatic account-name removal on local storage only, Lost Mode and credential passes on shared storage too, merged folders covered; irreversible, no copy, provider history not reached |
| T-41 Operator account-name removal | LOW | Tick lock, shared claim with renewal, own record in Application Support, a person confirms; peers that ignore claims are not stopped |
| T-42 Present window | LOW | Aggregate-only snapshot, `forPresenting()`, covers over every main window, nothing written but a PNG the person saves; cover is not a screen lock |
| T-43 App actions on app bundles | LOW (PROPOSED) | Same identifier and signature, checked again at the click; a person's click, the Trash, no elevation; tick lock around registration |

---

## 8. Assumptions and Open Questions

Confirmed with user (2026-05-12, refreshed 2026-05-17, re-confirmed 2026-05-20):
- **One trusted user per Mac.** No co-resident accounts; cross-user threats on one Mac are deprioritized.
- Generated report distribution is **unknown / varies** — output-side injection threats (T-3, T-4) kept at LOW–MEDIUM.
- **Public release shipped** as v2.0.0 (2026-05-20). Distribution is a notarized DMG **and** a PKG installer (PKG confirmed in scope — see T-17). The §11 annex applies to the shipped artifacts; T-16 / T-17 are live concerns, not hypothetical.
- The Developer ID signing certificate is an **individual** Apple Developer enrollment, not an organization. Recipient-Mac background-activity / Login Items prompts therefore show the individual developer's name. T-16 blast radius is one individual certificate on a single signing host.

Code findings recorded at the 2026-11-15 refresh (not user confirmations):
- Since 2.7.0 a workspace can be shared by several Macs on purpose. §4a models that layout explicitly (P1: a peer can write any file in the workspace folder); the shared folder's audience is the operator's decision (T-23).
- The repository has no Homebrew cask, tap or `brew` install path for the app; only jamf-cli is installed through Homebrew (T-19).

Material assumptions still in effect:
- `JamfCLIIdentity.expectedTeamID` and `JamfCLIInstaller.expectedJamfTeamID` (`"483DWKW443"`) are the legitimate jamf-cli publisher. If false, T-1 jumps to HIGH.
- `Package.resolved` SwiftPM dependency pins are reviewed in PR and not auto-bumped without review. If false, T-9 jumps to HIGH.
- `automation/logs/` is treated as same-trust as the workspace. Verified by `WorkspacePermissionHardener` sweep; not by a permission-regression test. On a shared workspace it is peer-writable (T-12, T-37).
- The app never downloads or installs its own updates; it only reports a newer release (`AppUpdateCheck`) and can update `jamf-cli`. If a self-update path is added, re-rank T-9 / T-16 / T-18.
- Reports may be opened by recipients on Windows / non-macOS — relevant for T-4 (Excel-only formula evaluation).
- The PKG's only script is the `preinstall` modelled in T-17, and it stays within TB-10. If another script is added, or this one touches anything beyond the app's own files at fixed paths, re-rate T-17.

Open questions (not verified at this refresh):
- Whether branch protection on `main` requires CODEOWNERS review for the paths in §9 item 2 (a GitHub setting, not visible in the repository).
- Whether every path that builds a `FleetInsightInput` omits device, user and host names (T-38).
- Whether every caller of the School device scan holds the tick lock (T-35).
- How far the 2026-12-13 refresh went: T-39..T-42 were written from the code at c81d59bf and the architecture notes (`app-architecture.md`, "Legacy residue (2.13, W9)"); their cited tests were checked to exist, not run. T-6, T-15 and T-31 were corrected where 3.0 changed them (the retire path, the device page, the pass that rewrites old snapshots). TB-5 and the §1 scope line were corrected. Every other entry carries over from the 2026-11-15 refresh below and was not re-read.
- How far the 2026-11-15 refresh went: T-1, T-5, T-8, T-12, T-13, T-15, T-17..T-19, T-22, T-23, T-28, T-31 and T-34..T-38 were checked against the code they describe. T-24, T-27, T-29, T-30 and T-32 had their key constants or symbols spot-checked (frame size limit, workflow tool list and turn limit, merge `Started` record, backup grace runs, proxy variables). For T-2..T-4, T-6, T-7, T-9..T-11, T-14, T-16, T-20, T-21, T-25 and T-26 only the names they cite were confirmed to exist in the code; their wording was not re-read against the code.

---

## 9. Highest-Value Next Actions (current state)

1. **Run-status read (T-12): done in #425.** The per-run summary read is removed from `RunHistoryService` and `LaunchAgentService`. The schedule list now shows the status Run History gives the run.
2. **Harden the supply-chain trust boundary for a public repo (T-9).** A public repo accepts outside PRs. Require CODEOWNERS review on `main` for any change to `Package.swift`, `Package.resolved`, the `app/scripts/` release tooling, `.github/workflows/`, and the jamf-cli Team ID constants.
3. **Finish the manifest producers (T-2).** `SnapshotManifest.record` stamps most snapshots of a Jamf Pro collect when `require_manifest` is on, and none from Jamf School, Jamf Protect or Jamf Security Cloud. The `summaries/` directory, the SOFA cache and `patch-release-dates` have no producer either.
4. **Close the data-minimisation gaps (T-31).** Reduce `school-users` as the 2.12 design names. The rewrite of snapshots saved before 2.12 is in 3.0 (T-40, T-41).
5. **Root the remaining readers (T-34)** listed in T-34, and audit the remaining `Int(…rounded())` sites (T-36).
6. **Act on the release-pipeline threats (§11).** T-16 (signing-key compromise) and T-18 (downgrade). Keep the Developer ID certificate off CI, store it in a hardware token if possible, and publish a "verify build" doc carrying each release artifact's SHA-256 and the signing certificate fingerprint.
7. **Add Swift malicious-payload tests over the XLSX/CSV/HTML sinks (T-3 / T-4).** The report's CSP blocks outbound requests; a hash or nonce for its own script would also block injected inline script.

The diagnostic-bundle PII redaction gaps surfaced during release prep are
already closed (see T-7).

---

## 10. Quality Check

- [x] All discovered entry points covered (§5 maps each to ≥1 threat).
- [x] Each trust boundary appears in at least one threat.
- [x] Runtime vs build/CI separated (T-9 is the build-time threat; T-16..T-19 are release-pipeline threats).
- [x] User clarifications recorded (§8).
- [x] Assumptions explicit (§8), with open questions listed as not verified.
- [x] Current-state vs release-channel annex separated (§6 vs §11 per user request).
- [x] Both DMG and PKG installer scenarios covered in §11 per user request.
- [x] PR-1..PR-9 mitigations reflected in T-1..T-10 existing mitigations.
- [x] PR-16..PR-26 reflected: tiered-collection surface (T-21, `state/` store), xlsx-corruption fix + Patch CSV export (T-4).
- [x] PR-10/PR-11/PR-12 reflected; T-13 re-rated on 2026-11-15 from closed to partially mitigated.
- [x] **Single-engine refresh (2026-06-18):** standalone Python CLI removed; Python-only threat surface dropped. The snapshot-manifest writer gap this opened was closed in 2.6 for most Jamf Pro snapshots; the `summaries/` directory still has no producer (§9 item 3).
- [x] **2.9.0 refresh (2026-10-10):** background item (`SMAppService`), jamf-cli gate, shared workspaces, dashboard frame, custom root, SOFA and issue triage (T-23..T-27).
- [x] **2.12 review pass (2026-11-12):** T-28..T-33 added.
- [x] **2.12 code refresh (2026-11-15, `dev/2-12-0` at 531bafb8):** one attacker model for local and shared workspaces (§4a, P1); every backticked class, member or function name in the document matched by `rg` in `app/` or `.github/` (a name check, not a behaviour check; Apple API names excepted); T-5, T-12, T-13, T-15, T-22, T-23, T-31 and the Homebrew and update-check statements (§4b, §5, T-16..T-19) corrected to the code; T-34..T-38 added. Depth of review per threat is listed in §8.
- [x] **2026-12-24 (`development` at cf6f2bfe):** T-43 added from the code for what the app does to app bundles; its rating and T-17's are proposed, not confirmed.
- [x] **3.0 beta refresh (2026-12-13, `development` at c81d59bf):** T-39..T-42, TB-12 and TB-13 added from the code; T-15 renamed to the device page cache; T-31's residual, TB-5, T-6, §1, §5 and §9 corrected. Every backticked identifier added in this refresh was found by `rg` in `app/` (a name check); `LegacyResidueCleanup`, `SnapshotRewriteWalk`, `ReportEngine+AccountNameReduce`, `+AccountNameReduceOperator`, `+CredentialScrub`, `PresentController` and the Present views were read, and the architecture notes were read for what the code comments leave out. Nothing was run; depth in §8.

---

## 11. External Distribution Annex (release channel)

This annex models threats that arise because the app is shipped to other organizations (public releases since v2.0.0, 2026-05-20). The current-state model (§§ 1–10) remains primary. Threats T-16..T-20 are scoped to the additional capabilities A7..A10 and the additional trust boundaries TB-9..TB-10. They carry numbers below T-21 because they were written first, in 2026-05; the runtime threats added since (T-21..T-38) continue the main sequence in §6.

### Distribution channels in scope

Per user confirmation (2026-05-17), external distribution includes the two formats below; the Homebrew note is a code finding of 2026-11-15:
- **Notarized DMG** delivered via GitHub Releases. Recipient drags `.app` to `/Applications` (no install scripts). Gatekeeper enforces notarization.
- **PKG installer** delivered via GitHub Releases. Recipient runs `installer -pkg ... -target /` or double-clicks. `app/build-pkg.sh` adds one install script, a `preinstall` that renames a 2.x copy of the app, or removes one beside the new app (T-17).
- There is no Homebrew cask or tap for the app. jamf-cli, a dependency, is installed through Homebrew or its own GitHub release (T-19).

### T-16. Notarization key / Developer ID certificate compromise
- **Goal:** Ship malicious updates that pass macOS Gatekeeper on every recipient Mac.
- **Path:** A9 exfiltrates the Developer ID certificate (and/or notarization API key) from the build host. Re-signs and re-notarizes a backdoored build. Recipients download it manually (the app never downloads or installs its own updates) and Gatekeeper raises no warning.
- **Existing mitigations:** Signing, notarization and packaging are scripted in `app/scripts/release.sh` (`sign-release.sh`, `notarize-release.sh`, `package-dmg.sh`; see [`app/scripts/README.md`](../../app/scripts/README.md)) and `app/build-pkg.sh`, and run on the maintainer's Mac. CI (`release.yml`) builds a source zip, creates the release as a draft with no generated notes (2.12), so nothing is public until the maintainer adds the written notes and the signed assets and publishes it, and holds no signing material. Signing passes `--timestamp`, the notary profile is a keychain profile on the signing host, and a release build (`RELEASE=1`) refuses to fall back to ad-hoc signing. Single-developer signing host.
- **Likelihood:** Low (key kept off CI; manual signing flow).
- **Impact:** Catastrophic (every recipient).
- **Priority: HIGH** for the post-release horizon. **N/A** pre-release.
- **Recommended mitigations:**
  - Store Developer ID certificate in a hardware token (YubiKey / Secure Enclave) requiring touch-to-sign.
  - Notarization API key in a separate password manager entry not on the build host; copy-paste at sign time.
  - Document key-revocation procedure: `xcrun stapler` cannot revoke; the path is Apple Developer portal certificate revocation + re-sign of every supported version.
  - Publish a "verify build" doc with the SHA-256 of each release artifact and the signing certificate's SHA-1 fingerprint so recipients can attest.

### T-17. PKG installer root-script abuse
- **Goal:** Run attacker code as root on the recipient's Mac via a tampered PKG.
- **Path:** A8 swaps the PKG in transit or A9 ships a malicious one. If the PKG runs pre/post-install scripts as root (default for `productbuild` when scripts directory is provided), those scripts execute with root privileges. A PKG is one of the distribution formats.
- **Existing mitigations:** `app/build-pkg.sh` builds a component package that installs `Junco.app` to `/Applications` with one pre-install script (`pkgbuild --root --scripts app/scripts/pkg-scripts`; the distribution file sets `require-scripts="false"`). The script is `app/scripts/pkg-scripts/preinstall` with `rename-lib.zsh`. It acts only on the boot volume and touches `/Applications/JamfReports.app`, `/Applications/Junco.app`, `/usr/local/bin/jamf-reports`, `/usr/local/bin/junco` and a holding folder it makes in `/private/var/root`. It renames the old app only when that is a folder and nothing is at the new name, and deletes it only when this app's signed folder is already there. Both first move the app into the holding folder, which only root can write, and there check the signature (Apple's chain, the bundle identifier and the team ID, whose shape `build-pkg.sh` checks before writing it in); an app that fails goes back, unless something has taken the old name, and then it stays in the holding folder. It checks again after each move and moves through no link. After a rename it leaves a link at the old name and re-points the command-line link only when that names the old executable. It also adds `junco`, a link to the program inside the app, only where it found the app's own 2.x `jamf-reports` link, nothing is at that name, and `/usr/local` and `/usr/local/bin` are real folders owned by root, with no write permission for group or others. If the install stops before the app is written, `junco` does not start until the package is installed again. The installer expects nothing else to change `/Applications` or `/usr/local/bin` while it runs. An old copy beside the new app is deleted from the holding folder (`rm -rfx`) once the old name has its link; one that a process has open, where any process runs a program of the same name, or that `lsof` or `ps` cannot answer for, is left where it is or put back (asked before the move and again after it; the `lsof` call has a time limit). `lsof` says nothing of a process it cannot look into, so the process table is the second sign. With no link at the old name the copy goes back there, and stays held only when that name is taken or the move fails. A delete cut short or failed is finished by the next install. An administrator can swap what is at either name while the script runs: only what sits in the root-only folder is deleted, and the payload replaces the new name right after. It deletes nothing else: it replaces that command-line link, removes its holding folder only when empty (an empty one is kept while a link is owed, for a later install), and always exits 0. `app/scripts/test-preinstall.zsh` runs its functions against a fake root in CI, with `codesign` replaced. The build signs it with `productsign --timestamp`, and notarizes and staples it for a release build. Since 2.10.0 it passes `pkgbuild --component-plist`
 with `BundleIsRelocatable` false and fails the build when the expanded `PackageInfo` lacks an empty `<relocate/>`, so the install always lands in `/Applications`; that plist adds no scripts. A design-time guard, not a runtime one: another script would change this.
- **Likelihood:** Low. A tampered package needs the download replaced or the signing identity stolen (T-16), and would run as root whether or not the real one had a script. The real script reads nothing from the network and acts at fixed paths.
- **Impact:** Critical (root code execution on recipient host).
- **Priority: MEDIUM (PROPOSED, for the maintainer's 3.0 beta threat-model review).** One root script, within the rule in TB-10. A second root script, or a wider one, is HIGH. The script is wider than the one this rating was proposed for; the rating is the maintainer's to set.
- **Recommended mitigations (design-time):**
  - **Strongly prefer a drag-install DMG.** If a PKG is required, design it to install to `/Applications/Junco.app` with no script beyond the one that renames the 2.x bundle and adds the command beside its link (component-only `pkgbuild` + `productbuild`).
  - If scripts are unavoidable: keep them to filesystem-only operations; never `curl | bash`, never write to `/Library/LaunchDaemons`, never request `setuid` binaries. Audit every line.
  - Sign the PKG with the same Developer ID Installer certificate; notarize the PKG; document the SHA-256 in release notes.
  - In CI / release docs, forbid `--scripts` (and any component-plist key beyond relocation and version checking) unless a security review approves it.

### T-18. Downgrade attack against signed older versions
- **Goal:** Trick a recipient into installing an older signed-and-notarized version with known vulnerabilities (e.g., a build pre-PR-7 has no manifest verification; pre-PR-6 has 3 ungated jamf-cli spawn sites).
- **Path:** A8 serves an older `.dmg` / `.pkg` from a typosquat repo, phishing email, or in-the-middle a slow CDN. Older versions remain validly signed and notarized indefinitely — Gatekeeper does not check version.
- **Existing mitigations:** None that prevents a downgrade. Since 2.10.1 the GUI checks for a newer stable release (`AppUpdateCheck`), from `ContentView` at launch and the 30-minute re-check, at most once a day after a successful check: one GET to `api.github.com/repos/…/releases/latest`, accepted only from that host with HTTP 200, read up to 1 MB, refusing drafts, pre-releases and any tag that is not plain `vX.Y[.Z]`. A newer version shows a banner with View release and Skip this version. It downloads and installs nothing, can be turned off in Settings or by a configuration profile, and does not run from the tick, scheduled runs or the CLI. It helps a recipient notice they are behind; it does not stop an older signed build from being installed or run, and an offline Mac never sees it.
- **Likelihood:** Medium (low skill required for the social-engineering side).
- **Impact:** Medium (re-introduces vulnerabilities already fixed).
- **Priority: MEDIUM** for post-release horizon.
- **Recommended mitigations:**
  - The update check above covers the "update recommended" banner; it trusts GitHub's TLS answer rather than a signed version file. A minimum-version floor (refuse to run below a published version) would be a new design.
  - Document version-specific security notes in `CHANGELOG.md` so a recipient can self-assess whether to upgrade urgently.
  - At a minimum, do NOT delete old releases from GitHub — auditability requires the historical record stay accessible, but recipients should be steered to the latest.

### T-19. Homebrew path for jamf-cli (the app has no cask)
- **Goal:** Get a malicious jamf-cli onto a recipient's Mac through Homebrew, or a malicious app build through a cask.
- **Scope at 531bafb8:** the app is distributed only as the GitHub Release DMG and PKG; no cask, tap or `brew` install path for the app exists in the repo, its scripts, workflows or README. jamf-cli, which the app runs, is installed by `brew install Jamf-Concepts/tap/jamf-cli` (the command README and the wiki document), by its GitHub release package, or by the app's updater (`JamfCLIInstaller`: a Homebrew upgrade when Homebrew linked it, otherwise a GitHub release download checked against the release's checksum file and its code signature before it is staged).
- **Path:** A4/A8 changes the jamf-cli tap formula or a mirror so `brew upgrade` installs a different binary.
- **Existing mitigations:** whatever installed jamf-cli, the app verifies its code signature against the designated requirement (Jamf's Team ID) before every launch and spawns nothing on failure (T-1). A replaced binary that is not signed by that team never runs from the app. A binary validly signed by that team (upstream compromise) passes, as T-1 states.
- **Likelihood:** Low. **Impact:** High (T-1's impact). **Priority: LOW** (the signature gate, not the tap, is the control).
- **Recommended mitigations:** if a cask for the app is ever published, model it here before release (branch protection on the tap, pinned `sha256`).


### T-20. Recipient's `~/Jamf-Reports/` adoption — multi-org config exposure
- **Goal:** Cross-recipient data leakage via shared workspace conventions.
- **Path:** Two recipients in the same org accidentally share a workspace via networked home directories (rare on Mac, but possible in some education / federal contexts). One recipient's onboarding writes `config.yaml` with Jamf URL + EA names of org A; the other recipient's run sees those values.
- **Existing mitigations:** Per-user workspace under `$HOME` by default. Since 2.7.0 an operator can move a workspace to a shared folder on purpose; that case is T-23 and T-25. A networked home directory is still not detected.
- **Likelihood:** Low (requires shared home dir).
- **Impact:** Low–Medium (no credentials cross over — those are in `jamf-cli` keychain — but org-internal naming leaks).
- **Priority: LOW.**
- **Recommended mitigations:**
  - On first launch in a workspace that already has a `config.yaml` written by a different macOS user account, show a warning banner asking the user to confirm intent.
  - Document that workspaces are per-user and should not be placed on networked home directories. Wiki 10 documents the deliberate shared layout.

---

## 12. Annex Quality Check

- [x] §11 covers DMG and PKG paths per user request.
- [x] §11 covers post-release supply-chain (notarization key, downgrade, and the Homebrew path, which at 531bafb8 exists for jamf-cli only; the app has no cask).
- [x] 2026-11-15: T-17 reconciled with `build-pkg.sh` (component plist, no scripts); T-18 describes the update check that exists since 2.10.1 and that it does not prevent a downgrade.
- [x] §11 rates T-17 by what the package's scripts do (TB-10).
- [x] 2026-12-24: TB-10, T-17 and §11 reconciled with the 3.0 `preinstall`.
- [x] 2026-12-24: T-17 says the `preinstall` deletes a checked old copy beside the new app; its rating is unchanged and still proposed.
- [x] §11 explicitly distinguishes recipient-side capabilities (A7) from build-host capabilities (A9) so mitigations land on the right actor.
- [x] All §11 threats reference the new trust boundaries (TB-9, TB-10) and new attacker capabilities (A7..A10).
