import XCTest
@testable import JamfReports

/// The group's current Patch % is absent, never 0 and never the blend, where the workspaces that
/// have one recorded it on different definitions (the per-title mean before 2.9, the
/// device-weighted share after): a mean of the two is a level no workspace was measured on, as
/// for the Security Score (`FleetRollupScoreGroupTests`). Each reader of the group figure shows
/// it as "—" with the cause beside it, and the Fleet Trend, which already blanked that day,
/// reads the same rule.
final class FleetRollupPatchGroupTests: XCTestCase {

    private static let device = DailySummary.deviceWeightedPatchBasis
    private static let perTitle: String? = nil

    private func day(
        _ date: String, patch: Double? = 90, basis: String? = nil, devices: Int = 10,
        scoreBasis: String? = "same"
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: 80, compliancePct: nil,
            staleCount: 2, osCurrentPct: 50, crowdstrikePct: nil,
            patchPct: patch, source: "jamf-cli", sipPct: 80, firewallPct: 80, gatekeeperPct: 80,
            securityScore: 60, patchPctBasis: basis, securityScoreBasis: scoreBasis)
    }

    private typealias Member = (profile: String, summaries: [DailySummary])

    /// Two workspaces on two days, `a` at 90 over 10 Macs and `b` at 50 over 30: the blend a
    /// device-weighted mean would print is 60.
    private func twoWorkspaces(
        a: String?, b: String?, aScore: String? = "same", bScore: String? = "same"
    ) -> [Member] {
        [("a", [day("2026-12-01", basis: a, scoreBasis: aScore),
                day("2026-12-02", basis: a, scoreBasis: aScore)]),
         ("b", [day("2026-12-01", patch: 50, basis: b, devices: 30, scoreBasis: bScore),
                day("2026-12-02", patch: 50, basis: b, devices: 30, scoreBasis: bScore)])]
    }

    private func rollup(_ members: [Member]) throws -> FleetRollup {
        try XCTUnwrap(FleetReportEmitter.rollup(
            for: ReportGroup(name: "g", workspaces: members.map(\.profile)),
            summariesByProfile: members.map(\.summaries), lookbackDays: 1))
    }

    private func patch(_ rollup: FleetRollup) throws -> FleetRollup.Metric {
        try XCTUnwrap(rollup.metrics.first { $0.key == "patch" })
    }

    /// The workbook's sheet cells as (row, column, text).
    private func cells(_ members: [Member], sheet name: String) throws
        -> [(row: Int, col: Int, text: String)] {
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let sheet = try XCTUnwrap(FleetWorkbookEmitter.workbook(for: model).sheet(named: name))
        return sheet.cells.compactMap { cell in
            if case .string(let text) = cell.value { return (cell.row, cell.col, text) }
            return nil
        }
    }

    // MARK: The roll-up

    func testWorkspacesOnDifferentPatchDefinitionsHaveNoGroupPatchNotTheirBlend() throws {
        let out = try rollup(twoWorkspaces(a: Self.device, b: Self.perTitle))
        let metric = try patch(out)
        XCTAssertNil(metric.value, "the blend would be 60")
        XCTAssertNil(metric.previous)
        XCTAssertNil(metric.delta)
        XCTAssertEqual(out.withheld, [FleetRollup.patchGroupNote],
                       "said once, in place of the Previous sentence")
        // Only patch is withheld: the other percent figures keep theirs.
        XCTAssertNotNil(out.metrics.first { $0.key == "fileVault" }?.value)
    }

    func testOneDefinitionKeepsTheDeviceWeightedPatch() throws {
        for basis in [Self.device, Self.perTitle] {
            let out = try rollup(twoWorkspaces(a: basis, b: basis))
            let metric = try patch(out)
            XCTAssertEqual(try XCTUnwrap(metric.value), 60, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(metric.previous), 60, accuracy: 0.001)
            XCTAssertTrue(out.withheld.isEmpty, "\(out.withheld)")
        }
    }

    func testAWorkspaceWithNoMacsAddsNoDefinitionToCurrentOrPrevious() throws {
        let members: [Member] = [
            ("a", [day("2026-12-01", basis: Self.device), day("2026-12-02", basis: Self.device)]),
            ("b", [day("2026-12-01", patch: 50, basis: Self.perTitle, devices: 0),
                   day("2026-12-02", patch: 50, basis: Self.perTitle, devices: 0)]),
        ]
        let out = try rollup(members)
        let metric = try patch(out)
        XCTAssertEqual(try XCTUnwrap(metric.value), 90, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(metric.previous), 90, accuracy: 0.001)
        XCTAssertTrue(out.withheld.isEmpty, "\(out.withheld)")
        // The Fleet Trend line draws the same days: the workspace with no Macs blanks none.
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        XCTAssertEqual(model.trend.compactMap(\.patchPct), [90, 90])
    }

    /// A definition that changed between the two days leaves the current figure alone: it is one
    /// definition today, and only its Previous is withheld, as before.
    func testAChangeBetweenTheTwoDaysWithholdsOnlyThePrevious() throws {
        let members: [Member] = [
            ("a", [day("2026-12-01", patch: 90, basis: Self.perTitle),
                   day("2026-12-02", patch: 70, basis: Self.device)]),
        ]
        let out = try rollup(members)
        let metric = try patch(out)
        XCTAssertEqual(try XCTUnwrap(metric.value), 70, accuracy: 0.001)
        XCTAssertNil(metric.previous)
        XCTAssertEqual(out.withheld, [FleetRollup.patchBasisNote])
    }

    func testTheRollupAndTheFleetTrendAgreeOnTheDay() throws {
        let members = twoWorkspaces(a: Self.device, b: Self.perTitle)
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let row = try XCTUnwrap(model.universal.first { $0.key == "patch" }, "set up: the row")
        XCTAssertNil(row.value)
        XCTAssertEqual(model.trend.map(\.date), ["2026-12-01", "2026-12-02"], "set up: both days")
        XCTAssertTrue(model.trend.allSatisfy { $0.patchPct == nil })
    }

    // MARK: Each reader of the group figure

    func testTheFleetCSVReadsPatchAsDashesAndSaysWhy() throws {
        let csv = FleetReportEmitter.csv(
            for: try rollup(twoWorkspaces(a: Self.device, b: Self.perTitle)))
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("Patch %,—,—,—"), "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains(FleetRollup.patchGroupNote) }, "\(lines)")
        XCTAssertFalse(csv.contains("Patch %,60"), "\(lines)")
    }

    func testTheFleetSummaryPatchRowReadsDashesAndCarriesTheNote() throws {
        let all = try cells(twoWorkspaces(a: Self.device, b: Self.perTitle), sheet: "Fleet Summary")
        let label = try XCTUnwrap(all.first { $0.col == 0 && $0.text == "Patch %" })
        let row = all.filter { $0.row == label.row }.sorted { $0.col < $1.col }.map(\.text)
        XCTAssertEqual(row, ["Patch %", "—", "—", "—"])
        XCTAssertTrue(all.contains { $0.text == "Note: " + FleetRollup.patchGroupNote })
    }

    func testTheSecurityPostureSheetReadsDashesAndSaysWhyInTheFreeRowBelow() throws {
        let members = twoWorkspaces(a: Self.device, b: Self.perTitle)
        let all = try cells(members, sheet: "Security Posture")
        let label = try XCTUnwrap(all.first { $0.col == 0 && $0.text == "Patch %" })
        XCTAssertEqual(all.first { $0.row == label.row && $0.col == 1 }?.text, "—")
        let note = try XCTUnwrap(all.first { $0.text == "Note: " + FleetRollup.patchGroupNote })
        let controls = all.filter { $0.col == 0 && $0.row > 0 && $0.row < note.row }
        XCTAssertEqual(note.row, controls.map(\.row).max().map { $0 + 1 },
                       "the note sits directly under the table, so no row of it moves")
    }

    /// A group with no patch and no score says each in its own row, and the chart stays below
    /// both, on the row it has whichever way the figures read.
    func testPatchAndScoreBothAbsentTakeTwoRowsAndTheChartStaysBelow() throws {
        let both = twoWorkspaces(
            a: Self.device, b: Self.perTitle, aScore: "one", bScore: "two")
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: both, lookbackDays: 1, timestamp: "t"))
        let sheet = try XCTUnwrap(
            FleetWorkbookEmitter.workbook(for: model).sheet(named: "Security Posture"))
        let notes = sheet.cells.compactMap { cell -> (row: Int, text: String)? in
            if case .string(let text) = cell.value, text.hasPrefix("Note: ") {
                return (cell.row, text)
            }
            return nil
        }.sorted { $0.row < $1.row }
        XCTAssertEqual(notes.map(\.text), ["Note: " + FleetRollup.patchGroupNote,
                                           "Note: " + FleetRollup.scoreGroupNote])
        XCTAssertEqual(notes[1].row, notes[0].row + 1)
        let image = try XCTUnwrap(sheet.imageEmbeds.first)
        XCTAssertGreaterThan(image.row, notes[1].row, "the picture sits below both notes")
    }

    func testAGroupOnOneDefinitionKeepsPatchAndShowsNoNoteOnEitherSheet() throws {
        let members = twoWorkspaces(a: Self.device, b: Self.device)
        for name in ["Fleet Summary", "Security Posture"] {
            let all = try cells(members, sheet: name)
            XCTAssertFalse(all.contains { $0.text.contains(FleetRollup.patchGroupNote) }, name)
            let label = try XCTUnwrap(all.first { $0.col == 0 && $0.text == "Patch %" })
            XCTAssertEqual(all.first { $0.row == label.row && $0.col == 1 }?.text, "60.0%", name)
        }
    }
}
