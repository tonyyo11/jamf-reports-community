import XCTest
@testable import JamfReports

/// The two deployment-health alert keys: they read the daily summary's groups, a missing group
/// never fires, and a `drops_more_than` rule is skipped across a change of the judging basis.
final class DeploymentAlertMetricTests: XCTestCase {

    private func group(_ warning: Int, _ critical: Int, levels: (Int, Int) = (10, 25))
        -> DeploymentSummaryGroup {
        DeploymentSummaryGroup(
            figures: .init(judged: 20, atWarning: warning, atCritical: critical),
            levels: .init(warning: levels.0, critical: levels.1))
    }

    private func day(
        _ date: String, installers: DeploymentSummaryGroup? = nil,
        patch: DeploymentSummaryGroup? = nil
    ) -> DailySummary {
        let base = DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        var groups: [DeploymentHealth.Source: DeploymentSummaryGroup] = [:]
        groups[.appInstallers] = installers
        groups[.patchPolicy] = patch
        return base.withEnvironment(products: nil, protect: nil, deployments: groups)
    }

    func testKeysAreCountsReadFromTheirOwnGroup() {
        let summary = day("2026-12-01", installers: group(2, 1), patch: group(0, 4))
        XCTAssertEqual(AlertMetric.appInstallersAtLevelCount.rawValue, "app_installers_at_level_count")
        XCTAssertEqual(AlertMetric.patchPoliciesAtLevelCount.rawValue, "patch_policies_at_level_count")
        XCTAssertEqual(AlertMetric.appInstallersAtLevelCount.value(in: summary), 3)
        XCTAssertEqual(AlertMetric.patchPoliciesAtLevelCount.value(in: summary), 4)
        XCTAssertFalse(AlertMetric.appInstallersAtLevelCount.isPercentage)
        XCTAssertFalse(AlertMetric.patchPoliciesAtLevelCount.isPercentage)
    }

    func testAMeasuredZeroIsZeroAndAnUnmeasuredGroupIsAbsent() {
        let measured = day("2026-12-01", installers: group(0, 0))
        XCTAssertEqual(AlertMetric.appInstallersAtLevelCount.value(in: measured), 0)
        XCTAssertNil(AlertMetric.patchPoliciesAtLevelCount.value(in: measured))
        let rule = AlertRule(metric: "patch_policies_at_level_count", when: "above", threshold: 0)
        XCTAssertTrue(
            MetricAlertEvaluator.evaluate(rules: [rule], current: measured, prior: nil).isEmpty)
    }

    func testAboveRuleFiresWithACountMessage() {
        let rule = AlertRule(metric: "app_installers_at_level_count", when: "above", threshold: 2)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule], current: day("2026-12-01", installers: group(2, 1)), prior: nil)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.metricLabel, "App Installers deployments at a level")
        XCTAssertTrue(hits.first?.message.hasPrefix("3 — above threshold 2") ?? false,
                      hits.first?.message ?? "")
    }

    func testADropIsSkippedAcrossAChangeOfLevelsAndFiresWithinOneBasis() {
        let rule = AlertRule(metric: "patch_policies_at_level_count", when: "drops_more_than",
                             threshold: 2)
        let prior = day("2026-11-30", patch: group(3, 3))
        let sameLevels = day("2026-12-01", patch: group(0, 0))
        XCTAssertEqual(
            MetricAlertEvaluator.evaluate(rules: [rule], current: sameLevels, prior: prior).count, 1)
        let newLevels = day("2026-12-01", patch: group(0, 0, levels: (20, 40)))
        XCTAssertTrue(
            MetricAlertEvaluator.evaluate(rules: [rule], current: newLevels, prior: prior).isEmpty,
            "a count judged at other levels is not the same figure")
    }
}
