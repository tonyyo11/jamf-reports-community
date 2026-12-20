import XCTest
@testable import JamfReports

final class IssuesBlockTextTests: XCTestCase {

    private let pro = EnvironmentProducts(products: [.jamfPro], composition: .unknown)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func day(_ number: Int) -> String { String(format: "2026-11-%02d", number) }

    private func summary(
        _ number: Int, total: Int = 100, fileVault: Double? = nil, patch: Double? = nil,
        stale: Int? = nil, patchBasis: String? = nil, mobile: MobileSummary? = nil
    ) -> DailySummary {
        DailySummary(
            date: day(number), totalDevices: total, fileVaultPct: fileVault, compliancePct: nil,
            staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: patch,
            source: "jamf-cli", patchPctBasis: patchBasis, mobile: mobile)
    }

    private func health(
        _ summaries: [DailySummary], rules: [AlertRule] = [], unreadable: Bool = false
    ) -> OverviewHealth {
        OverviewHealth.build(
            summaries: summaries, rules: rules, products: pro, rulesUnreadable: unreadable,
            now: now)
    }

    private func firstRow(_ figure: IssueFigure, _ health: OverviewHealth) throws -> IssueRow {
        try XCTUnwrap(health.crossed.first { $0.figure == figure }, "\(health.crossed)")
    }

    /// A crossed figure marks its score card with the block's level and age; a figure the
    /// block does not list leaves its card alone.
    @MainActor
    func testACrossedFigureMarksItsScoreCard() throws {
        let h = health([summary(8, fileVault: 85), summary(9, fileVault: 84)])
        let row = try XCTUnwrap(ScoreCardFigures.crossedRow(for: .fileVault, in: h))
        let caption = try XCTUnwrap(IssuesBlockText.cardCaption(row, format: .standard))
        XCTAssertTrue(caption.hasPrefix("Below 90.0% · since "), caption)
        XCTAssertNil(ScoreCardFigures.crossedRow(for: .stale, in: h))
        let card = ScoreCardFigures.make(
            metric: .fileVault, points: [], demoValues: [85, 84], comparable: true,
            labels: MetricLabelInputs(benchmarkLabel: "CIS", edrAgentName: nil, complianceIsProxy: false,
                                     staleDays: 30),
            format: .standard, staleRule: StaleRule(days: 30), crossed: row,
            unaged: nil)
        XCTAssertTrue(card.isCrossed)
        XCTAssertEqual(card.subText, caption)
    }

    // MARK: - Value and level

    func testPercentFigureKeepsItsValueApartFromTheLevel() throws {
        let row = try firstRow(.fileVault, health([summary(9, fileVault: 89.6)]))
        XCTAssertEqual(IssuesBlockText.title(row), "FileVault · Macs")
        XCTAssertEqual(IssuesBlockText.value(row, format: .standard), "89.6%")
        XCTAssertEqual(IssuesBlockText.value(row, format: .whole), "89.6%")
        XCTAssertEqual(IssuesBlockText.level(row, format: .standard), "below 90.0%")
        XCTAssertEqual(IssuesBlockText.level(row, format: .whole), "below 90%")
    }

    func testPercentFigureRoundsToTheFormat() throws {
        let row = try firstRow(.patch, health([summary(9, patch: 70.2)]))
        XCTAssertEqual(IssuesBlockText.value(row, format: .standard), "70.2%")
        XCTAssertEqual(IssuesBlockText.value(row, format: .whole), "70%")
        XCTAssertEqual(IssuesBlockText.level(row, format: .whole), "below 80%")
    }

    func testStaleShareShowsItsCountTotalAndShare() throws {
        let row = try firstRow(.staleMacs, health([summary(9, total: 40, stale: 3)]))
        XCTAssertEqual(IssuesBlockText.value(row, format: .standard), "3 of 40 (7.5%)")
        XCTAssertEqual(IssuesBlockText.value(row, format: .whole), "3 of 40 (8%)")
        XCTAssertEqual(IssuesBlockText.level(row, format: .standard), "above 5.0%")
        XCTAssertEqual(IssuesBlockText.level(row, format: .whole), "above 5%")
    }

