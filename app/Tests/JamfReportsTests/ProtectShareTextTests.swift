import XCTest
@testable import JamfReports

/// The share bars and "3 of 12" captions on the Protect screen: a share that could not be worked
/// out draws no bar and prints a dash in its caption, never a 0% bar.
@MainActor
final class ProtectShareTextTests: XCTestCase {
    func testABarFillIsNothingWithoutAShareAndAtLeastTwoPointsWithOne() {
        XCTAssertEqual(barFill(200, nil), 0)
        XCTAssertEqual(barFill(200, 50), 100)
        XCTAssertEqual(barFill(200, 0.4), 2, "a small share still shows")
    }

    func testTheCountCaptionPrintsTheShareThroughThePercentFormat() {
        let text = ProtectView.countOfComputers(3, of: 12, format: .standard)
        XCTAssertEqual(text, "3 of 12 (\(PercentFormat.standard.text(25.0)))")
    }

    /// The share tiles are drawn only for a fleet with Macs, so this is the helper's own answer,
    /// kept so a caller that does pass a zero total prints a dash and not a percent.
    func testTheCountCaptionPrintsADashForAnEmptyFleet() {
        XCTAssertEqual(ProtectView.countOfComputers(0, of: 0, format: .standard), "0 of 0 (—)")
    }
}
