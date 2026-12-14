import XCTest
@testable import JamfReports

/// The Trends hero's model over a store and over the demo series: what the chart, the PNG
/// export and the comparison charts read.
@MainActor
final class TrendsHeroModelTests: XCTestCase {
    private let labels = MetricLabelInputs(
        benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30)
    private let below85 = AlertLevel(metric: .securityScore, threshold: 85, isBelow: true)
    private let otherLevel = AlertLevel(metric: .fileVault, threshold: 50, isBelow: true)

    private func day(_ date: String, score: Double, basis: String) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 100, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", securityScore: score, securityScoreBasis: basis)
    }

    /// Five scored days; the score's definition changes on the third.
    private lazy var store = TrendStore(summaries: [
        day("2026-10-01", score: 90, basis: "a"),
        day("2026-10-02", score: 91, basis: "a"),
        day("2026-10-03", score: 79, basis: "b"),
        day("2026-10-04", score: 80, basis: "b"),
        day("2026-10-05", score: 82, basis: "b"),
    ], range: .all)

    private func model(
        _ metric: TrendSeries.Metric = .securityScore, story: ChartStory = .guided,
        demoProfile: String? = nil, range: TrendRange = .all
    ) -> TrendsHeroModel {
        TrendsHeroModel.make(
            store: store, metric: metric, range: range, story: story, labels: labels,
            alertLevels: [below85, otherLevel], demoProfile: demoProfile,
            percentFormat: .standard)
    }

    func testAStoreGivesItsPointsDomainAndDefinitionChange() throws {
        let hero = model()
        XCTAssertEqual(hero.values, [90, 91, 79, 80, 82])
        XCTAssertEqual(hero.points, store.points(metric: .securityScore))
        XCTAssertEqual(hero.domain, store.chartDomain)
        let changed = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-10-03"))
        XCTAssertEqual(hero.definitionChanges, [changed])
        XCTAssertEqual(hero.segments, [0, 0, 1, 1, 1])
        XCTAssertEqual(hero.labelledChanges, [0])
        XCTAssertEqual(hero.label, TrendSeries.Metric.securityScore.displayLabel(labels))
        XCTAssertEqual(hero.alertLevels, [below85], "only the shown figure's levels")
    }

    /// The change, Min · Max · Avg and the takeaway compare only the days measured as the
    /// newest was; the number is the newest summary's.
    func testTheChangeAndTakeawayUseTheNewestDefinition() {
        let hero = model()
        XCTAssertEqual(hero.statsRun.map(\.value), [79, 80, 82])
        XCTAssertEqual(hero.currentValue, 82)
        XCTAssertEqual(hero.delta, 3)
        XCTAssertEqual(hero.changeText, TrendsView.heroChangeText(
            metric: .securityScore, series: [79, 80, 82], format: .standard))
        XCTAssertEqual(hero.change?.verdict, .better)
        XCTAssertEqual(hero.takeawayText, TrendChange.takeaway(
            label: hero.label, unit: "%", first: 79, last: 82,
            since: TrendsView.takeawaySince(hero.statsRun[0].date), format: .whole,
            range: TrendChange.range(of: [79, 80, 82])))
        XCTAssertEqual(hero.rangeBadgeText, "\(IssuesBlockText.day("2026-10-01", yearUnlessCurrent: true)) → \(IssuesBlockText.day("2026-10-05", yearUnlessCurrent: true)) · 1 week")
    }

    /// Guided fits the percentage axis to the values and the alert level; plain draws 0–100
    /// with no takeaway and no shading.
    func testTheStoryLevelSetsTheAxisTakeawayAndShading() {
        let guided = model()
        XCTAssertEqual(guided.yDomain, 75...95)
        XCTAssertEqual(guided.percentTicks, [75, 80, 85, 90, 95])
        XCTAssertTrue(guided.shadesAlerts)
        let plain = model(story: .plain)
        XCTAssertEqual(plain.yDomain, 0...100)
        // A zero floor drops 2% below it for the plot; ticks and the area floor stay on 0.
        XCTAssertEqual(plain.plotDomain, -2...100)
        XCTAssertEqual(plain.percentTicks.first, 0)
        XCTAssertEqual(guided.plotDomain, 75...95)
        XCTAssertNil(plain.takeawayText)
        XCTAssertFalse(plain.shadesAlerts)
        XCTAssertNil(plain.highlights)
    }

    func testTheFactsNameTheAlertLevelAndAtAnnotatedTheHighAndLow() {
        XCTAssertEqual(model().facts.map(\.text),
                       ["Alert below 85% · below it on 3 of 5 snapshots"])
        let annotated = model(story: .annotated)
        XCTAssertNotNil(annotated.highlights)
        let texts = annotated.facts.map(\.text)
        XCTAssertTrue(texts.contains { $0.hasPrefix("High 91%") }, "\(texts)")
        XCTAssertTrue(texts.contains { $0.hasPrefix("Low 79%") }, "\(texts)")
        XCTAssertTrue(texts.contains("Average 84%"), "\(texts)")
    }

    func testTheScoreCaptionIsTheStoresNote() {
        XCTAssertEqual(model().definitionCaption,
                       store.securityScoreDefinitionNote(edrAgentName: nil))
        XCTAssertNotNil(model().definitionCaption)
    }

    func testNearestPointAndDisplayDate() throws {
        let hero = model()
        let late = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-10-04"))
        let nearest = hero.nearestPoint(to: late.addingTimeInterval(3_600))
        XCTAssertEqual(nearest?.value, 80)
        XCTAssertEqual(hero.displayValue(nearest), 80)
        XCTAssertEqual(hero.displayValue(nil), 82)
        XCTAssertEqual(hero.displayDate(nil), IssuesBlockText.day("2026-10-05", yearUnlessCurrent: true))
        XCTAssertNil(hero.nearestPoint(to: nil))
        XCTAssertEqual(hero.currentValueText, "82%")
    }

    /// Demo mode reads the demo workspace's series, never the store, and has no alert levels
    /// or definition changes.
    func testTheDemoProfileReadsTheDemoSeries() {
        for profile in [DemoData.org.profile, DemoData.schoolWorkspace] {
            let metric = WorkspaceStore(demoMode: true).availableMetrics
                .first { !TrendDemoSeries.points(for: $0, range: .w26, workspace: profile).isEmpty }
                ?? .stability
            let hero = model(metric, demoProfile: profile, range: .w26)
            let points = TrendDemoSeries.points(for: metric, range: .w26, workspace: profile)
            XCTAssertEqual(hero.points, points, profile)
            XCTAssertEqual(hero.domain,
                           TrendDemoSeries.chartDomain(for: metric, range: .w26, workspace: profile))
            XCTAssertEqual(hero.currentValue, points.last?.value, profile)
            XCTAssertEqual(hero.statsRun, points, profile)
            XCTAssertEqual(hero.alertLevels, [], profile)
            XCTAssertEqual(hero.definitionChanges, [], profile)
            XCTAssertNotNil(hero.takeawayText, profile)
        }
    }

    func testTheBandChartHasNoTakeawayOrFactsAndKeepsItsLegend() {
        let bands = model(.mscpBandTrend, demoProfile: DemoData.org.profile, range: .w26)
        XCTAssertNil(bands.takeawayText)
        XCTAssertEqual(bands.facts.count, 0)
        XCTAssertEqual(bands.legendVisibility, .automatic)
        XCTAssertEqual(bands.bandSeries.map(\.label),
                       TrendDemoSeries.mscpStackedSeries(range: .w26).map(\.label))
        XCTAssertEqual(bands.bandScale.labels, bands.bandSeries.map(\.label))
        XCTAssertEqual(model().legendVisibility, .hidden)
        XCTAssertEqual(model().bandScale.labels, ["Band"], "no live band history")
    }

    /// The PNG export builds its model inside its English scope, so the title and subtitle
    /// carry no translated text while the screen keeps the app's language.
    func testExportTitlesBuiltFromTheModelAreEnglish() {
        Localization.$isPseudo.withValue(true) {
            let titles = TrendsView.exportTitles(
                points: model().points, label: { self.model().label },
                takeaway: { self.model().takeawayText })
            XCTAssertTrue(L("x").contains("\u{27E6}"), "the screen keeps the app's language")
            XCTAssertFalse(titles.title.contains("\u{27E6}"), titles.title)
            let subtitle = titles.subtitle ?? ""
            XCTAssertFalse(subtitle.isEmpty)
            XCTAssertFalse(subtitle.contains("\u{27E6}"), subtitle)
        }
    }
}
