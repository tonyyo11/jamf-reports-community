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

    func testARequestOnlyAsksForTheConfirmation() async throws {
        let file = try workspace("storereduce")
        let store = WorkspaceStore(demoMode: false)
        await store.requestAccountNameReduce(profile: "storereduce")
        XCTAssertEqual(store.pendingAccountNameReduce?.profile, "storereduce")
        XCTAssertEqual(store.pendingAccountNameReduce?.dataFolder,
                       file.deletingLastPathComponent().deletingLastPathComponent().path,
                       "the dialog names the data folder")
        XCTAssertNil(store.accountNameReduce, "nothing runs before the confirmation")
        XCTAssertEqual(try text(file), Self.names)
    }

    func testTheConfirmedRunRemovesTheNamesAndEnds() async throws {
        let file = try workspace("storereduce")
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let store = WorkspaceStore(demoMode: false)
        await store.requestAccountNameReduce(profile: "storereduce")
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

    func testTheRowAndToastNameTheMergeToFinish() async throws {
        let file = try workspace("storereduce")
        let workspaces = (0..<4).reduce(file) { url, _ in url.deletingLastPathComponent() }
        let merged = workspaces.appendingPathComponent("_merged/old-20260101-120000")
        for (path, text) in [("workspace/config.yaml", "jamf_cli:\n  profile: \"old\"\n"),
                             ("archive/snapshots/computers/c_2025-01-01T000000.json", "[]")] {
            let url = merged.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let automation = workspaces.appendingPathComponent("storereduce/automation")
        try FileManager.default.createDirectory(at: automation, withIntermediateDirectories: true)
        try Data("plan".utf8).write(to: automation.appendingPathComponent(".merge-plan.json"))
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let store = WorkspaceStore(demoMode: false)
        let toast = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", deps: deps(hold: hold))
        XCTAssertEqual(toast?.style, .warning)
        XCTAssertEqual(
            toast?.message,
            "Account names were removed from 1 saved snapshot. Merged workspace folders wait: "
                + "the record of a merge into 'storereduce' can't be used. Choose Start over "
                + "on its Environment card.")
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
    }

    func testDemoModeNeitherAsksNorRuns() async throws {
        let file = try workspace("storereduce")
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let store = WorkspaceStore(demoMode: true)
        await store.requestAccountNameReduce(profile: "storereduce")
        XCTAssertNil(store.pendingAccountNameReduce)
        let toast = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", deps: deps(hold: hold))
        XCTAssertNil(toast)
        XCTAssertEqual(try text(file), Self.names)
    }

    /// A workspace switch or a demo-mode change drops a request waiting for its confirmation.
    func testAWorkspaceSwitchOrDemoChangeClearsThePendingRequest() async throws {
        _ = try workspace("storereduce")
        let store = WorkspaceStore(demoMode: false)
        await store.requestAccountNameReduce(profile: "storereduce")
        store.setProfile("another-workspace")
        XCTAssertNil(store.pendingAccountNameReduce, "switch")

        let key = WorkspaceStore.forceDemoModeKey
        let previous = AppSupport.defaults.object(forKey: key) as? Bool
        defer {
            if let previous { AppSupport.defaults.set(previous, forKey: key) }
            else { AppSupport.defaults.removeObject(forKey: key) }
        }
        await store.requestAccountNameReduce(profile: "storereduce")
        XCTAssertNotNil(store.pendingAccountNameReduce)
        store.setDemoMode(true)
        XCTAssertNil(store.pendingAccountNameReduce, "demo mode")
    }

    /// While one run goes, a second request or run does nothing.
    func testASecondRequestOrRunWhileOneRunsDoesNothing() async throws {
        _ = try workspace("storereduce")
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let entered = OSAllocatedUnfairLock(initialState: false)
        let proceed = DispatchSemaphore(value: 0)
        var deps = deps(hold: hold)
        deps.acquireClaim = { _ in
            entered.withLock { $0 = true }
            _ = proceed.wait(timeout: .now() + 5)
            return .acquire
        }
        let store = WorkspaceStore(demoMode: false)
        let first = Task { await store.runConfirmedAccountNameReduce(
            profile: "storereduce", deps: deps) }
        for _ in 0..<1000 where !entered.withLock({ $0 }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNotNil(store.accountNameReduce, "the first run is going")
        await store.requestAccountNameReduce(profile: "storereduce")
        XCTAssertNil(store.pendingAccountNameReduce, "no second request")
        let second = await store.runConfirmedAccountNameReduce(profile: "storereduce", deps: deps)
        XCTAssertNil(second, "no second run")
        proceed.signal()
        let firstToast = await first.value
        XCTAssertNotNil(firstToast)
    }

    /// The dialog names the workspace and the data folder, says what goes and what stays.
    func testTheDialogNamesTheWorkspaceFolderAndWhatStays() {
        let pending = PendingAccountNameReduce(
            profile: "Example-Pro", dataFolder: "/Volumes/Team/Example/jamf-cli-data")
        XCTAssertTrue(AuditView.accountNameReduceTitle(pending).contains("Example-Pro"))
        let message = AuditView.accountNameReduceMessage(pending)
        for words in ["cannot be undone", "account names and purchasing details",
                      "/Volumes/Team/Example/jamf-cli-data", "other Macs read",
                      "username and email stay", "all but the PO date"] {
            XCTAssertTrue(message.contains(words), words)
        }
        XCTAssertFalse(message.contains("this workspace's folder"))
        let unresolved = AuditView.accountNameReduceMessage(
            PendingAccountNameReduce(profile: "Example-Pro", dataFolder: ""))
        XCTAssertTrue(unresolved.contains("this workspace's data folder"))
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
        // A pass that reached its end is incomplete too when a file could not be checked.
        XCTAssertFalse(partial.message.contains("stopped"), partial.message)
        let reasons: [(ReportEngine.OperatorReduceOutcome, String)] = [
            (.refused(.kept), "is true"),
            (.refused(.notBoolean), "other than true or false"),
            (.refused(.sharedFolderKeeps), "another workspace"),
            (.refused(.sharedFolderKeeps), "could not check whether it does"),
            (.refused(.configUnreadable), "config.yaml cannot be read"),
            (.refused(.noDataFolder), "no data folder"),
            (.refused(.storageShared), "other Macs"),
            (.lockNotHeld, "lock"),
        ]
        for (outcome, words) in reasons {
            let toast = WorkspaceStore.accountNameReduceToast(outcome)
            XCTAssertEqual(toast.style, .warning, "\(outcome)")
            XCTAssertTrue(toast.message.contains(words), "\(outcome): \(toast.message)")
        }
        let peer = WorkspaceStore.accountNameReduceToast(.peerClaim(host: "Peer Mac"))
        XCTAssertEqual(peer.style, .info)
        XCTAssertTrue(peer.message.contains("Peer Mac"))
    }
}
