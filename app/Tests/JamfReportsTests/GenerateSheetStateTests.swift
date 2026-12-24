import XCTest
@testable import JamfReports

@MainActor
final class GenerateSheetStateTests: XCTestCase {

    // MARK: - Default state

    func testDefaultSelectedTypesAreXLSXOnly() {
        let state = GenerateSheetState()
        XCTAssertEqual(state.selectedTypes, [.xlsx], "Default selection should be XLSX only")
    }

    func testDefaultCollectFreshIsTrue() {
        let state = GenerateSheetState()
        XCTAssertTrue(state.collectFresh)
    }

    func testDefaultCustomOutputDirIsNil() {
        let state = GenerateSheetState()
        XCTAssertNil(state.customOutputDir)
    }

    func testDefaultStateIsNotRunning() {
        let state = GenerateSheetState()
        XCTAssertFalse(state.isRunning)
        XCTAssertEqual(state.completedCount, 0)
        XCTAssertTrue(state.logLines.isEmpty)
        XCTAssertNil(state.errorMessage)
    }

    // MARK: - canGenerate

    func testCanGenerateWithDefaultState() {
        let state = GenerateSheetState()
        XCTAssertTrue(state.canGenerate)
    }

    func testCanGenerateIsFalseWhenNoTypesSelected() {
        let state = GenerateSheetState()
        state.selectedTypes = []
        XCTAssertFalse(state.canGenerate)
    }

    func testCanGenerateIsFalseWhileRunning() {
        let state = GenerateSheetState()
        state.isRunning = true
        XCTAssertFalse(state.canGenerate)
    }

    func testCanGenerateIsFalseWhenRunningAndNoTypes() {
        let state = GenerateSheetState()
        state.isRunning = true
        state.selectedTypes = []
        XCTAssertFalse(state.canGenerate)
    }

    func testCanGenerateWithPDFOnlySelected() {
        let state = GenerateSheetState()
        state.selectedTypes = [.pdf]
        XCTAssertTrue(state.canGenerate)
    }

    // MARK: - resolvedOutputDir

    func testResolvedOutputDirFallsBackToDefaultWhenNotSet() {
        let state = GenerateSheetState()
        // "invalid-profile-xyz" has no workspace URL; should return home-based fallback.
        let dir = state.resolvedOutputDir(for: "invalid-profile-xyz")
        XCTAssertTrue(dir.path.hasSuffix("Generated Reports"),
                      "Expected fallback to end in 'Generated Reports', got: \(dir.path)")
    }

    /// With no folder chosen, the folder `output.output_dir` names, where the generators write.
    func testResolvedOutputDirIsTheConfiguredFolderWhenNoneIsChosen() {
        let state = GenerateSheetState()
        let configured = URL(fileURLWithPath: "/Users/Shared/Team Reports", isDirectory: true)
        state.configuredOutputDir = configured
        XCTAssertEqual(state.resolvedOutputDir(for: "any-profile"), configured)
        let custom = URL(fileURLWithPath: "/tmp/my-reports")
        state.customOutputDir = custom
        XCTAssertEqual(state.resolvedOutputDir(for: "any-profile"), custom, "a chosen folder wins")
    }

    func testResolvedOutputDirUsesCustomWhenSet() {
        let state = GenerateSheetState()
        let custom = URL(fileURLWithPath: "/tmp/my-reports")
        state.customOutputDir = custom
        let dir = state.resolvedOutputDir(for: "any-profile")
        XCTAssertEqual(dir, custom)
    }

    // MARK: - Mutation helpers

    func testAppendLineAddsToLogLines() {
        let state = GenerateSheetState()
        let line = CLIBridge.LogLine(timestamp: Date(), level: .info, text: "hello")
        state.appendLine(line)
        XCTAssertEqual(state.logLines.count, 1)
        XCTAssertEqual(state.logLines[0].text, "hello")
    }

    func testResetClearsAllRunState() {
        let state = GenerateSheetState()
        state.isRunning = true
        state.completedCount = 3
        state.errorMessage = "something went wrong"
        state.errorIsPartialNote = true
        state.logLines = [CLIBridge.LogLine(timestamp: Date(), level: .fail, text: "err")]

        state.reset()

        XCTAssertFalse(state.isRunning)
        XCTAssertEqual(state.completedCount, 0)
        XCTAssertNil(state.errorMessage)
        XCTAssertFalse(state.errorIsPartialNote, "a new run drops the last run's amber note")
        XCTAssertTrue(state.logLines.isEmpty)
    }

