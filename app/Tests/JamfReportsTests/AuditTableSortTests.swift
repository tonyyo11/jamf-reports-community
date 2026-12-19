import SwiftUI
import XCTest
@testable import JamfReports

/// The value each Health Audit column sorts by (`AuditView+Sort.swift`), through the shared
/// `TableSort` rule. Class-level `@MainActor`: the column statics sit on `View` types, which
/// Swift 6.1 isolates to the main actor.
@MainActor
final class AuditTableSortTests: XCTestCase {
    private func finding(
        _ name: String, _ severity: String = "WARNING", affected: Int = 1,
        category: String = "security"
    ) -> AuditFinding {
        AuditFinding(
            name: name, affected: affected, category: category, recommendation: "Fix it.",
            severity: severity)
    }

    private func names(
        _ rows: [AuditFinding], _ column: AuditView.FindingColumn, _ order: SortOrder = .forward
    ) -> [String] {
        TableSort.sorted(
            rows, by: TableSort(column: column.rawValue, order: order),
            value: AuditView.findingSortValue).map(\.name)
    }

    private func ids(
        _ rows: [UnusedGroup], _ column: AuditView.HygieneColumn, _ order: SortOrder = .forward
    ) -> [String] {
        TableSort.sorted(
            rows, by: TableSort(column: column.rawValue, order: order),
            value: AuditView.hygieneSortValue).map(\.id)
    }

    private func group(
        _ id: String, name: String = "g", members: Int? = 1, type: String = "smart"
    ) -> UnusedGroup {
        UnusedGroup(id: id, name: name, memberCount: members, type: type, reason: nil)
    }

    /// Alphabetical raw text would give CRITICAL, INFO, OK, WARNING.
    func testSeveritySortsByRankNotByRawText() {
        let rows = [finding("w", "WARNING"), finding("i", "INFO"), finding("c", "CRITICAL"),
                    finding("ok", "OK")]
        XCTAssertEqual(names(rows, .severity), ["c", "w", "i", "ok"])
        XCTAssertEqual(names(rows, .severity, .reverse), ["ok", "i", "w", "c"])
    }

    /// Text that is none of the four words is absent, not ranked as Info (the row's own icon
    /// already reads "Unknown severity").
    func testAnUnknownSeveritySortsLastInBothDirections() {
        let rows = [finding("odd", "SEVERE"), finding("c", "CRITICAL"), finding("i", "info ")]
        XCTAssertEqual(names(rows, .severity), ["c", "i", "odd"])
        XCTAssertEqual(names(rows, .severity, .reverse), ["i", "c", "odd"])
        XCTAssertNil(AuditSeverity(known: ""))
        XCTAssertEqual(AuditSeverity("SEVERE"), .informational, "the row's own reading is kept")
    }

    /// `pro audit` names its count of commands "Failed MDM commands"; the table shows a longer
    /// label, and the column sorts by what it shows: by name it would come before "(b)".
    func testFindingSortsByTheLabelItShows() {
        let renamed = finding("failed mdm commands")
        let other = finding("Failed MDM commands (b)")
        XCTAssertNotEqual(renamed.label, renamed.name)
        XCTAssertEqual(names([renamed, other], .finding), [other.name, renamed.name])
    }

    /// A count of 0 that the table shows as a dash was not reported, so it sorts last both ways;
    /// an OK finding's 0 is a measured 0 and sorts first.
    func testAffectedSortsANotReportedCountLastNeverAsZero() {
        let notReported = finding("not reported", "CRITICAL", affected: 0)
        let passed = finding("passed", "OK", affected: 0)
        let some = finding("some", "WARNING", affected: 7)
        XCTAssertEqual(notReported.affectedDisplay, "—")
        XCTAssertNil(notReported.reportedAffected)
        XCTAssertEqual(passed.affectedDisplay, "0")
        XCTAssertEqual(some.affectedDisplay, "7")
        let rows = [notReported, some, passed]
        XCTAssertEqual(names(rows, .affected), ["passed", "some", "not reported"])
        XCTAssertEqual(names(rows, .affected, .reverse), ["some", "passed", "not reported"])
    }

    func testHygieneIDSortsAsANumberAndAnUnreadableOneLast() {
        let rows = [group("100"), group("9"), group("x"), group("10")]
        XCTAssertEqual(ids(rows, .id), ["9", "10", "100", "x"])
        XCTAssertEqual(ids(rows, .id, .reverse), ["100", "10", "9", "x"])
    }

    /// A group nobody counted is absent: it goes last in both directions, never as 0.
    func testAnUncountedGroupSortsLastNotAsZero() {
        let rows = [group("a", members: 0), group("b", members: nil), group("c", members: 7)]
        XCTAssertEqual(ids(rows, .members), ["a", "c", "b"])
        XCTAssertEqual(ids(rows, .members, .reverse), ["c", "a", "b"])
    }

    func testHygieneTypeAndMembersSort() {
        let rows = [group("1", members: 14, type: "static"), group("2", members: 0, type: "smart"),
                    group("3", members: 3, type: "Static")]
        XCTAssertEqual(ids(rows, .type), ["2", "1", "3"], "Smart before Static, ties in order")
        XCTAssertEqual(ids(rows, .members), ["2", "3", "1"])
        XCTAssertEqual(ids(rows, .members, .reverse), ["1", "3", "2"])
    }

