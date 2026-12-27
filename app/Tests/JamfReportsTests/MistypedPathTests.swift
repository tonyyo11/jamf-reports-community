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

    /// Old snapshots are neither swept from the default folder nor moved to it.
    /// Nothing is collected into the default folder.
    func testACollectStopsAndUsesNoOtherFolder() async throws {
        try Data("jamf_cli:\n\tdata_dir: /Volumes/Example/data\n".utf8)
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
        try Data("jamf_cli:\n  profile: \(profile)\n\tdata_dir: /Volumes/Example/data\n".utf8)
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
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n\tdata_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "all children tabbed",
                "output:\n  output_dir: \"R\"\njamf_cli:\n\tprofile: p\n\tdata_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "one space less",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "one space more",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n   data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "no colon on key",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "no colon on block",
                "output:\n  output_dir: \"R\"\njamf_cli\n  profile: p\n  data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "list at top",
                "- output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "open quote",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/Volumes/x/data\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "open quote at start",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: /Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "block set twice",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\njamf_cli:\n  profile: q\n"
            ),
            (
                "block value",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: |\n    /Volumes/x/data\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "flow block open",
                "jamf_cli: {profile: p, data_dir: /x\n"
            ),
            (
                "column 0",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\ndata_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "curly quotes",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \u{201C}/Volumes/x/data\u{201D}\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "nbsp indent",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n\u{A0}\u{A0}data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "quoted key",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  \"data_dir\": \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "path on next line",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir:\n    /Volumes/x/data\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "a year",
                "output:\n  output_dir: 2026\njamf_cli:\n  profile: p\n  data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "a list",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: [/Volumes/x/data]\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "pasted second block, own folder above",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\njamf_cli:\n  collect_skip:\n    - a\n"
            ),
            (
                "backtick",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: `/Volumes/x/data`\n"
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
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir=\"/Volumes/x/data\"\n"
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
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "only child, one space",
                "jamf_cli:\n data_dir: \"/x\"\n"
            ),
            (
                "no blank behind colon",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir:\"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "key capital",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  Data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "hyphen",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data-dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            ),
            (
                "commented out",
                "output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  # data_dir: \"/Volumes/x/data\"\n"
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
                "jamf_cli:\n  data_dir: /Volumes/the bosses'\n"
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
                "output:\r\n  output_dir: \"R\"\r\njamf_cli:\r\n  profile: p\r\n  data_dir: \"/Volumes/x/data\"\r\n"
                    + "  collect_skip:\r\n    - a\r\n"
            ),
            (
                "BOM",
                "\u{FEFF}output:\n  output_dir: \"R\"\njamf_cli:\n  profile: p\n  data_dir: \"/Volumes/x/data\"\n"
                    + "  collect_skip:\n    - a\n"
            )
        ]
    }()
}
