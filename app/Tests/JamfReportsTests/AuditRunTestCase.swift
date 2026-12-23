import XCTest
@testable import JamfReports

/// The fixture the audit-run suites share: a workspace on disk whose data folder the test fills,
/// and the configs for a Jamf Pro login with and without its own Platform profile.
class AuditRunTestCase: XCTestCase {

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.lock(); stored.append(line.text); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    static let profile = "auditrun"
    static let proConfig = "output:\n  timestamp_outputs: false\n"
    /// A Jamf Pro login that also has its own Platform profile, so the Platform checks are
    /// part of the findings.
    static let platformConfig = proConfig
        + "profiles:\n  jamf_pro: auditrun\n  platform: auditrun-platform\n"

    struct Workspace {
        let root: URL
        var workspace: URL { root.appendingPathComponent(AuditRunTestCase.profile) }
        var data: URL { workspace.appendingPathComponent("jamf-cli-data", isDirectory: true) }
        var html: URL { workspace.appendingPathComponent("audit-report.html") }
        var workbooks: [String] {
            let reports = workspace.appendingPathComponent("Generated Reports", isDirectory: true)
            return ((try? FileManager.default.contentsOfDirectory(atPath: reports.path)) ?? [])
                .filter { $0.hasSuffix(".xlsx") }
        }

        func save(_ kind: String, _ text: String) throws {
            let folder = data.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appendingPathComponent("\(kind)_20261201T080000.json"))
        }

        /// A snapshot past the size limit, newer than `save`'s, left sparse. `stem` names the file
        /// differently from its folder.
        func saveOversized(_ kind: String, stem: String? = nil) throws {
            let folder = data.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("\(stem ?? kind)_20261201T090000.json")
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(BoundedFile.snapshotLimit + 1))
        }

        /// The kind's folder is a link to a folder somewhere else that holds a readable list.
        func saveLinked(_ kind: String) throws {
            let elsewhere = root.appendingPathComponent("elsewhere-\(kind)", isDirectory: true)
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try Data(#"[{"name": "No FileVault", "severity": "WARNING"}]"#.utf8)
                .write(to: elsewhere.appendingPathComponent("\(kind)_20261201T080000.json"))
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: data.appendingPathComponent(kind, isDirectory: true),
                withDestinationURL: elsewhere)
        }
    }

    @nonobjc func withWorkspace(
        config: String = proConfig, isolation: isolated (any Actor)? = #isolation,
        _ body: (Workspace) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-audit-run-\(UUID().uuidString)", isDirectory: true)
        let fixture = Workspace(root: root)
        try FileManager.default.createDirectory(
            at: fixture.workspace, withIntermediateDirectories: true)
        try config.write(
            to: fixture.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1)
            } else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            BoundedFile.resetSizeRefusals()
            try? FileManager.default.removeItem(at: root)
        }
        BoundedFile.resetSizeRefusals()
        try await body(fixture)
    }

    static let unreadableAudits = ["null", #"{"a": 1}"#, #"[{"name": "No Fi"#, "42"]
}