    /// A refusal replaces the last run's note: it is not worded as a report written without some
    /// sheets, and has no Retry beside it.
    func testARefusalAfterAPartialRunIsNotThePartialNote() {
        let state = GenerateSheetState()
        state.errorMessage = "written without some sheets"
        state.errorIsPartialNote = true
        state.refuse("Another run is already in progress")
        XCTAssertEqual(state.errorMessage, "Another run is already in progress")
        XCTAssertFalse(state.errorIsPartialNote)
    }

    // MARK: - Folder writability

    func testFolderPickerErrorStartsNil() {
        let state = GenerateSheetState()
        XCTAssertNil(state.folderPickerError)
    }

    func testCanGenerateBlockedByFolderPickerError() {
        let state = GenerateSheetState()
        state.folderPickerError = "Cannot write to Documents: Permission denied"
        XCTAssertFalse(state.canGenerate)
    }

    func testCanGenerateRestoredAfterClearingFolderError() {
        let state = GenerateSheetState()
        state.folderPickerError = "Cannot write to Documents: Permission denied"
        XCTAssertFalse(state.canGenerate)
        state.folderPickerError = nil
        XCTAssertTrue(state.canGenerate)
    }

    func testFolderPickerErrorPropagatesMessage() {
        let state = GenerateSheetState()
        let msg = "Cannot write to MyFolder: Operation not permitted"
        state.folderPickerError = msg
        XCTAssertEqual(state.folderPickerError, msg)
    }

    // MARK: - GenerateOutputType

    func testAllOutputTypesHaveDescriptionAndIcon() {
        for type in GenerateOutputType.allCases {
            XCTAssertFalse(type.description.isEmpty, "\(type.rawValue) missing description")
            XCTAssertFalse(type.icon.isEmpty, "\(type.rawValue) missing icon")
        }
    }

    func testOutputTypeRawValues() {
        XCTAssertEqual(GenerateOutputType.xlsx.rawValue, "XLSX")
        XCTAssertEqual(GenerateOutputType.html.rawValue, "HTML")
        XCTAssertEqual(GenerateOutputType.pdf.rawValue,  "PDF")
        XCTAssertEqual(GenerateOutputType.csv.rawValue,  "CSV")
    }

    // MARK: - Item 1: GenerateSheetState.summarize

