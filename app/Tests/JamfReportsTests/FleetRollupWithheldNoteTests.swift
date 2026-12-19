import XCTest
@testable import JamfReports

/// The fleet rollup shows no Previous or change for a figure whose two days were not counted the
/// same way, and the reader of the fleet CSV or the Fleet Summary sheet is told why in a note.
/// Before, only a group that mixed marked and unmarked workspaces got one (`mixedScope`), so a
/// group whose every workspace flipped together showed dashes with no reason. These tests read
/// the CSV text and the sheet cells, not the rollup model.
final class FleetRollupWithheldNoteTests: XCTestCase {

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 5)
    private static let unknown = RecordedFleetScope(key: nil)

    private static let scopeChanged =
        "Unmanaged devices were left out on one of the two days compared and counted on the "
        + "other in at least one workspace, so the figures that count devices show no previous "
        + "value or change."
    private static let scopeUnknown =
        "The devices counted on one of the two days compared could not be established in at "
        + "least one workspace (that day could not tell which devices were unmanaged), so the "
        + "figures that count devices show no previous value or change."
    private static let staleRule =
        "The stale rule changed between the two days compared in at least one workspace, so "
        + "Stale Macs shows no previous value or change."
    private static let patch =
        "Patch compliance was recorded under different definitions across the workspaces or "
        + "days compared (device-weighted from 2.9), so it shows no previous value or change."
    private static let score =
        "The security score was recorded under different definitions across the workspaces or "
        + "days compared (it weighs a different set of inputs), so it shows no previous value "
        + "or change."

    private func day(
        _ date: String, scope: RecordedFleetScope? = nil, devices: Int = 10,
        patchBasis: String? = nil, scoreBasis: String? = nil, staleDays: Int? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: 80, compliancePct: nil,
            staleCount: staleDays.map { _ in 2 }, osCurrentPct: 50, crowdstrikePct: nil,
            patchPct: 70, source: "jamf-cli", sipPct: 80, firewallPct: 80, gatekeeperPct: 80,
            securityScore: 60, patchPctBasis: patchBasis, securityScoreBasis: scoreBasis,
            staleRule: staleDays.map { RecordedStaleRule(StaleRule(days: $0)) },
            fleetScope: scope)
    }

    /// Two workspaces, each with the same two days built by `make`.
    private func members(
        _ make: (String) -> [DailySummary]
    ) -> [(profile: String, summaries: [DailySummary])] {
        [("a", make("a")), ("b", make("b"))]
    }

    /// The CSV the group report writes, and the Fleet Summary sheet of its workbook.
    private func outputs(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) throws -> (csv: [String], sheet: [String]) {
        let group = ReportGroup(name: "g", workspaces: members.map(\.profile))
        let rollup = try XCTUnwrap(FleetReportEmitter.rollup(
            for: group, summariesByProfile: members.map(\.summaries), lookbackDays: 1))
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let sheet = try XCTUnwrap(
            FleetWorkbookEmitter.workbook(for: model).sheet(named: "Fleet Summary"))
        let cells = sheet.cells.compactMap { cell -> String? in
            if case .string(let text) = cell.value { return text }
            return nil
        }
        return (FleetReportEmitter.csv(for: rollup).split(separator: "\n").map(String.init), cells)
    }

    /// The text after "Note: " of every note line (a CSV field with a comma is quoted).
    private func notes(_ lines: [String]) -> [String] {
        lines.compactMap { line in
            let text = line.hasPrefix("\"") ? String(line.dropFirst().dropLast()) : line
            return text.hasPrefix("Note: ") ? String(text.dropFirst(6)) : nil
        }
    }

    // MARK: A flip no workspace escaped

    func testAGroupWhoseEveryWorkspaceFlippedSaysWhyThereIsNoPrevious() throws {
        let both = members { _ in [day("2026-12-01"), day("2026-12-02", scope: Self.kept)] }
        let out = try outputs(both)
        XCTAssertEqual(notes(out.csv), [Self.scopeChanged])
        XCTAssertEqual(notes(out.sheet), [Self.scopeChanged])
        XCTAssertTrue(out.csv.contains("Macs,20,—,—"), "\(out.csv)")
    }

    func testADayThatCouldNotBeCountedSaysSoInstead() throws {
        let both = members { _ in [day("2026-12-01"), day("2026-12-02", scope: Self.unknown)] }
        let out = try outputs(both)
        XCTAssertEqual(notes(out.csv), [Self.scopeUnknown])
        XCTAssertEqual(notes(out.sheet), [Self.scopeUnknown])
    }

    // MARK: The other reasons a Previous is dropped

    func testAChangedStaleRuleSaysSoAndOnlyStaleLosesItsPrevious() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", staleDays: 30), day("2026-12-02", staleDays: 45)]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.staleRule])
        XCTAssertEqual(notes(out.sheet), [Self.staleRule])
        XCTAssertTrue(out.csv.contains { $0.hasPrefix("Stale Macs,") && $0.hasSuffix(",—,—") })
        XCTAssertTrue(out.csv.contains { $0.hasPrefix("Macs,") && !$0.hasSuffix(",—,—") })
    }

    func testAPatchFigureOnTwoDefinitionsSaysSo() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", patchBasis: nil),
                   day("2026-12-02", patchBasis: DailySummary.deviceWeightedPatchBasis)]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.patch])
        XCTAssertEqual(notes(out.sheet), [Self.patch])
    }

    func testASecurityScoreOnTwoDefinitionsSaysSo() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", scoreBasis: "fileVault"),
                   day("2026-12-02", scoreBasis: "fileVault,sip")]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.score])
        XCTAssertEqual(notes(out.sheet), [Self.score])
    }

    /// The mix note (one workspace marked, one not) comes first, then each reason a previous was
    /// withheld, scope before the rest.
    func testEveryReasonIsSaidOnce() throws {
        let out = try outputs([
            ("a", [day("2026-12-01"),
                   day("2026-12-02", scope: Self.kept,
                       patchBasis: DailySummary.deviceWeightedPatchBasis)]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        let expected = ["mixed basis: 1 of 2 workspaces leave unmanaged devices out",
                        Self.scopeChanged, Self.patch]
        XCTAssertEqual(notes(out.csv), expected)
        XCTAssertEqual(notes(out.sheet), expected)
    }

    // MARK: Nothing withheld, nothing said

    func testNoNoteWhenEveryPreviousIsKept() throws {
        for scope in [nil, Self.kept] as [RecordedFleetScope?] {
            let out = try outputs(members { _ in
                [day("2026-12-01", scope: scope), day("2026-12-02", scope: scope)]
            })
            XCTAssertEqual(notes(out.csv), [], "\(String(describing: scope))")
            XCTAssertEqual(notes(out.sheet), [])
            XCTAssertTrue(out.csv.contains { $0.hasPrefix("Macs,") && !$0.hasSuffix(",—,—") })
        }
    }

    /// One workspace counted kept Macs on both days and another counted every Mac on both: the
    /// figures mix, which `mixedScope` says, but every Previous is kept, so nothing is withheld.
    func testAMixedGroupThatDidNotFlipOnlySaysItIsMixed() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", scope: Self.kept), day("2026-12-02", scope: Self.kept)]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        XCTAssertEqual(notes(out.csv),
                       ["mixed basis: 1 of 2 workspaces leave unmanaged devices out"])
        XCTAssertEqual(notes(out.sheet), notes(out.csv))
    }
}
