import XCTest
@testable import JamfReports

/// A snapshot refused for its size is unreadable, not absent: the report that leaves its data
/// out names it and its size instead of saying no snapshot was found.
final class SnapshotSizeRefusalTests: XCTestCase {

    private var data: URL!

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        data = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-size-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("ea-results"), withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDownWithError() throws {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: data)
        try super.tearDownWithError()
    }

    func testARefusedSnapshotIsNamedWithItsSizeNotCalledMissing() throws {
        let file = data.appendingPathComponent("ea-results/ea-results_20261117T120000.json")
        try Data(count: 3 * 1_048_576).write(to: file)
        let missing = CoreDashboardError.noCachedData(names: ["ea-results", "ea_results"])
        XCTAssertEqual(
            missing.skipReason, "No cached jamf-cli snapshot found for: ea-results, ea_results")

        XCTAssertNil(BoundedFile.readSnapshotLogged(file, limit: 2 * 1_048_576))
        XCTAssertEqual(
            BoundedFile.allSizeRefusals,
            [BoundedFile.SizeRefusal(kind: "ea-results", megabytes: 3, limitMegabytes: 2)])
        XCTAssertEqual(
            missing.skipReason,
            "the ea-results snapshot is 3 MB, over the 2 MB this Mac reads; left out")
        XCTAssertEqual(
            CoreDashboardError.noCachedData(names: ["security"]).skipReason,
            "No cached jamf-cli snapshot found for: security", "another kind is still missing")

        let lines = Lines()
        ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
        XCTAssertEqual(lines.all, [
            "[warn] the ea-results snapshot is 3 MB, over the 2 MB this Mac reads: "
                + "its data is left out of the tabs",
        ])

        BoundedFile.resetSizeRefusals()
        XCTAssertNotNil(BoundedFile.readSnapshotLogged(file, limit: 4 * 1_048_576))
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "a file inside the limit is no refusal")
        XCTAssertEqual(
            missing.skipReason, "No cached jamf-cli snapshot found for: ea-results, ea_results")
    }

    /// A Python-era dashed name carries a stamp too (`CloudStorage` lists it), so a refused one is
    /// named by its own kind and not by the folder it sits in.
    func testARefusedDashedSnapshotIsNamedByItsOwnKind() throws {
        let file = data.appendingPathComponent("ea-results/security-agents_2026-11-17T120000.json")
        try Data(count: 3 * 1_048_576).write(to: file)
        XCTAssertNil(BoundedFile.readSnapshotLogged(file, limit: 2 * 1_048_576))
        XCTAssertEqual(
            BoundedFile.allSizeRefusals,
            [BoundedFile.SizeRefusal(kind: "security-agents", megabytes: 3, limitMegabytes: 2)])
    }

    /// A newest snapshot refused for another reason (a folder where the file should be, a link)
    /// is not missing either: both dashboards' skip line says it was not read, and why. A size
    /// refusal keeps its own sentence, and no refusal is recorded for a file that is not there.
    func testASnapshotRefusedForAnotherReasonSaysWhyNotMissing() throws {
        let fm = FileManager.default
        let folder = data.appendingPathComponent("school-ibeacons", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let newest = folder.appendingPathComponent("school-ibeacons_20261019T080000.json")
        try fm.createDirectory(at: newest, withIntermediateDirectories: false)
        let names = ["school-ibeacons", "school_ibeacons"]
        let school = SchoolDashboardError.noCachedData(names: names)
        let core = CoreDashboardError.noCachedData(names: names)
        XCTAssertEqual(school.skipReason,
                       "No cached school snapshot found for: school-ibeacons, school_ibeacons")

        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(newest, kind: names, inside: data))
        let said = "the school-ibeacons snapshot was not read: not a regular file; left out"
        XCTAssertEqual(school.skipReason, said)
        XCTAssertEqual(core.skipReason, said)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "a size refusal is another record")

        BoundedFile.resetSizeRefusals()
        try fm.removeItem(at: newest)
        let target = data.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try fm.createSymbolicLink(at: newest, withDestinationURL: target)
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(newest, kind: names, inside: data))
        XCTAssertEqual(school.skipReason,
                       "the school-ibeacons snapshot was not read: a link, which is not followed; "
                           + "left out")

        BoundedFile.resetSizeRefusals()
        try fm.removeItem(at: newest)
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(newest, kind: names, inside: data))
        XCTAssertEqual(school.skipReason,
                       "No cached school snapshot found for: school-ibeacons, school_ibeacons",
                       "a file that is not there is absent, not refused")
    }

    /// The reason is fixed words: no path, no link destination, not the system's own message.
    func testARefusalReasonIsFixedEnglishWithNoPathOrLinkTarget() {
        XCTAssertEqual(BoundedFile.Failure.notRegular.refusalReason, "not a regular file")
        XCTAssertEqual(BoundedFile.Failure.unreadable(ELOOP).refusalReason,
                       "a link, which is not followed")
        XCTAssertEqual(BoundedFile.Failure.unreadable(EMLINK).refusalReason,
                       "a file with more than one link")
        XCTAssertEqual(BoundedFile.Failure.unreadable(EIO).refusalReason,
                       "could not be read (error \(EIO))")
    }

    /// The reason reaches what the user reads, for Jamf Pro and Jamf School alike: the sheet's
    /// `[skip]` line and the run log's `[warn]` line. A tab left out stays a skip, not a
    /// `[partial]` run, and neither line carries a path or where a link points.
    func testARefusedNewestSnapshotIsNamedOnTheSkipLineAndInTheRunLog() async throws {
        let fm = FileManager.default
        try SchoolRows.write(
            [SchoolRows.row("school-dep-devices")], kind: "school-dep-devices", into: data)
        let newest = data.appendingPathComponent(
            "school-ibeacons/school-ibeacons_20261019T080000.json")
        try fm.createDirectory(at: newest, withIntermediateDirectories: true)
        let skip = "[skip] iBeacons: the school-ibeacons snapshot was not read: %@; left out"
        let warn = "[warn] the school-ibeacons snapshot was not read: %@: "
            + "its data is left out of the tabs"

        // A refusal an earlier report left behind, which this report must not repeat.
        let stale = data.appendingPathComponent("stale-kind/stale-kind_20260101T000000.json")
        try fm.createDirectory(at: stale, withIntermediateDirectories: true)
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(
            stale, kind: ["stale-kind"], inside: data))

        func run() async throws -> [String] {
            let lines = Lines()
            let out = data.appendingPathComponent("school-\(UUID().uuidString).xlsx")
            let failures = try await ReportEngine.schoolGenerate(
                config: ReportConfig(), dataDir: data, outputURL: out, onLine: lines.add)
            // `[partial]` is written from the returned failures: a skip adds none.
            XCTAssertTrue(failures.isEmpty, "\(failures)")
            return lines.all
        }
        let folder = try await run()
        XCTAssertTrue(folder.contains(String(format: skip, "not a regular file")), "\(folder)")
        XCTAssertTrue(folder.contains(String(format: warn, "not a regular file")), "\(folder)")
        XCTAssertFalse(folder.contains { $0.contains("stale-kind") }, "\(folder)")

        try fm.removeItem(at: newest)
        let target = data.appendingPathComponent("LINK-TARGET-NAME.json")
        try Data("[]".utf8).write(to: target)
        try fm.createSymbolicLink(at: newest, withDestinationURL: target)
        let link = try await run()
        XCTAssertTrue(link.contains(String(format: skip, "a link, which is not followed")),
                      "\(link)")
        XCTAssertTrue(link.contains(String(format: warn, "a link, which is not followed")),
                      "\(link)")
        for line in folder + link {
            XCTAssertFalse(line.contains("LINK-TARGET-NAME") || line.contains(data.path), line)
        }
    }

    /// Jamf Pro's loop words the same refusal on its skip line, and the report's one `[warn]`
    /// function names it for a Pro run as it does for a School run.
    func testAProWorkbookTabNamesARefusedSnapshotToo() throws {
        let newest = data.appendingPathComponent(
            "policy-status/policy-status_20261019T080000.json")
        try FileManager.default.createDirectory(at: newest, withIntermediateDirectories: true)
        let core = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
        var skipped: (any SheetSkippable)?
        do { try core.writePolicyHealth() } catch let error as SheetSkippable { skipped = error }
        let reason = try XCTUnwrap(skipped)
        XCTAssertEqual(
            SheetRegistry.skipLine(sheet: "Policy Health", error: reason),
            "[skip] Policy Health: the policy-status snapshot was not read: "
                + "not a regular file; left out")

        let lines = Lines()
        ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
        XCTAssertEqual(lines.all, [
            "[warn] the policy-status snapshot was not read: not a regular file: "
                + "its data is left out of the tabs",
        ])
    }

    /// The record is the loaders' alone, under the kind's own name: a refused file anywhere
    /// else, an older snapshot, or a flat snapshot beside the kind folders cannot name a kind
    /// after the data folder, or claim a tab was left out when none was.
    func testOnlyALoaderRecordsARefusalAndItNamesTheKind() throws {
        let fm = FileManager.default
        let elsewhere = data.appendingPathComponent("summaries/summary_20261019.json")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        XCTAssertNil(BoundedFile.readLogged(elsewhere, inside: data))
        XCTAssertNil(BoundedFile.readSnapshotLogged(elsewhere))
        XCTAssertEqual(BoundedFile.allOtherRefusals, [], "no loader asked, so nothing is recorded")

        let flat = data.appendingPathComponent("policy-status_20261019T080000.json")
        try fm.createDirectory(at: flat, withIntermediateDirectories: true)
        let core = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
        var skipped: (any SheetSkippable)?
        do { try core.writePolicyHealth() } catch let error as SheetSkippable { skipped = error }
        XCTAssertEqual(
            try XCTUnwrap(skipped).skipReason,
            "the policy-status snapshot was not read: not a regular file; left out")
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["policy-status"])
    }

    /// A refusal other than size raises its own Needs attention item, as a size refusal raises
    /// its own: the log line alone is the only place a link or a folder is named, and the run
    /// ends 0 because the file can be unusable on every run. The "too large" item is not raised
    /// for it, since its text would be false.
    func testARefusalOtherThanSizeRaisesItsOwnNeedsAttentionItem() throws {
        let newest = data.appendingPathComponent("policy-status/policy-status_20261019T080000.json")
        try FileManager.default.createDirectory(at: newest, withIntermediateDirectories: true)
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(
            newest, kind: ["policy-status"], inside: data))
        let log = AttentionLog(profile: "refusal-test", usesAppRecord: false)
        let lines = Lines()
        AttentionLog.$current.withValue(log) {
            ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
        }
        XCTAssertNil(
            log.changes[.snapshotTooLarge],
            "a snapshot that is not a regular file is not \"too large to read\"")
        guard case .raised(let message)? = log.changes[.snapshotNotRead] else {
            return XCTFail("\(log.changes)")
        }
        XCTAssertEqual(
            message, "Not read, so left out of reports: policy-status. See the run log for why.")
        // A run started from a button in the app keeps no log.
        let inApp = AttentionLog(profile: "refusal-test", usesAppRecord: true)
        AttentionLog.$current.withValue(inApp) {
            ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: { _ in })
        }
        XCTAssertEqual(inApp.changes[.snapshotNotRead], .raised(
            "Not read, so left out of reports: policy-status. Collect again, or check the files "
                + "in the data folder."))
        XCTAssertEqual(lines.all, [
            "[warn] the policy-status snapshot was not read: not a regular file: "
                + "its data is left out of the tabs",
        ])
    }

    /// Both kinds of refusal in one run raise both items, the warnings keep their order (other
    /// refusals first), and a run with neither and no open item records nothing.
    func testASizeRefusalAndAnotherRefusalRaiseBothItemsAndANoneRunRecordsNothing() throws {
        let link = data.appendingPathComponent("policy-status/policy-status_20261019T080000.json")
        try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(
            link, kind: ["policy-status"], inside: data))
        let big = data.appendingPathComponent("ea-results/ea-results_20261117T120000.json")
        try Data(count: 3 * 1_048_576).write(to: big)
        XCTAssertNil(BoundedFile.readSnapshotLogged(big, limit: 2 * 1_048_576))

        let both = AttentionLog(profile: "refusal-test", usesAppRecord: false)
        let lines = Lines()
        AttentionLog.$current.withValue(both) {
            ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
        }
        guard case .raised? = both.changes[.snapshotTooLarge],
              case .raised? = both.changes[.snapshotNotRead] else {
            return XCTFail("\(both.changes)")
        }
        XCTAssertEqual(lines.all.count, 2, "\(lines.all)")
        XCTAssertTrue(lines.all[0].contains("policy-status"), "\(lines.all)")

        BoundedFile.resetSizeRefusals()
        let none = AttentionLog(profile: "refusal-test", usesAppRecord: false)
        AttentionLog.$current.withValue(none) {
            ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
        }
        XCTAssertTrue(none.changes.isEmpty, "\(none.changes)")
    }

    /// An HTML run and a workbook run read the same damaged computers file the same way: the
    /// workbook run records it too, so its tabs run does not clear the item the HTML run raised
    /// and open it again on the next.
    func testADamagedComputersFileKeepsItsItemAcrossAnHTMLRunAndAWorkbookRun() throws {
        let folder = data.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (text, reason) in [("null", "null where a list is expected"),
                               (#"[{"id": "#, "not a list of rows")] {
            BoundedFile.resetSizeRefusals()
            try Data(text.utf8).write(to: folder.appendingPathComponent(
                "computers_20261219T080000.json"))
            _ = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data).loadInputs(for: [])
            XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.reason), [reason], text)

            BoundedFile.resetSizeRefusals()
            let core = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
            XCTAssertThrowsError(try core.loadLatestJSON(names: CoreDashboard.computersKinds))
            let tabs = AttentionLog(profile: "refusal-test", usesAppRecord: false)
            AttentionLog.$current.withValue(tabs) {
                ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
            }
            guard case .raised? = tabs.changes[.snapshotNotRead] else {
                return XCTFail("\(text): the workbook run clears what the HTML run raised")
            }
            XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.reason), [reason], text)
        }
    }

    /// A run that read nothing and has no open item records nothing.
    func testARunThatReadNothingRecordsNothing() {
        let log = AttentionLog(profile: "refusal-test", usesAppRecord: false)
        AttentionLog.$current.withValue(log) {
            ReportEngine.reportSizeRefusals(artifact: "sections") { _ in }
        }
        XCTAssertTrue(log.changes.isEmpty, "\(log.changes)")
    }

    /// A flat `<kind>_<stamp>.json` beside the kind folders is named by its own kind: its parent
    /// is the data folder, which says nothing about what was refused, and the skip line finds
    /// the record by the tab's names.
    func testAFlatSnapshotRefusedForSizeIsNamedByItsKindNotTheDataFolder() throws {
        let file = data.appendingPathComponent("ea-results_20261117T120000.json")
        try Data(count: 3 * 1_048_576).write(to: file)
        XCTAssertNil(BoundedFile.readLogged(file, limit: 2 * 1_048_576, inside: data))
        XCTAssertEqual(
            BoundedFile.allSizeRefusals,
            [BoundedFile.SizeRefusal(kind: "ea-results", megabytes: 3, limitMegabytes: 2)])
        XCTAssertEqual(
            CoreDashboardError.noCachedData(names: ["ea-results", "ea_results"]).skipReason,
            "the ea-results snapshot is 3 MB, over the 2 MB this Mac reads; left out")
    }

    /// A tab that loads one of two spellings is told about the spelling the refused file carries.
    func testARefusedAliasFileIsRecordedUnderTheSpellingItCarries() throws {
        let newest = data.appendingPathComponent(
            "ea-definitions/ea-definitions_20261117T120000.json")
        try FileManager.default.createDirectory(at: newest, withIntermediateDirectories: true)
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(
            newest, kind: ["computer-extension-attributes", "ea-definitions"], inside: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["ea-definitions"])
        XCTAssertEqual(
            CoreDashboardError.noCachedData(names: ["ea-definitions"]).skipReason,
            "the ea-definitions snapshot was not read: not a regular file; left out")
    }

    /// The Jamf Pro workbook entry, not `reportSizeRefusals` by hand: with the only snapshot
    /// refused there is nothing to write, and the error that ends the run says why instead of
    /// asking for a collect that would write the same file again.
    func testTheWorkbookEntryNamesARefusedSnapshotInItsLogAndItsError() async throws {
        let newest = data.appendingPathComponent(
            "policy-status/policy-status_20261019T080000.json")
        try FileManager.default.createDirectory(at: newest, withIntermediateDirectories: true)
        // Only the tab that reads the refused file, so nothing else writes and the run ends.
        let config = try ConfigLoader.loadFromString("sheets: {only: [Policy Health]}")
        let engine = ReportEngine(
            config: config, dataDir: data, workspace: try WorkspaceID(validating: "refused"))
        let lines = Lines()
        let out = data.appendingPathComponent("refused.xlsx")
        do {
            _ = try await engine.generateReport(
                outputURL: out, locateJamfCLI: { nil }, onLine: lines.add)
            return XCTFail("no snapshot was readable, so there was nothing to write")
        } catch {
            let said = "the policy-status snapshot was not read: not a regular file"
            XCTAssertTrue(error.englishDescription.contains(said), error.englishDescription)
            XCTAssertFalse(error.englishDescription.contains("collect"), error.englishDescription)
            XCTAssertTrue(lines.all.contains { $0.hasPrefix("[warn] " + said) }, "\(lines.all)")
        }
        XCTAssertEqual(
            ReportEngineError.noCachedData(data, refused: BoundedFile.refusalSummary)
                .errorDescription,
            "No cached jamf-cli data could be read in \(data.path): the policy-status snapshot was "
                + "not read: not a regular file.")
        BoundedFile.resetSizeRefusals()
        XCTAssertEqual(
            ReportEngineError.noCachedData(data, refused: BoundedFile.refusalSummary)
                .errorDescription,
            "No cached jamf-cli data found in \(data.path). Run 'collect' first.")
    }

    /// The HTML entry names a refused snapshot in its log too; a snapshot over the limit is a
    /// sparse file here, so nothing large is written.
    func testTheHTMLEntryNamesARefusedSnapshotInItsLog() async throws {
        let folder = data.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let big = folder.appendingPathComponent("computers_20261019T080000.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(BoundedFile.inventoryLimit + 1))
        try handle.close()
        let lines = Lines()
        try await ReportEngine.generateHTML(
            config: ReportConfig(), dataDir: data,
            outputURL: data.appendingPathComponent("refused.html"),
            workspace: try WorkspaceID(validating: "refused"), locateJamfCLI: { nil },
            onLine: lines.add)
        XCTAssertTrue(
            lines.all.contains { $0.hasPrefix("[warn] the computers snapshot is ") },
            "\(lines.all)")
    }

    /// A snapshot folder's name is a peer's text: a line break in it cannot start a log line.
    func testASizeRefusalKindHasNoLineBreakFromTheFileName() throws {
        let file = data.appendingPathComponent(
            "ea-results/ea-results\n[warn] forged_20261117T120000.json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 3 * 1_048_576).write(to: file)
        XCTAssertNil(BoundedFile.readSnapshotLogged(file, limit: 2 * 1_048_576))
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["ea-results[warn] forged"])
        let lines = Lines()
        ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
        XCTAssertEqual(lines.all.count, 1)
        XCTAssertFalse(lines.all.joined().contains("\n"), "\(lines.all)")
    }

    /// The PDF builds the HTML report, whose appendix lists this run's refusals: it starts
    /// with none, as the workbook and the HTML report do.
    @MainActor
    func testGeneratePDFStartsWithNoRefusalFromAnEarlierReport() async throws {
        let file = data.appendingPathComponent("ea-results/ea-results_20261117T120000.json")
        try Data(count: 3 * 1_048_576).write(to: file)
        XCTAssertNil(BoundedFile.readSnapshotLogged(file, limit: 2 * 1_048_576))
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["ea-results"])
        let out = data.appendingPathComponent("report.pdf")
        try await ReportEngine.generatePDF(
            config: ReportConfig(), dataDir: data, outputURL: out, workspace: WorkspaceID("test"),
            limits: .patient)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
    }

    func testAMissingFileIsNotARefusal() {
        XCTAssertNil(BoundedFile.readSnapshotLogged(
            data.appendingPathComponent("ea-results/none.json"), limit: 10))
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
    }

    /// Their rows grow with the fleet, so they read under the inventory limit.
    func testThePerDeviceScanKindsUseTheInventoryLimit() {
        for kind in ["ddm-device-status", "mdm-command-health", "school-device-detail"] {
            XCTAssertEqual(BoundedFile.limit(forKind: kind), BoundedFile.inventoryLimit, kind)
        }
        XCTAssertEqual(BoundedFile.limit(forKind: "policies"), BoundedFile.snapshotLimit)
    }
}
