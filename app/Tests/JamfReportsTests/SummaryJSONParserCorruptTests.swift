import Foundation
import XCTest
@testable import JamfReports

/// v2.1.1 review item #10: SummaryJSONParser.parseDirectory used
/// `compactMap { try? parse }` which silently drops corrupt summary files.
/// The fix replaces it with do/catch + AppLogger.engine.warning so a trend
/// gap becomes diagnosable. These tests verify the parse-then-filter contract.
final class SummaryJSONParserCorruptTests: XCTestCase {

    // MARK: - Helpers

    @discardableResult
    private func writeSummaryJSON(date: String, totalDevices: Int, to dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("summary_\(date).json")
        let json = """
        {"date":"\(date)","totalDevices":\(totalDevices),"staleCount":0,"source":"jamf-cli"}
        """
        try json.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SummaryParserTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - Tests

    func test_parseDirectory_dropsASummaryDatedPastTomorrow() throws {
        let dir = try makeDir()
        let today = SummaryJSONParser.dateFormatter.string(from: Date())
        try writeSummaryJSON(date: today, totalDevices: 5, to: dir)
        try writeSummaryJSON(date: "2999-01-01", totalDevices: 9, to: dir)
        XCTAssertEqual(SummaryJSONParser.parseDirectory(dir).map(\.date), [today])
    }

    func test_parseDirectory_dropsABodyThatDisagreesWithItsFileName() throws {
        let dir = try makeDir()
        let today = SummaryJSONParser.dateFormatter.string(from: Date())
        try writeSummaryJSON(date: today, totalDevices: 5, to: dir)
        let other = dir.appendingPathComponent("summary_2026-01-01.json")
        try #"{"date":"2026-01-02","totalDevices":1,"source":"jamf-cli"}"#
            .write(to: other, atomically: true, encoding: .utf8)
        XCTAssertEqual(SummaryJSONParser.parseDirectory(dir).map(\.date), [today])
    }

    func test_parseDirectory_dropsASummaryTwoDaysAhead() throws {
        let dir = try makeDir()
        // Noon: 50 h and the 26 h 5 min limit can share a day when run near midnight.
        let now = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())
            ?? Date()
        let ahead = SummaryJSONParser.dateFormatter.string(from: now.addingTimeInterval(50 * 3600))
        try writeSummaryJSON(date: ahead, totalDevices: 5, to: dir)
        XCTAssertTrue(SummaryJSONParser.parseDirectory(dir, now: now).isEmpty)
    }

    func test_parseDirectory_allowsADayAheadWithinTheZoneSpread() throws {
        let dir = try makeDir()
        let ahead = SummaryJSONParser.dateFormatter.string(from: Date().addingTimeInterval(20 * 3600))
        try writeSummaryJSON(date: ahead, totalDevices: 5, to: dir)
        XCTAssertEqual(SummaryJSONParser.parseDirectory(dir).map(\.date), [ahead])
    }

    func test_parseDirectory_returnsValidSummaries() throws {
        let dir = try makeDir()
        try writeSummaryJSON(date: "2026-04-01", totalDevices: 100, to: dir)
        try writeSummaryJSON(date: "2026-04-02", totalDevices: 105, to: dir)

        let summaries = SummaryJSONParser.parseDirectory(dir)
        XCTAssertEqual(summaries.count, 2)
    }

