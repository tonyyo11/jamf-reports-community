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
    private var agents: URL { base.appendingPathComponent("LaunchAgents", isDirectory: true) }
    /// The executable every Swift-era plist these tests write names.
    private static let executable = "/Applications/JamfReports.app/Contents/MacOS/JamfReports"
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

    /// Keys `claimDay` handed out; a test empties it to start a new day.
    private let claimed = OSAllocatedUnfairLock(initialState: Set<String>())
    /// Every URL `isShared` was asked about.
    private let sharedAsked = OSAllocatedUnfairLock(initialState: [URL]())

    private func deps(
        shared: Bool = false, roots: [URL]? = nil,
        interleave: @escaping @Sendable (LegacyResidueCleanup.Race, URL) -> Void = { _, _ in }
    ) -> LegacyResidueCleanup.Dependencies {
        let lines = lines
        let claimed = claimed
        let sharedAsked = sharedAsked
        return LegacyResidueCleanup.Dependencies(
            roots: { [root] in roots ?? [root] }, archiveDir: archive,
            isShared: { url in sharedAsked.withLock { $0.append(url) }; return shared },
            log: { line in lines.withLock { $0.append(line) } },
            logOncePerDay: { key, line in lines.withLock { $0.append("\(key): \(line)") } },
            claimDay: { key in claimed.withLock { $0.insert(key).inserted } },
            agentsDir: agents, ownExecutable: URL(fileURLWithPath: Self.executable),
            bootout: { _ in 0 }, loadedState: { _ in 113 },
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

    /// A shared root is swept at most once a local day: a peer can keep 500 plists of 1 MB there.
    func testASharedRootIsSweptAtMostOnceADay() throws {
        let url = try plist("a", notify: true)
        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))
        try plist("a", notify: true)  // a peer puts the webhook back

        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("secret-token"))

        claimed.withLock { $0.removeAll() }  // the next day
        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("secret-token"))
    }

    /// Storage is judged on the folder itself: it can sit on a share mounted inside the root.
    func testSharedStorageIsJudgedOnTheFolder() throws {
        try plist("a")
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertEqual(
            sharedAsked.withLock { $0 }.map { $0.resolvingSymlinksInPath().path },
            [oldFolder.resolvingSymlinksInPath().path])
    }

    /// The folder swapped for a link after it was opened: nothing behind the link is read,
    /// rewritten, copied or removed.
    func testAFolderSwappedForALinkAfterListingIsNotFollowed() throws {
        try plist("a")
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let planted = try plist("a", notify: true, in: outside)
        let plantedBytes = try Data(contentsOf: planted)
        let folder = oldFolder
        let aside = base.appendingPathComponent("aside", isDirectory: true)
        let sweep = deps(interleave: { race, _ in
            guard race == .beforeRead else { return }
            try? FileManager.default.moveItem(at: folder, to: aside)
            try? FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside)
        })

        LegacyResidueCleanup.sweepPerMac(deps: sweep)

        XCTAssertEqual(try Data(contentsOf: planted), plantedBytes)
        XCTAssertFalse(exists(archive.appendingPathComponent("a.plist")))
    }

    /// Swaps the old folder for `replacement` (a link when `link`) at the first read.
    private func swapping(
        to replacement: URL, link: Bool, aside: URL
    ) -> LegacyResidueCleanup.Dependencies {
        let folder = oldFolder
        let done = OSAllocatedUnfairLock(initialState: false)
        return deps(interleave: { race, _ in
            guard race == .beforeRead, done.withLock({ let was = $0; $0 = true; return !was })
            else { return }
            try? FileManager.default.moveItem(at: folder, to: aside)
            if link {
                try? FileManager.default.createSymbolicLink(
                    at: folder, withDestinationURL: replacement)
            } else {
                try? FileManager.default.moveItem(at: replacement, to: folder)
            }
        })
    }

    /// A link put in after the listing to a plist that needs no redaction: it is not copied.
    func testAPlainPlistBehindASwappedLinkIsNotCopied() throws {
        try plist("a")
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let planted = try plist("a", in: outside)
        let bytes = try Data(contentsOf: planted)
        let aside = base.appendingPathComponent("aside", isDirectory: true)

        LegacyResidueCleanup.sweepPerMac(deps: swapping(to: outside, link: true, aside: aside))

        XCTAssertEqual(try Data(contentsOf: planted), bytes)
        XCTAssertFalse(exists(archive.appendingPathComponent("a.plist")))
    }

    /// Another real folder put at the name after the listing: the held folder's files are not
    /// overwritten with its contents, nor removed on the strength of its copies.
    func testAFolderSwappedForAnotherFolderLosesNothing() throws {
        let originalA = try Data(contentsOf: try plist("a"))
        let originalB = try Data(contentsOf: try plist("b"))
        let other = base.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try plist("a", notify: true, in: other)
        try Data("different".utf8).write(to: other.appendingPathComponent("b.plist"))
        let aside = base.appendingPathComponent("aside", isDirectory: true)

        LegacyResidueCleanup.sweepPerMac(deps: swapping(to: other, link: false, aside: aside))

        XCTAssertEqual(try Data(contentsOf: aside.appendingPathComponent("a.plist")), originalA)
        XCTAssertEqual(try Data(contentsOf: aside.appendingPathComponent("b.plist")), originalB)
    }

    /// An empty folder put at the name after the listing is not removed.
    func testAnEmptyFolderSwappedInIsNotRemoved() throws {
        try plist("a")
        let other = base.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let aside = base.appendingPathComponent("aside", isDirectory: true)

        LegacyResidueCleanup.sweepPerMac(deps: swapping(to: other, link: false, aside: aside))

        XCTAssertTrue(exists(oldFolder))
    }

    /// A rewrite's staging file a crash left behind more than a day ago is removed, so the
    /// emptied folder can go; a fresh one may be a running sweep's and stays.
    func testStaleStagingIsRemovedAndFreshStagingStays() throws {
        try plist("a")
        let stale = oldFolder.appendingPathComponent(".a.plist.tmp-\(UUID().uuidString)")
        try Data("x".utf8).write(to: stale)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: stale.path)

        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(oldFolder), "the stale staging file went and so did the folder")

        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        let fresh = oldFolder.appendingPathComponent(".b.plist.tmp-\(UUID().uuidString)")
        try Data("x".utf8).write(to: fresh)
        let other = oldFolder.appendingPathComponent(".notes.tmp-old")
        try Data("x".utf8).write(to: other)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: other.path)

        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(fresh))
        XCTAssertTrue(exists(other), "only the staging name, with a UUID, is removed")
    }

    /// On a shared folder a staging file may be a peer's: it stays.
    func testStagingOnASharedFolderStays() throws {
        let stale = oldFolder.appendingPathComponent(".a.plist.tmp-\(UUID().uuidString)")
        try Data("x".utf8).write(to: stale)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: stale.path)
        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))
        XCTAssertTrue(exists(stale))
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
        XCTAssertEqual(sharedAsked.withLock { $0 }, [], "refused before it is even opened")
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

