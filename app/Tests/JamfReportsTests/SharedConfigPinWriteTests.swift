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
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        try """
        shared_workspace:
          enabled: true
        notify:
          enabled: true
          url: "https://hooks.example.com/a"
        """.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
    }

    private func firstPin() throws -> SharedConfigPin {
        try XCTUnwrap(
            SharedConfigPin.check(profile: profile, appSupport: appSupport, persist: false).pinned)
    }

    private func pinURL() throws -> URL {
        try XCTUnwrap(SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
    }

    private func folderListing() throws -> [String] {
        try fileManager.contentsOfDirectory(atPath: appSupport.path).sorted()
    }

    // MARK: Creating

    func testASavedPinIsOwnerOnlyAndLeavesNothingElseInTheFolder() throws {
        try SharedConfigPin.save(try firstPin(), profile: profile, appSupport: appSupport)
        let url = try pinURL()
        let mode = try fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try folderListing(), [url.lastPathComponent])
    }

    /// A file created with the process default and narrowed afterwards is readable in between,
    /// and stays so when the narrowing fails. The text is the only way to see that here.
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
        XCTAssertEqual(
            SharedConfigPin.load(profile: profile, appSupport: appSupport)?.notifyDetail, "first")
        XCTAssertEqual(try folderListing(), [try pinURL().lastPathComponent])
    }

    func testOverlappingFirstPinsLeaveExactlyOneWinner() throws {
        let base = try firstPin()
        let profile = profile
        let support = try XCTUnwrap(appSupport)
        let wins = OSAllocatedUnfairLock(initialState: [String]())
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            var pin = base
            pin.notifyDetail = "detail-\(index)"
            if (try? SharedConfigPin.saveFirst(pin, profile: profile, appSupport: support)) != nil {
                wins.withLock { $0.append("detail-\(index)") }
            }
        }
        let winners = wins.withLock { $0 }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(
            SharedConfigPin.load(profile: profile, appSupport: support)?.notifyDetail,
            winners.first)
    }

    /// Looks that overlap before any pin exists all end on the one pin that got written, and
    /// none reports that it could not pin.
    func testOverlappingFirstSightsAllUseTheOnePin() throws {
        let profile = profile
        let support = try XCTUnwrap(appSupport)
        let notes = OSAllocatedUnfairLock(initialState: [String]())
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            let result = SharedConfigPin.check(profile: profile, appSupport: support)
            notes.withLock { $0 += result.notes }
        }
        XCTAssertEqual(notes.withLock { $0 }, [])
        XCTAssertNotNil(SharedConfigPin.load(profile: profile, appSupport: support))
        XCTAssertEqual(try folderListing(), [try pinURL().lastPathComponent])
    }

    /// Something at the pin's path that reads as no pin must end in a note, not a second look.
    func testALinkAtThePinsPathEndsInANoteInsteadOfLooping() throws {
        let url = try pinURL()
        try fileManager.createSymbolicLink(
            at: url, withDestinationURL: root.appendingPathComponent("nowhere"))
        let result = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertEqual(result.notes.count, 1)
        XCTAssertTrue(
            result.notes.first?.hasPrefix("[warn] shared config could not be pinned") == true)
    }

    // MARK: Stopping

    func testAStopRemovesThePinItWasShownAndLeavesNothingBehind() throws {
        let pin = try firstPin()
        try SharedConfigPin.save(pin, profile: profile, appSupport: appSupport)
        try SharedConfigPin.removePin(at: try pinURL(), ifEqualTo: pin)
        XCTAssertEqual(try folderListing(), [])
    }

    func testAStopLeavesAPinThatChangedSinceItWasShown() throws {
        let shown = try firstPin()
        var newer = shown
        newer.notifyDetail = "newer"
        try SharedConfigPin.save(newer, profile: profile, appSupport: appSupport)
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

    func testAStopForAPinThatIsGoneSaysNoPinIsHeld() throws {
        let url = try pinURL()
        XCTAssertThrowsError(try SharedConfigPin.removePin(at: url, ifEqualTo: firstPin())) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .notPinned)
        }
    }
}
