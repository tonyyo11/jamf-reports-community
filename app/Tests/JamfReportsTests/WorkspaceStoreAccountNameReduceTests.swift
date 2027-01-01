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
        let toast = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", confirmedMerged: [], deps: deps)
        XCTAssertEqual(onMain.withLock { $0 }, [false], "the pass runs off the main actor")
        XCTAssertEqual(toast?.style, .success)
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
        XCTAssertNil(store.pendingAccountNameReduce)
        XCTAssertNil(store.accountNameReduce, "the run ends")
    }

    /// A merged folder `_merged/<name>` with one snapshot holding a name, beside the workspaces
    /// of `file` (`workspace(_:)`).
    private func merged(_ name: String, beside file: URL) throws -> URL {
        let workspaces = (0..<4).reduce(file) { url, _ in url.deletingLastPathComponent() }
        let folder = workspaces.appendingPathComponent("_merged/\(name)")
        let snapshot = folder.appendingPathComponent(
            "archive/snapshots/computers/computers_2025-01-01T000000.json")
        for (url, text) in [(folder.appendingPathComponent("workspace/config.yaml"),
                             "jamf_cli:\n  profile: \"old\"\n"),
                            (snapshot, Self.names)] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return snapshot
    }

    /// Another Mac's claim on a workspace beside `file`'s: merged folders wait while it is there.
    private func peerClaim(beside file: URL) throws -> URL {
        let workspaces = (0..<4).reduce(file) { url, _ in url.deletingLastPathComponent() }
        let url = workspaces.appendingPathComponent("peer/automation/.workspace-claim.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter()
        try Data((#"{"host":{"id":"other-mac","name":"Other"},"operation":"collect","#
            + #""startedAt":"\#(stamp.string(from: Date()))","#
            + #""expiresAt":"\#(stamp.string(from: Date().addingTimeInterval(3600)))","#
            + #""pid":1,"appVersion":"3.0"}"#).utf8).write(to: url)
        return url
    }

    /// The confirmation was opened while a merged folder waited, so it lists none; the wait ends
    /// before the button is chosen.
    func testTheConfirmedRunChangesOnlyTheMergedFoldersTheDialogListed() async throws {
        let file = try workspace("storereduce")
        let waited = try merged("old-20260101-120000", beside: file)
        let claim = try peerClaim(beside: file)
        let store = WorkspaceStore(demoMode: false)
        await store.requestAccountNameReduce(profile: "storereduce")
        let pending = try XCTUnwrap(store.pendingAccountNameReduce)
        XCTAssertFalse(pending.changesMerged, "the merged folder waits, so the dialog omits it")
        try FileManager.default.removeItem(at: claim)

        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let toast = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", confirmedMerged: pending.merged, deps: deps(hold: hold))
        XCTAssertEqual(try text(waited), Self.names, "a folder the dialog did not list stays")
        XCTAssertFalse(try text(file).contains("Placeholder Name"), "the workspace's own file")
        XCTAssertEqual(toast?.style, .warning)
        XCTAssertEqual(
            toast?.message,
            "Removing account names did not finish (1 reduced, 0 left, 0 not checked). Choose "
                + "Remove account names again to continue.")

        await store.requestAccountNameReduce(profile: "storereduce")
        let second = try XCTUnwrap(store.pendingAccountNameReduce)
        XCTAssertTrue(second.changesMerged, "the next dialog offers it")
        _ = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", confirmedMerged: second.merged, deps: deps(hold: hold))
        XCTAssertFalse(try text(waited).contains("Placeholder Name"), "changed once listed")
    }

    func testAMergedFolderMadeWhileTheConfirmationIsOpenIsUnchanged() async throws {
        let file = try workspace("storereduce")
        let listed = try merged("old-20260101-120000", beside: file)
        let store = WorkspaceStore(demoMode: false)
        await store.requestAccountNameReduce(profile: "storereduce")
        let pending = try XCTUnwrap(store.pendingAccountNameReduce)
        XCTAssertEqual(pending.merged, ["old-20260101-120000"])
        let later = try merged("new-20260102-120000", beside: file)

        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        _ = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", confirmedMerged: pending.merged, deps: deps(hold: hold))
        XCTAssertFalse(try text(listed).contains("Placeholder Name"), "listed, so changed")
        XCTAssertEqual(try text(later), Self.names)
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
            profile: "storereduce", confirmedMerged: [], deps: deps(hold: hold))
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
            profile: "storereduce", confirmedMerged: [], deps: deps(hold: hold))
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
            profile: "storereduce", confirmedMerged: [], deps: deps) }
        for _ in 0..<1000 where !entered.withLock({ $0 }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNotNil(store.accountNameReduce, "the first run is going")
        await store.requestAccountNameReduce(profile: "storereduce")
        XCTAssertNil(store.pendingAccountNameReduce, "no second request")
        let second = await store.runConfirmedAccountNameReduce(
            profile: "storereduce", confirmedMerged: [], deps: deps)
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
                      pending.dataFolder, "other Macs may read",
                      "username and email stay", "all but the PO date"] {
            XCTAssertTrue(message.contains(words), words)
        }
        XCTAssertFalse(message.contains("this workspace's folder"))
        let unresolved = AuditView.accountNameReduceMessage(
            PendingAccountNameReduce(profile: "Example-Pro", dataFolder: ""))
        XCTAssertTrue(unresolved.contains("this workspace's data folder"))
        var merged = pending
        merged.merged = ["Example-Platform-20260101-120000"]
        XCTAssertEqual(
            AuditView.accountNameReduceMessage(merged),
            message + " It also changes the merged workspace folders that are ready now and do "
                + "not keep account names. They can hold files from another workspace.")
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
        let keeper = ReportEngine.AccountNameReduceVeto(workspace: "keeper", why: .keeps)
        let reasons: [(ReportEngine.OperatorReduceOutcome, String)] = [
            (.refused(.kept), "Nothing was changed: keep_account_names is true in config.yaml."),
            (.refused(.notBoolean),
             "The pass that removes account names from snapshots saved before 2.12 is off while "
             + "the app cannot tell from config.yaml whether jamf_cli.keep_account_names is true "
             + "or false."),
            (.refused(.sharedFolderKeeps(keeper)), ConfigDoctorService.heldBackReason(keeper)),
            (.refused(.configUnreadable),
             "Nothing was changed: the app cannot use config.yaml. Config Doctor says why."),
            (.refused(.noDataFolder),
             "Nothing was changed: this workspace has no data folder the removal can use."),
            (.refused(.storageShared),
             "Nothing was changed: this workspace is on storage other Macs can reach."),
            (.lockNotHeld,
             "Nothing was changed: this Mac could not hold its lock while removing names."),
        ]
        for (outcome, message) in reasons {
            let toast = WorkspaceStore.accountNameReduceToast(outcome)
            XCTAssertEqual(toast.style, .warning, "\(outcome)")
            XCTAssertEqual(toast.message, message, "\(outcome)")
        }
        let peer = WorkspaceStore.accountNameReduceToast(.peerClaim(host: "Peer Mac"))
        XCTAssertEqual(peer.style, .info)
        XCTAssertTrue(peer.message.contains("Peer Mac"))
    }
}
