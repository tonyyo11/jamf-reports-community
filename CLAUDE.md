# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

This file orients AI coding assistants working on this project. Read it before making
any changes.

> **Note:** `AGENTS.md` is a symbolic link to this file, for OpenAI-compatible agents. Edit
> `CLAUDE.md` only.

> **Note:** Deferred review findings out of scope for the current change are tracked as
> category-epic issues on GitHub; `BACKLOG.md` at the repo root is the index. Check the
> relevant epic before starting work — you may be picking up an item already triaged.
> When you fix an item, check it off in its epic issue and reference the issue in the
> commit. When you defer a new finding, add it to the matching epic rather than leaving
> a TODO.

---

## What This Project Is

This project is a native macOS app (`app/`) — a SwiftUI GUI (macOS 15+, Swift 6) for fleet
reporting against Jamf Pro and Jamf School. It collects data from `jamf-cli` (or a Jamf Pro
CSV export, or cached snapshots), generates multi-sheet Excel workbooks and self-contained
HTML reports, schedules unattended runs from one bundled background item, tracks run
history, and surfaces a
Historical Trends screen built on archived `summary.json` snapshots. It also generates Jamf
School reports from `jamf-cli school` data.

All report generation is performed by a native Swift engine (`ReportEngine`); there is no
Python in the report-generation path. Diagnostic bundles are produced natively by
`DiagnosticBundleService` and the in-app Settings → "Generate diagnostic bundle now" button.
The app is config-driven: users map their CSV column names to logical field names in
`config.yaml` (edited through the GUI), with no code changes needed for normal use. It is a
SwiftPM project (`app/Package.swift`), not a hand-rolled `.xcodeproj`.

The same binary also ships an included `jamf-reports` command-line interface (a recognized
subcommand runs headlessly; no arguments opens the GUI), so reports, collection, backups,
and diagnostics can be scripted. See **Included CLI** below.

Target audience: Mac/iPad admins at any organization running Jamf Pro or Jamf School.
The code must not contain any org-specific values.

---

## Anti-churn discipline

This branch absorbed substantial AI-assisted churn during its initial build,
including 2,171 lines of scaffolded dashboards deleted as "dead code" three
days after landing and a same-day SwiftUI layout self-revert 75 minutes
after merge. The rules below exist to keep that from recurring. Read them
before the first edit of every session.

**The GitHub epic issues (indexed in `BACKLOG.md`) are the authoritative live
inventory of valid-but-out-of-scope findings.** Read the relevant epic before
any change adjacent to a flagged area. Fix only items in the current PR's
scope; log all others to the matching epic issue per protocol. One exception: a
small defect you find in the file or screen you are already changing is fixed in
its own commit in the same PR. Flag or log it instead if it needs a design
choice, is outside that file or screen, or belongs to another session. Adjacent
features are flagged, not built. When you fix an
item, check it off in its epic issue and reference the issue in the commit.

**Branch-history check before edit.** Before editing any file, run
`git log --oneline origin/main..HEAD -- <path>` and state the count in
the conversation. If the file has ≥3 commits on this branch, articulate
explicitly: "I've touched this file N times on this branch. Today's
change is X. This is not undoing my prior work because Y." If you can't
write Y, reconsider whether the change is necessary. A `PreToolUse` hook
(`.claude/hooks/branch_history.py`, registered in `.claude/settings.json`)
auto-surfaces this history for every `Edit`/`Write` call — don't ignore
the output.

**Fix the class, not the site.** A bug that bypasses a seam the code already has (a
shared reader, validator, timeout, product gate, redactor, escape, calculator) is fixed at
every sibling site in the same PR, with the grep in the PR body; one site of a known class
is an incomplete fix. `docs/superpowers/review-checklist.md` lists the twenty classes (nineteen that
recurred from 2.8.0 to 2.12.0, and the layout check) and the check for each; reviewers read it first. Before opening a
PR, run the `class-sweep` skill with `--changed <base branch>` over the diff, answer each class
hit with the checklist's question, and paste its PR body block. Every review,
a local `/code-review` included (it reads this file, not `REVIEW.md`), follows `REVIEW.md`:
the review order, the MUST-FIX / SHOULD-FIX / CONSIDER tags and what is out of scope.

