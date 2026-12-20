import XCTest
@testable import JamfReports

/// The Overview's score-card figures (value, change, caption, verdict) from a store's points
/// and from the demo series.
@MainActor
final class ScoreCardFiguresTests: XCTestCase {
    private let labels = MetricLabelInputs(
        benchmarkLabel: "CIS Level 1", edrAgentName: nil, complianceIsProxy: false, staleDays: 30)
    private let rule = StaleRule(days: 30)

    private func day(
        _ date: String, fileVault: Double?, stale: Int?, score: Double? = nil,
        basis: String? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 100, fileVaultPct: fileVault, compliancePct: nil,
            staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", securityScore: score, securityScoreBasis: basis)
    }

    private lazy var store = TrendStore(summaries: [
        day("2026-10-01", fileVault: 80, stale: 10, score: 90, basis: "a"),
        day("2026-10-02", fileVault: 85, stale: 12, score: 79, basis: "b"),
    ], range: .all)

    private func figure(_ metric: TrendSeries.Metric) -> ScoreCardFigure {
        ScoreCardFigures.make(
            metric: metric, points: store.currentPoints(metric: metric), demoValues: nil,
            comparable: store.latestValuesComparable(metric: metric), labels: labels,
            format: .standard, staleRule: rule,
            unaged: nil)
    }

    /// The Stale card's value is the newest day's count, so its title names the days that day
    /// counted under (`staleRule`), not the configured ones the labels carry.
    func testTheStaleCardNamesTheDaysTheDayWasCountedUnder() {
        func title(counted: StaleRule) -> String {
            ScoreCardFigures.make(
                metric: .stale, points: store.currentPoints(metric: .stale), demoValues: nil,
                comparable: true, labels: MetricLabelInputs(
                    benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false,
                    staleDays: 30),
                format: .standard, staleRule: counted, unaged: nil).title
        }
        XCTAssertEqual(title(counted: StaleRule(days: 14)), "Stale Computers (>14d)")
        XCTAssertEqual(title(counted: StaleRule(days: 30)), "Stale Computers (>30d)")
    }

    func testAShareThatRoseIsBetterAndNamesTheDayItComparesWith() throws {
        let fileVault = figure(.fileVault)
        XCTAssertEqual(fileVault.title, TrendSeries.Metric.fileVault.displayLabel(labels))
        XCTAssertEqual(fileVault.valueText, PercentFormat.standard.text(85))
        XCTAssertEqual(fileVault.deltaText, "+5.0pp")
        XCTAssertEqual(fileVault.trend, .up)
        XCTAssertFalse(fileVault.isDanger)
        XCTAssertEqual(fileVault.sparkline, [80, 85])
        XCTAssertEqual(fileVault.sparkDomain, 0...100)
        XCTAssertEqual(fileVault.labelLineLimit, 2)
        let date = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-10-01"))
        XCTAssertEqual(fileVault.subText,
                       "vs \(IssuesBlockText.day(date))")
    }

    func testARisingStaleCountIsWorseAndDanger() {
        let stale = figure(.stale)
        XCTAssertEqual(stale.valueText, "12")
        XCTAssertEqual(stale.deltaText, "+2")
        XCTAssertEqual(stale.trend, .down)
        XCTAssertTrue(stale.isDanger)
        XCTAssertNil(stale.sparkDomain)
        XCTAssertEqual(stale.title, "Stale Computers (>30d)")
    }

    /// Two scores on different bases have no change between them.
    func testScoresAcrossABasisChangeAreNotComparable() {
        let score = figure(.securityScore)
        XCTAssertEqual(score.deltaText, "Not comparable")
        XCTAssertEqual(score.trend, .flat)
        XCTAssertFalse(score.isDanger)
    }

    func testAnUnreportedMetricShowsADashAndSaysSo() {
        let patch = figure(.patch)
        XCTAssertEqual(patch.valueText, "--")
        XCTAssertEqual(patch.subText, "Not reported by this profile")
        XCTAssertNil(patch.deltaText)
        XCTAssertEqual(patch.trend, .flat)
        XCTAssertFalse(patch.isDanger)
        XCTAssertEqual(patch.sparkline, [])
    }

