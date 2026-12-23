import XCTest
@testable import JamfReports

/// A sheet that fails leaves its tab out of the saved workbook, unless its writer wrote the tab's
/// own note first (`LeavesNoteTab`). The run is partial and names the sheet either way. These
/// drive the same three steps as `ReportEngine`: `writeSelected`, `SheetsConfig.leavingOut`,
/// `Workbook.arrange(by:)`.
final class FailedTabLeftOutTests: XCTestCase {

    private struct Boom: Error {}

    private typealias Writer = (Workbook) throws -> Void

    /// Runs `plan` in the order given, then arranges the workbook as a run does.
    private func run(
        _ plan: [(SheetID, Writer)], sheets: SheetsConfig = SheetsConfig()
    ) -> (tabs: [String], failures: [SheetFailure], workbook: Workbook) {
        let workbook = Workbook()
        let registry = SheetRegistry(plan: plan.map { id, write in
            (name: id.rawValue, write: { try write(workbook) })
        })
        let result = registry.writeSelected(
            template: CustomTemplate(includedSheets: plan.map(\.0)), sheets: sheets,
            onLine: { _ in })
        workbook.arrange(by: sheets.leavingOut(result.failures))
        return (workbook.worksheets.map(\.name), result.failures, workbook)
    }

    private static var rows: Writer {
        { workbook in _ = workbook.addSheet("Security Posture") }
    }

    /// Three rows, then the throw: the tab would read as a short answer.
    private func threeRowsThenThrow(_ error: Error, tab: String = "Fleet Overview") -> Writer {
        { workbook in
            let ws = workbook.addSheet(tab)
            for row in 0..<3 { ws.write("row \(row)", row: row, col: 0, format: .cell) }
            throw error
        }
    }

    func testASheetThatWritesRowsAndThenThrowsIsLeftOutOfTheWorkbook() {
        let result = run([
            (.fleetOverview, threeRowsThenThrow(Boom())), (.securityPosture, Self.rows),
        ])
        XCTAssertEqual(result.tabs, ["Security Posture"])
        XCTAssertEqual(result.failures.map(\.sheet), ["Fleet Overview"], "still named")
        XCTAssertFalse(result.failures[0].keepsTab)
    }

    /// The writers that say why in the tab itself keep it: the audit tab with its "not read" note
    /// and the failure-scan tabs.
    func testASheetThatWroteItsOwnNoteBeforeThrowingKeepsItsTab() {
        let errors: [Error] = [
            UnreadableScanError(names: ["audit"]), SnapshotHoldsNullError(names: ["audit"]),
        ]
        for error in errors {
            let result = run([
                (.fleetOverview, threeRowsThenThrow(error)), (.securityPosture, Self.rows),
            ])
            XCTAssertEqual(result.tabs, ["Fleet Overview", "Security Posture"], "\(error)")
            XCTAssertEqual(result.failures.map(\.sheet), ["Fleet Overview"], "\(error)")
            XCTAssertTrue(result.failures[0].keepsTab, "\(error)")
        }
    }

    func testASheetThatFailedBeforeItWroteAnythingStillHasNoTab() {
        let result = run([
            (.fleetOverview, { _ in throw Boom() }), (.securityPosture, Self.rows),
        ])
        XCTAssertEqual(result.tabs, ["Security Posture"])
        XCTAssertEqual(result.failures.map(\.sheet), ["Fleet Overview"])
    }

    /// A run with no failed sheet is arranged exactly as before; one with a failure changes
    /// nothing else in `only`, `skip` or `order`.
    func testTheConfiguredListsAreUntouchedAroundTheFailedSheet() {
        let configured = SheetsConfig(
            only: ["Security Posture", "Fleet Overview", "Mobile Fleet Summary"],
            skip: ["Cover"], order: ["Security Posture"])
        let clean = configured.leavingOut([])
        XCTAssertEqual(clean.only, configured.only)
        XCTAssertEqual(clean.skip, configured.skip)
        XCTAssertEqual(clean.order, configured.order)

        let result = run([
            (.fleetOverview, threeRowsThenThrow(Boom())), (.securityPosture, Self.rows),
            (.mobileFleetSummary, { workbook in _ = workbook.addSheet("Mobile Fleet Summary") }),
        ], sheets: configured)
        XCTAssertEqual(result.tabs, ["Security Posture", "Mobile Fleet Summary"])
        let arranged = configured.leavingOut(result.failures)
        XCTAssertEqual(arranged.only, configured.only)
        XCTAssertEqual(arranged.order, configured.order)
        XCTAssertEqual(arranged.skip, ["Cover", "Fleet Overview"])
    }

    /// Every selected sheet failed with no note: no tab stays, so the run is the one with nothing
    /// to write rather than a workbook of half-written tabs.
    func testWhenEverySheetFailedWithoutANoteNoTabIsKept() {
        let result = run([
            (.fleetOverview, threeRowsThenThrow(Boom())),
            (.securityPosture, threeRowsThenThrow(Boom(), tab: "Security Posture")),
        ])
        XCTAssertTrue(result.tabs.isEmpty, "\(result.tabs)")
        XCTAssertFalse(
            result.failures.contains { SheetRegistry.keepsTab(of: $0, in: result.workbook) })
    }

    /// With a note it is kept, and the tab being there is what counts as written.
    func testAFailedSheetWithItsNoteCountsAsAKeptTab() {
        let result = run([(.fleetOverview, threeRowsThenThrow(UnreadableScanError(names: ["x"])))])
        XCTAssertEqual(result.tabs, ["Fleet Overview"])
        XCTAssertTrue(
            result.failures.contains { SheetRegistry.keepsTab(of: $0, in: result.workbook) })
        let none = run([(.fleetOverview, { _ in throw UnreadableScanError(names: ["x"]) })])
        XCTAssertFalse(
            none.failures.contains { SheetRegistry.keepsTab(of: $0, in: none.workbook) },
            "a tab that was never written is not kept")
    }
}
