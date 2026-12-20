import AppKit
import XCTest
@testable import JamfReports

/// A stale Mac's date was drawn in the warn colour and nothing else, so a reader who cannot tell
/// the colours apart, or VoiceOver, had no way to tell it from a recent one.
final class OverviewLastSeenTests: XCTestCase {
    private func row(_ lastSeen: String, stale: Bool) -> RecentDeviceRow {
        RecentDeviceRow(
            id: "S1", name: "MAC-1", serial: "S1", os: "15.4", user: "", lastSeen: lastSeen,
            isStale: stale)
    }

    func testAStaleDateIsSpokenWithItsState() {
        XCTAssertEqual(OverviewView.lastSeenSpoken(row("12 days", stale: true)), "Stale, 12 days")
        XCTAssertEqual(OverviewView.lastSeenSpoken(row("Today", stale: false)), "Today")
        XCTAssertEqual(OverviewView.lastSeenSpoken(row("  ", stale: true)), "Stale, —")
    }

    func testTheStaleStateIsAWholeTranslatedSentenceNotAnEnglishPrefix() {
        let spoken = Localization.$isPseudo.withValue(true) {
            OverviewView.lastSeenSpoken(row("12 days", stale: true))
        }
        XCTAssertTrue(spoken.hasPrefix("⟦") && spoken.hasSuffix("⟧"), spoken)
    }

    /// The column holds the mark, its gap and a long stale age in the table's own mono font, so
    /// a three-digit age is not cut to "36…".
    func testTheColumnHoldsTheMarkBesideALongStaleAge() {
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        for differentiate in [false, true] {
            let widths = OverviewView.recentWidths(differentiate: differentiate)
            let mark = StatusMark.width(differentiateWithoutColor: differentiate)
            for age in ["365 days", "120 Tage", "120 jours"] {
                XCTAssertLessThanOrEqual(
                    mark + 4 + PageTableMetrics.textWidth(age, font: font), widths.lastSeen,
                    "\(age) \(differentiate)")
            }
        }
        XCTAssertGreaterThan(
            StatusMark.width(differentiateWithoutColor: true),
            StatusMark.width(differentiateWithoutColor: false))
    }
}
