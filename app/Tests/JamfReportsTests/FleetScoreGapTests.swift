import XCTest
@testable import JamfReports

/// The group Security Score is drawn only on a day the workspaces it averages were scored under
/// one definition, as Patch % is: a mean of two scales is no score. The chart and the Fleet Trend
/// sheet read the one figure, so a day with no figure has no point and a "—" cell, never a 0.
final class FleetScoreGapTests: XCTestCase {

    private let full = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
    private let slim = SecurityScoreFactor.basis(
        Array(SecurityScoreFactor.nativeDefaults.dropLast()))

    private func day(_ n: Int, score: Double, basis: String, devices: Int = 10) -> DailySummary {
        DailySummary(
            date: String(format: "2026-12-%02d", n), totalDevices: devices, fileVaultPct: 80,
            compliancePct: nil, staleCount: nil, osCurrentPct: 70, crowdstrikePct: nil,
            patchPct: 75, source: "jamf-cli", sipPct: 82, firewallPct: 78, gatekeeperPct: 84,
            securityScore: score, securityScoreBasis: basis)
    }

    /// A moves to the slimmer set on `aSwitch`, B on `bSwitch` (nil: never).
    private func fleet(
        days: ClosedRange<Int> = 1...8, aSwitch: Int?, bSwitch: Int?
    ) -> [(profile: String, summaries: [DailySummary])] {
        func member(_ switchDay: Int?, old: Double, new: Double) -> [DailySummary] {
            days.map { n in
                let moved = switchDay.map { n >= $0 } ?? false
                return day(n, score: moved ? new : old, basis: moved ? slim : full)
            }
        }
        return [("a", member(aSwitch, old: 70, new: 82)), ("b", member(bSwitch, old: 72, new: 80))]
    }

    private func model(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) throws -> FleetWorkbookModel {
        try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
    }

    private func cells(_ model: FleetWorkbookModel) throws -> [String] {
        let book = FleetWorkbookEmitter.workbook(for: model)
        let sheet = try XCTUnwrap(book.sheet(named: "Fleet Trend"))
        return sheet.dedupedCells.map {
            switch $0.value {
            case .string(let s): s
            case .int(let i): "\(i)"
            default: ""
            }
        }
    }

    private func score(_ model: FleetWorkbookModel) -> [String: Double?] {
        Dictionary(uniqueKeysWithValues: model.trend.map { ($0.date, $0.securityScore) })
    }

    // MARK: A roll-out

    /// A moves on Dec 4 and B on Dec 6: Dec 4 and Dec 5 mix the two definitions.
    func testARollOutHasNoGroupScoreOnTheDaysItMixesDefinitions() throws {
        let m = try model(fleet(aSwitch: 4, bSwitch: 6))
        let byDay = score(m)
        for n in [1, 2, 3] { XCTAssertEqual(byDay[String(format: "2026-12-%02d", n)] ?? nil, 71) }
        for n in [4, 5] {
            XCTAssertNil(byDay[String(format: "2026-12-%02d", n)] ?? nil, "Dec \(n)")
        }
        for n in [6, 7, 8] { XCTAssertEqual(byDay[String(format: "2026-12-%02d", n)] ?? nil, 81) }
        XCTAssertEqual(
            m.scoreGap,
            .init(days: ["2026-12-04", "2026-12-05"], drawsNothing: false, markOnly: false))
    }

    func testTheLineBreaksOnTheFirstDayItDrawsTheNewDefinitionAndSaysWhatChanged() throws {
        let m = try model(fleet(aSwitch: 4, bSwitch: 6))
        let breaks = m.definitionBreaks.filter { $0.metric == .securityScore }
        XCTAssertEqual(breaks.map(\.date), ["2026-12-06"], "not on either workspace's own day")
        XCTAssertEqual(
            breaks.first?.reason, "Its factors or their weights changed in Config › Scoring.")
    }

