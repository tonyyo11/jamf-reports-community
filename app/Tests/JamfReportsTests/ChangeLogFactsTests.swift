import XCTest
@testable import JamfReports

/// The change log reads one day of a source's device facts (change log step 4). Rows come from
/// the captured jamf-cli files in `Fixtures/jamf-cli-data`, copied under dated names into a temp
/// folder, with one value changed in a copy where a test needs it. School rows are
/// `SchoolRows`. The lookup rows (`{id, name}`) are written by the tests: the captured
/// `departments` and `buildings` files hold `null`.
final class ChangeLogFactsTests: XCTestCase {

    private var dataDir: URL!
    private let dayOne = "2026-12-10"
    private let dayTwo = "2026-12-11"
    private let stampOne = "20261210T060000"
    private let stampTwo = "20261211T060000"

    override func setUpWithError() throws {
        // Resolved, so a snapshot's path and the folder `read` confines it to agree.
        dataDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-changelog-facts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        dataDir = dataDir.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dataDir)
    }

    // MARK: - Helpers

    private var fixtures: URL { TestFixtures.dir("jamf-cli-data") }

    /// `<dataDir>/<kind>/<kind>_<stamp>.json`.
    @discardableResult
    private func place(_ data: Data, kind: String, stamp: String) throws -> URL {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(kind)_\(stamp).json")
        try data.write(to: file)
        return file
    }

    private func fixtureData(_ relative: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent(relative))
    }

    /// A captured file's rows with `edit` applied to the row list, written under a dated name.
    @discardableResult
    private func place(
        fixture relative: String, kind: String, stamp: String,
        edit: (inout [[String: Any]]) -> Void = { _ in }
    ) throws -> URL {
        guard var rows = try JSONSerialization.jsonObject(
            with: fixtureData(relative)) as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        edit(&rows)
        return try place(
            JSONSerialization.data(withJSONObject: rows), kind: kind, stamp: stamp)
    }

    /// An empty compliance file, for a Mac test that is not about compliance.
    @discardableResult
    private func placeEmptyCompliance(stamp: String) throws -> URL {
        try place(Data("[]".utf8), kind: "device-compliance", stamp: stamp)
    }

    private func stamp(of file: URL) throws -> Date {
        try XCTUnwrap(CloudStorage.trustedSnapshotTimestamp(of: file))
    }

    private func facts(
        _ source: DeviceSource, _ files: DayFiles, day: String, limit: Int? = nil
    ) throws -> Result<DayFacts, NotComparedWhy> {
        ChangeLogFacts.dayFacts(
            source, files: files, dataDir: dataDir, inputs: DayInputs(day: day, dataDir: dataDir),
            policy: .default, snapshotDate: try stamp(of: files.file), limitOverride: limit)
    }

    private func macDay(
        edit: (inout [[String: Any]]) -> Void = { _ in },
        fixture: String = "computers-macos27/computers-macos27.json",
        limit: Int? = nil
    ) throws -> Result<DayFacts, NotComparedWhy> {
        let computers = try place(fixture: fixture, kind: "computers", stamp: stampTwo, edit: edit)
        let compliance = try placeEmptyCompliance(stamp: stampTwo)
        return try facts(
            .jamfProComputer, DayFiles(file: computers, complianceFile: compliance), day: dayTwo,
            limit: limit)
    }

    private func success(
        _ result: Result<DayFacts, NotComparedWhy>, file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> DayFacts {
        switch result {
        case .success(let facts): return facts
        case .failure(let why):
            XCTFail("expected a day, got \(why)", file: file, line: line)
            throw CocoaError(.fileReadUnknown)
        }
    }

    private func assertUnreadable(
        _ result: Result<DayFacts, NotComparedWhy>, _ reason: ComputerChanges.UnreadableReason,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .failure(.unreadable(let failure)) = result else {
            return XCTFail("expected an unreadable day, got \(result)", file: file, line: line)
        }
        XCTAssertEqual(failure.reason, reason, file: file, line: line)
    }

    private let udid31 = "udid:00008112-fixture00000031"

    // MARK: - Mac day

    func testMacDayReadsEveryLoggedFactAndNothingElse() throws {
        let day = try success(macDay())
        let device = try XCTUnwrap(day.devices[udid31])
        XCTAssertEqual(device[.name], "Lab-Mac-31")
        XCTAssertEqual(device[.os], "27.3")
        XCTAssertEqual(device[.user], "user31")
        XCTAssertEqual(device[.managed], "on")
        XCTAssertEqual(device[.supervised], "on")
        // The captured VM row answers FileVault "NOT_APPLICABLE": not a reading, so no fact.
        XCTAssertNil(device[.fileVault])
        XCTAssertEqual(device[.sip], "on")
        XCTAssertEqual(device[.firewall], "on")
        XCTAssertEqual(device[.gatekeeper], "on")
        XCTAssertEqual(device[.bootstrapToken], "on")
        // No contact date, address, model, serial or version: they are not logged, and a device
        // in no site (Jamf's "None") has no site fact.
        XCTAssertEqual(Set(device.keys), [
            .name, .os, .user, .managed, .supervised, .sip, .firewall, .gatekeeper,
            .bootstrapToken,
        ])
        XCTAssertEqual(day.serverIDs[udid31], "31")
        guard case .mac(let inputs, let binaryMissing) = day.staleInputs[udid31] else {
            return XCTFail("a Mac day keeps the Mac's dates")
        }
        XCTAssertNotNil(inputs.checkIn)
        XCTAssertFalse(binaryMissing)
        XCTAssertEqual(day.keyKinds, ["udid": 1])
        XCTAssertEqual(day.day, dayTwo)
        XCTAssertEqual(day.file, "computers_\(stampTwo).json")
        XCTAssertEqual(day.complianceFile, "device-compliance_\(stampTwo).json")
    }

    func testAbsentValuesAreMissingNotEmpty() throws {
        // The captured list rows carry a name, a serial and, for two of them, the controls; the
        // third carries neither, so every control and the user, OS and groups are absent.
        let day = try success(macDay(fixture: "computers-list/computers-list.json"))
        let full = try XCTUnwrap(day.devices["id:jamfProComputer:101"])
        XCTAssertEqual(full[.fileVault], "on")
        XCTAssertEqual(full[.sip], "on")
        XCTAssertEqual(full[.firewall], "on")
        XCTAssertEqual(full[.bootstrapToken], "on")
        XCTAssertEqual(day.devices["id:jamfProComputer:102"]?[.fileVault], "off")
        let bare = try XCTUnwrap(day.devices["id:jamfProComputer:103"])
        XCTAssertEqual(bare, [.name: "Lab-Mac-03"])
    }

    func testOSVersionWithTrailingZeroNormalises() throws {
        let day = try success(macDay(edit: { rows in
            var row = rows[0]
            var system = row["operatingSystem"] as? [String: Any] ?? [:]
            system["version"] = "26.7.0"
            row["operatingSystem"] = system
            rows[0] = row
        }))
        XCTAssertEqual(day.devices[udid31]?[.os], "26.7")
    }

    func testRepeatedKeyLeavesOutBothRows() throws {
        let day = try success(macDay(
            edit: { rows in rows[1]["udid"] = rows[0]["udid"] },
            fixture: "computers-v4/computers-v4.json"))
        let repeated = "udid:2c32f42d-bac5-44b0-82b1-efbeaaf1f34f"
        XCTAssertEqual(day.repeatedKeys, [repeated])
        XCTAssertNil(day.devices[repeated])
        XCTAssertNotNil(day.devices["udid:bdc27fc0-a67f-40d4-a927-3e1d1cd2705c"])
        XCTAssertNil(day.serverIDs[repeated])
        XCTAssertNil(day.staleInputs[repeated])
        XCTAssertEqual(day.keyKinds["udid"], 2)
    }

    func testPositionalAndNameKeysAreLeftOutAndCounted() throws {
        // A row with no ID, UDID or serial is known only by its name: no two days can say it is
        // one Mac.
        let day = try success(macDay(
            edit: { rows in
                rows[2]["general"] = ["name": "Lab-Mac-03"]
                rows[2]["hardware"] = [String: Any]()
            },
            fixture: "computers-list/computers-list.json"))
        XCTAssertEqual(day.repeatedKeys, ["id:jamfProComputer:name:lab-mac-03"])
        XCTAssertNil(day.devices["id:jamfProComputer:name:lab-mac-03"])
        XCTAssertEqual(day.devices.count, 2)
        XCTAssertEqual(day.keyKinds["id"], 3)
    }

    func testIsPositionalNamesTheFiveForms() {
        XCTAssertTrue(ChangeLogFacts.isPositional("id:jamfSchool:row-4", .jamfSchool))
        XCTAssertTrue(ChangeLogFacts.isPositional("id:jamfProComputer:name:x", .jamfProComputer))
        XCTAssertTrue(ChangeLogFacts.isPositional(
            "id:jamfProComputer:device:unknown", .jamfProComputer))
        XCTAssertTrue(ChangeLogFacts.isPositional("id:jamfProMobile:", .jamfProMobile))
        XCTAssertTrue(ChangeLogFacts.isPositional(
            "id:jamfProComputer:serial:abc#2", .jamfProComputer))
        XCTAssertFalse(ChangeLogFacts.isPositional("id:jamfProComputer:102", .jamfProComputer))
        XCTAssertFalse(ChangeLogFacts.isPositional("udid:abc", .jamfProComputer))
    }

    func testOversizeFileGivesTooLarge() throws {
        assertUnreadable(try macDay(limit: 64), .tooLarge)
    }

    func testUndecodableFileGivesUndecodable() throws {
        let computers = try place(Data("not json".utf8), kind: "computers", stamp: stampTwo)
        let compliance = try placeEmptyCompliance(stamp: stampTwo)
        assertUnreadable(
            try facts(.jamfProComputer, DayFiles(file: computers, complianceFile: compliance),
                      day: dayTwo),
            .undecodable)
    }

    func testObjectWithNoRowListIsUndecodableNotAnEmptyDay() throws {
        let computers = try place(Data(#"{"count": 3}"#.utf8), kind: "computers", stamp: stampTwo)
        let compliance = try placeEmptyCompliance(stamp: stampTwo)
        assertUnreadable(
            try facts(.jamfProComputer, DayFiles(file: computers, complianceFile: compliance),
                      day: dayTwo),
            .undecodable)
    }

    func testSymlinkedFileIsRefused() throws {
        let real = try place(
            fixture: "computers-macos27/computers-macos27.json", kind: "computers-real",
            stamp: stampTwo)
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("computers_\(stampTwo).json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let compliance = try placeEmptyCompliance(stamp: stampTwo)
        assertUnreadable(
            try facts(.jamfProComputer, DayFiles(file: link, complianceFile: compliance),
                      day: dayTwo),
            .readError)
    }

    // MARK: - Lookups

    private func departmentID(_ rows: inout [[String: Any]]) {
        var row = rows[0]
        var place = row["userAndLocation"] as? [String: Any] ?? [:]
        place["departmentId"] = "5"
        row["userAndLocation"] = place
        rows[0] = row
    }

    func testNoSameDayDepartmentFileGivesNoDepartmentFact() throws {
        // Day one has the lookup; day two has none of its own, so it never reads day one's.
        let names = Data(#"[{"id": "5", "name": "Sales"}]"#.utf8)
        try place(names, kind: "departments", stamp: stampOne)
        let withoutOwn = try success(macDay(edit: { departmentID(&$0) }))
        XCTAssertNil(withoutOwn.devices[udid31]?[.department])
        XCTAssertEqual(withoutOwn.lookupUnread, 0)

        try place(names, kind: "departments", stamp: stampTwo)
        let sameDay = try success(macDay(edit: { departmentID(&$0) }))
        XCTAssertEqual(sameDay.devices[udid31]?[.department], "Sales")
        XCTAssertEqual(sameDay.lookupUnread, 0)
    }

    func testUnreadableDepartmentsFileCountsLookupUnread() throws {
        try place(Data("not json".utf8), kind: "departments", stamp: stampTwo)
        try place(Data("not json".utf8), kind: "buildings", stamp: stampTwo)
        let day = try success(macDay(edit: { departmentID(&$0) }))
        XCTAssertNil(day.devices[udid31]?[.department])
        XCTAssertEqual(day.lookupUnread, 2)
    }

    func testCapturedNullLookupIsEmptyNotUnread() throws {
        // jamf-cli writes `null` for a list with no rows (the captured `departments` file).
        try place(fixtureData("departments/departments_2026-04-13T121846827990.json"),
                  kind: "departments", stamp: stampTwo)
        let day = try success(macDay(edit: { departmentID(&$0) }))
        XCTAssertEqual(day.lookupUnread, 0)
    }

    func testDayInputsPicksOnlyTheDaysOwnFiles() throws {
        let one = try place(Data("[]".utf8), kind: "departments", stamp: stampOne)
        try place(Data("[]".utf8), kind: "departments", stamp: "20261211T070000")
        let later = try place(Data("[]".utf8), kind: "departments", stamp: "20261211T080000")
        XCTAssertEqual(DayInputs(day: dayOne, dataDir: dataDir).departments?.lastPathComponent,
                       one.lastPathComponent)
        XCTAssertEqual(DayInputs(day: dayTwo, dataDir: dataDir).departments?.lastPathComponent,
                       later.lastPathComponent)
        XCTAssertNil(DayInputs(day: "2026-12-12", dataDir: dataDir).departments)
        XCTAssertNil(DayInputs(day: dayTwo, dataDir: dataDir).buildings)
    }

    // MARK: - Mobile day

    private let richDevices = "mobile-device-inventory-details/mobile-device-inventory-details.json"
    private let lightDevices = "mobile-devices-list/mobile-devices-list.json"

    private func mobileFiles(day: String) throws -> DayFiles {
        guard case .success(let files) = ChangeLogFacts.dayFiles(
            .jamfProMobile, day: day, dataDir: dataDir, maxCacheAgeHours: 168) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return files
    }

    func testRichMobileDayReadsFactsAndKeepsBothFileNames() throws {
        try place(fixture: richDevices, kind: "mobile-device-inventory-details", stamp: stampTwo)
        try place(fixture: lightDevices, kind: "mobile-devices-list", stamp: stampTwo)
        let files = try mobileFiles(day: dayTwo)
        let day = try success(facts(.jamfProMobile, files, day: dayTwo))
        XCTAssertEqual(day.file, "mobile-device-inventory-details_\(stampTwo).json")
        XCTAssertEqual(day.complianceFile, "mobile-devices-list_\(stampTwo).json")
        let device = try XCTUnwrap(day.devices["udid:ca44fe0860a311e490b812df261f2c7e"])
        XCTAssertEqual(device[.name], "Device 83")
        XCTAssertEqual(device[.os], "7.1.2")
        XCTAssertEqual(device[.managed], "on")
        XCTAssertEqual(device[.supervised], "off")
        XCTAssertNil(device[.passcode], "the captured row carries no security section")
        XCTAssertEqual(day.serverIDs["udid:ca44fe0860a311e490b812df261f2c7e"], "1")
        XCTAssertEqual(day.keyKinds["udid"].map { $0 > 0 }, true)
        guard case .mobile = day.staleInputs["udid:ca44fe0860a311e490b812df261f2c7e"] else {
            return XCTFail("a mobile day keeps the device's last seen")
        }
    }

    func testRichRowsInTheListFileAreComparedNotReadAsLightList() throws {
        try place(fixture: richDevices, kind: "mobile-devices-list", stamp: stampTwo)
        let files = try mobileFiles(day: dayTwo)
        XCTAssertNil(files.complianceFile)
        let day = try success(facts(.jamfProMobile, files, day: dayTwo))
        XCTAssertNotNil(day.devices["udid:ca44fe0860a311e490b812df261f2c7e"])
    }

    func testMobileDayWithNoInventoryRowsIsLightList() throws {
        try place(fixture: lightDevices, kind: "mobile-devices-list", stamp: stampTwo)
        let result = try facts(.jamfProMobile, mobileFiles(day: dayTwo), day: dayTwo)
        guard case .failure(.lightList) = result else {
            return XCTFail("expected lightList, got \(result)")
        }
        XCTAssertEqual(NotComparedWhy.lightList.why, "lightList")
    }

    /// A list neither reader can use is unreadable, not "only the short list was collected".
    func testAMobileListNeitherReaderUsesIsNotReadAsTheShortList() throws {
        let typed = #"[{"id":1,"deviceType":"iOS"},{"id":"2","name":"B","deviceType":"iOS"}]"#
        try place(Data(typed.utf8), kind: "mobile-devices-list", stamp: stampTwo)
        assertUnreadable(
            try facts(.jamfProMobile, mobileFiles(day: dayTwo), day: dayTwo), .undecodable)
    }

    func testUnreadableMobileInventoryFileGivesItsFailureNotAListComparison() throws {
        try place(Data("not json".utf8), kind: "mobile-device-inventory-details", stamp: stampTwo)
        try place(fixture: lightDevices, kind: "mobile-devices-list", stamp: stampTwo)
        assertUnreadable(
            try facts(.jamfProMobile, mobileFiles(day: dayTwo), day: dayTwo), .undecodable)
    }

    func testUnreadableMobileListFileGivesItsFailureNotAnInventoryComparison() throws {
        try place(fixture: richDevices, kind: "mobile-device-inventory-details", stamp: stampTwo)
        try place(Data("not json".utf8), kind: "mobile-devices-list", stamp: stampTwo)
        assertUnreadable(
            try facts(.jamfProMobile, mobileFiles(day: dayTwo), day: dayTwo), .undecodable)
    }

    // MARK: - School day

    func testSchoolDayReadsNameOSManagedSupervisedLocation() throws {
        try SchoolRows.write(
            [SchoolRows.device(1),
             SchoolRows.device(2, ["isSupervised": false, "os": "iPadOS 27.1.0"])],
            kind: "school-devices", into: dataDir, stamp: stampTwo)
        // ADE row 1 sits at location 101, which `school-locations` names.
        try SchoolRows.write(
            [SchoolRows.row("school-dep-devices", 1)], kind: "school-dep-devices", into: dataDir,
            stamp: stampTwo)
        try SchoolRows.write(
            [SchoolRows.row("school-locations", 101)], kind: "school-locations", into: dataDir,
            stamp: stampTwo)
        let files = try XCTUnwrap(
            try? ChangeLogFacts.dayFiles(
                .jamfSchool, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168).get())
        let day = try success(facts(.jamfSchool, files, day: dayTwo))
        let first = try XCTUnwrap(day.devices["serial:school-serial-001"])
        XCTAssertEqual(first[.name], "School Device 001")
        XCTAssertEqual(first[.os], "27.0.1")
        XCTAssertEqual(first[.managed], "on")
        XCTAssertEqual(first[.supervised], "on")
        XCTAssertEqual(first[.location], "School Location 101")
        XCTAssertEqual(day.devices["serial:school-serial-002"]?[.supervised], "off")
        // Only the Mac merge normalises an OS; the School and mobile rows come through as read.
        XCTAssertEqual(day.devices["serial:school-serial-002"]?[.os], "27.1")
        XCTAssertNil(day.devices["serial:school-serial-002"]?[.location])
        XCTAssertNil(first[.user], "School's user is not collected")
        XCTAssertEqual(day.serverIDs["serial:school-serial-001"], "SCHOOL-UDID-001")
        XCTAssertEqual(day.keyKinds, ["serial": 2])
        XCTAssertEqual(day.lookupUnread, 0)
        guard case .school(let seen) = day.staleInputs["serial:school-serial-001"] else {
            return XCTFail("a School day keeps the last check-in")
        }
        XCTAssertNotNil(seen)
    }

    private func schoolDay(
        devicesFile contents: String
    ) throws -> Result<DayFacts, NotComparedWhy> {
        try place(Data(contents.utf8), kind: "school-devices", stamp: stampTwo)
        let files = try XCTUnwrap(
            try? ChangeLogFacts.dayFiles(
                .jamfSchool, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168).get())
        return try facts(.jamfSchool, files, day: dayTwo)
    }

    /// A computers file that holds no Macs is the day's whole Mac list: a compliance row naming a
    /// Mac does not put it back (the Devices card still shows such a Mac; the change log compares
    /// days). jamf-cli prints `[]` for no Macs, so a `null` computers file is not that day: it is
    /// unreadable, and the change log does not store a day on which every Mac left.
    func testAnEmptyComputersFileIsADayWithNoMacsWhateverComplianceNames() throws {
        let compliance = try place(
            Data(#"[{"id":"9","name":"Mac-9","serial":"SER9","managed":true}]"#.utf8),
            kind: "device-compliance", stamp: stampTwo)
        let empty = try place(Data("[]".utf8), kind: "computers", stamp: stampTwo)
        let day = try success(facts(
            .jamfProComputer, DayFiles(file: empty, complianceFile: compliance), day: dayTwo))
        XCTAssertTrue(day.devices.isEmpty)
        let null = try place(Data("null".utf8), kind: "computers", stamp: stampTwo)
        assertUnreadable(
            try facts(.jamfProComputer, DayFiles(file: null, complianceFile: compliance),
                      day: dayTwo),
            .undecodable)
    }

    /// The day's Macs are the ones the computers file lists, as the management readers and the
    /// drift count them: a Mac only the compliance list names is not a Mac of the day, so a day
    /// with one listed Mac and three compliance-only ones holds that one (it used to hold four,
    /// of a different identifier kind, which read as three left and three joined).
    func testComplianceRowsNamingOtherMacsAddNoMacToTheDay() throws {
        let computers = try place(
            Data(#"[{"id":"1","name":"Mac-1","serial":"SER1","managed":true}]"#.utf8),
            kind: "computers", stamp: stampTwo)
        let compliance = try place(
            Data(#"""
            [{"id":"1","name":"Mac-1","serial":"SER1","managed":true},
             {"id":"7","name":"Mac-7","managed":true},
             {"id":"8","name":"Mac-8","managed":true},
             {"id":"9","name":"Mac-9","managed":true}]
            """#.utf8),
            kind: "device-compliance", stamp: stampTwo)
        let day = try success(facts(
            .jamfProComputer, DayFiles(file: computers, complianceFile: compliance), day: dayTwo))
        XCTAssertEqual(day.devices.keys.sorted(), ["id:jamfProComputer:1"])
    }

    /// jamf-cli prints an empty list as `null`, which the Devices list reads as no devices: the
    /// change log's day reads the same file the same way, not as unreadable.
    func testASchoolDevicesFileOfNullIsADayWithNoDevices() throws {
        for contents in ["null", " null\n", "[]"] {
            let day = try success(schoolDay(devicesFile: contents))
            XCTAssertTrue(day.devices.isEmpty, contents)
            XCTAssertEqual(day.lookupUnread, 0, contents)
        }
    }

    /// A scalar or text is no list: it stays unreadable, as before `null` was read.
    func testASchoolDevicesFileThatIsNoListIsStillUnreadable() throws {
        for contents in ["7", "\"null\"", "true", "nul"] {
            guard case .failure(.unreadable) = try schoolDay(devicesFile: contents) else {
                return XCTFail("expected an unreadable day for \(contents)")
            }
        }
    }

    /// A School day reads its devices file and both lookups through the one School list reader
    /// (`SchoolFleetService.listRows`): a bare list or a `results` envelope, and nothing else, so
    /// a `data`, `devices` or `items` object is as unreadable here as on the Devices list.
    func testASchoolDaysFilesReadThroughTheOneSchoolListReader() throws {
        let rows = SchoolRows.json([SchoolRows.device(1)])
        for contents in [rows, #"{"results":\#(rows)}"#] {
            XCTAssertEqual(try success(schoolDay(devicesFile: contents)).devices.count, 1, contents)
        }
        for key in ["data", "devices", "items", "nodes"] {
            let contents = #"{"\#(key)":\#(rows)}"#
            guard case .failure(.unreadable) = try schoolDay(devicesFile: contents) else {
                return XCTFail("expected an unreadable day for \(contents)")
            }
        }
        let location = SchoolRows.json([SchoolRows.row("school-locations", 101)])
        for kind in ["school-locations", "school-dep-devices"] {
            try place(Data(rows.utf8), kind: "school-devices", stamp: stampTwo)
            if kind == "school-locations" {
                // The ADE row at location 101 is what names the device's location.
                try SchoolRows.write(
                    [SchoolRows.row("school-dep-devices", 1)], kind: "school-dep-devices",
                    into: dataDir, stamp: stampTwo)
            }
            for (contents, unread) in [(location, 0), (#"{"results":\#(location)}"#, 0),
                                       (#"{"data":\#(location)}"#, 1)] {
                try place(Data(contents.utf8), kind: kind, stamp: stampTwo)
                let files = try XCTUnwrap(try? ChangeLogFacts.dayFiles(
                    .jamfSchool, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168).get())
                let day = try success(facts(.jamfSchool, files, day: dayTwo))
                XCTAssertEqual(day.lookupUnread, unread, "\(kind) \(contents)")
                if kind == "school-locations" {
                    // Read rows name the device's location; unread rows leave it out.
                    XCTAssertEqual(
                        day.devices["serial:school-serial-001"]?[.location],
                        unread == 0 ? "School Location 101" : nil, "\(kind) \(contents)")
                }
            }
            try FileManager.default.removeItem(at: dataDir.appendingPathComponent(kind))
        }
    }

    /// The one reader of a snapshot's shape: `null` is an empty list, an unknown object is not.
    func testTheSnapshotRowReaderTakesNullAsAnEmptyListAndNotAnObject() {
        XCTAssertEqual(DeviceInventoryService.rows(decoding: Data("null".utf8))?.count, 0)
        XCTAssertNil(DeviceInventoryService.rows(decoding: Data("7".utf8)))
        XCTAssertNil(DeviceInventoryService.rows(decoding: Data("{}".utf8)))
    }

    func testSchoolRepeatedAndPositionalKeysAreLeftOutAndCounted() throws {
        try SchoolRows.write(
            [
                SchoolRows.device(1), SchoolRows.device(2, ["serialNumber": "SCHOOL-SERIAL-001"]),
                SchoolRows.device(3, omitting: ["serialNumber", "udid"]),
                SchoolRows.device(4),
            ],
            kind: "school-devices", into: dataDir, stamp: stampTwo)
        let files = try XCTUnwrap(
            try? ChangeLogFacts.dayFiles(
                .jamfSchool, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168).get())
        let day = try success(facts(.jamfSchool, files, day: dayTwo))
        XCTAssertEqual(day.repeatedKeys, ["serial:school-serial-001", "id:jamfSchool:row-2"])
        XCTAssertEqual(Set(day.devices.keys), ["serial:school-serial-004"])
    }

    // MARK: - dayFiles

    func testLegacyLayoutMacWorkspaceNamesItsFile() throws {
        let file = try place(
            fixtureData("computers-list/computers-list.json"), kind: "computers-list",
            stamp: stampTwo)
        try placeEmptyCompliance(stamp: stampTwo)
        let result = ChangeLogFacts.dayFiles(
            .jamfProComputer, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168)
        guard case .failure(let why) = result else { return XCTFail("expected legacyLayout") }
        XCTAssertEqual(why, .legacyLayout(file: file.lastPathComponent))
        XCTAssertEqual(why.why, "legacyLayout")
    }

    func testFlatLegacyMacFileIsLegacyLayoutToo() throws {
        let file = dataDir.appendingPathComponent("computers_list_\(stampTwo).json")
        try fixtureData("computers-list/computers-list.json").write(to: file)
        let result = ChangeLogFacts.dayFiles(
            .jamfProComputer, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168)
        guard case .failure(.legacyLayout(let name)) = result else {
            return XCTFail("expected legacyLayout, got \(result)")
        }
        XCTAssertEqual(name, file.lastPathComponent)
    }

    func testNoComplianceWithinCacheAgeIsNoCompliance() throws {
        try place(fixture: "computers-macos27/computers-macos27.json", kind: "computers",
                  stamp: stampTwo)
        // Compliance from day one ends 40 hours before the end of day two: past a 24 hour cache.
        try placeEmptyCompliance(stamp: "20261210T080000")
        let result = ChangeLogFacts.dayFiles(
            .jamfProComputer, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 24)
        guard case .failure(.noCompliance) = result else {
            return XCTFail("expected noCompliance, got \(result)")
        }
        XCTAssertEqual(NotComparedWhy.noCompliance.why, "noCompliance")
    }

    func testEarlierComplianceWithinCacheAgeIsTaken() throws {
        let computers = try place(
            fixture: "computers-macos27/computers-macos27.json", kind: "computers",
            stamp: stampTwo)
        let earlier = try place(
            Data("[]".utf8), kind: "device_compliance", stamp: "20261210T080000")
        let result = ChangeLogFacts.dayFiles(
            .jamfProComputer, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 48)
        let files = try result.get()
        XCTAssertEqual(files.file.lastPathComponent, computers.lastPathComponent)
        XCTAssertEqual(files.complianceFile?.lastPathComponent, earlier.lastPathComponent)
        // No limit when the cache age is 0.
        let unlimited = try ChangeLogFacts.dayFiles(
            .jamfProComputer, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 0).get()
        XCTAssertEqual(unlimited.complianceFile?.lastPathComponent, earlier.lastPathComponent)
    }

    func testSameDayComplianceBeatsAnEarlierOne() throws {
        try place(fixture: "computers-macos27/computers-macos27.json", kind: "computers",
                  stamp: stampTwo)
        try placeEmptyCompliance(stamp: "20261210T080000")
        let sameDay = try placeEmptyCompliance(stamp: "20261211T070000")
        let result = ChangeLogFacts.dayFiles(
            .jamfProComputer, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168)
        XCTAssertEqual(try result.get().complianceFile?.lastPathComponent,
                       sameDay.lastPathComponent)
    }

    func testADayWithNoFileIsAReadErrorNotAnInvention() {
        let result = ChangeLogFacts.dayFiles(
            .jamfProMobile, day: dayTwo, dataDir: dataDir, maxCacheAgeHours: 168)
        guard case .failure(.unreadable(let failure)) = result else {
            return XCTFail("expected an unreadable day")
        }
        XCTAssertEqual(failure.reason, .readError)
    }

    func testUnreadableReasonHasNoNewCase() throws {
        func decode(_ raw: String) throws -> ComputerChanges.UnreadableReason {
            try JSONDecoder().decode(
                ComputerChanges.UnreadableReason.self, from: Data("\"\(raw)\"".utf8))
        }
        XCTAssertEqual(try decode("too_large"), .tooLarge)
        XCTAssertEqual(try decode("undecodable"), .undecodable)
        XCTAssertEqual(try decode("read_error"), .readError)
        XCTAssertEqual(try decode("identifiersDiffer"), .readError)
        XCTAssertEqual(NotComparedWhy.unreadable(SnapshotReadFailure(.tooLarge)).why, "too_large")
        XCTAssertEqual(NotComparedWhy.unreadable(SnapshotReadFailure(.undecodable)).why,
                       "undecodable")
        XCTAssertEqual(NotComparedWhy.unreadable(SnapshotReadFailure(.readError)).why,
                       "read_error")
    }
}
