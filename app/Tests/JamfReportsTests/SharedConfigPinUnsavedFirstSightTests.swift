import XCTest
import os
@testable import JamfReports

/// A first sight whose pin cannot be saved is not a first sight that happened: the next look
/// pins afresh, so a change in between would never read as drift. It is held as an unreadable
/// pin is (every key, the pin as `pinNotSavedNote`) until a pin can be written, and a Confirm
/// tries the write again.
final class SharedConfigPinUnsavedFirstSightTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "pinunsaved"
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-pinunsaved-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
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

    private func lock() throws {
        let support = try XCTUnwrap(appSupport)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: support.path)
        }
        try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: support.path)
    }

    private func unlock() throws {
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: appSupport.path)
    }

    private func check(
        persist: Bool = true, origin: SharedConfigPin.FirstSightOrigin = .person
    ) -> SharedConfigPin.Check {
        SharedConfigPin.check(
            profile: profile, appSupport: appSupport, persist: persist, origin: origin)
    }

    private func stored() -> SharedConfigPin? {
        SharedConfigPin.load(profile: profile, appSupport: appSupport)
    }

    private func notSaved(_ drift: SharedConfigPin.Drift) -> Bool {
        drift.pinned == SharedConfigPin.pinNotSavedNote && drift.pinnedIsNote
    }

    func testAFirstSightThatCannotBeSavedHoldsEveryKeyAndAdvertisesNoPin() throws {
        try lock()
        let result = check()
        XCTAssertNil(result.pinned)
        XCTAssertEqual(result.drifts.map(\.key), SharedConfigPin.Key.allCases)
        XCTAssertTrue(result.drifts.allSatisfy(notSaved), "\(result.drifts)")
        XCTAssertTrue(SharedConfigPin.Key.allCases.allSatisfy(result.awaitsConfirm))
        XCTAssertTrue(result.review.isEmpty, "nothing is in use, so nothing is listed to review")
        XCTAssertTrue(result.notes.contains { $0.contains("could not be pinned") }, "\(result.notes)")
        XCTAssertNil(stored())
    }

    /// The state is the unreadable pin's: the same keys held, the same absence of a pin, the
    /// same Confirm; only the note says which.
    func testItIsTheStateAnUnreadablePinIsInExceptForTheNote() throws {
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try Data("not json".utf8).write(to: store)
        let unreadable = check()
        try fileManager.removeItem(at: store)
        try lock()
        let unsaved = check()
        XCTAssertEqual(unsaved.drifts.map(\.key), unreadable.drifts.map(\.key))
        XCTAssertEqual(unsaved.pinned == nil, unreadable.pinned == nil)
        XCTAssertEqual(unsaved.drifts.map(\.current), unreadable.drifts.map(\.current))
        XCTAssertTrue(unreadable.drifts.allSatisfy { $0.pinned == SharedConfigPin.unreadableNote })
        XCTAssertTrue(unsaved.drifts.allSatisfy(notSaved))
    }

    func testTheHoldEndsWhenTheNextLookCanSaveThePin() throws {
        try lock()
        XCTAssertFalse(check().drifts.isEmpty)
        try unlock()
        let again = check()
        XCTAssertNotNil(again.pinned)
        XCTAssertTrue(again.drifts.isEmpty, "\(again.drifts)")
        XCTAssertNotNil(stored())
    }

    /// A look that writes nothing has no write to fail.
    func testALookThatPersistsNothingReportsNoFailure() throws {
        try lock()
        let result = check(persist: false)
        XCTAssertNotNil(result.pinned)
        XCTAssertTrue(result.drifts.isEmpty)
        XCTAssertTrue(result.notes.isEmpty)
    }

    func testAConfirmTriesTheSaveAgainAndRecordsWhatWasShown() throws {
        try lock()
        let shown = check().drifts
        XCTAssertFalse(shown.isEmpty, "the Confirm is made for what the row showed")
        XCTAssertThrowsError(
            try SharedConfigPin.confirm(profile: profile, drifts: shown, appSupport: appSupport))
        XCTAssertNil(stored())
        try unlock()
        try SharedConfigPin.confirm(profile: profile, drifts: shown, appSupport: appSupport)
        XCTAssertNotNil(stored())
        let after = check()
        XCTAssertNotNil(after.pinned)
        XCTAssertTrue(after.drifts.isEmpty, "\(after.drifts)")
    }

    /// The same class: a pin that exists and lacks a key takes that key's first sight, and the
    /// save of that is a first-sight save too.
    func testAnUpgradeThatCannotBeSavedHoldsOnlyTheKeysItAdopted() throws {
        var pin = try XCTUnwrap(check(persist: false).pinned)
        pin.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.notifyHeartbeat.rawValue }
        try SharedConfigPin.save(pin, profile: profile, appSupport: appSupport)
        try lock()
        let result = check()
        XCTAssertNotNil(result.pinned)
        XCTAssertEqual(result.drifts.map(\.key), [.notifyHeartbeat])
        XCTAssertTrue(result.drifts.allSatisfy(notSaved), "\(result.drifts)")
        XCTAssertTrue(result.notes.contains { $0.contains("could not be pinned") })
        XCTAssertEqual(stored()?.pinnedKeys, pin.pinnedKeys, "the stored pin is untouched")
    }

    /// The run's log says it once, as the unreadable config does, not "changed" for every key.
    func testTheRunLogSaysItOnceAndNotAChangePerKey() throws {
        try lock()
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        _ = SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport) { line in
            lines.withLock { $0.append(line.text) }
        }
        let logged = lines.withLock { $0 }
        XCTAssertEqual(logged.filter { $0.contains("could not be pinned") }.count, 1, "\(logged)")
        XCTAssertTrue(logged.allSatisfy { !$0.contains("shared config changed") }, "\(logged)")
    }
}