/// R5: after the tick ran a schedule to the end, its pre-2.8 plist is retired
/// (`retireAfterSuccess`; case matrix R1, R6-R8, R10, R11). launchctl is injected.
final class LegacyPlistRetireTests: XCTestCase {
    private var base: URL!
    private var agents: URL { base.appendingPathComponent("LaunchAgents", isDirectory: true) }
    private var archive: URL { base.appendingPathComponent("support/archived-launchagents") }
    private let label = "\(LaunchAgentWriter.labelPrefix).alpha.daily-report"
    private let exe = "/Applications/JamfReports.app/Contents/MacOS/JamfReports"
    private let webhook = "https://example.webhook.office.com/secret-token-xyz"
    private let lines = OSAllocatedUnfairLock(initialState: [String]())
    private let calls = OSAllocatedUnfairLock(initialState: [String]())

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("retire-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        chmod(agents.path, 0o700)
        try? FileManager.default.removeItem(at: base)
    }

    private func deps(
        own: String? = nil, bootout: Int32? = 0, print: Int32? = 113
    ) -> LegacyResidueCleanup.Dependencies {
        let lines = lines, calls = calls
        return LegacyResidueCleanup.Dependencies(
            roots: { [] }, archiveDir: archive, isShared: { _ in false },
            log: { line in lines.withLock { $0.append(line) } },
            logOncePerDay: { key, line in lines.withLock { $0.append("\(key): \(line)") } },
            claimDay: { _ in true },
            agentsDir: agents, ownExecutable: URL(fileURLWithPath: own ?? exe),
            bootout: { label in calls.withLock { $0.append("bootout \(label)") }; return bootout },
            loadedState: { label in calls.withLock { $0.append("print \(label)") }; return print })
    }

