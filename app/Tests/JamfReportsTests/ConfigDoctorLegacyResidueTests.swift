import XCTest
@testable import JamfReports

/// Read-only Doctor rows for what earlier installs left (W9 PR 2). Each row is a pure function
/// of a folder and a storage verdict, so a test needs no sync provider; the one run-level test
/// proves the probes-off run builds none of them.
final class ConfigDoctorLegacyResidueTests: XCTestCase {

    private var dir: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        try super.setUpWithError()
        dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("jrc-legacy-rows-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: dir)
        try super.tearDownWithError()
    }

    private func folder(_ name: String, under parent: URL? = nil) throws -> URL {
        let url = (parent ?? dir).appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    // MARK: R2 backups

    private func backup(_ name: String, in backups: URL, manifest: String?) throws {
        let url = try folder(name, under: backups)
        if let manifest { try write(manifest, to: url.appendingPathComponent("manifest.json")) }
    }

    func testBackupsWithAJamfProPartWarnOnSharedStorageOnly() throws {
        let backups = try folder("backups")
        try backup("a", in: backups, manifest: #"{"label":"scheduled-1"}"#)
        try backup("b", in: backups, manifest: #"{"products":{"pro":{"state":"ok"}}}"#)
        try backup("skipped", in: backups, manifest: #"{"products":{"pro":{"state":"skipped"}}}"#)
        try backup("nomanifest", in: backups, manifest: nil)
        let shared = ProBackup.SyncedStorageChoice(place: "on iCloud Drive", setting: .notChosen)

        let rows = ConfigDoctorService.proBackupResidueRows(backupsDir: backups, choice: shared)
        XCTAssertEqual(rows.map(\.id), ["backup.pro_on_shared_storage"])
        XCTAssertEqual(rows.first?.severity, .warn)
        XCTAssertTrue(rows.first?.detail.contains(": 2") == true, rows.first?.detail ?? "")

        XCTAssertEqual(
            ConfigDoctorService.proBackupResidueRows(backupsDir: backups, choice: nil), [],
            "local storage")
        XCTAssertEqual(
            ConfigDoctorService.proBackupResidueRows(
                backupsDir: backups,
                choice: ProBackup.SyncedStorageChoice(place: "on iCloud Drive", setting: .allowed)),
            [], "the operator allowed Jamf Pro backups here")
    }

    // MARK: R3 csv exports

    func testCSVExportsAreCountedAndSeverityFollowsStorage() throws {
        let snaps = try folder("snapshots")
        try write("x", to: snaps.appendingPathComponent("computers_20260101-010101.csv"))
        try write("x", to: snaps.appendingPathComponent("computers_20260102-010101.csv"))
        try write("x", to: snaps.appendingPathComponent("other.csv"))
        try fm.createSymbolicLink(
            at: snaps.appendingPathComponent("computers_link.csv"),
            withDestinationURL: snaps.appendingPathComponent("other.csv"))

        let local = ConfigDoctorService.csvExportRows(historicalDir: snaps, shared: false)
        XCTAssertEqual(local.map(\.id), ["snapshots.csv_exports"])
        XCTAssertEqual(local.first?.severity, .suggest)
        XCTAssertTrue(local.first?.detail.contains(": 2") == true, local.first?.detail ?? "")
        XCTAssertEqual(
            ConfigDoctorService.csvExportRows(historicalDir: snaps, shared: true).first?.severity,
            .warn)
        XCTAssertEqual(
            ConfigDoctorService.csvExportRows(
                historicalDir: dir.appendingPathComponent("none"), shared: true), [])
    }

    // MARK: R7 diagnostics, R4 csv-inbox

    func testOldDiagnosticBundlesGetARowThatFollowsStorage() throws {
        let diag = try folder("diagnostics")
        try write("z", to: diag.appendingPathComponent("bundle.zip"))
        try write("z", to: diag.appendingPathComponent(".hidden"))

        XCTAssertEqual(
            ConfigDoctorService.oldDiagnosticsRows(workspace: dir, shared: false).first?.severity,
            .suggest)
        let shared = ConfigDoctorService.oldDiagnosticsRows(workspace: dir, shared: true)
        XCTAssertEqual(shared.map(\.id), ["workspace.old_diagnostics"])
        XCTAssertEqual(shared.first?.severity, .warn)
        XCTAssertEqual(ConfigDoctorService.oldDiagnosticsRows(workspace: nil, shared: true), [])
    }

    func testCSVInboxWarnsOnSharedStorageAndNamesInventoryExports() throws {
        let inbox = try folder("csv-inbox")
        try write("a", to: inbox.appendingPathComponent("export.csv"))
        let local = ConfigDoctorService.csvInboxRows(workspace: dir, shared: false)
        let shared = ConfigDoctorService.csvInboxRows(workspace: dir, shared: true)
        XCTAssertEqual(local.map(\.severity), [.suggest])
        XCTAssertEqual(shared.map(\.severity), [.warn])
        XCTAssertTrue(shared.first?.detail.contains("inventory exports") == true)
    }

    // MARK: Plists

    private func plist(_ label: String, args: [String], in agents: URL) throws {
        let body: [String: Any] = [
            "Label": label, "ProgramArguments": args,
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: body, format: .xml, options: 0)
        try data.write(to: agents.appendingPathComponent("\(label).plist"))
    }

    func testPlistRowsListEveryPrefixPlistExceptTickAndNeverWriteAnything() throws {
        let agents = try folder("LaunchAgents")
        let prefix = LaunchAgentWriter.labelPrefix
        let tick = "\(prefix).tick"
        try plist(tick, args: ["/Applications/JamfReports.app/Contents/MacOS/JamfReports"], in: agents)
        try plist("\(prefix).prod.daily", args: [
            "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
            "--profile", "prod", "--mode", "jamf-cli-only",
        ], in: agents)
        try plist(ManagedAutomation.label(for: .freshness), args: [
            "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
            "--all-profiles", "--mode", "snapshot-only",
        ], in: agents)
        try write("not a plist", to: agents.appendingPathComponent("\(prefix).broken.plist"))
        try write("x", to: agents.appendingPathComponent("com.other.tool.plist"))
        let before = try fm.contentsOfDirectory(atPath: agents.path).sorted()

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.severity == .warn })
        XCTAssertTrue(rows.allSatisfy { $0.id.hasPrefix("automation.legacy_plist") })
        let text = rows.map { $0.detail + ($0.hint ?? "") }.joined(separator: "\n")
        XCTAssertFalse(text.contains(tick), "the tick label is never listed")
        XCTAssertTrue(text.contains(ManagedAutomation.label(for: .freshness)), "reserved labels are")
        XCTAssertTrue(text.contains("\(prefix).broken.plist"), "an unreadable plist is named by file")
        XCTAssertTrue(text.contains("launchctl bootout gui/$UID"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: agents.path).sorted(), before)
    }

    func testThePlistCommandNamesTheFileFoundNotTheLabel() throws {
        let agents = try folder("LaunchAgents")
        let prefix = LaunchAgentWriter.labelPrefix
        try plist("\(prefix).prod.daily", args: [
            "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
            "--profile", "prod", "--mode", "jamf-cli-only",
        ], in: agents)
        let renamed = agents.appendingPathComponent("\(prefix).renamed.plist")
        try fm.moveItem(at: agents.appendingPathComponent("\(prefix).prod.daily.plist"), to: renamed)

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        XCTAssertEqual(rows.count, 1)
        let hint = rows.first?.hint ?? ""
        XCTAssertTrue(hint.contains(ProfileName.shellWord(renamed.path)), hint)
        XCTAssertFalse(hint.contains("prod.daily.plist"), hint)
    }

    // MARK: Wiring

    func testTheProbesOffRunBuildsNoResidueRows() throws {
        let rootURL = dir.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let diag = try folder("diagnostics", under: try folder("resrows", under: rootURL))
        try write("z", to: diag.appendingPathComponent("bundle.zip"))
        setenv("JRC_TEST_WORKSPACES_ROOT", rootURL.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let on = ConfigDoctorService.run(profile: "resrows", includeProbes: true)
        let off = ConfigDoctorService.run(profile: "resrows", includeProbes: false)
        XCTAssertTrue(on.rows.contains { $0.id == "workspace.old_diagnostics" })
        XCTAssertFalse(off.rows.contains { $0.id == "workspace.old_diagnostics" })
        XCTAssertFalse(off.rows.contains { $0.id.hasPrefix("automation.legacy_plist") })
        XCTAssertEqual(off.failCount, on.failCount)
    }
}
