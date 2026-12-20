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

    // MARK: Folder shapes

    /// A plain file where the folder should be listed as empty, so it read as nothing collected.
    func testAPlainFileNamedSecurityIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.securityDir)
        try Data("not a folder".utf8).write(to: made.securityDir)
        XCTAssertTrue(FileManager.isUnreadableSnapshotFolder(made.securityDir))
        assertBothLoadersFail("a plain file where the security folder should be")
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: profile).unread, .data)
    }

    /// A peer can replace the data folder itself with a plain file: the kind folder below it is
    /// then not missing, it cannot exist.
    func testAPlainFileWhereTheDataFolderShouldBeIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.dataDir)
        try Data("not a folder".utf8).write(to: made.dataDir)
        XCTAssertTrue(FileManager.isUnreadableSnapshotFolder(made.securityDir))
        assertBothLoadersFail("a plain file where the data folder should be")
    }

    func testASecurityFolderThatCannotBeListedIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        XCTAssertEqual(chmod(made.securityDir.path, 0o000), 0)
        addTeardownBlock { _ = chmod(made.securityDir.path, 0o755) }
        try XCTSkipIf(
            (try? FileManager.default.contentsOfDirectory(atPath: made.securityDir.path)) != nil,
            "this account can list a folder with no permissions")
        XCTAssertTrue(FileManager.isUnreadableSnapshotFolder(made.securityDir))
        assertBothLoadersFail("a security folder that cannot be listed")
    }

    func testMissingAndEmptyFoldersAreNotUnreadable() throws {
        let made = try fixture()
        let missing = made.dataDir.appendingPathComponent("never-collected", isDirectory: true)
        XCTAssertFalse(FileManager.isUnreadableSnapshotFolder(missing))
        let empty = made.dataDir.appendingPathComponent("empty-kind", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertFalse(FileManager.isUnreadableSnapshotFolder(empty))
        XCTAssertFalse(FileManager.isUnreadableSnapshotFolder(made.securityDir))
    }

    /// The error card says the read failed; a chip saying the kind was never collected beside it
    /// would contradict it.
    func testTheFreshnessChipExpectsNothingWhenTheReadFailed() {
        XCTAssertEqual(
            SecurityPostureView.expectedFreshnessKinds(.failed("could not read")), [])
        XCTAssertEqual(SecurityPostureView.expectedFreshnessKinds(.empty), ["security"])
    }

    func testNoNeverCollectedBannerOrProxyNoteBesideAFailedRead() {
        let failedSecurity = SecurityPostureService.Snapshot.failed("could not read")
        XCTAssertFalse(SecurityPostureView.showsCollectNowBanner(failedSecurity))
        XCTAssertTrue(SecurityPostureView.showsCollectNowBanner(.empty))
        let failed = CompliancePostureService.Snapshot.failed("could not read")
        XCTAssertFalse(CompliancePostureView.showsCollectNowBanner(failed))
        XCTAssertFalse(CompliancePostureView.showsProxyNote(snapshot: failed, baselinesEmpty: true))
        XCTAssertTrue(CompliancePostureView.showsProxyNote(
            snapshot: .empty, baselinesEmpty: true))
        XCTAssertFalse(CompliancePostureView.showsProxyNote(
            snapshot: .empty, baselinesEmpty: false))
    }

    /// Re-running collection cannot make the app use a folder it refuses.
    func testTheRerunHintIsNotOfferedForAFolderTheAppRefuses() {
        XCTAssertEqual(
            SecurityPostureView.errorCommands(SecurityPostureService.unreadableReason), [])
        XCTAssertEqual(
            CompliancePostureView.errorCommands(CompliancePostureService.unreadableReason), [])
        XCTAssertEqual(SecurityPostureView.errorCommands("a.json may be corrupt").count, 1)
        XCTAssertEqual(CompliancePostureView.errorCommands("a.json may be corrupt").count, 1)
    }

    func testTheScoringHeaderMakesNoClaimAboutAListItCouldNotRead() {
        XCTAssertFalse(ScoreFactorsCard.listIsKnown(ScoreFactorsSnapshot(unread: .config)))
        XCTAssertTrue(ScoreFactorsCard.listIsKnown(ScoreFactorsSnapshot(unread: .data)))
        XCTAssertTrue(ScoreFactorsCard.listIsKnown(ScoreFactorsSnapshot()))
    }
}
