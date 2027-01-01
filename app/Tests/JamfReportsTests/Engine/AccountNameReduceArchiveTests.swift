import Foundation
import XCTest
@testable import JamfReports

/// `ReportEngine.reduceAccountNames` beside a workspace that keeps names: the folder retention
/// archives to, and its default folders, count as that workspace's.
final class AccountNameReduceArchiveTests: XCTestCase {

    private var root: URL!
    private var workspaces: URL!
    private let now = Date()
    private let old = "_merged/old-20260101-120000"

    private static let names = #"[{"id":"1","general":{"name":"Mac-A"},"#
        + #""userAndLocation":{"username":"placeholder-user","realname":"Placeholder Name"}}]"#

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    /// Under the home folder: the temp folder resolves under /private, which the path rules
    /// refuse for any absolute path.
    override func setUpWithError() throws {
        root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-test-archive-\(UUID().uuidString)", isDirectory: true)
        workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaces, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        try write("jamf_cli:\n  profile: \"plain\"\n", "plain/config.yaml")
        try write("{}", "plain/jamf-cli-data/state/x")
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    @discardableResult
    private func write(_ text: String, _ rel: String) throws -> URL {
        let url = workspaces.appendingPathComponent(rel)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func pass(_ lines: Lines = Lines()) throws -> ReportEngine.AccountNameReduceRecord? {
        ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: "plain"), mode: .automatic, now: now,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root, hasPin: { _ in false }), onLine: lines.add)
    }

    private func refusal() throws -> ReportEngine.AccountNameReduceRefusal? {
        ReportEngine.accountNameReduceRefusal(
            workspace: try WorkspaceID(validating: "plain"), mode: .operator,
            workspacesRoot: workspaces)
    }

    private func keeper(_ settings: String, keeps: Bool = true) throws {
        try write("jamf_cli:\n  profile: \"keeper\"\n"
            + (keeps ? "  keep_account_names: true\n" : "") + settings, "keeper/config.yaml")
    }

    private func allowed(_ rel: String) -> String {
        "\"\(workspaces.appendingPathComponent(rel).path)\"\noutput:\n  allow_absolute_paths: true\n"
    }

    /// "keeper" uses its default data folder and archives to `rel`; its own retention sweep
    /// moves one old snapshot there. Returns the archived file.
    private func keeperArchives(to rel: String, keeps: Bool = true) throws -> URL {
        try keeper("retention:\n  enabled: true\n  mode: archive\n  keep_days: 30\n"
            + "  archive_dir: " + allowed(rel), keeps: keeps)
        let name = "computers_20250101T000000.json"
        try write(Self.names, "keeper/jamf-cli-data/computers/\(name)")
        XCTAssertEqual(SnapshotRetentionService.sweepIfDue(
            profile: "keeper", now: now, onLine: { _ in }), 1, "the sweep moved the snapshot")
        return workspaces.appendingPathComponent("\(rel)/jamf-cli-data/computers/\(name)")
    }

    private func plantMerged() throws {
        try write("jamf_cli:\n  profile: \"old\"\n", "\(old)/workspace/config.yaml")
    }

    /// The pass of "plain" is refused for the other workspace, and `file` keeps its bytes.
    private func assertVetoed(
        _ file: URL, why: ReportEngine.AccountNameReduceVeto.Why = .keeps, line: UInt = #line
    ) throws {
        XCTAssertNil(try pass(), "the pass", line: line)
        XCTAssertEqual(try text(file), Self.names, "the file", line: line)
        XCTAssertEqual(try refusal(), held(why), line: line)
    }

    private func held(
        _ why: ReportEngine.AccountNameReduceVeto.Why, by workspace: String? = "keeper"
    ) -> ReportEngine.AccountNameReduceRefusal {
        .sharedFolderKeeps(.init(workspace: workspace, why: why))
    }

    // MARK: Archive folders

    func testAKeepersArchiveInsideAMergedFolderIsLeftAlone() throws {
        try plantMerged()
        let file = try keeperArchives(to: "\(old)/workspace/_archive")
        let record = try pass()
        XCTAssertEqual(try text(file), Self.names)
        XCTAssertEqual(record?.seen, ["kept/old-20260101-120000"])
    }

    func testAKeepersDataFolderInsideAMergedFolderIsLeftAlone() throws {
        try plantMerged()
        let data = "\(old)/workspace/jamf-cli-data"
        let file = try write(Self.names, "\(data)/computers/computers_20250101T000000.json")
        try keeper("  data_dir: " + allowed(data))
        XCTAssertEqual(try pass()?.seen, ["kept/old-20260101-120000"])
        XCTAssertEqual(try text(file), Self.names)
    }

    func testARefusedArchiveFolderStaysInTheKeepersOwnFolder() throws {
        try plantMerged()
        try keeper("retention:\n  archive_dir: \(workspaces.path)/\(old)/workspace/_archive\n")
        let own = try write(
            Self.names, "keeper/_archive/jamf-cli-data/computers/computers_20250101T000000.json")
        XCTAssertNotNil(try pass())
        XCTAssertEqual(try text(own), Self.names)
    }

    func testAKeepersArchiveInThisWorkspacesArchiveIsLeftAlone() throws {
        let file = try keeperArchives(to: "plain/_archive")
        try assertVetoed(file)
        let detail = heldRow()?.detail
        XCTAssertTrue(
            detail?.hasPrefix("Workspace 'keeper' shares a snapshot folder") == true,
            detail ?? "none")
    }

    func testAKeepersArchiveInALeftDefaultArchiveIsLeftAlone() throws {
        try write("jamf_cli:\n  profile: \"plain\"\nretention:\n  archive_dir: arch2\n",
                  "plain/config.yaml")
        try assertVetoed(try keeperArchives(to: "plain/_archive"))
    }

    /// Retention adds `jamf-cli-data` below its archive folder.
    func testAKeepersArchiveInALeftDefaultDataFolderIsLeftAlone() throws {
        try write("jamf_cli:\n  profile: \"plain\"\n  data_dir: data2\n", "plain/config.yaml")
        try write("{}", "plain/data2/state/x")
        try assertVetoed(try keeperArchives(to: "plain"))
    }

    func testAWorkspaceThatKeepsNothingArchivesWhereItLikes() throws {
        let file = try keeperArchives(to: "plain/_archive", keeps: false)
        XCTAssertEqual(try pass()?.reduced, 1)
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
    }

    func testADataFolderInAKeepersDefaultArchiveIsLeftAlone() throws {
        let data = "keeper/_archive/jamf-cli-data"
        try write("jamf_cli:\n  profile: \"plain\"\n  data_dir: " + allowed(data),
                  "plain/config.yaml")
        try write("{}", "\(data)/state/x")
        let file = try write(Self.names, "\(data)/computers/computers_20250101T000000.json")
        try keeper("")
        try assertVetoed(file)
        try keeper("", keeps: false)
        XCTAssertEqual(try pass()?.reduced, 1, "control")
    }

    // MARK: A typed archive folder that does not read

    func testAKeeperWhoseArchiveFolderDoesNotReadStopsThePass() throws {
        try plantMerged()
        let file = try write(
            Self.names, "plain/jamf-cli-data/computers/computers_20250101T000000.json")
        try keeper("retention:\n  archive_dir: 5\n")
        let lines = Lines()
        XCTAssertNil(try pass(lines))
        try assertVetoed(file, why: .mistypedArchive)
        let line = try XCTUnwrap(lines.all.first)
        XCTAssertTrue(line.hasPrefix("[warn] account names: not removed"), line)
        XCTAssertTrue(line.contains("workspace 'keeper'"), line)
        XCTAssertTrue(line.contains("retention.archive_dir"), line)
        XCTAssertFalse(line.contains(root.path), "no path: \(line)")
        let found = SavedCopyFolders.find(
            root: workspaces, appSupport: root.appendingPathComponent("support"),
            dataDirOf: { try? WorkspacePaths.dataDir(workspace: $0) })
        XCTAssertEqual(found.ready.map(\.kept), [.workspace])

        try keeper("retention:\n  archive_dir: 5\n", keeps: false)
        XCTAssertEqual(try pass()?.reduced, 1)
    }

    // MARK: A keeper whose config.yaml does not load

    /// One wrong-typed value elsewhere in the keeper's config.yaml, so the file does not load.
    private func breakKeeperSettings() throws {
        let config = workspaces.appendingPathComponent("keeper/config.yaml")
        let broken = try text(config).replacingOccurrences(
            of: "jamf_cli:\n", with: "jamf_cli:\n  use_cached_data: maybe\n")
        try write(broken, "keeper/config.yaml")
        XCTAssertThrowsError(try ConfigLoader.loadIfPresent(from: config))
    }

    func testAKeeperWhoseSettingsDoNotLoadStopsThePass() throws {
        let file = try keeperArchives(to: "plain/_archive")
        try breakKeeperSettings()
        let lines = Lines()
        XCTAssertNil(try pass(lines), "the pass")
        try assertVetoed(file, why: .unreadable)
        let line = try XCTUnwrap(lines.all.first)
        XCTAssertTrue(line.contains("workspace 'keeper'"), line)
        XCTAssertTrue(line.contains("its config.yaml cannot be read"), line)
        XCTAssertFalse(line.contains(root.path), "no path: \(line)")
    }

    func testAMergedFolderHoldingThatKeepersArchiveIsKept() throws {
        try plantMerged()
        let file = try keeperArchives(to: "\(old)/workspace/_archive")
        try breakKeeperSettings()
        let found = SavedCopyFolders.find(
            root: workspaces, appSupport: root.appendingPathComponent("support"),
            dataDirOf: { try? WorkspacePaths.dataDir(workspace: $0) })
        XCTAssertEqual(found.ready.map(\.kept), [.workspace])
        XCTAssertNil(try pass(), "the pass")
        XCTAssertEqual(try text(file), Self.names)
    }

    // MARK: One workspace, one reason

    /// The pass of "plain" is refused for `why`; Config Doctor's row and the refusal show `text`
    /// and what follows it, and the run log says `log` (nil: nothing).
    private func assertHeldBack(
        _ why: ReportEngine.AccountNameReduceVeto.Why, by workspace: String? = "keeper",
        text: String, log: String?, line: UInt = #line
    ) throws {
        XCTAssertEqual(try refusal(), held(why, by: workspace), line: line)
        let shown = text + " Until that changes, the pass that removes account names from "
            + "snapshots saved before 2.12 removes nothing here. A removal cannot be undone."
        let row = try XCTUnwrap(heldRow(), line: line)
        XCTAssertEqual(row.detail, shown, line: line)
        XCTAssertEqual(row.names, workspace.map { [$0] } ?? [], line: line)
        XCTAssertNil(row.hint, line: line)
        XCTAssertNil(row.action, line: line)
        XCTAssertEqual(
            WorkspaceStore.accountNameReduceToast(.refused(held(why, by: workspace))).message,
            shown, line: line)
        let lines = Lines()
        XCTAssertNil(try pass(lines), "the pass", line: line)
        let head = "[warn] account names: not removed from saved snapshots, because "
        XCTAssertEqual(lines.all, log.map { [head + $0] } ?? [], line: line)
    }

    private func heldRow() -> DoctorRow? {
        ConfigDoctorService.accountNameRows(
            profile: "plain", configured: false, effective: false,
            pass: ConfigDoctorService.accountNamePass(
                profile: "plain", workspaceRoot: workspaces),
            onSharedStorage: { false }).first { $0.id == "snapshots.account_names" }
    }

    private func keepsText(_ name: String = "keeper") -> String {
        "Workspace '\(name)' shares a snapshot folder with this workspace, and "
            + "jamf_cli.keep_account_names is true in its config.yaml. If that is set to false, "
            + "the app can remove the names from the saved snapshots of both workspaces."
    }

    private func notBooleanText(_ name: String = "keeper") -> String {
        "Workspace '\(name)' shares a snapshot folder with this workspace, and the app cannot "
            + "tell from its config.yaml whether jamf_cli.keep_account_names is true or false. "
            + "Correct that file, including any line the app cannot read: true keeps the names, "
            + "false or a missing key lets the app remove them."
    }

    private func unreadableText(_ name: String = "keeper") -> String {
        "The app cannot use the config.yaml of workspace '\(name)', so it cannot tell whether "
            + "that workspace keeps account names in the same folders. Repair that file. If its "
            + "names must stay, set jamf_cli.keep_account_names to true in the repaired file."
    }

    private func danglingSettings(_ name: String) throws {
        let folder = workspaces.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: folder.appendingPathComponent("config.yaml").path,
            withDestinationPath: "/nowhere/config.yaml")
    }

    private func sharing(_ name: String = "keeper", keep: String, more: String = "") throws {
        try write("jamf_cli:\n  keep_account_names: \(keep)\nretention:\n  archive_dir: "
            + allowed("plain/_archive") + more, "\(name)/config.yaml")
    }

    private func unreadableLog(_ name: String = "keeper") -> String {
        "workspace '\(name)' may keep snapshots in this workspace's folders and its config.yaml "
            + "cannot be read or does not load; repair it, keeping any keep_account_names: true, "
            + "and the next collect tries again"
    }

    private func notBooleanLog(_ name: String = "keeper") -> String {
        "workspace '\(name)' shares a snapshot folder with this workspace and the app cannot tell "
            + "from its config.yaml whether keep_account_names is true or false; repair it, and "
            + "the next collect tries again"
    }

    func testAKeeperThatSharesAFolderIsNamed() throws {
        try sharing(keep: "true")
        try assertHeldBack(.keeps, text: keepsText(), log: nil)
    }

    func testASharingWorkspaceWithNoBooleanIsNamed() throws {
        try sharing(keep: "maybe")
        try assertHeldBack(.notBoolean, text: notBooleanText(), log: notBooleanLog())
    }

    func testASharingWorkspaceWithASkippedLineIsNamed() throws {
        try sharing(keep: "false", more: "notes: |\n  text\n")
        try assertHeldBack(.notBoolean, text: notBooleanText(), log: notBooleanLog())
    }

    func testAWorkspaceWhoseSettingsCannotBeReadIsNamed() throws {
        try danglingSettings("keeper")
        try assertHeldBack(.unreadable, text: unreadableText(), log: unreadableLog())
    }

    /// No profile can have this folder name, so its data folder lookup throws: the file is read
    /// first, and the reason is still the file.
    func testAnOddFolderWhoseSettingsCannotBeReadIsNamed() throws {
        try danglingSettings("_old")
        try assertHeldBack(
            .unreadable, by: "_old", text: unreadableText("_old"), log: unreadableLog("_old"))
    }

    func testAWorkspaceWhoseSettingsDoNotLoadIsNamed() throws {
        try keeper("")
        try breakKeeperSettings()
        try assertHeldBack(.unreadable, text: unreadableText(), log: unreadableLog())
    }

    func testAFileThatDoesNotLoadAndKeepsNothingHoldsNothingBack() throws {
        try sharing(keep: "false")
        try breakKeeperSettings()
        XCTAssertNil(try refusal())
    }

    func testAWorkspaceWithNoUsableDataFolderIsNamed() throws {
        try write("jamf_cli:\n  data_dir: 5\n  keep_account_names: false\n", "keeper/config.yaml")
        let text = "The app cannot use the data folder of workspace 'keeper', so it cannot tell "
            + "whether that workspace uses the same folders. Check that folder and "
            + "jamf_cli.data_dir in its config.yaml."
        try assertHeldBack(.noDataFolder, text: text, log: "workspace 'keeper' may keep "
            + "snapshots in this "
            + "workspace's folders and the app cannot use its data folder; check that "
            + "folder and jamf_cli.data_dir in its config.yaml, and the next collect tries again")
    }

    func testAWorkspaceWhoseArchiveFolderDoesNotReadIsNamed() throws {
        try keeper("retention:\n  archive_dir: 5\n")
        let text = "Workspace 'keeper' may keep account names, and the app cannot read "
            + "retention.archive_dir in its config.yaml, so it does not know where that "
            + "workspace archives snapshots. Correct that setting."
        try assertHeldBack(.mistypedArchive, text: text, log: "workspace 'keeper' may keep "
            + "account names and "
            + "its retention.archive_dir is not read as typed, so its archive folder is not "
            + "known; repair it, and the next collect tries again")
    }

    func testAWorkspacesFolderThatCannotBeListedIsSaid() throws {
        let path = workspaces.path
        XCTAssertEqual(chmod(path, 0o311), 0)
        defer { chmod(path, 0o755) }
        let text = "The app cannot list the workspaces folder, so it cannot check whether another "
            + "workspace keeps account names in the same folders. Check that your account can "
            + "read that folder."
        try assertHeldBack(.rootUnlistable, by: nil, text: text, log: "the workspaces folder could "
            + "not be "
            + "listed to check the other workspaces; tried again on the next collect")
    }

    /// The folder name is the profile name percent-encoded; the screen and log show the name.
    func testAnEncodedFolderNameIsShownAsItsProfileName() throws {
        try sharing("Acme%2FProd", keep: "maybe")
        try assertHeldBack(
            .notBoolean, by: "Acme/Prod", text: notBooleanText("Acme/Prod"),
            log: notBooleanLog("Acme/Prod"))
    }

    // MARK: Two workspaces that hold it back

    /// The log speaks of the first of the two that the folder listing returns, and says nothing
    /// when that one keeps names on purpose. The engine does not sort, so the order is read here.
    func testWithTwoHoldingItBackOnlyTheFirstListedReachesTheLog() throws {
        let file = try write(
            Self.names, "plain/jamf-cli-data/computers/computers_20250101T000000.json")
        for name in ["peer-one", "peer-two"] {
            try FileManager.default.createDirectory(
                at: workspaces.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let listed = try XCTUnwrap(FileManager.snapshotFolderEntries(
            in: workspaces.resolvingSymlinksInPath(), includingPropertiesForKeys: nil))
            .map(\.lastPathComponent).filter { $0.hasPrefix("peer-") }
        XCTAssertEqual(listed.count, 2)
        let first = try XCTUnwrap(listed.first), second = try XCTUnwrap(listed.last)
        func config(_ name: String) -> URL {
            workspaces.appendingPathComponent("\(name)/config.yaml")
        }
        let unreadable: (String) throws -> Void = { try self.danglingSettings($0) }
        let notBoolean: (String) throws -> Void = { try self.sharing($0, keep: "maybe") }
        let keeps: (String) throws -> Void = { try self.sharing($0, keep: "true") }
        let head = "[warn] account names: not removed from saved snapshots, because "

        for (holdFirst, holdSecond, log) in [
            (unreadable, notBoolean, [head + unreadableLog(first)]),
            (keeps, unreadable, []),
            (unreadable, keeps, [head + unreadableLog(first)]),
        ] {
            for name in listed { try? FileManager.default.removeItem(at: config(name)) }
            try holdFirst(first)
            try holdSecond(second)
            let lines = Lines()
            XCTAssertNil(try pass(lines), "the pass")
            XCTAssertEqual(lines.all, log)
            XCTAssertEqual(try text(file), Self.names)
            // The second one holds the removal back on its own as well.
            try FileManager.default.removeItem(at: config(first))
            XCTAssertNotNil(try refusal(), "the second workspace")
        }
    }
}
