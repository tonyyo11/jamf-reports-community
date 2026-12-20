import XCTest
@testable import JamfReports

/// The period report's Daily detail sheet keeps every figure a number, so a figure that was
/// counted over other devices (or by another rule) than on the previous measured day is marked
/// in a column of its own, the way a chart breaks its line there.
final class PeriodReportDailyChangeTests: XCTestCase {

    private let cal = Calendar(identifier: .gregorian)
    private func d(_ s: String) -> Date {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        f.calendar = cal; f.timeZone = .current
        return f.date(from: s)!
    }

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 5)
    /// What the writer records for Macs it could not scope: no key, shares over the aggregate.
    private static let uncounted = RecordedFleetScope(macsKey: nil, securityWholeFleet: true)

    private func summary(
        _ date: String, scope: RecordedFleetScope? = nil, fileVault: Double? = 90,
        patchBasis: String? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: fileVault, compliancePct: nil,
            staleCount: nil, osCurrentPct: 80, crowdstrikePct: nil, patchPct: 70, source: "test",
            patchPctBasis: patchBasis, fleetScope: scope)
    }

    private func model(_ summaries: [DailySummary]) -> PeriodReportModel {
        let period = ReportPeriod.resolve(
            kind: .explicit(start: d("2026-04-01"), end: d("2026-04-30")),
            availableDates: summaries.map { d($0.date) }, now: d("2026-05-15"), calendar: cal)!
        return PeriodReportModel.build(
            period: period, metrics: PeriodMetricCatalog.fleetMetrics(in: summaries),
            summaries: summaries, eaSnapshots: [], profile: "acme", generatedAt: d("2026-05-15"))
    }

    private func changes(_ built: PeriodReportModel, _ date: String) throws -> [String: Bool] {
        let day = try XCTUnwrap(built.days.first { $0.date == d(date) }, date)
        return Dictionary(
            day.changes.map { ($0.metricID, $0.byScope) }, uniquingKeysWith: { first, _ in first })
    }

    private func uncountedFigures(
        _ built: PeriodReportModel, _ date: String
    ) throws -> Set<String> {
        let day = try XCTUnwrap(built.days.first { $0.date == d(date) }, date)
        return Set(day.changes.filter(\.uncounted).map(\.metricID))
    }

    private func daily(_ built: PeriodReportModel) throws -> [(row: Int, col: Int, text: String)] {
        let sheet = try XCTUnwrap(
            PeriodReportEmitter.workbook(for: built).sheet(named: "Daily detail"))
        return sheet.cells.compactMap { cell in
            if case .string(let text) = cell.value { return (cell.row, cell.col, text) }
            return nil
        }
    }

    func testTurningTheSwitchOnMarksTheScopedFiguresOnThatDayAndNotPatch() throws {
        let built = model([
            summary("2026-04-01"), summary("2026-04-02"),
            summary("2026-04-03", scope: Self.kept), summary("2026-04-04", scope: Self.kept)])
        XCTAssertEqual(try changes(built, "2026-04-01"), [:])
        XCTAssertEqual(try changes(built, "2026-04-02"), [:])
        let flip = try changes(built, "2026-04-03")
        XCTAssertEqual(flip["fileVaultPct"], true)
        XCTAssertEqual(flip["osCurrentPct"], true)
        XCTAssertEqual(flip["totalDevices"], true)
        XCTAssertNil(flip["patchPct"], "patch counts the whole fleet either way")
        XCTAssertEqual(try changes(built, "2026-04-04"), [:], "the second day counts as the first")
    }

    func testAFigureIsComparedWithTheLastDayThatMeasuredIt() throws {
        let built = model([
            summary("2026-04-01"), summary("2026-04-02", fileVault: nil),
            summary("2026-04-03", scope: Self.kept)])
        XCTAssertEqual(try changes(built, "2026-04-02")["fileVaultPct"], nil)
        XCTAssertEqual(try changes(built, "2026-04-03")["fileVaultPct"], true)
    }

    /// A day that could not be counted is not "counted over other devices": the figure says what
    /// is unknown, as the Summary rows do, and the switch flip keeps its own clause.
    func testADayWhoseScopeCouldNotBeEstablishedIsNotMarkedAsOtherDevices() throws {
        let macFigures: Set = ["totalDevices", "osCurrentPct"]
        let toUncounted = model([
            summary("2026-04-01"), summary("2026-04-02", scope: Self.uncounted)])
        XCTAssertEqual(try uncountedFigures(toUncounted, "2026-04-02"), macFigures)
        let fromUncounted = model([
            summary("2026-04-01", scope: Self.uncounted), summary("2026-04-02")])
        XCTAssertEqual(try uncountedFigures(fromUncounted, "2026-04-02"), macFigures,
                       "either side counts")
        let flip = model([summary("2026-04-01"), summary("2026-04-02", scope: Self.kept)])
        XCTAssertEqual(try uncountedFigures(flip, "2026-04-02"), [], "a switch flip was counted")
        let kept = model([summary("2026-04-01", scope: Self.kept),
                          summary("2026-04-02", scope: Self.uncounted)])
        XCTAssertEqual(try changes(kept, "2026-04-02")["fileVaultPct"], true)
        XCTAssertEqual(try uncountedFigures(kept, "2026-04-02"), macFigures,
                       "the shares moved from kept Macs to the aggregate: counted, not unknown")
        let cells = try daily(toUncounted)
        XCTAssertTrue(cells.contains { $0.text.contains("could not be established") }, "\(cells)")
    }

    func testARuleChangeIsMarkedAsADefinitionAndNotAScopeChange() throws {
        let built = model([
            summary("2026-04-01"),
            summary("2026-04-02", patchBasis: DailySummary.deviceWeightedPatchBasis)])
        let day = try changes(built, "2026-04-02")
        XCTAssertEqual(day["patchPct"], false)
        XCTAssertNil(day["fileVaultPct"])
    }

    func testTheNoteNamesEachCauseOnce() {
        let day = PeriodReportModel.DayPoint(
            date: d("2026-04-03"), values: [:], changes: [
                .init(metricID: "fileVaultPct", byScope: true),
                .init(metricID: "sipPct", byScope: true),
                .init(metricID: "totalDevices", byScope: true, uncounted: true),
                .init(metricID: "patchPct", byScope: false)])
        XCTAssertEqual(
            PeriodReportModel.dayChangeNote(day, labels: [
                "fileVaultPct": "FileVault %", "sipPct": "SIP %", "patchPct": "Patch %",
                "totalDevices": "Devices"]),
            "FileVault %, SIP % counted over other devices than on the previous measured day; "
                + "Devices counted over devices that could not be established on this day or "
                + "the previous measured day; "
                + "Patch % measured differently from the previous measured day")
        XCTAssertNil(PeriodReportModel.dayChangeNote(
            PeriodReportModel.DayPoint(date: d("2026-04-03"), values: [:]), labels: [:]))
    }

    func testTheDailySheetNotesTheFlipDayInAColumnOfItsOwn() throws {
        let built = model([
            summary("2026-04-01"), summary("2026-04-02", scope: Self.kept)])
        let cells = try daily(built)
        let header = try XCTUnwrap(cells.first { $0.text == "Measured differently" })
        XCTAssertEqual(header.row, 0)
        let notes = cells.filter { $0.col == header.col && $0.row > 0 }
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.row, 2, "the second day's row")
        XCTAssertTrue(notes.first?.text.contains("FileVault") == true, "\(notes)")
    }

    /// Compliance recorded as an estimate on one day and as a benchmark score on the next is two
    /// definitions, as the Trends screen, the alerts and the HTML trend already read it: the
    /// Daily sheet notes the day, and the Summary row gives no change between the two.
    func testAComplianceEstimateBecomingABenchmarkScoreIsMarkedAndGivesNoChange() throws {
        func day(_ date: String, proxy: Bool) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 10, fileVaultPct: 90, compliancePct: 60,
                staleCount: nil, osCurrentPct: 80, crowdstrikePct: nil, patchPct: 70,
                source: "test", complianceIsProxy: proxy)
        }
        let built = model([day("2026-04-01", proxy: true), day("2026-04-02", proxy: false)])
        XCTAssertEqual(try changes(built, "2026-04-02"), ["compliancePct": false])
        let row = try XCTUnwrap(built.rows.first { $0.metricID == "compliancePct" })
        XCTAssertTrue(row.definitionChanged)
        XCTAssertNil(row.change)
    }

    func testAPeriodWithNoChangeHasNoNoteColumn() throws {
        let built = model([summary("2026-04-01"), summary("2026-04-02")])
        XCTAssertFalse(try daily(built).contains { $0.text == "Measured differently" })
    }
}
