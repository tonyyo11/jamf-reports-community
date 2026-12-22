import XCTest
@testable import JamfReports

/// An audit whose newest snapshot is there and is not a list of findings was not read. The
/// HTML report and the Audit screen say so; neither prints it as an audit that found nothing,
/// and neither shows "never run" for a file that exists.
final class AuditNotReadHtmlTests: NullListSnapshotCase {

    private func report() throws -> HtmlReport {
        HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
    }

    private func securitySummary(_ report: HtmlReport, _ inputs: HtmlReport.Inputs) -> String {
        report.groupSummary(.security, shown: [.auditEvidence], inputs: inputs)
    }

    /// Whatever the newest audit file holds, if it is not a list the summary line says it was not
    /// read, and the section does not say "no audit findings in the snapshot" beside it.
    func testANewestAuditThatIsNotAListIsNotReadAsZeroFindings() throws {
        for text in ["null", #"[{"name": "No Fi"#, #"{"a": 1}"#, "42"] {
            try save("audit", text)
            let report = try report()
            let inputs = report.loadInputs(for: Set(SectionID.allCases))
            XCTAssertTrue(inputs.auditNotRead, text)
            XCTAssertEqual(securitySummary(report, inputs), "audit snapshot not read", text)
            XCTAssertEqual(
                report.buildAuditEvidence(
                    auditFindings: inputs.auditFindings, auditNotRead: inputs.auditNotRead
                ).omission,
                "the audit snapshot was not read", text)
        }
    }

    /// The report reads the newest file only: a truncated newest audit is not made current by the
    /// older, readable one behind it.
    func testATruncatedNewestAuditDoesNotGiveWayToTheOlderOne() throws {
        try save("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#,
                 stamp: "20261201T060000")
        try save("audit", #"[{"name": "No Fi"#, stamp: "20261202T060000")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.auditNotRead)
        XCTAssertTrue(inputs.auditFindings.isEmpty)
    }

    /// An audit that saved `[]` is a clean audit: a measured zero, with no note.
    func testACleanAuditIsStillZeroFindings() throws {
        try save("audit", "[]")
        let report = try report()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertFalse(inputs.auditNotRead)
        XCTAssertEqual(securitySummary(report, inputs), "0 audit findings")
        XCTAssertEqual(
            report.buildAuditEvidence(auditFindings: inputs.auditFindings).omission,
            "no audit findings in the snapshot")
    }

    /// No audit snapshot at all is not "not read" either: nothing is there to read.
    func testNoAuditSnapshotIsNotUnread() throws {
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertFalse(inputs.auditNotRead)
    }

    /// The Platform checks' findings are counted, and the line still says the main audit was not
    /// read; a read audit whose Platform checks were not read says that instead.
    func testTheSummaryLineSaysWhichHalfWasNotRead() throws {
        let report = try report()
        var inputs = HtmlReport.Inputs()
        inputs.auditFindings = [["name": "No FileVault", "severity": "WARNING"]]
        inputs.auditNotRead = true
        XCTAssertEqual(
            securitySummary(report, inputs), "1 audit finding · audit snapshot not read")
        inputs.auditNotRead = false
        inputs.auditFindings = []
        inputs.platformAuditNotRead = true
        XCTAssertEqual(
            securitySummary(report, inputs), "0 audit findings · Platform checks not read")
    }
}