    func testOneValueHasNoChange() {
        let one = TrendStore(summaries: [day("2026-10-02", fileVault: 85, stale: 12)], range: .all)
        let figure = ScoreCardFigures.make(
            metric: .fileVault, points: one.currentPoints(metric: .fileVault), demoValues: nil,
            comparable: one.latestValuesComparable(metric: .fileVault), labels: labels,
            format: .standard, staleRule: rule,
            unaged: nil)
        XCTAssertEqual(figure.valueText, PercentFormat.standard.text(85))
        XCTAssertNil(figure.deltaText)
        XCTAssertNil(figure.subText)
    }

    /// Every metric on the fixture store and on the demo series: a value or the dash, a change
    /// only with two values, and the compliance title held to one line.
    func testEveryMetricOnTheStoreAndTheDemoSeries() {
        let demo = DemoData.trends(for: DemoData.org.profile)
        for metric in TrendSeries.Metric.allCases {
            let live = figure(metric)
            let values = store.currentPoints(metric: metric).map(\.value)
            XCTAssertEqual(live.valueText == "--", values.isEmpty, "\(metric)")
            XCTAssertEqual(live.deltaText != nil, values.count >= 2, "\(metric)")
            XCTAssertEqual(live.labelLineLimit, metric == .compliance ? 1 : 2, "\(metric)")
            let demoFigure = ScoreCardFigures.make(
                metric: metric, points: [], demoValues: demo[metric] ?? [], comparable: true,
                labels: labels, format: .standard, staleRule: rule,
                unaged: nil)
            let demoValues = demo[metric] ?? []
            XCTAssertEqual(demoFigure.sparkline, demoValues, "\(metric)")
            XCTAssertEqual(demoFigure.deltaText != nil, demoValues.count >= 2, "\(metric)")
            // Demo mode has no dated points, so no "vs" day; Active Devices keeps its rule.
            if !demoValues.isEmpty {
                XCTAssertEqual(demoFigure.subText, metric == .activeDevices
                    ? rule.checkedInLabel(shortUnit: true) : nil, "\(metric)")
            }
        }
    }

    func testTheDevicesCaption() {
        XCTAssertEqual(ScoreCardFigures.devicesCaption(computers: 12, mobile: nil), "12 computers")
        XCTAssertEqual(ScoreCardFigures.devicesCaption(computers: 1, mobile: nil), "1 computer")
        XCTAssertEqual(ScoreCardFigures.devicesCaption(computers: 0, mobile: 5), "5 mobile")
        XCTAssertEqual(ScoreCardFigures.devicesCaption(computers: 3, mobile: 2),
                       "3 computers · 2 mobile")
    }

    func testTheTileDrawsItsTrendLineOnlyWhenAsked() {
        let fileVault = figure(.fileVault)
        XCTAssertEqual(StatTile(figure: fileVault, showsTrendLine: true).sparkValues, [80, 85])
        XCTAssertNil(StatTile(figure: fileVault, showsTrendLine: false).sparkValues)
        // The figure keeps its series: "has data" reads it whatever the switch says.
        XCTAssertFalse(fileVault.sparkline.isEmpty)
        XCTAssertEqual(CardTrendLines.key, "cardTrendLines")
        XCTAssertTrue(CardTrendLines.defaultValue)
    }

    // MARK: - One value for one point (P1-6)

    private let fixtureStore = TrendStore(
        summaries: TrendFixtureHistory.summaries(), range: .all)

    private func fixtureFigure(_ metric: TrendSeries.Metric) -> ScoreCardFigure {
        ScoreCardFigures.make(
            metric: metric, points: fixtureStore.currentPoints(metric: metric), demoValues: nil,
            comparable: fixtureStore.latestValuesComparable(metric: metric), labels: labels,
            format: .whole, staleRule: rule,
            unaged: nil)
    }

