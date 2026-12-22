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
        story: ChartStory = .guided, demo: Bool = false,
        bands: [MSCPChartDataBuilder.BandPoint] = []
    ) -> PresentSession {
        let summaries = (days ?? staleDays()).map { $0.forPresenting() }
        let load = PresentLoad(
            trendSnapshot: TrendStore.TrendSnapshot(
                summaries: summaries, latestSnapshotDate: nil, hasEverFetchedLive: true,
                bandSeries: bands.isEmpty ? [:] : ["NIST": bands],
                baselineNames: bands.isEmpty ? [] : ["NIST"]),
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

    /// The slide reads the takeaway the other exports read: a count groups its thousands, where
    /// the screen's own text prints "1000".
    func testTheSlideTakeawayGroupsCountsLikeTheOtherExports() throws {
        func count(_ date: String, stale: Int) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 20_000, fileVaultPct: nil, compliancePct: nil,
                staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli")
        }
        let slide = try trend(SlideImage.chart(from: session(
            days: [count("2026-12-01", stale: 1_000), count("2026-12-05", stale: 12_500)])))
        XCTAssertEqual(slide.takeaway?.contains("1,000"), true, slide.takeaway ?? "nil")
        XCTAssertEqual(slide.takeaway?.contains("1000"), false, slide.takeaway ?? "nil")
    }

    /// A default-config upgrader's score steps because "Checked in" counts Macs by another rule;
    /// the slide's footnote says so, as the Trends caption does for its own screen.
    func testTheSecurityScoreSlideSaysWhatChangedAtItsBreak() throws {
        let upgraded = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
        let older = SecurityScoreFactor.withoutDefinitionMarks(upgraded)
        let days = [("2026-12-01", 82.0, older), ("2026-12-02", 83.0, older),
                    ("2026-12-03", 74.0, upgraded), ("2026-12-04", 75.0, upgraded)]
            .map { date, score, basis in
                DailySummary(
                    date: date, totalDevices: 10, fileVaultPct: 80, compliancePct: nil,
                    staleCount: nil, osCurrentPct: 70, crowdstrikePct: nil, patchPct: 70,
                    source: "jamf-cli", securityScore: score, securityScoreBasis: basis)
            }
        let chart = try XCTUnwrap(
            SlideImage.chart(from: session(metric: .securityScore, days: days)))
        let slide = try trend(chart)
        let reason = try XCTUnwrap(slide.definitionChangeReason)
        XCTAssertTrue(reason.hasPrefix("\"Checked in\" now leaves out Macs with no usable date"),
                      reason)
        XCTAssertTrue(SlideImage.notes(for: chart).joined(separator: " | ").contains(reason))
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

    /// The band chart is drawn from band points: ea-results days, which jamf-cli wrote and which
    /// carry no summary figure of their own, and summaries' own bands. It names the days it
    /// draws, not "saved summaries" for want of a date match and not a day with no band.
    func testTheBandChartNamesTheDaysItDrawsFrom() throws {
        let counts = MSCPBandCounts(pass: 5, low: 0, medLow: 0, medium: 0, high: 2, noData: 0)
        func point(_ day: String, source: String? = nil) throws -> MSCPChartDataBuilder.BandPoint {
            .init(date: try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: day)),
                  counts: counts, source: source)
        }
        func named(_ bands: [MSCPChartDataBuilder.BandPoint], demo: Bool = false) throws -> String {
            // Every summary day is CSV, so a name taken from the summaries would say "CSV export".
            let band = session(
                metric: .mscpBandTrend, days: staleDays(source: "csv"), demo: demo, bands: bands)
            let model = try XCTUnwrap(band.heroModel)
            return model.figureSource(in: try XCTUnwrap(band.snapshot).store, demo: demo)
        }
        XCTAssertEqual(try named([try point("2026-12-02"), try point("2026-12-03")]),
                       "jamf-cli snapshots", "ea-results days were written by jamf-cli")
        XCTAssertEqual(try named([try point("2026-12-02", source: "csv")]), "CSV export")
        XCTAssertEqual(
            try named([try point("2026-12-02"), try point("2026-11-20", source: "csv")]),
            "jamf-cli snapshots", "a band day before the range is not drawn, so not named")
        XCTAssertEqual(
            try named([try point("2026-12-02"), try point("2026-12-03", source: "csv")]),
            "jamf-cli snapshots + CSV export")
        XCTAssertEqual(try named([try point("2026-12-02")], demo: true), "demo data")
        XCTAssertEqual(try named([]), "saved summaries", "no band is drawn, so none is named")
    }

    /// A trend whose definition changed with the longest reason the app words, under a long
    /// metric name, and the takeaway after it: the footer's second line cannot hold both.
    private func longReasonChart(
        title: String = "Management profile compliance, signed in"
    ) throws -> SlideChart {
        let changed = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-12-03"))
        let dates = try ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05"]
            .map { try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: $0)) }
        let reason = FleetScope.changeReason(from: "", to: RecordedFleetScope.unmanagedOut)
        return .trend(TrendSlide(
            metric: .stale, title: title,
            series: [ChartSeries(
                label: title, color: ChartPalette.cgColor(forMetric: .stale),
                points: zip(dates, [9.0, 8, 4, 5, 3]).map { ($0, $1) },
                definitionChanges: [changed], definitionChangeReason: reason)],
            yAxis: .count, definitionChangeDays: [changed], definitionChangeReason: reason,
            takeaway: "Down 6 devices over the 5 days drawn, from 9 to 3, the lowest in the range.",
            source: FigureSource.jamfCLI, asOf: dates[4], story: .guided))
    }

    /// The reason a figure is measured differently is read whole: the notes line that is too
    /// long for one row goes on a second, and the reason stays in one row.
    func testALongDefinitionChangeReasonIsNotCut() throws {
        let chart = try longReasonChart()
        let notes = try XCTUnwrap(SlideImage.notes(for: chart).last)
        let reason = FleetScope.changeReason(from: "", to: RecordedFleetScope.unmanagedOut)
        // The room the layout gives a footer row, not a wider one a row could pass.
        let size = ChartRenderer.defaultSize
        let lay = ChartRenderer.layout(
            size: size, title: nil, legend: [], yLabel: nil, yTickLabels: ["0", "10"],
            xLabelRowCount: 1, footnote: notes, facts: "Source: jamf-cli")
        let room = size.width - lay.plot.minX - ChartRenderer.Style.pad
        XCTAssertGreaterThan(
            ChartRenderer.textWidth(notes, fontSize: ChartRenderer.Style.noteFont), room,
            "the notes do not fit one row")
        XCTAssertGreaterThan(lay.noteLines.count, 1)
        XCTAssertEqual(lay.noteLines, ChartRenderer.noteRows(notes, maxWidth: room))
        XCTAssertTrue(
            lay.noteLines.contains { $0.contains(reason) }, "the reason is in one row, whole")
        for row in lay.noteLines {
            XCTAssertLessThanOrEqual(
                ChartRenderer.textWidth(row, fontSize: ChartRenderer.Style.noteFont), room, row)
        }
    }

    /// The stale-threshold reason is wider than a row at the slide's width: it wraps by words
    /// and the sentence that says those days could not be counted again is still read, with the
    /// takeaway on the row after it.
    func testAReasonWiderThanARowWrapsInsteadOfBeingCut() {
        let reason = "Stale Computers (>60d) measured differently from Dec 3, 2026: A Mac is now "
            + "stale after more than 60 days since its last check-in. Before, it was more than 30 "
            + "days since its last check-in, and those days could not be counted again."
        let takeaway = "Stale Computers (>60d) fell from 4 to 3 since Dec 3."
        // A row a fifth narrower than the reason, about what a slide's footer has to spare.
        let room = ChartRenderer.textWidth(reason, fontSize: ChartRenderer.Style.noteFont) * 0.8
        let rows = ChartRenderer.noteRows(
            reason + ChartRenderer.noteSeparator + takeaway, maxWidth: room)
        XCTAssertLessThanOrEqual(rows.count, ChartRenderer.maxNoteRows)
        for row in rows {
            XCTAssertLessThanOrEqual(
                ChartRenderer.textWidth(row, fontSize: ChartRenderer.Style.noteFont), room, row)
        }
        XCTAssertTrue(rows.joined(separator: " ").contains("could not be counted again."))
        XCTAssertTrue(rows.last?.hasSuffix(takeaway) == true, "the takeaway ends the notes")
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
        // A reason too long for one footer row goes on a second, under a long and a short name.
        try XCTUnwrap(SlideImage.render(try longReasonChart()))
            .write(to: out.appendingPathComponent("slide-trend-long-reason.png"))
        try XCTUnwrap(SlideImage.render(try longReasonChart(title: "Stale devices")))
            .write(to: out.appendingPathComponent("slide-trend-reason-short-name.png"))
        // The band chart, whose footer names the days its bands come from.
        let counts = MSCPBandCounts(pass: 60, low: 25, medLow: 10, medium: 4, high: 1, noData: 0)
        let bandDays = try staleDays().enumerated().map { index, day in
            MSCPChartDataBuilder.BandPoint(
                date: try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: day.date)),
                counts: counts, source: index.isMultiple(of: 2) ? nil : "csv")
        }
        let band = try XCTUnwrap(SlideImage.chart(
            from: session(metric: .mscpBandTrend, bands: bandDays)))
        try XCTUnwrap(SlideImage.render(band))
            .write(to: out.appendingPathComponent("slide-band.png"))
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
