import Foundation
import XCTest
@testable import JamfReports

/// The Devices store and its counts over the fleet-scope fixture (30 Macs: 4 unmanaged, 2 with no
/// managed state, 2 with no Jamf binary; 10 mobile devices, 2 unmanaged): a count and the list
/// it opens are one function, and the summary's kept totals are the list's.
@MainActor
final class FleetScopeDevicesTests: XCTestCase {

    private let profile = "fleetscopedevices"
    private nonisolated(unsafe) var dataDir: URL!
    private nonisolated static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-ScopeDevices-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        dataDir = workspaces.appendingPathComponent("\(profile)/jamf-cli-data", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600))
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json"),
                to: target.appendingPathComponent("\(kind)_\(stamp).json"))
        }
    }

    private func rules(exclude: Bool) -> DeviceRules {
        DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
            certWarningDays: 30, diskLevels: .defaults, excludeUnmanaged: exclude)
    }

    private func loaded(exclude: Bool, into store: FleetDeviceStore = FleetDeviceStore())
        async -> FleetDeviceStore {
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        await store.load(
            workspace: profile, rules: rules(exclude: exclude), demoMode: false, products: products)
        return store
    }

    private func count(
        _ store: FleetDeviceStore, platforms: Set<DevicePlatform>,
        predicates: [DevicePredicate] = []
    ) -> Int {
        let query = store.fleetScope.queryScope(
            DeviceQuery(platforms: platforms, predicates: predicates))
        return query.count(in: store.devices, resolved: .none)
    }

    private func summary(exclude: Bool) throws -> DailySummary {
        let config = try ConfigLoader.loadFromString(
            exclude ? "devices:\n  exclude_unmanaged: true\n" : "")
        let summaries = dataDir.deletingLastPathComponent().appendingPathComponent("summaries")
        try? FileManager.default.removeItem(at: summaries)
        let engine = ReportEngine(config: config, dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(
                summariesDir: summaries,
                liveKinds: ["computers", "security", "mobile-devices-list"], day: Self.day),
            .wrote)
        let file = summaries.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: Self.day)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    // MARK: - Agreement

    func testTheListCountsAreTheSummarysKeptTotalsWithTheSwitchOn() async throws {
        let store = await loaded(exclude: true)
        XCTAssertEqual(store.devices.count, 40, "the store keeps every device")
        let kept = try summary(exclude: true)
        XCTAssertEqual(kept.totalDevices, 26)
        XCTAssertEqual(count(store, platforms: [.macOS]), kept.totalDevices)
        XCTAssertEqual(kept.mobileDeviceCount, 8)
        XCTAssertEqual(count(store, platforms: DevicePlatform.mobile), kept.mobileDeviceCount)
    }

    func testTheDevicesChipSaysHowManyItLeavesOut() async {
        let store = await loaded(exclude: true)
        let macs = DeviceQuery(platforms: [.macOS])
        let computed = DeviceListComputed(
            devices: store.devices, query: store.fleetScope.queryScope(macs), inputs: .none,
            noBinary: 0, revision: 0)
        XCTAssertEqual(computed.result.total, 26)
        XCTAssertEqual(computed.leftOut, 4)
        func words(_ leftOut: Int?) -> String {
            DeviceListText.filters(
                computed.query, rule: StaleRule(days: 30), sources: [], asOf: nil,
                leftOut: leftOut)
        }
        XCTAssertEqual(words(computed.leftOut), "macOS · 4 unmanaged devices left out")
        XCTAssertEqual(words(1), "macOS · 1 unmanaged device left out")
        XCTAssertEqual(words(nil), "macOS · Unmanaged devices left out")
        let unscoped = DeviceListComputed(
            devices: store.devices, query: macs, inputs: .none, noBinary: 0, revision: 0)
        XCTAssertNil(unscoped.leftOut, "no chip, no count")
    }

    func testTheListCountsAreTheSummarysTotalsWithTheSwitchOff() async throws {
        let store = await loaded(exclude: false)
        let whole = try summary(exclude: false)
        XCTAssertEqual(count(store, platforms: [.macOS]), 30)
        XCTAssertEqual(count(store, platforms: [.macOS]), whole.totalDevices)
        XCTAssertEqual(count(store, platforms: DevicePlatform.mobile), 10)
        XCTAssertEqual(count(store, platforms: DevicePlatform.mobile), whole.mobileDeviceCount)
    }

    /// The count-side readers (`UnmanagedKeys`, the mobile partition) and the list's reading
    /// read the flag through the same functions, so no device is on one side and not the other.
    func testEveryKeptDeviceHasANotOffReadingAndEveryLeftOutDeviceReadsOff() async {
        let store = await loaded(exclude: true)
        let scope = store.fleetScope
        let leftOut = store.devices.filter { !scope.keeps($0) }
        XCTAssertEqual(leftOut.count, 6, "four Macs and two mobile devices")
        XCTAssertTrue(leftOut.allSatisfy { $0.readings[.managed] == FleetDevice.onOff(false) })
    }

    // MARK: - What the scope leaves alone

    func testTheUnmanagedAndNoBinaryListsAreTheSameOnAndOff() async {
        let off = await loaded(exclude: false)
        let on = await loaded(exclude: true)
        for predicates in [[DevicePredicate.reading(.managed, .off)],
                           [.reason(.noJamfBinary)], [.reason(.unmanaged)]] {
            XCTAssertEqual(
                count(on, platforms: [], predicates: predicates),
                count(off, platforms: [], predicates: predicates), "\(predicates)")
        }
        XCTAssertEqual(count(on, platforms: [.macOS], predicates: [.reading(.managed, .off)]), 4)
        XCTAssertEqual(count(on, platforms: [.macOS], predicates: [.reason(.noJamfBinary)]), 2)
    }

    func testTheNoBinaryDifferenceCountsFollowTheKeptMacsLikeTheSummarysStaleCount() async {
        let off = await loaded(exclude: false)
        let on = await loaded(exclude: true)
        XCTAssertEqual(off.staleWithoutBinaryCount(), 2, "Macs 3 and 10, never contacted")
        XCTAssertEqual(on.staleWithoutBinaryCount(), 1, "Mac 3 is unmanaged and left out")
        XCTAssertEqual(on.macRecords.filter(\.isBinaryMissing).count, 2,
                       "the binary-missing finding keeps both")
    }

    func testAFlipOnlyReDerivesAndKeepsEveryDevice() async {
        let store = await loaded(exclude: false)
        let reads = store.factReads
        let revision = store.revision
        _ = await loaded(exclude: true, into: store)
        XCTAssertEqual(store.factReads, reads, "the scope is a rule, not a source")
        XCTAssertGreaterThan(store.revision, revision)
        XCTAssertEqual(store.devices.count, 40)
        XCTAssertTrue(store.fleetScope.excludesUnmanaged)
    }

    func testTheDefaultRulesAreTheWholeFleet() {
        XCTAssertFalse(rules(exclude: false).excludeUnmanaged)
        XCTAssertEqual(FleetDeviceStore().fleetScope, .whole)
        XCTAssertNil(FleetDeviceStore().loadedScope, "no load, no saved scope to compare")
    }

    func testRulesFromAnUnreadableConfigSayTheMacsCouldNotBeCounted() {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        let made = WorkspaceStore(demoMode: true).deviceRules(overLevel: [], scope: unreadable)
        XCTAssertFalse(made.excludeUnmanaged)
        XCTAssertTrue(made.scope.unreadable)
        XCTAssertEqual(
            FleetScopeNote.forSummary(nil, saved: made.scope).map(\.sentences),
            [["Unmanaged Macs could not be counted this run."]])
    }

    /// Fleet's live cards count the store's devices under the live scope, so they say what that
    /// scope left out, whatever the saved summary's note says about its own run.
    func testTheFleetCardsSayWhatTheLiveScopeLeftOut() async {
        let store = await loaded(exclude: false)
        let on = FleetScope(excludesUnmanaged: true)
        let counts = FleetCounts(devices: store.devices, isSchool: false, scope: on)
        XCTAssertEqual(counts.scopeNote?.macsLeftOut, 4)
        XCTAssertEqual(counts.scopeNote?.mobileLeftOut, 2)
        XCTAssertNil(FleetCounts(devices: store.devices, isSchool: false, scope: .whole).scopeNote)
        XCTAssertNil(
            FleetCounts(devices: store.devices, isSchool: true, scope: on).scopeNote,
            "the School tiles stay whole fleet and carry their own caption")
        let macsOnly = FleetCounts(
            devices: store.devices.filter { $0.platform == .macOS }, isSchool: false, scope: on)
        XCTAssertEqual(macsOnly.scopeNote?.macsLeftOut, 4)
        XCTAssertNil(macsOnly.scopeNote?.mobileLeftOut, "no mobile device, nothing to say about them")
    }

    /// A link that arrived carrying the kept-device predicate (a scoped count opened it) must
    /// not keep excluding once the admin asks for unmanaged devices too.
    func testIncludingUnmanagedStripsAKeptPredicateALinkBrought() {
        let on = FleetScope(excludesUnmanaged: true)
        let arrived = on.queryScope(DeviceQuery(platforms: [.macOS]))
        XCTAssertTrue(arrived.predicates.contains(FleetScope.keptPredicate))
        let included = DeviceListView.effectiveQuery(arrived, includesUnmanaged: true, scope: on)
        XCTAssertFalse(included.predicates.contains(FleetScope.keptPredicate))
        XCTAssertEqual(included.platforms, [.macOS])
        // Leaving them out again adds the predicate once, whether or not the link carried it.
        XCTAssertEqual(
            DeviceListView.effectiveQuery(arrived, includesUnmanaged: false, scope: on), arrived)
        XCTAssertEqual(
            DeviceListView.effectiveQuery(
                DeviceQuery(platforms: [.macOS]), includesUnmanaged: false, scope: on),
            arrived)
        // With the switch off nothing is added or removed.
        XCTAssertEqual(
            DeviceListView.effectiveQuery(
                DeviceQuery(platforms: [.macOS]), includesUnmanaged: false, scope: .whole),
            DeviceQuery(platforms: [.macOS]))
    }
}
