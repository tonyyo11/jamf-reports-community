import XCTest
@testable import JamfReports

/// An audit the app could not read ends a run that writes the HTML report partial (exit 7), as it
/// does a workbook run. Never collected stays clean. A template with no audit section still ends
/// partial: its Needs attention list says the audit was not read.
final class UnreadableAuditExitTests: AuditRunTestCase {

    private func htmlExit(
        _ fixture: Workspace, template: any ReportTemplate = FullInstanceTemplate()
    ) async throws -> (exit: Int32, lines: [String]) {
        let lines = Lines()
        let exit = try await CLIBridge().generateHTML(
            profile: Self.profile, outFile: fixture.html.path, template: template,
            onLine: lines.add)
        return (exit, lines.all)
    }

    // MARK: - An HTML-only run

    /// The audit is not a list of findings: the report says so, and the run says so too, with the
    /// file written. A clean `[]` and an audit never collected end clean.
    func testAnHTMLOnlyRunEndsPartialForAnAuditItCouldNotRead() async throws {
        for text in Self.unreadableAudits {
            try await withWorkspace { fixture in
                try fixture.save("audit", text)
                let (exit, lines) = try await htmlExit(fixture)
                XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(text): \(lines)")
                XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.html.path), text)
                XCTAssertTrue(
                    lines.contains { $0.hasPrefix("[partial] HTML report written") },
                    "\(text): \(lines)")
            }
        }
        for text in ["[]", nil] {
            try await withWorkspace { fixture in
                if let text { try fixture.save("audit", text) }
                let (exit, lines) = try await htmlExit(fixture)
                XCTAssertEqual(exit, 0, "\(text ?? "none collected"): \(lines)")
                XCTAssertFalse(lines.contains { $0.contains("[partial]") }, "\(lines)")
            }
        }
    }

    /// The Platform checks' snapshot, when the workspace has a Platform profile: damaged ends the
    /// run partial; never collected, or a clean `[]`, does not.
    func testAnHTMLOnlyRunEndsPartialForAPlatformAuditItCouldNotRead() async throws {
        for text in Self.unreadableAudits {
            try await withWorkspace(config: Self.platformConfig) { fixture in
                try fixture.save(ReportEngine.platformAuditKind, text)
                let (exit, lines) = try await htmlExit(fixture)
                XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(text): \(lines)")
            }
        }
        for text in ["[]", nil] {
            try await withWorkspace(config: Self.platformConfig) { fixture in
                if let text { try fixture.save(ReportEngine.platformAuditKind, text) }
                let (exit, lines) = try await htmlExit(fixture)
                XCTAssertEqual(exit, 0, "\(text ?? "none collected"): \(lines)")
            }
        }
    }

    /// A kind folder that is a link holds no snapshot the app may read: not an audit never
    /// collected, for the main audit and for the Platform checks.
    func testAnHTMLOnlyRunEndsPartialForALinkedAuditFolder() async throws {
        try await withWorkspace { fixture in
            try fixture.saveLinked("audit")
            let (exit, lines) = try await htmlExit(fixture)
            XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "audit: \(lines)")
            let inputs = HtmlReport(
                config: try ConfigLoader.loadFromString(Self.proConfig), dataDir: fixture.data
            ).loadInputs(for: Set(SectionID.allCases))
            XCTAssertTrue(inputs.auditNotRead, "the report says the audit was not read")
        }
        try await withWorkspace(config: Self.platformConfig) { fixture in
            try fixture.saveLinked(ReportEngine.platformAuditKind)
            let (exit, lines) = try await htmlExit(fixture)
            XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "platform: \(lines)")
        }
    }

    /// The Executive template has no audit section, but its Needs attention list says the audit
    /// snapshot could not be read, so the run says it too. This pinned exit 0 before, on the
    /// premise that a template without the section says nothing about the audit.
    func testATemplateWithoutTheAuditSectionStillEndsPartialWhenItSaysSo() async throws {
        XCTAssertFalse(ExecutiveTemplate().htmlSections.contains(.auditEvidence))
        XCTAssertTrue(ExecutiveTemplate().htmlSections.contains(.needsAttention))
        try await withWorkspace { fixture in
            try fixture.save("audit", "null")
            let (exit, lines) = try await htmlExit(fixture, template: ExecutiveTemplate())
            XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(lines)")
            XCTAssertTrue(
                lines.contains {
                    $0.hasPrefix("[partial] HTML report written")
                        && $0.contains("the audit snapshot")
                }, "\(lines)")
        }
    }

    /// A PDF export builds the same sections, so an audit it could not read ends it partial with
    /// the file written, as the HTML report does. A clean `[]` and one never collected end clean.
    func testAPDFExportEndsPartialForAnAuditItCouldNotRead() async throws {
        func pdfExit(_ fixture: Workspace) async throws -> (exit: Int32, lines: [String]) {
            let lines = Lines()
            let out = fixture.workspace.appendingPathComponent("audit-report.pdf")
            let exit = try await CLIBridge().generatePDF(
                profile: Self.profile, outFile: out.path, onLine: lines.add)
            XCTAssertTrue(FileManager.default.fileExists(atPath: out.path), "\(lines.all)")
            return (exit, lines.all)
        }
        try await withWorkspace { fixture in
            try fixture.save("audit", "null")
            let (exit, lines) = try await pdfExit(fixture)
            XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(lines)")
            XCTAssertTrue(
                lines.contains {
                    $0.hasPrefix("[partial] PDF report written")
                        && $0.contains("the audit snapshot")
                }, "\(lines)")
        }
        for text in ["[]", nil] {
            try await withWorkspace { fixture in
                if let text { try fixture.save("audit", text) }
                let (exit, lines) = try await pdfExit(fixture)
                XCTAssertEqual(exit, 0, "\(text ?? "none collected"): \(lines)")
            }
        }
    }

    /// The included CLI's `html` command ends the run record partial, which is exit 7.
    func testTheHtmlCommandRecordsAPartialRunForAnUnreadableAudit() async throws {
        for (text, expected) in [("null", RunOutcome.partial), ("[]", .ok)] {
            try await withWorkspace { fixture in
                try fixture.save("audit", text)
                let config = try ConfigLoader.loadFromString(Self.proConfig)
                let outcome = try await Html.write(
                    config: config, dataDir: fixture.data, outputURL: fixture.html,
                    profile: Self.profile)
                XCTAssertEqual(outcome, expected, text)
            }
        }
    }

    /// The Generate sheet's run carries what the HTML report and the PDF could not read, once,
    /// and its summary names that source, not sheets. A clean `[]` carries nothing.
    func testGenerateAllCarriesTheUnreadSourcesToItsSummary() async throws {
        try await withWorkspace { fixture in
            try fixture.save("audit", "null")
            // Each format alone too: beside the other, one that lost its note would not show.
            for (types, names) in [
                ([GenerateOutputType.html, .pdf], "HTML, PDF"), ([.html], "HTML"), ([.pdf], "PDF"),
            ] {
                let lines = Lines()
                let result = await CLIBridge().generateAll(
                    types: Set(types), outputDir: nil, profile: Self.profile, onLine: lines.add)
                XCTAssertEqual(Set(result.partial), Set(types), "\(lines.all)")
                XCTAssertTrue(result.failed.isEmpty, "\(lines.all)")
                XCTAssertEqual(
                    result.unreadSources, [.auditSnapshot], "\(names): named once, not per format")
                let (_, message, isNote) = GenerateSheetState.summarize(result)
                XCTAssertEqual(
                    message, "Generated \(names). \(UnreadSource.auditSnapshot.sentence)")
                XCTAssertTrue(isNote)
            }
        }
        try await withWorkspace { fixture in
            try fixture.save("audit", "[]")
            let result = await CLIBridge().generateAll(
                types: [.html], outputDir: nil, profile: Self.profile, onLine: { _ in })
            XCTAssertEqual(result.succeeded, [.html])
            XCTAssertTrue(result.partial.isEmpty)
            XCTAssertTrue(result.unreadSources.isEmpty)
        }
    }

    /// The `html` command's run record is partial, and says no sheet failed: an HTML report has
    /// none, and the stored count is read as sheets.
    func testTheHtmlCommandRecordsNoFailedSheetsForAnUnreadSource() async throws {
        try await withWorkspace { fixture in
            try fixture.save("audit", "null")
            let config = try ConfigLoader.loadFromString(Self.proConfig)
            let outcome = try await Html.write(
                config: config, dataDir: fixture.data, outputURL: fixture.html,
                profile: Self.profile)
            XCTAssertEqual(outcome, .partial)
            let label = CLIRunSignals.cliLabel(
                workspace: try XCTUnwrap(WorkspaceID(Self.profile)), kind: .html)
            let record = fixture.workspace.appendingPathComponent("automation")
                .appendingPathComponent("\(label)_status.json")
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
            XCTAssertEqual(json["outcome"] as? String, "partial")
            XCTAssertEqual(json["sheet_failures"] as? Int, 0)
        }
    }

    /// The success card an `html` run posts says Partial, names the source under "Sources not
    /// read" and takes the warning tone; a run that read everything posts the good tone and no
    /// such fact.
    func testTheHtmlCommandsCardNamesTheUnreadSourceWithAWarningTone() async throws {
        WebhookCapture.start()
        addTeardownBlock { WebhookCapture.stop() }
        let notify = "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
        let config = try ConfigLoader.loadFromString(Self.proConfig + notify)
        try await withWorkspace { fixture in
            try fixture.save("audit", "null")
            _ = try await Html.write(
                config: config, dataDir: fixture.data, outputURL: fixture.html,
                profile: Self.profile)
        }
        let unread = try XCTUnwrap(WebhookCapture.posted.last, "\(WebhookCapture.posted)")
        XCTAssertTrue(unread.contains("Sources not read"), unread)
        XCTAssertTrue(unread.contains("the audit snapshot"), unread)
        XCTAssertTrue(unread.contains("Partial"), unread)
        XCTAssertTrue(unread.contains("warning"), unread)
        XCTAssertFalse(unread.contains("Sheets failed"), unread)

        WebhookCapture.start()
        try await withWorkspace { fixture in
            try fixture.save("audit", "[]")
            _ = try await Html.write(
                config: config, dataDir: fixture.data, outputURL: fixture.html,
                profile: Self.profile)
        }
        let clean = try XCTUnwrap(WebhookCapture.posted.last, "\(WebhookCapture.posted)")
        XCTAssertFalse(clean.contains("Sources not read"), clean)
        XCTAssertFalse(clean.contains("warning"), clean)
    }

    /// Generate All reads an HTML exit of 7 as a report written without part of what it names:
    /// listed as written and as partial, never as failed.
    func testGenerateAllListsAPartialHTMLAsWrittenAndPartial() async {
        let result = await CLIBridge.runGenerateAll(
            types: [.html], onLine: { _ in },
            generateXLSX: { 0 }, generateHTML: { CLIBridge.exitCodePartialFailure },
            generatePDF: { 0 }, generateCSV: { 0 }, tighten: {})
        XCTAssertEqual(result.succeeded, [.html])
        XCTAssertEqual(result.partial, [.html])
        XCTAssertTrue(result.failed.isEmpty, "\(result.failed)")
    }
}
