import XCTest
@testable import JamfReports

/// `WorkspaceStore.resolveChangeFilter` on a seeded workspace: the session cache, one shared
/// comparison per snapshot pair, a cancelled caller, and a profile switch mid-comparison.
@MainActor
final class ChangeFilterStoreTests: XCTestCase {

    private let profile = "changefilterprof"
    private let anchor = GoldenFleetClock.anchorNoon()
    private let rule = StaleRule(days: 30)
    private let policy = SecurityControlPolicy()

    private func stamp(_ day: Int) -> String {
        GoldenFleetClock.stamp(
            GoldenFleetClock.timestamp(dayOffset: day, hour: 6, minute: 0, relativeTo: anchor))
    }

    /// Holds every comparison until opened, so a test acts while one is in flight, and
    /// counts the comparisons that ran.
    private final class Gate: @unchecked Sendable {
        private let condition = NSCondition()
        private var isOpen = false
        private var started = 0
        var comparisons: Int {
            condition.lock()
            defer { condition.unlock() }
            return started
        }
        func wait() {
            condition.lock()
            started += 1
            // Bounded: a test that failed before opening the gate must not leave this thread here.
            let end = Date().addingTimeInterval(30)
            while !isOpen, condition.wait(until: end) {}
            condition.unlock()
        }
        func open() {
            condition.lock()
            isOpen = true
            condition.broadcast()
            condition.unlock()
        }
    }

    /// A workspace with two `computers` snapshots a day apart, and a store showing it. With a
    /// gate, each comparison waits for it before it reads.
    private func store(holding gate: Gate? = nil) throws -> WorkspaceStore {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ChangeFilter-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let folder = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (day, ids) in [(-1, ["1", "2"]), (0, ["1", "3", "4"])] {
            let rows = ids.map { ["id": $0] }
            try JSONSerialization.data(withJSONObject: rows).write(
                to: folder.appendingPathComponent("computers_\(stamp(day)).json"))
        }
        let store = WorkspaceStore(
            demoMode: false, jamfCLIProfileNames: { [] }, discoverProfiles: { [] },
            jamfCLIInstallation: { nil })
        store.profile = profile
        if let gate {
            addTeardownBlock { gate.open() }
            store.resolveChangeFilters = { filter, dataDir, rule, policy in
                gate.wait()
                return ChangeFilterResolver.resolveAll(
                    filter, dataDir: dataDir, rule: rule, policy: policy)
            }
        }
        return store
    }

    private func filter(_ kind: ChangeKind = .joined) -> ChangeFilter {
        ChangeFilter(kind: kind, currentStamp: stamp(0), baselineStamp: stamp(-1))
    }

    private func resolve(_ store: WorkspaceStore, _ kind: ChangeKind = .joined)
        -> Task<ChangeFilterResult, Never> {
        let (filter, rule, policy) = (filter(kind), rule, policy)
        return Task { await store.resolveChangeFilter(filter, rule: rule, policy: policy) }
    }

