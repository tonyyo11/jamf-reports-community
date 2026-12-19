import XCTest
@testable import JamfReports

/// `school groups list` is a jamf-cli 1.38.0 source collected like the other School lists. Stubs:
/// a jamf-cli not named `jamf-cli` (codesign gate) that answers `--version` and each School
/// list, and an injected SOFA fetch, so nothing reaches the network or a real tenant.
final class SchoolUserGroupsCollectTests: XCTestCase {
    private var root: URL!
    private let profile = "school-user-groups"
    private let kind = SchoolFleetService.userGroupsKind

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-SchoolUserGroups-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("bin", isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private static let landed = #"""
        printf '%s' '[{"id":7,"name":"Year 7","description":"typed by an admin","locationId":3,"modified":"2026-12-01 10:00:00","userCount":0}]' ;;
        """#
    /// jamf-cli maps a School 401 and 403 to one authentication error: exit 1, the envelope on
    /// stdout, nothing that tells a refused method from a bad credential.
    private static let refused = #"""
        echo '{"error":"authentication failed","exitCode":1,"exitCodeName":"auth","message":"x"}'
        exit 1 ;;
        """#

    private func makeStub(
        version: String, groups: String, overview: String = "printf '[]' ;;"
    ) throws -> URL {
        let stub = root.appendingPathComponent("bin/stub-cli")
        try """
        #!/bin/sh
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        case "$*" in
          *--version*) echo "jamf-cli version \(version)" ;;
          *"school groups list"*)
            \(groups)
          *"school overview"*)
            \(overview)
          *) printf '[]' ;;
        esac
        exit 0
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return stub
    }

    private func collect(
        _ stub: URL, force: Bool = true, now: Date = .testNoon,
        tiers: Set<CollectionTier> = Set(CollectionTier.allCases)
    ) async throws -> [String] {
        let lines = LineBox()
        try await ReportEngine.schoolCollect(
            workspace: WorkspaceID(validating: profile),
            profile: profile, workspacePaths: WorkspacePaths.self, tiers: tiers, force: force,
            locateJamfCLI: { stub }, refreshSOFA: { _ in (.empty, []) }, now: now,
            onLine: lines.append)
        return lines.texts
    }

    private func store() throws -> StateFileStore {
        StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
    }

    func testUserGroupsAreSavedAsReturnedAndRecordedAsLanded() async throws {
        let lines = try await collect(try makeStub(version: "1.38.0", groups: Self.landed))
        XCTAssertTrue(lines.contains { $0.hasPrefix("[ok] \(kind):") }, "\(lines)")
        XCTAssertNotNil(try store().lastRun(report: kind))
        let file = try XCTUnwrap(FileManager.newestJSONFile(
            in: try WorkspacePaths.dataDir(for: profile).appendingPathComponent(kind)))
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        XCTAssertEqual(rows.first?["userCount"] as? Int, 0)
    }

    func testBelowJamfCLI138MakesNoCallAndSaysWhy() async throws {
        let lines = try await collect(try makeStub(version: "1.37.0", groups: Self.landed))
        XCTAssertTrue(lines.contains(
            "[skip] \(kind): needs jamf-cli 1.38.0 or later (installed: 1.37.0)"), "\(lines)")
        XCTAssertFalse(lines.contains("[info] collecting \(kind) for \(profile)"), "\(lines)")
        XCTAssertNil(try store().lastRun(report: kind))
        XCTAssertNil(try store().lastFailureExitCode(for: kind), "a skip is not a failure")
    }

    /// A key that does not allow the method is an ordinary failure of that one source (D10):
    /// a warning, a `[partial]` line naming it, a failed record, and the other sources land.
    func testARefusedCallIsAnOrdinaryFailureOfThatOneSource() async throws {
        let lines = try await collect(try makeStub(version: "1.38.0", groups: Self.refused))
        XCTAssertTrue(lines.contains { $0.hasPrefix("[warn] \(kind): exit 1 — skipped") },
                      "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("[partial]") && $0.contains(kind) },
                      "\(lines)")
        let state = try store()
        XCTAssertEqual(state.lastFailureExitCode(for: kind), 1)
        XCTAssertNil(state.lastRun(report: kind))
        XCTAssertNotNil(state.lastRun(report: "school-devices"), "the other sources landed")
        let watcher = CollectHonestyWatcher()
        lines.forEach(watcher.observe)
        XCTAssertEqual(watcher.outcome(exitCode: 0, skipped: false), .partial)
    }

    /// A kind that never landed is always due, so on the next run it can be the only source
    /// attempted while the rest are not due. Failing alone it is no outage: the not-due kinds
    /// are recent proof the server and the key work, as in the Jamf Pro collect.
    func testARefusedKindAttemptedAloneIsNotADeadCollect() async throws {
        let stub = try makeStub(version: "1.38.0", groups: Self.refused)
        // The state store stamps a landed kind with the wall clock, so the planner's `now` is
        // the real time too, not the fixed test noon.
        let start = Date()
        _ = try await collect(stub, force: true, now: start)
        // The refresh tier alone: a fresh workspace's device scan is due, and the scan would
        // attempt the devices list (which lands) beside the refused kind.
        let lines = try await collect(
            stub, force: false, now: start.addingTimeInterval(60), tiers: [.refresh])
        XCTAssertTrue(lines.contains("[info] collecting \(kind) for \(profile)"), "\(lines)")
        XCTAssertFalse(lines.contains("[info] collecting school-devices for \(profile)"),
                       "the other sources are not due")
        XCTAssertTrue(lines.contains { $0.hasPrefix("[skip] school-devices: not due (last:") },
                      "\(lines)")
        XCTAssertFalse(lines.contains { $0.hasPrefix("[error]") }, "\(lines)")
        let watcher = CollectHonestyWatcher()
        lines.forEach(watcher.observe)
        XCTAssertEqual(watcher.outcome(exitCode: 0, skipped: false), .partial)
    }

    /// School has no 401 probe, so only a kind that never landed gets the not-due exception: a
    /// kind that landed before and now fails beside it is what a revoked key looks like.
    func testAKindThatLandedBeforeAndFailsNowIsStillADeadCollect() async throws {
        let stub = try makeStub(
            version: "1.38.0", groups: Self.refused, overview: Self.refused)
        let start = Date()
        let state = try store()
        for (_, other) in ReportEngine.schoolCommandMatrix(profile: profile)
        where other != kind && other != "school-overview" {
            try state.recordRun(report: other, at: start)
        }
        try state.recordRun(report: "school-overview", at: start.addingTimeInterval(-13 * 3_600))
        do {
            _ = try await collect(
                stub, force: false, now: start.addingTimeInterval(60), tiers: [.refresh])
            XCTFail("a landed kind failing with a never-landed one is a dead collect")
        } catch ReportEngineError.collectDead {
        }
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var texts: [String] { lock.withLock { storage } }
    func append(_ line: CLIBridge.LogLine) { lock.withLock { storage.append(line.text) } }
}
