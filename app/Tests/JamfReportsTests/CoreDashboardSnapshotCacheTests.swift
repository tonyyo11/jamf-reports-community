import XCTest
@testable import JamfReports

/// One `generate` reads and parses each snapshot file once, whatever alias list names it.
final class CoreDashboardSnapshotCacheTests: XCTestCase {

    fileprivate var root: URL!

    override func setUp() {
        super.setUp()
        root = GoldenFleetWorkspace.freshRoot()
    }

    override func tearDown() {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func dashboard() throws -> CoreDashboard {
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let general: [String: Any] = ["name": "Mac-1", "managed": true,
                                      "remoteManagement": ["managed": true]]
        let row: [String: Any] = ["id": "1", "general": general,
                                  "hardware": ["serialNumber": "SER1"],
                                  "operatingSystem": ["version": "26.0"],
                                  "security": ["recoveryLockEnabled": true]]
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: Date(), rows: [row])
        return CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
    }

    func testTwoAliasListsForOneFileReadAndParseItOnce() throws {
        let dash = try dashboard()
        let aliases = ["computers", "computers-list", "computers_list"]
        _ = try dash.loadLatestJSON(names: ["computers"])
        _ = try dash.loadLatestJSON(names: aliases)
        _ = try dash.loadLatestJSON(names: aliases)
        XCTAssertEqual(dash.snapshotLoadCounts.reads, 1)
        XCTAssertEqual(dash.snapshotLoadCounts.parses, 1)
    }

    func testTheManagementTabAndItsContactDetailShareTheRead() throws {
        let dash = try dashboard()
        // The tab and its contact-detail table each load the snapshot.
        try dash.writeManagementHealth()
        XCTAssertEqual(dash.snapshotLoadCounts.reads, 1)
        XCTAssertEqual(dash.snapshotLoadCounts.parses, 1)
    }
}

extension CoreDashboardSnapshotCacheTests {
    /// A file over its limit is attempted, warned about and recorded once per report.
    func testAnOversizeFileIsAttemptedOnceAcrossTwoCalls() throws {
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let dir = dataDir.appendingPathComponent("policies", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("policies_20261004T100000.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(BoundedFile.snapshotLimit) + 1)  // sparse
        try handle.close()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
        XCTAssertThrowsError(try dash.loadLatestJSON(names: ["policies"]))
        XCTAssertThrowsError(try dash.loadLatestJSON(names: ["policies"]))
        XCTAssertEqual(dash.snapshotLoadCounts.reads, 1)
    }
}
