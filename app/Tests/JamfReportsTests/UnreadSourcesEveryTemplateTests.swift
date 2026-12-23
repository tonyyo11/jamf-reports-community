import XCTest
@testable import JamfReports

/// A run counts a source as unread exactly when its report says so. Needs attention says it for
/// the audit snapshot and for each failure scan whichever other sections a template has, so a
/// template with no audit or failures section still names them, and the run ends partial.
final class UnreadSourcesEveryTemplateTests: AuditRunTestCase {

    private static let templates: [any ReportTemplate] = [
        FullInstanceTemplate(), SecurityPostureTemplate(), AssetTemplate(), ComplianceTemplate(),
        SchoolTemplate(), OperationalTemplate(), ExecutiveTemplate(),
    ]

    private func build(
        _ fixture: Workspace, sections: [SectionID]
    ) throws -> (html: String, unread: [UnreadSource]) {
        let report = HtmlReport(
            config: try ConfigLoader.loadFromString(Self.proConfig), dataDir: fixture.data)
        let built = report.buildTemplatedHTML(
            outputURL: fixture.html, profileName: Self.profile, sections: sections)
        return (built.html, built.unreadSources)
    }

    /// The report's own words for a source it could not read.
    private func saysNotRead(_ html: String) -> Bool {
        ["could not be read", "not a list of findings", "not read"].contains { html.contains($0) }
    }

    func testEveryTemplateNamesAnUnreadableSourceExactlyWhenItsReportSaysSo() async throws {
        let cases: [(kind: String, name: UnreadSource)] = [
            ("audit", UnreadSource.auditSnapshot),
            ("patch-device-failures", .patchFailureScan),
            ("update-device-failures", .updateFailureScan),
        ]
        // One assertion over every pair, so a red run lists each template that fails.
        var problems: [String] = []
        for (kind, name) in cases {
            for template in Self.templates {
                try await withWorkspace { fixture in
                    try fixture.save(kind, "null")
                    let (html, unread) = try build(fixture, sections: template.htmlSections)
                    if !saysNotRead(html) {
                        problems.append("\(template.identifier): \(kind) not said")
                    }
                    if unread != [name] {
                        problems.append("\(template.identifier): \(kind) counted as \(unread)")
                    }
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// The control: nothing collected, or the clean `[]`, is said nowhere and counted nowhere.
    func testACleanOrAbsentSourceIsSaidNowhereAndCountedNowhere() async throws {
        var problems: [String] = []
        for text in [nil, "[]"] {
            for template in Self.templates {
                try await withWorkspace { fixture in
                    if let text {
                        try fixture.save("audit", text)
                        try fixture.save("patch-device-failures", text)
                    }
                    let (html, unread) = try build(fixture, sections: template.htmlSections)
                    if saysNotRead(html) || !unread.isEmpty {
                        problems.append("\(template.identifier), \(text ?? "none"): \(unread)")
                    }
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// A report with neither Needs attention nor the section says nothing about the source, so
    /// the run counts nothing.
    func testASectionSetWithNeitherNeedsAttentionNorTheSectionStaysClean() async throws {
        let sections: [SectionID] = [.securityTiles, .patchBar]
        try await withWorkspace { fixture in
            try fixture.save("audit", "null")
            try fixture.save("patch-device-failures", "null")
            let (html, unread) = try build(fixture, sections: sections)
            XCTAssertFalse(saysNotRead(html))
            XCTAssertTrue(unread.isEmpty, "\(unread)")
        }
    }

    /// The Platform checks have no line in Needs attention, so only the audit section asks for
    /// them: a template without it does not count them.
    func testThePlatformChecksAreCountedOnlyWithTheAuditSection() async throws {
        try await withWorkspace(config: Self.platformConfig) { fixture in
            try fixture.save(ReportEngine.platformAuditKind, "null")
            var report = HtmlReport(
                config: try ConfigLoader.loadFromString(Self.platformConfig),
                dataDir: fixture.data)
            report.workspace = try WorkspaceID(validating: Self.profile)
            let inputs = report.loadInputs(for: Set(SectionID.allCases))
            XCTAssertTrue(inputs.platformAuditUnreadable)
            XCTAssertEqual(
                inputs.unreadSources(for: [.needsAttention]), [], "no Platform line in the list")
            XCTAssertEqual(
                inputs.unreadSources(for: [.auditEvidence]), [.platformAudit])
        }
    }

    /// Each section asks for its own sources, in the report's order: the audit section the audit
    /// and the Platform checks, the failures section both scans, Needs attention the audit and
    /// the scans, and a template with all three lists each source once.
    func testEachSectionAsksForItsOwnSourcesInTheReportsOrder() async throws {
        try await withWorkspace(config: Self.platformConfig) { fixture in
            for kind in ["audit", ReportEngine.platformAuditKind, "patch-device-failures",
                         "update-device-failures"] {
                try fixture.save(kind, "null")
            }
            var report = HtmlReport(
                config: try ConfigLoader.loadFromString(Self.platformConfig),
                dataDir: fixture.data)
            report.workspace = try WorkspaceID(validating: Self.profile)
            let inputs = report.loadInputs(for: Set(SectionID.allCases))
            XCTAssertEqual(
                inputs.unreadSources(for: [.auditEvidence]), [.auditSnapshot, .platformAudit])
            XCTAssertEqual(
                inputs.unreadSources(for: [.recentFailures]),
                [.patchFailureScan, .updateFailureScan])
            XCTAssertEqual(
                inputs.unreadSources(for: [.needsAttention]),
                [.auditSnapshot, .patchFailureScan, .updateFailureScan])
            XCTAssertEqual(
                inputs.unreadSources(for: [.needsAttention, .auditEvidence, .recentFailures]),
                [.auditSnapshot, .platformAudit, .patchFailureScan, .updateFailureScan])
        }
    }

    /// Every scan the HTML inputs read is named by a case: a label with none would be dropped
    /// from the run's unread list while the report still says the scan was not read.
    func testEveryFailureScanLabelTheReportReadsNamesAnUnreadSource() throws {
        let inputs = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Engine/HtmlReport+Inputs.swift")
        let text = try String(contentsOf: inputs, encoding: .utf8)
        let labels = text.matches(of: #/scan: "(\w+)"/#).map { String($0.output.1) }
        XCTAssertEqual(Set(labels), ["patch", "update"], "a new scan label needs a case")
        for label in labels {
            XCTAssertNotNil(UnreadSource(failureScan: label), label)
        }
    }
}