    @discardableResult
    private func plist(
        _ label: String? = nil, program: String? = nil, notify: Bool = false
    ) throws -> URL {
        let label = label ?? self.label
        var args = [program ?? exe, "--scheduled-run", "--profile", "alpha"]
        if notify { args += ["--notify", webhook] }
        let url = agents.appendingPathComponent("\(label).plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "ProgramArguments": args], format: .xml, options: 0)
            .write(to: url)
        return url
    }

    private var logged: [String] { lines.withLock { $0 } }
    private var first: String { logged.first ?? "" }
    private var launchctl: [String] { calls.withLock { $0 } }

    private func archived() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: archive.path)) ?? []
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    func testThisAppsPlistIsArchivedRemovedAndLoggedOnce() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true, deps: deps())
        XCTAssertFalse(exists(url))
        XCTAssertEqual(archived().count, 1)
        let attrs = try FileManager.default.attributesOfItem(
            atPath: archive.appendingPathComponent((archived().first ?? "")).path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.contains(label), first)
        XCTAssertFalse(first.contains("--notify"), first)
    }

    func testANotifyLabelIsNamedButNeverItsWebhook() throws {
        try plist(notify: true)
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true, deps: deps())
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.contains("--notify"), first)
        XCTAssertFalse(logged.joined().contains("secret-token-xyz"))
    }

    func testAReservedManagedLabelIsRetired() throws {
        let managed = try XCTUnwrap(ManagedAutomation.reservedLabels.sorted().first)
        let url = try plist(managed)
        LegacyResidueCleanup.retireAfterSuccess(label: managed, enabled: true, deps: deps())
        XCTAssertFalse(exists(url))
    }

    func testAPlistThatRunsAnotherProgramIsNeverRetired() throws {
        for program in ["/usr/bin/python3", "/Users/Shared/Old/JamfReports.app/Contents/MacOS/JamfReports"] {
            let url = try plist(program: program)
            LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true, deps: deps())
            XCTAssertTrue(exists(url), program)
        }
        XCTAssertEqual(archived(), [])
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged, [], "the Doctor row names it; the log stays quiet")
    }

    func testTheExecutableIsComparedWithLinksResolved() throws {
        let real = base.appendingPathComponent("JamfReports.app/Contents/MacOS/JamfReports")
        try FileManager.default.createDirectory(
            at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: real)
        let link = base.appendingPathComponent("jamf-reports")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let url = try plist(program: link.path)
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true, deps: deps(own: real.path))
        XCTAssertFalse(exists(url))
    }

    func testADisabledScheduleOrTheTickersLabelIsNeverRetired() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: false, deps: deps())
        XCTAssertTrue(exists(url))
        let tick = try plist(AutomationHealth.tickerLabel)
        LegacyResidueCleanup.retireAfterSuccess(
            label: AutomationHealth.tickerLabel, enabled: true, deps: deps())
        XCTAssertTrue(exists(tick))
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged, [])
    }

    func testNoPlistIsNothingToDoAndNothingLogged() {
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true, deps: deps())
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged, [])
        XCTAssertEqual(archived(), [])
    }

    func testABootoutThatTimedOutKeepsThePlistAndLogsOnceADay() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true, deps: deps(bootout: nil))
        XCTAssertTrue(exists(url))
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r5-kept-\(label): "), first)
        XCTAssertTrue(first.contains("timed out"), first)
    }

    /// A run that refused or did not finish a profile keeps the plist and says why, once a day.
    func testAKeptPlistIsLoggedWithTheRunsReason() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true, keptBecause: "profile beta did not finish", deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertEqual(archived(), [])
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r5-kept-\(label): "), first)
        XCTAssertTrue(first.contains("profile beta did not finish"), first)
    }

    func testAKeptReasonIsNotLoggedForAPlistTheRetireWouldLeaveAnyway() throws {
        try plist(program: "/usr/bin/python3")
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true, keptBecause: "the run was refused", deps: deps())
        XCTAssertEqual(logged, [])
    }

    func testAPlistLaidDownAgainIsRetiredAgainAtTheNextSuccess() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true, deps: deps())
        XCTAssertFalse(exists(url))
        try plist()
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true, deps: deps())
        XCTAssertFalse(exists(url))
        XCTAssertEqual(logged.count, 2)
    }

    func testARemovalThatFailsAfterBootoutKeepsThePlistAndLogsOnceADay() throws {
        let url = try plist()
        chmod(agents.path, 0o500)
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true, deps: deps())
        chmod(agents.path, 0o700)
        XCTAssertTrue(exists(url))
        XCTAssertEqual(launchctl, ["bootout \(label)"])
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r5-kept-\(label): "), first)
    }
}
