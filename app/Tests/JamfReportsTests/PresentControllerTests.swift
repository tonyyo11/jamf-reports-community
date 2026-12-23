import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// Opening, covering and ending Present (spec §3, §4), with a fake window registry and stubbed
/// summary check and load, so no test reads a real workspace: the saved-scope test writes a
/// config.yaml into a temporary one (`workspaceWithScope`) and the School test loads one that
/// does not exist.
@MainActor
final class PresentControllerTests: XCTestCase {
    final class FakeRegistry: MainWindowRegistry {
        var onMiniaturize: () -> Void = {}
        var miniaturizeCount = 0
        func register(_ window: NSWindow) {}
        func miniaturizeAll() {
            miniaturizeCount += 1
            onMiniaturize()
        }
    }

    nonisolated private static func load() -> PresentLoad {
        let summaries = ["2026-12-01", "2026-12-02"].map {
            DailySummary(
                date: $0, totalDevices: 10, fileVaultPct: 90, compliancePct: 80, staleCount: 1,
                osCurrentPct: 70, crowdstrikePct: nil, patchPct: 60, source: "jamf-cli")
        }
        return PresentLoad(
            trendSnapshot: TrendStore.TrendSnapshot(
                summaries: summaries, latestSnapshotDate: nil, hasEverFetchedLive: true,
                bandSeries: [:], baselineNames: []),
            inventoryRows: nil, inventoryDate: nil, sofaRows: [], school: nil)
    }

    private func controller(
        hasSummary: Bool, registry: FakeRegistry = FakeRegistry()
    ) -> PresentController {
        PresentController(
            registry: registry, summaryCheck: { _ in hasSummary }, loader: { _, _ in Self.load() })
    }

    private func liveWorkspace() -> WorkspaceStore {
        let workspace = WorkspaceStore(demoMode: false)
        workspace.profile = "present-test"
        return workspace
    }

