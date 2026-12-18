import XCTest
@testable import JamfReports

final class PerMacStoreKeyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerMacStoreKeyTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// The digest `StaleAgesStore.init` computed inline before the key moved; an existing
    /// stale-ages file keeps its name only while this holds.
    func testKeyEqualsTheDigestTheStaleStoreComputedBefore() {
        let dir = URL(fileURLWithPath:
            "/Users/example/Library/Application Support/JamfReports/Workspaces/acme/data")
        XCTAssertEqual(
            PerMacStoreKey.forDataDir(dir),
            "8e75d50dd05b29cf040622777cb17785b95f3023e5a3d385efce1d8fc8fb13f1")
    }

    func testSymlinkedPathGivesTheTargetsKey() throws {
        let target = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(PerMacStoreKey.forDataDir(link), PerMacStoreKey.forDataDir(target))
        XCTAssertNotEqual(
            PerMacStoreKey.forDataDir(target),
            PerMacStoreKey.forDataDir(root.appendingPathComponent("other")))
    }
}
