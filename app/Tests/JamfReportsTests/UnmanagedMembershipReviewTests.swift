import Foundation
import XCTest
@testable import JamfReports

/// The membership findings of the review of the unmanaged-exclusion engine layer (findings 13, 14,
/// 27, 30 and 31): every reader that decides who is left out asks `UnmanagedKeys`, and a matched
/// share counts the kept devices on both sides.
@MainActor
final class UnmanagedMembershipReviewTests: XCTestCase {
    private let profile = "membershipreview"
    private let on = FleetScope(excludesUnmanaged: true)
    private nonisolated(unsafe) var dataDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-Membership-\(UUID().uuidString)", isDirectory: true)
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

    @discardableResult
    private func install(
        _ kind: String, _ rows: [[String: Any]], stamp: String = "20261217T060000"
    ) throws -> URL {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(kind)_\(stamp).json")
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
        return url
    }

    /// A `computers` row; `managed` nil leaves the flag out, `id` nil leaves the Jamf ID out.
    private func mac(
        _ name: String, id: String? = nil, serial: String? = nil, managed: Bool? = nil
    ) -> [String: Any] {
        var general: [String: Any] = ["name": name]
        if let managed { general["remoteManagement"] = ["managed": managed] }
        var row: [String: Any] = ["general": general, "udid": "UDID-\(name)"]
        if let id { row["id"] = id }
        if let serial { row["hardware"] = ["serialNumber": serial] }
        return row
    }

    private func complianceRow(_ serial: String, managed: Bool) -> [String: Any] {
        ["name": "row-\(serial)", "serial": serial, "managed": managed]
    }

    private func protectRow(uuid: String?, serial: String? = nil) throws -> ProtectComputerRow {
        var object: [String: Any] = ["hostname": "host"]
        object["uuid"] = uuid
        object["serial"] = serial
        let data = try JSONSerialization.data(withJSONObject: [object])
        return try XCTUnwrap(JSONDecoder().decode([ProtectComputerRow].self, from: data).first)
    }