    /// Yields until `done` holds; the observation backstop ends a session from a main-actor task.
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<100 where !done() { await Task.yield() }
    }

    func testNoSummaryShowsNothingToPresentAndCoversNothing() async {
        let registry = FakeRegistry()
        let controller = controller(hasSummary: false, registry: registry)
        controller.open(workspace: liveWorkspace())
        await controller.startTask?.value
        guard case .nothingToPresent = controller.session?.state else {
            return XCTFail("expected nothingToPresent")
        }
        XCTAssertFalse(controller.windowsCovered)
        XCTAssertEqual(registry.miniaturizeCount, 0)
    }

    func testSummaryFilesNoneReadableIsItsOwnStateNotADemoDate() async {
        let controller = PresentController(
            registry: FakeRegistry(), summaryCheck: { _ in true },
            loader: { _, _ in
                PresentLoad(
                    trendSnapshot: TrendStore.TrendSnapshot(
                        summaries: [], latestSnapshotDate: nil, hasEverFetchedLive: true,
                        bandSeries: [:], baselineNames: []),
                    inventoryRows: nil, inventoryDate: nil, sofaRows: [], school: nil)
            })
        controller.open(workspace: liveWorkspace())
        await controller.startTask?.value
        guard case .unreadable = controller.session?.state else {
            return XCTFail("expected unreadable")
        }
        XCTAssertNil(controller.session?.snapshot)
    }

    func testOpenCoversBeforeItMinimizes() async {
        let registry = FakeRegistry()
        let controller = controller(hasSummary: true, registry: registry)
        var coveredAtMinimize: Bool?
        let minimized = expectation(description: "miniaturizeAll")
        registry.onMiniaturize = {
            coveredAtMinimize = controller.windowsCovered
            minimized.fulfill()
        }
        controller.open(workspace: liveWorkspace())
        await controller.startTask?.value
        XCTAssertEqual(registry.miniaturizeCount, 0, "nothing minimizes before a cover appears")
        controller.coverAppeared()
        controller.coverAppeared()
        await fulfillment(of: [minimized], timeout: 5)
        XCTAssertEqual(coveredAtMinimize, true)
        XCTAssertEqual(registry.miniaturizeCount, 1, "the second window's cover adds nothing")
        XCTAssertNotNil(controller.session?.snapshot)
        XCTAssertEqual(controller.session?.metric, controller.session?.snapshot?.trendMetrics.first)
    }

    func testClosingTheWindowKeepsTheCoverAndStopClearsIt() async {
        let registry = FakeRegistry()
        let controller = controller(hasSummary: true, registry: registry)
        let workspace = liveWorkspace()
        controller.open(workspace: workspace)
        await controller.startTask?.value
        controller.coverAppeared()
        controller.presentWindowClosed(controller.session)
        XCTAssertNil(controller.session)
        XCTAssertTrue(controller.windowsCovered, "CUJ 4b: the cover stays")

        // Reopening under the cover skips the cover step.
        controller.open(workspace: workspace)
        await controller.startTask?.value
        controller.coverAppeared()
        XCTAssertNotNil(controller.session?.snapshot)
        XCTAssertEqual(registry.miniaturizeCount, 1)

        controller.stopPresenting()
        XCTAssertNil(controller.session)
        XCTAssertFalse(controller.windowsCovered)
    }

    /// Holds the load until released, and counts the loads started.
    actor Gate {
        private var released = false
        private(set) var loads = 0
        private(set) var schoolFlags: [Bool] = []
        /// A load that gave up waiting: the test went on without releasing it.
        private(set) var timedOut = false
        func wait(isSchool: Bool) async {
            loads += 1
            schoolFlags.append(isSchool)
            let end = ContinuousClock.now + .seconds(30)  // bounded: a failed test must not spin
            while !released, ContinuousClock.now < end { await Task.yield() }
            if !released { timedOut = true }
        }
        func release() { released = true }
    }

    private func gated(_ gate: Gate, registry: FakeRegistry = FakeRegistry()) -> PresentController {
        addTeardownBlock {
            let expired = await gate.timedOut
            XCTAssertFalse(expired, "a load waited 30 s at the gate")
        }
        return PresentController(
            registry: registry, summaryCheck: { _ in true },
            loader: { _, isSchool in
                await gate.wait(isSchool: isSchool)
                return Self.load()
            })
    }

    private func preparing(_ controller: PresentController) async {
        await settle {
            if case .preparing = controller.session?.state { true } else { false }
        }
    }

    func testOpeningTwiceKeepsOneSessionAndOneLoad() async {
        let gate = Gate()
        let controller = gated(gate)
        let workspace = liveWorkspace()
        controller.open(workspace: workspace)
        let first = controller.session
        await preparing(controller)
        controller.open(workspace: workspace)
        XCTAssertTrue(controller.session === first)
        await gate.release()
        await controller.startTask?.value
        let loads = await gate.loads
        XCTAssertEqual(loads, 1)
        XCTAssertNotNil(controller.session?.snapshot)
    }

    func testStopDuringLoadingLeavesNoSessionOrCover() async {
        let gate = Gate()
        let registry = FakeRegistry()
        let controller = gated(gate, registry: registry)
        controller.open(workspace: liveWorkspace())
        await preparing(controller)
        XCTAssertTrue(controller.windowsCovered)
        controller.stopPresenting()
        await gate.release()
        await controller.startTask?.value
        XCTAssertNil(controller.session)
        XCTAssertFalse(controller.windowsCovered)
        controller.coverAppeared()
        XCTAssertEqual(registry.miniaturizeCount, 0)
    }

    func testAWorkspaceChangeDuringLoadingEndsTheSessionAndDropsTheLoad() async {
        let gate = Gate()
        let controller = gated(gate)
        let workspace = liveWorkspace()
        controller.open(workspace: workspace)
        await preparing(controller)
        workspace.profile = "present-test-other"
        await settle { controller.session == nil }
        await gate.release()
        await controller.startTask?.value
        XCTAssertNil(controller.session)
        XCTAssertTrue(controller.windowsCovered)
    }

    func testASchoolWorkspaceLoadsTheSchoolSnapshot() async {
        let gate = Gate()
        let controller = gated(gate)
        let workspace = liveWorkspace()
        workspace.profiles = [JamfCLIProfile(
            name: "present-test", url: "", schedules: 0, status: .idle, authMethod: "apikey",
            product: .school, platformLevel: nil)]
        XCTAssertTrue(workspace.environmentProducts.isSchool)
        controller.open(workspace: workspace)
        await gate.release()
        await controller.startTask?.value
        let flags = await gate.schoolFlags
        XCTAssertEqual(flags, [true])
        XCTAssertEqual(controller.session?.snapshot?.kind, .school)
        // The real loader reads the School snapshot only for School; no file is read here.
        let load = PresentController.load(profile: "present-test-no-such-workspace", isSchool: true)
        XCTAssertNotNil(load.school)
        XCTAssertNil(load.school?.devicesDate)
        XCTAssertNil(
            PresentController.load(profile: "present-test-no-such-workspace", isSchool: false)
                .school)
    }

    func testClosingAnEarlierWindowLeavesANewerSession() async {
        let controller = controller(hasSummary: true)
        let workspace = liveWorkspace()
        controller.open(workspace: workspace)
        let first = controller.session
        controller.presentWindowClosed(first)
        controller.open(workspace: workspace)
        controller.presentWindowClosed(first)
        XCTAssertNotNil(controller.session)
    }

    func testMetricAndRangeChangesStayInsidePresent() async throws {
        let controller = controller(hasSummary: true)
        let workspace = liveWorkspace()
        let sharedRange = workspace.trendStore.currentRange
        let savedRange = AppSupport.defaults.string(forKey: "defaultTrendRange")
        controller.open(workspace: workspace)
        await controller.startTask?.value
        let session = try XCTUnwrap(controller.session)
        session.range = session.range == .w52 ? .w12 : .w52
        session.metric = session.snapshot?.trendMetrics.last
        XCTAssertEqual(session.snapshot?.store.currentRange, session.range)
        XCTAssertEqual(workspace.trendStore.currentRange, sharedRange)
        XCTAssertEqual(AppSupport.defaults.string(forKey: "defaultTrendRange"), savedRange)
    }

    func testAProfileChangeEndsTheSessionAndKeepsTheCover() async {
        let controller = controller(hasSummary: true)
        let workspace = liveWorkspace()
        controller.open(workspace: workspace)
        await controller.startTask?.value
        workspace.profile = "present-test-other"
        await settle { controller.session == nil }
        XCTAssertNil(controller.session)
        XCTAssertTrue(controller.windowsCovered)
    }

    func testADemoModeChangeEndsTheSession() async {
        let controller = controller(hasSummary: true)
        let workspace = WorkspaceStore(demoMode: true)
        controller.open(workspace: workspace)
        await controller.startTask?.value
        XCTAssertTrue(controller.session?.snapshot?.isDemo == true)
        workspace.demoMode = false
        await settle { controller.session == nil }
        XCTAssertNil(controller.session)
    }

    func testStepsMoveWithinTheSnapshotsSteps() async throws {
        let controller = controller(hasSummary: true)
        controller.open(workspace: liveWorkspace())
        await controller.startTask?.value
        let session = try XCTUnwrap(controller.session)
        let steps = try XCTUnwrap(session.snapshot?.steps)
        XCTAssertFalse(session.canGoBack)
        session.move(by: -1)
        XCTAssertEqual(session.step, .stand)
        for _ in steps { session.move(by: 1) }
        XCTAssertEqual(session.step, steps.last)
        XCTAssertFalse(session.canGoForward)
    }

    /// The window as the app builds it: only the controller in the environment. A step that reads
    /// any other object from the environment quits the app, and takes this test run with it.
    func testEveryStepLaysOutWithOnlyWhatThePresentWindowSupplies() async throws {
        let school = WorkspaceStore(demoMode: true)
        school.setProfile(DemoData.schoolWorkspace)
        for workspace in [WorkspaceStore(demoMode: true), school] {
            let controller = controller(hasSummary: true)
            controller.open(workspace: workspace)
            await controller.startTask?.value
            let session = try XCTUnwrap(controller.session)
            let snapshot = try XCTUnwrap(session.snapshot)
            if !workspace.isSchoolWorkspace {
                XCTAssertTrue(snapshot.steps.contains(.changes))
                // A row that moved is drawn unfolded, and drawing a row is what read the store.
                let rows = try XCTUnwrap(snapshot.changes).computerRows
                XCTAssertFalse(OverviewChanges.split(rows).moved.isEmpty,
                               "the What changed step needs a row on screen")
            }
            for step in snapshot.steps {
                session.step = step
                let host = NSHostingView(rootView: PresentView().environment(controller))
                host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
                host.layoutSubtreeIfNeeded()
                XCTAssertIdentical(controller.session, session, "\(step) is not on screen")
            }
            controller.stopPresenting()
        }
    }

    // MARK: - The saved scope is read off the main actor, with the summaries

    /// A workspace folder whose config.yaml has the switch `on`, as the saved file.
    private func workspaceWithScope(on: Bool) throws {
        try workspace(config: "devices:\n  exclude_unmanaged: \(on)\n")
    }

    /// A workspace folder whose config.yaml holds `config`; returns the folder.
    @discardableResult
    private func workspace(config: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-PresentScope-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Jamf-Reports/present-test", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try config.write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        return folder
    }

    func testOpeningReadsNoConfigOnTheMainActorAndTheLoadReadsTheSavedScope() throws {
        try workspaceWithScope(on: true)
        XCTAssertEqual(PresentSettings.capture(liveWorkspace()).scope, .whole,
                       "capture reads no file: the scope arrives with the load")
        XCTAssertEqual(
            PresentController.load(profile: "present-test", isSchool: false).scope?
                .excludesUnmanaged, true)
    }

    /// An inventory summary jamf-cli printed as `null` is a summary with no rows, the same as `[]`,
    /// not one nobody can read: the slides' OS step then says there are no rows, not that none
    /// was collected.
    func testASavedNullInventorySummaryIsNoRowsInTheLoad() throws {
        let folder = try workspace(config: "")
        let kind = folder.appendingPathComponent(
            "jamf-cli-data/inventory-summary", isDirectory: true)
        try FileManager.default.createDirectory(at: kind, withIntermediateDirectories: true)
        let file = kind.appendingPathComponent("inventory-summary_20261201T060000.json")
        try Data("null".utf8).write(to: file)
        let load = PresentController.load(profile: "present-test", isSchool: false)
        XCTAssertEqual(load.inventoryRows?.count, 0)
        try Data("[]".utf8).write(to: file)
        let again = PresentController.load(profile: "present-test", isSchool: false)
        XCTAssertEqual(again.inventoryRows?.count, 0)
    }

    func testTheLoadsScopeReplacesTheOpeningOneBeforeTheSnapshotIsMade() async throws {
        var withScope: PresentLoad = Self.load()
        withScope.scope = FleetScope(excludesUnmanaged: true)
        let controller = PresentController(
            registry: FakeRegistry(), summaryCheck: { _ in true },
            loader: { [withScope] _, _ in withScope })
        controller.open(workspace: liveWorkspace())
        XCTAssertFalse(try XCTUnwrap(controller.session).settings.scope.excludesUnmanaged)
        await controller.startTask?.value
        let session = try XCTUnwrap(controller.session)
        XCTAssertTrue(session.settings.scope.excludesUnmanaged)
        XCTAssertNotNil(session.snapshot)
        XCTAssertFalse(
            try XCTUnwrap(session.snapshot).scopeNotes.isEmpty,
            "the snapshot is made after the load's scope lands, so it carries that scope's note")

        let plain = PresentController(
            registry: FakeRegistry(), summaryCheck: { _ in true }, loader: { _, _ in Self.load() })
        plain.open(workspace: liveWorkspace())
        await plain.startTask?.value
        XCTAssertFalse(try XCTUnwrap(plain.session).settings.scope.excludesUnmanaged,
                       "a load with no scope leaves the opening one")
        XCTAssertTrue(try XCTUnwrap(plain.session?.snapshot).scopeNotes.isEmpty)
    }

    /// A config.yaml that cannot be read is a scope the load reports as unreadable, and the
    /// snapshot made after it says so instead of presenting the whole fleet as counted.
    func testAnUnreadableConfigReachesThePresentSnapshotAsItsNote() async throws {
        // A folder where the file belongs is not a regular file: the reader cannot open it.
        let file = try workspace(config: "").appendingPathComponent("config.yaml")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let load = PresentController.load(profile: "present-test", isSchool: false)
        XCTAssertEqual(load.scope?.unreadable, true)
        var withScope: PresentLoad = Self.load()
        withScope.scope = load.scope
        let controller = PresentController(
            registry: FakeRegistry(), summaryCheck: { _ in true },
            loader: { [withScope] _, _ in withScope })
        controller.open(workspace: liveWorkspace())
        await controller.startTask?.value
        let notes = try XCTUnwrap(controller.session?.snapshot).scopeNotes
        XCTAssertEqual(notes, [try XCTUnwrap(load.scope?.unreadableNote)])
    }
}
