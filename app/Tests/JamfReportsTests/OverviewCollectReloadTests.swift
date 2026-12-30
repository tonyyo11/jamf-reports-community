import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// What is read once must be read again when a collect ends: the Overview's fleet total and its
/// heavy-tier prompt, not only its issue rows, and the sidebar's "Synced" line.
@MainActor
final class OverviewCollectReloadTests: XCTestCase {

    private let profile = "reload"

    private var workspaces: URL!

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-reload-\(UUID().uuidString)", isDirectory: true)
        workspaces = root
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        pinSkipExpensiveCollectionsOff(self)
        try makeWorkspace(profile)
    }

    @discardableResult
    private func makeWorkspace(_ name: String) throws -> URL {
        let workspace = workspaces.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try "".write(to: workspace.appendingPathComponent("config.yaml"),
                     atomically: true, encoding: .utf8)
        return workspace
    }

    private func writeSummary(daysAgo: Double, total: Int) throws {
        let dir = workspaces.appendingPathComponent("\(profile)/snapshots/summaries")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let date = SummaryJSONParser.dateFormatter.string(
            from: Date().addingTimeInterval(-daysAgo * 86_400))
        try """
            {"date":"\(date)","totalDevices":\(total),"staleCount":0,"source":"jamf-cli"}
            """.write(to: dir.appendingPathComponent("summary_\(date).json"),
                      atomically: true, encoding: .utf8)
    }

    private func writeComputers(_ name: String, daysAgo: Double) throws {
        let dir = workspaces.appendingPathComponent("\(name)/jamf-cli-data/computers")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-daysAgo * 86_400))
        try Data("[]".utf8).write(to: dir.appendingPathComponent("computers_\(stamp).json"))
    }

    private func makeStore() -> WorkspaceStore {
        let store = WorkspaceStore(demoMode: false, tickerRegistrar: StubTickerRegistrar())
        store.profile = profile
        _ = useTemporaryTickLock()
        return store
    }

    private func host(_ store: WorkspaceStore) -> NSWindow {
        let controller = NSHostingController(rootView: AnyView(OverviewView().environment(store)))
        controller.sizingOptions = []
        controller.view.frame = NSRect(
            x: 0, y: 0, width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        let window = NSWindow(contentRect: controller.view.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.view.layoutSubtreeIfNeeded()
        return window
    }

    private func wait(for what: String, _ met: () -> Bool) async throws {
        for _ in 0..<200 where !met() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(met(), what)
    }

    /// The cards divide by the trend store's fleet total and count agents from the live read,
    /// so a collect has to reload both.
    func testACollectEndingReloadsTheFleetTotalTheCardsDivideBy() async throws {
        try writeSummary(daysAgo: 1, total: 500)
        let store = makeStore()
        let window = host(store)
        defer { window.contentViewController = nil }
        try await wait(for: "the first read") {
            store.trendStore.filteredSummaries.last?.totalDevices == 500
        }

        try writeSummary(daysAgo: 0, total: 520)
        store.beginCollect(for: profile)
        store.endCollect(for: profile)

        try await wait(for: "the total the collect wrote") {
            store.trendStore.filteredSummaries.last?.totalDevices == 520
        }
    }

    /// The prompt was judged once, at launch and before the catch-up, so what a collect landed
    /// did not take it down.
    func testACollectEndingJudgesTheHeavyTierPromptAgain() async throws {
        try writeComputers(profile, daysAgo: 8)
        let store = makeStore()
        await store.checkHeavyTierStaleness()
        XCTAssertTrue(store.staleHeavyTiers.contains(.inventory), "precondition: the prompt is up")
        let window = host(store)
        defer { window.contentViewController = nil }
        try await Task.sleep(for: .seconds(1)) // the screen's own first reads

        try writeComputers(profile, daysAgo: 0)
        store.beginCollect(for: profile)
        store.endCollect(for: profile)

        try await wait(for: "inventory is fresh") {
            !store.staleHeavyTiers.contains(.inventory)
        }
    }

    func testSwitchingWorkspacesJudgesTheHeavyTierPromptAgain() async throws {
        try writeComputers(profile, daysAgo: 8)
        try makeWorkspace("other")
        try writeComputers("other", daysAgo: 0)
        let store = makeStore()
        await store.checkHeavyTierStaleness()
        XCTAssertTrue(store.staleHeavyTiers.contains(.inventory), "precondition: the prompt is up")
        let window = host(store)
        defer { window.contentViewController = nil }
        try await Task.sleep(for: .seconds(1))

        store.profile = "other"

        try await wait(for: "the other workspace's inventory is fresh") {
            !store.staleHeavyTiers.contains(.inventory)
        }
    }

    /// A run in another process flips no in-flight flag here, so the sidebar kept the sync
    /// time it had read before it.
    func testABackgroundRunEndingRestartsTheSidebarsRead() {
        let store = makeStore()
        let before = store.sidebarLoadKey

        store.noteBackgroundRunEnded(for: store.profile)

        XCTAssertNotEqual(store.sidebarLoadKey, before)
    }

    /// The sidebar lists every workspace's device count, so another one's run restarts its
    /// read; the screens that show only the open workspace stay put.
    func testAnotherWorkspacesCollectReloadsTheSidebarAndNotTheOpenScreens() {
        let store = makeStore()
        let screens = store.overviewReloadCount
        let sidebar = store.sidebarLoadKey

        store.beginCollect(for: "other")
        store.endCollect(for: "other")

        XCTAssertEqual(store.overviewReloadCount, screens)
        XCTAssertNotEqual(store.sidebarLoadKey, sidebar)
    }

    /// A probe that began before a collect can finish after the one that followed it.
    func testAnEarlierProbeThatFinishesLateDoesNotReplaceANewerAnswer() async throws {
        let store = makeStore()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let (started, begun) = AsyncStream<Void>.makeStream()
        let older = Task {
            await store.checkHeavyTierStaleness { _, _, _ in
                begun.yield()
                for await _ in gate { break }
                return ([.inventory], [])
            }
        }
        for await _ in started { break }

        await store.checkHeavyTierStaleness { _, _, _ in ([], []) }
        open.yield()
        await older.value

        XCTAssertEqual(store.staleHeavyTiers, [], "the older answer landed last")
    }

    /// The prompt's button collects the tiers it names for whichever workspace is open.
    func testSwitchingWorkspacesDropsTheOtherOnesPromptAtOnce() async throws {
        let store = makeStore()
        await store.checkHeavyTierStaleness { _, _, _ in ([.inventory], [.inventory]) }

        store.setProfile(profile)
        XCTAssertEqual(store.staleHeavyTiers, [.inventory], "the same workspace again keeps it")
        store.setProfile("other")

        XCTAssertEqual(store.staleHeavyTiers, [])
        XCTAssertEqual(store.heavyTiersWithNoData, [])
    }

    /// A failed source writes only the state folder, which is not data.
    func testACollectThatLandsNothingDoesNotMoveTheSyncTime() throws {
        try writeComputers(profile, daysAgo: 3)
        let computers = workspaces.appendingPathComponent("\(profile)/jamf-cli-data/computers")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3 * 86_400)],
            ofItemAtPath: computers.path)
        StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            .record(.failed(exitCode: 1), report: "computers", at: Date())

        let newest = try XCTUnwrap(WorkspaceStore.newestSyncDate(profile: profile))

        XCTAssertLessThan(newest, Date().addingTimeInterval(-86_400))
    }
}
