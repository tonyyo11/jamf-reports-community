import XCTest
@testable import JamfReports

/// `DailySummary.activeDeviceCount`: the Macs in contact within the recorded threshold when the
/// day's ages can say, and every Mac that was not stale when they cannot.
@MainActor
final class ActiveDeviceCountTests: XCTestCase {
    private var ages: StaleAgeCounts { .tenMacs }

    private func day(
        stale: Int? = 4, total: Int = 10, rule recorded: StaleRule? = StaleRule(days: 30),
        ages: StaleAgeCounts?
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-01", totalDevices: total, fileVaultPct: nil, compliancePct: nil,
            staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", staleRule: recorded.map(RecordedStaleRule.init), staleAges: ages)
    }

    func testADayWithItsAgesCountsTheMacsInContactAndNamesTheRest() {
        let summary = day(ages: ages)
        XCTAssertEqual(summary.activeDeviceCount, 3)
        XCTAssertEqual(summary.activeDefinition, .dated)
        XCTAssertEqual(summary.unagedMacs, 3)
        XCTAssertEqual(summary.staleCount, 4)
        XCTAssertEqual((summary.activeDeviceCount ?? 0) + (summary.staleCount ?? 0)
            + (summary.unagedMacs ?? 0), summary.totalDevices)
    }

    func testADayWrittenBeforeTheVerdictKeepsEveryMacThatWasNotStale() {
        let summary = day(ages: ages.withoutActivity)
        XCTAssertEqual(summary.activeDeviceCount, 6)
        XCTAssertEqual(summary.activeDefinition, .notStale)
        XCTAssertNil(summary.unagedMacs, "a day that cannot say shows nothing, not 0")
        XCTAssertEqual(day(ages: nil).activeDeviceCount, 6)
        XCTAssertEqual(day(rule: nil, ages: ages).activeDefinition, .notStale)
    }

    func testNoStaleCountIsNoActiveCount() {
        let summary = day(stale: nil, ages: ages)
        XCTAssertNil(summary.activeDeviceCount)
        XCTAssertNil(summary.unagedMacs)
    }

    func testAgesThatDisagreeWithTheRecordedCountAreNotTrusted() {
        // A damaged day bucket would otherwise read as an empty fleet with nothing in contact.
        let summary = day(stale: 5, ages: ages)
        XCTAssertEqual(summary.activeDefinition, .notStale)
        XCTAssertEqual(summary.activeDeviceCount, 5)
        XCTAssertNil(summary.unagedMacs, "the card shows the old count, so it names no Macs")
    }

    /// Active comes from the compliance rows and Computers from `totalDevices`, so the first may
    /// be the larger (spec Risk 1); it is never clamped, and the day keeps its definition.
    func testActiveMayExceedTheFleetTotalWithoutLeavingTheDatedDefinition() {
        let summary = day(total: 1, ages: ages)
        XCTAssertEqual(summary.activeDeviceCount, 3)
        XCTAssertEqual(summary.activeDefinition, .dated)
    }

    func testTheOldDefinitionIsClampedAtZero() {
        XCTAssertEqual(day(stale: 12, total: 10, ages: nil).activeDeviceCount, 0)
    }

    func testClearingTheActivityLeavesEveryStaleFigureAlone() throws {
        let summary = day(ages: ages)
        let older = summary.withoutActivity()
        XCTAssertEqual(older.staleCount, summary.staleCount)
        XCTAssertEqual(older.staleRule, summary.staleRule)
        let kept = try XCTUnwrap(older.staleAges)
        let before = try XCTUnwrap(summary.staleAges)
        XCTAssertEqual(kept.count(atDays: 30), before.count(atDays: 30))
        XCTAssertEqual(kept.total, before.total)
        XCTAssertNil(kept.active(atDays: 30))
        XCTAssertEqual(older.withoutActivity().staleAges, older.staleAges)
    }

