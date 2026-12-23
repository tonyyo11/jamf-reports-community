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

    /// The time stamp the writers give a file made `day` days after a fixed start.
    private func stamp(day: Int = 0) -> String {
        ExportNaming.timestamp(Date(timeIntervalSince1970: 1_793_264_400 + Double(day) * 86_400))
    }

    private var proStem: String {
        ExportNaming.stem(for: .xlsx, profile: profile, schoolMode: false)
    }

    private func layOutRun(
        stem: String? = nil, day: Int = 0, stamped: Bool = true, tag: String, in folder: URL? = nil
    ) throws -> Run {
        let dir = folder ?? reports!
        let base = stamped ? "\(stem ?? proStem)_\(stamp(day: day))" : (stem ?? proStem)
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
            XCTAssertEqual(ReportEngine.latestCopyName(of: name, profile: "prod"), fixed, name)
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
        XCTAssertTrue(
            lines.all.contains { $0.hasPrefix("[ok] latest copy written: 4 of 4 files and folders") },
                      "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.contains("[partial]") })
        // The dated files and their manifest are what the run wrote, with or without the copy.
        XCTAssertEqual(
            try names(in: reports).filter { $0.hasSuffix(".manifest.json") },
            ["\(proStem)_\(stamp()).manifest.json"])
    }

    func testASchoolWorkbookAndItsCSVFolderGetTheSchoolNames() async throws {
        let run = try layOutRun(
            stem: ExportNaming.stem(
                for: .xlsx, profile: "acme.example.com", schoolMode: true), tag: "school")
        _ = await seal(run, try config())
        XCTAssertEqual(try names(in: latest), [
            "jamf_school_report_acme.example.com.html", "jamf_school_report_acme.example.com.pdf",
            "jamf_school_report_acme.example.com.xlsx", "jamf_school_report_acme.example.com_csv",
        ])
        XCTAssertEqual(
            try names(in: latest.appendingPathComponent("jamf_school_report_acme.example.com_csv")),
            ["Devices.csv", "Overview.csv"])
    }

    func testACustomFilePrefixKeepsItsPrefix() async throws {
        let run = try layOutRun(
            stem: ExportNaming.stem(
                for: .xlsx, profile: profile, schoolMode: false, prefix: "acme"), tag: "prefix")
        _ = await seal(run, try config("file_prefix: acme\nlatest_copy: true"))
        XCTAssertEqual(
            ReportEngine.latestCopyName(
                of: "acme_report_latest-copy_\(stamp()).xlsx", profile: profile),
            "acme_report_latest-copy.xlsx", "the stamp the writers give is the one stripped")
        XCTAssertEqual(try names(in: latest), [
            "acme_report_latest-copy.html", "acme_report_latest-copy.pdf",
            "acme_report_latest-copy.xlsx", "acme_report_latest-copy_csv",
        ])
    }

    func testWithTimestampsOffTheNamesAreAlreadyFixedAndTheCopyIsStillMade() async throws {
        let run = try layOutRun(stamped: false, tag: "fixed")
        _ = await seal(run, try config("timestamp_outputs: false\nlatest_copy: true"))
        XCTAssertEqual(try names(in: latest), [
            "jamf_report_latest-copy.html", "jamf_report_latest-copy.pdf",
            "jamf_report_latest-copy.xlsx", "jamf_report_latest-copy_csv",
        ])
    }

    func testASecondRunReplacesTheCopyAndNeverAddsToIt() async throws {
        let first = try layOutRun(day: 0, tag: "one")
        _ = await seal(first, try config())
        let second = try layOutRun(day: 1, tag: "two")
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
                .filter { $0.hasPrefix(".") && $0 != ReportEngine.latestListName }, [],
            "no staging entry is left behind")
    }

    // MARK: - Only what the app put there

    private func latestWarnings(_ lines: Lines) -> [String] {
        lines.all.filter { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) }
    }

    func testAHandMadeFolderAtALatestNameIsKept() async throws {
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appendingPathComponent("Devices.csv"))

        let lines = await seal(try layOutRun(tag: "run"), try config())

        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("Devices.csv"), encoding: .utf8),
            "mine")
        XCTAssertEqual(try names(in: folder), ["Devices.csv"])
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    func testAHandMadeFileAtALatestNameIsKept() async throws {
        try FileManager.default.createDirectory(at: latest, withIntermediateDirectories: true)
        let typed = latest.appendingPathComponent("jamf_report_latest-copy.html")
        try Data("mine".utf8).write(to: typed)

        let lines = await seal(try layOutRun(tag: "run"), try config())

        XCTAssertEqual(try String(contentsOf: typed, encoding: .utf8), "mine")
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    func testAFileAPersonAddedToTheCopiedFolderKeepsTheFolder() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        try Data("mine".utf8).write(to: folder.appendingPathComponent("notes.csv"))

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(
            try names(in: folder), ["Devices.csv", "Overview.csv", "notes.csv"])
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("Devices.csv"), encoding: .utf8),
            "d-one\n")
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    func testAReplacedCopyIsRemoved() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        _ = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(try names(in: latest).count, 4, "no replaced copy is left beside them")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: latest.path)
                .filter { $0.hasPrefix(".") && $0 != ReportEngine.latestListName }, [])
        XCTAssertEqual(
            try String(contentsOf: latest.appendingPathComponent("jamf_report_latest-copy.html"),
                       encoding: .utf8), "two html")
    }

    /// A run that stops between moving an entry aside and checking it may leave a person's file
    /// under that name, so the sweep of staging leftovers must never take it.
    func testAnEntryLeftAsideIsNeverSwept() throws {
        try FileManager.default.createDirectory(at: latest, withIntermediateDirectories: true)
        let aside = latest.appendingPathComponent(ReportEngine.asideName(for: "mine.html"))
        try Data("mine".utf8).write(to: aside)

        // The sweep ages an entry by its status-change time, so the clock moves instead.
        AtomicInstall.removeStaleStaging(
            in: latest, now: Date(timeIntervalSinceNow: 30 * 86_400), scope: .workspace)

        XCTAssertTrue(FileManager.default.fileExists(atPath: aside.path))
    }

    func testAnEditedCopyIsKeptAndTheOthersAreReplaced() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let html = latest.appendingPathComponent("jamf_report_latest-copy.html")
        let csv = latest.appendingPathComponent("jamf_report_latest-copy_csv/Devices.csv")
        try Data("mine".utf8).write(to: html)
        try Data("mine".utf8).write(to: csv)

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(try String(contentsOf: html, encoding: .utf8), "mine")
        XCTAssertEqual(try String(contentsOf: csv, encoding: .utf8), "mine")
        XCTAssertEqual(latestWarnings(lines).count, 2, "\(lines.all)")
        XCTAssertEqual(
            try String(contentsOf: latest.appendingPathComponent("jamf_report_latest-copy.pdf"),
                       encoding: .utf8), "two pdf")
    }

    func testAnUnreadableListReplacesNothing() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        try Data("not json".utf8).write(
            to: latest.appendingPathComponent(ReportEngine.latestListName))

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(
            try String(contentsOf: latest.appendingPathComponent("jamf_report_latest-copy.html"),
                       encoding: .utf8), "one html")
        let warnings = latestWarnings(lines)
        XCTAssertEqual(warnings.count, 4, "\(lines.all)")
        XCTAssertTrue(
            warnings.allSatisfy { $0.contains("list of copies cannot be read (") }, "\(warnings)")
    }

    func testAListThatCannotBeSavedIsSaidSo() async throws {
        try FileManager.default.createDirectory(
            at: latest.appendingPathComponent(ReportEngine.latestListName),
            withIntermediateDirectories: true)

        let lines = await seal(try layOutRun(tag: "run"), try config())

        XCTAssertEqual(try names(in: latest).count, 4)
        XCTAssertTrue(
            latestWarnings(lines).contains { $0.contains("list of copies was not saved") },
            "\(lines.all)")
    }

    func testFinderFilesDoNotKeepTheCopiedFolder() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        for name in [".DS_Store", "._Devices.csv"] {
            try Data("finder".utf8).write(to: folder.appendingPathComponent(name))
        }

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(latestWarnings(lines), [])
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("Devices.csv"), encoding: .utf8),
            "d-two\n")
    }

    /// A copy that cannot be read is not thereby a person's file: the warning says what failed.
    func testACopyThatCannotBeReadIsKeptAndTheReadFailureIsNamed() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let html = latest.appendingPathComponent("jamf_report_latest-copy.html")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: html.path)

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertTrue(FileManager.default.fileExists(atPath: html.path))
        let warnings = latestWarnings(lines)
        XCTAssertEqual(warnings.count, 1, "\(lines.all)")
        XCTAssertFalse(warnings.contains { $0.contains("not the copy the app made") },
                       "\(warnings)")
    }

    /// With stamps off some writers (Generate HTML and PDF) still stamp their names, so the
    /// stamp is told from the name itself, never from the setting.
    func testStampedNamesStillLoseTheirStampWhenStampsAreOff() async throws {
        _ = await seal(try layOutRun(tag: "a"),
                       try config("timestamp_outputs: false\nlatest_copy: true"))
        XCTAssertEqual(try names(in: latest), [
            "jamf_report_latest-copy.html", "jamf_report_latest-copy.pdf",
            "jamf_report_latest-copy.xlsx", "jamf_report_latest-copy_csv",
        ])
    }

    func testAFolderThatCannotBeListedIsNotTakenForAnEmptyOne() throws {
        let folder = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        XCTAssertFalse(Workbook.holdsOnlyCSVFiles(folder))
    }

    func testAnEmptyCSVFolderDoesNotReplaceTheCopy() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let second = try layOutRun(day: 1, tag: "two")
        for name in try names(in: second.csvFolder) {
            try FileManager.default.removeItem(at: second.csvFolder.appendingPathComponent(name))
        }

        let lines = await seal(second, try config())

        XCTAssertEqual(
            try names(in: latest.appendingPathComponent("jamf_report_latest-copy_csv")),
            ["Devices.csv", "Overview.csv"])
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    /// A person's file is judged where it lies, so a run that stops never leaves it moved. A
    /// locked file cannot be renamed, so only a check in place can say what it is.
    func testAHandMadeFileIsNeverMoved() async throws {
        try FileManager.default.createDirectory(at: latest, withIntermediateDirectories: true)
        let typed = latest.appendingPathComponent("jamf_report_latest-copy.html")
        try Data("mine".utf8).write(to: typed)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: typed.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: typed.path)
        }

        let lines = await seal(try layOutRun(tag: "run"), try config())

        XCTAssertTrue(
            latestWarnings(lines).contains { $0.contains("not the copy the app made") },
            "\(lines.all)")
    }

    func testADotUnderscoreFolderKeepsTheCopiedFolder() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let mine = latest.appendingPathComponent("jamf_report_latest-copy_csv/._mine")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertTrue(FileManager.default.fileExists(atPath: mine.path))
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    private var list: URL { latest.appendingPathComponent(ReportEngine.latestListName) }
    private var copiedHTML: URL {
        latest.appendingPathComponent("jamf_report_latest-copy.html")
    }

    /// One run over copies the list no longer vouches for: nothing is replaced or removed.
    private func assertNothingIsReplaced(
        saying reason: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        XCTAssertEqual(try String(contentsOf: copiedHTML, encoding: .utf8), "one html",
                       file: file, line: line)
        XCTAssertEqual(try names(in: latest).count, 4, file: file, line: line)
        let warnings = latestWarnings(lines).filter { $0.contains(reason) }
        XCTAssertEqual(warnings.count, 4, "\(lines.all)", file: file, line: line)
    }

    func testAMissingListMakesNothingOurs() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        try FileManager.default.removeItem(at: list)

        try await assertNothingIsReplaced(saying: "not the copy the app made")
    }

    /// Two Macs write one list: the later write can drop the other's entries.
    func testALostUpdateOfTheListKeepsTheCopies() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        try Data("{}".utf8).write(to: list)

        try await assertNothingIsReplaced(saying: "not the copy the app made")
    }

    /// The entries are all true, so only the size limit refuses them.
    func testAnOversizedListMakesNothingOurs() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        var entries = try JSONDecoder().decode(
            [String: String].self, from: try Data(contentsOf: list))
        entries["padding"] = String(repeating: "0", count: 5 * 1_048_576)
        try JSONEncoder().encode(entries).write(to: list)

        try await assertNothingIsReplaced(saying: "list of copies cannot be read")
    }

    func testALinkedListMakesNothingOurs() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let elsewhere = root.appendingPathComponent("list.json")
        try FileManager.default.moveItem(at: list, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: list, withDestinationURL: elsewhere)

        try await assertNothingIsReplaced(saying: "list of copies cannot be read")
    }

    /// An entry that names a place outside `Latest` and its folders is dropped, and a name that
    /// only holds two dots is kept.
    func testTheListKeepsOnlyNamesInLatest() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        var entries = try JSONDecoder().decode(
            [String: String].self, from: try Data(contentsOf: list))
        let outside = ["../out.html", "..", "/etc/hosts", "a/b/c.csv", "x_csv/..", ""]
        for name in outside + ["a..b.html"] { entries[name] = "00" }
        try JSONEncoder().encode(entries).write(to: list)

        _ = await seal(try layOutRun(day: 1, tag: "two"), try config())

        let kept = try JSONDecoder().decode(
            [String: String].self, from: try Data(contentsOf: list))
        XCTAssertEqual(outside.filter { kept[$0] != nil }, [])
        XCTAssertNotNil(kept["a..b.html"])
        XCTAssertEqual(try String(contentsOf: copiedHTML, encoding: .utf8), "two html")
    }

    /// Some shares give an entry a new file number when it is renamed. The same content moved
    /// aside is the same copy: the number decides nothing.
    func testANewFileNumberAfterTheMoveDoesNotStopTheCopy() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let renumber: @Sendable (URL, URL) -> Void = { _, aside in
            let twin = aside.appendingPathExtension("twin")
            try? FileManager.default.copyItem(at: aside, to: twin)
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: twin, to: aside)
        }

        var lines = Lines()
        try await ReportEngine.$latestMovedAside.withValue(renumber) {
            lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        XCTAssertEqual(latestWarnings(lines), [])
        XCTAssertEqual(try String(contentsOf: copiedHTML, encoding: .utf8), "two html")
        XCTAssertEqual(
            try String(
                contentsOf: latest.appendingPathComponent("jamf_report_latest-copy_csv/Devices.csv"),
                encoding: .utf8), "d-two\n")
    }

    func testACopyChangedWhileItIsCheckedIsPutBack() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let edit: @Sendable (URL, URL) -> Void = { final, aside in
            guard final.pathExtension == "html" else { return }
            try? Data("ONE HTML".utf8).write(to: aside)  // the size of "one html"
        }

        var lines = Lines()
        try await ReportEngine.$latestMovedAside.withValue(edit) {
            lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        XCTAssertEqual(try String(contentsOf: copiedHTML, encoding: .utf8), "ONE HTML")
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    /// A save that keeps the size and time is seen by content, and the old copy stays.
    func testACopyChangedKeepingItsSizeAndTimeIsNotRemoved() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let edit: @Sendable (URL, URL) -> Void = { final, aside in
            guard final.pathExtension == "html" else { return }
            var info = stat()
            guard lstat(aside.path, &info) == 0,
                  let handle = try? FileHandle(forWritingTo: aside) else { return }
            try? handle.write(contentsOf: Data("ONE HTML".utf8))  // the size of "one html"
            try? handle.close()
            var times = [info.st_atimespec, info.st_mtimespec]
            _ = utimensat(AT_FDCWD, aside.path, &times, 0)
        }

        var lines = Lines()
        try await ReportEngine.$latestMovedAside.withValue(edit) {
            lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        XCTAssertEqual(try String(contentsOf: copiedHTML, encoding: .utf8), "two html")
        let kept = try names(in: latest).filter { $0.hasPrefix("jamf_report_latest-copy.html.") }
        XCTAssertEqual(kept.count, 1, "\(kept)")
        XCTAssertEqual(
            try String(
                contentsOf: latest.appendingPathComponent(try XCTUnwrap(kept.first)),
                encoding: .utf8), "ONE HTML")
        XCTAssertEqual(
            lines.all.filter { $0.hasPrefix(ReportEngine.latestLeftoverMarker) }.count, 1,
            "\(lines.all)")
    }

    func testAFileInTheCopiedFolderChangedKeepingItsSizeAndTimeIsNotRemoved() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let edit: @Sendable (URL, URL) -> Void = { final, aside in
            guard final.lastPathComponent.hasSuffix("_csv") else { return }
            let file = aside.appendingPathComponent("Devices.csv")
            var info = stat()
            guard lstat(file.path, &info) == 0,
                  let handle = try? FileHandle(forWritingTo: file) else { return }
            try? handle.write(contentsOf: Data("D-ONE\n".utf8))  // the size of "d-one\n"
            try? handle.close()
            var times = [info.st_atimespec, info.st_mtimespec]
            _ = utimensat(AT_FDCWD, file.path, &times, 0)
        }

        var lines = Lines()
        try await ReportEngine.$latestMovedAside.withValue(edit) {
            lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        let kept = try names(in: latest).filter { $0.hasPrefix("jamf_report_latest-copy_csv.") }
        XCTAssertEqual(kept.count, 1, "\(kept)")
        let aside = latest.appendingPathComponent(try XCTUnwrap(kept.first))
        XCTAssertEqual(
            try String(contentsOf: aside.appendingPathComponent("Devices.csv"), encoding: .utf8),
            "D-ONE\n")
        XCTAssertEqual(
            lines.all.filter { $0.hasPrefix(ReportEngine.latestLeftoverMarker) }.count, 1,
            "\(lines.all)")
    }

    func testAFileAddedToTheFolderWhileItIsCheckedPutsItBack() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        let add: @Sendable (URL, URL) -> Void = { final, aside in
            guard final.lastPathComponent.hasSuffix("_csv") else { return }
            try? Data("mine".utf8).write(to: aside.appendingPathComponent("notes.csv"))
        }

        var lines = Lines()
        try await ReportEngine.$latestMovedAside.withValue(add) {
            lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        XCTAssertEqual(try names(in: folder), ["Devices.csv", "Overview.csv", "notes.csv"])
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    func testACopiedFolderThatCannotBeListedIsKept() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("Devices.csv"), encoding: .utf8),
            "d-one\n")
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    func testTheListDropsAFileTheNewFolderNoLongerHolds() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let second = try layOutRun(day: 1, tag: "two")
        try FileManager.default.removeItem(
            at: second.csvFolder.appendingPathComponent("Devices.csv"))

        _ = await seal(second, try config())

        let kept = try JSONDecoder().decode(
            [String: String].self, from: try Data(contentsOf: list))
        XCTAssertNil(kept["jamf_report_latest-copy_csv/Devices.csv"])
        XCTAssertNotNil(kept["jamf_report_latest-copy_csv/Overview.csv"])
    }

    /// A peer Mac's copy that lands at the free name is not written over, and the one moved
    /// aside is kept under a name the warning gives.
    func testAFileThatLandsAtTheNameMeanwhileIsNotWrittenOver() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let arrive: @Sendable (URL, URL) -> Void = { final, _ in
            guard final.pathExtension == "html" else { return }
            try? Data("theirs".utf8).write(to: final)
        }

        var lines = Lines()
        try await ReportEngine.$latestMovedAside.withValue(arrive) {
            lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        XCTAssertEqual(try String(contentsOf: copiedHTML, encoding: .utf8), "theirs")
        let recovered = try names(in: latest).filter { $0.contains(".recovered-") }
        XCTAssertEqual(recovered.count, 1)
        XCTAssertTrue(
            latestWarnings(lines).contains { $0.contains(recovered.first ?? "-") },
            "\(lines.all)")
    }

    /// `Latest` swapped for a link while a copy is replaced: every later step stays in the folder
    /// that was opened, and nothing where the link leads is written, moved or removed.
    func testSwappingLatestForALinkMidRunLeavesTheTargetAlone() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let held = root.appendingPathComponent("held", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        let latest = self.latest
        let swap: @Sendable (URL, URL) -> Void = { final, aside in
            let files = FileManager.default
            guard final.pathExtension == "html", !files.fileExists(atPath: held.path)
            else { return }
            try? files.createDirectory(at: outside, withIntermediateDirectories: true)
            try? files.moveItem(at: latest, to: held)
            // What a step by path would act on there: the copy moved aside and the staged one.
            for name in (try? files.contentsOfDirectory(atPath: held.path)) ?? []
            where name == aside.lastPathComponent
                || name.hasPrefix(".\(final.lastPathComponent).tmp-") {
                try? files.copyItem(
                    at: held.appendingPathComponent(name), to: outside.appendingPathComponent(name))
            }
            try? files.createSymbolicLink(at: latest, withDestinationURL: outside)
        }

        try await ReportEngine.$latestMovedAside.withValue(swap) {
            _ = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        let there = try FileManager.default.contentsOfDirectory(atPath: outside.path).sorted()
        XCTAssertEqual(there.count, 2, "\(there)")
        XCTAssertEqual(
            try there.map { try String(contentsOf: outside.appendingPathComponent($0),
                                       encoding: .utf8) },
            ["two html", "one html"])
        XCTAssertEqual(
            try String(contentsOf: held.appendingPathComponent("jamf_report_latest-copy.html"),
                       encoding: .utf8),
            "two html", "the copy went into the folder that was opened")
    }

    /// The list is saved as each copy lands, so a run stopped part way leaves the earlier ones
    /// listed and the next run replaces them.
    func testTheListIsSavedAsEachCopyLands() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let before = try Data(contentsOf: list)
        let list = self.list
        let seen = Lines()
        let count = Lines()
        let watch: @Sendable (URL, URL) -> Void = { _, _ in
            count.add(.init(timestamp: Date(), level: .ok, text: "moved"))
            guard count.all.count == 2 else { return }
            let now = (try? Data(contentsOf: list)) ?? Data()
            seen.add(.init(timestamp: Date(), level: .ok, text: now == before ? "old" : "new"))
        }

        try await ReportEngine.$latestMovedAside.withValue(watch) {
            _ = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        XCTAssertEqual(seen.all, ["new"])
    }

    func testAFileAPersonRemovedFromTheCopiedFolderKeepsTheFolder() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Devices.csv"))

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(try names(in: folder), ["Overview.csv"])
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    /// A volume that keeps extended attributes as `._` files can leave one in the staged folder;
    /// a list that recorded it must not make the folder a person's for good.
    func testAListedFinderFileDoesNotKeepTheCopiedFolderForGood() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        try Data("finder".utf8).write(to: folder.appendingPathComponent("._Devices.csv"))
        var entries = try JSONDecoder().decode(
            [String: String].self, from: try Data(contentsOf: list))
        entries["jamf_report_latest-copy_csv/._Devices.csv"] = "00"
        try JSONEncoder().encode(entries).write(to: list)

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(latestWarnings(lines), [])
        XCTAssertEqual(
            lines.all.filter { $0.hasPrefix(ReportEngine.latestLeftoverMarker) }, [])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: latest.path)
                .filter { $0.contains(".aside-") }, [],
            "the old folder is gone, not kept aside")
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("Devices.csv"), encoding: .utf8),
            "d-two\n")
    }

    /// Only the files the run copied are installed and listed as the app's.
    func testAFileAddedToTheStagedFolderIsNotInstalled() async throws {
        let latest = self.latest
        let plant: @Sendable () -> Void = {
            let files = FileManager.default
            for name in (try? files.contentsOfDirectory(atPath: latest.path)) ?? []
            where name.hasPrefix(".") && name.contains("_csv.tmp-") {
                try? Data("theirs".utf8).write(
                    to: latest.appendingPathComponent(name).appendingPathComponent("added.csv"))
            }
        }

        var lines = Lines()
        try await BoundedFile.$afterCopyOpen.withValue(plant) {
            lines = await seal(try layOutRun(tag: "run"), try config())
        }

        XCTAssertFalse(try names(in: latest).contains("jamf_report_latest-copy_csv"),
                       "\(lines.all)")
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: latest.path)
                .filter { $0.contains(".tmp-") }, [])
    }

    func testAFileEditedInTheFolderWhileItIsCheckedPutsItBack() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let edit: @Sendable (URL, URL) -> Void = { final, aside in
            guard final.lastPathComponent.hasSuffix("_csv") else { return }
            // The size of "d-one\n".
            try? Data("D-ONE\n".utf8).write(to: aside.appendingPathComponent("Devices.csv"))
        }

        var lines = Lines()
        try await ReportEngine.$latestMovedAside.withValue(edit) {
            lines = await seal(try layOutRun(day: 1, tag: "two"), try config())
        }

        let edited = latest.appendingPathComponent("jamf_report_latest-copy_csv/Devices.csv")
        XCTAssertEqual(try String(contentsOf: edited, encoding: .utf8), "D-ONE\n")
        XCTAssertEqual(latestWarnings(lines).count, 1, "\(lines.all)")
    }

    /// What was added or changed after the check is not removed with the replaced copy.
    func testRemovingAReplacedFolderKeepsWhatWasNotChecked() throws {
        let folder = root.appendingPathComponent("held", isDirectory: true)
        let aside = folder.appendingPathComponent("aside", isDirectory: true)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        for name in ["kept.csv", "changed.csv"] {
            try Data("x".utf8).write(to: aside.appendingPathComponent(name))
        }
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY)
        defer { close(descriptor) }
        let stamps = try XCTUnwrap(ReportEngine.fileStamps("aside", in: descriptor))
        try Data("longer".utf8).write(to: aside.appendingPathComponent("changed.csv"))
        try Data("late".utf8).write(to: aside.appendingPathComponent("late.csv"))

        XCTAssertNotNil(ReportEngine.removeReplaced(
            "aside", stamps: stamps, hashes: [:], in: descriptor))

        XCTAssertEqual(try names(in: aside), ["changed.csv", "late.csv"])
    }

    func testTheSweepOfAHeldFolderStaysInItWhateverItsPathNames() throws {
        let folder = root.appendingPathComponent("held", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = AtomicInstall.stagedName(for: "old.html")
        try Data("x".utf8).write(to: folder.appendingPathComponent(stale))
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY)
        defer { close(descriptor) }
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: folder.appendingPathComponent(stale))

        AtomicInstall.removeStaleStaging(
            inFolder: descriptor, now: Date(timeIntervalSinceNow: 30 * 86_400), scope: .workspace)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: moved.appendingPathComponent(stale).path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(stale).path))
    }

    /// Where a volume has no exclusive rename, a name that is taken is still left alone.
    func testTheRenameFallbackNeverWritesOverAName() throws {
        let folder = root.appendingPathComponent("held", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: folder.appendingPathComponent("staged"))
        try Data("mine".utf8).write(to: folder.appendingPathComponent("taken"))
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY)
        defer { close(descriptor) }

        XCTAssertThrowsError(
            try AtomicInstall.renameIfFree("staged", as: "taken", inFolder: descriptor)) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .EEXIST)
        }
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent("taken"), encoding: .utf8), "mine")
        try AtomicInstall.renameIfFree("staged", as: "free", inFolder: descriptor)
        XCTAssertEqual(try names(in: folder), ["free", "taken"])
    }

    /// A name that differs from a listed one only by a byte order mark is another file.
    func testAFileWithAByteOrderMarkInItsNameKeepsTheCopiedFolder() async throws {
        _ = await seal(try layOutRun(day: 0, tag: "one"), try config())
        let folder = latest.appendingPathComponent("jamf_report_latest-copy_csv")
        try Data("mine".utf8).write(to: folder.appendingPathComponent("\u{FEFF}Devices.csv"))

        let lines = await seal(try layOutRun(day: 1, tag: "two"), try config())

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 3)
        XCTAssertEqual(
            latestWarnings(lines).filter { $0.contains("not the copy the app made") }.count, 1,
            "\(lines.all)")
    }

    func testAProfileNamedLikeARunTimeStillLosesItsStamp() {
        XCTAssertEqual(
            ReportEngine.latestCopyName(
                of: "jamf_report_060000_2026-12-22_060000.xlsx", profile: "060000"),
            "jamf_report_060000.xlsx")
    }

    func testAPanelExportIsNotCopied() async throws {
        let run = try layOutRun(tag: "panel")

        await ReportEngine.sealRun(
            artifacts: [run.pdf], config: try config(), profile: profile,
            copiesLatest: false, onLine: nil)

        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))
    }

    /// A file a save panel named is not copied: both exports of the Reports screen say so.
    func testTheReportsScreensSavePanelExportsAreNotCopied() throws {
        let view = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/ReportsView.swift"),
            encoding: .utf8)
        for call in ["bridge.generatePDF(", "bridge.exportInventoryCSV("] {
            let calls = view.components(separatedBy: call).dropFirst()
            XCTAssertFalse(calls.isEmpty, call)
            for arguments in calls {
                XCTAssertTrue(arguments.prefix(120).contains("copiesLatest: false"), call)
            }
        }
    }

    func testAProfileNamedLikeAStampKeepsItsName() {
        let profile = "prod_2026-01-01_120000"
        let name = "jamf_report_\(profile).xlsx"
        XCTAssertEqual(ReportEngine.latestCopyName(of: name, profile: profile), name)
        XCTAssertEqual(
            ReportEngine.latestCopyName(
                of: "jamf_report_\(profile)_\(stamp()).xlsx", profile: profile), name)
    }

    /// The seal passes the run's profile to the name rule.
    func testARunOfAProfileNamedLikeAStampCopiesUnderItsWholeName() async throws {
        let profile = "lab_2026-01-01_120000"
        let folder = root.appendingPathComponent(
            "Jamf-Reports/\(profile)/Generated Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "jamf_report_\(profile).html"
        let file = folder.appendingPathComponent(name)
        try Data("lab".utf8).write(to: file)

        await ReportEngine.sealRun(
            artifacts: [file], config: try config(), profile: profile, onLine: nil)

        XCTAssertEqual(try names(in: folder.appendingPathComponent("Latest")), [name])
    }

    func testAFileOutsideTheReportsFolderIsNotCopied() async throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let run = try layOutRun(tag: "away", in: elsewhere)
        let lines = await seal(run, try config())
        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: elsewhere.appendingPathComponent("Latest").path))
        let warnings = lines.all.filter { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) }
        XCTAssertEqual(warnings.count, 1, "\(lines.all)")
        XCTAssertTrue(try XCTUnwrap(warnings.first).contains("4 file(s)"), "\(warnings)")
        XCTAssertTrue(try XCTUnwrap(warnings.first).contains("outside the reports folder"))
    }

    /// The run manifest and `Latest`, in a reports folder that stopped being writable.
    func testAFolderThatCannotBeWrittenIsNamedOnceForTheManifestAndOnceForLatest() async throws {
        let run = try layOutRun(tag: "locked")
        let place = try XCTUnwrap(reports)
        chmod(place.path, 0o500)
        defer { chmod(place.path, 0o700) }
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: place.path), "the folder stayed writable")
        let warnings = await seal(run, try config()).all.filter { $0.hasPrefix("[warn]") }
        let ending = "” could not be written in the folder “\(place.lastPathComponent)”: "
        XCTAssertEqual(warnings.count, 2, "\(warnings)")
        XCTAssertTrue(warnings.first?.contains(ending) == true, "\(warnings)")
        XCTAssertTrue(
            warnings.last?.hasPrefix(ReportEngine.latestCopyFailureMarker + "“Latest" + ending)
                == true, "\(warnings)")
        XCTAssertFalse(warnings.contains { $0.contains(place.path) }, "\(warnings)")
    }

    func testAFileNamedInASavePanelIsNotCopied() async throws {
        let run = try layOutRun(tag: "named")
        let typed = reports.appendingPathComponent("Q4 board.pdf")
        try Data("board".utf8).write(to: typed)
        let lines = Lines()
        await ReportEngine.sealRun(
            artifacts: run.all + [typed], config: try config(), profile: profile, onLine: lines.add)
        let copied = try names(in: latest)
        XCTAssertFalse(copied.contains("Q4 board.pdf"), "\(copied)")
        XCTAssertEqual(copied.count, 4)
        XCTAssertFalse(lines.all.contains { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) })
    }

    func testACopyKeepsTheModeAndModificationTimeOfItsSource() async throws {
        let run = try layOutRun(tag: "mode")
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        for (file, mode) in [(run.workbook, 0o644), (run.html, 0o600), (run.pdf, 0o640)] {
            try FileManager.default.setAttributes(
                [.posixPermissions: mode, .modificationDate: when], ofItemAtPath: file.path)
        }
        _ = await seal(run, try config())
        for (file, mode) in [("xlsx", 0o644), ("html", 0o600), ("pdf", 0o640)] {
            let copy = latest.appendingPathComponent("\(proStem).\(file)")
            let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode, file)
            XCTAssertEqual(
                (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                when.timeIntervalSince1970, accuracy: 1, file)
        }
    }

    func testAFolderOtherUsersCanWriteIsNotUsedAsLatest() async throws {
        try FileManager.default.createDirectory(
            at: latest, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o777])
        chmod(latest.path, 0o777)
        let run = try layOutRun(tag: "open")
        let lines = await seal(run, try config())
        XCTAssertEqual(try names(in: latest), [])
        XCTAssertEqual(
            lines.all.filter { $0.hasPrefix(ReportEngine.latestCopyFailureMarker) }.count, 1,
            "\(lines.all)")
        for file in run.all { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
    }

    func testACSVFileWithACapitalExtensionIsCopiedToo() async throws {
        let run = try layOutRun(tag: "caps")
        try FileManager.default.moveItem(
            at: run.csvFolder.appendingPathComponent("Devices.csv"),
            to: run.csvFolder.appendingPathComponent("Devices.CSV"))
        let lines = await seal(run, try config())
        XCTAssertEqual(
            try names(in: latest.appendingPathComponent("\(proStem)_csv")),
            ["Devices.CSV", "Overview.csv"], "\(lines.all)")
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
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: latest.path)
                .filter { $0.hasPrefix(".") && $0 != ReportEngine.latestListName }, [],
            "a failed copy leaves no staging entry")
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

    func testConfigDoctorLooksForConflictCopiesInLatest() throws {
        try FileManager.default.createDirectory(at: latest, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: latest.appendingPathComponent("\(proStem) (conflicted copy).xlsx"))
        let inputs = ConfigDoctorService.cloudStorageInputs(profile: profile)
        XCTAssertEqual(inputs.conflictCopies, ["\(proStem) (conflicted copy).xlsx"])
    }


    func testTheReportsListAndTheArchiveSweepIgnoreLatest() async throws {
        let old = try layOutRun(day: -30, tag: "old")
        let new = try layOutRun(day: 0, tag: "new")
        _ = await seal(new, try config())
        XCTAssertTrue(FileManager.default.fileExists(atPath: latest.path))

        let listed = ReportLibrary().list(profile: profile).map(\.name)
        XCTAssertFalse(listed.contains("Latest"), "\(listed)")
        XCTAssertFalse(listed.contains { $0 == "jamf_report_latest-copy.xlsx" }, "\(listed)")
        XCTAssertTrue(listed.contains(new.workbook.lastPathComponent), "\(listed)")

        let archive = workspace.appendingPathComponent("Generated Reports/archive", isDirectory: true)
        ReportEngine(config: try config(), dataDir: workspace).archiveOldRuns(
            outputDir: reports, archiveDir: archive,
            stem: proStem, keep: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.workbook.path), "the old run moved")
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.workbook.path))
        XCTAssertEqual(try names(in: latest).count, 4, "the copy is neither counted nor moved")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: latest.appendingPathComponent("jamf_report_latest-copy.xlsx").path))
    }
}

