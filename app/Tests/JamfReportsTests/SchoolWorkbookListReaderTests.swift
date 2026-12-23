import XCTest
@testable import JamfReports

/// The School workbook's tabs read a saved list by the rule the Overview reader uses
/// (`SchoolFleetService.listRows`, which is `ReportEngine.recordRows`): `null` is an empty list,
/// an answer that is no list of records is reported, not drawn as an empty tab.
final class SchoolWorkbookListReaderTests: XCTestCase {

    private func dashboard(raw text: String, kind: String) throws -> SchoolDashboard {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-school-list-\(UUID().uuidString)")
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try Data(text.utf8).write(to: folder.appendingPathComponent("\(kind)_20261019T080000.json"))
        return SchoolDashboard(
            config: ReportConfig(), dataDir: dir, workbook: Workbook(), now: .testNoon)
    }

    func testNullAndAnEmptyListAreAnEmptyTab() throws {
        for text in ["null", "[]", #"{"results":[]}"#] {
            let dash = try dashboard(raw: text, kind: SchoolFleetService.userGroupsKind)
            XCTAssertNoThrow(try dash.writeSchoolUserGroups(), text)
            // The tab is there with its headers and no rows, not skipped.
            let cells = try XCTUnwrap(dash.workbook.sheet(named: "User Groups")?.dedupedCells, text)
            func string(_ value: CellValue) -> String? {
                if case .string(let found) = value { return found }
                return nil
            }
            let header = try XCTUnwrap(
                cells.first { $0.col == 0 && string($0.value) == "Group Name" }, text)
            let titles = (0..<3).map { col in
                cells.first { $0.row == header.row && $0.col == col }.flatMap { string($0.value) }
            }
            XCTAssertEqual(titles, ["Group Name", "User Count", "Location ID"], text)
            XCTAssertFalse(cells.contains { $0.row > header.row }, "\(text): no rows below it")
        }
    }

    func testAnAnswerThatIsNoListOfRecordsIsReportedNotDrawnAsAnEmptyTab() throws {
        for text in ["{}", #"{"error":"forbidden"}"#, #"{"results":null}"#, "[1]", "[null]",
                     "7", #""x""#, "nul"] {
            let dash = try dashboard(raw: text, kind: SchoolFleetService.userGroupsKind)
            XCTAssertThrowsError(try dash.writeSchoolUserGroups(), text) {
                XCTAssertFalse($0 is SheetSkippable, "\(text): a failure, not an absent source")
            }
        }
    }

    /// The rows inside an object other than `results` are not read, by the loader or any other
    /// School reader: the tab is reported, not drawn from them or left empty.
    func testRowsInAnEnvelopeOtherThanResultsAreReportedNotRead() throws {
        let row = #"{"id":1,"name":"Room"}"#
        for key in ["items", "nodes", "data", "devices"] {
            let text = #"{"\#(key)":[\#(row)]}"#
            let dash = try dashboard(raw: text, kind: SchoolFleetService.userGroupsKind)
            XCTAssertThrowsError(try dash.writeSchoolUserGroups(), text) {
                XCTAssertFalse($0 is SheetSkippable, "\(text): a failure, not an absent source")
            }
        }
        let results = try dashboard(
            raw: #"{"results":[\#(row)]}"#, kind: SchoolFleetService.userGroupsKind)
        XCTAssertNoThrow(try results.writeSchoolUserGroups(), "set up: results is read")
    }

    /// Every list tab reads through the same loader, so none of them draws an empty tab for it.
    func testEveryListTabReportsAnObjectWithNoRows() throws {
        let tabs: [(kind: String, write: (SchoolDashboard) throws -> Void)] = [
            ("school-devices", { try $0.writeSchoolDeviceInventory() }),
            ("school-users", { try $0.writeSchoolUsers() }),
            ("school-classes", { try $0.writeSchoolClasses() }),
            ("school-apps", { try $0.writeSchoolApps() }),
            ("school-locations", { try $0.writeSchoolLocations() }),
            ("school-dep-devices", { try $0.writeSchoolDepDevices() }),
        ]
        for (kind, write) in tabs {
            let dash = try dashboard(raw: #"{"error":"forbidden"}"#, kind: kind)
            XCTAssertThrowsError(try write(dash), kind) {
                XCTAssertFalse($0 is SheetSkippable, kind)
            }
        }
    }

    /// A link where the School devices folder belongs is a snapshot that was not read, and the
    /// skipped tab says so; the same link at the old spelling is passed over.
    func testALinkedDevicesFolderIsSaidNotReadAndAStrayOldOneIsPassedOver() throws {
        for (linked, kept) in [("school-devices", "school_devices"),
                               ("school_devices", "school-devices")] {
            BoundedFile.resetSizeRefusals()
            let dash = try dashboard(raw: "[]", kind: kept)
            let elsewhere = dash.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
            try FileManager.default.createDirectory(
                at: elsewhere, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: dash.dataDir.appendingPathComponent(linked), withDestinationURL: elsewhere)
            if linked == "school-devices" {
                XCTAssertThrowsError(try dash.writeSchoolDeviceInventory()) {
                    XCTAssertTrue(
                        ($0 as? SheetSkippable)?.skipReason
                            .hasPrefix("the school-devices snapshot was not read") == true, "\($0)")
                }
            } else {
                XCTAssertNoThrow(try dash.writeSchoolDeviceInventory())
                XCTAssertEqual(dash.workbook.worksheets.count, 1, "the tab is written")
                XCTAssertNil(BoundedFile.refusalSentence(forAnyOf: ["school-devices"]))
            }
            BoundedFile.resetSizeRefusals()
        }
    }
}
