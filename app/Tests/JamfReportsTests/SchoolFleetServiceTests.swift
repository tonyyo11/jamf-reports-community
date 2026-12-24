import XCTest
@testable import JamfReports

final class SchoolFleetServiceTests: XCTestCase {
    private var dataDir: URL!

    override func setUpWithError() throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("school-fleet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dataDir)
    }

    private func write(_ json: String, kind: String, stamp: String = "20261019T080000") throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    func test_managedAndSupervised_areNilWhenNoDeviceReportsThem() throws {
        try write(SchoolRows.json([
            SchoolRows.device(1, omitting: ["isManaged", "isSupervised"]),
        ]), kind: SchoolFleetService.devicesKind)
        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.devices.count, 1)
        XCTAssertNil(snapshot.managed, "absent, not 0")
        XCTAssertNil(snapshot.supervised)
    }

    func test_noSnapshots_isNotDetected() {
        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        XCTAssertFalse(snapshot.isDetected)
        XCTAssertNil(snapshot.collectedAt)
        XCTAssertFalse(snapshot.hasCollectedSnapshot, "never collected")
    }

    /// The users, groups and classes lists carry no date; a read of one is still a collect.
    func test_usersAloneAreNotReadAsNothingCollected() throws {
        try write(#"[{"id":1,"deviceCount":2}]"#, kind: SchoolFleetService.usersKind)
        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.users?.count, 1)
        XCTAssertFalse(snapshot.nothingCollected)
        XCTAssertTrue(snapshot.hasCollectedSnapshot)
    }

    /// A list that is there and cannot be read was still collected.
    func test_aListThatCannotBeReadWasStillCollected() throws {
        try write("{", kind: SchoolFleetService.devicesKind)
        XCTAssertTrue(SchoolFleetService.load(dataDir: dataDir).hasCollectedSnapshot)
    }

    func test_devices_readJamfCLIShape_andLeaveTrashOut() throws {
        try write(SchoolRows.json([
            SchoolRows.device(1),
            SchoolRows.device(2, [
                "model": "MacBook Air", "os": "macOS 26.6.2", "isManaged": false,
                "isSupervised": false, "lastCheckin": "2026-08-01 09:00:00",
            ], omitting: ["udid"]),
            SchoolRows.device(3, ["os": "iPadOS 18.1", "inTrash": true], omitting: [
                "isManaged", "isSupervised", "lastCheckin", "udid",
            ]),
            SchoolRows.device(4, ["os": "iOS 27.0"],
                              omitting: ["isSupervised", "lastCheckin", "udid"],
                              malformed: ["isManaged": "yes"]),
        ]), kind: SchoolFleetService.devicesKind)

        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.devices.map(\.serial),
                       ["SCHOOL-SERIAL-001", "SCHOOL-SERIAL-002", "SCHOOL-SERIAL-004"])
        XCTAssertEqual(snapshot.trashedCount, 1)
        XCTAssertEqual(snapshot.managed, .init(met: 1, of: 2),
                       "a non-boolean managed flag is unknown and leaves the denominator")
        XCTAssertEqual(snapshot.unmanagedCount, 1, "a non-boolean managed flag is unknown")
        XCTAssertEqual(snapshot.supervised, .init(met: 1, of: 1),
                       "over managed devices that report it, as the daily summary counts")
        XCTAssertEqual(snapshot.devices[0].id, "SCHOOL-UDID-001")
        XCTAssertEqual(snapshot.devices[1].id, "SCHOOL-SERIAL-002",
                       "the serial stands in for a missing udid")
        XCTAssertEqual(snapshot.devices.map(\.platform), ["iPadOS", "macOS", "iOS"])

        let now = DateParser().parse("2026-10-19 09:00:00")!
        XCTAssertEqual(snapshot.staleCount(atDays: 30, now: now), 1)
        XCTAssertFalse(snapshot.devices[2].isStale(atDays: 30, now: now),
                       "an unknown check-in is not stale")
    }

    func test_staleIsMoreThanTheThreshold() throws {
        let now = DateParser().parse("2026-10-31 09:00:00")!
        let device = SchoolFleetService.device(
            from: SchoolRows.device(1, ["lastCheckin": "2026-10-01 09:00:00"]), index: 0)
        XCTAssertFalse(device.isStale(atDays: 30, now: now), "exactly 30 days is not stale")
        XCTAssertTrue(device.isStale(atDays: 29, now: now))
    }

    func test_overviewAndDEP_rows() throws {
        try write(SchoolRows.json([
            SchoolRows.row("school-overview", 1, ["resource": "Devices", "value": "42"]),
            SchoolRows.row("school-overview", 2,
                           ["section": "People", "resource": "Users", "value": "310"]),
            SchoolRows.row("school-overview", 3, omitting: ["resource"]),
        ]), kind: SchoolFleetService.overviewKind)
        try write(SchoolRows.json([
            SchoolRows.row("school-dep-devices", 1,
                           ["deviceName": "", "profileName": "Cart profile"]),
        ]), kind: SchoolFleetService.depDevicesKind, stamp: "20261019T090000")

        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.overview.map(\.resource), ["Devices", "Users"])
        XCTAssertEqual(snapshot.overview[1].value, "310")
        XCTAssertEqual(snapshot.depDevices.first?.profile, "Cart profile")
        XCTAssertNil(snapshot.devicesDate)
        XCTAssertEqual(snapshot.collectedAt, snapshot.depDate)
    }

    /// A count of 0 or 1 printed as a JSON number is a number, not a boolean. The capture has
    /// `value` as a string; this is what the reader does with an older or odd number.
    func test_overviewNumbersZeroAndOneReadAsText() throws {
        let values: [Any] = [0, 1, true]
        let sent = values.enumerated().map {
            SchoolRows.row("school-overview", $0, malformed: ["value": $1])
        }
        let rows = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(SchoolRows.json(sent).utf8)) as? [[String: Any]])
        XCTAssertEqual(rows.compactMap(SchoolFleetService.overviewRow).map(\.value), ["0", "1", ""])
    }

    /// The summary compares the word with "Unknown", so the app's language must not change it.
    func test_platformWithNoOSWord_isUnknownInEveryLanguage() {
        let device = SchoolFleetService.device(from: SchoolRows.device(1, ["os": ""]), index: 0)
        Localization.$isPseudo.withValue(true) {
            XCTAssertEqual(device.platform, "Unknown")
        }
    }

    func test_platformCounts_largestFirst() {
        var snapshot = SchoolFleetService.Snapshot()
        snapshot.devices = ["iOS 27", "iPadOS 27", "iPadOS 26", "macOS 26"].enumerated().map {
            SchoolFleetService.device(from: SchoolRows.device($0 + 1, ["os": $1]), index: $0)
        }
        XCTAssertEqual(snapshot.platformCounts.map(\.platform), ["iPadOS", "iOS", "macOS"])
        XCTAssertEqual(snapshot.platformCounts.first?.count, 2)
    }

    func test_tabs_theOneDevicesListServesSchool() {
        let school = TabVisibility().limited(to: SchoolWorkspaceTests.env(.jamfSchool))
        XCTAssertTrue(school.isVisible(.devices), "the one Devices list serves School too")
    }

    /// A list that was read is a snapshot collected.
    func test_aListThatWasReadIsNotNothingCollected() throws {
        try write(SchoolRows.json([SchoolRows.device(1)]), kind: SchoolFleetService.devicesKind)
        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        XCTAssertFalse(snapshot.nothingCollected)
        XCTAssertTrue(snapshot.hasCollectedSnapshot)
    }

    /// The record a report prints and clears its Needs attention item by.
    func test_aSchoolListIsRecordedAsReadOrNot() async throws {
        try write(#"{"not":"a list"}"#, kind: SchoolFleetService.devicesKind)
        try write("[]", kind: SchoolFleetService.usersKind)
        // A link where the newest file belongs, and a list with no usable date.
        let outside = dataDir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: outside)
        let linked = dataDir.appendingPathComponent(
            SchoolFleetService.depDevicesKind, isDirectory: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: linked.appendingPathComponent(
                "\(SchoolFleetService.depDevicesKind)_20261019T080000.json"),
            withDestinationURL: outside)
        try write("[]", kind: SchoolFleetService.overviewKind, stamp: "29990101T000000")
        let folder = dataDir!
        await AttentionLog.recording(profile: "school-record") {
            _ = SchoolFleetService.load(dataDir: folder)
            XCTAssertEqual(Set(BoundedFile.allOtherRefusals.map(\.kind)), [
                SchoolFleetService.devicesKind, SchoolFleetService.depDevicesKind,
            ])
            XCTAssertFalse(
                AttentionLog.wasReadable(anyOf: [SchoolFleetService.overviewKind]),
                "no usable date: neither read nor refused")
            XCTAssertFalse(AttentionLog.wasReadable(anyOf: [SchoolFleetService.devicesKind]))
            XCTAssertTrue(AttentionLog.wasReadable(anyOf: [SchoolFleetService.usersKind]))
            XCTAssertTrue(AttentionLog.wasReadable(anyOf: [SchoolFleetService.classesKind]),
                          "looked for and not found")
        }
    }
}

