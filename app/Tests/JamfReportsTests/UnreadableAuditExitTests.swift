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

    /// The `{"results": [...]}` form of a list, which the other readers of a snapshot accept, is
    /// not a file that could not be read: the typed readers take its rows and no item is raised.
    func testAListInItsEnvelopeIsReadByTheTypedReadersToo() throws {
        let data = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-envelope-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: data) }
        let folder = data.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("device-compliance_20261201T080000.json")
        let row = #"{"id": "1", "name": "Mac-1", "serial": "S1", "managed": true}"#
        defer { BoundedFile.resetSizeRefusals() }
        let cases: [(text: String, rows: Int?)] = [
            ("[\(row)]", 1), (#"{"totalCount": 1, "results": [\#(row)]}"#, 1),
            (#"{"results": []}"#, 0), (#"{"results": "none"}"#, nil), ("{}", nil),
        ]
        for (text, rows) in cases {
            BoundedFile.resetSizeRefusals()
            try Data(text.utf8).write(to: file)
            let core = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
            let read = core.loadLatestTyped(
                names: CoreDashboard.complianceKinds, as: [DeviceComplianceRow].self)
            XCTAssertEqual(read?.count, rows, text)
            XCTAssertEqual(
                BoundedFile.allOtherRefusals.map(\.kind), rows == nil ? ["device-compliance"] : [],
                text)
        }
    }

    /// Read in that form, it also ends the "not read" item an earlier run raised for the file.
    func testAListInItsEnvelopeClearsTheItemAnEarlierRunRaised() async throws {
        let config = Self.proConfig + "sheets:\n  only: [\"Check-in Health\"]\n"
        try await withWorkspace(config: config) { fixture in
            try FileManager.default.createDirectory(
                at: fixture.workspace.appendingPathComponent("automation"),
                withIntermediateDirectories: true)
            func kinds(after text: String) async throws -> [String] {
                try fixture.save("device-compliance", text)
                _ = try await CLIBridge().generate(profile: Self.profile, onLine: Lines().add)
                return AttentionLog.openItems(profile: Self.profile)
                    .filter { $0.code == .snapshotNotRead }.flatMap { $0.kinds ?? [] }
            }
            let row = #"{"id": "1", "name": "Mac-1", "serial": "S1", "managed": true}"#
            let raised = try await kinds(after: "{}")
            XCTAssertEqual(raised, ["device-compliance"])
            let after = try await kinds(after: #"{"results": [\#(row)]}"#)
            XCTAssertEqual(after, [])
        }
    }

    /// `html.with_workbook`: the HTML written beside the workbook says a source could not be
    /// read, so the run is partial and names it, in the app, from the command line and scheduled.
    /// Here the workbook leaves the tab of that source out by its settings and is whole. An HTML
    /// that could not be written at all still changes nothing (`HTMLWithWorkbookTests`).
    @MainActor
    func testTheHTMLBesideAWorkbookMakesTheRunPartialWhenItLacksASource() async throws {
        _ = useTemporaryTickLock()
        let config = Self.proConfig + "html:\n  with_workbook: true\n"
            + "sheets:\n  skip: [\"Audit Summary\"]\n"
        for (text, partial) in [("null", true), ("[]", false)] {
            try await withWorkspace(config: config) { fixture in
                try fixture.save("audit", text)
                try fixture.save("packages", "[]")
                let lines = Lines()
                let result = await CLIBridge().generateAll(
                    types: [.xlsx, .csvFolder], outputDir: nil, profile: Self.profile,
                    onLine: lines.add)
                XCTAssertEqual(
                    result.partial, partial ? [.xlsx] : [],
                    "\(text): the CSV files are whole. \(lines.all)")
                XCTAssertEqual(
                    result.unreadSources, partial ? [.auditSnapshot] : [], "\(lines.all)")
                // The workbook is whole, so no screen says sheets are missing.
                if partial {
                    XCTAssertEqual(
                        GenerateSheetState.summarize(result).message,
                        "Generated CSV folder and XLSX. \(UnreadSource.auditSnapshot.sentence)")
                    let bridge = CLIBridge()
                    _ = try await bridge.generate(
                        profile: Self.profile, htmlWithWorkbook: true, onLine: Lines().add)
                    XCTAssertEqual(
                        bridge.workbookPartialMessage(sheets: "Without some sheets"),
                        UnreadSource.auditSnapshot.sentence)
                }

                let command = try Generate.parse(["--profile", Self.profile])
                let outcome = try await command.write(
                    config: try ConfigLoader.loadFromString(config), dataDir: fixture.data,
                    template: FullInstanceTemplate())
                XCTAssertEqual(outcome, partial ? .partial : .ok, text)
                // The last line of this run, where no sheet failed.
                let last = Generate.partialLine(profile: Self.profile)
                XCTAssertTrue(last.contains("'\(Self.profile)' is incomplete"), last)
                XCTAssertFalse(last.contains("sheet"), last)

                let schedule = Schedule(
                    name: "nightly", profile: Self.profile, schedule: "manual", cadence: "custom",
                    mode: .jamfCLIOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                    enabled: true, launchAgentLabel: nil)
                let run = await runSchedule(schedule, verbose: false)
                XCTAssertEqual(run.outcome, partial ? .partial : .ok, text)
                XCTAssertFalse(run.incomplete, "no retry could read the file")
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
                ([GenerateOutputType.html, .pdf], "HTML and PDF"), ([.html], "HTML"), ([.pdf], "PDF"),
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

    /// The CSV folder alone: its files are whole, but the HTML written with the workbook lacks a
    /// source, so the run is partial and names it.
    @MainActor
    func testACSVFolderRunIsPartialWhenTheHTMLBesideItLacksASource() async throws {
        let config = Self.proConfig + "html:\n  with_workbook: true\n"
            + "sheets:\n  skip: [\"Audit Summary\"]\n"
        for (text, exit) in [("null", CLIBridge.exitCodePartialFailure), ("[]", 0)] {
            try await withWorkspace(config: config) { fixture in
                try fixture.save("audit", text)
                try fixture.save("packages", "[]")
                let lines = Lines()
                let result = await CLIBridge().generateAll(
                    types: [.csvFolder], outputDir: nil, profile: Self.profile,
                    onLine: lines.add)
                XCTAssertEqual(result.succeeded, [.csvFolder], "\(text): \(lines.all)")
                XCTAssertEqual(result.partial, [], "\(text): the CSV files are whole")
                XCTAssertEqual(result.exitCode, exit, text)
                let shown = GenerateSheetState.summarize(result)
                XCTAssertEqual(shown.isPartialNote, exit != 0, text)
                XCTAssertEqual(
                    shown.message,
                    exit == 0 ? nil
                        : "Generated CSV folder. \(UnreadSource.auditSnapshot.sentence)", text)
            }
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
