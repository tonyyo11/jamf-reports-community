import XCTest
@testable import JamfReports

/// A period report withholds a change between two ends counted over other devices, and says why:
/// a switch change names the devices left out or counted, an end whose scope could not be
/// established says so and claims nothing about counted devices.
final class PeriodReportScopeReasonTests: XCTestCase {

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

    private func summary(_ date: String, scope: RecordedFleetScope?) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: 90, compliancePct: nil, staleCount: nil,
            osCurrentPct: 80, crowdstrikePct: nil, patchPct: 70, source: "test",
            fleetScope: scope)
    }

    private func model(start: RecordedFleetScope?, end: RecordedFleetScope?) -> PeriodReportModel {
        let s = [summary("2026-04-01", scope: start), summary("2026-06-30", scope: end)]
        let period = ReportPeriod.resolve(
            kind: .explicit(start: d("2026-04-01"), end: d("2026-06-30")),
            availableDates: s.map { d($0.date) }, now: d("2026-07-15"), calendar: cal)!
        return PeriodReportModel.build(
            period: period, metrics: PeriodMetricCatalog.fleetMetrics(in: s), summaries: s,
            eaSnapshots: [], profile: "acme", generatedAt: d("2026-07-15"))
    }

    private func about(_ model: PeriodReportModel) throws -> [String] {
        let sheet = try XCTUnwrap(PeriodReportEmitter.workbook(for: model).sheet(named: "About"))
        return sheet.cells.compactMap { cell -> String? in
            if case .string(let text) = cell.value { return text }
            return nil
        }
    }

    private func row(_ model: PeriodReportModel, _ id: String) throws -> PeriodReportModel.Row {
        try XCTUnwrap(model.rows.first { $0.metricID == id })
    }

    // MARK: A switch change keeps its note

    func testASwitchChangeKeepsTheLeftOutAndCountedNote() throws {
        let built = model(start: nil, end: Self.kept)
        for id in ["fileVaultPct", "osCurrentPct"] {
            let r = try row(built, id)
            XCTAssertTrue(r.scopeChanged, id)
            XCTAssertNil(r.change, id)
        }
        let notes = try about(built)
        XCTAssertTrue(notes.contains(PeriodReportModel.scopeDefinitionNote))
        XCTAssertFalse(notes.contains { $0.contains("could not be established") })
    }

    // MARK: An end that could not be counted says so

    func testAnEndThatCouldNotBeCountedDoesNotClaimDevicesWereCounted() throws {
        for (start, end) in [(nil, Self.uncounted), (Self.uncounted, nil)] {
            let built = model(start: start, end: end)
            let r = try row(built, "osCurrentPct")
            XCTAssertTrue(r.scopeChanged)
            XCTAssertTrue(r.scopeUncounted)
            XCTAssertNil(r.change, "the suppressed change stays suppressed")
            // The shares are over the aggregate at both ends, so only the Mac figures changed.
            XCTAssertFalse(try row(built, "fileVaultPct").scopeChanged)
            let notes = try about(built)
            XCTAssertFalse(notes.contains(PeriodReportModel.scopeDefinitionNote),
                           "an end with no count is not one that counted devices")
            XCTAssertTrue(notes.contains(PeriodReportModel.scopeUnknownNote),
                          "\(String(describing: start)) -> \(String(describing: end))")
        }
    }

    /// Kept at one end, no count at the other: the Macs row cannot say what was counted, and
    /// the shares really did go from kept Macs to the whole aggregate, so each row gets its own.
    func testEachRowGetsTheNoteForItsOwnTwoEnds() throws {
        let built = model(start: Self.kept, end: Self.uncounted)
        let macs = try row(built, "osCurrentPct")
        XCTAssertTrue(macs.scopeChanged && macs.scopeUncounted)
        let share = try row(built, "fileVaultPct")
        XCTAssertTrue(share.scopeChanged)
        XCTAssertFalse(share.scopeUncounted)
        XCTAssertNil(share.change)
        let notes = try about(built)
        XCTAssertTrue(notes.contains(PeriodReportModel.scopeDefinitionNote))
        XCTAssertTrue(notes.contains(PeriodReportModel.scopeUnknownNote))
    }

    func testTheNoteForWholeFleetFiguresIsNotAddedWhenOnlyTheyAreCompared() throws {
        let built = model(start: nil, end: Self.uncounted)
        let patch = try row(built, "patchPct")
        XCTAssertFalse(patch.scopeChanged, "patch counts the whole fleet either way")
        // 70 at both ends: the change is computed (zero), not withheld.
        XCTAssertEqual(try XCTUnwrap(patch.change), 0, accuracy: 0.0001)
        XCTAssertEqual(patch.startValue, 70)
        XCTAssertEqual(patch.endValue, 70)
    }

    func testTheSameBasisAtBothEndsCarriesNoNote() throws {
        for scope in [nil, Self.kept, Self.uncounted] {
            let built = model(start: scope, end: scope)
            XCTAssertFalse(built.rows.contains(where: \.scopeChanged))
            let notes = try about(built)
            XCTAssertFalse(notes.contains(PeriodReportModel.scopeDefinitionNote))
            XCTAssertFalse(notes.contains { $0.contains("could not be established") })
        }
    }
}
