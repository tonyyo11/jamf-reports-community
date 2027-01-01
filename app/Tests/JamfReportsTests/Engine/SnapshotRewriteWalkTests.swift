import Foundation
import XCTest
@testable import JamfReports

/// The shared in-place rewrite of snapshot folders (`SnapshotRewriteWalk`).
final class SnapshotRewriteWalkTests: XCTestCase {
    private var root: URL!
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

    /// A hold that agrees before the stamp and answers `atSwap` before the swap.
    private static func secondLook(
        _ atSwap: @escaping @Sendable () -> Bool
    ) -> @Sendable () -> Bool {
        let looks = Calls()
        return {
            looks.add("look")
            return looks.all.count == 1 ? true : atSwap()
        }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rewrite-walk-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        folder = root.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        chmod(folder.path, 0o700)
        try? FileManager.default.removeItem(at: root)
    }

    private func listed(_ dir: URL? = nil, limit: Int = 100) -> SnapshotRewriteWalk.Folder? {
        guard case .files(let listed) = SnapshotRewriteWalk.list(dir: dir ?? folder, limit: limit)
        else { return nil }
        return listed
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
        guard let listing = listed() else {
            XCTFail("folder not listed")
            return .writeFailed
        }
        return SnapshotRewriteWalk.rewrite(
            file: file, in: listing, root: root, limit: limit, prefilter: prefilter,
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

        let files = try XCTUnwrap(listed()).files
        XCTAssertEqual(Set(files.map(\.lastPathComponent)),
                       [snapshot.lastPathComponent, copy.lastPathComponent])
    }

    func testMissingFolderListsNothing() {
        let missing = folder.appendingPathComponent("absent", isDirectory: true)
        XCTAssertEqual(SnapshotRewriteWalk.list(dir: missing, limit: 100), .missing)
    }

    /// Only the entries `rewrite` would be given count toward the cap.
    func testOnlySnapshotEntriesCountTowardTheCap() throws {
        try write()
        try write(Self.original, "notes.txt")
        try write(Data("{}".utf8), SnapshotManifest.fileName)
        XCTAssertNotNil(listed(limit: 1))
        try write(Self.original, "computers_20260102T000000.json")
        XCTAssertEqual(SnapshotRewriteWalk.list(dir: folder, limit: 1), .tooManyEntries(1))
    }

    func testLinkOrFileIsAFolderFailure() throws {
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
    }

    func testFolderThatCannotBeListedIsAFolderFailure() throws {
        chmod(folder.path, 0o300)
        defer { chmod(folder.path, 0o700) }
        guard case .folderFailed = SnapshotRewriteWalk.list(dir: folder, limit: 100) else {
            return XCTFail("an unreadable folder was listed")
        }
    }

    // MARK: - rewrite: a folder swapped after listing

    private func outsideFolder() throws -> URL {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("rewrite-outside-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        return outside
    }

    /// Moves `folder` aside and plants a link to `outside` at its name.
    private static func swap(_ folder: URL, to outside: URL) {
        let aside = folder.deletingLastPathComponent().appendingPathComponent("moved")
        try? FileManager.default.moveItem(at: folder, to: aside)
        try? FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside)
    }

    /// The listed folder is swapped for a link to an outside folder at the point `arrange`
    /// chooses: nothing outside is read into a write, written or stamped.
    private func assertSwapRefused(
        stamped: Bool = false,
        _ arrange: (inout SnapshotRewriteWalk.Dependencies, @escaping @Sendable () -> Void)
            -> Void,
        line: UInt = #line
    ) throws {
        let file = try write()
        if stamped { try SnapshotManifest.record(snapshotFile: file, data: Self.original) }
        let outside = try outsideFolder()
        let decoy = try write(Self.original, file.lastPathComponent, in: outside)
        // A verifying outside entry too, so a stamp read through the link would go ahead.
        if stamped { try SnapshotManifest.record(snapshotFile: decoy, data: Self.original) }
        let listing = try XCTUnwrap(listed())
        let folder = self.folder!
        var deps = SnapshotRewriteWalk.Dependencies.live
        arrange(&deps, { Self.swap(folder, to: outside) })
        let outcome = SnapshotRewriteWalk.rewrite(
            file: file, in: listing, root: root, limit: 1_000,
            prefilter: { _ in true }, reduce: { _ in Self.reduced },
            keepModificationDate: false, dependencies: deps)
        XCTAssertEqual(outcome, .folderFailed, line: line)
        XCTAssertEqual(try Data(contentsOf: decoy), Self.original, "outside file changed",
                       line: line)
        XCTAssertEqual(SnapshotManifest.entries(in: outside)[file.lastPathComponent],
                       stamped ? SnapshotManifest.sha256Hex(Self.original) : nil, line: line)
    }

    func testFolderSwappedBeforeTheReadIsAFolderFailure() throws {
        try assertSwapRefused { _, swap in swap() }
    }

    /// Stamped, so the check before the stamp is the one that stops it.
    func testFolderSwappedAfterTheReadIsAFolderFailure() throws {
        try assertSwapRefused(stamped: true) { deps, swap in
            deps.read = { file, limit, root in
                defer { swap() }
                return try SnapshotRewriteWalk.Dependencies.live.read(file, limit, root)
            }
        }
    }

    func testFolderSwappedAfterTheStampIsAFolderFailure() throws {
        try assertSwapRefused(stamped: true) { deps, swap in
            deps.stamp = { file, data in
                try SnapshotRewriteWalk.Dependencies.live.stamp(file, data)
                swap()
            }
        }
    }

    /// A real folder moved in under the listed name (no link to catch) is told apart by its
    /// device and inode: its manifest is not stamped and its file not written.
    func testFolderReplacedByAnotherRealFolderAfterTheReadIsAFolderFailure() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Self.original)
        let impostor = root.appendingPathComponent("impostor", isDirectory: true)
        try FileManager.default.createDirectory(at: impostor, withIntermediateDirectories: true)
        let decoy = try write(Self.original, file.lastPathComponent, in: impostor)
        try SnapshotManifest.record(snapshotFile: decoy, data: Self.original)
        let listing = try XCTUnwrap(listed())
        let (folder, root) = (self.folder!, self.root!)
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.read = { file, limit, readRoot in
            defer {
                try? FileManager.default.moveItem(
                    at: folder, to: root.appendingPathComponent("moved"))
                try? FileManager.default.moveItem(at: impostor, to: folder)
            }
            return try SnapshotRewriteWalk.Dependencies.live.read(file, limit, readRoot)
        }
        let outcome = SnapshotRewriteWalk.rewrite(
            file: file, in: listing, root: root, limit: 1_000,
            prefilter: { _ in true }, reduce: { _ in Self.reduced },
            keepModificationDate: false, dependencies: deps)
        XCTAssertEqual(outcome, .folderFailed)
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
        XCTAssertEqual(SnapshotManifest.entries(in: folder)[file.lastPathComponent],
                       SnapshotManifest.sha256Hex(Self.original))
    }

    /// A real folder moved in under the listed name before the rewrite starts is not the
    /// folder listed: its device and inode tell it apart.
    func testARealFolderMovedInBeforeTheRewriteIsAFolderFailure() throws {
        let file = try write()
        let listing = try XCTUnwrap(listed())
        let impostor = root.appendingPathComponent("impostor", isDirectory: true)
        try FileManager.default.createDirectory(at: impostor, withIntermediateDirectories: true)
        let decoy = try write(Self.original, file.lastPathComponent, in: impostor)
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("moved"))
        try FileManager.default.moveItem(at: impostor, to: folder)
        let outcome = SnapshotRewriteWalk.rewrite(
            file: file, in: listing, root: root, limit: 1_000,
            prefilter: { _ in true }, reduce: { _ in Self.reduced },
            keepModificationDate: false)
        XCTAssertEqual(outcome, .folderFailed)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(
            decoy.lastPathComponent)), Self.original, "the folder moved in is not written")
    }

    /// A file changed after the read is swapped back if the swap already happened: nothing of
    /// the peer's is lost.
    func testAFileChangedRightBeforeTheSwapIsPutBack() throws {
        let file = try write()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.mayWrite = Self.secondLook {
            let handle = try? FileHandle(forWritingTo: file)
            _ = try? handle?.seekToEnd()
            try? handle?.write(contentsOf: Data("more".utf8))
            try? handle?.close()
            return true
        }
        XCTAssertEqual(rewrite(file, dependencies: deps), .fileChanged)
        XCTAssertEqual(try Data(contentsOf: file), Self.original + Data("more".utf8))
    }

    /// A folder moved in under the name just before the descriptor is opened and moved out
    /// right after: the descriptor is not the folder listed, so nothing goes through it.
    func testAFolderSwappedInOnlyWhileTheDescriptorOpensIsAFolderFailure() throws {
        let file = try write()
        let listing = try XCTUnwrap(listed())
        let impostor = root.appendingPathComponent("impostor", isDirectory: true)
        try FileManager.default.createDirectory(at: impostor, withIntermediateDirectories: true)
        try write(Self.original, file.lastPathComponent, in: impostor)
        let (folder, aside) = (self.folder!, root.appendingPathComponent("aside"))
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.isPlaceholder = { _ in
            try? FileManager.default.moveItem(at: folder, to: aside)
            try? FileManager.default.moveItem(at: impostor, to: folder)
            return false
        }
        deps.read = { file, limit, readRoot in
            try? FileManager.default.moveItem(at: folder, to: impostor)
            try? FileManager.default.moveItem(at: aside, to: folder)
            return try SnapshotRewriteWalk.Dependencies.live.read(file, limit, readRoot)
        }
        let outcome = SnapshotRewriteWalk.rewrite(
            file: file, in: listing, root: root, limit: 1_000,
            prefilter: { _ in true }, reduce: { _ in Self.reduced },
            keepModificationDate: false, dependencies: deps)
        if FileManager.default.fileExists(atPath: aside.path) {  // refused before the read
            try FileManager.default.moveItem(at: folder, to: impostor)
            try FileManager.default.moveItem(at: aside, to: folder)
        }
        XCTAssertEqual(outcome, .folderFailed)
        XCTAssertEqual(try Data(contentsOf: impostor.appendingPathComponent(
            file.lastPathComponent)), Self.original, "the folder swapped in is not written")
    }

    func testTheReadIsConfinedBelowTheCallersRoot() throws {
        let file = try write()
        let roots = Calls()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.read = { file, limit, root in
            roots.add(root.path)
            return try SnapshotRewriteWalk.Dependencies.live.read(file, limit, root)
        }
        XCTAssertEqual(rewrite(file, dependencies: deps), .rewritten)
        XCTAssertEqual(roots.all, [root.path])
    }

    // MARK: - rewrite: the file itself changed

    /// A peer appends to the file after it was read: the reduced bytes would drop that
    /// line, so nothing is written.
    func testAFileAppendedToAfterTheReadIsLeft() throws {
        let file = try write()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.read = { file, limit, root in
            defer {
                let handle = try? FileHandle(forWritingTo: file)
                _ = try? handle?.seekToEnd()
                try? handle?.write(contentsOf: Data("more".utf8))
                try? handle?.close()
            }
            return try SnapshotRewriteWalk.Dependencies.live.read(file, limit, root)
        }
        XCTAssertEqual(rewrite(file, dependencies: deps), .fileChanged)
        XCTAssertEqual(try Data(contentsOf: file), Self.original + Data("more".utf8))
    }

    /// A new file put at the name after the read (another inode) is not replaced.
    func testAFileReplacedAfterTheReadIsLeft() throws {
        let file = try write()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.read = { file, limit, root in
            defer {
                try? FileManager.default.removeItem(at: file)
                try? Self.original.write(to: file)
            }
            return try SnapshotRewriteWalk.Dependencies.live.read(file, limit, root)
        }
        XCTAssertEqual(rewrite(file, dependencies: deps), .fileChanged)
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
    }

    /// The write goes through the folder descriptor opened at the start: a real folder moved
    /// in under the name at the last moment gets nothing, and the file read is the one written.
    func testTheWriteGoesToTheFolderReadNotOneMovedInAtItsName() throws {
        let file = try write()
        let impostor = root.appendingPathComponent("impostor", isDirectory: true)
        try FileManager.default.createDirectory(at: impostor, withIntermediateDirectories: true)
        let decoy = try write(Self.original, file.lastPathComponent, in: impostor)
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        let folder = self.folder!
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.mayWrite = Self.secondLook {
            try? FileManager.default.moveItem(at: folder, to: moved)
            try? FileManager.default.moveItem(at: impostor, to: folder)
            return true
        }
        XCTAssertEqual(rewrite(file, dependencies: deps), .rewritten)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(
            file.lastPathComponent)), Self.original, "the folder moved in is not written")
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent(
            file.lastPathComponent)), Self.reduced)
        _ = decoy
    }

    func testNoWriteOnceTheCallerMayNoLongerWrite() throws {
        let file = try write()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.mayWrite = Self.secondLook { false }
        XCTAssertEqual(rewrite(file, dependencies: deps), .writeFailed)
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path),
                       [file.lastPathComponent], "no staged file is left")
    }

    func testANilModeKeepsTheFilesBits() throws {
        let file = try write()
        chmod(file.path, 0o640)
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.mode = nil
        XCTAssertEqual(rewrite(file, dependencies: deps), .rewritten)
        var info = stat()
        XCTAssertEqual(lstat(file.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o640)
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
        deps.mayWrite = { calls.add("write"); return true }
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

    func testTheKeptDateGoesToTheWriteNotAfterIt() throws {
        let file = try write()
        let then = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: then], ofItemAtPath: file.path)
        let times = Calls()
        let folder = self.folder!
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.mayWrite = {
            // Before the swap: the staged copy already carries the kept date.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasPrefix(".") {
                var info = stat()
                if lstat(folder.appendingPathComponent(name).path, &info) == 0 {
                    times.add("\(info.st_mtimespec.tv_sec)")
                }
            }
            return true
        }
        XCTAssertEqual(rewrite(file, keepDate: true, dependencies: deps), .rewritten)
        XCTAssertEqual(times.all, ["1700000000"])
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
        deps.mayWrite = { calls.add("write"); return true }
        XCTAssertEqual(rewrite(file, dependencies: deps), .rewritten)
        XCTAssertEqual(calls.all, ["write", "stamp reduced", "write"])
        XCTAssertEqual(SnapshotManifest.verify(snapshot: file, data: Self.reduced), .verified)
    }

    func testFailedWriteRestoresTheOriginalHash() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Self.original)
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.mayWrite = Self.secondLook { false }
        XCTAssertEqual(rewrite(file, dependencies: deps), .writeFailed)
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
        XCTAssertEqual(SnapshotManifest.verify(snapshot: file, data: Self.original), .verified)
    }

    /// The stamp is a write too: the hold is asked before it.
    func testAHoldAlreadyLostStampsNothing() throws {
        let file = try write()
        try SnapshotManifest.record(snapshotFile: file, data: Self.original)
        let calls = Calls()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.stamp = { url, data in
            calls.add("stamp")
            try SnapshotRewriteWalk.Dependencies.live.stamp(url, data)
        }
        deps.mayWrite = { false }
        XCTAssertEqual(rewrite(file, dependencies: deps), .writeFailed)
        XCTAssertEqual(calls.all, [])
        XCTAssertEqual(try Data(contentsOf: file), Self.original)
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
