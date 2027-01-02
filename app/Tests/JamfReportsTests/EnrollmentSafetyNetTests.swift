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
                        status: String = "ASSIGNED", pushed: Date? = nil) -> Net.Device {
        Net.Device(serial: serial, key: HardwareEncryption.serialKey(serial), model: model,
                   profileStatus: status, pushTime: pushed)
    }

    /// `days` calendar days before `day`, at noon.
    private func daysBefore(_ days: Int) -> Date {
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
        return calendar.date(byAdding: .day, value: -days, to: noon) ?? noon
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

    // MARK: - Finding B

    /// 30 calendar days inclusive: a push 29 or 30 days before the list's day is finding B,
    /// one 31 days before is assigned, never enrolled.
    func testFindingBIsAPushWithinThirtyCalendarDays() {
        let net = judge(devices: devices([
            device("D29", status: "PUSHED", pushed: daysBefore(29)),
            device("D30", status: "PUSHED", pushed: daysBefore(30)),
            device("D31", status: "PUSHED", pushed: daysBefore(31)),
        ]), computersDay: day.addingTimeInterval(3600))
        XCTAssertEqual(net.setupStartedDevices.map(\.serial), ["D29", "D30"])
        XCTAssertEqual(net.neverEnrolled, 1)
        XCTAssertEqual(net.setupStartedSerialsLine, "D29, D30")
    }

    /// An inventory collected before the push may predate the Mac's enrollment: the row is
    /// neither finding B nor never enrolled.
    func testAnInventoryOlderThanThePushLeavesTheRowUnjudged() {
        let net = judge(devices: devices([device("AAA", status: "PUSHED", pushed: day)]),
                        computersDay: day.addingTimeInterval(-60))
        XCTAssertEqual(net.section, .judged)
        XCTAssertTrue(net.setupStartedDevices.isEmpty)
        XCTAssertEqual(net.neverEnrolled, 0)
    }

    /// A Mac pushed less than an hour before the inventory was saved is not judged: it is in no
    /// list and no count.
    func testAPushLessThanAnHourBeforeTheInventoryIsNotJudged() {
        func net(_ seconds: TimeInterval) -> Net {
            judge(devices: devices(
                [device("AAA", status: "PUSHED", pushed: day.addingTimeInterval(-seconds))]))
        }
        for seconds in [0.0, 60, 300, 3_599] {
            XCTAssertEqual(net(seconds).section, .judged)
            XCTAssertTrue(net(seconds).setupStartedDevices.isEmpty, "\(seconds)")
            XCTAssertEqual(net(seconds).neverEnrolled, 0, "\(seconds)")
        }
        XCTAssertEqual(net(3_600).setupStartedDevices.map(\.serial), ["AAA"])
    }

    func testOnlyAPushedRowWithAPushTimeIsFindingB() {
        var rows = ["EMPTY", "ASSIGNED", "REMOVED", "pushed"].map {
            device("S-\($0)", status: $0, pushed: daysBefore(2))
        }
        rows.append(device("S-NOTIME", status: "PUSHED", pushed: nil))
        let net = judge(devices: devices(rows), computersDay: day.addingTimeInterval(3600))
        XCTAssertTrue(net.setupStartedDevices.isEmpty)
        XCTAssertEqual(net.neverEnrolled, 5, "every other status and a missing time")
    }

    func testAPushedMacInInventoryIsNotFindingB() {
        let net = judge(devices: devices([device("AAA", status: "PUSHED", pushed: daysBefore(1))]),
                        computersDay: day.addingTimeInterval(3600), records: [mac("AAA")])
        XCTAssertTrue(net.setupStartedDevices.isEmpty)
        XCTAssertEqual(net.neverEnrolled, 0)
    }

    /// The captured shape decodes: a push time with a UTC offset parses, null and a value that
    /// is not a date read as no push time (counted as assigned, never enrolled).
    func testThePushedFixtureDecodes() throws {
        let payload = try Data(contentsOf: TestFixtures.dir("server-health/ade-devices-pushed.json"))
        let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let merged = try JSONSerialization.data(
            withJSONObject: ["instances": 1, "results": answer["results"] ?? []])
        let reduced = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: ReportEngine.adeDevicesKind, payload: merged))
        let object = try JSONSerialization.jsonObject(with: reduced)
        guard case .devices(_, let rows)? = Net.decodeDevices(object) else {
            return XCTFail("not decoded")
        }
        XCTAssertEqual(rows.map(\.profileStatus), ["PUSHED", "PUSHED", "ASSIGNED", "REMOVED"])
        XCTAssertEqual(rows[0].pushTime, ISO8601Time.parse("2027-03-10T14:45:00-05:00"))
        XCTAssertNotNil(rows[0].pushTime)
        XCTAssertNil(rows[2].pushTime, "null")
        let odd = try JSONSerialization.jsonObject(with: Data(
            #"{"instances":1,"rows":[{"serialNumber":"X","profileStatus":"PUSHED","profilePushTime":"soon"}]}"#.utf8))
        guard case .devices(_, let oddRows)? = Net.decodeDevices(odd) else {
            return XCTFail("not decoded")
        }
        XCTAssertNil(oddRows.first?.pushTime)
    }

    func testFindingBSentence() {
        var net = Net(section: .judged)
        net.setupStartedDevices = [device("S01")]
        XCTAssertEqual(net.setupStartedSentence, "1 Mac started setup in the last 30 days and "
            + "Jamf Pro has no record of it (enrollment did not finish, or the record was deleted).")
        net.setupStartedDevices = [device("S01"), device("S02")]
        XCTAssertEqual(net.setupStartedSentence, "2 Macs started setup in the last 30 days and "
            + "Jamf Pro has no record of them (enrollment did not finish, or the record was "
            + "deleted).")
        net.setupStartedDevices = []
        XCTAssertNil(net.setupStartedSentence)
        net.setupStartedDevices = [device("S01")]
        net.section = .noInstances
        XCTAssertNil(net.setupStartedSentence)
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

    func testTheReasonTellsAScopeNeverCollectedFromOneNotRead() {
        for (state, words) in [
            (ServerHealth.FactState.notCollected, "is not collected"),
            (.unreadable, "could not be read")
        ] {
            let net = judge(devices: devices([device("AAA")]), scope: (state, nil),
                            records: [mac("AAA")])
            XCTAssertEqual(net.noPrestage,
                           .notJudged("Not judged: Computer prestage scope \(words)"))
        }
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

    func testANeverCollectedListHasNoSection() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-Net-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }
        XCTAssertNil(Net.load(
            dataDir: dataDir, inventory: .init(records: [], day: nil), maxCacheAgeHours: nil))
    }

    /// A data folder with the device list of 2026-12-19 and a `computers/` file of 2026-12-18, and
    /// `extra` (below the data folder) as a file that arrived after the rows were read.
    private func netFolder(extra: String? = nil) throws -> URL {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-Net-\(UUID().uuidString)", isDirectory: true)
        func put(_ relative: String, _ json: String) throws {
            let url = dataDir.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: url)
        }
        let ade = ReportEngine.adeDevicesKind
        try put("\(ade)/\(ade)_20261219T100000.json", #"{"instances":1,"rows":[]}"#)
        try put("computers/computers_20261218T100000.json", "[]")
        if let extra { try put(extra, "[]") }
        try SiteScopeRecord(scope: .notApplicable, collectedAt: Date(), profile: "p")
            .save(stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        return dataDir
    }

    private func at(_ day: Int, hour: Int) throws -> Date {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour) = (2026, 12, day, hour)
        return try XCTUnwrap(Calendar.current.date(from: parts))
    }

    /// The net dates the inventory by the day it was handed with its rows, and picks no file of
    /// its own: a `computers-list` file of the device list's day that arrived after the rows
    /// were read does not make older rows look current.
    func testTheNetDatesTheInventoryByItsRowsNotByAFileThatArrivedSince() throws {
        let dataDir = try netFolder(extra: "computers-list/computers-list_20261219T100000.json")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let rowsDay = try at(18, hour: 10)
        let net = try XCTUnwrap(Net.load(
            dataDir: dataDir, inventory: .init(records: [], day: rowsDay),
            maxCacheAgeHours: nil, now: try at(19, hour: 18)))
        XCTAssertEqual(net.stamps.computers, rowsDay)
        XCTAssertEqual(net.sectionNote?.hasPrefix("Not judged: inventory is from"), true,
                       "rows of the 18th against a list of the 19th: not judged")
    }

    /// Rows with no day are dated by nothing, so the section never judges them.
    func testRowsHandedOverWithNoDayAreDatedByNothing() throws {
        let dataDir = try netFolder(extra: "computers-list/computers-list_20261219T100000.json")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let net = try XCTUnwrap(Net.load(
            dataDir: dataDir, inventory: .init(records: [], day: nil),
            maxCacheAgeHours: nil, now: try at(19, hour: 18)))
        XCTAssertNil(net.stamps.computers)
    }

    /// A reader of the net's own would be a second pick of the folder.
    func testTheNetSourceNamesNoSnapshotPicker() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Models/EnrollmentSafetyNet.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(source.contains("newestSnapshot("))
    }

    /// The HTML report dates the inventory by the file its computers rows came from: the newest
    /// across the spellings, here a `computers-list` file of the device list's day.
    func testTheHtmlReportDatesTheInventoryByTheFileItReadAcrossSpellings() throws {
        let dataDir = try netFolder(extra: "computers-list/computers-list_20261219T100000.json")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        var report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        report.now = try at(19, hour: 18)
        let inputs = report.loadInputs(for: [.needsAttention])
        let day = try XCTUnwrap(inputs.safetyNet?.stamps.computers)
        XCTAssertTrue(Calendar.current.isDate(day, inSameDayAs: try at(19, hour: 10)))
        XCTAssertNil(inputs.safetyNet?.sectionNote, "the rows and the list are of one day: judged")
    }

    /// A computers file the inventory could not read leaves rows from another source, which no
    /// computers file described: the card does not judge the net on them, whatever day the
    /// unreadable file carries.
    func testTheManagementCardDoesNotJudgeTheNetOnRowsAComputersFileDidNotGive() throws {
        let dataDir = try netFolder(extra: "computers/computers_20261219T100000.json")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        var inventory = DeviceInventorySnapshot.empty
        inventory.devices = [mac("S01")]
        inventory.computersDate = try at(19, hour: 10)
        inventory.unreadable = ["computers": "the file is too large"]
        let card = try XCTUnwrap(ManagementCard.load(
            dataDir: dataDir, inventory: inventory, warningDays: 30, diskLevels: .defaults,
            hasJamfPro: true, now: try at(19, hour: 18)))
        XCTAssertEqual(card.safetyNet?.sectionNote, "Not judged: inventory could not be read")
    }

    /// The Management card dates the inventory by the `computers` file its inventory was built
    /// from, not by a newer one that arrived since.
    func testTheManagementCardDatesTheInventoryByTheFileItsInventoryCameFrom() throws {
        let dataDir = try netFolder(extra: "computers/computers_20261219T100000.json")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        var inventory = DeviceInventorySnapshot.empty
        inventory.devices = [mac("S01")]
        inventory.computersDate = try at(18, hour: 10)
        let card = try XCTUnwrap(ManagementCard.load(
            dataDir: dataDir, inventory: inventory, warningDays: 30, diskLevels: .defaults,
            hasJamfPro: true, now: try at(19, hour: 18)))
        XCTAssertEqual(card.safetyNet?.stamps.computers, inventory.computersDate)
        XCTAssertEqual(card.safetyNet?.sectionNote?.hasPrefix("Not judged: inventory is from"),
                       true, "rows of the 18th, a list of the 19th")
    }
}
