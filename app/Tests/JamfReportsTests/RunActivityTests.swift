import Synchronization
import XCTest
@testable import JamfReports

/// What `RunActivity` was asked, in order, so a test reads the calls instead of the Mac's power
/// assertions.
final class RunActivityLog: Sendable {
    private let lines = Mutex<[String]>([])
    var values: [String] { lines.withLock { $0 } }
    func add(_ line: String) { lines.withLock { $0.append(line) } }
}

extension XCTestCase {
    /// Swaps in a backend that records, and puts the real one back at teardown.
    func recordRunActivity() -> RunActivityLog {
        let log = RunActivityLog()
        let saved = RunActivity.backend
        RunActivity.backend = RunActivity.Backend(
            begin: { log.add("begin: \($0)") }, end: { log.add("end") })
        addTeardownBlock { RunActivity.backend = saved }
        return log
    }
}

/// A run that can sleep the Mac partway through (an overnight collect, a report, a backup)
/// holds it awake until it ends, on every way out: success, a throw, a cancel and a stalled
/// call that outlives the lock. Runs nest, and an inner one never lets the outer one go.
@MainActor
final class RunActivityTests: XCTestCase {

    private struct Boom: Error {}

    /// Waits for `log` to have `count` lines, so a test can act while a run is in flight.
    private func waitForLines(_ log: RunActivityLog, _ count: Int) async throws {
        for _ in 0..<500 where log.values.count < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThanOrEqual(log.values.count, count, "\(log.values)")
    }

    // MARK: - The counter

    func testNestedRunsAskOnceAndReleaseAtTheLastEnd() {
        let log = recordRunActivity()
        RunActivity.begin("Report")
        RunActivity.begin("Collect")
        RunActivity.end()
        XCTAssertEqual(log.values, ["begin: Report in progress"], "the inner end keeps the outer")
        RunActivity.end()
        XCTAssertEqual(log.values, ["begin: Report in progress", "end"])
    }

    // MARK: - The GUI holds (collect, report, tool update, merge)

    func testACollectAsksOnceAndReleasesOnSuccess() async throws {
        _ = useTemporaryTickLock()
        let log = recordRunActivity()
        let seen = RunActivityLog()
        let value = try await CLIBridge.holdingTickLock {
            seen.add(contentsOf: log.values)
            return 7
        }
        XCTAssertEqual(value, 7)
        XCTAssertEqual(seen.values, ["begin: Collect in progress"], "held while it runs")
        XCTAssertEqual(log.values, ["begin: Collect in progress", "end"])
    }

    func testACollectReleasesWhenItThrows() async throws {
        _ = useTemporaryTickLock()
        let log = recordRunActivity()
        do {
            try await CLIBridge.holdingTickLock { throw Boom() }
            XCTFail("the error must reach the caller")
        } catch is Boom {}
        XCTAssertEqual(log.values, ["begin: Collect in progress", "end"])
    }

    func testACollectReleasesWhenItIsCancelled() async throws {
        _ = useTemporaryTickLock()
        let log = recordRunActivity()
        let run = Task { @MainActor in
            try await CLIBridge.holdingTickLock { try await Task.sleep(for: .seconds(60)) }
        }
        try await waitForLines(log, 1)
        run.cancel()
        _ = await run.result
        XCTAssertEqual(log.values, ["begin: Collect in progress", "end"])
    }

    /// The collect a report run asks for runs under the report's hold, so the system is asked
    /// once for the whole run and is not released between the collect and the report.
    func testAReportRunHoldsOnceThroughItsCollect() async throws {
        _ = useTemporaryTickLock()
        let log = recordRunActivity()
        let afterCollect = RunActivityLog()
        try await CLIBridge.holdingGenerate {
            try await CLIBridge.holdingTickLock {}
            afterCollect.add(contentsOf: log.values)
        }
        XCTAssertEqual(afterCollect.values, ["begin: Report in progress"])
        XCTAssertEqual(log.values, ["begin: Report in progress", "end"])
    }

    /// A second collect turned away by the first never began, so it cannot end the first.
    func testARefusedCollectLeavesTheRunningOneHeld() async throws {
        _ = useTemporaryTickLock()
        let log = recordRunActivity()
        let afterRefusal = RunActivityLog()
        try await CLIBridge.holdingTickLock {
            do {
                try await CLIBridge.holdingTickLock {}
                XCTFail("a second collect must be refused")
            } catch CLIBridgeError.collectInProgress {}
            afterRefusal.add(contentsOf: log.values)
        }
        XCTAssertEqual(afterRefusal.values, ["begin: Collect in progress"])
        XCTAssertEqual(log.values, ["begin: Collect in progress", "end"])
    }

    // MARK: - A process that holds the lock for a run (`--scheduled-run`, the included CLI)

    private func temporaryLock() -> TickLock {
        let lock = TickLock(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("run-activity-\(UUID().uuidString).lock"))
        addTeardownBlock { try? FileManager.default.removeItem(at: lock.url) }
        return lock
    }

    func testAHeldRunNamesItsKindAndReleasesOnSuccessAndOnAThrow() async throws {
        let lock = temporaryLock()
        let log = recordRunActivity()
        let value = try await lock.holdingForRun(activity: "Scheduled run") { 3 }
        XCTAssertEqual(value, 3)
        XCTAssertEqual(log.values, ["begin: Scheduled run in progress", "end"])

        do {
            _ = try await lock.holdingForRun(activity: "Command-line run") { throw Boom() }
            XCTFail("the error must reach the caller")
        } catch is Boom {}
        XCTAssertEqual(log.values.suffix(2), ["begin: Command-line run in progress", "end"])
    }

