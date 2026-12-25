import XCTest
@testable import JamfReports

/// #207 G12: what one Generate press in the sheet asks for, and the order it runs in. The run
/// takes the Overview's order (`CLIBridge.runCollectThenGenerate`), so the AI narrative reads the
/// snapshots the collect just wrote. Every step is injected; no jamf-cli runs here.
@MainActor
final class GenerateSheetRequestTests: XCTestCase {

    private let busy = "A scheduled run is in progress — try again when it finishes"

    /// What `generateAll` was handed, the narrative and log sink aside.
    private struct GenerateCall: Equatable {
        let types: Set<GenerateOutputType>
        let outputDir: URL?
        let profile: String
        let schoolMode: Bool
        let template: String
    }

    private final class Events {
        var log: [String] = []
        var calls: [GenerateCall] = []
    }

    private func run(
        _ request: GenerateSheetState.Request,
        events: Events,
        collect: @escaping () async throws -> Int32 = { 0 },
        result: GenerateAllResult = GenerateAllResult(succeeded: [.xlsx])
    ) async -> (count: Int, message: String?, isPartialNote: Bool) {
        await GenerateSheetState.perform(
            request,
            profile: "acme",
            onLine: CLIBridge.noOpOnLine,
            collect: {
                events.log.append("collect")
                return try await collect()
            },
            narrative: {
                events.log.append("narrative")
                return "Fleet is healthy."
            },
            generateAll: { types, outputDir, profile, schoolMode, template, narrative, _ in
                events.log.append("generate: \(narrative ?? "nil")")
                events.calls.append(GenerateCall(
                    types: types, outputDir: outputDir, profile: profile,
                    schoolMode: schoolMode, template: template.identifier))
                return result
            }
        )
    }

    // MARK: - The request

    func testEachTemplateInThePickerIsTheOneGenerated() {
        let state = GenerateSheetState()
        for template in TemplateResolver.allTemplates where template.identifier != "custom" {
            state.selectedTemplateID = template.identifier
            XCTAssertEqual(state.request().template.identifier, template.identifier)
        }
    }

