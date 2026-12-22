import XCTest
@testable import JamfReports

/// Run History reads the tail of a log larger than 5 MB and redacts it, and a line is shared from
/// there. A cut that lands inside a key leaves a line no pattern matches (`en=<value>`), so the
/// tail starts at its first whole line.
final class RunHistoryTailRedactionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-run-history-tail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        root = folder
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try super.tearDownWithError()
    }

    /// A workspace named like a marker is hidden in the text, not in the `[partial]` marker Run
    /// History and the explainer read.
    func testAWorkspaceNamedLikeAMarkerLeavesTheMarkerInSharedText() {
        let shared = LogRedactor.redactedForSharing(
            "[partial] partial left a source\n[error] error reading partial", profile: "partial")

        XCTAssertTrue(shared.hasPrefix("[partial] "), shared)
        XCTAssertTrue(shared.contains("\n[error] "), shared)
        XCTAssertFalse(shared.contains("] partial left"), shared)
        XCTAssertFalse(shared.contains("reading partial"), shared)
    }

    /// Only a marker at the start of its line is a run's marker.
    func testAPartialMarkerIsReadAtTheStartOfALineOnly() {
        XCTAssertTrue(RunHistoryService.isPartialRun(logTailText: "x\n  [partial] 1 source"))
        XCTAssertFalse(RunHistoryService.isPartialRun(
            logTailText: "[info] the server said [partial] in its message"))
    }

    private func log(_ name: String) throws -> URL {
        let logs = root.appendingPathComponent("tailed/automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs.appendingPathComponent(name)
    }

    func testALogThatCannotBeReadSaysSo() throws {
        let file = try log("locked.log")
        try Data("[info] started\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)

        let lines = RunHistoryService.loadLog(file).map(\.text)

        XCTAssertEqual(lines, ["[warn] this log could not be read"])
    }

    /// The last bytes of a log can start inside a character; the footer on its last line still
    /// reads.
    func testATailCutInsideACharacterStillReadsItsFooter() throws {
        let footer = "[info] exit 0 after 5s outcome=ok\n"
        for limit in [1024, 2048] {
            let block = String(repeating: "é", count: limit)
            var body = block + "\n" + footer
            if (body.utf8.count - limit) % 2 == 0 { body = block + "a\n" + footer }
            let file = try log("cut-\(limit).log")
            try Data(body.utf8).write(to: file)

            let exit = limit == 1024
                ? RunHistoryService.parseLogTail(from: file).0
                : LaunchAgentService.parseLogTail(from: file).exitCode

            XCTAssertEqual(exit, 0, "\(limit)")
        }
    }

    func testTheTailOfALargeLogStartsAtItsFirstWholeLine() throws {
        let logs = root.appendingPathComponent("tailed/automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let limit = 5 * 1024 * 1024
        let cutLine = "en=SECRETVALUE1234\n"
        let rest = String(repeating: "y", count: limit - cutLine.utf8.count - 1) + "\n"
        let log = logs.appendingPathComponent("run.log")
        try Data(("first line\ntok" + cutLine + rest).utf8).write(to: log)

        let lines = RunHistoryService.loadLog(log).map(\.text)
        XCTAssertEqual(lines.first, "[truncated — showing tail]")
        XCTAssertFalse(lines.contains { $0.contains("SECRETVALUE1234") }, "\(lines.prefix(3))")
        XCTAssertEqual(lines.count, 2, "the notice and the one whole line")
    }
}