    func testCountFigureIsAnInteger() throws {
        let mobile = MobileSummary(managed: 10, unmanaged: 0, jailbroken: 2)
        let row = try firstRow(.jailbroken, health([summary(9, mobile: mobile)]))
        XCTAssertEqual(IssuesBlockText.value(row, format: .standard), "2 devices")
        XCTAssertNil(IssuesBlockText.level(row, format: .standard), "any count is over 0")
    }

    func testAdminCountRuleOnAStaleFigureReadsAsACount() throws {
        let rule = AlertRule(metric: "stale_count", when: "above", threshold: 10)
        let row = try firstRow(
            .staleMacs, health([summary(9, total: 40, stale: 12)], rules: [rule]))
        XCTAssertEqual(IssuesBlockText.value(row, format: .standard), "12 Macs")
        XCTAssertEqual(IssuesBlockText.level(row, format: .standard), "above 10")
    }

    // MARK: - Age

    func testDatedAgeNamesTheRunStartAndItsMeasuredDays() throws {
        let days = [summary(6, patch: 90), summary(7, patch: 70), summary(8, patch: 75),
                    summary(9, patch: 60)]
        let row = try firstRow(.patch, health(days))
        XCTAssertEqual(IssuesBlockText.age(row), "since Nov 7 (3 days measured)")
    }

    /// A run that starts on the judged day is new: "today" only when that day is today.
    func testARunStartingOnTheJudgedDayIsNew() throws {
        let row = try firstRow(.patch, health([summary(8, patch: 90), summary(9, patch: 60)]))
        XCTAssertEqual(IssuesBlockText.age(row, today: day(9)), "new today")
        XCTAssertEqual(IssuesBlockText.age(row, today: day(10)), "new on Nov 9")
    }

    func testBasisChangeEndsTheRunWithItsOwnWording() throws {
        let days = [summary(7, patch: 70, patchBasis: "per-title"),
                    summary(8, patch: 70, patchBasis: "per-device"),
                    summary(9, patch: 60, patchBasis: "per-device")]
        let row = try firstRow(.patch, health(days))
        XCTAssertEqual(IssuesBlockText.age(row), "since Nov 8 · measured differently before")
    }

    func testARunToTheOldestDayReadsSinceAtLeast() throws {
        let row = try firstRow(.patch, health([summary(8, patch: 70), summary(9, patch: 60)]))
        XCTAssertEqual(IssuesBlockText.age(row), "since at least Nov 8")
    }

    func testANotCrossedRowHasNoAge() {
        let result = health([summary(9, fileVault: 99)])
        XCTAssertNil(IssuesBlockText.age(
            IssueRow(key: "k", figure: .fileVault, comparison: .below, level: 90, value: 99,
                     count: nil, total: nil, state: .notCrossed, runStart: nil, measuredDays: 0,
                     ageKind: nil, link: nil)))
        XCTAssertTrue(result.crossed.isEmpty)
    }

    // MARK: - Other lines

    func testNotMeasuredNamesTheLastMeasuredDay() throws {
        let result = health([summary(8, fileVault: 99, patch: 95), summary(9, fileVault: 99)])
        let row = try XCTUnwrap(result.notMeasured.first)
        XCTAssertEqual(
            IssuesBlockText.notMeasured(row), "Patch compliance · Macs: not measured since Nov 8")
        XCTAssertNil(IssuesBlockText.emptyState(result), "an unmeasured row withholds the all clear")
    }

