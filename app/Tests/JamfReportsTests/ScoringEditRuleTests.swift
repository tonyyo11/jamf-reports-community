import XCTest
@testable import JamfReports

/// The Scoring card writes the whole factor list, built from what it read of config.yaml, so its
/// controls are off wherever that read is missing or failed; the store refuses the same write
/// when the file stopped loading after the card read it.
@MainActor
final class ScoringEditRuleTests: XCTestCase {
    private typealias Card = ScoreFactorsCard

    func testEditsAreOnOnceTheProfilesReadHasLanded() {
        XCTAssertTrue(Card.editsEnabled(
            snapshot: ScoreFactorsSnapshot(), demo: false, loaded: true))
    }

    func testEditsAreOffInDemoMode() {
        XCTAssertFalse(Card.editsEnabled(
            snapshot: ScoreFactorsSnapshot(), demo: true, loaded: true))
    }

    func testEditsAreOffBeforeThisProfilesReadHasLanded() {
        XCTAssertFalse(Card.editsEnabled(
            snapshot: ScoreFactorsSnapshot(), demo: false, loaded: false))
    }

    func testEditsAreOffWhenConfigYamlCouldNotBeRead() {
        XCTAssertFalse(Card.editsEnabled(
            snapshot: ScoreFactorsSnapshot(unread: .config), demo: false, loaded: true))
    }

    /// The list is right and only the shares are not, so the card stays editable.
    func testEditsStayOnWhenOnlyTheCollectedDataCouldNotBeRead() {
        XCTAssertTrue(Card.editsEnabled(
            snapshot: ScoreFactorsSnapshot(unread: .data), demo: false, loaded: true))
    }
}