    func testARunTurnedAwayByTheLockAsksForNothing() async throws {
        let lock = temporaryLock()
        let log = recordRunActivity()
        guard case .acquired(let other) = lock.claim() else { return XCTFail("no claim") }
        defer { other.release() }
        let result = await lock.holdingForRun(activity: "Scheduled run") { 1 }
        XCTAssertNil(result)
        XCTAssertEqual(log.values, [])
    }

    /// A call that never answers outlives the lock (the heartbeat gives it up after its limit
    /// and the real process exits); a body that goes on is still a run, so it stays held until
    /// it ends.
    func testARunPastTheLockLimitStaysHeldUntilItEnds() async throws {
        let lock = temporaryLock()
        let log = recordRunActivity()
        let gaveUp = RunActivityLog()
        let seen = RunActivityLog()
        _ = try await lock.holdingForRun(
            beatEvery: .milliseconds(5), limit: .milliseconds(30), onGiveUp: { gaveUp.add("up") },
            activity: "Scheduled run"
        ) {
            for _ in 0..<500 where gaveUp.values.isEmpty {
                try await Task.sleep(for: .milliseconds(10))
            }
            seen.add(contentsOf: log.values)
        }
        XCTAssertEqual(gaveUp.values, ["up"])
        XCTAssertEqual(seen.values, ["begin: Scheduled run in progress"], "held after the give-up")
        XCTAssertEqual(log.values, ["begin: Scheduled run in progress", "end"])
    }

    /// A lock file that cannot be written still runs the body, as the tick would not: it is a
    /// run all the same.
    func testARunWithAnUnwritableLockFileIsStillHeld() async throws {
        let log = recordRunActivity()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString)/tick.lock")
        let result = await TickLock(url: missing).holdingForRun(activity: "Scheduled run") { 7 }
        XCTAssertEqual(result, 7)
        XCTAssertEqual(log.values, ["begin: Scheduled run in progress", "end"])
    }

    func testAnIncludedCLICommandNamesItself() async throws {
        let lock = temporaryLock()
        let log = recordRunActivity()
        try await CLIRun.exclusively(
            profile: "run-activity", lock: lock
        ) { @Sendable () -> Void in }
        XCTAssertEqual(log.values, ["begin: Command-line run in progress", "end"])
    }

    // MARK: - A backup from the Backups screen

    /// The request is already taken when the backup does its work (the product check runs
    /// inside it), and a backup that then fails ends what it began.
    func testABackupIsHeldWhileItWorks() async throws {
        let log = recordRunActivity()
        let during = RunActivityLog()
        do {
            _ = try await CLIBridge().backupRun(
                profile: "run-activity", label: nil,
                resolved: { _ in
                    during.add(contentsOf: log.values)
                    return nil
                }
            ) { _ in }
            XCTFail("with no jamf-cli the backup must throw")
        } catch CLIBridgeError.executableNotFound {}
        XCTAssertEqual(during.values, ["begin: Backup in progress"])
        XCTAssertEqual(log.values, ["begin: Backup in progress", "end"])
    }

    /// Back up now takes no lock, so it asks on its own, and a backup that fails at once ends
    /// what it began.
    func testABackupReleasesWhenItFails() async throws {
        let log = recordRunActivity()
        do {
            _ = try await CLIBridge().backupRun(profile: "", label: nil) { _ in }
            XCTFail("an invalid profile must throw")
        } catch CLIBridgeError.invalidProfile {}
        XCTAssertEqual(log.values, ["begin: Backup in progress", "end"])
    }

    // MARK: - A health audit and a group analysis from their screens

    /// Neither takes the tick lock, so each asks on its own. An invalid profile ends the call
    /// at once, after its first line: the request is held by then and released on the throw.
    func testAnAuditIsHeldWhileItWorksAndReleasesOnAThrow() async throws {
        let log = recordRunActivity()
        let during = RunActivityLog()
        do {
            _ = try await CLIBridge().audit(profile: "", category: nil) { _ in
                during.add(contentsOf: log.values)
            }
            XCTFail("an invalid profile must throw")
        } catch CLIBridgeError.invalidProfile {}
        XCTAssertEqual(during.values, ["begin: Health audit in progress"])
        XCTAssertEqual(log.values, ["begin: Health audit in progress", "end"])
    }

    func testAGroupAnalysisIsHeldWhileItWorksAndReleasesOnAThrow() async throws {
        let log = recordRunActivity()
        let during = RunActivityLog()
        do {
            _ = try await CLIBridge().groupHygiene(profile: "") { _ in
                during.add(contentsOf: log.values)
            }
            XCTFail("an invalid profile must throw")
        } catch CLIBridgeError.invalidProfile {}
        XCTAssertEqual(during.values, ["begin: Group analysis in progress"])
        XCTAssertEqual(log.values, ["begin: Group analysis in progress", "end"])
    }

    /// The audit a report run starts first joins the report's request: one ask, one release.
    func testAnAuditInsideAReportRunJoinsItsRequest() async throws {
        _ = useTemporaryTickLock()
        let log = recordRunActivity()
        try await CLIBridge.holdingGenerate {
            do {
                _ = try await CLIBridge().audit(profile: "", category: nil) { _ in }
            } catch CLIBridgeError.invalidProfile {}
        }
        XCTAssertEqual(log.values, ["begin: Report in progress", "end"])
    }
}

/// The real backend, once: a smoke run that would trap if the token were ended twice or
/// kept past a replacement. What macOS shows for it is read with `pmset -g assertions`.
final class RunActivitySystemBackendTests: XCTestCase {
    func testTheSystemBackendTakesAndReleasesItsRequest() {
        let system = RunActivity.Backend.system
        system.end()
        system.begin("Test run")
        system.begin("Test run again")
        system.end()
        system.end()
    }
}

extension RunActivityLog {
    func add(contentsOf lines: [String]) { lines.forEach(add) }
}
