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
    ) throws -> (tabs: [String], failures: [SheetFailure], workbook: Workbook) {
        let workbook = Workbook()
        let registry = SheetRegistry(plan: plan.map { id, write in
            (name: id.rawValue, write: { try write(workbook) })
        })
        let result = registry.writeSelected(
            template: CustomTemplate(includedSheets: plan.map(\.0)), sheets: sheets,
            onLine: { _ in })
        try workbook.arrange(by: sheets, leavingOut: result.failures)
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

    func testASheetThatWritesRowsAndThenThrowsIsLeftOutOfTheWorkbook() throws {
        let result = try run([
            (.fleetOverview, threeRowsThenThrow(Boom())), (.securityPosture, Self.rows),
        ])
        XCTAssertEqual(result.tabs, ["Security Posture"])
        XCTAssertEqual(result.failures.map(\.sheet), ["Fleet Overview"], "still named")
        XCTAssertFalse(result.failures[0].keepsTab)
    }

    /// The writers that say why in the tab itself keep it: the audit tab with its "not read" note
    /// and the failure-scan tabs.
    func testASheetThatWroteItsOwnNoteBeforeThrowingKeepsItsTab() throws {
        let errors: [Error] = [
            UnreadableScanError(names: ["audit"]), SnapshotHoldsNullError(names: ["audit"]),
        ]
        for error in errors {
            let result = try run([
                (.fleetOverview, threeRowsThenThrow(error)), (.securityPosture, Self.rows),
            ])
            XCTAssertEqual(result.tabs, ["Fleet Overview", "Security Posture"], "\(error)")
            XCTAssertEqual(result.failures.map(\.sheet), ["Fleet Overview"], "\(error)")
            XCTAssertTrue(result.failures[0].keepsTab, "\(error)")
        }
    }

    /// A writer can throw its "not read" error before it adds a tab: the Cover then names the
    /// sheet, since no tab says it. One that did write its note is not named.
    func testTheCoverNamesASheetWhoseNoteTabWasNeverWritten() {
        func note(tabWritten: Bool) -> [String] {
            let workbook = Workbook()
            let cover = workbook.addSheet("Cover")
            if tabWritten { _ = workbook.addSheet("Compliance Devices") }
            workbook.noteLeftOut([SheetRegistry.failure(
                sheet: "Compliance Devices",
                error: SnapshotHoldsNullError(names: ["compliance-devices"]))])
            return cover.cells.map { "\($0.value)" }.filter { $0.contains("Not in this workbook") }
        }
        XCTAssertEqual(note(tabWritten: false).count, 1)
        XCTAssertTrue(note(tabWritten: false).first?.contains("Compliance Devices") == true)
        XCTAssertEqual(note(tabWritten: true), [])
    }

    func testASheetThatFailedBeforeItWroteAnythingStillHasNoTab() throws {
        let result = try run([
            (.fleetOverview, { _ in throw Boom() }), (.securityPosture, Self.rows),
        ])
        XCTAssertEqual(result.tabs, ["Security Posture"])
        XCTAssertEqual(result.failures.map(\.sheet), ["Fleet Overview"])
    }

    /// A run with no failed sheet is arranged exactly as before; one with a failure changes
    /// nothing else in `only`, `skip` or `order`.
    func testTheConfiguredListsAreUntouchedAroundTheFailedSheet() throws {
        let configured = SheetsConfig(
            only: ["Security Posture", "Fleet Overview", "Mobile Fleet Summary"],
            skip: ["Cover"], order: ["Security Posture"])
        let clean = configured.leavingOut([])
        XCTAssertEqual(clean.only, configured.only)
        XCTAssertEqual(clean.skip, configured.skip)
        XCTAssertEqual(clean.order, configured.order)

        let result = try run([
            (.fleetOverview, threeRowsThenThrow(Boom())), (.securityPosture, Self.rows),
            (.mobileFleetSummary, { workbook in _ = workbook.addSheet("Mobile Fleet Summary") }),
        ], sheets: configured)
        XCTAssertEqual(result.tabs, ["Security Posture", "Mobile Fleet Summary"])
        let arranged = configured.leavingOut(result.failures)
        XCTAssertEqual(arranged.only, configured.only)
        XCTAssertEqual(arranged.order, configured.order)
        XCTAssertEqual(arranged.skip, ["Cover", "Fleet Overview"])
    }

    /// Every selected sheet failed with no note: the run ends with the sheets by name, in the
    /// order the workbook would have had them, and a failure that is no sheet is not among them.
    func testWhenEverySheetFailedWithoutANoteTheErrorNamesThemInWorkbookOrder() {
        let order = SheetsConfig(only: nil, skip: nil, order: ["Security Posture"])
        XCTAssertThrowsError(try run([
            (.fleetOverview, threeRowsThenThrow(Boom())),
            (.securityPosture, threeRowsThenThrow(Boom(), tab: "Security Posture")),
        ], sheets: order)) {
            XCTAssertEqual(
                $0.englishDescription,
                "No sheet of this report could be written: Security Posture, Fleet Overview. "
                    + "The run log says why.")
        }
        var file = SheetFailure(sheet: "Computers snapshot", error: "x")
        file.plain = "x"
        XCTAssertNoThrow(try Workbook().arrange(by: SheetsConfig(), leavingOut: [file]))
    }

    /// The Cover's row names sheets only: neither a sheet that kept its note nor a damaged file
    /// the run itself reports.
    func testTheCoverRowNamesOnlySheetsLeftOut() throws {
        let workbook = Workbook()
        let cover = workbook.addSheet("Cover")
        cover.write("last", row: 4, col: 0, format: .cell)
        _ = workbook.addSheet("Audit Summary")
        var file = SheetFailure(sheet: "Computers snapshot", error: "x")
        file.plain = "x"
        var kept = SheetFailure(sheet: "Audit Summary", error: "x")
        kept.keepsTab = true
        workbook.noteLeftOut([file, kept])
        XCTAssertEqual(cover.cells.count, 1, "nothing was left out")
        workbook.noteLeftOut([file, kept, SheetFailure(sheet: "Patch Failures", error: "x")])
        let row = try XCTUnwrap(cover.cells.first { $0.row == 6 })
        guard case .string(let text) = row.value else { return XCTFail("\(row)") }
        XCTAssertTrue(text.hasPrefix("Not in this workbook: Patch Failures (could"), text)
    }

    /// A run with nothing to write is not one that failed.
    func testNoFailureIsNoError() throws {
        XCTAssertEqual(try run([]).tabs, [])
    }
}

/// The drop path through a real run: `ReportEngine.generateReport` with one writer swapped for
/// one that writes three rows and throws.
final class FailedTabRunTests: AuditRunTestCase {

    private struct Boom: Error {}

