import XCTest
@testable import JamfReports

/// Source timing runs jamf-cli under its own tick-lock hold, so a collect, a report and a
/// second timing run are refused while it runs, and it is refused while any of them runs.
@MainActor
final class SourceTimingHoldTests: XCTestCase {

    func testTheTimingRefusalIsACollectRefusal() {
        XCTAssertTrue(CLIBridgeError.timingInProgress.isCollectRefusal)
        XCTAssertTrue(CLIBridgeError.isCollectRefusal(CLIBridgeError.timingInProgress))
        XCTAssertEqual(
            CLIBridgeError.timingInProgress.errorDescription,
            "Source timing is running — try again when it finishes")
    }

    func testATimingHoldRefusesACollectAndASecondTiming() async throws {
        _ = useTemporaryTickLock()
        let started = HoldFlag(), finish = HoldFlag()
        defer { finish.set() }
        let timing = Task { @MainActor in
            try await CLIBridge.holdingTickLock(purpose: .timing) {
                started.set()
                while !finish.isSet { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        while !started.isSet { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(CLIBridge.collectRefusal(), .timingInProgress)
        for purpose in [CLIBridge.HoldPurpose.collect, .timing] {
            do {
                try await CLIBridge.holdingTickLock(purpose: purpose) { }
                XCTFail("\(purpose) must be refused while timing runs")
            } catch {
                XCTAssertEqual(error as? CLIBridgeError, .timingInProgress)
            }
        }
        finish.set()
        try await timing.value
        XCTAssertNil(CLIBridge.collectRefusal())
    }

    func testACollectHoldRefusesATimingRun() async throws {
        _ = useTemporaryTickLock()
        let started = HoldFlag(), finish = HoldFlag()
        defer { finish.set() }
        let collect = Task { @MainActor in
            try await CLIBridge.holdingTickLock {
                started.set()
                while !finish.isSet { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        while !started.isSet { try await Task.sleep(for: .milliseconds(10)) }
        do {
            try await CLIBridge.holdingTickLock(purpose: .timing) { }
            XCTFail("timing must be refused while a collect runs")
        } catch {
            XCTAssertEqual(error as? CLIBridgeError, .collectInProgress)
        }
        finish.set()
        try await collect.value
    }
}

private final class HoldFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isSet: Bool { lock.withLock { raised } }
    func set() { lock.withLock { raised = true } }
}