    /// One function decides both: a day is a "—" cell exactly when the line has no point on it.
    func testTheChartAndTheSheetLeaveOutTheSameDays() throws {
        let m = try model(fleet(aSwitch: 4, bSwitch: 6))
        let line = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(m).first { $0.label == "Security Score" })
        let calendar = ChartRenderer.chartCalendar()
        let drawn = Set(line.points.map { calendar.component(.day, from: $0.date) })
        XCTAssertEqual(drawn, [1, 2, 3, 6, 7, 8])
        let all = try cells(m)
        // Each sheet row is date, Macs, then the figures: the score is the last of the nine.
        let rows = stride(from: 9, to: all.count, by: 9).prefix(m.trend.count)
        for (offset, start) in rows.enumerated() {
            let cell = all[start + 8]
            let n = offset + 1
            XCTAssertEqual(cell == "—", !drawn.contains(n), "Dec \(n): \(cell)")
            XCTAssertNotEqual(cell, "0", "Dec \(n)")
        }
    }

    func testTheFootnoteNamesTheDaysAndTheCauseUnderTheChartAndTheTable() throws {
        let m = try model(fleet(aSwitch: 4, bSwitch: 6))
        XCTAssertEqual(m.scoreGap?.markOnly, false)
        let note = "Security Score is not drawn on Dec 4 and Dec 5: its workspaces are scored on "
            + "different factors or weights."
        XCTAssertEqual(FleetWorkbookEmitter.scoreGapNote(m), note)
        XCTAssertTrue(try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(m)).hasSuffix(note))
        XCTAssertTrue(try cells(m).contains { $0.hasPrefix("Note: ") && $0.hasSuffix(note) })
    }

    /// Three days are named in full, from four the first two and a count, as for lines.
    func testManyDaysNameTwoAndCountTheRest() throws {
        let m = try model(fleet(days: 1...10, aSwitch: 2, bSwitch: 7))
        XCTAssertEqual(m.scoreGap?.days.count, 5)
        XCTAssertEqual(
            FleetWorkbookEmitter.scoreGapNote(m),
            "Security Score is not drawn on Dec 2, Dec 3 and 3 more: its workspaces are scored "
                + "on different factors or weights.")
        let three = try model(fleet(days: 1...8, aSwitch: 2, bSwitch: 5))
        XCTAssertTrue(
            try XCTUnwrap(FleetWorkbookEmitter.scoreGapNote(three))
                .contains("on Dec 2, Dec 3 and Dec 4:"))
    }

    // MARK: Different for good

    func testWorkspacesScoredDifferentlyForGoodDrawNoGroupLineAndSayWhy() throws {
        let m = try model(fleet(aSwitch: nil, bSwitch: 1))
        XCTAssertFalse(m.trend.isEmpty, "set up: days to check")
        XCTAssertTrue(m.trend.allSatisfy { $0.securityScore == nil })
        XCTAssertEqual(m.scoreGap?.drawsNothing, true)
        XCTAssertTrue(m.definitionBreaks.filter { $0.metric == .securityScore }.isEmpty)
        XCTAssertNil(FleetWorkbookEmitter.trendSeries(m).first { $0.label == "Security Score" })
        XCTAssertEqual(
            FleetWorkbookEmitter.scoreGapNote(m),
            "Security Score is not drawn for the group: its workspaces are scored on different "
                + "factors or weights. Each workspace's own Trends shows its score.")
        XCTAssertEqual(try cells(m).filter { $0 == "—" }.count, m.trend.count,
                       "the score column is a dash on every row and nothing else is")
        XCTAssertNotNil(FleetWorkbookEmitter.trendSeries(m).first { $0.label == "Patch %" },
                        "the other lines are still drawn")
    }

    /// Two workspaces that differ only in how "Checked in" counts: the footnote names the upgrade
    /// rolling out, not a changed factor, as the roll-up's note does.
    func testWorkspacesThatDifferOnlyByTheCheckedInMarkSaySo() throws {
        let upgraded = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
        let older = SecurityScoreFactor.withoutDefinitionMarks(upgraded)
        let m = try model([
            ("a", (1...3).map { day($0, score: 70, basis: older) }),
            ("b", (1...3).map { day($0, score: 80, basis: upgraded) }),
        ])
        XCTAssertEqual(m.scoreGap?.markOnly, true)
        XCTAssertEqual(
            FleetWorkbookEmitter.scoreGapNote(m),
            "Security Score is not drawn for the group: its workspaces count \"Checked in\" two "
                + "ways. Each workspace's own Trends shows its score.")
    }

    /// One gap day that is mark-only and one that is a changed factor: the footnote cannot call
    /// all of them the upgrade.
    func testAGapOfBothCausesNamesTheChangedFactor() throws {
        let older = SecurityScoreFactor.withoutDefinitionMarks(full)
        let m = try model([
            ("a", [day(1, score: 70, basis: older), day(2, score: 70, basis: older)]),
            ("b", [day(1, score: 80, basis: full), day(2, score: 80, basis: slim)]),
        ])
        XCTAssertEqual(m.scoreGap?.days, ["2026-12-01", "2026-12-02"])
        XCTAssertEqual(m.scoreGap?.markOnly, false)
        XCTAssertTrue(
            try XCTUnwrap(FleetWorkbookEmitter.scoreGapNote(m))
                .contains(FleetRollup.scoreGroupCause))
    }

    // MARK: A clean fleet

    /// Workspaces on one definition draw the weighted mean as before, with no note and a break
    /// only where they all change together.
    func testAFleetOnOneDefinitionIsUnchanged() throws {
        let m = try model(fleet(aSwitch: 5, bSwitch: 5))
        let byDay = score(m)
        XCTAssertEqual(byDay["2026-12-04"] ?? nil, 71)
        XCTAssertEqual(byDay["2026-12-05"] ?? nil, 81)
        XCTAssertNil(m.scoreGap)
        XCTAssertNil(FleetWorkbookEmitter.scoreGapNote(m))
        XCTAssertEqual(m.definitionBreaks.filter { $0.metric == .securityScore }.map(\.date),
                       ["2026-12-05"])
        XCTAssertFalse(try cells(m).contains("—"))
        let never = try model(fleet(aSwitch: nil, bSwitch: nil))
        XCTAssertNil(never.scoreGap)
        XCTAssertTrue(never.definitionBreaks.filter { $0.metric == .securityScore }.isEmpty)
    }

    func testAWorkspaceThatCountsNoDevicesAddsNoDefinitionToTheDay() throws {
        var members = fleet(aSwitch: nil, bSwitch: nil)
        // C has a score on the other definition but counts no Macs, so it weighs nothing.
        members.append(("c", (1...8).map { day($0, score: 90, basis: slim, devices: 0) }))
        let m = try model(members)
        XCTAssertNil(m.scoreGap)
        XCTAssertEqual(score(m)["2026-12-01"] ?? nil, 71)
    }

    // MARK: The chart

    /// A and B differ only in how "Checked in" counts, on every day.
    private func checkedInFleet() -> [(profile: String, summaries: [DailySummary])] {
        let upgraded = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
        let older = SecurityScoreFactor.withoutDefinitionMarks(upgraded)
        return [("a", (1...8).map { day($0, score: 70, basis: older) }),
                ("b", (1...8).map { day($0, score: 80, basis: upgraded) })]
    }

    /// The workbook's own chart for each case; `JRC_PREVIEW_OUT=<folder>` saves the PNGs.
    func testTheChartDrawsEachCase() throws {
        let cases: [(String, [(profile: String, summaries: [DailySummary])])] = [
            ("fleet-trend-score-roll-out", fleet(aSwitch: 4, bSwitch: 6)),
            ("fleet-trend-score-different-for-good", fleet(aSwitch: nil, bSwitch: 1)),
            ("fleet-trend-score-one-definition", fleet(aSwitch: 5, bSwitch: 5)),
            ("fleet-trend-score-checked-in", checkedInFleet()),
        ]
        for (name, members) in cases {
            let built = try model(members)
            let png = try XCTUnwrap(FleetWorkbookEmitter.trendLine(built), name)
            XCTAssertGreaterThan(png.count, 1_000, name)
            // The footnote is drawn exactly where the model says a day is left out.
            let plain = ChartRenderer.lineChart(
                series: FleetWorkbookEmitter.trendSeries(built), yAxis: .percent,
                title: "Fleet Trend", yLabel: "Percent, or score out of 100", footnote: nil)
            XCTAssertEqual(png != plain, built.scoreGap != nil, name)
            let out = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"]
            if let folder = out, !folder.isEmpty {
                let dir = URL(fileURLWithPath: folder, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try png.write(to: dir.appendingPathComponent("\(name).png"))
            }
        }
    }
}
