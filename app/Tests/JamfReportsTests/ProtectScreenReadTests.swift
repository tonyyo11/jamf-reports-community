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

    private func write(_ kind: SnapshotKindRow, _ text: String, in dir: URL) throws {
        let folder = dir.appendingPathComponent(kind.name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-3600))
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
    /// written; the agent baselines follow. (Before the seam the order was the loader's pass
    /// order: the four, then the links; this is the only change a screen can see.)
    func testUnreadableKindsComeOutInTheKindsOrder() throws {
        let dir = try dataDir()
        for kind in [SnapshotKindRow.protectPlans, .protectComputers, .protectOverview] {
            try write(kind, "{truncated", in: dir)
        }
        try write(.protectAlerts, "[]", in: dir)
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertEqual(
            Array(snapshot.unreadableKinds.prefix(3)),
            ["protect-overview", "protect-computers", "protect-plans"])
        XCTAssertTrue(snapshot.isDetected, "the alerts file read: the page shows its sections")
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
