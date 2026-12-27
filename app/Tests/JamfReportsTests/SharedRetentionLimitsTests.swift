import XCTest
@testable import JamfReports

/// A Mac that confirmed `retention.mode: delete` confirmed the limits with it: other limits in the
/// shared config.yaml delete nothing here until a Confirm.
final class SharedRetentionLimitsTests: XCTestCase {
    private typealias Pin = SharedConfigPin
    private let profile = "limits"
    private let entry = "retention.limits"
    private let fileManager = FileManager.default
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var workspace: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-limits-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        chflags(store.deletingLastPathComponent().path, 0)
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
    }

    private var store: URL {
        Pin.storeURL(workspace: profile, appSupport: AppSupport.directory()) ?? root
    }

    private func write(_ limits: String, mode: String = "delete", output: String = "") throws {
        try """
        shared_workspace:
          enabled: true
        output:
          output_dir: "\(output)"
        retention:
          enabled: true
          mode: \(mode)
        \(limits.split(separator: ",").map { "  " + $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n"))
        """.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func drifts() -> [Pin.Drift] { Pin.check(profile: profile).drifts }

    private func confirm() throws { try Pin.confirm(profile: profile, drifts: drifts()) }

    /// This Mac's record with `edit` made to its JSON, as another version of the app saves it.
    private func editRecord(_ edit: (inout [String: Any]) -> Void) throws {
        var record = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [String: Any])
        edit(&record)
        try JSONSerialization.data(withJSONObject: record).write(to: store)
    }

    /// The record as 2.12 leaves it: `stripped` keeps the entry in the list, which 2.12 does.
    private func leaveRecordOfAnOlderApp(stripped: Bool) throws {
        try editRecord { record in
            record["retentionLimits"] = nil
            guard !stripped else { return }
            record["pinnedKeys"] = (record["pinnedKeys"] as? [String])?.filter { $0 != entry }
        }
    }

    /// Sweeps a folder of snapshots of these ages in days, and says which were deleted and which
    /// archived.
    private func sweep(_ ages: [Int]) throws -> (deleted: [Int], archived: [Int], log: String) {
        try? fileManager.removeItem(at: workspace.appendingPathComponent(".retention-last"))
        try? fileManager.removeItem(at: workspace.appendingPathComponent("_archive"))
        let folder = workspace.appendingPathComponent("jamf-cli-data/computers", isDirectory: true)
        try? fileManager.removeItem(at: folder)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        // The sweep ages a snapshot by the date in its name.
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd'T'HHmmss"
        func name(_ age: Int) -> String {
            let day = Date.testNoon.addingTimeInterval(Double(-age) * 86_400)
            return "computers_\(stamp.string(from: day)).json"
        }
        for age in ages {
            try "[]".write(
                to: folder.appendingPathComponent(name(age)), atomically: true, encoding: .utf8)
        }
        nonisolated(unsafe) var log: [String] = []
        SnapshotRetentionService.sweepIfDue(profile: profile, now: .testNoon) {
            log.append($0.text)
        }
        let archive = workspace.appendingPathComponent("_archive/jamf-cli-data/computers")
        func gone(_ age: Int) -> Bool {
            !fileManager.fileExists(atPath: folder.appendingPathComponent(name(age)).path)
        }
        func moved(_ age: Int) -> Bool {
            fileManager.fileExists(atPath: archive.appendingPathComponent(name(age)).path)
        }
        return (ages.filter { gone($0) && !moved($0) }, ages.filter(moved),
                log.joined(separator: "\n"))
    }

    private let held = "[warn] retention: archiving instead of deleting until retention.mode is "
        + "confirmed on this Mac (Config Doctor)"

    /// Each limit changed on a Mac that accepted `delete`: held, archived by the limits it
    /// accepted, and after one Confirm deleted by the new ones.
    func testAChangedLimitDeletesNothingUntilItIsConfirmed() throws {
        let accepted = "snapshot_keep_days: 100, snapshot_keep_count: 1"
        for (changed, afterConfirm) in [
            ("snapshot_keep_days: 10, snapshot_keep_count: 1", [50, 200]),
            ("snapshot_keep_days: 200, snapshot_keep_count: 1", []),
            ("snapshot_keep_days: 100, snapshot_keep_count: 3", []),
            ("snapshot_keep_days: 100, snapshot_keep_count: 1, include_summaries: true", [200]),
        ] {
            try? fileManager.removeItem(at: store)
            try write(accepted)
            try confirm()
            XCTAssertEqual(try sweep([1, 50, 200]).deleted, [200], "the accepted limits")

            try write(changed)
            XCTAssertEqual(drifts().map(\.key), [.retentionMode], changed)
            let waiting = try sweep([1, 50, 200])
            XCTAssertEqual(waiting.deleted, [], changed)
            XCTAssertEqual(waiting.archived, [200], "by the accepted limits: \(changed)")
            XCTAssertTrue(waiting.log.contains(held), waiting.log)

            // Put back: no question, and it deletes again.
            try write(accepted)
            XCTAssertEqual(drifts(), [], changed)
            XCTAssertEqual(try sweep([1, 50, 200]).deleted, [200])

            try write(changed)
            try confirm()
            let confirmed = try sweep([1, 50, 200])
            XCTAssertEqual(confirmed.deleted, afterConfirm, changed)
            XCTAssertFalse(confirmed.log.contains(held), confirmed.log)
        }
    }

    /// The value in hand counts too: the file can be back by the time the sweep asks.
    func testLimitsInHandThatWereNotAcceptedArchive() throws {
        try write("snapshot_keep_days: 100")
        try confirm()
        let config = RetentionConfig(
            enabled: true, mode: "delete", snapshotKeepDays: 1, snapshotKeepCount: nil,
            includeSummaries: nil, archiveDir: nil)
        let safe = Pin.effectiveRetention(config, check: Pin.check(profile: profile))
        XCTAssertEqual(safe?.resolvedMode, .archive)
        XCTAssertEqual(safe?.keepDays, 100)
    }

    /// The row says what a Confirm accepts, in the decoder's reading of what was typed.
    func testTheRowShowsTheLimits() throws {
        for (typed, shown) in [
            ("snapshot_keep_days: 30",
             "delete (older than 30 days, newest 0 of a kind kept, summaries kept)"),
            ("snapshot_keep_count: 5",
             "delete (older than 365 days, newest 5 of a kind kept, summaries kept)"),
            ("snapshot_keep_days: 0, snapshot_keep_count: 2, include_summaries: true",
             "delete (any age, newest 2 of a kind kept, summaries too)"),
            ("snapshot_keep_days: -4, snapshot_keep_count: -1",
             "delete (no limit set, so nothing is deleted, summaries kept)"),
            ("snapshot_keep_days: 90, archive_dir: 2026",
             "delete (older than 90 days, newest 0 of a kind kept, summaries kept)"),
        ] {
            try? fileManager.removeItem(at: store)
            try write(typed)
            XCTAssertEqual(drifts().map(\.current), [shown], "first sight holds delete")
            try confirm()
            XCTAssertEqual(drifts(), [])
        }
    }

    /// In `archive` nothing is deleted, so changed limits ask nothing.
    func testArchiveAsksNothing() throws {
        try write("snapshot_keep_days: 100", mode: "archive")
        XCTAssertEqual(drifts(), [])
        try write("snapshot_keep_days: 1", mode: "archive")
        XCTAssertEqual(drifts(), [])
        XCTAssertEqual(try sweep([1, 50]).archived, [50])
        try write("snapshot_keep_days: 1")
        XCTAssertEqual(drifts().map(\.key), [.retentionMode])
        XCTAssertEqual(try sweep([1, 50]).deleted, [])
    }

    /// A record from before the limits takes the file's once, with no question; a later change is
    /// held.
    func testAnOlderRecordTakesTheLimitsOnce() throws {
        try write("snapshot_keep_days: 100")
        try confirm()
        try leaveRecordOfAnOlderApp(stripped: false)
        XCTAssertEqual(drifts(), [])
        XCTAssertTrue(try XCTUnwrap(Pin.load(profile: profile, appSupport: AppSupport.directory()))
            .pinnedKeys.contains(entry))
        try write("snapshot_keep_days: 1")
        XCTAssertEqual(drifts().map(\.key), [.retentionMode])
        XCTAssertEqual(try sweep([50, 200]).deleted, [])
    }

    /// Taking the limits accepts no mode: a file that says `delete` by then is held.
    func testTakingTheLimitsAcceptsNoMode() throws {
        try write("snapshot_keep_days: 100", mode: "archive")
        XCTAssertEqual(drifts(), [])
        try leaveRecordOfAnOlderApp(stripped: false)
        try write("snapshot_keep_days: 1")
        XCTAssertEqual(drifts().map(\.key), [.retentionMode])
        XCTAssertEqual(try sweep([50, 200]).deleted, [])
    }

    /// Limits typed beside another mode were not in use here: they are not taken, and the return to
    /// `delete` asks once.
    func testLimitsBesideAnotherModeAreNotTaken() throws {
        try write("snapshot_keep_days: 100")
        try confirm()
        try leaveRecordOfAnOlderApp(stripped: false)
        try write("snapshot_keep_days: 1", mode: "archive")
        XCTAssertEqual(drifts().map(\.pinned), ["delete (limits not recorded)"])
        try write("snapshot_keep_days: 1")
        XCTAssertEqual(drifts().map(\.key), [.retentionMode])
        XCTAssertEqual(try sweep([50, 200]).deleted, [])
        try confirm()
        XCTAssertEqual(try sweep([50, 200]).deleted, [50, 200])
    }

    /// Another key of the block that the file's load reads less strictly holds nothing: the
    /// confirmed limits are the ones the sweep has.
    func testAnotherKeyOfTheBlockDoesNotHoldTheLimits() throws {
        try write("snapshot_keep_days: 100, archive_dir: 2026")
        try confirm()
        XCTAssertEqual(drifts(), [])
        XCTAssertEqual(try sweep([50, 200]).deleted, [200])
    }

    /// A limit that does not decode turns retention off; put right, it is asked about once.
    func testALimitThatDoesNotDecodeIsNoNumber() throws {
        try write("snapshot_keep_days: soon")
        XCTAssertEqual(drifts().map(\.current), ["delete (limits not recorded)"])
        try confirm()
        XCTAssertEqual(try sweep([50, 400]).deleted, [])
        try write("snapshot_keep_days: 100")
        XCTAssertEqual(drifts().map(\.key), [.retentionMode])
        XCTAssertEqual(try sweep([50, 400]).deleted, [])
    }

    /// An older app that saves the record drops the limits and keeps the list's entry: what the
    /// file holds then is not taken, and one Confirm asks. In `archive` as well, where the older
    /// app may be the one that confirms `delete`.
    func testLimitsAnOlderAppDroppedAreNotTakenAgain() throws {
        for mode in ["delete", "archive"] {
            try? fileManager.removeItem(at: store)
            try write("snapshot_keep_days: 100", mode: mode)
            try confirm()
            try leaveRecordOfAnOlderApp(stripped: true)
            try editRecord { $0["retentionMode"] = "delete" }
            try write("snapshot_keep_days: 1")
            XCTAssertEqual(drifts().map(\.pinned), ["delete (limits not recorded)"], mode)
            XCTAssertEqual(try sweep([50, 200]).deleted, [], mode)
            try confirm()
            XCTAssertEqual(try sweep([50, 200]).deleted, [50, 200], mode)
        }
    }

    /// Limits that could not be saved are held, as any key a look took and could not save.
    func testLimitsThatCannotBeSavedAreHeld() throws {
        try XCTSkipIf(getuid() == 0, "root writes anywhere")
        try write("snapshot_keep_days: 100")
        try confirm()
        try leaveRecordOfAnOlderApp(stripped: false)
        // `AppSupport.directory` puts the folder's mode back at each call, so a mode would not do.
        XCTAssertEqual(chflags(store.deletingLastPathComponent().path, UInt32(UF_IMMUTABLE)), 0)
        XCTAssertEqual(drifts().map(\.pinned), [Pin.pinNotSavedNote])
        XCTAssertEqual(try sweep([50, 200]).deleted, [])
        // The first look is the one saved once it can be.
        try write("snapshot_keep_days: 1")
        XCTAssertEqual(drifts().map(\.key), [.retentionMode])
        XCTAssertEqual(chflags(store.deletingLastPathComponent().path, 0), 0)
        XCTAssertEqual(drifts().map(\.key), [.retentionMode])
        XCTAssertEqual(try sweep([50, 200]).deleted, [])
    }

    /// Confirming another key does not take the limits.
    func testConfirmingAnotherKeyLeavesTheLimits() throws {
        try write("snapshot_keep_days: 100")
        try confirm()
        try leaveRecordOfAnOlderApp(stripped: false)
        try write("snapshot_keep_days: 100", output: "reports")
        let shown = Pin.check(profile: profile, persist: false).drifts
            .filter { $0.key == .outputDir }
        XCTAssertEqual(shown.count, 1)
        try Pin.confirm(profile: profile, drifts: shown)
        let saved = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [String: Any])
        XCTAssertNil(saved["retentionLimits"])
        XCTAssertEqual((saved["pinnedKeys"] as? [String])?.contains(entry), false)
    }
}
