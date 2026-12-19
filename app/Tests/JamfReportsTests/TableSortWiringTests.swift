import SwiftUI
import XCTest
@testable import JamfReports

/// The value each column of the Policies, Groups, Backups, Reports, Schedules and School ADE
/// tables sorts by, through the shared `TableSort` rule. Class-level `@MainActor`: the column
/// statics sit on `View` types, which Swift 6.1 isolates to the main actor.
@MainActor
final class TableSortWiringTests: XCTestCase {
    private func sorted<Row>(
        _ rows: [Row], _ column: String, _ order: SortOrder = .forward,
        value: (Row, String) -> SortValue?
    ) -> [Row] {
        TableSort.sorted(rows, by: TableSort<Row>(column: column, order: order), value: value)
    }

    // MARK: - Policies & Profiles

    private func finding(
        _ policy: String, _ severity: String, check: String = "check", detail: String = ""
    ) -> PolicyFinding {
        PolicyFinding(
            severity: severity, policy: policy, policyId: policy, check: check, detail: detail)
    }

    private func profile(
        _ name: String, errors: Int = 1, devices: Int = 1, lastError: String = "",
        topError: String = "", deviceType: String = "computer"
    ) -> PolicyHealthService.ProfileFailure {
        PolicyHealthService.ProfileFailure(
            id: name, name: name, deviceType: deviceType, errors: errors, devices: devices,
            lastError: lastError, topError: topError)
    }

    /// Raw text would put "critical", "info", "warning" in that order.
    func testFindingSeveritySortsByRank() {
        let rows = [finding("a", "info"), finding("b", "warning"), finding("c", "critical")]
        let column = PolicyProfileView.FindingColumn.severity.rawValue
        XCTAssertEqual(
            sorted(rows, column, value: PolicyProfileView.findingSortValue).map(\.policy),
            ["c", "b", "a"])
        XCTAssertEqual(
            sorted(rows, column, .reverse, value: PolicyProfileView.findingSortValue).map(\.policy),
            ["a", "b", "c"])
    }

    /// The Finding column shows jamf-cli's sentence, or the check's name without one, and sorts
    /// by that text.
    func testFindingColumnSortsByTheTextItShows() {
        let rows = [
            finding("p1", "info", check: "no_scope", detail: "Zeta detail"),
            finding("p2", "info", check: "no_scope", detail: ""),
        ]
        for row in rows {
            guard case .text(let value) = PolicyProfileView.findingSortValue(row, "finding") else {
                return XCTFail("a finding sorts by its text")
            }
            XCTAssertEqual(value, PolicyProfileView.findingText(row))
        }
    }

    /// The table opens most severe first, the order the cap picks its rows in, and ties keep
    /// the order they came in. The input is out of order, so the sort has work to do.
    func testFindingsOpenMostSevereFirst() {
        let input = [
            finding("a", "info"), finding("c", "warning"), finding("b", "critical"),
            finding("d", "critical"),
        ]
        let opened = TableSort.sorted(
            input, by: PolicyProfileView.findingDefaultSort,
            value: PolicyProfileView.findingSortValue)
        XCTAssertEqual(opened.map(\.policy), ["b", "d", "c", "a"])
        XCTAssertEqual(
            PolicyProfileView.shownFindings(input).map(\.policy), ["b", "d", "c", "a"],
            "the cap's own order is the table's opening order")
    }

    func testProfileCountsSortAsNumbersAndEmptyTextIsAbsent() {
        let rows = [
            profile("a", errors: 9, devices: 2, lastError: "Dec 2", topError: "x"),
            profile("b", errors: 10, devices: 11, lastError: "", topError: ""),
            profile("c", errors: 2, devices: 3, lastError: "Dec 9", topError: "y"),
        ]
        XCTAssertEqual(
            sorted(rows, "errors", value: PolicyProfileView.profileSortValue).map(\.name),
            ["c", "a", "b"], "10 follows 9, not 1")
        XCTAssertEqual(
            sorted(rows, "devices", .reverse, value: PolicyProfileView.profileSortValue).map(\.name),
            ["b", "c", "a"])
        for order in [SortOrder.forward, .reverse] {
            XCTAssertEqual(
                sorted(rows, "lastError", order, value: PolicyProfileView.profileSortValue)
                    .last?.name, "b", "a dash in the cell sorts last either way")
        }
    }

