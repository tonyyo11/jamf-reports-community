import XCTest
@testable import JamfReports

/// Management health's second line (a row's breakdown) starts under the row's title, which sits
/// one stack spacing after the pill gutter. The gutter grows with the longest pill, so the
/// indent follows it instead of being the English width.
@MainActor
final class ManagementHealthSectionTests: XCTestCase {
    func testTheBreakdownStartsUnderTheTitleWhateverThePillsSay() {
        let english = ["GAP", "WARNING"]
        let french = ["ÉCART", "AVERTISSEMENT"]
        for glyph in [false, true] {
            for pills in [english, french] {
                let gutter = PageTableMetrics.pillColumn(pills, floor: 86, glyph: glyph)
                XCTAssertEqual(
                    ManagementHealthSection.breakdownIndent(pills: pills, glyph: glyph),
                    gutter + 10, "\(pills) glyph \(glyph)")
            }
        }
        XCTAssertGreaterThan(
            PageTableMetrics.pillColumn(french, floor: 86, glyph: false) + 10, 96,
            "set up: French pills push the title past the old fixed indent")
    }

    /// The literals the page had before the indent followed the gutter: a fixed 96 pt. The
    /// test above restates the formula, so it cannot tell a return to that fixed value from the
    /// fix; these can.
    func testTheEnglishIndentIsTheOldFixedOneAndFrenchPastIt() {
        XCTAssertEqual(
            ManagementHealthSection.breakdownIndent(pills: ["GAP", "WARNING"], glyph: false), 96)
        XCTAssertGreaterThan(
            ManagementHealthSection.breakdownIndent(
                pills: ["ÉCART", "AVERTISSEMENT"], glyph: false), 96)
    }
}
