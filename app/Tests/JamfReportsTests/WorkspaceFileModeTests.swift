import Foundation
import XCTest
@testable import JamfReports

/// Files and folders the app writes in a workspace are owner-only (0600, 0700) when they are
/// written, not only after the next permission sweep.
final class WorkspaceFileModeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Modes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    func testStateFilesAndTheirFolderAreOwnerOnly() throws {
        let state = root.appendingPathComponent("jamf-cli-data/state", isDirectory: true)
        let store = StateFileStore(directory: state)
        try store.recordRun(report: "computers", at: Date())
        store.recordDuration(report: "computers", seconds: 4)
        XCTAssertEqual(try mode(state), 0o700)
        XCTAssertEqual(try mode(state.appendingPathComponent("computers.last")), 0o600)
        XCTAssertEqual(try mode(state.appendingPathComponent("computers.took")), 0o600)
    }

    func testAnAutomationMarkerIsOwnerOnly() throws {
        let url = root.appendingPathComponent("automation/.freshness-remediation-last")
        try AutomationStateFile.write(Data("2026-12-02".utf8), to: url)
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
    }

    func testAClaimTakenBeforeAnyMarkerMakesAnOwnerOnlyFolder() throws {
        let url = root.appendingPathComponent("automation/.overdue-notify-sending")
        XCTAssertTrue(try AutomationStateFile.claimExclusively(url, staleAfter: 600))
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
    }

    func testTheDailySummaryAndItsFolderAreOwnerOnly() throws {
        let url = root.appendingPathComponent("snapshots/summaries/summary_2026-12-02.json")
        let summary = try JSONDecoder().decode(
            DailySummary.self,
            from: Data(#"{"date":"2026-12-02","totalDevices":1,"source":"jamf-cli"}"#.utf8))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(ReportEngine.writeSummaryFile(summary, to: url, onLine: nil))
        XCTAssertEqual(try mode(url), 0o600)
    }

    func testTheSiteScopeStateFolderIsOwnerOnly() throws {
        let state = root.appendingPathComponent("jamf-cli-data/state", isDirectory: true)
        try SiteScopeRecord(scope: .unknown, collectedAt: Date(), profile: "p")
            .save(stateDir: state)
        XCTAssertEqual(try mode(state), 0o700)
    }

    /// The report archive inside the workspace is owner-only; one outside it keeps the default.
    func testTheReportArchiveIsOwnerOnlyOnlyInsideTheWorkspace() throws {
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let workspace = root.appendingPathComponent("modes", isDirectory: true)
        let reports = workspace.appendingPathComponent("Generated Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let engine = ReportEngine(
            config: try ConfigLoader.loadFromString("output: {}\n"),
            dataDir: workspace.appendingPathComponent("jamf-cli-data"),
            workspace: WorkspaceID("modes"))
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-report-archive-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        for (archive, expected) in [(reports.appendingPathComponent("archive"), 0o700),
                                    (outside, 0o755)] {
            for day in ["2026-11-01_000000", "2026-11-02_000000"] {
                try Data("x".utf8).write(
                    to: reports.appendingPathComponent("jamf_report_modes_\(day).xlsx"))
            }
            engine.archiveOldRuns(
                outputDir: reports, archiveDir: archive, stem: "jamf_report_modes", keep: 1)
            XCTAssertEqual(try mode(archive), expected, archive.lastPathComponent)
        }
    }

    func testASavedSnapshotKindFolderAndANewWorkspaceFolderAreOwnerOnly() throws {
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let workspace = root.appendingPathComponent("kinds", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        CLIBridge.saveJSONSnapshot(data: Data("[]".utf8), profile: "kinds", type: "audit")
        XCTAssertEqual(try mode(workspace.appendingPathComponent("jamf-cli-data/audit")), 0o700)

        _ = try ConfigService.save(
            profile: "fresh", state: ConfigState.defaultState, existingDocument: nil,
            workspaceRoot: root)
        XCTAssertEqual(try mode(root.appendingPathComponent("fresh")), 0o700)
    }

    /// A folder named through another case of the workspace path is still inside it.
    func testACaseVariantOfTheWorkspacePathCountsAsInside() throws {
        let workspace = root.appendingPathComponent("Modes", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let folder = root.appendingPathComponent("modes/state", isDirectory: true)
        try WorkspacePaths.createFolder(folder, inside: workspace)
        XCTAssertEqual(try mode(folder), 0o700)
    }

    /// Every folder `createFolder` makes inside the workspace is owner-only, the intermediate
    /// ones included.
    func testCreateFolderMakesEveryNewComponentOwnerOnly() throws {
        let workspace = root.appendingPathComponent("deep", isDirectory: true)
        let folder = workspace.appendingPathComponent("a/b/c", isDirectory: true)
        try WorkspacePaths.createFolder(folder, inside: workspace)
        for url in [workspace, workspace.appendingPathComponent("a"),
                    workspace.appendingPathComponent("a/b"), folder] {
            XCTAssertEqual(try mode(url), 0o700, url.lastPathComponent)
        }
    }

    func testTheDeviceCacheSidecarIsOwnerOnly() throws {
        let cache = root.appendingPathComponent("device-1.json")
        CLIBridge.writeDeviceDetailFreshnessSidecar(for: cache)
        XCTAssertEqual(try mode(cache.appendingPathExtension("meta")), 0o600)
    }
}