    func testSummarizeAllSucceedReturnsCountAndNilMessage() {
        var result = GenerateAllResult()
        result.succeeded = [.xlsx, .html]
        let (count, message, _) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 2)
        XCTAssertNil(message, "all-success must produce nil error message")
    }

    func testSummarizeAllFailReturnsZeroCountAndMessage() {
        var result = GenerateAllResult()
        result.failed = [(.xlsx, 1), (.html, 3)]
        let (count, message, _) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 0)
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("failed") == true,
                      "all-fail message must mention 'failed'; got: \(message ?? "<nil>")")
        XCTAssertTrue(message?.contains("XLSX") == true)
        XCTAssertTrue(message?.contains("HTML") == true)
    }

    func testSummarizePartialSuccessReturnsSucceededCountAndMessage() {
        var result = GenerateAllResult()
        result.succeeded = [.xlsx]
        result.failed = [(.html, 5)]
        let (count, message, _) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 1, "partial success count must equal succeeded.count")
        XCTAssertNotNil(message)
        // Message must name the succeeded format and the failed format.
        XCTAssertTrue(message?.contains("XLSX") == true,
                      "partial message must mention the succeeded type; got: \(message ?? "<nil>")")
        XCTAssertTrue(message?.contains("HTML") == true,
                      "partial message must mention the failed type; got: \(message ?? "<nil>")")
        XCTAssertTrue(message?.contains("failed") == true)
    }

    /// The workbook step's own sentence stands in for its exit code only: a report that failed in
    /// the same run is still named.
    func testSummarizeNamesAFailedReportBesideAWorkbookThatSaysWhyItFailed() throws {
        var result = GenerateAllResult()
        result.workbookFailure = "No sheet of this report could be written."
        result.failed = [(.xlsx, 1), (.csvFolder, 1), (.html, 5), (.pdf, 5)]
        let message = try XCTUnwrap(GenerateSheetState.summarize(result).message)
        XCTAssertTrue(message.hasPrefix("No sheet of this report could be written. "), message)
        XCTAssertTrue(message.contains("HTML"), message)
        XCTAssertTrue(message.contains("PDF"), message)
        XCTAssertFalse(message.contains("XLSX"), "its sentence says it: \(message)")
    }

    /// A source the HTML beside a whole workbook could not read is said beside a failed format
    /// too, though no type is partial.
    func testSummarizeNamesAnUnreadSourceBesideAFailedFormat() throws {
        var result = GenerateAllResult()
        result.succeeded = [.csvFolder]
        result.failed = [(.pdf, 1)]
        result.workbookLacksSheets = false
        result.unreadSources = [.auditSnapshot]
        let message = try XCTUnwrap(GenerateSheetState.summarize(result).message)
        XCTAssertTrue(message.hasSuffix(UnreadSource.auditSnapshot.sentence), message)
    }

    /// A workbook written without some sheets counts as written and says what is missing, in
    /// the same message a failed format adds to.
    func testSummarizeAWorkbookWithFailedSheetsCountsItAndSaysSo() {
        var result = GenerateAllResult()
        result.succeeded = [.xlsx, .html]
        result.partial = [.xlsx]
        let (count, message, isNote) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(
            message, "Generated HTML and XLSX. \(CLIBridge.reportPartialNote)")
        XCTAssertTrue(isNote, "a partial-only run is a note: a warning banner with no Retry")
        result.failed = [(.pdf, 1)]
        let (_, both, bothArePartialNote) = GenerateSheetState.summarize(result)
        XCTAssertTrue(both?.contains("PDF generation failed") == true, both ?? "<nil>")
        XCTAssertTrue(both?.hasSuffix(CLIBridge.reportPartialNote) == true, both ?? "<nil>")
        XCTAssertFalse(bothArePartialNote, "a failed format is an error with Retry")
    }

    /// An HTML report or PDF has no sheets: one written without a source it could not read says
    /// which, in that source's own sentence, and never that some sheets could not be built.
    func testSummarizeAReportWrittenWithoutASourceNamesTheSourceNotSheets() {
        var result = GenerateAllResult(succeeded: [.html, .pdf], partial: [.html, .pdf])
        result.unreadSources = [.auditSnapshot, .patchFailureScan]
        let (count, message, isNote) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(
            message,
            "Generated HTML and PDF. \(UnreadSource.auditSnapshot.sentence) "
                + UnreadSource.patchFailureScan.sentence)
        XCTAssertEqual(
            UnreadSource.auditSnapshot.sentence,
            "The audit snapshot could not be read, so the report was written without it.")
        XCTAssertFalse(message?.contains("sheets") == true, message ?? "<nil>")
        XCTAssertTrue(isNote, "a partial-only run is a note: a warning banner with no Retry")
    }

    /// The workbook lacks sheets and the HTML report lacks a source: each is said in its own
    /// words, once.
    func testSummarizeSaysSheetsForTheWorkbookAndSourcesForTheReport() {
        var result = GenerateAllResult(succeeded: [.xlsx, .html], partial: [.xlsx, .html])
        result.unreadSources = [.platformAudit]
        let (count, message, isNote) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(
            message,
            "Generated HTML and XLSX. \(CLIBridge.reportPartialNote) "
                + UnreadSource.platformAudit.sentence)
        XCTAssertTrue(isNote)
    }

    /// A format that failed leads, as before, and the written report's sentence follows it; the
    /// run is an error with Retry, not a note.
    func testSummarizeAFailedFormatBesideAReportWithAnUnreadSource() {
        var result = GenerateAllResult(
            succeeded: [.html], partial: [.html], failed: [(.pdf, 1)])
        result.unreadSources = [.updateFailureScan]
        let (_, message, isNote) = GenerateSheetState.summarize(result)
        XCTAssertEqual(
            message,
            "Generated HTML. " + CLIBridge.explainExit(1, operation: "PDF generation") + " "
                + UnreadSource.updateFailureScan.sentence)
        XCTAssertFalse(isNote)
    }

    /// A partial report whose sources the result does not hold still says what kind of
    /// shortfall it is, in words that are true of a report with no sheets.
    func testSummarizeAPartialReportWithNoNamesSaysSoWithoutSheets() {
        let result = GenerateAllResult(succeeded: [.html], partial: [.html])
        let (_, message, _) = GenerateSheetState.summarize(result)
        XCTAssertEqual(message, "Generated HTML. \(CLIBridge.reportUnreadNote)")
        XCTAssertFalse((message ?? "").contains("sheets"), "a report has no sheets")
    }

    /// Each source has its own sentence and its own name in the log and the card: the four read
    /// alike, so a swap between two of them would pass a test that compares a source to itself.
    func testEachUnreadSourceNamesItselfInItsSentenceAndLogName() {
        let expected: [(UnreadSource, name: String, words: String)] = [
            (.auditSnapshot, "the audit snapshot", "audit snapshot"),
            (.platformAudit, "the Platform audit checks", "Platform API checks"),
            (.patchFailureScan, "the patch failure scan", "patch failure scan"),
            (.updateFailureScan, "the update failure scan", "update failure scan"),
        ]
        for (source, name, words) in expected {
            XCTAssertEqual(source.logName, name)
            XCTAssertTrue(source.sentence.contains(words), "\(source.sentence)")
            XCTAssertFalse(source.sentence.contains("sheets"), "\(source.sentence)")
        }
        XCTAssertEqual(Set(expected.map { $0.0.sentence }).count, 4)
    }

    /// The result's own verdicts, which the sheet, the Overview and `runCollectThenGenerate`
    /// read: clean 0, partial-only 7, anything failed 1 (failure outranks a partial workbook).
    func testGenerateAllResultExitFollowsTheWorstOutcome() {
        XCTAssertEqual(GenerateAllResult(succeeded: [.xlsx]).exitCode, 0)
        XCTAssertEqual(GenerateAllResult().exitCode, 0)
        var partial = GenerateAllResult(succeeded: [.xlsx])
        partial.partial = [.xlsx]
        XCTAssertEqual(partial.exitCode, CLIBridge.exitCodePartialFailure)
        XCTAssertTrue(partial.onlyPartial)
        partial.failed = [(.html, 1)]
        XCTAssertEqual(partial.exitCode, 1)
        XCTAssertFalse(partial.onlyPartial)
    }

    /// A run's toast is green for exit 0 and amber for 7, the only exits that wrote a report.
    func testAReportToastIsGreenWhenCleanAndAmberWhenWrittenWithoutSomeSheets() {
        let clean = Toast.reportWritten(exit: 0, success: "ok", withoutSomeSheets: "partial")
        XCTAssertEqual(clean.message, "ok")
        XCTAssertEqual(clean.style, .success)
        let partial = Toast.reportWritten(
            exit: CLIBridge.exitCodePartialFailure, success: "ok", withoutSomeSheets: "partial")
        XCTAssertEqual(partial.message, "partial")
        XCTAssertEqual(partial.style, .warning)
    }

    /// The two screens that toast a finished run are views the suite does not host, so their
    /// calls are read from source: a run the bridge says wrote a report toasts through
    /// `Toast.reportWritten`, which words exit 7, and not through a green toast of its own.
    func testTheOverviewAndArchiveToastsWordAnExit7ThroughReportWritten() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        for file in ["OverviewView+Header.swift", "TrendsView+Archive.swift"] {
            let text = try String(
                contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            let guardRange = try XCTUnwrap(
                text.range(of: "if CLIBridge.reportWasWritten(exit: exit) {"), file)
            let after = text[guardRange.upperBound...].prefix(900)
            XCTAssertTrue(
                after.contains("Toast.reportWritten("),
                "\(file): a written report toasts through reportWritten")
        }
    }

    /// A PDF written without a source it could not read ends exit 7 (the HTML report does the
    /// same), so the Reports screen's PDF button reads its exit through `reportWasWritten` and
    /// toasts through `Toast.reportWritten`: reading `== 0` showed a failure for a file on disk.
    func testThePDFButtonWordsAnExit7ThroughReportWritten() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/ReportsView.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let call = try XCTUnwrap(text.range(of: "try await bridge.generatePDF("))
        let branch = try XCTUnwrap(text.range(
            of: "if CLIBridge.reportWasWritten(exit: code) {",
            range: call.upperBound..<text.endIndex))
        XCTAssertTrue(
            text[branch.upperBound...].prefix(400).contains("Toast.reportWritten("),
            "a written PDF toasts through reportWritten")
        XCTAssertFalse(
            text[call.upperBound..<branch.lowerBound].contains("code == 0"),
            "the PDF exit is not read as a bare == 0 before the guard")
    }

    func testSummarizeEmptyResultReturnsZeroAndNilMessage() {
        let result = GenerateAllResult()
        let (count, message, _) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 0)
        XCTAssertNil(message, "empty result (nothing requested) must return nil message")
    }

    /// A failed format reads its cause, as other screens do, once per exit code.
    func testFailedFormatsAreExplainedByTheirExitCode() {
        let result = GenerateAllResult(
            succeeded: [.pdf], failed: [(.xlsx, 1), (.csv, 3), (.html, 1)])
        let (count, message, _) = GenerateSheetState.summarize(result)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(message, "Generated PDF. "
            + CLIBridge.explainExit(1, operation: "XLSX and HTML generation") + " "
            + CLIBridge.explainExit(3, operation: "CSV generation"))
    }

    // MARK: - Footer and the audit line

    /// The dismiss button keeps its own label while a run goes; only Generate says Running.
    func testOnlyGenerateSaysRunningWhileARunGoes() {
        let running = GenerateSheetState.footerTitles(isRunning: true)
        XCTAssertEqual(running.dismiss, "Done")
        XCTAssertEqual(running.generate, "Running\u{2026}")
        let idle = GenerateSheetState.footerTitles(isRunning: false)
        XCTAssertEqual(idle.dismiss, "Done")
        XCTAssertEqual(idle.generate, "Generate")
    }

    /// The footer buttons take their labels from `footerTitles`, once each: a title typed into
    /// the view brings back the second "Running…". The view cannot be built here, so the source
    /// is read.
    func testTheFooterButtonsTakeTheirTitlesFromFooterTitles() throws {
        let view = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/GenerateSheet.swift")
        let text = try String(contentsOf: view, encoding: .utf8)
        for part in ["dismiss", "generate"] {
            let call = "GenerateSheetState.footerTitles(isRunning: state.isRunning).\(part)"
            XCTAssertEqual(text.components(separatedBy: call).count - 1, 1, call)
        }
    }

    func testAnAuditThatExitsZeroEndsWithAnOkLine() {
        let line = GenerateSheetState.auditResultLine(exitCode: 0)
        XCTAssertEqual(line.level, .ok)
        XCTAssertTrue(line.text.hasPrefix("[ok] health audit finished"), line.text)
    }

    /// Any other exit still lets the generate go on, and the log says why the audit is stale.
    func testAnAuditThatFailsOrIsPartialEndsWithAWarnNamingTheCause() {
        let partial = GenerateSheetState.auditResultLine(exitCode: CLIBridge.exitCodePartialFailure)
        XCTAssertEqual(partial.level, .warn)
        XCTAssertTrue(partial.text.contains("partial results (exit 7)"), partial.text)
        let rejected = GenerateSheetState.auditResultLine(exitCode: CLIBridge.exitCodeUnauthorized)
        XCTAssertEqual(rejected.level, .warn)
        XCTAssertTrue(rejected.text.contains("health audit failed: authentication failed (401)"),
                      rejected.text)
        XCTAssertTrue(rejected.text.hasSuffix("Continuing with the cached audit data."))
    }

    // MARK: - Custom template selection

    func testDefaultSelectedTemplateIDIsFullInstance() {
        let state = GenerateSheetState()
        XCTAssertEqual(state.selectedTemplateID, FullInstanceTemplate().identifier)
    }

    func testCustomSelectedSheetsStartsEmpty() {
        XCTAssertTrue(CustomSheetGroup.allGroups.flatMap(\.sheets).contains(.managementSettings),
                      "the Custom picker offers Management Settings")
        // A selection left by an interrupted run would persist into this one.
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey)
        let state = GenerateSheetState()
        XCTAssertTrue(state.customSelectedSheets.isEmpty)
    }

    /// A selection saved before the Protect Insights tab was removed drops that name and keeps the rest.
    func testASavedSelectionNamingARemovedSheetKeepsTheOthers() {
        AppSupport.defaults.set(
            "Executive Summary,Protect Insights", forKey: GenerateSheetState.customSheetsKey)
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        XCTAssertEqual(GenerateSheetState.savedCustomSelection(), [.executiveSummary])
    }

    func testResolvedTemplateWithNonCustomTemplate() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "executive"
        let template = state.resolvedTemplate
        XCTAssertEqual(template.identifier, "executive")
        XCTAssertTrue(template is ExecutiveTemplate)
    }

    func testResolvedTemplateWithCustomTemplateAndSheets() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "custom"
        state.customSelectedSheets = [.executiveSummary, .securityPosture]
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        let template = state.resolvedTemplate
        XCTAssertEqual(template.identifier, "custom")
        if let customTemplate = template as? CustomTemplate {
            XCTAssertEqual(
                Set(customTemplate.includedSheets),
                Set([.executiveSummary, .securityPosture]))
        } else {
            XCTFail("Expected CustomTemplate, got \(type(of: template))")
        }
    }

    /// The engine writes a template's sheets in its order, so Custom must not take a Set's
    /// hash order, which changes from run to run.
    func testCustomTemplateListsTheSelectionInStoredOrder() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "custom"
        let picked: [SheetID] = [
            .patchVelocity, .executiveSummary, .osCurrency, .activeDevices,
            .securityPosture, .cover, .mdmCommandHealth, .hardwareModels,
        ]
        state.customSelectedSheets = Set(picked)
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        XCTAssertEqual(state.resolvedTemplate.includedSheets,
                       picked.sorted { $0.rawValue < $1.rawValue })
    }

    func testResolvedTemplateWithCustomTemplateAndEmptySheetsFallsBackToExecutive() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "custom"
        state.customSelectedSheets = []
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        let template = state.resolvedTemplate
        XCTAssertEqual(template.identifier, "executive")
        XCTAssertTrue(template is ExecutiveTemplate)
    }

    func testCanGenerateWithCustomTemplateAndSheets() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "custom"
        state.customSelectedSheets = [.executiveSummary]
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        XCTAssertTrue(state.canGenerate)
    }

    func testCanGenerateFalseWithCustomTemplateAndNoSheets() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "custom"
        state.customSelectedSheets = []
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        XCTAssertFalse(state.canGenerate)
    }

    func testCanGenerateWithNonCustomTemplate() {
        let state = GenerateSheetState()
        state.selectedTemplateID = "executive"
        XCTAssertTrue(state.canGenerate) // Should not be affected by custom sheet requirement
    }

    func testCustomSelectedSheetsRoundTripUserDefaults() {
        // Clear any existing value
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey)

        let state = GenerateSheetState()
        let selectedSheets: Set<SheetID> = [.executiveSummary, .securityPosture, .patchCompliance]

        state.customSelectedSheets = selectedSheets

        // Create a new state instance to test persistence
        let newState = GenerateSheetState()
        XCTAssertEqual(newState.customSelectedSheets, selectedSheets)

        // Clean up
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey)
    }

    /// Every sheet the engine writes can be picked for Custom, and only once.
    func testTheCustomListOffersEverySheetOnce() {
        let listed = CustomSheetGroup.allGroups.flatMap(\.sheets)
        XCTAssertEqual(listed.count, Set(listed).count, "a sheet is listed twice")
        let missing = Set(SheetID.allCases).subtracting(listed)
        XCTAssertTrue(missing.isEmpty,
                      "not offered: \(missing.map(\.rawValue).sorted().joined(separator: ", "))")
    }

    /// A workspace with no Jamf Pro lists the sheets its workbook holds, and the list stays the
    /// engine's plan (`CoreDashboard.protectOnlySheetIDs`), so a picked sheet is a written one.
    func testAWorkspaceWithNoJamfProListsOnlyTheSheetsItsWorkbookHolds() {
        let state = GenerateSheetState()
        XCTAssertEqual(state.offeredSheetGroups.flatMap(\.sheets).count,
                       CustomSheetGroup.allGroups.flatMap(\.sheets).count)
        state.noJamfPro = true
        XCTAssertEqual(state.offeredSheetGroups.flatMap(\.sheets).count,
                       CustomSheetGroup.allGroups.flatMap(\.sheets).count,
                       "no Jamf Pro alone (Platform-only, or an unconfirmed edit) keeps the full list")
        XCTAssertTrue(state.offeredTypes.contains(.csv))
        state.protectOnlyWorkbook = true
        XCTAssertFalse(state.offeredTypes.contains(.csv))
        let listed = state.offeredSheetGroups.flatMap(\.sheets)
        XCTAssertEqual(Set(listed), Set(CoreDashboard.protectOnlySheetIDs))
        XCTAssertEqual(listed.count, CoreDashboard.protectOnlySheetIDs.count, "listed once")
        XCTAssertTrue(state.offeredSheetGroups.allSatisfy { !$0.sheets.isEmpty })
        state.schoolWorkspace = true
        XCTAssertEqual(state.offeredSheetGroups.flatMap(\.sheets).count,
                       CustomSheetGroup.allGroups.flatMap(\.sheets).count,
                       "a School workspace keeps its own template and the full list")
    }

    /// A pick saved in another workspace is kept, but a Protect-only workbook cannot hold it:
    /// it is not counted, sent to the engine or enough to enable Generate.
    func testASheetPickedElsewhereDoesNotEnableGenerateForAProtectOnlyWorkbook() {
        AppSupport.defaults.set(
            SheetID.executiveSummary.rawValue, forKey: GenerateSheetState.customSheetsKey)
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        let state = GenerateSheetState()
        XCTAssertEqual(state.description(of: .xlsx), GenerateOutputType.xlsx.description)
        state.noJamfPro = true
        state.protectOnlyWorkbook = true
        XCTAssertEqual(state.description(of: .xlsx), "Cover and Protect sheets")
        XCTAssertEqual(state.description(of: .html), GenerateOutputType.html.description)
        XCTAssertFalse(state.canGenerate, "no offered sheet is ticked")
        state.customSelectedSheets.insert(.protectAlerts)
        XCTAssertTrue(state.canGenerate)
        XCTAssertEqual(state.resolvedTemplate.includedSheets, [.protectAlerts])
        XCTAssertEqual(state.customSelectedSheets, [.executiveSummary, .protectAlerts],
                       "the other workspace's pick is still saved")
    }

    /// A tap must redraw the checkmark, the "N sheets selected" line and Generate, so a
    /// change to the selection has to reach the view's observation, and still be saved.
    func testATappedSheetReachesObserversAndIsSaved() {
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey)
        defer { AppSupport.defaults.removeObject(forKey: GenerateSheetState.customSheetsKey) }
        let state = GenerateSheetState()
        let changed = ObservedChange()
        withObservationTracking {
            _ = state.customSelectedSheets
        } onChange: {
            changed.seen = true
        }
        state.customSelectedSheets.insert(.cover)
        XCTAssertTrue(changed.seen, "the view would not redraw")
        XCTAssertEqual(GenerateSheetState().customSelectedSheets, [.cover])
    }
}

