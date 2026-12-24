import XCTest
@testable import JamfReports

/// A backup needs the room the newest kept one takes, plus a margin; free space that cannot be
/// read refuses nothing.
final class BackupSpaceTests: XCTestCase {

    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-backup-space-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    /// A finished backup the way a run leaves it; returns the room its files take.
    @discardableResult
    private func backup(
        _ name: String, bytes: Int, daysAgo: Double, pro: String = "ok", manifest: Bool = true
    ) throws -> Int64 {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: folder.appendingPathComponent("scripts.yaml"))
        guard manifest else { return BackupSpace.allocatedSize(of: folder) }
        let made = ISO8601DateFormatter().string(
            from: Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86_400))
        let text = #"{"created_at":"\#(made)","file_count":\#(bytes == 0 ? 0 : 1),"#
            + #""products":{"pro":{"state":"\#(pro)"}}}"#
        try text.write(
            to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        return BackupSpace.allocatedSize(of: folder)
    }

    private func shortfall(free: Int64?) -> BackupSpace.Shortfall? {
        BackupSpace.shortfall(in: root, now: now) { _ in free }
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

    /// One folder must not decide for every Mac that shares the backups folder. Each of these
    /// stood before the real backup, or was taken for one.
    func testOnlyARealBackupSizesTheNextOne() throws {
        let kept = try backup("kept", bytes: 200_000, daysAgo: 2)
        try backup("ahead", bytes: 900_000, daysAgo: -30)
        for (name, text) in [
            ("20260901T010101", "{}"), ("20350101T010101", "{}"),
            ("unfinished", #"{"created_at":"2027-01-14T00:00:00Z"}"#),
            ("negative", #"{"created_at":"2027-01-14T00:00:00Z","file_count":-1}"#),
        ] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(count: 900_000).write(to: folder.appendingPathComponent("big"))
            try text.write(
                to: folder.appendingPathComponent("manifest.json"), atomically: true,
                encoding: .utf8)
        }
        XCTAssertGreaterThanOrEqual(kept, 200_000)
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + kept)
        XCTAssertNil(shortfall(free: BackupSpace.margin + kept))
        XCTAssertNotNil(
            shortfall(free: BackupSpace.margin + kept - 1), "a real backup still sizes the next")
    }

    /// Another Mac's newest backup, not downloaded here, still says how large the next one is.
    func testACloudFileThatIsNotOnThisMacCountsWithItsLength() {
        var file = stat()
        file.st_mode = S_IFREG
        file.st_nlink = 1
        file.st_size = 5_000_000
        file.st_blocks = 8
        XCTAssertEqual(BackupSpace.room(for: file), 4_096)
        file.st_flags = UInt32(SF_DATALESS)
        XCTAssertEqual(BackupSpace.room(for: file), 5_000_000)
        file.st_mode = S_IFLNK
        XCTAssertEqual(BackupSpace.room(for: file), 0)
    }

    func testOneFileUnderManyNamesIsNotCountedForEach() throws {
        let kept = try backup("kept", bytes: 5_000, daysAgo: 1)
        let folder = root.appendingPathComponent("kept", isDirectory: true)
        let big = folder.appendingPathComponent("big")
        try Data(count: 900_000).write(to: big)
        for name in ["1", "2", "3"] {
            try FileManager.default.linkItem(at: big, to: folder.appendingPathComponent(name))
        }
        XCTAssertEqual(shortfall(free: 0)?.need, BackupSpace.margin + kept)
    }

    /// A file can report a length it never wrote; only what is on the disk needs room.
    func testAFilesReportedLengthIsNotRoomItTakes() throws {
        try backup("kept", bytes: 5_000, daysAgo: 1)
        let file = root.appendingPathComponent("kept/long")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8)))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 1 << 40)
        try handle.close()
        XCTAssertLessThan(try XCTUnwrap(shortfall(free: 0)).need, BackupSpace.margin + 10_000_000)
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

    /// Every file counts, in every folder of the backup: here three of the same size, one of them
    /// two folders down.
    func testTheRoomIsAllFilesOfEveryFolder() throws {
        let one = try backup("one", bytes: 50_000, daysAgo: 1, manifest: false)
        XCTAssertGreaterThanOrEqual(one, 50_000)
        try backup("many", bytes: 50_000, daysAgo: 1, manifest: false)
        let deep = root.appendingPathComponent("many/protect/plans", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        for name in ["a.yaml", "b.yaml"] {
            try Data(count: 50_000).write(to: deep.appendingPathComponent(name))
        }
        XCTAssertEqual(
            BackupSpace.allocatedSize(of: root.appendingPathComponent("many")), 3 * one)
    }

    /// Asked as a run asks it, by this Mac's own clock: a folder dated ahead sizes nothing.
    func testAFolderDatedAheadOfThisMacsClockSizesNothing() throws {
        let ahead = root.appendingPathComponent("20990101T010101", isDirectory: true)
        try FileManager.default.createDirectory(at: ahead, withIntermediateDirectories: true)
        try Data(count: 900_000).write(to: ahead.appendingPathComponent("scripts.yaml"))
        try #"{"created_at":"2099-01-01T01:01:01Z","file_count":1}"#.write(
            to: ahead.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        XCTAssertNil(BackupSpace.shortfall(in: root) { _ in BackupSpace.margin })
        XCTAssertEqual(
            BackupSpace.shortfall(in: root) { _ in BackupSpace.margin - 1 }?.need,
            BackupSpace.margin)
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