    private func mobileItem(_ id: String, udid: String, managed: Bool?) throws
        -> MobileDeviceInventoryItem {
        let flag = managed.map { #","managed":\#($0)"# } ?? ""
        let json = #"{"mobileDeviceId":"\#(id)","deviceType":"iPadOS","#
            + #""general":{"udid":"\#(udid)"\#(flag)}}"#
        return try JSONDecoder().decode(MobileDeviceInventoryItem.self, from: Data(json.utf8))
    }

    private func name(_ record: DeviceInventoryRecord) -> String { record.name }

    // MARK: - Finding 13: the Protect inventory is made by the one rule

    func testAMacWithNoFlagOfItsOwnIsLeftOutByItsComplianceFlag() throws {
        let rows = [
            mac("Blank-false", id: "301", serial: "SER301"),
            mac("Blank-true", id: "302", serial: "SER302"),
            mac("Own-true", id: "303", serial: "SER303", managed: true),
        ]
        let compliance = [
            complianceRow("SER301", managed: false), complianceRow("SER302", managed: true),
        ]
        try install("computers", rows)
        try install("device-compliance", compliance)

        let kept = try XCTUnwrap(DeviceInventoryService.cachedComputerRecordsSplit(
            profile: profile, scope: on)).kept
        XCTAssertEqual(Set(kept.map(name)), ["Blank-true", "Own-true"],
                       "Blank-false is unmanaged by device-compliance: left out")
        let keys = on.unmanagedKeys(computers: rows, compliance: compliance)
        let expected = on.keptComputers(rows, keys: keys)
            .compactMap { ($0["general"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(
            Set(kept.map(name)), Set(expected), "the Devices rule and the Protect inventory agree")
        XCTAssertEqual(
            try XCTUnwrap(DeviceInventoryService.cachedComputerRecordsSplit(profile: profile))
                .kept.count, 3,
            "the switch off keeps every Mac")
    }

    func testMacsThatShareASerialAndCarryNoIDAreKeptNotGuessedAt() throws {
        let rows = [
            mac("Twin-A", serial: "SHARED", managed: false),
            mac("Twin-B", serial: "SHARED", managed: false),
            mac("Plain", id: "320", serial: "SER320", managed: false),
        ]
        try install("computers", rows)
        let kept = try XCTUnwrap(DeviceInventoryService.cachedComputerRecordsSplit(
            profile: profile, scope: on)).kept
        let keys = on.unmanagedKeys(computers: rows, compliance: nil)
        let expected = on.keptComputers(rows, keys: keys)
            .compactMap { ($0["general"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(Set(kept.map(name)), Set(expected))
        XCTAssertTrue(
            kept.map(name).contains("Twin-A") && kept.map(name).contains("Twin-B"),
            "a serial two records share places neither: both stay")
        XCTAssertFalse(kept.map(name).contains("Plain"))
    }

    // MARK: - Finding 31: a matched share counts kept devices on both sides

    func testProtectDoesNotCountAProtectRowOfALeftOutMac() throws {
        try install("computers", [
            mac("Left", id: "301", serial: "SER301", managed: false),
            mac("Kept", id: "302", serial: "SER302", managed: true),
        ])
        let protect = [
            try protectRow(uuid: "udid-left", serial: "SER301"),
            try protectRow(uuid: "udid-kept", serial: "SER302"),
            try protectRow(uuid: "udid-stranger", serial: "SER999"),
        ]
        let off = try XCTUnwrap(ProtectProCorrelation.load(
            protect: protect, profile: profile, demoMode: false))
        XCTAssertEqual(off.protectCount, 3)
        XCTAssertEqual(off.matchedShare, .init(met: 2, of: 3))

        let scoped = try XCTUnwrap(ProtectProCorrelation.load(
            protect: protect, profile: profile, demoMode: false, scope: on))
        XCTAssertEqual(
            scoped.protectCount, 2, "the row of the left-out Mac is not a Protect Mac here")
        XCTAssertEqual(scoped.matchedShare, .init(met: 1, of: 2))
        XCTAssertEqual(scoped.notInPro.count, 1)
        XCTAssertEqual(scoped.pairs.map(\.protectIndex), [1],
                       "a pair keeps the position of its row in the list it was given")
    }

    func testSchoolProtectDoesNotCountAProtectRowOfALeftOutSchoolMac() throws {
        func school(_ id: String, udid: String, managed: Bool) -> SchoolFleetService.Device {
            var device = SchoolFleetService.Device(
                id: id, name: "Mac \(id)", serial: "S\(id)", model: "MacBook", os: "macOS 26",
                isManaged: managed, isSupervised: true, lastCheckin: nil, inTrash: false)
            device.udid = udid
            return device
        }
        let devices = [school("1", udid: "sch-left", managed: false),
                       school("2", udid: "sch-kept", managed: true)]
        let protect = [try protectRow(uuid: "sch-left"), try protectRow(uuid: "sch-kept"),
                       try protectRow(uuid: "sch-stranger")]
        XCTAssertEqual(
            ProtectProCorrelation.build(protect: protect, school: devices).matchedShare,
            .init(met: 2, of: 3))
        let scoped = ProtectProCorrelation.build(protect: protect, school: devices, scope: on)
        XCTAssertEqual(scoped.protectCount, 2)
        XCTAssertEqual(scoped.matchedShare, .init(met: 1, of: 2))
        XCTAssertEqual(scoped.pairs.map(\.protectIndex), [1])
    }

    func testSecurityCloudDoesNotCountARowOfALeftOutMacOrMobileDevice() throws {
        try install("computers", [
            mac("Left", id: "301", serial: "SER301", managed: false),
            mac("Kept", id: "302", serial: "SER302", managed: true),
        ])
        let mobile = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [],
            richDevices: [try mobileItem("1", udid: "MU1", managed: false),
                          try mobileItem("2", udid: "MU2", managed: true)],
            profiles: [], sourceFile: nil, snapshotDate: nil)
        // Security Cloud writes the UDID lowercased; the rows are in this order.
        let rows = ["udid-left", "udid-kept", "mu1", "mu2", "stranger"].map {
            SecurityRiskRow(externalId: $0, osType: "macOS")
        }
        let off = try XCTUnwrap(SecurityCloudCorrelation.load(
            rows: rows, profile: profile, mobile: mobile))
        XCTAssertEqual(off.securityCount, 5)
        XCTAssertEqual(off.matched, 4)

        let scoped = try XCTUnwrap(SecurityCloudCorrelation.load(
            rows: rows, profile: profile, mobile: mobile, scope: on, mobileScope: on))
        XCTAssertEqual(scoped.securityCount, 3, "the two rows of left-out devices are not counted")
        XCTAssertEqual(scoped.matched, 2)
        XCTAssertEqual(scoped.matchedShare, .init(met: 2, of: 3))
        XCTAssertEqual(scoped.pairs.map(\.rowIndex).sorted(), [1, 3],
                       "a pair keeps the position of its row in the list it was given")
    }

    func testTheDemoSecurityCloudMatchDropsTheRowsOfLeftOutDevices() throws {
        let prod = "meridian-prod"
        let whole = try XCTUnwrap(DemoData.securityCloudFigures(for: prod, scope: .whole)?.matched)
        let kept = try XCTUnwrap(DemoData.securityCloudFigures(for: prod, scope: on)?.matched)
        XCTAssertLessThan(kept.of, whole.of,
                          "the demo's unmanaged devices have Security Cloud rows, which leave it")
    }

    func testAProtectRowTwoMacsCouldBeStaysWhenOneIsLeftOut() throws {
        func record(_ id: String) -> DeviceInventoryRecord {
            var record = DeviceInventoryRecord.empty(id: id, source: "computers")
            record.serial = "SHARED"
            return record
        }
        let result = ProtectProCorrelation.build(
            protect: [try protectRow(uuid: nil, serial: "SHARED")],
            pro: [record("1")], leftOut: [record("2")])
        XCTAssertEqual(result.protectCount, 1, "no unique left-out Mac owns the row, so it stays")
        XCTAssertEqual(result.ambiguous, 1)
        XCTAssertEqual(result.matched, 0)
        XCTAssertEqual(result.ambiguousRecords, [0], "only a kept Mac's position is reported")
    }

    // MARK: - Finding 14: the list rows follow the inventory rows

    func testAnUnmanagedDevicesListRowDoesNotClassifyTheKeptOnes() throws {
        let rich = [try mobileItem("1", udid: "U1", managed: true),
                    try mobileItem("2", udid: "U2", managed: false)]
        let light = try ["1", "2", "9"].map { id in
            let json = #"{"id":"\#(id)","name":"iPad \#(id)","hardware":{"model":"iPad Air"},"#
                + #""deviceType":"iPadOS"}"#
            return try JSONDecoder().decode(MobileDeviceListRow.self, from: Data(json.utf8))
        }
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: light, richDevices: rich, profiles: [],
            sourceFile: nil, snapshotDate: nil)
        let (scoped, leftOut) = snapshot.scoped(by: on)
        XCTAssertEqual(leftOut, 1)
        XCTAssertEqual(scoped.totalDevices, 1)
        XCTAssertEqual(scoped.lightDevices.compactMap(\.id).sorted(), ["1", "9"],
                       "the left-out device's list row goes; a row no inventory device joins stays")
        // The row 9 is no part of the finding: with it out of the list, the form factors agree.
        let (twoRows, _) = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: Array(light.prefix(2)), richDevices: rich, profiles: [],
            sourceFile: nil, snapshotDate: nil).scoped(by: on)
        XCTAssertEqual(twoRows.totalDevices, 1)
        XCTAssertEqual(
            twoRows.iPadCount, 1, "a left-out iPad's list row does not count as a kept iPad")
    }

    // MARK: - Finding 30: a shared identifier is not a scope change

    private func drift(
        current: [ComputerDates], prior: [ComputerDates], scope: FleetScope
    ) -> SnapshotFleetDrift {
        let now = Date()
        return SnapshotFleetDrift(
            current: ComputerSnapshot(rows: current), currentAt: now,
            prior: ComputerSnapshot(rows: prior), priorAt: now.addingTimeInterval(-86_400),
            rule: StaleRule(days: 30), policy: SecurityControlPolicy(), scope: scope)
    }

    private func dated(_ id: String?, _ serial: String, _ flag: String) -> ComputerDates {
        ComputerDates(jamfID: id, serial: serial, name: "Mac-\(serial)", managedState: flag)
    }

    func testAMacWhoseSerialLeftOutRecordsShareIsAmbiguousNotBackInScope() {
        let prior = [dated(nil, "SHARED", "false"), dated(nil, "SHARED", "false"),
                     dated("9", "OTHER", "true")]
        let current = [dated(nil, "SHARED", "true"), dated("9", "OTHER", "true")]
        let result = drift(current: current, prior: prior, scope: on)
        XCTAssertTrue(
            result.enteredScope.isEmpty, "two records hold the serial: no unique Mac came back")
        XCTAssertTrue(result.joined.isEmpty, "and it is not a new enrollment either")
        XCTAssertEqual(result.ambiguous, 1)
        let off = drift(current: current, prior: prior, scope: .whole)
        XCTAssertTrue(
            off.enteredScope.isEmpty && off.leftScope.isEmpty, "the switch off moves nothing")
    }

    func testAMacWhoseSerialLeftOutRecordsNowShareIsAmbiguousNotLeftScope() {
        let prior = [dated(nil, "SHARED", "true"), dated("9", "OTHER", "true")]
        let current = [dated(nil, "SHARED", "false"), dated(nil, "SHARED", "false"),
                       dated("9", "OTHER", "true")]
        let result = drift(current: current, prior: prior, scope: on)
        XCTAssertTrue(result.leftScope.isEmpty)
        XCTAssertTrue(result.left.isEmpty, "it was not removed")
        XCTAssertEqual(result.ambiguous, 1)
    }

    // MARK: - Finding 27: Fleet Drift counts the Macs the summary counts

    private let anchor = GoldenFleetClock.anchorNoon()
    private func at(_ day: Int) -> Date {
        GoldenFleetClock.timestamp(dayOffset: day, hour: 6, minute: 0, relativeTo: anchor)
    }

    @discardableResult
    private func installDay(_ kind: String, _ day: Int, _ rows: [[String: Any]]) throws -> URL {
        try install(kind, rows, stamp: GoldenFleetClock.stamp(at(day)))
    }

    /// Mac 1 has no flag of its own: managed by compliance yesterday, unmanaged today. Mac 3 is
    /// new today and unmanaged by compliance.
    private func seedDrift() throws
        -> (today: [[String: Any]], compliance: [[String: Any]], url: URL) {
        let one = mac("Mac-1", id: "1", serial: "S1")
        let two = mac("Mac-2", id: "2", serial: "S2", managed: true)
        let three = mac("Mac-3", id: "3", serial: "S3")
        try installDay("computers", -1, [one, two])
        try installDay("device-compliance", -1, [complianceRow("S1", managed: true)])
        let today = [one, two, three]
        let compliance = [complianceRow("S1", managed: false), complianceRow("S3", managed: false)]
        let url = try installDay("computers", 0, today)
        try installDay("device-compliance", 0, compliance)
        return (today, compliance, url)
    }

    func testTheChangeCountsLeaveOutAMacTheComplianceFlagLeavesOut() throws {
        let (today, compliance, url) = try seedDrift()
        let landed = LandedSources()
        landed.computerFile = .init(
            stamp: GoldenFleetClock.stamp(at(0)), date: at(0), url: url)
        let config = try ConfigLoader.loadFromString("devices:\n  exclude_unmanaged: true\n")
        let part = try XCTUnwrap(ReportEngine.fleetChanges(
            landed: landed, dataDir: dataDir, config: config, scope: on)?.computers)
        let keys = on.unmanagedKeys(computers: today, compliance: compliance)
        XCTAssertEqual(part.currentCount, on.keptComputers(today, keys: keys).count,
                       "the drift counts what the summary's membership counts")
        XCTAssertEqual(part.currentCount, 1)
        XCTAssertEqual(part.priorCount, 2)
        XCTAssertEqual(
            part.joined, 0, "Mac 3 is unmanaged by compliance: never counted, so not enrolled")
        XCTAssertEqual(part.leftScope, 1, "Mac 1 is still enrolled and left the counted set")
    }

    func testTheDrillDownListsTheSameMacsAsTheCount() throws {
        let (today, _, _) = try seedDrift()
        // Mac 4 is managed and new today, so it is the one Mac that joined; Mac 3 is new too but
        // unmanaged by compliance, and Mac 1 left the count without leaving the file.
        try installDay("computers", 0, today + [mac("Mac-4", id: "4", serial: "S4", managed: true)])
        let filter = ChangeFilter(
            kind: .joined, currentStamp: GoldenFleetClock.stamp(at(0)),
            baselineStamp: GoldenFleetClock.stamp(at(-1)), scope: RecordedFleetScope.unmanagedOut)
        let all = ChangeFilterResolver.resolveAll(
            filter, dataDir: dataDir, rule: StaleRule(days: 30), policy: SecurityControlPolicy())
        XCTAssertEqual(all[.joined]?.outcome, .macs([MacKey(jamfID: "4", serial: "S4")]))
        XCTAssertEqual(all[.left]?.outcome, .left([]))
    }

    private func decodeAt(_ day: Int, _ rows: [[String: Any]]) throws -> ComputerSnapshot {
        let data = try JSONSerialization.data(withJSONObject: rows)
        return try XCTUnwrap(
            SnapshotFleetDrift.decode(data, at: at(day), dataDir: dataDir, scope: on))
    }

    func testADayWithNoComplianceFileIsKeyedByItsComputersRowsAlone() throws {
        let snapshot = try decodeAt(0, [mac("Mac-1", id: "1", serial: "S1"),
                                        mac("Mac-2", id: "2", serial: "S2", managed: false)])
        XCTAssertEqual(snapshot.keys?.unreadable, [.compliance])
        XCTAssertEqual(SnapshotFleetDrift.kept(snapshot, on).compactMap(\.serial), ["S1"],
                       "a Mac with no flag is unknown, so kept; Mac 2's own flag leaves it out")
    }

    /// A file that is there but will not read keys the day by the `computers` rows alone, as a
    /// day with no file does, and says so in the log, naming the file and what was being read.
    func testAComplianceFileThatWillNotReadKeysTheDayAloneAndIsLogged() throws {
        let folder = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "device-compliance_\(GoldenFleetClock.stamp(at(0))).json"
        try Data("not json".utf8).write(to: folder.appendingPathComponent(name))
        let before = loggedCount(name)
        let snapshot = try decodeAt(0, [mac("Mac-1", id: "1", serial: "S1")])
        XCTAssertEqual(snapshot.keys?.unreadable, [.compliance])
        XCTAssertEqual(SnapshotFleetDrift.kept(snapshot, on).count, 1)
        XCTAssertGreaterThan(loggedCount(name), before, "the unreadable file is named in the log")
    }

    func testADayWithNoComplianceFileLogsNothingAboutOne() throws {
        let name = "device-compliance_\(GoldenFleetClock.stamp(at(0))).json"
        let before = loggedCount(name)  // the buffer is shared with the tests above
        _ = try decodeAt(0, [mac("Mac-1", id: "1", serial: "S1")])
        XCTAssertEqual(loggedCount(name), before)
    }

    /// The Protect match reads the same two files; a compliance file it cannot read leaves the
    /// Macs placed by the `computers` rows alone, and the log names the file.
    func testAComplianceFileTheProtectMatchCannotReadIsLogged() throws {
        try install("computers", [mac("Mac-1", id: "1", serial: "S1")])
        let folder = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "device-compliance_20261217T061500.json"
        try Data("not json".utf8).write(to: folder.appendingPathComponent(name))
        let before = loggedCount(name)
        let split = try XCTUnwrap(DeviceInventoryService.cachedComputerRecordsSplit(
            profile: profile, scope: on))
        XCTAssertEqual(split.kept.count, 1)
        XCTAssertGreaterThan(loggedCount(name), before, "the unreadable file is named in the log")
    }

    private func loggedCount(_ file: String) -> Int {
        LogBuffer.shared.snapshot(minLevel: .debug, limit: 2000).filter {
            $0.message.contains(file) && $0.message.contains("could not read")
        }.count
    }

    // MARK: - Entry 26: the Devices list counts the Macs the summary's membership counts

    private func neverInventoried(_ row: [String: Any]) -> [String: Any] {
        var row = row
        var general = row["general"] as? [String: Any] ?? [:]
        general["reportDate"] = NSNull()
        row["general"] = general
        row["operatingSystem"] = ["version": NSNull()]
        return row
    }

    /// `FleetDeviceStore.staleWithoutBinaryCount` and `noBinaryMacs` ask the keys the load built
    /// from the same two files (`DeviceInventorySnapshot.keys`), as the summary does. A Mac with no
    /// flag of its own that only compliance marks unmanaged, and two Macs on one serial that each
    /// carry a flag, are placed by Jamf ID. The cases where a record's own flag and the keys
    /// differ (two Macs on one serial under one compliance row, a repeated serial) are in
    /// `MembershipByKeysTests`.
    func testTheDeviceListCountsTheMacsTheSummaryMembershipKeeps() async throws {
        let rows = [
            neverInventoried(mac("Compliance-false", id: "401", serial: "SER401")),
            neverInventoried(mac("Own-true", id: "402", serial: "SER402", managed: true)),
            neverInventoried(mac("Compliance-true", id: "403", serial: "SER403")),
            neverInventoried(mac("Twin-A", id: "404", serial: "SHARED", managed: false)),
            neverInventoried(mac("Twin-B", id: "405", serial: "SHARED", managed: false)),
        ]
        let compliance = [
            complianceRow("SER401", managed: false), complianceRow("SER403", managed: true),
        ]
        try install("computers", rows)
        try install("device-compliance", compliance)
        let keys = on.unmanagedKeys(computers: rows, compliance: compliance)
        let kept = on.keptComputers(rows, keys: keys)
            .compactMap { ($0["general"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(Set(kept), ["Own-true", "Compliance-true"],
                       "the summary leaves out the compliance-false Mac and both twins")

        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        func store(exclude: Bool) async -> FleetDeviceStore {
            let store = FleetDeviceStore()
            await store.load(
                workspace: profile,
                rules: DeviceRules(
                    staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                    certWarningDays: 30, diskLevels: .defaults, excludeUnmanaged: exclude),
                demoMode: false, products: products)
            return store
        }
        let off = await store(exclude: false), scoped = await store(exclude: true)
        XCTAssertEqual(off.staleWithoutBinaryCount(), 5, "every never-inventoried Mac")
        XCTAssertEqual(scoped.staleWithoutBinaryCount(), kept.count)
        // The Fleet band sentence counts the same Macs through `noBinaryMacs(in:)`.
        XCTAssertEqual(off.noBinaryMacs(in: .neverSeen), 5)
        XCTAssertEqual(scoped.noBinaryMacs(in: .neverSeen), kept.count,
                       "the band sentence counts the Macs the summary keeps")
        XCTAssertEqual(scoped.macRecords.filter(\.isBinaryMissing).count, 5,
                       "the binary-missing finding keeps every Mac, as the scope says")
    }

    func testTheNewestComplianceFileOfTheDayDecidesTheKeys() throws {
        func later(_ day: Int) -> String {
            GoldenFleetClock.stamp(
                GoldenFleetClock.timestamp(dayOffset: day, hour: 7, minute: 0, relativeTo: anchor))
        }
        // Day 0: the later file says managed, the earlier unmanaged. Day -1: the other way round.
        try installDay("device-compliance", 0, [complianceRow("S1", managed: false)])
        try install("device-compliance", [complianceRow("S1", managed: true)], stamp: later(0))
        try installDay("device-compliance", -1, [complianceRow("S1", managed: true)])
        try install("device-compliance", [complianceRow("S1", managed: false)], stamp: later(-1))
        let rows = [mac("Mac-1", id: "1", serial: "S1")]
        XCTAssertEqual(SnapshotFleetDrift.kept(try decodeAt(0, rows), on).count, 1)
        XCTAssertEqual(SnapshotFleetDrift.kept(try decodeAt(-1, rows), on).count, 0)
    }
}
