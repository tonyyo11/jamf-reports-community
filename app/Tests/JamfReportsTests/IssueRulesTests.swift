import XCTest
@testable import JamfReports

final class IssueRulesTests: XCTestCase {

    // MARK: - Fixtures

    private let pro = EnvironmentProducts(products: [.jamfPro], composition: .unknown)
    private let school = EnvironmentProducts(products: [.jamfSchool], composition: .unknown)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func day(_ number: Int) -> String { String(format: "2026-11-%02d", number) }

    private func summary(
        _ number: Int, total: Int = 100, fileVault: Double? = nil, patch: Double? = nil,
        stale: Int? = nil, patchBasis: String? = nil, mobile: MobileSummary? = nil,
        protectHigh: Int? = nil
    ) -> DailySummary {
        DailySummary(
            date: day(number), totalDevices: total, fileVaultPct: fileVault, compliancePct: nil,
            staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: patch,
            source: "jamf-cli", patchPctBasis: patchBasis, mobile: mobile,
            protectOpenAlerts: protectHigh, protectAlertCounts: protectHigh.map { ["high": $0] })
    }

    private func mobile(stale: Int?, of devices: Int, jailbroken: Int? = nil, days: Int = 30)
        -> MobileSummary {
        MobileSummary(
            managed: devices, unmanaged: 0, stale: stale, staleDays: days,
            staleAges: StaleAgeCounts(lastSeen: Array(repeating: now, count: devices), now: now),
            jailbroken: jailbroken)
    }

    private func rule(_ metric: String, _ when: String, _ level: Double) -> AlertRule {
        AlertRule(metric: metric, when: when, threshold: level)
    }

    private func health(
        _ summaries: [DailySummary], rules: [AlertRule] = [], products: EnvironmentProducts? = nil
    ) -> OverviewHealth {
        OverviewHealth.build(
            summaries: summaries, rules: rules, products: products ?? pro, now: now)
    }

    private func figures(_ rules: [IssueRule]) -> [IssueFigure] { rules.map(\.figure) }

    // MARK: - Resolution

    func testBuiltInLevelsForJamfPro() {
        let rules = IssueRules.resolve([], products: pro)
        XCTAssertEqual(figures(rules), [
            .fileVault, .patch, .staleMacs, .staleDevices, .onCurrentOS, .jailbroken])
        XCTAssertEqual(rules.first { $0.figure == .fileVault }?.level, 90)
        XCTAssertEqual(rules.first { $0.figure == .staleMacs }?.isShare, true)
    }

    func testAdminLevelReplacesTheBuiltInOne() {
        let rules = IssueRules.resolve([rule("filevault_pct", "below", 95)], products: pro)
        let fileVault = rules.filter { $0.figure == .fileVault }
        XCTAssertEqual(fileVault.map(\.level), [95])
    }

    func testTwoAdminRulesOnOneFigureAreTwoRows() {
        let rules = [rule("patch_pct", "below", 85), rule("patch_pct", "below", 70)]
        let rows = health([summary(9, patch: 60)], rules: rules).crossed
        XCTAssertEqual(rows.filter { $0.figure == .patch }.map(\.level), [85, 70])
        XCTAssertEqual(Set(rows.map(\.key)).count, rows.count)
    }

    func testDropRulesAndOtherMetricsAreIgnored() {
        let rules = IssueRules.resolve(
            [rule("filevault_pct", "drops_more_than", 5), rule("sip_pct", "below", 99)],
            products: pro)
        XCTAssertEqual(rules.first { $0.figure == .fileVault }?.level, 90)
        XCTAssertEqual(rules.count, 6)
    }

    func testAlertsDisabledStillSetsTheLevels() {
        let alerts = AlertsConfig(enabled: false, rules: [rule("filevault_pct", "below", 95)])
        let result = health([summary(9, fileVault: 93)], rules: alerts.resolvedRules)
        XCTAssertEqual(result.crossed.first?.level, 95)
        XCTAssertEqual(result.crossed.first?.figure, .fileVault)
    }

