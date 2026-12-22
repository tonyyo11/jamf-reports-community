import XCTest
@testable import JamfReports

/// A run through a linked workspaces folder, or a workspace folder linked inside a shared one,
/// writes where a teammate could point it. The run goes on and says so.
final class LinkedRunGuardTests: XCTestCase {
    private final class Lines: @unchecked Sendable { var value: [String] = [] }

    private let fileManager = FileManager.default
    private var home: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Home-relative: the storage check reads a `Library/CloudStorage` path as a sync mount.
        home = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-linkedrun-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        let top = home!
        addTeardownBlock { try? FileManager.default.removeItem(at: top) }
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try super.tearDownWithError()
    }

    private func folder(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path, isDirectory: true)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeWorkspace(at url: URL) throws {
        try "jamf_cli:\n  profile: ws\n".write(
            to: url.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func use(_ root: URL) {
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    /// The workspaces folder is a link from a local disk into a sync mount.
    private func linkedRoot() throws {
        let shared = try folder("Library/CloudStorage/OneDrive-JRCTest/Jamf-Reports")
        try makeWorkspace(at: folder("Library/CloudStorage/OneDrive-JRCTest/Jamf-Reports/ws"))
        let link = home.appendingPathComponent("root-link")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: shared)
        use(link)
    }

    /// A workspace folder in a shared workspaces folder that leads to a folder of this Mac.
    @discardableResult
    private func linkedWorkspace() throws -> URL {
        let shared = try folder("Library/CloudStorage/OneDrive-JRCTest/Jamf-Reports")
        let target = try folder("elsewhere/ws")
        try makeWorkspace(at: target)
        try fileManager.createSymbolicLink(
            at: shared.appendingPathComponent("ws"), withDestinationURL: target)
        use(shared)
        return target
    }

    private func entries(under url: URL) throws -> [String] {
        try fileManager.subpathsOfDirectory(atPath: url.path).filter { $0 != "config.yaml" }
    }

    private func warnings(_ lines: [String]) -> [String] {
        lines.filter { $0.hasPrefix("[warn] ") && $0.contains("folder is a link") }
    }

    func testBothLinkedFoldersHaveAWarningWithNoPath() throws {
        for plant in [{ try self.linkedRoot() }, { _ = try self.linkedWorkspace() }] {
            try plant()
            let warning = try XCTUnwrap(WorkspacePaths.linkedRunWarning(profile: "ws"))
            XCTAssertFalse(warning.contains("/"), warning)
            XCTAssertFalse(warning.contains(home.lastPathComponent), warning)
            try fileManager.removeItem(at: home.appendingPathComponent("Library"))
        }
    }

    func testALinkOnALocalDiskAndAPlainFolderHaveNone() throws {
        let real = try folder("local/Jamf-Reports")
        try makeWorkspace(at: folder("local/Jamf-Reports/ws"))
        let link = home.appendingPathComponent("local-link")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: real)

        for root in [link, real] {
            use(root)
            XCTAssertNil(WorkspacePaths.linkedRunWarning(profile: "ws"), root.path)
        }
    }

    func testASetUpSaysALinkedFolderOnceAndGoesOn() async throws {
        for plant in [{ try self.linkedRoot() }, { _ = try self.linkedWorkspace() }] {
            try plant()
            let lines = Lines()
            try await CLIBridge().ensureWorkspace(profile: "ws") { lines.value.append($0.text) }

            XCTAssertEqual(warnings(lines.value).count, 1, "\(lines.value)")
            XCTAssertNil(CollectRouter.runRefusal(profile: "ws", operation: "Collect", config: nil))
            try fileManager.removeItem(at: home.appendingPathComponent("Library"))
        }
    }

    func testABackupAndACachedSnapshotSayItAndGoOn() async throws {
        let target = try linkedWorkspace()

        let lines = Lines()
        // The backup ends where a test has no jamf-cli; only the line before that is read.
        _ = try? await CLIBridge().backupRun(profile: "ws", label: nil) {
            lines.value.append($0.text)
        }
        XCTAssertEqual(warnings(lines.value).count, 1, "\(lines.value)")

        lines.value = []
        CLIBridge.saveJSONSnapshot(data: Data("{}".utf8), profile: "ws", type: "computers") {
            lines.value.append($0.text)
        }
        XCTAssertEqual(warnings(lines.value).count, 1, "\(lines.value)")
        XCTAssertFalse(try entries(under: target).isEmpty)
    }

    /// State that stops a second alert stays on this Mac, as for a linked `automation`.
    func testStateFilesStayOnThisMacUnderALinkedFolder() throws {
        try linkedWorkspace()
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: "ws"))

        let marker = AutomationStateFile.url(named: "marker", in: workspace)

        XCTAssertFalse(marker.path.hasPrefix(workspace.path + "/"), marker.path)
    }

    private func schedule(multi: Bool = false) -> Schedule {
        Schedule(
            name: "nightly", profile: "ws", schedule: "Daily 06:20", cadence: "daily",
            mode: .jamfCLIOnly, next: "", last: "", lastStatus: .ok, artifacts: [],
            enabled: true,
            multiTarget: multi ? MultiTarget(scope: .all, sequential: true) : nil)
    }

    private func doctorRows() -> [DoctorRow] {
        ConfigDoctorService.linkedFolderRows(
            workspace: ProfileService.workspaceURL(for: "ws"),
            root: ProfileService.workspacesRoot())
    }

    func testDoctorAndTheScheduleRowNameALinkedWorkspacesFolder() throws {
        try linkedRoot()

        XCTAssertEqual(doctorRows().map(\.id), ["workspace.linked_root"])
        XCTAssertNotNil(CollectRouter.scheduleRunWarning(schedule()))
        XCTAssertNotNil(CollectRouter.scheduleRunWarning(schedule(multi: true)))
    }

    func testDoctorAndTheScheduleRowNameALinkedWorkspaceFolder() throws {
        try linkedWorkspace()

        XCTAssertEqual(doctorRows().map(\.id), ["workspace.linked_folder"])
        XCTAssertNotNil(CollectRouter.scheduleRunWarning(schedule()))
        XCTAssertNil(CollectRouter.scheduleRunWarning(schedule(multi: true)))
    }

    func testTheScheduleRowCarriesTheWarning() {
        let input = LaunchAgentService.ScheduleHealthInput(
            label: "nightly", displayName: "nightly", enabled: true, expectedFire: nil,
            lastRunFinishedAt: nil, lastRunSuccess: nil, warning: "linked")

        let issues = AutomationHealth.evaluate(inputs: [input])

        XCTAssertEqual(issues.map(\.kind), [.warning])
        XCTAssertEqual(issues.first?.reason, "linked")
    }

    /// One row says it for every schedule, and an overdue row carries it too: the run record is
    /// not written through a link, so such a schedule reads overdue.
    func testTheScheduleRowSaysALinkedFolderOnceAndOnAnOverdueRow() {
        func input(_ label: String, expected: Date? = nil) -> LaunchAgentService.ScheduleHealthInput {
            LaunchAgentService.ScheduleHealthInput(
                label: label, displayName: label, enabled: true, expectedFire: expected,
                lastRunFinishedAt: nil, lastRunSuccess: nil, warning: "linked")
        }

        let issues = AutomationHealth.evaluate(inputs: [
            input("a"), input("b"), input("late", expected: Date(timeIntervalSinceNow: -86_400)),
        ])

        XCTAssertEqual(issues.map(\.kind), [.warning, .overdue])
        XCTAssertEqual(issues.map(\.reason), ["linked", "linked"])
    }

    func testALocalFolderHasNoLinkedRowOrWarning() throws {
        let real = try folder("local/Jamf-Reports")
        try makeWorkspace(at: folder("local/Jamf-Reports/ws"))
        use(real)

        XCTAssertEqual(doctorRows(), [])
        XCTAssertNil(CollectRouter.scheduleRunWarning(schedule()))
    }
}
