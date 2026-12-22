import Foundation

/// The count and range texts of an exported image (a slide, a chart PNG, a workbook chart).
/// An image renders in English whatever the app's language is, so these print English with
/// grouped digits ("1,234") and do not follow the screen's locale. A screen prints its counts
/// as plain digits, where a grouped English number would read as a decimal in German. Plain
/// functions with no actor, so the report engine and the SwiftUI exports share one text.
enum ExportText {
    /// A count as an exported image prints it: English, digits grouped ("1,234"), like the bar
    /// labels beside it.
    static func count(_ n: Int) -> String {
        n.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    /// A count and its noun as an exported image prints them: "1 device", "1,234 devices".
    static func counted(_ n: Int, _ one: String, _ many: String) -> String {
        n == 1 ? "1 \(one)" : "\(count(n)) \(many)"
    }

    /// "2026-11-06 → 2026-12-05 · 30 snapshots", or "2026-12-05 · 1 snapshot": the range line of
    /// a slide image and of the Trends export, one text for both.
    static func snapshotRange(first: Date, last: Date, count n: Int) -> String {
        let day = SummaryJSONParser.dateFormatter
        let from = day.string(from: first)
        if first == last { return "\(from) · 1 snapshot" }
        return "\(from) → \(day.string(from: last)) · \(counted(n, "snapshot", "snapshots"))"
    }

    /// The footer of an mSCP baseline's donut: the Macs it covers and, when the baseline names
    /// its rules, how many.
    static func complianceDonutFooter(total: Int, ruleCount: Int?) -> String {
        var footer = "Total systems: \(count(total))"
        if let ruleCount {
            footer += " · Baseline: \(counted(ruleCount, "auditable rule", "auditable rules"))"
        }
        return footer
    }

    /// The footer of a fleet compliance donut in the workbook.
    static func fleetBandsFooter(total: Int) -> String { "Total devices: \(count(total))" }

    /// The band trend's note on the Macs it leaves out (no area to stack them in); nil when none.
    static func bandTrendNoDataNote(_ noData: Int) -> String? {
        guard noData > 0 else { return nil }
        let macs = counted(noData, "Mac", "Macs")
        return "Not shown: \(macs) with no compliance data on the last day."
    }
}