    private func generate(
        failing: Set<String>, in fixture: Workspace
    ) async throws -> (tabs: [String], failed: [String], url: URL) {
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
        return (try SheetsSettingsTests.tabs(of: url), report.failures.map(\.sheet), url)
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

    /// "Computers snapshot" is what the run calls a computers file it could not read. A custom EA
    /// can have that name, and its tab, written from another file, stays.
    func testACustomEATabNamedLikeADamagedFileIsKept() async throws {
        let config = Self.proConfig
            + "custom_eas:\n  - {name: Computers snapshot, column: Site, type: text}\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save(
                "ea-results", #"[{"ea_name": "Site", "value": "HQ", "device": "Mac-1"}]"#)
            try fixture.save("computers", "{}")
            let run = try await generate(failing: [], in: fixture)
            XCTAssertTrue(run.failed.contains("Computers snapshot"), "\(run.failed)")
            XCTAssertTrue(run.tabs.contains("Computers snapshot"), "\(run.tabs)")
        }
    }

    /// A writer that meets a `null` file before it adds its tab leaves none, so the Cover names
    /// it; the audit's writes its tab with the note first, so that one is there and not named.
    func testTheCoverNamesASheetThatMetANullFileBeforeItsTab() async throws {
        let only = "\"Cover\", \"Audit Summary\", \"Device Security State\""
        try await withWorkspace(config: Self.config(only: only)) { fixture in
            try fixture.save("audit", "null")
            try fixture.save("computers", "null")
            let run = try await generate(failing: [], in: fixture)
            XCTAssertEqual(Set(run.tabs), ["Cover", "Audit Summary"])
            let notes = try Self.strings(of: run.url, tab: "Cover")
                .filter { $0.hasPrefix("Not in this workbook") }
            XCTAssertEqual(notes.count, 1)
            XCTAssertTrue(notes[0].contains(": Device Security State ("), notes[0])
        }
    }

    /// With the Cover left out by the settings the workbook has no word of a sheet that failed: the
    /// exit code and the log do. A known limit, kept here as it is.
    @MainActor
    func testWithNoCoverOnlyTheRunSaysThatASheetFailed() async throws {
        let config = Self.config(only: "\"Audit Summary\", \"Inventory Summary\"")
        try await withWorkspace(config: config) { fixture in
            try fixture.save("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#)
            try fixture.save("inventory-summary", "not json")
            let lines = Lines()
            let exit = try await CLIBridge().generate(profile: Self.profile, onLine: lines.add)
            XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(lines.all)")
            XCTAssertTrue(
                lines.all.contains { $0.contains("failed sheet: Inventory Summary") },
                "\(lines.all)")
            let name = try XCTUnwrap(fixture.workbooks.first)
            let url = fixture.workspace.appendingPathComponent("Generated Reports/\(name)")
            XCTAssertEqual(try SheetsSettingsTests.tabs(of: url), ["Audit Summary"])
            XCTAssertFalse(try Self.strings(of: url, tab: "Audit Summary").contains {
                $0.contains("Inventory Summary")
            })
        }
    }

    /// The Cover of a partial run names every sheet left out, in workbook order, under the list
    /// of tabs; a sheet that kept its own note is there, so it is not named. A complete run's
    /// Cover has no such row.
    func testTheCoverNamesTheSheetsAPartialRunLeftOut() async throws {
        let only = "\"Cover\", \"Audit Summary\", \"Patch Failures\", \"Update Failures\", "
            + "\"Inventory Summary\""
        try await withWorkspace(config: Self.config(only: only)) { fixture in
            try fixture.save("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#)
            func notes(failing: Set<String>) async throws -> [String] {
                let run = try await generate(failing: failing, in: fixture)
                XCTAssertTrue(run.tabs.contains("Cover"))
                if !failing.isEmpty {
                    XCTAssertEqual(
                        Set(run.failed), failing.union(["Update Failures"]), "the kept one too")
                    let last = try Self.rows(of: run.url, tab: "Cover").suffix(2)
                    XCTAssertTrue(try XCTUnwrap(last.first).isEmpty, "a blank row above it")
                    XCTAssertTrue(
                        try XCTUnwrap(last.last?.first).hasPrefix("Not in this workbook"),
                        "the last row")
                }
                let cells = try Self.strings(of: run.url, tab: "Cover")
                return cells.filter { $0.hasPrefix("Not in this workbook") }
            }
            let complete = try await notes(failing: [])
            XCTAssertEqual(complete, [])
            // An unreadable scan keeps its tab with its own note.
            try fixture.save("update-device-failures", "null")
            let partial = try await notes(failing: ["Inventory Summary", "Patch Failures"])
            XCTAssertEqual(partial, [
                "Not in this workbook: \(Self.planOrder(["Inventory Summary", "Patch Failures"])) "
                    + "(could not be built in this run; the run log says why)",
            ])
        }
    }

    /// The text cells of each row, an empty list for a row with none.
    private static func rows(of url: URL, tab: String) throws -> [[String]] {
        try XCTUnwrap(XLSXReader.tabs(of: url).first { $0.name == tab }).rows.map { row in
            row.compactMap {
                if case .text(let value) = $0 { return value }
                return nil
            }
        }
    }

    private static func strings(of url: URL, tab: String) throws -> [String] {
        try rows(of: url, tab: tab).flatMap { $0 }
    }

    /// `names` as the full template orders them.
    private static func planOrder(_ names: Set<String>) -> String {
        FullInstanceTemplate().includedSheets.map(\.rawValue).filter(names.contains)
            .joined(separator: ", ")
    }

    /// The Jamf School workbook has no Cover: its first tab, School Overview, carries the row.
    @MainActor
    func testTheSchoolOverviewNamesTheSheetsAPartialRunLeftOut() async throws {
        let config = Self.config(only: "\"School Overview\", \"User Groups\"")
            + "school_cli:\n  enabled: true\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save(
                "school-overview", #"[{"section":"Devices","resource":"iPad","value":"3"}]"#)
            for (groups, wanted) in [("[]", 0), ("{}", 1)] {
                try fixture.save(SchoolFleetService.userGroupsKind, groups)
                let url = fixture.workspace.appendingPathComponent("school.xlsx")
                _ = try await ReportEngine.schoolGenerateReport(
                    config: try ConfigLoader.load(
                        from: fixture.workspace.appendingPathComponent("config.yaml")),
                    dataDir: fixture.data, outputURL: url)
                let cells = try Self.strings(of: url, tab: "School Overview")
                XCTAssertEqual(
                    cells.filter { $0.hasPrefix("Not in this workbook: User Groups (") }.count,
                    wanted, "\(groups): \(cells)")
            }
        }
    }

    /// The half-written tab is all there is: no file, and an error that names the sheet.
    func testARealRunWhoseEverySheetFailedSavesNothingAndNamesThem() async throws {
        try await withWorkspace(config: Self.config(only: "\"Patch Failures\"")) { fixture in
            try fixture.save("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#)
            do {
                _ = try await generate(failing: ["Patch Failures"], in: fixture)
                XCTFail("a run with no sheet to save ends with an error")
            } catch ReportEngineError.noSheetWritten(let sheets) {
                XCTAssertEqual(sheets, ["Patch Failures"])
            }
            XCTAssertEqual(fixture.workbooks, [])
        }
    }

    // MARK: - What the run says and leaves behind

    private static let sentence =
        "No sheet of this report could be written: Inventory Summary. The run log says why."

    /// Every file under the report folder with its bytes.
    private func reports(_ fixture: Workspace) throws -> [String: Data] {
        let folder = fixture.workspace.appendingPathComponent("Generated Reports")
        let names = FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String]
        return Dictionary(uniqueKeysWithValues: (names ?? []).compactMap { name in
            let url = folder.appendingPathComponent(name)
            guard FileManager.isRegularFile(url) else { return nil }
            return (name, (try? Data(contentsOf: url)) ?? Data())
        })
    }

    /// A clean run with a companion HTML and a `Latest` copy, then one whose only sheet fails:
    /// the second writes nothing (no workbook, HTML, manifest or copy), so the report folder is
    /// byte for byte what the first left.
    @MainActor
    func testARunWithNoSheetLeavesTheReportsOfTheLastRunAsTheyWere() async throws {
        let base = "output:\n  latest_copy: true\nhtml:\n  with_workbook: true\n"
        func config(only: String) -> String { base + "sheets:\n  only: [\"\(only)\"]\n" }
        try await withWorkspace(config: config(only: "Audit Summary")) { fixture in
            try fixture.save("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#)
            let first = Lines()
            let clean = try await CLIBridge().generate(profile: Self.profile, onLine: first.add)
            XCTAssertEqual(clean, 0, "\(first.all)")
            let before = try reports(fixture)
            for kind in ["xlsx", "html"] {
                XCTAssertEqual(
                    before.keys.filter { $0.hasSuffix(".\(kind)") }.count, 2,
                    "the report and its Latest copy: \(before.keys.sorted())")
            }

            try config(only: "Inventory Summary").write(
                to: fixture.workspace.appendingPathComponent("config.yaml"),
                atomically: true, encoding: .utf8)
            try fixture.save("inventory-summary", "not json")
            let lines = Lines()
            let exit = try await CLIBridge().generate(profile: Self.profile, onLine: lines.add)
            XCTAssertEqual(exit, 1, "\(lines.all)")
            XCTAssertTrue(
                lines.all.contains("[error] generate failed: \(Self.sentence)"), "\(lines.all)")
            XCTAssertEqual(try reports(fixture), before)
        }
    }

    /// The Generate sheet's run carries the sentence, and shows it in place of the exit code.
    @MainActor
    func testTheGenerateSheetShowsWhichSheetsFailed() async throws {
        let config = Self.config(only: "\"Inventory Summary\"")
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", "not json")
            let result = await CLIBridge().generateAll(
                types: [.xlsx, .csvFolder], outputDir: nil, profile: Self.profile,
                onLine: Lines().add)
            XCTAssertEqual(result.workbookFailure, Self.sentence)
            XCTAssertEqual(result.exitCode, 1)
            let shown = GenerateSheetState.summarize(result)
            XCTAssertEqual(shown.message, Self.sentence)
            XCTAssertEqual(shown.count, 0)
            XCTAssertFalse(shown.isPartialNote)
        }
    }

    /// The Generate sheet's path, with a sheet that failed and an HTML that lacks a source: the
    /// run is marked partial for the workbook's own sheets, and both causes are said.
    @MainActor
    func testTheGenerateRunMarksAWorkbookShortOfASheetPartial() async throws {
        let config = Self.config(only: "\"Inventory Summary\", \"Check-in Health\"")
            + "html:\n  with_workbook: true\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", "not json")
            try fixture.save(
                "device-compliance",
                #"[{"id": "1", "name": "Mac-1", "serial": "S1", "managed": true}]"#)
            try fixture.save("audit", "null")
            try fixture.save("packages", "[]")
            let bridge = CLIBridge()
            let lines = Lines()
            let result = await bridge.generateAll(
                types: [.xlsx, .csvFolder], outputDir: nil, profile: Self.profile,
                onLine: lines.add)
            XCTAssertTrue(result.workbookLacksSheets, "\(lines.all)")
            XCTAssertEqual(Set(result.partial), [.xlsx, .csvFolder], "\(lines.all)")
            XCTAssertEqual(result.exitCode, CLIBridge.exitCodePartialFailure)
            let audit = UnreadSource.auditSnapshot.sentence
            XCTAssertEqual(
                GenerateSheetState.summarize(result).message,
                "Generated CSV folder and XLSX. \(CLIBridge.reportPartialNote) \(audit)")
            XCTAssertEqual(
                bridge.workbookPartialMessage(sheets: "Report without some sheets"),
                "Report without some sheets. \(audit)")
        }
    }

