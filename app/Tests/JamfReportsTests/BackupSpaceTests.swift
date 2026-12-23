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

    private func backup(_ name: String, bytes: Int, daysAgo: Double) throws {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if bytes > 0 {
            try Data(count: bytes).write(to: folder.appendingPathComponent("scripts.yaml"))
        }
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)],
            ofItemAtPath: folder.path)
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

    func testTheNewestBackupWithFilesSizesTheNextOne() throws {
        try backup("old", bytes: 900_000, daysAgo: 9)
        try backup("newest", bytes: 5_000, daysAgo: 2)
        try backup("empty", bytes: 0, daysAgo: 1)
        try backup(".tmp-crashed", bytes: 700_000, daysAgo: 0)
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + 5_000)
        XCTAssertNil(shortfall(free: BackupSpace.margin + 5_000))
    }

    func testFreeSpaceThatCannotBeReadRefusesNothing() {
        XCTAssertNil(shortfall(free: nil))
        XCTAssertNil(BackupSpace.free(root.appendingPathComponent("gone")))
    }

    func testTheFolderItselfAnswersWithAFigure() throws {
        XCTAssertGreaterThan(try XCTUnwrap(BackupSpace.free(root)), 0)
    }
}
