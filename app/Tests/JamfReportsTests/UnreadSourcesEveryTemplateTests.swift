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
    ) throws -> (html: String, unread: [String]) {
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
        let cases: [(kind: String, name: String)] = [
            ("audit", "the audit snapshot"),
            ("patch-device-failures", "the patch failure scan"),
            ("update-device-failures", "the update failure scan"),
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
        XCTAssertFalse(sections.contains(.needsAttention) || sections.contains(.auditEvidence)
            || sections.contains(.recentFailures))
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
                inputs.unreadSources(for: [.auditEvidence]), ["the Platform audit checks"])
        }
    }
}
