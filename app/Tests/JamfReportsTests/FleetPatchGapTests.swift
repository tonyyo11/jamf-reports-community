import XCTest
@testable import JamfReports

/// The group Patch % has no point on a day its workspaces recorded it on different definitions
/// (per device since 2.9, a mean across patch titles before). The Fleet Trend chart, the sheet's
/// note under the table and the picture's alt text say so, as they do for the Security Score;
/// a day with no patch figure at all is an absence, not a gap, and says nothing.
final class FleetPatchGapTests: XCTestCase {

    private let device = DailySummary.deviceWeightedPatchBasis

    private func day(
        _ n: Int, patch: Double? = 75, basis: String?, devices: Int = 10,
        scoreBasis: String? = "same"
    ) -> DailySummary {
        DailySummary(
            date: String(format: "2026-12-%02d", n), totalDevices: devices, fileVaultPct: 80,
            compliancePct: nil, staleCount: nil, osCurrentPct: 70, crowdstrikePct: nil,
            patchPct: patch, source: "jamf-cli", sipPct: 82, firewallPct: 78, gatekeeperPct: 84,
            securityScore: 70, patchPctBasis: basis, securityScoreBasis: scoreBasis)
    }

    private typealias Member = (profile: String, summaries: [DailySummary])

    /// A moves to the per-device figure on `aSwitch`, B on `bSwitch` (nil: never).
    private func fleet(days: ClosedRange<Int> = 1...8, aSwitch: Int?, bSwitch: Int?) -> [Member] {
        func member(_ switchDay: Int?, patch: Double) -> [DailySummary] {
            days.map { n in
                day(n, patch: patch, basis: (switchDay.map { n >= $0 } ?? false) ? device : nil)
            }
        }
        return [("a", member(aSwitch, patch: 70)), ("b", member(bSwitch, patch: 80))]
    }

    private func model(_ members: [Member]) throws -> FleetWorkbookModel {
        try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
    }

    private let cause = "its workspaces measured it differently (per device since 2.9, a mean "
        + "across patch titles before)"

    private func patch(_ model: FleetWorkbookModel) -> [String: Double?] {
        Dictionary(uniqueKeysWithValues: model.trend.map { ($0.date, $0.patchPct) })
    }

    // MARK: A roll-out

    /// A moves on Dec 4 and B on Dec 6: Dec 4 and Dec 5 mix the two definitions.
    func testARollOutNamesTheDaysItMixesDefinitions() throws {
        let m = try model(fleet(aSwitch: 4, bSwitch: 6))
        XCTAssertEqual(m.patchGap?.days, ["2026-12-04", "2026-12-05"])
        XCTAssertEqual(m.patchGap?.drawsNothing, false)
        for n in [4, 5] { XCTAssertNil(patch(m)[String(format: "2026-12-%02d", n)] ?? nil) }
        XCTAssertEqual(
            FleetWorkbookEmitter.patchGapNote(m),
            "Patch compliance is not drawn on Dec 4 and Dec 5: \(cause).")
    }

    /// The footnote cuts a long sentence, so the whole of it is in the cell under the table and
    /// in the picture's alt text too.
    func testTheNoteIsUnderTheTableAndInTheAltText() throws {
        let m = try model(fleet(aSwitch: 4, bSwitch: 6))
        let sheet = try XCTUnwrap(FleetWorkbookEmitter.workbook(for: m).sheet(named: "Fleet Trend"))
        let text = sheet.dedupedCells.compactMap { cell -> String? in
            if case .string(let s) = cell.value { return s } else { return nil }
        }
        let sentence = "Patch compliance is not drawn on Dec 4 and Dec 5: \(cause)."
        XCTAssertTrue(text.contains { $0.hasPrefix("Note: ") && $0.contains(sentence) }, "\(text)")
        let alt = try XCTUnwrap(sheet.imageEmbeds.first?.description)
        XCTAssertTrue(alt.contains(sentence), alt)
    }

    // MARK: Never one definition