    func testAnUnreportedDeviceTypeIsAbsentAndSortsLastEitherWay() {
        let rows = [
            profile("a", deviceType: "—"), profile("b", deviceType: "Computer"),
            profile("c", deviceType: "Mobile"),
        ]
        for order in [SortOrder.forward, .reverse] {
            XCTAssertEqual(
                sorted(rows, "deviceType", order, value: PolicyProfileView.profileSortValue)
                    .last?.name, "a", "a dash in the cell sorts last either way")
        }
    }

    // MARK: - Groups & Searches

    private func detail(
        members: Int?, unused: Bool? = nil, description: String? = nil
    ) -> GroupInventoryService.GroupDetail {
        GroupInventoryService.GroupDetail(
            memberCount: members, description: description, unused: unused)
    }

    /// The row as jamf-cli prints it: the decoder's `init(from:)` replaces the memberwise one.
    private func groupRow(_ id: Int?, _ name: String?, smart: Bool = true) -> ClassicGroupRow {
        var object: [String: Any] = ["is_smart": smart]
        object["id"] = id
        object["name"] = name
        let data = try? JSONSerialization.data(withJSONObject: object)
        return try! JSONDecoder().decode(ClassicGroupRow.self, from: data ?? Data())
    }

    func testGroupMembersSortNumericallyAndMissingCountsGoLast() {
        let rows: [(ClassicGroupRow, GroupInventoryService.GroupDetail)] = [
            (groupRow(1, "a"), detail(members: 9)), (groupRow(2, "b"), detail(members: nil)),
            (groupRow(3, "c"), detail(members: 10)), (groupRow(4, "d"), detail(members: 0)),
        ]
        func ids(_ order: SortOrder) -> [Int?] {
            sorted(rows, "members", order, value: { GroupsView.groupSortValue($0.0, $0.1, $1) })
                .map(\.0.id)
        }
        XCTAssertEqual(ids(.forward), [4, 1, 3, 2])
        XCTAssertEqual(ids(.reverse), [3, 1, 4, 2], "no count is absent, not 0")
    }

    func testGroupIDSortsAsANumberAndStatusAsItReads() {
        let rows: [(ClassicGroupRow, GroupInventoryService.GroupDetail)] = [
            (groupRow(10, "ten"), detail(members: 3, unused: true)),
            (groupRow(9, "nine"), detail(members: 0)),
            (groupRow(2, "two"), detail(members: 3)),
        ]
        func names(_ column: String, _ order: SortOrder) -> [String?] {
            sorted(rows, column, order, value: { GroupsView.groupSortValue($0.0, $0.1, $1) })
                .map(\.0.name)
        }
        XCTAssertEqual(names("id", .forward), ["two", "nine", "ten"])
        XCTAssertEqual(names("status", .reverse), ["nine", "ten", "two"], "Empty, Unused, blank")
        XCTAssertEqual(names("status", .forward), ["ten", "nine", "two"], "blank is last, not first")
    }

    func testNoListOfFieldsShowsADashNotZero() {
        XCTAssertEqual(GroupsView.displayFieldsText(nil), "—")
        XCTAssertEqual(GroupsView.displayFieldsText([]), "0", "a list of none is a real 0")
        XCTAssertEqual(GroupsView.displayFieldsText(["a", "b"]), "2")
    }

    func testSearchesSortByTheirListLengthAndNoListIsAbsent() {
        func search(_ name: String, _ fields: [String]?) -> AdvancedMobileSearchRow {
            AdvancedMobileSearchRow(
                id: name, name: name, criteria: nil, displayFields: fields, siteId: nil)
        }
        let rows = [search("one", ["a"]), search("none", nil), search("three", ["a", "b", "c"])]
        for order in [SortOrder.forward, .reverse] {
            XCTAssertEqual(
                sorted(rows, "displayFields", order, value: GroupsView.searchSortValue).last?.name,
                "none")
        }
        XCTAssertEqual(
            GroupsView.searchSortValue(rows[0], "site"), .text(L("All Sites")))
    }

    // MARK: - Backups

    private func backup(
        _ name: String, label: String = "", day: Int, files: Int, bytes: Int64
    ) -> BackupRecord {
        BackupRecord(
            name: name, label: label,
            created: Date(timeIntervalSince1970: Double(day) * 86_400), sizeBytes: bytes,
            fileCount: files, url: URL(fileURLWithPath: "/dev/null"))
    }

