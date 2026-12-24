import XCTest
@testable import JamfReports

/// The run log is read by the other Macs on a shared workspace, so a line about a config.yaml
/// that did not load names the reason and not the file's path, whatever the reason is.
@MainActor
final class CLIBridgeConfigErrorTextTests: XCTestCase {
    private final class LineBox: @unchecked Sendable { var value: [String] = [] }

    private var root: URL!
    private let fileManager = FileManager.default

    override func setUp() async throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-config-error-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
    }

    private enum Shape: CaseIterable {
        case tooLarge, folder, symbolicLink, hardLink, notUTF8
    }

    private func plant(_ shape: Shape, in workspace: URL) throws {
        let config = workspace.appendingPathComponent("config.yaml")
        switch shape {
        case .tooLarge:
            try Data(repeating: 0x23, count: ConfigLoader.maxConfigBytes + 1).write(to: config)
        case .folder:
            try fileManager.createDirectory(at: config, withIntermediateDirectories: false)
        case .symbolicLink:
            let target = workspace.appendingPathComponent("elsewhere.yaml")
            try "jamf_cli:\n  profile: other\n".write(to: target, atomically: true, encoding: .utf8)
            try fileManager.createSymbolicLink(at: config, withDestinationURL: target)
        case .hardLink:
            try "jamf_cli:\n  profile: other\n".write(to: config, atomically: true, encoding: .utf8)
            try fileManager.linkItem(at: config, to: workspace.appendingPathComponent("second.yaml"))
        case .notUTF8:
            try Data([0xFF, 0xFE, 0xFD, 0x00]).write(to: config)
        }
    }

    func testTheLineForAConfigThatDoesNotLoadWhenTheProfileIsRecordedNamesNoPath() async throws {
        for (index, shape) in Shape.allCases.enumerated() {
            let profile = "shape\(index)"
            let workspace = root.appendingPathComponent(profile, isDirectory: true)
            try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
            try plant(shape, in: workspace)

            let lines = LineBox()
            do {
                try await CLIBridge().ensureWorkspace(profile: profile) { lines.value.append($0.text) }
            } catch {
                // What the caller does with the refusal is not under test, only the log line.
            }
            let line = try XCTUnwrap(
                lines.value.first { $0.contains("could not update jamf_cli.profile") },
                "\(shape): \(lines.value)")
            let reason = line.replacingOccurrences(
                of: "[error] could not update jamf_cli.profile in config.yaml: ", with: "")
            XCTAssertNotEqual(reason, line, "\(shape): \(line)")
            XCTAssertFalse(line.contains(root.lastPathComponent), "\(shape): \(line)")
            XCTAssertFalse(line.contains(NSTemporaryDirectory()), "\(shape): \(line)")
            XCTAssertFalse(reason.contains("/"), "\(shape): \(line)")
        }
    }

    /// The same for the record of a command line run that failed on its config.yaml.
    func testTheRecordOfAFailedCommandRunNamesNoConfigPath() async throws {
        let workspace = try makeWorkspace("cli-run")
        let label = CLIRunSignals.cliLabel(
            workspace: try XCTUnwrap(WorkspaceID("cli-run")), kind: .generate)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        let signals = CLIRunSignals(
            profile: "cli-run", workspace: workspace, config: nil, mode: .jamfCLIOnly,
            kind: .generate, recorder: recorder, honesty: CollectHonestyWatcher(),
            fallbackNotify: nil)

        await signals.finishFailure(ConfigLoader.LoadError.notRegularFile(
            workspace.appendingPathComponent("config.yaml")))

        assertNoPath(in: try String(contentsOf: recorder.logURL, encoding: .utf8))
    }

    /// The same for the record of an in-app collect that threw on its config.yaml.
    func testTheRecordOfAFailedAppCollectNamesNoConfigPath() async throws {
        let workspace = try makeWorkspace("app-run")
        let config = workspace.appendingPathComponent("config.yaml")

        do {
            _ = try await WorkspaceStore.recordingCollect(
                profile: "app-run", honesty: CollectHonestyWatcher()
            ) { _ in throw ConfigLoader.LoadError.fileTooLarge(config, bytes: 9_999_999) }
            XCTFail("the error is rethrown")
        } catch {}

        let logs = workspace.appendingPathComponent("automation/logs")
        let file = try XCTUnwrap(
            fileManager.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "log" })
        assertNoPath(in: try String(contentsOf: file, encoding: .utf8))
        // And says why it failed: a record with no cause blames the network.
        let status = workspace
            .appendingPathComponent("automation/\(WorkspaceStore.appCollectRunLabel)_status.json")
        let record = try JSONSerialization.jsonObject(with: Data(contentsOf: status))
        XCTAssertEqual(
            (record as? [String: Any])?["failure_cause"] as? String, "configUnreadable")
    }

    /// `logText` keeps the file's path for every reason but a link, so no log or run record uses
    /// it: they say `unreadableText`, which names no path.
    func testNoCallerOutsideTheLoaderSpellsTheReasonWithLogText() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports")
        let files = try XCTUnwrap(
            fileManager.enumerator(at: sources, includingPropertiesForKeys: nil))
        var users: [String] = []
        var unreadable: [String: Int] = [:]
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("ConfigLoader.logText(") { users.append(url.lastPathComponent) }
            let count = text.components(separatedBy: "ConfigLoader.unreadableText(").count - 1
            if count > 0 { unreadable[url.lastPathComponent] = count }
        }
        XCTAssertEqual(users.sorted(), [])
        // A message that goes back to naming the file drops its file below this count.
        let callers = [
            "HeadlessRun.swift": 3, "WorkspaceStore+Refresh.swift": 1, "SharedConfigPin.swift": 1,
            "WorkspacePaths.swift": 1, "ProBackup.swift": 1,
            "CLIBridge.swift": 3, "ReportEngine.swift": 1,
            "ScheduledRunSignals.swift": 1,
        ]
        let short = callers.filter { unreadable[$0.key, default: 0] < $0.value }.keys.sorted()
        XCTAssertEqual(short, [], "\(unreadable)")
    }

    private func makeWorkspace(_ name: String) throws -> URL {
        let workspace = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        return workspace
    }

    private func assertNoPath(in log: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(log.contains("[error]"), log, file: file, line: line)
        XCTAssertFalse(log.contains(root.lastPathComponent), log, file: file, line: line)
        XCTAssertFalse(log.contains(NSTemporaryDirectory()), log, file: file, line: line)
    }
}
