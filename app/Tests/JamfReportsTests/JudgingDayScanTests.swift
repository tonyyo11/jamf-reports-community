import XCTest

/// Ages are counted to one judging day: the data's file date, never past the reader's clock
/// (`JudgingDate.file(_:run:)`). A file date handed to an age function as that day counts past the
/// clock when the file is stamped ahead. This scan reads each `now:` and `judging:` value that
/// names a file date. It does not see a date renamed first, nor `asOf:`, which here mostly labels
/// a printed date; the behaviour tests in `DeviceAgeDateTests` pin the sites themselves.
final class JudgingDayScanTests: XCTestCase {
    /// A `now:` or `judging:` value: to its own comma or bracket, or to its line's end unless the
    /// next line goes on with it.
    private static let argument = #"\b(?:now|judging):\s*((?:[^(),\[\]{}\n]|\n(?=\s*[?:.&|])"#
        + #"|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)|\[[^\[\]]*\])*)"#

    /// The names this code gives a date read from a file.
    private static let fileDate = #"\b(inventoryDate|devicesDate|rowsDate|complianceDate"#
        + #"|computersDate|eaResultsDate|collected|sourceDates|judgedAt|parsedDate|snapshotDate"#
        + #"|measuredAt|asOf(?!\.)|(snapshot|file|latest|newest)\??\.date)\b"#

    /// Sites per file that count from a date as it is, on purpose. A new one is listed only
    /// with why.
    private static let allowed: [String: Int] = [
        // A stored day is counted at its own file's date.
        "JamfReports/Engine/ReportEngine+SchoolBackfill.swift": 1,
        "JamfReports/Services/TrendStore+MobileBackfill.swift": 1,
        // A stored summary's credential days are counted from its own date.
        "JamfReports/Models/ServerHealthSummaryFigures.swift": 1,
        // `mergeRecords` takes its clock under this name; only a stored day passes a file date.
        "JamfReports/Services/DeviceInventoryService.swift": 2,
        // No stale question is asked there: `staleDays: 0`.
        "JamfReports/Services/FleetDeviceStore.swift": 1
    ]

    /// The 1-based lines of `source` where a file date is the judging day without the rule.
    static func sites(in source: String) throws -> [Int] {
        let code = source.replacingOccurrences(
            of: #"(?m)^[ \t]*//.*$|//[^\n"]*$"#, with: "", options: .regularExpression)
        let names = try NSRegularExpression(pattern: fileDate)
        return try NSRegularExpression(pattern: argument)
            .matches(in: code, range: NSRange(code.startIndex..., in: code))
            .compactMap { match in
                guard let whole = Range(match.range, in: code),
                      let range = Range(match.range(at: 1), in: code) else { return nil }
                let value = String(code[range])
                let all = NSRange(value.startIndex..., in: value)
                guard names.firstMatch(in: value, range: all) != nil,
                      !value.contains("JudgingDate("),
                      !(value.contains(".file(") && value.contains("run:"))
                else { return nil }
                return code[..<whole.lowerBound].utf8.count { $0 == UInt8(ascii: "\n") } + 1
            }
    }

    func testNoFileDateIsTheJudgingDayUnclamped() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil))
        var visited = 0
        var found: Set<String> = []
        for case let url as URL in files where url.pathExtension == "swift" {
            visited += 1
            let name = String(url.path.dropFirst(root.path.count + 1))
            let lines = try Self.sites(in: String(contentsOf: url, encoding: .utf8))
            if lines.isEmpty { continue }
            found.insert(name)
            XCTAssertEqual(
                lines.count, Self.allowed[name, default: 0],
                "app/Sources/\(name) lines \(lines): a file date is passed as the judging day. "
                    + "Pass `JudgingDate.file(date, run: clock)` or its `.day`, so a file "
                    + "stamped ahead never counts past the clock. A site that counts a stored "
                    + "day at its own date goes in `allowed`, with why.")
        }
        XCTAssertGreaterThan(visited, 50, "the walk visited nothing")
        XCTAssertEqual(Set(Self.allowed.keys).subtracting(found), [], "stale allowance")
    }

    func testTheScanSeesEachForm() throws {
        for text in [
            "context(staleDays: days, now: loaded.inventoryDate ?? now),",
            "now: demoMode ? DemoData.referenceDate : collected, scope: scope)",
            "now: demoMode\n    ? DemoData.referenceDate\n    : school.devicesDate)",
            "rule.isStale(inputs, judging: .now(parsedDate))",
            "rule.isStale(inputs, judging: JudgingDate.now(newest?.date ?? now))"
        ] {
            XCTAssertEqual(try Self.sites(in: text).count, 1, text)
        }
        for text in [
            "now: JudgingDate.file(collected, run: settings.now).day)",
            "judging: .file(judgedAt[source], run: readAt)",
            "now: Self.expiryJudgedAt(facts), judging: asOf.checkIns)",
            "// now: inventoryDate",
            "let now: Date\n    let collected: Date"
        ] {
            XCTAssertEqual(try Self.sites(in: text), [], text)
        }
    }
}