    private static let folderMissing =
        "The workbook was written, but its CSV folder was not. This run's log says why."

    /// A CSV folder ticked as a format and not written failed, whatever the workbook did. The
    /// run cannot replace a folder of its name that holds a person's own file.
    @MainActor
    func testACSVFolderThatWasNotWrittenIsNotSaidToBeGenerated() async throws {
        let config = Self.config(only: "\"Inventory Summary\", \"Check-in Health\"")
            + "output:\n  timestamp_outputs: false\n  csv_folder: true\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", #"[{"model": "Mac", "count": 1}]"#)
            try fixture.save(
                "device-compliance",
                #"[{"id": "1", "name": "Mac-1", "serial": "S1", "managed": true}]"#)
            let bridge = CLIBridge()
            func run(
                _ types: Set<GenerateOutputType>, _ lines: Lines = Lines()
            ) async -> GenerateAllResult {
                await bridge.generateAll(
                    types: types, outputDir: nil, profile: Self.profile, onLine: lines.add)
            }
            func message(_ result: GenerateAllResult) -> String? {
                GenerateSheetState.summarize(result).message
            }
            let first = await run([.xlsx, .csvFolder])
            XCTAssertEqual(first.exitCode, 0)
            XCTAssertEqual(Set(first.succeeded), [.xlsx, .csvFolder])
            let reports = fixture.workspace.appendingPathComponent("Generated Reports")
            let folder = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
                at: reports, includingPropertiesForKeys: nil)
                .first { ReportEngine.isCSVFolderName($0.lastPathComponent) })
            try Data("mine".utf8).write(to: folder.appendingPathComponent("notes.txt"))

            let second = await run([.xlsx, .csvFolder])
            XCTAssertEqual(second.succeeded, [.xlsx])
            XCTAssertEqual(second.failed.map(\.type), [.csvFolder])
            XCTAssertEqual(second.exitCode, 1)
            XCTAssertEqual(message(second), "Generated XLSX. \(Self.folderMissing)")

