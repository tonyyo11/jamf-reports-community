import Foundation
import os
import XCTest
@testable import JamfReports

final class LaunchAgentServiceTests: XCTestCase {
    private let prefix = LaunchAgentWriter.labelPrefix

    func testParseMultiLaunchAgentPreservesMultiTarget() throws {
        let label = "\(prefix).multi.weekday-collect"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/usr/local/bin/jamf-cli",
                "multi",
                "--profiles",
                "alpha,beta",
                "--sequential",
                "--",
                "pro",
                "collect",
            ],
            "StartCalendarInterval": ["Weekday": 1, "Hour": 8, "Minute": 30],
            "Disabled": false,
        ])

        let schedule = LaunchAgentService.parse(plistURL)

        let parsed = try XCTUnwrap(schedule)
        XCTAssertEqual(parsed.launchAgentLabel, label)
        XCTAssertEqual(parsed.profile, "")
        XCTAssertTrue(parsed.isMulti)
        XCTAssertEqual(parsed.multiTarget, MultiTarget(scope: .list(["alpha", "beta"]), sequential: true))
        XCTAssertEqual(parsed.schedule, "Mon 08:30")
        XCTAssertEqual(LaunchAgentWriter.label(for: parsed), label)
    }

    func testParseMultiLaunchAgentDefaultsToAllProfiles() throws {
        let label = "\(prefix).multi.daily-collect"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/usr/local/bin/jamf-cli",
                "multi",
                "--",
                "pro",
                "collect",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": true,
        ])

        let schedule = LaunchAgentService.parse(plistURL)

        XCTAssertEqual(schedule?.profile, "")
        XCTAssertEqual(schedule?.multiTarget, MultiTarget(scope: .all))
        XCTAssertEqual(schedule?.enabled, false)
        XCTAssertEqual(schedule?.next, "—")
    }

    /// The Next Run column sorts by a time, not its text: a schedule carries the time its text
    /// shows, and a dash where the schedule is not enabled has none.
    func testParseCarriesTheNextRunTimeItsTextShows() throws {
        func parsed(disabled: Bool) throws -> Schedule {
            try XCTUnwrap(LaunchAgentService.parse(try writePlist([
                "Label": "\(prefix).multi.sorted-next",
                "ProgramArguments": ["/usr/local/bin/jamf-cli", "multi", "--", "pro", "collect"],
                "StartCalendarInterval": ["Hour": 6, "Minute": 0],
                "Disabled": disabled,
            ])))
        }
        // The clock is read before the parse: read after it, a parse in the last milliseconds
        // before 06:00 would return a time the later read has passed.
        let before = Date()
        let enabled = try parsed(disabled: false)
        let next = try XCTUnwrap(enabled.nextDate)
        XCTAssertEqual(enabled.next, FileDisplay.shortDate(next))
        XCTAssertGreaterThan(next, before)
        XCTAssertLessThanOrEqual(next, before.addingTimeInterval(2 * 86_400), "a daily time")
        let disabled = try parsed(disabled: true)
        XCTAssertNil(disabled.nextDate)
        XCTAssertEqual(disabled.next, "—")
    }

    /// `--profiles` with no usable name is still a list scope: reading it as "all" would run
    /// the schedule against every profile.
    func testParseMultiWithOnlyInvalidProfileNamesIsListScopedNotAll() throws {
        let plistURL = try writePlist([
            "Label": "\(prefix).multi.bad-list",
            "ProgramArguments": [
                "/usr/local/bin/jamf-cli", "multi", "--profiles", " ,\u{7}x",
                "--", "pro", "collect",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))

        XCTAssertEqual(parsed.multiTarget?.scope, .list([]))
    }

    func testParseJRCMultiLaunchAgentPreservesModeAndTarget() throws {
        let label = "\(prefix).multi.full-automation"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/usr/bin/python3",
                "/Applications/JamfReports.app/Contents/Resources/jamf-reports-community.py",
                "multi-launchagent-run",
                "--mode",
                "jamf-cli-full",
                "--workspace-root",
                "/Users/example/Jamf-Reports",
                "--multi-profiles",
                "alpha,beta",
                "--multi-sequential",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let schedule = try XCTUnwrap(LaunchAgentService.parse(plistURL))

        XCTAssertEqual(schedule.launchAgentLabel, label)
        XCTAssertEqual(schedule.profile, "")
        XCTAssertEqual(schedule.mode, .jamfCLIFull)
        XCTAssertEqual(schedule.multiTarget, MultiTarget(scope: .list(["alpha", "beta"]), sequential: true))
        XCTAssertEqual(schedule.profileDisplayLabel, "2 profiles")
    }

    // MARK: - PR-23 T-19: --tiers parsing

    func testParseNativePlistReadsTiersFlag() throws {
        let label = "\(prefix).dummy.tiered-collect"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run",
                "--profile", "dummy",
                "--mode", "jamf-cli-full",
                "--tiers", "refresh,scan",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertEqual(parsed.tiers, [.refresh, .scan])
    }

    /// An imported plist written for the retired csv-assisted mode keeps collecting: it is read
    /// as jamf-cli-full, never the jamf-cli-only default that stops collecting.
    func testParseReadsTheRetiredCSVAssistedModeAsJamfCLIFull() throws {
        let plistURL = try writePlist([
            "Label": "\(prefix).dummy.weekly-csv",
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run", "--profile", "dummy", "--mode", "csv-assisted",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertEqual(parsed.mode, .jamfCLIFull)
        XCTAssertTrue(parsed.retiredCSVAssisted)
    }

    func testParseNativePlistWithoutTiersFlagYieldsNil() throws {
        // Pre-PR-23 plists omit --tiers; parse must yield nil so HeadlessRun.swift
        // applies the all-tiers default.
        let label = "\(prefix).dummy.legacy-collect"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run",
                "--profile", "dummy",
                "--mode", "jamf-cli-full",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertNil(parsed.tiers, "Absent --tiers must parse to nil, not an empty set")
    }

    func testParseTiersDropsUnknownTokensKeepsValid() throws {
        let label = "\(prefix).dummy.mixed-tiers"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run",
                "--profile", "dummy",
                "--mode", "jamf-cli-full",
                "--tiers", "refresh,bogus,inventory",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertEqual(parsed.tiers, [.refresh, .inventory],
                       "Unknown 'bogus' token dropped; valid tiers kept")
    }

    func testParseTiersAllUnknownFallsBackToNil() throws {
        // If every token is unrecognizable (corruption / cross-version
        // rename), treat the flag as absent rather than yielding an empty
        // set — an empty set would silently collect nothing.
        let label = "\(prefix).dummy.garbage-tiers"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run",
                "--profile", "dummy",
                "--mode", "jamf-cli-full",
                "--tiers", "xxx,yyy",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertNil(parsed.tiers)
    }

    // MARK: - --exclude-profiles round trip (was write-only; parse dropped it)

    func testParseReadsExcludeProfilesFromMultiPlist() throws {
        let label = "\(prefix).multi.exclude-round-trip"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run",
                "--profile", "alpha",
                "--mode", "jamf-cli-full",
                "--all-profiles",
                "--exclude-profiles", "dummy,sandbox",
            ],
            "StartCalendarInterval": ["Hour": 7, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertEqual(parsed.excludedProfiles, ["dummy", "sandbox"],
                       "parse must read --exclude-profiles back from a multi plist")
    }

    func testExcludeProfilesAbsentFlagYieldsNil() throws {
        let label = "\(prefix).multi.no-exclusions"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run",
                "--profile", "alpha",
                "--mode", "jamf-cli-full",
                "--all-profiles",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let parsed = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertNil(parsed.excludedProfiles, "Absent --exclude-profiles must parse to nil, not an empty array")
    }

    func testScheduleFormKeepsBaseProfileForMultiTarget() {
        // The form's profile-target picker collapsed to single/all in 2.8.0
        // (ScheduleRecord.allProfiles is a Bool — the native runner never
        // honoured a filter or explicit list); this pins the surviving path.
        var form = ScheduleFormState(defaultProfile: "alpha")
        form.name = "Weekly Multi"
        form.profileMode = .all
        form.mode = .jamfCLIFull

        let schedule = form.toSchedule()

        XCTAssertTrue(schedule.isMulti)
        XCTAssertEqual(schedule.profile, "alpha")
        XCTAssertEqual(schedule.mode, .jamfCLIFull)
        XCTAssertEqual(schedule.multiTarget, MultiTarget(scope: .all))
        XCTAssertEqual(LaunchAgentWriter.label(for: schedule), "\(prefix).multi.weekly-multi")
    }

    func testLaunchAgentLogTailParsesAnyExitCode() throws {
        let logURL = try writeLog("[info] started\n[info] exit 127 after 4s\n")

        let tail = LaunchAgentService.parseLogTail(from: logURL)

        XCTAssertEqual(tail.exitCode, 127)
        XCTAssertFalse(tail.hasFailureMarker)
        XCTAssertEqual(RunFooter.parse("[info] exit -1 after 0s")?.exitCode, -1)
        XCTAssertEqual(RunFooter.parse("[info] exit 2 after 0s")?.exitCode, 2)
    }

    /// A run killed before its footer: a relayed line that reads exactly like one is not it.
    func testLaunchAgentLogTailReadsTheFooterFromTheLastLineOnly() throws {
        let logURL = try writeLog("[info] exit 0 after 1s\n[info] collecting computers\n")
        XCTAssertNil(LaunchAgentService.parseLogTail(from: logURL).exitCode)
    }

    func testLaunchAgentLogTailDetectsMultiFailureMarkers() throws {
        let logURL = try writeLog("[fail] beta\nError: multi-profile run failed for: beta\n")

        let tail = LaunchAgentService.parseLogTail(from: logURL)

        XCTAssertTrue(tail.hasFailureMarker)
    }

    func testAWarningThatQuotesAMarkerIsNotAFailure() throws {
        let warned = try writeLog(
            "[warn] 1 date in 'Last error: [fail]' has a two-digit year and was not read\n")
        XCTAssertFalse(LaunchAgentService.parseLogTail(from: warned).hasFailureMarker)
        for marker in ["  [fail] Sheet: x", "[error] x", "[fatal] x", "Error: x", "Traceback:"] {
            let log = try writeLog(marker + "\n[info] after\n")
            XCTAssertTrue(LaunchAgentService.parseLogTail(from: log).hasFailureMarker, marker)
        }
    }

    func testParseMultiLaunchAgentReadsAggregateStatusFailure() throws {
        let label = "\(prefix).multi.failed-\(UUID().uuidString.lowercased())"
        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/JamfReports/\(label)", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: logDir) }

        let statusURL = logDir.appendingPathComponent("status.json")
        let status: [String: Any] = [
            "command": "multi-launchagent-run",
            "success": false,
            "finished_at": "2026-05-02T12:00:00Z",
            "results": [
                ["profile": "alpha", "success": true],
                ["profile": "beta", "success": false, "error": "failed"],
            ],
        ]
        let statusData = try JSONSerialization.data(withJSONObject: status, options: [.sortedKeys])
        try statusData.write(to: statusURL)

        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/usr/bin/python3",
                "/Applications/JamfReports.app/Contents/Resources/jamf-reports-community.py",
                "multi-launchagent-run",
                "--mode",
                "jamf-cli-full",
                "--workspace-root",
                "/Users/example/Jamf-Reports",
                "--status-file",
                statusURL.path,
            ],
            "StandardOutPath": logDir.appendingPathComponent("stdout.log").path,
            "StandardErrorPath": logDir.appendingPathComponent("stderr.log").path,
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let schedule = try XCTUnwrap(LaunchAgentService.parse(plistURL))

        XCTAssertEqual(schedule.lastStatus, .fail)
        XCTAssertEqual(schedule.profile, "")
        // The Last Run column sorts by this time, which is the one its text shows.
        let finished = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-05-02T12:00:00Z"))
        XCTAssertEqual(schedule.lastDate, finished)
        XCTAssertEqual(schedule.last, FileDisplay.shortDate(finished))
    }

    // MARK: - Partial-status detection (PR-8 follow-up)
    //
    // `parse(plistURL)` is the production path that populates `Schedule.lastStatus`.
    //
    // Workspace scaffolding uses the `JRC_TEST_WORKSPACES_ROOT` env override
    // (DEBUG-gated in `ProfileService.workspacesRoot()`) to redirect the
    // workspace lookup to a tmp dir — without it, the test would write into
    // the user's real `~/Jamf-Reports/` and pollute live data.

    func testPartialLogMarkerReadsPartial() throws {
        let scaffold = try makePartialStatusScaffold(
            profile: "dummy", timestamp: "20260516-143000",
            logText: "[partial] 1 source(s) did not land\n[info] exit 0 after 5s\n")
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .partial)
    }

    func testPlantedSummaryFileCannotHidePartialMarker() throws {
        let scaffold = try makePartialStatusScaffold(
            profile: "dummy", timestamp: "20260516-144500",
            logText: "[partial] 1 source(s) did not land\n[info] exit 0 after 5s\n",
            plantedSummary: #"{"status":"ok"}"#)
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .partial)
    }

    func testPlantedPartialSummaryDoesNotMakeACleanRunPartial() throws {
        let scaffold = try makePartialStatusScaffold(
            profile: "dummy", timestamp: "20260516-145500",
            logText: "[info] exit 0 after 5s\n", plantedSummary: #"{"status":"partial"}"#)
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .ok)
    }

    func testPartialLogMarkerWinsOverSuccessfulStatusFile() throws {
        let scaffold = try writeSheetFailuresStatusScaffold(
            success: true, sheetFailures: nil,
            logText: "[partial] 1 source(s) did not land\n[info] exit 0 after 5s\n")
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .partial)
    }

    /// `outcome` is read first; a skip without `refused` and an unknown word keep today's rules.
    func testOutcomeIsReadFirstAndFallsBackOtherwise() throws {
        let cases: [(Bool, Int?, Bool, String?, Schedule.LastStatus)] = [
            (false, nil, false, "failed", .fail),
            (true, nil, false, "partial", .partial),
            (true, nil, false, "ok", .ok),
            (true, nil, true, "skipped", .warn),
            (true, nil, false, "skipped", .ok),
            (true, 2, false, "later", .partial),
            (false, nil, false, "later", .fail),
        ]
        for (success, sheets, refused, outcome, expected) in cases {
            let scaffold = try writeSheetFailuresStatusScaffold(
                success: success, sheetFailures: sheets, refused: refused, outcome: outcome)
            defer { scaffold.cleanup() }
            let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
            XCTAssertEqual(schedule.lastStatus, expected, "\(outcome ?? "nil") refused \(refused)")
        }
    }

    func testCleanLogWithSuccessfulStatusFileReadsOk() throws {
        let scaffold = try writeSheetFailuresStatusScaffold(
            success: true, sheetFailures: nil, logText: "[info] exit 0 after 5s\n")
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .ok)
    }

    func testCheckSummaryFileReturnsFalseForMultiLogs() throws {
        // Multi-profile logs live under ~/Library/Logs/JamfReports/<label>/,
        // not in a per-profile workspace. The check must short-circuit on
        // isMulti=true regardless of any summary file at the workspace path.
        let label = "\(prefix).multi.partial-mp-\(UUID().uuidString.lowercased())"
        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/JamfReports/\(label)", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: logDir) }

        let stdoutURL = logDir.appendingPathComponent("stdout.log")
        try "[info] exit 0 after 1s\n".write(to: stdoutURL, atomically: true, encoding: .utf8)

        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/usr/local/bin/jamf-cli",
                "multi",
                "--",
                "pro",
                "collect",
            ],
            "StandardOutPath": stdoutURL.path,
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        let schedule = try XCTUnwrap(LaunchAgentService.parse(plistURL))
        XCTAssertFalse(schedule.lastStatus == .partial,
                       "Multi-profile logs must never report .partial via summary-file lookup")
    }

    func testCheckSummaryFileReturnsFalseWhenSummaryAbsent() throws {
        // No summary file is written. The log has exit 0 and no [partial]
        // marker — fallback chain must report .ok, not .partial.
        let scaffold = try makePartialStatusScaffold(
            profile: "dummy",
            timestamp: "20260516-150000",
            logText: "[info] exit 0 after 5s\n"
        )
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .ok,
                       "Absent summary.json must not synthesize a .partial status")
    }

    /// Test scaffold for the log-marker and planted-summary tests.
    /// Creates a temp `JRC_TEST_WORKSPACES_ROOT`, a `<root>/<profile>/`
    /// workspace, the `automation/logs/<ts>.log` log file, optionally the
    /// `snapshots/computers/summaries/summary_<ts>.json` sibling, and the
    /// LaunchAgent plist that points `StandardOutPath` at the log.
    private struct PartialStatusScaffold {
        let plistURL: URL
        let cleanup: () -> Void
    }

    private func makePartialStatusScaffold(
        profile: String,
        timestamp: String,
        logText: String,
        plantedSummary: String? = nil
    ) throws -> PartialStatusScaffold {
        let workspacesRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Partial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspacesRoot, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)

        let workspace = workspacesRoot.appendingPathComponent(profile, isDirectory: true)
        let logsDir = workspace
            .appendingPathComponent("automation", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        let summariesDir = workspace
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent("computers", isDirectory: true)
            .appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)

        let logURL = logsDir.appendingPathComponent("\(timestamp).log")
        try logText.write(to: logURL, atomically: true, encoding: .utf8)

        if let plantedSummary {
            try Data(plantedSummary.utf8)
                .write(to: summariesDir.appendingPathComponent("summary_\(timestamp).json"))
        }

        let label = "\(prefix).\(profile).partial-\(UUID().uuidString.lowercased())"
        let plistURL = try writePlist([
            "Label": label,
            "ProgramArguments": [
                "/usr/bin/python3",
                "/Applications/JamfReports.app/Contents/Resources/jamf-reports-community.py",
                "launchagent-run",
            ],
            "StandardOutPath": logURL.path,
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ])

        return PartialStatusScaffold(plistURL: plistURL) {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: workspacesRoot)
        }
    }

    // MARK: - sheet_failures → .partial (the `.partial` branch used to be dead
    // code because `runStatus?.success` short-circuited before it could run)

    func testLastStatusIsPartialWhenSuccessTrueWithSheetFailures() throws {
        let scaffold = try writeSheetFailuresStatusScaffold(success: true, sheetFailures: 2)
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .partial)
    }

    func testLastStatusIsWarnForARefusedRun() throws {
        let scaffold = try writeSheetFailuresStatusScaffold(
            success: true, sheetFailures: 0, refused: true)
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .warn, "exit 0 from a refusal is not a success")
    }

    func testLastStatusIsOkWhenSuccessTrueWithZeroSheetFailures() throws {
        let scaffold = try writeSheetFailuresStatusScaffold(success: true, sheetFailures: 0)
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .ok)
    }

    func testLastStatusIsFailWhenSuccessFalseRegardlessOfSheetFailures() throws {
        let scaffold = try writeSheetFailuresStatusScaffold(success: false, sheetFailures: 3)
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .fail)
    }

    func testLastStatusIsOkWhenSheetFailuresKeyAbsent() throws {
        // Status files written before `sheet_failures` existed — back-compat.
        let scaffold = try writeSheetFailuresStatusScaffold(success: true, sheetFailures: nil)
        defer { scaffold.cleanup() }

        let schedule = try XCTUnwrap(LaunchAgentService.parse(scaffold.plistURL))
        XCTAssertEqual(schedule.lastStatus, .ok)
    }

    private struct SheetFailuresScaffold {
        let plistURL: URL
        let cleanup: () -> Void
    }

    /// Writes a single-profile `status.json` at the DEFAULT
    /// `<workspace>/automation/<label>_status.json` path (no `--status-file`
    /// override), so `lastStatus` is exercised through the real production
    /// path rather than the private function directly.
    private func writeSheetFailuresStatusScaffold(
        success: Bool,
        sheetFailures: Int?,
        refused: Bool = false,
        outcome: String? = nil,
        logText: String? = nil
    ) throws -> SheetFailuresScaffold {
        let profile = "dummy"
        let workspacesRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-SheetFailures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspacesRoot, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)

        let automation = workspacesRoot
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("automation", isDirectory: true)
        try FileManager.default.createDirectory(at: automation, withIntermediateDirectories: true)

        let label = "\(prefix).\(profile).sheet-failures-\(UUID().uuidString.lowercased())"
        var status: [String: Any] = ["success": success, "finished_at": "2026-07-27T12:00:00Z"]
        if let sheetFailures { status["sheet_failures"] = sheetFailures }
        if refused { status["refused"] = true }
        if let outcome { status["outcome"] = outcome }
        let statusData = try JSONSerialization.data(withJSONObject: status)
        try statusData.write(to: automation.appendingPathComponent("\(label)_status.json"))

        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run",
                "--profile", profile,
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
            "Disabled": false,
        ]
        if let logText {
            let logs = automation.appendingPathComponent("logs", isDirectory: true)
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let logURL = logs.appendingPathComponent("20260727-120000.log")
            try logText.write(to: logURL, atomically: true, encoding: .utf8)
            plist["StandardOutPath"] = logURL.path
        }
        let plistURL = try writePlist(plist)

        return SheetFailuresScaffold(plistURL: plistURL) {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: workspacesRoot)
        }
    }

    // MARK: - Archive redaction (scrub secret args before archiving a plist)

    func testRedactedPlistDataScrubsNotifyWebhook() throws {
        let url = try writePlist([
            "Label": "\(prefix).dummy.notify-sched",
            "ProgramArguments": [
                "/usr/local/bin/jamf-cli-reports", "launchagent-run",
                "--mode", "snapshot-only",
                "--notify", "https://example.webhook.office.com/secret-token-xyz",
            ],
        ])
        let data = try XCTUnwrap(
            LaunchAgentService.redactedPlistData(try Data(contentsOf: url)),
            "a plist carrying --notify must be redacted, not copied verbatim")
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any])
        let args = try XCTUnwrap(plist["ProgramArguments"] as? [String])
        XCTAssertFalse(args.contains { $0.contains("secret-token") },
                       "the webhook URL must not survive into the archive copy")
        let notifyIdx = try XCTUnwrap(args.firstIndex(of: "--notify"))
        XCTAssertEqual(args[notifyIdx + 1], "<redacted-on-archive>")
        XCTAssertTrue(args.contains("snapshot-only"), "non-secret args are preserved")
    }

    /// The `=` form, a `zsh -c` string and an environment value carry the webhook as well.
    func testRedactedPlistDataScrubsEveryFormTheWebhookCanTake() throws {
        let url = "https://example.webhook.office.com/secret-token-xyz"
        let relay = "https://example.org/hook/secret-token"
        let teamsConnector = "https://outlook.office.com/webhook/aaaa@bbbb/IncomingWebhook/secret-token"
        let forms: [[String: Any]] = [
            ["ProgramArguments": ["/bin/app", "--notify=\(url)", "--mode", "snapshot-only"]],
            ["ProgramArguments": ["/bin/app", "--notify=https://example.org/hook"]],
            ["ProgramArguments": ["/bin/zsh", "-c", "/bin/app --notify \(url) --mode x"]],
            ["ProgramArguments": ["/bin/app"], "EnvironmentVariables": ["JRC_NOTIFY": url]],
            // A host the app does not know: the flag and a URL value are the evidence.
            ["ProgramArguments": ["/bin/zsh", "-c", "/bin/app --notify \(relay) --mode x"]],
            ["ProgramArguments": ["/bin/zsh", "-c", "/bin/app --notify='\(relay)'"]],
            ["ProgramArguments": ["/bin/app"], "EnvironmentVariables": ["JRC_NOTIFY": relay]],
            ["ProgramArguments": ["/bin/zsh", "-c", "/bin/app --notify \(teamsConnector)"]],
            // One member that is not a string leaves the rest redacted.
            ["ProgramArguments": ["/bin/app", 7, "--notify=\(relay)"]],
            ["ProgramArguments": ["/bin/app"],
             "EnvironmentVariables": ["N": 1, "JRC_NOTIFY": relay]],
        ]
        for (n, form) in forms.enumerated() {
            let file = try writePlist(
                (["Label": "\(prefix).dummy.form\(n)"] as [String: Any]).merging(form) { $1 })
            let data = try XCTUnwrap(
                LaunchAgentService.redactedPlistData(try Data(contentsOf: file)), "form \(n)")
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains("secret-token"), "form \(n)")
            XCTAssertFalse(text.contains("example.org"), "form \(n)")
            XCTAssertNil(LaunchAgentService.redactedPlistData(data), "form \(n) is clean once redacted")
        }
        let file = try writePlist([
            "Label": "\(prefix).dummy.eq", "ProgramArguments": ["/bin/app", "--notify=\(url)", "--mode", "x"],
        ])
        let data = try XCTUnwrap(LaunchAgentService.redactedPlistData(try Data(contentsOf: file)))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any])
        XCTAssertEqual(
            plist["ProgramArguments"] as? [String],
            ["/bin/app", "--notify=" + LaunchAgentService.redactedArgPlaceholder, "--mode", "x"])
    }

    /// A copy already redacted is not a change, so a sweep of a shared archive folder that leaves
    /// its files in place rewrites and logs nothing on the next wake.
    func testRedactedPlistDataReturnsNilWhenAlreadyRedacted() throws {
        let url = try writePlist([
            "Label": "\(prefix).dummy.notify-sched",
            "ProgramArguments": [
                "/usr/local/bin/jamf-cli-reports", "--notify", "<redacted-on-archive>",
            ],
        ])
        XCTAssertNil(LaunchAgentService.redactedPlistData(try Data(contentsOf: url)))
    }

    func testRedactedPlistDataReturnsNilWhenNoSecret() throws {
        let url = try writePlist([
            "Label": "\(prefix).dummy.plain-sched",
            "ProgramArguments": [
                "/usr/local/bin/jamf-cli-reports", "launchagent-run",
                "--mode", "snapshot-only",
            ],
        ])
        XCTAssertNil(LaunchAgentService.redactedPlistData(try Data(contentsOf: url)),
                     "a plist with no secret args is copied verbatim (nil = no redaction)")
    }

    private func writePlist(_ plist: [String: Any]) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("agent.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return url
    }

    private func writeLog(_ text: String) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("stdout.log")
        try text.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return url
    }

}