    func testAFleetOnTwoDefinitionsForGoodDrawsNoPatchLineAndSaysWhy() throws {
        let m = try model(fleet(aSwitch: nil, bSwitch: 1))
        XCTAssertEqual(m.patchGap?.drawsNothing, true)
        XCTAssertNil(FleetWorkbookEmitter.trendSeries(m).first { $0.label == "Patch %" })
        XCTAssertEqual(
            FleetWorkbookEmitter.patchGapNote(m),
            "Patch compliance is not drawn for the group: \(cause). "
                + "Each workspace's own Trends shows its patch compliance.")
    }

    // MARK: A clean fleet

    func testWorkspacesThatChangeTogetherLeaveNoGapAndNoNote() throws {
        let m = try model(fleet(aSwitch: 5, bSwitch: 5))
        XCTAssertNil(m.patchGap)
        XCTAssertNil(FleetWorkbookEmitter.patchGapNote(m))
        XCTAssertEqual(patch(m)["2026-12-05"] ?? nil, 75)
        let never = try model(fleet(aSwitch: nil, bSwitch: nil))
        XCTAssertNil(never.patchGap)
    }

    /// A workspace that counts no Macs adds no definition to the day, and a day on which no
    /// workspace recorded patch compliance is an absence, not a mix.
    func testAnAbsenceIsNotAGap() throws {
        var members = fleet(aSwitch: nil, bSwitch: nil)
        members.append(("c", (1...8).map { day($0, basis: device, devices: 0) }))
        XCTAssertNil(try model(members).patchGap)
        let gapless = [
            ("a", [day(1, basis: nil), day(2, patch: nil, basis: nil), day(3, basis: nil)]),
            ("b", [day(1, basis: nil), day(2, patch: nil, basis: device), day(3, basis: nil)]),
        ]
        XCTAssertNil(try model(gapless).patchGap)
    }

    // MARK: With the score

    /// Both lines are named, patch first as in the chart's order.
    func testAPatchGapAndAScoreGapAreSaidTogether() throws {
        let full = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
        let slim = SecurityScoreFactor.basis(Array(SecurityScoreFactor.nativeDefaults.dropLast()))
        let members = [
            ("a", [day(1, basis: nil, scoreBasis: full), day(2, basis: device, scoreBasis: slim)]),
            ("b", [day(1, basis: nil, scoreBasis: full), day(2, basis: nil, scoreBasis: full)]),
        ]
        let m = try model(members)
        let note = try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(m))
        let patchAt = try XCTUnwrap(note.range(of: "Patch compliance is not drawn")).lowerBound
        let scoreAt = try XCTUnwrap(note.range(of: "Security Score is not drawn")).lowerBound
        XCTAssertLessThan(patchAt, scoreAt, note)
    }

    // MARK: The chart

    /// The workbook's own chart for each case; `JRC_PREVIEW_OUT=<folder>` saves the PNGs. The
    /// footnote is one line: in a roll-out the patch line's own break clause (its long reason)
    /// fills it and the gap clause is cut, so the whole sentence is in the sheet's note and the
    /// alt text; where no break clause comes first the footnote shows the gap.
    func testTheChartDrawsEachCase() throws {
        let cases: [(name: String, members: [Member], footnoteShowsGap: Bool)] = [
            ("fleet-trend-patch-gap-roll-out", fleet(aSwitch: 4, bSwitch: 6), false),
            ("fleet-trend-patch-gap-roll-out-under-way", fleet(aSwitch: 7, bSwitch: nil), true),
            ("fleet-trend-patch-gap-different-for-good", fleet(aSwitch: nil, bSwitch: 1), true),
            ("fleet-trend-patch-one-definition", fleet(aSwitch: 5, bSwitch: 5), false),
        ]
        for (name, members, shows) in cases {
            let built = try model(members)
            let png = try XCTUnwrap(FleetWorkbookEmitter.trendLine(built), name)
            XCTAssertGreaterThan(png.count, 1_000, name)
            let plain = ChartRenderer.lineChart(
                series: FleetWorkbookEmitter.trendSeries(built), yAxis: .percent,
                title: "Fleet Trend", yLabel: "Percent, or score out of 100", footnote: nil)
            XCTAssertEqual(png != plain, shows, name)
            let out = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"] ?? ""
            if !out.isEmpty {
                let dir = URL(fileURLWithPath: out, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try png.write(to: dir.appendingPathComponent("\(name).png"))
            }
        }
    }
}