**Agent loop.** `docs/superpowers/agent-loop.md` says which work gets a subagent (parallel fresh
context, independent verification, or reading far more than the loop needs) and which stays in the
main loop; the controller reads small, plain fix diffs instead of dispatching a re-review. The
recurring controller steps are project skills in `.claude/skills/`: `review-package`,
`class-sweep`, `changelog-union`, `bundle-wave`, `stack-adopt` (person-started), `tip-test`,
`loop-eval`, which scores a wave against the committed baseline, `wave-review`, which runs a
wave's one-shot reviewer seats as one workflow (`.claude/workflows/wave-review.js`), `verify`,
which runs the included CLI on the committed fixtures before a change is called done, and
`format-diff`, which diffs the workbook, HTML headings, CLI help, config keys and catalog keys
between two refs so an unannounced layout or contract change shows up without reading code. `render-previews` renders the `#Preview`s a change touches through the Xcode MCP and lists
changed views that have none. `html-persona-review` opens the HTML report built from the fixtures in the in-app browser and reviews it as four
personas with measured probes; it is advisory, scored on seeded defects, and lives under `docs/superpowers/html-persona-review/` until `.claude/` takes new files.

**No scaffolding without wiring.** Do not add a new
Service/View/Model/Engine file unless a caller for it lands in the same
PR. A button, a tab, a route, or a test that exercises it — something
concrete. "I'll wire it up next session" is not acceptable scope. If the
natural change requires scaffolding ahead of consumption, split into two
PRs: caller-first (with stub or empty state), then the real
implementation.

**SwiftUI layout-primitive changes require visual verification.** Before
committing any change to `HStack`, `VStack`, `LazyVGrid`, `frame`,
`layoutPriority`, `Spacer`, padding, or spacing values, launch the app
or describe explicitly how you verified the layout at
`PageScaffold.minSupportedWidth`. "Looks reasonable in the code" is not
verification. Render the changed views' `#Preview`s with the `render-previews` skill (Xcode's
RenderPreview); a changed view with no preview gets one inside `#if DEBUG` in the same change, and a
preview that crashes is a finding. The PNGs feed the visual-reviewer seat. Renders are evidence,
not sign-off: mark the commit body `DRAFT — needs visual verification` and ask the user to
verify before merging.

**No same-session self-reverts without explanation.** If you find
yourself editing a file you authored a commit on earlier in the same
session, stop. State why the prior commit was incomplete and why the
new approach won't repeat the cycle. Commit message bodies should
reference the SHA of the commit being revised.

---

## Architecture

The report engine and every workflow live in the native macOS app (`app/`). The detailed
reference is in `docs/architecture/`, not here, so this file stays short enough to read whole.
Before changing an area, read its file; find a symbol's notes with
`rg -n '<Symbol>' docs/architecture/`.

