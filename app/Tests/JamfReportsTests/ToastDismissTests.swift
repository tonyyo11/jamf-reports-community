import XCTest
@testable import JamfReports

@MainActor
final class ToastDismissTests: XCTestCase {

    func testATimerClearsTheToastItWasStartedFor() {
        let store = WorkspaceStore(demoMode: true)
        let toast = Toast(message: "Report generated", style: .success)
        store.toast = toast
        store.dismissToast(ifShowing: toast.id)
        XCTAssertNil(store.toast)
    }

    /// The first toast's timer fires while a later toast is up: it must leave that one alone.
    func testATimerLeavesAToastThatReplacedItsToast() {
        let store = WorkspaceStore(demoMode: true)
        let first = Toast(message: "Report generated", style: .success)
        let second = Toast(message: "Refresh finished with warnings", style: .warning)
        store.toast = first
        store.toast = second
        store.dismissToast(ifShowing: first.id)
        XCTAssertEqual(store.toast?.id, second.id)
        store.dismissToast(ifShowing: second.id)
        XCTAssertNil(store.toast)
    }

    func testDismissingWithNoToastIsANoOp() {
        let store = WorkspaceStore(demoMode: true)
        store.dismissToast(ifShowing: UUID())
        XCTAssertNil(store.toast)
    }

    func testAToastStaysUpForFourSeconds() {
        XCTAssertEqual(Toast(message: "m", style: .success).displaySeconds, 4)
        XCTAssertEqual(Toast(message: "m", style: .info).displaySeconds, 4)
    }

    func testAWarningOrAFailureStaysUntilItIsDismissed() {
        XCTAssertNil(Toast(message: "m", style: .warning).displaySeconds)
        XCTAssertNil(Toast(message: "m", style: .danger).displaySeconds)
    }

    func testAToastIsAnnouncedWithItsSeverity() {
        XCTAssertEqual(Toast(message: "Saved.", style: .success).spoken, "Saved.")
        XCTAssertEqual(Toast(message: "No room.", style: .warning).spoken, "Warning, No room.")
        XCTAssertEqual(Toast(message: "No room.", style: .danger).spoken, "Error, No room.")
    }

    /// A toast says something about one workspace: it must not sit over the next one's screens,
    /// where Open Run History would open the other history.
    func testAWorkspaceSwitchDropsTheToast() {
        let store = WorkspaceStore(demoMode: true)
        store.toast = Toast(message: "Run failed", style: .danger, action: .runHistory)

        store.setProfile(store.profile)
        XCTAssertNotNil(store.toast, "the same workspace keeps it")

        store.setProfile("another-workspace")
        XCTAssertNil(store.toast)
    }

    func testTurningDemoModeOnDropsTheToast() {
        let store = WorkspaceStore(demoMode: true)
        defer { AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey) }
        store.toast = Toast(message: "Run failed", style: .warning)

        store.setDemoMode(true)

        XCTAssertNil(store.toast)
    }

    /// A warning stays until it is dismissed, so a toast that would clear itself does not take
    /// its place; it is still told to VoiceOver.
    func testALaterSuccessLeavesAKeptWarningUp() {
        let store = WorkspaceStore(demoMode: true)
        var told: [String] = []
        store.announceToast = { told.append($0) }
        let warning = Toast(message: "Some names may show.", style: .warning)
        store.toast = warning

        store.toast = Toast(message: "Copied.", style: .success)

        XCTAssertEqual(store.toast?.id, warning.id)
        XCTAssertEqual(told, ["Copied."])
    }

    func testAKeptToastIsStillReplacedByAKeptOneAndClearedOnDismissal() {
        let store = WorkspaceStore(demoMode: true)
        var told: [String] = []
        store.announceToast = { told.append($0) }
        store.toast = Toast(message: "Some names may show.", style: .warning)
        let failure = Toast(message: "Refresh failed", style: .danger)

        store.toast = failure
        XCTAssertEqual(store.toast?.id, failure.id)
        store.toast = nil
        XCTAssertNil(store.toast)
        let next = Toast(message: "Copied.", style: .success)
        store.toast = next
        XCTAssertEqual(store.toast?.id, next.id)
        XCTAssertEqual(told, [], "the toast on screen announces itself")
    }

    /// The copy worked, so what goes with it is a warning, not an error.
    func testTheSharingGapNoticeIsAWarning() {
        let said = expectation(forNotification: .systemActionDenied, object: nil) {
            $0.userInfo?["style"] as? Toast.Style == .warning
        }
        SystemActions.warnOfSharingGap(isListed: false)
        wait(for: [said], timeout: 2)
    }
}