    /// The Detail hint says Macs with no usable date are "not counted" only for a day that read
    /// the dated definition; the older count included them (as the caption beside it).
    func testTheActiveHintNamesNoUncountedMacsOnADayThatCountedThem() {
        let dated = day(ages: ages)
        let older = day(ages: nil)
        XCTAssertEqual(dated.activeDefinition, .dated, "set up")
        XCTAssertEqual(older.activeDefinition, .notStale, "set up")
        XCTAssertFalse(OverviewView.olderActive(in: [dated], demoMode: false))
        XCTAssertTrue(OverviewView.olderActive(in: [older], demoMode: false))
        XCTAssertTrue(
            OverviewView.olderActive(in: [dated, older], demoMode: false), "the latest day decides")
        XCTAssertFalse(
            OverviewView.olderActive(in: [older, dated], demoMode: false), "the latest day decides")
        // No day (demo mode, or before the first summary loads) and a day with no stale measure
        // have no old-definition count to describe, so they keep the dated wording.
        XCTAssertFalse(OverviewView.olderActive(in: [], demoMode: false))
        XCTAssertFalse(OverviewView.olderActive(in: [day(stale: nil, ages: nil)], demoMode: false))
        for rule in [StaleRule(days: 30), StaleRule(days: 30, basis: [.contact])] {
            XCTAssertTrue(
                OverviewView.activeDevicesHint(rule: rule, dated: true).contains("are not counted"))
            let hint = OverviewView.activeDevicesHint(rule: rule, dated: false)
            XCTAssertFalse(hint.contains("not counted"), hint)
            XCTAssertTrue(hint.contains("not stale"), hint)
        }
    }

    /// The Devices link names the figure kind the latest day's own definition counted, read from
    /// real days and not from a flag a caller passes by hand.
    func testTheActiveLinkNamesTheFigureTheLatestDayCounted() throws {
        func figure(_ days: [DailySummary]) throws -> ShownFigure.Figure {
            let link = try XCTUnwrap(OverviewView.relatedDestinations(
                .activeDevices, latest: 3, opensDeviceList: true, staleDays: 30,
                olderActive: OverviewView.olderActive(in: days, demoMode: false)).first?.query)
            return try XCTUnwrap(link.shown).figure
        }
        XCTAssertEqual(try figure([day(ages: ages)]), .activeMacs)
        XCTAssertEqual(try figure([day(ages: nil)]), .activeMacsNotStale)
        XCTAssertEqual(try figure([]), .activeMacs)
    }

    /// Demo mode draws its own figure, so a live summary the store kept never makes its Devices
    /// link or its hint speak of an older count (the same gate as `unagedMacs`).
    func testDemoModeNeverReadsTheOlderCountFromTheLiveSummaries() {
        let rule = StaleRule(days: 30)
        let older = day(ages: nil)
        XCTAssertTrue(OverviewView.olderActive(in: [older], demoMode: false), "set up")
        XCTAssertFalse(OverviewView.olderActive(in: [older], demoMode: true))
        XCTAssertTrue(OverviewView.activeDevicesHint(rule: rule, in: [older], demoMode: false)
            .hasPrefix("Every Mac that is not stale at 30d"), "set up")
        XCTAssertTrue(OverviewView.activeDevicesHint(rule: rule, in: [older], demoMode: true)
            .hasPrefix("Macs with a date within 30d."))
    }