| File | Covers |
|------|--------|
| [`collect-and-config.md`](docs/architecture/collect-and-config.md) | `jamf_cli` config, workspace identity, fleet-aware collecting, stale rule, contact gap, binary missing, site-limited login, `profiles:` and the environment model (writer, Platform route, workspace merge, Protect-only, Security Cloud), `output` config (CSV folder, run manifest), `shared_workspace` and the shared-config pin, Platform-only kinds, benchmarks, failure causes, collect timeouts, split collect, add-on products, patch titles, backups (Protect, synced storage), per-device scan, collect plan, collect honesty, Protect sources |
| [`jamf-cli-versions.md`](docs/architecture/jamf-cli-versions.md) | Spec-derived command names and what each jamf-cli release changed for the app |
| [`config-reference.md`](docs/architecture/config-reference.md) | `notify` (heartbeat, webhook egress), `retention`, `display`, `html`, `security_policy`, `security_agents`, `custom_eas`, `charts`, `branding` |
| [`app-architecture.md`](docs/architecture/app-architecture.md) | Targets, the Key services table, the intelligence layer, managed automation, management/School/server/deployment health, needs attention, demo mode, tab visibility, daily summary fields, report templates, HTML layout, patch compliance, Fleet Drift, workbook sheet settings, jamf-cli dashboard, logging, schedule mode contract, jamf-cli exit codes, key views, security model, included CLI |
| [`jamf-cli-json-shapes.md`](docs/architecture/jamf-cli-json-shapes.md) | The jamf-cli output shapes the engine parses |

A spec or plan that says to add a paragraph to `CLAUDE.md` means the matching file above.
Rules that apply to every change stay in this file.

---

## Config System — Critical Rules

`config.example.yaml` is the **canonical, working example** of the config structure — the
same key names the app reads, no extras. The app's config defaults and decoding
(`ConfigDecoder` and the per-service config readers in `app/Sources`) are the source of
truth for which keys exist and their defaults.

**Never add a key to `config.example.yaml` that is not read by the app.** Phantom keys
mislead users and are difficult to audit.

When adding a new config key:
1. Give it a sensible default in the app's config decoding/defaults.
2. Read it from config in the relevant service.
3. Document it in `config.example.yaml` with a comment.
4. Update `README.md` if it's user-facing.

### Actual key names (common source of confusion)

The config uses these names — use them exactly:

| Section | Key | Not |
|---------|-----|-----|
| `jamf_cli` | `profile` | `jamf_profile` |
| `security_agents` | `connected_value` | `installed_value` |
| `compliance` | `failures_count_column` | `failed_count_column` |
| `compliance` | `failures_list_column` | `failed_list_column` |
| `custom_eas boolean` | `true_value` | `compliant_value` |
| `custom_eas percentage` | `warning_threshold` / `critical_threshold` | `high_threshold` |
| `custom_eas version` | `current_versions` (list) | `min_version` |
| `custom_eas date` | `warning_days` | `warn_within_days` |
| `thresholds` | `stale_device_days` | `inactive_device_days` |
| `output` | `output_dir` | `directory` |
| `output` | `keep_latest_runs` | `max_runs` |
| `charts` | `historical_csv_dir` | `snapshot_dir` |


---

## Swift app

### Building the app

```bash
cd app
swift build                        # validate compilation
swift run JamfReports              # launch (debug)

# Produce a runnable .app bundle (ad-hoc signed, local dev use)
./build-app.sh release             # → app/build/JamfReports.app

# A public release (vs a beta): set RELEASE=1
RELEASE=1 ./build-app.sh release   # stamps JRReleaseChannel=release
```

For distribution to other Macs, `./build-app.sh release` signs with a Developer ID
Application identity from the keychain (`TEAM_ID` picks one, `SIGNING_IDENTITY` names it),
then notarizes and staples with `xcrun notarytool` and `xcrun stapler`, using the
`JamfReports-Notary` keychain profile or `NOTARY_KEY_PATH`/`NOTARY_KEY_ID`/`NOTARY_ISSUER`.
With no Developer ID identity a beta build falls back to ad-hoc signing and skips notarization,
and a `RELEASE=1` build refuses to continue (ad-hoc, whether missing or set by hand, would only fail
later at notarization); `SKIP_NOTARIZE` skips it on purpose. `release.sh` passes the notary profile
to `package-dmg.sh` under the name that script reads, and `sign-release.sh` requests a secure
timestamp on every call. `build-pkg.sh` passes `pkgbuild` a component plist (`BundleIsRelocatable` false, version checked, strict identifier) and fails when the expanded `PackageInfo` lacks an empty `<relocate/>`, so the install always lands in `/Applications`, whichever macOS builds the package.

