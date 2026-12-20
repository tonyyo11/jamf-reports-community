import XCTest
@testable import JamfReports

final class SchoolDeviceHealthTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-school-health-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ rows: [[String: Any]], _ kind: String) throws {
        try SchoolRows.write(rows, kind: kind, into: dir)
    }

    private func health() -> SchoolDeviceHealth? {
        SchoolDeviceHealth(SchoolFleetService.load(dataDir: dir))
    }

    private func dep(_ n: Int, _ over: [String: Any] = [:], omitting: Set<String> = [],
                     malformed: [String: Any] = [:]) -> [String: Any] {
        SchoolRows.row("school-dep-devices", n, over, omitting: omitting, malformed: malformed)
    }

    // MARK: - ADE join

    func test_serialJoin_ignoresCaseAndWhitespace_andTrashDoesNotEnrol() throws {
        try write([
            SchoolRows.device(1),
            SchoolRows.device(2, ["serialNumber": " school-serial-002 "]),
            SchoolRows.device(3, ["inTrash": true]),
        ], "school-devices")
        try write([
            dep(1, ["serialNumber": "school-serial-001"]), dep(2), dep(3), dep(4),
            dep(5, omitting: ["serialNumber"]),
            dep(6, malformed: ["serialNumber": true]),
        ], "school-dep-devices")
        let h = try XCTUnwrap(health())
        // 001 and 002 enrolled; 003 is only in trash; 5 has no serial, 6 a wrong-type one.
        XCTAssertEqual(h.figures[.adeNotEnrolled], .init(count: 2, of: 4))
        XCTAssertEqual(h.notEnrolled.map(\.serial), ["SCHOOL-SERIAL-003", "SCHOOL-SERIAL-004"])
    }

    func test_depStatusAndProfileBreakdowns_areCappedAndDisplayText() throws {
        try write([SchoolRows.device(99)], "school-devices")
        var rows = (1...7).map { dep($0, ["status": "state-\($0)", "profileName": "P\($0)"]) }
        rows.append(dep(8, ["status": "state-1", "profileName": "  "]))
        rows.append(dep(9, ["status": "bad\u{202E}x"]))
        try write(rows, "school-dep-devices")
        let h = try XCTUnwrap(health())
        XCTAssertEqual(h.depStatuses.shown.count, SchoolDeviceHealth.maxShown)
        XCTAssertEqual(h.depStatuses.shown.first?.value, "state-1")
        XCTAssertEqual(h.depStatuses.shown.first?.count, 2)
        XCTAssertEqual(h.depStatuses.distinct, 8)
        XCTAssertFalse(h.depStatuses.shown.contains { $0.value.contains("\u{202E}") })
        XCTAssertGreaterThan(h.notEnrolledProfiles.distinct, h.notEnrolledProfiles.shown.count)
        XCTAssertEqual(h.notEnrolledProfiles.shown.count, SchoolDeviceHealth.maxShown)
    }

    func test_blankProfileReadsAsNoProfile() throws {
        try write([SchoolRows.device(99)], "school-devices")
        try write([dep(1, ["profileName": ""])], "school-dep-devices")
        let h = try XCTUnwrap(health())
        XCTAssertEqual(h.notEnrolledProfiles.shown.map(\.value), [L("No profile")])
    }

    // MARK: - Other figures

    func test_usersGroupsClasses_countZeroesAndLeaveWrongTypesOut() throws {
        try write([
            SchoolRows.row("school-users", 1, ["deviceCount": 0]),
            SchoolRows.row("school-users", 2, ["deviceCount": 3]),
            SchoolRows.row("school-users", 3, ["deviceCount": 0, "inTrash": true]),
            SchoolRows.row("school-users", 4, malformed: ["deviceCount": "0"]),
            SchoolRows.row("school-users", 5, malformed: ["deviceCount": true]),
        ], "school-users")
        try write([
            SchoolRows.row("school-device-groups", 1, ["members": 0]),
            SchoolRows.row("school-device-groups", 2, ["members": 0, "isSmartGroup": true]),
            SchoolRows.row("school-device-groups", 3, ["members": 4, "isSmartGroup": true]),
            SchoolRows.row("school-device-groups", 4, malformed: ["members": "x"]),
        ], "school-device-groups")
        try write([
            SchoolRows.row("school-classes", 1, ["deviceCount": 0, "studentCount": 0]),
            SchoolRows.row("school-classes", 2, ["teacherCount": 0]),
            SchoolRows.row("school-classes", 3, malformed: ["teacherCount": "0"]),
        ], "school-classes")
        let h = try XCTUnwrap(health())
        XCTAssertEqual(h.figures[.usersNoDevice], .init(count: 1, of: 2))
        XCTAssertEqual(h.figures[.groupsNoMembers], .init(count: 1, of: 1))
        XCTAssertEqual(h.figures[.smartGroupsNoMembers], .init(count: 1, of: 2))
        XCTAssertEqual(h.figures[.classesNoDevices], .init(count: 1, of: 3))
        XCTAssertEqual(h.figures[.classesNoStudents], .init(count: 1, of: 3))
        XCTAssertEqual(h.figures[.classesNoTeacher], .init(count: 1, of: 2))
    }

    func test_userGroups_countEmptyOnesAndLeaveAbsentAndWrongTypesOut() throws {
        try write([
            SchoolRows.row("school-user-groups", 1, ["userCount": 0]),
            SchoolRows.row("school-user-groups", 2, ["userCount": 4]),
            SchoolRows.row("school-user-groups", 3, omitting: ["userCount"]),
            SchoolRows.row("school-user-groups", 4, malformed: ["userCount": true]),
            SchoolRows.row("school-user-groups", 5, malformed: ["userCount": -1]),
            SchoolRows.row("school-user-groups", 6, malformed: ["userCount": "0"]),
        ], "school-user-groups")
        let h = try XCTUnwrap(health())
        XCTAssertEqual(h.figures[.userGroupsNoMembers], .init(count: 1, of: 2))
        XCTAssertEqual(h.items, [.userGroupsNoMembers])
    }

    func test_userGroups_noSnapshotAndNoRowsGiveNoFigure() throws {
        try write([SchoolRows.row("school-classes", 1)], "school-classes")
        var h = try XCTUnwrap(health())
        XCTAssertNil(h.figures[.userGroupsNoMembers])
        XCTAssertFalse(h.items.contains(.userGroupsNoMembers))
        try write([], "school-user-groups")
        h = try XCTUnwrap(health())
        XCTAssertNil(h.figures[.userGroupsNoMembers], "no groups is no figure, not 0 of 0")
        XCTAssertFalse(h.items.contains(.userGroupsNoMembers))
    }

    func test_eachFigureIsAbsentWhenItsSnapshotIsMissing() throws {
        try write([SchoolRows.row("school-classes", 1)], "school-classes")
        let h = try XCTUnwrap(health())
        XCTAssertNil(h.figures[.usersNoDevice])
        XCTAssertNil(h.figures[.groupsNoMembers])
        XCTAssertNil(h.figures[.adeNotEnrolled])
        XCTAssertEqual(h.items, [.classesNoDevices, .classesNoStudents, .classesNoTeacher])
    }

    func test_depWithoutDevicesSnapshot_hasNoEnrollmentFigure() throws {
        try write([dep(1)], "school-dep-devices")
        XCTAssertNil(health(), "no figure and nothing unreadable: no card")
    }

    func test_noSnapshots_isNil() { XCTAssertNil(health()) }

    /// jamf-cli prints an empty Go slice as `null`, and the School lists captured so far were bare
    /// arrays, so what an empty tenant answers for user groups has not been seen (open). The two
    /// read alike, as no groups; an answer that is no list of rows stays unreadable.
    func test_userGroups_nullAndAnEmptyListReadAlikeAsNoGroups() throws {
        try write([SchoolRows.row("school-classes", 1)], "school-classes")
        for text in ["[]", "null"] {
            try writeRaw(text, SchoolFleetService.userGroupsKind)
            let h = try XCTUnwrap(health(), text)
            XCTAssertEqual(h.unreadable, [], text)
            XCTAssertNil(h.figures[.userGroupsNoMembers], text)
            XCTAssertFalse(h.items.contains(.userGroupsNoMembers), text)
        }
    }

    func test_usersAndClassesReadNullAsAnEmptyList() throws {
        try write([SchoolRows.device(1)], "school-devices")
        try writeRaw("null", SchoolFleetService.usersKind)
        try writeRaw("null", SchoolFleetService.classesKind)
        let h = try XCTUnwrap(health())
        XCTAssertEqual(h.unreadable, [])
    }

    /// The device list reads through the same reader: `null` is an empty snapshot, a number is
    /// no snapshot.
    func test_devicesSnapshotReadsNullAsNoDevicesAndANumberAsUnreadable() throws {
        try writeRaw("null", "school-devices")
        let file = dir.appendingPathComponent("school-devices/school-devices_20261019T080000.json")
        XCTAssertEqual(try XCTUnwrap(SchoolFleetService.devicesSnapshot(at: file)).devices.count, 0)
        try writeRaw("7", "school-devices")
        XCTAssertNil(SchoolFleetService.devicesSnapshot(at: file))
    }

    func test_userGroups_anAnswerThatIsNoListOfRowsIsUnreadable() throws {
        try write([SchoolRows.row("school-classes", 1)], "school-classes")
        for text in ["{}", "\"x\"", "7", "[1]", "[null]", "nul"] {
            try writeRaw(text, SchoolFleetService.userGroupsKind)
            let h = try XCTUnwrap(health(), text)
            XCTAssertEqual(h.unreadable, [.userGroupsNoMembers], text)
        }
    }

    /// The record reader is `ReportEngine.recordRows`, so a School list reads as every other
    /// saved list does: a `results` envelope is its rows, and the loader-only envelopes are not.
    func test_theSchoolRecordReaderIsTheOneEveryOtherListUses() throws {
        let row = #"{"id":1}"#
        let payloads = ["[]", "null", "[\(row)]", #"{"results":[]}"#, #"{"results":[\#(row)]}"#,
                        #"{"results":[1]}"#, #"{"results":null}"#, #"{"items":[\#(row)]}"#,
                        "{}", "7", "[1]", "[null]", #""x""#]
        for text in payloads {
            let object = try JSONSerialization.jsonObject(
                with: Data(text.utf8), options: .fragmentsAllowed)
            XCTAssertEqual(
                SchoolFleetService.listRows(from: Data(text.utf8))?.count,
                ReportEngine.recordRows(of: object)?.count, text)
        }
        XCTAssertEqual(SchoolFleetService.listRows(from: Data(#"{"results":[]}"#.utf8))?.count, 0)
        XCTAssertEqual(
            SchoolFleetService.listRows(from: Data(#"{"results":[\#(row)]}"#.utf8))?.count, 1)
        XCTAssertNil(SchoolFleetService.listRows(from: Data(#"{"items":[\#(row)]}"#.utf8)))
        XCTAssertNil(SchoolFleetService.listRows(from: Data("nul".utf8)))
    }

    /// A user-groups list inside a `results` envelope is read like a bare one.
    func test_userGroups_aResultsEnvelopeReadsAsItsRows() throws {
        try write([SchoolRows.row("school-classes", 1)], "school-classes")
        let groups = SchoolRows.json([SchoolRows.row("school-user-groups", 1, ["userCount": 0])])
        try writeRaw(#"{"results":\#(groups)}"#, SchoolFleetService.userGroupsKind)
        let h = try XCTUnwrap(health())
        XCTAssertEqual(h.unreadable, [])
        XCTAssertEqual(h.figures[.userGroupsNoMembers], .init(count: 1, of: 1))
    }

    // MARK: - Unreadable

    private func writeRaw(_ text: String, _ kind: String) throws {
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8)
            .write(to: folder.appendingPathComponent("\(kind)_20261019T080000.json"))
    }

    private func writeUnreadable(_ kind: String) throws { try writeRaw("not json", kind) }

    func test_unreadableSnapshot_isSaidNotHidden() throws {
        try writeUnreadable(SchoolFleetService.usersKind)
        try write([SchoolRows.row("school-classes", 1)], "school-classes")
        let h = try XCTUnwrap(health())
        XCTAssertTrue(h.unreadable.contains(.usersNoDevice))
        XCTAssertNil(h.figures[.usersNoDevice])
        XCTAssertTrue(h.items.contains(.usersNoDevice))
    }

    /// A user-groups snapshot that is present but undecodable leaves that one figure unread,
    /// never a class or another figure (`Item.kinds` names the kind of each item). A key that
    /// refuses the method lands no snapshot at all, so the row is left out instead.
    func test_unreadableUserGroups_marksOnlyItsOwnItem() throws {
        try writeUnreadable(SchoolFleetService.userGroupsKind)
        try write([SchoolRows.row("school-classes", 1)], "school-classes")
        let h = try XCTUnwrap(health())
        XCTAssertEqual(h.unreadable, [.userGroupsNoMembers])
        XCTAssertNil(h.figures[.userGroupsNoMembers])
        XCTAssertTrue(h.items.contains(.userGroupsNoMembers))
        XCTAssertNotNil(h.figures[.classesNoDevices])
    }

    func test_unreadableClasses_doesNotMarkUserGroups() throws {
        try writeUnreadable(SchoolFleetService.classesKind)
        try write([SchoolRows.row("school-user-groups", 1, ["userCount": 0])], "school-user-groups")
        let h = try XCTUnwrap(health())
        XCTAssertEqual(
            h.unreadable, [.classesNoDevices, .classesNoStudents, .classesNoTeacher])
        XCTAssertEqual(h.figures[.userGroupsNoMembers], .init(count: 1, of: 1))
    }
}

final class SchoolDeviceHealthWorkbookTests: XCTestCase {
    private func dash(_ dir: URL, _ book: Workbook) -> SchoolDashboard {
        SchoolDashboard(config: ReportConfig(), dataDir: dir, workbook: book, now: .testNoon)
    }

    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-school-hw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func test_tabIsLast_andSkippedWithNoFigure() throws {
        XCTAssertEqual(SchoolDashboard.sheetNames.last, "Device Health")
        let book = Workbook()
        XCTAssertThrowsError(try dash(try tempDir(), book).writeSchoolDeviceHealth()) {
            XCTAssertTrue($0 is SheetSkippable)
        }
        XCTAssertNil(book.sheet(named: "Device Health"))
    }

    /// The workbook's loader reads a `results` envelope as it reads a bare list and keeps the
    /// `items`, `nodes` and `data` envelopes it has always taken; a list with an entry that is no
    /// record has no rows.
    func test_deviceTabsReadEveryEnvelopeTheLoaderTakes() throws {
        let rows = SchoolRows.json([SchoolRows.device(1)])
        for text in [rows, #"{"results":\#(rows)}"#, #"{"items":\#(rows)}"#,
                     #"{"nodes":\#(rows)}"#, #"{"data":\#(rows)}"#] {
            let dir = try tempDir()
            let folder = dir.appendingPathComponent("school-devices", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8)
                .write(to: folder.appendingPathComponent("school-devices_20261019T080000.json"))
            let book = Workbook()
            for (_, write) in dash(dir, book).sheetPlan { try? write() }
            let cells = (book.sheet(named: "Device Inventory")?.dedupedCells ?? []).compactMap {
                if case let .string(s) = $0.value { return s } else { return nil }
            }
            XCTAssertTrue(cells.contains("SCHOOL-SERIAL-001"), text)
        }
        let dir = try tempDir()
        let folder = dir.appendingPathComponent("school-devices", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"results":[1]}"#.utf8)
            .write(to: folder.appendingPathComponent("school-devices_20261019T080000.json"))
        let book = Workbook()
        for (_, write) in dash(dir, book).sheetPlan { try? write() }
        let cells = (book.sheet(named: "Device Inventory")?.dedupedCells ?? []).compactMap {
            if case let .string(s) = $0.value { return s } else { return nil }
        }
        XCTAssertFalse(cells.contains("SCHOOL-SERIAL-001"))
    }

    func test_tabHasSummaryAndNotEnrolledTable() throws {
        let dir = try tempDir()
        try SchoolRows.write([SchoolRows.device(1)], kind: "school-devices", into: dir)
        try SchoolRows.write(
            [SchoolRows.row("school-dep-devices", 1), SchoolRows.row("school-dep-devices", 2)],
            kind: "school-dep-devices", into: dir)
        let book = Workbook()
        try dash(dir, book).writeSchoolDeviceHealth()
        let cells = (book.sheet(named: "Device Health")?.dedupedCells ?? []).compactMap {
            if case let .string(s) = $0.value { return s } else { return nil }
        }
        for header in ["Figure", "Count", "Of", "Device name", "Serial", "Model", "Profile",
                       "Status", "SCHOOL-SERIAL-002"] {
            XCTAssertTrue(cells.contains(header), header)
        }
        XCTAssertFalse(cells.contains("SCHOOL-SERIAL-001"), "enrolled, so not listed")
    }

    func test_tabCarriesTheUserGroupsRow() throws {
        let dir = try tempDir()
        try SchoolRows.write([
            SchoolRows.row("school-user-groups", 1, ["userCount": 0]),
            SchoolRows.row("school-user-groups", 2, ["userCount": 5]),
        ], kind: "school-user-groups", into: dir)
        let book = Workbook()
        try dash(dir, book).writeSchoolDeviceHealth()
        let cells = (book.sheet(named: "Device Health")?.dedupedCells ?? []).compactMap {
            if case let .string(s) = $0.value { return s } else { return nil }
        }
        XCTAssertTrue(cells.contains(SchoolDeviceHealth.Item.userGroupsNoMembers.title))
        let numbers = (book.sheet(named: "Device Health")?.dedupedCells ?? []).compactMap {
            if case let .int(n) = $0.value { return n } else { return nil }
        }
        XCTAssertTrue(numbers.contains(1) && numbers.contains(2), "1 empty of 2: \(numbers)")
    }
}
