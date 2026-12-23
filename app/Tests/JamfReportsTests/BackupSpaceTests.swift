import XCTest
@testable import JamfReports

/// A backup needs the room the newest kept one takes, plus a margin; free space that cannot be
/// read refuses nothing.
final class BackupSpaceTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-backup-space-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    /// A finished backup the way a run leaves it; returns the size of its files.
    @discardableResult
    private func backup(
        _ name: String, bytes: Int, daysAgo: Double, pro: String = "ok", manifest: Bool = true
    ) throws -> Int64 {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: folder.appendingPathComponent("scripts.yaml"))
        guard manifest else { return Int64(bytes) }
        let made = ISO8601DateFormatter().string(
            from: Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86_400))
        let text = #"{"created_at":"\#(made)","file_count":\#(bytes == 0 ? 0 : 1),"#
            + #""products":{"pro":{"state":"\#(pro)"}}}"#
        try text.write(
            to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        return Int64(bytes + text.utf8.count)
    }

    private func shortfall(free: Int64?) -> BackupSpace.Shortfall? {
        BackupSpace.shortfall(in: root) { _ in free }
    }

    func testWithNoBackupKeptTheMarginIsWhatIsNeeded() {
        XCTAssertNil(shortfall(free: BackupSpace.margin))
        XCTAssertEqual(
            shortfall(free: BackupSpace.margin - 1),
            .init(free: BackupSpace.margin - 1, need: BackupSpace.margin))
    }

    func testTheNewestBackupWithAJamfProPartSizesTheNextOne() throws {
        try backup("old", bytes: 900_000, daysAgo: 9)
        let newest = try backup("newest", bytes: 5_000, daysAgo: 2)
        try backup("empty", bytes: 0, daysAgo: 1)
        try backup("protect-only", bytes: 40, daysAgo: 1, pro: "skipped")
        try backup(".tmp-crashed", bytes: 700_000, daysAgo: 0)
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + newest)
        XCTAssertNil(shortfall(free: BackupSpace.margin + newest))
    }

    /// A folder someone put in the shared backups folder is no backup: it must not stop this
    /// Mac's, whatever its size.
    func testAFolderWithNoManifestSaysNothingAboutTheSize() throws {
        let kept = try backup("kept", bytes: 5_000, daysAgo: 2)
        try backup("dropped here", bytes: 900_000, daysAgo: 0, manifest: false)
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + kept)
    }

    /// Sparse files that claim more than a size can hold end the sum, not the app.
    func testASumOfSizesStopsAtTheLargestNumber() {
        XCTAssertEqual(BackupSpace.sum(5, 7), 12)
        XCTAssertEqual(BackupSpace.sum(.max, 1), .max)
        XCTAssertEqual(BackupSpace.sum(.max / 2 + 1, .max / 2 + 1), .max)
    }

    func testASizeReadsTheSameInEveryLanguage() {
        XCTAssertEqual(BackupSpace.text(1_200_000_000), "1.2 GB")
        XCTAssertEqual(BackupSpace.text(100_000_000), "100 MB")
    }

    func testTwoBackupsOfTheSameMomentAlwaysSizeTheSame() throws {
        let later = try backup("20260901-b", bytes: 7_000, daysAgo: 1)
        try backup("20260901-a", bytes: 3_000, daysAgo: 1)
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + later, "the later name")
    }

    /// A figure of 0 is a share that cannot say, and never a full disk.
    func testWhichFigureIsTheFreeSpace() {
        XCTAssertEqual(BackupSpace.figure(important: 9, plain: 5), 9)
        XCTAssertEqual(BackupSpace.figure(important: 0, plain: 5), 5)
        XCTAssertEqual(BackupSpace.figure(important: nil, plain: 5), 5)
        XCTAssertNil(BackupSpace.figure(important: 0, plain: 0))
        XCTAssertNil(BackupSpace.figure(important: nil, plain: nil))
        XCTAssertNil(BackupSpace.figure(important: -1, plain: -1))
    }

    func testFreeSpaceThatCannotBeReadRefusesNothing() {
        XCTAssertNil(shortfall(free: nil))
        XCTAssertNil(BackupSpace.free(root.appendingPathComponent("gone")))
    }

    func testTheFolderItselfAnswersWithAFigure() throws {
        XCTAssertGreaterThan(try XCTUnwrap(BackupSpace.free(root)), 0)
    }
}
