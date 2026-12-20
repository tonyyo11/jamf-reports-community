import XCTest
@testable import JamfReports

/// The typed list readers: a jamf-cli list file that holds `null` (what jamf-cli prints for an
/// empty list; captured for Jamf School, inferred for Jamf Pro) reads as no rows, as `[]` does.
/// One class per reader family; each test saves the bytes `null` where the reader looks and reads
/// them back through the reader's own entry point.
final class NullListProtectReaderTests: NullListSnapshotCase {

    /// The Protect tab's loader: all four lists `null` is a readable, empty Protect.
    func testTheProtectDashboardReadsNullFilesAsNoRows() throws {
        for kind in ["protect-overview", "protect-alerts", "protect-computers", "protect-plans"] {
            try save(kind, "null")
        }
        let snapshot = ProtectDashboardService.load(dataDir: dataDir)
        XCTAssertTrue(snapshot.isDetected, "a readable empty Protect is detected")
        XCTAssertEqual(snapshot.unreadableKinds, [])
        XCTAssertEqual(snapshot.totalComputers, 0)
    }

    /// The HTML report's Protect agents section: no computers, not "could not be read".
    func testTheHtmlReportReadsANullProtectComputersFileAsNoComputers() throws {
        try save("protect-computers", "null")
        var config = ReportConfig().withDefaults()
        config.protect = ProtectConfig(enabled: true, profile: nil)
        guard case .noComputers = HtmlReport(config: config, dataDir: dataDir).loadProtectAgents()
        else { return XCTFail("a null protect-computers file is no computers") }
    }

    /// The workbook's Protect agents block: no "[warn] ... could not be read" line.
    func testTheWorkbookDoesNotWarnForANullProtectComputersFile() throws {
        try save("protect-computers", "null")
        let sink = NullListLineSink()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            onLine: { sink.add($0.text) })
        _ = dash.protectAgentHealth()
        XCTAssertEqual(sink.lines.filter { $0.contains("could not be read") }, [])
    }
}

/// Collects the lines a dashboard reports, from any thread.
final class NullListLineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}
