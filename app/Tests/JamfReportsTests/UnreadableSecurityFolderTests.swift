import XCTest
@testable import JamfReports

/// A `security` folder the app refuses (a refused data folder, a linked kind folder, a newest
/// entry that is a link) is a read that did not happen. The Security Posture and Compliance
/// Posture loaders and the Scoring card say so; "no security snapshot yet" is for a folder with
/// nothing in it (review checklist class 16).
@MainActor
final class UnreadableSecurityFolderTests: XCTestCase {
    private let profile = "unreadablesecprof"

    private struct Fixture {
        let workspace: URL
        let dataDir: URL
        var securityDir: URL { dataDir.appendingPathComponent("security", isDirectory: true) }
        let snapshot: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadableSec-\(UUID().uuidString)", isDirectory: true)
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
        let snapshot = try GoldenFleetWorkspace.writeSnapshot(
            kind: "security", dataDir: data, at: Date().addingTimeInterval(-3600),
            rows: GoldenFleetWorkspace.securitySummaryPayload(
                total: 10, filevault: 9, sip: 10, firewall: 8, gatekeeper: 10))
        return Fixture(workspace: workspace, dataDir: data, snapshot: snapshot)
    }

    private func assertBothLoadersFail(_ what: String, file: StaticString = #filePath,
                                       line: UInt = #line) {
        XCTAssertNotNil(SecurityPostureService.load(profile: profile).loadError,
                        "Security Posture: \(what)", file: file, line: line)
        XCTAssertNotNil(CompliancePostureService.load(profile: profile).loadError,
                        "Compliance Posture: \(what)", file: file, line: line)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let security = SecurityPostureService.load(profile: profile)
        XCTAssertNil(security.loadError)
        XCTAssertEqual(security.totalDevices, 10)
        XCTAssertNil(CompliancePostureService.load(profile: profile).loadError)
    }

    func testNothingCollectedIsStillNoSnapshotYet() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.securityDir)
        XCTAssertEqual(SecurityPostureService.load(profile: profile), .empty)
        XCTAssertEqual(CompliancePostureService.load(profile: profile), .empty)
        XCTAssertNil(SecurityPostureService.load(profile: "noworkspaceunreadable").loadError)
    }

    func testARefusedDataFolderIsAFailureNotNothingCollected() throws {
        _ = try fixture(dataDir: "/etc")
        assertBothLoadersFail("a data_dir the path rules refuse")
    }

    func testALinkedSecurityFolderIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.securityDir, to: real)
        try FileManager.default.createSymbolicLink(at: made.securityDir, withDestinationURL: real)
        assertBothLoadersFail("a security folder that is a link")
    }

    func testANewestEntryThatIsALinkIsAFailureNotAnOlderDay() throws {
        let made = try fixture()
        let newer = made.securityDir.appendingPathComponent(
            "security_\(GoldenFleetClock.stamp(Date())).json")
        // A link that leaves the folder is dropped by the pickers, so the older day read as the
        // newest one.
        let outside = made.dataDir.appendingPathComponent("outside.json")
        try FileManager.default.copyItem(at: made.snapshot, to: outside)
        try FileManager.default.createSymbolicLink(at: newer, withDestinationURL: outside)
        assertBothLoadersFail("a newest entry that is a link out of the folder")
    }

    /// The Scoring card read the posture snapshot and never its `loadError`, so a folder the
    /// screen could not read showed "No data yet" beside the factors.
    func testTheScoringCardSaysTheDataCouldNotBeReadForAnUnreadableFolder() throws {
        let made = try fixture()
        XCTAssertNil(ScoreFactorsSnapshot.load(profile: profile).unread)
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.securityDir, to: real)
        try FileManager.default.createSymbolicLink(at: made.securityDir, withDestinationURL: real)
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: profile).unread, .data)
    }

    func testTheScoringCardSaysTheDataCouldNotBeReadForACorruptSnapshot() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.snapshot)
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: profile).unread, .data)
    }
}
