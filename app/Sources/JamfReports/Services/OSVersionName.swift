import Foundation

/// The one spelling of a macOS version for anything that counts Macs by version.
///
/// Jamf reports the same release both ways: `26.7` (the About box) and `26.7.0`, so a
/// tally by raw string lists one release twice. A dotted number whose third component is
/// `0` loses it; every other string is left as written.
enum OSVersionName {

    struct Row: Sendable, Equatable {
        var version: String
        var count: Int
        var pct: Double
    }

    /// A share as jamf-cli prints it (`"41.2%"`); 0 when it is not a number.
    static func percent(_ text: String) -> Double {
        Double(text.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) ?? 0
    }

    /// False for a blank version and for jamf-cli's literal "Unknown" (a Mac with no
    /// inventory): Jamf did not measure it, so no distribution counts it.
    static func isMeasured(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.caseInsensitiveCompare("unknown") != .orderedSame
    }

    static func normalized(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "0", parts.allSatisfy(isDigits) else { return text }
        return "\(parts[0]).\(parts[1])"
    }

    /// `rows` with the rows of one release combined (counts and shares add), in order of
    /// first appearance. A row with no measured version is left out.
    static func merged(_ rows: [Row]) -> [Row] {
        var merged: [Row] = []
        var position: [String: Int] = [:]
        for row in rows where isMeasured(row.version) {
            let name = normalized(row.version)
            if let index = position[name] {
                merged[index].count += row.count
                merged[index].pct += row.pct
            } else {
                position[name] = merged.count
                merged.append(Row(version: name, count: row.count, pct: row.pct))
            }
        }
        return merged
    }

    private static func isDigits(_ part: Substring) -> Bool {
        !part.isEmpty && part.allSatisfy { ("0"..."9").contains($0) }
    }
}

extension OSVersionName {
    /// The `@AppStorage` key for grouping a version donut's small slices (on when absent).
    static let groupsSmallVersionsKey = "groupSmallOSVersions"

    /// The slices a version donut keeps when grouping; the rest become one "Other" slice.
    static let donutSlices = 6

    /// Splits a donut's rows into the `keep` with the most Macs and the rest, in their own
    /// order. The newest version is always kept, so a new release's adoption stays visible.
    /// A rest of one row is not worth a slice of its own name, so nothing is grouped then.
    static func grouped<Row>(
        _ rows: [Row], keep: Int = donutSlices,
        version: (Row) -> String, count: (Row) -> Int
    ) -> (shown: [Row], rest: [Row]) {
        guard keep > 0, rows.count > keep + 1 else { return (rows, []) }
        let order = rows.indices.sorted { count(rows[$0]) > count(rows[$1]) }
        var kept = Set(order.prefix(keep))
        if let newest = rows.indices.max(by: {
            version(rows[$0]).compare(version(rows[$1]), options: .numeric) == .orderedAscending
        }), !kept.contains(newest), let smallest = order.prefix(keep).last {
            kept.remove(smallest)
            kept.insert(newest)
        }
        return (rows.indices.filter(kept.contains).map { rows[$0] },
                rows.indices.filter { !kept.contains($0) }.map { rows[$0] })
    }
}
