import XCTest
@testable import JamfReports

/// Save image for slide (spec §7, Group 5): the trend and adoption images are English, dated by
/// their data, keep the "Measured differently" note, and name no workspace.
@MainActor
final class SlideImageTests: XCTestCase {
    private static let workspace = "profile-private-name"
    private let marker = "\u{27E6}"

    /// Five stale counts; the stale rule changes from 30 to 60 days on the third.
    private func staleDay(
        _ date: String, count: Int, days: Int, source: String = "jamf-cli"
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 100, fileVaultPct: nil, compliancePct: nil,
            staleCount: count, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: source, staleRule: RecordedStaleRule(StaleRule(days: days)))
    }

    private func settings(story: ChartStory = .guided, demo: Bool = false) -> PresentSettings {
        PresentSettings(
            layout: .standard, products: EnvironmentProducts(
                products: [.jamfPro], composition: .macsOnly),
            selectedScoreCards: [.stale],
            scoreCardOffered: { _, _ in true },
            labels: MetricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 60),
            story: story, staleRule: StaleRule(days: 60), percentFormat: .standard,
            aiSupported: false, alertLevels: [], openingRange: .all,
            metricCandidates: [.stale, .protectMatched], demoProfile: demo ? "demo" : nil,
            now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private func staleDays(source: String = "jamf-cli") -> [DailySummary] {
        [
            staleDay("2026-12-01", count: 9, days: 30, source: source),
            staleDay("2026-12-02", count: 8, days: 30, source: source),
            staleDay("2026-12-03", count: 4, days: 60, source: source),
            staleDay("2026-12-04", count: 5, days: 60, source: source),
            staleDay("2026-12-05", count: 3, days: 60, source: source),
        ]
    }

    /// A ready session on the stale trend, built as the controller builds it.
    private func session(
        metric: TrendSeries.Metric = .stale, days: [DailySummary]? = nil,
        story: ChartStory = .guided, demo: Bool = false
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
        let settings = settings(story: story, demo: demo)
        let session = PresentSession(settings: settings, profile: Self.workspace, demoMode: demo)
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

        // D7: the first footer line is the as-of date, the range and the source, in that order.
        let notes = SlideImage.notes(for: chart)
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(
            notes[0], "As of 2026-12-05  ·  2026-12-01 → 2026-12-05 · 5 snapshots"
                + "  ·  Source: jamf-cli snapshots")
        let reason = try XCTUnwrap(slide.definitionChangeReason)
        XCTAssertTrue(reason.contains("60 days"), reason)
        XCTAssertTrue(notes[1].contains(reason), "the rule change's reason stays in the notes")
        XCTAssertFalse(notes[1].contains("As of"), "the date is said once, in the first line")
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

    /// The range reads as the Trends export's subtitle reads it (one wording, two screens).
    func testTheFooterRangeIsTheExportSubtitle() throws {
        func exportSubtitle(_ session: PresentSession) throws -> String? {
            let hero = try XCTUnwrap(session.heroModel)
            return TrendsView.exportTitles(
                points: hero.points, label: { hero.label }, takeaway: { nil }).subtitle
        }
        let week = session()
        XCTAssertEqual(SlideImage.rangeText(try trend(SlideImage.chart(from: week)).series),
                       try exportSubtitle(week))
        let one = session(days: [staleDays()[4]])
        XCTAssertEqual(SlideImage.rangeText(try trend(SlideImage.chart(from: one)).series),
                       try exportSubtitle(one))
    }

    /// The story level reaches the renderer: Guided and Annotated name each line at its end,
    /// Plain keeps the legend. The same slide is drawn at each level, so the story is the only
    /// difference (Plain also drops the takeaway in the real flow, which would differ anyway).
    func testTheStoryLevelPicksLineEndLabels() throws {
        let base = try trend(SlideImage.chart(from: session(story: .guided)))
        func slide(_ story: ChartStory) -> TrendSlide {
            TrendSlide(
                metric: base.metric, title: base.title, series: base.series, yAxis: base.yAxis,
                definitionChangeDays: base.definitionChangeDays,
                definitionChangeReason: base.definitionChangeReason, takeaway: base.takeaway,
                source: base.source, asOf: base.asOf, story: story)
        }
        let plain = try XCTUnwrap(SlideImage.render(.trend(slide(.plain))))
        let guided = try XCTUnwrap(SlideImage.render(.trend(slide(.guided))))
        let annotated = try XCTUnwrap(SlideImage.render(.trend(slide(.annotated))))
        XCTAssertNotEqual(plain, guided, "Plain keeps the legend, Guided names the line")
        XCTAssertEqual(guided, annotated)
        XCTAssertEqual(try trend(SlideImage.chart(from: session(story: .plain))).story, .plain)
        XCTAssertEqual(SlideImage.notes(for: .trend(slide(.plain))),
                       SlideImage.notes(for: .trend(slide(.guided))), "the footer text is the same")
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
        // D7: nor does the footer or the copied description.
        let chart = try XCTUnwrap(SlideImage.chart(from: session()))
        for text in SlideImage.notes(for: chart) + [SlideImage.describe(chart)] {
            XCTAssertFalse(text.contains(Self.workspace), text)
        }
    }

    /// The footer names where the days came from; a stored value this app does not know is not
    /// echoed onto an image that leaves the machine.
    func testTheFooterNamesTheSourceTheDaysCarry() throws {
        for (stored, shown) in [("jamf-cli", "jamf-cli snapshots"), ("csv", "CSV export"),
                                ("odd-private-value", "saved summaries")] {
            let chart = try XCTUnwrap(SlideImage.chart(from: session(days: staleDays(source: stored))))
            let first = try XCTUnwrap(SlideImage.notes(for: chart).first)
            XCTAssertTrue(first.hasSuffix("Source: \(shown)"), first)
            if shown == "saved summaries" { XCTAssertFalse(first.contains(stored), first) }
        }
    }

    /// A day without a stale count is not drawn, so its source is not named under the chart.
    func testTheFooterNamesOnlyTheSourcesOfTheDaysItDraws() throws {
        let undrawn = DailySummary(
            date: "2026-12-06", totalDevices: 100, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "csv")
        let chart = try XCTUnwrap(SlideImage.chart(from: session(days: staleDays() + [undrawn])))
        let first = try XCTUnwrap(SlideImage.notes(for: chart).first)
        XCTAssertTrue(first.hasSuffix("Source: jamf-cli snapshots"), first)
    }

    /// The band chart is drawn from ea-results days, which carry no summary figure of their own:
    /// it names the range's sources, not "saved summaries" for want of a date match.
    func testTheBandChartNamesTheSourcesOfTheRange() throws {
        let band = session(metric: .mscpBandTrend)
        let model = try XCTUnwrap(band.heroModel)
        let store = try XCTUnwrap(band.snapshot).store
        XCTAssertEqual(model.figureSource(in: store, demo: false), "jamf-cli snapshots")
        XCTAssertEqual(model.figureSource(in: store, demo: true), "demo data")
    }

    func testADemoImageSaysItIsDemoData() throws {
        let chart = try XCTUnwrap(SlideImage.chart(from: session(days: staleDays(), demo: true)))
        XCTAssertTrue(try XCTUnwrap(SlideImage.notes(for: chart).first).hasSuffix("Source: demo data"))
        let adoption = SlideImage.chart(from: AdoptionFigures(
            bars: [], hasFeed: false, asOf: Date(timeIntervalSince1970: 1_700_000_000), demo: true))
        XCTAssertTrue(try XCTUnwrap(SlideImage.notes(for: adoption).first).hasSuffix("Source: demo data"))
    }

    func testTheAdoptionImageLeadsWithItsInventoryDate() throws {
        let asOf = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-11-30"))
        let chart = SlideImage.chart(from: AdoptionFigures(
            bars: OSAdoptionChart.bars(
                rows: [InventorySummaryRow(osVersion: "15.4", count: 8)], sofaRows: []),
            hasFeed: false, asOf: asOf))
        // One snapshot has no range, so the first line is the date and the source.
        let notes = SlideImage.notes(for: chart)
        XCTAssertEqual(notes.first, "As of 2026-11-30  ·  Source: jamf-cli snapshots")
        XCTAssertEqual(notes.count, 2, "the adoption chart's own footnote is the second line")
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

    /// Writes the trend image at each story level and the adoption image to
    /// `JRC_CHART_PREVIEW_DIR` for a person to look at. Skipped unless that names a folder.
    func testWriteSlideImagesWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["JRC_CHART_PREVIEW_DIR"], !dir.isEmpty
        else { throw XCTSkip("set JRC_CHART_PREVIEW_DIR to write slide images") }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for story in ChartStory.allCases {
            let chart = try XCTUnwrap(SlideImage.chart(from: session(story: story)))
            try XCTUnwrap(SlideImage.render(chart))
                .write(to: out.appendingPathComponent("slide-trend-\(story.rawValue).png"))
        }
        let asOf = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-11-30"))
        let adoption = SlideImage.chart(from: AdoptionFigures(
            bars: OSAdoptionChart.bars(
                rows: [InventorySummaryRow(osVersion: "15.4", count: 8),
                       InventorySummaryRow(osVersion: "26.1", count: 12)], sofaRows: []),
            hasFeed: false, asOf: asOf))
        try XCTUnwrap(SlideImage.render(adoption))
            .write(to: out.appendingPathComponent("slide-adoption.png"))
        // The footer's source: a CSV-fed workspace, and demo data on both slides.
        let csv = try XCTUnwrap(SlideImage.chart(from: session(days: staleDays(source: "csv"))))
        try XCTUnwrap(SlideImage.render(csv))
            .write(to: out.appendingPathComponent("slide-trend-csv.png"))
        let demo = try XCTUnwrap(SlideImage.chart(from: session(days: staleDays(), demo: true)))
        try XCTUnwrap(SlideImage.render(demo))
            .write(to: out.appendingPathComponent("slide-trend-demo.png"))
        let demoAdoption = SlideImage.chart(from: AdoptionFigures(
            bars: OSAdoptionChart.bars(
                rows: [InventorySummaryRow(osVersion: "15.4", count: 8)], sofaRows: []),
            hasFeed: false, asOf: asOf, demo: true))
        try XCTUnwrap(SlideImage.render(demoAdoption))
            .write(to: out.appendingPathComponent("slide-adoption-demo.png"))
    }
}
