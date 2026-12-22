import XCTest
@testable import JamfReports

/// The collect-then-generate flow and the AI narrative: the narrative reads the snapshots, so
/// it must be asked for after the collect has refreshed them, and only if the collect worked.
/// `runCollectThenGenerate` is the injected core of `CLIBridge.collectThenGenerate`, the way
/// `runGenerateAll` is for `generateAll`, so no jamf-cli runs here.
@MainActor
final class CollectThenGenerateNarrativeTests: XCTestCase {

    private struct Boom: Error {}

    /// The flow holds the tick lock; keep it off the real one.
    private func holdingATemporaryLock() { _ = useTemporaryTickLock() }

    private final class Events {
        var log: [String] = []
    }

    func testNarrativeIsAskedForAfterTheCollectAndHandedToGenerate() async throws {
        holdingATemporaryLock()
        let events = Events()
        let exit = try await CLIBridge.runCollectThenGenerate(
            collect: { events.log.append("collect"); return 0 },
            narrative: { events.log.append("narrative"); return "Fleet is healthy." },
            generate: { events.log.append("generate: \($0 ?? "nil")"); return 0 }
        )
        XCTAssertEqual(exit, 0)
        XCTAssertEqual(events.log, ["collect", "narrative", "generate: Fleet is healthy."])
    }

    func testNarrativeIsNotAskedForWhenTheCollectFails() async throws {
        holdingATemporaryLock()
        let events = Events()
        let exit = try await CLIBridge.runCollectThenGenerate(
            collect: { events.log.append("collect"); return CLIBridge.exitCodeUnauthorized },
            narrative: { events.log.append("narrative"); return "unused" },
            generate: { events.log.append("generate: \($0 ?? "nil")"); return 0 }
        )
        XCTAssertEqual(exit, CLIBridge.exitCodeUnauthorized)
        XCTAssertEqual(events.log, ["collect"])
    }

    /// 7 out of the run means "report written without some sheets", so a collect's 7 is a
    /// failure of the run, and the report is not made.
    func testACollectsPartialExitIsAFailureNotAReportWithFailedSheets() async throws {
        holdingATemporaryLock()
        let events = Events()
        var stopped: Int32?
        let exit = try await CLIBridge.runCollectThenGenerate(
            collect: { events.log.append("collect"); return CLIBridge.exitCodePartialFailure },
            narrative: { events.log.append("narrative"); return "unused" },
            collectStopped: { stopped = $0 },
            generate: { events.log.append("generate: \($0 ?? "nil")"); return 0 }
        )
        XCTAssertEqual(exit, 1)
        XCTAssertEqual(stopped, CLIBridge.exitCodePartialFailure, "the message names the collect's own")
        XCTAssertFalse(CLIBridge.reportWasWritten(exit: exit))
        XCTAssertEqual(events.log, ["collect"])
    }

    func testAReportsPartialExitReachesTheCaller() async throws {
        holdingATemporaryLock()
        var stopped: Int32?
        let exit = try await CLIBridge.runCollectThenGenerate(
            collect: { 0 }, narrative: nil, collectStopped: { stopped = $0 },
            generate: { _ in CLIBridge.exitCodePartialFailure })
        XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure)
        XCTAssertNil(stopped, "a collect that finished is not what stopped the run")
    }

    /// The Overview and Archive failure toasts: the collect's own reason when it stopped the run
    /// (7 is a partial failure of the collect, not a report written without sheets), else the
    /// run's own line.
    func testTheFailureToastNamesTheCollectThatStoppedTheRun() {
        XCTAssertEqual(
            CLIBridge.collectStoppedMessage(CLIBridge.exitCodePartialFailure, else: "Generate failed"),
            CLIBridge.explainExit(CLIBridge.exitCodePartialFailure, operation: "Collect"))
        XCTAssertEqual(CLIBridge.collectStoppedMessage(nil, else: "Generate failed"),
                       "Generate failed")
    }

    func testNarrativeIsNotAskedForWhenTheCollectThrows() async {
        holdingATemporaryLock()
        let events = Events()
        do {
            _ = try await CLIBridge.runCollectThenGenerate(
                collect: { events.log.append("collect"); throw Boom() },
                narrative: { events.log.append("narrative"); return "unused" },
                generate: { events.log.append("generate: \($0 ?? "nil")"); return 0 }
            )
            XCTFail("the collect's error must reach the caller")
        } catch {
            XCTAssertTrue(error is Boom)
        }
        XCTAssertEqual(events.log, ["collect"])
    }

    /// AI off, no data, a timeout: `makeForGUIGenerate` answers nil and the report goes ahead.
    func testAMissingNarrativeStillGenerates() async throws {
        holdingATemporaryLock()
        let events = Events()
        let exit = try await CLIBridge.runCollectThenGenerate(
            collect: { events.log.append("collect"); return 0 },
            narrative: { events.log.append("narrative"); return nil },
            generate: { events.log.append("generate: \($0 ?? "nil")"); return 7 }
        )
        XCTAssertEqual(exit, 7, "generate's own exit code is the flow's")
        XCTAssertEqual(events.log, ["collect", "narrative", "generate: nil"])
    }

    /// The callers that never ask for a narrative (the scheduler, the Trends button).
    func testNoNarrativeSourceGeneratesWithNil() async throws {
        holdingATemporaryLock()
        let events = Events()
        let exit = try await CLIBridge.runCollectThenGenerate(
            collect: { events.log.append("collect"); return 0 },
            narrative: nil,
            generate: { events.log.append("generate: \($0 ?? "nil")"); return 0 }
        )
        XCTAssertEqual(exit, 0)
        XCTAssertEqual(events.log, ["collect", "generate: nil"])
    }
}
