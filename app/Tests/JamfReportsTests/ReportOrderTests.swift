import XCTest
@testable import JamfReports

/// The order of names in a file is the same on every Mac: the one a US Mac gives.
final class ReportOrderTests: XCTestCase {

    /// Pairs the Mac's region decides differently: Swedish puts "Ä" after "Z", so a Swedish Mac
    /// sorted "Ärmel" last; Turkish does not fold "I" and "i" together.
    /// The pin itself: swapping it for `.current` passes every other test on a US Mac.
    func testTheOrderIsPinnedToEnUS() {
        XCTAssertEqual(ReportOrder.locale.identifier, "en_US")
    }

    func testTheOrderDoesNotFollowTheMacsRegion() {
        XCTAssertEqual(ReportOrder.compare("Zebra", "Ärmel"), .orderedDescending,
                       "Ä sorts with A, as on a US Mac")
        XCTAssertEqual(ReportOrder.compare("IPAD", "ipad"), .orderedSame,
                       "case is ignored whatever the region's idea of a dotless i")
        XCTAssertEqual(ReportOrder.compare("IPAD", "ipad mini"), .orderedAscending)
        XCTAssertEqual(ReportOrder.natural("Mac 2", "Mac 10"), .orderedAscending)
        XCTAssertNotEqual(ReportOrder.natural("zebra", "Zebra"), .orderedSame,
                          "a forced ordering breaks a tie of case alone, as the standard compare does")
    }

    /// What the Mac's own region would say for the same pairs: the reason the pin exists.
    func testARegionAwareCompareDisagrees() {
        let swedish = Locale(identifier: "sv_SE"), turkish = Locale(identifier: "tr_TR")
        XCTAssertEqual(
            "Zebra".compare("Ärmel", options: [.caseInsensitive], range: nil, locale: swedish),
            .orderedAscending)
        XCTAssertNotEqual(
            "IPAD".compare("ipad", options: [.caseInsensitive], range: nil, locale: turkish),
            .orderedSame)
    }

    /// A US Mac's order before the pin is the pin's order, over names that stress accents, case,
    /// width and numbers: the report bytes of a US Mac do not move.
    func testItAgreesWithTheUSMacsOwnCompare() {
        let us = Locale(identifier: "en_US")
        let names = ["Zebra", "Ärmel", "apple", "Apple", "Éclair", "eclair", "Mac 10", "Mac 2",
                     "mac 2", "iPad", "IPAD", "ipad mini", "ａｂ", "ab", "Mac-1", "Mac 1", "",
                     "résumé", "resume", "Ångström", "angstrom", "10", "9", "a b"]
        for lhs in names {
            for rhs in names {
                XCTAssertEqual(
                    ReportOrder.compare(lhs, rhs),
                    lhs.compare(rhs, options: [.caseInsensitive], range: nil, locale: us),
                    "\(lhs) | \(rhs)")
                if Locale.current.identifier.hasPrefix("en_US") {
                    XCTAssertEqual(ReportOrder.compare(lhs, rhs),
                                   lhs.localizedCaseInsensitiveCompare(rhs), "\(lhs) | \(rhs)")
                    XCTAssertEqual(ReportOrder.natural(lhs, rhs),
                                   lhs.localizedStandardCompare(rhs), "\(lhs) | \(rhs)")
                }
            }
        }
    }
}

/// Anything the Engine writes must not order names by the Mac's region.
final class ReportOrderScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// Files outside Engine whose order reaches a report.
    private static let alsoReports = ["Services/SecurityAgentCoverage.swift"]

    func testNoReportFileUsesARegionAwareCompare() throws {
        var files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources.appendingPathComponent("Engine"), includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        files += Self.alsoReports.map { Self.sources.appendingPathComponent($0) }
        var found: [String] = []
        for url in files {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.components(separatedBy: "\n") where
                line.range(of: #"localized(CaseInsensitive|Standard)?(Compare|Contains)\("#,
                           options: .regularExpression) != nil
                && !line.trimmingCharacters(in: .whitespaces).hasPrefix("///")
                && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                found.append("\(url.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertEqual(found, [], "use ReportOrder for a name order that reaches a file")
    }
}
