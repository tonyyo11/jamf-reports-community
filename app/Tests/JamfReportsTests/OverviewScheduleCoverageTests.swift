import Foundation
import XCTest
@testable import JamfReports

// Regression coverage for the "set up a schedule" getting-started rule
// (epic #207 E4). A blanket `isManaged` OR previously ticked EVERY profile
// under managed automation with no exclusion awareness; the fix scopes the
// disjunct to non-excluded profiles only.
final class OverviewScheduleCoverageTests: XCTestCase {

    func testPerProfileAgentCoversRegardlessOfPolicy() {
        XCTAssertTrue(scheduleCovered(hasAgent: true, policyIsManaged: false, excluded: false))
        XCTAssertTrue(scheduleCovered(hasAgent: true, policyIsManaged: false, excluded: true))
    }

    func testManagedAndNotExcludedCoversWithNoAgent() {
        XCTAssertTrue(scheduleCovered(hasAgent: false, policyIsManaged: true, excluded: false))
    }

    func testManagedButExcludedDoesNotCoverWithNoAgent() {
        XCTAssertFalse(scheduleCovered(hasAgent: false, policyIsManaged: true, excluded: true))
    }

    func testUnmanagedWithNoAgentDoesNotCover() {
        XCTAssertFalse(scheduleCovered(hasAgent: false, policyIsManaged: false, excluded: false))
    }

    // MARK: - Which stored schedules count

    private func records(
        cadence: String = "Daily 06:00", enabled: Bool = true
    ) throws -> [ScheduleRecord] {
        [try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: "nightly", profile: "ws", schedule: cadence, cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: enabled)))]
    }

    func testARunnableScheduleCounts() throws {
        XCTAssertTrue(hasRunnableSchedule(try records(), profile: "ws"))
        XCTAssertFalse(hasRunnableSchedule(try records(), profile: "other"))
        XCTAssertFalse(hasRunnableSchedule(nil, profile: "ws"))
    }

    func testAScheduleThatIsOffDoesNotCount() throws {
        XCTAssertFalse(hasRunnableSchedule(try records(enabled: false), profile: "ws"))
    }

    func testAScheduleWithAnUnreadableTimeDoesNotCount() throws {
        XCTAssertFalse(
            hasRunnableSchedule(try records(cadence: "3× weekly · Mon 08:00"), profile: "ws"))
    }

    func testAScheduleTheAppRefusesToRunDoesNotCount() throws {
        XCTAssertFalse(
            hasRunnableSchedule(try records(), profile: "ws", refusal: { _ in "refused" }))
    }

    /// Jamf Pro Overview, Jamf School Overview and the health pass answer "is this workspace
    /// covered" from the same rule; a new caller has to use it too.
    func testEveryCoverageAnswerCountsRunnableSchedulesOnly() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let files = try XCTUnwrap(
            FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var calls = 0, counted = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            calls += text.components(separatedBy: "scheduleCovered(").count - 1
                - (text.components(separatedBy: "func scheduleCovered(").count - 1)
            counted += text.components(separatedBy: "hasAgent: hasRunnableSchedule(").count - 1
        }
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(counted, calls)
        // The three callers take the default refusal check, which the tests above replace.
        let support = try String(
            contentsOf: sources.appendingPathComponent("Views/OverviewSupport.swift"),
            encoding: .utf8)
        XCTAssertTrue(support.contains("= CollectRouter.scheduleRunRefusal"))
    }
}
