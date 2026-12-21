import Foundation
import XCTest
@testable import JamfReports

/// `output.latest_copy`: a run's files are copied into `Latest` in the reports folder under
/// their names without the time stamp, through the one step every generate path ends in
/// (`ReportEngine.sealRun`), and the dated files stay as they are.
final class LatestCopyTests: XCTestCase {

    private let profile = "latest-copy"
    private var root: URL!
    private var workspace: URL!
    private var reports: URL!

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-latest-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent("Jamf-Reports/\(profile)", isDirectory: true)
        reports = workspace.appendingPathComponent("Generated Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private var latest: URL { reports.appendingPathComponent("Latest", isDirectory: true) }

    private func config(_ output: String = "latest_copy: true") throws -> ReportConfig {
        try ConfigLoader.loadFromString("output:\n  \(output.replacingOccurrences(of: "\n", with: "\n  "))\n")
    }

    /// The files of one run, named as the writers name them, each holding `tag`.
    private struct Run {
        var workbook: URL
        var html: URL
        var pdf: URL
        var csvFolder: URL
        var all: [URL] { [workbook, html, pdf, csvFolder] }
    }

    private func layOutRun(
        stem: String = "jamf_report_latest-copy", stamp: String? = "2026-12-01_090000",
        tag: String, in folder: URL? = nil
    ) throws -> Run {
        let dir = folder ?? reports!
        let base = stamp.map { "\(stem)_\($0)" } ?? stem
        let run = Run(
            workbook: dir.appendingPathComponent("\(base).xlsx"),
            html: dir.appendingPathComponent("\(base).html"),
            pdf: dir.appendingPathComponent("\(base).pdf"),
            csvFolder: dir.appendingPathComponent("\(base)\(ReportEngine.csvFolderSuffix)",
                                                  isDirectory: true))
        for file in [run.workbook, run.html, run.pdf] {
            try Data("\(tag) \(file.pathExtension)".utf8).write(to: file)
        }
        let book = Workbook()
        book.addSheet("Overview").write(tag, row: 0, col: 0)
        book.addSheet("Devices").write("d-\(tag)", row: 0, col: 0)
        XCTAssertEqual(try book.writeCSVFolder(to: run.csvFolder), 2)
        return run
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    private func seal(
        _ run: Run, _ config: ReportConfig, lines: Lines = Lines()
    ) async -> Lines {
        await ReportEngine.sealRun(
            artifacts: run.all, config: config, profile: profile, onLine: lines.add)
        return lines
    }

    // MARK: - The name

    func testTheNameLosesItsStampAndKeepsItsKind() {
        let cases = [
            ("jamf_report_prod_2026-10-04_091500.xlsx", "jamf_report_prod.xlsx"),
            ("jamf_report_prod_2026-10-04_091500.html", "jamf_report_prod.html"),
            ("jamf_report_prod_2026-10-04_091500.pdf", "jamf_report_prod.pdf"),
            ("jamf_report_prod_2026-10-04_091500_csv", "jamf_report_prod_csv"),
            ("jamf_school_report_acme.example.com_2026-10-04_091500.xlsx",
             "jamf_school_report_acme.example.com.xlsx"),
            ("acme_inventory_prod_2026-10-04_091500.csv", "acme_inventory_prod.csv"),
            // Already fixed, or not a stamp at the end: left alone.
            ("jamf_report_prod.xlsx", "jamf_report_prod.xlsx"),
            ("jamf_report_prod_csv", "jamf_report_prod_csv"),
            ("jamf_report_2026-10-04_091500_prod.xlsx", "jamf_report_2026-10-04_091500_prod.xlsx"),
            ("_2026-10-04_091500.xlsx", "_2026-10-04_091500.xlsx"),
        ]
        for (name, fixed) in cases {
            XCTAssertEqual(ReportEngine.latestCopyName(of: name), fixed, name)
        }
    }

    // MARK: - Off writes nothing

    func testOffAbsentOrMistypedWritesNothing() async throws {
        let run = try layOutRun(tag: "a")
        for yaml in ["output:\n  latest_copy: false\n", "columns: {}\n",
                     "output:\n  latest_copy: maybe\n"] {
            let lines = await seal(run, try ConfigLoader.loadFromString(yaml))
            XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path), yaml)
            XCTAssertFalse(lines.all.contains { $0.contains("latest copy") }, yaml)
        }
        let nilConfig = Lines()
        await ReportEngine.sealRun(
            artifacts: run.all, config: nil, profile: profile, onLine: nilConfig.add)
        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))
        for file in run.all { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
    }

    func testAMistypedKeyReadsAsOffAndTheDoctorNamesIt() throws {
        let config = try ConfigLoader.loadFromString("output:\n  latest_copy: maybe\n")
        XCTAssertFalse(config.output?.writesLatestCopy ?? true)
        XCTAssertFalse(try ConfigLoader.loadFromString("columns: {}\n").output?.writesLatestCopy ?? false)
        let rows = ConfigDoctorService.fileReadBooleanRows(["output": ["latest_copy": "maybe"]])
        XCTAssertEqual(rows.map(\.id), ["config.value.output.latest_copy"])
        XCTAssertTrue(ConfigSchema.unknownKeys(in: ["output": ["latest_copy": true]]).isEmpty)
    }

    // MARK: - On writes the set

    func testOnCopiesEveryFileOfARunUnderTheFixedNamesAndLeavesTheDatedFiles() async throws {
        let run = try layOutRun(tag: "pro")
        let lines = await seal(run, try config())
        XCTAssertEqual(try names(in: latest), [
            "jamf_report_latest-copy.html", "jamf_report_latest-copy.pdf",
            "jamf_report_latest-copy.xlsx", "jamf_report_latest-copy_csv",
        ], "the manifest and its sidecars are not copied: \(lines.all)")
        for (fixed, dated) in [("jamf_report_latest-copy.xlsx", run.workbook),
                               ("jamf_report_latest-copy.html", run.html),
                               ("jamf_report_latest-copy.pdf", run.pdf)] {
            XCTAssertEqual(
                try Data(contentsOf: latest.appendingPathComponent(fixed)),
                try Data(contentsOf: dated), fixed)
            XCTAssertTrue(FileManager.default.fileExists(atPath: dated.path), "dated file stays")
        }
        let csv = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        XCTAssertEqual(try names(in: csv), ["Devices.csv", "Overview.csv"])
        XCTAssertEqual(
            try String(contentsOf: csv.appendingPathComponent("Devices.csv"), encoding: .utf8),
            "d-pro\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: run.csvFolder.path))
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("[ok] latest copy written: 4 items") },
                      "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.contains("[partial]") })
        // The dated files and their manifest are what the run wrote, with or without the copy.
        XCTAssertEqual(
            try names(in: reports).filter { $0.hasSuffix(".manifest.json") },
            ["jamf_report_latest-copy_2026-12-01_090000.manifest.json"])
    }

    func testASchoolWorkbookAndItsCSVFolderGetTheSchoolNames() async throws {
        let run = try layOutRun(stem: "jamf_school_report_latest-copy", tag: "school")
        _ = await seal(Run(workbook: run.workbook, html: run.html, pdf: run.pdf,
                           csvFolder: run.csvFolder), try config())
        XCTAssertTrue(
            try names(in: latest).contains("jamf_school_report_latest-copy.xlsx"))
        XCTAssertEqual(
            try names(in: latest.appendingPathComponent("jamf_school_report_latest-copy_csv")),
            ["Devices.csv", "Overview.csv"])
    }

    func testACustomFilePrefixKeepsItsPrefix() async throws {
        let run = try layOutRun(stem: "acme_report_latest-copy", tag: "prefix")
        _ = await seal(run, try config("file_prefix: acme\nlatest_copy: true"))
        XCTAssertEqual(try names(in: latest), [
            "acme_report_latest-copy.html", "acme_report_latest-copy.pdf",
            "acme_report_latest-copy.xlsx", "acme_report_latest-copy_csv",
        ])
    }

    func testWithTimestampsOffTheNamesAreAlreadyFixedAndTheCopyIsStillMade() async throws {
        let run = try layOutRun(stamp: nil, tag: "fixed")
        _ = await seal(run, try config("timestamp_outputs: false\nlatest_copy: true"))
        XCTAssertEqual(try names(in: latest), [
            "jamf_report_latest-copy.html", "jamf_report_latest-copy.pdf",
            "jamf_report_latest-copy.xlsx", "jamf_report_latest-copy_csv",
        ])
    }

    func testASecondRunReplacesTheCopyAndNeverAddsToIt() async throws {
        let first = try layOutRun(stamp: "2026-12-01_090000", tag: "one")
        _ = await seal(first, try config())
        let second = try layOutRun(stamp: "2026-12-02_090000", tag: "two")
        _ = await seal(second, try config())
        let kept = try names(in: latest)
        XCTAssertEqual(kept.count, 4, "\(kept)")
        XCTAssertEqual(
            try String(contentsOf: latest.appendingPathComponent("jamf_report_latest-copy.html"),
                       encoding: .utf8), "two html")
        XCTAssertEqual(
            try String(
                contentsOf: latest.appendingPathComponent("jamf_report_latest-copy_csv/Devices.csv"),
                encoding: .utf8), "d-two\n")
        XCTAssertEqual(
            try names(in: latest.appendingPathComponent("jamf_report_latest-copy_csv")).count, 2)
        for file in first.all + second.all {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "dated files stay")
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: latest.path)
                .filter { $0.hasPrefix(".") }, [], "no staging entry is left behind")
    }

    func testAFileOutsideTheReportsFolderIsNotCopied() async throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let run = try layOutRun(tag: "away", in: elsewhere)
        let lines = await seal(run, try config())
        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: elsewhere.appendingPathComponent("Latest").path))
        XCTAssertFalse(lines.all.contains { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) })
    }

    // MARK: - A refused or failed copy

    func testALinkedLatestIsRefusedAndTheDatedFilesStand() async throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: latest, withDestinationURL: outside)
        let run = try layOutRun(tag: "link")
        let lines = await seal(run, try config())
        XCTAssertEqual(try names(in: outside), [], "nothing is written through the link")
        let warnings = lines.all.filter { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) }
        XCTAssertEqual(warnings.count, 1, "\(lines.all)")
        XCTAssertTrue(try XCTUnwrap(warnings.first).contains("symbolic link"), "\(warnings)")
        XCTAssertFalse(lines.all.contains { $0.contains("[partial]") })
        for file in run.all { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("[ok] run manifest written") })
    }

    func testAFileWhereLatestShouldBeIsRefused() async throws {
        try Data("not a folder".utf8).write(to: latest)
        let run = try layOutRun(tag: "file")
        let lines = await seal(run, try config())
        XCTAssertEqual(
            lines.all.filter { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) }.count, 1,
            "\(lines.all)")
        XCTAssertEqual(try String(contentsOf: latest, encoding: .utf8), "not a folder")
    }

    func testACopyThatFailsLogsAndTheRestAreStillCopiedAndTheDatedFilesStand() async throws {
        // A real folder at the fixed name of the PDF cannot be replaced by a file; a folder of
        // the CSV folder's name that holds other files is not replaced either.
        let blocked = latest.appendingPathComponent("jamf_report_latest-copy.pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let heldCSV = latest.appendingPathComponent("jamf_report_latest-copy_csv", isDirectory: true)
        try FileManager.default.createDirectory(at: heldCSV, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: heldCSV.appendingPathComponent("notes.txt"))
        let run = try layOutRun(tag: "fail")
        let lines = await seal(run, try config())
        let warnings = lines.all.filter { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) }
        XCTAssertEqual(warnings.count, 2, "\(lines.all)")
        XCTAssertTrue(warnings.contains { $0.contains("jamf_report_latest-copy.pdf") })
        XCTAssertTrue(warnings.contains { $0.contains("jamf_report_latest-copy_csv") })
        XCTAssertEqual(
            try String(contentsOf: latest.appendingPathComponent("jamf_report_latest-copy.xlsx"),
                       encoding: .utf8), "fail xlsx")
        XCTAssertEqual(try names(in: heldCSV), ["notes.txt"], "a person's folder is left whole")
        XCTAssertFalse(lines.all.contains { $0.contains("[partial]") })
        for file in run.all { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
    }

    func testALinkedSourceIsNotCopied() async throws {
        let run = try layOutRun(tag: "src")
        let target = root.appendingPathComponent("target.html")
        try Data("secret".utf8).write(to: target)
        try FileManager.default.removeItem(at: run.html)
        try FileManager.default.createSymbolicLink(at: run.html, withDestinationURL: target)
        let lines = await seal(run, try config())
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: latest.appendingPathComponent("jamf_report_latest-copy.html").path))
        XCTAssertTrue(lines.all.contains {
            $0.hasPrefix(ReportEngine.latestCopyFailureMarker) && $0.contains(".html")
        }, "\(lines.all)")
    }

    // MARK: - Kept out of

    func testTheReportsListAndTheArchiveSweepIgnoreLatest() async throws {
        let old = try layOutRun(stamp: "2026-11-01_090000", tag: "old")
        let new = try layOutRun(stamp: "2026-12-01_090000", tag: "new")
        _ = await seal(new, try config())
        XCTAssertTrue(FileManager.default.fileExists(atPath: latest.path))

        let listed = ReportLibrary().list(profile: profile).map(\.name)
        XCTAssertFalse(listed.contains("Latest"), "\(listed)")
        XCTAssertFalse(listed.contains { $0 == "jamf_report_latest-copy.xlsx" }, "\(listed)")
        XCTAssertTrue(listed.contains(new.workbook.lastPathComponent), "\(listed)")

        let archive = workspace.appendingPathComponent("Generated Reports/archive", isDirectory: true)
        ReportEngine(config: try config(), dataDir: workspace).archiveOldRuns(
            outputDir: reports, archiveDir: archive,
            stem: "jamf_report_latest-copy", keep: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.workbook.path), "the old run moved")
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.workbook.path))
        XCTAssertEqual(try names(in: latest).count, 4, "the copy is neither counted nor moved")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: latest.appendingPathComponent("jamf_report_latest-copy.xlsx").path))
    }
}
