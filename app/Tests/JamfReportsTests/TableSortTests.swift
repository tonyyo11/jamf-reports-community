import SwiftUI
import XCTest
@testable import JamfReports

@MainActor
final class TableSortTests: XCTestCase {
    private final class Box { var raw = "" }

    private struct Row: Equatable { let name: String; let count: Int?; let version: String?
        let seen: Date? }

    private func value(_ row: Row, _ column: String) -> SortValue? {
        switch column {
        case "name": SortValue.nonEmpty(row.name)
        case "count": row.count.map { .number(Double($0)) }
        case "version": SortValue.nonEmpty(row.version)
        case "seen": row.seen.map { .date($0) }
        default: nil
        }
    }

    private func sorted(
        _ rows: [Row], _ column: String, _ order: SortOrder = .forward
    ) -> [String] {
        TableSort.sorted(
            rows, by: TableSort(column: column, order: order), value: value).map(\.name)
    }

    private let rows = [
        Row(name: "c", count: 3, version: "16.99", seen: Date(timeIntervalSince1970: 300)),
        Row(name: "none", count: nil, version: nil, seen: nil),
        Row(name: "a", count: 10, version: "16.115", seen: Date(timeIntervalSince1970: 100)),
        Row(name: "b", count: 1, version: "9.1", seen: Date(timeIntervalSince1970: 200)),
    ]

    /// The missing value goes last whichever way the column runs, and the order of the rest
    /// flips: a `KeyPathComparator` puts nil first going forward (P6).
    func testAbsentGoesLastInBothDirections() {
        XCTAssertEqual(sorted(rows, "count"), ["b", "c", "a", "none"])
        XCTAssertEqual(sorted(rows, "count", .reverse), ["a", "c", "b", "none"])
        XCTAssertEqual(sorted(rows, "seen"), ["a", "b", "c", "none"])
        XCTAssertEqual(sorted(rows, "seen", .reverse), ["c", "b", "a", "none"])
    }

    /// Numbers sort as numbers, not as text ("10" would come before "3"), and versions in
    /// version order ("16.115" above "16.99", "9.1" below both).
    /// A reading of "nan" parses as a number that equals nothing; it is absent, so the rest
    /// keep a strict order (the Devices table reads such text as a number).
    func testANotANumberIsAbsentInBothDirections() {
        let nan = SortValue.number(.nan)
        XCTAssertEqual(SortValue.precedes(nan, .number(1), ascending: true), false)
        XCTAssertEqual(SortValue.precedes(.number(1), nan, ascending: false), true)
        XCTAssertNil(SortValue.precedes(nan, nan, ascending: true))
        let keyed = ["x": SortValue.number(2), "n": nan, "y": SortValue.number(1)]
        let order = TableSort.sorted(
            ["n", "x", "y"], by: TableSort<String>(column: "v"), value: { row, _ in keyed[row] })
        XCTAssertEqual(order, ["y", "x", "n"])
    }

    func testNumbersAndVersionsSortByValue() {
        XCTAssertEqual(Array(sorted(rows, "count").prefix(3)), ["b", "c", "a"])
        XCTAssertEqual(sorted(rows, "version"), ["b", "c", "a", "none"])
        XCTAssertEqual(sorted(rows, "version", .reverse), ["a", "c", "b", "none"])
    }

    /// Equal values keep the table's own order in both directions: a descending sort does not
    /// reverse a tie, and the sort is not left to Swift's unstable one.
    func testTiesKeepTheDefaultOrderBothWays() {
        let tied = (0..<40).map { Row(name: "r\($0)", count: $0 % 2, version: nil, seen: nil) }
        let evens = tied.filter { $0.count == 0 }.map(\.name)
        let odds = tied.filter { $0.count == 1 }.map(\.name)
        XCTAssertEqual(sorted(tied, "count"), evens + odds)
        XCTAssertEqual(sorted(tied, "count", .reverse), odds + evens)
    }

    func testNoSortAndAnUnknownColumnKeepTheGivenOrder() {
        let given = rows.map(\.name)
        XCTAssertEqual(TableSort<Row>.sorted(rows, by: nil, value: value).map(\.name), given)
        XCTAssertEqual(sorted(rows, "nonsense"), given, "every value absent is a tie all round")
    }

    /// The Devices sort and the tables share one rule, so a missing value is last there too.
    func testPrecedesOnTheSharedRule() {
        XCTAssertEqual(SortValue.precedes(.number(1), .number(2), ascending: true), true)
        XCTAssertEqual(SortValue.precedes(.number(1), .number(2), ascending: false), false)
        XCTAssertEqual(SortValue.precedes(nil, .number(2), ascending: true), false)
        XCTAssertEqual(SortValue.precedes(nil, .number(2), ascending: false), false)
        XCTAssertEqual(SortValue.precedes(.text("x"), nil, ascending: false), true)
        XCTAssertNil(SortValue.precedes(nil, nil, ascending: true))
        XCTAssertNil(SortValue.precedes(.number(2), .number(2), ascending: true))
        XCTAssertNil(SortValue.precedes(.number(2), .text("2"), ascending: true),
                     "two kinds have no order between them")
    }

    func testStoredFormRoundTripsAndFallsBack() {
        let columns = ["name", "count"]
        for order in [SortOrder.forward, .reverse] {
            let token = TableSort<Row>(column: "count", order: order)
            XCTAssertEqual(TableSort<Row>.parse(token.stored, columns: columns), token)
        }
        XCTAssertEqual(TableSort<Row>(column: "name", order: .reverse).stored, "name:desc")
        let unreadable = [
            "", "name", "name:", "name:up", "gone:asc", "name:asc:asc", ":asc", "NAME:asc",
        ]
        for bad in unreadable {
            XCTAssertNil(TableSort<Row>.parse(bad, columns: columns), bad)
        }
    }

    func testBindingReadsTheStoredSortOrTheDefaultAndWritesTheNewOne() {
        let box = Box()
        let rawBinding = Binding(get: { box.raw }, set: { box.raw = $0 })
        let columns = ["name", "count"]
        let opened = TableSort<Row>(column: "name")
        let sortOrder = TableSort<Row>.binding(raw: rawBinding, default: opened, columns: columns)
        XCTAssertEqual(sortOrder.wrappedValue, [opened])

        sortOrder.wrappedValue = [TableSort(column: "count", order: .reverse)]
        XCTAssertEqual(box.raw, "count:desc")
        XCTAssertEqual(sortOrder.wrappedValue, [TableSort(column: "count", order: .reverse)])

        box.raw = "removed:asc"
        XCTAssertEqual(sortOrder.wrappedValue, [opened], "a column no longer drawn falls back")

        let unsorted = TableSort<Row>.binding(raw: rawBinding, default: nil, columns: columns)
        XCTAssertEqual(unsorted.wrappedValue, [], "a source-ordered table opens unsorted")
        unsorted.wrappedValue = []
        XCTAssertEqual(box.raw, "", "an empty sort order clears the stored one")
    }
}