    func testBackupsSortByValueAndOpenNewestFirst() {
        let rows = [
            backup("b1", day: 2, files: 10, bytes: 1_000),
            backup("b0", label: "Alpha", day: 1, files: 2, bytes: 90),
            backup("b2", label: "Zed", day: 3, files: 9, bytes: 900),
        ]
        XCTAssertEqual(
            sorted(rows, "files", value: BackupsView.sortValue).map(\.name), ["b0", "b2", "b1"],
            "10 files follows 9")
        XCTAssertEqual(
            sorted(rows, "size", .reverse, value: BackupsView.sortValue).map(\.name),
            ["b1", "b2", "b0"])
        XCTAssertEqual(
            sorted(rows, "backup", value: BackupsView.sortValue).map(\.name), ["b0", "b1", "b2"],
            "by the label shown, or the folder name without one")
        XCTAssertEqual(
            TableSort.sorted(rows, by: BackupsView.defaultSort, value: BackupsView.sortValue)
                .map(\.name), ["b2", "b1", "b0"])
    }

    // MARK: - Reports

    private func report(
        _ name: String, source: String = "Workbook", sheets: Int = 9, devices: Int? = nil,
        bytes: Int64? = nil, modified: Date? = nil
    ) -> Report {
        Report(
            name: name, size: "-", date: "-", source: source, sheets: sheets, devices: devices,
            bytes: bytes, modified: modified)
    }

    func testReportsSortBySizeInBytesAndByTime() {
        let early = Date(timeIntervalSince1970: 1_000), late = Date(timeIntervalSince1970: 2_000)
        let rows = [
            report("a.xlsx", bytes: 1_100_000, modified: early),
            report("b.html", bytes: 900_000, modified: late),
            report("c.xlsx", bytes: nil, modified: nil),
        ]
        XCTAssertEqual(
            sorted(rows, "size", value: ReportsView.sortValue).map(\.name),
            ["b.html", "a.xlsx", "c.xlsx"], "'900 KB' reads above '1.1 MB' as text")
        for order in [SortOrder.forward, .reverse] {
            XCTAssertEqual(
                sorted(rows, "generated", order, value: ReportsView.sortValue).last?.name,
                "c.xlsx")
        }
    }

    /// Only a workbook has sheets, and a report with no summary has no device count: both are
    /// dashes in the table.
    func testReportSheetsAndDevicesAreAbsentWhereTheTableShowsADash() {
        XCTAssertNil(ReportsView.sortValue(report("a.html", sheets: 0), "sheets"))
        XCTAssertEqual(ReportsView.sortValue(report("a.xlsx", sheets: 9), "sheets"), .number(9))
        XCTAssertNil(ReportsView.sortValue(report("a.xlsx", devices: nil), "devices"))
        XCTAssertEqual(ReportsView.sortValue(report("a.xlsx", devices: 0), "devices"), .number(0))
    }

    /// The demo's time reads as its text does, so a sort and the column agree, and the list is in
    /// the order the table opens in.
    func testDemoReportsCarryTheirSizeAndTime() {
        let demo = DemoData.generatedReports
        XCTAssertFalse(demo.isEmpty)
        for report in demo {
            XCTAssertNotNil(report.bytes, report.name)
            guard let modified = report.modified else { return XCTFail("\(report.name) has no time") }
            XCTAssertEqual(FileDisplay.date(modified), report.date, report.name)
            XCTAssertEqual(
                report.bytes.map(FileDisplay.size), report.size, report.name)
        }
        XCTAssertEqual(
            TableSort.sorted(demo, by: ReportsView.defaultSort, value: ReportsView.sortValue),
            demo)
        for column in ReportsView.Column.allCases {
            XCTAssertTrue(
                demo.contains { ReportsView.sortValue($0, column.rawValue) != nil },
                "\(column) sorts nothing on the demo rows")
        }
    }

    // MARK: - Schedules

    private func schedule(
        _ name: String, next: String = "—", last: String = "—", nextDate: Date? = nil,
        lastDate: Date? = nil, artifacts: [String] = []
    ) -> Schedule {
        Schedule(
            name: name, profile: "p", schedule: "Daily", cadence: "custom", mode: .jamfCLIFull,
            next: next, last: last, lastStatus: .ok, artifacts: artifacts, enabled: true,
            nextDate: nextDate, lastDate: lastDate)
    }

