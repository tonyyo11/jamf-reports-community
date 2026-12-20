import XCTest
@testable import JamfReports

/// Present compares the saved fleet scope with what each day recorded only once it has read the
/// saved scope; a load that carries none says nothing about the switch.
@MainActor
final class PresentScopeReadTests: XCTestCase {
    nonisolated private static func load(scope: FleetScope?) -> PresentLoad {
        let left = RecordedFleetScope(macsKey: "unmanaged-out", macsLeftOut: 4)
        let summaries = ["2026-12-01", "2026-12-02"].map {
            DailySummary(
                date: $0, totalDevices: 10, fileVaultPct: 90, compliancePct: 80, staleCount: 1,
                osCurrentPct: 70, crowdstrikePct: nil, patchPct: 60, source: "jamf-cli",
                fleetScope: left)
        }
        return PresentLoad(
            trendSnapshot: TrendStore.TrendSnapshot(
                summaries: summaries, latestSnapshotDate: nil, hasEverFetchedLive: true,
                bandSeries: [:], baselineNames: []),
            inventoryRows: nil, inventoryDate: nil, sofaRows: [], school: nil, scope: scope)
    }

    private func started(_ scope: FleetScope?) async throws -> PresentSession {
        let load = Self.load(scope: scope)
        let controller = PresentController(
            registry: PresentControllerTests.FakeRegistry(), summaryCheck: { _ in true },
            loader: { _, _ in load })
        let workspace = WorkspaceStore(demoMode: false)
        workspace.profile = "present-test"
        controller.open(workspace: workspace)
        await controller.startTask?.value
        return try XCTUnwrap(controller.session)
    }

    func testASavedScopeIsComparedWithTheDaysRun() async throws {
        let session = try await started(.whole)
        XCTAssertTrue(session.settings.scopeIsSaved)
        XCTAssertEqual(session.snapshot?.scopeNotes.map(\.switchedSinceRun), [false])
    }

    func testALoadWithNoScopeIsNotComparedAndSaysNothingAboutTheSwitch() async throws {
        let session = try await started(nil)
        XCTAssertFalse(session.settings.scopeIsSaved)
        XCTAssertEqual(session.snapshot?.scopeNotes.map(\.switchedSinceRun), [nil])
    }
}
