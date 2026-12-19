import XCTest
@testable import JamfReports

/// A scoped day's weights reach the places a reader sees a figure: the fleet CSV line, the Fleet
/// Summary cell and the Fleet Trend cell. `FleetRollupWeightTests` pins the weights through the
/// rollup and the model; these read the emitted text, so a column that formats the wrong value
/// fails here.
///
/// Workspace `a` has 10 Macs kept and 5 left out; `b` has 30 and counts them all. A patch figure
/// counts the whole fleet, so `a` weighs 15: (80 × 15 + 60 × 30) / 45 = 66.7. A FileVault share
/// is over the kept Macs, so `a` weighs 10: (80 × 10 + 60 × 30) / 40 = 65.0.
final class FleetScopedDayEmitterTests: XCTestCase {

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 5)

    private func day(
        scope: RecordedFleetScope?, devices: Int, fileVault: Double, patch: Double
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: devices, fileVaultPct: fileVault,
            compliancePct: nil, staleCount: nil, osCurrentPct: 50, crowdstrikePct: nil,
            patchPct: patch, source: "jamf-cli", sipPct: 50, firewallPct: 50, gatekeeperPct: 50,
            securityScore: 50, fleetScope: scope)
    }

    private var members: [(profile: String, summaries: [DailySummary])] {
        [("a", [day(scope: Self.kept, devices: 10, fileVault: 80, patch: 80)]),
         ("b", [day(scope: nil, devices: 30, fileVault: 60, patch: 60)])]
    }

    private func sheetRows(_ sheet: Worksheet) -> [Int: [Int: String]] {
        var rows: [Int: [Int: String]] = [:]
        for cell in sheet.cells {
            if case .string(let text) = cell.value { rows[cell.row, default: [:]][cell.col] = text }
        }
        return rows
    }

    func testTheFleetCSVLinesCarryTheScopedWeights() throws {
        let rollup = try XCTUnwrap(FleetReportEmitter.rollup(
            for: ReportGroup(name: "g", workspaces: ["a", "b"]),
            summariesByProfile: members.map(\.summaries), lookbackDays: 1))
        let lines = FleetReportEmitter.csv(for: rollup).split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("FileVault %,65.0%,—,—"), "\(lines)")
        XCTAssertTrue(lines.contains("Patch %,66.7%,—,—"), "\(lines)")
        XCTAssertTrue(lines.contains("Macs,40,—,—"), "\(lines)")
    }

    func testTheFleetSummaryAndFleetTrendCellsCarryTheScopedWeights() throws {
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let workbook = FleetWorkbookEmitter.workbook(for: model)

        let summary = sheetRows(try XCTUnwrap(workbook.sheet(named: "Fleet Summary")))
        let byLabel = Dictionary(
            summary.values.compactMap { row in row[0].map { ($0, row) } },
            uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(byLabel["FileVault %"]?[1], "65.0%")
        XCTAssertEqual(byLabel["Patch %"]?[1], "66.7%")

        // Fleet Trend: Date, Macs, FileVault %, SIP %, Firewall %, Gatekeeper %, Patch %, ...
        let trend = sheetRows(try XCTUnwrap(workbook.sheet(named: "Fleet Trend")))
        let row = try XCTUnwrap(trend.values.first { $0[0] == "2026-12-02" })
        XCTAssertEqual(row[2], "65.0%")
        XCTAssertEqual(row[6], "66.7%")
    }

    /// A workspace turns the switch on between the two days: patch counts the whole fleet on both,
    /// so it keeps its previous value and change in the CSV and the sheet, while the shares over
    /// the kept Macs show a dash with the reason beside them.
    func testPatchKeepsItsChangeAcrossAFlipInTheCSVAndTheSheet() throws {
        func summary(_ date: String, scope: RecordedFleetScope?, value: Double) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 10, fileVaultPct: value, compliancePct: nil,
                staleCount: nil, osCurrentPct: 50, crowdstrikePct: nil, patchPct: value,
                source: "jamf-cli", sipPct: 50, firewallPct: 50, gatekeeperPct: 50,
                securityScore: 50, fleetScope: scope)
        }
        let days = [summary("2026-12-01", scope: nil, value: 60),
                    summary("2026-12-02", scope: Self.kept, value: 80)]
        let rollup = try XCTUnwrap(FleetReportEmitter.rollup(
            for: ReportGroup(name: "g", workspaces: ["a"]), summariesByProfile: [days],
            lookbackDays: 1))
        let lines = FleetReportEmitter.csv(for: rollup).split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("Patch %,80.0%,60.0%,+20.0pp"), "\(lines)")
        XCTAssertTrue(lines.contains("FileVault %,80.0%,—,—"), "\(lines)")

        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: [("a", days)], lookbackDays: 1, timestamp: "t"))
        let summarySheet = try XCTUnwrap(
            FleetWorkbookEmitter.workbook(for: model).sheet(named: "Fleet Summary"))
        let rows = sheetRows(summarySheet)
        let patch = try XCTUnwrap(rows.values.first { $0[0] == "Patch %" })
        // A leading "+" gets a tab in front so a spreadsheet never reads the cell as a formula.
        XCTAssertEqual([patch[1], patch[2], patch[3]], ["80.0%", "60.0%", "\t+20.0pp"])
        let fileVault = try XCTUnwrap(rows.values.first { $0[0] == "FileVault %" })
        XCTAssertEqual([fileVault[1], fileVault[2], fileVault[3]], ["80.0%", "—", "—"])
    }
}
