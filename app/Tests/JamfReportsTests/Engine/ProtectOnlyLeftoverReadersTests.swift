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
        XCTAssertFalse(html.contains("FileVault"), "a figure is sourced from the leftover file")
    }

    /// (c) The narrative's figures go to a model, so a Jamf Pro figure from the leftover
    /// snapshots must not be built for a Protect-only workspace.
    func testTheNarrativeBuildsNoJamfProFiguresForAProtectOnlyWorkspace() throws {
        let (_, configURL, dataDir) = try makeWorkspace()
        XCTAssertNil(ReportNarrative.input(configURL: configURL, dataDir: dataDir))
    }

    /// (d) The day's summary feeds Historical Trends: a Protect-only day has no Jamf Pro line.
    func testTheDailySummaryOfAProtectOnlyWorkspaceHoldsNoJamfProFigure() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: out, locateJamfCLI: { nil })
        let dir = try WorkspacePaths.summariesDir(for: ws)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("summary_") }
        let file = try XCTUnwrap(files.first, "no summary was written")
        let summary = try SummaryJSONParser.decode(Data(contentsOf: dir.appendingPathComponent(file)))
        XCTAssertEqual(summary.totalDevices, 0)
        XCTAssertNil(summary.fileVaultPct)
        XCTAssertNil(summary.compliancePct)
        XCTAssertNil(summary.staleCount)
        XCTAssertNil(summary.osCurrentPct)
        XCTAssertNil(summary.patchPct)
    }
}
