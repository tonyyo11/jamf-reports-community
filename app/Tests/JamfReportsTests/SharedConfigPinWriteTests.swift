import XCTest
import os
@testable import JamfReports

/// The pin's one writer: the file is owner-only from its first byte, a first pin never replaces
/// a pin another process wrote, and a stop removes only the pin it was shown.
final class SharedConfigPinWriteTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "pinwrite"
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-pinwrite-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        // Not `.app-support`: that is the app's own folder under a test root, and any call to
        // `AppSupport.directory()` sets its mode again, which undoes a lock on it.
        appSupport = root.appendingPathComponent("support", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let root = root!
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try """
        shared_workspace:
          enabled: true
        notify:
          enabled: true
          url: "https://hooks.example.com/a"
        """.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func firstPin(origin: SharedConfigPin.FirstSightOrigin = .person) throws
        -> SharedConfigPin {
        try XCTUnwrap(SharedConfigPin.check(
            profile: profile, appSupport: appSupport, persist: false, origin: origin).pinned)
    }

    private func pinURL() throws -> URL {
        try XCTUnwrap(SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
    }

    private func folderListing() throws -> [String] {
        try fileManager.contentsOfDirectory(atPath: appSupport.path).sorted()
    }

    private func save(_ pin: SharedConfigPin) throws {
        try SharedConfigPin.save(pin, profile: profile, appSupport: appSupport)
    }

    private func stored() -> SharedConfigPin? {
        SharedConfigPin.load(profile: profile, appSupport: appSupport)
    }

    // MARK: Creating

    func testASavedPinIsOwnerOnlyAndLeavesNothingElseInTheFolder() throws {
        try save(try firstPin())
        let url = try pinURL()
        let mode = try fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try folderListing(), [url.lastPathComponent])
    }

    /// A file created with the process default and narrowed afterwards is readable in between,
    /// and stays so when the narrowing fails. The text is the only way to see that here, so a
    /// rename of `save` fails this test and wants it pointed at the new name.
    func testTheWriterCreatesTheFileOwnerOnlyInsteadOfNarrowingItAfterwards() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Services/SharedConfigPin.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "    static func save("))
        let body = try XCTUnwrap(
            String(source[start.upperBound...]).components(separatedBy: "\n    }\n").first)
        XCTAssertTrue(body.contains("AtomicInstall.write("))
        XCTAssertTrue(body.contains("mode: 0o600"))
        XCTAssertFalse(body.contains("setAttributes"))
    }

    func testASaveThatCannotBeWrittenThrowsAndKeepsThePinItHad() throws {
        let pin = try firstPin()
        try save(pin)
        let url = try pinURL()
        let before = try Data(contentsOf: url)
        var newer = pin
        newer.notifyDetail = "newer"
        let support = try XCTUnwrap(appSupport)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: support.path)
        }
        try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: support.path)
        XCTAssertThrowsError(try save(newer))
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try folderListing(), [url.lastPathComponent])
    }

    // MARK: First pins

    func testAFirstPinNeverReplacesAPinAlreadyThere() throws {
        var first = try firstPin()
        first.notifyDetail = "first"
        var second = first
        second.notifyDetail = "second"
        try SharedConfigPin.saveFirst(first, profile: profile, appSupport: appSupport)
        XCTAssertThrowsError(
            try SharedConfigPin.saveFirst(second, profile: profile, appSupport: appSupport)
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .alreadyPinned) }
        XCTAssertEqual(stored()?.notifyDetail, "first")
        XCTAssertEqual(try folderListing(), [try pinURL().lastPathComponent])
    }

    func testOverlappingFirstPinsLeaveExactlyOneWinner() throws {
        let base = try firstPin()
        let profile = profile
        let support = try XCTUnwrap(appSupport)
        let outcomes = OSAllocatedUnfairLock(initialState: [String]())
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            var pin = base
            pin.notifyDetail = "detail-\(index)"
            do {
                try SharedConfigPin.saveFirst(pin, profile: profile, appSupport: support)
                outcomes.withLock { $0.append("detail-\(index)") }
            } catch {
                outcomes.withLock { $0.append("\(error)") }
            }
        }
        let results = outcomes.withLock { $0 }
        let losers = results.filter { !$0.hasPrefix("detail-") }
        XCTAssertEqual(results.count - losers.count, 1)
        XCTAssertEqual(Set(losers), ["alreadyPinned"])
        XCTAssertEqual(losers.count, 23)
        XCTAssertEqual(stored()?.notifyDetail, results.first { $0.hasPrefix("detail-") })
    }

    /// The person's and the scheduled tick's first pins differ, so a look that lost the race and
    /// kept its own pin instead of the one on disk shows here.
    func testOverlappingFirstSightsAllEndOnThePinThatWasWritten() throws {
        XCTAssertNotEqual(try firstPin(origin: .person), try firstPin(origin: .unattended))
        let profile = profile
        let support = try XCTUnwrap(appSupport)
        let results = OSAllocatedUnfairLock(
            initialState: [(pinned: SharedConfigPin?, notes: [String])]())
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            let result = SharedConfigPin.check(
                profile: profile, appSupport: support,
                origin: index.isMultiple(of: 2) ? .person : .unattended)
            results.withLock { $0.append((result.pinned, result.notes)) }
        }
        let winner = try XCTUnwrap(stored())
        for result in results.withLock({ $0 }) {
            XCTAssertEqual(result.pinned, winner)
            XCTAssertEqual(result.notes, [])
        }
        XCTAssertEqual(try folderListing(), [try pinURL().lastPathComponent])
    }

    /// `confirm` and `treatAsShared` write after a read: a first pin that lost the race is a
    /// change since the row was shown, and a pin that was unreadable is replaced.
    func testASaveAfterAReadThatFoundNoPinNeverReplacesOne() throws {
        var held = try firstPin()
        held.notifyDetail = "held"
        try save(held)
        var other = held
        other.notifyDetail = "other"
        XCTAssertThrowsError(try SharedConfigPin.save(
            other, after: .absent, profile: profile, appSupport: appSupport)
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown) }
        XCTAssertEqual(stored()?.notifyDetail, "held")
        try SharedConfigPin.save(
            other, after: .unreadable, profile: profile, appSupport: appSupport)
        XCTAssertEqual(stored()?.notifyDetail, "other")
    }

    /// A link with nothing behind it at the pin's path is a pin that cannot be read, so Confirm
    /// and Treat as shared refuse it as such and a look never writes through it.
    func testALinkWithNothingBehindItAtThePinsPathReadsAsAPinThatCannotBeRead() throws {
        let nowhere = root.appendingPathComponent("nowhere")
        try fileManager.createSymbolicLink(at: try pinURL(), withDestinationURL: nowhere)
        guard case .unreadable = SharedConfigPin.read(profile: profile, appSupport: appSupport)
        else { return XCTFail("a link at the pin's path reads as no pin") }
        XCTAssertTrue(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
        _ = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertFalse(
            fileManager.fileExists(atPath: nowhere.path), "nothing is written through it")
    }

    // MARK: Stopping

    func testAStopRemovesThePinItWasShownAndLeavesNothingBehind() throws {
        let pin = try firstPin()
        try save(pin)
        try SharedConfigPin.removePin(at: try pinURL(), ifEqualTo: pin)
        XCTAssertEqual(try folderListing(), [])
    }

    func testAStopLeavesAPinThatChangedSinceItWasShown() throws {
        let shown = try firstPin()
        var newer = shown
        newer.notifyDetail = "newer"
        try save(newer)
        let url = try pinURL()
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try SharedConfigPin.removePin(at: url, ifEqualTo: shown)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown)
        }
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try folderListing(), [url.lastPathComponent])
    }

    func testAStopLeavesAPinItCannotRead() throws {
        let url = try pinURL()
        let shown = try firstPin()
        try Data("not a pin".utf8).write(to: url)
        XCTAssertThrowsError(try SharedConfigPin.removePin(at: url, ifEqualTo: shown)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .pinUnreadable)
        }
        XCTAssertEqual(try Data(contentsOf: url), Data("not a pin".utf8))
    }

    /// Two stops on this Mac at once, with the same preview or an older one: the first removes the
    /// pin, the second says it changed, and no marker stays to hold the workspace.
    func testASecondStopWhileOneIsUnderWayLeavesTheFirstToFinish() throws {
        let shown = try firstPin()
        var stale = shown
        stale.notifyDetail = "older"
        let url = try pinURL()
        for second in [shown, stale] {
            try save(shown)
            var refused: (any Error)?
            try SharedConfigPin.removePin(at: url, ifEqualTo: shown, whileAside: { _ in
                do {
                    try SharedConfigPin.removePin(at: url, ifEqualTo: second)
                } catch { refused = error }
            })
            XCTAssertEqual(refused as? SharedConfigPin.ConfirmError, .changedSinceShown)
            XCTAssertEqual(try folderListing(), [], "no marker and no copy")
        }
    }

    func testAStopForAPinThatIsGoneSaysNoPinIsHeld() throws {
        let url = try pinURL()
        XCTAssertThrowsError(try SharedConfigPin.removePin(at: url, ifEqualTo: firstPin())) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .notPinned)
        }
    }

    private func recovered() throws -> [URL] {
        try folderListing().filter { $0.contains(".recovered-") }
            .map { appSupport.appendingPathComponent($0) }
    }

    /// A pin saved over the marker while the older one is aside is the newer statement of what
    /// this Mac accepted: it stands, and the older one is kept under a name no sweep removes.
    func testAPinSavedWhileAnotherIsAsideStandsAndTheOlderOneIsKept() throws {
        let shown = try firstPin()
        var older = shown
        older.notifyDetail = "older"
        try save(older)
        var newer = shown
        newer.notifyDetail = "newer"
        let url = try pinURL()
        let bytes = try Data(contentsOf: url)
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown,
            whileAside: { _ in try? self.save(newer) })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown) }
        XCTAssertEqual(stored()?.notifyDetail, "newer")
        let kept = try recovered()
        XCTAssertEqual(try kept.map { try Data(contentsOf: $0) }, [bytes])
        AtomicInstall.removeStaleStaging(
            in: appSupport, now: Date().addingTimeInterval(3 * 86_400), scope: .workspace)
        XCTAssertEqual(try recovered(), kept)
    }

    func testTheSamePinSavedWhileItIsAsideLeavesNoCopy() throws {
        let shown = try firstPin()
        var older = shown
        older.notifyDetail = "older"
        try save(older)
        let url = try pinURL()
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown, whileAside: { _ in try? self.save(older) }))
        XCTAssertEqual(stored(), older)
        XCTAssertEqual(try folderListing(), [url.lastPathComponent])
    }

    /// The put-back swaps the marker out in one step; a pin saved just before that swap is what
    /// comes out, and it gets its name back.
    func testAPinSavedJustBeforeTheSwapGetsItsNameBack() throws {
        var older = try firstPin()
        older.notifyDetail = "older"
        var newer = older
        newer.notifyDetail = "newer"
        let url = try pinURL()
        try save(older)
        let copy = appSupport.appendingPathComponent("\(url.lastPathComponent).recovered-test")
        try fileManager.moveItem(at: url, to: copy)
        try Data("not a pin".utf8).write(to: url)
        try SharedConfigPin.restore(copy, at: url, beforeSwap: { try? self.save(newer) })
        XCTAssertEqual(stored()?.notifyDetail, "newer")
        XCTAssertEqual(
            try JSONDecoder().decode(SharedConfigPin.self, from: Data(contentsOf: copy)), older)
    }

    /// The same rule where a newer pin goes back: one saved after it stands, and it is kept.
    func testAThirdPinStandsWhereTheNewerOneWouldGoBack() throws {
        let older = try firstPin()
        let url = try pinURL()
        var copies: [URL] = []
        for detail in ["older", "newer"] {
            var pin = older
            pin.notifyDetail = detail
            try save(pin)
            let copy = appSupport.appendingPathComponent(
                "\(url.lastPathComponent).recovered-\(detail)")
            try fileManager.moveItem(at: url, to: copy)
            copies.append(copy)
        }
        var third = older
        third.notifyDetail = "third"
        try save(third)
        try SharedConfigPin.putBackNewer(copies[1], orOlder: copies[0], at: url)
        XCTAssertEqual(stored()?.notifyDetail, "third")
        XCTAssertEqual(try recovered().map(\.lastPathComponent), [copies[1].lastPathComponent])
    }

    /// A pin that cannot go back is kept under a name no staging sweep matches, and the stop
    /// says so; it never reports "unchanged" for a pin that is gone from its place.
    func testAPinThatCannotBePutBackIsKeptUnderAnotherNameAndSaid() throws {
        let shown = try firstPin()
        var older = shown
        older.notifyDetail = "older"
        try save(older)
        let url = try pinURL()
        let bytes = try Data(contentsOf: url)
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown,
            whileAside: { _ in
                // Another process swaps the removal marker for a folder holding a file.
                try? self.fileManager.removeItem(at: url)
                try? self.fileManager.createDirectory(at: url, withIntermediateDirectories: true)
                try? Data("x".utf8).write(to: url.appendingPathComponent("held"))
            })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .pinNotRestored) }
        let names = try folderListing()
        let kept = try XCTUnwrap(names.first { $0.contains(".recovered-") })
        XCTAssertEqual(try Data(contentsOf: appSupport.appendingPathComponent(kept)), bytes)
        XCTAssertFalse(names.contains { $0.contains(".tmp-") })
    }

    /// With no pin at its name a workspace reads as local and every value another Mac wrote takes
    /// effect, so the name never stands empty while the pin is checked: the marker is there, it
    /// reads as a pin that cannot be read, and a look in that time holds every key and writes no
    /// pin of its own.
    func testNoLookFindsNoPinWhileAStopHasThePinAside() throws {
        let pin = try firstPin()
        try save(pin)
        let url = try pinURL()
        var seen: [String] = []
        var held = 0
        try SharedConfigPin.removePin(at: url, ifEqualTo: pin, whileAside: { _ in
            switch SharedConfigPin.read(profile: self.profile, appSupport: self.appSupport) {
            case .absent: seen.append("absent")
            case .unreadable: seen.append("unreadable")
            case .pin: seen.append("pin")
            }
            held = SharedConfigPin.check(profile: self.profile, appSupport: self.appSupport)
                .drifts.count
        })
        XCTAssertEqual(seen, ["unreadable"])
        XCTAssertEqual(held, SharedConfigPin.Key.allCases.count)
        XCTAssertEqual(try folderListing(), [], "the marker and the aside are gone after a stop")
        guard case .absent = SharedConfigPin.read(profile: profile, appSupport: appSupport)
        else { return XCTFail("a finished stop leaves no entry at the pin's name") }
    }

    /// A pin that cannot go back leaves the marker, not an empty name, so the workspace stays
    /// held; the folder is made unwritable once the pin is aside.
    func testAPinThatCannotBePutBackLeavesTheWorkspaceHeld() throws {
        let shown = try firstPin()
        var older = shown
        older.notifyDetail = "older"
        try save(older)
        let url = try pinURL()
        let support = try XCTUnwrap(appSupport)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: support.path)
        }
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown,
            whileAside: { _ in
                try? self.fileManager.setAttributes(
                    [.posixPermissions: 0o500], ofItemAtPath: support.path)
            })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .pinNotRestored) }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
        guard case .unreadable = SharedConfigPin.read(profile: profile, appSupport: appSupport)
        else { return XCTFail("the name must not read as no pin") }
        XCTAssertEqual(
            SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts.count,
            SharedConfigPin.Key.allCases.count)
    }

    /// A pin another process saved over the marker is not removed unread.
    func testAStopLeavesAPinAnotherProcessSavedOverTheMarker() throws {
        let shown = try firstPin()
        try save(shown)
        var newer = shown
        newer.notifyDetail = "newer"
        let url = try pinURL()
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown, whileAside: { _ in try? self.save(newer) })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown) }
        XCTAssertEqual(stored()?.notifyDetail, "newer")
        XCTAssertEqual(try folderListing(), [url.lastPathComponent])
    }

    /// A name that is not the marker and not a pin (the marker unreadable, bytes that decode as
    /// nothing) is not a pin that replaced this one: the pin this Mac held goes back, and the
    /// stop is not done, instead of the pin being deleted unread.
    func testAStopPutsThePinBackWhenTheNameHoldsNeitherTheMarkerNorAPin() throws {
        let shown = try firstPin()
        try save(shown)
        let url = try pinURL()
        try XCTSkipIf(geteuid() == 0, "a file at mode 0 is readable by root")
        let changes: [(URL) -> Void] = [
            { try? self.fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: $0.path) },
            { try? Data("not a pin".utf8).write(to: $0) },
        ]
        for change in changes {
            XCTAssertThrowsError(try SharedConfigPin.removePin(
                at: url, ifEqualTo: shown, whileAside: { _ in change(url) })
            ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown) }
            XCTAssertEqual(stored(), shown)
            XCTAssertEqual(try folderListing(), [url.lastPathComponent], "no aside is left")
        }
    }

    /// A marker that cannot be removed leaves the workspace held and the pin under a recovered
    /// name, said as `pinNotRestored`, not a raw error with the pin left under its staging name
    /// for a sweep to delete a day later. An immutable marker fails the removal and the swap.
    func testAMarkerThatCannotBeRemovedLeavesThePinUnderARecoveredNameAndSaysSo() throws {
        let shown = try firstPin()
        try save(shown)
        let url = try pinURL()
        addTeardownBlock { _ = chflags(url.path, 0) }
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown,
            whileAside: { _ in _ = chflags(url.path, UInt32(UF_IMMUTABLE)) })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .pinNotRestored) }
        _ = chflags(url.path, 0)
        guard case .unreadable = SharedConfigPin.read(profile: profile, appSupport: appSupport)
        else { return XCTFail("the marker stands, so the workspace is held") }
        let listing = try folderListing()
        XCTAssertEqual(
            listing.filter { $0.contains(".recovered-") }.count, 1,
            "the pin is kept under a recovered name: \(listing)")
    }

    /// A pin another process saves after the marker was read, just before it is removed, is not
    /// deleted unread: it stands, and the stop says the pin changed.
    func testAPinSavedJustBeforeTheMarkerIsRemovedSurvivesAndIsSaid() throws {
        let shown = try firstPin()
        try save(shown)
        var newer = shown
        newer.notifyDetail = "newer"
        let url = try pinURL()
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown, beforeRemoval: { try? self.save(newer) })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown) }
        XCTAssertEqual(stored()?.notifyDetail, "newer")
        XCTAssertEqual(try folderListing(), [url.lastPathComponent], "no aside is left")
    }

    /// A newer pin that cannot go back leaves the older one at the name, never no pin.
    func testTheOlderPinStandsWhenTheNewerOneCannotGoBack() throws {
        let older = try firstPin()
        let url = try pinURL()
        let aside = appSupport.appendingPathComponent("aside")
        try save(older)
        try fileManager.moveItem(at: url, to: aside)
        try SharedConfigPin.putBackNewer(
            appSupport.appendingPathComponent("gone"), orOlder: aside, at: url)
        XCTAssertEqual(stored(), older)
    }

    /// When neither can go back the name gets the marker, since no entry reads as no pin.
    func testANameNoPinCanGoBackToHoldsTheWorkspace() throws {
        XCTAssertThrowsError(try SharedConfigPin.putBackNewer(
            appSupport.appendingPathComponent("gone"),
            orOlder: appSupport.appendingPathComponent("gone-too"), at: pinURL())
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .pinNotRestored) }
        guard case .unreadable = SharedConfigPin.read(profile: profile, appSupport: appSupport)
        else { return XCTFail("the name must not read as no pin") }
    }

    /// A marker another process removed is said as a change, and the pin goes back.
    func testAMarkerThatIsGoneJustBeforeTheRemovalPutsThePinBack() throws {
        let shown = try firstPin()
        try save(shown)
        let url = try pinURL()
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown,
            beforeRemoval: { try? self.fileManager.removeItem(at: url) })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown) }
        XCTAssertEqual(stored(), shown)
    }

    /// What stands at the name just before the removal and is no pin does not end the stop
    /// either: the pin this Mac held goes back.
    func testBytesThatAreNoPinJustBeforeTheRemovalPutThePinBack() throws {
        let shown = try firstPin()
        try save(shown)
        let url = try pinURL()
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown,
            beforeRemoval: { try? Data("not a pin".utf8).write(to: url) })
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown) }
        XCTAssertEqual(stored(), shown)
    }

    /// A pin that cannot be put back because the app's folder went read-only, while the pin was
    /// checked or just before the marker is removed, is not under a name the daily clean-up of
    /// crash leftovers removes, and the marker holds the workspace.
    func testAPinThatCannotBePutBackOutlivesTheDailyCleanUp() throws {
        let shown = try firstPin()
        var older = shown
        older.notifyDetail = "older"
        let url = try pinURL()
        let support = try XCTUnwrap(appSupport)
        addTeardownBlock { chmod(support.path, 0o700) }
        for lastStep in [false, true] {
            let held = lastStep ? shown : older
            try save(held)
            let bytes = try Data(contentsOf: url)
            XCTAssertThrowsError(try SharedConfigPin.removePin(
                at: url, ifEqualTo: shown,
                whileAside: { _ in if !lastStep { chmod(support.path, 0o500) } },
                beforeRemoval: { if lastStep { chmod(support.path, 0o500) } })
            ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .pinNotRestored) }
            chmod(support.path, 0o700)
            guard case .unreadable = SharedConfigPin.read(profile: profile, appSupport: support)
            else { return XCTFail("the marker holds the workspace") }
            AtomicInstall.removeStaleStaging(
                in: support, now: Date().addingTimeInterval(3 * 86_400), scope: .workspace)
            let kept = try folderListing().map {
                try Data(contentsOf: support.appendingPathComponent($0))
            }
            XCTAssertTrue(kept.contains(bytes), "the pin is gone, last step: \(lastStep)")
        }
    }

    /// A rename keeps the pin's old modification time, which another process's staging sweep
    /// reads as a crash leftover a day old and removes.
    func testAPinTakenAsideIsNotStaleToAnotherProcessesSweep() throws {
        let shown = try firstPin()
        var older = shown
        older.notifyDetail = "older"
        try save(older)
        let url = try pinURL()
        try fileManager.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3 * 86_400)], ofItemAtPath: url.path)
        let support = try XCTUnwrap(appSupport)
        var survived = false
        XCTAssertThrowsError(try SharedConfigPin.removePin(
            at: url, ifEqualTo: shown,
            whileAside: { aside in
                underMtimeStagingClock {
                    AtomicInstall.removeStaleStaging(in: support, now: Date(), scope: .workspace)
                }
                survived = FileManager.default.fileExists(atPath: aside.path)
            }))
        XCTAssertTrue(survived)
        XCTAssertEqual(stored()?.notifyDetail, "older")
    }
}