    func test_parseDirectory_skipsCorruptFile_returnsOnlyValid() throws {
        let dir = try makeDir()
        try writeSummaryJSON(date: "2026-04-01", totalDevices: 100, to: dir)

        // Write a corrupt file that looks like a summary but isn't valid JSON.
        let corrupt = dir.appendingPathComponent("summary_2026-04-02.json")
        try "NOT VALID JSON {{".write(to: corrupt, atomically: true, encoding: .utf8)

        let summaries = SummaryJSONParser.parseDirectory(dir)
        // The corrupt file is dropped; only the valid one is returned.
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries.first?.totalDevices, 100)
    }

    func test_parseDirectory_skipsNonSummaryFiles() throws {
        let dir = try makeDir()
        try writeSummaryJSON(date: "2026-04-01", totalDevices: 99, to: dir)

        // A valid JSON file that doesn't start with "summary_" must be ignored.
        let other = dir.appendingPathComponent("metadata.json")
        try "{\"foo\": 1}".write(to: other, atomically: true, encoding: .utf8)

        let summaries = SummaryJSONParser.parseDirectory(dir)
        XCTAssertEqual(summaries.count, 1)
    }

    /// `Int(1e30)` in a chart label and `Int.max + Int.max` in a cross-profile sum trap, so a
    /// summary holding such a number is skipped like a corrupt one.
    func test_parseDirectory_skipsSummaryWithNumberOutsideRange() throws {
        let dir = try makeDir()
        try writeSummaryJSON(date: "2026-04-01", totalDevices: 100, to: dir)
        func body(_ date: String, total: String = "5", extra: String = "") -> (String, String) {
            (date, #"{"date":"\#(date)","totalDevices":\#(total),"source":"x"\#(extra)}"#)
        }
        let bands = #","mscpBands":{"b":{"pass":4611686018427387904,"low":0,"medLow":0,"#
            + #""medium":0,"high":0,"noData":0}}"#
        let bodies = [
            body("2026-04-02", extra: #","fileVaultPct":1e30"#),
            body("2026-04-03", total: "9223372036854775807"),
            body("2026-04-04", extra: #","staleCount":-9223372036854775808"#),
            body("2026-04-05", extra: bands),
            body("2026-04-06", extra: #","securityAgentCoverage":{"edr":-1e12}"#),
        ]
        for (date, body) in bodies {
            try body.write(to: dir.appendingPathComponent("summary_\(date).json"),
                           atomically: true, encoding: .utf8)
        }

        XCTAssertEqual(SummaryJSONParser.parseDirectory(dir).map(\.date), ["2026-04-01"])
    }

    func test_parseDirectory_keepsNumbersAtTheBound() throws {
        let dir = try makeDir()
        let body = #"{"date":"2026-04-02","totalDevices":1000000000,"source":"x","#
            + #""fileVaultPct":100,"staleCount":0}"#
        try body.write(to: dir.appendingPathComponent("summary_2026-04-02.json"),
                       atomically: true, encoding: .utf8)
        XCTAssertEqual(SummaryJSONParser.parseDirectory(dir).count, 1)
    }

    func test_parseDirectory_emptyDir_returnsEmpty() throws {
        let dir = try makeDir()
        XCTAssertTrue(SummaryJSONParser.parseDirectory(dir).isEmpty)
    }

    func test_parseDirectory_allCorrupt_returnsEmpty() throws {
        let dir = try makeDir()
        let corrupt1 = dir.appendingPathComponent("summary_2026-04-01.json")
        let corrupt2 = dir.appendingPathComponent("summary_2026-04-02.json")
        try "BAD".write(to: corrupt1, atomically: true, encoding: .utf8)
        try "ALSO BAD".write(to: corrupt2, atomically: true, encoding: .utf8)

        let summaries = SummaryJSONParser.parseDirectory(dir)
        XCTAssertTrue(summaries.isEmpty)
    }

    func test_parse_singleCorruptURL_throws() throws {
        let dir = try makeDir()
        let corrupt = dir.appendingPathComponent("summary_2026-04-01.json")
        try "NOT JSON".write(to: corrupt, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try SummaryJSONParser.parse(corrupt))
    }

    // MARK: - staleCount omission contract (data-honesty, Int → Int?)

    /// Python now omits staleCount entirely on degraded collects. DailySummary
    /// must decode with staleCount == nil when the key is absent — not zero.
    func test_parse_staleCountAbsent_decodesAsNil() throws {
        let dir = try makeDir()
        let url = dir.appendingPathComponent("summary_2026-06-01.json")
        // Raw JSON without staleCount key — the shape Python emits on degraded collects.
        let json = """
        {"date":"2026-06-01","totalDevices":659,"fileVaultPct":98.8,\
        "osCurrentPct":36.3,"patchPct":36.3,"source":"jamf-cli"}
        """
        try json.write(to: url, atomically: true, encoding: .utf8)

        let decoded = try SummaryJSONParser.parse(url)
        XCTAssertNil(decoded.staleCount,
                     "absent staleCount key must decode as nil, not zero")
        XCTAssertEqual(decoded.totalDevices, 659)
    }

    /// A DailySummary with staleCount nil must encode without the "staleCount"
    /// key — omitted entirely, not serialized as null.
    func test_encode_staleCountNil_keyAbsentFromJSON() throws {
        let summary = DailySummary(
            date: "2026-06-01",
            totalDevices: 659,
            fileVaultPct: nil,
            compliancePct: nil,
            staleCount: nil,
            osCurrentPct: nil,
            crowdstrikePct: nil,
            patchPct: nil,
            source: "jamf-cli"
        )
        let data = try JSONEncoder().encode(summary)
        let dict = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "encoded summary must be a JSON object"
        )
        XCTAssertNil(dict["staleCount"],
                     "staleCount nil must be omitted from JSON, not written as null")
    }
}
