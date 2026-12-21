import XCTest
@testable import JamfReports

/// A name another Mac wrote into the data folder reaches the bundle's `workspace_tree.txt`
/// redacted as it was written, then shown on one line.
final class DiagnosticBundleTreeRedactionTests: XCTestCase {
    private func makeDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-TreeRedaction-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// The tree a bundle stages for a workspace holding one file named `fileName`, redacted
    /// with a redactor seeded from a snapshot that names a computer `seededName`.
    private func stagedTree(fileName: String, seededName: String) throws -> String {
        let root = try makeDir()
        let fm = FileManager.default
        let logs = root.appendingPathComponent("automation/logs", isDirectory: true)
        let summaries = root.appendingPathComponent("snapshots/computers/summaries", isDirectory: true)
        let data = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for dir in [logs, summaries, data] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent(fileName))
        try "foo: bar\n".write(
            to: root.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)

        let seedDir = try makeDir()
        try JSONSerialization.data(withJSONObject: [["computerName": seededName]])
            .write(to: seedDir.appendingPathComponent("computers.json"))
        let redactor = DiagnosticRedactor()
        XCTAssertEqual(redactor.seedFromWorkspace(seedDir), 1)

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

    func testASeededNameSplitByABreakInAFileNameIsNotInTheTree() throws {
        let tree = try stagedTree(
            fileName: "Jane\nPrivateLaptop.txt", seededName: "Jane\nPrivateLaptop")
        XCTAssertFalse(tree.contains("PrivateLaptop"), tree)
        XCTAssertFalse(tree.contains("Jane"), tree)
        XCTAssertFalse(
            tree.components(separatedBy: "\n").contains { $0.hasPrefix("PrivateLaptop") }, tree)
    }

    func testASeededNameWithNoBreakIsNotInTheTreeWhenTheFileNameHasOne() throws {
        let tree = try stagedTree(
            fileName: "Jane\nPrivateLaptop.txt", seededName: "JanePrivateLaptop")
        XCTAssertFalse(tree.contains("PrivateLaptop"), tree)
    }
}