    func testCustomGeneratesExactlyTheSelectedSheets() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "custom"
        state.customSelectedSheets = [.patchCompliance, .executiveSummary]
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        let template = state.request().template
        XCTAssertEqual(template.identifier, "custom")
        XCTAssertEqual(template.includedSheets, [.executiveSummary, .patchCompliance])
    }

    func testTheRequestCarriesTheFormatsFolderAndCollectChoice() {
        let state = GenerateSheetState()
        let folder = URL(fileURLWithPath: "/tmp/reports-\(UUID().uuidString)")
        state.selectedTypes = [.html, .pdf]
        state.customOutputDir = folder
        state.collectFresh = false
        var request = state.request()
        XCTAssertEqual(request.types, [.html, .pdf])
        XCTAssertEqual(request.outputDir, folder)
        XCTAssertFalse(request.collectFirst)
        state.collectFresh = true
        request = state.request()
        XCTAssertTrue(request.collectFirst)
    }

    func testTheAuditRunsOnlyWhenAskedFor() {
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.includeAuditKey)
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.includeAuditKey) }
        let state = GenerateSheetState()
        XCTAssertFalse(state.request().runsAudit)
        state.includeAudit = true
        XCTAssertTrue(state.request().runsAudit)
    }

    /// School has its own workbook generator and no narrative; its HTML and PDF still take the
    /// School template's sections, not Full Instance's.
    func testSchoolUsesTheSchoolGeneratorWithoutANarrative() {
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.includeAuditKey)
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.includeAuditKey) }
        let state = GenerateSheetState()
        state.includeAudit = true
        state.selectedTemplateID = SchoolTemplate().identifier
        var request = state.request()
        XCTAssertTrue(request.schoolMode)
        XCTAssertFalse(request.asksForNarrative)
        XCTAssertFalse(request.runsAudit, "pro audit cannot run against a School profile")
        XCTAssertEqual(request.template.identifier, SchoolTemplate().identifier)
        state.selectedTemplateID = FullInstanceTemplate().identifier
        request = state.request()
        XCTAssertFalse(request.schoolMode)
        XCTAssertTrue(request.asksForNarrative)
    }

    /// Collect fresh starts the way the Overview decides: off while the snapshots are fresh,
    /// on when they are stale or absent; once the user has chosen, the check leaves it alone.
    func testCollectFreshFollowsSnapshotFreshnessUntilTheUserChooses() {
        let state = GenerateSheetState()
        state.applySnapshotFreshness(.fresh(ageMinutes: 5))
        XCTAssertFalse(state.collectFresh)
        state.applySnapshotFreshness(.stale(ageMinutes: 300))
        XCTAssertTrue(state.collectFresh)
        state.applySnapshotFreshness(.fresh(ageMinutes: 5))
        state.applySnapshotFreshness(.noSnapshots)
        XCTAssertTrue(state.collectFresh)

        let chosen = GenerateSheetState()
        chosen.toggleCollectFresh()
        XCTAssertFalse(chosen.collectFresh)
        chosen.applySnapshotFreshness(.stale(ageMinutes: 300))
        XCTAssertFalse(chosen.collectFresh, "a late freshness check overrode the user's choice")
    }

    /// "What will be written" names the files the generators write: their stems, and the
    /// profile as a file name carries it.
    func testWhatWillBeWrittenNamesTheRealFiles() {
        func names(_ profile: String, school: Bool = false) -> [String] {
            GenerateOutputType.allCases.map {
                GenerateSheetState.writtenFiles(for: $0, profile: profile, schoolMode: school)
            }
        }
        XCTAssertEqual(names("acme"), [
            "jamf_report_acme_<date>.xlsx + integrity sidecar (.sha256, manifest)",
            "jamf_report_acme_<date>.html + integrity manifest",
            "jamf_report_acme_<date>.pdf + integrity manifest",
            "jamf_inventory_acme_<date>.csv",
            "jamf_report_acme_<date>_csv/ (one .csv per workbook tab, with the workbook)",
        ])
        XCTAssertEqual(names("acme", school: true).first,
                       "jamf_school_report_acme_<date>.xlsx + integrity sidecar (.sha256)")
        let part = ExportNaming.profilePart("acme/prod")
        XCTAssertNotEqual(part, "acme/prod")
        XCTAssertEqual(names("acme/prod")[3], "jamf_inventory_\(part)_<date>.csv")
    }

    /// With `html.with_workbook` on, "What will be written" says the HTML report goes with the
    /// workbook: only for a Jamf Pro workbook, and not when HTML is ticked, which is the run's
    /// one HTML report.
    func testTheSheetSaysWhenTheHTMLReportIsWrittenWithTheWorkbook() {
        let state = GenerateSheetState()
        XCTAssertFalse(state.writesHTMLWithWorkbook, "option not read, or off")

        state.htmlWithWorkbook = true
        XCTAssertTrue(state.writesHTMLWithWorkbook, "XLSX is selected by default")

        state.selectedTypes = [.xlsx, .html]
        XCTAssertFalse(state.writesHTMLWithWorkbook, "the chosen HTML is the one")
        state.selectedTypes = [.html]
        XCTAssertFalse(state.writesHTMLWithWorkbook)
        state.selectedTypes = [.pdf, .csv]
        XCTAssertFalse(state.writesHTMLWithWorkbook, "no workbook, no companion")
        state.selectedTypes = [.xlsx, .pdf]
        XCTAssertTrue(state.writesHTMLWithWorkbook)

        state.selectedTemplateID = SchoolTemplate().identifier
        XCTAssertFalse(state.writesHTMLWithWorkbook, "the School workbook has no HTML report")
        state.selectedTemplateID = FullInstanceTemplate().identifier
        XCTAssertTrue(state.writesHTMLWithWorkbook)

        XCTAssertEqual(
            GenerateSheetState.htmlWithWorkbookLine(profile: "acme"),
            "jamf_report_acme_<date>.html (the HTML report, written with every workbook)")
    }

    // MARK: - The run

    func testCollectFreshCollectsThenAsksForTheNarrativeThenGenerates() async {
        let state = GenerateSheetState()
        state.collectFresh = true
        let events = Events()
        let outcome = await run(state.request(), events: events)
        XCTAssertEqual(events.log, ["collect", "narrative", "generate: Fleet is healthy."])
        XCTAssertEqual(outcome.count, 1)
        XCTAssertNil(outcome.message)
    }

    func testWithoutCollectFreshNothingIsCollected() async {
        let state = GenerateSheetState()
        state.collectFresh = false
        let events = Events()
        _ = await run(state.request(), events: events)
        XCTAssertEqual(events.log, ["narrative", "generate: Fleet is healthy."])
    }

    /// A tick holding the lock refuses the collect; that is not a failed run, so nothing is
    /// generated or counted and the sheet shows the refusal.
    func testARefusedCollectShowsTheRefusalAndGeneratesNothing() async {
        let state = GenerateSheetState()
        let events = Events()
        let outcome = await run(state.request(), events: events,
                                collect: { throw CLIBridgeError.tickLockHeld })
        XCTAssertEqual(events.log, ["collect"])
        XCTAssertEqual(outcome.count, 0)
        XCTAssertEqual(outcome.message, busy)
    }

    /// The cached snapshots are still there; the message says how to use them.
    func testAFailedCollectExplainsItsExitAndGeneratesNothing() async {
        let state = GenerateSheetState()
        let hint = " Uncheck “Collect fresh data first” to generate from cached snapshots."
        // 7 is a collect that finished part of its work: the run stops, and the message names 7,
        // not the 1 the run's verdict carries.
        for code in [Int32(1), CLIBridge.exitCodeUnauthorized, CLIBridge.exitCodePartialFailure] {
            let events = Events()
            let outcome = await run(state.request(), events: events, collect: { code })
            XCTAssertEqual(events.log, ["collect"])
            XCTAssertEqual(outcome.count, 0)
            XCTAssertEqual(outcome.message,
                           CLIBridge.explainExit(code, operation: "Collect") + hint)
        }
    }

    /// A collect that throws (not a refusal) leaves the cached snapshots usable; say so.
    func testAThrowingCollectExplainsItAndPointsAtCachedSnapshots() async {
        let state = GenerateSheetState()
        let error = ReportEngineError.collectFailed(kind: "computers", exitCode: 1)
        let events = Events()
        let outcome = await run(state.request(), events: events, collect: { throw error })
        XCTAssertEqual(events.log, ["collect"])
        XCTAssertEqual(outcome.count, 0)
        XCTAssertEqual(
            outcome.message,
            CLIBridge.explainOperationError(error, operation: "Collect")
                + " Uncheck “Collect fresh data first” to generate from cached snapshots.")
    }

    func testSchoolAsksForNoNarrative() async {
        let state = GenerateSheetState()
        state.selectedTemplateID = SchoolTemplate().identifier
        let events = Events()
        _ = await run(state.request(), events: events)
        XCTAssertEqual(events.log, ["collect", "generate: nil"])
    }

    /// What the sheet hands `generateAll`: handing School's HTML and PDF Full Instance again,
    /// or dropping School mode, fails here.
    func testGenerateAllGetsTheRequestsFormatsFolderTemplateAndSchoolMode() async {
        let state = GenerateSheetState()
        let folder = URL(fileURLWithPath: "/tmp/reports-\(UUID().uuidString)")
        state.selectedTypes = [.xlsx, .html]
        state.customOutputDir = folder
        state.selectedTemplateID = SchoolTemplate().identifier
        let events = Events()
        _ = await run(state.request(), events: events)
        state.selectedTemplateID = ExecutiveTemplate().identifier
        _ = await run(state.request(), events: events)
        XCTAssertEqual(events.calls, [
            GenerateCall(types: [.xlsx, .html], outputDir: folder, profile: "acme",
                         schoolMode: true, template: SchoolTemplate().identifier),
            GenerateCall(types: [.xlsx, .html], outputDir: folder, profile: "acme",
                         schoolMode: false, template: ExecutiveTemplate().identifier),
        ])
    }

    func testAPartlyFailedGenerateIsSummarized() async {
        let state = GenerateSheetState()
        let partial = GenerateAllResult(succeeded: [.xlsx], failed: [(.html, 1)])
        let outcome = await run(state.request(), events: Events(), result: partial)
        let expected = GenerateSheetState.summarize(partial)
        XCTAssertEqual(outcome.count, expected.count)
        XCTAssertEqual(outcome.message, expected.message)
        XCTAssertFalse(outcome.isPartialNote)
    }

    /// A workbook written without some sheets: counted as written, said in a note, and carried
    /// out of `perform` as a note so the sheet shows no failure banner and no Retry.
    func testAWorkbookWrittenWithoutSomeSheetsComesBackAsANote() async {
        var written = GenerateAllResult(succeeded: [.xlsx])
        written.partial = [.xlsx]
        let outcome = await run(GenerateSheetState().request(), events: Events(), result: written)
        XCTAssertEqual(outcome.count, 1)
        XCTAssertEqual(outcome.message, "Generated XLSX. \(CLIBridge.reportPartialNote)")
        XCTAssertTrue(outcome.isPartialNote)
    }

    // MARK: - Dismissal

    func testTheSheetClosesWhileIdleButNotMidRun() {
        let state = GenerateSheetState()
        XCTAssertTrue(state.canDismiss)
        state.isRunning = true
        XCTAssertFalse(state.canDismiss)
    }
}