            // Asked for alone: the workbook written for it is still a file to show, and is there.
            let workbook = try XCTUnwrap(fixture.workbooks.first)
            XCTAssertEqual(fixture.workbooks.count, 1)
            try FileManager.default.removeItem(at: reports.appendingPathComponent(workbook))
            let alone = await run([.csvFolder])
            XCTAssertEqual(fixture.workbooks, [workbook], "the sentence says it was written")
            XCTAssertEqual(alone.succeeded, [])
            XCTAssertEqual(alone.exitCode, 1)
            XCTAssertEqual(message(alone), Self.folderMissing)
            XCTAssertEqual(GenerateSheetState.summarize(alone).count, 1)

            // By the setting alone: one warning in the log and a clean run.
            let lines = Lines()
            let unasked = await run([.xlsx], lines)
            XCTAssertEqual(unasked.exitCode, 0)
            XCTAssertEqual(unasked.succeeded, [.xlsx])
            let marker = ReportEngine.csvFolderFailureMarker
            XCTAssertEqual(lines.all.filter { $0.contains(marker) }.count, 1, "\(lines.all)")

            // With a sheet that failed as well, the folder is in one list only.
            try fixture.save("inventory-summary", "not json")
            let short = await run([.xlsx, .csvFolder])
            XCTAssertEqual(short.partial, [.xlsx])
            XCTAssertEqual(short.failed.map(\.type), [.csvFolder])
            XCTAssertEqual(
                message(short),
                "Generated XLSX. \(Self.folderMissing) \(CLIBridge.reportPartialNote)")

