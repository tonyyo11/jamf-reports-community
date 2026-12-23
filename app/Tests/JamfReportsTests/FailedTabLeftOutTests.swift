import XCTest
@testable import JamfReports

/// A sheet that fails leaves its tab out of the saved workbook, unless its writer wrote the tab's
/// own note first (`LeavesNoteTab`). The run is partial and names the sheet either way. These
/// drive the registry and the arrange step; `FailedTabRunTests` drives a real run.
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
        workbook.arrange(by: sheets, leavingOut: result.failures)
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

    /// Every selected sheet failed with no note: no half tab stays, and one tab names them.
    func testWhenEverySheetFailedWithoutANoteOneTabNamesThem() throws {
        let result = run([
            (.fleetOverview, threeRowsThenThrow(Boom())),
            (.securityPosture, threeRowsThenThrow(Boom(), tab: "Security Posture")),
        ])
        XCTAssertEqual(result.tabs, [Workbook.failedSheetsTab])
        let cells = try XCTUnwrap(result.workbook.firstSheet).cells
        XCTAssertEqual(cells.count, 3, "the sentence and the two names")
    }

    /// A run with nothing to write is not one that failed: no tab is made up for it.
    func testNoFailureMakesNoTab() {
        XCTAssertEqual(run([]).tabs, [])
    }
}

/// The drop path through a real run: `ReportEngine.generateReport` with one writer swapped for
/// one that writes three rows and throws.
final class FailedTabRunTests: AuditRunTestCase {

    private struct Boom: Error {}

    private func generate(
        failing: Set<String>, in fixture: Workspace
    ) async throws -> (tabs: [String], failed: [String]) {
        let config = try ConfigLoader.load(
            from: fixture.workspace.appendingPathComponent("config.yaml"))
        var engine = ReportEngine(
            config: config, dataDir: fixture.data,
            workspace: try WorkspaceID(validating: Self.profile))
        engine.editPlan = { plan, workbook in
            plan.map { entry in
                guard failing.contains(entry.name) else { return entry }
                return (name: entry.name, write: {
                    let ws = workbook.addSheet(entry.name)
                    for row in 0..<3 { ws.write("row \(row)", row: row, col: 0, format: .cell) }
                    throw Boom()
                })
            }
        }
        let url = fixture.workspace.appendingPathComponent("Generated Reports/run.xlsx")
        let report = try await engine.generateReport(outputURL: url, locateJamfCLI: { nil })
        return (try SheetsSettingsTests.tabs(of: url), report.failures.map(\.sheet))
    }

    private static func config(only: String) -> String {
        proConfig + "sheets:\n  only: [\(only)]\n"
    }

    func testARealRunLeavesTheHalfWrittenTabOutAndSavesTheRest() async throws {
        let only = "\"Audit Summary\", \"Patch Failures\""
        try await withWorkspace(config: Self.config(only: only)) { fixture in
            try fixture.save("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#)
            let run = try await generate(failing: ["Patch Failures"], in: fixture)
            XCTAssertEqual(run.tabs, ["Audit Summary"])
            XCTAssertEqual(run.failed, ["Patch Failures"])
        }
    }

    /// Data was there, so this is a partial run with a workbook, never "no cached data".
    func testARealRunWhoseEverySheetFailedIsSavedWithOneTabThatNamesThem() async throws {
        let only = "\"Patch Failures\""
        try await withWorkspace(config: Self.config(only: only)) { fixture in
            try fixture.save("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#)
            let run = try await generate(failing: ["Patch Failures"], in: fixture)
            XCTAssertEqual(run.tabs, [Workbook.failedSheetsTab])
            XCTAssertEqual(run.failed, ["Patch Failures"], "failures are what ends a run partial")
        }
    }
}