    func testSchedulesSortByTheirTimeAndNeverRunGoesLast() {
        let reference = Date(timeIntervalSince1970: 1_800_000_000)
        let soon = reference.addingTimeInterval(3_600), later = reference.addingTimeInterval(86_400)
        let rows = [
            schedule("later", nextDate: later, lastDate: reference),
            schedule("never"),
            schedule("soon", nextDate: soon, lastDate: reference.addingTimeInterval(-60)),
        ]
        func names(_ column: String, _ order: SortOrder) -> [String] {
            sorted(rows, column, order, value: SchedulesView.sortValue).map(\.name)
        }
        XCTAssertEqual(names("nextRun", .forward), ["soon", "later", "never"])
        XCTAssertEqual(names("nextRun", .reverse), ["later", "soon", "never"])
        XCTAssertEqual(names("lastRun", .reverse), ["later", "soon", "never"])
    }

    /// The demo's text is fixed ("Apr 1, 06:03"), so its rows carry the times themselves: a date
    /// read from the text would roll a run more than a week old into next year.
    func testDemoSchedulesSortInTheOrderTheirTextReads() {
        let demo = DemoData.scheduledRuns
        func names(_ column: String, _ order: SortOrder) -> [String] {
            sorted(demo, column, order, value: SchedulesView.sortValue).map(\.name)
        }
        XCTAssertEqual(names("lastRun", .reverse), [
            "Daily Snapshot Collection", "Daily School Snapshot", "Mobile Inventory (iPad)",
            "Weekly Executive Report", "Monthly School Device Report", "Quarterly Audit Pull",
        ])
        XCTAssertEqual(names("nextRun", .forward).last, "Quarterly Audit Pull", "no next run: last")
        XCTAssertEqual(names("nextRun", .forward).first, "Daily School Snapshot")
        for schedule in demo {
            XCTAssertEqual(
                schedule.nextDate.map(FileDisplay.date) ?? "—", schedule.next, schedule.name)
            XCTAssertEqual(
                schedule.lastDate.map(FileDisplay.date) ?? "—", schedule.last, schedule.name)
        }
        for column in SchedulesView.Column.allCases {
            XCTAssertTrue(
                demo.contains { SchedulesView.sortValue($0, column.rawValue) != nil },
                "\(column) sorts nothing on the demo rows")
        }
    }

    /// Run History's newest finished run replaces a schedule's last-run text; the time the Last
    /// Run column sorts by follows it.
    func testALastRunOverlayMovesTheSortedTimeWithTheText() {
        let old = Date(timeIntervalSince1970: 1_000_000), new = Date(timeIntervalSince1970: 2_000_000)
        var row = schedule("a", last: FileDisplay.date(old), lastDate: old)
        row.launchAgentLabel = "label.a"
        let run = RunHistoryService.RunSummary(
            logURL: URL(fileURLWithPath: "/dev/null"), label: "label.a", name: "a", date: new,
            exitCode: 0, status: .ok, duration: nil)
        let updated = WorkspaceStore.withLastRuns([row], ["label.a": run])
        XCTAssertEqual(updated.first?.lastDate, new)
        XCTAssertEqual(updated.first?.last, FileDisplay.date(new))
    }

    // MARK: - School ADE

    private func device(
        _ serial: String, name: String = "", status: String = "", profile: String = ""
    ) -> SchoolFleetService.DEPDevice {
        SchoolFleetService.DEPDevice(
            id: serial, serial: serial, name: name, model: "", status: status, profile: profile)
    }

    func testADEBlankValuesSortLastAndStatusSortsByItsWords() {
        let rows = [
            device("S1", name: "", status: "pushed"), device("S2", name: "Bee", status: ""),
            device("S3", name: "Ant", status: "assigned"),
        ]
        for order in [SortOrder.forward, .reverse] {
            XCTAssertEqual(
                sorted(rows, "name", order, value: SchoolADECard.sortValue).last?.serial, "S1")
        }
        XCTAssertEqual(
            sorted(rows, "status", value: SchoolADECard.sortValue).map(\.serial),
            ["S3", "S1", "S2"], "Profile assigned, Profile pushed, then the blank")
    }

    // MARK: - Demo rows

