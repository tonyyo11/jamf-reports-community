import XCTest
@testable import JamfReports

/// The per-device Jamf Protect and Security Cloud layer state the store sets: each state, the
/// precedence between them, which devices carry an entry, and the withholding of a match
/// against old inventory. Rows come from the committed fixtures; a row with one field set
/// (a duplicate, a dated twin) is built in place.
@MainActor
final class FleetDeviceLayerTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_762_000_000)
    private let rules = DeviceRules(
        staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
        certWarningDays: 30, diskLevels: .defaults, securityAgent: nil)

    /// The UDIDs of `Fixtures/security-cloud/risk-list.json` (macOS, iPadOS, iOS rows) and of
    /// `Fixtures/jamf-cli-data/protect-computers/computers_happy.json` (three Macs), as Jamf Pro
    /// writes them: uppercase.
    private enum Udid {
        static let riskMac = "A1B2C3D4-0001-4AAA-8BBB-000000000001"
        static let riskIPad = "A1B2C3D4-0002-4AAA-8BBB-000000000002"
        static let riskPhone = "A1B2C3D4-0003-4AAA-8BBB-000000000003"
        static let protectOne = "00000000-0000-4000-8000-00000000C001"
        static let protectTwo = "00000000-0000-4000-8000-00000000C002"
    }

    // MARK: - Builders

    private func facts(
        school: Bool = false, protect: Bool = false, securityCloud: Bool = false, limit: Int = 168
    ) -> FleetDeviceStore.Facts {
        FleetDeviceStore.Facts(
            source: .init(
                workspace: "w", demoMode: false, school: school, protect: protect,
                securityCloud: securityCloud, maxCacheAgeHours: limit),
            stamps: [:])
    }

    private func mac(_ id: String, udid: String? = nil, serial: String = "")
        -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: id, source: "test")
        record.jamfID = id
        record.udid = udid
        record.serial = serial
        return record
    }

    private func inventory(_ macs: [DeviceInventoryRecord]) -> DeviceInventorySnapshot {
        DeviceInventorySnapshot(
            devices: macs, patchTitles: [], sourceFiles: [], warnings: [], generatedAt: "",
            generatedDate: nil, isDemo: false)
    }

    private func mobile(rich udids: [String?]) throws -> MobileFleetService.Snapshot {
        let items = try udids.enumerated().map { position, udid in
            let general = udid.map { #","udid":"\#($0)""# } ?? ""
            let json = #"{"mobileDeviceId":"\#(position)","deviceType":"iPad","general":"#
                + #"{"displayName":"d\#(position)"\#(general)}}"#
            return try JSONDecoder().decode(MobileDeviceInventoryItem.self, from: Data(json.utf8))
        }
        return MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [], richDevices: items, profiles: [], sourceFile: nil,
            snapshotDate: nil)
    }

    private func lightMobile(_ count: Int) throws -> MobileFleetService.Snapshot {
        let rows = try (0..<count).map { position in
            let json = #"{"id":"\#(position)","name":"d\#(position)","deviceType":"iPad"}"#
            return try JSONDecoder().decode(MobileDeviceListRow.self, from: Data(json.utf8))
        }
        return MobileFleetService.Snapshot(
            isDetected: true, lightDevices: rows, richDevices: [], profiles: [], sourceFile: nil,
            snapshotDate: nil)
    }

    private func fixtureRisk() throws -> SecurityRiskRead {
        let data = try Data(contentsOf: TestFixtures.dir("security-cloud/risk-list.json"))
        return .rows(try XCTUnwrap(SecurityRiskRow.rows(from: data)))
    }

    private func fixtureProtect() -> ProtectDashboardService.Snapshot {
        ProtectDashboardService.load(
            overviewURL: nil, alertsURL: nil,
            computersURL: TestFixtures.dir("jamf-cli-data/protect-computers/computers_happy.json"))
    }

    private func jamfPro(
        _ facts: inout FleetDeviceStore.Facts, macs: [DeviceInventoryRecord],
        mobile: MobileFleetService.Snapshot = .empty,
        protect: ProtectDashboardService.Snapshot = .empty
    ) {
        FleetDeviceStore.jamfProFacts(
            into: &facts, inventory: inventory(macs), patchCollected: true, mobile: mobile,
            sites: [:], protect: protect)
    }

    private func derived(_ facts: FleetDeviceStore.Facts) -> [FleetDevice] {
        FleetDeviceStore.derive(facts, rules: rules)
    }

    private func schoolSnapshot(
        _ devices: [SchoolFleetService.Device]
    ) -> SchoolFleetService.Snapshot {
        var snapshot = SchoolFleetService.Snapshot()
        snapshot.devices = devices
        snapshot.devicesDate = day
        return snapshot
    }

    private func schoolDevice(
        _ id: String, os: String, serial: String = "", udid: String = ""
    ) -> SchoolFleetService.Device {
        SchoolFleetService.Device(
            id: id, name: "n\(id)", serial: serial, model: "m", os: os, isManaged: true,
            isSupervised: true, lastCheckin: day, inTrash: false, udid: udid)
    }

    // MARK: - Entry rule

    func testJamfProWithoutAddOnsHasEmptyLayers() throws {
        var facts = facts()
        jamfPro(&facts, macs: [mac("1", udid: Udid.riskMac)],
                mobile: try mobile(rich: [Udid.riskIPad]), protect: fixtureProtect())
        facts.securityCloudRead = try fixtureRisk()
        let devices = derived(facts)
        XCTAssertEqual(devices.count, 2)
        XCTAssertTrue(devices.allSatisfy { $0.layers.isEmpty && $0.securityCloud == nil },
                      "a layer whose product is not in the workspace has no entry, "
                      + "not a needs-product reason")
    }

    func testSchoolWithoutAddOnsHasNoLayerEntry() {
        var facts = facts(school: true)
        FleetDeviceStore.schoolFacts(
            into: &facts, snapshot: schoolSnapshot([schoolDevice("1", os: "macOS 15", udid: "U1")]),
            locations: [:], protect: fixtureProtect())
        XCTAssertTrue(facts.school.allSatisfy(\.layers.isEmpty))
    }

    func testUnreadableDataFolderMarksOnlyTheWorkspacesLayers() {
        func derivedOnUnreadableFolder(protect: Bool, securityCloud: Bool) -> [FleetDevice] {
            var facts = FleetDeviceStore.readFacts(
                source: .init(
                    workspace: "", demoMode: false, school: false,
                    protect: protect, securityCloud: securityCloud),
                stamps: [:])
            facts.macRecords = [mac("1", udid: Udid.riskMac)]
            return derived(facts)
        }
        let protectOnly = derivedOnUnreadableFolder(protect: true, securityCloud: false)
        XCTAssertEqual(Set(protectOnly.first?.layers.keys.map { $0 } ?? []), [.protect])
        guard case .notCollected(.unreadable)? = protectOnly.first?.layers[.protect] else {
            return XCTFail("the Protect layer reads not collected, unreadable")
        }
        let both = derivedOnUnreadableFolder(protect: true, securityCloud: true)
        XCTAssertEqual(Set(both.first?.layers.keys.map { $0 } ?? []), [.protect, .securityCloud])
        let neither = derivedOnUnreadableFolder(protect: false, securityCloud: false)
        XCTAssertEqual(neither.first?.layers, [:])
    }

    // MARK: - States and precedence

    func testPrecedenceNotCollectedThenNoIdentifierThenRecordThenAmbiguousThenNoRecord() throws {
        let macs = [
            mac("0", udid: Udid.riskMac),
            mac("1", serial: "SYNTH0000002"),
            mac("2", udid: "NO-ROW", serial: "ZZ"),
            mac("3", udid: "DUP"), mac("4", udid: "DUP"),
        ]
        guard case .rows(var rows) = try fixtureRisk() else { return XCTFail("fixture rows") }
        rows.append(SecurityRiskRow(externalId: "dup", riskCategory: "LOW"))

        var facts = facts(protect: true, securityCloud: true)
        facts.securityCloudRead = .rows(rows)
        jamfPro(&facts, macs: macs, protect: fixtureProtect())
        let layers = derived(facts).map(\.layers)
        XCTAssertEqual(layers[0], [.securityCloud: .record, .protect: .noRecord])
        XCTAssertEqual(layers[1], [.securityCloud: .noIdentifier, .protect: .record],
                       "a Mac with a serial and no UDID cannot be reached by Security Cloud")
        XCTAssertEqual(layers[2], [.securityCloud: .noRecord, .protect: .noRecord])
        XCTAssertEqual(layers[3], [.securityCloud: .ambiguous, .protect: .noRecord])
        XCTAssertEqual(layers[4], layers[3])

        // Not collected outranks every other state, no identifier included.
        var missing = self.facts(protect: true, securityCloud: true)
        missing.securityCloudRead = .notCollected(.neverCollected)
        jamfPro(&missing, macs: macs, protect: .empty)
        for device in derived(missing) {
            XCTAssertEqual(device.layers, [.securityCloud: .notCollected(.neverCollected),
                                           .protect: .notCollected(.neverCollected)])
        }
    }

    func testMacWhoseOnlySerialIsSharedByFiftyOneReadsNoIdentifier() {
        let cap = DeviceRecordMerger.maxRecordsPerSharedIdentifier
        let shared = (0...cap).map { mac("s\($0)", serial: "SYNTH0000001") }
        var facts = facts(protect: true)
        jamfPro(&facts, macs: shared + [mac("own", serial: "OWN")], protect: fixtureProtect())
        let layers = derived(facts).map { $0.layers[.protect] }
        XCTAssertTrue(layers.prefix(cap + 1).allSatisfy { $0 == .noIdentifier })
        XCTAssertEqual(layers.last, .noRecord, "a Mac with a usable serial is not no-identifier")
    }

    func testEmptyProtectListReadsNotCollectedOnEveryMac() {
        var facts = facts(protect: true)
        jamfPro(&facts, macs: [mac("1", udid: "A"), mac("2", serial: "B")], protect: .empty)
        XCTAssertEqual(derived(facts).map { $0.layers[.protect] },
                       [.notCollected(.neverCollected), .notCollected(.neverCollected)])
    }

    func testUnreadableProtectFileReadsNotCollectedWithItsReason() {
        var broken = ProtectDashboardService.Snapshot.empty
        broken.unreadableKinds = ["protect-computers"]
        var facts = facts(protect: true)
        jamfPro(&facts, macs: [mac("1", udid: "A")], protect: broken)
        XCTAssertEqual(
            derived(facts).first?.layers[.protect],
            .notCollected(.unreadable("The Jamf Protect computer snapshot could not be read")))
    }

    func testWinningRowIsTheNewestDnsRow() throws {
        let old = SecurityRiskRow(
            externalId: Udid.riskMac.lowercased(), riskCategory: "HIGH",
            lastDnsTraffic: Date(timeIntervalSince1970: 1_700_000_000))
        let current = SecurityRiskRow(
            externalId: Udid.riskMac.lowercased(), riskCategory: "SECURE", status: "NOTIFIED",
            lastDnsTraffic: Date(timeIntervalSince1970: 1_760_000_000))
        var facts = facts(securityCloud: true)
        facts.securityCloudRead = .rows([old, current])
        jamfPro(&facts, macs: [mac("1", udid: Udid.riskMac)])
        let device = try XCTUnwrap(derived(facts).first)
        XCTAssertEqual(device.layers[.securityCloud], .record)
        XCTAssertEqual(device.securityCloud?.riskCategory, "SECURE")
        XCTAssertEqual(device.securityCloud?.status, "NOTIFIED")
        XCTAssertEqual(device.securityCloud?.lastDnsTraffic, current.lastDnsTraffic)
    }

    // MARK: - Mobile

    func testLightMobileListReadsMobileListWithoutUDID() throws {
        var facts = facts(protect: true, securityCloud: true)
        facts.securityCloudRead = try fixtureRisk()
        jamfPro(&facts, macs: [mac("1", udid: Udid.riskMac)], mobile: try lightMobile(2),
                protect: fixtureProtect())
        let devices = derived(facts)
        let phones = devices.filter { $0.source == .jamfProMobile }
        XCTAssertEqual(phones.count, 2)
        for phone in phones {
            XCTAssertEqual(
                phone.layers, [.securityCloud: .notCollected(.noJoinKey(.mobileListWithoutUDID))],
                "Protect runs on Macs only; the light list holds no UDID to match")
        }
        XCTAssertEqual(devices.first?.layers[.securityCloud], .record)
    }

    func testMobileRecordIndexMapsMinusMacCount() throws {
        var facts = facts(securityCloud: true)
        facts.securityCloudRead = try fixtureRisk()
        // A device with no UDID first: it keeps its place, so the next pair is not shifted.
        jamfPro(&facts, macs: [mac("1", udid: Udid.riskMac), mac("2", udid: "OTHER")],
                mobile: try mobile(rich: [nil, Udid.riskIPad, Udid.riskPhone]))
        XCTAssertEqual(facts.mobileUDIDs.count, 3)
        XCTAssertEqual(Set(facts.securityCloud?.pairs.map(\.recordIndex) ?? []), [0, 3, 4],
                       "mobile records follow the two Macs")
        let devices = derived(facts)
        let phones = devices.filter { $0.source == .jamfProMobile }
        XCTAssertEqual(phones.map { $0.layers[.securityCloud] },
                       [.noIdentifier, .record, .record])
        XCTAssertEqual(phones.map { $0.securityCloud?.riskCategory }, [nil, "MEDIUM", "SECURE"])
        XCTAssertEqual(devices[0].securityCloud?.riskCategory, "HIGH")
        XCTAssertEqual(devices[1].layers[.securityCloud], .noRecord)
    }

    // MARK: - Jamf School

    func testSchoolWithProtectAndSecurityCloudSetsProtectRecordAndNoSecurityCloudEntry() throws {
        var facts = facts(school: true, protect: true, securityCloud: true)
        facts.securityCloudRead = try fixtureRisk()
        FleetDeviceStore.schoolFacts(
            into: &facts,
            snapshot: schoolSnapshot([
                schoolDevice("1", os: "macOS 15", serial: "SYNTH0000001", udid: Udid.protectOne),
                schoolDevice("2", os: "iPadOS 18", serial: "TAB", udid: "TAB-UDID"),
            ]),
            locations: [:], protect: fixtureProtect())
        XCTAssertEqual(facts.school[0].layers, [.protect: .record])
        // Hidden on School: no column to draw, and the same gate leaves a Pro workspace its own.
        XCTAssertFalse(DeviceColumns.shown(devices: facts.school, query: DeviceQuery())
            .contains(.securityCloudRisk))
        var proFacts = self.facts(protect: true, securityCloud: true)
        proFacts.securityCloudRead = try fixtureRisk()
        XCTAssertEqual(FleetDeviceStore.layerInputs(proFacts).present, [.protect, .securityCloud])
        XCTAssertEqual(FleetDeviceStore.layerInputs(facts).present, [.protect])
        XCTAssertEqual(facts.school[1].layers, [:],
                       "both layers run on Macs; a School iPad has no entry for either")
        XCTAssertNil(facts.securityCloud, "no Security Cloud match runs against School")
    }

    func testSchoolMacWithNoIdentifierReadsNoIdentifier() {
        var facts = facts(school: true, protect: true)
        FleetDeviceStore.schoolFacts(
            into: &facts,
            snapshot: schoolSnapshot([schoolDevice("1", os: "macOS 15")]),
            locations: [:], protect: fixtureProtect())
        XCTAssertEqual(facts.school.first?.layers[.protect], .noIdentifier)
    }

    func testLayersAreSetOncePerDeviceOnSchool() {
        var facts = facts(school: true, protect: true)
        FleetDeviceStore.schoolFacts(
            into: &facts,
            snapshot: schoolSnapshot([
                schoolDevice("1", os: "macOS 15", udid: Udid.protectOne),
                schoolDevice("2", os: "macOS 15", udid: Udid.protectTwo),
            ]),
            locations: [:], protect: fixtureProtect())
        let attached = facts.school.map(\.layers)
        XCTAssertEqual(attached, [[.protect: .record], [.protect: .record]])
        // Verdicts are derived again without touching them: School is attached in the read phase.
        XCTAssertEqual(derived(facts).map(\.layers), attached)
    }

    // MARK: - Withheld

    func testWithheldSecurityCloudLeavesFactsNilOnEveryDeviceAndCorrelationNil() throws {
        var facts = facts(securityCloud: true, limit: 48)
        facts.securityCloudRead = try fixtureRisk()
        facts.layerStamps[.securityCloud] = day
        facts.judgedAt[.jamfProComputer] = day.addingTimeInterval(-100 * 3_600)
        facts.judgedAt[.jamfProMobile] = day
        jamfPro(&facts, macs: [mac("1", udid: Udid.riskMac)],
                mobile: try mobile(rich: [Udid.riskIPad]))
        XCTAssertNil(facts.securityCloud)
        XCTAssertEqual(facts.layerWithheld, [.securityCloud: 48])
        for device in derived(facts) {
            XCTAssertEqual(device.layers[.securityCloud],
                           .notCollected(.inventoryOlderThanSource(hours: 48)))
            XCTAssertNil(device.securityCloud)
        }
    }

    func testStaleMobileInventoryWithholdsSecurityCloudOnTheMacsToo() throws {
        var facts = facts(securityCloud: true, limit: 48)
        facts.securityCloudRead = try fixtureRisk()
        facts.layerStamps[.securityCloud] = day
        facts.judgedAt[.jamfProComputer] = day
        facts.judgedAt[.jamfProMobile] = day.addingTimeInterval(-100 * 3_600)
        jamfPro(&facts, macs: [mac("1", udid: Udid.riskMac)],
                mobile: try mobile(rich: [Udid.riskIPad]))
        XCTAssertEqual(derived(facts).first?.layers[.securityCloud],
                       .notCollected(.inventoryOlderThanSource(hours: 48)))
    }

    func testWithheldProtectKeepsReadingsHealthAndFacts() throws {
        let snapshot = fixtureProtect()
        var facts = facts(protect: true, limit: 48)
        facts.layerStamps[.protect] = day
        facts.judgedAt[.jamfProComputer] = day.addingTimeInterval(-100 * 3_600)
        jamfPro(&facts, macs: [mac("1", udid: Udid.protectOne)], protect: snapshot)
        XCTAssertNotNil(facts.protect)
        XCTAssertEqual(facts.protectHealth, snapshot.agentHealth)
        let device = try XCTUnwrap(derived(facts).first)
        XCTAssertEqual(device.layers[.protect], .notCollected(.inventoryOlderThanSource(hours: 48)))
        XCTAssertEqual(device.protect?.connection, "Connected")
        XCTAssertEqual(device.readings[.protectConnection], .value("Connected"))
    }

    func testWithheldProtectOnSchoolIsJudgedOnTheSchoolDevicesStamp() {
        func school(devicesAge hours: Double, macsAge: Double) -> FleetDevice? {
            var facts = facts(school: true, protect: true, limit: 48)
            facts.layerStamps[.protect] = day
            facts.judgedAt[.jamfSchool] = day.addingTimeInterval(-hours * 3_600)
            facts.judgedAt[.jamfProComputer] = day.addingTimeInterval(-macsAge * 3_600)
            FleetDeviceStore.schoolFacts(
                into: &facts,
                snapshot: schoolSnapshot(
                    [schoolDevice("1", os: "macOS 15", udid: Udid.protectOne)]),
                locations: [:], protect: fixtureProtect())
            XCTAssertNotNil(facts.protect, "readings and health are kept either way")
            return facts.school.first
        }
        XCTAssertEqual(school(devicesAge: 100, macsAge: 0)?.layers[.protect],
                       .notCollected(.inventoryOlderThanSource(hours: 48)))
        XCTAssertEqual(school(devicesAge: 100, macsAge: 0)?.readings[.protectConnection],
                       .value("Connected"))
        XCTAssertEqual(school(devicesAge: 0, macsAge: 100)?.layers[.protect], .record,
                       "the Jamf Pro Mac stamp is not the School devices' stamp")
    }
}
