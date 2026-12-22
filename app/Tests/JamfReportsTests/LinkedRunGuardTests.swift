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

    /// The permission sweep a run ends with writes wherever the folder leads, so a linked
    /// workspaces folder is left alone; the run goes on.
    func testTheSweepLeavesALinkedWorkspacesFolderAlone() throws {
        try linkedRoot()
        let config = try XCTUnwrap(ProfileService.workspaceURL(for: "ws"))
            .appendingPathComponent("config.yaml")
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: config.path)

        let result = WorkspacePermissionHardener.tighten(profile: "ws")

        XCTAssertFalse(result.enumerated)
        let attributes = try fileManager.attributesOfItem(atPath: config.path)
        XCTAssertEqual((attributes[.posixPermissions] as? Int).map { $0 & 0o777 }, 0o644)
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

    /// A new workspace is a config save, which a linked workspaces folder refuses: the reason,
    /// in the run's output and on screen, points to where the folder is chosen.
    func testANewWorkspaceUnderALinkedRootSaysWhyAndWhereToChangeIt() async throws {
        try linkedRoot()

        let lines = Lines()
        var thrown: Error?
        do {
            try await CLIBridge().ensureWorkspace(profile: "fresh") { lines.value.append($0.text) }
        } catch { thrown = error }

        let failed = try XCTUnwrap(
            lines.value.first { $0.hasPrefix("[error] workspace init failed") }, "\(lines.value)")
        XCTAssertTrue(failed.contains("link"), failed)
        XCTAssertTrue(failed.contains("Settings, under Workspace location"), failed)
        XCTAssertFalse(failed.contains(home.lastPathComponent), failed)
        let shown = try XCTUnwrap(thrown).localizedDescription
        XCTAssertTrue(shown.contains("Settings, under Workspace location"), shown)
    }

    /// The record says it once, even when the run's own copy of the line reaches it too.
    func testTheRunRecordSaysALinkedFolderOnce() throws {
        for plant in [{ try self.linkedRoot() }, { _ = try self.linkedWorkspace() }] {
            try plant()
            let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: "ws"))
            let label = CLIRunSignals.cliLabel(
                workspace: try XCTUnwrap(WorkspaceID("ws")), kind: .collect)
            let recorder = try XCTUnwrap(
                ScheduledRunRecorder(workspace: workspace, label: label))
            CLIBridge.sayLinkedRun(profile: "ws") { recorder.record($0.text) }
            recorder.finish(outcome: .ok, exitCode: 0)

            let text = try String(contentsOf: recorder.logURL, encoding: .utf8)
            let said = text.components(separatedBy: "\n").filter { $0.contains("folder is a link") }
            XCTAssertEqual(said.count, 1, text)
            XCTAssertTrue(said.allSatisfy { $0.hasPrefix("[warn] ") && !$0.contains("/") }, text)
            try fileManager.removeItem(at: home.appendingPathComponent("Library"))
        }
    }

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// Five wakes of the real tick for a daily schedule whose workspaces folder is a link: one
    /// run, its record, and no overdue row.
    func testFiveWakesRunALinkedWorkspaceOnceAndRecordIt() async throws {
        try linkedRoot()
        addTeardownBlock { TimedProcessBox.reopen() }
        let label = "\(LaunchAgentWriter.labelPrefix).ws.daily"
        // The record is stamped with the real time, so the schedule fires just before it.
        let start = Date()
        let fire = Calendar.current.dateComponents(
            [.hour, .minute], from: start.addingTimeInterval(-600))
        let daily = Schedule(
            name: "daily", profile: "ws",
            schedule: String(format: "Daily %02d:%02d", fire.hour ?? 0, fire.minute ?? 0),
            cadence: "custom",
            mode: .jamfCLIOnly, next: "", last: "", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label)
        let store = ScheduleStore(url: home.appendingPathComponent("schedules.json"))
        try store.save([try XCTUnwrap(ScheduleRecord(schedule: daily))])
        let clock = Clock(start)
        // Overdue is judged only for a fire after the workspace existed.
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: "ws")).resolvingSymlinksInPath()
        try fileManager.setAttributes(
            [.creationDate: clock.now.addingTimeInterval(-86_400)], ofItemAtPath: folder.path)
        let environment = TickEnvironment(
            lock: TickLock(url: home.appendingPathComponent(".tick.lock")),
            blockedURL: home.appendingPathComponent(".tick.blocked"),
            stateURL: home.appendingPathComponent("tick-state.json"),
            markerDir: home.appendingPathComponent("run-now"), scheduleStore: store,
            profiles: { [JamfCLIProfile(name: "ws", url: "", schedules: 0, status: .ok)] },
            policy: { AutomationPolicy() }, clock: { clock.now },
            summaryIsMissing: { _, _, _ in false })

        for _ in 0..<5 {
            _ = await runTick(arguments: ["--tick"], environment: environment)
            clock.now.addTimeInterval(1)
        }

        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: "ws"))
        let reports = try fileManager.subpathsOfDirectory(atPath: workspace.path)
            .filter { $0.hasSuffix(".xlsx") }
        XCTAssertEqual(reports.count, 1, "\(reports)")
        let records = RunHistoryService.list(profile: "ws")
        XCTAssertEqual(records.count, 1, "\(records.map(\.logURL.lastPathComponent))")
        // Later the same day, past the grace a late run is given.
        let later = clock.now.addingTimeInterval(6 * 3600)
        let inputs = LaunchAgentService.healthInputs(
            schedules: [daily], statusProfile: nil, now: later,
            tickState: TickState.load(url: environment.stateURL))
        let kinds = AutomationHealth.evaluate(inputs: inputs, now: later).map(\.kind)
        XCTAssertFalse(kinds.contains(.overdue), "\(kinds)")
    }

    func testALocalFolderHasNoLinkedRowOrWarning() throws {
        let real = try folder("local/Jamf-Reports")
        try makeWorkspace(at: folder("local/Jamf-Reports/ws"))
        use(real)

        XCTAssertEqual(doctorRows(), [])
        XCTAssertNil(CollectRouter.scheduleRunWarning(schedule()))
    }
}
