import XCTest
@testable import JamfReports

final class TestClockTests: XCTestCase {
    /// Every half hour of a day as the real time: the clock handed to a health pass is past the
    /// 10:00 fire's grace, and the fire it reads is after the workspace was created.
    func testTheOverdueClockIsPastTheGraceWhateverTheTimeOfDay() throws {
        let entries = try LaunchAgentWriter.calendarIntervals(for: "Daily 10:00")
        let midnight = Calendar.current.startOfDay(for: .testNoon)
        for half in 0..<48 {
            let real = midnight.addingTimeInterval(Double(half) * 1_800)
            let now = Date.overdueTestNow(after: real)
            let fire = try XCTUnwrap(
                LaunchAgentService.lastScheduledFireDate(from: entries, before: now))
            XCTAssertGreaterThan(fire, real, "half hour \(half): the fire is before the workspace")
            XCTAssertGreaterThanOrEqual(
                now.timeIntervalSince(fire), AutomationHealth.graceSeconds,
                "half hour \(half): inside the fire's grace")
        }
    }
}

/// A health pass handed the real clock plus whole days keeps the real time of day, so from 10:00
/// to 11:00 a schedule firing at ten reads as on time. Tests take `Date.overdueTestNow()` or a
/// fixed `Date.testNoon` instead.
final class HealthPassClockScanTests: XCTestCase {
    func testNoHealthPassIsHandedTheRealClock() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)
        let bad = try files
            .filter { $0.pathExtension == "swift" }
            .filter { $0.lastPathComponent != "TestClockTests.swift" }
            .filter {
                try String(contentsOf: $0, encoding: .utf8)
                    .contains("refreshAutomationHealth(now: Date()")
            }
            .map(\.lastPathComponent)
        XCTAssertEqual(bad, [], "use Date.overdueTestNow() or Date.testNoon")
    }
}
