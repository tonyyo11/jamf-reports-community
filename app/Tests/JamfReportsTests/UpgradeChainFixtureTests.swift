import Foundation
import os
import XCTest
@testable import JamfReports

/// The 2.13 cleanup passes over files a real 2.4 to 2.12 upgrade chain left behind
/// (`Fixtures/upgrade-chain`).
final class UpgradeChainFixtureTests: XCTestCase {
    private var base: URL!
    private var home: URL!
    private var root: URL { home.appendingPathComponent("Jamf-Reports") }
    private var workspace: URL { root.appendingPathComponent("examplecorp") }
    private var agents: URL { home.appendingPathComponent("Library/LaunchAgents") }
    private var logs: URL { home.appendingPathComponent("Library/Logs/JamfReports") }
    private var archive: URL {
        home.appendingPathComponent("Library/Application Support/JamfReports/archived-launchagents")
    }
    private var trashDir: URL { base.appendingPathComponent("Trash") }

    private static let prefix = LaunchAgentWriter.labelPrefix
    private static let daily = "\(prefix).examplecorp.daily-report"
    private static let managed = ["freshness", "backup", "reports", "scan"].map {
        "\(prefix).multi.managed-\($0)"
    }
    private static let executable = "/Applications/JamfReports.app/Contents/MacOS/JamfReports"
    private static let webhook = "https://hooks.example.invalid/workflows/chain-test-0001"

