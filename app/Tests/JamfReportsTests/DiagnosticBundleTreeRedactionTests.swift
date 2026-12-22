import XCTest
@testable import JamfReports

/// A name another Mac wrote into the data folder reaches the bundle's `workspace_tree.txt`
/// redacted. A name holding a line break or another character that is not shown is one token to
/// the redactor: a rule run on the name as written takes that character for a boundary, and a
/// rule run after it is dropped sees the whole name.
final class DiagnosticBundleTreeRedactionTests: XCTestCase {
    private func makeDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-TreeRedaction-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// The tree a bundle stages for a workspace holding `name` as a file (or a folder), redacted
    /// with a redactor seeded from a snapshot whose first record holds `seeds` (JSON key to value).
    private func stagedTree(
        name: String, asFolder: Bool = false, seeds: [String: String] = [:]
    ) throws -> String {
        let root = try makeDir()
        let fm = FileManager.default
        let logs = root.appendingPathComponent("automation/logs", isDirectory: true)
        let summaries = root.appendingPathComponent("snapshots/computers/summaries", isDirectory: true)
        let data = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for dir in [logs, summaries, data] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if asFolder {
            try fm.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        } else {
            try Data().write(to: root.appendingPathComponent(name))
        }
        try "foo: bar\n".write(
            to: root.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)

        let redactor = DiagnosticRedactor()
        if !seeds.isEmpty {
            let seedDir = try makeDir()
            try JSONSerialization.data(withJSONObject: [seeds])
                .write(to: seedDir.appendingPathComponent("computers.json"))
            XCTAssertEqual(redactor.seedFromWorkspace(seedDir), seeds.count)
        }
        let sources = DiagnosticBundleService.Sources(
            workspaceName: root.lastPathComponent, workspaceRoot: root,
            logsDir: logs, summariesDir: summaries,
            configURL: root.appendingPathComponent("config.yaml"), dataDir: data)
        let staging = try makeDir()
        _ = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging, redactor: redactor, options: .init(), now: Date())
        return try String(
            contentsOf: staging.appendingPathComponent("workspace_tree.txt"), encoding: .utf8)
    }

    /// The manifest paths a redacted bundle gives a log and a summary of these names.
    private func stagedPaths(
        log: String, secondLog: String? = nil, summary: String, seeds: [String: String] = [:]
    ) throws -> [String] {
        let root = try makeDir()
        let logs = root.appendingPathComponent("automation/logs", isDirectory: true)
        let summaries = root.appendingPathComponent("snapshots/computers/summaries", isDirectory: true)
        for dir in [logs, summaries] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for name in [log, secondLog].compactMap({ $0 }) {
            try Data("x\n".utf8).write(to: logs.appendingPathComponent(name))
        }
        try Data("{}".utf8).write(to: summaries.appendingPathComponent(summary))
        let redactor = DiagnosticRedactor()
        if !seeds.isEmpty {
            let seedDir = try makeDir()
            try JSONSerialization.data(withJSONObject: [seeds])
                .write(to: seedDir.appendingPathComponent("computers.json"))
            XCTAssertEqual(redactor.seedFromWorkspace(seedDir), seeds.count)
        }
        let sources = DiagnosticBundleService.Sources(
            workspaceName: root.lastPathComponent, workspaceRoot: root,
            logsDir: logs, summariesDir: summaries,
            configURL: root.appendingPathComponent("config.yaml"),
            dataDir: root.appendingPathComponent("jamf-cli-data"))
        let entries = try DiagnosticBundleService.stageFiles(
            sources: sources, into: try makeDir(), redactor: redactor, options: .init(),
            now: Date())
        return entries.map(\.path).filter { $0.hasPrefix("logs/") || $0.hasPrefix("summaries/") }
    }

    func testASeededNameInALogOrSummaryNameIsNotInTheManifest() throws {
        let paths = try stagedPaths(
            log: "JanePrivateLaptop.log", summary: "summary_JanePrivateLaptop.json",
            seeds: ["computerName": "JanePrivateLaptop"])
        XCTAssertEqual(paths.count, 2, "\(paths)")
        XCTAssertFalse(paths.contains { $0.contains("PrivateLaptop") }, "\(paths)")
    }

    func testALogOrSummaryNameWithAHiddenCharacterIsAPlaceholder() throws {
        let paths = try stagedPaths(
            log: "Jane\u{202E}PrivateLaptop.log", summary: "summary_Jane\nPrivateLaptop.json",
            seeds: ["computerName": "JanePrivateLaptop", "userName": "Jane"])
        XCTAssertEqual(paths.count, 2, "\(paths)")
        XCTAssertTrue(paths.allSatisfy { $0.contains("/file-") }, "\(paths)")
        for part in ["Jane", "PrivateLaptop", "\u{202E}", "\n"] {
            XCTAssertFalse(paths.contains { $0.contains(part) }, "\(part) in \(paths)")
        }
    }

    /// Two names whose secret is replaced by one fixed word must not overwrite each other.
    func testTwoNamesThatRedactAlikeKeepTwoEntries() throws {
        let paths = try stagedPaths(
            log: "token=aaaaaaaa.log", secondLog: "token=bbbbbbbb.log",
            summary: "summary_2026-12-21T224426.json")
        let logs = paths.filter { $0.hasPrefix("logs/") }
        XCTAssertEqual(logs.count, 2, "\(paths)")
        XCTAssertEqual(Set(logs).count, 2, "\(paths)")
        XCTAssertFalse(logs.contains { $0.contains("aaaaaaaa") || $0.contains("bbbbbbbb") })
    }

    /// A folder and a file that redact to one name both reach the bundle, in either order.
    func testAFolderAndAFileThatRedactAlikeBothStay() throws {
        try assertBothStay(folder: "token=aaaaaaaa", file: "token=bbbbbbbb")
        try assertBothStay(folder: "token=bbbbbbbb", file: "token=aaaaaaaa")
    }

    private func assertBothStay(folder: String, file: String) throws {
        let root = try makeDir()
        let logs = root.appendingPathComponent("automation/logs", isDirectory: true)
        let summaries = root.appendingPathComponent("summaries", isDirectory: true)
        for dir in [logs.appendingPathComponent(folder), summaries] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("one\n".utf8).write(to: logs.appendingPathComponent("\(folder)/run.log"))
        try Data("two\n".utf8).write(to: logs.appendingPathComponent(file))
        let sources = DiagnosticBundleService.Sources(
            workspaceName: root.lastPathComponent, workspaceRoot: root,
            logsDir: logs, summariesDir: summaries,
            configURL: root.appendingPathComponent("config.yaml"),
            dataDir: root.appendingPathComponent("jamf-cli-data"))
        let staging = try makeDir()

        let entries = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging, redactor: DiagnosticRedactor(), options: .init(),
            now: Date())

        let logEntries = entries.filter { $0.path.hasPrefix("logs/") }
        XCTAssertEqual(logEntries.count, 2, "\(entries.map(\.path))")
        XCTAssertEqual(logEntries.compactMap(\.skipped), [])
        let staged = try logEntries.map {
            try String(contentsOf: staging.appendingPathComponent($0.path), encoding: .utf8)
        }
        XCTAssertEqual(staged.sorted(), ["one\n", "two\n"])
    }

    /// An app-made log name carries a label and a time stamp, which no rule rewrites.
    func testAnAppLogNameIsKeptAsItIs() throws {
        let name = "com.github.tonyyo11.jamf-reports-community.acme.cli-collect."
            + "20261221-224426.log"
        let paths = try stagedPaths(log: name, summary: "summary_2026-12-21T224426.json")
        XCTAssertEqual(paths.sorted(), ["logs/" + name, "summaries/summary_2026-12-21T224426.json"])
    }

    /// Nothing in `parts` is on a line below the root's own (the temporary folder's name).
    private func assertNone(_ parts: [String], in tree: String, _ message: String = "") {
        let listed = tree.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        // A tree that was not written holds nothing to find.
        XCTAssertTrue(listed.contains("config.yaml"), "\(message) \(tree)")
        for part in parts {
            XCTAssertFalse(listed.contains(part), "\(message) \(part) in \(tree)")
        }
    }

    func testASeededNameSplitByABreakInAFileNameIsNotInTheTree() throws {
        let tree = try stagedTree(
            name: "Jane\nPrivateLaptop.txt", seeds: ["computerName": "Jane\nPrivateLaptop"])
        assertNone(["Jane", "PrivateLaptop"], in: tree)
        XCTAssertFalse(
            tree.components(separatedBy: "\n").contains { $0.hasPrefix("PrivateLaptop") }, tree)
    }

    func testASeededNameWithNoBreakIsNotInTheTreeWhenTheFileNameHasOne() throws {
        let tree = try stagedTree(
            name: "Jane\nPrivateLaptop.txt", seeds: ["computerName": "JanePrivateLaptop"])
        assertNone(["PrivateLaptop"], in: tree)
    }

    func testANameWithNoBreakIsStillRedactedByItsSeed() throws {
        let tree = try stagedTree(
            name: "JanePrivateLaptop.txt", seeds: ["computerName": "JanePrivateLaptop"])
        assertNone(["Jane", "PrivateLaptop"], in: tree)
    }

    /// A second seed that matches the part before the break must not redact only that part and
    /// leave the rest, which the whole-name seed would have taken.
    func testASeedForTheFirstPartOfASplitNameDoesNotLeaveTheRest() throws {
        let tree = try stagedTree(
            name: "Jane\nPrivateLaptop.txt",
            seeds: ["computerName": "JanePrivateLaptop", "userName": "Jane"])
        assertNone(["Jane", "PrivateLaptop"], in: tree)
    }

    func testASeedAndANameWithDifferentBreaksLeaveNothing() throws {
        let tree = try stagedTree(
            name: "Jane\rPrivateLaptop.txt", seeds: ["computerName": "Jane\nPrivateLaptop"])
        assertNone(["Jane", "PrivateLaptop"], in: tree)
    }

    func testANameSplitByAnOverrideCharacterLeavesNothing() throws {
        let tree = try stagedTree(
            name: "Jane\u{202E}PrivateLaptop.txt", seeds: ["computerName": "JanePrivateLaptop"])
        assertNone(["Jane", "PrivateLaptop", "\u{202E}"], in: tree)
    }

    func testAHostNameSplitByABreakLeavesNoPartOfIt() throws {
        let tree = try stagedTree(name: "acme-\nmdm.jamfcloud.com", asFolder: true)
        assertNone(["acme", "mdm"], in: tree)
    }

    func testACredentialSplitByABreakLeavesNoPartOfIt() throws {
        let tree = try stagedTree(name: "token=abcdefgh\nijklmnop")
        assertNone(["abcdefgh", "ijklmnop"], in: tree)
    }

    func testASerialSplitByABreakLeavesNoPartOfIt() throws {
        let tree = try stagedTree(name: "C02BCD1234\n56")
        assertNone(["C02BCD", "serial-"], in: tree)
    }

    func testANameWithABreakStaysOneLine() throws {
        let tree = try stagedTree(name: "file\nforged-line.json")
        XCTAssertFalse(tree.components(separatedBy: "\n").contains { $0.hasPrefix("forged") }, tree)
        assertNone(["forged-line"], in: tree)
    }
}
