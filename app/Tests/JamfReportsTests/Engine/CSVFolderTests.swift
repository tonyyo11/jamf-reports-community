import Foundation
import os
import XCTest
import ZIPFoundation
@testable import JamfReports

/// The CSV folder: one CSV per workbook tab beside the workbook, serialized from the cells the
/// tabs' writers put on the `Workbook`. The workbook file is the reference: every CSV must hold
/// the rows its tab holds in the `.xlsx`.
final class CSVFolderTests: XCTestCase {

    // MARK: - CSV rows equal workbook rows, per tab family

    func testTheJamfCLITabsAndEATabsHoldTheSameRowsInTheCSVsAsInTheWorkbook() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(
                ["overview", "security", "patch-status", "policy-status", "computers-list",
                 "computer-extension-attributes", "ea-results", "classic-computer-groups",
                 "mobile-devices-list"], in: scratch)
            let config = try ConfigLoader.loadFromString("""
            custom_eas:
              - {name: FileVault, column: "FileVault 2 - Status", type: boolean, true_value: Encrypted}
            """)
            let out = scratch.appendingPathComponent("out/report.xlsx")
            try await ReportEngine(config: config, dataDir: dataDir).generate(
                outputURL: out, csvFolder: true, locateJamfCLI: { nil })

            let tabs = try XLSXReader.tabs(of: out)
            XCTAssertGreaterThan(tabs.count, 4, "the fixture writes several tab families")
            try assertFolderMatches(tabs, folder: folder(of: out))
            XCTAssertEqual(
                Set(["Cover", "Fleet Overview", "Patch Compliance", "EA Warnings"]).subtracting(tabs.map(\.name)), [],
                "\(tabs.map(\.name))")
        }
    }

    func testTheEATabsPercentCellsReadAsTheWorkbookShowsThem() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData([], in: scratch)
            let eaDir = dataDir.appendingPathComponent("ea-results", isDirectory: true)
            try FileManager.default.createDirectory(at: eaDir, withIntermediateDirectories: true)
            let rows = (1...4).map { n in
                ["definition_id": "1", "device": "Mac-\(n)", "ea_name": "FV",
                 "value": n == 1 ? "Off" : "Encrypted"]
            }
            try JSONSerialization.data(withJSONObject: rows)
                .write(to: eaDir.appendingPathComponent("ea-results_20261004T100000.json"))
            let config = try ConfigLoader.loadFromString("""
            custom_eas:
              - {name: FileVault, column: FV, type: boolean, true_value: Encrypted}
            """)
            let out = scratch.appendingPathComponent("out/report.xlsx")
            try await ReportEngine(config: config, dataDir: dataDir).generate(
                outputURL: out, csvFolder: true, locateJamfCLI: { nil })

            let csv = try String(
                contentsOf: folder(of: out).appendingPathComponent("FileVault.csv"),
                encoding: .utf8)
            XCTAssertTrue(csv.contains("75.0%"), csv)
            try assertFolderMatches(try XLSXReader.tabs(of: out), folder: folder(of: out))
        }
    }

    /// `output.keep_latest_runs` applies to a School workbook, as to a Jamf Pro one.
    func testAJamfSchoolRunRotatesOlderWorkbooks() async throws {
        try await withScratch { scratch in
            let workspace = scratch.appendingPathComponent("district", isDirectory: true)
            let dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
            try SchoolRows.write(
                [SchoolRows.row("school-dep-devices", 1)],
                kind: "school-dep-devices", into: dataDir)
            let reports = workspace.appendingPathComponent("Generated Reports", isDirectory: true)
            try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
            let old = reports.appendingPathComponent("report_district_2026-01-01_090000.xlsx")
            try Data("old".utf8).write(to: old)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                ofItemAtPath: old.path)
            let config = try ConfigLoader.loadFromString("""
            output:
              archive_enabled: true
              keep_latest_runs: 1
            """)
            _ = try await ReportEngine.schoolGenerateReport(
                config: config, dataDir: dataDir,
                outputURL: reports.appendingPathComponent("report_district_2026-11-01_090000.xlsx"),
                workspace: try WorkspaceID(validating: "district"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: reports.appendingPathComponent(
                    "report_district_2026-11-01_090000.xlsx").path))
        }
    }

    func testTheJamfSchoolTabsHoldTheSameRows() async throws {
        try await withScratch { scratch in
            let dataDir = scratch.appendingPathComponent("jamf-cli-data", isDirectory: true)
            try SchoolRows.write(
                [SchoolRows.row("school-dep-devices", 1), SchoolRows.row("school-dep-devices", 2)],
                kind: "school-dep-devices", into: dataDir)
            // iBeacon keys were never captured from jamf-cli, so SchoolRows has no shape for them.
            try SchoolRows.write([
                ["id": 1, "name": "Library Front Desk",
                 "uuid": "B9407F30-F5F8-466E-AFF9-25556B57FE6D", "major": 100, "minor": 1,
                 "description": "Beacon at the library entrance"],
                ["id": 2, "name": "Cafeteria", "uuid": "B9407F30-F5F8-466E-AFF9-25556B57FE6D",
                 "major": 100, "minor": 2, "description": ""],
            ], kind: "school-ibeacons", into: dataDir)
            let out = scratch.appendingPathComponent("out/school.xlsx")
            try await ReportEngine.schoolGenerate(
                config: ReportConfig(), dataDir: dataDir, outputURL: out, csvFolder: true)

            let tabs = try XLSXReader.tabs(of: out)
            XCTAssertEqual(tabs.map(\.name), ["DEP Devices", "iBeacons"])
            try assertFolderMatches(tabs, folder: folder(of: out))
        }
    }

    // MARK: - The formula guard

    func testEveryCellStartingWithAFormulaCharacterGetsOneTabPrefix() throws {
        let workbook = Workbook()
        let sheet = workbook.addSheet("Guard")
        let hostile = ["=SUM(A1)", "+1", "-1+1", "-1e9", "@x", "\tx", "\rx", "\r\nx"]
        for (index, value) in hostile.enumerated() { sheet.write(value, row: index, col: 0) }
        sheet.write("plain", row: 8, col: 0)
        sheet.write("a,b", row: 9, col: 0)
        sheet.write("say \"hi\"", row: 10, col: 0)
        sheet.write("two\nlines", row: 11, col: 0)
        sheet.write("-5", row: 12, col: 0)
        let folder = scratchURL("guard_csv")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try workbook.writeCSVFolder(to: folder)

        let rows = Self.parseCSV(try String(
            contentsOf: folder.appendingPathComponent("Guard.csv"), encoding: .utf8))
        XCTAssertEqual(rows.map { $0[0] }, hostile.map { "\t" + $0 } + [
            "plain", "a,b", "say \"hi\"", "two\nlines", "-5"])
    }

    func testTheCSVAndTheCSVExportsShareOneGuard() {
        for value in ["=1", "+1", "-1", "-1+1", "@a", "\ta", "\ra", "\r\na", "plain", ""] {
            XCTAssertEqual(StaleDeviceService.formulaGuarded(value),
                           StaleDeviceService.csvField(value).replacingOccurrences(
                               of: "\"", with: ""),
                           value.debugDescription)
        }
    }

    // MARK: - Sheet settings and names

    func testSheetsSkipAndOnlyDecideWhichCSVsAreWritten() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview", "security"], in: scratch)
            func files(_ yaml: String) async throws -> [String] {
                let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
                try await ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
                    .generate(outputURL: out, csvFolder: true, locateJamfCLI: { nil })
                return try names(in: folder(of: out))
            }
            let all = try await files("columns: {}\n")
            XCTAssertTrue(all.contains("Fleet Overview.csv"), "\(all)")
            let skipped = try await files("sheets:\n  skip: [fleet overview]\n")
            XCTAssertEqual(skipped, all.filter { $0 != "Fleet Overview.csv" })
            let only = try await files("sheets:\n  only: [Cover, Fleet Overview]\n")
            XCTAssertEqual(only, ["Cover.csv", "Fleet Overview.csv"])
        }
    }

    func testATabNameBecomesAVisibleFileNameInsideTheFolder() throws {
        let workbook = Workbook()
        workbook.addSheet(".hidden %20 tab").write("x", row: 0, col: 0)
        let folder = scratchURL("names_csv")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try workbook.writeCSVFolder(to: folder)
        let written = try names(in: folder)
        XCTAssertEqual(written.count, 1)
        XCTAssertFalse(try XCTUnwrap(written.first).hasPrefix("."), "\(written)")
        XCTAssertTrue(try XCTUnwrap(written.first).hasSuffix(".csv"))
    }

    func testATabWithOnlyImagesWritesNoFile() throws {
        let workbook = Workbook()
        workbook.addSheet("Charts")
            .insertImage(row: 0, col: 0, data: Data([1]), filename: "a.png", description: "a")
        workbook.addSheet("Data").write("x", row: 0, col: 0)
        let folder = scratchURL("images_csv")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        XCTAssertEqual(try workbook.writeCSVFolder(to: folder), 1)
        XCTAssertEqual(try names(in: folder), ["Data.csv"])
    }

    // MARK: - When the folder is written

    func testTheConfigKeyWritesTheFolderAndAbsentOrMistypedDoesNot() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview"], in: scratch)
            func run(_ yaml: String, csvFolder: Bool = false) async throws -> URL {
                let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
                try await ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
                    .generate(outputURL: out, csvFolder: csvFolder, locateJamfCLI: { nil })
                return out
            }
            let on = try await run("output:\n  csv_folder: true\n")
            XCTAssertEqual(
                folder(of: on).lastPathComponent, "report_csv", "named as the workbook is")
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder(of: on).path))

            for yaml in ["columns: {}\n", "output:\n  csv_folder: false\n",
                         "output:\n  csv_folder: maybe\n"] {
                let out = try await run(yaml)
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder(of: out).path), yaml)
                XCTAssertTrue(FileManager.default.fileExists(atPath: out.path), yaml)
            }
            let asked = try await run("output:\n  csv_folder: false\n", csvFolder: true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder(of: asked).path))
        }
    }

    func testAMistypedKeyStillLoadsAndTheDoctorNamesIt() throws {
        let config = try ConfigLoader.loadFromString("output:\n  csv_folder: maybe\n")
        XCTAssertFalse(config.output?.writesCSVFolder ?? true)
        let rows = ConfigDoctorService.fileReadBooleanRows(["output": ["csv_folder": "maybe"]])
        XCTAssertEqual(rows.map(\.id), ["config.value.output.csv_folder"])
        XCTAssertTrue(ConfigSchema.unknownKeys(in: ["output": ["csv_folder": true]]).isEmpty)
    }

    func testARerunReplacesTheFolderWholeAndLeavesNoStagingFolder() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview"], in: scratch)
            let out = scratch.appendingPathComponent("out/report.xlsx")
            let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
            try await engine.generate(outputURL: out, csvFolder: true, locateJamfCLI: { nil })
            let stale = folder(of: out).appendingPathComponent("Old tab.csv")
            try "old".write(to: stale, atomically: true, encoding: .utf8)

            let trashed = scratch.appendingPathComponent("trashed", isDirectory: true)
            try await Workbook.$trash.withValue({
                try FileManager.default.moveItem(at: $0, to: trashed)
            }) {
                try await engine.generate(outputURL: out, csvFolder: true, locateJamfCLI: { nil })
            }
            XCTAssertTrue(try names(in: trashed).contains("Old tab.csv"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
            let beside = try FileManager.default.contentsOfDirectory(
                atPath: out.deletingLastPathComponent().path)
            XCTAssertFalse(beside.contains { $0.contains(".tmp-") }, "\(beside)")
        }
    }

    func testAPersonsOwnFolderAtTheNameIsNeverReplaced() throws {
        let workbook = Workbook()
        workbook.addSheet("Data").write("x", row: 0, col: 0)
        let folder = scratchURL("Q3_csv")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mine = folder.appendingPathComponent("notes.txt")
        try "keep me".write(to: mine, atomically: true, encoding: .utf8)

        // Not by way of the Trash either: it is not a folder a run wrote.
        try Workbook.$trash.withValue({ XCTFail("moved \($0.lastPathComponent) to the Trash") }) {
            XCTAssertThrowsError(try workbook.writeCSVFolder(to: folder)) { error in
                XCTAssertTrue(
                    "\(error.localizedDescription)".contains("move it aside"), "\(error)")
            }
        }
        XCTAssertEqual(try String(contentsOf: mine, encoding: .utf8), "keep me")
        let beside = try FileManager.default.contentsOfDirectory(
            atPath: folder.deletingLastPathComponent().path)
        XCTAssertFalse(beside.contains { $0.contains(".tmp-") }, "\(beside)")

        // A subfolder or a link inside also marks it as not ours; only CSVs and .DS_Store pass.
        try FileManager.default.removeItem(at: mine)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("sub.csv"), withIntermediateDirectories: false)
        XCTAssertFalse(Workbook.holdsOnlyCSVFiles(folder))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("sub.csv"))
        try "a".write(to: folder.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try "a".write(to: folder.appendingPathComponent("Old.csv"), atomically: true, encoding: .utf8)
        XCTAssertTrue(Workbook.holdsOnlyCSVFiles(folder))
    }

    // MARK: - The folder a run replaces

    /// Writes a workbook with `tabs` and its folder, as a run that reuses a file name does.
    private func rerun(_ tabs: [String], at workbookURL: URL, _ lines: Lines = Lines()) -> URL? {
        let workbook = Workbook()
        for tab in tabs { workbook.addSheet(tab).write("new", row: 0, col: 0) }
        return ReportEngine.writeCSVFolder(
            of: workbook, besideWorkbook: workbookURL, requested: true, config: ReportConfig(),
            onLine: lines.add)
    }

    /// A stand-in for the Trash: a folder beside the reports, `<n>-<name>` for each folder put in.
    private func withTrash(_ body: (_ report: URL, _ trash: URL) throws -> Void) throws {
        let scratch = scratchURL("x").deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let trash = scratch.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Workbook.$trash.withValue({ url in
            let count = try FileManager.default.contentsOfDirectory(atPath: trash.path).count
            try FileManager.default.moveItem(
                at: url, to: trash.appendingPathComponent("\(count)-\(url.lastPathComponent)"))
        }) { try body(scratch.appendingPathComponent("report.xlsx"), trash) }
    }

    /// A person's CSV beside the tabs' is not lost with the folder a run replaces: the whole
    /// folder goes to the Trash, and the log names it and the file.
    func testAPersonsCSVInAReplacedFolderIsInTheTrashNotGone() throws {
        try withTrash { report, trash in
            let folder = try XCTUnwrap(rerun(["Data"], at: report))
            try "mine".write(
                to: folder.appendingPathComponent("mine.csv"), atomically: true, encoding: .utf8)
            let lines = Lines()
            XCTAssertEqual(rerun(["Data"], at: report, lines), folder)
            XCTAssertEqual(try names(in: trash), ["0-report_csv"])
            let old = trash.appendingPathComponent("0-report_csv")
            XCTAssertEqual(
                try? String(contentsOf: old.appendingPathComponent("mine.csv"), encoding: .utf8),
                "mine")
            XCTAssertEqual(try names(in: folder), ["Data.csv"])
            let told = lines.all.filter { $0.contains("Trash") }
            XCTAssertEqual(told.count, 1, "\(lines.all)")
            XCTAssertTrue(told.first?.contains("report_csv") == true, "\(told)")
            XCTAssertTrue(told.first?.contains("mine.csv") == true, "\(told)")
            XCTAssertFalse(told.first?.contains("Data.csv") == true, "\(told)")
        }
    }

    func testATabRemovedSinceSendsTheOldFolderToTheTrashOnce() throws {
        try withTrash { report, trash in
            _ = rerun(["Data", "Old tab"], at: report)
            for _ in 0..<2 { XCTAssertNotNil(rerun(["Data"], at: report)) }
            XCTAssertEqual(try names(in: trash), ["0-report_csv"])
            XCTAssertEqual(
                try names(in: trash.appendingPathComponent("0-report_csv")),
                ["Data.csv", "Old tab.csv"])
        }
    }

    /// Nothing is lost when the new folder has every name, by the volume's own reading of a name;
    /// Finder's file is nobody's.
    func testAFolderWithTheSameNamesIsReplacedWithNothingInTheTrash() throws {
        try withTrash { report, trash in
            let folder = try XCTUnwrap(rerun(["Data", "New tab"], at: report))
            // On a volume that tells them apart, only the old folder has the other name.
            let oneName = FileManager.isRegularFile(folder.appendingPathComponent("DATA.CSV"))
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent("Data.csv"),
                to: folder.appendingPathComponent("DATA.CSV"))
            try "x".write(
                to: folder.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
            let lines = Lines()
            XCTAssertNotNil(rerun(["Data", "New tab", "Third"], at: report, lines))
            XCTAssertEqual(try names(in: folder), ["Data.csv", "New tab.csv", "Third.csv"])
            XCTAssertEqual(try names(in: trash), oneName ? [] : ["0-report_csv"])
            XCTAssertEqual(
                lines.all.contains { $0.contains("Trash") }, !oneName, "\(lines.all)")
        }
    }

    /// A volume with no Trash: the old folder stays as it is with one warning, never deleted.
    func testAFolderThatCannotGoToTheTrashIsLeftWhereItIs() throws {
        try withTrash { report, trash in
            let folder = try XCTUnwrap(rerun(["Data"], at: report))
            try "mine".write(
                to: folder.appendingPathComponent("mine.csv"), atomically: true, encoding: .utf8)
            try "old".write(
                to: folder.appendingPathComponent("Data.csv"), atomically: true, encoding: .utf8)
            let lines = Lines()
            Workbook.$trash.withValue({ _ in throw CocoaError(.featureUnsupported) }) {
                XCTAssertNil(rerun(["Data"], at: report, lines))
            }
            XCTAssertEqual(try names(in: folder), ["Data.csv", "mine.csv"])
            XCTAssertEqual(
                try String(contentsOf: folder.appendingPathComponent("Data.csv"), encoding: .utf8),
                "old")
            XCTAssertEqual(lines.all.count, 1, "\(lines.all)")
            let line = lines.all.first ?? ""
            XCTAssertTrue(line.hasPrefix(ReportEngine.csvFolderFailureMarker), line)
            XCTAssertTrue(line.contains("mine.csv") && line.contains("Trash"), line)
            let beside = try names(in: folder.deletingLastPathComponent())
            XCTAssertFalse(beside.contains { $0.contains(".tmp-") }, "\(beside)")
        }
    }

    /// Another Mac puts a folder with a file of its own there once the old one is in the Trash.
    func testAFileThatComesInBeforeTheSwapIsNotLost() throws {
        try withTrash { report, trash in
            let folder = try XCTUnwrap(rerun(["Data", "Old tab"], at: report))
            let late = folder.appendingPathComponent("late.csv")
            let lines = Lines()
            Workbook.$trash.withValue({ url in
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent("old"))
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: false)
                try "late".write(to: late, atomically: true, encoding: .utf8)
            }) { XCTAssertNil(rerun(["Data"], at: report, lines)) }
            XCTAssertEqual(try String(contentsOf: late, encoding: .utf8), "late")
            XCTAssertEqual(try names(in: folder), ["late.csv"])
            XCTAssertTrue(
                lines.all.last?.hasPrefix(ReportEngine.csvFolderFailureMarker) == true,
                "\(lines.all)")
        }
    }

    /// The archive's folder of the run's name, holding `files`, and the run's own folder.
    private func withArchive(
        holding files: [String], _ body: (_ folder: URL, _ held: URL, _ trash: URL) throws -> Void
    ) throws {
        try withTrash { report, trash in
            let folder = try XCTUnwrap(rerun(["Data"], at: report))
            let held = trash.deletingLastPathComponent()
                .appendingPathComponent("archive/\(folder.lastPathComponent)", isDirectory: true)
            try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
            for name in files {
                try "old".write(
                    to: held.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            try body(folder, held, trash)
        }
    }

    private func archive(_ folder: URL, to held: URL, _ lines: Lines = Lines()) -> Bool {
        ReportEngine.moveToArchive(
            folder, archiveDir: held.deletingLastPathComponent(), onLine: lines.add)
    }

    /// A link at the run's name to the archive's own folder "has" every file of it; one to an
    /// empty folder has none, and would send the archive's folder to the Trash for a link.
    func testALinkInTheReportsFolderDoesNotCostTheArchiveItsFolder() throws {
        for ownFolder in [true, false] {
            try withArchive(holding: ["Data.csv", "mine.csv"]) { folder, held, trash in
                let empty = trash.deletingLastPathComponent().appendingPathComponent("empty")
                try FileManager.default.createDirectory(
                    at: empty, withIntermediateDirectories: true)
                try FileManager.default.removeItem(at: folder)
                try FileManager.default.createSymbolicLink(
                    at: folder, withDestinationURL: ownFolder ? held : empty)
                let lines = Lines()
                XCTAssertFalse(archive(folder, to: held, lines))
                XCTAssertTrue(AtomicInstall.isRealFolder(held))
                XCTAssertEqual(try names(in: held), ["Data.csv", "mine.csv"])
                XCTAssertEqual(try names(in: trash), [])
                XCTAssertEqual(lines.all.count, 1, "\(lines.all)")
            }
        }
    }

    /// After the swap a link at the new folder's place answers for no file.
    func testALinkHasNoneOfTheFilesOfAFolder() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, trash in
            XCTAssertNil(Workbook.reasonToKeep(held, against: folder))
            let link = trash.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
            XCTAssertNotNil(Workbook.reasonToKeep(held, against: link))
        }
    }

    func testAFolderNamedLikeATabInTheArchiveIsInTheTrashNotGone() throws {
        try withArchive(holding: []) { folder, held, trash in
            let inner = held.appendingPathComponent("Data.csv", isDirectory: true)
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try "mine".write(
                to: inner.appendingPathComponent("mine.txt"), atomically: true, encoding: .utf8)
            XCTAssertTrue(archive(folder, to: held))
            XCTAssertEqual(
                try names(in: trash.appendingPathComponent("0-report_csv/Data.csv")), ["mine.txt"])
            XCTAssertTrue(FileManager.isRegularFile(held.appendingPathComponent("Data.csv")))
        }
    }

    /// Another Mac makes the archive's folder again once the old one is in the Trash.
    func testAFolderThatComesBackInTheArchiveIsLeftThere() throws {
        try withArchive(holding: ["Data.csv", "mine.csv"]) { folder, held, trash in
            let late = held.appendingPathComponent("late.csv")
            Workbook.$trash.withValue({ url in
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent("old"))
                try FileManager.default.createDirectory(
                    at: held, withIntermediateDirectories: false)
                try "late".write(to: late, atomically: true, encoding: .utf8)
            }) { XCTAssertFalse(archive(folder, to: held)) }
            XCTAssertEqual(try names(in: held), ["late.csv"])
            XCTAssertEqual(try names(in: folder), ["Data.csv"])
        }
    }

    /// A copy that stops half way changes nothing, hidden names in the archive included.
    func testACopyThatStopsHalfWayLeavesBothFoldersAsTheyWere() throws {
        try withArchive(holding: ["Data.csv", "mine.csv"]) { folder, held, trash in
            XCTAssertThrowsError(try ReportEngine.archiveFolder(folder, as: held, onLine: nil) {
                try FileManager.default.copyItem(at: $0, to: $1)
                throw CocoaError(.fileWriteOutOfSpace)
            })
            XCTAssertEqual(try names(in: held.deletingLastPathComponent()), ["report_csv"])
            XCTAssertEqual(try names(in: held), ["Data.csv", "mine.csv"])
            XCTAssertEqual(try names(in: folder), ["Data.csv"])
            XCTAssertEqual(try names(in: trash), [])
        }
    }

    /// The copy of a folder that is read only is read only too, and would then stay in the archive
    /// under its hidden name, where nothing sweeps.
    func testACopyOfAReadOnlyFolderThatIsNotArchivedDoesNotStay() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            chmod(folder.path, 0o500)
            defer { chmod(folder.path, 0o700) }
            try XCTSkipIf(
                FileManager.default.isWritableFile(atPath: folder.path), "stayed writable")
            let lines = Lines()
            XCTAssertThrowsError(try ReportEngine.archiveFolder(
                folder, as: held, onLine: lines.add) {
                    try FileManager.default.copyItem(at: $0, to: $1)
                    chmod($0.path, 0o700)
                    let file = $0.appendingPathComponent("Data.csv")
                    try "theirs".write(to: file, atomically: true, encoding: .utf8)
                    chmod($0.path, 0o500)
                }) {
                    guard case Workbook.CSVFolderError.changedMeanwhile = $0 else {
                        return XCTFail("\($0)")
                    }
                }
            XCTAssertEqual(try names(in: held.deletingLastPathComponent()), ["report_csv"])
            XCTAssertEqual(lines.all, [])
        }
    }

    /// A copy with a locked file in it cannot be removed: the log says where it is, without the
    /// file's name, and the reason the folder was not archived stays the one that is thrown.
    func testACopyThatCannotBeRemovedFromTheArchiveIsSaid() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            let lines = Lines()
            var copy: URL?
            defer { if let copy { chflags(copy.appendingPathComponent("Data.csv").path, 0) } }
            XCTAssertThrowsError(try ReportEngine.archiveFolder(
                folder, as: held, onLine: lines.add) {
                    try FileManager.default.copyItem(at: $0, to: $1)
                    copy = $1
                    let file = $1.appendingPathComponent("Data.csv").path
                    XCTAssertEqual(chflags(file, UInt32(UF_IMMUTABLE)), 0)
                    throw CocoaError(.fileWriteOutOfSpace)
                }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace) }
            let hidden = try XCTUnwrap(copy).lastPathComponent
            XCTAssertTrue(AtomicInstall.isEntry(try XCTUnwrap(copy)))
            XCTAssertEqual(lines.all.count, 1, "\(lines.all)")
            XCTAssertTrue(lines.all.first?.contains(hidden) == true, "\(lines.all)")
            XCTAssertTrue(lines.all.first?.hasPrefix("[warn] ") == true, "\(lines.all)")
            XCTAssertFalse(lines.all.contains { $0.contains("Data.csv") }, "\(lines.all)")
        }
    }

    /// Nothing is said of a copy that was never made.
    func testACopyThatWasNeverMadeIsNotSaidToBeLeft() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            let lines = Lines()
            XCTAssertThrowsError(try ReportEngine.archiveFolder(
                folder, as: held, onLine: lines.add) { _, _ in
                    throw CocoaError(.fileWriteOutOfSpace)
                })
            XCTAssertEqual(lines.all, [])
        }
    }

    /// The archived copy of a read-only folder gets its owner's write permission and no other
    /// change: a team that shares the archive can still read it, and nobody else.
    func testTheArchiveKeepsAFoldersModeButForItsOwnersWriting() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            chmod(folder.path, 0o550)
            defer { chmod(folder.path, 0o700) }
            XCTAssertTrue(archive(folder, to: held))
            var info = stat()
            XCTAssertEqual(lstat(held.path, &info), 0)
            XCTAssertEqual(info.st_mode & 0o7777, 0o750)
        }
    }

    /// A link in the folder's place that nothing can remove: its place is returned, so the run log
    /// names it.
    func testAReplacedLinkThatCannotBeRemovedIsSaid() throws {
        try withArchive(holding: []) { folder, held, _ in
            let old = AtomicInstall.stagedURL(for: held)
            try FileManager.default.createSymbolicLink(at: old, withDestinationURL: folder)
            XCTAssertEqual(lchflags(old.path, UInt32(UF_IMMUTABLE)), 0)
            defer { lchflags(old.path, 0) }
            let kept = AtomicInstall.removeReplaced(old, by: held) { _, _ in nil }
            XCTAssertEqual(kept?.place, old)
            XCTAssertEqual(kept?.why.contains("NSPOSIXErrorDomain 1"), true, kept?.why ?? "")
            lchflags(old.path, 0)
            XCTAssertNil(AtomicInstall.removeReplaced(old, by: held) { _, _ in nil })
            XCTAssertFalse(AtomicInstall.isEntry(old))
            XCTAssertEqual(try names(in: folder), ["Data.csv"])
        }
    }

    /// A share can fail the one look at the folder that was replaced: it is then not taken for a
    /// link or a file, and nothing in it is lost.
    func testAReplacedFolderAShareDidNotShowIsKept() throws {
        try withReplacement(old: ["Data.csv", "late.csv"]) { staged, final, _ in
            let kept = AtomicInstall.removeReplaced(
                final, by: staged, isFolder: { _ in false }) { _, _ in nil }
            XCTAssertEqual(kept?.place, final)
            XCTAssertEqual(try names(in: final), ["Data.csv", "late.csv"])
        }
    }

    /// Another Mac writes `file` again at the length it had, a minute on, or with its old time.
    private static func writeAgain(_ file: URL, keepingItsTime: Bool = false) throws {
        var info = stat()
        if lstat(file.path, &info) == 0 {
            XCTAssertEqual(info.st_size, 4, "the length of what a tab holds")
        } else {
            info.st_mtimespec.tv_sec = time(nil)
        }
        try "abc\n".write(to: file, atomically: false, encoding: .utf8)
        if !keepingItsTime { info.st_mtimespec.tv_sec += 60 }
        let times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), info.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, file.path, times, 0), 0)
    }

    /// The rename, with `first` run on the paths before it and `after` once it is done.
    private func renaming(
        before first: @escaping @Sendable (String, String) -> Void = { _, _ in },
        after: @escaping @Sendable (String, String) -> Int32
    ) -> @Sendable (String, String) -> Int32 {
        { from, to in
            first(from, to)
            guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else { return errno }
            return after(from, to)
        }
    }

    /// The run's folder is the only copy when the archive's was removed or lost a file since, and
    /// so is a file in it that was written again, whatever its length and time say.
    func testAFolderTheArchiveDoesNotHaveWholeIsNotRemoved() throws {
        let cases: [(why: String, change: @Sendable (URL, URL) throws -> Void)] = [
            ("the other could not be seen", { _, held in
                try FileManager.default.removeItem(at: held)
            }),
            ("it holds a file the other does not", { _, held in
                try FileManager.default.removeItem(at: held.appendingPathComponent("Data.csv"))
            }),
            ("a file in it could not be matched with its copy", { folder, _ in
                try Self.writeAgain(folder.appendingPathComponent("Data.csv"), keepingItsTime: true)
            })
        ]
        for (why, change) in cases {
            try withArchive(holding: ["Data.csv"]) { folder, held, _ in
                let lines = Lines()
                AtomicInstall.$renameExclusive.withValue(renaming(before: { from, _ in
                    if from == folder.path { try? change(folder, held) }
                }, after: { _, _ in 0 })) { XCTAssertTrue(archive(folder, to: held, lines)) }
                XCTAssertEqual(try? names(in: folder), ["Data.csv"], why)
                XCTAssertEqual(lines.all.count, 1, "\(lines.all)")
                XCTAssertTrue(
                    lines.all.last?.contains("still in the report folder: \(why)") == true,
                    "\(lines.all)")
            }
        }
    }

    /// A share moves the run's folder to its last name and reports an error: it is archived, so it
    /// goes, and does not stay under a name nobody was told.
    func testAnArchivedFolderThatMovedWithAnErrorIsRemoved() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            let lines = Lines()
            AtomicInstall.$renameExclusive.withValue(renaming(after: { from, _ in
                from == folder.path ? EIO : 0
            })) { XCTAssertTrue(archive(folder, to: held, lines)) }
            XCTAssertEqual(
                try names(in: folder.deletingLastPathComponent())
                    .filter { $0.contains("_csv") }, [])
            XCTAssertEqual(lines.all, [])
        }
    }

    /// Another Mac puts a folder at the name meanwhile, so the run's cannot go back: theirs is
    /// left as it is, and the line says where the run's is and both reasons.
    func testAnArchivedFolderThatCannotGoBackIsSaid() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            let lines = Lines()
            try ReportEngine.archiveFolder(
                folder, as: held, onLine: lines.add, remove: { url, names in
                    Self.addLate(to: url)
                    mkdir(folder.path, 0o700)
                    try AtomicInstall.removeFolder(url, holding: names)
                })
            XCTAssertEqual(try names(in: folder), [])
            let kept = try XCTUnwrap(try names(in: folder.deletingLastPathComponent())
                .first { $0.hasPrefix("report_csv.recovered-") })
            let line = lines.all.last ?? ""
            for part in ["is in the report folder as \(kept): a file came in while it was removed",
                         "could not be put back under its name", "NSPOSIXErrorDomain 17"] {
                XCTAssertTrue(line.contains(part), line)
            }
        }
    }

    /// What a replaced folder leaves is said by the run and by the archive step, with the folder
    /// it is in: one that got a file on its way out, and one that can neither go nor go back.
    func testARunAndTheArchiveSayWhereAFolderWasKept() throws {
        for refused in [false, true] {
            try withArchive(holding: ["Data.csv"]) { folder, held, _ in
                for final in [folder, held] {
                    let lines = Lines()
                    AtomicInstall.$renameExclusive.withValue({ from, to in
                        if refused, to == final.path { return EIO }
                        let error = renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                        if from == final.path { Self.addLate(to: URL(fileURLWithPath: to)) }
                        return error
                    }) {
                        if final == folder {
                            _ = rerun(["Data"], at: folder.deletingLastPathComponent()
                                .appendingPathComponent("report.xlsx"), lines)
                        } else {
                            _ = archive(folder, to: held, lines)
                        }
                    }
                    let kept = try XCTUnwrap(try names(in: final.deletingLastPathComponent())
                        .first { $0.hasPrefix("report_csv.recovered-") })
                    let line = try XCTUnwrap(lines.all.first { $0.contains("kept as \(kept): ") },
                                             "\(lines.all)")
                    XCTAssertTrue(line.hasPrefix("[warn] "), line)
                    XCTAssertEqual(line.contains("in the archive folder"), final == held, line)
                    XCTAssertEqual(line.contains("could not be put in its place"), refused, line)
                    if refused, final == folder { _ = rerun(["Data"], at: folder
                        .deletingLastPathComponent().appendingPathComponent("report.xlsx")) }
                }
            }
        }
    }

    /// A person's file, not a folder, that has the folder's name is not removed unsaid.
    func testAFileAtTheFoldersNameIsKept() throws {
        try withArchive(holding: []) { folder, held, _ in
            for final in [folder, held] {
                try FileManager.default.removeItem(at: final)
                try "mine".write(to: final, atomically: true, encoding: .utf8)
                let lines = Lines()
                if final == folder {
                    _ = rerun(["Data"], at: folder.deletingLastPathComponent()
                        .appendingPathComponent("report.xlsx"), lines)
                } else {
                    XCTAssertTrue(archive(folder, to: held, lines))
                }
                let parent = final.deletingLastPathComponent()
                let mine = try names(in: parent).filter {
                    (try? String(contentsOf: parent.appendingPathComponent($0), encoding: .utf8))
                        == "mine"
                }
                XCTAssertEqual(mine.count, 1, final.path)
                XCTAssertTrue(
                    lines.all.contains { $0.contains(mine.first ?? "none") }, "\(lines.all)")
            }
        }
    }

    /// Another Mac adds a file to the run's folder, or writes one again, while it is copied: the
    /// copy may be of neither state, so nothing changes.
    func testAFolderThatChangesDuringTheCopyIsNotArchived() throws {
        for name in ["late.csv", "Data.csv"] {
            try withArchive(holding: ["Data.csv", "mine.csv"]) { folder, held, trash in
                let file = folder.appendingPathComponent(name)
                XCTAssertThrowsError(try ReportEngine.archiveFolder(folder, as: held, onLine: nil) {
                    try FileManager.default.copyItem(at: $0, to: $1)
                    try Self.writeAgain(file)
                })
                XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "abc\n")
                XCTAssertEqual(try names(in: held), ["Data.csv", "mine.csv"])
                XCTAssertEqual(try names(in: held.deletingLastPathComponent()), ["report_csv"])
                XCTAssertEqual(try names(in: trash), [])
            }
        }
    }

    /// The same once the copy is whole, while the archive's folder goes to the Trash.
    func testAFileWrittenAgainBeforeTheRemovalIsNotLost() throws {
        try withArchive(holding: ["mine.csv"]) { folder, held, _ in
            let file = folder.appendingPathComponent("Data.csv")
            let lines = Lines()
            try ReportEngine.archiveFolder(folder, as: held, onLine: { line in
                lines.add(line)
                guard line.text.contains("to the Trash") else { return }
                try? Self.writeAgain(file)
            })
            XCTAssertEqual(try? String(contentsOf: file, encoding: .utf8), "abc\n")
            XCTAssertEqual(try names(in: held), ["Data.csv"])
            XCTAssertTrue(
                lines.all.last?.contains("folder: it changed after it was copied.") == true,
                "\(lines.all)")
        }
    }

    /// A file that comes in between the last look and the removal is not in what is removed.
    func testAFileThatComesInAtTheRemovalIsNotLost() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            let late = folder.appendingPathComponent("late.csv")
            try ReportEngine.archiveFolder(folder, as: held, onLine: nil, remove: { url, _ in
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true)
                try "late".write(to: late, atomically: true, encoding: .utf8)
                try FileManager.default.removeItem(at: url)
            })
            XCTAssertEqual(try? String(contentsOf: late, encoding: .utf8), "late")
            XCTAssertEqual(try names(in: held), ["Data.csv"])
        }
    }

    /// The same from a writer that had the folder open, so it writes to it under any name.
    func testAFileWrittenIntoTheFolderBeingRemovedIsNotLost() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, _ in
            let lines = Lines()
            try ReportEngine.archiveFolder(
                folder, as: held, onLine: lines.add, remove: { url, names in
                    try "late".write(
                        to: url.appendingPathComponent("late.csv"), atomically: true,
                        encoding: .utf8)
                    try AtomicInstall.removeFolder(url, holding: names)
                })
            let late = folder.appendingPathComponent("late.csv")
            XCTAssertEqual(try? String(contentsOf: late, encoding: .utf8), "late")
            XCTAssertTrue(
                lines.all.last?.contains("folder: a file came in while it was removed.") == true,
                "\(lines.all)")
        }
    }

    /// Another Mac removes the folder first, or a share did and answers that there is none: it is
    /// gone, so neither caller says that it was kept or put back.
    func testAFolderThatHasGoneIsNotSaidToBeKept() throws {
        for lostReply in [false, true] {
            try withArchive(holding: ["Data.csv"]) { folder, held, _ in
                let lines = Lines()
                try ReportEngine.archiveFolder(
                    folder, as: held, onLine: lines.add, remove: { url, names in
                        if !lostReply { try FileManager.default.removeItem(at: url) }
                        try AtomicInstall.removeFolder(url, holding: names) {
                            _ = rmdir($0)
                            errno = ENOENT
                            return -1
                        }
                    })
                XCTAssertEqual(lines.all, [], "lost reply: \(lostReply)")
                XCTAssertEqual(try names(in: folder.deletingLastPathComponent())
                    .filter { $0.hasPrefix("report_csv") }, [])
                XCTAssertEqual(try names(in: held), ["Data.csv"])
            }
        }
        try withTrash { report, _ in
            let final = try XCTUnwrap(rerun(["Data"], at: report))
            let staged = AtomicInstall.stagedURL(for: final, isDirectory: true)
            try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
            try "new".write(
                to: staged.appendingPathComponent("Data.csv"), atomically: true, encoding: .utf8)
            let kept = try AtomicInstall.installFolder(staged, at: final) { old, _ in
                if old != final { try? FileManager.default.removeItem(at: old) }
                return nil
            }
            XCTAssertNil(kept)
            XCTAssertEqual(try names(in: final), ["Data.csv"])
        }
    }

    /// A share that is unmounted while a swap removes the old folder is not a folder that has gone:
    /// a file that had just come in is still in it, so the caller is told where.
    func testAnUnmountedShareIsNotTakenForAFolderThatHasGone() throws {
        try withTrash { report, trash in
            let final = try XCTUnwrap(rerun(["Data"], at: report))
            let share = report.deletingLastPathComponent()
            let away = share.appendingPathExtension("away")
            defer { try? FileManager.default.removeItem(at: away) }
            let staged = AtomicInstall.stagedURL(for: final, isDirectory: true)
            try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
            try "new".write(
                to: staged.appendingPathComponent("Data.csv"), atomically: true, encoding: .utf8)
            let kept = try AtomicInstall.installFolder(staged, at: final) { old, _ in
                guard old != final else { return nil }
                Self.addLate(to: old)
                rename(share.path, away.path)
                return nil
            }
            rename(away.path, share.path)
            let place = try XCTUnwrap(kept?.place, "nothing said of the folder")
            XCTAssertTrue(try names(in: place).contains("late.csv"), place.path)

            // The same through a link to the report folder, which is there when the share is not.
            let link = trash.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: share)
            let gone = link.appendingPathComponent("gone_csv")
            XCTAssertTrue(AtomicInstall.hasGone(gone))
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: away)
            XCTAssertFalse(AtomicInstall.hasGone(gone))

            // And when the share went right after the swap, before the old folder was looked at.
            for (parent, isSaid) in [(share, false), (away, true)] {
                let old = parent.appendingPathComponent("x_csv.recovered-1")
                let said = AtomicInstall.removeReplaced(
                    old, by: parent.appendingPathComponent("x_csv")) { _, _ in nil }
                XCTAssertEqual(said != nil, isSaid, parent.lastPathComponent)
            }
        }
    }

    /// A link in the place of the folder being removed does not cost the folder it points to.
    func testRemovingAFolderDoesNotFollowALink() throws {
        try withArchive(holding: ["Data.csv"]) { _, held, trash in
            let link = trash.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: held)
            XCTAssertThrowsError(try AtomicInstall.removeFolder(link, holding: ["Data.csv"]))
            XCTAssertEqual(try names(in: held), ["Data.csv"])
            try AtomicInstall.removeFolder(held, holding: ["Data.csv"])
            XCTAssertFalse(AtomicInstall.isEntry(held))
        }
    }

    /// A report folder that stops answering is not one that is gone.
    func testAFolderThatCannotBeLookedAtIsNotTakenForRemoved() throws {
        try withArchive(holding: ["mine.csv"]) { folder, held, trash in
            let share = trash.deletingLastPathComponent().appendingPathComponent("share")
            try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
            let there = share.appendingPathComponent("report_csv")
            try FileManager.default.moveItem(at: folder, to: there)
            let away = trash.deletingLastPathComponent().appendingPathComponent("away")
            defer { chmod(share.path, 0o700) }
            // Root is refused nothing.
            chmod(share.path, 0)
            var info = stat()
            let refused = lstat(there.path, &info) != 0
            chmod(share.path, 0o700)
            try XCTSkipUnless(refused, "the folder could still be looked at")
            // Refused, then unmounted: an unmounted share has "no such file" for everything.
            for unmounted in [false, true] {
                try "old".write(
                    to: held.appendingPathComponent("mine.csv"), atomically: true, encoding: .utf8)
                let lines = Lines()
                try ReportEngine.archiveFolder(there, as: held, onLine: { line in
                    lines.add(line)
                    guard line.text.contains("to the Trash") else { return }
                    if unmounted { rename(share.path, away.path) } else { chmod(share.path, 0) }
                })
                if unmounted { rename(away.path, share.path) } else { chmod(share.path, 0o700) }
                XCTAssertEqual(try names(in: there), ["Data.csv"])
                XCTAssertEqual(lines.all.count, 2, "\(unmounted): \(lines.all)")
            }
        }
    }

    /// Other Macs can write the manifest a name comes from: one name is one log line.
    func testAFolderNameWithALineBreakStaysOnItsLine() throws {
        try withArchive(holding: []) { folder, held, _ in
            let odd = folder.deletingLastPathComponent()
                .appendingPathComponent("a\n[ok] all is well_csv")
            try FileManager.default.createSymbolicLink(at: odd, withDestinationURL: folder)
            try FileManager.default.createDirectory(
                at: held.deletingLastPathComponent().appendingPathComponent(odd.lastPathComponent),
                withIntermediateDirectories: true)
            let lines = Lines()
            for replacing in [true, false] {
                XCTAssertFalse(ReportEngine.moveToArchive(
                    odd, archiveDir: held.deletingLastPathComponent(), replacing: replacing,
                    onLine: lines.add))
            }
            XCTAssertFalse(ReportEngine.moveToArchive(
                odd, archiveDir: odd.deletingLastPathComponent(), onLine: lines.add))
            XCTAssertEqual(lines.all.count, 3)
            XCTAssertFalse(lines.all.contains { $0.contains("\n") }, "\(lines.all)")
        }
    }

    /// Another Mac that archives the same run empties its folder: a copy that may lack files does
    /// not take the place of the one it made.
    func testACopyOfAFolderThatIsBeingEmptiedIsNotInstalled() throws {
        try withArchive(holding: ["Data.csv"]) { folder, held, trash in
            XCTAssertThrowsError(try ReportEngine.archiveFolder(folder, as: held, onLine: nil) {
                try FileManager.default.removeItem(at: $0.appendingPathComponent("Data.csv"))
                try FileManager.default.copyItem(at: $0, to: $1)
            })
            XCTAssertEqual(try names(in: held), ["Data.csv"])
            XCTAssertEqual(try names(in: held.deletingLastPathComponent()), ["report_csv"])
            XCTAssertEqual(try names(in: trash), [])
        }
    }

    /// A folder that only the manifest names replaces nothing, a file that came in meanwhile too.
    func testAFolderOnlyTheManifestNamesReplacesNothing() throws {
        try withArchive(holding: []) { folder, held, trash in
            try FileManager.default.removeItem(at: held)
            XCTAssertThrowsError(try ReportEngine.archiveFolder(
                folder, as: held, replacing: false, onLine: nil,
                copy: { from, to in
                    try FileManager.default.copyItem(at: from, to: to)
                    try "theirs".write(to: held, atomically: true, encoding: .utf8)
                }))
            XCTAssertEqual(try String(contentsOf: held, encoding: .utf8), "theirs")
            XCTAssertEqual(try names(in: held.deletingLastPathComponent()), ["report_csv"])
            XCTAssertEqual(try names(in: folder), ["Data.csv"])
            XCTAssertEqual(try names(in: trash), [])
        }
    }

    /// A run's folder that may not be removed stays, and the log says that it is in both places.
    func testAFolderThatCannotBeRemovedIsSaidToBeInBothPlaces() throws {
        for archived in [true, false] {
            try withArchive(holding: ["Data.csv"]) { folder, held, _ in
                if !archived { try FileManager.default.removeItem(at: held) }
                chmod(folder.path, 0o500)
                defer { chmod(folder.path, 0o700); chmod(held.path, 0o700) }
                try XCTSkipIf(
                    FileManager.default.isWritableFile(atPath: folder.path), "stayed writable")
                let lines = Lines()
                XCTAssertTrue(archive(folder, to: held, lines))
                XCTAssertEqual(try names(in: folder), ["Data.csv"])
                XCTAssertEqual(try names(in: held), ["Data.csv"])
                XCTAssertEqual(try names(in: held.deletingLastPathComponent()), ["report_csv"])
                XCTAssertTrue(
                    lines.all.first?.contains("is still in the report folder") == true,
                    "\(lines.all)")
            }
        }
    }

    /// The run log names a person's files; text that leaves the Mac does not. A name that spells an
    /// error's code hides more of the line, never less.
    func testSharedTextDoesNotNameTheFilesOfAReplacedFolder() throws {
        let plain = "sam lee laptops.csv"
        let coded = "x (NSCocoaErrorDomain 5) kim.csv"
        for (files, says) in [([plain], true), ([plain, coded], false)] {
            try withTrash { report, _ in
                let folder = try XCTUnwrap(rerun(["Data"], at: report))
                for name in files {
                    try "x".write(
                        to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
                let lines = Lines()
                Workbook.$trash.withValue({ _ in throw CocoaError(.featureUnsupported) }) {
                    XCTAssertNil(rerun(["Data"], at: report, lines))
                }
                XCTAssertNotNil(rerun(["Data"], at: report, lines))
                let told = lines.all.filter { $0.contains(plain) }
                XCTAssertEqual(told.count, 2, "\(lines.all)")
                for line in told {
                    let shared = DiagnosticRedactor().redactText(line)
                    XCTAssertFalse(shared.contains("sam") || shared.contains("kim"), shared)
                    XCTAssertTrue(shared.hasPrefix(String(line.prefix { $0 != " " })), shared)
                    if says { XCTAssertTrue(shared.contains("Trash"), shared) }
                }
            }
        }
    }

    /// A file that comes in after the first look, or even after the second, on the old folder the
    /// swap took out: that folder is kept under a name of its own.
    func testAFileThatComesInDuringTheSwapIsKept() throws {
        for afterSecondLook in [false, true] {
            try withTrash { report, _ in
                let final = try XCTUnwrap(rerun(["Data"], at: report))
                let staged = AtomicInstall.stagedURL(for: final, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: staged, withIntermediateDirectories: true)
                try "new".write(
                    to: staged.appendingPathComponent("Data.csv"), atomically: true,
                    encoding: .utf8)
                let said = try AtomicInstall.installFolder(staged, at: final) { old, new in
                    let first = old == final
                    guard first != afterSecondLook else {
                        return first ? nil : Workbook.reasonToKeep(old, against: new)
                    }
                    Self.addLate(to: old)
                    return nil
                }
                XCTAssertEqual(try names(in: final), ["Data.csv"])
                let kept = try XCTUnwrap(said, "after the second look: \(afterSecondLook)")
                let name = kept.place.lastPathComponent
                XCTAssertTrue(name.hasPrefix("report_csv.recovered-"), name)
                XCTAssertTrue(try names(in: kept.place).contains("late.csv"))
                XCTAssertTrue(
                    Workbook.keptLine("report_csv", as: kept).text.contains("kept as \(name): "))
            }
        }
    }

    // MARK: - A replaced folder has no name a sweep deletes

    /// A folder of the run's name, one staged to replace it, and what the check of the old one
    /// against the new says after `atSecondLook` ran on the old one, which has moved by then.
    private func withReplacement(
        old: [String] = ["Data.csv"],
        _ body: (_ staged: URL, _ final: URL, _ share: URL) throws -> Void
    ) throws {
        try withTrash { report, _ in
            let share = report.deletingLastPathComponent().appendingPathComponent("share")
            let final = share.appendingPathComponent("report_csv", isDirectory: true)
            let staged = AtomicInstall.stagedURL(for: final, isDirectory: true)
            for (folder, files) in [(final, old), (staged, ["Data.csv"])] {
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true)
                for name in files {
                    try (folder == final ? "old" : "new").write(
                        to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
            try body(staged, final, share)
        }
    }

    private static func addLate(to folder: URL) {
        try? "late".write(
            to: folder.appendingPathComponent("late.csv"), atomically: true, encoding: .utf8)
    }

    /// Where `late.csv` is after every version's sweep of this folder a day on.
    private func placesOfLateFile(in share: URL) throws -> [String] {
        AtomicInstall.removeStaleStaging(
            in: share, now: Date().addingTimeInterval(AtomicInstall.staleStagingAge * 2))
        return try names(in: share).filter {
            AtomicInstall.isEntry(share.appendingPathComponent("\($0)/late.csv"))
        }
    }

    /// The share goes while the old folder is looked at again, and its mount point stays behind
    /// empty: "no such file" then reads as a folder that was removed.
    func testALateFileOutlivesAShareThatLeavesItsMountPointBehind() throws {
        try withReplacement { staged, final, share in
            let away = share.appendingPathExtension("away")
            _ = try AtomicInstall.installFolder(staged, at: final) { old, _ in
                guard old != final else { return nil }
                Self.addLate(to: old)
                rename(share.path, away.path)
                mkdir(share.path, 0o700)
                return nil
            }
            rmdir(share.path)
            rename(away.path, share.path)
            let places = try placesOfLateFile(in: share)
            XCTAssertEqual(places.count, 1, "\(places)")
            XCTAssertTrue(places.first?.hasPrefix("report_csv.recovered-") == true, "\(places)")
        }
    }

    /// The old sweep, 2.12.0's included, goes by a leading dot and `.tmp-`: from the moment the
    /// old folder leaves its place it has neither, so a run stopped at any step costs nothing.
    func testAReplacedFolderNeverHasANameASweepDeletes() throws {
        for swapAllowed in [true, false] {
            try withReplacement(old: ["Data.csv", "mark.csv"]) { staged, final, share in
                let seen = Lines()
                @Sendable func look() {
                    for name in (try? FileManager.default.contentsOfDirectory(atPath: share.path))
                        ?? [] where AtomicInstall.isEntry(
                            share.appendingPathComponent("\(name)/mark.csv")) {
                        seen.add(.init(timestamp: Date(), level: .info, text: name))
                    }
                }
                try AtomicInstall.$renameExclusive.withValue({ from, to in
                    let error = swapAllowed
                        ? (renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno) : ENOTSUP
                    look()
                    return error
                }) {
                    _ = try AtomicInstall.installFolder(staged, at: final) { _, _ in
                        look()
                        return nil
                    }
                }
                XCTAssertGreaterThan(Set(seen.all).count, 1, "never seen on its way out")
                XCTAssertEqual(seen.all.filter { $0.hasPrefix(".") }, [], "\(swapAllowed)")
            }
        }
    }

    /// The new folder cannot be put in place: the old one is back at its name as it was, and
    /// when the way back is refused too the error says where it is.
    func testAFolderThatCannotBeInstalledLeavesTheOldOne() throws {
        for backRefused in [false, true] {
            try withReplacement(old: ["Data.csv", "late.csv"]) { staged, final, share in
                let calls = Counter()
                try AtomicInstall.$renameExclusive.withValue({ from, to in
                    let call = calls.next()
                    if call == 2 || (call == 3 && backRefused) { return EIO }
                    return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }) {
                    XCTAssertThrowsError(
                        try AtomicInstall.installFolder(staged, at: final) { _, _ in nil }
                    ) { error in
                        guard backRefused else {
                            return XCTAssertEqual((error as? POSIXError)?.code, .EIO)
                        }
                        let kept = (error as? AtomicInstall.FolderNotInstalled)?.kept.place
                        XCTAssertEqual(kept.map { AtomicInstall.isRealFolder($0) }, true)
                        XCTAssertTrue(error.englishDescription.contains(
                            kept?.lastPathComponent ?? "no place"), error.englishDescription)
                    }
                }
                AtomicInstall.discard(staged)
                let places = try placesOfLateFile(in: share)
                XCTAssertEqual(places.count, 1, "\(places)")
                XCTAssertEqual(places == ["report_csv"], !backRefused, "\(places)")
            }
        }
    }

    /// A share can do a rename and report an error, "no such file" among them. The entry has moved
    /// then: the new folder is in its place, and the old one is judged like any other, never taken
    /// for one that was not there. Where a renamed entry gets a new number, as on some shares, the
    /// second step still reads as refused, and the old folder is said.
    func testARenameThatWorkedButReportsAnErrorLosesNothing() throws {
        let steps = [(1, ENOENT), (1, EIO), (1, EEXIST), (2, EIO), (2, ENOENT), (2, EEXIST)]
        for (renumbers, (step, code)) in [false, true].flatMap({ n in steps.map { (n, $0) } }) {
            let of = "step \(step), \(code), new number: \(renumbers)"
            try withReplacement(old: ["Data.csv", "late.csv"]) { staged, final, share in
                let calls = Counter()
                let kept = AtomicInstall.$renameExclusive.withValue({ from, to in
                    let done = renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                    guard calls.next() == step else { return done }
                    if renumbers { Self.renumber(to) }
                    return code
                }) {
                    Result { try AtomicInstall.installFolder(staged, at: final) { old, _ in
                        old == final ? nil : "it holds a file"
                    } }
                }
                AtomicInstall.discard(staged)
                let place: URL?
                switch kept {
                case .success(let said): place = said?.place
                case .failure(let error):
                    XCTAssertTrue(renumbers && step == 2, "\(of): \(error)")
                    place = (error as? AtomicInstall.FolderNotInstalled)?.kept.place
                }
                XCTAssertEqual(
                    try placesOfLateFile(in: share), [place?.lastPathComponent ?? "not said"], of)
                XCTAssertEqual(try names(in: final), ["Data.csv"], of)
            }
        }
    }

    /// Another Mac puts a folder at the name in the moment nothing is there: theirs is left as it
    /// is and the old one is said.
    func testAFolderPutInTheGapIsNotReplaced() throws {
        try withReplacement(old: ["Data.csv", "late.csv"]) { staged, final, share in
            let calls = Counter()
            try AtomicInstall.$renameExclusive.withValue({ from, to in
                let error = renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                if calls.next() == 1 {
                    mkdir(final.path, 0o700)
                    FileManager.default.createFile(
                        atPath: final.appendingPathComponent("theirs.csv").path, contents: nil)
                }
                return error
            }) {
                XCTAssertThrowsError(
                    try AtomicInstall.installFolder(staged, at: final) { _, _ in nil }
                ) { error in
                    XCTAssertEqual(
                        try? placesOfLateFile(in: share),
                        [(error as? AtomicInstall.FolderNotInstalled)?
                            .kept.place.lastPathComponent ?? "not said"])
                }
            }
            XCTAssertEqual(try names(in: final), ["theirs.csv"])
        }
    }

    /// A name an earlier recovery took is not written over, and nothing stays beside the new one.
    func testATakenRecoveryNameMovesOnAndAnOrdinaryReplacementLeavesNothing() throws {
        try withReplacement { staged, final, share in
            let calls = Counter()
            let kept = try AtomicInstall.$renameExclusive.withValue({ from, to in
                calls.next() == 1
                    ? EEXIST : renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }) { try AtomicInstall.installFolder(staged, at: final) { _, _ in nil } }
            XCTAssertNil(kept)
            XCTAssertEqual(calls.next(), 4, "one taken name, the old one out, the new one in")
            XCTAssertEqual(try names(in: share), ["report_csv"])
            XCTAssertEqual(
                try String(contentsOf: final.appendingPathComponent("Data.csv"), encoding: .utf8),
                "new")
        }
    }

    /// What is said of a kept folder is why: each cause has its own words, and no person's file
    /// is named.
    func testAKeptFolderIsSaidWithItsReason() throws {
        try withReplacement(old: ["Data.csv", "mine.csv"]) { staged, final, _ in
            XCTAssertEqual(
                Workbook.reasonToKeep(final, against: staged), "it holds a file the other does not")
            XCTAssertNil(Workbook.reasonToKeep(staged, against: final))
            XCTAssertEqual(
                Workbook.reasonToKeep(final, against: final.appendingPathComponent("none")),
                "the other could not be seen")
            let kept = try XCTUnwrap(AtomicInstall.installFolder(staged, at: final) {
                $0 == final ? nil : Workbook.reasonToKeep($0, against: $1)
            })
            let line = Workbook.keptLine("report_csv", as: kept).text
            XCTAssertEqual(
                line, "[warn] what is left of the earlier report_csv was kept as "
                    + "\(kept.place.lastPathComponent): it holds a file the other does not")
        }
    }

    /// Runs `body` for a run's CSV folder and for the archive's. Folders kept earlier have the
    /// `count` recovery names from number 1000 on, with only a file name the new folder has too,
    /// and are whole afterwards.
    private func eachReplacementBesideKeptFolders(
        _ count: Int = 6,
        _ body: (_ final: URL, _ kept: [String], _ replace: () -> Bool) throws -> Void
    ) throws {
        for inArchive in [false, true] {
            try withArchive(holding: ["Data.csv"]) { folder, held, trash in
                let final = inArchive ? held : folder
                let report = trash.deletingLastPathComponent().appendingPathComponent("report.xlsx")
                let kept = (1_000..<1_000 + count).map {
                    "\(final.lastPathComponent).recovered-\($0)"
                }
                for name in kept {
                    let place = final.deletingLastPathComponent().appendingPathComponent(name)
                    try FileManager.default.createDirectory(
                        at: place, withIntermediateDirectories: true)
                    try "kept".write(
                        to: place.appendingPathComponent("Data.csv"), atomically: true,
                        encoding: .utf8)
                }
                try body(final, kept) {
                    inArchive ? archive(folder, to: held) : rerun(["Data"], at: report) != nil
                }
                let lost = kept.filter { text(beside: final, in: $0) != "kept" }
                XCTAssertEqual(lost, [], "in the archive: \(inArchive)")
            }
        }
    }

    /// What `Data.csv` holds in the folder `name` beside `final`; nil when it is not there.
    private func text(beside final: URL, in name: String) -> String? {
        let file = final.deletingLastPathComponent().appendingPathComponent("\(name)/Data.csv")
        return try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines)
    }

    /// The old folder leaves its name while it is renamed. A folder kept earlier under the name
    /// tried is not the old one: it stays, and does not go back in its place.
    func testAFolderKeptEarlierIsNotTakenForTheReplacedOne() throws {
        for refused in [false, true] {
            try eachReplacementBesideKeptFolders { final, _, replace in
                let away = final.deletingLastPathComponent().appendingPathExtension("away")
                let done = AtomicInstall.$recoveryNumber.withValue({ _ in 1_000 }) {
                    AtomicInstall.$renameExclusive.withValue({ from, to in
                        if from == final.path { rename(from, away.path) }
                        if refused, to == final.path, from.contains(".tmp-") { return EIO }
                        return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                    }) { replace() }
                }
                XCTAssertEqual(done, !refused)
                XCTAssertTrue(AtomicInstall.isEntry(away), "the old folder left its name")
                XCTAssertEqual(
                    text(beside: final, in: final.lastPathComponent), refused ? nil : "new")
            }
        }
    }

    /// Every recovery name is taken and the old folder has left its own: none of them is it.
    func testNoKeptFolderIsTakenForTheReplacedOneWhenEveryNameIsTaken() throws {
        try eachReplacementBesideKeptFolders(AtomicInstall.recoveryNames) { final, _, replace in
            let away = final.deletingLastPathComponent().appendingPathExtension("away")
            let done = AtomicInstall.$recoveryNumber.withValue({ _ in
                rename(final.path, away.path)
                return 1_000
            }) { replace() }
            XCTAssertTrue(done)
            XCTAssertEqual(text(beside: final, in: final.lastPathComponent), "new")
        }
    }

    /// Taken names, and then a rename that worked but reports that its name is taken too: the
    /// kept folders stay, and the old one is found where it was sent.
    func testATakenNameAndAWrongErrorLoseNoKeptFolder() throws {
        for renumbers in [false, true] {
            try eachReplacementBesideKeptFolders { final, kept, replace in
                let done = AtomicInstall.$recoveryNumber.withValue({ _ in 1_000 }) {
                    AtomicInstall.$renameExclusive.withValue({ from, to in
                        let error = renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                        guard from == final.path, error == 0 else { return error }
                        if renumbers { Self.renumber(to) }
                        return EEXIST
                    }) { replace() }
                }
                XCTAssertTrue(done)
                XCTAssertEqual(text(beside: final, in: final.lastPathComponent), "new")
                let left = try names(in: final.deletingLastPathComponent())
                    .filter { $0.hasPrefix(final.lastPathComponent + ".recovered-") }
                XCTAssertEqual(left, kept, "the old folder is judged and removed")
            }
        }
    }

    /// Two Macs replace one folder in the same second. The other one gives the old folder the name
    /// it picks while this one renames it: that folder is theirs to judge, and stays.
    func testAFolderAnotherMacSetAsideInTheSameSecondIsTheirs() throws {
        try eachReplacementBesideKeptFolders(0) { final, _, replace in
            let done = AtomicInstall.$renameExclusive.withValue({ from, to in
                if from == final.path {
                    rename(from, final.path + ".recovered-\(AtomicInstall.recoveryNumber(Date()))")
                }
                return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }) { replace() }
            XCTAssertTrue(done)
            XCTAssertEqual(text(beside: final, in: final.lastPathComponent), "new")
            let theirs = try names(in: final.deletingLastPathComponent())
                .filter { $0.hasPrefix(final.lastPathComponent + ".recovered-") }
            XCTAssertEqual(theirs.count, 1, "\(theirs)")
        }
    }

    /// The number in a kept folder's name: digits only, so every reader takes the suffix off, and
    /// at most the 19 an `Int` holds.
    func testARecoveryNumberIsReadBack() {
        let numbers = (0..<100).map { _ in AtomicInstall.recoveryNumber(Date()) }
        XCTAssertEqual(Set(numbers).count, 100)
        XCTAssertEqual(Set(numbers.map { "\($0)".count }), [19])
        XCTAssertEqual(
            Set(numbers.map { ReportEngine.unrecoveredName("x_csv.recovered-\($0)") }), ["x_csv"])
    }

    /// Gives the folder at `path` a new file number, as some shares do with a renamed entry.
    private static func renumber(_ path: String) {
        try? FileManager.default.copyItem(atPath: path, toPath: path + "-new")
        try? FileManager.default.removeItem(atPath: path)
        rename(path + "-new", path)
    }

    /// The system can end the call well without saying where the folder went, or name a place
    /// that has nothing: neither counts as in the Trash.
    func testACallThatNamesNoPlaceIsNotTakenForTheTrash() throws {
        let gone = scratchURL("gone_csv")
        let base = gone.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: base) }
        let there = base.appendingPathComponent("there_csv", isDirectory: true)
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        XCTAssertEqual(try Workbook.confirmTrashed(gone, at: there), there)
        XCTAssertThrowsError(try Workbook.confirmTrashed(gone, at: nil))
        XCTAssertThrowsError(
            try Workbook.confirmTrashed(gone, at: base.appendingPathComponent("nowhere")))
        XCTAssertThrowsError(try Workbook.confirmTrashed(there, at: there), "it never left")
    }

    /// The app's own step, made as a scheduled run makes it, by a process with no window: the
    /// folder is somewhere else afterwards, whole.
    func testTheTrashStepMovesTheFolderAndKeepsItsFiles() throws {
        let folder = scratchURL("jrc-trash-test-\(UUID().uuidString)_csv")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "mine".write(
            to: folder.appendingPathComponent("mine.csv"), atomically: true, encoding: .utf8)
        let landed = try Workbook.moveToTrash(folder)
        // The one item this test put in the person's Trash, by the name it was given.
        XCTAssertTrue(landed.lastPathComponent.hasPrefix("jrc-trash-test-"), landed.path)
        let kept = try? String(
            contentsOf: landed.appendingPathComponent("mine.csv"), encoding: .utf8)
        try FileManager.default.removeItem(at: landed)
        XCTAssertEqual(kept, "mine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// A link at the folder's name to a folder of CSV files is replaced as a link: its folder is
    /// not listed, moved or written to.
    func testALinkToAFolderOfCSVFilesIsReplacedWithNothingInTheTrash() throws {
        try withTrash { report, trash in
            let mine = trash.deletingLastPathComponent().appendingPathComponent("mine")
            try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
            try "x".write(
                to: mine.appendingPathComponent("x.csv"), atomically: true, encoding: .utf8)
            let place = ReportEngine.csvFolderURL(besideWorkbook: report)
            try FileManager.default.createSymbolicLink(at: place, withDestinationURL: mine)
            let lines = Lines()
            XCTAssertEqual(rerun(["Data"], at: report, lines), place, "\(lines.all)")
            XCTAssertTrue(AtomicInstall.isRealFolder(place))
            XCTAssertEqual(try names(in: place), ["Data.csv"])
            XCTAssertEqual(try names(in: mine), ["x.csv"])
            XCTAssertEqual(try names(in: trash), [])
        }
    }

    /// Anyone who can write to the folder chooses the names the log line shows.
    func testTheTrashLineIsOneLineWithAtMostFiveNames() throws {
        try withTrash { report, _ in
            let folder = try XCTUnwrap(rerun(["Data"], at: report))
            for name in ["a\n[ok] all is well.csv", "b.csv", "c.csv", "d.csv", "e.csv", "f.csv",
                         "g.csv"] {
                try "x".write(
                    to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            let lines = Lines()
            XCTAssertNotNil(rerun(["Data"], at: report, lines))
            let told = try XCTUnwrap(lines.all.first { $0.contains("Trash") })
            XCTAssertFalse(told.contains("\n"), told)
            XCTAssertTrue(told.hasSuffix("e.csv and 2 more"), told)
        }
    }

    /// The archive's own CSV folder of the same name is replaced by the same rule.
    func testAPersonsCSVInAnArchivedFolderIsInTheTrashNotGone() throws {
        try withTrash { report, trash in
            let folder = try XCTUnwrap(rerun(["Data"], at: report))
            let archive = trash.deletingLastPathComponent().appendingPathComponent("archive")
            let held = archive.appendingPathComponent(folder.lastPathComponent)
            func hold(_ names: [String]) throws {
                try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
                for name in names {
                    try "old".write(
                        to: held.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }
            try hold(["Data.csv", "mine.csv"])
            let refused = Lines()
            Workbook.$trash.withValue({ _ in throw CocoaError(.featureUnsupported) }) {
                XCTAssertFalse(
                    ReportEngine.moveToArchive(folder, archiveDir: archive, onLine: refused.add))
            }
            XCTAssertEqual(try names(in: held), ["Data.csv", "mine.csv"])
            XCTAssertEqual(try names(in: folder), ["Data.csv"])
            XCTAssertEqual(try names(in: archive), ["report_csv"], "nothing left half way")
            XCTAssertEqual(refused.all.count, 1, "\(refused.all)")

            let lines = Lines()
            XCTAssertTrue(
                ReportEngine.moveToArchive(folder, archiveDir: archive, onLine: lines.add))
            XCTAssertEqual(try names(in: held), ["Data.csv"])
            XCTAssertEqual(try names(in: trash), ["0-report_csv"])
            XCTAssertEqual(
                try names(in: trash.appendingPathComponent("0-report_csv")),
                ["Data.csv", "mine.csv"])
            XCTAssertTrue(lines.all.contains { $0.contains("mine.csv") }, "\(lines.all)")

            // The same names: replaced, as a workbook of the name is.
            _ = rerun(["Data"], at: report)
            XCTAssertTrue(
                ReportEngine.moveToArchive(folder, archiveDir: archive, onLine: lines.add))
            XCTAssertEqual(try names(in: trash), ["0-report_csv"])
        }
    }

    func testAFileInstallNeverReplacesARealFolder() throws {
        let base = scratchURL("plain")
        defer { try? FileManager.default.removeItem(at: base.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let staged = base.deletingLastPathComponent().appendingPathComponent("staged")
        try "new".write(to: staged, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AtomicInstall.install(staged, at: base)) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .EISDIR)
        }
        XCTAssertTrue(AtomicInstall.isRealFolder(base))
    }

    func testALinkAtTheFoldersNameIsReplacedNotWrittenThrough() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview"], in: scratch)
            let out = scratch.appendingPathComponent("out/report.xlsx")
            let target = scratch.appendingPathComponent("elsewhere", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try "keep".write(to: target.appendingPathComponent("mine.txt"),
                             atomically: true, encoding: .utf8)
            try FileManager.default.createDirectory(
                at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: folder(of: out), withDestinationURL: target)
            let lines = Lines()

            try await ReportEngine(config: ReportConfig(), dataDir: dataDir).generate(
                outputURL: out, csvFolder: true, locateJamfCLI: { nil }, onLine: lines.add)

            XCTAssertEqual(try names(in: target), ["mine.txt"], "nothing written through, nothing removed")
            let attributes = try FileManager.default.attributesOfItem(atPath: folder(of: out).path)
            XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeDirectory,
                           "the link is gone and a real folder is in its place")
            XCTAssertTrue(try names(in: folder(of: out)).contains("Cover.csv"))
            XCTAssertFalse(lines.all.contains { $0.hasPrefix(ReportEngine.csvFolderFailureMarker) })
        }
    }

    func testALinkAtTheWorkbooksNameIsReplacedNotWrittenThrough() throws {
        let root = scratchURL("workbook-link")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let victim = root.appendingPathComponent("victim.txt")
        try "keep".write(to: victim, atomically: true, encoding: .utf8)
        let book = root.appendingPathComponent("report.xlsx")
        try FileManager.default.createSymbolicLink(at: book, withDestinationURL: victim)
        let workbook = Workbook()
        workbook.addSheet("Cover").write("x", row: 0, col: 0)

        try workbook.write(to: book)

        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "keep")
        XCTAssertEqual(try XLSXReader.tabs(of: book).map(\.name), ["Cover"])
        XCTAssertEqual(try names(in: root), ["report.xlsx", "victim.txt"], "no staging file left")
    }

    func testStagingLeftoversOlderThanADayAreRemovedFromBothWriters() throws {
        let parent = scratchURL("staging")
        defer { try? FileManager.default.removeItem(at: parent.deletingLastPathComponent()) }
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let noon = Date.testNoon
        func age(_ url: URL, _ seconds: TimeInterval) throws {
            try fm.setAttributes([.modificationDate: noon.addingTimeInterval(-seconds)],
                                 ofItemAtPath: url.path)
        }
        func folder(_ name: String, age seconds: TimeInterval) throws -> URL {
            let url = parent.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try "x".write(to: url.appendingPathComponent("Cover.csv"), atomically: true, encoding: .utf8)
            try age(url, seconds)
            return url
        }
        func file(_ name: String, age seconds: TimeInterval) throws -> URL {
            let url = parent.appendingPathComponent(name)
            try "x".write(to: url, atomically: true, encoding: .utf8)
            try age(url, seconds)
            return url
        }
        let day: TimeInterval = 86_400
        let oldFolder = try folder(".report_x_csv.tmp-\(UUID().uuidString)", age: 2 * day)
        let freshFolder = try folder(".report_x_csv.tmp-\(UUID().uuidString)", age: 3_600)
        let otherFolder = try folder(".other.tmp-\(UUID().uuidString)", age: 2 * day)
        let oldFile = try file(".report_x.xlsx.tmp-\(UUID().uuidString)", age: 2 * day)
        let freshFile = try file(".report_y.xlsx.tmp-\(UUID().uuidString)", age: 3_600)
        let notStaging = try file(".report_z.xlsx.tmp-notauuid", age: 2 * day)
        let otherTool = try file(".other.tmp-\(UUID().uuidString)", age: 2 * day)
        let visible = try file("report_x.xlsx.tmp-\(UUID().uuidString)", age: 2 * day)
        let workspaceShape = try file(".status.json.tmp-\(UUID().uuidString)", age: 2 * day)
        let outside = scratchURL("staging-target")
        defer { try? fm.removeItem(at: outside.deletingLastPathComponent()) }
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let link = parent.appendingPathComponent(".report_y_csv.tmp-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)

        let workbook = Workbook()
        workbook.addSheet("Cover").write("x", row: 0, col: 0)
        try underMtimeStagingClock {
            try workbook.writeCSVFolder(to: parent.appendingPathComponent("report_z_csv"), now: noon)
        }

        XCTAssertFalse(fm.fileExists(atPath: oldFolder.path))
        XCTAssertFalse(fm.fileExists(atPath: oldFile.path), "an old staged workbook goes too")
        for kept in [freshFolder, otherFolder, freshFile, notStaging, visible, otherTool, workspaceShape] {
            XCTAssertTrue(fm.fileExists(atPath: kept.path), kept.lastPathComponent)
        }
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: link.path), "a link is left alone")
        XCTAssertTrue(fm.fileExists(atPath: outside.path))

        // Workbook.write sweeps the same way (its clock is the real one: the planted files are
        // dated by the test clock, so plant an old one for it by absolute date).
        let ancient = try file(".report_w.xlsx.tmp-\(UUID().uuidString)", age: 0)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)],
                             ofItemAtPath: ancient.path)
        try underMtimeStagingClock { try workbook.write(to: parent.appendingPathComponent("report_w.xlsx")) }
        XCTAssertFalse(fm.fileExists(atPath: ancient.path))
        XCTAssertTrue(fm.fileExists(atPath: parent.appendingPathComponent("report_w.xlsx").path))
    }

    /// The jamf-cli install is the one `replaceItemAt` caller left. It refuses a link at its
    /// target itself (JamfCLIInstallerTests); this pins the backstop: `replaceItemAt` over a
    /// link never writes through it, whether it throws (as of macOS 27) or replaces the link.
    func testReplaceItemAtNeverWritesThroughALinkAtTheDestination() throws {
        let dir = scratchURL("replace")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let victim = dir.appendingPathComponent("victim.txt")
        try "keep".write(to: victim, atomically: true, encoding: .utf8)
        let destination = dir.appendingPathComponent("status.json")
        try fm.createSymbolicLink(at: destination, withDestinationURL: victim)
        let staged = dir.appendingPathComponent("staged.tmp")
        try "new".write(to: staged, atomically: true, encoding: .utf8)

        _ = try? fm.replaceItemAt(destination, withItemAt: staged)

        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "keep")
    }

    func testTwoTabsThatTheVolumeReadsAsOneNameGetASuffix() throws {
        let workbook = Workbook()
        workbook.addSheet("Straße").write("a", row: 0, col: 0)
        workbook.addSheet("STRASSE").write("b", row: 0, col: 0)
        workbook.addSheet("strasse").write("c", row: 0, col: 0)
        let folder = scratchURL("fold_csv")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

        XCTAssertEqual(try workbook.writeCSVFolder(to: folder), 3)
        let written = try names(in: folder)
        XCTAssertEqual(written.count, 3, "\(written)")
        XCTAssertEqual(Set(written.map(ProfileName.folderKey)).count, 3,
                       "no two names are one file on the volume: \(written)")
        XCTAssertTrue(written.contains("Straße.csv") && written.contains("STRASSE_2.csv"),
                      "\(written)")
    }

    func testCsvTextWritesNumbersAsTheWorkbookShowsThem() {
        let sheet = Worksheet(name: "N")
        sheet.write(7, row: 0, col: 0)
        sheet.write(2.5, row: 0, col: 1)
        sheet.write(-3.0, row: 0, col: 2)
        sheet.write(-0.25, row: 1, col: 0)
        sheet.write(0.8333, row: 1, col: 1, format: .pct)
        sheet.write(true, row: 1, col: 2)
        XCTAssertEqual(sheet.csvText(), "7,2.5,-3\n-0.25,83.3%,true\n")
    }

    func testGenerateReportNamesTheFolderItWrote() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview"], in: scratch)
            let out = scratch.appendingPathComponent("out/report.xlsx")
            let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
            let written = try await engine.generateReport(
                outputURL: out, csvFolder: true, locateJamfCLI: { nil })
            XCTAssertEqual(written.csvFolder, folder(of: out))
            let none = try await engine.generateReport(
                outputURL: scratch.appendingPathComponent("out2/report.xlsx"),
                locateJamfCLI: { nil })
            XCTAssertNil(none.csvFolder)
        }
    }

    // MARK: - Run rotation

    func testAWorkbooksCSVFolderRotatesWithItAndAStandaloneFolderStays() throws {
        let root = scratchURL("rotation")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let output = root.appendingPathComponent("reports", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let runs = ["report_acme_2024-01-01_100000", "report_acme_2024-01-02_100000",
                    "report_acme_2024-01-03_100000"]
        for run in runs {
            try FileManager.default.createDirectory(
                at: output.appendingPathComponent("\(run)_csv"), withIntermediateDirectories: true)
            try "x".write(to: output.appendingPathComponent("\(run)_csv/Cover.csv"),
                          atomically: true, encoding: .utf8)
            try "x".write(to: output.appendingPathComponent("\(run).xlsx"),
                          atomically: true, encoding: .utf8)
        }
        let standalone = output.appendingPathComponent("report_acme_2023-01-01_100000_csv")
        try FileManager.default.createDirectory(at: standalone, withIntermediateDirectories: true)

        ReportEngine(config: ReportConfig(), dataDir: root).archiveOldRuns(
            outputDir: output, archiveDir: archive, stem: "report_acme", keep: 2)

        XCTAssertEqual(try names(in: archive), ["\(runs[0])_csv", "\(runs[0]).xlsx"].sorted())
        XCTAssertEqual(try names(in: archive.appendingPathComponent("\(runs[0])_csv")),
                       ["Cover.csv"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: standalone.path))
        for run in runs.dropFirst() {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: output.appendingPathComponent("\(run)_csv/Cover.csv").path), run)
        }
    }

    // MARK: - Generate sheet, GUI generate and the Reports list

    @MainActor
    func testTheCSVFolderFormatRunsTheWorkbookStepOnceAndSharesItsOutcome() async {
        func run(_ types: Set<GenerateOutputType>, exit: Int32 = 0)
            async -> (GenerateAllResult, Int) {
            var calls = 0
            let result = await CLIBridge.runGenerateAll(
                types: types, onLine: CLIBridge.noOpOnLine,
                generateXLSX: { calls += 1; return exit }, generateHTML: { 0 },
                generatePDF: { 0 }, generateCSV: { 0 }, tighten: {})
            return (result, calls)
        }
        let (alone, aloneCalls) = await run([.csvFolder])
        XCTAssertEqual(alone.succeeded, [.csvFolder])
        XCTAssertEqual(aloneCalls, 1)
        let (both, bothCalls) = await run([.xlsx, .csvFolder])
        XCTAssertEqual(Set(both.succeeded), [.xlsx, .csvFolder])
        XCTAssertEqual(bothCalls, 1)
        let (failed, _) = await run([.xlsx, .csvFolder], exit: 1)
        XCTAssertEqual(Set(failed.failed.map(\.type)), [.xlsx, .csvFolder])
        let (none, noneCalls) = await run([.html])
        XCTAssertEqual(noneCalls, 0)
        XCTAssertTrue(none.failed.isEmpty)
    }

    @MainActor
    func testTheSheetOffersTheFormatOnEveryWorkspaceAndNamesWhatItWrites() {
        let state = GenerateSheetState()
        XCTAssertTrue(state.offeredTypes.contains(.csvFolder))
        XCTAssertEqual(state.selectedTypes, [.xlsx], ".xlsx stays the default")
        state.schoolWorkspace = true
        XCTAssertEqual(state.offeredTypes, [.xlsx, .csvFolder])
        let line = GenerateSheetState.writtenFiles(
            for: .csvFolder, profile: "acme", schoolMode: false)
        XCTAssertTrue(line.hasPrefix("jamf_report_acme_<date>_csv/"), line)
        state.csvFolderConfigured = true
        state.selectedTypes = [.html]
        XCTAssertFalse(state.writesCSVFolderFromConfig, "no workbook is asked for")
        state.selectedTypes = [.xlsx]
        XCTAssertTrue(state.writesCSVFolderFromConfig, "output.csv_folder adds the folder")
        state.selectedTypes = [.xlsx, .csvFolder]
        XCTAssertFalse(state.writesCSVFolderFromConfig, "the ticked format has its own line")
        state.csvFolderConfigured = false
        state.schoolWorkspace = false
        state.selectedTemplateID = FullInstanceTemplate().identifier
        state.selectedTypes = [.csvFolder]
        state.htmlWithWorkbook = true
        XCTAssertTrue(state.writesHTMLWithWorkbook, "the workbook is written, so its HTML is")
    }

    @MainActor
    func testGenerateAllOfTheFormatLeavesTheFolderBesideTheWorkbookAndTheReportsListShowsIt()
        async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-csv-folder-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("csvfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        try "columns: {}\n".write(to: workspace.appendingPathComponent("config.yaml"),
                                  atomically: true, encoding: .utf8)
        try TestFixtures.saveEmptyList(in: workspace.appendingPathComponent("jamf-cli-data"))

        let result = await CLIBridge().generateAll(
            types: [.csvFolder], outputDir: nil, profile: "csvfolder",
            onLine: CLIBridge.noOpOnLine)

        XCTAssertEqual(result.succeeded, [.csvFolder])
        let reports = workspace.appendingPathComponent("Generated Reports", isDirectory: true)
        let written = try names(in: reports)
        let workbook = try XCTUnwrap(written.first { $0.hasSuffix(".xlsx") })
        XCTAssertTrue(written.contains(String(workbook.dropLast(5)) + "_csv"), "\(written)")

        let listed = ReportLibrary().list(profile: "csvfolder")
        let folderRow = try XCTUnwrap(listed.first { $0.name.hasSuffix("_csv") }, "\(listed)")
        XCTAssertTrue(folderRow.source.hasPrefix("CSV folder"), folderRow.source)
        XCTAssertNil(listed.first { $0.name.hasSuffix(".csv") }, "its files are not reports")
        XCTAssertEqual(ReportsView.profile(fromReportFilename: folderRow.name), "csvfolder")
    }

    // MARK: - The Reports list, free-text profile names

    @MainActor
    func testADottedProfilesFolderIsListedByItsSuffixAndReadsBackItsProfile() throws {
        try withReportsFixture(profile: "acme.jamfcloud.com") { reports, library in
            let own = "report_acme.jamfcloud.com_2026-10-04_091500_csv"
            // The second as a folder that could not be put back under its name is kept.
            for name in [own, own + ".recovered-1798158919"] {
                try FileManager.default.createDirectory(
                    at: reports.appendingPathComponent(name), withIntermediateDirectories: true)
                try "x".write(to: reports.appendingPathComponent("\(name)/Cover.csv"),
                              atomically: true, encoding: .utf8)
    
                let rows = library.list(profile: "acme.jamfcloud.com")
                let row = try XCTUnwrap(rows.first { $0.name == name }, "\(rows.map(\.name))")
                let kind = name.contains(".recovered-") ? "CSV folder (kept)" : "CSV folder"
                XCTAssertEqual(row.source, kind)
                XCTAssertEqual(row.size, FileDisplay.size(1))
                XCTAssertEqual(library.url(profile: "acme.jamfcloud.com", reportName: name)?
                    .lastPathComponent, name)
                XCTAssertEqual(ReportsView.profile(fromReportFilename: name), "acme.jamfcloud.com")
                XCTAssertEqual(ReportsView.profile(
                    fromReportFilename: "report_acme.jamfcloud.com_2026-10-04_091500.xlsx"),
                               "acme.jamfcloud.com")
                XCTAssertEqual(ReportLibrary.kindLabel(forFilename: name), kind)
                let school = name.replacingOccurrences(of: "report_", with: "jamf_school_report_")
                XCTAssertEqual(ReportLibrary.kindLabel(forFilename: school), kind)
            }
        }
    }

    @MainActor
    func testALinkNamedAsAFolderAndAHugeFolderAreHandled() throws {
        try withReportsFixture(profile: "linked") { reports, library in
            let fm = FileManager.default
            let outside = reports.deletingLastPathComponent()
                .appendingPathComponent("outside", isDirectory: true)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            let inside = reports.appendingPathComponent("real", isDirectory: true)
            try fm.createDirectory(at: inside, withIntermediateDirectories: true)
            try fm.createSymbolicLink(
                at: reports.appendingPathComponent("a_2026-10-04_091500_csv"),
                withDestinationURL: outside)
            try fm.createSymbolicLink(
                at: reports.appendingPathComponent("b_2026-10-04_091500_csv"),
                withDestinationURL: inside)
            let huge = reports.appendingPathComponent("c_2026-10-04_091500_csv")
            try fm.createDirectory(at: huge, withIntermediateDirectories: true)
            for n in 0...ReportLibrary.maxFolderEntriesRead {
                fm.createFile(atPath: huge.appendingPathComponent("f\(n).csv").path,
                              contents: Data("x".utf8))
            }

            let rows = library.list(profile: "linked")
            XCTAssertEqual(rows.map(\.name), ["c_2026-10-04_091500_csv"])
            XCTAssertEqual(rows.first?.size, "—", "too many entries to size")
        }
    }

    @MainActor
    private func withReportsFixture(
        profile: String, _ body: (URL, ReportLibrary) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-csv-lib-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(ProfileName.pathComponent(profile), isDirectory: true)
        let reports = workspace.appendingPathComponent("Generated Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        try body(reports, ReportLibrary())
    }

    // MARK: - Helpers

    private func folder(of workbook: URL) -> URL { ReportEngine.csvFolderURL(besideWorkbook: workbook) }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func scratchURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-csvf-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    private final class Counter: Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)
        /// 1 for the first call.
        func next() -> Int { count.withLock { $0 += 1; return $0 } }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.lock(); stored.append(line.text); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private func fixtureData(_ kinds: [String], in scratch: URL) throws -> URL {
        let dataDir = scratch.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        for kind in kinds {
            try TestFixtures.copyDir("jamf-cli-data/\(kind)",
                                     to: dataDir.appendingPathComponent(kind, isDirectory: true))
        }
        return dataDir
    }

    /// A scratch folder that is also the workspaces root, so nothing generate writes beside the
    /// workbook can reach a real workspace.
    private func withScratch(_ body: (URL) async throws -> Void) async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-csvfolder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", scratch.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: scratch)
        }
        try await body(scratch)
    }

    /// Every workbook tab has a CSV of its name holding the same rows, and the folder holds
    /// nothing else.
    private func assertFolderMatches(
        _ tabs: [XLSXReader.Tab], folder: URL, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        var expectedFiles: [String] = []
        for tab in tabs where !tab.rows.isEmpty {
            let name = ProfileName.pathComponent(tab.name) + ".csv"
            expectedFiles.append(name)
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            let csv = Self.parseCSV(text)
            XCTAssertEqual(csv.count, tab.rows.count, "\(tab.name): row count", file: file, line: line)
            for (index, row) in tab.rows.enumerated() where index < csv.count {
                XCTAssertEqual(csv[index].count, row.count, "\(tab.name) row \(index)",
                               file: file, line: line)
                for (column, cell) in row.enumerated() where column < csv[index].count {
                    XCTAssertTrue(
                        XLSXReader.matches(cell, csv: csv[index][column]),
                        "\(tab.name) r\(index + 1)c\(column + 1): \(cell) vs \(csv[index][column])",
                        file: file, line: line)
                }
            }
        }
        XCTAssertEqual(try names(in: folder), expectedFiles.sorted(), file: file, line: line)
    }

    /// RFC 4180, without trimming: the guard's leading tab must survive.
    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var scalars = Array(text.unicodeScalars)[...]
        while let scalar = scalars.popFirst() {
            if quoted {
                if scalar == "\"" {
                    if scalars.first == "\"" { field.unicodeScalars.append(scalar); scalars.removeFirst() }
                    else { quoted = false }
                } else { field.unicodeScalars.append(scalar) }
            } else if scalar == "\"" { quoted = true }
            else if scalar == "," { row.append(field); field = "" }
            else if scalar == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else { field.unicodeScalars.append(scalar) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

/// A minimal `.xlsx` reader for the writer's own output: shared and inline strings, numbers
/// and booleans, as a dense grid per tab.
enum XLSXReader {
    struct Tab {
        let name: String
        let rows: [[Cell]]
    }
    enum Cell: CustomStringConvertible {
        case text(String), number(Double), bool(Bool), blank
        var description: String {
            switch self {
            case .text(let s): return "text(\(s.debugDescription))"
            case .number(let n): return "number(\(n))"
            case .bool(let b): return "bool(\(b))"
            case .blank: return "blank"
            }
        }
    }

    /// True when `csv` is how `cell` is written to a CSV: a percentage-format number reads as
    /// `83.3%`, so a CSV number with a `%` is compared as a percentage.
    static func matches(_ cell: Cell, csv: String) -> Bool {
        switch cell {
        case .blank: return csv.isEmpty
        case .text(let s): return csv == s
        case .bool(let b): return csv == (b ? "true" : "false")
        case .number(let n):
            if csv.hasSuffix("%"), let percent = Double(csv.dropLast()) {
                return abs(percent / 100 - n) < 0.0006
            }
            guard let value = Double(csv) else { return false }
            return abs(value - n) < 1e-9 * max(1, abs(n))
        }
    }

    static func tabs(of xlsx: URL) throws -> [Tab] {
        let archive = try Archive(url: xlsx, accessMode: .read)
        func entry(_ path: String) throws -> String {
            let found = try XCTUnwrap(archive[path], path)
            var data = Data()
            _ = try archive.extract(found) { data.append($0) }
            return String(decoding: data, as: UTF8.self)
        }
        let shared = try entry("xl/sharedStrings.xml").matches(of: #/(?s)<si><t[^>]*>(.*?)</t></si>/#)
            .map { unescape(String($0.output.1)) }
        let names = try entry("xl/workbook.xml").matches(of: #/<sheet name="([^"]*)"/#)
            .map { unescape(String($0.output.1)) }
        return try names.enumerated().map { index, name in
            Tab(name: name, rows: grid(try entry("xl/worksheets/sheet\(index + 1).xml"), shared))
        }
    }

    private static func grid(_ xml: String, _ shared: [String]) -> [[Cell]] {
        var cells: [Int: [Int: Cell]] = [:]
        let pattern = #/(?s)<c r="([A-Z]+)(\d+)"([^>]*?)(?:/>|>(.*?)</c>)/#
        for match in xml.matches(of: pattern) {
            let attrs = String(match.output.3)
            let body = match.output.4.map(String.init) ?? ""
            let value = body.firstMatch(of: #/(?s)<v>(.*?)</v>/#).map { String($0.output.1) }
            let inline = body.firstMatch(of: #/(?s)<t[^>]*>(.*?)</t>/#).map { String($0.output.1) }
            let cell: Cell
            if attrs.contains("t=\"s\""), let value, let index = Int(value) {
                cell = .text(shared[index])
            } else if attrs.contains("t=\"inlineStr\"") {
                cell = .text(unescape(inline ?? ""))
            } else if attrs.contains("t=\"b\""), let value {
                cell = .bool(value == "1")
            } else if let value, let number = Double(value) {
                cell = .number(number)
            } else {
                cell = .blank
            }
            let column = String(match.output.1).unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
            cells[(Int(match.output.2) ?? 1) - 1, default: [:]][column] = cell
        }
        guard let lastRow = cells.keys.max() else { return [] }
        let width = (cells.values.flatMap(\.keys).max() ?? 0) + 1
        return (0...lastRow).map { row in (0..<width).map { cells[row]?[$0] ?? .blank } }
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