            // The folder asked for alone: no written format is left to carry the sheets' note.
            let shortAlone = await run([.csvFolder])
            XCTAssertEqual(shortAlone.partial, [])
            XCTAssertEqual(
                message(shortAlone), "\(Self.folderMissing) \(CLIBridge.reportPartialNote)")
        }
    }

    /// `generate --csv-folder` asked for the folder, so a run that did not write it is partial
    /// (exit 7) with the workbook in place, in its record and on its card, and no sheet is said to
    /// have failed. The same command following `output.csv_folder` stays a clean run.
    func testTheCSVFolderFlagEndsPartialWhenTheFolderIsNotWritten() async throws {
        try await checkCSVFolderFlag(
            config: Self.config(only: "\"Inventory Summary\""), report: "jamf_report_",
            kind: "inventory-summary", rows: #"[{"model": "Mac", "count": 1}]"#)
    }

    /// The Jamf School workbook is written by its own call, which is told of the flag as well.
    func testTheCSVFolderFlagEndsPartialOnASchoolWorkspaceToo() async throws {
        try await checkCSVFolderFlag(
            config: Self.config(only: "\"User Groups\"")
                + "profiles:\n  jamf_school: \(Self.profile)\n",
            report: "jamf_school_report_",
            kind: SchoolFleetService.userGroupsKind, rows: #"[{"id": 1, "name": "Year 7"}]"#)
    }

    /// A scheduled run follows the setting, so its outcome stands; its card still says that the
    /// folder beside the new workbook is not this run's.
    @MainActor
    func testAScheduledRunsCardSaysTheCSVFolderWasNotWritten() async throws {
        _ = useTemporaryTickLock()
        WebhookCapture.start()
        addTeardownBlock { WebhookCapture.stop() }
        let config = Self.config(only: "\"Inventory Summary\"")
            + "output:\n  timestamp_outputs: false\n  csv_folder: true\n"
            + "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", #"[{"model": "Mac", "count": 1}]"#)
            let schedule = Schedule(
                name: "nightly", profile: Self.profile, schedule: "manual", cadence: "custom",
                mode: .jamfCLIOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true, launchAgentLabel: nil)
            let clean = await runSchedule(schedule, verbose: false)
            XCTAssertEqual(clean.outcome, .ok)
            let first = try XCTUnwrap(WebhookCapture.posted.last, "\(WebhookCapture.posted)")
            XCTAssertFalse(first.contains("CSV folder"), first)

            let book = fixture.workspace.appendingPathComponent("Generated Reports")
                .appendingPathComponent(try XCTUnwrap(fixture.workbooks.first))
            try Data("mine".utf8).write(to: ReportEngine.csvFolderURL(besideWorkbook: book)
                .appendingPathComponent("notes.txt"))
            let short = await runSchedule(schedule, verbose: false)
            XCTAssertEqual(short.outcome, .ok)
            XCTAssertEqual(WebhookCapture.posted.count, 2, "\(WebhookCapture.posted)")
            let card = try XCTUnwrap(WebhookCapture.posted.last)
            XCTAssertTrue(card.contains("CSV folder") && card.contains("Not written"), card)
            XCTAssertTrue(card.contains("Success"), card)
        }
    }

    private func checkCSVFolderFlag(
        config base: String, report prefix: String, kind: String, rows: String
    ) async throws {
        WebhookCapture.start()
        addTeardownBlock { WebhookCapture.stop() }
        let config = base
            + "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save(kind, rows)
            func run(_ flags: [String], setting: String = "") async throws -> RunOutcome {
                try await Generate.parse(["--profile", Self.profile] + flags).write(
                    config: try ConfigLoader.loadFromString(config + setting),
                    dataDir: fixture.data, template: FullInstanceTemplate())
            }
            let written = try await run(["--csv-folder"])
            XCTAssertEqual(written, .ok, "the folder was written")

            let workbook = try XCTUnwrap(fixture.workbooks.first)
            XCTAssertTrue(workbook.hasPrefix(prefix), workbook)
            let reports = fixture.workspace.appendingPathComponent("Generated Reports")
            let book = reports.appendingPathComponent(workbook)
            try Data("mine".utf8).write(to: ReportEngine.csvFolderURL(besideWorkbook: book)
                .appendingPathComponent("notes.txt"))
            try FileManager.default.removeItem(at: book)
            let missing = try await run(["--csv-folder"])
            XCTAssertEqual(missing, .partial)
            XCTAssertEqual(missing.exitCode(passthrough: 0), 7)
            XCTAssertEqual(fixture.workbooks, [workbook], "the workbook is still written")

            let label = CLIRunSignals.cliLabel(
                workspace: try XCTUnwrap(WorkspaceID(Self.profile)), kind: .generate)
            let record = fixture.workspace.appendingPathComponent("automation")
                .appendingPathComponent("\(label)_status.json")
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
            XCTAssertEqual(json["outcome"] as? String, "partial")
            XCTAssertEqual(json["sheet_failures"] as? Int, 0)
            let logs = record.deletingLastPathComponent().appendingPathComponent("logs")
            /// How many times the logs in the folder say `text`.
            func logged(_ text: String) throws -> Int {
                try FileManager.default.contentsOfDirectory(
                    at: logs, includingPropertiesForKeys: nil)
                    .map { try String(contentsOf: $0, encoding: .utf8) }
                    .reduce(0) { $0 + $1.components(separatedBy: text).count - 1 }
            }
            XCTAssertEqual(try logged("[partial] CSV folder not written"), 1)
            XCTAssertEqual(try logged(ReportEngine.csvFolderFailureMarker), 1)
            let card = try XCTUnwrap(WebhookCapture.posted.last, "\(WebhookCapture.posted)")
            XCTAssertTrue(card.contains("Partial"), card)
            XCTAssertFalse(card.contains("Sheets failed"), card)
            XCTAssertTrue(card.contains("CSV folder") && card.contains("Not written"), card)

            // Logs are named by the second, so a quick run can write over the one before.
            for log in try FileManager.default.contentsOfDirectory(
                at: logs, includingPropertiesForKeys: nil) {
                try FileManager.default.removeItem(at: log)
            }
            let bySetting = try await run(
                [], setting: "output:\n  timestamp_outputs: false\n  csv_folder: true\n")
            XCTAssertEqual(bySetting, .ok, "by the setting alone")
            XCTAssertEqual(
                try logged(ReportEngine.csvFolderFailureMarker), 1, "the setting was followed")
            XCTAssertEqual(try logged("[partial]"), 0)
        }
    }

    /// The Jamf School workbook writes its own folder, which is generated as well.
    @MainActor
    func testASchoolRunSaysItsCSVFolderWasWritten() async throws {
        let config = Self.config(only: "\"User Groups\"") + "school_cli:\n  enabled: true\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save(SchoolFleetService.userGroupsKind, #"[{"id": 1, "name": "Year 7"}]"#)
            let lines = Lines()
            let result = await CLIBridge().generateAll(
                types: [.xlsx, .csvFolder], outputDir: nil, profile: Self.profile,
                schoolMode: true, onLine: lines.add)
            XCTAssertEqual(Set(result.succeeded), [.xlsx, .csvFolder], "\(lines.all)")
            XCTAssertEqual(result.exitCode, 0, "\(lines.all)")
        }
    }

    /// The sheet keeps one bridge: a run with no workbook step has no workbook failure to show.
    @MainActor
    func testAnHTMLOnlyRunDoesNotShowTheWorkbookFailureOfTheRunBefore() async throws {
        let config = Self.config(only: "\"Inventory Summary\"")
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", "not json")
            let bridge = CLIBridge()
            let first = await bridge.generateAll(
                types: [.xlsx], outputDir: nil, profile: Self.profile, onLine: Lines().add)
            XCTAssertEqual(first.workbookFailure, Self.sentence)
            let second = await bridge.generateAll(
                types: [.html], outputDir: nil, profile: Self.profile, onLine: Lines().add)
            XCTAssertNil(second.workbookFailure)
        }
    }

    /// The Overview's Generate Report and the Trends archive say the sentence for this failure,
    /// the collect's own reason when that stopped the run, and the exit code for any other.
    @MainActor
    func testTheOverviewAndTheArchiveSayWhichSheetsFailed() async throws {
        let config = Self.config(only: "\"Inventory Summary\"")
        try await withWorkspace(config: config) { fixture in
            let bridge = CLIBridge()
            XCTAssertEqual(
                bridge.workbookFailedMessage(collectExit: nil, else: "exit 1"), "exit 1")
            try fixture.save("inventory-summary", "not json")
            _ = try await bridge.generate(profile: Self.profile, onLine: Lines().add)
            XCTAssertEqual(
                bridge.workbookFailedMessage(collectExit: nil, else: "exit 1"),
                "No sheet of this report could be written: Inventory Summary.",
                "no word of a run log: a run started from a screen keeps none")
            XCTAssertEqual(
                bridge.workbookFailedMessage(collectExit: 3, else: "exit 1"),
                CLIBridge.collectStoppedMessage(3, else: "exit 1"))
            try fixture.save("inventory-summary", "[]")
            _ = try await bridge.generate(profile: Self.profile, onLine: Lines().add)
            XCTAssertNil(bridge.workbookFailure, "a later run clears it")
        }
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        for file in ["OverviewView+Header.swift", "TrendsView+Archive.swift"] {
            let text = try String(
                contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            XCTAssertNotNil(
                text.range(
                    of: #"message: bridge\.workbookFailedMessage\(\s*collectExit: collectExit,"#,
                    options: .regularExpression), file)
        }
    }

    /// Every notice says that the snapshot check stopped the report, and which log has the message.
    @MainActor
    func testEveryNoticeSaysTheSnapshotCheckStoppedTheReport() async throws {
        _ = useTemporaryTickLock()
        let why = "failed: the snapshot check stopped it. The log of a run in the Generate Reports sheet, or of a scheduled run, says what failed and what to do."
        for product in [OnboardingFlow.ProductPath.pro, .school] {
            let school = product == .school
            let kind = school ? SchoolFleetService.userGroupsKind : "inventory-summary"
            let config = "jamf_cli:\n  require_manifest: true\n"
                + (school ? "school_cli:\n  enabled: true\n" : "")
            try await withWorkspace(config: config) { fixture in
                try fixture.save(kind, "[]")
                try Data("not json".utf8).write(
                    to: fixture.data.appendingPathComponent("\(kind)/manifest.json"))
                let bridge = CLIBridge()

                let sheet = await bridge.generateAll(
                    types: school ? [.xlsx] : [.xlsx, .html, .pdf], outputDir: nil,
                    profile: Self.profile, schoolMode: school, onLine: Lines().add)
                XCTAssertEqual(
                    GenerateSheetState.summarize(sheet).message,
                    (school ? "XLSX" : "XLSX, HTML, and PDF") + " generation " + why)

                if !school {
                    let pdf = try await bridge.generatePDF(
                        profile: Self.profile,
                        outFile: fixture.root.appendingPathComponent("report.pdf").path,
                        copiesLatest: false, onLine: Lines().add)
                    XCTAssertEqual(
                        CLIBridge.explainExit(pdf, operation: "PDF report generation"),
                        "PDF report generation " + why, "the Reports screen's notice")
                }

                let flow = OnboardingFlow()
                flow.productPath = product
                flow.profileName = Self.profile
                await flow.runFirstReport(
                    workspaceStore: WorkspaceStore(demoMode: true), collect: { _, _, _ in 0 })
                XCTAssertEqual(
                    flow.lastError,
                    "The snapshot check stopped the report. The log above says what failed and what to do.")
                XCTAssertEqual(flow.firstReportExitCode, 1)

                let label = "com.github.tonyyo11.jamf-reports-community.nightly.jamf-cli-only"
                _ = await runSchedule(
                    Schedule(
                        name: "nightly", profile: Self.profile, schedule: "manual",
                        cadence: "custom", mode: .jamfCLIOnly, next: "—", last: "—",
                        lastStatus: .ok, artifacts: [], enabled: true, launchAgentLabel: label),
                    verbose: false)
                let status = try JSONSerialization.jsonObject(with: Data(contentsOf:
                    fixture.workspace.appendingPathComponent("automation/\(label)_status.json")))
                let word = (status as? [String: Any])?["failure_cause"] as? String
                XCTAssertEqual(
                    word.flatMap(RunFailureCause.init(rawValue:))?.text(operation: "Last run"),
                    "Last run " + why, "the failing schedule's row")
            }
        }
    }

    /// The Overview and the Trends archive keep their own line for any other exit.
    func testTheOverviewAndTheArchiveSayTheSnapshotCheckStoppedTheReport() throws {
        XCTAssertEqual(
            CLIBridge.reportFailedMessage(1, operation: "Generate", else: "exit 1"), "exit 1")
        XCTAssertEqual(
            CLIBridge.reportFailedMessage(
                CLIBridge.exitCodeSnapshotCheck, operation: "Generate", else: "exit -3"),
            CLIBridge.explainExit(CLIBridge.exitCodeSnapshotCheck, operation: "Generate"))
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        for file in ["OverviewView+Header.swift", "TrendsView+Archive.swift"] {
            let text = try String(
                contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains("else: CLIBridge.reportFailedMessage("), file)
        }
    }

    /// Setup's first report ends on the sentence, with the run's own exit code.
    @MainActor
    func testSetupsFirstReportSaysWhichSheetsFailed() async throws {
        _ = useTemporaryTickLock()
        let config = Self.config(only: "\"Inventory Summary\"")
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", "not json")
            let flow = OnboardingFlow()
            flow.productPath = .pro
            flow.profileName = Self.profile
            await flow.runFirstReport(
                workspaceStore: WorkspaceStore(demoMode: true), collect: { _, _, _ in 0 })
            XCTAssertEqual(flow.lastError, Self.sentence)
            XCTAssertEqual(flow.firstReportExitCode, 1)
        }
    }

    /// The Jamf School run through the bridge, and setup's first School report, say the same.
    @MainActor
    func testTheSchoolRunAndSetupSayWhichSheetsFailed() async throws {
        _ = useTemporaryTickLock()
        let sentence = "No sheet of this report could be written: User Groups. "
            + "The run log says why."
        let config = Self.config(only: "\"User Groups\"") + "school_cli:\n  enabled: true\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save(SchoolFleetService.userGroupsKind, "{}")
            let bridge = CLIBridge()
            let exit = try await bridge.schoolGenerate(
                profile: Self.profile, onLine: Lines().add)
            XCTAssertEqual(exit, 1)
            XCTAssertEqual(bridge.workbookFailure?.englishDescription, sentence)
            let flow = OnboardingFlow()
            flow.productPath = .school
            flow.profileName = Self.profile
            await flow.runFirstReport(
                workspaceStore: WorkspaceStore(demoMode: true), collect: { _, _, _ in 0 })
            XCTAssertEqual(flow.lastError, sentence)
            XCTAssertEqual(flow.firstReportExitCode, 1)
            try fixture.save(SchoolFleetService.userGroupsKind, "[]")
            _ = try await bridge.schoolGenerate(profile: Self.profile, onLine: Lines().add)
            XCTAssertNil(bridge.workbookFailure, "a later run clears it")
        }
    }

    /// A scheduled run that ends this way posts one failure card with the sentence, and its run
    /// record holds it.
    @MainActor
    func testAScheduledRunPostsTheFailureCardWithTheSentence() async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        _ = useTemporaryTickLock()
        let config = Self.config(only: "\"Inventory Summary\"")
            + "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", "not json")
            let schedule = Schedule(
                name: "nightly", profile: Self.profile, schedule: "manual", cadence: "custom",
                mode: .jamfCLIOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true,
                launchAgentLabel:
                    "com.github.tonyyo11.jamf-reports-community.nightly.jamf-cli-only")
            let outcome = await runSchedule(schedule, verbose: false)
            XCTAssertEqual(outcome.outcome, .failed)
            XCTAssertEqual(outcome.exitCode, 1)
            let posted = WebhookCapture.posted
            XCTAssertEqual(posted.count, 1, "\(posted)")
            XCTAssertTrue(posted.first?.contains(Self.sentence) == true, "\(posted)")
            XCTAssertEqual(fixture.workbooks, [])
        }
    }

    /// With nothing collected a Jamf School run is refused as a Jamf Pro one is, and is told to
    /// collect: no workbook with no tabs, no `Latest` copy, and the last report as it was.
    @MainActor
    func testASchoolRunWithNothingCollectedIsRefusedAndSavesNothing() async throws {
        let config = "output:\n  latest_copy: true\nschool_cli:\n  enabled: true\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save(SchoolFleetService.userGroupsKind, "[]")
            let bridge = CLIBridge()
            let first = Lines()
            let clean = try await bridge.schoolGenerate(profile: Self.profile, onLine: first.add)
            XCTAssertEqual(clean, 0, "\(first.all)")
            let before = try reports(fixture)
            XCTAssertEqual(before.keys.filter { $0.hasSuffix(".xlsx") }.count, 2, "and its copy")

            try FileManager.default.removeItem(at: fixture.data)
            let lines = Lines()
            let exit = try await bridge.schoolGenerate(profile: Self.profile, onLine: lines.add)
            XCTAssertEqual(exit, 1, "\(lines.all)")
            XCTAssertTrue(lines.all.contains {
                $0.hasPrefix("[error] school-generate failed: No cached jamf-cli data found")
                    && $0.hasSuffix("Run 'collect' first.")
            }, "\(lines.all)")
            XCTAssertEqual(try reports(fixture), before)
            try await assertScreensSayNothingWasCollected(bridge, .school)
        }
    }

    /// The bridge, and setup's first report, show the refusal, not "exit 1".
    @MainActor
    private func assertScreensSayNothingWasCollected(
        _ bridge: CLIBridge, _ product: OnboardingFlow.ProductPath, line: UInt = #line
    ) async throws {
        let shown = bridge.workbookFailedMessage(collectExit: nil, else: "exit 1")
        XCTAssertTrue(shown.hasPrefix("No cached jamf-cli data found"), shown, line: line)
        let flow = OnboardingFlow()
        flow.productPath = product
        flow.profileName = Self.profile
        _ = useTemporaryTickLock()
        await flow.runFirstReport(
            workspaceStore: WorkspaceStore(demoMode: true), collect: { _, _, _ in 0 })
        XCTAssertEqual(flow.lastError, shown, line: line)
        XCTAssertEqual(flow.firstReportExitCode, 1, line: line)
    }

    /// Only an absent folder, or folders that hold nothing, are "nothing collected". What is there
    /// and cannot be read is left to the tabs, which say why.
    func testWhatCannotBeReadIsNotNothingCollected() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("jrc-none-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        func folder(_ name: String, _ fill: (URL) throws -> Void) throws -> URL {
            let data = root.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: data, withIntermediateDirectories: true)
            try fill(data)
            return data
        }
        XCTAssertTrue(ReportEngine.nothingCollected(in: root.appendingPathComponent("absent")))
        XCTAssertTrue(ReportEngine.nothingCollected(in: try folder("empty") { _ in }))
        let flat = try folder("flat") {
            try Data("[]".utf8).write(
                to: $0.appendingPathComponent("computers_20261201T080000.json"))
        }
        XCTAssertFalse(ReportEngine.nothingCollected(in: flat), "a snapshot beside the folders")
        let linked = try folder("linked") {
            try files.createSymbolicLink(
                at: $0.appendingPathComponent("computers"), withDestinationURL: flat)
        }
        XCTAssertFalse(ReportEngine.nothingCollected(in: linked), "a link at a source's name")
        let closed = try folder("closed") {
            let kind = $0.appendingPathComponent("computers", isDirectory: true)
            try files.createDirectory(at: kind, withIntermediateDirectories: true)
            try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: kind.path)
        }
        XCTAssertFalse(ReportEngine.nothingCollected(in: closed), "a folder that cannot be listed")
        try files.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: closed.appendingPathComponent("computers").path)
    }

    /// A snapshot saved beside the folders is read by its kind's reader, so it is collected
    /// data when only that kind is asked about; another product's flat file is not.
    func testAFlatFileOfAKindAskedAboutIsCollected() throws {
        let files = FileManager.default
        let data = files.temporaryDirectory.appendingPathComponent("jrc-flat-\(UUID().uuidString)")
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: data) }
        let kinds = DataFreshnessHealth.protectKinds
        try Data("[]".utf8).write(
            to: data.appendingPathComponent("computers_20200101T000000.json"))
        XCTAssertTrue(ReportEngine.nothingCollected(in: data, of: kinds), "a Jamf Pro file")
        try Data("[]".utf8).write(
            to: data.appendingPathComponent("protect-alerts_20200101T000000.json"))
        XCTAssertFalse(ReportEngine.nothingCollected(in: data, of: kinds))
    }

    /// The data folder itself: one that exists and cannot be listed is not an empty one.
    func testADataFolderThatCannotBeListedIsNotNothingCollected() throws {
        let files = FileManager.default
        let data = files.temporaryDirectory.appendingPathComponent("jrc-shut-\(UUID().uuidString)")
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path)
            try? files.removeItem(at: data)
        }
        XCTAssertTrue(ReportEngine.nothingCollected(in: data), "positive control: empty")
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: data.path)
        XCTAssertFalse(ReportEngine.nothingCollected(in: data))
    }

    /// The Cover and three more Jamf Pro tabs are written with no data at all, so a report of
    /// nothing but them was saved, ended as a success and became the newest one. Nothing
    /// collected (no folder, or folders with nothing in them) is refused under every template; one
    /// snapshot of any kind, a collected list of none included, is not.
    @MainActor
    func testAProRunWithNothingCollectedIsRefusedAndSavesNothing() async throws {
        let templates: [any ReportTemplate] = [
            FullInstanceTemplate(), ExecutiveTemplate(), ComplianceTemplate(), AssetTemplate(),
            OperationalTemplate(), SecurityPostureTemplate(),
        ]
        try await withWorkspace(config: Self.proConfig) { fixture in
            let files = FileManager.default
            let bridge = CLIBridge()
            for emptyFolders in [false, true] {
                try? files.removeItem(at: fixture.data)
                if emptyFolders {
                    for kind in ["overview", "state", "sofa"] {
                        try files.createDirectory(
                            at: fixture.data.appendingPathComponent(kind),
                            withIntermediateDirectories: true)
                    }
                    // The app's own bookkeeping and the public OS feeds are not this server's data.
                    try Data("{}".utf8).write(
                        to: fixture.data.appendingPathComponent("state/freshness.json"))
                    try Data("{}".utf8).write(
                        to: fixture.data.appendingPathComponent("sofa/macos.json"))
                }
                for template in templates {
                    let lines = Lines()
                    let exit = try await bridge.generate(
                        profile: Self.profile, template: template, onLine: lines.add)
                    let what = "\(template.identifier), empty folders \(emptyFolders)"
                    XCTAssertEqual(exit, 1, "\(what): \(lines.all)")
                    XCTAssertTrue(lines.all.contains {
                        $0.contains("No cached jamf-cli data found")
                            && $0.hasSuffix("Run 'collect' first.")
                    }, "\(what): \(lines.all)")
                    XCTAssertEqual(try reports(fixture), [:], what)
                }
            }
            try await assertScreensSayNothingWasCollected(bridge, .pro)
            let sheet = GenerateSheetState.summarize(await bridge.generateAll(
                types: [.xlsx], outputDir: nil, profile: Self.profile, onLine: Lines().add))
            XCTAssertTrue(sheet.message?.hasPrefix("No cached jamf-cli data found") == true)
            try fixture.save("packages", "[]")
            let lines = Lines()
            let exit = try await bridge.generate(profile: Self.profile, onLine: lines.add)
            XCTAssertEqual(exit, 0, "\(lines.all)")
        }
    }

    /// A scheduled run collects first. On a workspace that never collected it makes its report when
    /// the collect brings data; when it brings nothing it fails with the collect's own cause, never
    /// with "Run 'collect' first", saves no workbook and posts one failure card.
    @MainActor
    func testAScheduledRunOnANeverCollectedWorkspaceAnswersWithItsOwnCollect() async throws {
        _ = useTemporaryTickLock()
        let config = Self.proConfig + "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
        let noServer = "getting auth token: token exchange request failed: "
            + "dial tcp: lookup jamf.example.invalid: no such host"
        // Lists of none, a server that is not reached, and answers that are no data at all.
        for (script, brings) in [
            ("echo '[]'", true),
            ("echo '\(noServer)' >&2; exit 1", false),
            ("echo 'not data'", false),
        ] {
            WebhookCapture.start()
            defer { WebhookCapture.stop() }
            try await withWorkspace(config: config) { fixture in
                let outcome = try await scheduledRun(fixture, script: script)
                let posted = WebhookCapture.posted
                XCTAssertFalse(
                    posted.contains { $0.contains("first.") && $0.contains("collect") },
                    "\(script): \(posted)")
                XCTAssertEqual(fixture.workbooks.count, brings ? 1 : 0, "\(script): \(posted)")
                XCTAssertEqual(outcome.outcome == .failed, !brings, "\(script): \(outcome)")
                if !brings {
                    XCTAssertEqual(posted.count, 1, "\(script): \(posted)")
                    XCTAssertTrue(
                        posted.contains {
                            $0.contains("server unreachable")
                                || $0.contains(ReportEngine.noSourceLandedReason)
                        }, "the collect's own cause: \(posted)")
                }
            }
        }
    }

    /// A never-collected workspace whose scheduled run collects nothing for a reason that is no
    /// failure: a refresh asked for in the app stops it before its first source, or another Mac
    /// just collected and what it saved is not here yet. Neither fails, posts a card or saves a
    /// workbook. (A Mac still collecting: row U7 of the journey table.)
    @MainActor
    func testARunThatStoppedOrStoodDownBeforeCollectingDoesNotFail() async throws {
        _ = useTemporaryTickLock()
        let config = Self.proConfig + "shared_workspace:\n  enabled: true\n"
            + "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
        for (peerCollects, expected) in [(false, RunOutcome.ok), (true, .skipped)] {
            WebhookCapture.start()
            defer { WebhookCapture.stop() }
            try await withWorkspace(config: config) { fixture in
                if peerCollects {
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    let activity = SharedWorkspace.HostActivity(
                        host: SharedWorkspace.Host(id: "PEER", name: "peer-mac"),
                        lastCollectAt: Date().addingTimeInterval(-60), appVersion: "2.7.0")
                    let folder = fixture.workspace.appendingPathComponent("automation/hosts")
                    try FileManager.default.createDirectory(
                        at: folder, withIntermediateDirectories: true)
                    try encoder.encode(activity).write(
                        to: folder.appendingPathComponent("PEER.json"))
                } else {
                    ManualRefreshRequest.post(workspace: "another", full: true)
                }
                defer { ManualRefreshRequest.clear() }
                let outcome = try await scheduledRun(fixture, script: "echo '[]'")
                XCTAssertEqual(outcome.outcome, expected, "\(outcome)")
                XCTAssertEqual(outcome.exitCode, 0, "\(outcome)")
                XCTAssertEqual(outcome.stop != nil, !peerCollects, "the tick continues the day")
                XCTAssertEqual(WebhookCapture.posted, [])
                XCTAssertEqual(fixture.workbooks, [])
            }
        }
    }

    /// A Protect-only workspace's old Jamf Pro folders are not collected data to the run either:
    /// its check before `generate` asks the question `generate` asks, so a run that stood down
    /// to another Mac does not fail on them.
    @MainActor
    func testAProtectOnlyRunThatStoodDownBesideJamfProLeftoversDoesNotFail() async throws {
        _ = useTemporaryTickLock()
        let config = "profiles:\n  protect: \(Self.profile)\n"
            + "shared_workspace:\n  enabled: true\n"
            + "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        try await withWorkspace(config: config) { fixture in
            // A shared workspace holds its Protect login until this Mac has confirmed it.
            try SharedConfigPin.confirm(profile: Self.profile, keys: [.protectProfile])
            try fixture.save("overview", "[]")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let activity = SharedWorkspace.HostActivity(
                host: SharedWorkspace.Host(id: "PEER", name: "peer-mac"),
                lastCollectAt: Date().addingTimeInterval(-60), appVersion: "2.7.0")
            let folder = fixture.workspace.appendingPathComponent("automation/hosts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(activity).write(to: folder.appendingPathComponent("PEER.json"))
            let outcome = try await scheduledRun(fixture, script: "echo '[]'")
            XCTAssertEqual(outcome.outcome, .skipped, "\(outcome)")
            XCTAssertEqual(outcome.exitCode, 0, "\(outcome)")
            XCTAssertEqual(WebhookCapture.posted, [])
            XCTAssertEqual(fixture.workbooks, [])
        }
    }

    /// A scheduled collect-and-report run with `script` in jamf-cli's place. The login
    /// exists: `config list` is answered here.
    @MainActor
    private func scheduledRun(
        _ fixture: Workspace, script: String
    ) async throws -> ScheduleRunOutcome {
        let probe = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { nil }
        // What the stand-in says of the login is cached for the process: the next test's workspace
        // of the same name would read as a Jamf Pro one.
        ProfileAuthMethod.invalidateCache()
        defer {
            JamfCLIInstaller.installedVersionProbe = probe
            ProfileAuthMethod.invalidateCache()
        }
        let logins = #"[{"name": "\#(Self.profile)", "url": "https://jamf.example.invalid", "#
            + #""auth-method": "oauth2"}]"#
        let standIn = fixture.workspace.deletingLastPathComponent()
            .appendingPathComponent("stand-in-cli")
        try """
        #!/bin/sh
        case "$*" in *"config list"*) echo '\(logins)'; exit 0;; esac
        \(script)
        """.write(to: standIn, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: standIn.path)
        let schedule = Schedule(
            name: "nightly", profile: Self.profile, schedule: "manual", cadence: "custom",
            mode: .jamfCLIFull, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.nightly.jamf-cli-full",
            tiers: [.refresh])
        return await ExecutableLocator.$standIn.withValue(standIn) {
            // The background item's fire, which continues what a stop leaves.
            await runSchedule(schedule, verbose: false, continuedByTick: true)
        }
    }

    /// The offline `dummy` set-up (`jamf_cli.profile: dummy`, saved JSON in the data folder, no
    /// server) holds snapshots, so its report is made.
    @MainActor
    func testTheOfflineDummyProfileStillGenerates() async throws {
        let config = Self.proConfig + "jamf_cli:\n  profile: dummy\n"
        try await withWorkspace(config: config) { fixture in
            let saved = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/jamf-cli-data")
            try FileManager.default.createDirectory(
                at: fixture.data.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: fixture.data)
            try TestFixtures.copyDir(saved, to: fixture.data)
            let lines = Lines()
            let exit = try await CLIBridge().generate(profile: Self.profile, onLine: lines.add)
            XCTAssertTrue([0, CLIBridge.exitCodePartialFailure].contains(exit), "\(lines.all)")
            XCTAssertEqual(fixture.workbooks.count, 1, "\(lines.all)")
        }
    }

    /// The Jamf School workbook ends the same way.
    @MainActor
    func testASchoolRunWhoseEverySheetFailedSavesNothingAndNamesThem() async throws {
        let config = Self.config(only: "\"User Groups\"") + "school_cli:\n  enabled: true\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save(SchoolFleetService.userGroupsKind, "{}")
            let url = fixture.workspace.appendingPathComponent("school.xlsx")
            do {
                _ = try await ReportEngine.schoolGenerateReport(
                    config: try ConfigLoader.load(
                        from: fixture.workspace.appendingPathComponent("config.yaml")),
                    dataDir: fixture.data, outputURL: url)
                XCTFail("a School run with no sheet to save ends with an error")
            } catch ReportEngineError.noSheetWritten(let sheets) {
                XCTAssertEqual(sheets, ["User Groups"])
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
