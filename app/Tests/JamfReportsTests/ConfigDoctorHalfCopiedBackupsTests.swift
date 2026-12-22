import XCTest

@testable import JamfReports

/// The Config Doctor row for the hidden half-copied backup folders and the toast its Move click
/// ends with; the folders and the move itself are `HalfCopiedBackupsTests`.
final class ConfigDoctorHalfCopiedBackupsTests: XCTestCase {
    private var root: URL!
    private let profile = "OnPrem"
    private let fm = FileManager.default
    private var later: Date { Date().addingTimeInterval(2 * 3600) }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory
            .appendingPathComponent("jrc-half-row-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fm.removeItem(at: root)
    }

    private var backups: URL {
        root.appendingPathComponent(profile).appendingPathComponent("backups", isDirectory: true)
    }

    @discardableResult
    private func halfCopy(_ base: String, files: [String: String] = ["manifest.json": "{}"]) throws
        -> String
    {
        let hidden = ".\(base).tmp-\(UUID().uuidString)"
        let folder = backups.appendingPathComponent(hidden, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (file, text) in files {
            try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return hidden
    }

    func testNoRowWhenThereAreNoHalfCopies() {
        XCTAssertTrue(ConfigDoctorService.halfCopiedBackupRows(profile: profile, now: later).isEmpty)
    }

    func testTheRowNamesTheFoldersCarriesTheListAndIsOnlyASuggestion() throws {
        let first = try halfCopy("scheduled-1", files: ["a": "12345"])
        let rows = ConfigDoctorService.halfCopiedBackupRows(profile: profile, now: later)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(row.id, "workspace.half_copied_backups")
        XCTAssertEqual(row.severity, .suggest, "not a warning: the warning count stays as it was")
        XCTAssertTrue(row.detail.contains("1 hidden folder"))
        XCTAssertTrue(row.detail.contains(first))
        guard case .moveHalfCopiedBackups(let named, let shown)? = row.action else {
            return XCTFail("no action")
        }
        XCTAssertEqual(named, profile)
        XCTAssertEqual(shown.folders.map(\.name), [first])
    }

    func testALongListIsCountedPastTheNamesShown() throws {
        for index in 0..<(ConfigDoctorService.halfCopyNamesShown + 3) {
            try halfCopy("scheduled-\(String(format: "%02d", index))")
        }
        let row = try XCTUnwrap(
            ConfigDoctorService.halfCopiedBackupRows(profile: profile, now: later).first)
        XCTAssertTrue(row.detail.contains("\(ConfigDoctorService.halfCopyNamesShown + 3) hidden folders"))
        XCTAssertTrue(row.detail.contains("and 3 more"))
    }

    func testTheToastSaysOnlyWhatTheResultShows() {
        let destination = root.appendingPathComponent("team-half-copies-20261221-120000")
        let all = HalfCopiedBackups.Moved(moved: ["a", "b"], stayed: [], destination: destination)
        XCTAssertEqual(
            AuditView.halfCopyToast(all, of: 2).message,
            "Moved 2 folders into team-half-copies-20261221-120000 in the merged folder")
        let some = HalfCopiedBackups.Moved(
            moved: ["a"], stayed: [.init(name: "b", reason: "it is on another volume")],
            destination: destination)
        let toast = AuditView.halfCopyToast(some, of: 2)
        XCTAssertEqual(
            toast.message,
            "Moved 1 of 2 folders into team-half-copies-20261221-120000 in the merged folder. "
                + "Stayed where it was: b (it is on another volume)")
        XCTAssertEqual(toast.style, .warning)
        let many = HalfCopiedBackups.Moved(
            moved: [], stayed: [.init(name: "a", reason: "x"), .init(name: "b", reason: "y")],
            destination: destination)
        XCTAssertTrue(AuditView.halfCopyToast(many, of: 2).message
            .hasSuffix("2 stayed where they were, starting with a (x)"))
    }

    func testTheDialogTitleCarriesTheCountAndSizeAndTheMessageSaysNothingIsDeleted() {
        let one = HalfCopiedBackups.Found(folders: [.init(name: ".a.tmp-1", bytes: 2048, changed: Date())])
        XCTAssertTrue(AuditView.halfCopyTitle(one).hasPrefix("Move 1 hidden folder ("))
        let unknown = HalfCopiedBackups.Found(folders: [
            .init(name: ".a.tmp-1", bytes: nil, changed: Date()),
            .init(name: ".b.tmp-2", bytes: 1, changed: Date())])
        XCTAssertEqual(AuditView.halfCopyTitle(unknown), "Move 2 hidden folders to the merged folder?")
        XCTAssertTrue(AuditView.halfCopyMessage.hasPrefix("Nothing is deleted."))
    }
}