    func testProtectMatchedCardPrintsNinetyNineLive() {
        let card = fixtureFigure(.protectMatched)
        XCTAssertEqual(card.valueText, "99%", "2499 of 2500, not the stored 100.0")
        XCTAssertEqual(card.sparkline.last ?? 0, 99.96, accuracy: 0.0001)
    }

    func testSecurityCloudMatchedCardPrintsNinetyNineLive() {
        let day = DailySummary(
            date: "2026-11-14", totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", securityCloudMatched: .init(met: 2499, of: 2500))
        let store = TrendStore(summaries: [day], range: .all)
        let card = ScoreCardFigures.make(
            metric: .securityCloudMatched,
            points: store.currentPoints(metric: .securityCloudMatched),
            demoValues: nil, comparable: true, labels: labels, format: .whole, staleRule: rule,
            unaged: nil)
        XCTAssertEqual(card.valueText, "99%")
    }

    func testSecurityCloudMatchedCardPrintsFiftySixLive() {
        XCTAssertEqual(fixtureFigure(.securityCloudMatched).valueText, "56%")
    }

    // MARK: - The Macs the Active card does not count

    private func activeCard(
        unaged: Int?, metric: TrendSeries.Metric = .activeDevices, withValue: Bool = true
    ) -> ScoreCardFigure {
        ScoreCardFigures.make(
            metric: metric, points: withValue ? store.currentPoints(metric: metric) : [],
            demoValues: nil, comparable: true, labels: labels, format: .standard,
            staleRule: rule, unaged: unaged)
    }

    func testTheActiveCardNamesTheMacsItDoesNotCount() throws {
        let date = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-10-01"))
        let label = rule.checkedInLabel(shortUnit: true)
        let day = IssuesBlockText.day(date)
        XCTAssertEqual(
            activeCard(unaged: 3).subText,
            "\(label) · 3 Macs not counted: no usable date or no Jamf binary · vs \(day)")
        XCTAssertEqual(
            activeCard(unaged: 1).subText,
            "\(label) · 1 Mac not counted: no usable date or no Jamf binary · vs \(day)")
    }

    func testTheActiveCardSaysNothingExtraWithNoMacsToName() throws {
        let date = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-10-01"))
        let plain = "\(rule.checkedInLabel(shortUnit: true)) · vs \(IssuesBlockText.day(date))"
        XCTAssertEqual(activeCard(unaged: 0).subText, plain)
        XCTAssertEqual(activeCard(unaged: nil).subText, plain, "a legacy day cannot say")
        XCTAssertEqual(
            activeCard(unaged: 3, metric: .stale).subText?.contains("not counted"), false)
        XCTAssertEqual(activeCard(unaged: 3, withValue: false).subText,
                       "Not reported by this profile")
    }

    /// The Active card's detail names the dates only when the basis is more than the check-in.
    @MainActor
    func testTheActiveDetailHintNamesTheDatesOnlyForANonDefaultBasis() {
        let plain = OverviewView.activeDevicesHint(rule: StaleRule(days: 30), dated: true)
        XCTAssertTrue(
            plain.hasPrefix("Macs with a date within 30d. Macs with no usable date"), plain)
        let both = OverviewView.activeDevicesHint(
            rule: StaleRule(days: 45, basis: [.checkIn, .inventory]), dated: true)
        XCTAssertTrue(both.hasPrefix(
            "Macs with a date within 45d (check-in or inventory update). "
                + "Macs with no usable"), both)
    }

    func testDemoPathIsUnchanged() {
        let demo = ScoreCardFigures.make(
            metric: .protectMatched, points: [], demoValues: [91, 92.6], comparable: true,
            labels: labels, format: .whole, staleRule: rule,
            unaged: nil)
        XCTAssertEqual(demo.valueText, "93%")
        XCTAssertEqual(demo.sparkline, [91, 92.6])
    }
}