    /// What sits beside the Active figure names the rule the day counted it under: the check-in
    /// alone when the configured basis needed a `computers` snapshot the run lacked, never the
    /// configured dates the count did not read. Demo mode words the configured rule.
    func testTheActiveWordingNamesTheRuleTheLatestDayWasCountedUnder() {
        let configured = StaleRule(days: 14, basis: [.checkIn, .inventory])
        let counted = StaleRule(days: 30)
        let recorded = day(ages: ages)
        XCTAssertEqual(recorded.staleRule?.rule, counted, "set up")
        XCTAssertEqual(
            OverviewView.countedStaleRule(in: [recorded], configured: configured, demoMode: false),
            counted)
        XCTAssertEqual(
            OverviewView.countedStaleRule(in: [recorded], configured: configured, demoMode: true),
            configured)
        XCTAssertEqual(
            OverviewView.countedStaleRule(in: [], configured: configured, demoMode: false),
            configured)
        XCTAssertEqual(
            OverviewView.countedStaleRule(
                in: [day(rule: nil, ages: ages)], configured: configured, demoMode: false),
            configured, "a day that records no rule takes the configured one")
        let hint = OverviewView.activeDevicesHint(
            rule: configured, in: [recorded], demoMode: false)
        XCTAssertTrue(hint.hasPrefix("Macs with a date within 30d. "), hint)
        XCTAssertFalse(hint.contains("inventory"), hint)
        XCTAssertTrue(OverviewView.activeDevicesHint(
            rule: configured, in: [recorded], demoMode: true).contains("(check-in or inventory"))
    }

    /// The drill-down hint names the compliance basis and the stale measurement from the latest
    /// stored day; demo mode draws its own figures, so a live day the store kept never reaches it.
    func testDemoModeNeverReadsTheDrillDownHintFromTheLiveSummaries() {
        let rule = StaleRule(days: 30)
        let proxy = DailySummary(
            date: "2026-12-01", totalDevices: 10, fileVaultPct: nil, compliancePct: 80,
            staleCount: 4, osCurrentPct: nil, crowdstrikePct: nil, patchPct: 90,
            source: "jamf-cli", complianceIsProxy: true)
        func hint(_ metric: TrendSeries.Metric, demo: Bool) -> String {
            OverviewView.detailHintText(for: metric, rule: rule, in: [proxy], demoMode: demo)
        }
        XCTAssertTrue(hint(.compliance, demo: false).hasPrefix("Control-gap proxy"), "set up")
        XCTAssertTrue(hint(.compliance, demo: true).hasPrefix("Open Health Audit"))
        XCTAssertNotEqual(hint(.stability, demo: false), hint(.stability, demo: true), "set up")
        XCTAssertEqual(
            hint(.stability, demo: true),
            OverviewView.detailHintText(for: .stability, rule: rule, in: [], demoMode: false))
    }

