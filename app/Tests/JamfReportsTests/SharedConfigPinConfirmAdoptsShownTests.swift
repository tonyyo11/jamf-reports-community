import XCTest
@testable import JamfReports

/// A Confirm for one row takes that row's value, and nothing else the person did not see. A pin
/// that lacks keys (an upgrade whose save failed lists them as "(pin not saved)") must not take
/// every missing key at the click: a key the file changed after the rows were drawn would be
/// pinned at a value nobody was shown.
final class SharedConfigPinConfirmAdoptsShownTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "pinadopt"
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-pinadopt-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        // Not `.app-support`: that is the app's own folder under a test root, and any call to
        // `AppSupport.directory()` sets its mode again, which undoes a lock on it.
        appSupport = root.appendingPathComponent("support", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let root = root!
        let support = appSupport!
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: support.path)
            try? FileManager.default.removeItem(at: root)
        }
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
    }

    private func write(history: String, snapshots: String = "snapshots") throws {
        try """
        shared_workspace:
          enabled: true
        profiles:
          jamf_pro: \(profile)
        charts:
          historical_csv_dir: "\(snapshots)"
        html:
          history_file: "\(history)"
        """.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func check(persist: Bool = true) -> SharedConfigPin.Check {
        SharedConfigPin.check(profile: profile, appSupport: appSupport, persist: persist)
    }

    private func stored() -> SharedConfigPin? {
        SharedConfigPin.load(profile: profile, appSupport: appSupport)
    }

    /// A pin written for the config as it is now, minus the two keys: an older pin.
    private func saveAnOlderPin(without keys: [SharedConfigPin.Key]) throws {
        var pin = try XCTUnwrap(check(persist: false).pinned)
        pin.pinnedKeys.removeAll { name in keys.contains { $0.rawValue == name } }
        try SharedConfigPin.save(pin, profile: profile, appSupport: appSupport)
    }

    private func lock() throws {
        try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: appSupport.path)
        try XCTSkipIf(
            fileManager.isWritableFile(atPath: appSupport.path), "the folder stayed writable")
    }

    private func unlock() throws {
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: appSupport.path)
    }

    /// Rows for two keys the upgrade could not save; the file's second one changes after the
    /// rows were drawn; the Confirm is for the first row only.
    func testAConfirmOnOneNotSavedRowDoesNotTakeAnotherKeyAtAValueNobodySawShown() throws {
        try write(history: "history-1.json")
        try saveAnOlderPin(without: [.historicalDir, .htmlHistoryFile])
        try lock()
        let shown = check().drifts
        let first = try XCTUnwrap(shown.first { $0.key == .historicalDir })
        XCTAssertTrue(shown.contains { $0.key == .htmlHistoryFile }, "\(shown.map(\.key))")
        try unlock()
        try write(history: "history-2.json")

        try SharedConfigPin.confirm(
            profile: profile, drifts: [first], appSupport: appSupport)

        let pin = try XCTUnwrap(stored())
        XCTAssertTrue(pin.pinnedKeys.contains(SharedConfigPin.Key.historicalDir.rawValue))
        XCTAssertFalse(
            pin.pinnedKeys.contains(SharedConfigPin.Key.htmlHistoryFile.rawValue),
            "the history file changed after the rows were drawn and nobody confirmed it")
        XCTAssertNotEqual(pin.htmlHistoryFile, "history-2.json")
    }

    /// The same Confirm when the second key did not change: it is still not part of it, and it
    /// is shown again on the next look as the first sight of that key.
    func testTheKeyLeftOutIsAdoptedByTheNextLookAtItsFirstSight() throws {
        try write(history: "history-1.json")
        try saveAnOlderPin(without: [.historicalDir, .htmlHistoryFile])
        try lock()
        let shown = check().drifts
        let first = try XCTUnwrap(shown.first { $0.key == .historicalDir })
        try unlock()
        try SharedConfigPin.confirm(profile: profile, drifts: [first], appSupport: appSupport)
        XCTAssertFalse(
            try XCTUnwrap(stored()).pinnedKeys.contains(SharedConfigPin.Key.htmlHistoryFile.rawValue))
        let next = check()
        XCTAssertTrue(
            try XCTUnwrap(stored()).pinnedKeys.contains(SharedConfigPin.Key.htmlHistoryFile.rawValue))
        XCTAssertTrue(next.drifts.isEmpty, "\(next.drifts)")
    }

    /// Both rows confirmed after one of them went stale: the stale one is not taken.
    func testAConfirmOfARowWhoseValueChangedDoesNotAdoptItsKey() throws {
        try write(history: "history-1.json")
        try saveAnOlderPin(without: [.historicalDir, .htmlHistoryFile])
        try lock()
        let shown = check().drifts
        XCTAssertEqual(shown.map(\.key), [.historicalDir, .htmlHistoryFile])
        try unlock()
        try write(history: "history-2.json")
        try SharedConfigPin.confirm(profile: profile, drifts: shown, appSupport: appSupport)
        let pin = try XCTUnwrap(stored())
        XCTAssertTrue(pin.pinnedKeys.contains(SharedConfigPin.Key.historicalDir.rawValue))
        XCTAssertFalse(pin.pinnedKeys.contains(SharedConfigPin.Key.htmlHistoryFile.rawValue))
    }

    /// A pin from before the product was recorded takes the one config.yaml names only in a
    /// Confirm that showed it.
    func testAConfirmTakesTheProductOnlyWhenItsRowWasShown() throws {
        try write(history: "history-1.json")
        let named = try XCTUnwrap(check(persist: false).pinned).product
        XCTAssertFalse(named.isEmpty, "the file names a product")
        for confirmsProduct in [false, true] {
            var older = try XCTUnwrap(check(persist: false).pinned)
            older.product = ""
            older.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.historicalDir.rawValue }
            try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
            try lock()
            let shown = check().drifts
            XCTAssertEqual(Set(shown.map(\.key)), [.historicalDir, .product])
            try unlock()
            try SharedConfigPin.confirm(
                profile: profile,
                drifts: shown.filter { confirmsProduct || $0.key == .historicalDir },
                appSupport: appSupport)
            XCTAssertEqual(try XCTUnwrap(stored()).product, confirmsProduct ? named : "")
        }
    }

    /// Every row shown and confirmed together still takes every one of them.
    func testConfirmingEveryNotSavedRowTakesEveryKey() throws {
        try write(history: "history-1.json")
        try saveAnOlderPin(without: [.historicalDir, .htmlHistoryFile])
        try lock()
        let shown = check().drifts
        try unlock()
        try SharedConfigPin.confirm(profile: profile, drifts: shown, appSupport: appSupport)
        let pin = try XCTUnwrap(stored())
        XCTAssertTrue(pin.pinnedKeys.contains(SharedConfigPin.Key.historicalDir.rawValue))
        XCTAssertTrue(pin.pinnedKeys.contains(SharedConfigPin.Key.htmlHistoryFile.rawValue))
        XCTAssertEqual(pin.htmlHistoryFile, "history-1.json")
    }
}