/// The callers of `sealRun` with the key on, from a `config.yaml` on disk: the names the real
/// writers give their files are the ones the copy strips and recognises.
@MainActor
final class LatestCopyCallerTests: XCTestCase {

    private let profile = "latestcaller"
    private var root: URL!
    private var reports: URL!
    private var latest: URL { reports.appendingPathComponent("Latest", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-latest-caller-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        reports = workspace.appendingPathComponent("Generated Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    /// The flag reaches the seal through the export functions the Reports screen's panels call.
    func testAnExportToAPanelNameIsNotCopiedThroughTheBridge() async throws {
        try writeConfig("output:\n  latest_copy: true\n")
        let computers = root.appendingPathComponent(
            "\(profile)/jamf-cli-data/computers", isDirectory: true)
        try FileManager.default.createDirectory(at: computers, withIntermediateDirectories: true)
        try Data(#"[{"id":"1","general":{"name":"Mac"}}]"#.utf8).write(
            to: computers.appendingPathComponent("computers_20261101T060000.json"))
        let stem = "jamf_inventory_\(profile)"
        let out = reports.appendingPathComponent("\(stem)_\(ExportNaming.timestamp()).csv")

        let panel = try await CLIBridge().exportInventoryCSV(
            profile: profile, outFile: out.path, copiesLatest: false, onLine: { _ in })
        XCTAssertEqual(panel, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))

        let run = try await CLIBridge().exportInventoryCSV(
            profile: profile, outFile: out.path, onLine: { _ in })
        XCTAssertEqual(run, 0)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: latest.appendingPathComponent("\(stem).csv").path),
            "the same name is copied when the run's own")
    }

