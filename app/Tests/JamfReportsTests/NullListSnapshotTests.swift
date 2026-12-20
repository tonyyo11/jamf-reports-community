import XCTest
@testable import JamfReports

/// jamf-cli prints `null` for an empty list (proven for Jamf School; the same for a Jamf Pro list is
/// not captured). A list reader treats a saved `null` as no rows, as it treats `[]`; a reader of
/// an object or of a file the app wrote keeps it unreadable. Foundation refuses a top-level
/// `null` unless `.fragmentsAllowed` is passed, so each test here saves the bytes `null` and
/// reads them back the way a screen or a collect does.
class NullListSnapshotCase: XCTestCase {

    fileprivate var root: URL!

    override func setUp() {
        super.setUp()
        root = GoldenFleetWorkspace.freshRoot()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    var dataDir: URL { root.appendingPathComponent("data", isDirectory: true) }

    /// A snapshot of `kind` holding exactly `text`, stamped 2026-12-01.
    func save(_ kind: String, _ text: String, stamp: String = "20261201T060000") throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
    }
}

final class NullListSnapshotLoaderTests: NullListSnapshotCase {

    private func dashboard() throws -> CoreDashboard {
        CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
    }

    /// Every section that loads a saved list through the dashboard's loader read a `null` file
    /// as a failed section (`[fail] <sheet>: unexpected error`, the run `[partial]`).
    func testTheDashboardLoaderReadsASavedNullAsNoRows() throws {
        try save("computers", "null")
        let object = try dashboard().loadLatestJSON(names: ["computers"])
        XCTAssertEqual((object as? [Any])?.count, 0, "\(object)")
    }

    func testTheLoaderParsesANullFileOnceLikeAnyOther() throws {
        try save("computers", "null")
        let dash = try dashboard()
        _ = try dash.loadLatestJSON(names: ["computers"])
        _ = try dash.loadLatestJSON(names: ["computers", "computers-list"])
        XCTAssertEqual(dash.snapshotLoadCounts.parses, 1)
    }

    /// A file that is not JSON at all is still the parser's own error.
    func testTheLoaderStillRefusesTextThatIsNotJSON() throws {
        try save("computers", "nul")
        XCTAssertThrowsError(try dashboard().loadLatestJSON(names: ["computers"]))
    }
}
