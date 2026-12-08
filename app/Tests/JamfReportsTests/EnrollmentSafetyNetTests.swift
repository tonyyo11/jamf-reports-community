import XCTest
@testable import JamfReports

/// The safety net's join: finding A and the two facts, judged only on same-day inputs and a
/// login known to see every computer.
final class EnrollmentSafetyNetTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_794_000_000)
    private typealias Net = EnrollmentSafetyNet

    private var whole: SiteScopeRecord {
        SiteScopeRecord(scope: .whole, collectedAt: day, profile: "p", computersCompared: true)
    }

    private func mac(_ serial: String, managed: String = "Managed") -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: serial, source: "computers")
        record.serial = serial
        record.managedState = managed
        record.carriesDates = true
        record.checkInDate = day
        return record
    }

    private func device(_ serial: String, model: String = "MacBook Pro (14-inch, 2023)",
                        status: String = "ASSIGNED") -> Net.Device {
        Net.Device(serial: serial, key: HardwareEncryption.serialKey(serial), model: model,
                   profileStatus: status)
    }

    private func devices(_ rows: [Net.Device], instances: Int = 1,
                         asOf: Date? = nil) -> (ServerHealth.FactState, asOf: Date?) {
        (.value(.enrollment(.devices(instances: instances, rows: rows)), stale: nil), asOf ?? day)
    }

    private func scope(_ serials: [String], asOf: Date? = nil)
        -> (ServerHealth.FactState, asOf: Date?) {
        (.value(.enrollment(.scope(Set(serials.compactMap(HardwareEncryption.serialKey)))),
                stale: nil), asOf ?? day)
    }

    private func judge(
        devices: (ServerHealth.FactState, asOf: Date?),
        scope: (ServerHealth.FactState, asOf: Date?)? = nil,
        computersDay: Date? = nil, records: [DeviceInventoryRecord]? = [],
        siteScope: SiteScopeRecord?? = nil
    ) -> Net {
        Net.judge(
            devices: devices, scope: scope ?? self.scope([]), computersDay: computersDay ?? day,
            records: records, siteScope: siteScope ?? whole)
    }

    // MARK: - The rules

    func testFindingAAndBothFacts() {
        let net = judge(
            devices: devices([device("AAA"), device("BBB"), device("CCC"),
                              device("TV1", model: "Apple TV 4K")]),
            scope: scope(["AAA"]),
            records: [mac("AAA"), mac("BBB"), mac("ZZZ")])
        XCTAssertEqual(net.section, .judged)
        XCTAssertEqual(net.noPrestage, .judged)
        XCTAssertEqual(net.noPrestageDevices.map(\.serial), ["BBB"])
        XCTAssertEqual(net.neverEnrolled, 1, "CCC: assigned, no Jamf Pro record")
        XCTAssertEqual(net.notOnADEList, 1, "ZZZ: enrolled, not on the ADE list")
        XCTAssertEqual(net.notMacs, 1)
        XCTAssertEqual(net.noPrestageKeys, ["BBB"])
    }

    func testAPushedRowNotInInventoryCountsAsNeverEnrolledUntilFindingB() {
        let net = judge(devices: devices([device("AAA", status: "PUSHED")]))
        XCTAssertEqual(net.neverEnrolled, 1)
    }

    func testSerialsMatchThroughSerialKeyOnEveryList() {
        let net = judge(
            devices: devices([device(" aaa ")]),
            scope: (.value(.enrollment(.scope(Set(["AAA"]))), stale: nil), day),
            records: [mac("Aaa")])
        XCTAssertEqual(net.noPrestageDevices, [])
        XCTAssertEqual(net.notOnADEList, 0)
        let decoded = Net.decodeScope(["serialsByPrestageId": [" bbb ": "1"]])
        XCTAssertEqual(decoded, .scope(["BBB"]))
    }

    func testABlankOrMinusOnePrestageIDIsNotTheTest() throws {
        let object: [String: Any] = ["instances": 1, "rows": [
            ["serialNumber": "AAA", "model": "Mac mini (2024)", "prestageId": "-1"],
        ]]
        let input = try XCTUnwrap(Net.decodeDevices(object))
        let net = judge(devices: (.value(.enrollment(input), stale: nil), day),
                        scope: scope(["AAA"]), records: [mac("AAA")])
        XCTAssertEqual(net.noPrestageDevices, [], "the scope map holds it")
    }

    func testUnmanagedAndBinaryMissingMacsAreNotFindingA() {
        var missing = mac("BBB", managed: "Unmanaged")
        missing.checkInDate = nil
        let net = judge(
            devices: devices([device("AAA"), device("BBB")]),
            records: [mac("AAA", managed: "Unmanaged"), missing])
        XCTAssertEqual(net.noPrestageDevices, [])
        XCTAssertEqual(net.neverEnrolled, 0, "both are in inventory")
        XCTAssertEqual(net.notOnADEList, 0)
    }

    func testMacRowsAreMacOrIMac() {
        XCTAssertTrue(device("A", model: "MacBook Air (M2, 2022)").isMac)
        XCTAssertTrue(device("A", model: "iMac (24-inch, 2023)").isMac)
        XCTAssertFalse(device("A", model: "iPad Pro (11-inch)").isMac)
        XCTAssertFalse(device("A", model: "").isMac)
    }

    func testOnlyRecordsFromTheComputersSnapshotAreInInventory() {
        var other = mac("AAA")
        other.carriesDates = false
        let net = judge(devices: devices([device("AAA")]), records: [other])
        XCTAssertEqual(net.neverEnrolled, 1)
    }

    // MARK: - Section state, in order

    func testNoInstancesIsItsOwnState() {
        XCTAssertEqual(judge(devices: devices([], instances: 0)).section, .noInstances)
    }

    /// A site-limited login never reads "no instances": the login may not see them.
    func testTheSiteScopeIsJudgedBeforeTheInstanceCount() {
        let limited = SiteScopeRecord(scope: .limited(computers: nil, mobileDevices: nil),
                                      collectedAt: day, profile: "p", computersCompared: true)
        XCTAssertEqual(judge(devices: devices([], instances: 0), siteScope: limited).section,
                       .notJudged("Not judged: this login sees only some sites"))
    }

    /// An inventory that could not be read is not an empty one: nothing is judged, so every
    /// ADE Mac never reads as "assigned, never enrolled".
    func testAnUnreadableInventoryJudgesNothing() {
        let net = judge(devices: devices([device("AAA")]), scope: scope([]), records: nil)
        XCTAssertEqual(net.section, .notJudged("Not judged: inventory could not be read"))
        XCTAssertNil(net.neverEnrolled)
        XCTAssertTrue(net.noPrestageDevices.isEmpty)
    }

    /// A row with no model is a Mac when inventory holds its serial, and stays out of the
    /// Mac rules (counted as not a Mac) when it does not.
    func testABlankModelInInventoryIsAMac() {
        let net = judge(devices: devices([device("AAA", model: ""), device("BBB", model: "")]),
                        scope: scope([]), records: [mac("AAA")])
        XCTAssertEqual(net.noPrestageDevices.map(\.serial), ["AAA"])
        XCTAssertEqual(net.notMacs, 1)
        XCTAssertEqual(net.neverEnrolled, 0)
    }

    func testADeviceListNotCurrentJudgesNothing() {
        let states: [ServerHealth.FactState] = [
            .notPermitted([]), .failed("timed out"), .unreadable, .notConfigured,
            .value(.enrollment(.devices(instances: 1, rows: [])), stale: day),
        ]
        for state in states {
            let net = judge(devices: (state, day), records: [mac("A")])
            guard case .notJudged(let reason) = net.section else {
                return XCTFail("\(state) judged")
            }
            XCTAssertNil(net.neverEnrolled, reason)
        }
        let refused = judge(devices: (.notPermitted([]), nil))
        XCTAssertEqual(refused.section,
                       .notJudged("Not permitted: Read Device Enrollment Program Instances"))
    }

    func testInventoryFromAnotherDayJudgesNothing() {
        let yesterday = day.addingTimeInterval(-86_400)
        let net = judge(devices: devices([device("AAA")]), computersDay: yesterday)
        XCTAssertEqual(net.section, .notJudged(
            "Not judged: inventory is from \(ServerHealth.day(yesterday))"))
        XCTAssertNil(net.neverEnrolled)
    }

    func testSiteScopeGate() {
        func section(_ record: SiteScopeRecord?) -> Net.Section {
            judge(devices: devices([device("AAA")]), siteScope: .some(record)).section
        }
        XCTAssertEqual(section(whole), .judged)
        XCTAssertEqual(section(SiteScopeRecord(scope: .notApplicable, collectedAt: day,
                                               profile: "p")), .judged)
        for refused in [
            nil,
            SiteScopeRecord(scope: .unknown, collectedAt: day, profile: "p"),
            SiteScopeRecord(scope: .limited(computers: nil, mobileDevices: nil),
                            collectedAt: day, profile: "p", computersCompared: true),
            // A `whole` from the mobile side alone, or from a record with no field.
            SiteScopeRecord(scope: .whole, collectedAt: day, profile: "p",
                            computersCompared: false),
            SiteScopeRecord(scope: .whole, collectedAt: day, profile: "p"),
        ] {
            guard case .notJudged = section(refused) else {
                return XCTFail("\(String(describing: refused)) judged")
            }
        }
    }

    // MARK: - One rule's inputs

    func testARefusedScopeLeavesFindingANotPermittedAndJudgesTheFacts() {
        let net = judge(devices: devices([device("AAA"), device("BBB")]),
                        scope: (.notPermitted([]), nil), records: [mac("AAA")])
        XCTAssertEqual(net.noPrestage,
                       .notJudged("Not permitted: Read Computer PreStage Enrollments"))
        XCTAssertEqual(net.neverEnrolled, 1)
        XCTAssertEqual(net.notOnADEList, 0)
    }

    func testAScopeFromAnotherDayLeavesFindingANotJudged() {
        let yesterday = day.addingTimeInterval(-86_400)
        let net = judge(devices: devices([device("AAA")]), scope: scope([], asOf: yesterday),
                        records: [mac("AAA")])
        guard case .notJudged = net.noPrestage else { return XCTFail("judged") }
        XCTAssertEqual(net.noPrestageDevices, [])
    }

    // MARK: - Loading and words

    func testFixtureDatesParse() {
        XCTAssertNotNil(ISO8601Time.parse("2027-03-15T10:00:00-05:00"))
    }

    func testListCapAndSentence() {
        var net = Net(section: .judged)
        net.noPrestage = .judged
        net.noPrestageDevices = (1...12).map { device(String(format: "S%02d", $0)) }
        XCTAssertEqual(net.noPrestageSerialsLine?.hasSuffix("(10 of 12)"), true)
        XCTAssertEqual(net.attentionSentence, "12 enrolled Macs are in no prestage, so a wipe "
            + "will not bring them back under management.")
        net.noPrestageDevices = [device("S01")]
        XCTAssertEqual(net.attentionSentence, "1 enrolled Mac is in no prestage, so a wipe "
            + "will not bring it back under management.")
        net.noPrestageDevices = []
        XCTAssertNil(net.attentionSentence)
    }

    func testStampsRoundTrip() throws {
        let stamps = Net.Stamps(devices: day, scope: nil, computers: day)
        XCTAssertEqual(Net.Stamps(json: try XCTUnwrap(stamps.json)), stamps)
    }

    func testANeverCollectedListHasNoSection() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-Net-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }
        XCTAssertNil(Net.load(dataDir: dataDir, records: [], maxCacheAgeHours: nil))
    }
}
