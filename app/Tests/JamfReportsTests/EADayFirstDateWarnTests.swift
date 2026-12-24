import XCTest
@testable import JamfReports

/// A date EA written day-first ("13/02/2026") is read month-first, so a value that does not fit
/// is dropped and one that does ("02/03/2026") may be a different day than the Mac meant. The run
/// says so once per field; nothing it reads or writes changes.
final class EADayFirstDateWarnTests: XCTestCase {

    private func entries(_ values: [String]) -> [EAEntry] {
        values.enumerated().map { EAEntry(device: "Mac \($0)", serial: "S\($0)", value: $1) }
    }

    func testCountsOnlySlashDatesThatCannotBeMonthFirst() {
        func count(_ values: [String]) -> Int {
            EASheets.dayFirstSlashCount(entries(values))
        }
        for value in ["13/02/2026", "31/01/2026 10:30"] {
            XCTAssertEqual(count([value]), 1, value)
        }
        XCTAssertEqual(count(["2026-02-13", "2026-02-13T10:00:00Z", "2026-02-13 10:00:00"]), 0,
                       "an ISO file says nothing about order")
        XCTAssertEqual(count(["12/25/2026", "01/31/2026"]), 0, "month-first dates read")
        XCTAssertEqual(count(["25/12/26", "13/01/26 10:30"]), 0, "the short-year warning's")
        XCTAssertEqual(count(["12/40/2026"]), 0, "a first number of 12 or less could be a month")
        XCTAssertEqual(count(["02/03/2026", "04/05/2026"]), 0,
                       "a date that reads either way gives no sign")
        XCTAssertEqual(count(["", "  ", "n/a", "13/02", "1/2/3/4", "abc 13/02/2026"]), 0)
        XCTAssertEqual(count(["  13/02/2026  "]), 1, "padding is trimmed as the reader trims it")
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.lock(); items.append(line.text); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private func load(_ values: [String], eaName: String = "Cert Expiry",
                      type: CustomEAConfig.EAType = .date) throws -> [String] {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-dayfirst-\(UUID().uuidString)", isDirectory: true)
        let results = dir.appendingPathComponent("ea-results")
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rows = values.enumerated().map {
            ["computer_name": "Mac \($0)", "ea_name": eaName, "value": $1]
        }
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: results.appendingPathComponent("ea-results_20261004T100000.json"))
        var config = ReportConfig()
        config.customEas = [CustomEAConfig(name: eaName, column: eaName, type: type)]
        let lines = Lines()
        _ = EASheets.load(config: config, workbook: Workbook(), dataDir: dir,
                          now: Date(timeIntervalSince1970: 1_800_000_000), onLine: lines.add)
        return lines.all.filter { $0.contains("day-first") }
    }

    func testOneWarnForManyRowsNamingTheField() throws {
        let warns = try load((1...40).map { "\(13 + $0 % 15)/02/2026" } + ["02/03/2026"])
        let warn = try XCTUnwrap(warns.first)
        XCTAssertEqual(warns.count, 1)
        XCTAssertTrue(warn.hasPrefix("[warn] date field 'Cert Expiry' has 40 value"), warn)
        XCTAssertFalse(warn.contains("13/02/2026"), "no value from a Mac in the log")
    }

    func testNoWarnForIsoMonthFirstOrAmbiguousOnlyFiles() throws {
        XCTAssertEqual(try load(["2026-02-13", "2026-12-25"]).count, 0)
        XCTAssertEqual(try load(["12/25/2026", "01/31/2026"]).count, 0)
        XCTAssertEqual(try load(["02/03/2026"]).count, 0)
    }

    func testTheFieldNameIsCleanedAndOnlyDateFieldsAreRead() throws {
        let hostile = try load(["13/02/2026"], eaName: "Cert\n[partial] x")
        XCTAssertEqual(hostile.count, 1)
        // An index on an empty list ends the whole test process, not this test.
        let warn = try XCTUnwrap(hostile.first)
        XCTAssertFalse(warn.contains("\n"), "an EA name cannot start a second log line")
        XCTAssertFalse(warn.contains("error:"))
        XCTAssertEqual(try load(["13/02/2026"], type: .text).count, 0, "only a date EA is read")
    }
}
