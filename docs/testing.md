# Automated Testing

The macOS app has an automated `swift test` suite. Its test data is the committed
`jamf-cli` JSON / CSV fixtures the engine reads (synthetic demo-tenant data — see Fixture
Provenance below). Captured rows and keys, not text written from documentation, are the rule: a
fixture is captured from real `jamf-cli` output (the tree also holds Security Cloud, site-scope,
timestamp, catalog and School keys-and-types fixtures).

## Swift app tests

The test suite lives under `app/Tests/JamfReportsTests/`, with engine-layer suites in an
`Engine/` subdirectory — one suite per service or feature area. Run it from the `app/`
directory:

```bash
cd app
swift test
```

Verify the app still compiles before committing any Swift change:

```bash
cd app && swift build 2>&1 | tail -20
```

CI runs three legs: `macos-15` with Xcode 16.4 (Swift 6.1.x, the language floor), `macos-26`
with Xcode 26.0.1 (Swift 6.2) and the `xcode-27` runner image (a preview that may fail without
failing the run). It also runs the tick agent's spawn-constraint test, the versioning tests,
and the check for symbols only tests reference (`app/scripts/check-test-only-symbols.zsh`). A
local Swift 6.3+ toolchain relaxes `@MainActor` enforcement and can compile code that fails on
CI — before pushing, run:

```bash
cd app && swift build --build-tests 2>&1 | grep "error:" || echo OK
```

A `@MainActor` test class writes its set-up and tear-down as `override func setUp() async
throws` and `tearDown() async throws` (`setUpWithError` and `tearDownWithError` have no async
form, so they take these names): Swift 6.1 refuses a synchronous override that touches
main-actor state. `MainActorSetUpScanTests` fails on a new synchronous one, and its list of the
existing ones can only shrink.

New services and business-logic functions should have a corresponding
`<ServiceName>Tests.swift`.

`app/scripts/swift-test-slot.zsh` queues a swift build or test on the checkout's lock and one of the
machine's slots. A run of it inside a command it already started, in the same checkout (the journey
table builds through it, so running the table through it nests), takes no lock and says so on
stderr, as long as it still has the lock open, or it descends from a process that holds it (a
process that closed the lock, under no holder, queues again); one in another checkout still queues,
so give a nested cross-checkout run a slot to spare.
`--status` runs no command, and stops with an error when one follows it. It says "free", "held by
pid N" (which can list waiters too) or "held, holder unknown (lsof lists none)", a live holder this
run cannot see: when `lsof` lists nobody (it fails, or a sandbox hides the holder) the script asks
the lock itself, and a nested run in that state stops with a message instead of waiting on its
parent. There is no stale lock: the kernel drops a lock when every process holding it has exited, so
a lock file left on disk holds nothing. The slot folder (`JRC_SWIFT_SLOT_DIR`) must be an absolute
path to a folder of the user's own, or the script stops. A command's `--package-path`,
`--scratch-path` and `--build-path`, and a `SWIFTPM_BUILD_DIR` (which SwiftPM takes ahead of
`--scratch-path`), must be inside the checkout the script runs in, since the lock is that
checkout's; otherwise the script exits 2, for a temp folder too.

## The damaged-workspace journey table

`app/scripts/journey-table.zsh` runs the built `junco` CLI (`jamf-reports`, its name before 3.0,
works until 4.0) on workspaces staged in a stated condition and checks, for each, the exit code,
what is and is not on disk, and what the run log
says. Unit tests pin the pieces; this pins the whole run from the binary, where "a run ends clean,
or writes nothing, when a file cannot be read" shows. Each row is a function in
`app/scripts/journey-table/rows.zsh`: build the workspace (a cached-snapshot workspace only, so no
jamf-cli and no network), run the CLI (`W` is `generate`, `H` is `html`), then `expect_*` the
outcome. Rows never assert on a date, since `generate` and `html` have no clock option; snapshots
are named relative to the day the table runs.

```bash
zsh app/scripts/journey-table.zsh             # builds the debug product, then runs every row
zsh app/scripts/journey-table.zsh --no-build B1 A4   # the built product as it is, two rows
zsh app/scripts/journey-table.zsh --list
```

It exits 0 when every row passed. A row in `JT_KNOWN_RED` states a contract the product does not
meet yet and must still fail, and `JT_RED_FAILS` names the assertions it must fail on, one per line:
a known-red row that fails on anything else (a crash, a missing report) is a failure, and one that
starts to pass is reported until it comes off the list. A row function that does not exist, a row
function nothing registers, a row id registered twice, a helper the rows call that does not exist, a
command missing while the files load, a rows file with no rows and one that does not load stop the
run instead of ending as passes (zsh goes on after each); any other command a row calls that does
not exist fails that row, also when the row then skips. That covers a command named by a path and a
file a redirect cannot open, which zsh only reports on stderr: the table reads each load's and row's
stderr for it, and shows it once the row ends. A row that runs no command fails too. A `JT_BIN`, `JT_ROOT` or
`JT_ROWS_FILE` set in the shell is named when the table starts. Each run gets a fresh folder under
`app/.build/journey-table/` (`--keep` leaves it).