    private func writeConfig(_ text: String) throws {
        try text.write(
            to: root.appendingPathComponent("\(profile)/config.yaml"),
            atomically: true, encoding: .utf8)
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    private let on = "html:\n  with_workbook: true\noutput:\n  csv_folder: true\n  latest_copy: true\n"

    private func assertLatestHoldsTheRun() throws {
        let stem = "jamf_report_\(profile)"
        XCTAssertEqual(
            try names(in: latest), ["\(stem).html", "\(stem).xlsx", "\(stem)_csv"],
            "the manifest is not copied")
        let dated = try names(in: reports).first { $0.hasSuffix(".xlsx") }
        XCTAssertEqual(
            try Data(contentsOf: latest.appendingPathComponent("\(stem).xlsx")),
            try Data(contentsOf: reports.appendingPathComponent(try XCTUnwrap(dated))))
        XCTAssertGreaterThan(try names(in: latest.appendingPathComponent("\(stem)_csv")).count, 0)
        XCTAssertEqual(try names(in: reports).filter { $0.hasSuffix(".xlsx") }, [try XCTUnwrap(dated)],
                       "the dated workbook stays")
    }

    func testTheGUIGenerateCopiesTheWorkbookItsHTMLAndItsCSVFolder() async throws {
        try writeConfig(on)
        let result = await CLIBridge().generateAll(
            types: [.xlsx], outputDir: nil, profile: profile, onLine: { _ in })
        XCTAssertEqual(result.succeeded, [.xlsx])
        try assertLatestHoldsTheRun()
    }

    func testTheCLIGenerateCopiesTheSameSet() async throws {
        try writeConfig(on)
        try await Generate.parse(["--profile", profile]).run()
        try assertLatestHoldsTheRun()
    }

    func testTheGUIGenerateWithTheKeyOffWritesNoLatestFolder() async throws {
        try writeConfig("html:\n  with_workbook: true\noutput:\n  csv_folder: true\n")
        let result = await CLIBridge().generateAll(
            types: [.xlsx], outputDir: nil, profile: profile, onLine: { _ in })
        XCTAssertEqual(result.succeeded, [.xlsx])
        XCTAssertFalse(FileManager.default.fileExists(atPath: latest.path))
    }
}
