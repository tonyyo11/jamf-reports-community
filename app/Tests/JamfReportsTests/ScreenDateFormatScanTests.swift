import XCTest

/// A date on a screen follows the Mac's region, so no view or theme file builds one from a fixed
/// pattern, pins English, or shows a stored day as it is written (cut out of its text, or
/// rendered by the summary parser's formatter). A fixed form there is listed with why.
final class ScreenDateFormatScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// File and the lines in it that keep a fixed pattern, with why.
    private static let fixed: [String: (lines: Int, why: String)] = [
        "DashboardChartExport.swift": (3, "an exported image and its stamp, English like a report"),
        "TrendsView.swift": (1, "English only when text leaves the app, else the region"),
        "ExtensionAttributesView.swift": (2, "the day inside the exported chart image, like a report"),
        "IssuesBlock.swift": (3, "day keys compared with stored days, two of them today's"),
        "MobileDevicesSection.swift": (1, "a day key, compared with stored days"),
        "OverviewChangesCard.swift": (1, "today's day key, compared with the changes' day"),
        "OverviewView+Sections.swift": (1, "today's day key, compared with the changes' day"),
        "PresentView+Steps.swift": (1, "a day key, compared with the changes' day"),
        "SchoolOverviewView.swift": (1, "today's day key, compared with the changes' day"),
    ]

    func testNoScreenBuildsADateFromAFixedPattern() throws {
        var found: [String: Int] = [:]
        for folder in ["Views", "Theme"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: Self.sources.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                let hits = text.components(separatedBy: "\n")
                    .filter {
                        $0.contains(".dateFormat =") || $0.contains("Locale(identifier: \"en_US")
                            || $0.contains("[0..<10]")
                            || ($0.contains("SummaryJSONParser.dateFormatter")
                                && !$0.contains("date(from"))
                    }.count
                if hits > 0 { found[url.lastPathComponent] = hits }
            }
        }
        XCTAssertEqual(
            found, Self.fixed.mapValues(\.lines),
            "use FileDisplay.date, .day or .shortDate on a screen, or list the file with its reason")
    }
}
