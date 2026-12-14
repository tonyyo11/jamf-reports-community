import XCTest
@testable import JamfReports

/// When Trends runs the opening rule (spec 1.4). The view's keyed task cannot be driven by a
/// test, so every decision lives in `OpeningFigureState` and these tests are its whole contract.
final class OpeningFigureStateTests: XCTestCase {
    private typealias Entry = OpeningFigureState.Entry
    private let live = Entry(profile: "acme", demoMode: false)
    private let other = Entry(profile: "beta", demoMode: false)
    private let demo = Entry(profile: "acme", demoMode: true)

    private func started(_ entry: Entry) -> OpeningFigureState {
        var state = OpeningFigureState()
        state.begin(entry: entry)
        return state
    }

    func testUserPickedBeforeAfterApplyKeepsDoneAndReturnsFalse() {
        var state = started(live)
        state.userPicked()
        XCTAssertFalse(state.afterApply(entry: live, newestHasMobile: false))
        XCTAssertTrue(state.done)
        XCTAssertFalse(state.afterBackfill(entry: live))
    }

    func testBeginWithADifferentEntryResetsDone() {
        var state = started(live)
        state.userPicked()
        state.begin(entry: other)
        XCTAssertFalse(state.done)
        XCTAssertTrue(state.afterApply(entry: other, newestHasMobile: true))
    }

    func testBeginWithTheSameEntryAfterAReloadDoesNot() {
        var state = started(live)
        XCTAssertTrue(state.afterApply(entry: live, newestHasMobile: true))
        state.begin(entry: live)
        XCTAssertTrue(state.done)
        XCTAssertFalse(state.afterApply(entry: live, newestHasMobile: true))
    }

    func testAStaleEntryReturnsFalseAndLeavesTheNewEntryAlone() {
        var state = started(live)
        state.begin(entry: other)
        XCTAssertFalse(state.afterApply(entry: live, newestHasMobile: true), "the old task")
        XCTAssertFalse(state.afterBackfill(entry: live))
        XCTAssertFalse(state.done, "the old task did not set done on the new entry")
        XCTAssertTrue(state.afterApply(entry: other, newestHasMobile: true))
    }

    func testAfterApplyNewestHasMobileIsTrueOnceThenBackfillFalse() {
        var state = started(live)
        XCTAssertTrue(state.afterApply(entry: live, newestHasMobile: true))
        XCTAssertFalse(state.afterApply(entry: live, newestHasMobile: true))
        XCTAssertFalse(state.afterBackfill(entry: live))
    }

    func testAfterApplyWithoutMobileThenBackfillTrueOnce() {
        var state = started(live)
        XCTAssertTrue(state.afterApply(entry: live, newestHasMobile: false))
        XCTAssertFalse(state.done)
        XCTAssertTrue(state.afterBackfill(entry: live))
        XCTAssertFalse(state.afterBackfill(entry: live))
        XCTAssertFalse(state.afterApply(entry: live, newestHasMobile: false))
    }

    func testDemoFlipUnderOneProfileNameResetsBothWays() {
        var state = started(live)
        XCTAssertTrue(state.afterApply(entry: live, newestHasMobile: true))
        state.begin(entry: demo)
        XCTAssertTrue(state.afterApply(entry: demo, newestHasMobile: true), "live to demo")
        state.begin(entry: live)
        XCTAssertTrue(state.afterApply(entry: live, newestHasMobile: true), "demo to live")
    }

    func testDoneTruePreviewKeepsDoneThroughItsFirstBegin() {
        var state = OpeningFigureState(done: true)
        state.begin(entry: live)
        XCTAssertTrue(state.done)
        XCTAssertFalse(state.afterApply(entry: live, newestHasMobile: false))
        XCTAssertFalse(state.afterBackfill(entry: live))
        state.begin(entry: other)
        XCTAssertFalse(state.done)
        XCTAssertTrue(state.afterApply(entry: other, newestHasMobile: true))
    }

    func testFirstBeginOnADefaultStateLeavesDoneFalse() {
        var state = OpeningFigureState()
        state.begin(entry: live)
        XCTAssertFalse(state.done)
        XCTAssertEqual(state.entry, live)
    }

    func testDemoRunIsTrueOnceUntilTheEntryChanges() {
        var state = started(demo)
        XCTAssertTrue(state.afterApply(entry: demo, newestHasMobile: true))
        XCTAssertFalse(state.afterApply(entry: demo, newestHasMobile: true))
        state.begin(entry: Entry(profile: "beta", demoMode: true))
        XCTAssertTrue(state.afterApply(
            entry: Entry(profile: "beta", demoMode: true), newestHasMobile: true))
    }

    func testACallBeforeAnyBeginChangesNothing() {
        var state = OpeningFigureState()
        XCTAssertFalse(state.afterApply(entry: live, newestHasMobile: true))
        XCTAssertFalse(state.afterBackfill(entry: live))
        XCTAssertFalse(state.done)
    }
}
