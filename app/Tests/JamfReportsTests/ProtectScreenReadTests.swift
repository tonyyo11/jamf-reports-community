import XCTest
@testable import JamfReports

/// What the Protect screen is told: the four kinds' reads folded into one snapshot, and the
/// snapshot's `screenRead` that `SnapshotReadStateView` draws. The per-kind rows are in
/// `SnapshotReadMatrixTests`; the faults the loader already named are in
/// `ProtectReadStatePinTests`.
@MainActor
final class ProtectScreenReadTests: XCTestCase {
    private func dataDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ProtectScreen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func write(
        _ kind: SnapshotKindRow, _ text: String, in dir: URL, secondsAgo: Double = 3600
    ) throws {
        let folder = dir.appendingPathComponent(kind.name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-secondsAgo))
        try text.write(
            to: folder.appendingPathComponent("\(kind.name)_\(stamp).json"),
            atomically: true, encoding: .utf8)
    }

    func testTheScreenReadIsTheFailureNothingCollectedOrTheSnapshot() {
        XCTAssertEqual(ProtectDashboardService.Snapshot.failed(.folderNotUsed).screenRead.failure,
                       .folderNotUsed)
        guard case .notCollected = ProtectDashboardService.Snapshot.empty.screenRead else {
            return XCTFail("an empty snapshot is nothing collected")
        }
    }

    func testAKindThatDidNotReadKeepsTheScreenOnItsOwnPage() throws {
        let dir = try dataDir()
        try write(.protectAlerts, "{truncated", in: dir)
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertFalse(snapshot.isDetected)
        XCTAssertEqual(snapshot.unreadableKinds, ["protect-alerts"])
        XCTAssertNotNil(snapshot.screenRead.measured, "the banner shows beside the page")
        XCTAssertNil(snapshot.screenRead.failure)
    }

    func testRowsReadMakeTheScreenTheSnapshot() throws {
        let dir = try dataDir()
        try write(.protectComputers, #"[{"uuid": "U-1", "hostName": "mac-1"}]"#, in: dir)
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.screenRead.measured?.totalComputers, 1)
    }

    /// The kinds that did not read come out in the kinds' own order, however the files were
    /// written; the agent baselines follow. (Before the seam a passed-over newest entry was
    /// appended after the rest; this is the only change a screen can see, and only when two
    /// kinds fail at once.)
    func testUnreadableKindsComeOutInTheKindsOrderAndTheBaselinesFollow() throws {
        let all = try dataDir()
        for kind in [SnapshotKindRow.protectPlans, .protectComputers, .protectAlerts,
                     .protectOverview] {
            try write(kind, "{truncated", in: all)
        }
        XCTAssertEqual(
            ProtectDashboardService.load(dataDir: all).unreadableKinds,
            ["protect-overview", "protect-alerts", "protect-computers", "protect-plans"])

        let mixed = try dataDir()
        try write(.protectOverview, "{truncated", in: mixed)
        try write(.protectAlerts, "{truncated", in: mixed)
        try write(.protectComputers, #"[{"uuid": "U-1", "hostName": "mac-1"}]"#, in: mixed)
        try write(.protectPlans, "[]", in: mixed)
        let folder = mixed.appendingPathComponent(ReportEngine.protectSignatureVersionsKind)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "{truncated".write(
            to: folder.appendingPathComponent(
                "\(ReportEngine.protectSignatureVersionsKind)_"
                    + "\(GoldenFleetClock.stamp(Date().addingTimeInterval(-3600))).json"),
            atomically: true, encoding: .utf8)
        let snapshot = ProtectDashboardService.load(dataDir: mixed)
        XCTAssertEqual(
            snapshot.unreadableKinds,
            ["protect-overview", "protect-alerts", ReportEngine.protectSignatureVersionsKind])
        XCTAssertTrue(snapshot.isDetected, "computers and plans read: the page shows sections")
        XCTAssertNotNil(snapshot.screenRead.measured, "the banner shows beside the page")
    }

    /// Each kind's chip date is its own file's stamp: swapping two kinds in the table or in the
    /// fold would hand a kind another kind's date.
    func testEachKindIsDatedByItsOwnFile() throws {
        let dir = try dataDir()
        let ages: [(SnapshotKindRow, Double)] = [
            (.protectOverview, 4 * 3600), (.protectAlerts, 3 * 3600),
            (.protectComputers, 2 * 3600), (.protectPlans, 1 * 3600),
        ]
        for (kind, secondsAgo) in ages { try write(kind, "[]", in: dir, secondsAgo: secondsAgo) }
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        let now = Date()
        for (kind, secondsAgo) in ages {
            let date = try XCTUnwrap(snapshot.sourceDates[kind.name], kind.name)
            XCTAssertEqual(
                now.timeIntervalSince(date), secondsAgo, accuracy: 120, kind.name)
        }
    }

    func testNoFilesAtAllIsNothingCollectedNotUnreadable() throws {
        let snapshot = ProtectDashboardService.load(dataDir: try dataDir())
        XCTAssertFalse(snapshot.isDetected)
        XCTAssertTrue(snapshot.unreadableKinds.isEmpty)
        XCTAssertNil(snapshot.loadError)
        guard case .notCollected = snapshot.screenRead else {
            return XCTFail("no file is nothing collected")
        }
    }
}
