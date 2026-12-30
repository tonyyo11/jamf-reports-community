import XCTest
@testable import JamfReports

/// The day device ages are counted to (`JudgingDate`), and the report paths that must count to it
/// and not to the day they run.
final class JudgingDateTests: XCTestCase {

    private let run = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ days: Double) -> Date { run.addingTimeInterval(-days * 86_400) }

    private func file(_ date: Date?, supplies: Bool = true) -> JudgingDate.File {
        .init(date: date, suppliesDevices: supplies)
    }

    private func day(_ computers: JudgingDate.File, _ compliance: JudgingDate.File) -> Date {
        JudgingDate([computers, compliance], run: run).day
    }

    func testTheNewerOfTheSupplyingFilesNeverPastTheRun() {
        XCTAssertEqual(day(file(ago(9)), file(ago(3))), ago(3))
        XCTAssertEqual(day(file(ago(3)), file(ago(9))), ago(3))
        XCTAssertEqual(day(file(ago(-1)), file(ago(9))), run)
        XCTAssertEqual(day(file(ago(9)), file(ago(3), supplies: false)), ago(9))
        XCTAssertEqual(day(file(ago(3), supplies: false), file(ago(9))), ago(9))
    }

    func testASupplyingFileWithNoDateOrNoMacsAtAllCountsToTheRun() {
        XCTAssertEqual(day(file(nil), file(ago(3))), run)
        XCTAssertEqual(day(file(ago(9)), file(nil)), run, "compliance supplies, undated")
        XCTAssertEqual(day(file(ago(9), supplies: false), file(nil, supplies: false)), run)
        XCTAssertFalse(JudgingDate([file(ago(9)), file(nil)], run: run).isDated)
        XCTAssertFalse(JudgingDate([], run: run).isDated)
        XCTAssertTrue(JudgingDate([file(ago(9))], run: run).isDated)
    }

    func testADateAfterTheDayButNotAfterTheRunIsZeroDays() {
        let judging = JudgingDate([file(ago(3))], run: run)

        XCTAssertEqual(judging.wholeDays(since: ago(33.5)), 30)
        XCTAssertEqual(judging.wholeDays(since: ago(1)), 0)
        XCTAssertEqual(judging.wholeDays(since: run), 0)
        XCTAssertLessThan(judging.wholeDays(since: ago(-1)), 0, "after the run: the future")
    }

    /// The compiler lists the callers of the stale rule; these take a plain `Date` and it cannot.
    func testNoReportPathHandsItsOwnDayToAnAgeCount() throws {
        let names = [
            "wholeDays", "ContactGap.of", "contactGap", "MobileSummary.isStale", "isStale(atDays",
            "daysSinceCheckin", "staleCount", "StaleAgeCounts.measure", "recordFromComputer",
        ]
        let ownDay = try NSRegularExpression(
            pattern: #"\b(now|to|asOf):\s*(self\.)?(now\b|Date\(\))"#)
        let engine = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Engine", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: engine.path).filter {
            // `ReportEngine.swift` writes the daily summary, which counts the same ages.
            (["HtmlReport", "CoreDashboard", "SchoolDashboard", "ManagementReport"]
                .contains(where: $0.hasPrefix) && $0.hasSuffix(".swift"))
                || $0 == "ReportEngine.swift"
        }
        XCTAssertGreaterThanOrEqual(files.count, 8, "the scan no longer finds the report paths")
        var calls = 0
        var packageAges = 0
        var failureAges = 0
        for name in files {
            let text = try String(
                contentsOf: engine.appendingPathComponent(name), encoding: .utf8)
            packageAges += text.components(separatedBy: "daysSinceDate(").count - 1
            failureAges += text.components(separatedBy: "daysAgo(from:").count - 1
            for call in names {
                for arguments in Self.arguments(of: call, in: text) {
                    calls += 1
                    // The enrollment safety net asks what is enrolled today.
                    if call == "recordFromComputer" { continue }
                    XCTAssertNil(
                        ownDay.firstMatch(
                            in: arguments,
                            range: NSRange(arguments.startIndex..., in: arguments)),
                        "\(name): \(call)(\(arguments)) counts to the report's own day")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(calls, 10, "the scan no longer finds the calls")
        XCTAssertEqual(packageAges, 2, "`daysSinceDate` counts to today: package age only")
        XCTAssertEqual(failureAges, 2, "`daysAgo` counts to today: patch and update failure rows")
    }

    /// The text between the parentheses of every `call(` in `text`; `call` may already hold its
    /// opening parenthesis.
    private static func arguments(of call: String, in text: String) -> [String] {
        let opening = call.contains("(") ? call : call + "("
        var found: [String] = []
        var rest = text[...]
        while let hit = rest.range(of: opening) {
            rest = rest[hit.upperBound...]
            var depth = 1
            var index = rest.startIndex
            while index < rest.endIndex, depth > 0 {
                if rest[index] == "(" { depth += 1 }
                if rest[index] == ")" { depth -= 1 }
                index = rest.index(after: index)
            }
            found.append(String(rest[..<index].dropLast()))
        }
        return found
    }
}