extension SchoolFleetServiceTests {
    func test_depLocationIDsMatchLocationNames() throws {
        // The captured shapes: both IDs are numbers.
        try write(SchoolRows.json([
            SchoolRows.row("school-dep-devices", 1, ["locationId": 4]),
            SchoolRows.row("school-dep-devices", 2, omitting: ["locationId"]),
        ]), kind: SchoolFleetService.depDevicesKind)
        try write(SchoolRows.json([SchoolRows.row("school-locations", 1, [
            "id": 4, "name": "North Campus",
        ])]), kind: "school-locations")
        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.depDevices.map(\.locationId), ["4", nil])
        let names = SchoolFleetService.loadLocations(dataDir: dataDir)
        XCTAssertEqual(names, ["4": "North Campus"])
        let serial = try XCTUnwrap(snapshot.depDevices.first?.serial)
        XCTAssertEqual(FleetDeviceConverters.depLocations(snapshot.depDevices, locations: names),
                       [serial: "North Campus"])
    }
}

extension SchoolFleetServiceTests {
    func test_locationsFromRowsEqualsLoadLocations() throws {
        try write(SchoolRows.json([
            SchoolRows.row("school-locations", 1, ["id": 4, "name": "North Campus"]),
            SchoolRows.row("school-locations", 2, ["id": 5], omitting: ["name"]),
            SchoolRows.row("school-locations", 3, ["id": 6], omitting: ["name"],
                           malformed: ["locationName": "Annex"]),
            SchoolRows.row("school-locations", 4, omitting: ["id"]),
        ]), kind: "school-locations")
        let loaded = SchoolFleetService.loadLocations(dataDir: dataDir)
        XCTAssertEqual(loaded, ["4": "North Campus", "6": "Annex"])

        let folder = dataDir.appendingPathComponent("school-locations", isDirectory: true)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil).first)
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        XCTAssertEqual(SchoolFleetService.locations(rows: rows), loaded)
    }

    func test_devicesSnapshotFromRowsEqualsTheFileLoad() throws {
        let rows = [SchoolRows.device(1), SchoolRows.device(2, ["inTrash": true])]
        try write(SchoolRows.json(rows), kind: SchoolFleetService.devicesKind)
        let loaded = SchoolFleetService.load(dataDir: dataDir)
        let date = try XCTUnwrap(loaded.devicesDate)
        let fromRows = SchoolFleetService.devicesSnapshot(rows: rows, date: date)
        XCTAssertEqual(loaded.devices.count, 1)
        XCTAssertEqual(fromRows.devices.map(\.id), loaded.devices.map(\.id))
        XCTAssertEqual(fromRows.trashedCount, loaded.trashedCount)
        XCTAssertEqual(fromRows.devicesDate, loaded.devicesDate)
    }
}
