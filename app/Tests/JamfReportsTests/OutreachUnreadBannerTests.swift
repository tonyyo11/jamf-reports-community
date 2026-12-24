import SwiftUI
import XCTest
@testable import JamfReports

/// Beside a drawn table, the unread lists are a warning of their own, one line each by their
/// plain names, not part of the gray header.
@MainActor
final class OutreachUnreadBannerTests: XCTestCase {
    func testUnreadListsAreAWarningUnderTheHeaderAndNotPartOfIt() async throws {
        var snapshot = StaleDeviceService.snapshot(
            from: DemoData.outreachRecords, staleDays: 30,
            dataCollectedDate: DemoData.referenceDate)
        snapshot.unreadable = [
            "computers": "too large", "device-compliance": "cut off",
            "patch-device-failures": "no list",
        ]
        let header = try XCTUnwrap(OutreachView.subtitle(snapshot, staleRule: StaleRule(days: 30)))
        XCTAssertFalse(header.contains("could not be read"), header)

        let store = WorkspaceStore(demoMode: false, tickerRegistrar: StubTickerRegistrar())
        let lines = [
            "Jamf Pro computers could not be read: too large",
            "Device compliance report could not be read: cut off",
            "Patch failures could not be read: no list",
        ].joined(separator: "\n")
        let text = try await AccessibilityTree.text(
            of: OutreachView(previewSnapshot: snapshot).environment(store), showing: lines)
        XCTAssertTrue(text.contains { $0.contains(lines) }, "\(text)")
    }
}
