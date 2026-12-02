import Foundation
import os
import XCTest
@testable import JamfReports

/// The Config Doctor action's two steps in `WorkspaceStore`: a request that only asks for the
/// confirmation, and the run the confirmation starts. Neither does anything in demo mode.
@MainActor
final class WorkspaceStoreAccountNameReduceTests: XCTestCase {

    private static let names = #"""
        [{"id":"1","general":{"name":"Mac-A"},
          "userAndLocation":{"username":"placeholder-user","realname":"Placeholder Name"}}]
        """#

    /// A shared workspace with one snapshot holding a name; removed at teardown.
    private func workspace(_ profile: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-reduce-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let folder = workspaces.appendingPathComponent("\(profile)/jamf-cli-data/computers",
                                                       isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "jamf_cli:\n  profile: \"\(profile)\"\nshared_workspace:\n  enabled: true\n".write(
            to: workspaces.appendingPathComponent("\(profile)/config.yaml"),
            atomically: true, encoding: .utf8)
        let file = folder.appendingPathComponent("computers_2026-01-01T000000.json")
        try Data(Self.names.utf8).write(to: file)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        return file
    }

    private func deps(hold: TickLockHold) -> ReportEngine.OperatorReduceDependencies {
        var deps = ReportEngine.OperatorReduceDependencies.live
        deps.hold = { body in try await TickLock.$bodyHold.withValue(hold) { try await body() } }
        deps.appSupport = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-reduce-support-\(UUID().uuidString)")
        return deps
    }

    private func text(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    func testARequestOnlyAsksForTheConfirmation() throws {
        let file = try workspace("storereduce")
        let store = WorkspaceStore(demoMode: false)
        store.requestAccountNameReduce(profile: "storereduce")
        XCTAssertEqual(store.pendingAccountNameReduce, "storereduce")
        XCTAssertNil(store.accountNameReduce, "nothing runs before the confirmation")
        XCTAssertEqual(try text(file), Self.names)
    }

    func testTheConfirmedRunRemovesTheNamesAndEnds() async throws {
        let file = try workspace("storereduce")
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let store = WorkspaceStore(demoMode: false)
        store.requestAccountNameReduce(profile: "storereduce")
        var deps = deps(hold: hold)
        let onMain = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        deps.acquireClaim = { profile in
            onMain.withLock { $0.append(Thread.isMainThread) }
            return SharedWorkspace.acquire(
                profile: profile, operation: ReportEngine.reduceClaimOperation, ttl: 3600)
        }
        let toast = await store.runConfirmedAccountNameReduce(profile: "storereduce", deps: deps)
        XCTAssertEqual(onMain.withLock { $0 }, [false], "the pass runs off the main actor")
        XCTAssertEqual(toast?.style, .success)
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
        XCTAssertNil(store.pendingAccountNameReduce)
        XCTAssertNil(store.accountNameReduce, "the run ends")
    }

    func testDemoModeNeitherAsksNorRuns() async throws {
        let file = try workspace("storereduce")
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let store = WorkspaceStore(demoMode: true)
        store.requestAccountNameReduce(profile: "storereduce")
        XCTAssertNil(store.pendingAccountNameReduce)
        let toast = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", deps: deps(hold: hold))
        XCTAssertNil(toast)
        XCTAssertEqual(try text(file), Self.names)
    }

    func testEachOutcomeHasItsOwnToast() {
        var record = ReportEngine.AccountNameReduceRecord(startedAt: Date())
        record.complete = true
        record.reduced = 1
        XCTAssertEqual(WorkspaceStore.accountNameReduceToast(.ran(record)).style, .success)
        record.complete = false
        record.left = 3
        let partial = WorkspaceStore.accountNameReduceToast(.ran(record))
        XCTAssertEqual(partial.style, .warning)
        XCTAssertTrue(partial.message.contains("3 left"))
        XCTAssertEqual(WorkspaceStore.accountNameReduceToast(.notRun).style, .warning)
        let peer = WorkspaceStore.accountNameReduceToast(.peerClaim(host: "Peer Mac"))
        XCTAssertEqual(peer.style, .info)
        XCTAssertTrue(peer.message.contains("Peer Mac"))
    }
}
