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

    func testTheColumnHoldsTheMarkBesideTheLongestStaleDate() {
        for differentiate in [false, true] {
            let widths = OverviewView.recentWidths(differentiate: differentiate)
            XCTAssertEqual(
                widths.lastSeen,
                68 + StatusMark.width(differentiateWithoutColor: differentiate) + 4)
            XCTAssertGreaterThan(
                widths.lastSeen, 68 + StatusMark.width(differentiateWithoutColor: false) - 1)
        }
        XCTAssertGreaterThan(
            StatusMark.width(differentiateWithoutColor: true),
            StatusMark.width(differentiateWithoutColor: false))
    }
}