    func testProductFilter() {
        XCTAssertEqual(
            figures(IssueRules.resolve([], products: school)),
            [.staleMacs, .staleDevices, .onCurrentOS, .jailbroken])
        let protect = EnvironmentProducts(products: [.protect], composition: .unknown)
        XCTAssertEqual(
            figures(IssueRules.resolve([], products: protect)),
            [.protectHighAlerts, .protectDisconnected, .protectSignaturesBehind])
    }

    func testNeverMeasuredFigureIsNotCollectedAndDoesNotBlockTheAllClear() {
        let result = health([summary(9, fileVault: 99, patch: 95, stale: 0)])
        XCTAssertTrue(result.notCollected.isEmpty, "no mobile block on any day: Mac-only")
        XCTAssertTrue(result.crossed.isEmpty)
        XCTAssertTrue(result.notMeasured.isEmpty)
        XCTAssertTrue(result.hasApplicableRule)
    }

    func testNoApplicableRule() {
        let cloud = EnvironmentProducts(products: [.securityCloud], composition: .unknown)
        let result = health([summary(9, fileVault: 10)], products: cloud)
        XCTAssertFalse(result.hasApplicableRule)
        XCTAssertTrue(result.notCollected.isEmpty)
        let unmeasured = health([summary(9)])
        XCTAssertFalse(unmeasured.hasApplicableRule)
        XCTAssertEqual(unmeasured.notCollected, [.fileVault, .patch, .staleMacs])
    }

    func testMobileFiguresAreNotCollectedOnlyOnceAMobileBlockWasLoaded() {
        let withMobile = health([
            summary(8, fileVault: 99, patch: 95, stale: 0, mobile: mobile(stale: 0, of: 10)),
            summary(9, fileVault: 99, patch: 95, stale: 0),
        ])
        XCTAssertEqual(withMobile.notCollected, [.onCurrentOS, .jailbroken])
        let macOnly = health([summary(8, fileVault: 99, patch: 95, stale: 0),
                              summary(9, fileVault: 99, patch: 95, stale: 0)])
        XCTAssertTrue(macOnly.notCollected.isEmpty)
    }

    func testZeroSummaries() {
        let result = health([])
        XCTAssertNil(result.judgedDay)
        XCTAssertFalse(result.hasApplicableRule)
        XCTAssertTrue(result.crossed.isEmpty && result.notMeasured.isEmpty)
        XCTAssertTrue(result.notCollected.isEmpty)
        XCTAssertEqual(result.cacheSource, .neverFetchedLive)
    }

    // MARK: - Stale share and counts

    func testShareWithAZeroTotalIsNotMeasured() {
        let result = health([summary(9, total: 0, stale: 3)])
        XCTAssertNil(DailySummary.staleShare(of: result.summaries[0]))
        XCTAssertTrue(result.notCollected.contains(.staleMacs))
    }

    func testOneStaleDeviceIsNotCrossedAndTwoAre() {
        let one = IssueRules.evaluate(
            summaries: [summary(9, total: 12, stale: 1)],
            rules: IssueRules.resolve([], products: pro), products: pro)
        XCTAssertEqual(one.rows.first { $0.figure == .staleMacs }?.state, .notCrossed)
        let two = health([summary(9, total: 12, stale: 2)]).crossed
        let row = two.first { $0.figure == .staleMacs }
        XCTAssertEqual(row?.count, 2)
        XCTAssertEqual(row?.total, 12)
        XCTAssertEqual(row?.value ?? 0, 200.0 / 12.0, accuracy: 0.0001)
    }

    func testTwoStaleDevicesUnderTheShareLevelAreNotCrossed() {
        XCTAssertTrue(health([summary(9, total: 100, stale: 2)]).crossed.isEmpty)
    }

    func testAdminCountRuleOnStaleReadsTheCountWithNoFloor() {
        let rules = [rule("stale_count", "above", 0)]
        let row = health([summary(9, total: 500, stale: 1)], rules: rules).crossed.first
        XCTAssertEqual(row?.figure, .staleMacs)
        XCTAssertEqual(row?.value, 1)
        XCTAssertNil(row?.total)
        let mobileRule = [rule("mobile_stale_count", "above", 10)]
        let result = health(
            [summary(9, mobile: mobile(stale: 12, of: 40))], rules: mobileRule)
        XCTAssertEqual(result.crossed.first { $0.figure == .staleDevices }?.value, 12)
    }

