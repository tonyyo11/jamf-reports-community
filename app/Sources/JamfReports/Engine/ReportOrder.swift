import Foundation

/// The order of names in anything written to a file (workbook, HTML report, PDF, CSV, summary).
/// `localizedCaseInsensitiveCompare` and `localizedStandardCompare` follow the Mac's region, so
/// two Macs in different regions wrote the same report with rows in a different order ("Zebra"
/// before "Ärmel" on a Swedish Mac, after it on a US one). Both are pinned to `en_US`, which is
/// what a US Mac does, so a US Mac's reports are byte for byte what they were. Names shown only
/// on screen keep the localized compare.
enum ReportOrder {
    /// Not `.current`: a test on a US Mac cannot tell the two apart, so one pins the identifier.
    static let locale = Locale(identifier: "en_US")

    /// `localizedCaseInsensitiveCompare` under `en_US`.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.compare(rhs, options: [.caseInsensitive],
                    range: nil, locale: locale)
    }

    /// `localizedStandardCompare` under `en_US`: numbers by value ("Mac 2" before "Mac 10").
    static func natural(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.compare(rhs, options: [.caseInsensitive, .numeric, .widthInsensitive, .forcedOrdering],
                    range: nil, locale: locale)
    }

    static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        compare(lhs, rhs) == .orderedAscending
    }
}
