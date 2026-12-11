import XCTest
@testable import JamfReports

@MainActor
final class FleetDeviceStoreTests: XCTestCase {
    private let pro = EnvironmentProducts.demo
    private let school = DemoData.environmentProducts(for: DemoData.schoolWorkspace)
    private var proOnly: EnvironmentProducts {
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        return products
    }
    private func rules(days: Int = 30, agent: String? = nil) -> DeviceRules {
        DeviceRules(
            staleRule: StaleRule(days: days), contactGapDays: 7, securityPolicy: .default,
            certWarningDays: 30,
            securityAgent: agent.map { .init(column: $0, connectedValue: "Yes") })
    }

    /// A workspace under a temporary root with one `computers` snapshot; returns a writer for
    /// more snapshots.
    @discardableResult
    private func makeWorkspace(
        _ profile: String, computers: String
    ) throws -> (String, String, String) throws -> Void {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-FleetStore-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let data = workspaces.appendingPathComponent("\(profile)/jamf-cli-data", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let write = { (json: String, kind: String, stamp: String) throws in
            let dir = data.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        try write(computers, "computers", "20261101T060000")
        return write
    }

    func testTheDemoFillsEveryJamfProSourceWithTheScreensCounts() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        XCTAssertEqual(store.state, .loaded)
        let bySource = Dictionary(grouping: store.devices, by: \.source)
        XCTAssertEqual(bySource[.jamfProComputer]?.count, DemoData.deviceSnapshot.devices.count)
        XCTAssertEqual(bySource[.jamfProMobile]?.count, DemoData.mobileDeviceCount)
        XCTAssertEqual(store.macRecords.count, DemoData.deviceSnapshot.devices.count)
        XCTAssertTrue(store.devices.contains { !$0.reasons.isEmpty })
        XCTAssertTrue(store.devices.filter { $0.source == .jamfProComputer }
            .allSatisfy { $0.riskLevel != nil })
    }

    func testTheSchoolDemoHasSchoolDevicesOnly() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        XCTAssertEqual(store.devices.count, DemoData.schoolSnapshot.devices.count)
        XCTAssertTrue(store.devices.allSatisfy { $0.source == .jamfSchool })
    }

