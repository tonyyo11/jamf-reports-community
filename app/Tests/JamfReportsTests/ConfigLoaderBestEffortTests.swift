import Foundation
import XCTest
@testable import JamfReports

/// A config.yaml that is there but does not load is not an absent one: the screens and sweeps
/// that fall back to defaults say so once, and a sweep that removes files stays off.
final class ConfigLoaderBestEffortTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-test-besteffort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { [folder] in try? FileManager.default.removeItem(at: folder!) }
    }

    private final class Warnings: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    /// Text an editor saved as Latin-1: the loader reads UTF-8 only, so the file does not load.
    private func latin1(_ text: String) throws -> Data {
        try XCTUnwrap(text.data(using: .isoLatin1))
    }

    private func load(_ url: URL) -> (config: ReportConfig?, warnings: [String]) {
        let seen = Warnings()
        let config = ConfigLoader.loadBestEffort(
            from: url, defaultsEffect: "the effect", warn: { effect, reason in
                seen.add("\(effect): \(reason)")
            })
        return (config, seen.all)
    }

    func testAnAbsentFileIsNilWithNoWarning() {
        let result = load(folder.appendingPathComponent("config.yaml"))
        XCTAssertNil(result.config)
        XCTAssertEqual(result.warnings, [])
    }

    func testAFileThatLoadsIsReturnedWithNoWarning() throws {
        let url = folder.appendingPathComponent("config.yaml")
        try "thresholds:\n  stale_device_days: 45\n".write(to: url, atomically: true, encoding: .utf8)
        let result = load(url)
        XCTAssertEqual(result.config?.thresholds?.staleDeviceDays, 45)
        XCTAssertEqual(result.warnings, [])
    }

    func testAFileThatDoesNotLoadIsNilWithOneWarningNamingTheEffect() throws {
        let url = folder.appendingPathComponent("config.yaml")
        try latin1("thresholds:\n  stale_device_days: 45\n# caf\u{E9}\n").write(to: url)
        let result = load(url)
        XCTAssertNil(result.config)
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
        XCTAssertTrue(result.warnings.first?.hasPrefix("the effect: ") == true)
    }

    /// The reason lands in run logs peers can read, so it never carries the file's path.
    func testTheWarningNamesNoPath() throws {
        let url = folder.appendingPathComponent("config.yaml")
        try latin1("thresholds:\n  stale_device_days: 45\n# caf\u{E9}\n").write(to: url)
        let dangling = folder.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: dangling, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: dangling.appendingPathComponent("config.yaml"),
            withDestinationURL: folder.appendingPathComponent("gone.yaml"))
        for file in [url, dangling.appendingPathComponent("config.yaml")] {
            let seen = load(file).warnings.joined(separator: "\n")
            XCTAssertFalse(seen.contains(folder.lastPathComponent), seen)
            XCTAssertFalse(seen.contains(NSUserName()), seen)
        }
    }

    func testADanglingLinkIsAFileThatDoesNotLoad() throws {
        let url = folder.appendingPathComponent("config.yaml")
        try FileManager.default.createSymbolicLink(
            at: url, withDestinationURL: folder.appendingPathComponent("gone.yaml"))
        let result = load(url)
        XCTAssertNil(result.config)
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
    }

    // MARK: - Retention: an unreadable config removes nothing and says why

    func testAnUnreadableConfigWithARetentionPolicySweepsNothingAndWarns() throws {
        let root = folder.appendingPathComponent("workspaces", isDirectory: true)
        let workspace = root.appendingPathComponent("unreadable", isDirectory: true)
        let snapshots = workspace.appendingPathComponent("jamf-cli-data/computers", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        let old = snapshots.appendingPathComponent("computers_20250101T000000.json")
        try "[]".write(to: old, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -90 * 86_400)], ofItemAtPath: old.path)
        // A policy that would remove the file, in a config.yaml the loader cannot decode.
        try latin1("retention:\n  enabled: true\n  snapshot_keep_days: 30\n  mode: delete\n"
            + "# caf\u{E9}\n").write(to: workspace.appendingPathComponent("config.yaml"))
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        let lines = Warnings()

        let swept = SnapshotRetentionService.sweepIfDue(
            profile: "unreadable", onLine: { lines.add($0.text) })

        XCTAssertEqual(swept, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "the snapshot stays")
        XCTAssertEqual(
            lines.all.filter { $0.hasPrefix("[warn] retention: config.yaml could not be read") }.count,
            1, "\(lines.all)")
        XCTAssertFalse(lines.all.joined().contains(root.lastPathComponent), "\(lines.all)")
    }
}
