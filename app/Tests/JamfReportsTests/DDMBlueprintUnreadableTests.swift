import XCTest
@testable import JamfReports

/// A DDM Blueprints read that did not happen (a refused data folder, a linked kind folder, a
/// damaged file) is not "no snapshots yet": the loader says so in `loadError` and the screen's
/// state machine routes it to the error card, or to a banner over the rows that did read
/// (review checklist class 16; `ComplianceBenchmarksUnreadableTests` is the model).
@MainActor
final class DDMBlueprintUnreadableTests: XCTestCase {
    private let profile = "unreadableddmprof"

    private struct Fixture {
        let dataDir: URL
        var blueprintsDir: URL {
            dataDir.appendingPathComponent("blueprint-status", isDirectory: true)
        }
        var declarationsDir: URL {
            dataDir.appendingPathComponent("ddm-status", isDirectory: true)
        }
        let blueprints: URL
        let declarations: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadableDDM-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  data_dir: \"\(dataDir)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let at = Date().addingTimeInterval(-3600)
        let blueprints = try GoldenFleetWorkspace.writeSnapshot(
            kind: "blueprint-status", dataDir: data, at: at,
            rows: [["name": "Baseline", "state": "DEPLOYED", "scope": 10, "steps": 2,
                    "succeeded": 9, "failed": 1, "pending": 0]])
        let declarations = try GoldenFleetWorkspace.writeSnapshot(
            kind: "ddm-status", dataDir: data, at: at,
            rows: [["source": "Baseline", "type": "blueprint", "declarations": 2, "devices": 10,
                    "successful": 9, "unsuccessful": 1]])
        return Fixture(dataDir: data, blueprints: blueprints, declarations: declarations)
    }

