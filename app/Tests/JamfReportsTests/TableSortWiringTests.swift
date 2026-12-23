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

    /// A group or search with no name and one named "" both read as the placeholder and sort as
    /// absent, last in either direction (the cell and the sort share `presentName`).
    func testANamelessGroupOrSearchReadsAsUntitledAndSortsLast() {
        XCTAssertEqual(GroupsView.groupNameText(groupRow(1, nil)), "Untitled Group")
        XCTAssertEqual(GroupsView.groupNameText(groupRow(2, "")), "Untitled Group")
        XCTAssertEqual(GroupsView.groupNameText(groupRow(3, "Macs")), "Macs")
        func search(_ name: String?) -> AdvancedMobileSearchRow {
            AdvancedMobileSearchRow(
                id: name ?? "-", name: name, criteria: nil, displayFields: nil, siteId: nil)
        }
        XCTAssertEqual(GroupsView.searchNameText(search(nil)), "Untitled Search")
        XCTAssertEqual(GroupsView.searchNameText(search("")), "Untitled Search")
        let rows: [(ClassicGroupRow, GroupInventoryService.GroupDetail)] = [
            (groupRow(1, nil), detail(members: 1)), (groupRow(2, "b"), detail(members: 1)),
            (groupRow(3, ""), detail(members: 1)), (groupRow(4, "a"), detail(members: 1)),
        ]
        for order in [SortOrder.forward, .reverse] {
            let ids = sorted(
                rows, "name", order, value: { GroupsView.groupSortValue($0.0, $0.1, $1) }
            ).map(\.0.id)
            XCTAssertEqual(Set(ids.suffix(2)), [1, 3], "no name is absent, last either way")
        }
        for order in [SortOrder.forward, .reverse] {
            let named = [search(nil), search("b"), search(""), search("a")]
            let last2 = sorted(named, "name", order, value: GroupsView.searchSortValue).suffix(2)
            XCTAssertEqual(Set(last2.map { $0.name ?? "-" }), ["-", ""])
        }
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
            XCTAssertEqual(FileDisplay.shortDate(modified), report.date, report.name)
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

    /// Two demo files written in one minute keep the order they were written in, oldest first
    /// too: the workbook (07:02:14) before the HTML report (07:02:31).
    func testDemoReportsOfOneMinuteSortBySeconds() throws {
        let profile = DemoData.org.profile
        let workbook = "jamf_report_\(profile)_2026-04-20_070214.xlsx"
        let html = "jamf_report_\(profile)_2026-04-20_070231.html"
        let oldestFirst = TableSort.sorted(
            DemoData.generatedReports,
            by: TableSort<Report>(column: ReportsView.Column.generated.rawValue),
            value: ReportsView.sortValue
        ).map(\.name)
        XCTAssertLessThan(
            try XCTUnwrap(oldestFirst.firstIndex(of: workbook)),
            try XCTUnwrap(oldestFirst.firstIndex(of: html)))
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

    /// The demo's rows carry the times themselves: a date read from the text would roll a run more
    /// than a week old into next year.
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
                schedule.nextDate.map(FileDisplay.shortDate) ?? "—", schedule.next, schedule.name)
            XCTAssertEqual(
                schedule.lastDate.map(FileDisplay.shortDate) ?? "—", schedule.last, schedule.name)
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
        var row = schedule("a", last: FileDisplay.shortDate(old), lastDate: old)
        row.launchAgentLabel = "label.a"
        let run = RunHistoryService.RunSummary(
            logURL: URL(fileURLWithPath: "/dev/null"), label: "label.a", name: "a", date: new,
            exitCode: 0, status: .ok, duration: nil)
        let updated = WorkspaceStore.withLastRuns([row], ["label.a": run])
        XCTAssertEqual(updated.first?.lastDate, new)
        XCTAssertEqual(updated.first?.last, FileDisplay.shortDate(new))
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

    // MARK: - The sorted bodies

    /// 130 findings: the cap keeps the worst 100 whatever the table is sorted by, and the sort
    /// only orders those (D6). A sort over all 130 and then a cut would drop critical findings
    /// from a table sorted by policy name.
    func testTheCapPicksTheRowsAndTheSortOnlyOrdersThem() {
        let critical = (0..<30).map { finding(String(format: "c%03d", $0), "critical") }
        let warning = (0..<50).map { finding(String(format: "w%03d", $0), "warning") }
        let info = (0..<50).map { finding(String(format: "i%03d", $0), "info") }
        let input = info + warning + critical
        let byName = TableSort<PolicyFinding>(column: "policy", order: .reverse)

        let shown = PolicyProfileView.sortedShownFindings(input, by: byName)

        XCTAssertEqual(shown.count, 100)
        XCTAssertEqual(shown.filter { $0.severity == "critical" }.count, 30)
        XCTAssertEqual(shown.filter { $0.severity == "warning" }.count, 50)
        XCTAssertEqual(shown.filter { $0.severity == "info" }.count, 20)
        XCTAssertEqual(
            shown.map(\.policy),
            shown.map(\.policy).sorted { $0.localizedStandardCompare($1) == .orderedDescending },
            "the kept rows are in the sort's order")
        XCTAssertEqual(
            PolicyProfileView.sortedShownFindings(input, by: nil).map(\.id),
            PolicyProfileView.shownFindings(input).map(\.id), "no sort: the cap's own order")
    }

    /// A group without an id keeps a row id of its position, and each row joins its own detail.
    func testGroupRowsKeepTheirIndexAndJoinTheirDetail() {
        let snapshot = GroupInventoryService.Snapshot(
            advancedMobileSearches: [],
            classicComputerGroups: [groupRow(nil, "loose"), groupRow(7, "seven")],
            classicMobileGroups: [groupRow(7, "mobile seven")], decodedAnySource: true,
            sourceFile: nil, snapshotDate: nil,
            computerDetails: [7: detail(members: 4, unused: true)],
            mobileDetails: [7: detail(members: 9)])

        let computer = GroupsView.groupRows(
            snapshot.classicComputerGroups, snapshot: snapshot, platform: .computer)
        let mobile = GroupsView.groupRows(
            snapshot.classicMobileGroups, snapshot: snapshot, platform: .mobile)

        XCTAssertEqual(computer.map(\.id), ["group_index_0", "group_7"])
        XCTAssertEqual(computer.map(\.index), [0, 1])
        XCTAssertEqual(computer[0].detail, detail(members: nil), "no id: no detail")
        XCTAssertEqual(computer[1].detail.memberCount, 4)
        XCTAssertEqual(mobile[0].detail.memberCount, 9, "a mobile group joins the mobile details")
    }

    func testSearchRowsKeepTheirIndexWhenSorted() {
        func search(_ id: String?, _ fields: [String]?) -> AdvancedMobileSearchRow {
            AdvancedMobileSearchRow(
                id: id, name: id ?? "loose", criteria: nil, displayFields: fields, siteId: nil)
        }
        let rows = [search("a", ["x"]), search(nil, ["x", "y", "z"]), search("c", nil)]

        let sorted = GroupsView.sortedSearches(
            rows, by: TableSort(column: "displayFields", order: .reverse))

        XCTAssertEqual(sorted.map(\.index), [1, 0, 2], "most fields first, none last")
        XCTAssertEqual(sorted.map(\.id), ["search_index_1", "search_a", "search_c"])
        XCTAssertEqual(GroupsView.sortedSearches(rows, by: nil).map(\.index), [0, 1, 2])
    }

    /// The Next up callout names the enabled schedule that runs soonest, else the first enabled
    /// one (a live Mac whose rows have no time yet), else the first row.
    func testNextUpNamesTheSoonestEnabledSchedule() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var off = schedule("off", nextDate: base.addingTimeInterval(60))
        off.enabled = false
        let soon = schedule("soon", nextDate: base.addingTimeInterval(3_600))
        let later = schedule("later", nextDate: base.addingTimeInterval(86_400))
        let undated = schedule("undated")
        let now = base.addingTimeInterval(-60)
        XCTAssertEqual(
            SchedulesView.nextUp(in: [later, off, soon, undated], after: now)?.name, "soon")
        XCTAssertEqual(SchedulesView.nextUp(in: [off, undated, later], after: now)?.name, "later")
        XCTAssertEqual(SchedulesView.nextUp(in: [off, undated], after: now)?.name, "undated")
        XCTAssertEqual(SchedulesView.nextUp(in: [off], after: now)?.name, "off",
                       "nothing enabled: the first")
        XCTAssertNil(SchedulesView.nextUp(in: [], after: now))
        // The health pass dates are frozen while the clock runs: one already past is not next.
        let afterSoon = base.addingTimeInterval(7_200)
        XCTAssertEqual(SchedulesView.nextUp(in: [soon, later], after: afterSoon)?.name, "later")
        let everyDatePast = base.addingTimeInterval(172_800)
        XCTAssertEqual(SchedulesView.nextUp(in: [soon, later], after: everyDatePast)?.name,
                       "soon", "every date past: the earliest, shown as a dash by the countdown")
    }

    func testTheCountdownReadsDaysHoursAndMinutesAndADashWhenNothingIsAhead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func text(_ seconds: Double?) -> String {
            SchedulesView.countdownString(
                now: now, next: seconds.map(now.addingTimeInterval),
                locale: Locale(identifier: "en"))
        }
        let day: Double = 86_400, hour: Double = 3_600, minute: Double = 60
        XCTAssertEqual(text(2 * day + 3 * hour + 5 * minute), "2d 3h 5m")
        XCTAssertEqual(text(3 * hour + 5 * minute), "3h 5m")
        XCTAssertEqual(text(59), "0m")
        XCTAssertEqual(text(0), "—", "due now is not ahead")
        XCTAssertEqual(text(-60), "—")
        XCTAssertEqual(text(nil), "—")
    }

    /// The bar fills from the last run, or from a day before the next one, and stays in 0...1.
    func testTheIntervalBarFillsBetweenTheLastAndTheNextRun() {
        let next = Date(timeIntervalSince1970: 1_800_000_000)
        let last = next.addingTimeInterval(-1_000)
        func progress(at offset: Double, last: Date?) -> Double {
            SchedulesView.intervalProgress(
                now: next.addingTimeInterval(offset), next: next, last: last)
        }
        XCTAssertEqual(progress(at: -500, last: last), 0.5, accuracy: 1e-9)
        XCTAssertEqual(progress(at: -43_200, last: nil), 0.5, accuracy: 1e-9, "a day before")
        XCTAssertEqual(progress(at: 100, last: last), 1, "past due: full")
        XCTAssertEqual(progress(at: -5_000, last: last), 0, "before the last run: empty")
        XCTAssertEqual(progress(at: 0, last: next), 0, "a last run at the next: nothing to fill")
        XCTAssertEqual(
            SchedulesView.intervalProgress(now: next, next: nil, last: last), 0)
    }

    // MARK: - The seam

    func testStoredSortsRoundTripThroughEachTablesColumns() {
        let tables: [(default: String?, columns: [String])] = [
            (PolicyProfileView.findingDefaultSort.column, PolicyProfileView.findingColumns),
            (nil, PolicyProfileView.profileColumns), (nil, GroupsView.groupColumns),
            (nil, GroupsView.searchColumns), (BackupsView.defaultSort.column, BackupsView.sortColumns),
            (ReportsView.defaultSort.column, ReportsView.sortColumns),
            (nil, SchedulesView.sortColumns), (nil, SchoolADECard.sortColumns),
            (AuditView.findingDefaultSort.column, AuditView.findingColumns),
            (AuditView.hygieneDefaultSort.column, AuditView.hygieneColumns),
            (nil, AuditView.duplicateColumns),
        ]
        for table in tables {
            XCTAssertFalse(table.columns.isEmpty, "a table with no columns round-trips nothing")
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
        let sortedRows = TableSort.sorted(
            rows, by: TableSort<Int>(column: "n"), value: { n, _ in .number(Double(n)) })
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

    /// A sort that finishes while the main actor is busy and is cancelled before it is free is
    /// dropped: the check runs on the main actor, in the turn that would assign the result. Off
    /// the main actor the check ran as the sort ended, before the cancel, and the stale result
    /// was kept (the older of two sorts could then overwrite the newer one).
    func testASortCancelledWhileItsResultWaitsForTheMainActorIsDropped() async {
        let rows = [3, 1, 2]
        let began = expectation(description: "the sort reads its first key")
        let go = DispatchSemaphore(value: 0)
        let keysRead = DispatchSemaphore(value: 0)
        let reads = LockedCounter()
        let value: @Sendable (Int, String) -> SortValue? = { n, _ in
            // The sort reads each row's key once, then only compares: the last read means the
            // sort is about to end. It waits for the test at the first read, so the test knows
            // the sort is running off the main actor before it takes the main actor.
            let read = reads.increment()
            if read == 1 {
                began.fulfill()
                _ = go.wait(timeout: .now() + 10)
            }
            if read == rows.count { keysRead.signal() }
            return .number(Double(n))
        }
        let task = Task {
            await SortedRows<Int>.built(source: rows, by: TableSort(column: "n"), value: value)
        }
        // Suspends until the task has run and its sort has started: nothing here depends on
        // which of the two the executor picks first.
        await fulfillment(of: [began], timeout: 10)
        // The sort ends meanwhile, and its result waits for the main actor, which this test
        // keeps until it awaits the task: it cancels first.
        go.signal()
        let finished = Self.waitBlocking(keysRead)
        task.cancel()
        XCTAssertTrue(finished, "the sort read every key")
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(reads.value, rows.count, "the sort ran: its result was dropped, not skipped")
    }

    /// A build whose task is cancelled before it starts never sorts: the main actor is kept
    /// until the task is cancelled, so its first turn finds the cancellation.
    func testASortCancelledBeforeItStartsNeverRuns() async {
        let reads = LockedCounter()
        let value: @Sendable (Int, String) -> SortValue? = { n, _ in
            _ = reads.increment()
            return .number(Double(n))
        }
        let task = Task {
            await SortedRows<Int>.built(source: [3, 1, 2], by: TableSort(column: "n"), value: value)
        }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(reads.value, 0, "a cancelled build does not run its sort")
    }

    /// Blocks the calling thread (here the main actor, on purpose) until `signal` fires; false
    /// after ten seconds. A plain function, since `DispatchSemaphore.wait` is unavailable from
    /// an async body.
    private nonisolated static func waitBlocking(_ signal: DispatchSemaphore) -> Bool {
        signal.wait(timeout: .now() + 10) == .success
    }

    /// A count several threads bump, for tests that watch a `@Sendable` closure.
    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() -> Int { lock.withLock { count += 1; return count } }
    }
}
