import XCTest
@testable import JamfReports

/// A workspace confirmed Protect-only that still holds Jamf Pro snapshots from before it dropped
/// Jamf Pro: nothing it reports, sends to a model or records may be sourced from them. The
/// workbook is gated at the plan (`CoreDashboard.protectOnly`); these are the other readers of
/// the same files. The leftover `security` fixture holds 101 devices and FileVault figures,
/// which no Protect source holds, so one in the output names a read of the leftover file.
@MainActor
final class ProtectOnlyLeftoverReadersTests: XCTestCase {
    private let ws = "leftover"
    private let protectOnly = "profiles:\n  protect: leftover-protect\n"

    private func makeWorkspace() throws -> (config: ReportConfig, configURL: URL, dataDir: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-leftover-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(ws, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let configURL = workspace.appendingPathComponent("config.yaml")
        try protectOnly.write(to: configURL, atomically: true, encoding: .utf8)
        let dataDir = try WorkspacePaths.dataDir(for: ws)
        for kind in ["overview", "security", "computers-v4"] {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try TestFixtures.copyDir("jamf-cli-data/\(kind)", to: folder)
            // Stamped as collect names a snapshot, so the summary builder sees it as current.
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyyMMdd'T'HHmmss"
            stamp.locale = Locale(identifier: "en_US_POSIX")
            for file in try FileManager.default.contentsOfDirectory(atPath: folder.path)
            where file.hasSuffix(".json") {
                let url = folder.appendingPathComponent(file)
                let data = try Data(contentsOf: url)
                try FileManager.default.removeItem(at: url)
                try data.write(to: folder.appendingPathComponent(
                    "\(kind)_\(stamp.string(from: Date()))\(file == "\(kind).json" ? "" : "x").json"))
            }
        }
        let protect = dataDir.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: protect, withIntermediateDirectories: true)
        try Data(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#.utf8)
            .write(to: protect.appendingPathComponent("protect-overview.json"))
        return (try ConfigLoader.loadFromString(protectOnly), configURL, dataDir)
    }

    /// (a) The HTML report builds its Jamf Pro sections from the newest `overview`, `security`
    /// and the rest, whatever the workspace reports on.
    func testTheHTMLReportReadsNoJamfProSnapshotForAProtectOnlyWorkspace() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        try await ReportEngine.generateHTML(
            config: config, dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: ws), locateJamfCLI: { nil })
        let html = try String(contentsOf: out, encoding: .utf8)
        // The leftover security file's figures: its section anchor and the FileVault line.
        XCTAssertFalse(html.contains("security-controls"), "a security section is built from it")
        XCTAssertTrue(html.contains("Protect"), "the Protect sections are still built")
    }

    /// (c) The narrative's figures go to a model, so a Jamf Pro figure from the leftover
    /// snapshots must not be built for a Protect-only workspace.
    func testTheNarrativeBuildsNoJamfProFiguresForAProtectOnlyWorkspace() throws {
        let (_, configURL, dataDir) = try makeWorkspace()
        XCTAssertNil(ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: ws))
    }

    /// (d) The day's summary feeds Historical Trends: a Protect-only day has no Jamf Pro line.
    func testTheDailySummaryOfAProtectOnlyWorkspaceHoldsNoJamfProFigure() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: out, locateJamfCLI: { nil })
        // Collect's finalize writes a Protect-only day's summary; a report run writes none, so
        // the folder is absent or holds no summary of today.
        let dir = try WorkspacePaths.summariesDir(for: ws)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertEqual(files.filter { $0.hasPrefix("summary_") }, [])
    }

    /// (e) The Cover and the manifest name a tenant URL read from the newest `overview`: a
    /// Protect-only workspace has no tenant, and a leftover file names a retired one.
    func testTheCoverNamesNoTenantFromALeftoverOverview() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        try Data(#"[{"jamf_url":"https://retired.example.com"}]"#.utf8).write(
            to: dataDir.appendingPathComponent("overview/overview_20990101T000000.json"))
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: out, locateJamfCLI: { nil })
        let cover = try XCTUnwrap(XLSXReader.tabs(of: out).first)
        XCTAssertFalse(
            cover.rows.flatMap { $0 }.map(\.description).joined().contains("retired.example.com"))
    }

    /// (f) The inventory CSV reads the leftover `computers` and `ea-results` snapshots.
    func testTheInventoryCSVIsRefusedForAProtectOnlyWorkspace() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("inventory.csv")
        do {
            try await ReportEngine.inventoryCSV(
                profile: ws, workspacePaths: WorkspacePaths.self, outputURL: out)
            XCTFail("an inventory was built from leftover Jamf Pro snapshots")
        } catch ReportEngineError.noJamfPro {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }
}
