import Foundation
import XCTest
@testable import JamfReports

/// Outreach tiers a Mac as the Devices list does: from its check-in date, at the date of the
/// computers snapshot, not from a day count the loader took at its own clock. A Mac whose
/// check-in is after that snapshot is in no tier on both screens.
@MainActor
final class OutreachJudgedAtTests: XCTestCase {
    private let profile = "outreachjudged"
    private nonisolated(unsafe) var dataDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-OutreachJudged-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try "jamf_cli:\n  data_dir: \"jamf-cli-data\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// A computers snapshot collected 2025-01-01, long before the real clock, so a Mac judged at
    /// the real clock instead of the snapshot lands in another tier.
    private func installComputers(_ checkIns: [String: String]) throws {
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows = checkIns.sorted { $0.key < $1.key }.enumerated().map { index, entry in
            ["id": "\(400 + index)", "udid": "UDID-\(entry.key)",
             "general": ["name": entry.key, "lastContactTime": entry.value,
                         "remoteManagement": ["managed": true]],
             "hardware": ["serialNumber": "SER\(400 + index)"]] as [String: Any]
        }
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: folder.appendingPathComponent("computers_20250101T120000.json"))
    }

    /// A check-in at this wall-clock time on this Mac, written as the UTC instant Jamf reports.
    /// The snapshot's file name carries local time with no zone, so a fixture that wrote the
    /// check-in in UTC would age a Mac by another number of days in another time zone.
    private func checkIn(day: Int, month: Int = 1, year: Int = 2025, hour: Int) throws -> String {
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour)))
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    private func names(_ snapshot: StaleDeviceService.Snapshot, in tier: StaleDeviceService.Tier)
        -> [String] {
        (snapshot.devicesByTier[tier] ?? []).map(\.displayName).sorted()
    }

    func testAMacWhoseCheckInIsAfterTheSnapshotIsInNoTierAndOthersAgeAtTheSnapshot() throws {
        try installComputers([
            "Recent": try checkIn(day: 30, month: 12, year: 2024, hour: 9),
            "Ahead": try checkIn(day: 3, hour: 9),
        ])
        let snapshot = StaleDeviceService.snapshot(
            profile: profile, demoMode: false, staleDays: 30)
        XCTAssertEqual(names(snapshot, in: .recent), ["Recent"],
                       "2 days old at the snapshot, whatever today's date is")
        for tier in StaleDeviceService.Tier.allCases {
            XCTAssertFalse(names(snapshot, in: tier).contains("Ahead"), "\(tier)")
        }
        XCTAssertEqual(snapshot.undatedDevices.map(\.displayName), ["Ahead"],
                       "counted apart, as the Devices list gives it no tier")
        let judged = try XCTUnwrap(snapshot.judgedAt)
        XCTAssertEqual(Calendar.current.component(.year, from: judged), 2025,
                       "the screen's clock is the snapshot's date, which the cells and the CSV share")
    }

    /// The Days Since column and the copied CSV age a Mac at the screen's clock; it is the
    /// snapshot's date for a live tenant and the demo's own date in demo mode.
    func testTheScreenClockIsTheSnapshotDateSoTheCellAndTheCSVAgreeWithTheTiers() throws {
        try installComputers(["Recent": try checkIn(day: 30, month: 12, year: 2024, hour: 9)])
        let snapshot = StaleDeviceService.snapshot(
            profile: profile, demoMode: false, staleDays: 30)
        let judged = try XCTUnwrap(snapshot.judgedAt)
        let clock = OutreachView.screenNow(demoMode: false, judgedAt: judged)
        XCTAssertEqual(clock, judged)
        XCTAssertEqual(OutreachView.screenNow(demoMode: true, judgedAt: judged),
                       DemoData.referenceDate)
        let device = try XCTUnwrap(snapshot.devicesByTier[.recent]?.first)
        let age = device.staleAge(StaleRule(days: 30, basis: snapshot.staleBasis), now: clock)
        XCTAssertEqual(OutreachView.csvAge(age, fallbackDays: nil), "2",
                       "2 days at the snapshot's date, not the days since it up to today")
        XCTAssertEqual(OutreachView.daysSinceCell(age, basis: "check-in").text, "2")
    }
}