/// `archiveAndRemove`'s removal rule (W9 R5): a plist goes only after its archive copy is on
/// disk and launchd confirms the job is gone, never through a link. launchctl is injected.
final class ArchiveAndRemoveRuleTests: XCTestCase {
    private var base: URL!
    private var agents: URL { base.appendingPathComponent("LaunchAgents", isDirectory: true) }
    private var archive: URL { base.appendingPathComponent("support/archived-launchagents") }
    private let label = "\(LaunchAgentWriter.labelPrefix).alpha.daily-report"
    private let webhook = "https://example.webhook.office.com/secret-token-xyz"
    private let calls = OSAllocatedUnfairLock(initialState: [String]())

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-rule-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        chmod(agents.path, 0o700)
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    private func plist(
        _ label: String? = nil, notify: Bool = false, extra: [String: Any] = [:]
    ) throws -> URL {
        let label = label ?? self.label
        var args = ["/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run"]
        if notify { args += ["--notify", webhook] }
        let url = agents.appendingPathComponent("\(label).plist")
        var dict: [String: Any] = ["Label": label, "ProgramArguments": args]
        dict.merge(extra) { $1 }
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            .write(to: url)
        return url
    }

    /// `archiveAndRemove` with launchctl answering `bootout` and `print` (nil: the bound fired).
    private func remove(
        _ labels: [String]? = nil, bootout: Int32?, print: Int32? = 113,
        onBootout: @escaping @Sendable () -> Void = {},
        accept: (Data) -> Bool = { _ in true },
        now: () -> Date = Date.init
    ) -> LaunchAgentService.ConsolidationRemovalResult {
        let calls = calls
        return LaunchAgentService.archiveAndRemove(
            labels: labels ?? [label], includingManaged: true, in: agents, archiveDir: archive,
            bootout: { label in
                calls.withLock { $0.append("bootout \(label)") }
                onBootout()
                return bootout
            },
            loadedState: { label in
                calls.withLock { $0.append("print \(label)") }
                return print
            },
            accept: accept, now: now)
    }

