import AppKit
import XCTest
@testable import JamfReports

/// Opening, covering and ending Present (spec §3, §4), with a fake window registry and stubbed
/// summary check and load, so no test reads a workspace on disk.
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
            return XCTFail("expected unreadable, got \(String(describing: controller.session?.state))")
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
        await fulfillment(of: [minimized], timeout: 5)
        XCTAssertEqual(coveredAtMinimize, true)
        XCTAssertNotNil(controller.session?.snapshot)
        XCTAssertEqual(controller.session?.metric, controller.session?.snapshot?.trendMetrics.first)
    }

    func testClosingTheWindowKeepsTheCoverAndStopClearsIt() async {
        let registry = FakeRegistry()
        let controller = controller(hasSummary: true, registry: registry)
        let workspace = liveWorkspace()
        controller.open(workspace: workspace)
        await controller.startTask?.value
        await controller.minimizeTask?.value
        controller.presentWindowClosed(controller.session)
        XCTAssertNil(controller.session)
        XCTAssertTrue(controller.windowsCovered, "CUJ 4b: the cover stays")

        // Reopening under the cover skips the cover step.
        controller.open(workspace: workspace)
        await controller.startTask?.value
        XCTAssertNotNil(controller.session?.snapshot)
        XCTAssertEqual(registry.miniaturizeCount, 1)

        controller.stopPresenting()
        XCTAssertNil(controller.session)
        XCTAssertFalse(controller.windowsCovered)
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
        let savedRange = UserDefaults.standard.string(forKey: "defaultTrendRange")
        controller.open(workspace: workspace)
        await controller.startTask?.value
        let session = try XCTUnwrap(controller.session)
        session.range = session.range == .w52 ? .w12 : .w52
        session.metric = session.snapshot?.trendMetrics.last
        XCTAssertEqual(session.snapshot?.store.currentRange, session.range)
        XCTAssertEqual(workspace.trendStore.currentRange, sharedRange)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "defaultTrendRange"), savedRange)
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
}
