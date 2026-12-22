import XCTest
@testable import JamfReports

@MainActor
final class ErrorStateViewTests: XCTestCase {
    func test_initWithoutRetry() {
        _ = ErrorStateView(title: "Failed", message: "corrupt file")
    }

    func test_initWithCommands() {
        _ = ErrorStateView(title: "Failed", message: "x", commands: ["jamf-cli pro auth"])
    }

    func test_retryActionIsInvoked() {
        var fired = false
        let v = ErrorStateView(title: "Failed", message: "x", retry: { fired = true })
        v.invokeRetryForTesting()
        XCTAssertTrue(fired)
    }

    /// The button beside Retry opens the screen through `.navigateToTab`, as every other jump
    /// does, and a card with no remedy offers none.
    func test_remedyOpensItsScreen() {
        var opened: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .navigateToTab, object: nil, queue: nil
        ) { note in opened = note.userInfo?["tab"] as? String }
        defer { NotificationCenter.default.removeObserver(observer) }
        ErrorStateView(title: "Failed", message: "x", remedy: .sources).invokeRemedyForTesting()
        XCTAssertEqual(opened, Tab.sources.rawValue)
        opened = nil
        ErrorStateView(title: "Failed", message: "x").invokeRemedyForTesting()
        XCTAssertNil(opened)
    }

    /// The seam fires the action the card's button holds, so its label and screen are tested
    /// too: a button wired to another tab fails here.
    func test_remedyActionNamesItsScreen() {
        let card = ErrorStateView(title: "Failed", message: "x", remedy: .sources)
        XCTAssertEqual(card.remedyAction?.label, "Open \(Tab.sources.label)")
        XCTAssertNil(ErrorStateView(title: "Failed", message: "x").remedyAction)
    }
}
