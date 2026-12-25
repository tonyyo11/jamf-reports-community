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

    /// A reload that finds the open workspace gone moves to another one, or to the demo when
    /// none is left.
    func testAReloadThatLeavesTheWorkspaceDropsTheToast() {
        final class Listed { var names = ["alpha", "beta"] }
        let listed = Listed()
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] },
            discoverProfiles: {
                listed.names.map { JamfCLIProfile(name: $0, url: "", schedules: 0, status: .idle) }
            },
            jamfCLIInstallation: { nil })
        store.resolveAuthMethod = { _ in nil }
        store.importLegacySchedules = {}

        store.toast = Toast(message: "Run failed", style: .danger)
        store.reloadFromDisk(refreshesHealth: false)
        XCTAssertNotNil(store.toast, "the same workspace keeps it")

        listed.names.removeAll { $0 == store.profile }
        store.reloadFromDisk(refreshesHealth: false)
        XCTAssertNil(store.toast, "another workspace")

        store.toast = Toast(message: "Run failed", style: .danger)
        listed.names = []
        store.reloadFromDisk(refreshesHealth: false)
        XCTAssertNil(store.toast, "the demo")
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
        let later = Toast(message: "Exported.", style: .success)
        store.toast = later
        XCTAssertEqual(store.toast?.id, later.id, "a success takes another success's place")
        XCTAssertEqual(told, [], "the toast on screen announces itself")
    }

    /// A click that is refused has to show something, and the warning it covers must not be
    /// lost: it comes back when the notice goes.
    func testARefusalCoversAKeptWarningUntilItGoes() {
        let store = WorkspaceStore(demoMode: true)
        var told: [String] = []
        store.announceToast = { told.append($0) }
        let failure = Toast(message: "Refresh failed", style: .danger, action: .runHistory)
        store.toast = failure
        let refusal = Toast(message: "A run is already going.", style: .info)

        store.toast = refusal
        XCTAssertEqual(store.toast?.id, refusal.id)
        XCTAssertEqual(store.toast?.isReturn, false)
        store.toast = Toast(message: "Wait for it to finish.", style: .info)
        store.toast = Toast(message: "Copied.", style: .success)
        store.dismissToast(ifShowing: store.toast?.id ?? UUID())

        XCTAssertEqual(store.toast?.id, failure.id)
        XCTAssertEqual(store.toast?.isReturn, true, "not announced a second time")
        XCTAssertNil(store.toast?.displaySeconds)
        XCTAssertEqual(told, [], "each toast that takes the screen announces itself")
        store.dismissToast(ifShowing: failure.id)
        XCTAssertNil(store.toast)
    }

    func testARefusalWithAButtonAlsoGivesTheWarningBack() {
        let store = WorkspaceStore(demoMode: true)
        let warning = Toast(message: "Some names may show.", style: .warning)
        store.toast = warning
        store.toast = Toast(message: "That tab is hidden.", style: .info, action: .settings)

        store.toast = nil

        XCTAssertEqual(store.toast?.id, warning.id)
    }

    /// A newer warning or failure is the one that waits; the covered one is not brought back.
    func testAWarningThatFollowsARefusalEndsTheOlderWait() {
        let store = WorkspaceStore(demoMode: true)
        store.toast = Toast(message: "Some names may show.", style: .warning)
        store.toast = Toast(message: "A run is already going.", style: .info)
        let failure = Toast(message: "Refresh failed", style: .danger)
        store.toast = failure

        store.dismissToast(ifShowing: failure.id)

        XCTAssertNil(store.toast)
    }

    func testAWorkspaceSwitchDropsTheCoveredToastToo() {
        let store = WorkspaceStore(demoMode: true)
        store.toast = Toast(message: "Run failed", style: .danger)
        store.toast = Toast(message: "A run is already going.", style: .info)

        store.setProfile("another-workspace")

        XCTAssertNil(store.toast)
    }

    /// The copy worked, so what goes with it is a warning, not an error.
    func testTheSharingGapNoticeIsAWarning() {
        let said = expectation(forNotification: .systemActionDenied, object: nil) {
            // Spoken too: a warning after a copy that worked was read out as an error.
            Toast.denied($0.userInfo)?.style == .warning
                && Toast.denied($0.userInfo)?.spoken.hasPrefix("Warning") == true
        }
        SystemActions.warnOfSharingGap(isListed: false)
        wait(for: [said], timeout: 2)
        XCTAssertEqual(Toast.denied(["message": "No access."])?.style, .danger)
        XCTAssertNil(Toast.denied(nil))
    }

    /// Nothing is timed out from under its reader: the choice is the store's, not the view's.
    func testAWaitingToastIsNotTimedOutAndAPassingOneIs() async {
        let waiting = [
            Toast(message: "w", style: .warning), Toast(message: "d", style: .danger),
            Toast(message: "b", style: .info, action: .runHistory),
        ]
        for shown in waiting {
            let store = WorkspaceStore(demoMode: true)
            store.toast = shown
            await store.expireToast(shown) { _ in }
            XCTAssertEqual(store.toast?.id, shown.id, shown.message)
        }
        let store = WorkspaceStore(demoMode: true)
        let passing = Toast(message: "s", style: .success)
        store.toast = passing
        await store.expireToast(passing) { _ in }
        XCTAssertNil(store.toast)
    }
}