    /// Waits until a comparison is in flight. Only for a store holding a gate: an open
    /// comparison of two small files can finish before the caller looks.
    private func untilInFlight(_ store: WorkspaceStore) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while store.changeFilterInFlight.isEmpty {
            guard ContinuousClock.now < deadline else { return XCTFail("no comparison started") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testASecondVisitIsServedFromTheCache() async throws {
        let store = try store()
        let first = await resolve(store).value
        XCTAssertEqual(first.outcome, .macs([MacKey(jamfID: "3"), MacKey(jamfID: "4")]))
        XCTAssertEqual(store.changeFilterCache.count, 1)
        try FileManager.default.removeItem(
            at: try WorkspacePaths.dataDir(for: profile).appendingPathComponent("computers"))
        let again = await resolve(store).value
        XCTAssertEqual(again, first, "no disk read the second time")
        let left = await resolve(store, .left).value
        XCTAssertEqual(left.outcome, .left([ComputerDates(jamfID: "2")]),
                       "one comparison fills every kind")
    }

    func testTwoCallersShareOneComparison() async throws {
        let gate = Gate()
        let store = try store(holding: gate)
        let joined = resolve(store)
        try await untilInFlight(store)
        let left = resolve(store, .left)
        await Task.yield()
        gate.open()
        let a = await joined.value
        let b = await left.value
        XCTAssertEqual(a.outcome, .macs([MacKey(jamfID: "3"), MacKey(jamfID: "4")]))
        XCTAssertEqual(b.outcome, .left([ComputerDates(jamfID: "2")]))
        XCTAssertTrue(store.changeFilterInFlight.isEmpty)
        XCTAssertEqual(store.changeFilterCache.count, 1)
        XCTAssertEqual(gate.comparisons, 1, "never two comparisons for one pair")
    }

    /// The first caller's cancel stops the shared comparison; the other runs it again and never
    /// gets `.cancelled`. The comparison is held until after the cancel; whether the resolver
    /// then notices it decides what the first caller gets, so either answer is accepted.
    func testACancelledCallerDoesNotCancelTheOther() async throws {
        let gate = Gate()
        let store = try store(holding: gate)
        let first = resolve(store)
        try await untilInFlight(store)
        let second = resolve(store, .osChanged)
        await Task.yield()
        first.cancel()
        gate.open()
        let firstResult = await first.value
        XCTAssertTrue(
            [ChangeFilterResult.Outcome.cancelled,
             .macs([MacKey(jamfID: "3"), MacKey(jamfID: "4")])].contains(firstResult.outcome),
            "\(firstResult.outcome)")
        let result = await second.value
        XCTAssertNotEqual(result.outcome, .cancelled)
        XCTAssertEqual(result.outcome, .macs([]))
    }

    func testAProfileSwitchMidComparisonCachesNothing() async throws {
        let gate = Gate()
        let store = try store(holding: gate)
        let pending = resolve(store)
        try await untilInFlight(store)
        store.profile = "otherprofile"
        gate.open()
        let result = await pending.value
        XCTAssertNotEqual(result.outcome, .cancelled)
        XCTAssertTrue(store.changeFilterCache.isEmpty, "written for a profile no longer shown")
    }

    func testSetProfileEmptiesTheCache() async throws {
        let store = try store()
        _ = await resolve(store).value
        XCTAssertFalse(store.changeFilterCache.isEmpty)
        store.setProfile("otherprofile")
        XCTAssertTrue(store.changeFilterCache.isEmpty)
    }

    func testAnUndecodableReadIsTriedAgain() async throws {
        let store = try store()
        let baseline = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("computers/computers_\(stamp(-1)).json")
        let good = try Data(contentsOf: baseline)
        try Data("{bad".utf8).write(to: baseline)
        let broken = await resolve(store).value
        XCTAssertEqual(broken.outcome, .unreadable(.undecodable))
        XCTAssertTrue(store.changeFilterCache.isEmpty)
        try good.write(to: baseline)
        let fixed = await resolve(store).value
        XCTAssertEqual(fixed.outcome, .macs([MacKey(jamfID: "3"), MacKey(jamfID: "4")]))
    }

    /// On shared storage a missing snapshot can still arrive from a peer, so "gone" is shown
    /// but not cached.
    func testAMissingFileOnSharedStorageIsNotCached() async throws {
        let store = try store()
        let dataDir = try WorkspacePaths.dataDir(for: profile)
        try FileManager.default.createDirectory(
            at: dataDir.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        XCTAssertTrue(CloudStorage.isSharedStorage(dataDir), "a Syncthing marker")
        try FileManager.default.removeItem(
            at: dataDir.appendingPathComponent("computers/computers_\(stamp(-1)).json"))
        let gone = await resolve(store).value
        XCTAssertEqual(gone.outcome, .fileGone)
        XCTAssertTrue(store.changeFilterCache.isEmpty)
    }

    /// A data folder the path rules refuse reads as unreadable, never as another folder.
    func testARefusedDataFolderIsUnreadableAndNotCached() async throws {
        let store = try store()
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try "jamf_cli:\n  data_dir: \"/etc\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try WorkspacePaths.dataDir(for: profile), "a system folder is refused")
        let result = await resolve(store).value
        XCTAssertEqual(result.outcome, .refused)
        XCTAssertTrue(store.changeFilterCache.isEmpty)
    }
}
