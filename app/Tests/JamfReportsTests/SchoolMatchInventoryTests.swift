import XCTest
@testable import JamfReports

/// A Jamf School device list that is there and cannot be read is no inventory to match Jamf
/// Protect against: the day keeps the share it has and the run says why. A list that was never
/// collected is a different case and stays a match with nothing to count.
final class SchoolMatchInventoryTests: XCTestCase {
    private var root: URL!
    private var dataDir: URL!
    private let profile = "school-match"
    private let anchor = GoldenFleetClock.anchorNoon(from: Date().addingTimeInterval(-12 * 3_600))

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = GoldenFleetWorkspace.freshRoot()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        dataDir = root.appendingPathComponent("\(profile)/jamf-cli-data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "protect-computers", dataDir: dataDir, at: anchor,
            rows: [["uuid": "aaaa", "hostname": "lab-1"]])
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func figures(_ lines: LineBox) throws -> ProtectSummaryFigures.Computers {
        let result = ReportEngine.protectSummaryFigures(
            dataDir: dataDir, workspace: try WorkspaceID(validating: profile),
            landed: ["protect-computers"], school: true, now: anchor, keys: nil,
            withheldReason: nil, onLine: { lines.add($0.text) })
        return try XCTUnwrap(result?.computers)
    }

    func testAnUnreadableSchoolDeviceListWithholdsTheMatchAndSaysWhy() throws {
        let device = SchoolRows.device(1, ["name": "Lab-1", "udid": "AAAA", "os": "macOS 26.6.2"])
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "school-devices", dataDir: dataDir, at: anchor, rows: [device])
        let measured = LineBox()
        XCTAssertEqual(try figures(measured).matched, .init(met: 1, of: 1), "set up")
        XCTAssertEqual(measured.all, [])

        try GoldenFleetWorkspace.writeRaw(
            "[{\"id\": ",
            to: dataDir.appendingPathComponent("school-devices", isDirectory: true)
                .appendingPathComponent("school-devices_\(GoldenFleetClock.stamp(anchor)).json"))
        let lines = LineBox()
        let later = try figures(lines)
        XCTAssertNil(later.matched)
        XCTAssertTrue(later.matchWithheld, "the day's earlier share stands")
        XCTAssertEqual(
            lines.all,
            ["[info] Jamf Protect match left out: the school-devices file could not be read"])
    }

    func testAMissingSchoolDeviceListIsNotAWithheldMatch() throws {
        let lines = LineBox()
        let result = try figures(lines)
        XCTAssertNil(result.matched)
        XCTAssertFalse(result.matchWithheld)
        XCTAssertEqual(lines.all, [])
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ text: String) { lock.withLock { stored.append(text) } }
    var all: [String] { lock.withLock { stored } }
}
