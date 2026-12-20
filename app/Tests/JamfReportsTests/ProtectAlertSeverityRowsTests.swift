import XCTest
@testable import JamfReports

/// The Protect alert severity bars are chosen by their severity, never by their label: a label
/// is translated text, so a glyph or colour looked up by its English word is lost in every other
/// language (the card used to switch on `label.lowercased()`).
final class ProtectAlertSeverityRowsTests: XCTestCase {

    func testEachSeverityKeepsItsOrderAndCount() {
        let rows = ProtectView.alertSeverityRows(high: 4, medium: 3, low: 2, informational: 1)
        XCTAssertEqual(rows.map(\.severity), [.high, .medium, .low, .informational])
        XCTAssertEqual(rows.map(\.count), [4, 3, 2, 1])
    }

    func testASeverityWithNoAlertsHasNoBar() {
        let rows = ProtectView.alertSeverityRows(high: 0, medium: 5, low: 0, informational: 2)
        XCTAssertEqual(rows.map(\.severity), [.medium, .informational])
    }

    func testNoAlertsHaveNoBars() {
        XCTAssertTrue(ProtectView.alertSeverityRows(high: 0, medium: 0, low: 0, informational: 0).isEmpty)
    }

    /// With every `L` text marked, as in another language, the severity is the same and only
    /// the shown label changes.
    func testTheSeverityDoesNotDependOnTheShownLabel() {
        let (severities, labels) = Localization.$isPseudo.withValue(true) {
            let rows = ProtectView.alertSeverityRows(high: 1, medium: 1, low: 1, informational: 1)
            return (rows.map(\.severity), rows.map(\.label))
        }
        XCTAssertEqual(severities, [.high, .medium, .low, .informational])
        XCTAssertTrue(labels.allSatisfy { $0.hasPrefix("\u{27E6}") }, "labels are shown text")
    }

    /// The glyph is read from the row, which holds no word, so another language cannot send
    /// every bar to a default glyph.
    func testEachSeverityKeepsItsOwnGlyphWhateverItsLabel() {
        let glyphs = Localization.$isPseudo.withValue(true) {
            ProtectView.alertSeverityRows(high: 1, medium: 1, low: 1, informational: 1)
                .map(\.systemImage)
        }
        XCTAssertEqual(Set(glyphs).count, 4, "\(glyphs)")
        XCTAssertEqual(
            glyphs,
            [Theme.Severity.high, .medium, .low, .informational].map(\.systemImage))
    }

    func testEachRowIsIdentifiedByItsSeverity() {
        let rows = ProtectView.alertSeverityRows(high: 1, medium: 1, low: 1, informational: 1)
        XCTAssertEqual(Set(rows.map(\.id)).count, 4)
        XCTAssertEqual(rows.map(\.id), rows.map(\.severity))
    }
}
