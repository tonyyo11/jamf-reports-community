import XCTest
import os
@testable import JamfReports

/// A folder typed in a hand-edited config.yaml is used as typed or refused with the reason, never
/// taken for "none typed". What a person can type and what works stays working is held here text
/// by text: a change that starts to refuse one of `working` breaks someone's file.
final class MistypedPathTests: XCTestCase {

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [String] = []
        var texts: [String] { lock.withLock { held } }
        func append(_ line: CLIBridge.LogLine) { lock.withLock { held.append(line.text) } }
    }

    private let profile = "mistyped"
    private var root: URL!
    private var workspace: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-mistyped-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let root = root!
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    /// The error of the first path key that is refused, with `text` as the workspace's config.
    private func refusal(_ text: String) throws -> Error? {
        try Data(text.utf8).write(to: workspace.appendingPathComponent("config.yaml"))
        for read in [WorkspacePaths.dataDir(for:), WorkspacePaths.outputDir(for:)] {
            do { _ = try read(profile) } catch WorkspacePaths.PathError.disallowedAbsolutePath {
                continue  // read as typed, and outside the workspace
            } catch { return error }
        }
        return nil
    }

    func testAPathTypedAndNotReadIsRefusedAndNotTakenForNone() throws {
        for (name, text) in Self.mistyped {
            XCTAssertNotNil(try refusal(text), name)
        }
    }

    func testAFileThatWorksIsNotRefused() throws {
        for (name, text) in Self.working {
            XCTAssertNil(try refusal(text), name)
        }
    }

    /// The example config, whose folder lines are those of 2.9 to 2.12 (those of 2.8 are in
    /// `working`), and the test configs.
    func testTheConfigsInTheRepositoryAreNotRefused() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixtures = "app/Tests/JamfReportsTests/Fixtures/config"
        for name in ["config.example.yaml", "\(fixtures)/dummy.yaml",
                     "\(fixtures)/mobile-insights.yaml"] {
            let text = try String(
                contentsOf: repository.appendingPathComponent(name), encoding: .utf8)
            for path in MistypedPath.defaults.keys {
                XCTAssertNil(MistypedPath.find(path, in: text), "\(name): \(path)")
            }
        }
    }

    func testTheReasonNamesTheLineAndWhatToDo() throws {
        func found(_ text: String, _ path: [String] = ["jamf_cli", "data_dir"]) -> MistypedPath? {
            MistypedPath.find(path, in: text)
        }
        let tab = found("# a comment\njamf_cli:\n  profile: p\n\tdata_dir: \"/x\" # here\n")
        XCTAssertEqual(tab?.line, 4)
        XCTAssertEqual(tab?.problem, .misplaced)
        XCTAssertEqual(tab?.reason.contains("line 4"), true)
        XCTAssertEqual(tab?.reason.contains("\"jamf_cli:\""), true)
        XCTAssertEqual(tab?.reason.contains("/x"), false, "no value typed in the file")
        XCTAssertEqual(found("jamf_cli:\n  data_dir: \"/x\n")?.problem, .quotes)
        XCTAssertEqual(found("jamf_cli:\n  data_dir: 2026\n")?.problem, .number)
        XCTAssertEqual(found("jamf_cli:\n  data_dir:\n    /x\n")?.problem, .notOnItsLine)
        XCTAssertEqual(found("jamf_cli:\n  data_dir:\n    /x\n")?.line, 2)
        let list = found("\n- jamf_cli:\n    data_dir: /x\n")
        XCTAssertEqual(list?.problem, .topLevel)
        XCTAssertEqual(list?.line, 2)
        XCTAssertEqual(
            found("retention:\n  archive_dir: a\nretention:\n  enabled: true\n",
                  ["retention", "archive_dir"])?.line, 2)
    }

    /// The line a person has to correct, not another section's, and for a key set twice the copy
    /// that is read.
    func testTheLineIsTheOneToCorrect() {
        func line(_ text: String, _ path: [String] = ["jamf_cli", "data_dir"]) -> Int? {
            MistypedPath.find(path, in: text)?.line
        }
        XCTAssertEqual(line("school_cli:\n  data_dir: a\njamf_cli:\n\tdata_dir: /x\n"), 4)
        XCTAssertEqual(line("jamf_cli:\n  data_dir: a\n  data_dir: 2026\n"), 3)
        XCTAssertEqual(
            line("output:\n  archive_dir: old\nretention:\n  archive_dir: \"a\n",
                 ["retention", "archive_dir"]), 4)
    }

    /// A block value is refused where it is the value read, and nowhere else.
    func testABlockValueCountsOnlyWhereItIsRead() {
        let twice = "jamf_cli:\n  data_dir: |\n    old\n  data_dir: live\n"
        XCTAssertNil(MistypedPath.find(["jamf_cli", "data_dir"], in: twice))
        let last = "jamf_cli:\r\n  data_dir: live\r\n  data_dir: |\r\n    old\r\n"
        let found = MistypedPath.find(["jamf_cli", "data_dir"], in: last)
        XCTAssertEqual(found?.problem, .notOnItsLine)
        XCTAssertEqual(found?.line, 3)
    }

    func testABlockValueRefusesOnlyItsOwnSection() {
        let text = "output:\n  archive_dir: |\n    old\nretention:\n  archive_dir: kept\n"
        XCTAssertNil(MistypedPath.find(["retention", "archive_dir"], in: text))
        XCTAssertEqual(
            MistypedPath.find(["output", "archive_dir"], in: text)?.problem, .notOnItsLine)
    }

    /// A line that looks like the key, and is not read as it, takes no refusal away.
    func testTextInsideABlockValueIsNotTheKey() {
        let text = "jamf_cli:\n  data_dir: |\n    data_dir: /x\n"
        XCTAssertEqual(
            MistypedPath.find(["jamf_cli", "data_dir"], in: text)?.problem, .notOnItsLine)
    }

    func testACopyIndentedWithATabIsNotTheKey() {
        let text = "jamf_cli:\n  data_dir: |\n    old\n\tdata_dir: /x\n"
        XCTAssertEqual(
            MistypedPath.find(["jamf_cli", "data_dir"], in: text)?.problem, .notOnItsLine)
    }

    /// Every form of a block value the app reads as the folder is refused, for every folder key,
    /// whatever stands below it. A form taken out of this table is a folder nobody typed.
    func testEveryFormOfABlockValueIsRefused() {
        let signs = ["|", ">", "|-", ">-", "|+", ">+", "|2", ">2", "|2-", ">+1", "| # why"]
        for path in MistypedPath.defaults.keys {
            let (section, key) = (path[0], path[1])
            let below = [
                "", "    old\n", "\n    old\n\n", "    \(key): /x\n", "    \(key) /x\n",
                "    - \(key): /x\n", "    a: {\(key): /x}\n", "    # \(key): /x\n",
                "    old\n\t\(key): /x\n", "    old\n\(key): /x\n", "    old\n\(key) /x\n",
                "    old\n  other:\n    \(key): /x\n", "    old\n   \(key): /x\n",
                "    old\n\"\(section)\":\n  \(key): /x\n", "    old\nother:\n  \(key): /x\n"
            ]
            for sign in signs {
                for rest in below {
                    let text = "\(section):\n  \(key): \(sign)\n\(rest)"
                    for typed in [text, text.replacingOccurrences(of: "\n", with: "\r\n")] {
                        XCTAssertEqual(
                            MistypedPath.find(path, in: typed)?.problem, .notOnItsLine,
                            typed.debugDescription)
                    }
                }
            }
        }
    }

    /// Another section's key of the same name is not this one's loss.
    func testAMistypedKeyRefusesOnlyItsOwnSection() {
        let text = "retention:\n\tarchive_dir: old\noutput:\n  output_dir: R\n"
        XCTAssertNotNil(MistypedPath.find(["retention", "archive_dir"], in: text))
        XCTAssertNil(MistypedPath.find(["output", "archive_dir"], in: text))
    }

    /// The file can come from a shared folder: one odd line must not hold up every screen.
    func testALongOddLineIsReadInTime() {
        let start = Date()
        for end in ["\r", "\u{2028}", ""] {
            let line = String(repeating: "{ data_dir:", count: 40_000) + end + "x"
            _ = MistypedPath.find(["jamf_cli", "data_dir"], in: "jamf_cli:\n  a: " + line + "\n")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertEqual(
            MistypedPath.find(
                ["jamf_cli", "data_dir"], in: "jamf_cli:\r  profile: p\r\tdata_dir: /x\r")?.line, 3)
    }

    /// To this Mac's record a folder that did not read is a change to "none", whose safe value is
    /// the default folder: the refusal comes first.
    func testItIsRefusedOnASharedWorkspaceWithARecordToo() throws {
        let support = root.appendingPathComponent(".app-support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let right = "shared_workspace:\n  enabled: true\njamf_cli:\n  profile: p\n  data_dir: mine\n"
        XCTAssertNil(try refusal(right))
        XCTAssertNotNil(
            SharedConfigPin.check(profile: profile, appSupport: support).pinned)
        let error = try refusal(right.replacingOccurrences(of: "  data_dir", with: "\tdata_dir"))
        guard case WorkspacePaths.PathError.mistyped(let path)? = error else {
            return XCTFail("\(String(describing: error))")
        }
        XCTAssertEqual(path.key, "data_dir")
        XCTAssertEqual(WorkspacePaths.dataDirRefusalKind(WorkspacePaths.PathError.mistyped(path)), .folderNotUsed)
    }

    /// Nothing is collected into the default folder.
    func testACollectStopsAndUsesNoOtherFolder() async throws {
        try Data("jamf_cli:\n\tdata_dir: /x/data\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        do {
            _ = try await ReportEngine.collect(
                workspace: WorkspaceID(validating: profile), profile: profile,
                workspacePaths: WorkspacePaths.self, tiers: [.refresh], force: true,
                authConfirmationProbe: { _, _ in false },
                locateJamfCLI: { URL(fileURLWithPath: "/usr/bin/false") },
                refreshSOFA: { _ in (.empty, []) }, onLine: { _ in })
            XCTFail("the collect ran")
        } catch WorkspacePaths.PathError.mistyped(let path) {
            XCTAssertEqual(path.line, 2)
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: workspace.appendingPathComponent("jamf-cli-data").path))
    }

    func testAReportIsRefusedWithTheLine() async throws {
        // With no profile named the export would add one first, a line above the mistyped one.
        try Data("jamf_cli:\n  profile: \(profile)\n\tdata_dir: /x/data\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        do {
            _ = try await CLIBridge().generate(profile: profile) { line in
                lines.withLock { $0.append(line.text) }
            }
            XCTFail("the report was made")
        } catch is CLIBridgeError {}
        let said = lines.withLock { $0 }
        XCTAssertTrue(
            said.contains { $0.hasPrefix("[error] ") && $0.contains("line 3 of config.yaml") },
            "\(said)")
    }

    func testReportsGoToTheDefaultFolderAndTheLogSaysWhy() throws {
        try Data("output:\n  output_dir mine\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let folder = WorkspacePaths.reportsDir(for: profile) { line in
            lines.withLock { $0.append(line.text) }
        }
        XCTAssertEqual(folder?.lastPathComponent, WorkspacePaths.generatedReportsDirName)
        let said = lines.withLock { $0 }
        XCTAssertEqual(said.count, 1)
        XCTAssertEqual(
            said.first?.hasPrefix("[warn] output.output_dir is not used: line 2 of config.yaml"),
            true, "\(said)")
    }

    /// Old snapshots are neither swept from the default folder nor moved to it.
    func testNoSnapshotIsCleanedUpWhileAFolderIsMistyped() throws {
        let policy = "retention:\n  enabled: true\n  mode: archive\n  snapshot_keep_days: 1\n"
        for (name, text) in [
            ("data folder", policy + "jamf_cli:\n  profile: p\n\tdata_dir: mine\n"),
            ("archive folder", policy + "\tarchive_dir: old\n")
        ] {
            try Data(text.utf8).write(to: workspace.appendingPathComponent("config.yaml"))
            let kind = workspace
                .appendingPathComponent("jamf-cli-data/computers-list", isDirectory: true)
            try FileManager.default.createDirectory(at: kind, withIntermediateDirectories: true)
            let old = kind.appendingPathComponent("computers-list_20200101T010101.json")
            try Data("[]".utf8).write(to: old)
            let lines = Lines()
            SnapshotRetentionService.sweepIfDue(profile: profile, onLine: lines.append)
            XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), name)
            XCTAssertEqual(lines.texts.filter { $0.contains("of config.yaml was not read") }.count, 1,
                           "\(name): \(lines.texts)")
        }
    }

    /// A day without a summary cannot be made up for later: the collect writes it to the default
    /// folder, every reader looks there, and the run log says why.
    func testACollectStillWritesTheDaysSummary() async throws {
        let text = "profiles:\n  protect: \(profile)\ncharts:\n  output_dir: a\n\thistorical_csv_dir: h\n"
        try Data(text.utf8).write(to: workspace.appendingPathComponent("config.yaml"))
        XCTAssertThrowsError(try WorkspacePaths.historicalDir(for: profile))
        let lines = Lines()
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: profile), config: try ConfigLoader.loadFromString(text),
            workspacePaths: WorkspacePaths.self, now: .testNoon,
            protectCollect: { _, _, _, _ in Array(ReportEngine.protectReportKinds) },
            onLine: lines.append)
        let day = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let file = workspace.appendingPathComponent("snapshots/summaries/summary_\(day).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "\(lines.texts)")
        XCTAssertEqual(
            try WorkspacePaths.summariesDir(for: profile).standardizedFileURL.path,
            file.deletingLastPathComponent().standardizedFileURL.path)
        XCTAssertEqual(
            lines.texts.filter { $0.hasPrefix("[warn] charts.historical_csv_dir is not used: line 5") }
                .count, 1, "\(lines.texts)")
    }

    func testOldSummariesAreNotCleanedUpFromTheDefaultFolder() throws {
        let summaries = workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        let old = summaries.appendingPathComponent("summary_2020-01-01.json")
        try Data("{}".utf8).write(to: old)
        let policy = "retention:\n  enabled: true\n  mode: delete\n  snapshot_keep_days: 1\n"
            + "  snapshot_keep_count: 0\n  include_summaries: true\n"
        for (typed, isKept) in [("\thistorical_csv_dir: h\n", true), ("  save_png: true\n", false)] {
            try Data((policy + "charts:\n" + typed).utf8)
                .write(to: workspace.appendingPathComponent("config.yaml"))
            SnapshotRetentionService.sweepIfDue(profile: profile)
            XCTAssertEqual(FileManager.default.fileExists(atPath: old.path), isKept, typed)
            try? FileManager.default.removeItem(
                at: workspace.appendingPathComponent(".retention-last"))
        }
    }

    /// Which folder holds the archive is not known: the lost-mode pass is not done, so it looks
    /// again once the line is right, and `_archive` is not taken in its place.
    func testAPassOverTheArchiveIsNotDoneWhileItsFolderIsMistyped() throws {
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let marker = data.appendingPathComponent("state/\(ReportEngine.lostModeRewriteMarker)")
        for (typed, isDone) in [("  archive_dir: 2026\n", false), ("  archive_dir: old\n", true)] {
            try Data(("retention:\n  enabled: true\n" + typed).utf8)
                .write(to: workspace.appendingPathComponent("config.yaml"))
            let lines = Lines()
            ReportEngine.rewriteLostModeTextOnce(
                profile: profile, workspacePaths: WorkspacePaths.self, onLine: lines.append)
            XCTAssertEqual(FileManager.default.fileExists(atPath: marker.path), isDone, typed)
            XCTAssertEqual(
                lines.texts.contains { $0.contains("line 3 of config.yaml") }, !isDone,
                "\(lines.texts)")
            let record = ReportEngine.reduceAccountNames(
                workspace: try WorkspaceID(validating: profile), mode: .automatic, now: .testNoon,
                shouldStop: { false }, stillHolds: { true },
                gateProbes: .init(home: root, hasPin: { _ in false }), onLine: lines.append)
            XCTAssertEqual(record?.complete, isDone, typed)
        }
    }

    func testTheRunRecordNamesAFolderAndNotAnUnreadableFile() throws {
        let path = try XCTUnwrap(
            MistypedPath.find(["jamf_cli", "data_dir"], in: "jamf_cli:\n\tdata_dir: /x\n"))
        XCTAssertEqual(
            RunFailureCause(error: WorkspacePaths.PathError.mistyped(path)), .folderRefused)
    }

    func testConfigDoctorNamesTheLine() throws {
        try Data("jamf_cli:\n  profile: p\n\tdata_dir: mine\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        let rows = ConfigDoctorService.valueRows(
            profile: profile, config: try ConfigLoader.load(
                from: workspace.appendingPathComponent("config.yaml")))
            .filter { $0.title == "jamf_cli.data_dir" }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.detail.contains("line 3 of config.yaml"), true)
    }

    private static let mistyped: [(name: String, text: String)] = {
        [
            (
                "tab before data_dir",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n\tdata_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "all children tabbed",
                "output:\n  output_dir: \"R\"\njamf_cli:\n\tprofile: p\n\tdata_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "one space less",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "one space more",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n   data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "no colon on key",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "no colon on block",
                "output:\n  output_dir: \"R\"\njamf_cli\n  profile: p\n  data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "list at top",
                "- output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "open quote",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/x/data\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "open quote at start",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: /x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "block set twice",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\njamf_cli:\n  profile: q\n"
            ),
            (
                "block value",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: |\n    /x/data\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "flow block open",
                "jamf_cli: {profile: p, data_dir: /x\n"
            ),
            (
                "column 0",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\ndata_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "curly quotes",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \u{201C}/x/data\u{201D}\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "nbsp indent",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n\u{A0}\u{A0}data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "quoted key",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  \"data_dir\": \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "path on next line",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir:\n    /x/data\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "a year",
                "output:\n  output_dir: 2026\njamf_cli:\n  profile: p\n  data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "a list",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: [/x/data]\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "pasted second block, own folder above",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\njamf_cli:\n  collect_skip:\n    - a\n"
            ),
            (
                "backtick",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: `/x/data`\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "under empty profile",
                "jamf_cli:\n  profile:\n    data_dir: /x\n"
            ),
            (
                "dash in front",
                "jamf_cli:\n  - data_dir: /x\n"
            ),
            (
                "section in quotes",
                "\"jamf_cli\":\n  data_dir: /x\n"
            ),
            (
                "equals sign",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir=\"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            )
        ]
    }()

    private static let working: [(name: String, text: String)] = {
        [
            (
                "the folder lines of the 2.8 example",
                "jamf_cli:\n  data_dir: \"jamf-cli-data\"\nprotect:\n"
                    + "  data_dir: \"jamf-cli-data/protect\"\nretention:\n"
                    + "  archive_dir: \"\"            # default: <workspace>/_archive\noutput:\n"
                    + "  output_dir: \"Generated Reports\"\n  archive_dir: \"\"\ncharts:\n"
                    + "  historical_csv_dir: \"snapshots\"\nschool_cli:\n"
                    + "  data_dir: \"school-cli-data\"\n"
            ),
            (
                "right",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "only child, one space",
                "jamf_cli:\n data_dir: \"/x\"\n"
            ),
            (
                "no blank behind colon",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir:\"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "key capital",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  Data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "hyphen",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data-dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "commented out",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  # data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "empty file",
                ""
            ),
            (
                "comments only",
                "# data_dir: x\n"
            ),
            (
                "archive_dir elsewhere",
                "output:\n  output_dir: R\nretention:\n  archive_dir: old\nnote: |\n  text\n"
            ),
            (
                "flow block",
                "jamf_cli: {profile: p, data_dir: /x}\n"
            ),
            (
                "key in a value",
                "jamf_cli:\n  profile: p\nnotes:\n  text: the data_dir is default\n"
            ),
            (
                "retired protect.data_dir + note",
                "protect:\n  data_dir: old\nz:\n  x: 1\n   y: 2\n"
            ),
            (
                "word in a value + note",
                "jamf_cli:\n  profile: p\ntext: \"data_dir: is default\"\nz:\n  x: 1\n   y: 2\n"
            ),
            (
                "retention twice",
                "output:\n  output_dir: R\nretention:\n  archive_dir: a\nretention:\n  archive_dir: b\n"
            ),
            (
                "folder ends with apostrophe",
                "jamf_cli:\n  data_dir: /x/the bosses'\n"
            ),
            (
                "folder ends with a curly apostrophe",
                "jamf_cli:\n  data_dir: /x/the bosses\u{2019}\n"
            ),
            (
                "a quote inside quotes",
                "jamf_cli:\n  data_dir: \"Size 12\\\"\"\n"
            ),
            (
                "null in another section",
                "jamf_cli:\n  profile: p\nprotect:\n  data_dir: null\n"
            ),
            (
                "tilde",
                "output:\n  output_dir: ~\njamf_cli:\n  data_dir: ~\n"
            ),
            (
                "null beside a block without the key",
                "output:\n  archive_dir: null\nretention:\n  enabled: true\n"
            ),
            (
                "empty in a flow block",
                "retention: {enabled: true, archive_dir: \"\"}\njamf_cli: {data_dir: \"\", profile: p}\n"
            ),
            (
                "list items at the start of the line, another section",
                "jamf_cli:\n  collect_skip:\n- a\nnotes:\n- data_dir: x\n- y\n"
            ),
            (
                "empty value",
                "jamf_cli:\n  data_dir:\n  profile: p\n"
            ),
            (
                "empty string",
                "jamf_cli:\n  data_dir: \"\"\n"
            ),
            (
                "pasted second block, default above",
                "jamf_cli:\n  data_dir: \"jamf-cli-data\"\n  profile: p\noutput:\n  output_dir: \"Generated Reports\"\n"
                    + "jamf_cli:\n  collect_skip:\n    - a\n"
            ),
            (
                "empty key, a note elsewhere",
                "jamf_cli:\n  data_dir:\n  profile: p\nnotes: |\n  text\n"
            ),
            (
                "default one space off",
                "jamf_cli:\n  x: 1\n   data_dir: \"jamf-cli-data\"\n  profile: p\noutput:\n"
                    + "  output_dir: \"Generated Reports\"\n"
            ),
            (
                "word behind a comma",
                "jamf_cli:\n  profile: p\nreason: keep the profile, data_dir and cache\n"
            ),
            (
                "folder with quotes in it",
                "output:\n  output_dir: Reports \"2026\"\n"
            ),
            (
                "CRLF",
                "output:\r\n  output_dir: \"R\"\r\njamf_cli:\r\n  profile: p\r\n  data_dir: \"/x/data\"\r\n"
                    + "  collect_skip:\r\n    - a\r\n"
            ),
            (
                "BOM",
                "\u{FEFF}output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            )
        ]
    }()
}
