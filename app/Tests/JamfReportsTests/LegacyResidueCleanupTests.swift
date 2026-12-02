import Foundation
import os
import XCTest
@testable import JamfReports

/// R10: plists earlier builds archived into `<root>/_archived-launchagents` (`LegacyResidueCleanup`).
final class LegacyResidueCleanupTests: XCTestCase {
    private var base: URL!
    private var root: URL { base.appendingPathComponent("Jamf-Reports", isDirectory: true) }
    private var oldFolder: URL { root.appendingPathComponent("_archived-launchagents") }
    private var archive: URL { base.appendingPathComponent("support/archived-launchagents") }
    private let lines = OSAllocatedUnfairLock(initialState: [String]())
    private var logged: [String] { lines.withLock { $0 } }
    private let webhook = "https://example.webhook.office.com/secret-token-xyz"

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("legacy-cleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func deps(
        shared: Bool = false, roots: [URL]? = nil,
        interleave: @escaping @Sendable (LegacyResidueCleanup.Race, URL) -> Void = { _, _ in }
    ) -> LegacyResidueCleanup.Dependencies {
        let lines = lines
        return LegacyResidueCleanup.Dependencies(
            roots: { [root] in roots ?? [root] }, archiveDir: archive,
            isShared: { _ in shared },
            log: { line in lines.withLock { $0.append(line) } },
            logOncePerDay: { key, line in lines.withLock { $0.append("\(key): \(line)") } },
            interleave: interleave)
    }

    @discardableResult
    private func plist(_ name: String, notify: Bool = false, in folder: URL? = nil) throws -> URL {
        var args = ["/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run"]
        if notify { args += ["--notify", webhook] }
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Label": name, "ProgramArguments": args], format: .xml, options: 0)
        let url = (folder ?? oldFolder).appendingPathComponent("\(name).plist")
        try data.write(to: url)
        chmod(url.path, 0o644)
        return url
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1) & 0o7777
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    // MARK: - Shared root