    func testMobileShareUsesTheDevicesThatReportADate() {
        let result = health([summary(9, mobile: mobile(stale: 3, of: 40))])
        let row = result.crossed.first { $0.figure == .staleDevices }
        XCTAssertEqual(row?.count, 3)
        XCTAssertEqual(row?.total, 40)
    }

    // MARK: - State

    func testStates() {
        let rows = IssueRules.evaluate(
            summaries: [summary(8, fileVault: 99, patch: 70), summary(9, fileVault: 80)],
            rules: IssueRules.resolve([], products: pro), products: pro).rows
        XCTAssertEqual(rows.first { $0.figure == .fileVault }?.state, .crossed)
        XCTAssertEqual(rows.first { $0.figure == .patch }?.state, .notMeasured(lastMeasured: day(8)))
        XCTAssertNil(rows.first { $0.figure == .patch }?.value)
        let clear = IssueRules.evaluate(
            summaries: [summary(9, fileVault: 99)],
            rules: IssueRules.resolve([], products: pro), products: pro).rows
        XCTAssertEqual(clear.first?.state, .notCrossed)
    }

    func testNotMeasuredRowKeepsTheAllClearFromReading() {
        let result = health([summary(8, fileVault: 99, patch: 95), summary(9, fileVault: 99)])
        XCTAssertEqual(result.notMeasured.map(\.figure), [.patch])
        XCTAssertTrue(result.crossed.isEmpty)
    }

    // MARK: - Age

    func testAgeStopsAtTheFirstNotCrossedDay() {
        let days = [summary(5, patch: 90), summary(6, patch: 70), summary(7, patch: 75),
                    summary(8, patch: 79), summary(9, patch: 60)]
        let row = health(days).crossed.first
        XCTAssertEqual(row?.runStart, day(6))
        XCTAssertEqual(row?.measuredDays, 4)
        XCTAssertEqual(row?.ageKind, .dated)
    }

    func testAgeSkipsADayThatDidNotMeasureTheFigure() {
        let days = [summary(6, patch: 90), summary(7, patch: 70), summary(8),
                    summary(9, patch: 60)]
        let row = health(days).crossed.first
        XCTAssertEqual(row?.runStart, day(7))
        XCTAssertEqual(row?.measuredDays, 2)
        XCTAssertEqual(row?.ageKind, .dated)
    }

    func testAgeEndsAtABasisChange() {
        let days = [summary(6, patch: 70, patchBasis: "per-title"),
                    summary(7, patch: 70, patchBasis: "per-device"),
                    summary(8, patch: 70, patchBasis: "per-device"),
                    summary(9, patch: 60, patchBasis: "per-device")]
        let row = health(days).crossed.first
        XCTAssertEqual(row?.runStart, day(7))
        XCTAssertEqual(row?.measuredDays, 3)
        XCTAssertEqual(row?.ageKind, .measuredDifferentlyBefore)
    }

    func testAgeReachesTheOldestMeasuredDay() {
        let days = [summary(7, patch: 70), summary(8, patch: 70), summary(9, patch: 60)]
        let row = health(days).crossed.first
        XCTAssertEqual(row?.runStart, day(7))
        XCTAssertEqual(row?.measuredDays, 3)
        XCTAssertEqual(row?.ageKind, .sinceAtLeast)
    }

    func testAgeOfAFigureCrossedOnlyOnTheJudgedDay() {
        let row = health([summary(8, patch: 90), summary(9, patch: 60)]).crossed.first
        XCTAssertEqual(row?.runStart, day(9))
        XCTAssertEqual(row?.measuredDays, 1)
    }

    func testSummariesInAnyOrderAreJudgedByDate() {
        let result = health([summary(9, patch: 60), summary(8, patch: 90)])
        XCTAssertEqual(result.judgedDay, day(9))
        XCTAssertEqual(result.crossed.first?.measuredDays, 1)
    }

    // MARK: - Order and keys