    private func archived() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: archive.path)) ?? []
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1) & 0o7777
    }

    func testABootedOutJobIsRemovedAndArchivedOwnerOnly() throws {
        let url = try plist()
        let result = remove(bootout: 0)
        XCTAssertEqual(result.removed, [label])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(archived().count, 1)
        XCTAssertEqual(try mode(archive), 0o700)
        XCTAssertEqual(try mode(archive.appendingPathComponent(archived()[0])), 0o600)
        XCTAssertEqual(calls.withLock { $0 }, ["bootout \(label)"], "no print after a bootout 0")
    }

    func testAFailedBootoutOfAJobLaunchdDoesNotHaveIsRemoved() throws {
        let url = try plist()
        let result = remove(bootout: 5, print: 113)
        XCTAssertEqual(result.removed, [label])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAFailedBootoutOfAJobStillLoadedKeepsThePlist() throws {
        let url = try plist()
        for answer: Int32? in [0, 5, nil] {
            let result = remove(bootout: 5, print: answer)
            XCTAssertEqual(result.rejected, [label], "print \(String(describing: answer))")
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertEqual(archived().count, 1, "a kept attempt reuses the copy already archived")
    }

    /// `launchctl print gui/<uid>/<label>` says nothing about another session type's domain.
    func testAPlistLimitedToAnotherSessionTypeIsKept() throws {
        for value: Any in ["Background", ["Aqua", "LoginWindow"]] {
            let url = try plist(extra: ["LimitLoadToSessionType": value])
            let result = remove(bootout: 0)
            XCTAssertEqual(result.rejected, [label], "\(value)")
            XCTAssertTrue(result.causes[label]?.contains("LimitLoadToSessionType") == true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertEqual(calls.withLock { $0 }, [])
    }

    func testAPlistLimitedToAquaIsRetired() throws {
        for value: Any in ["Aqua", ["Aqua"]] {
            let url = try plist(extra: ["LimitLoadToSessionType": value])
            XCTAssertEqual(remove(bootout: 0).removed, [label], "\(value)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    /// The file at the name is replaced (same bytes, another inode) between the bootout and the
    /// unlink: the file removed must be the one read.
    func testAFileSwappedInAfterTheReadIsNotRemoved() throws {
        let url = try plist()
        let bytes = try Data(contentsOf: url)
        let staged = agents.appendingPathComponent("staged.tmp")
        let result = remove(bootout: 0, onBootout: {
            try? bytes.write(to: staged)
            _ = rename(staged.path, url.path)
        })
        XCTAssertEqual(result.rejected, [label])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testAHardLinkedPlistIsRefused() throws {
        let url = try plist()
        let other = base.appendingPathComponent("other-link.plist")
        XCTAssertEqual(link(url.path, other.path), 0)
        let result = remove(bootout: 0)
        XCTAssertEqual(result.rejected, [label])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(calls.withLock { $0 }, [])
    }

    func testEachKeptPlistNamesTheCauseItHit() throws {
        try plist()
        XCTAssertTrue(remove(bootout: nil).causes[label]?.contains("timed out") == true)
        XCTAssertTrue(remove(bootout: 5, print: 0).causes[label]?.contains("did not confirm")
            == true)
        let other = try plist("\(LaunchAgentWriter.labelPrefix).beta.weekly")
        try FileManager.default.removeItem(at: agents.appendingPathComponent("\(label).plist"))
        try FileManager.default.moveItem(
            at: other, to: agents.appendingPathComponent("\(label).plist"))
        XCTAssertTrue(remove(bootout: 0).causes[label]?.contains("Label") == true)
    }

    /// An archive copy of other bytes already at this second's name: the next name is taken.
    func testACopyOfOtherBytesAtTheSameStampTakesASuffixedName() throws {
        try plist()
        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let stamp = formatter.string(from: fixed)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data("other".utf8).write(
            to: archive.appendingPathComponent("\(label).\(stamp).plist"))
        let result = remove(bootout: 0, now: { fixed })
        XCTAssertEqual(result.removed, [label])
        XCTAssertEqual(Set(archived()), ["\(label).\(stamp).plist", "\(label).\(stamp)-2.plist"])
    }

    func testAnEarlierArchiveCopyWithTheSameBytesIsReused() throws {
        let url = try plist()
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: url, to: archive.appendingPathComponent("\(label).2020-01-01_000000.plist"))
        let result = remove(bootout: 0)
        XCTAssertEqual(result.removed, [label])
        XCTAssertEqual(archived().count, 1)
    }

    func testABootoutThatTimedOutKeepsThePlistWithoutAskingPrint() throws {
        let url = try plist()
        let result = remove(bootout: nil, print: 113)
        XCTAssertEqual(result.rejected, [label])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(calls.withLock { $0 }, ["bootout \(label)"])
    }

    /// The link points at a plist in the same folder, so only the no-follow read refuses it.
    func testALinkAtThePlistNameIsNeitherFollowedNorRemoved() throws {
        let target = agents.appendingPathComponent("elsewhere.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "ProgramArguments": ["/bin/true"]],
            format: .xml, options: 0).write(to: target)
        let link = agents.appendingPathComponent("\(label).plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let result = remove(bootout: 0)
        XCTAssertEqual(result.rejected, [label])
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(archived(), [])
        XCTAssertEqual(calls.withLock { $0 }, [], "nothing is booted out")
    }

    func testALaunchAgentsFolderThatIsALinkIsNotEntered() throws {
        let real = base.appendingPathComponent("RealAgents", isDirectory: true)
        try FileManager.default.moveItem(at: agents, to: real)
        try FileManager.default.createSymbolicLink(at: agents, withDestinationURL: real)
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "ProgramArguments": ["/bin/true"]],
            format: .xml, options: 0).write(to: real.appendingPathComponent("\(label).plist"))
        let result = remove(bootout: 0)
        XCTAssertEqual(result.rejected, [label])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: real.appendingPathComponent("\(label).plist").path))
        XCTAssertEqual(archived(), [])
        XCTAssertEqual(calls.withLock { $0 }, [])
    }

    func testAnArchiveFolderThatIsALinkKeepsThePlist() throws {
        let url = try plist()
        let elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: archive, withDestinationURL: elsewhere)
        let result = remove(bootout: 0)
        XCTAssertEqual(result.rejected, [label])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
        XCTAssertEqual(calls.withLock { $0 }, [], "no bootout without an archive copy")
    }

    func testAPlistChangedAfterItWasArchivedIsKept() throws {
        let url = try plist()
        let result = remove(bootout: 0, onBootout: { try? Data("changed".utf8).write(to: url) })
        XCTAssertEqual(result.rejected, [label])
        XCTAssertEqual(try Data(contentsOf: url), Data("changed".utf8))
    }

    /// The folder held is swapped for another holding the same bytes: nothing there is removed.
    func testAFolderSwappedAfterItWasOpenedIsLeftAlone() throws {
        let url = try plist()
        let bytes = try Data(contentsOf: url)
        let agents = agents
        let moved = base.appendingPathComponent("LaunchAgents-held", isDirectory: true)
        let result = remove(bootout: 0, onBootout: {
            try? FileManager.default.moveItem(at: agents, to: moved)
            try? FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
            try? bytes.write(to: url)
        })
        XCTAssertEqual(result.rejected, [label])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testAPlistWhoseLabelIsNotItsNameIsKept() throws {
        let url = try plist("\(LaunchAgentWriter.labelPrefix).beta.weekly")
        let renamed = agents.appendingPathComponent("\(label).plist")
        try FileManager.default.moveItem(at: url, to: renamed)
        let result = remove(bootout: 0)
        XCTAssertEqual(result.rejected, [label])
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))
    }

    func testTheTickersOwnLabelIsNeverRemoved() throws {
        let url = try plist(AutomationHealth.tickerLabel)
        let result = remove([AutomationHealth.tickerLabel], bootout: 0)
        XCTAssertEqual(result.rejected, [AutomationHealth.tickerLabel])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(calls.withLock { $0 }, [])
    }

    func testAPlistTheCallerDeclinesIsLeftAsItIs() throws {
        let url = try plist()
        let result = remove(bootout: 0, accept: { _ in false })
        XCTAssertEqual(result.declined, [label])
        XCTAssertEqual(result.rejected, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(archived(), [])
        XCTAssertEqual(calls.withLock { $0 }, [])
    }

    func testANotifyWebhookIsRedactedInTheArchiveAndTheLabelNamed() throws {
        try plist(notify: true)
        let result = remove(bootout: 0)
        XCTAssertEqual(result.notifyLabels, [label])
        let data = try Data(contentsOf: archive.appendingPathComponent(archived()[0]))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret-token-xyz"))
        let copy = try PropertyListSerialization.propertyList(from: data, format: nil)
        let args = (copy as? [String: Any])?["ProgramArguments"] as? [String]
        XCTAssertEqual(args?.last, LaunchAgentService.redactedArgPlaceholder)
    }
}
