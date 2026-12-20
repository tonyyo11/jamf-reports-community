import XCTest
@testable import JamfReports

/// The Notifications card, Customize and Settings build the block they save from a read that
/// falls back to defaults when config.yaml does not load, so a save over such a file would
/// replace the real values with those defaults. Each scoped writer refuses it, as the Scoring
/// writes do, and leaves the file as it was.
@MainActor
final class ScopedWritersRefuseUnloadableConfigTests: XCTestCase {
    private let profile = "scoped-writers"
    private let loads = "notify:\n  enabled: true\n  url: https://example.invalid/hook\n"
    private let doesNotLoad =
        "thresholds: not-a-mapping\nnotify:\n  enabled: true\n  url: https://example.invalid/hook\n"

    private func file(containing text: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-scoped-writers-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let url = workspace.appendingPathComponent("config.yaml")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func assertDoesNotLoad(
        _ error: Error, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case ConfigService.ConfigError.doesNotLoad = error else {
            return XCTFail("expected doesNotLoad, got \(error)", file: file, line: line)
        }
    }

    func testEveryScopedWriterRefusesAFileThatDoesNotLoad() throws {
        let url = try file(containing: doesNotLoad)
        XCTAssertThrowsError(try ConfigLoader.loadIfPresent(from: url),
                             "the fixture must not load, or this proves nothing")
        let writes: [() throws -> Void] = [
            { try NotifyConfigWriter.save(
                enabled: false, provider: "teams", url: "", detail: "summary", profile: self.profile) },
            { try ChartsConfigWriter.save(
                ChartsOptions(savePNGs: false, perMajorCharts: false), profile: self.profile) },
            { try HTMLReportConfigWriter.save(withWorkbook: true, profile: self.profile) },
            { try DisplayConfigWriter.save(percentDecimals: 0, profile: self.profile) },
            { try AIConfigWriter.save(AIConfig(), profile: self.profile) },
        ]
        for write in writes {
            XCTAssertThrowsError(try write()) { self.assertDoesNotLoad($0) }
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), doesNotLoad,
                       "the file is left exactly as it was")
    }

    func testTheRefusalNamesNoPath() throws {
        let url = try file(containing: doesNotLoad)
        XCTAssertThrowsError(try HTMLReportConfigWriter.save(withWorkbook: true, profile: profile)) {
            XCTAssertFalse($0.localizedDescription.contains(url.path), $0.localizedDescription)
        }
    }

    func testAFileThatLoadsStillTakesTheWrites() throws {
        let url = try file(containing: loads)
        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://example.invalid/other",
            detail: "summary", profile: profile)
        try DisplayConfigWriter.save(percentDecimals: 0, profile: profile)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("https://example.invalid/other"), text)
        XCTAssertTrue(text.contains("percent_decimals"), text)
    }

    func testAnAbsentConfigIsNotARefusal() throws {
        let url = try file(containing: loads)
        try FileManager.default.removeItem(at: url)
        XCTAssertNoThrow(try HTMLReportConfigWriter.save(withWorkbook: true, profile: profile))
    }
}
