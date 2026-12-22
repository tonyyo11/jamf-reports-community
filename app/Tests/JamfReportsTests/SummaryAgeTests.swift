import Foundation
import XCTest
@testable import JamfReports

/// The age of the newest daily summary feeds the Overview's data-age line and the Trends stale
/// banner. It comes from the file time, but a resync or a backfill rewrites an old summary and
/// moves that time to now; the age is read no later than the end of the day the name carries.
final class SummaryAgeTests: XCTestCase {
    private let profile = "summary-age"
    private var root: URL!
    private var folder: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-summary-age-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("Jamf-Reports/\(profile)/snapshots/summaries")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "".write(
            to: root.appendingPathComponent("Jamf-Reports/\(profile)/config.yaml"),
            atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    @discardableResult
    private func writeSummary(daysAgo: Int, writtenAt: Date = Date(), named: String? = nil) throws -> URL {
        let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())
            ?? Date()
        let name = named ?? "summary_\(Self.day.string(from: date)).json"
        let url = folder.appendingPathComponent(name)
        try Data("{}".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: writtenAt], ofItemAtPath: url.path)
        return url
    }

    func testASummaryWrittenOnItsOwnDayKeepsItsFileTime() throws {
        let written = Date().addingTimeInterval(-3600)
        try writeSummary(daysAgo: 0, writtenAt: written)
        let age = try XCTUnwrap(TrendStore.readLatestSnapshotMTime(profile: profile))
        XCTAssertEqual(age.timeIntervalSince1970, written.timeIntervalSince1970, accuracy: 2)
    }

    /// A name that has the shape of a summary but names a day that does not exist has no day to
    /// clamp to, so its file time stands.
    func testASummaryNamedForADayThatDoesNotExistKeepsItsFileTime() throws {
        let written = Date().addingTimeInterval(-3600)
        try writeSummary(daysAgo: 0, writtenAt: written, named: "summary_2026-02-31.json")
        let age = try XCTUnwrap(TrendStore.readLatestSnapshotMTime(profile: profile))
        XCTAssertEqual(age.timeIntervalSince1970, written.timeIntervalSince1970, accuracy: 2)
    }

    /// A resync touched a summary dated five days ago: its file time is now, and the data is
    /// five days old.
    func testAResyncedOldSummaryDoesNotReadAsFresh() throws {
        let url = try writeSummary(daysAgo: 5)
        let age = try XCTUnwrap(TrendStore.readLatestSnapshotMTime(profile: profile))
        // The end of the named day by the calendar: a day is not always 86,400 seconds.
        let day = try XCTUnwrap(CloudStorage.summaryDate(of: url))
        XCTAssertEqual(
            age, Calendar.current.date(byAdding: .day, value: 1, to: day),
            "the age is that of the day in the name, not of the resync")
    }

    func testTheNewestRealRunStillWinsOverAResyncedOldFile() throws {
        try writeSummary(daysAgo: 5)
        let written = Date().addingTimeInterval(-1800)
        try writeSummary(daysAgo: 0, writtenAt: written)
        let age = try XCTUnwrap(TrendStore.readLatestSnapshotMTime(profile: profile))
        XCTAssertEqual(age.timeIntervalSince1970, written.timeIntervalSince1970, accuracy: 2)
    }
}
