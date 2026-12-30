import Foundation
import XCTest
@testable import JamfReports

/// The once-a-day collect skip and the tick: a scheduled run or a catch-up always runs, and each
/// source's own cadence limits what it refetches. A real collect through a stand-in CLI, so the
/// daily summary the skip reads is a real one.
final class TickDailyGuardTests: XCTestCase {
    private let profile = "dailyguard"
    nonisolated(unsafe) private var root: URL!
    private var workspace: URL {
        root.appendingPathComponent("Jamf-Reports/\(profile)", isDirectory: true)
    }
    private var callLog: URL { root.appendingPathComponent("calls.log") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("daily-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
        try "jamf_cli:\n  profile: \(profile)\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    /// Logs each call; two Macs from the inventory and security reports (and one from Jamf
    /// School), which is what the daily summary is built from; everything else empty.
    private func standIn() throws -> URL {
        let url = root.appendingPathComponent("stand-in-cli")
        let logins = #"[{"name": "dailyguard", "url": "https://jamf.example.invalid", "#
            + #""auth-method": "oauth2"}]"#
        let computers = #"[{"id":"1","general":{"name":"Mac-1"}},"#
            + #"{"id":"2","general":{"name":"Mac-2"}}]"#
        let security = #"[{"section":"summary","data":{"total_devices":2,"#
            + #""filevault_encrypted":1,"gatekeeper_enabled":2,"sip_enabled":2,"#
            + #""firewall_enabled":2}}]"#
        let school = #"[{"udid":"a","os":"macOS 15.7","serialNumber":"S1"}]"#
        try """
        #!/bin/sh
        echo "$*" >> "\(callLog.path)"
        case "$*" in
          *"config list"*) echo '\(logins)'; exit 0 ;;
          *"school devices list"*) echo '\(school)'; exit 0 ;;
          *"computers list"*) echo '\(computers)'; exit 0 ;;
          *"report security"*) echo '\(security)'; exit 0 ;;
          *) echo '[]'; exit 0 ;;
        esac
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func schedule(_ mode: Schedule.RunMode = .jamfCLIFull) -> Schedule {
        Schedule(
            name: "nightly", profile: profile, schedule: "Daily 23:58", cadence: "daily",
            mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.nightly.dailyguard")
    }

    /// The tick's own `perform`, which decides whether the once-a-day skip applies.
    private func perform(_ run: TickScheduler.DueRun) async throws -> ScheduleRunOutcome {
        let env = TickEnvironment(
            lock: TickLock(url: root.appendingPathComponent(".tick.lock")),
            blockedURL: root.appendingPathComponent(".tick.blocked"),
            stateURL: root.appendingPathComponent("tick-state.json"),
            markerDir: root.appendingPathComponent("markers"),
            scheduleStore: ScheduleStore(), profiles: { [] })
        return try await withStandIn { await env.perform(run) }
    }

    private func withStandIn<T: Sendable>(_ body: @Sendable () async -> T) async throws -> T {
        let stub = try standIn()
        let probe = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { nil }
        defer { JamfCLIInstaller.installedVersionProbe = probe }
        ProfileAuthMethod.invalidateCache()
        return await ExecutableLocator.$standIn.withValue(stub) { await body() }
    }

    private func sourceCalls() -> [String] {
        ((try? String(contentsOf: callLog, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
            .filter { !$0.contains("config list") && !$0.contains("--version") }
    }

    /// Moves every source's last-fetch time back, as `seconds` passing would.
    private func age(by seconds: TimeInterval) throws {
        let then = ISO8601Time.string(Date().addingTimeInterval(-seconds))
        let files = try FileManager.default.contentsOfDirectory(
            at: try WorkspacePaths.stateDir(for: profile), includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "last" {
            try then.write(to: file, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.removeItem(at: callLog)
    }

    private func todaysSummary() throws -> URL {
        let day = SummaryJSONParser.dateFormatter.string(from: Date())
        return try WorkspacePaths.summariesDir(for: profile)
            .appendingPathComponent("summary_\(day).json")
    }

    private func forgetFetch(of source: String) throws {
        try FileManager.default.removeItem(
            at: try WorkspacePaths.stateDir(for: profile)
                .appendingPathComponent("\(source).last"))
    }

    /// A continuation that finishes today writes today's summary; that night's own fire, a day of
    /// data later, must still collect.
    func testAFireAfterItsOwnContinuationStillCollects() async throws {
        _ = try await perform(.init(schedule: schedule(), reason: .fire))
        try FileManager.default.removeItem(at: try todaysSummary())  // that was yesterday's part
        try age(by: 50 * 60)
        try forgetFetch(of: "security")
        let split = SplitDay(
            day: Calendar.current.startOfDay(for: Date()),
            profiles: ["": .init(planned: ["security"], left: ["security"],
                                 lastFinished: Date())],
            failed: false)
        _ = try await perform(.init(
            schedule: schedule(), reason: .continuation, continuing: split))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try todaysSummary().path),
                      "precondition: the continuation wrote today's summary")

        try age(by: 23 * 3600)
        _ = try await perform(.init(schedule: schedule(), reason: .fire))
        XCTAssertFalse(sourceCalls().isEmpty, "the night's own fire fetched nothing")
    }

    /// A 23:58 schedule that started at 00:02 starts 23:59 the same date.
    func testAFireAfterALateStartedFireStillCollects() async throws {
        _ = try await perform(.init(schedule: schedule(), reason: .fire))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try todaysSummary().path),
                      "precondition: the first fire wrote today's summary")

        try age(by: 23 * 3600 + 57 * 60)
        _ = try await perform(.init(schedule: schedule(), reason: .fire))
        XCTAssertFalse(sourceCalls().isEmpty, "the second fire of the date fetched nothing")
    }

    /// A manual collect earlier in the day: the scheduled run still runs, and fetches only what
    /// is due.
    func testAScheduledRunAfterASameDayManualCollectRefetchesOnlyWhatIsDue() async throws {
        for reason in [TickScheduler.Reason.fire, .catchUp] {
            _ = try await perform(.init(schedule: schedule(), reason: .runNow))
            try? FileManager.default.removeItem(at: callLog)
            try forgetFetch(of: "security")
            _ = try await perform(.init(schedule: schedule(), reason: reason))
            let calls = sourceCalls()
            XCTAssertTrue(calls.contains { $0.contains("report security") },
                          "\(reason): the due source was not fetched: \(calls)")
            XCTAssertFalse(calls.contains { $0.contains("computers list") },
                           "\(reason): a fresh source was refetched: \(calls)")
        }
    }

    /// `--scheduled-run`, started by a scheduler of the admin's own, is a scheduled run too.
    func testAScheduledRunFromOutsideAfterASameDayCollectRefetchesOnlyWhatIsDue() async throws {
        _ = try await perform(.init(schedule: schedule(), reason: .runNow))
        try? FileManager.default.removeItem(at: callLog)
        try forgetFetch(of: "security")
        let nightly = schedule()
        let lock = TickLock(url: root.appendingPathComponent(".tick.lock"))

        let outcome = try await withStandIn {
            await runScheduleExclusively(nightly, verbose: false, lock: lock)
        }

        XCTAssertNotNil(outcome)
        let calls = sourceCalls()
        XCTAssertTrue(calls.contains { $0.contains("report security") },
                      "the due source was not fetched: \(calls)")
        XCTAssertFalse(calls.contains { $0.contains("computers list") },
                       "a fresh source was refetched: \(calls)")
    }

    /// A Jamf School snapshot keeps its cadence, so it meets the guard as a Jamf Pro run does.
    func testAScheduledSchoolSnapshotAfterASameDayCollectStillCollects() async throws {
        try "jamf_cli:\n  profile: \(profile)\nschool_cli:\n  enabled: true\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let school = schedule(.snapshotOnly)
        _ = try await perform(.init(schedule: school, reason: .runNow))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try todaysSummary().path),
                      "precondition: the School collect wrote today's summary")

        try? FileManager.default.removeItem(at: callLog)
        try age(by: 23 * 3600)
        _ = try await perform(.init(schedule: school, reason: .fire))
        XCTAssertTrue(sourceCalls().contains { $0.contains("school devices list") },
                      "the night's fire fetched nothing: \(sourceCalls())")
    }

    /// Only scheduled runs and catch-ups skip the guard: a Run now keeps it.
    func testARunNowAfterASameDayCollectIsStillSkipped() async throws {
        _ = try await perform(.init(schedule: schedule(), reason: .runNow))
        try age(by: 23 * 3600)
        _ = try await perform(.init(schedule: schedule(), reason: .runNow))
        XCTAssertEqual(sourceCalls(), [])
    }
}
