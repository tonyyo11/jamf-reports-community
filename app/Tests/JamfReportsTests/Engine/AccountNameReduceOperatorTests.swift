import Foundation
import XCTest
@testable import JamfReports

/// The Config Doctor action that removes account names on a shared workspace
/// (`reduceAccountNamesForOperator`, case matrix A9-A13).
@MainActor
final class AccountNameReduceOperatorTests: XCTestCase {

    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var workspace: URL!
    nonisolated(unsafe) private var dataDir: URL!
    nonisolated(unsafe) private var support: URL!
    private let profile = "reduceop"

    private static let names = #"""
        [{"id":"1","general":{"name":"Mac-A","lastLoggedInUsernameMdm":"placeholder-user"},
          "userAndLocation":{"username":"placeholder-user","realname":"Placeholder Name"}}]
        """#

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reduce-op-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        // Shared storage: the automatic pass refuses it, the operator's runs.
        try config("shared_workspace:\n  enabled: true\n")
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    nonisolated private func config(_ extra: String) throws {
        try ("jamf_cli:\n  profile: \"\(profile)\"\n" + extra).write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    @discardableResult
    private func snapshot(_ stamp: String) throws -> URL {
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("computers_\(stamp).json")
        try Data(Self.names.utf8).write(to: file)
        return file
    }

    private func text(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    private var claimURL: URL {
        workspace.appendingPathComponent("automation/\(SharedWorkspace.claimFilename)")
    }

    private var stateFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(
            atPath: dataDir.appendingPathComponent("state").path)) ?? []
    }

    private func plantPeerClaim(expiresIn seconds: TimeInterval) throws {
        let now = Date()
        let claim = SharedWorkspace.Claim(
            host: .init(id: "peer-mac", name: "Peer Mac"), operation: "collect",
            startedAt: now.addingTimeInterval(min(0, seconds) - 60),
            expiresAt: now.addingTimeInterval(seconds), pid: 1, appVersion: "2.11.0")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(
            at: claimURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(claim).write(to: claimURL)
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ value: String) { lock.lock(); stored.append(value); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    /// The live claim functions and a hold on a real temporary lock (`bodyHold` bound), or the
    /// live `holdingTickLock(purpose: .reduce)` when `liveHold`.
    private func deps(
        hold: TickLockHold? = nil, calls: Calls = Calls(), renewal: TimeInterval = 3600,
        claim: (@Sendable (String) -> SharedWorkspace.ClaimDecision)? = nil,
        walk: SnapshotRewriteWalk.Dependencies = .live
    ) throws -> ReportEngine.OperatorReduceDependencies {
        var deps = ReportEngine.OperatorReduceDependencies.live
        if let hold {
            deps.hold = { body in
                try await TickLock.$bodyHold.withValue(hold) { try await body() }
            }
        }
        deps.acquireClaim = { profile in
            calls.add("acquire")
            return claim?(profile) ?? SharedWorkspace.acquire(
                profile: profile, operation: ReportEngine.reduceClaimOperation, ttl: 3600)
        }
        deps.releaseClaim = { calls.add("release"); SharedWorkspace.release(profile: $0) }
        deps.claimRenewal = renewal
        deps.walk = walk
        deps.appSupport = support
        return deps
    }

    private func run(
        _ deps: ReportEngine.OperatorReduceDependencies,
        run: ReportEngine.AccountNameReduceRun? = nil
    ) async throws -> ReportEngine.OperatorReduceOutcome {
        try await Self.run(profile, deps, run ?? .init(profile: profile))
    }

    private static func run(
        _ profile: String, _ deps: ReportEngine.OperatorReduceDependencies,
        _ run: ReportEngine.AccountNameReduceRun
    ) async throws -> ReportEngine.OperatorReduceOutcome {
        try await ReportEngine.reduceAccountNamesForOperator(
            workspace: try WorkspaceID(validating: profile), run: run, deps: deps,
            onLine: { _ in })
    }

    // MARK: - A9

    func testA9AFreeClaimReducesUnderTheReduceHoldAndReleasesTheClaim() async throws {
        _ = useTemporaryTickLock()
        let file = try snapshot("2026-01-01T000000")
        let calls = Calls()
        let tracker = ReportEngine.AccountNameReduceRun(profile: profile)
        var deps = try deps(calls: calls)
        let held = Calls()
        deps.acquireClaim = { profile in
            held.add(TickLock.bodyHoldsLock ? "held" : "not held")
            calls.add("acquire")
            return SharedWorkspace.acquire(
                profile: profile, operation: ReportEngine.reduceClaimOperation, ttl: 3600)
        }
        let outcome = try await Self.run(profile, deps, tracker)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(record.complete)
        XCTAssertEqual(record.reduced, 1)
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
        XCTAssertEqual(
            ReportEngine.accountNameReduceRecord(dataDir: dataDir)
                .map { Int($0.startedAt.timeIntervalSince1970) },
            Int(record.startedAt.timeIntervalSince1970), "the record has its startedAt")
        XCTAssertEqual(tracker.record?.reduced, 1, "progress reaches the row")
        XCTAssertEqual(held.all, ["held"], "the claim is taken under the lock")
        XCTAssertEqual(calls.all, ["acquire", "release"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimURL.path), "claim released")
        XCTAssertNil(CLIBridge.collectRefusal(), "hold ended")
    }

    /// The claim names the operation while the pass runs, and is renewed every `claimRenewal`.
    func testTheClaimIsRenewedWhileThePassRuns() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        for stamp in ["2026-01-01T000000", "2026-01-02T000000", "2026-01-03T000000"] {
            try snapshot(stamp)
        }
        let calls = Calls()
        let seen = Calls()
        let deps = try deps(hold: hold, calls: calls, renewal: 0) { profile in
            seen.add(SharedWorkspace.readClaim(profile: profile)?.operation ?? "none")
            return SharedWorkspace.acquire(
                profile: profile, operation: ReportEngine.reduceClaimOperation, ttl: 3600)
        }
        _ = try await run(deps)
        XCTAssertEqual(calls.all, ["acquire", "acquire", "acquire", "acquire", "release"])
        XCTAssertEqual(Array(seen.all.dropFirst()),
                       Array(repeating: ReportEngine.reduceClaimOperation, count: 3))
    }

    /// A renewal that finds another Mac's claim (this Mac slept past the TTL) stops the pass.
    func testARenewalThatFindsAPeerStopsThePass() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let files = try ["2026-01-01T000000", "2026-01-02T000000"].map { try snapshot($0) }
        let peer = SharedWorkspace.Claim(
            host: .init(id: "peer-mac", name: "Peer Mac"), operation: "collect",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(600), pid: 1, appVersion: "x")
        let calls = Calls()
        let deps = try deps(hold: hold, calls: calls, renewal: 0) { _ in
            calls.all.count > 1 ? .blocked(peer) : .acquire
        }
        let outcome = try await run(deps)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.reduced, 1)
        XCTAssertTrue(try text(files[0]).contains("Placeholder Name"), "the older is left")
    }

    // MARK: - A10, A11

    func testA10APeerLiveClaimChangesNothing() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let file = try snapshot("2026-01-01T000000")
        try plantPeerClaim(expiresIn: 600)
        let planted = try Data(contentsOf: claimURL)
        let calls = Calls()
        let outcome = try await run(try deps(hold: hold, calls: calls))
        XCTAssertEqual(outcome, .peerClaim(host: "Peer Mac"))
        XCTAssertEqual(try text(file), Self.names)
        XCTAssertEqual(stateFiles, [], "no record, no checked list")
        XCTAssertEqual(try Data(contentsOf: claimURL), planted, "the peer's claim stays")
        XCTAssertEqual(calls.all, ["acquire"], "a claim not taken is not released")
    }

    func testA11AnExpiredPeerClaimIsTakenOver() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let file = try snapshot("2026-01-01T000000")
        try plantPeerClaim(expiresIn: -60)
        let outcome = try await run(try deps(hold: hold))
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(record.complete)
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimURL.path))
    }

    // MARK: - A12, A13

    /// The heartbeat gave the lock up: the pass stops before the next file, incomplete.
    func testA12AHoldGivenUpStopsThePass() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        for stamp in ["2026-01-01T000000", "2026-01-02T000000", "2026-01-03T000000"] {
            try snapshot(stamp)
        }
        let calls = Calls()
        // Renewing after the first file is where the test gives the lock up.
        let deps = try deps(hold: hold, calls: calls, renewal: 0) { profile in
            if calls.all.count > 1 { hold.release() }
            return SharedWorkspace.acquire(
                profile: profile, operation: ReportEngine.reduceClaimOperation, ttl: 3600)
        }
        let outcome = try await run(deps)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.reduced, 1)
        XCTAssertEqual(calls.all.last, "release", "the claim is released")
    }

    func testA12NoHoldNoClaimNoChange() async throws {
        let file = try snapshot("2026-01-01T000000")
        let calls = Calls()
        var deps = try deps(calls: calls)
        deps.hold = { body in try await body() }
        let outcome = try await run(deps)
        XCTAssertEqual(outcome, .notRun)
        XCTAssertEqual(calls.all, [], "no claim without the lock")
        XCTAssertEqual(try text(file), Self.names)
    }

    func testA13AnEvictedPlaceholderIsNotReadAndLeavesThePassIncomplete() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let file = try snapshot("2026-01-01T000000")
        var walk = SnapshotRewriteWalk.Dependencies.live
        walk.isPlaceholder = { _ in true }
        let outcome = try await run(try deps(hold: hold, walk: walk))
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.skipped.placeholder, 1)
        XCTAssertEqual(try text(file), Self.names)
    }

    // MARK: - Stop, keep setting

    func testStopEndsThePassIncomplete() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        for stamp in ["2026-01-01T000000", "2026-01-02T000000"] { try snapshot(stamp) }
        let tracker = ReportEngine.AccountNameReduceRun(profile: profile)
        let calls = Calls()
        let deps = try deps(hold: hold, calls: calls, renewal: 0) { profile in
            if calls.all.count > 1 { tracker.requestStop() }
            return .acquire
        }
        let outcome = try await run(deps, run: tracker)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.reduced, 1)
        XCTAssertEqual(record.left, 1)
    }

    func testAKeptOrUnreadableSettingChangesNothing() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let file = try snapshot("2026-01-01T000000")
        for extra in ["  keep_account_names: maybe\n", "  keep_account_names: true\n",
                      "  keep_account_names: yes\n", "notes: |\n  text\n"] {
            try config(extra)
            let outcome = try await run(try deps(hold: hold))
            XCTAssertEqual(outcome, .notRun, extra)
            XCTAssertEqual(try text(file), Self.names, extra)
            XCTAssertEqual(stateFiles, [], extra)
        }
    }

    /// A refused pass never takes the claim: the keep setting is read first.
    func testARefusedPassTakesNoClaim() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        try snapshot("2026-01-01T000000")
        try config("  keep_account_names: true\n")
        let calls = Calls()
        let outcome = try await run(try deps(hold: hold, calls: calls))
        XCTAssertEqual(outcome, .notRun)
        XCTAssertEqual(calls.all, [], "no claim taken or released")
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimURL.path))
    }

    /// This Mac's record is written when the pass starts, so a crash mid-pass leaves a started,
    /// incomplete record and the row keeps offering the action.
    func testThisMacsRecordIsStartedBeforeTheFirstFile() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        for stamp in ["2026-01-01T000000", "2026-01-02T000000"] { try snapshot(stamp) }
        let seen = OwnSeen()
        let support = support!, profile = profile
        let deps = try deps(hold: hold, renewal: 0) { name in
            seen.add(ReportEngine.ownAccountNameRecord(workspace: profile, appSupport: support))
            return SharedWorkspace.acquire(
                profile: name, operation: ReportEngine.reduceClaimOperation, ttl: 3600)
        }
        let outcome = try await run(deps)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        let during = seen.all.dropFirst()
        XCTAssertFalse(during.isEmpty)
        for own in during {
            XCTAssertEqual(own?.complete, false, "started, not complete")
            XCTAssertEqual(own.map { Int($0.startedAt.timeIntervalSince1970) },
                           Int(record.startedAt.timeIntervalSince1970), "the same run")
        }
        XCTAssertEqual(
            ReportEngine.ownAccountNameRecord(workspace: profile, appSupport: support)?.complete,
            true, "updated when the run ends")
    }

    private final class OwnSeen: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [ReportEngine.AccountNameReduceRecord?] = []
        func add(_ value: ReportEngine.AccountNameReduceRecord?) {
            lock.lock(); stored.append(value); lock.unlock()
        }
        var all: [ReportEngine.AccountNameReduceRecord?] {
            lock.lock(); defer { lock.unlock() }; return stored
        }
    }

    /// Once the hold gives the lock up, the pass writes nothing more: no checked list and no
    /// final record (the started one stays).
    func testAPassThatLosesTheHoldWritesNoStateAfterwards() throws {
        for stamp in ["2026-01-01T000000", "2026-01-02T000000"] { try snapshot(stamp) }
        let asked = Calls()
        // The start check, the first file's loop check and its write; then the lock is gone.
        let record = ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .operator,
            shouldStop: { false },
            stillHolds: { asked.add("x"); return asked.all.count <= 3 }, onLine: { _ in })
        XCTAssertEqual(record?.complete, false)
        XCTAssertFalse(stateFiles.contains(ReportEngine.accountNamesCheckedFile), "\(stateFiles)")
        XCTAssertNil(ReportEngine.accountNameReduceRecord(dataDir: dataDir)?.completedAt,
                     "the record the pass started with is left as it was")
    }

    /// The operator run's log line points to Config Doctor, not to the next collect.
    func testTheOperatorLineIsWordedForTheOperator() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        for stamp in ["2026-01-01T000000", "2026-01-02T000000"] { try snapshot(stamp) }
        let tracker = ReportEngine.AccountNameReduceRun(profile: profile)
        tracker.requestStop()
        let lines = Calls()
        _ = try await ReportEngine.reduceAccountNamesForOperator(
            workspace: try WorkspaceID(validating: profile), run: tracker,
            deps: try deps(hold: hold), onLine: { lines.add($0.text) })
        XCTAssertTrue(lines.all.contains { $0.contains("Remove account names") }, "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.contains("next collect") }, "\(lines.all)")
    }

    // MARK: - Lock refusals

    func testRefusedWhileACollectOrAReportHoldsTheLock() async throws {
        _ = useTemporaryTickLock()
        let file = try snapshot("2026-01-01T000000")
        let deps = try deps()
        let profile = profile
        let collect: CLIBridgeError? = try await CLIBridge.holdingTickLock {
            do {
                _ = try await ReportEngine.reduceAccountNamesForOperator(
                    workspace: try WorkspaceID(validating: profile), run: .init(profile: profile),
                    deps: deps, onLine: { _ in })
                return nil
            } catch let error as CLIBridgeError { return error }
        }
        XCTAssertEqual(collect, .collectInProgress)
        do {
            try await CLIBridge.holdingGenerate {
                _ = try await Self.run(profile, deps, .init(profile: profile))
            }
            XCTFail("ran inside a report's hold")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .generateInProgress)
        }
        XCTAssertEqual(try text(file), Self.names)
    }

    func testRefusedWhileATickHoldsTheLock() async throws {
        let lock = useTemporaryTickLock()
        let file = try snapshot("2026-01-01T000000")
        let deps = try deps()
        let profile = profile
        try await whileAnotherProcessHolds(lock) {
            do {
                _ = try await Self.run(profile, deps, .init(profile: profile))
                XCTFail("ran while a tick held the lock")
            } catch let error as CLIBridgeError {
                XCTAssertEqual(error, .tickLockHeld)
            }
        }
        XCTAssertEqual(try text(file), Self.names)
    }

    /// While the reduce runs (held in its claim step), a collect is refused with
    /// `reduceInProgress`, which reads as a refusal.
    func testACollectIsRefusedWhileTheReduceRuns() async throws {
        _ = useTemporaryTickLock()
        try snapshot("2026-01-01T000000")
        let entered = Calls()
        let proceed = DispatchSemaphore(value: 0)
        var deps = try deps()
        deps.acquireClaim = { _ in
            entered.add("in")
            proceed.wait()
            return .acquire
        }
        let profile = profile
        let pass = Task.detached { try await Self.run(profile, deps, .init(profile: profile)) }
        for _ in 0..<1000 where entered.all.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard !entered.all.isEmpty else {
            proceed.signal()
            return XCTFail("the reduce never reached its claim step")
        }
        XCTAssertEqual(CLIBridge.collectRefusal(), .reduceInProgress)
        do {
            try await CLIBridge.holdingTickLock { }
            XCTFail("a collect ran beside the reduce")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .reduceInProgress)
        }
        proceed.signal()
        _ = try await pass.value
        XCTAssertTrue(CLIBridgeError.reduceInProgress.isCollectRefusal)
        XCTAssertTrue(CLIBridgeError.isCollectRefusal(CLIBridgeError.reduceInProgress))
    }

    // MARK: - This Mac's own record

    /// A shared record is trusted as complete only beside this Mac's own record of the pass.
    func testOnlyThisMacsOwnRecordMakesASharedPassComplete() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        try snapshot("2026-01-01T000000")
        let outcome = try await run(try deps(hold: hold))
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        let own = ReportEngine.ownAccountNameRecord(workspace: profile, appSupport: support)
        XCTAssertEqual(own?.complete, true)
        let shared = ReportEngine.accountNameReduceRecord(dataDir: dataDir)
        XCTAssertEqual(ReportEngine.trustedAccountNameRecord(shared, own: own)?.complete, true)
        // A peer plants a complete record of its own: not trusted.
        var planted = record
        planted.startedAt = record.startedAt.addingTimeInterval(3600)
        XCTAssertEqual(ReportEngine.trustedAccountNameRecord(planted, own: own)?.complete, false)
        XCTAssertEqual(ReportEngine.trustedAccountNameRecord(shared, own: nil)?.complete, false)
        var unfinished = record
        unfinished.complete = false
        XCTAssertEqual(
            ReportEngine.trustedAccountNameRecord(shared, own: unfinished)?.complete, false)
    }
}
