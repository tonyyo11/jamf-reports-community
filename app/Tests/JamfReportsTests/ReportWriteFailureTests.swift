import XCTest
@testable import JamfReports

/// A report that cannot be written says which file and why, and a run that ends on it has the
/// folder's cause or the full disk's, never none: a row with no cause blames the network.
/// The whole runs are in `HTMLWithWorkbookHeadlessTests`.
@MainActor
final class ReportWriteFailureTests: XCTestCase {
    private var folder: URL!

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    /// The system's words for a refused write, whatever this Mac's language, marked as
    /// macOS's, and their code.
    private let refusedReason: String = {
        let refused = CocoaError(.fileWriteNoPermission) as NSError
        return "[macOS error] \(refused.localizedFailureReason ?? "") "
            + "(\(refused.domain) \(refused.code))"
    }()

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-write-failure-\(UUID().uuidString)", isDirectory: true)
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock {
            chmod(folder.path, 0o700)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func writers() -> [(file: String, write: @MainActor (URL) throws -> Void)] {
        [
            ("report.xlsx", { url in
                let workbook = Workbook()
                workbook.addSheet("One")
                try workbook.write(to: url)
            }),
            ("report.pdf", { try PDFExporter.writePDF(data: Data("%PDF-1.7".utf8), to: $0) }),
        ]
    }

    func testAFolderThatCannotBeWrittenIsNamedWithItsFileAndHasACause() throws {
        chmod(folder.path, 0o500)
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: folder.path), "the folder stayed writable")
        let place = try XCTUnwrap(folder)
        for (file, write) in writers() {
            // In the folder itself, and in one that would have to be made there.
            for url in [place.appendingPathComponent(file),
                        place.appendingPathComponent("new/\(file)")] {
                XCTAssertThrowsError(try write(url), file) { error in
                    XCTAssertEqual(RunFailureCause(error: error), .folderRefused, "\(error)")
                    let text = error.englishDescription
                    let named = url.deletingLastPathComponent().lastPathComponent
                    XCTAssertEqual(
                        text, "“\(file)” could not be written in the folder “\(named)”: "
                            + refusedReason)
                }
            }
        }
    }

    /// The HTML report and the inventory CSV name the report, not its folder or the data's.
    func testTheHTMLReportAndTheInventoryCSVAreNamedToo() async throws {
        let place = try XCTUnwrap(folder)
        let data = place.appendingPathComponent("lab/jamf-cli-data", isDirectory: true)
        let computers = data.appendingPathComponent("computers", isDirectory: true)
        let closed = place.appendingPathComponent("closed", isDirectory: true)
        for made in [computers, closed] {
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        }
        try Data(#"[{"id":"1","name":"mac-1","serialNumber":"C1"}]"#.utf8)
            .write(to: computers.appendingPathComponent("computers.json"))
        let rootBefore = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", place.path, 1)
        chmod(closed.path, 0o500)
        addTeardownBlock {
            if let rootBefore { setenv("JRC_TEST_WORKSPACES_ROOT", rootBefore, 1) } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            chmod(closed.path, 0o700)
        }
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: closed.path), "the folder stayed writable")
        func assertNamed(_ file: String, _ write: (URL) async throws -> Void) async {
            do {
                try await write(closed.appendingPathComponent(file))
                XCTFail("\(file) was written")
            } catch {
                XCTAssertEqual(
                    error.englishDescription, "“\(file)” could not be written in the folder "
                        + "“closed”: " + refusedReason)
            }
        }
        await assertNamed("report.html") {
            _ = try await HtmlReport(config: ReportConfig(), dataDir: data)
                .generate(outputURL: $0, profileName: "")
        }
        await assertNamed("inventory.csv") {
            try await ReportEngine.inventoryCSV(
                profile: "lab", workspacePaths: WorkspacePaths.self, outputURL: $0)
        }
    }

    /// Written beside the workbook, so a failure is one warning, which names it as well.
    func testTheCSVFoldersWarningNamesItAndNoStagingFolder() throws {
        chmod(folder.path, 0o500)
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: folder.path), "the folder stayed writable")
        let place = try XCTUnwrap(folder)
        let workbook = Workbook()
        workbook.addSheet("One").write("cell", row: 0, col: 0)
        let lines = Lines()
        XCTAssertNil(ReportEngine.writeCSVFolder(
            of: workbook, besideWorkbook: place.appendingPathComponent("report.xlsx"),
            requested: true, config: ReportConfig(), onLine: lines.add))
        XCTAssertEqual(lines.all, [
            ReportEngine.csvFolderFailureMarker
                + "“report_csv” could not be written in the folder “\(place.lastPathComponent)”: "
                + refusedReason,
        ])
    }

    func testTheConsolidatedFleetCSVIsNamedToo() throws {
        chmod(folder.path, 0o500)
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: folder.path), "the folder stayed writable")
        let day = DailySummary(
            date: "2026-06-06", totalDevices: 20, fileVaultPct: nil, compliancePct: nil,
            staleCount: 0, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        XCTAssertThrowsError(try FleetReportEmitter.emit(
            group: ReportGroup(name: "Lab", workspaces: ["lab"]), lookbackDays: 7,
            timestamp: "2026-06-06_120000", outputDir: folder, summariesFor: { _ in [day] })) {
            XCTAssertEqual(($0 as? ReportWriteFailure)?.file, "fleet-Lab-2026-06-06_120000.csv")
        }
    }

    /// Also when their folder cannot be made, which is the first thing either writes.
    func testAFleetReportWhoseFolderCannotBeMadeIsNamed() throws {
        chmod(folder.path, 0o500)
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: folder.path), "the folder stayed writable")
        let dir = folder.appendingPathComponent("_fleet-reports", isDirectory: true)
        let group = ReportGroup(name: "Lab", workspaces: ["lab"])
        let day = DailySummary(
            date: "2026-06-06", totalDevices: 20, fileVaultPct: nil, compliancePct: nil,
            staleCount: 0, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        let writers: [(kind: String, emit: () throws -> URL?)] = [
            ("csv", { try FleetReportEmitter.emit(
                group: group, lookbackDays: 7, timestamp: "2026-06-06_120000", outputDir: dir,
                summariesFor: { _ in [day] }) }),
            ("xlsx", { try FleetWorkbookEmitter.emit(
                group: group, lookbackDays: 7, timestamp: "2026-06-06_120000", outputDir: dir,
                summariesFor: { _ in [day] }) }),
        ]
        for (kind, emit) in writers {
            XCTAssertThrowsError(try emit(), kind) {
                XCTAssertEqual(
                    $0.englishDescription, "“fleet-Lab-2026-06-06_120000.\(kind)” could not be "
                        + "written in the folder “_fleet-reports”: " + refusedReason)
            }
        }
    }

    /// The card and a shared log: a synced folder's name holds the organization's.
    func testASyncedFoldersOrganizationIsHiddenWhenShared() {
        let text = ReportWriteFailure(
            file: "report.xlsx", folder: "OneDrive-Contoso",
            underlying: CocoaError(.fileWriteNoPermission)).englishDescription
        let shared = LogRedactor.redactedForSharing(
            text, profile: "lab", scopeIDs: { _ in [] }, serverHosts: { _ in [] })
        XCTAssertFalse(shared.contains("Contoso"), shared)
        XCTAssertTrue(shared.contains("report.xlsx"), shared)
    }

    func testAFolderNameFromConfigCannotBreakTheLine() {
        let text = ReportWriteFailure(
            file: "report.xlsx", folder: "Rep\u{1B}[31m\norts",
            underlying: CocoaError(.fileWriteNoPermission)).englishDescription
        XCTAssertNil(text.rangeOfCharacter(from: .controlCharacters), text)
        XCTAssertNil(text.rangeOfCharacter(from: .newlines), text)
    }

    /// Cocoa's plain "could not be saved", as a share that went stale gives it, has no short
    /// reason, and its sentence names the hidden file.
    func testAnErrorWithNoShortReasonNeverNamesTheStagedFile() {
        let staged = "/x/.report.xlsx.tmp-\(UUID().uuidString)"
        func text(_ info: [String: Any]) -> String {
            ReportWriteFailure(
                file: "report.xlsx", folder: "x",
                underlying: CocoaError(.fileWriteUnknown, userInfo: info)).englishDescription
        }
        let stale = POSIXError(.ESTALE) as NSError
        let bare = text([NSFilePathErrorKey: staged])
        XCTAssertTrue(bare.hasSuffix(
            ": the system gave no reason (NSCocoaErrorDomain 512)"), bare)
        let under = text([NSFilePathErrorKey: staged, NSUnderlyingErrorKey: stale])
        let reason = stale.localizedFailureReason ?? "-"
        XCTAssertTrue(under.contains(": [macOS error] \(reason) ("), under)
        for text in [bare, under] { XCTAssertFalse(text.contains(".tmp-"), text) }
    }

    func testTheSystemsReasonDecidesTheCause() {
        let url = URL(fileURLWithPath: "/nowhere/report.html")
        let cases: [(error: any Error, cause: RunFailureCause)] = [
            (CocoaError(.fileWriteOutOfSpace), .diskFull), (POSIXError(.ENOSPC), .diskFull),
            (CocoaError(.fileWriteNoPermission), .folderRefused),
            (CocoaError(.fileWriteVolumeReadOnly), .folderRefused),
            (CocoaError(.fileNoSuchFile), .folderRefused), (POSIXError(.EROFS), .folderRefused),
        ]
        for (raw, cause) in cases {
            XCTAssertThrowsError(try ReportWriteFailure.naming(url) { throw raw }) { error in
                XCTAssertEqual(RunFailureCause(error: error), cause, "\(raw)")
                XCTAssertTrue(error.englishDescription.contains("report.html"), "\(raw)")
            }
        }
    }

    /// An error of the app's own says what went wrong already, and is not about the folder.
    func testAnErrorThatIsNotTheFileSystemsPassesUnchanged() {
        let url = folder.appendingPathComponent("report.pdf")
        XCTAssertThrowsError(try PDFExporter.writePDF(data: Data("html".utf8), to: url)) { error in
            XCTAssertTrue(error is PDFExporter.PDFExportError, "\(error)")
            XCTAssertNil(RunFailureCause(error: error))
        }
        XCTAssertThrowsError(
            try ReportWriteFailure.naming(url) {
                throw ReportEngineError.authExpired(profile: "p", failedCount: 1)
            }) {
            XCTAssertEqual(RunFailureCause(error: $0), .signInRejected)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAReportMadeByHandNamesTheFileAndTheReason() {
        let failure = ReportWriteFailure(
            file: "report.xlsx", folder: "Reports",
            underlying: CocoaError(.fileWriteVolumeReadOnly))
        let text = CLIBridge.explainOperationError(failure, operation: "Generate")
        XCTAssertTrue(text.hasPrefix("Generate failed"), text)
        XCTAssertTrue(
            text.contains("“report.xlsx” could not be written in the folder “Reports”: "), text)
    }

    /// Each try stages the workbook under a new random name. The failure card goes out once a day
    /// for the same failure, so two tries have to read the same.
    func testTwoTriesAreOneFailureToTheDailyCard() throws {
        chmod(folder.path, 0o500)
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: folder.path), "the folder stayed writable")
        var prints: Set<String> = []
        for stamp in ["2026-12-23_060000", "2026-12-23_070000"] {
            do {
                try writers()[0].write(folder.appendingPathComponent("report_\(stamp).xlsx"))
            } catch {
                prints.insert(ScheduledRunSignals.failureFingerprint(error.englishDescription))
            }
        }
        XCTAssertEqual(prints.count, 1)
    }
}