    /// A group sorts by its newest record, and a group no record of which has a readable date
    /// goes last in either direction.
    func testDuplicateLastContactUsesTheNewestRecord() {
        func record(_ id: String, _ contact: String) -> DuplicateSerialService.Record {
            .init(recordId: id, name: "Mac \(id)", lastContact: contact)
        }
        let groups = [
            DuplicateSerialService.SerialGroup(
                serial: "A", records: [record("1", "2025-01-01T00:00:00Z"),
                                       record("2", "2025-03-01T00:00:00Z")]),
            DuplicateSerialService.SerialGroup(
                serial: "B", records: [record("3", "2025-02-01T00:00:00Z")]),
            DuplicateSerialService.SerialGroup(serial: "C", records: [record("4", "")]),
        ]
        func serials(_ order: SortOrder) -> [String] {
            TableSort.sorted(
                groups, by: TableSort(column: AuditView.DuplicateColumn.lastContact.rawValue,
                                      order: order),
                value: AuditView.duplicateSortValue).map(\.serial)
        }
        XCTAssertEqual(serials(.forward), ["B", "A", "C"])
        XCTAssertEqual(serials(.reverse), ["A", "B", "C"])
        // The cell shows the date the sort uses, and a dash when no record has one.
        XCTAssertEqual(
            DuplicateSerialsTable.newestContactDisplay(groups[0]),
            ISO8601Time.parse("2025-03-01T00:00:00Z")!
                .formatted(date: .abbreviated, time: .omitted), "a year, as the card shows")
        XCTAssertEqual(DuplicateSerialsTable.newestContactDisplay(groups[2]), "—")
        XCTAssertEqual(DuplicateSerialsTable.lastContactDisplay(groups[0]),
                       "2025-01-01T00:00:00Z, 2025-03-01T00:00:00Z")
    }

    /// A column whose value function returns nil for every row sorts nothing, and the other
    /// tests would still pass on a table that kept its order. The demo rows show each column
    /// reads a value.
    func testEveryColumnReadsAValueOnTheDemoRows() {
        for column in AuditView.FindingColumn.allCases {
            let read = DemoData.auditFindings.contains {
                AuditView.findingSortValue($0, column.rawValue) != nil
            }
            XCTAssertTrue(read, "findings \(column)")
        }
        for column in AuditView.HygieneColumn.allCases {
            let read = DemoData.unusedGroups.contains {
                AuditView.hygieneSortValue($0, column.rawValue) != nil
            }
            XCTAssertTrue(read, "hygiene \(column)")
        }
        let duplicate = DuplicateSerialService.SerialGroup(
            serial: "S",
            records: [.init(recordId: "1", name: "n", lastContact: "2025-01-01T00:00:00Z")])
        for column in AuditView.DuplicateColumn.allCases {
            XCTAssertNotNil(AuditView.duplicateSortValue(duplicate, column.rawValue), "\(column)")
        }
    }

    /// The stored ids are what users' defaults hold, so a rename strands a saved sort.
    func testTheStoredColumnIdsAndDefaultsAreFixed() {
        XCTAssertEqual(AuditView.findingColumns, ["finding", "severity", "category", "affected"])
        XCTAssertEqual(AuditView.hygieneColumns, ["name", "type", "id", "members"])
        XCTAssertEqual(AuditView.duplicateColumns, ["serial", "names", "lastContact"])
        XCTAssertEqual(AuditView.findingDefaultSort.stored, "finding:asc")
        XCTAssertEqual(AuditView.hygieneDefaultSort.stored, "name:asc")
    }

    /// The committed snapshot, read as the table reads it, sorts by every column.
    func testTheDuplicateSerialsFixtureSortsOnEveryColumn() throws {
        let snapshot = DuplicateSerialService.load(dataDir: TestFixtures.dir("jamf-cli-data"))
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertGreaterThan(snapshot.groups.count, 0)
        for column in AuditView.DuplicateColumn.allCases {
            let sorted = TableSort.sorted(
                snapshot.groups, by: TableSort(column: column.rawValue),
                value: AuditView.duplicateSortValue)
            XCTAssertEqual(Set(sorted.map(\.serial)), Set(snapshot.groups.map(\.serial)),
                           "\(column)")
            if column == .serial {
                XCTAssertEqual(sorted.map(\.serial), sorted.map(\.serial).sorted(), "serial order")
            }
            XCTAssertTrue(snapshot.groups.contains {
                AuditView.duplicateSortValue($0, column.rawValue) != nil
            }, "\(column) reads a value on the fixture")
        }
    }

    /// Last Contact sorts by the date the cell shows: newest first when reversed.
    func testTheDuplicateSerialsFixtureSortsLastContactNewestFirstWhenReversed() throws {
        let snapshot = DuplicateSerialService.load(dataDir: TestFixtures.dir("jamf-cli-data"))
        let newest = TableSort.sorted(
            snapshot.groups, by: TableSort(column: "lastContact", order: .reverse),
            value: AuditView.duplicateSortValue
        ).compactMap(AuditView.newestLastContact)
        XCTAssertGreaterThan(newest.count, 1)
        XCTAssertEqual(newest, newest.sorted(by: >))
    }

    /// `AuditFinding.csv` writes the rows it is given in order (the export button passes the
    /// source findings, not the sorted ones).
    func testCSVKeepsTheOrderItIsGiven() {
        let rows = [finding("zeta"), finding("alpha"), finding("mid")]
        let lines = AuditFinding.csv(rows).split(separator: "\n").dropFirst()
        XCTAssertEqual(lines.map { String($0.split(separator: ",")[1]) }, ["zeta", "alpha", "mid"])
    }
}