    func testRowOrder() {
        let days = [
            summary(3, fileVault: 80, patch: 70, stale: 0), summary(4, fileVault: 99, patch: 70),
            summary(5, fileVault: 80, patch: 70), summary(6, fileVault: 80, patch: 70),
        ]
        let rows = health(days).crossed
        // Patch: since at least the 3rd. FileVault: back to the 5th. Dated rows first.
        XCTAssertEqual(rows.map(\.figure), [.fileVault, .patch])
        XCTAssertEqual(rows.map(\.ageKind), [.dated, .sinceAtLeast])
        let tied = health([summary(9, fileVault: 80, patch: 70)]).crossed
        XCTAssertEqual(tied.map(\.figure), [.fileVault, .patch])
    }

    func testKeyIsFigureComparisonAndLevel() {
        let row = health([summary(9, fileVault: 80)]).crossed.first
        XCTAssertEqual(row?.key, "fileVault|below|90")
        XCTAssertEqual(row?.link, .securityPosture)
    }

    func testLinks() {
        XCTAssertNil(IssueFigure.staleMacs.link(in: school))
        XCTAssertEqual(IssueFigure.staleMacs.link(in: pro), .outreach)
        XCTAssertEqual(IssueFigure.jailbroken.link(in: school), .schoolDevices)
        XCTAssertEqual(IssueFigure.jailbroken.link(in: pro), .mobileFleet)
    }

    func testProtectFigureRow() {
        let protect = EnvironmentProducts(products: [.protect], composition: .unknown)
        let row = health([summary(9, protectHigh: 4)], products: protect).crossed.first
        XCTAssertEqual(row?.figure, .protectHighAlerts)
        XCTAssertEqual(row?.value, 4)
    }

    // MARK: - Health fields

    func testCacheSourceFollowsTheTrendStoreDerivation() {
        let live = OverviewHealth.build(
            summaries: [summary(9)], rules: [], products: pro,
            summaryWrittenAt: now.addingTimeInterval(-3600), now: now)
        XCTAssertEqual(live.cacheSource, .fresh)
        let old = OverviewHealth.build(
            summaries: [summary(9)], rules: [], products: pro,
            summaryWrittenAt: now.addingTimeInterval(-40 * 3600), now: now)
        XCTAssertEqual(old.cacheSource, .stale(at: now.addingTimeInterval(-40 * 3600)))
        let demoSource = DailySummary(
            date: day(9), totalDevices: 1, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        XCTAssertEqual(
            OverviewHealth.build(
                summaries: [demoSource], rules: [], products: pro,
                summaryWrittenAt: now, now: now).cacheSource,
            .neverFetchedLive)
    }

    func testUnreadableRulesFlagIsCarried() {
        let result = OverviewHealth.build(
            summaries: [summary(9)], rules: [], products: pro, rulesUnreadable: true)
        XCTAssertTrue(result.rulesUnreadable)
    }

    // MARK: - Stale share and total

    func testStaleAgeTotalEqualsTheDevicesWithALastSeenDate() {
        let seen = [now, now.addingTimeInterval(-40 * 86_400), now.addingTimeInterval(-2_000 * 86_400)]
        XCTAssertEqual(StaleAgeCounts(lastSeen: seen, now: now).total, 3)
        let devices = [
            MobileSummary.Device(lastSeen: now), MobileSummary.Device(lastSeen: seen[1]),
            MobileSummary.Device(lastSeen: nil), MobileSummary.Device(lastSeen: seen[2]),
        ]
        let built = MobileSummary.build(devices, latestByFeed: [:], staleDays: 30, now: now)
        XCTAssertEqual(built?.staleAges?.total, 3)
        XCTAssertEqual(built?.stale, 2)
        XCTAssertEqual(built?.staleShare ?? 0, 200.0 / 3.0, accuracy: 0.0001)
    }

    func testStaleShareMatchesTheOldInlineCalculations() {
        let day = summary(9, total: 120, stale: 7)
        XCTAssertEqual(day.staleShare, (Double(7) / Double(120)) * 100)
        XCTAssertNil(summary(9, total: 120, stale: nil).staleShare)
        XCTAssertNil(summary(9, total: 0, stale: 3).staleShare)
        XCTAssertNil(MobileSummary(managed: 1, unmanaged: 0, stale: 1).staleShare)
        XCTAssertNil(mobile(stale: nil, of: 5).staleShare)
        XCTAssertNil(mobile(stale: 0, of: 0).staleShare)
    }
}

private extension DailySummary {
    static func staleShare(of summary: DailySummary) -> Double? { summary.staleShare }
}
