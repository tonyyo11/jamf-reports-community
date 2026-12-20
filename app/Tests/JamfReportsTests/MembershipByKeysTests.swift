import Foundation
import XCTest
@testable import JamfReports

/// Every per-row Mac screen leaves out the Macs the summary's keys leave out
/// (`docs/superpowers/specs/2026-12-19-devices-list-membership-by-keys-design.md`): Outreach, the
/// Overview table, the Fleet no-binary counts and the Devices list with its export, and the
/// coverage row's left-out count. Each scenario enters through the screens' own functions and
/// compares them with `UnmanagedKeys.keeps(_ record:)`, the one rule.
@MainActor
final class MembershipByKeysTests: XCTestCase {
    private let profile = "membershipbykeys"
    private let on = FleetScope(excludesUnmanaged: true)
    private nonisolated(unsafe) var dataDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-ByKeys-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try "jamf_cli:\n  data_dir: \"jamf-cli-data\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Fixtures

    private func install(_ kind: String, _ rows: [[String: Any]]?) throws {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        guard let rows else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: folder.appendingPathComponent("\(kind)_20261217T060000.json"))
    }

    private nonisolated static let yesterday: String = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: Date().addingTimeInterval(-86_400))
    }()

    /// A `computers` row; `managed` nil leaves the flag out, `id` nil the Jamf ID, `serial` nil
    /// the serial. `inventoried` false makes it a Mac with no Jamf binary.
    private func mac(
        _ name: String, id: String? = nil, serial: String? = nil, managed: Bool? = nil,
        inventoried: Bool = true
    ) -> [String: Any] {
        var general: [String: Any] = ["name": name]
        if let managed { general["remoteManagement"] = ["managed": managed] }
        let date: Any = inventoried ? Self.yesterday : NSNull()
        let version: Any = inventoried ? "15.2" : NSNull()
        general["reportDate"] = date
        general["lastCheckIn"] = date
        var row: [String: Any] = ["general": general, "udid": "UDID-\(name)"]
        row["operatingSystem"] = ["version": version]
        if let id { row["id"] = id }
        if let serial { row["hardware"] = ["serialNumber": serial] }
        return row
    }

    private func comp(_ name: String, serial: String, managed: Bool) -> [String: Any] {
        ["name": name, "serial": serial, "managed": managed]
    }

    private func loadedStore(exclude: Bool) async -> FleetDeviceStore {
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile,
            rules: DeviceRules(
                staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                certWarningDays: 30, diskLevels: .defaults, excludeUnmanaged: exclude),
            demoMode: false, products: products)
        return store
    }

    // MARK: - Scenarios

    /// How many of the scenario's records are kept before and after, by the record's own flag
    /// and by the keys.
    private enum Count { case all, none, exactly(Int) }

    private struct Scenario {
        let title: String
        let computers: [[String: Any]]?
        let compliance: [[String: Any]]?
        let byFlag: Count
        let byKeys: Count
    }

    // swiftlint:disable:next function_body_length
    private func scenarios(inventoried: Bool) -> [Scenario] {
        func m(_ name: String, _ id: String?, _ serial: String?, _ flag: Bool? = nil)
            -> [String: Any] {
            mac(name, id: id, serial: serial, managed: flag, inventoried: inventoried)
        }
        return [
            Scenario(
                title: "S1 one Jamf record and one compliance row each: nothing moves",
                computers: [m("a1", "1", "SA1"), m("a2", "2", "SA2")],
                compliance: [comp("a1", serial: "SA1", managed: false),
                             comp("a2", serial: "SA2", managed: true)],
                byFlag: .exactly(1), byKeys: .exactly(1)),
            Scenario(
                title: "S2 one record, two compliance rows on its serial, the first unmanaged",
                computers: [m("b1", "11", "SB1")],
                compliance: [comp("b1", serial: "SB1", managed: false),
                             comp("b1-dup", serial: "SB1", managed: false)],
                byFlag: .none, byKeys: .all),
            Scenario(
                title: "S3 two records on one serial, one unmanaged compliance row naming one",
                computers: [m("c1", "21", "SC"), m("c2", "22", "SC")],
                compliance: [comp("c1", serial: "SC", managed: false)],
                byFlag: .exactly(1), byKeys: .none),
            Scenario(
                title: "S3b the row names neither record",
                computers: [m("c1", "21", "SC"), m("c2", "22", "SC")],
                compliance: [comp("other", serial: "SC", managed: false)],
                byFlag: .all, byKeys: .none),
            Scenario(
                title: "S4 re-enrolled: two records, one serial, one name, a compliance row each",
                computers: [m("d", "31", "SD"), m("d", "32", "SD")],
                compliance: [comp("d", serial: "SD", managed: false),
                             comp("d", serial: "SD", managed: false)],
                byFlag: .all, byKeys: .all),
            Scenario(
                title: "S4b the same with two names",
                computers: [m("d1", "31", "SD"), m("d2", "32", "SD")],
                compliance: [comp("d1", serial: "SD", managed: false),
                             comp("d2", serial: "SD", managed: false)],
                byFlag: .none, byKeys: .all),
            Scenario(
                title: "S5 a Mac only the compliance list names, two rows on its serial",
                computers: [m("z0", "99", "SZ0")],
                compliance: [comp("e1", serial: "SE", managed: false),
                             comp("e2", serial: "SE", managed: false)],
                byFlag: .exactly(1), byKeys: .all),
            Scenario(
                title: "S7 rows with no Jamf ID and no serial, or a serial two share",
                computers: [m("g1", nil, nil, false), m("g2", nil, "SG", false),
                            m("g3", nil, "SG", false)],
                compliance: nil, byFlag: .none, byKeys: .all),
            Scenario(
                title: "S8 the same Mac twice in the list, same ID",
                computers: [m("k1", "71", "SK1", false), m("k1", "71", "SK1", false)],
                compliance: nil, byFlag: .none, byKeys: .all),
        ]
    }

    private func expected(_ count: Count, of total: Int) -> Int {
        switch count {
        case .all: total
        case .none: 0
        case .exactly(let n): n
        }
    }

    private func place(_ scenario: Scenario) throws -> DeviceInventorySnapshot {
        try install("computers", scenario.computers)
        try install("device-compliance", scenario.compliance)
        return DeviceInventoryService.load(profile: profile, demoMode: false)
    }

    // MARK: - The keys and the record rule

    /// The scenario table: the record's own flag and the keys keep the counts the spec records.
    func testTheKeysKeepWhatTheSpecTableSays() throws {
        for scenario in scenarios(inventoried: true) {
            let snapshot = try place(scenario)
            let keys = try XCTUnwrap(snapshot.keys, scenario.title)
            let total = snapshot.devices.count
            let byFlag = on.partition(snapshot.devices, managed: {
                BinaryMissing.managed($0.managedState)
            }).kept.count
            let byKeys = snapshot.devices.filter { keys.keeps($0).isKept }.count
            XCTAssertEqual(byFlag, expected(scenario.byFlag, of: total), "flag: \(scenario.title)")
            XCTAssertEqual(byKeys, expected(scenario.byKeys, of: total), "keys: \(scenario.title)")
            XCTAssertEqual(
                on.partition(snapshot.devices, keys: keys).kept.count, byKeys,
                "the helper is the keys: \(scenario.title)")
        }
    }

    // MARK: - Every screen enters through the keys

    func testEveryPerRowScreenCountsTheMacsTheKeysKeep() async throws {
        for scenario in scenarios(inventoried: true) {
            let snapshot = try place(scenario)
            let keys = try XCTUnwrap(snapshot.keys, scenario.title)
            let kept = snapshot.devices.filter { keys.keeps($0).isKept }.count
            let total = snapshot.devices.count
            let title = scenario.title

            let tiers = StaleDeviceService.snapshot(
                profile: profile, demoMode: false, staleDays: 30, scope: on)
            XCTAssertEqual(tiers.totalDevices, kept, "Outreach tiers: \(title)")
            XCTAssertEqual(tiers.macsLeftOut, total - kept, "Outreach left out: \(title)")

            let overview = try await OverviewLiveDataLoader.load(
                profile: profile, sections: [.recentActivity], scope: on)
            XCTAssertEqual(overview.recentDevices.count, kept, "Overview table: \(title)")

            let store = await loadedStore(exclude: true)
            let query = on.queryScope(DeviceQuery(platforms: [.macOS]))
            XCTAssertEqual(query.count(in: store.devices, resolved: .none), kept, "list: \(title)")
            let csv = DeviceExport.csv(devices: store.devices, query: query, resolved: .none)
            // CRLF is one Character, so split on the newline set, not "\n".
            XCTAssertEqual(
                csv.components(separatedBy: .newlines).filter { !$0.isEmpty }.count - 1, kept,
                "export: \(title)")

            let coverage = SecurityCoverage.compute(
                devices: store.devices, counted: [.securityCloud], inventory: .jamfPro,
                protect: nil, securityCloud: nil, withheld: [:], dates: .init(),
                layerHistory: [], scope: on)
            let macs = try XCTUnwrap(coverage.macs, title)
            XCTAssertEqual(macs.devices.count, kept, "coverage devices: \(title)")
            XCTAssertEqual(try XCTUnwrap(macs.leftOut).count, total - kept, "coverage: \(title)")

            let off = await loadedStore(exclude: false)
            XCTAssertEqual(
                DeviceQuery(platforms: [.macOS]).count(in: off.devices, resolved: .none), total,
                "the switch off lists every Mac: \(title)")
        }
    }

    func testTheNoBinaryCountsFollowTheKeys() async throws {
        for scenario in scenarios(inventoried: false) {
            let snapshot = try place(scenario)
            let keys = try XCTUnwrap(snapshot.keys, scenario.title)
            let noBinary = snapshot.devices.filter(\.isBinaryMissing)
            XCTAssertFalse(noBinary.isEmpty, scenario.title)
            let kept = noBinary.filter { keys.keeps($0).isKept }.count
            let store = await loadedStore(exclude: true)
            XCTAssertEqual(store.staleWithoutBinaryCount(), kept, scenario.title)
            XCTAssertEqual(store.noBinaryMacs(in: .neverSeen), kept, scenario.title)
            let rule = StaleRule(days: 30)
            XCTAssertEqual(
                FleetDeviceStore.noBinaryMacs(
                    in: .neverSeen, records: snapshot.devices, rule: rule, now: Date(), scope: on,
                    keys: keys),
                kept, "the static count: \(scenario.title)")
            let off = await loadedStore(exclude: false)
            XCTAssertEqual(off.staleWithoutBinaryCount(), noBinary.count, scenario.title)
        }
    }

    /// A kept row can read "Not managed": the Managed column and the reading stay the record's
    /// own, and only the scope's chip follows the keys.
    func testAKeptMacCanReadOffAndAHeldChipFollowsTheKeys() async throws {
        let twinsOneRow = try XCTUnwrap(scenarios(inventoried: true).first {
            $0.title.hasPrefix("S4b")
        })
        _ = try place(twinsOneRow)
        let store = await loadedStore(exclude: false)
        let macs = store.devices.filter { $0.platform == .macOS }
        XCTAssertEqual(macs.count, 2)
        XCTAssertTrue(macs.allSatisfy { $0.scopeKept == true }, "the keys keep both twins")
        XCTAssertTrue(
            macs.allSatisfy { $0.readings[.managed] == FleetDevice.onOff(false) },
            "each row still reads off: the column shows the record's own flag")
        let chip = DeviceQuery(platforms: [.macOS], predicates: [FleetScope.keptPredicate])
        XCTAssertEqual(chip.count(in: store.devices, resolved: .none), 2,
                       "a held chip follows the keys with the switch off")
        let unmanaged = DeviceQuery(
            platforms: [.macOS], predicates: [.reading(.managed, .off)])
        XCTAssertEqual(unmanaged.count(in: store.devices, resolved: .none), 2,
                       "the managed reading is untouched by the keys")
    }

    // MARK: - No keys: the record's own flag

    func testWithNoFilesTheLoadHasNoKeysAndTheRecordsOwnFlagDecides() throws {
        try install("computers", nil)
        try install("device-compliance", nil)
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertNil(snapshot.keys)
        let records = [
            record("kept", managed: "Managed"), record("out", managed: "Unmanaged"),
            record("blank", managed: ""),
        ]
        let split = on.partition(records, keys: nil)
        XCTAssertEqual(split.kept.map(\.name), ["kept", "blank"])
        XCTAssertEqual(split.leftOut, 1)
        XCTAssertEqual(split.unknown, 1)
        XCTAssertEqual(on.keeps(records[1], keys: nil), false)
        XCTAssertEqual(FleetScope.whole.partition(records, keys: nil).kept.count, 3)
    }

    func testAnUnreadableOrEmptySourceIsToldApartFromAMissingOne() throws {
        XCTAssertNil(UnmanagedKeys.make(computers: nil, compliance: nil))
        let noComputers = try XCTUnwrap(UnmanagedKeys.make(computers: nil, compliance: []))
        XCTAssertEqual(noComputers.unreadable, [.computers])
        let empty = try XCTUnwrap(UnmanagedKeys.make(computers: [], compliance: []))
        XCTAssertTrue(empty.unreadable.isEmpty, "a readable file with no rows is not unreadable")
        XCTAssertEqual(empty.macCount, 0)

        try install("computers", nil)
        try install("device-compliance", [comp("only", serial: "SO", managed: false)])
        let onlyCompliance = try XCTUnwrap(
            DeviceInventoryService.load(profile: profile, demoMode: false).keys)
        XCTAssertEqual(onlyCompliance.unreadable, [.computers])
        try install("computers", [])
        try install("device-compliance", [])
        let bothEmpty = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(bothEmpty.keys?.unreadable.isEmpty, true)
    }

    func testTheKeysAreBuiltWhateverTheSwitchSaysAndTheSummaryEntryStaysSwitchGuarded() throws {
        let snapshot = try place(scenarios(inventoried: true)[0])
        XCTAssertNotNil(snapshot.keys, "the loader builds them with no scope in sight")
        XCTAssertNil(FleetScope.whole.unmanagedKeys(computers: [], compliance: []),
                     "a summary reads no `computers` file with the switch off")
        XCTAssertNotNil(on.unmanagedKeys(computers: [], compliance: []))
    }

    private func record(_ name: String, managed: String) -> DeviceInventoryRecord {
        DeviceInventoryRecord(
            id: name, name: name, serial: "", osVersion: "", model: "", user: "", email: "",
            department: "", building: "", site: "", ipAddress: "", assetTag: "",
            managedState: managed, lastContact: "", lastInventory: "", daysSinceContact: nil,
            stale: false, fileVault: "", sip: "", firewall: "", gatekeeper: "",
            bootstrapToken: "", patchFailures: [], source: "test")
    }

    // MARK: - The predicate

    private func device(scopeKept: Bool?, managed: Bool?) -> FleetDevice {
        var device = FleetDevice(
            key: "k", source: .jamfProComputer, platform: .macOS, name: "k", sourceID: "k",
            collected: Date())
        device.readings[.managed] = FleetDevice.onOff(managed)
        device.scopeKept = scopeKept
        return device
    }

    func testTheKeptChipReadsScopeKeptWhenTheDeviceHasOne() {
        let chip = FleetScope.keptPredicate
        // No keys: today's answer, the managed reading.
        XCTAssertTrue(chip.matches(device(scopeKept: nil, managed: true), resolved: .none))
        XCTAssertTrue(chip.matches(device(scopeKept: nil, managed: nil), resolved: .none))
        XCTAssertFalse(chip.matches(device(scopeKept: nil, managed: false), resolved: .none))
        // Keys: the keys' answer, either way round.
        XCTAssertTrue(chip.matches(device(scopeKept: true, managed: false), resolved: .none))
        XCTAssertFalse(chip.matches(device(scopeKept: false, managed: true), resolved: .none))
        // The same three options in another order take the same branch.
        let permuted = DevicePredicate.anyOf(FleetScope.keptOptions.reversed())
        XCTAssertTrue(permuted.matches(device(scopeKept: true, managed: false), resolved: .none))
        XCTAssertFalse(permuted.matches(device(scopeKept: false, managed: true), resolved: .none))
    }

    func testOnlyTheWholeKeptChipReadsScopeKept() {
        let off = device(scopeKept: true, managed: false)
        XCTAssertTrue(DevicePredicate.reading(.managed, .off).matches(off, resolved: .none))
        XCTAssertFalse(DevicePredicate.reading(.managed, .on).matches(off, resolved: .none))
        let two = DevicePredicate.anyOf([.reading(.managed, .on), .reading(.managed, .notReported)])
        XCTAssertFalse(two.matches(off, resolved: .none), "two of three options is not the chip")
        let four = DevicePredicate.anyOf(FleetScope.keptOptions + [.reading(.managed, .off)])
        XCTAssertTrue(four.matches(device(scopeKept: false, managed: false), resolved: .none),
                      "four options: the readings decide")
    }

    func testTheKeptChipStaysTheSameStoredQuery() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let stored = try encoder.encode(FleetScope.keptPredicate)
        let expected = try encoder.encode(DevicePredicate.anyOf([
            .reading(.managed, .on), .reading(.managed, .notReported),
            .reading(.managed, .notCollected),
        ]))
        XCTAssertEqual(stored, expected)
        XCTAssertEqual(
            try JSONDecoder().decode(DevicePredicate.self, from: stored), FleetScope.keptPredicate)
    }

    // MARK: - The note and the coverage row

    func testAMacTheKeysLeaveOutUnderABlankReadingIsLeftOutNotUnknown() throws {
        let blank = device(scopeKept: false, managed: nil)
        let read = device(scopeKept: true, managed: true)
        var other = device(scopeKept: true, managed: nil)
        other.key = "other"
        let note = try XCTUnwrap(FleetScopeNote.matchShare(
            devices: [blank, read, other], scope: on, macsOnly: true))
        XCTAssertEqual(note.macsLeftOut, 1, "the blank-reading Mac the keys left out")
        XCTAssertEqual(note.macsUnknown, 1, "only the kept one with no readable value")
    }

    func testTheLeftOutCountIsTheKeysAndTheCaptionNamesTheListWhenItDiffers() throws {
        func mac(_ key: String, reads: Bool?, kept: Bool) -> FleetDevice {
            var mac = device(scopeKept: kept, managed: reads)
            mac.key = key
            mac.layers[.securityCloud] = .record
            return mac
        }
        let devices = [
            mac("m1", reads: true, kept: true),
            mac("m2", reads: false, kept: true),
            mac("m3", reads: nil, kept: false),
            mac("m4", reads: nil, kept: false),
        ]
        let coverage = SecurityCoverage.compute(
            devices: devices, counted: [.securityCloud], inventory: .jamfPro, protect: nil,
            securityCloud: nil, withheld: [:], dates: .init(), layerHistory: [], scope: on)
        let left = try XCTUnwrap(try XCTUnwrap(coverage.macs).leftOut)
        XCTAssertEqual(left.count, 2, "m3 and m4: the keys left them out")
        XCTAssertEqual(left.listed.count, 1, "the Unmanaged list holds m2, whose own flag is off")
        XCTAssertTrue(left.differs)
        XCTAssertEqual(left.figure.count, 2)
        XCTAssertEqual(left.figure.query.shown, ShownFigure(count: 2, figure: .other))
        XCTAssertEqual(
            SecurityCoverageText.leftOutCaption(left),
            "The link opens the devices whose own flag says unmanaged: 1.")
        XCTAssertEqual(try XCTUnwrap(coverage.macs).devices.count, 2, "m1 and m2 are counted")
    }

    func testTheCaptionIsAbsentWhenTheCountAndTheListAgree() throws {
        var m3 = device(scopeKept: false, managed: false)
        m3.key = "m3"
        m3.layers[.securityCloud] = .record
        let coverage = SecurityCoverage.compute(
            devices: [m3], counted: [.securityCloud], inventory: .jamfPro, protect: nil,
            securityCloud: nil, withheld: [:], dates: .init(), layerHistory: [], scope: on)
        let left = try XCTUnwrap(try XCTUnwrap(coverage.macs).leftOut)
        XCTAssertEqual([left.count, left.listed.count], [1, 1])
        XCTAssertNil(SecurityCoverageText.leftOutCaption(left))
    }

    // MARK: - Cost

    /// Building the keys is linear in the Mac count: 4x the rows costs well under 8x the time.
    func testBuildingTheKeysGrowsWithTheRowCountNotItsSquare() {
        func rows(_ n: Int) -> (computers: [[String: Any]], compliance: [[String: Any]]) {
            let computers = (0..<n).map {
                mac("m\($0)", id: String($0), serial: "SER\($0)", managed: $0 % 7 != 0)
            }
            let compliance = (0..<n).map {
                comp("m\($0)", serial: "SER\($0)", managed: $0 % 5 != 0)
            }
            return (computers, compliance)
        }
        func median(_ n: Int) -> Double {
            let data = rows(n)
            let times = (0..<5).map { _ -> Double in
                let start = DispatchTime.now().uptimeNanoseconds
                _ = UnmanagedKeys.make(computers: data.computers, compliance: data.compliance)
                return Double(DispatchTime.now().uptimeNanoseconds - start)
            }
            return times.sorted()[2]
        }
        let small = median(3_000), large = median(12_000)
        XCTAssertLessThan(large, 8 * small, "3,000 rows \(small) ns, 12,000 rows \(large) ns")
    }
}
