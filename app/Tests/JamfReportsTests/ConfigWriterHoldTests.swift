import XCTest
@testable import JamfReports

/// The app's own writers of config.yaml, over a section holding something they could not read.
final class ConfigWriterHoldTests: XCTestCase {
    private nonisolated(unsafe) var root: URL!
    private static let profile = "writers"
    private static let html = "html:\n  a: 1\n"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-writers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func config(_ text: String) throws -> URL {
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: Self.profile))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("config.yaml")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private var support: URL { root.appendingPathComponent("support", isDirectory: true) }

    private func skipSource() throws {
        try CollectSkipConfigWriter.setCollecting(
            "scripts", false, profile: Self.profile, appSupport: support)
    }

    private func customize() throws {
        var bases = CustomizeView.OptionBases()
        try CustomizeView.writeOptions(
            ChartsOptions(savePNGs: false, perMajorCharts: true), withWorkbook: true,
            percentDecimals: 0, profile: Self.profile, bases: &bases) { _ in }
    }

    private func notifications() throws {
        try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "", detail: "full", profile: Self.profile)
    }

    private func aiSettings() throws {
        try AIConfigWriter.save(AIConfig(enabled: false), profile: Self.profile)
    }

    private func platformLogin() throws {
        try ProfilesConfigWriter.save(
            .platform, to: "pl", workspace: Self.profile, appSupport: support,
            workspaceAuth: { _ in nil })
    }

    private func backUpHere() throws {
        try BackupChoiceConfigWriter.save(.pro, on: true, profile: Self.profile, appSupport: support)
    }

    func testEachWriterRefusesAndNamesWhatItCouldNotRead() throws {
        typealias Case = (id: String, typed: String, write: () throws -> Void, names: [String])
        let cases: [Case] = [
            ("G1", "jamf_cli:\n  profile: main\n  collect_opt_in:\n\t- a\n" + Self.html,
             skipSource, ["jamf_cli.collect_opt_in"]),
            ("G2", "jamf_cli:\n  use_cached_data: [a,\n    b]\n  profile: main\n",
             skipSource, []),
            ("G5", "html:\n  with_workbook: maybe\n", customize, ["html.with_workbook"]),
            ("G6", "html:\n  sections: [a, b\n  with_workbook: false\n", customize,
             ["html.sections"]),
            ("G7", "notify:\n  enabled: true\n  url: https://h/x\n  heartbeat: maybe\n",
             notifications, ["notify.heartbeat"]),
            ("G8", "notify:\n  enabled: true\n  url https://h/x\n", notifications,
             ["notify.url"]),
            ("G9", "ai:\n  enabled: true\n  tier: privat\n", aiSettings, ["ai.tier"]),
            // The tab puts `protect: pr` at the top level. No names: the file does not load.
            ("G10", "profiles:\n  jamf_pro: main\n\tprotect: pr\n", platformLogin, []),
            ("G11", "profiles:\n  jamf_pro: main\n  protect pr\n", platformLogin,
             ["profiles.protect"]),
            ("G12", "backup\n  keep: 5\n", backUpHere, ["backup"]),
            ("N12", "backup:\n  pro_on_synced_storage: maybe\n", backUpHere,
             ["backup.pro_on_synced_storage"]),
            ("N13", "backup: yes\n", backUpHere, ["backup"]),
        ]
        for (id, typed, write, names) in cases {
            let url = try config(typed)
            XCTAssertThrowsError(try write(), id) {
                if names.isEmpty, $0 is ConfigLoader.LoadError
                    || $0 is ProfilesConfigWriter.WriteError { return }
                guard case ConfigService.ConfigError.heldBlock(let held) = $0 else {
                    return XCTFail("\(id): \($0)")
                }
                XCTAssertEqual(held.keys, names, id)
            }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), typed, id)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(
                atPath: url.deletingLastPathComponent().path), ["config.yaml"], id)
        }
    }

    func testAWriterLeavesWhatStandsAfterItsSection() throws {
        let notify = "notify\n  url: https://h/x\n"
        var url = try config("charts:\n  save_png: true\n" + notify + Self.html)
        try customize()
        var text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("  save_png: false\n"), "G4 \(text)")
        XCTAssertTrue(text.contains(notify), "G4 \(text)")

        url = try config("backup:\n  a: 1\n---\n  b: 2\n")
        try backUpHere()
        text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("  pro_on_synced_storage: true\n"), "G13 \(text)")
        XCTAssertTrue(text.contains("---\n  b: 2\n"), "G13 \(text)")
    }

    /// G3: nobody is there to answer a refusal, so a run whose login is its workspace's goes on.
    func testARunGoesOnPastASectionItCouldNotRead() async throws {
        for typed in ["jamf_cli:\n  collect_skip:\n\t- a\n", "jamf_cli\n  profile: other\n"] {
            let url = try config(typed)
            let lines = LineBox()
            try await CLIBridge().ensureWorkspace(profile: Self.profile) { line in
                lines.add(line)
            }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), typed)
            let warned = lines.all.filter { $0.level == .warn }.map(\.text)
            XCTAssertEqual(warned.count, 1, "\(warned)")
            XCTAssertTrue(
                warned.first?.contains("jamf_cli.profile was not set. Keys in config.yaml") == true,
                "\(warned)")
        }
    }

    /// A readable login of another workspace still stops the run.
    func testARunStopsWhenTheFileNamesAnotherLogin() async throws {
        let typed = "jamf_cli:\n  profile: other\n  words\n"
        let url = try config(typed)
        do {
            try await CLIBridge().ensureWorkspace(profile: Self.profile) { _ in }
            XCTFail("the run went on")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("line 3"), "\(error)")
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), typed)
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [CLIBridge.LogLine] = []
    func add(_ line: CLIBridge.LogLine) { lock.withLock { lines.append(line) } }
    var all: [CLIBridge.LogLine] { lock.withLock { lines } }
}
