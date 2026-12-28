import Foundation
import XCTest
@testable import JamfReports

/// The included CLI registers the background item before most commands. A Login Items call
/// has no timeout, so one that never answers must not hold every command behind it.
/// The hang guards sit below `LoginItemsCall.limit`: a caller that stopped forwarding its
/// shorter wait would run the default 20 s and fail them, though it ends.
@MainActor
final class BootstrapTickerHeadlessTests: XCTestCase {
    private func wantTheTicker() {
        var policy = AutomationPolicy()
        policy.isManaged = true
        let defaults = AppSupport.defaults
        let saved = defaults.object(forKey: AutomationPolicy.storageKey)
        defaults.set(policy.serialize(), forKey: AutomationPolicy.storageKey)
        addTeardownBlock { defaults.set(saved, forKey: AutomationPolicy.storageKey) }
    }

    func testAnItemThatNeedsRegisteringIsRegisteredOnce() {
        wantTheTicker()
        let registrar = StubTickerRegistrar(status: .notRegistered)

        WorkspaceStore.bootstrapTickerHeadless(registrar: registrar)

        XCTAssertEqual(registrar.registerCalls, 1)
    }

    /// Managed automation that has never run has only this time to count silence from.
    func testAnEnabledItemWithNoRegistrationTimeGetsOne() {
        wantTheTicker()
        let defaults = AppSupport.defaults
        let saved = defaults.object(forKey: TickerWakeCheck.registeredKey)
        addTeardownBlock { defaults.set(saved, forKey: TickerWakeCheck.registeredKey) }
        defaults.removeObject(forKey: TickerWakeCheck.registeredKey)

        WorkspaceStore.bootstrapTickerHeadless(
            registrar: StubTickerRegistrar(status: .enabled))

        XCTAssertNotNil(TickerWakeCheck.registeredAt())
    }

    func testAnItemTheOperatorHasNotApprovedIsNotRegisteredOver() {
        wantTheTicker()
        let registrar = StubTickerRegistrar(status: .requiresApproval)

        WorkspaceStore.bootstrapTickerHeadless(registrar: registrar)

        XCTAssertEqual(registrar.registerCalls, 0)
    }

    func testNothingIsRegisteredWhenNothingWantsTheTicker() {
        let registrar = StubTickerRegistrar(status: .notRegistered)

        WorkspaceStore.bootstrapTickerHeadless(registrar: registrar)

        XCTAssertEqual(registrar.registerCalls, 0)
    }

    func testARegisterThatNeverAnswersDoesNotHoldTheCommand() {
        wantTheTicker()
        let registrar = NeverAnsweringRegistrar()
        addTeardownBlock { registrar.release() }
        let began = ContinuousClock.now

        WorkspaceStore.bootstrapTickerHeadless(registrar: registrar, waitingUpTo: 0.3)

        XCTAssertLessThan(began.duration(to: .now), .seconds(LoginItemsCall.limit - 5), "the wait is bounded")
        XCTAssertTrue(registrar.registerStarted, "the call was made")
    }

    func testAStatusReadThatNeverAnswersDoesNotHoldTheCommand() {
        wantTheTicker()
        let registrar = NeverAnsweringRegistrar(holdsStatus: true)
        addTeardownBlock { registrar.release() }
        let began = ContinuousClock.now

        WorkspaceStore.bootstrapTickerHeadless(registrar: registrar, waitingUpTo: 0.3)

        XCTAssertLessThan(began.duration(to: .now), .seconds(LoginItemsCall.limit - 5), "the read is bounded too")
    }

    /// The line `schedules list` prints after its table reads the status too.
    func testTheWakeCheckLineDoesNotWaitForAStatusThatNeverAnswers() {
        wantTheTicker()
        let registrar = NeverAnsweringRegistrar(holdsStatus: true)
        addTeardownBlock { registrar.release() }
        let began = ContinuousClock.now

        let text = TickerWakeCheck.reading(registrar: registrar, waitingUpTo: 1).line

        XCTAssertLessThan(began.duration(to: .now), .seconds(LoginItemsCall.limit - 5), "the read is bounded")
        XCTAssertEqual(text, "[warn] ticker: Login Items did not answer in 1 s")
    }

    /// `schedules list` prints the line after its table: an unreadable store is named, where it
    /// used to read as "nothing is scheduled" and stay silent.
    func testTheWakeCheckLineNamesAStoreThatCannotBeRead() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-unreadable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let text = TickerWakeCheck.reading(
            registrar: StubTickerRegistrar(status: .enabled), storeURL: url, blocked: nil,
            policy: AutomationPolicy()).line

        XCTAssertTrue(
            text.hasPrefix("[warn] ticker: enabled; schedules.json is not a regular file"), text)
    }

    func testTheWakeCheckLineStillReportsAStatusThatAnswers() {
        let text = TickerWakeCheck.reading(
            registrar: StubTickerRegistrar(status: .enabled), waitingUpTo: 5, state: TickState(),
            storeURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("jrc-no-store-\(UUID().uuidString).json"),
            blocked: nil, policy: AutomationPolicy()).line

        XCTAssertTrue(text.hasPrefix("ticker: enabled"), text)
    }
}

/// A Login Items call that does not answer until the test lets it go (bounded at 30 seconds,
/// so a failed test cannot leave its thread here).
final class NeverAnsweringRegistrar: TickerRegistrar, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var open = false
    private let holdsStatus: Bool

    init(holdsStatus: Bool = false) { self.holdsStatus = holdsStatus }

    var registerStarted: Bool { lock.withLock { started } }
    func release() { lock.withLock { open = true } }

    private func hold() {
        let end = Date().addingTimeInterval(30)
        while Date() < end, !lock.withLock({ open }) { Thread.sleep(forTimeInterval: 0.01) }
    }

    var status: TickerStatus {
        if holdsStatus { hold() }
        return .notRegistered
    }

    func register() throws {
        lock.withLock { started = true }
        hold()
    }

    func unregister() throws {}
    func openLoginItems() {}
}
