import XCTest
@testable import JamfReports

/// The Fleet Trend chart breaks a line where a workspace's figure was counted over other devices
/// than on its day before (`devices.exclude_unmanaged` turned on or off, or a day that could not
/// be counted). A figure that counts the whole fleet either way does not break.
final class FleetTrendBoundaryTests: XCTestCase {

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 5)
    private static let keptShareWholeFleet = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security",
        securityWholeFleet: true, macsLeftOut: 5)
    /// What the writer records for Macs it could not scope: no key, shares over the aggregate.
    private static let uncounted = RecordedFleetScope(macsKey: nil, securityWholeFleet: true)

    private func day(
        _ date: String, scope: RecordedFleetScope? = nil, fileVault: Double? = 50,
        devices: Int = 10
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: fileVault, compliancePct: nil,
            staleCount: nil, osCurrentPct: 50, crowdstrikePct: nil, patchPct: 50,
            source: "jamf-cli", sipPct: 50, firewallPct: 50, gatekeeperPct: 50,
            securityScore: 50, fleetScope: scope)
    }

    private func date(_ text: String) throws -> Date {
        try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: text))
    }

    /// The chart's lines by label.
    private func series(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) throws -> [String: ChartSeries] {
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        return Dictionary(uniqueKeysWithValues: FleetWorkbookEmitter.trendSeries(model).map {
            ($0.label, $0)
        })
    }

    private let scopedLines = ["FileVault %", "SIP %", "Firewall %", "Gatekeeper %",
                               "OS Current %", "Security Score"]

    func testTurningTheSwitchOnBreaksEveryScopedLineOnThatDayAndNotPatch() throws {
        let lines = try series([("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept)])])
        for label in scopedLines {
            let line = try XCTUnwrap(lines[label], label)
            XCTAssertEqual(line.definitionChanges, [try date("2026-12-02")], label)
        }
        // The chart's one-line footnote has a clause per broken line: the reason rides on one.
        XCTAssertEqual(
            try XCTUnwrap(lines["FileVault %"]).definitionChangeReason,
            FleetScope.changeReason(from: "", to: RecordedFleetScope.unmanagedOut))
        XCTAssertEqual(lines.values.filter { $0.definitionChangeReason != nil }.count, 1)
        XCTAssertEqual(try XCTUnwrap(lines["Patch %"]).definitionChanges, [],
                       "patch counts the whole fleet either way")
    }

    func testTurningTheSwitchOffBreaksTheLineAgainWithTheOtherReason() throws {
        let lines = try series([("a", [
            day("2026-12-01", scope: Self.kept), day("2026-12-02", scope: Self.kept),
            day("2026-12-03")])])
        let line = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
        XCTAssertEqual(line.definitionChangeReason,
                       FleetScope.changeReason(from: RecordedFleetScope.unmanagedOut, to: ""))
    }

    func testOneWorkspacesFlipBreaksTheGroupLineOnlyOnItsOwnDay() throws {
        let lines = try series([
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept),
                   day("2026-12-03", scope: Self.kept)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]),
        ])
        XCTAssertEqual(try XCTUnwrap(lines["FileVault %"]).definitionChanges,
                       [try date("2026-12-02")])
    }

    func testLinesStayJoinedWhereNoBasisChanged() throws {
        let scoped = [day("2026-12-01", scope: Self.kept), day("2026-12-02", scope: Self.kept)]
        let whole = [day("2026-12-01"), day("2026-12-02")]
        for members in [[("a", scoped), ("b", whole)], [("a", whole), ("b", whole)]] {
            let lines = try series(members)
            XCTAssertEqual(lines.count, 7, "every line is drawn, so the loop below checks them")
            for (label, line) in lines {
                XCTAssertEqual(line.definitionChanges, [], label)
                XCTAssertNil(line.definitionChangeReason, label)
            }
        }
    }

    /// Shares the rows could not recount are whole fleet on both sides of the flip: only the
    /// figures that count the Macs break.
    func testAWholeFleetShareDoesNotBreakAtTheFlipButTheMacFiguresDo() throws {
        let lines = try series([(
            "a", [day("2026-12-01"), day("2026-12-02", scope: Self.keptShareWholeFleet)])])
        for label in ["FileVault %", "SIP %", "Firewall %", "Gatekeeper %", "Security Score",
                      "Patch %"] {
            XCTAssertEqual(try XCTUnwrap(lines[label]).definitionChanges, [], label)
        }
        XCTAssertEqual(try XCTUnwrap(lines["OS Current %"]).definitionChanges,
                       [try date("2026-12-02")])
    }

    func testADayThatCouldNotBeCountedBreaksTheMacLineWithItsOwnReason() throws {
        let lines = try series([("a", [day("2026-12-01"), day("2026-12-02", scope: Self.uncounted)])])
        let line = try XCTUnwrap(lines["OS Current %"])
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-02")])
        XCTAssertEqual(line.definitionChangeReason,
                       FleetScope.changeReason(from: "", to: DailySummary.uncountedScope))
        XCTAssertEqual(try XCTUnwrap(lines["FileVault %"]).definitionChanges, [],
                       "the shares are over the aggregate on both days")
    }

    /// The break sits on a day the line has a point: a workspace's day with no figure is no
    /// "day before", and a break there would leave the flip joined.
    func testTheBreakLandsOnAChartedDayWhenTheDayBesideTheFlipHasNoFigure() throws {
        let lines = try series([("a", [
            day("2026-12-01"),
            day("2026-12-02", scope: Self.kept, fileVault: nil),
            day("2026-12-03", scope: Self.kept)])])
        let line = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(line.points.count, 2)
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
    }

    /// A day whose weight is 0 (every Mac left out) has no point on the group line either.
    func testADayWithNoWeightIsNoDayBeforeAndCarriesNoBreak() throws {
        let lines = try series([("a", [
            day("2026-12-01"),
            day("2026-12-02", scope: Self.kept, devices: 0),
            day("2026-12-03", scope: Self.kept)])])
        let line = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(line.points.count, 2)
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
    }
}
