import XCTest

@testable import JamfReports

/// The hidden `.<name>.tmp-<uuid>` folders a 2.12.0 merge left in a workspace's backups folder:
/// what the Config Doctor lists and what the click moves. Nothing is deleted, and a list that
/// changed between the row and the click moves nothing.
final class HalfCopiedBackupsTests: XCTestCase {
    private var root: URL!
    private let profile = "OnPrem"
    private let fm = FileManager.default
    /// Far enough on that a folder made now is older than `minimumAge`.
    private var later: Date { Date().addingTimeInterval(2 * 3600) }
    /// Past `AtomicInstall.staleStagingAge`, the quiet a folder needs when its walk did not finish.
    private var dayLater: Date { Date().addingTimeInterval(25 * 3600) }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory
            .appendingPathComponent("jrc-half-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        // A test below takes a folder's write permission away.
        if let entries = try? fm.contentsOfDirectory(atPath: backups.path) {
            for name in entries {
                chmod(backups.appendingPathComponent(name).path, 0o700)
            }
        }
        try? fm.removeItem(at: root)
    }

    private var backups: URL {
        root.appendingPathComponent(profile).appendingPathComponent("backups", isDirectory: true)
    }

    private func name(_ base: String, _ uuid: UUID = UUID()) -> String {
        ".\(base).tmp-\(uuid.uuidString)"
    }

