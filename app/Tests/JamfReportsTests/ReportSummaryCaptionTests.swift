import XCTest
@testable import JamfReports

/// The Settings switch that adds the AI paragraph to reports says which reports get it.
@MainActor
final class ReportSummaryCaptionTests: XCTestCase {

    /// The caption names the templates that carry the paragraph, so a template that gains or
    /// loses its summary section changes this list and the sentence together.
    func testTheCaptionNamesEveryBuiltInTemplateThatCarriesTheParagraph() {
        let templates: [any ReportTemplate] = [
            ExecutiveTemplate(), FullInstanceTemplate(), OperationalTemplate(),
            SecurityPostureTemplate(), ComplianceTemplate(), AssetTemplate(),
        ]
        let carrying = templates.filter { $0.includedSheets.contains(.executiveSummary) }
        XCTAssertEqual(carrying.map(\.identifier), ["executive", "full-instance"])
        for template in carrying {
            XCTAssertTrue(
                template.htmlSections.contains(.aiNarrative), template.identifier)
            XCTAssertTrue(
                SettingsView.reportSummaryCaption.contains(template.displayName),
                template.identifier)
        }
    }

    /// Only a Jamf Pro report has a summary section.
    func testTheSwitchIsOfferedOnlyWhereAReportHasASummarySection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-ai-switch-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let aiCardOn = "Runs entirely on this Mac. No fleet data leaves the device."
        for (name, product, key, offered) in [
            ("campus", JamfCLIProduct.school, "jamf_school", false),
            ("guard", JamfCLIProduct.protect, "protect", false),
            ("office", JamfCLIProduct.pro, "jamf_pro", true),
        ] {
            let workspace = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(
                at: workspace, withIntermediateDirectories: true)
            try Data("profiles:\n  \(key): \(name)\nai:\n  enabled: true\n".utf8)
                .write(to: workspace.appendingPathComponent("config.yaml"))
            let store = WorkspaceStore(demoMode: false)
            store.profiles = [
                JamfCLIProfile(name: name, url: "", schedules: 0, status: .ok, product: product)
            ]
            store.profile = name
            store.refreshEnvironmentProducts()

            let text = try await AccessibilityTree.text(
                of: SettingsView().environment(store), showing: aiCardOn)

            XCTAssertTrue(text.contains { $0.contains(aiCardOn) }, "\(name): the AI card")
            XCTAssertEqual(
                text.contains { $0.contains("Include the AI summary in reports") }, offered, name)
        }
    }
}
