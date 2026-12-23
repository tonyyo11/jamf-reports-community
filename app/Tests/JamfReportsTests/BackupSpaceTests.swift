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

    /// A newer folder that holds only Jamf Protect says nothing about a Jamf Pro backup's size.
    func testAFolderWithNoJamfProPartDoesNotSizeTheNextOne() throws {
        try backup("pro", bytes: 9_000, daysAgo: 5)
        try backup("protect-only", bytes: 40, daysAgo: 1)
        try #"{"file_count":1,"products":{"pro":{"state":"skipped"}}}"#.write(
            to: root.appendingPathComponent("protect-only/manifest.json"),
            atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: root.appendingPathComponent("protect-only").path)
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + 9_000)
    }

    func testTwoBackupsOfTheSameMomentAlwaysSizeTheSame() throws {
        for (name, bytes) in [("20260901-b", 7_000), ("20260901-a", 3_000)] {
            try backup(name, bytes: bytes, daysAgo: 1)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_780_000_000)],
                ofItemAtPath: root.appendingPathComponent(name).path)
        }
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + 7_000, "the later name")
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