    @discardableResult
    private func halfCopy(_ base: String, files: [String: String] = ["manifest.json": "{}"]) throws
        -> String
    {
        let hidden = name(base)
        let folder = backups.appendingPathComponent(hidden, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (file, text) in files {
            try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return hidden
    }

    private func found() throws -> HalfCopiedBackups.Found {
        try XCTUnwrap(HalfCopiedBackups.find(profile: profile, now: later))
    }

    // MARK: - Listing

    func testListsHiddenHalfCopiesByNameWithTheirSize() throws {
        let first = try halfCopy("scheduled-1", files: ["a": "12345", "b": "123"])
        let second = try halfCopy("scheduled-2", files: ["a": "1"])
        let list = try found()
        XCTAssertEqual(list.folders.map(\.name), [first, second].sorted())
        XCTAssertEqual(list.folders.first { $0.name == first }?.bytes, 8)
        XCTAssertEqual(list.totalBytes, 9)
    }

    func testASizeThatCannotBeReadIsUnknownNotSmaller() throws {
        let hidden = try halfCopy("scheduled-1", files: ["a": "12345"])
        let inner = backups.appendingPathComponent(hidden).appendingPathComponent("locked")
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        try "x".write(to: inner.appendingPathComponent("b"), atomically: true, encoding: .utf8)
        chmod(inner.path, 0)
        defer { chmod(inner.path, 0o700) }
        let list = try XCTUnwrap(HalfCopiedBackups.find(profile: profile, now: dayLater))
        XCTAssertEqual(list.folders.map(\.name), [hidden], "still listed")
        XCTAssertNil(list.folders[0].bytes)
        XCTAssertNil(list.totalBytes)
    }

    /// A walk that did not see every entry cannot say nothing inside was written lately, so such
    /// a folder is listed only once it has been quiet for the day the staging sweep waits, not
    /// for the hour a folder that was seen whole needs.
    func testAFolderWhoseWalkDidNotFinishNeedsADayOfQuietToBeListed() throws {
        let hidden = try halfCopy("scheduled-1", files: ["a": "12345"])
        let inner = backups.appendingPathComponent(hidden).appendingPathComponent("locked")
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        try "x".write(to: inner.appendingPathComponent("b"), atomically: true, encoding: .utf8)
        chmod(inner.path, 0)
        defer { chmod(inner.path, 0o700) }
        XCTAssertNil(HalfCopiedBackups.find(profile: profile, now: later),
                     "two hours is enough for a folder seen whole, not for this one")
        XCTAssertEqual(
            HalfCopiedBackups.find(profile: profile, now: dayLater)?.folders.map(\.name), [hidden])
    }

    func testAFileWrittenDeepInsideCountsAsAChange() throws {
        let hidden = try halfCopy("scheduled-1")
        let nested = backups.appendingPathComponent(hidden).appendingPathComponent("a/b/c")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try "x".write(to: nested.appendingPathComponent("f"), atomically: true, encoding: .utf8)
        // The top folder looks two hours old; what is inside it was written just now.
        AtomicInstall.$stagingAgeStamp.withValue({ _ in Date().addingTimeInterval(-7200) }) {
            XCTAssertNil(HalfCopiedBackups.find(profile: profile, now: Date()))
            XCTAssertNotNil(HalfCopiedBackups.find(profile: profile, now: later))
        }
    }

    func testOneEntryBudgetIsSharedAcrossFolders() throws {
        try halfCopy("scheduled-1", files: ["a": "1", "b": "2"])
        try halfCopy("scheduled-2", files: ["a": "1", "b": "2"])
        let list = try XCTUnwrap(
            HalfCopiedBackups.find(profile: profile, now: dayLater, entryBudget: 3))
        XCTAssertEqual(list.folders.count, 2, "both still listed")
        XCTAssertNotNil(list.folders[0].bytes)
        XCTAssertNil(list.folders[1].bytes, "past the budget a size is unknown")
        let soon = try XCTUnwrap(
            HalfCopiedBackups.find(profile: profile, now: later, entryBudget: 3))
        XCTAssertEqual(soon.folders.count, 1, "the one the budget cut short waits for the day")
        XCTAssertNotNil(soon.folders[0].bytes)
    }

    func testOnlyTheStagedShapeIsListed() throws {
        let real = try halfCopy("scheduled-1")
        // The backup recorder's own staging has no name before the marker.
        try fm.createDirectory(
            at: backups.appendingPathComponent(".tmp-\(UUID().uuidString)"),
            withIntermediateDirectories: true)
        // A visible backup, a hidden file, a name whose tail is no UUID, and a link.
        try fm.createDirectory(
            at: backups.appendingPathComponent("scheduled-3"), withIntermediateDirectories: true)
        try "x".write(
            to: backups.appendingPathComponent(name("file")), atomically: true, encoding: .utf8)
        try fm.createDirectory(
            at: backups.appendingPathComponent(".scheduled-4.tmp-not-a-uuid"),
            withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: backups.appendingPathComponent(name("link")), withDestinationURL: root)
        XCTAssertEqual(try found().folders.map(\.name), [real])
    }

    func testAFolderChangedWithinTheLastHourIsNotListed() throws {
        try halfCopy("scheduled-1")
        XCTAssertNil(HalfCopiedBackups.find(profile: profile, now: Date()),
                     "a merge an older build runs on another Mac may still be writing it")
        XCTAssertNotNil(HalfCopiedBackups.find(profile: profile, now: later))
    }

    func testNothingListedWhenThereAreNoHalfCopiesOrNoBackupsFolder() throws {
        XCTAssertNil(HalfCopiedBackups.find(profile: profile, now: later))
        try fm.removeItem(at: backups)
        XCTAssertNil(HalfCopiedBackups.find(profile: profile, now: later))
    }

    func testAnyNameVariantFindsWhatTheForNameVariantFinds() throws {
        let hidden = try halfCopy("scheduled-1")
        let any = try XCTUnwrap(AtomicInstall.stagedFolders(in: backups))
        let named = try XCTUnwrap(
            AtomicInstall.stagedFolders(for: backups.appendingPathComponent("scheduled-1")))
        XCTAssertEqual(any.map(\.lastPathComponent), [hidden])
        XCTAssertEqual(named.map(\.lastPathComponent), [hidden])
    }

    // MARK: - Moving

    func testMoveCarriesTheFoldersIntoTheMergedFolderAndDeletesNothing() throws {
        let first = try halfCopy("scheduled-1", files: ["manifest.json": "one"])
        let second = try halfCopy("scheduled-2", files: ["manifest.json": "two"])
        let shown = try found()
        let result = try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)
        XCTAssertEqual(result.moved.sorted(), [first, second].sorted())
        XCTAssertTrue(result.stayed.isEmpty)
        XCTAssertEqual(result.destination.deletingLastPathComponent().lastPathComponent, "_merged")
        XCTAssertTrue(result.destination.lastPathComponent.hasPrefix("OnPrem-half-copies-"))
        for (hidden, text) in [(first, "one"), (second, "two")] {
            XCTAssertFalse(fm.fileExists(atPath: backups.appendingPathComponent(hidden).path))
            let visible = String(hidden.dropFirst())
            let manifest = result.destination.appendingPathComponent(visible)
                .appendingPathComponent("manifest.json")
            XCTAssertEqual(try String(contentsOf: manifest, encoding: .utf8), text)
        }
        XCTAssertNil(HalfCopiedBackups.find(profile: profile, now: later), "none left to list")
        var info = stat()
        XCTAssertEqual(lstat(result.destination.deletingLastPathComponent().path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700, "the merged folder is the owner's")
    }

    func testAFolderThatAppearedAfterTheRowWasShownMovesNothing() throws {
        let first = try halfCopy("scheduled-1")
        let shown = try found()
        try halfCopy("scheduled-2")
        XCTAssertThrowsError(try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)) {
            XCTAssertEqual($0 as? HalfCopiedBackups.MoveError, .changedSinceShown)
        }
        XCTAssertTrue(fm.fileExists(atPath: backups.appendingPathComponent(first).path))
    }

    func testAFolderThatGrewAfterTheRowWasShownMovesNothing() throws {
        let first = try halfCopy("scheduled-1")
        let shown = try found()
        try "more".write(
            to: backups.appendingPathComponent(first).appendingPathComponent("extra"),
            atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)) {
            XCTAssertEqual($0 as? HalfCopiedBackups.MoveError, .changedSinceShown)
        }
        XCTAssertTrue(fm.fileExists(atPath: backups.appendingPathComponent(first).path))
    }

