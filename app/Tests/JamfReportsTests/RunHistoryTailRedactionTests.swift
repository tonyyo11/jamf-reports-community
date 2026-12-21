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
