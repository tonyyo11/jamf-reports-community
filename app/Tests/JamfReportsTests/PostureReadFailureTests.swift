import XCTest
@testable import JamfReports

/// A posture screen that could not read its snapshot says why in a case, not a sentence: the
/// error card offers "Re-run collection" by the case, and the sentence names config.yaml when
/// config.yaml is what failed, not `jamf_cli.data_dir` (which it never got to read).
@MainActor
final class PostureReadFailureTests: XCTestCase {
    private let profile = "posturefailureprof"

    /// A workspace whose config.yaml holds `config`.
    private func workspace(config: Data) throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-PostureFailure-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let folder = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try config.write(to: folder.appendingPathComponent("config.yaml"))
        let data = folder.appendingPathComponent("jamf-cli-data", isDirectory: true)
        _ = try GoldenFleetWorkspace.writeSnapshot(
            kind: "security", dataDir: data, at: Date().addingTimeInterval(-3600),
            rows: GoldenFleetWorkspace.securitySummaryPayload(
                total: 10, filevault: 9, sip: 10, firewall: 8, gatekeeper: 10))
    }

    /// `dataDir(for:)` itself falls back to the default folder for a config.yaml the shared-config
    /// pin could not read (it fails closed rather than throwing), so a refusal that is about
    /// config.yaml is reached only when the read fails after that check; the case and its
    /// sentence are pinned here, not through a file.
    func testAConfigThatCannotBeReadIsNotBlamedOnTheDataFolder() {
        XCTAssertEqual(PostureReadFailure(.configUnreadable), .configUnreadable)
        XCTAssertEqual(PostureReadFailure(.folderNotUsed), .folderNotUsed)
        for text in [SecurityPostureService.text(for: .configUnreadable),
                     CompliancePostureService.text(for: .configUnreadable)] {
            XCTAssertTrue(text.contains("config.yaml"), text)
            XCTAssertFalse(text.contains("data_dir"), text)
        }
    }

    func testAFeedThatCannotBeReadIsNotReadAsNoneCached() throws {
        try workspace(config: Data())
        XCTAssertFalse(SecurityPostureService.load(profile: profile).exposureUnreadable)
        let data = try XCTUnwrap(WorkspacePaths.dataDirOrLog(for: profile, category: .ui))
        let sofa = data.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofa, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: sofa.appendingPathComponent("macos_data_feed.json"))
        let snapshot = SecurityPostureService.load(profile: profile)
        XCTAssertNil(snapshot.exposure)
        XCTAssertTrue(snapshot.exposureUnreadable)
    }

    /// Jamf's "Unknown" rows are left out of the version chart, not out of the Macs not judged.
    func testAMacWithNoReportedVersionIsCountedAsNotJudged() throws {
        try workspace(config: Data())
        let data = try XCTUnwrap(WorkspacePaths.dataDirOrLog(for: profile, category: .ui))
        var rows = GoldenFleetWorkspace.securitySummaryPayload(
            total: 10, filevault: 9, sip: 10, firewall: 8, gatekeeper: 10)
        rows.append(["section": "os_version", "os_version": "15.7.7", "count": 9, "pct": "90%"])
        rows.append(["section": "os_version", "os_version": "Unknown", "count": 1, "pct": "10%"])
        _ = try GoldenFleetWorkspace.writeSnapshot(
            kind: "security", dataDir: data, at: Date(), rows: rows)
        let sofa = data.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofa, withIntermediateDirectories: true)
        let feed = #"{"OSVersions": [{"SecurityReleases": [{"ProductVersion": "15.7.7", "#
            + #""ReleaseDate": "2026-05-11T00:00:00Z", "ActivelyExploitedCVEs": []}]}]}"#
        try Data(feed.utf8).write(to: sofa.appendingPathComponent("macos_data_feed.json"))
        let exposure = try XCTUnwrap(SecurityPostureService.load(profile: profile).exposure)
        XCTAssertEqual(exposure.judgedMacs, 9)
        XCTAssertEqual(exposure.unlistedMacs, 1)
    }

    func testAFolderTheAppRefusesStillNamesTheDataFolder() throws {
        try workspace(config: Data("jamf_cli:\n  data_dir: \"/etc\"\n".utf8))
        XCTAssertEqual(SecurityPostureService.load(profile: profile).loadError, .folderNotUsed)
        XCTAssertEqual(CompliancePostureService.load(profile: profile).loadError, .folderNotUsed)
        XCTAssertTrue(SecurityPostureService.text(for: .folderNotUsed).contains("data_dir"))
        XCTAssertTrue(CompliancePostureService.text(for: .folderNotUsed).contains("data_dir"))
    }

    /// Re-running collection fixes a file that is damaged, not a folder the app refuses to use or
    /// a config.yaml it cannot read (collecting needs it too).
    func testTheRerunHintFollowsTheCase() {
        for failure: PostureReadFailure in [.configUnreadable, .folderNotUsed] {
            XCTAssertNil(failure.remedyTab, "\(failure)")
        }
        for failure: PostureReadFailure in [.damaged("a.json may be corrupt"), .unreadable] {
            XCTAssertEqual(failure.remedyTab, .sources, "\(failure)")
        }
    }

    /// The same split `refusal(of:)` words for the Audit and check lines: only the four
    /// path-rule errors are about the folder, anything else is config.yaml.
    func testTheRefusalKindAgreesWithTheRefusalText() {
        let url = URL(fileURLWithPath: "/etc")
        let aboutTheFolder: [Error] = [
            WorkspacePaths.PathError.disallowedAbsolutePath(url),
            WorkspacePaths.PathError.worldReadableFolder(url),
            WorkspacePaths.PathError.resolutionEscaped("../x", url),
            WorkspacePaths.PathError.symlinkedSubfolder("backups"),
        ]
        let aboutTheConfig: [Error] = [
            WorkspacePaths.PathError.configReadError(url, CocoaError(.fileReadNoSuchFile)),
            WorkspacePaths.PathError.invalidProfile("x"),
            CocoaError(.fileReadUnknown),
        ]
        let configText = WorkspacePaths.refusal(of: aboutTheConfig[0])
        for error in aboutTheFolder {
            XCTAssertEqual(WorkspacePaths.dataDirRefusalKind(error), .folderNotUsed, "\(error)")
            XCTAssertNotEqual(WorkspacePaths.refusal(of: error), configText, "\(error)")
        }
        for error in aboutTheConfig {
            XCTAssertEqual(WorkspacePaths.dataDirRefusalKind(error), .configUnreadable, "\(error)")
            XCTAssertEqual(WorkspacePaths.refusal(of: error), configText, "\(error)")
        }
    }

    /// The Sources screen's cache path says the same thing the posture screens do.
    func testTheDataFolderSentenceNamesTheCauseToo() {
        XCTAssertTrue(
            SourcesView.dataFolderNotUsedText(.configUnreadable).contains("config.yaml"))
        XCTAssertTrue(SourcesView.dataFolderNotUsedText(.folderNotUsed).contains("data_dir"))
    }
}
