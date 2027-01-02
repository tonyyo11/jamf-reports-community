import XCTest
@testable import JamfReports

final class DeploymentHealthHtmlTests: XCTestCase {

    private func row(_ id: String, failed: Int, inScope: Int = 100) -> DeploymentHealth.Row {
        .init(source: .patchPolicy, id: id, name: "Policy \(id)", enabled: true, failed: failed,
              inScope: inScope, assignedElsewhere: nil, deployedVersion: nil, latestVersion: nil,
              updateBehavior: nil, completed: inScope - failed, deferred: 0, pending: 0,
              targetVersion: "1", softwareTitle: "T")
    }

    private func inputs(_ rows: [DeploymentHealth.Row], asOf: Date? = nil) -> HtmlReport.Inputs {
        var inputs = HtmlReport.Inputs()
        inputs.deployments = [.patchPolicy: .rows(rows, asOf: asOf, leftOut: 0),
                              .appInstallers: .notSetUp]
        return inputs
    }

    func testOneAndManySentencesAndNoneBelowTheLevels() {
        XCTAssertEqual(HtmlReport.deploymentSentences(inputs([row("1", failed: 12)])),
                       ["1 patch policy has failed on 10% or more of its Macs."])
        XCTAssertEqual(HtmlReport.deploymentSentences(
            inputs([row("1", failed: 12), row("2", failed: 40)])),
            ["2 patch policies have failed on 10% or more of their Macs."])
        XCTAssertEqual(HtmlReport.deploymentSentences(inputs([row("1", failed: 2)])), [])
        XCTAssertEqual(HtmlReport.deploymentSentences(
            inputs([row("1", failed: 12)], asOf: Date())), [], "an old snapshot is not current")
    }

    func testTheSectionCapsAndSaysWhyASourceIsNotListed() {
        let report = HtmlReport(config: ReportConfig().withDefaults(),
                                dataDir: URL(fileURLWithPath: "/tmp/nonexistent-html-tests"))
        let many = (1...30).map { row("\($0)", failed: 20) }
        let block = report.buildDeploymentHealth(inputs(many))
        XCTAssertTrue(block.isShown)
        let html = block.html
        XCTAssertTrue(html.contains("id=\"deployment-health\""))
        XCTAssertTrue(html.contains("5 more rows are in the workbook."), "the shared cap")
        XCTAssertFalse(html.contains("of 30 shown"), "no second note beside it")
        XCTAssertTrue(html.contains("Not set up on this Jamf Pro server"))
        var none = HtmlReport.Inputs()
        none.deployments = [.patchPolicy: .notCollected, .appInstallers: .notCollected]
        XCTAssertFalse(report.buildDeploymentHealth(none).isShown,
                       "left out with nothing collected")
    }

    /// The note shows with no policy at a level too, where the section says "None at a level."
    func testTheSectionCountsThePoliciesWhoseTargetWasNotChecked() {
        let report = HtmlReport(config: ReportConfig().withDefaults(),
                                dataDir: URL(fileURLWithPath: "/tmp/nonexistent-html-tests"))
        func html(_ state: DeploymentHealth.TargetPackageState) -> String {
            var one = row("1", failed: 0)
            one.targetPackage = state
            return report.buildDeploymentHealth(inputs([one])).html
        }
        let note = "<p class=\"block-note\">Target package not checked: 1 policy.</p>"
        XCTAssertTrue(html(.notJudged(.titlesNotRead)).contains(note))
        XCTAssertTrue(html(.notJudged(.titlesNotRead)).contains("None at a level."))
        XCTAssertFalse(html(.hasPackage).contains("not checked"))
        XCTAssertTrue(html(.notJudged(.titlesNotCollected)).contains(
            "<p class=\"block-note\">Target package not checked: patch titles are not "
                + "collected.</p>"))
    }

    func testTheCannotPatchSentenceCountsOnlyCurrentNoPackageRows() {
        func cannot(_ id: String) -> DeploymentHealth.Row {
            var r = row(id, failed: 0); r.targetPackage = .noPackage; return r
        }
        XCTAssertNil(HtmlReport.cannotPatchSentence(inputs([row("1", failed: 0)])))
        XCTAssertEqual(HtmlReport.cannotPatchSentence(inputs([cannot("1")])),
            "1 enabled patch policy targets a version its title has no package for, so it can never install.")
        XCTAssertEqual(HtmlReport.cannotPatchSentence(inputs([cannot("1"), cannot("2")])),
            "2 enabled patch policies target a version their title has no package for, so they can never install.")
        XCTAssertNil(HtmlReport.cannotPatchSentence(inputs([cannot("1")], asOf: Date())),
                     "a snapshot no longer current is no current warning")
    }

}
