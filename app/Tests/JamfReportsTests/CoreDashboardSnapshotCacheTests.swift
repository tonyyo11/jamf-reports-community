import XCTest
@testable import JamfReports

/// One `generate` reads and parses each snapshot file once, whatever alias list names it.
final class CoreDashboardSnapshotCacheTests: XCTestCase {

    private var root: URL!

    override func setUp() {
        super.setUp()
        root = GoldenFleetWorkspace.freshRoot()
    }

    override func tearDown() {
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
