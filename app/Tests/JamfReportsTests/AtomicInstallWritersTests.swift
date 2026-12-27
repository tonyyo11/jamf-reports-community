import Foundation
import os
import XCTest
@testable import JamfReports

/// The small-file writers install through `AtomicInstall`: a link planted at the destination
/// is replaced by a regular file (never written through), and the file's mode is the one the
/// writer sets, or the mode of the file it replaces.
final class AtomicInstallWritersTests: XCTestCase {
    private var root: URL!
    private var victim: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("atomic-writers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        victim = root.appendingPathComponent("victim.txt")
        try Data("keep".utf8).write(to: victim)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func plantLink(at url: URL) throws {
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: victim)
    }

    private func assertReplaced(_ url: URL, mode: Int16? = nil, file: StaticString = #filePath,
                                line: UInt = #line) throws {
        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "keep", file: file, line: line)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attrs[.type] as? FileAttributeType, .typeRegular, "not a link", file: file, line: line)
        if let mode {
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.int16Value, mode, file: file, line: line)
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            .filter { $0.contains(".tmp-") }
        XCTAssertEqual(left, [], "no staging file left", file: file, line: line)
    }

    private func mode(of url: URL) throws -> Int16 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.int16Value ?? -1
    }

    func testAFileNeverReplacesARealFolder() throws {
        let folder = root.appendingPathComponent("Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = folder.appendingPathComponent("kept.txt")
        try Data("keep".utf8).write(to: kept)
        XCTAssertThrowsError(try AtomicInstall.write(Data("x".utf8), to: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(left.contains { $0.contains(".tmp-") }, "\(left)")
    }

    func testWriteReplacesALinkAndSetsTheMode() throws {
        let dest = root.appendingPathComponent("out.json")
        try plantLink(at: dest)
        try AtomicInstall.write(Data("new".utf8), to: dest, mode: 0o600)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "new")
        try assertReplaced(dest, mode: 0o600)
    }

    /// The date is set on the staged file before it is installed, so it cannot fail after.
    func testWriteSetsTheGivenModificationTime() throws {
        let dest = root.appendingPathComponent("out.json")
        try AtomicInstall.write(Data("new".utf8), to: dest, mode: 0o600,
                                modificationTime: timespec(tv_sec: 1_700_000_000, tv_nsec: 0))
        let date = try FileManager.default.attributesOfItem(atPath: dest.path)[.modificationDate]
        XCTAssertEqual((date as? Date)?.timeIntervalSince1970, 1_700_000_000)
    }

    func testWriteKeepsTheModeOfTheFileItReplaces() throws {
        let dest = root.appendingPathComponent("out.json")
        try Data("old".utf8).write(to: dest)
        chmod(dest.path, 0o640)
        try AtomicInstall.write(Data("new".utf8), to: dest)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "new")
        XCTAssertEqual(try mode(of: dest), 0o640)
    }

    func testStatusFileReplacesALinkAt0600() throws {
        let dest = root.appendingPathComponent("daily_status.json")
        try plantLink(at: dest)
        try ScheduledRunRecorder.replaceStatusFile(at: dest, with: ["label": "daily"])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: dest)) as? [String: Any]
        XCTAssertEqual(json?["label"] as? String, "daily")
        try assertReplaced(dest, mode: 0o600)
    }

    func testStateFileReplacesALink() throws {
        let store = StateFileStore(directory: root)
        let dest = root.appendingPathComponent("computers.last")
        try plantLink(at: dest)
        try store.recordRun(report: "computers", at: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertNotNil(store.lastRun(report: "computers"))
        try assertReplaced(dest)
    }

    func testStateFileKeepsTheModeOfTheFileItReplaces() throws {
        let store = StateFileStore(directory: root)
        let dest = root.appendingPathComponent("computers.last")
        try store.recordRun(report: "computers", at: Date(timeIntervalSince1970: 1_700_000_000))
        chmod(dest.path, 0o600)
        try store.recordRun(report: "computers", at: Date(timeIntervalSince1970: 1_700_000_100))
        XCTAssertEqual(try mode(of: dest), 0o600)
    }

    func testSnapshotManifestReplacesALinkAt0600() throws {
        let dest = root.appendingPathComponent(SnapshotManifest.fileName)
        try plantLink(at: dest)
        let snapshot = root.appendingPathComponent("audit_20261011T010203.json")
        try SnapshotManifest.record(snapshotFile: snapshot, data: Data("{}".utf8))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: dest)) as? [String: Any]
        XCTAssertNotNil((json?["files"] as? [String: Any])?[snapshot.lastPathComponent])
        try assertReplaced(dest, mode: 0o600)
    }

    func testSOFACacheReplacesALink() throws {
        let dest = root.appendingPathComponent("macos.json")
        try plantLink(at: dest)
        SOFAFeedService.writeCacheAtomic(data: Data("{}".utf8), to: dest)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "{}")
        try assertReplaced(dest)
    }

    func testConfigSaveKeepsAPrivateMode() throws {
        let profile = "atomic-config-\(UUID().uuidString.lowercased())"
        let url = try ConfigService.configURL(for: profile, workspaceRoot: root)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "jamf_cli:\n  profile: \(profile)\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o600)

        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        var state = loaded.state
        state.staleDeviceDays = "61"
        _ = try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document, workspaceRoot: root)

        XCTAssertEqual(try ConfigService.load(profile: profile, workspaceRoot: root)
            .state.staleDeviceDays, "61")
        XCTAssertEqual(try mode(of: url), 0o600)
    }

    /// Every writer's folder is swept of the staged files a crash left (`.json`, `.last`, config
    /// text, anything `AtomicInstall.write` names), by the same name parser the stagers use.
    func testWriteSweepsOldStagedFilesOfEveryShape() throws {
        let fm = FileManager.default
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func staged(_ name: String, age: TimeInterval) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)],
                                 ofItemAtPath: url.path)
            return url
        }
        let day: TimeInterval = 86_400
        let oldJSON = try staged(".daily_status.json.tmp-\(UUID().uuidString)", age: 2 * day)
        let oldLast = try staged(".computers.last.tmp-\(UUID().uuidString)", age: 2 * day)
        let oldConfig = try staged(".config.yaml.tmp-\(UUID().uuidString)", age: 2 * day)
        let fresh = try staged(".computers.last.tmp-\(UUID().uuidString)", age: 3_600)
        let notUUID = try staged(".computers.last.tmp-nope", age: 2 * day)
        let visible = try staged("computers.last.tmp-\(UUID().uuidString)", age: 2 * day)
        let link = root.appendingPathComponent(".linked.json.tmp-\(UUID().uuidString)")
        try plantLink(at: link)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-2 * day)],
                             ofItemAtPath: root.path)

        try underMtimeStagingClock {
            try AtomicInstall.write(Data("new".utf8), to: root.appendingPathComponent("a.json"),
                                    now: now)
        }

        for gone in [oldJSON, oldLast, oldConfig] {
            XCTAssertFalse(fm.fileExists(atPath: gone.path), gone.lastPathComponent)
        }
        for kept in [fresh, notUUID, visible, victim!] {
            XCTAssertTrue(fm.fileExists(atPath: kept.path), kept.lastPathComponent)
        }
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: link.path), "a link is kept")
    }

    func testScaffoldIntoAChosenFolderLeavesForeignStagedFiles() throws {
        let fm = FileManager.default
        let foreign = root.appendingPathComponent(".notes.tmp-\(UUID().uuidString)")
        try Data("theirs".utf8).write(to: foreign)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 86_400)],
                             ofItemAtPath: foreign.path)
        try ScaffoldService.writeMinimalConfig(
            to: root.appendingPathComponent("config.yaml"), profile: "test")
        XCTAssertTrue(fm.fileExists(atPath: foreign.path), "another tool's file is not swept")
    }

    func testAWorkspaceWriteReplacesAnExistingFileWithMode0600() throws {
        let file = root.appendingPathComponent("snapshot.json")
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try AtomicInstall.write(Data("new".utf8), to: file, mode: 0o600)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.int16Value, 0o600)
    }

    func testAnExclusiveWriteNeverReplacesAFileOrALink() throws {
        let file = root.appendingPathComponent("config.yaml")
        try Data("mine".utf8).write(to: file)
        XCTAssertThrowsError(try AtomicInstall.write(Data("x".utf8), to: file, exclusive: true)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists)
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "mine")
        let link = root.appendingPathComponent("linked.yaml")
        try plantLink(at: link)
        XCTAssertThrowsError(try AtomicInstall.write(Data("x".utf8), to: link, exclusive: true))
        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "keep")
        let fresh = root.appendingPathComponent("new.yaml")
        try AtomicInstall.write(Data("x".utf8), to: fresh, mode: 0o600, exclusive: true)
        try assertReplaced(fresh, mode: 0o600)
    }

    /// The scaffold's config.yaml and the Protect-only one go through the seam.
    func testTheScaffoldWritersReplaceALinkAndWriteMode0600() throws {
        let config = root.appendingPathComponent("config.yaml")
        try plantLink(at: config)
        try ScaffoldService.writeMinimalConfig(to: config, profile: "p")
        try assertReplaced(config, mode: 0o600)
        let protect = root.appendingPathComponent("protect.yaml")
        try plantLink(at: protect)
        XCTAssertThrowsError(try ScaffoldService.createProtectOnlyConfig(at: protect, profile: "p")) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists)
        }
    }

    /// The ways a file is put over another: the config, the run manifest and the workbook.
    private func fileWriters() -> [(String, (URL) throws -> Void)] {
        let book = Workbook()
        _ = book.addSheet("New")
        return [
            ("config.yaml", { try AtomicInstall.write(Data("new".utf8), to: $0) }),
            ("r.xlsx.manifest.json", { try RunManifest.install(Data("new".utf8), at: $0) }),
            ("r.xlsx", { try book.write(to: $0) })
        ]
    }

    /// A folder of its own for each writer, with `old` at the name when there is one.
    private func eachWriter(
        old: String?, _ body: (URL, (URL) throws -> Void, () throws -> [String]) throws -> Void
    ) throws {
        for (name, write) in fileWriters() {
            let folder = root.appendingPathComponent("of-\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let final = folder.appendingPathComponent(name)
            if let old { try Data(old.utf8).write(to: final) }
            try body(final, write) {
                try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            }
        }
    }

    /// A share can remove the old file and then refuse the rename. The new one is then the only
    /// copy: it stays, and the error says where, without the random end of its name.
    func testARenameThatCostTheOldFileKeepsTheNewOne() throws {
        for code in [EIO, ENOENT] {
            try eachWriter(old: "old") { final, write, names in
                try AtomicInstall.$renameOver.withValue({ _, to in unlink(to); return code }) {
                    XCTAssertThrowsError(try write(final)) { error in
                        let text = error.englishDescription
                        XCTAssertTrue(text.contains("“.\(final.lastPathComponent).tmp-”"), text)
                        XCTAssertTrue(text.contains("(NSPOSIXErrorDomain \(code))"), text)
                    }
                }
                let left = try names()
                XCTAssertEqual(left.count, 1, "\(final.lastPathComponent) \(code): \(left)")
                XCTAssertEqual(left.first?.hasPrefix(".\(final.lastPathComponent).tmp-"), true)
            }
        }
    }

    /// The same, refused once: the second try puts the new file in its place.
    func testARenameThatCostTheOldFileIsTriedOnceMore() throws {
        for code in [EIO, ENOENT] {
            try eachWriter(old: "old") { final, write, names in
                let first = OSAllocatedUnfairLock(initialState: true)
                try AtomicInstall.$renameOver.withValue({ from, to in
                    if first.withLock({ let was = $0; $0 = false; return was }) {
                        unlink(to)
                        return code
                    }
                    return rename(from, to) == 0 ? 0 : errno
                }) { try write(final) }
                XCTAssertEqual(try names(), [final.lastPathComponent], "\(code)")
                XCTAssertNotEqual(try Data(contentsOf: final), Data("old".utf8))
            }
        }
    }

    /// Refused with the old file still there, or with none before: nothing is left beside it.
    func testARefusedRenameLeavesTheOldFileAndNoStagedOne() throws {
        for old in ["old", nil] {
            try eachWriter(old: old) { final, write, names in
                try AtomicInstall.$renameOver.withValue({ _, _ in EACCES }) {
                    XCTAssertThrowsError(try write(final))
                }
                XCTAssertEqual(try names(), old == nil ? [] : [final.lastPathComponent])
                if let old { XCTAssertEqual(try String(contentsOf: final, encoding: .utf8), old) }
            }
        }
    }

    /// The list of `Latest` is written through the open folder.
    func testAListThatCannotBeInstalledLeavesNoStagedFile() throws {
        let taken = root.appendingPathComponent("list.json", isDirectory: true)
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
        let folder = open(root.path, O_RDONLY | O_DIRECTORY)
        defer { close(folder) }
        XCTAssertThrowsError(
            try AtomicInstall.write(Data("new".utf8), name: "list.json", inFolder: folder))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
            ["list.json", "victim.txt"])
    }

    /// A rollback that fails on a volume with no swap leaves the old file under a name the
    /// staging sweep never removes.
    func testARecoveredAsideFileSurvivesTheStagingSweep() throws {
        let final = root.appendingPathComponent("state.json")
        let aside = AtomicInstall.stagedURL(for: final)
        try Data("old".utf8).write(to: aside)
        let kept = AtomicInstall.recover(aside, of: final, because: "a test",
            now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(kept.lastPathComponent, "state.json.recovered-1800000000")
        AtomicInstall.removeStaleStaging(
            in: root, now: Date().addingTimeInterval(10 * 86_400), scope: .workspace)
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "old")
    }

    /// Two Macs on a share can recover the same name within one second.
    func testASecondRecoveryInTheSameSecondKeepsTheFirst() throws {
        let final = root.appendingPathComponent("state.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var kept: [URL] = []
        for text in ["first", "second"] {
            let aside = AtomicInstall.stagedURL(for: final)
            try Data(text.utf8).write(to: aside)
            kept.append(AtomicInstall.recover(aside, of: final, because: "a test", now: now))
        }
        XCTAssertEqual(
            try kept.map { try String(contentsOf: $0, encoding: .utf8) }, ["first", "second"])
    }

    /// Ten recoveries of one name in a window no longer use up the names: the next one is still
    /// kept under `.recovered-`, not left under the staging name the sweep removes.
    func testARecoveryAfterTenInTheSameWindowIsStillKeptUnderARecoveredName() throws {
        let final = root.appendingPathComponent("state.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<11 {
            let aside = AtomicInstall.stagedURL(for: final)
            try Data("old".utf8).write(to: aside)
            let kept = AtomicInstall.recover(aside, of: final, because: "a test", now: now)
            XCTAssertTrue(kept.lastPathComponent.contains(".recovered-"), kept.lastPathComponent)
        }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY)
        defer { close(fd) }
        for _ in 0..<11 {
            let aside = ".state.json.tmp-\(UUID().uuidString)"
            try Data("old".utf8).write(to: root.appendingPathComponent(aside))
            let kept = AtomicInstall.recover(
                aside, of: "folder.json", inFolder: fd, because: "a test", now: now)
            XCTAssertTrue(kept.contains(".recovered-"), kept)
        }
    }

    /// A name that is taken moves the search on; any other error ends it at once, and a search
    /// that finds every name taken stops after exactly `recoveryNames`.
    func testTheRecoverySearchStopsAtTheFirstErrorThatIsNotATakenName() {
        var calls = 0
        XCTAssertThrowsError(try AtomicInstall.firstFreeRecoveryStamp(from: 5) { _ in
            calls += 1
            throw POSIXError(.EACCES)
        }) { XCTAssertEqual(($0 as? POSIXError)?.code, .EACCES) }
        XCTAssertEqual(calls, 1, "a folder that cannot be written is tried once")

        calls = 0
        XCTAssertEqual(try AtomicInstall.firstFreeRecoveryStamp(from: 5) { stamp in
            calls += 1
            if stamp < 8 { throw POSIXError(.EEXIST) }
        }, 8)
        XCTAssertEqual(calls, 4)

        calls = 0
        XCTAssertThrowsError(try AtomicInstall.firstFreeRecoveryStamp(from: 5) { _ in
            calls += 1
            throw POSIXError(.EEXIST)
        }) { XCTAssertEqual(($0 as? POSIXError)?.code, .EEXIST) }
        XCTAssertEqual(calls, 1_000)
        XCTAssertEqual(AtomicInstall.recoveryNames, 1_000)
    }

    /// A rewrite stages its bytes under the file's OLD mtime and swaps; the name then holds the
    /// original, also old by mtime. The swap changes the ctime, so a peer's sweep leaves both.
    func testTheStagingSweepJudgesAgeByCtimeNotMtime() throws {
        let staged = root.appendingPathComponent(".a.log.tmp-\(UUID().uuidString)")
        try Data("x".utf8).write(to: staged)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-30 * 86_400)], ofItemAtPath: staged.path)

        AtomicInstall.removeStaleStaging(in: root, now: Date(), scope: .workspace)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path), "old mtime, new ctime")

        AtomicInstall.removeStaleStaging(
            in: root, now: Date().addingTimeInterval(AtomicInstall.staleStagingAge + 60),
            scope: .workspace)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path), "a day past its ctime")
    }

    /// `removeStaleStaging` relies on this: after a RENAME_SWAP the name holds the original's
    /// inode with a fresh ctime and its old mtime.
    func testARenameSwapUpdatesTheCtimeOfTheFileLeftAtTheStagingName() throws {
        let a = root.appendingPathComponent("a.log")
        let b = root.appendingPathComponent("b.log")
        try Data("a".utf8).write(to: a)
        let old = Date().addingTimeInterval(-3 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: a.path)
        try Data("b".utf8).write(to: b)
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else {
            throw XCTSkip("RENAME_SWAP unsupported here: errno \(errno)")
        }
        var info = stat()
        XCTAssertEqual(lstat(b.path, &info), 0)
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "a")
        let now = Date().timeIntervalSince1970
        XCTAssertGreaterThan(Double(info.st_ctimespec.tv_sec), now - 60, "ctime is fresh")
        XCTAssertLessThan(Double(info.st_mtimespec.tv_sec), now - 86_400, "mtime stays old")
    }

    func testAFailedWriteLeavesNoStagingFile() throws {
        let dest = root.appendingPathComponent("locked.json")
        try Data("old".utf8).write(to: dest)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: dest.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: dest.path) }

        XCTAssertThrowsError(try AtomicInstall.write(Data("new".utf8), to: dest))

        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "old")
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.contains(".tmp-") }
        XCTAssertEqual(left, [])
    }

    func testAFirstWriteGetsTheProcessDefaultMode() throws {
        let dest = root.appendingPathComponent("fresh.json")
        let mask = umask(0)
        umask(mask)
        try AtomicInstall.write(Data("new".utf8), to: dest)
        XCTAssertEqual(try mode(of: dest), Int16(0o666 & ~mask))
    }

    func testKeepingAModeDropsSetuidAndStickyBits() throws {
        let dest = root.appendingPathComponent("suid.json")
        try Data("old".utf8).write(to: dest)
        chmod(dest.path, 0o4755)
        try AtomicInstall.write(Data("new".utf8), to: dest)
        XCTAssertEqual(try mode(of: dest), 0o755)
    }

    func testTheSweepRunsOncePerFolderPerProcess() throws {
        let fm = FileManager.default
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func plantOld() throws -> URL {
            let url = root.appendingPathComponent(".x.json.tmp-\(UUID().uuidString)")
            try Data("x".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-172_800)],
                                 ofItemAtPath: url.path)
            return url
        }
        let first = try plantOld()
        try AtomicInstall.write(Data("a".utf8), to: root.appendingPathComponent("a.json"), now: now)
        XCTAssertFalse(fm.fileExists(atPath: first.path))

        let second = try plantOld()
        try AtomicInstall.write(Data("b".utf8), to: root.appendingPathComponent("a.json"), now: now)
        XCTAssertTrue(fm.fileExists(atPath: second.path), "the folder was swept once already")
    }
}


/// A test cannot backdate a ctime: run `body` with a staging entry's age read from its mtime,
/// which `setAttributes(.modificationDate)` does set.
func underMtimeStagingClock<T>(_ body: () throws -> T) rethrows -> T {
    try AtomicInstall.$stagingAgeStamp.withValue(
        { Date(timeIntervalSince1970: TimeInterval($0.st_mtimespec.tv_sec)) }, operation: body)
}
