import Foundation
import XCTest
@testable import JamfReports

/// The shared in-place rewrite of snapshot folders (`SnapshotRewriteWalk`).
final class SnapshotRewriteWalkTests: XCTestCase {
    private var folder: URL!

    private static let original = Data(#"{"b":1,"secret":"x","a":2}"#.utf8)
    private static let reduced = Data(#"{"a":2,"b":1}"#.utf8)

    /// What each dependency was asked to do, in order.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ call: String) { lock.lock(); stored.append(call); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("rewrite-walk-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        chmod(folder.path, 0o700)
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func write(_ data: Data = original, _ name: String = "computers_20260101T000000.json",
                       in dir: URL? = nil) throws -> URL {
        let url = (dir ?? folder).appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func rewrite(
        _ file: URL, limit: Int = 1_000, keepDate: Bool = false,
        prefilter: @escaping (Data) -> Bool = { $0.range(of: Data("secret".utf8)) != nil },
        dependencies: SnapshotRewriteWalk.Dependencies = .live
    ) -> SnapshotRewriteWalk.Outcome {
        SnapshotRewriteWalk.rewrite(
            file: file, limit: limit, prefilter: prefilter,
            reduce: { $0 == Self.original ? Self.reduced : ($0 == Self.reduced ? $0 : nil) },
            keepModificationDate: keepDate, dependencies: dependencies)
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // MARK: - list

    func testListGivesSnapshotsAndConflictCopiesButNotTheManifestOrHiddenFiles() throws {
        let snapshot = try write()
        let copy = try write(Self.original, "computers_20260101T000000 2.json")
        try write(Data("{}".utf8), SnapshotManifest.fileName)
        try write(Self.original, ".computers_20260101T000000.json.tmp-x")
        try write(Self.original, "notes.txt")

        guard case .files(let files) = SnapshotRewriteWalk.list(dir: folder, limit: 100) else {
            return XCTFail("listing failed")
        }
        XCTAssertEqual(Set(files.map(\.lastPathComponent)),
                       [snapshot.lastPathComponent, copy.lastPathComponent])
    }

    func testMissingFolderListsNothing() {
        let missing = folder.appendingPathComponent("absent", isDirectory: true)
        XCTAssertEqual(SnapshotRewriteWalk.list(dir: missing, limit: 100), .files([]))
    }

    func testLinkedFileOrOverfullFolderIsAFolderFailure() throws {
        let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try write(in: elsewhere)
        let link = folder.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let notAFolder = try write(Self.original, "plain")

        for dir in [link, notAFolder] {
            guard case .folderFailed = SnapshotRewriteWalk.list(dir: dir, limit: 100) else {
                return XCTFail("\(dir.lastPathComponent) was listed")
            }
        }
        guard case .folderFailed = SnapshotRewriteWalk.list(dir: elsewhere, limit: 0) else {
            return XCTFail("a folder over the limit was listed")
        }
    }

    func testFolderThatCannotBeListedIsAFolderFailure() throws {
        chmod(folder.path, 0o300)
        defer { chmod(folder.path, 0o700) }
        guard case .folderFailed = SnapshotRewriteWalk.list(dir: folder, limit: 100) else {
            return XCTFail("an unreadable folder was listed")
        }
    }

    // MARK: - rewrite: refusals

    func testLinkIsSkippedPermanentlyAndItsTargetIsUntouched() throws {
        let target = try write()
        let link = folder.appendingPathComponent("computers_20260102T000000.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        guard case .skippedPermanent = rewrite(link) else { return XCTFail("link was read") }
        XCTAssertEqual(try Data(contentsOf: target), Self.original)
    }

    func testHardLinkIsSkippedPermanently() throws {
        let target = try write()
        let link = folder.appendingPathComponent("computers_20260102T000000.json")
        XCTAssertEqual(Darwin.link(target.path, link.path), 0)
        guard case .skippedPermanent = rewrite(link) else { return XCTFail("hard link was read") }
        XCTAssertEqual(try Data(contentsOf: target), Self.original)
    }

    func testOversizeFileIsSkippedPermanently() throws {
        let file = try write()
        guard case .skippedPermanent = rewrite(file, limit: 10) else {
            return XCTFail("an oversize file was read")
        }
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
    }

    func testFileTheReducerCannotParseIsSkippedPermanently() throws {
        let junk = Data(#"{"secret": "#.utf8)
        let file = try write(junk)
        guard case .skippedPermanent = rewrite(file) else { return XCTFail("not JSON was kept") }
        XCTAssertEqual(try Data(contentsOf: file), junk)
    }

    func testUnreadableFileIsReportedWithItsErrno() throws {
        let file = try write()
        chmod(file.path, 0o000)
        defer { chmod(file.path, 0o600) }
        XCTAssertEqual(rewrite(file), .unreadable(EACCES))
    }

    /// An evicted cloud placeholder is never opened: reading it would download it.
    func testDatalessFileIsAPlaceholderAndIsNotRead() throws {
        let file = try write()
        let calls = Calls()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.isPlaceholder = { _ in true }
        deps.read = { url, limit, root in
            calls.add("read")
            return try SnapshotRewriteWalk.Dependencies.live.read(url, limit, root)
        }
        XCTAssertEqual(rewrite(file, dependencies: deps), .placeholder)
        XCTAssertEqual(calls.all, [])
        XCTAssertFalse(SnapshotRewriteWalk.Dependencies.live.isPlaceholder(file),
                       "a local file is not dataless")
    }

    func testOnlyTheDatalessFlagMarksAPlaceholder() {
        XCTAssertTrue(SnapshotRewriteWalk.isDataless(flags: UInt32(SF_DATALESS)))
        XCTAssertTrue(SnapshotRewriteWalk.isDataless(flags: UInt32(SF_DATALESS | UF_HIDDEN)))
        XCTAssertFalse(SnapshotRewriteWalk.isDataless(flags: 0))
        XCTAssertFalse(SnapshotRewriteWalk.isDataless(flags: UInt32(UF_HIDDEN | SF_ARCHIVED)))
    }

    // MARK: - rewrite: writes

    func testRewriteWritesTheReducedBytesAtMode0600() throws {
        let file = try write()
        chmod(file.path, 0o644)
        XCTAssertEqual(rewrite(file), .rewritten)
        XCTAssertEqual(try Data(contentsOf: file), Self.reduced)
        XCTAssertEqual(try mode(file), 0o600)
    }

    func testFileThePrefilterPassesOverIsNotWritten() throws {
        let file = try write()
        let calls = Calls()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.write = { _, _ in calls.add("write") }
        XCTAssertEqual(rewrite(file, prefilter: { _ in false }, dependencies: deps), .unchanged)
        XCTAssertEqual(try rewrite(write(Self.reduced), dependencies: deps), .unchanged)
        XCTAssertEqual(calls.all, [])
    }

    func testKeptModificationDateSurvivesTheRewrite() throws {
        let file = try write()
        let then = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: then], ofItemAtPath: file.path)
        XCTAssertEqual(rewrite(file, keepDate: true), .rewritten)
        let date = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]
        XCTAssertEqual((date as? Date)?.timeIntervalSince1970, then.timeIntervalSince1970)
    }

    // MARK: - rewrite: manifest

    func testVerifiedEntryIsStampedBeforeTheWrite() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Self.original)
        let calls = Calls()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.stamp = { url, data in
            calls.add(data == Self.reduced ? "stamp reduced" : "stamp other")
            try SnapshotRewriteWalk.Dependencies.live.stamp(url, data)
        }
        deps.write = { data, url in
            calls.add("write")
            try SnapshotRewriteWalk.Dependencies.live.write(data, url)
        }
        XCTAssertEqual(rewrite(file, dependencies: deps), .rewritten)
        XCTAssertEqual(calls.all, ["stamp reduced", "write"])
        XCTAssertEqual(SnapshotManifest.verify(snapshot: file, data: Self.reduced), .verified)
    }

    func testFailedWriteRestoresTheOriginalHash() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Self.original)
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.write = { _, _ in throw POSIXError(.EACCES) }
        XCTAssertEqual(rewrite(file, dependencies: deps), .writeFailed)
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
        XCTAssertEqual(SnapshotManifest.verify(snapshot: file, data: Self.original), .verified)
    }

    func testFailedStampWritesNothing() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Self.original)
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.stamp = { _, _ in throw POSIXError(.EACCES) }
        XCTAssertEqual(rewrite(file, dependencies: deps), .writeFailed)
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
    }

    func testMismatchedEntryIsLeftAsItIs() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Data("something else".utf8))
        XCTAssertEqual(rewrite(file), .rewritten)
        XCTAssertEqual(SnapshotManifest.entries(in: folder)[file.lastPathComponent],
                       SnapshotManifest.sha256Hex(Data("something else".utf8)))
    }

    /// A crash after the stamp and before the write: the entry names the reduced bytes and the
    /// file is still the original. The next run writes exactly those bytes.
    func testCrashBetweenStampAndWriteIsReproducedOnTheNextRun() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Self.reduced)
        XCTAssertEqual(rewrite(file), .rewritten)
        XCTAssertEqual(SnapshotManifest.verify(
            snapshot: file, data: try Data(contentsOf: file)), .verified)
    }
}
