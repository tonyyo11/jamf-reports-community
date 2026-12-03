import XCTest
@testable import JamfReports

/// A figure Jamf did not send is left out or shown as a dash in the HTML report, never 0 (L71).
final class HtmlAbsentCountTests: XCTestCase {
    private func report() -> HtmlReport {
        HtmlReport(config: ReportConfig().withDefaults(),
                   dataDir: URL(fileURLWithPath: "/tmp/nonexistent-data"))
    }

    func testPolicyNoteLeavesOutFiguresTheSummaryLacks() {
        let findings: [[String: Any]] = [
            ["severity": "warning", "policy": "P", "check": "c", "detail": "d"]]
        let html = report().buildPolicyHealthSection(
            [["summary": ["total_policies": 12], "config_findings": findings]]).html
        XCTAssertTrue(html.contains("12 policies. 1 finding."), html)
        XCTAssertFalse(html.contains("0 enabled"), html)
        XCTAssertFalse(html.contains("0 of them warnings"), html)
        let omitted = report().buildPolicyHealthSection(
            [["summary": [String: Any](), "config_findings": [[String: Any]]()]]).omission
        XCTAssertEqual(omitted, "no policy findings")
    }

    func testFailureTableAndNoteShowDashesForAbsentFigures() {
        let failures: [[String: Any]] = [["id": "1", "name": "Wi-Fi", "device_type": "Computer"]]
        let block = report().buildAppStatusSection(HtmlReport.FailureReport(
            days: 30, totalErrors: nil, uniqueItems: 1, uniqueDevices: nil, failures: failures))
        XCTAssertTrue(block.html.contains("\u{2014}"), block.html)
        XCTAssertFalse(block.html.contains("0 errors"), block.html)
        XCTAssertFalse(block.html.contains("0 devices"), block.html)
    }

    func testPatchQueueShowsADashForAMissingTotal() {
        let html = report().buildPatchQueue(patchStatus: [
            ["title": "Firefox", "latest": "130.0", "on_other": 15, "compliance_pct": "85%"]]).html
        XCTAssertTrue(html.contains("<td>\u{2014}</td>"), html)
    }

    func testOSChartLeavesOutAVersionWithNoCount() {
        let html = report().buildOSChart(osVersions: [
            ["os_version": "26.7", "count": 5], ["os_version": "15.7.3"]]).html
        XCTAssertTrue(html.contains("26.7"))
        XCTAssertFalse(html.contains("15.7.3"), html)
    }

    func testPatchFailureRowWithNoAttemptDecodesAsAbsent() throws {
        let row = try JSONDecoder().decode(
            PatchFailureRow.self, from: Data(#"{"policy":"Firefox","device":"M"}"#.utf8))
        XCTAssertNil(row.attempt)
    }
}
