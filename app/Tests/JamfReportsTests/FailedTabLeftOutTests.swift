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
                bridge.workbookFailedMessage(collectExit: nil, else: "exit 1"), Self.sentence)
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
            XCTAssertNil(bridge.workbookFailure, "nothing collected is not a sheet that failed")
            XCTAssertEqual(try reports(fixture), before)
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
