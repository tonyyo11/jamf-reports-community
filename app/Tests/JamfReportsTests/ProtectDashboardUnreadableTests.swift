import XCTest
@testable import JamfReports

/// A Jamf Protect read of a data folder the path rules refuse is not "Jamf Protect is not
/// connected" or "no Protect data yet": the loader says so in `loadError`, and the screen shows
/// the error card (review checklist class 16). A kind folder that is a link, and a file that
/// does not read or decode, were already `unreadableKinds` (`BoundedReadsTests`); the split is
/// pinned here so the two cannot report one fault twice.
@MainActor
final class ProtectDashboardUnreadableTests: XCTestCase {
    private let profile = "unreadableprotectprof"

    private struct Fixture {
        let dataDir: URL
        var computersDir: URL {
            dataDir.appendingPathComponent("protect-computers", isDirectory: true)
        }
        let computers: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadableProtect-\(UUID().uuidString)", isDirectory: true)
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
        let computers = try GoldenFleetWorkspace.writeSnapshot(
            kind: "protect-computers", dataDir: data, at: Date().addingTimeInterval(-3600),
            rows: [["uuid": "U-1", "hostName": "mac-1", "serial": "S1"]])
        return Fixture(dataDir: data, computers: computers)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let snapshot = ProtectDashboardService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.totalComputers, 1)
    }

    func testNothingCollectedIsStillNoProtectData() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.computersDir)
        let snapshot = ProtectDashboardService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertFalse(snapshot.isDetected)
        // The loader always reads the folders under a data folder, so a Mac with no workspace
        // of that name is no data and no failure, not the `.empty` constant.
        let none = ProtectDashboardService.load(profile: "noworkspaceprotect")
        XCTAssertNil(none.loadError)
        XCTAssertFalse(none.isDetected)
        XCTAssertTrue(none.unreadableKinds.isEmpty)
    }

    func testARefusedDataFolderIsAFailureNotNoProtectData() throws {
        _ = try fixture(dataDir: "/etc")
        let snapshot = ProtectDashboardService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertFalse(snapshot.isDetected)
        XCTAssertNotEqual(snapshot, .empty, "a refusal is not the empty snapshot")
    }

    /// A linked kind folder is reported once, as an unreadable kind with its own banner; it is
    /// not also a data-folder failure.
    func testALinkedKindFolderStaysAnUnreadableKindAndIsNotAlsoAFolderFailure() throws {
        let made = try fixture()
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.computersDir, to: real)
        try FileManager.default.createSymbolicLink(
            at: made.computersDir, withDestinationURL: real)
        let snapshot = ProtectDashboardService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.unreadableKinds, ["protect-computers"])
        XCTAssertFalse(snapshot.isDetected)
    }

    /// A refused folder has no snapshot date, which reads as "never fetched": the banner that
    /// says so, with a Collect button, must not sit over the card that says why.
    func testNoFreshnessBannerBesideAFailedRead() {
        let failed = ProtectDashboardService.Snapshot.failed(.folderNotUsed)
        XCTAssertFalse(ProtectView.showsFreshness(failed, connected: true, demoMode: false))
        XCTAssertTrue(ProtectView.showsFreshness(.empty, connected: true, demoMode: false))
        XCTAssertFalse(ProtectView.showsFreshness(.empty, connected: false, demoMode: false))
        XCTAssertFalse(ProtectView.showsFreshness(.empty, connected: true, demoMode: true))
    }

    func testEveryFailureHasASentenceThatNamesTheProtectSnapshot() {
        let cases: [PostureReadFailure] = [
            .configUnreadable, .folderNotUsed, .damaged("protect-computers_2026-12-20.json"),
            .unreadable,
        ]
        for failure in cases {
            let text = ProtectDashboardService.text(for: failure)
            XCTAssertTrue(text.contains("Jamf Protect snapshot"), text)
        }
    }
}