**Version model.** `MARKETING_VERSION` in `build-app.sh` is the single source of
truth for the user-facing semver (`CFBundleShortVersionString`); keep it in sync with
`AppVersionState.fallbackVersion` (`AppVersionDriftTests` enforces this). `CFBundleVersion`
is always a monotonic integer (git commit count) — never set it to the marketing version.
Release-vs-beta is signalled by `RELEASE=1` → `JRReleaseChannel` in `Info.plist`, which
`build-pkg.sh` reads to decide artifact naming (`-betaN` suffix for betas).
The channel, build-number and artifact-naming rules live in `app/scripts/lib/versioning.zsh`
(sourced by `build-app.sh`, `build-pkg.sh` and `package-dmg.sh`), and CI runs
`app/scripts/test-versioning.zsh` against them on every push; only the `Info.plist` stamp
and its `PlistBuddy` read-back still need a Mac build to exercise.
To bump: change `MARKETING_VERSION`, roll `CHANGELOG.md`, tag `vX.Y.Z`; the build number
takes care of itself. `.jamf-cli-tracked-version` is a separate axis (the jamf-cli
dependency floor), unrelated to app versioning.

### Localization (2.12)

The GUI ships in English, French, Spanish, German, Brazilian Portuguese, Italian and Japanese (best effort: machine translated, reviewed by nobody fluent). A language with more plural forms than one and other (Polish, Russian) needs catalog plural variations first. `app/Localization/Localizable.xcstrings` lives outside the SwiftPM target, and `build-app.sh` compiles it into `Contents/Resources/<lang>.lproj`, so there is no `Bundle.module` and `Text` and `String(localized:)` find it in `Bundle.main` although the code is in the library target. `swift run` and tests have no table and show English.

`L("text \(n)")` (`Services/Localization.swift`) returns a `String`, so house components and models keep `String` APIs; its `String.LocalizationValue` parameter is what `swiftc -emit-localized-strings` extracts. Numbers format under POSIX (no separator in a port, year or exit code). Plurals are two whole strings, `n == 1 ? L("\(n) device") : L("\(n) devices")`; never a suffix or a sentence built from fragments.

**Stays English:** workbook tabs and columns (a reader set up on their names breaks when they change), the HTML report, PDF, CSV, CLI output, log lines and their `[partial]`/`[warn]` markers, webhook cards, AI model input, diagnostic bundles, jamf-cli's own messages, demo data (it stands in for tenant data). Headless runs read a table that does not exist, and `Localization.english { }` does the same around report generation, collect, CSV exports and AI input.

**Never wrap a string that is also a value:** matched against jamf-cli output, compared, switched on, parsed, stored in a file or used as a key. English tests cannot catch it, because `L` returns English under test. A fixed English value shown on screen uses `LK("All")` to put it in the catalog and `LShown(value)` to display it.

After adding strings: `app/scripts/sync-strings.zsh --prune-stale`, then translate the new keys to every language using `app/Localization/glossary.md`. `LocalizationCatalogTests` fails on a missing or empty translation, a format specifier mismatch, a lost product name or config key, and a source literal not in the catalog. `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` proves the report path stays English, and `JRC_PSEUDO_L10N=1 swift test` marks all `L` text for a wider look (most failures are tests asserting English wording). `JRC_L10N_LAYOUT=1 JRC_PREVIEW_OUT=<folder> swift test --filter LocalizationLayoutTests` renders every tab in demo mode under each language at `PageScaffold.minSupportedWidth` and fails on a page wider than both that and its English self. Until fluent reviewers take part, the `gt-check` project skill gives a second opinion from General Translation on the keys added since a ref, before an RC; it reports and never writes the catalog.

A merge conflict in the catalog is resolved by the `catalog-union` merge driver (`.gitattributes` routes the file to it; the one-time `git config` is in `.claude/skills/catalog-union/SKILL.md`), which merges the JSON three-way and lists any key and language changed differently on both sides.

