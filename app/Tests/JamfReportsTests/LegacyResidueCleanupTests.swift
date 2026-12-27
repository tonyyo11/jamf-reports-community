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
            interleave: interleave, logsDir: base.appendingPathComponent("Logs"),
            trash: { _ in XCTFail("nothing is trashed") })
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

    /// A hand-built plist that keeps the webhook in the `=` form, a shell string or the
    /// environment is redacted and counted like the two-element form.
    func testEveryFormOfTheWebhookCountsAsRedactedOnASharedRoot() throws {
        let relay = "https://example.org/hook/secret-token"
        let forms: [[String: Any]] = [
            ["ProgramArguments": ["/bin/app", "--notify=\(webhook)"]],
            ["ProgramArguments": ["/bin/zsh", "-c", "/bin/app --notify \(webhook)"]],
            ["ProgramArguments": ["/bin/app"], "EnvironmentVariables": ["NOTIFY": webhook]],
            ["ProgramArguments": ["/bin/zsh", "-c", "/bin/app --notify \(relay)"]],
            ["ProgramArguments": ["/bin/app"], "EnvironmentVariables": ["NOTIFY": relay]],
        ]
        var urls: [URL] = []
        for (n, form) in forms.enumerated() {
            let url = oldFolder.appendingPathComponent("form\(n).plist")
            try PropertyListSerialization.data(
                fromPropertyList: (["Label": "form\(n)"] as [String: Any]).merging(form) { $1 },
                format: .xml,
                options: 0).write(to: url)
            urls.append(url)
        }

        LegacyResidueCleanup.sweepPerMac(deps: deps(shared: true))

        for url in urls {
            XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("secret-token"))
        }
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(logged[0].contains("redacted 5"), logged[0])
    }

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

        underMtimeStagingClock { LegacyResidueCleanup.sweepPerMac(deps: deps()) }
        XCTAssertFalse(exists(oldFolder), "the stale staging file went and so did the folder")

        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        let fresh = oldFolder.appendingPathComponent(".b.plist.tmp-\(UUID().uuidString)")
        try Data("x".utf8).write(to: fresh)
        let other = oldFolder.appendingPathComponent(".notes.tmp-old")
        try Data("x".utf8).write(to: other)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: other.path)

        underMtimeStagingClock { LegacyResidueCleanup.sweepPerMac(deps: deps()) }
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

    /// A root and a link to it are one folder: a file left in it counts once.
    func testARootAndALinkToItCountLeftFilesOnce() throws {
        let target = try plist("target")
        let link = oldFolder.appendingPathComponent("link.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let alias = base.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)

        LegacyResidueCleanup.sweepPerMac(deps: deps(roots: [root, alias]))

        XCTAssertTrue(logged.contains { $0.contains("left 1") }, "\(logged)")
        XCTAssertFalse(logged.contains { $0.contains("left 2") }, "\(logged)")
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
            loadedState: { label in calls.withLock { $0.append("print \(label)") }; return print },
            logsDir: base.appendingPathComponent("Logs"),
            trash: { _ in XCTFail("nothing is trashed") })
    }

    @discardableResult
    private func plist(
        _ label: String? = nil, program: String? = nil, notify: Bool = false,
        timing: [String: Any] = [:]
    ) throws -> URL {
        let label = label ?? self.label
        var args = [program ?? exe, "--scheduled-run", "--profile", "alpha"]
        if notify { args += ["--notify", webhook] }
        let url = agents.appendingPathComponent("\(label).plist")
        let body = timing.merging(["Label": label, "ProgramArguments": args]) { _, own in own }
        try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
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
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps())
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
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps())
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.contains("--notify"), first)
        XCTAssertFalse(logged.joined().contains("secret-token-xyz"))
    }

    func testAReservedManagedLabelIsRetired() throws {
        let managed = try XCTUnwrap(ManagedAutomation.reservedLabels.sorted().first)
        let url = try plist(managed)
        LegacyResidueCleanup.retireAfterSuccess(label: managed, enabled: true,
            cadence: "Daily 06:00", deps: deps())
        XCTAssertFalse(exists(url))
    }

    func testAPlistThatRunsAnotherProgramIsNeverRetired() throws {
        for program in ["/usr/bin/python3", "/Users/Shared/Old/JamfReports.app/Contents/MacOS/JamfReports"] {
            let url = try plist(program: program)
            LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps())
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
            label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps(own: real.path))
        XCTAssertFalse(exists(url))
    }

    /// A file from before 3.0 names the old program, which is a link to the running one now.
    func testAProgramNamedThroughTheInBundleLinkIsOurs() throws {
        let real = base.appendingPathComponent("Junco.app/Contents/MacOS/Junco")
        try FileManager.default.createDirectory(
            at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: real)
        let former = real.deletingLastPathComponent().appendingPathComponent("JamfReports")
        try FileManager.default.createSymbolicLink(
            atPath: former.path, withDestinationPath: "Junco")
        let url = try plist(program: former.path)
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps(own: real.path))
        XCTAssertFalse(exists(url))
    }

    /// The tick must run what the file runs, or retiring the file changes when the schedule
    /// fires: a time the app cannot read, an hourly or a Month-keyed file imported as a daily
    /// or monthly time, or one edited since.
    func testAPlistTheScheduleDoesNotReproduceIsKept() throws {
        let at = { (day: Int) in ["Weekday": day, "Hour": 8, "Minute": 0] }
        let cases: [(String, [String: Any])] = [
            ("2× weekly · Mon 08:00", ["StartCalendarInterval": [at(1), at(4)]]),
            ("Daily 00:30", ["StartCalendarInterval": ["Minute": 30]]),
            ("Day 1 06:00",
             ["StartCalendarInterval": ["Month": 3, "Day": 1, "Hour": 6, "Minute": 0]]),
            ("Daily 07:00", ["StartCalendarInterval": ["Hour": 6, "Minute": 0]]),
            ("Daily 06:00", ["StartInterval": 3600]),
            ("Daily 06:00", ["WatchPaths": ["/tmp"]]),
            ("Daily 06:00", ["QueueDirectories": ["/tmp"]]),
            ("Daily 06:00", ["KeepAlive": true]),
            ("Mon 08:00", ["StartCalendarInterval": [at(1), at(4)]]),
            ("Weekdays 08:00", ["StartCalendarInterval": at(1)]),
            ("Manual", ["RunAtLoad": true]),
            ("Daily 06:00", ["StartOnMount": true]),
            ("Daily 06:00", ["LaunchEvents": ["com.apple.iokit.matching": [:]]]),
            ("Daily 06:00", ["Sockets": ["Listeners": [:]]]),
            ("Daily 06:00", ["MachServices": ["com.example.on-demand": true]]),
        ]
        for (cadence, timing) in cases {
            let url = try plist(timing: timing)
            lines.withLock { $0 = [] }
            LegacyResidueCleanup.retireAfterSuccess(
                label: label, enabled: true, cadence: cadence, deps: deps())
            XCTAssertTrue(exists(url), cadence)
            XCTAssertTrue(first.contains("does not run at the times"), "\(cadence): \(first)")
        }
        XCTAssertEqual(archived(), [])
        XCTAssertEqual(launchctl, [])
    }

    /// Another program's file is Config Doctor's to name, whatever its times; a managed one is
    /// the policy's to replace.
    func testTheTimesAreJudgedOnlyForThisAppsHandBuiltFile() throws {
        let hourly: [String: Any] = ["StartCalendarInterval": ["Minute": 30]]
        let foreign = try plist(program: "/usr/bin/python3", timing: hourly)
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true, cadence: "Daily 06:00", deps: deps())
        XCTAssertTrue(exists(foreign))
        XCTAssertEqual(logged, [])

        let managed = try XCTUnwrap(ManagedAutomation.reservedLabels.sorted().first)
        let url = try plist(managed, timing: hourly)
        LegacyResidueCleanup.retireAfterSuccess(
            label: managed, enabled: true, cadence: "Daily 06:00", deps: deps())
        XCTAssertFalse(exists(url))
    }

    /// The tick hands the retire the schedule's own time, not its cadence kind.
    func testTheTickPassesTheSchedulesTime() throws {
        let tick = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/App/Tick.swift")
        XCTAssertTrue(try String(contentsOf: tick, encoding: .utf8)
            .contains("cadence: schedule.schedule,"))
    }

    func testAPlistTimedAsTheScheduleIsRetired() throws {
        let weekdays = (1...5).map { ["Weekday": $0, "Hour": 6, "Minute": 30] }
        // Releases before 2.8 also ran the file at login, to catch up a missed run as the tick does.
        let url = try plist(timing: ["StartCalendarInterval": weekdays, "RunAtLoad": true])
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true, cadence: "Weekdays 06:30", deps: deps())
        XCTAssertFalse(exists(url))
    }

    func testADisabledScheduleOrTheTickersLabelIsNeverRetired() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: false,
            cadence: "Daily 06:00", deps: deps())
        XCTAssertTrue(exists(url))
        let tick = try plist(AutomationHealth.tickerLabel)
        LegacyResidueCleanup.retireAfterSuccess(
            label: AutomationHealth.tickerLabel, enabled: true,
            cadence: "Daily 06:00", deps: deps())
        XCTAssertTrue(exists(tick))
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged, [])
    }

    func testNoPlistIsNothingToDoAndNothingLogged() {
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps())
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged, [])
        XCTAssertEqual(archived(), [])
    }

    func testABootoutThatTimedOutKeepsThePlistAndLogsOnceADay() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps(bootout: nil))
        XCTAssertTrue(exists(url))
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r5-kept-\(label): "), first)
        XCTAssertTrue(first.contains("timed out"), first)
        XCTAssertTrue(first.contains("the next run that finishes all its work tries again"), first)
    }

    /// A run that refused or did not finish a profile keeps the plist and says why, once a day.
    func testAKeptPlistIsLoggedWithTheRunsReason() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true,
            cadence: "Daily 06:00", keptBecause: "profile beta did not finish", deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertEqual(archived(), [])
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r5-kept-\(label): "), first)
        XCTAssertTrue(first.contains("profile beta did not finish"), first)
        // The tick retires a plist only after a run that succeeded, whole and unstopped.
        XCTAssertTrue(first.contains("the next run that finishes all its work tries again"), first)
    }

    func testAKeptReasonIsNotLoggedForAPlistTheRetireWouldLeaveAnyway() throws {
        try plist(program: "/usr/bin/python3")
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: true,
            cadence: "Daily 06:00", keptBecause: "the run was refused", deps: deps())
        XCTAssertEqual(logged, [])
    }

    func testAPlistLaidDownAgainIsRetiredAgainAtTheNextSuccess() throws {
        let url = try plist()
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps())
        XCTAssertFalse(exists(url))
        try plist()
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps())
        XCTAssertFalse(exists(url))
        XCTAssertEqual(logged.count, 2)
    }

    func testARemovalThatFailsAfterBootoutKeepsThePlistAndLogsOnceADay() throws {
        let url = try plist()
        chmod(agents.path, 0o500)
        LegacyResidueCleanup.retireAfterSuccess(label: label, enabled: true,
            cadence: "Daily 06:00", deps: deps())
        chmod(agents.path, 0o700)
        XCTAssertTrue(exists(url))
        XCTAssertEqual(launchctl, ["bootout \(label)"])
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r5-kept-\(label): "), first)
    }
}