    /// The screen's decision for a snapshot, with no per-device data (the Platform read alone).
    private func state(_ snapshot: DDMBlueprintService.Snapshot, platform: Bool = true)
        -> DDMBlueprintView.LockState {
        DDMBlueprintView.decideLockState(
            isDemoMode: false, platformAvailable: platform,
            hasPlatformData: snapshot.totalBlueprints > 0 || snapshot.totalDeclarationSources > 0,
            hasDeviceData: false, ddmEnabledCount: 0, hasDeviceSnapshot: false,
            platformUnreadable: snapshot.loadError != nil)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let snapshot = DDMBlueprintService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.totalBlueprints, 1)
        XCTAssertEqual(snapshot.totalDeclarationSources, 1)
        XCTAssertEqual(state(snapshot), .unlockedWithData)
    }

    func testNothingCollectedIsStillNoSnapshotsYet() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.blueprintsDir)
        try FileManager.default.removeItem(at: made.declarationsDir)
        let snapshot = DDMBlueprintService.load(profile: profile)
        XCTAssertEqual(snapshot, .empty)
        XCTAssertEqual(state(snapshot), .unlockedNoData)
        XCTAssertEqual(DDMBlueprintService.load(profile: "noworkspaceddm"), .empty)
    }

    func testARefusedDataFolderIsAFailureNotNoSnapshotsYet() throws {
        _ = try fixture(dataDir: "/etc")
        let snapshot = DDMBlueprintService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertEqual(state(snapshot), .unreadable)
    }

    func testALinkedKindFolderIsAFailureAndTheOtherKindStillReads() throws {
        let made = try fixture()
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.blueprintsDir, to: real)
        try FileManager.default.createSymbolicLink(
            at: made.blueprintsDir, withDestinationURL: real)
        let snapshot = DDMBlueprintService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertTrue(snapshot.blueprints.isEmpty, "the linked folder is not read")
        XCTAssertEqual(snapshot.unreadableKinds, ["blueprint-status"])
        XCTAssertEqual(snapshot.totalDeclarationSources, 1, "the other kind folder still is")
        XCTAssertEqual(state(snapshot), .unlockedWithData)
    }

    func testBothKindFoldersLinkedLeavesTheErrorCard() throws {
        let made = try fixture()
        let elsewhere = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for dir in [made.blueprintsDir, made.declarationsDir] {
            try FileManager.default.removeItem(at: dir)
            try FileManager.default.createSymbolicLink(at: dir, withDestinationURL: elsewhere)
        }
        let snapshot = DDMBlueprintService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertEqual(state(snapshot), .unreadable)
    }

    /// A file that is there and does not decode names itself; the other file's rows still show.
    func testADamagedFileNamesItselfAndKeepsTheOtherFilesRows() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.blueprints)
        let snapshot = DDMBlueprintService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.blueprints.lastPathComponent))
        XCTAssertEqual(snapshot.unreadableKinds, ["blueprint-status"])
        XCTAssertTrue(snapshot.blueprints.isEmpty)
        XCTAssertEqual(snapshot.totalDeclarationSources, 1)
        XCTAssertEqual(state(snapshot), .unlockedWithData, "what was read still shows")
        XCTAssertTrue(DDMBlueprintService.text(for: snapshot.loadError ?? .unreadable)
            .contains(made.blueprints.lastPathComponent))
    }

    /// A kind that was never collected beside a damaged one is empty, not unread: only the
    /// damaged half's cards are left out.
    func testAnUncollectedHalfBesideADamagedOneIsNotUnread() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.blueprints)
        try FileManager.default.removeItem(at: made.declarations)
        let snapshot = DDMBlueprintService.load(profile: profile)
        XCTAssertEqual(snapshot.unreadableKinds, ["blueprint-status"])
        XCTAssertFalse(snapshot.unreadableKinds.contains("ddm-status"))
    }

    func testBothFilesDamagedLeavesTheErrorCardNotAnEmptyOne() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.blueprints)
        try Data("{ not json".utf8).write(to: made.declarations)
        XCTAssertEqual(state(DDMBlueprintService.load(profile: profile)), .unreadable)
    }

    /// The file name comes from a folder a peer can write; the sentence shows it as display
    /// text, with no control character in it.
    func testADamagedFilesNameIsShownAsDisplayText() throws {
        let made = try fixture()
        let url = made.blueprintsDir.appendingPathComponent("blueprint-status_1\u{1B}[31m.json")
        try Data("{ not json".utf8).write(to: url)
        let snapshot = DDMBlueprintService.load(blueprintsURL: url, declarationsURL: nil)
        guard case .damaged(let shown)? = snapshot.loadError else {
            return XCTFail("a damaged file names itself: \(String(describing: snapshot.loadError))")
        }
        XCTAssertFalse(shown.unicodeScalars.contains { $0.value < 0x20 }, shown)
        XCTAssertTrue(shown.hasPrefix("blueprint-status_1"), shown)
    }

    // MARK: State machine

    /// Without a Platform profile the blueprint read is not asked for: a snapshot left from an
    /// earlier Platform profile that cannot be read changes nothing, and the gate stands.
    func testWithoutAPlatformProfileABlueprintFailureChangesNothing() {
        let failed = DDMBlueprintService.Snapshot.failed(.folderNotUsed)
        XCTAssertEqual(state(failed, platform: false), .locked)
    }

    func testDemoModeIsNeverUnreadable() {
        XCTAssertEqual(
            DDMBlueprintView.decideLockState(
                isDemoMode: true, platformAvailable: false, hasPlatformData: false,
                hasDeviceData: false, ddmEnabledCount: 0, hasDeviceSnapshot: false,
                platformUnreadable: true),
            .unlockedNoData)
    }

    /// The per-device scan unlocks the screen on any profile, so a failed blueprint read leaves
    /// it up (its banner says what is missing) rather than taking the screen away.
    func testADeviceScanKeepsTheScreenUpBesideAFailedBlueprintRead() {
        XCTAssertEqual(
            DDMBlueprintView.decideLockState(
                isDemoMode: false, platformAvailable: true, hasPlatformData: false,
                hasDeviceData: true, ddmEnabledCount: 0, hasDeviceSnapshot: true,
                platformUnreadable: true),
            .unlockedWithData)
    }

    func testEveryFailureHasASentenceThatNamesTheBlueprintSnapshot() {
        let cases: [PostureReadFailure] = [
            .configUnreadable, .folderNotUsed, .damaged("blueprint-status_1.json"), .unreadable,
        ]
        for failure in cases {
            let text = DDMBlueprintService.text(for: failure)
            XCTAssertTrue(text.contains("blueprint snapshot"), text)
        }
    }
}