    /// The two places the Overview reads the older count (the Active hint and the Devices link)
    /// pass the workspace's demo flag: the helpers are tested above, this is the call sites.
    /// A scan, as the hint and the link are members of a view that needs a workspace to run.
    func testTheOverviewsTwoSitesPassTheDemoFlag() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/OverviewView+Detail.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        func count(_ pattern: String) throws -> Int {
            try NSRegularExpression(pattern: pattern).numberOfMatches(
                in: text, range: NSRange(text.startIndex..., in: text))
        }
        let flag = #"demoMode:\s*workspace\.demoMode\)"#
        XCTAssertEqual(
            try count(#"olderActive\(\s*in:\s*trendStore\.filteredSummaries,\s*"# + flag), 1,
            "the Devices link")
        XCTAssertEqual(try count(#"in:\s*trendStore\.filteredSummaries,\s*"# + flag), 2,
                       "the hint and the link")
        XCTAssertEqual(try count(#"filteredSummaries\s*\)"#), 0, "a read that passes no flag")
    }

    /// The Overview's two reads of the latest loaded day: the Active tile's detail and the
    /// Macs its caption says it leaves out. Both go through the helpers the view calls.
    func testTheOverviewReadsTheLatestDayForTheActiveHintAndTheUncountedMacs() {
        let rule = StaleRule(days: 30)
        let dated = day(ages: ages), older = day(ages: nil)
        XCTAssertTrue(
            OverviewView.activeDevicesHint(rule: rule, in: [older, dated], demoMode: false)
                .hasPrefix("Macs with a date within 30d."), "the newest day is dated")
        XCTAssertTrue(
            OverviewView.activeDevicesHint(rule: rule, in: [dated, older], demoMode: false)
                .hasPrefix("Every Mac that is not stale at 30d"),
            "the newest day is the older count")
        XCTAssertTrue(OverviewView.activeDevicesHint(rule: rule, in: [], demoMode: false)
            .hasPrefix("Macs with a date within 30d."), "no day yet reads as the dated count")
        XCTAssertEqual(OverviewView.unagedMacs(in: [older, dated], demoMode: false), 3)
        XCTAssertNil(OverviewView.unagedMacs(in: [dated, older], demoMode: false),
                     "an older day cannot say, so the caption names none")
        XCTAssertNil(OverviewView.unagedMacs(in: [dated], demoMode: true))
        XCTAssertNil(OverviewView.unagedMacs(in: [], demoMode: false))
    }

    /// The three places a day's Active wording leaves the helpers are views the suite does not
    /// host, so their calls are read from source: the Overview's score card passes the counted
    /// rule and the unaged count, its drill-down footnote goes through the gated text, and the
    /// Present snapshot takes the day's rule and unaged count (`ScoreCardFigures.make`).
    func testTheOverviewAndPresentCallSitesPassTheDaysCounts() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        func text(_ path: String) throws -> String {
            try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
        }
        func body(of signature: String, in source: String) throws -> Substring {
            let start = try XCTUnwrap(source.range(of: signature), signature)
            return source[start.upperBound...].prefix(900)
        }
        let card = try body(
            of: "func scoreCardFigure(", in: try text("Views/OverviewView+Sections.swift"))
        XCTAssertTrue(card.contains("Self.countedStaleRule("), "the card words the counted rule")
        XCTAssertTrue(card.contains("Self.unagedMacs("), "the card names the Macs not counted")
        let hint = try body(
            of: "func detailHint(for", in: try text("Views/OverviewView+Detail.swift"))
        XCTAssertTrue(hint.contains("Self.detailHintText("), "the footnote reads the gated text")
        let inputs = try body(
            of: "var metricLabelInputs: MetricLabelInputs",
            in: try text("Views/OverviewView+Detail.swift"))
        XCTAssertTrue(inputs.contains("summaries: trendStore.filteredSummaries"), "the days shown")
        XCTAssertTrue(inputs.contains("configured: workspace.configState.staleRule"), "the rule")
        XCTAssertTrue(inputs.contains("demoMode: workspace.demoMode"), "demo mode words the rule")
    }

    /// The hover help, the accessibility label and the drill-down header name the days the
    /// latest day was counted under, as the tile does; Present's labels are in
    /// `PresentSnapshotTests`.
    func testTheOverviewLabelsNameTheRuleTheLatestDayWasCountedUnder() {
        let configured = StaleRule(days: 14)
        let recorded = day(ages: ages)
        func days(_ summaries: [DailySummary], demo: Bool = false) -> Int? {
            OverviewView.metricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false,
                summaries: summaries, configured: configured, demoMode: demo).staleDays
        }
        XCTAssertEqual(recorded.staleRule?.rule, StaleRule(days: 30), "set up: counted under 30")
        XCTAssertEqual(days([recorded]), 30)
        XCTAssertEqual(days([recorded], demo: true), 14, "demo mode words the configured rule")
        XCTAssertEqual(days([]), 14, "no day takes the configured rule")
    }
}

extension StaleAgeCounts {
    /// Ten Macs at 30 days: 3 active (0, 5 and 30 days), 4 stale (31, 90, never, flagged),
    /// 3 unaged (a future date, no date, and a 3-day contact with no Jamf binary).
    static var tenMacs: StaleAgeCounts {
        StaleAgeCounts(measured: [
            (.days(0), false, false), (.days(5), false, false), (.days(30), false, false),
            (.days(31), false, false), (.days(90), false, false), (.never, false, false),
            (nil, true, false), (.days(-2), false, false), (nil, false, false),
            (.days(3), false, true),
        ])
    }
}