    func testASharedRootIsRedactedInPlaceAndNothingMoves() throws {
        let url = try plist("a", notify: true)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)

        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))

        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("secret-token"))
        XCTAssertTrue(text.contains("&lt;redacted-on-archive&gt;"), text)
        XCTAssertEqual(try mode(url), 0o600)
        let mtime = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
        XCTAssertEqual(mtime as? Date, old)
        XCTAssertFalse(exists(archive))
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(logged[0].contains("redacted 1"), logged[0])
        XCTAssertFalse(logged[0].contains(root.path))

        let bytes = try Data(contentsOf: url)
        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))
        XCTAssertEqual(try Data(contentsOf: url), bytes, "a second sweep changes no byte")
        XCTAssertEqual(logged.count, 1, "and logs nothing")
    }

    /// An empty folder on a shared root is a peer's to remove.
    func testAnEmptyFolderOnASharedRootStays() throws {
        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))
        XCTAssertTrue(exists(oldFolder))
    }

    // MARK: - Local root

    /// One sweep looks at `maxEntries` plists at most; the rest wait for the next wake.
    func testASweepIsBoundedInEntries() throws {
        for i in 0...LegacyResidueCleanup.maxEntries { try plist(String(format: "p%04d", i)) }

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: archive.path).count,
            LegacyResidueCleanup.maxEntries)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: oldFolder.path).count, 1)
    }

    func testALocalRootMovesEachPlistAndRemovesTheEmptyFolder() throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: try plist("a", notify: true).path)
        try plist("b")

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertFalse(exists(oldFolder), "the emptied folder is removed")
        let moved = archive.appendingPathComponent("a.plist")
        XCTAssertFalse(try String(contentsOf: moved, encoding: .utf8).contains("secret-token"))
        XCTAssertEqual(try mode(moved), 0o600)
        XCTAssertEqual(try mode(archive.appendingPathComponent("b.plist")), 0o600)
        let movedDate = try FileManager.default.attributesOfItem(atPath: moved.path)[.modificationDate]
        XCTAssertEqual(movedDate as? Date, old, "the copy keeps the archived date")
        XCTAssertEqual(try mode(archive), 0o700)
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(logged[0].contains("moved 2"), logged[0])
    }

    func testASourceWhoseBytesAreAlreadyThereIsRemoved() throws {
        let url = try plist("a")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: archive.appendingPathComponent("a.plist"))

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertFalse(exists(url))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: archive.path), ["a.plist"])
        XCTAssertTrue(logged[0].contains("already there 1"), logged[0])
    }

    func testADifferingFileOfTheSameNameGetsASuffixAndIsNotReplaced() throws {
        let url = try plist("a")
        let source = try Data(contentsOf: url)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let other = Data("other".utf8)
        try other.write(to: archive.appendingPathComponent("a.plist"))

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertFalse(exists(url))
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent("a.plist")), other)
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent("a-2.plist")), source)
    }

    /// The archive folder replaced by a link: nothing is written through it or removed.
    func testALinkedArchiveFolderInApplicationSupportIsRefused() throws {
        let url = try plist("a")
        let elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: archive, withDestinationURL: elsewhere)

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertTrue(exists(url))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    }

    /// A test process never sweeps the real `~/Jamf-Reports`.
    func testTheLiveRootsAreEmptyInATestProcess() {
        XCTAssertEqual(LegacyResidueCleanup.Dependencies.live.roots(), [])
    }

    // MARK: - Races with a sweep in another process

    /// A file that appears at the name just before the write is not replaced.
    func testAFileWrittenInBetweenIsNotReplaced() throws {
        let url = try plist("a")
        let source = try Data(contentsOf: url)
        let other = Data("other".utf8)
        let sweep = deps(interleave: { race, dest in
            if race == .beforeWrite, dest.lastPathComponent == "a.plist" {
                try? other.write(to: dest)
            }
        })

        LegacyResidueCleanup.sweepPerMac(deps: sweep)

        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent("a.plist")), other)
        XCTAssertEqual(try Data(contentsOf: archive.appendingPathComponent("a-2.plist")), source)
    }

    /// The copy changed before the source went: the source stays.
    func testASourceIsKeptWhenItsCopyNoLongerMatches() throws {
        let url = try plist("a")
        let sweep = deps(interleave: { race, dest in
            if race == .beforeRemove { try? Data("changed".utf8).write(to: dest) }
        })

        LegacyResidueCleanup.sweepPerMac(deps: sweep)

        XCTAssertTrue(exists(url))
        XCTAssertTrue(logged.contains { $0.contains("left 1") }, "\(logged)")
    }

    /// The source changed after it was read: it stays, to be compared again next time.
    func testASourceThatChangedAfterItWasReadIsKept() throws {
        let url = try plist("a")
        let sweep = deps(interleave: { [url] race, _ in
            if race == .beforeRemove { try? Data("changed".utf8).write(to: url) }
        })

        LegacyResidueCleanup.sweepPerMac(deps: sweep)

        XCTAssertEqual(try Data(contentsOf: url), Data("changed".utf8))
    }

    func testAFolderWithOtherFilesIsKeptAndTheyAreNotTouched() throws {
        try plist("a")
        let note = oldFolder.appendingPathComponent("readme.txt")
        try Data("n".utf8).write(to: note)

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertTrue(exists(oldFolder))
        XCTAssertEqual(try Data(contentsOf: note), Data("n".utf8))
        XCTAssertTrue(exists(archive.appendingPathComponent("a.plist")))
    }

    /// A link or a second hard link in the folder is never read, moved or removed.
    func testLinksAreLeftWhereTheyAre() throws {
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        let target = try plist("t", notify: true, in: {
            try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            return outside
        }())
        let targetBytes = try Data(contentsOf: target)
        let link = oldFolder.appendingPathComponent("link.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let hard = oldFolder.appendingPathComponent("hard.plist")
        XCTAssertEqual(Darwin.link(target.path, hard.path), 0)

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertTrue(exists(link))
        XCTAssertTrue(exists(hard))
        XCTAssertEqual(try Data(contentsOf: target), targetBytes)
        XCTAssertFalse(exists(archive.appendingPathComponent("link.plist")))
        XCTAssertFalse(exists(archive.appendingPathComponent("hard.plist")))
        XCTAssertTrue(logged.contains { $0.hasPrefix("r10-left: ") }, "\(logged)")
    }

    /// The folder itself a link: nothing under its target is touched.
    func testALinkedArchiveFolderIsRefused() throws {
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let url = try plist("a", notify: true, in: outside)
        let bytes = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: oldFolder)
        try FileManager.default.createSymbolicLink(at: oldFolder, withDestinationURL: outside)

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertFalse(exists(archive))
    }

    /// The current root and the default root are the same folder on most Macs: done once.
    func testTheSameRootListedTwiceIsSweptOnce() throws {
        try plist("a")
        LegacyResidueCleanup.sweepPerMac(deps: deps(roots: [root, root]))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: archive.path), ["a.plist"])
        XCTAssertEqual(logged.count, 1)
    }

    /// Both roots, when they differ, are swept.
    func testTheDefaultRootIsSweptBesideTheCurrentOne() throws {
        let other = base.appendingPathComponent("Old-Root", isDirectory: true)
        let otherFolder = other.appendingPathComponent("_archived-launchagents")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        try plist("a")
        try plist("b", in: otherFolder)

        LegacyResidueCleanup.sweepPerMac(deps: deps(roots: [root, other]))

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: archive.path).sorted(),
            ["a.plist", "b.plist"])
    }

    /// A file that cannot be read stays, and is logged at most once a day.
    func testAnUnreadableFileStaysAndIsLoggedOncePerDay() throws {
        let url = try plist("a")
        chmod(url.path, 0o000)
        addTeardownBlock { chmod(url.path, 0o600) }

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertTrue(exists(url))
        XCTAssertTrue(exists(oldFolder))
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(logged[0].hasPrefix("r10-left: "), logged[0])
    }

    func testNothingToDoLogsNothing() throws {
        try FileManager.default.removeItem(at: oldFolder)
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertEqual(logged, [])
    }
}
