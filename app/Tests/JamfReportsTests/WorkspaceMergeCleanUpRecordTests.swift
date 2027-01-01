import Foundation
import XCTest

@testable import JamfReports

/// A resumed merge whose saved plan lists the source's clean-up records as copy steps: they stay
/// with the source, so the target's next collect does what it does without them. Each pair runs
/// the same workspaces with and without the record in the plan.
final class WorkspaceMergeCleanUpRecordTests: XCTestCase {
    private var root: URL!
    private let src = "Cloud", tgt = "OnPrem"
    private let fm = FileManager.default
    private let state = "jamf-cli-data/state/"

    override func setUpWithError() throws {
        root = fm.temporaryDirectory
            .appendingPathComponent("jrc-merge-records-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        for ws in [src, tgt] {
            try write("jamf_cli:\n  profile: \"\(ws)\"\n", ws, "config.yaml")
        }
        try write("x", src, "jamf-cli-data/computers/computers_20250101T000000.json")
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fm.removeItem(at: root)
    }

    // MARK: Helpers

    private func url(_ ws: String, _ rel: String) -> URL {
        root.appendingPathComponent(ws).appendingPathComponent(rel)
    }

    private func write(_ text: String, _ ws: String, _ rel: String, daysOld: Double = 0) throws {
        let file = url(ws, rel)
        try fm.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        if daysOld > 0 {
            try fm.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86_400)],
                ofItemAtPath: file.path)
        }
    }

    private func text(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func deps() -> WorkspaceMergeExecutor.Dependencies {
        .init(hold: { try await $0() }, acquireClaim: { _ in .acquire }, releaseClaim: { _ in },
              writePlatformSlot: { _, _ in }, copyBenchmarks: { _, _ in },
              retargetSchedules: { _, _, _ in }, rewritePolicy: { _, _, _ in },
              forgetTiming: { _ in },
              appSupport: root.appendingPathComponent(".app-support", isDirectory: true))
    }

    /// The real router with this process holding the tick lock. Each product collect is stood in
    /// for by the first step the real one runs.
    private func collect(_ ws: String, school: Bool = false) async throws {
        let config = try ConfigLoader.loadFromString(
            school ? "school_cli:\n  enabled: true\n" : "jamf_cli:\n  profile: \"\(ws)\"\n")
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        try await TickLock.$bodyHold.withValue(hold) {
            try await CollectRouter.run(
                workspace: WorkspaceID(validating: ws), config: config, now: Date(),
                proCollect: { workspace, _, paths, _, _, _, onLine in
                    ReportEngine.rewriteLostModeTextOnce(
                        profile: workspace.name, workspacePaths: paths, onLine: onLine)
                    return .collected
                },
                schoolCollect: { workspace, _, paths, _, _, now, onLine in
                    ReportEngine.backfillSchoolHistoryOnce(
                        dataDir: try paths.dataDir(for: workspace.name),
                        summariesDir: try paths.summariesDir(for: workspace.name),
                        staleDays: { 30 }, now: now, onLine: onLine)
                },
                protectCollect: { _, _, _, _ in [] },
                resolved: { _ in nil },
                gate: { _, _, _, _, _, _ in .proceed(holdsClaim: false, coordinating: false) },
                locateJamfCLI: { nil },
                onLine: { _ in })
        }
    }

    /// A merge whose plan also copies `records`, paused before those steps and resumed.
    private func pauseAndResume(copying records: [String]) async throws {
        var plan = try WorkspaceMergePlan.make(source: src, target: tgt, root: root)
        let first = plan.steps.lastIndex { $0.area == .snapshots }.map { $0 + 1 } ?? 0
        XCTAssertGreaterThan(first, 0)
        plan.steps.insert(contentsOf: records.map { name in
            .init(area: .state, action: .copy, source: url(src, state + name).path,
                  target: url(tgt, state + name).path,
                  archive: plan.mergedFolder + "/archive/state/" + name)
        }, at: first)
        do {
            try await WorkspaceMergeExecutor.run(
                WorkspaceMergeJournal(plan: plan, done: 0), deps: deps(), stopAfter: first)
            XCTFail("expected a pause")
        } catch is CancellationError {}
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(
            target: tgt, appSupport: root.appendingPathComponent(".app-support")))
        try await WorkspaceMergeExecutor.run(pending, deps: deps())
    }

    // MARK: Every record

    func testAResumedMergeCopiesNoCleanUpRecordAndCopiesOtherStateFiles() async throws {
        let records = [
            ReportEngine.accountNamesCheckedFile, ReportEngine.accountNamesResultFile,
            ReportEngine.lostModeRewriteMarker, ReportEngine.lostModeCheckedFile,
            ReportEngine.staleBackfillMarker, ReportEngine.schoolBackfillMarker,
            ReportEngine.credentialScrubMarkerPrefix + "Other-Mac.done"
        ]
        for name in records + ["other.marker"] {
            try write("x", src, state + name)
        }

        try await pauseAndResume(copying: records + ["other.marker"])

        for name in records {
            XCTAssertFalse(fm.fileExists(atPath: url(tgt, state + name).path), name)
        }
        XCTAssertEqual(text(url(tgt, state + "other.marker")), "x")
    }

    // MARK: Credentials

    private let backupName = "config.yaml.bak-20250101-120000"
    private let logName = "automation/logs/run_20250101.log"

    private func credentialsLeft(recordInThePlan: Bool) async throws -> Bool {
        try await collect(src)
        let marker = ReportEngine.credentialScrubMarker
        XCTAssertTrue(fm.fileExists(atPath: url(src, state + marker).path), "the source's marker")
        let hook = "https://hooks.slack.com/services/T0/B0/abcdef"
        try write("notify:\n  url: \"\(hook)\"\n", tgt, backupName, daysOld: 30)
        try write("post \(hook)\n", tgt, logName, daysOld: 30)
        try await pauseAndResume(copying: recordInThePlan ? [marker] : [])
        func left() -> Bool {
            [backupName, logName].contains { text(url(tgt, $0)).contains("abcdef") }
        }
        XCTAssertTrue(left(), "planted")
        try await collect(tgt)
        return left()
    }

    func testCredentialCleanUpWithoutARecordInThePlan() async throws {
        let left = try await credentialsLeft(recordInThePlan: false)
        XCTAssertFalse(left)
    }

    func testCredentialCleanUpWithTheRecordInThePlan() async throws {
        let left = try await credentialsLeft(recordInThePlan: true)
        XCTAssertFalse(left, "the target's collect of the same day removes them")
    }

    // MARK: Stale history

    /// Ages 3, 31, 46 and 61 days: 3 stale at 30 days, 2 at 45.
    private func plantStaleDays(_ ws: String, _ days: [String]) throws {
        let rows = [3, 31, 46, 61].enumerated().map { index, age in
            ["name": "Mac-\(index)", "serial": "S\(index)", "id": "\(index + 1)", "managed": true,
             "stale": false, "days_since_contact": "\(age)", "os_version": "26.0",
             "last_contact": "2026-01-01T00:00:00Z"] as [String: Any]
        }
        let json = String(
            decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        for day in days {
            let stamp = day.replacingOccurrences(of: "-", with: "") + "T120000"
            try write(json, ws, "jamf-cli-data/device-compliance/device-compliance_\(stamp).json")
            let isNewest = day == days.last
            let ages = isNewest ? try StaleAgeCounts.measure(
                JSONDecoder().decode([DeviceComplianceRow].self, from: Data(json.utf8)),
                rule: StaleRule(days: 30), computers: nil, now: Date()).ages : nil
            let file = url(ws, "snapshots/summaries/summary_\(day).json")
            try fm.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(ReportEngine.writeSummaryFile(
                DailySummary(
                    date: day, totalDevices: 4, fileVaultPct: 50, compliancePct: nil,
                    staleCount: 3, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                    source: "jamf-cli",
                    staleRule: isNewest ? RecordedStaleRule(StaleRule(days: 30)) : nil,
                    staleAges: ages),
                to: file, onLine: nil))
        }
    }

    /// Whether the oldest day has its rule, and its count at 45 days once its snapshots are gone.
    private func staleDay(recordInThePlan: Bool) async throws -> (rule: Bool, recounted: Int?) {
        try plantStaleDays(src, ["2026-01-10", "2026-01-11"])
        try await collect(src)
        let marker = ReportEngine.staleBackfillMarker
        XCTAssertTrue(fm.fileExists(atPath: url(src, state + marker).path), "the source's marker")
        try plantStaleDays(tgt, ["2026-02-24", "2026-02-25", "2026-02-26"])
        try await pauseAndResume(copying: recordInThePlan ? [marker] : [])
        try await collect(tgt)
        try fm.removeItem(at: url(tgt, "jamf-cli-data/device-compliance"))
        let days = SummaryJSONParser.parseDirectory(url(tgt, "snapshots/summaries"))
        let old = try XCTUnwrap(days.first { $0.date == "2026-02-24" })
        let shown = TrendStore.resolvingStale(
            days, rule: StaleRule(days: 45), dataDir: url(tgt, "jamf-cli-data"))
            .first { $0.date == "2026-02-24" }
        return (old.staleRule != nil, shown?.staleCount)
    }

    func testStaleHistoryWithoutARecordInThePlan() async throws {
        let day = try await staleDay(recordInThePlan: false)
        XCTAssertTrue(day.rule)
        XCTAssertEqual(day.recounted, 2)
    }

    func testStaleHistoryWithTheRecordInThePlan() async throws {
        let day = try await staleDay(recordInThePlan: true)
        XCTAssertTrue(day.rule, "the older days get their rule")
        XCTAssertEqual(day.recounted, 2, "and are counted again at another threshold")
    }

    // MARK: School history

    private func schoolDayFilled(recordInThePlan: Bool) async throws -> Bool {
        try write("2026-01-01", src, state + ReportEngine.schoolBackfillMarker)
        let row = SchoolRows.device(1, [
            "name": "A", "serialNumber": "SCHOOL-SERIAL-A", "os": "macOS 15.1",
            "lastCheckin": "2026-10-01 09:00:00"], omitting: ["isSupervised", "udid"])
        try write(SchoolRows.json([row]), tgt,
                  "jamf-cli-data/school-devices/school-devices_20261001T080000.json")
        try await pauseAndResume(
            copying: recordInThePlan ? [ReportEngine.schoolBackfillMarker] : [])
        try await collect(tgt, school: true)
        return fm.fileExists(atPath: url(tgt, "snapshots/summaries/summary_2026-10-01.json").path)
    }

    func testSchoolHistoryWithoutARecordInThePlan() async throws {
        let filled = try await schoolDayFilled(recordInThePlan: false)
        XCTAssertTrue(filled)
    }

    func testSchoolHistoryWithTheRecordInThePlan() async throws {
        let filled = try await schoolDayFilled(recordInThePlan: true)
        XCTAssertTrue(filled, "the older day gets its summary")
    }
}