### Swift code conventions

- Swift 6 strict concurrency (`@MainActor`, `Sendable`, `async/await` throughout).
- `@Observable` for state; no `ObservableObject` / `@Published`.
- User-visible GUI text goes through the catalog (see **Localization** below). A literal in `Text`, `Button` and other `LocalizedStringKey` views localizes itself; anything that becomes a `String` first is wrapped in `L("...")`.
- No `UIKit` — SwiftUI only.
- All new services must validate paths through `ProfileService.workspaceURL(for:)` before
  constructing any file paths.
- **Never bind `$array[index]` inside `ForEach(array.indices, id: \.self)`** for an
  editable/removable list — the disappearing row's binding is re-read with a stale index
  during SwiftUI's removal diff and traps ("Array index out of range"). Use
  `safeElementBinding(_:_:default:)` (ConfigView) or a binding-to-element `ForEach($array)`.
- Status colors (ok, warn, danger) are for status only, never for a data series.
- Test targets live in `app/Tests/JamfReportsTests/`.

---


**Convention:** New jamf-cli command wrappers go through the `CLICommand` enum and `CLIExecutor` protocol (`Services/CLICommand.swift`), not bespoke `CLIBridge` methods. Existing helpers (`generate`, `collect`, `audit`, `deviceDetail`, …) stay as-is (the hybrid scope: only new wrappers use the enum).

---

---

## Code Conventions

### Swift App

- Swift 6. All code compiles with strict concurrency enabled.
- Functions ≤100 lines. Cyclomatic complexity ≤8.
- 100-character line length.
- No force-unwrap (`!`) in production paths — use `guard let` / `if let`.
- macOS names follow Apple's current form, `macOS <Name> <major>`: `macOS Golden Gate 27`,
  `macOS Tahoe 26`, `macOS Sequoia 15`. Bare `macOS 27` is fine where space is short; a name
  without its number, `macOS 27 Golden Gate`, or `macOS 15 (Sequoia)` is not.
- Services must be `@MainActor` or explicitly `Sendable`.
- Test new services and business logic in `app/Tests/JamfReportsTests/`.

---

## Testing

### Swift App

Run the Swift test suite from the `app/` directory:

```bash
cd app
swift test
```

Tests live in `app/Tests/JamfReportsTests/`, with engine-layer suites under
its `Engine/` subdirectory — one suite per service or feature area.

All new services and business-logic functions should have corresponding test files.
Follow the same naming convention: `<ServiceName>Tests.swift`.

Tests never run jamf-cli: under XCTest in a debug build the locator and the Homebrew
lookup find none, and profile discovery without `_testBinaryOverride` returns no profiles
and reads no `~/.config/jamf-cli/config.yaml`. A local run therefore finds no jamf-cli,
as on CI, whatever the Mac has installed. A test that needs a jamf-cli injects a stub
that is not named `jamf-cli`, since `CLIBridge.codesignGate` keys on that filename
(`ProfileServiceCodesignGateTests` covers all three guards).