    private let claimed = OSAllocatedUnfairLock(initialState: Set<String>())

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("upgrade-chain-\(UUID().uuidString)", isDirectory: true)
        home = base.appendingPathComponent("home", isDirectory: true)
        try TestFixtures.copyDir("upgrade-chain/home", to: home)
        // The repo's .gitignore keeps every config.yaml out, so the fixture holds it under
        // another name.
        try FileManager.default.moveItem(
            at: workspace.appendingPathComponent("config.yaml.fixture"),
            to: workspace.appendingPathComponent("config.yaml"))
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        // Git keeps no empty folder; the VM had these three.
        for name in ["backup", "reports", "scan"].map({ "\(Self.prefix).multi.managed-\($0)" }) {
            try FileManager.default.createDirectory(
                at: logs.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        for folder in [agents, root.appendingPathComponent("_archived-launchagents")] {
            for name in TestFixtures.listDir(folder).map(\.lastPathComponent)
            where name.hasSuffix(".plist") {
                let url = folder.appendingPathComponent(name)
                let text = try String(contentsOf: url, encoding: .utf8)
                try Data(text.replacingOccurrences(of: "__HOME__", with: home.path).utf8)
                    .write(to: url)
            }
        }
        addTeardownBlock { [base] in try? FileManager.default.removeItem(at: base!) }
    }

    private func deps() -> LegacyResidueCleanup.Dependencies {
        let claimed = claimed, home = home!, trashDir = trashDir
        return LegacyResidueCleanup.Dependencies(
            roots: { [home.appendingPathComponent("Jamf-Reports")] }, archiveDir: archive,
            isShared: { _ in false }, log: { _ in }, logOncePerDay: { _, _ in },
            claimDay: { key in claimed.withLock { $0.insert(key).inserted } },
            agentsDir: agents, ownExecutable: URL(fileURLWithPath: Self.executable),
            bootout: { _ in 0 }, loadedState: { _ in 113 }, logsDir: logs,
            trash: { url in
                try FileManager.default.moveItem(
                    at: url, to: trashDir.appendingPathComponent(url.lastPathComponent))
            },
            userLoadedState: { _ in 113 }, home: home)
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private func names(_ dir: URL) -> [String] {
        TestFixtures.listDir(dir).map(\.lastPathComponent).sorted()
    }

    private func snapshot(_ dir: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for rel in try FileManager.default.subpathsOfDirectory(atPath: dir.path) {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(rel).path, isDirectory: &isDir)
            if !isDir.boolValue { out[rel] = try Data(contentsOf: dir.appendingPathComponent(rel)) }
        }
        return out
    }

    // MARK: - Scrub over the 2.9 backup

    func testTheTwoNineBackupLosesItsWebhookAndTheRestIsUntouched() throws {
        let bak = workspace.appendingPathComponent("config.yaml.bak-20261203-132651")
        chmod(bak.path, 0o600)
        let configBefore = try Data(contentsOf: workspace.appendingPathComponent("config.yaml"))
        XCTAssertTrue(String(decoding: configBefore, as: UTF8.self).contains(Self.webhook))
        let automation = workspace.appendingPathComponent("automation")
        let before = try snapshot(automation)
        XCTAssertFalse(before.isEmpty)

        // Two days on, so the logs are no longer "recent" and the pass really reads them.
        ReportEngine.scrubCredentials(
            workspace: workspace, dataDir: workspace.appendingPathComponent("jamf-cli-data"),
            now: Date().addingTimeInterval(2 * 86_400), agentsDir: agents,
            stillHolds: { true }, onLine: { _ in })

        let text = try String(contentsOf: bak, encoding: .utf8)
        XCTAssertFalse(text.contains("chain-test-0001"), text)
        XCTAssertTrue(text.contains("  url: \"\"\n  # notify.url removed from this copy "
            + "(was hooks.example.invalid)"), text)
        var info = stat()
        XCTAssertEqual(lstat(bak.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertEqual(names(workspace).filter { $0.hasPrefix("config.yaml.bak-") },
                       ["config.yaml.bak-20261203-132651"])
        XCTAssertEqual(try Data(contentsOf: workspace.appendingPathComponent("config.yaml")),
                       configBefore, "the live config keeps its webhook")
        XCTAssertEqual(try snapshot(automation), before, "run logs and status files stay as they were")
    }

    // MARK: - Per-Mac sweep over the 2.4 and 2.8 shapes

    func testTheSweepMovesArchivedPlistsAndTrashesOnlyLogsNoPlistNames() throws {
        let oldFolder = root.appendingPathComponent("_archived-launchagents")
        XCTAssertEqual(names(oldFolder).count, 4)

        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertEqual(names(archive).count, 4)
        XCTAssertTrue(names(archive).allSatisfy { $0.hasSuffix(".plist") })
        for label in Self.managed {
            XCTAssertTrue(names(archive).contains { $0.hasPrefix(label) }, label)
        }
        XCTAssertFalse(exists(oldFolder), "the emptied old folder is removed")
        XCTAssertEqual(names(trashDir), Self.managed.sorted())
        for label in Self.managed { XCTAssertFalse(exists(logs.appendingPathComponent(label))) }
        XCTAssertTrue(exists(logs.appendingPathComponent(Self.daily)),
                      "its plist is still in LaunchAgents, so the folder is not judged")
        XCTAssertTrue(exists(
            agents.appendingPathComponent("\(Self.daily).plist")))
    }

    // MARK: - Retire, then the next day's sweep

    func testRetiringTheDailyReportPlistFreesItsLogFolderOnTheNextDay() throws {
        LegacyResidueCleanup.sweepPerMac(deps: deps())
        let plist = agents.appendingPathComponent("\(Self.daily).plist")
        let logFolder = logs.appendingPathComponent(Self.daily)
        XCTAssertTrue(exists(logFolder))

        LegacyResidueCleanup.retireAfterSuccess(label: Self.daily, enabled: true,
            cadence: "Daily 06:00", deps: deps())

        XCTAssertFalse(exists(plist))
        XCTAssertTrue(names(archive).contains { $0.hasPrefix(Self.daily) })
        XCTAssertTrue(exists(logFolder), "kept until a sweep sees the plist gone")

        claimed.withLock { $0.removeAll() }  // the next local day
        LegacyResidueCleanup.sweepPerMac(deps: deps())

        XCTAssertFalse(exists(logFolder))
        XCTAssertTrue(names(trashDir).contains(Self.daily))
    }
}
