import SwiftUI

/// What a table column sorts by. Three kinds cover every table: a percentage or a rank is a
/// `number`, a version is `text` (`localizedStandardCompare` reads "16.115" above "16.99").
enum SortValue: Sendable, Equatable {
    case text(String), number(Double), date(Date)

    /// A value is absent, never "" or 0: a dash, Unknown or a count nobody reported sorts last.
    static func nonEmpty(_ text: String?) -> SortValue? {
        text.flatMap { $0.isEmpty ? nil : .text($0) }
    }

    /// Two values of one kind. Two of different kinds compare equal, so they fall to the
    /// caller's tie-break; a column holds one kind.
    func compare(_ other: SortValue) -> ComparisonResult {
        switch (self, other) {
        case let (.number(a), .number(b)):
            a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
        case let (.date(a), .date(b)): a.compare(b)
        case let (.text(a), .text(b)): a.localizedStandardCompare(b)
        default: .orderedSame
        }
    }

    /// A number that is not a number (a reading of "nan") is absent: it equals nothing, so it
    /// would break the order the rest keep.
    private var measured: SortValue? {
        if case .number(let n) = self, n.isNaN { return nil }
        return self
    }

    /// Whether `a` goes before `b`, nil on a tie. A missing value goes last in both directions.
    static func precedes(_ a: SortValue?, _ b: SortValue?, ascending: Bool) -> Bool? {
        switch (a?.measured, b?.measured) {
        case (nil, nil): return nil
        case (nil, _): return false
        case (_, nil): return true
        case let (a?, b?):
            let order = a.compare(b)
            return order == .orderedSame ? nil : ascending == (order == .orderedAscending)
        }
    }
}

/// A table's sort token. The table never sorts: `compare` says "same" and the view sorts
/// through `sorted`, so one rule holds for every table. The column is a fixed English id
/// from the table's own `Column` enum, never a localized title, because it is also stored.
struct TableSort<Row>: SortComparator, Sendable {
    var column: String
    var order: SortOrder = .forward

    func compare(_ lhs: Row, _ rhs: Row) -> ComparisonResult { .orderedSame }

    var ascending: Bool { order == .forward }

    /// `<column>:asc` or `<column>:desc`, the form kept in `UserDefaults`.
    var stored: String { "\(column):\(ascending ? "asc" : "desc")" }

    /// The token for a stored string, or nil when it is unreadable or names a column the
    /// table no longer draws, so the caller falls back to the table's default.
    static func parse(_ raw: String, columns: [String]) -> TableSort? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, columns.contains(String(parts[0])) else { return nil }
        switch parts[1] {
        case "asc": return TableSort(column: String(parts[0]), order: .forward)
        case "desc": return TableSort(column: String(parts[0]), order: .reverse)
        default: return nil
        }
    }

    /// A table's `sortOrder` over its stored string (`@AppStorage("tableSort.<table>")`): the
    /// stored sort, else `defaultSort`, else empty (a source-ordered table opens unsorted).
    /// A click writes the new token; an empty `sortOrder` clears the stored string.
    static func binding(
        raw: Binding<String>, default defaultSort: TableSort?, columns: [String]
    ) -> Binding<[TableSort]> {
        Binding(
            get: { (parse(raw.wrappedValue, columns: columns) ?? defaultSort).map { [$0] } ?? [] },
            set: { raw.wrappedValue = $0.first?.stored ?? "" })
    }

    /// `rows` in `sort`'s order, or as given with no sort. Ties keep the given order, which is the
    /// table's default (Swift's sort is not stable). A column must hold one kind of value: two
    /// kinds compare equal, which is not an order.
    static func sorted(
        _ rows: [Row], by sort: TableSort?, value: (Row, String) -> SortValue?
    ) -> [Row] {
        guard let sort else { return rows }
        let keyed = rows.enumerated().map { (index: $0.offset, row: $0.element,
                                              value: value($0.element, sort.column)) }
        return keyed.sorted { lhs, rhs in
            SortValue.precedes(lhs.value, rhs.value, ascending: sort.ascending)
                ?? (lhs.index < rhs.index)
        }.map(\.row)
    }
}

extension TableSort where Row: Sendable {
    /// `sorted` off the main actor, for a table too large to sort in `body`.
    static func sortedOffMain(
        _ rows: [Row], by sort: TableSort?, value: @escaping @Sendable (Row, String) -> SortValue?
    ) async -> [Row] {
        await Task.detached(priority: .userInitiated) {
            AppLogger.signpost("table-sort") { sorted(rows, by: sort, value: value) }
        }.value
    }
}

/// Rows sorted off the main actor and what they were sorted from. A table shows them only while
/// they still match the rows and sort now wanted, and the rows as they come until then, so a
/// frame is never stale and never empty.
struct SortedRows<Row: Equatable & Sendable>: Equatable, Sendable {
    private var source: [Row] = []
    private var sort = ""
    private var rows: [Row] = []

    init() {}

    init(source: [Row], sort: String, rows: [Row]) {
        (self.source, self.sort, self.rows) = (source, sort, rows)
    }

    func shown(for source: [Row], sort: String) -> [Row] {
        self.source == source && self.sort == sort ? rows : source
    }

    /// `source` sorted off the main actor by `sort`, tagged with that sort's own stored form;
    /// nil when the task was cancelled meanwhile, so a superseded result is never kept. On the
    /// main actor so the cancellation check runs after the hop back, in the same turn as the
    /// caller's assignment: a sort superseded while its result waited to resume cannot then
    /// overwrite the newer one.
    @MainActor
    static func built(
        source: [Row], by sort: TableSort<Row>?,
        value: @escaping @Sendable (Row, String) -> SortValue?
    ) async -> SortedRows? {
        let rows = await TableSort.sortedOffMain(source, by: sort, value: value)
        return Task.isCancelled
            ? nil : SortedRows(source: source, sort: sort?.stored ?? "", rows: rows)
    }
}
