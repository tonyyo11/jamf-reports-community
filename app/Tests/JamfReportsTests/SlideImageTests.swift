import XCTest
@testable import JamfReports

/// Save image for slide (spec §7, Group 5): the trend and adoption images are English, dated by
/// their data, keep the "Measured differently" note, and name no workspace.
@MainActor
final class SlideImageTests: XCTestCase {
    private static let workspace = "profile-private-name"
    private let marker = "\u{27E6}"

    /// Five stale counts; the stale rule changes from 30 to 60 days on the third.
    private func staleDay(_ date: String, count: Int, days: Int) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 100, fileVaultPct: nil, compliancePct: nil,
            staleCount: count, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", staleRule: RecordedStaleRule(StaleRule(days: days)))
    }

    private func settings() -> PresentSettings {
        PresentSettings(
            layout: .standard, products: EnvironmentProducts(
                products: [.jamfPro], composition: .macsOnly),
            selectedScoreCards: [.stale],
            scoreCardOffered: { _, _ in true },
            labels: MetricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 60),
            story: .guided, staleRule: StaleRule(days: 60), percentFormat: .standard,
            aiSupported: false, alertLevels: [], openingRange: .all,
            metricCandidates: [.stale, .protectMatched], demoProfile: nil,
            now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private func staleDays() -> [DailySummary] {
        [
            staleDay("2026-12-01", count: 9, days: 30),
            staleDay("2026-12-02", count: 8, days: 30),
            staleDay("2026-12-03", count: 4, days: 60),
            staleDay("2026-12-04", count: 5, days: 60),
            staleDay("2026-12-05", count: 3, days: 60),
        ]
    }

    /// A ready session on the stale trend, built as the controller builds it.
    private func session(
        metric: TrendSeries.Metric = .stale, days: [DailySummary]? = nil
    ) -> PresentSession {
        let summaries = (days ?? staleDays()).map { $0.forPresenting() }
        let load = PresentLoad(
            trendSnapshot: TrendStore.TrendSnapshot(
                summaries: summaries, latestSnapshotDate: nil, hasEverFetchedLive: true,
                bandSeries: [:], baselineNames: []),
            inventoryRows: nil, inventoryDate: nil, sofaRows: [], school: nil)
        let store = TrendStore()
        store.apply(
            load.trendSnapshot, profile: "present", range: .all, generation: store.beginLoading())
        let settings = settings()
        let session = PresentSession(settings: settings, profile: Self.workspace, demoMode: false)
        session.state = .ready(PresentSnapshot.make(load: load, store: store, settings: settings))
        session.metric = metric
        return session
    }

    private func trend(_ chart: SlideChart?) throws -> TrendSlide {
        guard case .trend(let slide) = try XCTUnwrap(chart) else {
            throw XCTSkip("not a trend chart")
        }
        return slide
    }

    func testTheStaleImageIsDatedAndKeepsTheRuleChange() throws {
        let chart = try XCTUnwrap(SlideImage.chart(from: session()))
        let slide = try trend(chart)
        let changed = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-12-03"))
        XCTAssertEqual(slide.definitionChangeDays, [changed])
        XCTAssertEqual(slide.series.first?.definitionChanges, [changed])
        XCTAssertEqual(slide.yAxis, .count)
        XCTAssertEqual(slide.asOf, SummaryJSONParser.dateFormatter.date(from: "2026-12-05"))

        let notes = SlideImage.notes(for: chart)
        let note = try XCTUnwrap(notes.first)
        XCTAssertTrue(note.hasPrefix("As of 2026-12-05"), note)
        let reason = try XCTUnwrap(slide.definitionChangeReason)
        XCTAssertTrue(reason.contains("60 days"), reason)
        XCTAssertTrue(note.contains(reason), "the rule change's reason stays in the note")
        XCTAssertNotNil(SlideImage.render(chart))

        let description = SlideImage.describe(chart).components(separatedBy: "\n")
        XCTAssertEqual(description.first, slide.title)
        XCTAssertEqual(description.last, "As of 2026-12-05")
        XCTAssertEqual(description.count, slide.takeaway == nil ? 2 : 3)
        XCTAssertNotNil(slide.takeaway, "the guided story shows a takeaway")
    }

    /// A day with a summary but no stale count has no point: the slide's line starts a new
    /// stroke at the next point, with no definition-change marker.
    func testTheImageBreaksTheLineAtADayWithoutTheFigure() throws {
        var days = staleDays()
        days[2] = DailySummary(
            date: "2026-12-03", totalDevices: 100, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        let slide = try trend(SlideImage.chart(from: session(days: days)))
        let next = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-12-04"))
        XCTAssertEqual(slide.series.first?.gapBreaks, [next])
        XCTAssertEqual(slide.series.first?.definitionChanges, slide.definitionChangeDays)
        XCTAssertNotNil(SlideImage.render(.trend(slide)))
    }

    /// Pseudo-localization marks every translated string, except inside the English scope.
    func testNoTranslatedTextReachesTheImageNotesOrDescription() throws {
        try Localization.$isPseudo.withValue(true) {
            let session = session()
            XCTAssertTrue(
                try XCTUnwrap(session.heroModel).label.contains(marker),
                "the screen's model is in the app's language, so the check is not vacuous")
            let chart = try XCTUnwrap(SlideImage.chart(from: session))
            let slide = try trend(chart)
            let strings = [slide.title, slide.takeaway, slide.definitionChangeReason]
                .compactMap { $0 }
                + slide.series.map(\.label) + SlideImage.notes(for: chart)
                + [SlideImage.describe(chart), SlideImage.fileName(chart)]
            XCTAssertGreaterThanOrEqual(strings.count, 6)
            for text in strings {
                XCTAssertFalse(text.contains(marker), text)
            }
            let adoption = SlideImage.chart(from: AdoptionFigures(
                bars: [], hasFeed: false, asOf: Date(timeIntervalSince1970: 1_700_000_000)))
            for text in SlideImage.notes(for: adoption) + [SlideImage.describe(adoption)] {
                XCTAssertFalse(text.contains(marker), text)
            }
        }
    }

    func testNothingToDrawGivesNoChart() {
        let preparing = PresentSession(settings: settings(), profile: "p", demoMode: false)
        preparing.metric = .stale
        XCTAssertNil(SlideImage.chart(from: preparing), "no snapshot yet")
        XCTAssertNil(SlideImage.chart(from: session(metric: .fileVault)), "no point to draw")
    }

    func testTheFileNameIsTheTitleAndDateOnly() throws {
        let name = SlideImage.fileName(try XCTUnwrap(SlideImage.chart(from: session())))
        XCTAssertTrue(name.hasSuffix("-2026-12-05.png"), name)
        XCTAssertFalse(name.contains(Self.workspace), name)
        XCTAssertFalse(name.contains("/"), name)
        XCTAssertFalse(name.hasPrefix("."), name)
    }

    func testTheAdoptionImageLeadsWithItsInventoryDate() throws {
        let asOf = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-11-30"))
        let chart = SlideImage.chart(from: AdoptionFigures(
            bars: OSAdoptionChart.bars(
                rows: [InventorySummaryRow(osVersion: "15.4", count: 8)], sofaRows: []),
            hasFeed: false, asOf: asOf))
        XCTAssertTrue(try XCTUnwrap(SlideImage.notes(for: chart).first)
            .hasPrefix("As of 2026-11-30"))
        XCTAssertEqual(
            SlideImage.describe(chart), "\(OSAdoptionChart.title)\nAs of 2026-11-30")
        XCTAssertEqual(SlideImage.fileName(chart), ExportNaming.sanitize(
            "\(OSAdoptionChart.title) 2026-11-30") + ".png")
    }

    /// Save image for slide prints the hero's takeaway, so 2499 of 2500 reads 99%, not 100%.
    func testSlideTakeawayPrintsNinetyNine() throws {
        let shares: [MobileSummary.Share] = [
            .init(met: 2480, of: 2500), .init(met: 2450, of: 2500), .init(met: 2499, of: 2500),
        ]
        let days = shares.enumerated().map {
            DailySummary(
                date: "2026-12-0\($0.offset + 1)", totalDevices: 5, fileVaultPct: nil,
                compliancePct: nil, staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil,
                patchPct: nil, source: "jamf-cli", protectMatched: $0.element)
        }
        let chart = try XCTUnwrap(
            SlideImage.chart(from: session(metric: .protectMatched, days: days)))
        let takeaway = try XCTUnwrap(try trend(chart).takeaway)
        XCTAssertTrue(takeaway.contains("99%"), takeaway)
        XCTAssertFalse(takeaway.contains("100%"), takeaway)
    }
}