/// R6: launchd's stdout/stderr folders pre-2.8 plists named, `<logsDir>/<label>/`.
final class LegacyLaunchdLogTests: XCTestCase {
    private var base: URL!
    private var logs: URL { base.appendingPathComponent("Logs", isDirectory: true) }
    private var agents: URL { base.appendingPathComponent("LaunchAgents", isDirectory: true) }
    private var trashDir: URL { base.appendingPathComponent("Trash", isDirectory: true) }
    private let label = "\(LaunchAgentWriter.labelPrefix).alpha.daily-report"
    private let lines = OSAllocatedUnfairLock(initialState: [String]())
    private let calls = OSAllocatedUnfairLock(initialState: [String]())
    /// Keys `claimDay` handed out; a test empties it to start a new day.
    private let claimed = OSAllocatedUnfairLock(initialState: Set<String>())

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("r6-\(UUID().uuidString)", isDirectory: true)
        for dir in [logs, agents, trashDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func deps(
        print: Int32? = 113, userPrint: Int32? = 113,
        trash: (@Sendable (URL) throws -> Void)? = nil
    ) -> LegacyResidueCleanup.Dependencies {
        let lines = lines, calls = calls, trashDir = trashDir, claimed = claimed
        return LegacyResidueCleanup.Dependencies(
            roots: { [] }, archiveDir: base.appendingPathComponent("archive"),
            isShared: { _ in false },
            log: { line in lines.withLock { $0.append(line) } },
            logOncePerDay: { key, line in lines.withLock { $0.append("\(key): \(line)") } },
            claimDay: { key in claimed.withLock { $0.insert(key).inserted } },
            agentsDir: agents, ownExecutable: nil,
            bootout: { label in calls.withLock { $0.append("bootout \(label)") }; return 0 },
            loadedState: { label in calls.withLock { $0.append("print \(label)") }; return print },
            logsDir: logs,
            trash: trash ?? { url in
                try FileManager.default.moveItem(
                    at: url, to: trashDir.appendingPathComponent(UUID().uuidString))
            },
            userLoadedState: { label in
                calls.withLock { $0.append("user \(label)") }
                return userPrint
            },
            home: base)
    }

    @discardableResult
    private func folder(_ name: String? = nil) throws -> URL {
        let url = logs.appendingPathComponent(name ?? label, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("run output\n".utf8).write(to: url.appendingPathComponent("stdout.log"))
        try Data().write(to: url.appendingPathComponent("stderr.log"))
        return url
    }

    /// A logs folder with more entries than one sweep reads says so, once a day.
    func testAListingCutShortIsSaid() throws {
        for index in 0...LegacyResidueCleanup.maxEntries {
            try Data().write(to: logs.appendingPathComponent("note-\(index).txt"))
        }
        LegacyResidueCleanup.trashLaunchdLogs(deps: deps())
        XCTAssertEqual(lines.withLock { $0.filter { $0.hasPrefix("r6-cut: ") }.count }, 1)
    }

    @discardableResult
    private func plist(_ name: String, _ dict: [String: Any]) throws -> URL {
        let url = agents.appendingPathComponent("\(name).plist")
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            .write(to: url)
        return url
    }

    private var logged: [String] { lines.withLock { $0 } }
    private var first: String { logged.first ?? "" }
    private var launchctl: [String] { calls.withLock { $0 } }
    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    func testAFolderWithNoPlistAndNoJobIsTrashedAndLoggedOnce() throws {
        let url = try folder()
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trashDir.path).count, 1)
        XCTAssertEqual(launchctl, ["print \(label)", "user \(label)"], "never booted out")
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.contains("1"), first)
        XCTAssertFalse(first.contains(logs.path))
    }

    /// F1
    func testAPlistOfTheLabelKeepsItsFolderWithNoLaunchctlCall() throws {
        let url = try folder()
        try plist(label, ["Label": label])
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged, [])
    }

    /// F1: anything at the plist's name, a link included, counts as a plist.
    func testALinkAtThePlistNameKeepsTheFolder() throws {
        let url = try folder()
        try FileManager.default.createSymbolicLink(
            at: agents.appendingPathComponent("\(label).plist"),
            withDestinationURL: base.appendingPathComponent("nowhere"))
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertEqual(launchctl, [])
    }

    /// F2: loaded (0), any other answer, and no answer keep the folder.
    func testALabelLaunchdStillHasOrCannotAnswerForKeepsItsFolder() throws {
        let url = try folder()
        for answer: Int32? in [0, 5, nil] {
            claimed.withLock { $0.removeAll() }
            LegacyResidueCleanup.sweepPerMac(deps: deps(print: answer))
            XCTAssertTrue(exists(url), "print \(String(describing: answer))")
        }
        XCTAssertFalse(logged.contains { !$0.hasPrefix("r6-launchctl: ") }, "\(logged)")
    }

    /// A launchctl that does not answer ends the step: 30 s a folder would hold the tick lock.
    func testALaunchctlThatDoesNotAnswerEndsTheStep() throws {
        try folder()
        try folder("\(LaunchAgentWriter.labelPrefix).beta.daily-report")
        LegacyResidueCleanup.sweepPerMac(deps: deps(print: nil))
        XCTAssertEqual(launchctl.count, 1, "\(launchctl)")
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r6-launchctl: "), first)
    }

    /// F3: another plist, Python-era included, whose output lands inside keeps the folder.
    func testAnotherPlistWritingInsideKeepsTheFolder() throws {
        let url = try folder()
        for key in ["StandardOutPath", "StandardErrorPath"] {
            claimed.withLock { $0.removeAll() }
            let other = try plist("legacy-python", [
                "Label": "\(LaunchAgentWriter.labelPrefix).python",
                "ProgramArguments": ["/usr/bin/python3", "jamf-reports-community.py"],
                key: url.appendingPathComponent("stdout.log").path,
            ])
            LegacyResidueCleanup.sweepPerMac(deps: deps())
            XCTAssertTrue(exists(url), key)
            try FileManager.default.removeItem(at: other)
        }
    }

    /// F3: matched with links resolved (`/var` is `/private/var`), case folded and with `~`.
    func testAPathNamingTheFolderAnotherWayStillKeepsIt() throws {
        let url = try folder()
        let resolved = url.resolvingSymlinksInPath().path
        let privateForm = resolved.hasPrefix("/private") ? resolved : "/private" + resolved
        for path in [
            privateForm + "/stderr.log", privateForm + "/not/yet/written.log",
            url.path.uppercased() + "/x.log", url.path,
        ] {
            claimed.withLock { $0.removeAll() }
            try plist("other", ["Label": "other", "StandardErrorPath": path])
            LegacyResidueCleanup.sweepPerMac(deps: deps())
            XCTAssertTrue(exists(url), path)
        }
    }

    /// A relative path is read against the plist's `WorkingDirectory`, as launchd reads it.
    func testARelativePathIsReadAgainstTheWorkingDirectory() throws {
        let url = try folder()
        try plist("other", [
            "Label": "other", "WorkingDirectory": logs.path,
            "StandardOutPath": "\(label)/stdout.log",
        ])
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
    }

    /// The folder swapped for another after it was judged is not the one judged: it stays.
    func testAFolderSwappedAfterItWasJudgedIsNotMoved() throws {
        let url = try folder()
        let aside = base.appendingPathComponent("aside", isDirectory: true)
        let lines = lines, calls = calls, trashDir = trashDir
        let swapping = LegacyResidueCleanup.Dependencies(
            roots: { [] }, archiveDir: base.appendingPathComponent("archive"),
            isShared: { _ in false },
            log: { line in lines.withLock { $0.append(line) } },
            logOncePerDay: { key, line in lines.withLock { $0.append("\(key): \(line)") } },
            claimDay: { _ in true }, agentsDir: agents, ownExecutable: nil,
            bootout: { _ in 0 },
            loadedState: { label in
                calls.withLock { $0.append("print \(label)") }
                try? FileManager.default.moveItem(at: url, to: aside)
                try? FileManager.default.createDirectory(
                    at: url, withIntermediateDirectories: false)
                return 113
            },
            logsDir: logs,
            trash: { try FileManager.default.moveItem(
                at: $0, to: trashDir.appendingPathComponent(UUID().uuidString)) },
            userLoadedState: { _ in 113 })
        LegacyResidueCleanup.sweepPerMac(deps: swapping)
        XCTAssertTrue(exists(url))
        XCTAssertEqual(logged, [])
    }

    /// A path in a sibling whose name starts with the label's is no path inside it.
    func testAPathInASiblingFolderDoesNotKeepTheFolder() throws {
        let url = try folder()
        try plist("other", [
            "Label": "other", "StandardOutPath": url.path + "-2/stdout.log",
        ])
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))
    }

    /// F4: a plist that was read and is not a property list names nothing.
    func testACorruptPlistElsewhereDoesNotHoldTheFolder() throws {
        let url = try folder()
        try Data("not a plist".utf8).write(to: agents.appendingPathComponent("broken.plist"))
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))
    }

    /// A plist that could not be read (a link here) may name any folder: every one stays.
    func testAnUnreadablePlistHoldsEveryFolderAndIsLoggedOnceADay() throws {
        let url = try folder()
        let target = base.appendingPathComponent("elsewhere.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": "x"], format: .xml, options: 0).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: agents.appendingPathComponent("linked.plist"), withDestinationURL: target)
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r6-held: "), first)
    }

    /// More plists than one listing reads: the unread ones may name any folder.
    func testATruncatedAgentsListingHoldsEveryFolder() throws {
        let url = try folder()
        for n in 0...LegacyResidueCleanup.maxEntries {
            try Data().write(to: agents.appendingPathComponent("p\(n).plist"))
        }
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertTrue(logged.contains { $0.hasPrefix("r6-held: ") }, "\(logged)")
    }

    /// F5: the other sweep took the folder first: done, and nothing is logged.
    func testAFolderGoneAtTrashTimeIsDoneAndLogsNothing() throws {
        let url = try folder()
        LegacyResidueCleanup.sweepPerMac(deps: deps(trash: { url in
            try FileManager.default.removeItem(at: url)
            throw CocoaError(.fileNoSuchFile)
        }))
        XCTAssertFalse(exists(url))
        XCTAssertEqual(logged, [])
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertEqual(logged, [], "the next sweep finds nothing")
    }

    /// F6
    func testAFailedMoveKeepsTheFolderAndLogsOnceADay() throws {
        let url = try folder()
        LegacyResidueCleanup.sweepPerMac(deps: deps(trash: { _ in
            throw CocoaError(.fileWriteNoPermission)
        }))
        XCTAssertTrue(exists(url))
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(first.hasPrefix("r6-kept-\(label): "), first)
        XCTAssertFalse(first.contains(logs.path))
        // The step runs once a local day, so the next sweep today does not try.
        XCTAssertTrue(first.contains("a sweep on a later day tries again"), first)
    }

    /// F7: only a real `<label>` folder, never the ticker's, is a candidate.
    func testEverythingElseInTheLogsFolderIsUntouched() throws {
        let diagnostics = try folder("diagnostics")
        let crash = logs.appendingPathComponent("crash_20261201-101010.log")
        let cleanup = logs.appendingPathComponent(LegacyResidueLog.fileName)
        for file in [crash, cleanup] { try Data("x".utf8).write(to: file) }
        let ticker = try folder(AutomationHealth.tickerLabel)
        let invalid = try folder("\(LaunchAgentWriter.labelPrefix).a..b")
        let fileNamed = logs.appendingPathComponent("\(LaunchAgentWriter.labelPrefix).file")
        try Data("x".utf8).write(to: fileNamed)
        let outside = try folder("outside")
        let link = logs.appendingPathComponent("\(LaunchAgentWriter.labelPrefix).linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        for url in [diagnostics, crash, cleanup, ticker, invalid, fileNamed, outside, link] {
            XCTAssertTrue(exists(url), url.lastPathComponent)
        }
        XCTAssertTrue(exists(outside.appendingPathComponent("stdout.log")))
        XCTAssertEqual(launchctl, [])
        XCTAssertEqual(logged, [])
    }

    /// A logs folder that is itself a link is never followed.
    func testALinkedLogsFolderIsNotFollowed() throws {
        let real = base.appendingPathComponent("RealLogs", isDirectory: true)
        try FileManager.default.moveItem(at: logs, to: real)
        try FileManager.default.createSymbolicLink(at: logs, withDestinationURL: real)
        let url = real.appendingPathComponent(label, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertEqual(launchctl, [])
    }

    /// A plist check that fails for any reason but "no such file" keeps the folder.
    func testAPlistCheckThatFailsKeepsTheFolder() throws {
        let url = try folder()
        chmod(agents.path, 0o000)
        addTeardownBlock { [agents] in chmod(agents.path, 0o700) }
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertEqual(launchctl, [])
    }

    /// LaunchAgents a link: its plists are not read, so every folder stays.
    func testALinkedAgentsFolderHoldsEveryFolder() throws {
        let url = try folder()
        let real = base.appendingPathComponent("RealAgents", isDirectory: true)
        try FileManager.default.moveItem(at: agents, to: real)
        try FileManager.default.createSymbolicLink(at: agents, withDestinationURL: real)
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
        XCTAssertTrue(first.hasPrefix("r6-held: "), first)
    }

    /// No LaunchAgents folder: no plist is left to write anywhere.
    func testNoAgentsFolderHoldsNothing() throws {
        let url = try folder()
        try FileManager.default.removeItem(at: agents)
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))
    }

    /// Only `*.plist` files are read: a link of another name holds nothing.
    func testAnEntryThatIsNoPlistIsNotRead() throws {
        let url = try folder()
        try FileManager.default.createSymbolicLink(
            at: agents.appendingPathComponent("notes.txt"),
            withDestinationURL: base.appendingPathComponent("nowhere"))
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))
    }

    /// Once a local day: a folder kept today costs no launchctl call on the next wake.
    func testASecondSweepTheSameDayAsksLaunchdNothing() throws {
        let url = try folder()
        LegacyResidueCleanup.sweepPerMac(deps: deps(print: 0))
        LegacyResidueCleanup.sweepPerMac(deps: deps(print: 0))
        XCTAssertEqual(launchctl, ["print \(label)"])
        claimed.withLock { $0.removeAll() }  // the next day
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))
    }

    /// Nor a read of the plists: the held line is not written again.
    func testASecondSweepTheSameDayReadsNoPlist() throws {
        try folder()
        try FileManager.default.createSymbolicLink(
            at: agents.appendingPathComponent("linked.plist"),
            withDestinationURL: base.appendingPathComponent("nowhere"))
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertEqual(logged.filter { $0.hasPrefix("r6-held: ") }.count, 1, "\(logged)")
    }

    /// A job loaded in `user/<uid>` (a Background or ssh session) answers 113 in `gui/`.
    func testAJobTheUserDomainStillHasKeepsItsFolder() throws {
        let url = try folder()
        for answer: Int32? in [0, 5, 112, nil] {
            claimed.withLock { $0.removeAll() }
            LegacyResidueCleanup.sweepPerMac(deps: deps(userPrint: answer))
            XCTAssertTrue(exists(url), "user print \(String(describing: answer))")
        }
    }

    /// `~` in an output path is this user's home, as the plist's author meant it.
    func testATildeOutputPathKeepsTheFolder() throws {
        let url = try folder()
        try plist("other", ["Label": "other", "StandardOutPath": "~/Logs/\(label)/stdout.log"])
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
    }

    /// And in a `WorkingDirectory` a relative path is read against.
    func testATildeWorkingDirectoryKeepsTheFolder() throws {
        let url = try folder()
        try plist("other", [
            "Label": "other", "WorkingDirectory": "~/Logs", "StandardOutPath": "\(label)/out.log",
        ])
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
    }

    /// A `WorkingDirectory` that does not exist is still a folder: `..` steps out of it.
    func testAWorkingDirectoryNotYetMadeIsStillAFolder() throws {
        let url = try folder()
        try plist("other", [
            "Label": "other", "WorkingDirectory": logs.appendingPathComponent("new").path,
            "StandardOutPath": "../\(label)/out.log",
        ])
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url))
    }

    /// Only launchd's two files (and Finder's `.DS_Store`) are expected; anything else may be
    /// an operator's, so the folder stays and the reason is logged once a day.
    func testAFolderHoldingAnythingElseStays() throws {
        let url = try folder()
        let extras: [(String, (URL) throws -> Void)] = [
            ("notes.txt", { try Data("mine".utf8).write(to: $0) }),
            ("sub", { try FileManager.default.createDirectory(
                at: $0, withIntermediateDirectories: false) }),
            ("stdout.log.1", { try Data().write(to: $0) }),
        ]
        for (name, make) in extras {
            claimed.withLock { $0.removeAll() }
            lines.withLock { $0.removeAll() }
            let extra = url.appendingPathComponent(name)
            try make(extra)
            LegacyResidueCleanup.sweepPerMac(deps: deps())
            XCTAssertTrue(exists(url), name)
            XCTAssertTrue(first.hasPrefix("r6-contents-\(label): "), "\(name): \(first)")
            try FileManager.default.removeItem(at: extra)
        }
        let log = url.appendingPathComponent("stdout.log")
        try FileManager.default.removeItem(at: log)
        try FileManager.default.createSymbolicLink(
            at: log, withDestinationURL: base.appendingPathComponent("elsewhere"))
        claimed.withLock { $0.removeAll() }
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(url), "a link named stdout.log")
    }

    /// The old Python runner's `status.json` sat beside launchd's two files; a folder holding it is
    /// still all launchd residue, but a `status.json` next to an unknown file does not change that rule.
    func testTheOldRunnersStatusFileDoesNotHoldTheFolder() throws {
        let url = try folder()
        try Data(#"{"status_file":"x","success":true}"#.utf8)
            .write(to: url.appendingPathComponent("status.json"))
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))

        claimed.withLock { $0.removeAll() }
        let kept = try folder("\(LaunchAgentWriter.labelPrefix).kept.daily")
        try Data("{}".utf8).write(to: kept.appendingPathComponent("status.json"))
        try Data("mine".utf8).write(to: kept.appendingPathComponent("notes.txt"))
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertTrue(exists(kept))
    }

    /// A folder swapped for a link after it was listed is not followed when its contents are read.
    func testAFolderSwappedForALinkIsNotReadThrough() throws {
        let url = try folder()
        let outside = try folder("outside")
        var swapping = deps()
        swapping.claimDay = { _ in
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
            return true
        }
        LegacyResidueCleanup.sweepPerMac(deps: swapping)
        XCTAssertTrue(exists(outside.appendingPathComponent("stdout.log")))
        XCTAssertEqual(launchctl, [])
        XCTAssertTrue(first.hasPrefix("r6-contents-\(label): "), first)
    }

    func testFindersFileOrAnEmptyFolderDoesNotHoldIt() throws {
        let url = try folder()
        try Data().write(to: url.appendingPathComponent(".DS_Store"))
        let empty = logs.appendingPathComponent("\(LaunchAgentWriter.labelPrefix).empty.x")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertFalse(exists(url))
        XCTAssertFalse(exists(empty))
    }

    /// At most 20 launchctl calls a sweep; the folders past them wait for the next day.
    func testLaunchctlCallsAreCappedPerSweep() throws {
        let urls = try (0..<12).map {
            try folder("\(LaunchAgentWriter.labelPrefix).f\($0).daily")
        }
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertEqual(launchctl.count, LegacyResidueCleanup.maxLaunchctlCalls)
        XCTAssertEqual(urls.filter(exists).count, 2)
        claimed.withLock { $0.removeAll() }
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertEqual(urls.filter(exists).count, 0)
    }

    func testNoLogsFolderIsNothingToDo() throws {
        try FileManager.default.removeItem(at: logs)
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        XCTAssertEqual(logged, [])
        XCTAssertEqual(launchctl, [])
    }
}