Tests never touch the Mac's preferences either. Every `swift test` on a Mac shares one
preferences domain (the test tool's), so a key one test set changed what a run in another
checkout read. App code reads and writes `AppSupport.defaults`, which is the standard
preferences in the app and `InMemoryDefaults` under test, a store that holds its values in
memory so a read returns the last write (a file-backed suite came back stale on CI). A test
that wants a suite of its own takes `InMemoryDefaults(suiteName:)`, never
`UserDefaults(suiteName:)`. `DefaultsClassScanTests` fails on `UserDefaults.standard` anywhere
else in `Sources` or `Tests`, and on a file-backed suite in a test; its allowances list the
three sites that need a file or the shared domain, and why.

Parallel sessions run `swift test` and `swift build` through
`zsh app/scripts/swift-test-slot.zsh -- swift test` (from anywhere in a worktree): one run per
checkout, since two runs in one `app/.build` deadlock, and at most two per machine
(`--slots N` or `JRC_SWIFT_SLOTS`). A run that cannot start waits and says so; `--status` shows
who holds what.

Verify the app compiles before committing any Swift change:

```bash
cd app && swift build 2>&1 | tail -20
```

**Pre-push CI parity (PR-9.5):** CI pins Xcode to `16.4` via
`maxim-lobanov/setup-xcode@v1` in `.github/workflows/ci.yml` — that
gives a bundled Swift 6.1.x. Local Swift 6.3+ (Xcode 17+) relaxes
`@MainActor` enforcement and will silently compile code that fails on
CI. Before pushing, run:

```bash
cd app && swift build --build-tests 2>&1 | grep "error:" || echo "OK"
```

`.githooks/pre-push` runs the same check before every push once enabled with
`git config core.hooksPath .githooks`; `git push --no-verify` skips it for one push.

CI also runs SwiftLint (`app/.swiftlint.yml`) and fails only on violations a change adds; older
ones do not count. With `swiftlint` installed, `python3 app/scripts/swiftlint_new.py` runs that
check on the working tree against where it left `origin/development`.

To catch isolation errors locally, install Xcode 16.4 alongside your
current Xcode (Apple's older-releases page) and `sudo xcode-select -s
/Applications/Xcode_16.4.app` before running `swift build`. SwiftUI
`View`-conforming types are MainActor-isolated; their tests must use
class-level `@MainActor` (not just method-level) for Swift 6.1
compatibility.

### Dummy profile testing

The dummy profile (`jamf_cli.profile: "dummy"`) uses pre-saved JSON from
`jamf-cli-data/dummy/` for fully offline testing without a live Jamf Pro connection.
Set `profile: "dummy"` in `config.yaml` and point `data_dir` to a directory containing
the cached JSON files.

---

## Files

```
jamf-reports-community/
├── config.example.yaml         # Annotated example config — the canonical config schema
├── CHANGELOG.md                # User-visible changes between commits and releases
├── README.md                   # End-user setup and usage guide
├── CLAUDE.md                   # This file
├── AGENTS.md                   # Link to CLAUDE.md, for OpenAI-compatible agents
├── BACKLOG.md                  # Index of deferred-findings epic issues (GitHub)
├── LICENSE                     # MIT — canonical; mirrored to app/Sources/JamfReports/Resources/
├── NOTICE.md                   # Trademark/affiliation notice — canonical; mirrored to Resources
├── THIRD_PARTY_NOTICES.md      # Third-party attribution — canonical; mirrored to Resources
├── docs/architecture/          # Reference for every subsystem, config key and shape (read per area)
├── docs/wiki/                  # GitHub Wiki source files
├── app/                        # Native macOS SwiftUI app
│   ├── Package.swift           # SwiftPM manifest (library + thin executable, macOS 15+, Swift 6)
│   ├── JamfReports.entitlements
│   ├── build-app.sh            # Produces app/build/JamfReports.app with ad-hoc signing
│   ├── LaunchAgents/            # Bundled tick.plist — copied into Contents/Library/LaunchAgents/
│   ├── iconset/                # App icon source and build script
│   ├── Sources/JamfReportsMain/ # main.swift only: `await runJamfReports()`
│   ├── Sources/JamfReports/
│   │   ├── App/                # runJamfReports() entry, ContentView, CLI/GUI dispatch
│   │   ├── CLI/                # Included jamf-reports CLI (root + subcommands)
│   │   ├── Models/             # Data models + DemoData
│   │   ├── Services/           # Business logic, CLIBridge, workspace management
│   │   ├── Theme/              # Design tokens, shared components
│   │   └── Views/              # SwiftUI screens + shared components
│   └── Tests/JamfReportsTests/ # Swift XCTest suite
└── .gitignore                  # Excludes config.yaml, Generated Reports/, jamf-cli-data/
```

`config.yaml` is gitignored. The app creates it during onboarding, or copy
`config.example.yaml`. Never commit a real `config.yaml` — it will contain column names
that reveal org-specific EA naming conventions.

`CHANGELOG.md` tracks user-visible changes. Update `Unreleased` whenever a change affects
end users, and roll those notes into a versioned section when cutting a release tag.

**Changelog and release-notes style:** plain-language summaries of what changed for the
user — a one-line framing paragraph, then grouped concise bullets (Added/Fixed/Security).
No SHAs, file paths, or class names unless the user needs them to act; technical detail
belongs in commit messages. GitHub release notes follow the same voice with themed
sections and a downloads table. A tag push creates the release as a draft with no notes
(`release.yml`); add them with `gh release edit --notes-file`, attach the signed assets,
then publish the draft. Never @-mention the maintainer or contributors.
The v2.2.1 CHANGELOG section and release page are the reference examples
(style modeled on Macjutsu/super).

---

## Stacked pull requests (dev branches)

Two or more PRs headed for the same `dev/*` branch back to back go up as one GitHub stack, not as
separate PRs that each wait for the last to merge and then rebase their CHANGELOG line. Each layer
is built on the one below it, so their CHANGELOG lines stack without a conflict. Needs the
extension (`gh extension install github/gh-stack`, gh 2.90 or later). Unrelated PRs that touch
different files still go up on their own, against the dev branch.

- **Build:** `gh stack init --base dev/2-11-0 <branch>`, commit, then `gh stack add <branch>` for
  each further layer, then `gh stack submit` to push every layer and open or update its PR. Each
  PR shows only its own layer's diff, and CI runs on every push and every PR.
- **Merge:** `gh stack merge <stack> --squash --yes` lands every layer in the dev branch in one
  all-or-nothing step, one squash commit per PR; `gh stack merge <pr>` lands up to that PR. Not
  `gh pr merge` on an upper PR: its base is the layer below, so it would squash into that branch.
  When a lower PR merges alone, GitHub retargets and rebases the ones above. Then
  `gh stack sync --prune` from a checked-out branch (it refuses a detached HEAD, and keeps the
  branch checked out).
- **Change a lower layer:** commit on that branch, `gh stack rebase`, `gh stack push`. This
  force-pushes the stack's own branches, the one case where a pushed branch is rewritten; never
  `dev/*` or `main`. A conflict stops the rebase at that layer: resolve it, `git add`,
  `gh stack rebase --continue` (or `--abort` to restore every branch).
- **Not into `main`:** the Protect Main ruleset requires a code-owner review, and only a stack's
  bottom PR can merge by bypassing it, so `main` takes one PR at a time (dev into main is one PR).
- The stack's local state is the shared git folder's `gh-stack` file, so every worktree sees it.
  A `.git/worktrees/<name>` folder with no `gitdir` file (a deleted worktree iCloud left behind)
  makes every `gh stack` command fail; `git worktree prune --dry-run -v` names it.

---

## What Not to Do

### Swift App

- Do not add Swift Package dependencies without a strong justification. Each dependency
  increases build time, maintenance surface, and binary size.
- Do not construct file paths by string interpolation — always use `ProfileService.workspaceURL(for:)`
  and `WorkspacePaths` typed constants.
- Do not add `UIKit` imports or `AppKit` patterns that bypass SwiftUI — use `NSViewRepresentable`
  only when SwiftUI has no equivalent.
- Do not add Xcode project files (`.xcodeproj`, `.xcworkspace`) — the project is SwiftPM-only.
  (Using Xcode as your IDE is fine and encouraged: it opens `app/Package.swift` natively, with
  SwiftUI previews, Instruments, and the Xcode agentic assistant. This rule bans the project
  *format*, not the editor.)
- Do not request `sudo` or install LaunchDaemons. The security model is user-agent-only.