A row's run reads and changes nothing of the Mac's own. `jt_run` starts the binary with
`env -i` and five variables: `PATH`, `HOME` and `CFFIXED_USER_HOME` (the row's `home` folder),
`TMPDIR` (the row's `tmp` folder) and `JRC_TEST_WORKSPACES_ROOT` (the row's folder). `HOME` alone is
not enough: Foundation's home folder follows `CFFIXED_USER_HOME`, so a `HOME`-only run read the
Mac's own `~/Library/LaunchAgents` and `~/.config/jamf-cli`. Row Z1 proves the home is the row's.
In a debug build `JRC_TEST_WORKSPACES_ROOT` also keeps the tick lock and schedules file under the
row's folder, skips the old-agent import and the background item (`JamfReportsCLI.bootstrapTicker`)
and finds no installed jamf-cli (`ExecutableLocator.withholdsInstalledJamfCLI`), so G2 runs on a Mac
that has one. A release build ignores the variable and compiles its name out, so the table first
refuses, without running it, a binary that does not contain the name; it then runs one probe (an
unreadable `schedules.json` in the row's folder must make `schedules list` fail naming it) and stops
with a message when the binary does not honour the variable. `app/scripts/test-journey-table.zsh`
tests the runner itself on stub rows and a stub binary, and CI runs it before the table. CI runs
the table after the Swift tests, on the binary the build made. The fixtures it adds are under
`app/Tests/JourneyTable/` and are synthetic; most kinds come from the fixtures the unit tests
already use.

Any other script that runs the debug binary outside its own root must give it the same
environment, or a run can read the Mac's own home. `.claude/skills/verify` does. `format-diff`
builds its reports through `verify`; its only other calls to the binary are `help`, which registers
nothing.

### Rows for the changes from 2.12

These pin what an admin's automation meets on upgrading, so an upgrade note can cite a row and a
change that breaks one fails CI: B4 (a partial run exits 7, writes both reports and leaves out the
tab it could not build), U1 (`--version`), U2 (`help`, `--help`, `-h`), U3 (a `collect` with no
jamf-cli exits 1), U4 (`output.latest_copy`), U5 (a failing scheduled run: exit 1, the recorded
cause, one failure card tried) and U8 (`generate --csv-folder` that cannot write the folder exits
7). What no row can stage stays with unit tests:

- Refusing to run as root: no row may run as root. `RootGuardTests` pins which entries are
  refused; no test reaches the exit in the entry point.
- A `collect` that lands nothing: no row can reach a jamf-cli. `ScheduledRunFailureCardTests`
  pins exit 1 and one failure card for a run that reports no source landed. A run judged dead
  (sign-in refused, server unreachable) throws instead: U3 covers a thrown error ending 1, and no
  test takes that throw to its exit code.
- One failure card a day for the same failure: a row only sees the send fail, and a failed send is
  retried. `ScheduledRunFailureCardTests` pins the once-a-day rule.

### What the table does not cover

- `CLIBridge.reportExit` (`CLIBridge.swift:548,696`, the GUI's mapping of a run's exit to a toast):
  changing it turns no row red. Unit tests cover it. The CLI's own exits are the rows' `expect_exit`.
- The inventory CSV export has no CLI command; `NullListSnapshotTests` covers it through
  `CLIBridge.exportInventoryCSV`.
- D1's warning about a link into shared storage: the attribute cannot be staged from a script.
- A tenant. Rows stage cached snapshots; none runs a live jamf-cli collect, and no row can reach an
  installed jamf-cli (the locator finds none in an isolated debug run).
- Needs attention beyond the status file a CLI `generate` writes into an existing `automation/`
  folder (B7, B8); how the app shows the items is the GUI's.

## What the harness guarantees

- A test never launches jamf-cli: under XCTest in a debug build the locator and the Homebrew
  lookup find none, and profile discovery reads no jamf-cli config file. A test that needs one
  injects a stub that is not named `jamf-cli`. A debug CLI run with `JRC_TEST_WORKSPACES_ROOT` set
  (the journey table) gets the same locator and Homebrew answer, and also runs no `launchctl`,
  no SOFA fetch and no start-up bootstrap (`WorkspaceRootStore.isIsolatedTestRun`; the GUI's own
  import and registration are not gated). `IsolatedRunScanTests` names each site that asks. Its
  jamf-cli config file and the other home-relative paths are the row's own, through
  `CFFIXED_USER_HOME`.
- A test never touches the real workspaces root, tick lock, schedule store or run-now markers:
  set `JRC_TEST_WORKSPACES_ROOT` for a workspace root (a debug build reads it), and under
  XCTest every build, a release-configuration one included, gives each test process its own
  workspaces root, Application Support folder, logs home, legacy-cleanup log folder and
  credential-scrub agents folder when none is set.
- Not yet unconditional: eleven other XCTest guards compile only in a debug build (a
  release-configuration test run would take the real path). They are the ones
  `rg -n -B6 'NSClassFromString\("XCTestCase"\)' app/Sources` shows inside `#if DEBUG`: the
  three in `Tick` (`perMacCleanup`, `retireLegacyPlist`, `storedPolicy`), `ExecutableLocator.locate`,
  `JamfCLIInstaller.homebrewLinkedJamfCLI`, `ProfileService.listJamfCLIProfiles` and
  `defaultConfigFileURL`, `LaunchAgentService.launchctl`, `LegacyResidueCleanup.live`,
  `ReportEngine.defaultSOFARefresh` and `WorkspaceStore.defaultManualRefreshWait`. Moving them
  out of `#if DEBUG` is one change, not eleven; until then a release-configuration test build
  is not a supported way to run the suite (its test target does not compile there either).
- `swift test --filter <Suite>` runs one suite. Never run two `swift test` at once in one
  checkout.
- `.githooks/pre-push` runs the CI-parity `swift build --build-tests` once enabled with
  `git config core.hooksPath .githooks`.
- A checkout under an iCloud folder can fail the xctest codesign step; build and test from a
  folder outside iCloud.

## What a test has to prove

A test that cannot fail proves nothing. Before trusting a new test, ask what it does if the
code under it returns nothing: an empty list, nil, 0 or an early return. If it still passes,
rewrite it to assert what the user would see: the figure on the screen, the row in the sheet,
the line in the log. The quiet forms are a loop over rows that turned out empty, `contains` on
text that appears either way, and a nil check on a path that returns nil for every input. When
in doubt, break the code and run the test: it has to fail.

## A failing golden

A golden test fails when the code's output no longer equals a committed expectation
(`GoldenFleetTests`, `YAMLParseCharacterizationTests`, `EnvironmentProfilesGoldenTests`, the
workbook and HTML goldens). Regenerating it, for example with `JRC_UPDATE_PARSE_GOLDENS=1`, writes
whatever the code now produces, so it turns a bug green. Triage first:

1. Run the failing test on the base ref and on the head (`tip-test --filter <Suite>` on each).
2. Fails on the head only: the change moved the output. Run `format-diff` between the two refs.
   A deliberate change gets a CHANGELOG Changed bullet and the golden is regenerated with the
   one-line diff quoted in the commit body. A change nobody meant is a bug: fix the code.
3. Fails on both: the golden is stale, or a live bug has been hiding. Keep the case, rewrite the
   expectation by hand from the source of truth (a captured fixture, a hand computation), and name
   the epic issue when it was a bug.
4. An agent never regenerates a golden to get green; it reports the diff and which case it is.

## Checklist classes held by tests

`ChecklistClassScanTests` holds checklist class 5 (a raw file read outside `BoundedFile`) and the
literal font, color and radius part of class 20 (in `Views/`) as per-file counts in
`ChecklistScanBaselines`. A count above its baseline fails the test. Fix the new site, or add it
to the baseline and say why in the PR body. Class 19 is held the same way by
`PercentFormatTests.testNoPercentageIsPrintedOutsideTheFormatter`. Class 2 stays with review: its
grep cannot tell decoded data from a UI default, and almost every hit lacks a comment.

## Fixture Provenance

The committed fixtures used by the suite are synthetic demo-tenant data, fabricated for
tests. They are safe to commit because they are not production, employer, customer, or
client data, and every identifying value (serials, UDIDs, MACs, IPs, emails, hostnames) is
a clearly synthetic placeholder.

### Scrub checklist

Before committing any refreshed fixture, replace every identifying value:

- Activation Lock bypass codes: blank, always.
- Serial numbers: synthetic, non-Apple-checkable values (`FXTR0001XX` style).
- UDIDs: synthetic (`00008101-FIXTURE0000NNNN` style, or fresh random UUIDs).
- MAC addresses: locally administered synthetic values (`02:00:00:...`).
- IP addresses: TEST-NET ranges only (`203.0.113.x`).
- Phone numbers: 555 exchange only (e.g. `612-555-0147`).
- Emails, domains, hostnames: `example.*` only (e.g. `student01@example.edu`,
  `https://example.jamfcloud.com`).
- Management IDs and similar GUIDs: freshly generated values, never tenant originals.
- Tenant, org, and location names: clearly fictional placeholders.

## What To Keep Out Of Git

Do not commit:

- full demo-workspace histories or raw (unscrubbed) tenant exports
- generated `.xlsx` outputs
- generated chart PNGs
- `.DS_Store`