    /// Same source and stamps read nothing again; a rules change derives verdicts again from
    /// the kept facts; a new agent column reads only its lookup.
    func testRulesChangesReadNoFiles() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)
        let before = store.devices
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)
        XCTAssertEqual(store.devices, before)

        await store.load(workspace: "demo", rules: rules(days: 1), demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)
        let stale = { (devices: [FleetDevice]) in devices.filter { $0.reasons.contains(.stale) } }
        XCTAssertGreaterThan(stale(store.devices).count, stale(before).count)

        await store.load(workspace: "demo", rules: rules(days: 1, agent: "EDR"),
                         demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)

        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        XCTAssertEqual(store.factReads, 2, "another source reads again")
    }

    /// The store's stale verdicts are the screens' own: the Computers count and the School
    /// devices' check, judged at the same date.
    func testStaleVerdictsMatchTheScreens() async {
        let rule = StaleRule(days: 30)
        let now = DemoData.referenceDate
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let macs = store.devices.filter { $0.source == .jamfProComputer }
        XCTAssertEqual(macs.filter { $0.reasons.contains(.stale) }.count,
                       DemoData.deviceSnapshot.staleCount(rule, now: now))

        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        XCTAssertEqual(store.devices.filter { $0.reasons.contains(.stale) }.count,
                       DemoData.schoolSnapshot.devices.filter {
                           $0.isStale(atDays: rule.days, now: now) }.count)
    }

    /// On disk: a new snapshot reads the facts again; a new agent column reads only its lookup.
    func testAColumnChangeReadsOnlyTheLookup() async throws {
        let profile = "fleetstoreprof"
        let write = try makeWorkspace(profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        try write(#"[{"computer_id":"1","ea_name":"EDR","value":"Yes"}]"#, "ea-results",
                  "20261101T060000")

        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(agent: "EDR"), demoMode: false,
                         products: proOnly)
        XCTAssertEqual(store.devices.count, 1)
        XCTAssertEqual([store.factReads, store.lookupReads], [1, 1])
        await store.load(workspace: profile, rules: rules(agent: "Other"), demoMode: false,
                         products: proOnly)
        XCTAssertEqual([store.factReads, store.lookupReads], [1, 2])
        await store.load(workspace: profile, rules: rules(days: 5, agent: "Other"),
                         demoMode: false, products: proOnly)
        XCTAssertEqual([store.factReads, store.lookupReads], [1, 2])

        try write(#"[{"id":"1","general":{"name":"Lab"}},{"id":"2","general":{"name":"B"}}]"#,
                  "computers", "20261102T060000")
        await store.load(workspace: profile, rules: rules(days: 5, agent: "Other"),
                         demoMode: false, products: proOnly)
        XCTAssertEqual(store.factReads, 2)
        XCTAssertEqual(store.devices.count, 2)
    }

    /// Absent Protect readings say why: no Jamf Protect in the workspace, or Protect with no
    /// collect yet. On disk, so the demo's own Protect data is not read.
    func testProtectAbsenceFollowsTheWorkspaceProducts() async throws {
        let profile = "fleetprotectprof"
        let write = try makeWorkspace(
            profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.devices.first?.readings[.protectConnection],
                       .notCollected(.needsProduct("Jamf Protect")))
        var withProtect = proOnly
        withProtect.products.insert(.protect)
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: withProtect)
        XCTAssertEqual(store.devices.first?.readings[.protectConnection],
                       .notCollected(.neverCollected))
        XCTAssertEqual(store.notCollected[.protectAgent], .neverCollected)

        try write("{not json", "protect-computers", "20261101T060000")
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: withProtect)
        XCTAssertEqual(store.notCollected[.protectAgent],
                       .unreadable("protect-computers could not be read"))
    }

    /// A `data_dir` the path rules refuse reads nothing, not the default folder's Macs.
    func testARefusedDataFolderIsUnreadableNotEmpty() async throws {
        let profile = "fleetrefusedprof"
        _ = try makeWorkspace(profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try "jamf_cli:\n  data_dir: \"/etc\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertTrue(store.devices.isEmpty)
        guard case .unreadable = store.notCollected[.fileVault] else {
            return XCTFail("a folder that cannot be read is not a fleet with no Macs")
        }
    }

    /// Every Mac and mobile verdict is the existing function's, device by device.
    func testEveryVerdictIsTheExistingFunctions() async {
        let rule = StaleRule(days: 30)
        let now = DemoData.referenceDate
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let records = store.macRecords
        let macs = store.devices.filter { $0.source == .jamfProComputer }
        XCTAssertEqual(macs.count, records.count)
        let health = ManagementHealth(records: records, rule: rule, warningDays: 30, now: now)
        for (record, device) in zip(records, macs) {
            XCTAssertEqual(device.reasons.contains(.contactGap),
                           record.contactGap(rule: rule, gapDays: 7, now: now) != nil, record.id)
            XCTAssertEqual(device.reasons.contains(.neverInventoried), record.neverInventoried)
            XCTAssertEqual(device.reasons.contains(.noJamfBinary), record.isBinaryMissing)
            let expected = Set(health.figures.filter { $0.value.records.contains {
                $0.id == record.id } }.map(\.key))
            XCTAssertEqual(Set(device.managementFindings), expected, record.id)
        }
        let mobile = store.devices.filter { $0.source == .jamfProMobile }
        XCTAssertFalse(mobile.isEmpty)
        for device in mobile {
            let stale = device.lastContact.map {
                MobileSummary.isStale(lastSeen: $0.date, staleDays: rule.days, now: now)
            } ?? false
            XCTAssertEqual(device.reasons.contains(.stale), stale, device.key)
        }
        XCTAssertTrue(mobile.contains { $0.reasons.contains { $0 != .stale } },
                      "the demo's mobile findings reach the reasons")
    }

    /// A later load wins whatever order the two finish in, and a clear drops a load in flight.
    func testALaterLoadOrAClearDropsAnEarlierLoad() async {
        let store = FleetDeviceStore()
        let first = Task { await store.load(
            workspace: "demo", rules: rules(days: 1), demoMode: true, products: pro) }
        await Task.yield()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let latest = store.devices
        await first.value
        XCTAssertEqual(store.devices, latest)

        store.clear()
        let dropped = Task { await store.load(
            workspace: "demo", rules: rules(), demoMode: true, products: pro) }
        await Task.yield()
        store.clear()
        await dropped.value
        XCTAssertTrue(store.devices.isEmpty)
        XCTAssertEqual(store.state, .idle)
    }

    /// Each change filter keeps its own set, so two filters in one query both have to match.
    func testEachChangeFilterResolvesToItsOwnSet() async throws {
        let store = FleetDeviceStore()
        let joined = ChangeFilter(kind: .joined, currentStamp: "20261019T080000",
                                  baselineStamp: "20261012T080000")
        var left = joined
        left.kind = .left
        let unsettled = await store.resolve(DeviceQuery(predicates: [.change(joined)]))
        XCTAssertEqual(unsettled.changeKeys[joined], [], "no rules yet settles to nothing")

        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let records = store.macRecords
        let first = try XCTUnwrap(records.first)
        let last = try XCTUnwrap(records.last)
        store.resolveChange = { filter, _, _ in
            let record = filter == joined ? first : last
            return ChangeFilterResult(
                outcome: .macs([MacKey(jamfID: record.jamfID, serial: record.serial)]))
        }
        let inputs = await store.resolve(
            DeviceQuery(predicates: [.change(joined), .change(left)]))
        XCTAssertEqual(inputs.changeKeys[joined], [FleetDeviceConverters.key(mac: first)])
        XCTAssertEqual(inputs.changeKeys[left], [FleetDeviceConverters.key(mac: last)])
        XCTAssertNil(inputs.noPrestageKeys, "a set no predicate asks for stays absent")
    }

    func testClearDropsEverything() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        store.clear()
        XCTAssertTrue(store.devices.isEmpty)
        XCTAssertTrue(store.macRecords.isEmpty)
        XCTAssertEqual(store.state, .idle)
    }

    func testTheNoPrestageSetComesFromTheDemoSafetyNet() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let stamps = EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)
        let inputs = await store.resolve(DeviceQuery(predicates: [.noPrestage(stamps)]))
        let expected = Set(store.macRecords.filter { record in
            HardwareEncryption.serialKey(record.serial)
                .map(DemoData.safetyNet.noPrestageKeys.contains) ?? false
        }.map(FleetDeviceConverters.key(mac:)))
        XCTAssertEqual(inputs.noPrestageKeys, expected)
        XCTAssertTrue(inputs.changeKeys.isEmpty, "a set no predicate asks for stays absent")
    }

    func testSkipReasonsMapToWhyAFactIsMissing() {
        XCTAssertEqual(FleetDeviceStore.reason(for: .platformOnly(authMethod: "oauth2")),
                       .needsPlatformAPI)
        XCTAssertEqual(FleetDeviceStore.reason(for: .notConfigured), .neverCollected)
        XCTAssertEqual(FleetDeviceStore.reason(for: .collectSkip), .turnedOff)
        XCTAssertEqual(FleetDeviceStore.reason(for: .notOptedIn), .turnedOff)
    }
}
