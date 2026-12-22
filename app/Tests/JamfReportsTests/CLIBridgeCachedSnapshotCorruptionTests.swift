import Foundation
import XCTest
@testable import JamfReports

// Tests for the S-01 production-side guard.
//
// silent-failure-hunter (Phase 0 + PR-1 review) surfaced that the old
// cached-fallback helper had zero production callers — the AuditView read
// path runs through `CLIBridge.cachedJSONSnapshots`,
// so a JSON-structural validity probe in that helper protected only test-only
// code (the helper was deleted in 2.7.0). This test exercises the production
// path instead: a corrupted snapshot dropped into
// `<workspace>/jamf-cli-data/<type>/` must be filtered before reaching
// any decoder.
final class CLIBridgeCachedSnapshotCorruptionTests: XCTestCase {

    nonisolated(unsafe) private var testRoot: URL!
    nonisolated(unsafe) private var savedOverride: String?
    private let profile = "snapshot-corruption-test"

    override func setUpWithError() throws {
        try super.setUpWithError()
        testRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("CLIBridgeCachedSnapshotCorruption-\(UUID().uuidString)",
                                    isDirectory: true)
        let workspacesRoot = testRoot.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: workspacesRoot, withIntermediateDirectories: true)

        savedOverride = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
    }

    override func tearDownWithError() throws {
        if let saved = savedOverride {
            setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1)
        } else {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
        }
        if let dir = testRoot {
            try? FileManager.default.removeItem(at: dir)
        }
        testRoot = nil
        try super.tearDownWithError()
    }

    private func snapshotDir(type: String) throws -> URL {
        let dir = testRoot
            .appendingPathComponent("Jamf-Reports", isDirectory: true)
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
            .appendingPathComponent(type, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Valid snapshot returns

    func testValidSnapshotIsReturned() async throws {
        let dir = try snapshotDir(type: "audit")
        let payload = Data(#"[{"section":"summary","data":{"total":42}}]"#.utf8)
        try payload.write(to: dir.appendingPathComponent("audit_20260515T120000.json"))

        let bridge = CLIBridge()
        let snapshots = await bridge.cachedJSONSnapshots(profile: profile, type: "audit", limit: 5)
        XCTAssertEqual(snapshots.count, 1, "A valid JSON snapshot must surface")
        XCTAssertEqual(snapshots.first?.data, payload, "Valid snapshot bytes must round-trip unchanged")
    }

    // MARK: - Truncated snapshot rejected

    func testTruncatedSnapshotIsFilteredOut() async throws {
        let dir = try snapshotDir(type: "audit")
        // Newer truncated file; older valid file.
        let valid = Data(#"[{"section":"summary","data":{"total":1}}]"#.utf8)
        let validURL = dir.appendingPathComponent("audit_20260101T120000.json")
        try valid.write(to: validURL)
        // Backdate the valid file so the corrupted one is "newer" on mtime.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7 * 86400)],
            ofItemAtPath: validURL.path
        )

        let truncated = #"{"summary":{"total":"#  // missing closing braces
        try Data(truncated.utf8)
            .write(to: dir.appendingPathComponent("audit_20260515T120000.json"))

        let bridge = CLIBridge()
        let snapshots = await bridge.cachedJSONSnapshots(profile: profile, type: "audit", limit: 5)
        // Forbidden outcome: truncated bytes returned to caller.
        // Acceptable outcome: corrupted file silently skipped, valid
        // older file returned.
        for snap in snapshots {
            XCTAssertNotEqual(snap.data, Data(truncated.utf8),
                              "Corrupted JSON must never reach the decoder")
        }
        XCTAssertTrue(snapshots.contains(where: { $0.data == valid }),
                      "Valid older snapshot must still be returned even when a newer one is corrupted")
    }

    /// A corrupted newest file gives its place to the next readable one, so asking for one
    /// snapshot still finds the valid older audit.
    func testACorruptedNewestDoesNotUseUpTheLimit() async throws {
        let dir = try snapshotDir(type: "audit")
        let valid = Data("[0]".utf8)
        try valid.write(to: dir.appendingPathComponent("audit_20260101T120000.json"))
        try Data("{".utf8).write(to: dir.appendingPathComponent("audit_20260515T120000.json"))
        let snapshots = await CLIBridge().cachedJSONSnapshots(profile: profile, type: "audit", limit: 1)
        XCTAssertEqual(snapshots.map(\.data), [valid])
    }

    // MARK: - A saved null list

    /// A newest `null` audit is the newest snapshot and it is not read: it comes back as its own
    /// bytes, which no findings decode accepts. Skipping it as corrupt would show the older
    /// audit's findings, with the older date, as the current state, and reading it as `[]` would
    /// show checks that completed with no findings.
    func testANullNewestAuditIsTheNewestAndIsNotRead() async throws {
        let dir = try snapshotDir(type: "audit")
        let older = Data(#"[{"section":"summary","data":{"total":3}}]"#.utf8)
        try older.write(to: dir.appendingPathComponent("audit_20260101T120000.json"))
        let newer = dir.appendingPathComponent("audit_20260515T120000.json")
        let null = Data("null\n".utf8)
        try null.write(to: newer)
        let snapshots = await CLIBridge().cachedJSONSnapshots(
            profile: profile, type: "audit", limit: 2)
        XCTAssertEqual(snapshots.map(\.data), [null, older])
        XCTAssertEqual(snapshots.first?.modified, CloudStorage.snapshotTimestamp(of: newer))
        XCTAssertThrowsError(try JSONDecoder().decode(
            [AuditFinding].self, from: try XCTUnwrap(snapshots.first).data))
    }

    /// With one snapshot asked for and the only file `null`, the list is not empty: there is a
    /// snapshot, and it is not read (an empty list would read as "no audit has run").
    func testAloneANullSnapshotIsStillASnapshot() async throws {
        let dir = try snapshotDir(type: "group-tools-analyze")
        let file = dir.appendingPathComponent("group-tools-analyze_20260515T120000.json")
        try Data("null".utf8).write(to: file)
        let snapshots = await CLIBridge().cachedJSONSnapshots(
            profile: profile, type: "group-tools-analyze", limit: 1)
        XCTAssertEqual(snapshots.map(\.data), [Data("null".utf8)])
    }

    /// The loader and the screen's read, end to end for the two newest-file cases: a `null` newest
    /// is not read (and so are the group analysis's), while a truncated newest gives way to the
    /// older audit, which is read under its own date.
    func testTheScreenReadOfTheNewestFileFollowsTheLoader() async throws {
        let audit = try snapshotDir(type: "audit")
        let older = Data(#"""
        [{"name": "No FileVault", "affected": 3, "category": "security",
          "recommendation": "Enable it", "severity": "WARNING"}]
        """#.utf8)
        let olderURL = audit.appendingPathComponent("audit_20260101T120000.json")
        try older.write(to: olderURL)
        let newer = audit.appendingPathComponent("audit_20260515T120000.json")
        try Data("null".utf8).write(to: newer)
        var snapshots = await CLIBridge().cachedJSONSnapshots(
            profile: profile, type: "audit", limit: 2)
        guard case .notRead = AuditRows.newest(snapshots.first?.data, of: AuditFinding.self) else {
            return XCTFail("a null newest audit is not read")
        }
        try Data(#"[{"name": "No Fi"#.utf8).write(to: newer)
        snapshots = await CLIBridge().cachedJSONSnapshots(profile: profile, type: "audit", limit: 2)
        guard case .rows(let rows) = AuditRows.newest(snapshots.first?.data, of: AuditFinding.self)
        else { return XCTFail("a truncated newest audit gives way to the older one") }
        XCTAssertEqual(rows.map(\.name), ["No FileVault"])
        XCTAssertEqual(snapshots.first?.modified, CloudStorage.snapshotTimestamp(of: olderURL),
                       "the older audit is shown under its own date")

        let groups = try snapshotDir(type: "group-tools-analyze")
        try Data("null".utf8).write(
            to: groups.appendingPathComponent("group-tools-analyze_20260515T120000.json"))
        let analysis = await CLIBridge().cachedJSONSnapshots(
            profile: profile, type: "group-tools-analyze", limit: 1)
        guard case .notRead = AuditRows.newest(analysis.first?.data, of: UnusedGroup.self) else {
            return XCTFail("a null group analysis is not read")
        }
    }

    /// Only `null` is a list with no rows; a bare string, number or boolean is still a truncated or
    /// foreign file and gives its place to the next one.
    func testOtherTopLevelFragmentsAreStillRejected() async throws {
        let dir = try snapshotDir(type: "audit")
        let valid = Data("[0]".utf8)
        try valid.write(to: dir.appendingPathComponent("audit_20260101T120000.json"))
        let fragments = [("20260512", "\"audit\""), ("20260513", "42"), ("20260514", "true")]
        for (stamp, fragment) in fragments {
            let file = dir.appendingPathComponent("audit_\(stamp)T120000.json")
            try Data(fragment.utf8).write(to: file)
        }
        let snapshots = await CLIBridge().cachedJSONSnapshots(
            profile: profile, type: "audit", limit: 5)
        XCTAssertEqual(snapshots.map(\.data), [valid])
    }

    // MARK: - All-corrupted → empty (does not crash)

    func testAllCorruptedReturnsEmptyWithoutCrash() async throws {
        let dir = try snapshotDir(type: "audit")
        try Data("garbage".utf8)
            .write(to: dir.appendingPathComponent("audit_20260515T120000.json"))
        try Data("{".utf8)
            .write(to: dir.appendingPathComponent("audit_20260514T120000.json"))

        let bridge = CLIBridge()
        let snapshots = await bridge.cachedJSONSnapshots(profile: profile, type: "audit", limit: 5)
        XCTAssertTrue(snapshots.isEmpty,
                      "When every candidate is corrupted, return an empty list — do not surface corrupted bytes")
    }

    // MARK: - The pickers' rules

    /// `manifest.json` is written after the snapshot, so it is the newest file by mtime; a
    /// sync-conflict copy carries a fresh mtime too. Neither is a snapshot.
    func testManifestAndConflictCopiesAreNotSnapshots() async throws {
        let dir = try snapshotDir(type: "audit")
        let audit = Data(#"[{"name":"No FileVault"}]"#.utf8)
        try audit.write(to: dir.appendingPathComponent("audit_20260515T120000.json"))
        try Data(#"{"version":2,"files":{}}"#.utf8)
            .write(to: dir.appendingPathComponent("manifest.json"))
        try Data(#"[{"name":"conflict"}]"#.utf8)
            .write(to: dir.appendingPathComponent("audit_20260515T120000 2.json"))
        let snapshots = await CLIBridge().cachedJSONSnapshots(profile: profile, type: "audit", limit: 5)
        XCTAssertEqual(snapshots.map(\.data), [audit])
    }

    /// A sync provider restamps the mtime of a file it downloads; the filename stamp is when the
    /// snapshot was collected, so it orders and dates them.
    func testTheFilenameStampOrdersAndDatesSnapshots() async throws {
        let dir = try snapshotDir(type: "audit")
        let older = dir.appendingPathComponent("audit_20260101T120000.json")
        let newer = dir.appendingPathComponent("audit_20260515T120000.json")
        try Data("[1]".utf8).write(to: newer)
        try Data("[0]".utf8).write(to: older)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: newer.path)
        let snapshots = await CLIBridge().cachedJSONSnapshots(profile: profile, type: "audit", limit: 5)
        XCTAssertEqual(snapshots.map(\.data), [Data("[1]".utf8), Data("[0]".utf8)])
        XCTAssertEqual(snapshots.first?.modified, CloudStorage.snapshotTimestamp(of: newer))
    }

    // MARK: - Empty list when no snapshots present

    func testNoSnapshotsReturnsEmptyList() async throws {
        let bridge = CLIBridge()
        let snapshots = await bridge.cachedJSONSnapshots(profile: profile, type: "audit", limit: 5)
        XCTAssertTrue(snapshots.isEmpty,
                      "Before any snapshot is written, cachedJSONSnapshots must return an empty list")
    }
}