    func testNotCollectedListsTheFigures() {
        // A mobile block that reports no stale, OS or jailbreak figure; a Mac-only workspace names none.
        let result = health([
            summary(8, mobile: MobileSummary(managed: 10, unmanaged: 0)),
            summary(9, fileVault: 99, patch: 95, stale: 0),
        ])
        XCTAssertEqual(
            IssuesBlockText.notCollected(result.notCollected),
            "Not collected in this workspace: Stale mobile devices · Mobile, On current OS · Mobile, "
                + "and Jailbroken devices · Mobile")
        XCTAssertNil(IssuesBlockText.notCollected([]))
    }

    func testRulesUnreadableWording() {
        XCTAssertEqual(
            IssuesBlockText.rulesUnreadable, "Alert rules could not be read; using built-in levels")
    }

    func testEmptyStates() {
        XCTAssertEqual(
            IssuesBlockText.emptyState(health([summary(9, fileVault: 99, patch: 95, stale: 0)])),
            "Nothing over its level")
        let cloud = EnvironmentProducts(products: [.securityCloud], composition: .unknown)
        let none = OverviewHealth.build(
            summaries: [summary(9, fileVault: 10)], rules: [], products: cloud, now: now)
        XCTAssertEqual(IssuesBlockText.emptyState(none), "No figure is watched for this workspace")
        XCTAssertNil(IssuesBlockText.emptyState(health([summary(9, fileVault: 10)])))
    }

    func testNoSummariesHasNoJudgedDay() {
        XCTAssertNil(health([]).judgedDay, "the block draws nothing")
    }

    func testHeadingNamesTheJudgedDay() {
        XCTAssertEqual(IssuesBlockText.heading(judgedDay: day(9)), "Issues as of Nov 9")
    }

    // MARK: - Link and sentence

    func testLinkOnlyWhenTheScreenIsReachable() throws {
        let row = try firstRow(.fileVault, health([summary(9, fileVault: 80)]))
        XCTAssertEqual(IssuesBlockText.link(row) { _ in true }, .devices, "the Macs behind it")
        XCTAssertEqual(IssuesBlockText.link(row) { $0 != .devices }, .securityPosture,
                       "no device list (Jamf Protect only): its screen")
        XCTAssertNil(IssuesBlockText.link(row) { _ in false })
        let school = EnvironmentProducts(products: [.jamfSchool], composition: .unknown)
        let stale = try XCTUnwrap(OverviewHealth.build(
            summaries: [summary(9, total: 40, stale: 3)], rules: [], products: school, now: now
        ).crossed.first)
        XCTAssertNil(IssuesBlockText.link(stale) { _ in true }, "School has no screen for it")
    }

    func testDeviceRowsCarryTheirListAndCountsCarryTheFigure() throws {
        let fileVault = try firstRow(.fileVault, health([summary(9, fileVault: 80)]))
        XCTAssertEqual(fileVault.query, DeviceQuery(
            platforms: [.macOS], predicates: [.reading(.fileVault, .off)]), "a share: no figure")
        let stale = try firstRow(.staleMacs, health([summary(9, total: 40, stale: 3)]))
        XCTAssertEqual(stale.query, DeviceQuery(
            platforms: [.macOS], predicates: [.reason(.stale)],
            shown: ShownFigure(count: 3, figure: .staleMacs)))
        let school = EnvironmentProducts(products: [.jamfSchool], composition: .unknown)
        XCTAssertNil(IssueFigure.staleMacs.query(shown: 3, in: school))
        XCTAssertEqual(IssueFigure.staleDevices.query(shown: 4, in: school)?.platforms,
                       DevicePlatform.mobile, "School's summary counts its Macs apart")
        XCTAssertNil(IssueFigure.protectHighAlerts.query(shown: 2, in: school), "alerts, not devices")
    }