    /// A column that sorts nothing on the demo rows is a column nobody has seen sort.
    func testEveryColumnSortsSomethingOnTheDemoRows() {
        func check<Row>(
            _ name: String, _ rows: [Row], _ columns: [String], _ value: (Row, String) -> SortValue?
        ) {
            XCTAssertFalse(rows.isEmpty, name)
            for column in columns {
                XCTAssertTrue(rows.contains { value($0, column) != nil }, "\(name) \(column)")
            }
        }
        let health = DemoData.policyHealth
        check("findings", health.findings, PolicyProfileView.findingColumns,
              PolicyProfileView.findingSortValue)
        check("profiles", health.profiles, PolicyProfileView.profileColumns,
              PolicyProfileView.profileSortValue)
        let groups = DemoData.groupInventory
        for (name, rows, platform) in [
            ("computer groups", groups.classicComputerGroups, GroupInventoryService.Platform.computer),
            ("mobile groups", groups.classicMobileGroups, .mobile),
        ] {
            check(name, rows.map { ($0, groups.detail(for: $0, platform)) }, GroupsView.groupColumns) {
                GroupsView.groupSortValue($0.0, $0.1, $1)
            }
        }
        check("searches", groups.advancedMobileSearches, GroupsView.searchColumns,
              GroupsView.searchSortValue)
        check("backups", DemoData.backups, BackupsView.sortColumns, BackupsView.sortValue)
        check("ADE", DemoData.schoolSnapshot.depDevices, SchoolADECard.sortColumns,
              SchoolADECard.sortValue)
    }

    // MARK: - The seam

    func testStoredSortsRoundTripThroughEachTablesColumns() {
        let tables: [(default: String?, columns: [String])] = [
            (PolicyProfileView.findingDefaultSort.column, PolicyProfileView.findingColumns),
            (nil, PolicyProfileView.profileColumns), (nil, GroupsView.groupColumns),
            (nil, GroupsView.searchColumns), (BackupsView.defaultSort.column, BackupsView.sortColumns),
            (ReportsView.defaultSort.column, ReportsView.sortColumns),
            (nil, SchedulesView.sortColumns), (nil, SchoolADECard.sortColumns),
        ]
        for table in tables {
            XCTAssertEqual(Set(table.columns).count, table.columns.count)
            if let column = table.default { XCTAssertTrue(table.columns.contains(column), column) }
            for column in table.columns {
                for order in [SortOrder.forward, .reverse] {
                    let token = TableSort<Int>(column: column, order: order)
                    XCTAssertEqual(
                        TableSort<Int>.parse(token.stored, columns: table.columns)?.stored,
                        token.stored)
                }
            }
        }
    }

    /// A sort built off the main actor is shown only for the rows and sort it was built from.
    func testSortedRowsAreShownOnlyWhileTheyStillMatch() async {
        let rows = [3, 1, 2]
        let sortedRows = await TableSort<Int>.sortedOffMain(
            rows, by: TableSort(column: "n"), value: { n, _ in .number(Double(n)) })
        XCTAssertEqual(sortedRows, [1, 2, 3])
        let held = SortedRows(source: rows, sort: "n:asc", rows: sortedRows)
        XCTAssertEqual(held.shown(for: rows, sort: "n:asc"), [1, 2, 3])
        XCTAssertEqual(held.shown(for: rows, sort: "n:desc"), rows, "another sort: as they come")
        XCTAssertEqual(held.shown(for: [3, 1], sort: "n:asc"), [3, 1], "other rows: as they come")
        XCTAssertEqual(SortedRows<Int>().shown(for: rows, sort: ""), rows)
    }

    /// `built` tags its result with the sort's own stored form, which is what a view compares
    /// against its `@AppStorage` value, and returns nothing once the task is cancelled.
    func testBuiltSortedRowsCarryTheSortsStoredForm() async {
        let value: @Sendable (Int, String) -> SortValue? = { n, _ in .number(Double(n)) }
        let rows = [3, 1, 2]
        let sort = TableSort<Int>(column: "n")
        let built = await SortedRows<Int>.built(source: rows, by: sort, value: value)
        XCTAssertEqual(built?.shown(for: rows, sort: sort.stored), [1, 2, 3])
        XCTAssertEqual(built?.shown(for: rows, sort: ""), rows, "tagged with the sort, not blank")
        let none = await SortedRows<Int>.built(source: rows, by: nil, value: value)
        XCTAssertEqual(none?.shown(for: rows, sort: ""), rows)
        let cancelled = Task { () -> SortedRows<Int>? in
            while !Task.isCancelled { await Task.yield() }
            return await SortedRows<Int>.built(source: rows, by: sort, value: value)
        }
        cancelled.cancel()
        let result = await cancelled.value
        XCTAssertNil(result, "a cancelled build is dropped")
    }
}
