import XCTest
@testable import JamfReports

/// How the line's inputs come from the model and the workspace: another workspace's schedule
/// health is never read as this one's.
@MainActor
final class CollectingLineTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func inputs(
        evaluatedFor: String?, issues: [AutomationHealthIssue] = [], covered: Bool? = true,
        next: Date? = nil, peer: String? = nil, collecting: Bool = false
    ) -> CollectingStatus.Inputs {
        CollectingLine.inputs(
            health: nil, signals: CollectingSignals(peerText: peer, now: now), profile: "a",
            demo: false, collecting: collecting, evaluatedProfile: evaluatedFor, issues: issues,
            scheduleCovered: covered, nextDue: next, canOpenAutomation: true)
    }

    func testAnotherWorkspacesScheduleHealthIsNotRead() {
        let issue = AutomationHealthIssue(
            label: "l", displayName: "x", kind: .failing, isMulti: false, expectedFire: nil,
            lastRunFinishedAt: nil, lastRunExitCode: nil, reason: nil)
        for evaluated in ["b", nil] {
            let read = inputs(evaluatedFor: evaluated, issues: [issue], next: now)
            XCTAssertNil(read.issues)
            XCTAssertNil(read.scheduleCovered)
            XCTAssertNil(read.nextDue)
        }
    }

    func testThisWorkspacesScheduleHealthIsRead() {
        let read = inputs(evaluatedFor: "a", covered: false, next: now)
        XCTAssertEqual(read.issues?.count, 0)
        XCTAssertEqual(read.scheduleCovered, false)
        XCTAssertEqual(read.nextDue, now)
    }

    /// A schedule list that cannot be read is neither "on schedule" nor "no schedule set": the
    /// model hands the line nil, and the line says nothing about schedules.
    func testAnUnreadableScheduleListLeavesCoverageUnknown() {
        let model = AutomationHealthModel.shared
        let saved = (model.scheduleCovered, model.scheduleStoreUnreadable)
        model.scheduleCovered = false
        model.scheduleStoreUnreadable = "why"
        defer { (model.scheduleCovered, model.scheduleStoreUnreadable) = saved }
        XCTAssertNil(model.scheduleCoveredIfKnown)
        let read = inputs(evaluatedFor: "a", covered: model.scheduleCoveredIfKnown)
        XCTAssertNil(read.scheduleCovered)
        var settled = read
        settled.cacheSource = .fresh
        XCTAssertNil(CollectingStatus.build(settled), "no \"No schedule set\" on a guess")

        model.scheduleStoreUnreadable = nil
        XCTAssertEqual(model.scheduleCoveredIfKnown, false)
    }

    /// Managed coverage comes from the policy, not from the hand-built list: with that list
    /// unreadable a workspace the policy covers is still covered, and only "not covered" (which
    /// a hand-built schedule could change) is unknown.
    func testAnUnreadableHandBuiltListLeavesManagedCoverageKnown() {
        let model = AutomationHealthModel.shared
        let saved = (model.scheduleCovered, model.scheduleStoreUnreadable)
        defer { (model.scheduleCovered, model.scheduleStoreUnreadable) = saved }
        model.scheduleStoreUnreadable = "why"
        model.scheduleCovered = true
        XCTAssertEqual(model.scheduleCoveredIfKnown, true)
        model.scheduleCovered = false
        XCTAssertNil(model.scheduleCoveredIfKnown)
    }

    func testSignalsAndTheClockPassThrough() {
        let read = inputs(evaluatedFor: "a", peer: "Mac B is running collect", collecting: true)
        XCTAssertEqual(read.peerText, "Mac B is running collect")
        XCTAssertEqual(read.now, now)
        XCTAssertTrue(read.collecting)
    }

    func testNothingIsClaimedBeforeScheduleHealthIsEvaluatedHere() {
        let read = CollectingLine.inputs(
            health: nil, signals: CollectingSignals(now: now), profile: "a", demo: false,
            collecting: false, evaluatedProfile: "b", issues: [], scheduleCovered: true,
            nextDue: nil, canOpenAutomation: true)
        XCTAssertNil(CollectingStatus.build(read))
    }
}