    /// A row's list holds the devices its figure counts. A figure the setting never narrows
    /// (`scopeReach` none: patch compliance, the Protect counts) opens with unmanaged devices in;
    /// one it narrows opens with them out, so the list keeps the setting's filter.
    func testEveryIssueRowListsTheDevicesItsFigureCounts() throws {
        let day9 = DailySummary(
            date: day(9), totalDevices: 100, fileVaultPct: 80, compliancePct: nil, staleCount: 10,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: 60, source: "jamf-cli")
        let rows = health([day9]).crossed
        let wholeFleet: Set<IssueFigure> = [.patch, .protectDisconnected, .protectSignaturesBehind]
        for figure in wholeFleet {
            let query = try XCTUnwrap(figure.query(shown: 1, in: pro), "\(figure)")
            XCTAssertTrue(query.listsWholeFleet, "\(figure) counts unmanaged Macs")
        }
        XCTAssertTrue(try XCTUnwrap(rows.first { $0.figure == .patch }?.query).listsWholeFleet,
                      "the row a day builds carries the same query")
        for figure in IssueFigure.allCases {
            guard let query = figure.query(shown: 1, in: pro) else { continue }
            XCTAssertEqual(query.listsWholeFleet, wholeFleet.contains(figure),
                           "\(figure): \(figure.metric.scopeReach)")
            XCTAssertEqual(query.listsWholeFleet, figure.metric.scopeReach == .none, "\(figure)")
        }
        XCTAssertFalse(try XCTUnwrap(rows.first { $0.figure == .fileVault }?.query).listsWholeFleet)
        XCTAssertFalse(try XCTUnwrap(rows.first { $0.figure == .staleMacs }?.query).listsWholeFleet)
    }

    func testARowReadsAsOneSentence() throws {
        let row = try firstRow(.patch, health([summary(8, patch: 90), summary(9, patch: 60)]))
        XCTAssertEqual(
            IssuesBlockText.sentence(row, format: .standard),
            "Patch compliance · Macs, 60.0%, below 80.0%, new on Nov 9")
    }

    // MARK: - Demo

    func testDemoWorkspacesDrawTheBlockAndMostShowAnAgedRow() {
        var aged: [String] = []
        for profile in DemoData.cliProfiles.map(\.name) {
            let result = OverviewHealth.build(
                summaries: DemoData.fleetSummaries(for: profile), rules: [],
                products: DemoData.environmentProducts(for: profile), now: now)
            XCTAssertNotNil(result.judgedDay, profile)
            if result.crossed.contains(where: { IssuesBlockText.age($0) != nil }) {
                aged.append(profile)
            }
        }
        XCTAssertGreaterThanOrEqual(aged.count, 3, "\(aged)")
    }

    /// Every day a screen shows reads "Dec 13": no view formats a day with the AI input's
    /// sanitiser, which prints "unknown date" for a day it cannot read.
    /// The day follows the user's locale, so a translated sentence does not carry an English month.
    func testDayFollowsTheLocale() throws {
        let date = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-12-13"))
        XCTAssertEqual(IssuesBlockText.day(date, locale: Locale(identifier: "en_US")), "Dec 13")
        XCTAssertTrue(IssuesBlockText.day(date, locale: Locale(identifier: "fr")).contains("déc"))
    }

    func testNoScreenFormatsADayWithTheAIInputSanitiser() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/JamfReports/Views").standardized
        let files = try XCTUnwrap(FileManager.default.enumerator(atPath: views.path))
            .compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains("safeDate("), file)
        }
        XCTAssertEqual(IssuesBlockText.day("2026-12-13"), "Dec 13")
        XCTAssertEqual(IssuesBlockText.day("2026-12-13T08:00:00Z"), "Dec 13")
        let date = SummaryJSONParser.dateFormatter.date(from: "2025-03-02")!
        let now = SummaryJSONParser.dateFormatter.date(from: "2026-12-14")!
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(IssuesBlockText.day(date, locale: en, yearUnlessCurrent: true, now: now), "Mar 2, 2025")
        XCTAssertEqual(IssuesBlockText.day(date, locale: en, yearUnlessCurrent: true, now: date), "Mar 2")
        XCTAssertEqual(IssuesBlockText.day("not a day"), "not a day")
    }
}

