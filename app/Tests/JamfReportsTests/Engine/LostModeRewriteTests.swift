import Foundation
import XCTest
@testable import JamfReports

/// The rewrite of saved mobile snapshots: the start of a Jamf Pro collect
/// (`ReportEngine.rewriteLostModeTextOnce`) and the catch-up after it
/// (`ReportEngine.catchUpLostModeText`).
final class LostModeRewriteTests: XCTestCase {
    private var dataDir: URL!
    private var folder: URL!
    private let kind = MobileFleetService.deviceKind
    private let fixedNow = Date(timeIntervalSince1970: 1_790_000_000)

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) {
            lock.lock(); defer { lock.unlock() }
            stored.append(line.text)
        }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    override func setUpWithError() throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lost-mode-rewrite-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A finished check long ago, so the start pass reads every stamped file here.
        try FileManager.default.createDirectory(
            at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try Data("2000-01-01".utf8).write(to: markerURL)
    }

    override func tearDownWithError() throws {
        // A test may leave a folder read-only.
        chmod(folder.path, 0o700)
        try? FileManager.default.removeItem(at: dataDir)
    }

    private static let old = #"""
        [{"id":"7","security":{"lostModeEnabled":true,"lostModePhoneNumber":"555-0100",
          "lostModeMessage":"Call the help desk"},
          "extra":{"nested":[{"lostModeLocation":"Building 4","lostModeFootnote":"Reward"}]}}]
        """#
    private static let clean = #"[{"id":"7","security":{"lostModeEnabled":false}}]"#
    private static var stripped: Data {
        ReportEngine.droppingLostModeText(Data(old.utf8), sortedKeys: true)!
    }

    @discardableResult
    private func write(_ text: String, _ name: String, in dir: URL? = nil) throws -> URL {
        let url = (dir ?? folder).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func rewrite(
        archive: URL? = nil, limit: Int = BoundedFile.inventoryLimit
    ) -> Lines {
        let lines = Lines()
        ReportEngine.rewriteLostModeTextOnce(
            dataDir: dataDir, archiveRoot: archive, now: fixedNow, limit: limit, onLine: lines.add)
        return lines
    }

    private var markerURL: URL {
        dataDir.appendingPathComponent("state/\(ReportEngine.lostModeRewriteMarker)")
    }
    private var today: String { SummaryJSONParser.dateFormatter.string(from: fixedNow) }
    /// The marker holds the day of the run under test.
    private var markerExists: Bool {
        (try? String(contentsOf: markerURL, encoding: .utf8)) == today
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testKeysAtTwoDepthsAreRemovedAndTheRestKept() throws {
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        let lines = rewrite()

        let data = try Data(contentsOf: file)
        XCTAssertEqual(data, Self.stripped)
        let text = String(decoding: data, as: UTF8.self)
        for key in ReportEngine.lostModeTextKeys { XCTAssertFalse(text.contains(key), key) }
        let record = try XCTUnwrap(
            (try JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first)
        XCTAssertEqual((record["security"] as? [String: Any])?["lostModeEnabled"] as? Bool, true)
        XCTAssertEqual(record["id"] as? String, "7")
        XCTAssertNotNil(record["extra"])
        XCTAssertEqual(lines.all, ["[info] removed lost-mode text from 1 mobile device snapshots"])
        XCTAssertTrue(markerExists)
        XCTAssertEqual(try mode(markerURL), 0o600)
        XCTAssertEqual(try mode(markerURL.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try mode(file), 0o600)
    }

    func testSnapshotWithoutTheKeysIsByteIdenticalAndNothingIsLogged() throws {
        let file = try write(Self.clean, "\(kind)_20260101T000000.json")
        let lines = rewrite()
        XCTAssertEqual(try Data(contentsOf: file), Data(Self.clean.utf8))
        XCTAssertEqual(lines.all, [])
        XCTAssertTrue(markerExists)
    }

    /// A file that names none of the four keys is skipped before it is parsed: it has nothing
    /// to strip, so even one that is not JSON is not warned about.
    func testFileWithoutTheKeyNamesIsNotParsed() throws {
        _ = try write("{\"security\": {\"lostModeEnabled\": tru", "\(kind)_20260101T000000.json")
        XCTAssertEqual(rewrite().all, [])
        XCTAssertTrue(markerExists)
    }

    /// A name with no stamp at its end is the catch-up's to read.
    func testConflictCopyIsLeftForTheCatchUpAndManifestJSONIsUntouched() throws {
        let copy = try write(Self.old, "\(kind)_20260101T000000 2.json")
        let manifest = try write("not a manifest", SnapshotManifest.fileName)
        let lines = rewrite()
        XCTAssertEqual(try Data(contentsOf: copy), Data(Self.old.utf8))
        XCTAssertEqual(try Data(contentsOf: manifest), Data("not a manifest".utf8))
        XCTAssertTrue(lines.all.filter { $0.hasPrefix("[warn]") }.isEmpty)
    }

    func testUnparsableFileIsLeftWarnedWithoutForgeryAndStillCompletes() throws {
        let junk = "{\"lostModeMessage\": \"secret"
        let bad = try write(junk, "\(kind)\n[partial] forged_20260102T000000.json")
        let good = try write(Self.old, "\(kind)_20260101T000000.json")
        let lines = rewrite()

        XCTAssertEqual(try Data(contentsOf: bad), Data(junk.utf8))
        XCTAssertFalse(String(decoding: try Data(contentsOf: good), as: UTF8.self)
            .contains("lostModePhoneNumber"))
        let warns = lines.all.filter { $0.hasPrefix("[warn]") }
        XCTAssertEqual(warns.count, 1)
        XCTAssertFalse(warns[0].contains("\n"))
        XCTAssertFalse(warns[0].contains("secret"))
        XCTAssertTrue(warns[0].contains("may still contain lost-mode text"))
        XCTAssertTrue(warns[0].contains("delete or replace"))
        XCTAssertTrue(warns[0].contains("cannot be read or parsed"))
        XCTAssertTrue(markerExists, "a parse failure is final, so the pass is complete")
    }

    func testMarkerStopsASecondPass() throws {
        _ = rewrite()
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        let lines = rewrite()
        XCTAssertEqual(try Data(contentsOf: file), Data(Self.old.utf8))
        XCTAssertEqual(lines.all, [])
    }

    func testVerifiedManifestEntryIsRestampedAndUnlistedOnesAreNotAdded() throws {
        let listed = try write(Self.old, "\(kind)_20260101T000000.json")
        let unlisted = try write(Self.old, "\(kind)_20260102T000000.json")
        try SnapshotManifest.record(snapshotFile: listed, data: Data(Self.old.utf8))

        _ = rewrite()

        XCTAssertEqual(
            SnapshotManifest.verify(snapshot: listed, data: try Data(contentsOf: listed)),
            .verified)
        XCTAssertEqual(
            SnapshotManifest.verify(snapshot: unlisted, data: try Data(contentsOf: unlisted)),
            .omitted)
    }

    func testMismatchedManifestEntryStaysMismatchedAfterTheStrip() throws {
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        try SnapshotManifest.record(snapshotFile: file, data: Data("something else".utf8))

        _ = rewrite()

        XCTAssertEqual(try Data(contentsOf: file), Self.stripped)
        XCTAssertEqual(
            SnapshotManifest.verify(snapshot: file, data: try Data(contentsOf: file)), .mismatch)
    }

    /// A crash after the manifest was stamped but before the file was written: the entry names
    /// the stripped bytes, the file is still the original. The next pass finishes the write.
    func testCrashBetweenStampAndWriteIsRepairedOnTheNextPass() throws {
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        try SnapshotManifest.record(snapshotFile: file, data: Self.stripped)

        _ = rewrite()

        XCTAssertEqual(try Data(contentsOf: file), Self.stripped)
        XCTAssertEqual(
            SnapshotManifest.verify(snapshot: file, data: try Data(contentsOf: file)), .verified)
    }

    func testWriteFailureWarnsOnceKeepsTheFileAndLeavesNoMarker() throws {
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        chmod(folder.path, 0o500)
        let lines = rewrite()
        chmod(folder.path, 0o700)

        XCTAssertEqual(try Data(contentsOf: file), Data(Self.old.utf8))
        let warns = lines.all.filter { $0.hasPrefix("[warn]") }
        XCTAssertEqual(warns.count, 1)
        XCTAssertTrue(warns[0].contains("could not be rewritten"))
        XCTAssertTrue(warns[0].contains(file.lastPathComponent))
        XCTAssertFalse(lines.all.contains { $0.hasPrefix("[info]") })
        XCTAssertFalse(markerExists)

        _ = rewrite()
        XCTAssertEqual(try Data(contentsOf: file), Self.stripped)
        XCTAssertTrue(markerExists)
    }

    /// A file that can never be read is final, like an unparsable one: warned once, and the
    /// marker is written so later collects do not rescan it.
    func testTooLargeFileIsWarnedOnceAndCompletes() throws {
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        let lines = rewrite(limit: 10)
        XCTAssertEqual(try Data(contentsOf: file), Data(Self.old.utf8))
        XCTAssertEqual(lines.all.filter { $0.contains("cannot be read or parsed") }.count, 1)
        XCTAssertTrue(markerExists)
        XCTAssertEqual(rewrite().all, [])
    }

    func testPlantedHardLinkIsNamedOnceAndCompletes() throws {
        let target = try write(Self.old, "\(kind)_20260101T000000.json")
        let link = folder.appendingPathComponent("\(kind)_20260102T000000.json")
        XCTAssertEqual(Darwin.link(target.path, link.path), 0)
        let lines = rewrite()
        let warns = lines.all.filter { $0.hasPrefix("[warn]") }
        XCTAssertEqual(warns.count, 1)
        XCTAssertTrue(warns[0].contains("cannot be read or parsed"))
        XCTAssertTrue(markerExists)
    }

    func testPermissionDeniedIsRetryable() throws {
        // Only errnos that cannot change on retry are final; EACCES can.
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        chmod(file.path, 0o000)
        let lines = rewrite()
        chmod(file.path, 0o600)
        XCTAssertEqual(lines.all.filter { $0.contains("could not be read") }.count, 1)
        XCTAssertFalse(markerExists)
    }

    func testSymlinkedKindFolderIsRefusedAndLeavesNoMarker() throws {
        let elsewhere = dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let planted = try write(Self.old, "\(kind)_20260101T000000.json", in: elsewhere)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)

        let lines = rewrite()

        XCTAssertEqual(try Data(contentsOf: planted), Data(Self.old.utf8))
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("[warn]") }.count, 1)
        XCTAssertFalse(markerExists)
    }

    func testKindFolderThatCannotBeListedLeavesNoMarker() throws {
        try FileManager.default.removeItem(at: folder)
        try Data("x".utf8).write(to: folder)
        _ = rewrite()
        XCTAssertFalse(markerExists)
    }

    func testRefusedStateFolderWarnsAndSkips() throws {
        let file = try write(Self.old, "\(kind)_20260101T000000.json")
        let elsewhere = dataDir.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: markerURL.deletingLastPathComponent())
        try FileManager.default.createSymbolicLink(
            at: dataDir.appendingPathComponent("state"), withDestinationURL: elsewhere)
        let lines = rewrite()
        XCTAssertEqual(try Data(contentsOf: file), Data(Self.old.utf8))
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("[warn] state") }.count, 1)
    }

    func testLegacyInventoryKindAndTheArchiveFoldersAreRewritten() throws {
        let legacyDir = dataDir.appendingPathComponent(
            MobileFleetService.legacyInventoryKind, isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacy = try write(Self.old, "legacy_20260101T000000.json", in: legacyDir)

        let archive = dataDir.appendingPathComponent("_archive", isDirectory: true)
        let archived = archive.appendingPathComponent("jamf-cli-data/\(kind)", isDirectory: true)
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        let archivedFile = try write(Self.old, "\(kind)_20250101T000000.json", in: archived)

        let lines = rewrite(archive: archive)

        XCTAssertEqual(try Data(contentsOf: legacy), Self.stripped)
        XCTAssertEqual(try Data(contentsOf: archivedFile), Self.stripped)
        XCTAssertEqual(lines.all, ["[info] removed lost-mode text from 2 mobile device snapshots"])
        XCTAssertTrue(markerExists)
    }

    /// A refused `archive_dir` still archives into `_archive` (retention's own fallback), so the
    /// pass must look there.
    func testRefusedArchiveDirStillSweepsTheDefaultArchive() throws {
        let lines = Lines()
        let refused = try JSONDecoder().decode(
            RetentionConfig.self, from: Data(#"{"archive_dir":"/Users/Shared/jr-archive"}"#.utf8))
        let root = try XCTUnwrap(ReportEngine.lostModeArchiveRoot(
            config: refused, workspace: dataDir, onLine: lines.add))
        XCTAssertEqual(root.lastPathComponent, "_archive")
        XCTAssertEqual(lines.all.filter { $0.contains("retention.archive_dir") }.count, 1)
    }

    func testArchiveRootThatResolvesOutsideTheWorkspaceIsNotSweptAndWarns() throws {
        let lines = Lines()
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("lost-mode-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(
            at: dataDir.appendingPathComponent("_archive"), withDestinationURL: outside)
        XCTAssertNil(ReportEngine.lostModeArchiveRoot(
            config: nil, workspace: dataDir, onLine: lines.add))
        XCTAssertEqual(lines.all.count, 1)
        XCTAssertTrue(lines.all[0].hasPrefix("[warn]"))
    }

    func testDefaultArchiveRootIsInsideTheWorkspace() {
        let lines = Lines()
        let inside = ReportEngine.lostModeArchiveRoot(
            config: nil, workspace: dataDir, onLine: lines.add)
        XCTAssertEqual(inside?.lastPathComponent, "_archive")
        XCTAssertEqual(lines.all, [])
    }

    func testTheFirstCheckReadsSnapshotsStampedToday() throws {
        try FileManager.default.removeItem(at: markerURL)
        let older = try write(Self.old, "\(kind)_20260101T000000.json")
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd"
        let newer = try write(Self.old, "\(kind)_\(stamp.string(from: fixedNow))T120000.json")
        _ = rewrite()
        XCTAssertEqual(try Data(contentsOf: older), Data(Self.old.utf8))
        XCTAssertEqual(try Data(contentsOf: newer), Self.stripped)
        XCTAssertTrue(markerExists)
    }

    func testSnapshotNewerThanTheMarkerIsStillRewritten() throws {
        _ = rewrite()
        XCTAssertTrue(markerExists)
        let older = try write(Self.old, "\(kind)_20200101T000000.json")
        let newer = try write(Self.old, "\(kind)_29990101T000000.json")
        _ = rewrite()
        XCTAssertEqual(try Data(contentsOf: newer), Self.stripped)
        XCTAssertEqual(try Data(contentsOf: older), Data(Self.old.utf8))
    }

    /// This pass has always read (downloaded) an evicted placeholder and rewritten it.
    func testThePassStillDownloadsPlaceholders() {
        XCTAssertTrue(ReportEngine.lostModeDependencies.downloadsPlaceholders)
    }

    func testFutureMarkerDoesNotSkipNewFiles() throws {
        try FileManager.default.createDirectory(
            at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("2999-01-01".utf8).write(to: markerURL)
        let file = try write(Self.old, "\(kind)_20271101T000000.json")
        _ = rewrite()
        XCTAssertEqual(try Data(contentsOf: file), Self.stripped)
    }

    func testCompletePassMovesTheMarkerToTodayAndLaterPassesSkipOlderFiles() throws {
        try FileManager.default.createDirectory(
            at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("2020-01-01".utf8).write(to: markerURL)
        _ = rewrite()
        let today = SummaryJSONParser.dateFormatter.string(from: fixedNow)
        XCTAssertEqual(try String(contentsOf: markerURL, encoding: .utf8), today)
        let between = try write(Self.old, "\(kind)_20200601T000000.json")
        _ = rewrite()
        XCTAssertEqual(try Data(contentsOf: between), Data(Self.old.utf8))
    }

    func testIncompletePassDoesNotAdvanceTheMarker() throws {
        try FileManager.default.createDirectory(
            at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("2020-01-01".utf8).write(to: markerURL)
        let file = try write(Self.old, "\(kind)_29990101T000000.json")
        chmod(file.path, 0o000)
        defer { chmod(file.path, 0o600) }
        _ = rewrite()
        XCTAssertEqual(try String(contentsOf: markerURL, encoding: .utf8), "2020-01-01")
    }

    // MARK: - The catch-up

    private static let named = #"[{"id":"7","userAndLocation":{"realName":"Placeholder Name"},"#
        + #""security":{"lostModeEnabled":true,"lostModeMessage":"Call the help desk"}}]"#
    private let profile = "lostprof"

    /// A workspaces root of its own, with one workspace and its data folder.
    private func workspaceRoot() throws -> (root: URL, data: URL) {
        let root = dataDir.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let data = root.appendingPathComponent("\(profile)/jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        return (root, data)
    }

    @discardableResult
    private func plant(_ text: String, _ path: String, under base: URL) throws -> URL {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @discardableResult
    private func catchUp(
        _ root: URL, stopAfter: Int? = nil,
        dependencies: SnapshotRewriteWalk.Dependencies = .live,
        stillHolds: @escaping @Sendable () -> Bool = { true }
    ) throws -> [String] {
        var asked = 0
        let lines = Lines()
        ReportEngine.catchUpLostModeText(
            workspace: try WorkspaceID(validating: profile), workspacesRoot: root, now: fixedNow,
            shouldStop: {
                defer { asked += 1 }
                return stopAfter.map { asked >= $0 } ?? false
            },
            stillHolds: stillHolds, walkDependencies: dependencies, onLine: lines.add)
        return lines.all
    }

    private func checkedList(_ data: URL) throws -> (files: [String], cloud: Int?, other: Int?) {
        let url = data.appendingPathComponent("state/\(ReportEngine.lostModeCheckedFile)")
        let list = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let files = try XCTUnwrap(list["files"] as? [String: Any])
        return (files.keys.sorted(), list["cloud"] as? Int, list["other"] as? Int)
    }

    private func holdsLostModeText(_ file: URL) throws -> Bool {
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        return ReportEngine.lostModeTextKeys.contains { text.contains("\"\($0)\"") }
    }

    /// Merged folders and the live folders, older folder names and saved lookups, on a shared
    /// workspace that keeps names: the text goes and the names stay.
    func testLostModeTextIsRemovedFromMergedFolders() throws {
        let (root, data) = try workspaceRoot()
        let keep = "jamf_cli:\n  keep_account_names: true\n"
        try plant(keep + "shared_workspace:\n  enabled: true\n",
                  "\(profile)/config.yaml", under: root)
        let merged = "_merged/oldsite-20260101-120000"
        try plant(keep, "\(merged)/workspace/config.yaml", under: root)
        let legacy = MobileFleetService.legacyInventoryKind
        let files = try [
            "\(merged)/archive/snapshots/\(kind)/\(kind)_20250101T000000.json",
            "\(merged)/workspace/jamf-cli-data/mobile_devices_list/a_20250102T000000.json",
            "\(merged)/workspace/jamf-cli-data/mobile-devices/C02TEST.json",
            "\(merged)/workspace/_archive/jamf-cli-data/\(legacy)/b_20250103T000000.json",
            "\(profile)/jamf-cli-data/\(kind)/\(kind)_20250101T000000 2.json",
            "\(profile)/jamf-cli-data/mobile_device_inventory_details/c_20250104T000000.json",
            "\(profile)/jamf-cli-data/mobile-devices/C02LIVE.json",
        ].map { try plant(Self.named, $0, under: root) }
        let computers = try plant(
            Self.named, "\(merged)/archive/snapshots/computers/computers_20250101T000000.json",
            under: root)

        let lines = try catchUp(root)

        for file in files {
            XCTAssertFalse(try holdsLostModeText(file), file.path)
            XCTAssertTrue(String(decoding: try Data(contentsOf: file), as: UTF8.self)
                .contains("Placeholder Name"), file.path)
        }
        XCTAssertEqual(try Data(contentsOf: computers), Data(Self.named.utf8))
        XCTAssertEqual(lines, [
            "[info] lost-mode check: removed lost-mode text from 7 mobile device snapshots"
        ])
        let list = try checkedList(data)
        XCTAssertEqual(list.files.count, 7)
        XCTAssertEqual(list.cloud, 0)
        XCTAssertEqual(list.other, 0)
        XCTAssertEqual(try catchUp(root), [], "every file is on the list")
    }

    func testTheCatchUpContinuesAfterAStop() throws {
        let (root, data) = try workspaceRoot()
        let files = try (1...3).map {
            try plant(Self.old, "\(kind)/\(kind)_2025010\($0)T000000.json", under: data)
        }
        let lines = try catchUp(root, stopAfter: 1)
        XCTAssertEqual(try checkedList(data).files.count, 1)
        XCTAssertEqual(try checkedList(data).other, 2)
        XCTAssertFalse(try holdsLostModeText(files[2]), "newest first")
        XCTAssertTrue(lines.contains { $0.contains("2 files not reached") }, "\(lines)")

        try catchUp(root)

        XCTAssertEqual(try checkedList(data).files.count, 3)
        XCTAssertEqual(try checkedList(data).other, 0)
        for file in files { XCTAssertFalse(try holdsLostModeText(file)) }
    }

    func testAFileThatCannotBeReadCostsOneReadPerCollect() throws {
        let (root, data) = try workspaceRoot()
        try plant(Self.old, "\(kind)/good_20250101T000000.json", under: data)
        try plant(Self.old, "\(kind)/bad_20250102T000000.json", under: data)
        let reads = Lines()
        var deps = SnapshotRewriteWalk.Dependencies.live
        let live = deps.read
        deps.read = { file, limit, root in
            reads.add(.init(timestamp: Date(), level: .info, text: file.lastPathComponent))
            guard !file.lastPathComponent.hasPrefix("bad") else {
                throw BoundedFile.Failure.unreadable(EACCES)
            }
            return try live(file, limit, root)
        }
        try catchUp(root, dependencies: deps)
        XCTAssertEqual(reads.all.count, 2)

        let lines = try catchUp(root, dependencies: deps)

        XCTAssertEqual(reads.all.count, 3)
        XCTAssertEqual(try checkedList(data).other, 1)
        XCTAssertTrue(lines.contains {
            $0.hasPrefix("[warn]") && $0.contains("1 files could not be read") }, "\(lines)")
    }

    /// The size and date recorded are those written, so a file put back is read again.
    func testTheCatchUpReadsAFileRestoredRightAfterARewriteAgain() throws {
        let (root, data) = try workspaceRoot()
        let file = try plant(Self.old, "\(kind)/\(kind)_20250101T000000.json", under: data)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let restore: @Sendable (URL) -> Void = { _ in
            try? Data(Self.old.utf8).write(to: file, options: .atomic)
            try? FileManager.default.setAttributes(
                [.modificationDate: date], ofItemAtPath: file.path)
        }
        restore(file)
        try SnapshotRewriteWalk.$afterInstall.withValue(restore, operation: {
            try catchUp(root)
        })
        XCTAssertEqual(try checkedList(data).files, [])
        XCTAssertEqual(try checkedList(data).other, 1)

        try catchUp(root)

        XCTAssertFalse(try holdsLostModeText(file))
        XCTAssertEqual(try checkedList(data).other, 0)
    }

    func testTheCatchUpReadsNoEvictedFile() throws {
        let (root, data) = try workspaceRoot()
        let file = try plant(Self.old, "\(kind)/\(kind)_20250101T000000.json", under: data)
        let reads = Lines()
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.isPlaceholder = { _ in true }
        deps.read = { file, _, _ in
            reads.add(.init(timestamp: Date(), level: .info, text: file.lastPathComponent))
            return Data()
        }
        let lines = try catchUp(root, dependencies: deps)
        XCTAssertEqual(reads.all, [])
        XCTAssertEqual(try checkedList(data).cloud, 1)
        XCTAssertEqual(try checkedList(data).other, 0)
        XCTAssertTrue(lines.contains {
            $0.contains("1 stored only in the cloud, not checked yet") }, "\(lines)")

        // The folder's manifest alone stored in the cloud: rewriting the file would read it.
        try plant("{}", "\(kind)/\(SnapshotManifest.fileName)", under: data)
        deps = .live
        deps.isPlaceholder = { $0.lastPathComponent == SnapshotManifest.fileName }
        try catchUp(root, dependencies: deps)
        XCTAssertEqual(try Data(contentsOf: file), Data(Self.old.utf8))
        XCTAssertEqual(try checkedList(data).cloud, 0, "the snapshot itself is on this Mac")
        XCTAssertEqual(try checkedList(data).other, 1)
    }

    /// Settings and merge records stored only in the cloud are not read either: the merged
    /// folders wait until they are on this Mac.
    func testMergedFoldersWaitForSettingsAndRecordsStoredInTheCloud() throws {
        let (root, _) = try workspaceRoot()
        let merged = "_merged/oldsite-20260101-120000"
        try plant("jamf_cli:\n  data_dir: typed\n", "\(merged)/workspace/config.yaml", under: root)
        let path = "\(merged)/workspace/typed/\(kind)/a_20250101T000000.json"
        for name in ["config.yaml", SharedWorkspace.claimFilename, ".merge-journal.json",
                     ".merge-plan.json"] {
            var deps = SnapshotRewriteWalk.Dependencies.live
            deps.isPlaceholder = { $0.lastPathComponent == name }
            let file = try plant(Self.old, path, under: root)
            let lines = try catchUp(root, dependencies: deps)
            XCTAssertEqual(try Data(contentsOf: file), Data(Self.old.utf8), name)
            XCTAssertTrue(
                lines.contains { $0.contains("1 merged folders not checked") }, "\(name) \(lines)")
        }
        try catchUp(root)
        XCTAssertFalse(try holdsLostModeText(root.appendingPathComponent(path)),
                       "read once everything is on this Mac")
    }

    /// A merged folder a linked workspace uses is that workspace's folder; another workspace's
    /// catch-up removes the text there too.
    func testLostModeTextLeavesALinkedWorkspacesSnapshots() throws {
        let (root, _) = try workspaceRoot()
        let merged = "_merged/old-20260101-120000"
        try plant("jamf_cli:\n  profile: \"old\"\n", "\(merged)/workspace/config.yaml", under: root)
        let file = try plant(
            Self.old, "\(merged)/workspace/jamf-cli-data/\(kind)/a_20250101T000000.json", under: root)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("old").path,
            withDestinationPath: "\(merged)/workspace")
        try catchUp(root)
        XCTAssertFalse(try holdsLostModeText(file))
    }

    private static let waitingFolder = "_merged/old-20260101-120000"

    private func peerClaim(_ root: URL) throws -> URL {
        let stamp = ISO8601DateFormatter()
        return try plant(#"{"host":{"id":"other-mac","name":"Other"},"operation":"collect","#
            + #""startedAt":"\#(stamp.string(from: Date()))","#
            + #""expiresAt":"\#(stamp.string(from: Date().addingTimeInterval(3600)))","#
            + #""pid":1,"appVersion":"3.0"}"#, "peer/automation/.workspace-claim.json",
            under: root)
    }

    /// One snapshot of a merged folder, counted as left by a pass stopped before it.
    private func leaveOneMergedFile(_ root: URL) throws -> URL {
        try plant("jamf_cli:\n  profile: \"old\"\n",
                  "\(Self.waitingFolder)/workspace/config.yaml", under: root)
        let file = try plant(
            Self.old, "\(Self.waitingFolder)/archive/snapshots/\(kind)/a_20250101T000000.json",
            under: root)
        try catchUp(root, stopAfter: 0)
        return file
    }

    func testAFileInAWaitingMergedFolderStaysCounted() throws {
        for what in ["settings in the cloud", "a folder that cannot be listed", "another Mac"] {
            let (root, data) = try workspaceRoot()
            let file = try leaveOneMergedFile(root)
            XCTAssertEqual(try checkedList(data).other, 1, what)
            var deps = SnapshotRewriteWalk.Dependencies.live
            var claim: URL?
            let folder = root.appendingPathComponent(Self.waitingFolder).path
            switch what {
            case "settings in the cloud":
                deps.isPlaceholder = { $0.lastPathComponent == "config.yaml" }
            case "another Mac": claim = try peerClaim(root)
            default: chmod(folder, 0)
            }
            try catchUp(root, dependencies: deps)
            XCTAssertEqual(try checkedList(data).other, 1, what)
            XCTAssertEqual(
                ConfigDoctorService.lostModeUncheckedRows(dataDir: data).count, 1, what)
            chmod(folder, 0o700)
            if let claim { try FileManager.default.removeItem(at: claim) }
            try catchUp(root)
            XCTAssertFalse(try holdsLostModeText(file), what)
            XCTAssertEqual(try checkedList(data).other, 0, what)
            try FileManager.default.removeItem(at: root)
        }
    }

    func testAFileInASnapshotFolderThatCannotBeListedStaysCounted() throws {
        let (root, data) = try workspaceRoot()
        try plant(Self.old, "\(kind)/a_20250101T000000.json", under: data)
        try catchUp(root, stopAfter: 0)
        let own = data.appendingPathComponent(kind).path
        chmod(own, 0)
        defer { chmod(own, 0o700) }
        try catchUp(root)
        XCTAssertEqual(try checkedList(data).other, 1)
        chmod(own, 0o700)
        try catchUp(root)
        XCTAssertEqual(try checkedList(data).other, 0)
    }

    /// Only the files of the folders a pass left out keep their place in the count.
    func testTheCountDropsTheFilesAPassFinishesBesideAWaitingFolder() throws {
        let (root, data) = try workspaceRoot()
        for day in [2, 3] {
            try plant(Self.old, "\(kind)/a_2025010\(day)T000000.json", under: data)
        }
        _ = try leaveOneMergedFile(root)
        XCTAssertEqual(try checkedList(data).other, 3)
        _ = try peerClaim(root)
        try catchUp(root)
        XCTAssertEqual(try checkedList(data).other, 1)
    }

    func testADeletedFileLeavesTheCount() throws {
        let (root, data) = try workspaceRoot()
        let file = try plant(Self.old, "\(kind)/a_20250101T000000.json", under: data)
        try catchUp(root, stopAfter: 0)
        try FileManager.default.removeItem(at: file)
        try catchUp(root)
        XCTAssertEqual(try checkedList(data).other, 0)
    }

    /// The hold is lost while the folders are listed: the list another Mac writes stays.
    func testAHoldLostWhileListingWritesNoList() throws {
        let (root, data) = try workspaceRoot()
        try plant(Self.old, "\(kind)/a_20250101T000000.json", under: data)
        let list = try plant(#"{"cloud":0,"files":{},"other":0,"version":1}"#,
                             "state/\(ReportEngine.lostModeCheckedFile)", under: data)
        let before = try Data(contentsOf: list)
        let asked = Lines()
        try catchUp(root, stillHolds: {
            asked.add(.init(timestamp: Date(), level: .info, text: "asked"))
            return asked.all.count == 1
        })
        XCTAssertEqual(try Data(contentsOf: list), before)
    }
}