// MARK: - Sign-in warning

extension GenerateSheetStateTests {
    /// An unreached server says nothing about the sign-in, so the banner sends nobody to it.
    func testTheBannerForAnUnreachedServerNamesTheConnectionAlone() {
        let warning = AuthWarning(.unreachable(profile: "p"), profile: "p")
        XCTAssertEqual(warning.title, FailureCause.unreachableLabel)
        XCTAssertNil(warning.detail)
        XCTAssertEqual(warning.icon, "wifi.slash")
        XCTAssertEqual(warning.spoken, FailureCause.unreachableLabel)
    }

    func testTheBannerForALockedKeychainSaysToUnlockIt() {
        let warning = AuthWarning(.keychainLocked(profile: "p"), profile: "p")
        XCTAssertEqual(warning.title, "The login keychain is locked")
        XCTAssertEqual(warning.detail?.hasPrefix(FailureCause.keychainLockedHint), true)
        XCTAssertEqual(warning.icon, "key.slash")
    }

    func testTheBannerForAnExpiredSignInNamesTheProfile() {
        let warning = AuthWarning(nil, profile: "p")
        XCTAssertEqual(warning.title, "Auth may be expired for profile 'p'")
        XCTAssertEqual(warning.detail?.hasPrefix("Collecting fresh data will fail."), true)
    }
}

private final class ObservedChange: @unchecked Sendable {
    var seen = false
}
