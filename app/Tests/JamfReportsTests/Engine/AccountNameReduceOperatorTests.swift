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
        try Self.plantPeerClaim(at: claimURL, expiresIn: seconds)
    }

    nonisolated private static func plantPeerClaim(at claimURL: URL, expiresIn seconds: TimeInterval) throws {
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

    /// Polls `condition` until it holds or `timeout` passes. The renewal runs on the cooperative
    /// pool, which a busy CI runner can starve past any fixed sleep.
    @discardableResult
    nonisolated private static func waitUntil(
        timeout: TimeInterval = 10, _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }

    /// Re-applies `change` to the claim until the renewal reports it lost. A renewal already
    /// past its own check writes this Mac's claim back over a single change, so one is not enough.
    nonisolated private static func untilLost(_ lost: Calls, _ change: () -> Void) {
        waitUntil {
            guard lost.all.isEmpty else { return true }
            change()
            return false
        }
    }

    /// The live claim functions (the claim held through `ClaimHold`, renewed every
    /// `renewEvery`) and a hold on a real temporary lock (`bodyHold` bound). `onRead` runs
    /// before the pass reads its Nth file (1 is the newest).
    private func deps(
        hold: TickLockHold? = nil, calls: Calls = Calls(), renewEvery: TimeInterval = 3600,
        walk: SnapshotRewriteWalk.Dependencies = .live, lost: Calls? = nil,
        onRead: (@Sendable (Int) -> Void)? = nil
    ) throws -> ReportEngine.OperatorReduceDependencies {
        var deps = ReportEngine.OperatorReduceDependencies.live
        if let hold {
            deps.hold = { body in
                try await TickLock.$bodyHold.withValue(hold) { try await body() }
            }
        }
        deps.acquireClaim = { profile in
            calls.add("acquire")
            return SharedWorkspace.acquire(
                profile: profile, operation: ReportEngine.reduceClaimOperation, ttl: 3600)
        }
        let liveHold = deps.holdClaim
        deps.holdClaim = { profile, every, onLost in
            calls.add("hold")
            return liveHold(profile, every) { lost?.add("lost"); onLost() }
        }
        deps.claimRenewal = renewEvery
        var walk = walk
        if let onRead {
            let reads = Calls()
            let read = walk.read
            walk.read = { file, limit, root in
                reads.add("read")
                onRead(reads.all.count)
                return try read(file, limit, root)
            }
        }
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

    nonisolated private static func run(
        _ profile: String, _ deps: ReportEngine.OperatorReduceDependencies,
        _ run: ReportEngine.AccountNameReduceRun
    ) async throws -> ReportEngine.OperatorReduceOutcome {
        try await ReportEngine.reduceAccountNamesForOperator(
            workspace: try WorkspaceID(validating: profile), confirmedMerged: nil, run: run,
            deps: deps,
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
        XCTAssertEqual(calls.all, ["acquire", "hold"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimURL.path), "claim released")
        XCTAssertNil(CLIBridge.collectRefusal(), "hold ended")
    }

    /// The claim is renewed on a timer, also while one slow file is read, and names the
    /// operation.
    func testTheClaimIsRenewedDuringASlowFile() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        try snapshot("2026-01-01T000000")
        let seen = Calls()
        let profile = profile
        let deps = try deps(hold: hold, renewEvery: 0.05) { _ in
            let before = SharedWorkspace.readClaim(profile: profile)
            Self.waitUntil {
                (SharedWorkspace.readClaim(profile: profile)?.startedAt ?? .distantPast)
                    > (before?.startedAt ?? .distantFuture)
            }
            let after = SharedWorkspace.readClaim(profile: profile)
            seen.add(after?.operation ?? "none")
            seen.add((after?.startedAt ?? .distantPast) > (before?.startedAt ?? .distantFuture)
                ? "renewed" : "not renewed")
        }
        _ = try await run(deps)
        XCTAssertEqual(seen.all, [ReportEngine.reduceClaimOperation, "renewed"])
    }

    /// A renewal that finds another Mac's claim (this Mac slept past the TTL) stops the pass,
    /// and nothing more is written under the peer's claim: not the file being read, not the
    /// checked list, not the final record; the peer's claim stays.
    func testARenewalThatFindsAPeerStopsThePassAndWritesNothing() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let files = try ["2026-01-01T000000", "2026-01-02T000000"].map { try snapshot($0) }
        let claimURL = claimURL
        let profile = profile
        let lost = Calls()
        let deps = try deps(hold: hold, renewEvery: 0.02, lost: lost) { index in
            guard index == 1 else { return }
            Self.untilLost(lost) {
                let holder = SharedWorkspace.readClaim(profile: profile)?.host.id
                guard holder != "peer-mac" else { return }
                try? Self.plantPeerClaim(at: claimURL, expiresIn: 600)
            }
        }
        let outcome = try await run(deps)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.reduced, 0)
        for file in files { XCTAssertEqual(try text(file), Self.names) }
        XCTAssertFalse(stateFiles.contains(ReportEngine.accountNamesCheckedFile), "\(stateFiles)")
        XCTAssertNil(ReportEngine.accountNameReduceRecord(dataDir: dataDir)?.completedAt)
        XCTAssertEqual(SharedWorkspace.readClaim(profile: profile)?.host.id, "peer-mac")
    }

    /// A claim a peer removed is not recreated by the renewal: the pass stops.
    func testARemovedClaimIsNotRecreated() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        try snapshot("2026-01-01T000000")
        let claimURL = claimURL
        let lost = Calls()
        let deps = try deps(hold: hold, renewEvery: 0.02, lost: lost) { _ in
            Self.untilLost(lost) {
                guard FileManager.default.fileExists(atPath: claimURL.path) else { return }
                try? FileManager.default.removeItem(at: claimURL)
            }
        }
        let outcome = try await run(deps)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(record.complete)
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimURL.path))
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
        XCTAssertEqual(calls.all, ["acquire"], "a claim not taken is not held or released")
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

    /// The heartbeat gave the lock up: the pass writes nothing more, incomplete.
    func testA12AHoldGivenUpStopsThePass() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        for stamp in ["2026-01-01T000000", "2026-01-02T000000", "2026-01-03T000000"] {
            try snapshot(stamp)
        }
        let deps = try deps(hold: hold) { index in if index == 2 { hold.release() } }
        let outcome = try await run(deps)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.reduced, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimURL.path), "claim released")
    }

    func testA12NoHoldNoClaimNoChange() async throws {
        let file = try snapshot("2026-01-01T000000")
        let calls = Calls()
        var deps = try deps(calls: calls)
        deps.hold = { body in try await body() }
        let outcome = try await run(deps)
        XCTAssertEqual(outcome, .lockNotHeld)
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
        let deps = try deps(hold: hold) { index in if index == 1 { tracker.requestStop() } }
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
        let cases: [(String, ReportEngine.AccountNameReduceRefusal)] = [
            ("  keep_account_names: maybe\n", .notBoolean), ("  keep_account_names: true\n", .kept),
            ("  keep_account_names: yes\n", .notBoolean), ("notes: |\n  text\n", .notBoolean),
            ("  keep_account_names: [\n", .notBoolean),
        ]
        for (extra, refusal) in cases {
            try config(extra)
            let outcome = try await run(try deps(hold: hold))
            XCTAssertEqual(outcome, .refused(refusal), extra)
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
        XCTAssertEqual(outcome, .refused(.kept))
        XCTAssertEqual(calls.all, [], "no claim taken or released")
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimURL.path))
    }

    /// Another workspace whose data folder is this one keeps names: the refusal names it.
    func testAnotherWorkspaceKeepingNamesInThisDataFolderIsNamed() throws {
        try snapshot("2026-01-01T000000")
        let keeper = workspace.deletingLastPathComponent().appendingPathComponent("keeper")
        try FileManager.default.createDirectory(at: keeper, withIntermediateDirectories: true)
        try "jamf_cli:\n  keep_account_names: true\n".write(
            to: keeper.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let shared = dataDir!
        let refusal = ReportEngine.accountNameReduceRefusal(
            workspace: try WorkspaceID(validating: profile), mode: .operator,
            dataDirOfWorkspace: { $0.lastPathComponent == "keeper" ? shared
                : try? WorkspacePaths.dataDir(workspace: $0) })
        XCTAssertEqual(refusal, .sharedFolderKeeps(.init(workspace: "keeper", why: .keeps)))
    }

    func testAConfigThatDoesNotDecodeIsNamed() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        try snapshot("2026-01-01T000000")
        try "jamf_cli: \"not a block\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let outcome = try await run(try deps(hold: hold))
        XCTAssertEqual(outcome, .refused(.configUnreadable))
    }

    /// This Mac's record is written when the pass starts, so a crash mid-pass leaves a started,
    /// incomplete record and the row keeps offering the action.
    func testThisMacsRecordIsStartedBeforeTheFirstFile() async throws {
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        for stamp in ["2026-01-01T000000", "2026-01-02T000000"] { try snapshot(stamp) }
        let seen = OwnSeen()
        let support = support!, profile = profile
        let deps = try deps(hold: hold) { _ in
            seen.add(ReportEngine.ownAccountNameRecord(workspace: profile, appSupport: support))
        }
        let outcome = try await run(deps)
        guard case .ran(let record) = outcome else { return XCTFail("\(outcome)") }
        let during = seen.all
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
        // The start, the early record, the first file's loop check and its two write checks;
        // then the lock is gone.
        let record = ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .operator,
            shouldStop: { false },
            stillHolds: { asked.add("x"); return asked.all.count <= 5 }, onLine: { _ in })
        XCTAssertEqual(record?.reduced, 1, "the first file is written")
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
            workspace: try WorkspaceID(validating: profile), confirmedMerged: nil, run: tracker,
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
                    workspace: try WorkspaceID(validating: profile), confirmedMerged: nil,
                    run: .init(profile: profile),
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
            _ = proceed.wait(timeout: .now() + 30)  // bounded: a failed test must not hang here
            return .acquire
        }
        let profile = profile
        let held = deps
        // Explicitly @Sendable and nonisolated: Swift 6.1 infers this closure main-actor isolated.
        let pass = Task.detached { @Sendable in
            try await Self.run(profile, held, .init(profile: profile))
        }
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
        // This Mac's pass ran before a removal table changed.
        var earlier = record
        earlier.version = ReportEngine.accountNameReducerVersion - 1
        XCTAssertEqual(
            ReportEngine.trustedAccountNameRecord(shared, own: earlier)?.complete, false)
    }
}
