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

    /// Whatever the newest audit file holds, if it is not a list the section's omission says it
    /// was not read, and does not say "no audit findings in the snapshot" beside it.
    func testANewestAuditThatIsNotAListIsNotReadAsZeroFindings() throws {
        for text in ["null", #"[{"name": "No Fi"#, #"{"a": 1}"#, "42"] {
            try save("audit", text)
            let report = try report()
            let inputs = report.loadInputs(for: Set(SectionID.allCases))
            XCTAssertTrue(inputs.auditNotRead, text)
            XCTAssertEqual(
                report.buildAuditEvidence(
                    auditFindings: inputs.auditFindings, auditNotRead: inputs.auditNotRead
                ).omission,
                "the audit snapshot was not read", text)
        }
    }

    /// The report as written: the audit section is left out with the reason "not read", and the
    /// old "no audit findings in the snapshot" is not said beside it. (A left-out section adds
    /// nothing to its group's summary line, which is reached only when Platform findings exist.)
    func testTheWrittenReportSaysTheAuditWasNotRead() async throws {
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        for text in ["null", #"[{"name": "No Fi"#, #"{"a": 1}"#] {
            try save("audit", text)
            try await report().generate(outputURL: out)
            let html = try String(contentsOf: out, encoding: .utf8)
            XCTAssertTrue(html.contains("the audit snapshot was not read"), text)
            XCTAssertFalse(html.contains("no audit findings in the snapshot"), text)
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
        XCTAssertEqual(
            report.buildAuditEvidence(auditFindings: inputs.auditFindings).omission,
            "no audit findings in the snapshot")
    }

    /// The workbook's Audit Summary tab: a `null` or truncated newest audit throws at once (a
    /// partial run); an object, a scalar or a list that is not rows is said as not read on the tab
    /// and then fails the sheet, so the run is partial too. A clean `[]` carries no note and fails
    /// nothing.
    func testAnAuditThatIsNotRowsIsSaidNotReadOnTheAuditSummaryTab() throws {
        func written(_ text: String) throws -> (cells: [String], error: Error?) {
            try save("audit", text)
            let workbook = Workbook()
            var thrown: Error?
            do {
                try CoreDashboard(
                    config: try ConfigLoader.loadFromString(""), dataDir: dataDir,
                    workbook: workbook
                ).writeAuditSummary()
            } catch { thrown = error }
            let cells = (workbook.sheet(named: "Audit Summary")?.dedupedCells ?? []).compactMap {
                if case let .string(text) = $0.value { return text } else { return nil }
            }
            return (cells, thrown)
        }
        for text in [#"{"a": 1}"#, "42", "[1, 2]"] {
            let result = try written(text)
            XCTAssertTrue(result.cells.contains(AuditRows.auditNotReadNote), text)
            XCTAssertEqual(
                (result.error as? UnreadableScanError)?.names, ["audit"], text)
        }
        let clean = try written("[]")
        XCTAssertFalse(clean.cells.contains(AuditRows.auditNotReadNote))
        XCTAssertNil(clean.error)
    }

    /// Needs attention names an unread audit, as it names an unread failure scan: a reader who
    /// skips the collapsed "Not included" list still learns the security picture is missing.
    func testNeedsAttentionSaysTheAuditWasNotRead() throws {
        let report = try report()
        func sentences() -> [String] {
            BoundedFile.resetSizeRefusals()  // as each report run does
            return report.attentionItems(report.loadInputs(for: Set(SectionID.allCases)), shown: [])
                .map(\.text).filter { $0.contains("audit snapshot") }
        }
        try save("audit", "null")
        XCTAssertEqual(
            sentences(), ["The audit snapshot could not be read, so its findings are not counted."])
        try save("audit", "[]")
        XCTAssertTrue(sentences().isEmpty)
    }

    /// No audit snapshot at all is not "not read" either: nothing is there to read.
    func testNoAuditSnapshotIsNotUnread() throws {
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertFalse(inputs.auditNotRead)
    }

    /// The summary line is reached only with findings to show (the Platform checks' findings, when
    /// the main audit was not read): it counts them and says which half was not read.
    func testTheSummaryLineSaysWhichHalfWasNotRead() throws {
        let report = try report()
        var inputs = HtmlReport.Inputs()
        inputs.auditFindings = [["name": "No FileVault", "severity": "WARNING"]]
        inputs.auditNotRead = true
        XCTAssertEqual(
            securitySummary(report, inputs), "1 audit finding · audit snapshot not read")
        inputs.auditNotRead = false
        inputs.platformAuditNotRead = true
        XCTAssertEqual(
            securitySummary(report, inputs), "1 audit finding · Platform checks not read")
        inputs.platformAuditNotRead = false
        XCTAssertEqual(securitySummary(report, inputs), "1 audit finding")
    }
}
