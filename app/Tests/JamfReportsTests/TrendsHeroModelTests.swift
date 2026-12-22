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
            alertLevels: [below85, otherLevel], demoProfile: demoProfile, demoScope: .whole,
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
        XCTAssertTrue(guided.labelsLineEnd)
        XCTAssertTrue(model(story: .annotated).labelsLineEnd)
        let plain = model(story: .plain)
        XCTAssertEqual(plain.yDomain, 0...100)
        // A zero floor drops 2% below it for the plot; ticks and the area floor stay on 0.
        XCTAssertEqual(plain.plotDomain, -2...100)
        XCTAssertEqual(plain.percentTicks.first, 0)
        XCTAssertEqual(guided.plotDomain, 75...95)
        XCTAssertNil(plain.takeawayText)
        XCTAssertFalse(plain.shadesAlerts)
        XCTAssertFalse(plain.labelsLineEnd)
        XCTAssertNil(plain.highlights)
    }

    /// The plot's right padding is the date label's room at Plain, and at Guided and above the
    /// room of the line's name, which is capped, so a long benchmark name cannot squeeze the line.
    /// The export reads the story level from the hero, so the image and the screen agree.
    func testTheExportViewFollowsTheHeroStoryLevel() {
        for story in ChartStory.allCases {
            let hero = model(story: story)
            let view = TrendsView.exportView(hero, axisLabel: hero.label)
            XCTAssertEqual(view.labelsLineEnd, story.tellsTakeaway, "\(story)")
            XCTAssertEqual(view.shadesAlerts, hero.shadesAlerts)
        }
    }

    func testThePlotLeavesRoomForTheLineEndNameOnlyWhenItIsDrawn() {
        let plain = model(story: .plain)
        XCTAssertEqual(plain.plotEndPadding, TrendAxis.endLabelPadding)
        let guided = model()
        XCTAssertEqual(guided.plotEndPadding,
                       max(TrendAxis.endLabelPadding, TrendLineEndLabel.padding(for: guided.label)))
        let long = MetricLabelInputs(
            benchmarkLabel: String(repeating: "Example Benchmark ", count: 8), edrAgentName: nil,
            complianceIsProxy: false, staleDays: 30)
        let capped = TrendsHeroModel.make(
            store: store, metric: .compliance, range: .all, story: .guided, labels: long,
            alertLevels: [], demoProfile: nil, demoScope: .whole, percentFormat: .standard)
        XCTAssertEqual(capped.plotEndPadding, TrendLineEndLabel.maxWidth + TrendLineEndLabel.gap)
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

    // MARK: - History start and gaps

    private func fileVaultDay(_ date: String, _ value: Double?) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 100, fileVaultPct: value, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
    }

    /// The FileVault hero over `days` (date, value), no alert levels.
    private func fileVaultHero(_ days: [(String, Double?)]) -> TrendsHeroModel {
        let history = TrendStore(
            summaries: days.map { fileVaultDay($0.0, $0.1) }, range: .all)
        return TrendsHeroModel.make(
            store: history, metric: .fileVault, range: .all, story: .guided, labels: labels,
            alertLevels: [], demoProfile: nil, demoScope: .whole, percentFormat: .standard)
    }

    private func text(_ date: String, year: Bool = false) throws -> String {
        let parsed = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: date))
        return year ? parsed.formatted(.dateTime.month(.abbreviated).day().year())
            : parsed.formatted(.dateTime.month(.abbreviated).day())
    }

    private func factTexts(_ hero: TrendsHeroModel) -> [String] { hero.facts.map(\.text) }

    func testALateFigureSaysWhenItsHistoryStartsAndNamesNoRun() throws {
        let hero = fileVaultHero([
            ("2026-10-01", nil), ("2026-10-02", nil), ("2026-10-03", 90), ("2026-10-04", 91)])
        XCTAssertTrue(factTexts(hero).contains("History starts on \(try text("2026-10-03"))"))
        XCTAssertFalse(factTexts(hero).contains { $0.hasPrefix("Not recorded") })
        XCTAssertEqual(hero.gapBreaks, [])
    }

    func testAFigureRecordedFromTheFirstSummaryHasNoHistoryCaption() {
        let hero = fileVaultHero([("2026-10-01", 90), ("2026-10-02", 91)])
        XCTAssertFalse(factTexts(hero).contains { $0.hasPrefix("History starts") })
    }

    func testAnUnrecordedRunBreaksTheLineAndIsNamedNotCalledNoSnapshots() throws {
        let hero = fileVaultHero([
            ("2026-10-01", 90), ("2026-10-02", 91), ("2026-10-03", nil), ("2026-10-04", nil),
            ("2026-10-05", 92), ("2026-10-06", 93)])
        XCTAssertEqual(hero.values, [90, 91, 92, 93])
        XCTAssertEqual(hero.gapBreaks, [try XCTUnwrap(
            SummaryJSONParser.dateFormatter.date(from: "2026-10-05"))])
        XCTAssertEqual(hero.segments, [0, 0, 1, 1])
        XCTAssertEqual(hero.definitionChanges, [], "a gap break marks no changed definition")
        XCTAssertNil(hero.definitionCaption)
        XCTAssertTrue(factTexts(hero).contains(
            "Not recorded between \(try text("2026-10-03")) and \(try text("2026-10-04"))"))
        XCTAssertFalse(factTexts(hero).contains { $0.hasPrefix("No snapshots") })
    }

    func testATrailingRunReadsSinceAndASingleDayReadsOn() throws {
        let trailing = fileVaultHero([
            ("2026-10-01", 90), ("2026-10-02", 91), ("2026-10-03", nil), ("2026-10-04", nil)])
        XCTAssertTrue(factTexts(trailing).contains("Not recorded since \(try text("2026-10-03"))"))
        XCTAssertEqual(trailing.gapBreaks, [], "no point follows the run")
        let single = fileVaultHero([("2026-10-01", 90), ("2026-10-02", nil), ("2026-10-03", 91)])
        XCTAssertTrue(factTexts(single).contains("Not recorded on \(try text("2026-10-02"))"))
    }

    func testNoSnapshotsAndNotRecordedNeverNameTheSameSpan() throws {
        // Daily to Oct 3, nothing until Oct 12, then Oct 12 without the figure: the hole is
        // "No snapshots" and each side's missing day is its own "Not recorded" run.
        let hero = fileVaultHero([
            ("2026-10-01", 90), ("2026-10-02", 91), ("2026-10-03", nil), ("2026-10-12", nil),
            ("2026-10-13", 92), ("2026-10-14", 93)])
        let facts = factTexts(hero)
        // Three spans, oldest first: Oct 3 not recorded, the hole, Oct 12 not recorded. The
        // budget keeps the newest two; no "Not recorded" run spans the hole.
        XCTAssertEqual(facts.filter { $0.hasPrefix("No snapshots") },
                       ["No snapshots between \(try text("2026-10-03")) and \(try text("2026-10-12"))"])
        XCTAssertEqual(facts.filter { $0.hasPrefix("Not recorded") },
                       ["Not recorded on \(try text("2026-10-12"))"])
        XCTAssertTrue(facts.contains("1 earlier gap"), "\(facts)")
    }

    func testTheSharedCapKeepsTheNewestAndCountsBothKinds() throws {
        var days: [(String, Double?)] = []
        for d in 1...12 { days.append((String(format: "2026-10-%02d", d), d % 2 == 0 ? nil : 90)) }
        days.append(("2026-10-13", 90))
        let facts = factTexts(fileVaultHero(days))
        XCTAssertEqual(facts.filter { $0.hasPrefix("Not recorded") }.count, TrendsView.maxGapFacts)
        XCTAssertTrue(facts.contains { $0.hasSuffix("earlier gaps") }, "\(facts)")
    }

    func testADateOutsideTheNewestYearPrintsItsYear() throws {
        let hero = fileVaultHero([
            ("2025-12-29", 90), ("2025-12-30", nil), ("2025-12-31", 91), ("2026-01-01", 92)])
        XCTAssertTrue(factTexts(hero).contains("Not recorded on \(try text("2025-12-30", year: true))"))
    }

    func testTheDemoProfileHasNoHistoryNotes() {
        let facts = factTexts(model(demoProfile: "demo"))
        XCTAssertFalse(facts.contains { $0.hasPrefix("History starts") || $0.hasPrefix("Not recorded") })
    }

    func testTheScoreCaptionIsTheStoresNote() {
        XCTAssertEqual(model().definitionCaption,
                       store.securityScoreDefinitionNote(edrAgentName: nil))
        XCTAssertNotNil(model().definitionCaption)
    }

    /// The deployment figures' level note is read from the stored days, which demo mode never
    /// draws: a live day the store kept past a switch to demo does not caption the demo chart.
    func testTheDeploymentLevelNoteIsNotReadInDemoMode() {
        func patchDay(_ date: String, levels: (Int, Int)) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli"
            ).withEnvironment(products: nil, protect: nil, deployments: [
                .patchPolicy: DeploymentSummaryGroup(
                    figures: .init(judged: 20, atWarning: 1, atCritical: 0),
                    levels: .init(warning: levels.0, critical: levels.1))])
        }
        let live = TrendStore(summaries: [
            patchDay("2026-10-01", levels: (10, 25)), patchDay("2026-10-02", levels: (5, 30)),
        ], range: .all)
        func hero(demoProfile: String?) -> TrendsHeroModel {
            TrendsHeroModel.make(
                store: live, metric: .patchPoliciesAtLevel, range: .all, story: .guided,
                labels: labels, alertLevels: [], demoProfile: demoProfile, demoScope: .whole,
                percentFormat: .standard)
        }
        XCTAssertNotNil(live.deploymentLevelsNote(metric: .patchPoliciesAtLevel), "set up")
        XCTAssertEqual(
            hero(demoProfile: nil).definitionCaption,
            live.deploymentLevelsNote(metric: .patchPoliciesAtLevel))
        XCTAssertNil(hero(demoProfile: "demo").definitionCaption)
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

    /// A figure with no point in range has no date to name; the caption used to read today's.
    func testAFigureWithNoPointsHasNoDisplayDate() {
        let hero = model(.fileVault)
        XCTAssertTrue(hero.points.isEmpty)
        XCTAssertNil(hero.displayDate(nil))
    }

    /// Demo mode reads the demo workspace's series, never the store, and has no alert levels
    /// or definition changes.
    func testTheDemoProfileReadsTheDemoSeries() {
        for profile in [DemoData.org.profile, DemoData.schoolWorkspace] {
            let metric = WorkspaceStore(demoMode: true).availableMetrics
                .first { !TrendDemoSeries.points(for: $0, range: .w26, workspace: profile, scope: .whole).isEmpty }
                ?? .stability
            let hero = model(metric, demoProfile: profile, range: .w26)
            let points = TrendDemoSeries.points(for: metric, range: .w26, workspace: profile, scope: .whole)
            XCTAssertEqual(hero.points, points, profile)
            XCTAssertEqual(hero.domain,
                           TrendDemoSeries.chartDomain(for: metric, range: .w26, workspace: profile, scope: .whole))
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

    /// A count metric's takeaway is plain digits on the screen and grouped in the exports, which
    /// read `exportTakeawayText`; a percent metric reads the same in both.
    func testTheExportTakeawayGroupsCountsAndTheScreenOneDoesNot() {
        func summary(_ date: String, stale: Int) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 20_000, fileVaultPct: nil, compliancePct: nil,
                staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli")
        }
        let counts = TrendStore(
            summaries: [summary("2026-10-01", stale: 1_000), summary("2026-10-05", stale: 12_500)],
            range: .all)
        let hero = TrendsHeroModel.make(
            store: counts, metric: .stale, range: .all, story: .guided, labels: labels,
            alertLevels: [], demoProfile: nil, demoScope: .whole, percentFormat: .standard)
        XCTAssertEqual(hero.takeawayText?.contains("1000"), true, hero.takeawayText ?? "nil")
        XCTAssertEqual(hero.exportTakeawayText?.contains("1,000"), true,
                       hero.exportTakeawayText ?? "nil")
        XCTAssertEqual(model().takeawayText, model().exportTakeawayText, "a percent has no digits")
        let titles = TrendsView.exportTitles(of: hero, label: { "Stale" })
        XCTAssertEqual(titles.subtitle?.contains("1,000"), true, titles.subtitle ?? "nil")
        XCTAssertEqual(titles.subtitle?.contains("1000"), false, "the image is not the screen's")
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

    // MARK: - One value for one point (P1-6)

    private func shareDay(_ index: Int, protect: MobileSummary.Share?) -> DailySummary {
        DailySummary(
            date: TrendFixtureHistory.date(index), totalDevices: 100, fileVaultPct: nil,
            compliancePct: nil, staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil,
            patchPct: nil, source: "jamf-cli", protectMatched: protect)
    }

    private func hero(
        _ summaries: [DailySummary], _ metric: TrendSeries.Metric, story: ChartStory = .guided,
        format: PercentFormat = .standard
    ) -> TrendsHeroModel {
        TrendsHeroModel.make(
            store: TrendStore(summaries: summaries, range: .all), metric: metric, range: .all,
            story: story, labels: labels, alertLevels: [], demoProfile: nil, demoScope: .whole,
            percentFormat: format)
    }

    private var fixtureProtect: TrendsHeroModel {
        hero(TrendFixtureHistory.summaries(), .protectMatched)
    }

    func testReadoutPrintsNinetyNineForTwoThousandFourHundredNinetyNineOfTwoThousandFiveHundred() {
        let hero = hero(TrendFixtureHistory.summaries(), .protectMatched, story: .annotated)
        let newest = hero.points.last
        XCTAssertEqual(newest?.value, 100, "the stored value is the one-decimal read")
        XCTAssertEqual(newest?.share, .init(met: 2499, of: 2500))
        XCTAssertEqual(hero.readout(for: nil).number, "99%")
        XCTAssertEqual(hero.readout(for: newest).number, "99%")
        XCTAssertEqual(hero.currentValueText, "99%")
        XCTAssertEqual(hero.statsReadout?.max, "99%")
        let facts = hero.facts.map(\.text)
        XCTAssertTrue(facts.contains { $0.hasPrefix("High 99%") }, "\(facts)")
        XCTAssertFalse(facts.contains { $0.contains("100%") }, "\(facts)")
        XCTAssertFalse((hero.takeawayText ?? "").contains("100%"), hero.takeawayText ?? "")
    }

    func testPointValueTextWholeIsNinetyNineAndStandardIsNinetyNinePointNine() throws {
        let point = try XCTUnwrap(fixtureProtect.points.last)
        XCTAssertEqual(TrendsView.pointValueText(point, format: .whole, unit: "%"), "99%")
        XCTAssertEqual(TrendsView.pointValueText(point, format: .standard, unit: "%"), "99.9%")
        let count = TrendPoint(date: point.date, value: 3.4)
        XCTAssertEqual(TrendsView.pointValueText(count, format: .standard, unit: ""), "3.4")
    }

    func testHeroDescriptorYValuesArePrintedValues() throws {
        let hero = fixtureProtect
        let series = try XCTUnwrap(
            TrendsHeroDescriptor(model: hero).makeChartDescriptor().series.first)
        let ys: [Double] = series.dataPoints.compactMap { $0.yValue?.__number }
        XCTAssertEqual(ys.count, hero.points.count)
        XCTAssertEqual(try XCTUnwrap(ys.last), 99.96, accuracy: 0.0001, "not the stored 100.0")
        XCTAssertEqual(ys, hero.points.map(\.printedValue))
    }

    func testOneThousandOneHundredTwentyNineOfTwoThousandPrintsFiftySix() throws {
        let hero = hero(TrendFixtureHistory.summaries(), .securityCloudMatched)
        let newest = try XCTUnwrap(hero.points.last)
        XCTAssertEqual(newest.value, 56.5, "pctOneDecimal rounds 56.45 away from zero")
        XCTAssertEqual(hero.readout(for: nil).number, "56%")
        XCTAssertEqual(hero.readout(for: nil).countLine,
                       "1129 of 2000 Security Cloud devices with an inventory ID")
    }

    /// A hover cannot reach the second summary of a date, so the unit test reads it directly.
    func testTwoSummariesOnOneDateKeepTheirOwnShare() throws {
        let store = TrendStore(summaries: [
            shareDay(0, protect: .init(met: 2499, of: 2500)),
            shareDay(0, protect: .init(met: 90, of: 100)),
        ], range: .all)
        let points = store.points(metric: .protectMatched)
        XCTAssertEqual(points.map(\.share), [.init(met: 2499, of: 2500), .init(met: 90, of: 100)])
        XCTAssertEqual(points.compactMap { $0.share }.compactMap {
            PercentFormat.countText($0, noun: .identifiedProtect)
        }, ["2499 of 2500 identified Jamf Protect computers",
            "90 of 100 identified Jamf Protect computers"])
    }

    /// The four management shares print the count behind the figure under their own noun, from
    /// the same stored share the alert reads (`TrendStore.share`); deleting a case there loses
    /// the line and keeps the number.
    func testEveryManagementShareReadsItsCountLine() {
        func day(_ metric: TrendSeries.Metric) -> DailySummary {
            let share = MobileSummary.Share(met: 3, of: 4)
            let figures = ManagementSummaryFigures(management: ManagementSummary(
                basis: ManagementSummary.definition,
                mdmProfileNotExpired: metric == .mdmProfileNotExpired ? share : nil,
                userApprovedMdm: metric == .userApprovedMdm ? share : nil,
                automatedEnrollment: metric == .automatedEnrollment ? share : nil,
                attested: metric == .attested ? share : nil))
            return shareDay(0, protect: nil).withEnvironment(
                products: nil, protect: nil, management: figures)
        }
        for metric in TrendSeries.Metric.managementMetrics {
            let readout = hero([day(metric)], metric).readout(for: nil)
            XCTAssertEqual(readout.number, "75%", metric.rawValue)
            XCTAssertEqual(readout.countLine, "3 of 4 reporting managed Macs", metric.rawValue)
            XCTAssertTrue(readout.reservesCountLine, metric.rawValue)
        }
    }

    func testComparablePointsKeepTheShare() {
        func osDay(_ index: Int, met: Int) -> DailySummary {
            var mobile = MobileSummary(managed: 10, unmanaged: 0)
            mobile.osCurrent = .init(met: met, of: 10)
            mobile.osCurrentBasis = MobileSummary.perPlatformFeedBasis
            return DailySummary(
                date: TrendFixtureHistory.date(index), totalDevices: 0, fileVaultPct: nil,
                compliancePct: nil, staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil,
                patchPct: nil, source: "jamf-cli", mobile: mobile)
        }
        let store = TrendStore(summaries: [osDay(0, met: 4), osDay(1, met: 7)], range: .all)
        XCTAssertEqual(store.comparablePoints(metric: .mobileOSCurrent).map(\.share),
                       [.init(met: 4, of: 10), .init(met: 7, of: 10)])
    }

    /// The count line's height is kept for a share figure, drawn or not, so a hover never moves
    /// the chart; a Mac share has no line to keep.
    func testReadoutReservesTheCountLineForAShareWithNoShareOnThatPoint() {
        let summaries = [
            shareDay(0, protect: .init(met: 9, of: 10)), shareDay(1, protect: nil),
        ]
        let hero = hero(summaries, .protectMatched)
        XCTAssertNil(hero.currentPoint, "the newest summary lacks the figure")
        let idle = hero.readout(for: nil)
        XCTAssertEqual(idle.number, "—")
        XCTAssertNil(idle.countLine)
        XCTAssertTrue(idle.reservesCountLine)
        let older = hero.readout(for: hero.points.first)
        XCTAssertEqual(older.number, "90%")
        XCTAssertEqual(older.countLine, "9 of 10 identified Jamf Protect computers")
        let noDevices = TrendPoint(
            date: hero.points[0].date, value: 0, share: .init(met: 0, of: 0))
        XCTAssertNil(hero.readout(for: noDevices).countLine)
        XCTAssertTrue(hero.readout(for: noDevices).reservesCountLine)
    }

    func testMacShareReservesNoLine() {
        let hero = hero(TrendFixtureHistory.summaries(), .fileVault)
        let readout = hero.readout(for: nil)
        XCTAssertEqual(readout.number, "90%")
        XCTAssertNil(readout.countLine)
        XCTAssertFalse(readout.reservesCountLine)
    }

    /// A run that begins and ends on a figure printing 99% after dipping to 98% held, with a
    /// range. The stored last value, 100.0, would have read "rose to 100%".
    func testFlatTakeawayRangeUsesPrintedValues() throws {
        let shares: [MobileSummary.Share] = [
            .init(met: 2480, of: 2500), .init(met: 2450, of: 2500), .init(met: 2450, of: 2500),
            .init(met: 2499, of: 2500),
        ]
        let summaries = shares.enumerated().map { shareDay($0.offset, protect: $0.element) }
        let hero = hero(summaries, .protectMatched)
        let takeaway = try XCTUnwrap(hero.takeawayText)
        XCTAssertTrue(takeaway.contains("ended at 99%"), takeaway)
        XCTAssertTrue(takeaway.contains("ranging from 98% to 99%"), takeaway)
        XCTAssertFalse(takeaway.contains("100%"), takeaway)
        XCTAssertEqual(hero.statsReadout?.min, "98%")
        XCTAssertEqual(hero.statsReadout?.max, "99%")
    }

    /// Min, Max and Avg all read the printed value: days of 4999, 4998 and 4999 of 5000 are each
    /// stored as 100.0, so a mean of the stored values printed "100%" beside a Max of 99%.
    func testStatsAverageNeverExceedsTheMaxItPrintsBeside() throws {
        let shares: [MobileSummary.Share] = [
            .init(met: 4999, of: 5000), .init(met: 4998, of: 5000), .init(met: 4999, of: 5000),
        ]
        let summaries = shares.enumerated().map { shareDay($0.offset, protect: $0.element) }
        let hero = hero(summaries, .protectMatched, story: .annotated)
        XCTAssertEqual(hero.points.map(\.value), [100, 100, 100], "stored at one decimal")
        let stats = try XCTUnwrap(hero.statsReadout)
        XCTAssertEqual(stats.max, "99%")
        XCTAssertEqual(stats.avg, "99%")
    }

    /// The change and the largest-change fact come from the printed figures: 80% to 2499 of 2500
    /// is 19.9 points, where the stored 100.0 would say 20.
    func testChangeAndLargestChangeUsePrintedValues() throws {
        let summaries = [
            shareDay(0, protect: .init(met: 2000, of: 2500)),
            shareDay(1, protect: .init(met: 2499, of: 2500)),
        ]
        let hero = hero(summaries, .protectMatched, story: .annotated)
        XCTAssertEqual(hero.points.last?.value, 100)
        XCTAssertEqual(hero.delta, 99.96 - 80, accuracy: 0.0001)
        let largest = try XCTUnwrap(hero.facts.map(\.text).first { $0.hasPrefix("Largest change") })
        XCTAssertTrue(largest.contains("19.9 pp"), largest)
        XCTAssertEqual(hero.changeText, "19.9 pp")
    }

    /// The alert fact counts the snapshots past the level on the stored value: the newest day
    /// prints 99% and is not "below 100", as before.
    func testAlertFactJudgesTheStoredValue() {
        let level = AlertLevel(metric: .protectMatched, threshold: 100, isBelow: true)
        let hero = TrendsHeroModel.make(
            store: TrendStore(summaries: TrendFixtureHistory.summaries(), range: .all),
            metric: .protectMatched, range: .all, story: .guided, labels: labels,
            alertLevels: [level], demoProfile: nil, demoScope: .whole, percentFormat: .standard)
        XCTAssertEqual(hero.readout(for: nil).number, "99%")
        XCTAssertEqual(hero.facts.first?.text,
                       "Alert below 100% · below it on 9 of 10 snapshots")
    }
}