    func testAFolderSwappedForALinkAfterTheRowWasShownIsLeftAlone() throws {
        let first = try halfCopy("scheduled-1")
        let shown = try found()
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.removeItem(at: backups.appendingPathComponent(first))
        try fm.createSymbolicLink(
            at: backups.appendingPathComponent(first), withDestinationURL: elsewhere)
        XCTAssertThrowsError(try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)) {
            XCTAssertEqual($0 as? HalfCopiedBackups.MoveError, .changedSinceShown)
        }
        XCTAssertTrue(FileManager.isLink(backups.appendingPathComponent(first)), "still the link")
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    func testAMergedFolderThatIsALinkIsRefusedAndNothingMoves() throws {
        let first = try halfCopy("scheduled-1")
        let shown = try found()
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("_merged"), withDestinationURL: elsewhere)
        XCTAssertThrowsError(try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)) {
            guard case .unavailable? = $0 as? HalfCopiedBackups.MoveError else {
                return XCTFail("unexpected error \($0)")
            }
        }
        XCTAssertTrue(fm.fileExists(atPath: backups.appendingPathComponent(first).path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    func testADestinationFolderThatAlreadyExistsIsRefusedNotUsed() throws {
        let first = try halfCopy("scheduled-1")
        let shown = try found()
        let when = later
        let taken = root.appendingPathComponent("_merged").appendingPathComponent(
            "OnPrem-half-copies-\(WorkspaceMergePlan.stampFormatter.string(from: when))")
        try fm.createDirectory(at: taken, withIntermediateDirectories: true)
        XCTAssertThrowsError(try HalfCopiedBackups.move(profile: profile, shown: shown, now: when)) {
            XCTAssertEqual($0 as? HalfCopiedBackups.MoveError, .destinationExists)
        }
        XCTAssertTrue(fm.fileExists(atPath: backups.appendingPathComponent(first).path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: taken.path).isEmpty, "nothing put in it")
    }

    /// Moving a folder to a new parent changes its `..` entry, which needs write permission on
    /// the folder itself: one without it stays, and the others still move.
    func testAFolderThatCannotMoveStaysAndIsNamedWhileTheOthersMove() throws {
        let stuck = try halfCopy("scheduled-1")
        let free = try halfCopy("scheduled-2")
        // Before the list is taken: chmod changes the folder's status-change time.
        chmod(backups.appendingPathComponent(stuck).path, 0o500)
        let shown = try found()
        let result = try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)
        XCTAssertEqual(result.moved, [free])
        XCTAssertEqual(result.stayed.map(\.name), [stuck])
        XCTAssertEqual(result.stayed[0].reason, "permission was denied")
        XCTAssertTrue(fm.fileExists(atPath: backups.appendingPathComponent(stuck).path))
        XCTAssertFalse(fm.fileExists(atPath: backups.appendingPathComponent(free).path))
    }

    /// The checks that guard each rename run on what is on disk at that moment, after the list was
    /// compared: a peer who swaps a folder in between is what they are for.
    func testABackupsFolderSwappedForALinkJustBeforeTheMoveMovesNothing() throws {
        let hidden = try halfCopy("scheduled-1")
        let shown = try found()
        let away = root.appendingPathComponent("away", isDirectory: true)
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        let result = try HalfCopiedBackups.move(
            profile: profile, shown: shown, now: later) { _ in
            try? self.fm.moveItem(at: self.backups, to: away.appendingPathComponent("backups"))
            try? self.fm.createSymbolicLink(
                at: self.backups, withDestinationURL: away.appendingPathComponent("backups"))
        }
        XCTAssertTrue(result.moved.isEmpty)
        XCTAssertEqual(result.stayed.map(\.name), [hidden])
        XCTAssertTrue(fm.fileExists(
            atPath: away.appendingPathComponent("backups/\(hidden)").path), "left where it was")
    }

    func testAMergedFolderSwappedForALinkJustBeforeTheMoveMovesNothing() throws {
        let hidden = try halfCopy("scheduled-1")
        let shown = try found()
        let when = later
        let away = root.appendingPathComponent("away", isDirectory: true)
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        let made = root.appendingPathComponent("_merged").appendingPathComponent(
            "OnPrem-half-copies-\(WorkspaceMergePlan.stampFormatter.string(from: when))")
        let result = try HalfCopiedBackups.move(profile: profile, shown: shown, now: when) { _ in
            try? self.fm.removeItem(at: made)
            try? self.fm.createSymbolicLink(at: made, withDestinationURL: away)
        }
        XCTAssertTrue(result.moved.isEmpty)
        XCTAssertEqual(result.stayed.map(\.name), [hidden])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: away.path).isEmpty, "nothing went through it")
        XCTAssertTrue(fm.fileExists(atPath: backups.appendingPathComponent(hidden).path))
    }

    func testAFolderSwappedForAFileOrALinkJustBeforeTheMoveStays() throws {
        let one = try halfCopy("scheduled-1")
        let two = try halfCopy("scheduled-2")
        let shown = try found()
        let away = root.appendingPathComponent("away", isDirectory: true)
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        let result = try HalfCopiedBackups.move(
            profile: profile, shown: shown, now: later) { source in
            try? self.fm.removeItem(at: source)
            if source.lastPathComponent == one {
                try? "x".write(to: source, atomically: true, encoding: .utf8)
            } else {
                try? self.fm.createSymbolicLink(at: source, withDestinationURL: away)
            }
        }
        XCTAssertTrue(result.moved.isEmpty)
        XCTAssertEqual(Set(result.stayed.map(\.name)), [one, two])
        XCTAssertEqual(Set(result.stayed.map(\.reason)), ["it is no longer a folder"])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: away.path).isEmpty)
    }

    /// A folder that cannot be listed has not changed since the row was shown, and is not a
    /// workspace with none: the click says why it cannot go on.
    func testABackupsFolderThatCannotBeListedIsNotAnEmptyListAndTheMoveSaysSo() throws {
        try halfCopy("scheduled-1")
        let shown = try found()
        chmod(backups.path, 0)
        defer { chmod(backups.path, 0o700) }
        XCTAssertNil(HalfCopiedBackups.find(profile: profile, now: later))
        XCTAssertThrowsError(try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)) {
            guard case .unavailable(let why)? = $0 as? HalfCopiedBackups.MoveError else {
                return XCTFail("unexpected error \($0)")
            }
            XCTAssertEqual(why, "the backups folder could not be listed")
        }
    }

    func testWhenNothingMovesNoEmptyFolderIsLeftBehind() throws {
        let stuck = try halfCopy("scheduled-1")
        chmod(backups.appendingPathComponent(stuck).path, 0o500)
        let shown = try found()
        let result = try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)
        XCTAssertTrue(result.moved.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: result.destination.path))
    }
}
