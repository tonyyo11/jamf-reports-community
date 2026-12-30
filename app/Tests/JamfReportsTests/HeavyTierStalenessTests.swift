import Foundation
import XCTest
@testable import JamfReports

/// #207 G16, #226 5b: the Overview's heavy-tier prompt judged each tier by one probe
/// kind. It now reads every kind of the tier the profile is expected to collect.
final class HeavyTierStalenessTests: XCTestCase {

    private let profile = "acme"
    private let week: TimeInterval = 7 * 86_400
    /// 2027-01-15; the snapshots are named relative to it, never to the clock.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let scanKinds = [
        "patch-device-failures", "update-device-failures", "ddm-device-status",
        "mdm-command-health",
    ]

    /// A workspace under a temporary root; returns its data directory.
    private func makeWorkspace(config: String? = nil) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HeavyTierStaleness-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        if let config {
            try Data(config.utf8).write(to: workspace.appendingPathComponent("config.yaml"))
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        return workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
    }

    /// One snapshot of `kind`, `age` seconds old.
    private func snapshot(
        _ kind: String, in dataDir: URL, age: TimeInterval = 0, ext: String = "json"
    ) throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The age is the stamp in the name, as the pickers date a file; a sync provider can
        // restamp the mtime.
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let stamp = formatter.string(from: now.addingTimeInterval(-age))
        try Data("[]".utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).\(ext)"))
    }

    /// The scan prompt probed update-device-failures, so listing that kind in collect_skip
    /// kept the prompt up for good.
    func testAKindInCollectSkipCannotHoldTheScanPromptUp() throws {
        let dataDir = try makeWorkspace()
        for kind in scanKinds where kind != "update-device-failures" {
            try snapshot(kind, in: dataDir)
        }
        let expected = WorkspaceStore.expectedKinds(
            skipExpensive: false, authMethod: "oauth2", collectSkip: ["update-device-failures"])

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: expected, now: now)

        XCTAssertFalse(stale.contains(.scan))
    }

    /// The prompt cleared while ddm-device-status was old, because only the probe kind landed.
    func testAnyExpectedKindPastTheThresholdMakesItsTierStale() throws {
        let dataDir = try makeWorkspace()
        for kind in scanKinds {
            try snapshot(kind, in: dataDir, age: kind == "ddm-device-status" ? 8 * 86_400 : 0)
        }

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: scanKinds, now: now)

        XCTAssertEqual(stale, [.scan], "inventory expects nothing here, so it is never stale")
    }

    func testATierWithNoExpectedKindsIsNeverStale() throws {
        _ = try makeWorkspace()
        let expected = WorkspaceStore.expectedKinds(skipExpensive: true, authMethod: "oauth2")

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: expected, now: now)

        XCTAssertEqual(stale, [.inventory],
                       "the skip-expensive toggle leaves the scan tier nothing to collect")
    }

    /// jamf-cli's dashboard is the one kind saved as a page, not JSON.
    func testTheDashboardCountsByItsHTMLPage() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        try snapshot("dashboard", in: dataDir, ext: "html")

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: ["computers", "dashboard"], now: now)

        XCTAssertEqual(stale, [])
    }

    /// With no threshold each tier is judged by its own cadence: a weekly scan two days
    /// after it ran is not stale (it was, at the old two-day threshold), nor is inventory
    /// collected three days ago.
    func testEachTierIsJudgedByItsOwnCadence() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir, age: 3 * 86_400)
        for kind in scanKinds { try snapshot(kind, in: dataDir, age: 8 * 86_400) }
        let expected = ["computers"] + scanKinds
        func stale(daysLater: Double) -> [CollectionTier] {
            WorkspaceStore.staleTiers(profile: profile, expectedKinds: expected,
                                      now: now.addingTimeInterval(daysLater * 86_400))
        }

        XCTAssertEqual(stale(daysLater: 0), [])
        XCTAssertEqual(stale(daysLater: 4), [.inventory], "computers is 7 days old, over 6")
        XCTAssertEqual(stale(daysLater: 14), [.inventory, .scan], "the scan is 22 days old")
    }

    /// "Couldn't be collected" is said of a tier only when what makes it stale is kinds
    /// a collect tried and did not land; a kind that merely aged out reads as old data.
    func testNoDataOnlyWhenEveryStaleKindFailedToLand() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        try snapshot("patch-device-failures", in: dataDir, age: 8 * 86_400)
        try recordFailure("update-status", exitCode: 1)
        let expected = [
            "computers", "update-status", "patch-device-failures", "update-device-failures",
        ]

        let noData = WorkspaceStore.tiersWithNoData(
            profile: profile, among: [.inventory, .scan], expectedKinds: expected,
            olderThan: week, now: now)

        XCTAssertEqual(noData, [.inventory])
    }

    /// A source added since the last collect has no snapshot and no record of a try. Beside
    /// sources that did land it says nothing about the tier: the next collect takes it.
    func testASourceNeverTriedBesideCollectedOnesDoesNotRaiseThePrompt() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        let expected = ["computers", "restricted-software"]

        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile, olderThan: week, expectedKinds: expected, now: now),
            [])
        XCTAssertEqual(
            WorkspaceStore.tiersWithNoData(
                profile: profile, among: [.inventory], expectedKinds: expected,
                olderThan: week, now: now),
            [])
    }

    /// A tier no collect has ever taken is still offered (#181), as missing data: nothing
    /// tried it, so nothing "couldn't be collected".
    func testATierNeverCollectedIsStaleButNotSaidToHaveFailed() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        let expected = ["computers"] + scanKinds

        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile, olderThan: week, expectedKinds: expected, now: now),
            [.scan])
        XCTAssertEqual(
            WorkspaceStore.tiersWithNoData(
                profile: profile, among: [.scan], expectedKinds: expected,
                olderThan: week, now: now),
            [])
    }

    /// Seen on a made-up large fleet: summaries and a fresh refresh source, but the inventory
    /// and scan sources neither saved nor recorded. They are missing, not failed.
    func testAWorkspaceWithOnlySummariesDoesNotSayItsSourcesFailed() throws {
        let dataDir = try makeWorkspace()
        pinSkipExpensiveCollectionsOff(self)
        try snapshot("security", in: dataDir)
        let summaries = dataDir.deletingLastPathComponent()
            .appendingPathComponent("snapshots/summaries")
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: summaries.appendingPathComponent("summary_today.json"))
        let expected = WorkspaceStore.expectedKinds(
            profile: profile, jamfCLIVersion: nil,
            auth: .init(authMethod: "oauth2", isTenantLevel: false))

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: expected, now: now)

        XCTAssertEqual(stale, [.inventory, .scan], "the first collect of each is still due")
        XCTAssertEqual(
            WorkspaceStore.tiersWithNoData(
                profile: profile, among: stale, expectedKinds: expected,
                olderThan: week, now: now),
            [])
    }

    /// A source never tried does not hide one that failed beside it.
    func testAFailedSourceBesideAnUntriedOneStillSaysItCouldNotBeCollected() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        try recordFailure("update-status", exitCode: 1)
        let expected = ["computers", "update-status", "restricted-software"]

        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile, olderThan: week, expectedKinds: expected, now: now),
            [.inventory])
        XCTAssertEqual(
            WorkspaceStore.tiersWithNoData(
                profile: profile, among: [.inventory], expectedKinds: expected,
                olderThan: week, now: now),
            [.inventory])
    }

    /// The permanent failure is the health strip's to name, and the untried source waits.
    func testAPermanentFailureBesideAnUntriedSourceRaisesNoPrompt() throws {
        _ = try makeWorkspace()
        try recordFailure("update-status", exitCode: 0, cause: FailureCause(
            kind: .softwareUpdatePlansOff, names: [], hint: nil, exitCode: 0))

        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile, olderThan: week,
                expectedKinds: ["update-status", "restricted-software"], now: now),
            [])
    }

    func testAFailureRecordThatDoesNotParseStillRaisesThePrompt() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        let state = try WorkspacePaths.stateDir(for: profile)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: state.appendingPathComponent("update-status.fail"))

        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile, olderThan: week,
                expectedKinds: ["computers", "update-status"], now: now),
            [.inventory])
    }

    /// Landed once and the snapshot is gone: missing, not "couldn't be collected".
    func testASourceThatLandedButHasNoSnapshotReadsAsMissing() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        let state = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        state.record(.landed, report: "update-status", at: Date())
        state.record(.landed, report: "policy-status", at: Date())
        try recordFailure("policy-status", exitCode: 1)
        let expected = ["computers", "update-status", "policy-status"]

        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile, olderThan: week, expectedKinds: expected, now: now),
            [.inventory])
        XCTAssertEqual(
            WorkspaceStore.tiersWithNoData(
                profile: profile, among: [.inventory], expectedKinds: expected,
                olderThan: week, now: now),
            [])
    }

    /// A request that timed out is a real try, so its source reads as failed even when the
    /// rest of its work waits for a later part. `patch-status` is a refresh-tier source, which
    /// this prompt never judges.
    func testASourceWhoseRequestTimedOutSaysItCouldNotBeCollected() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        let code = CLIBridge.exitCodeTimedOut
        try recordFailure("patch-device-failures", exitCode: code, cause: FailureCause(
            kind: .other, names: [], hint: nil, exitCode: code))
        try recordFailure("patch-status", exitCode: code)

        XCTAssertEqual(
            WorkspaceStore.tiersWithNoData(
                profile: profile, among: [.scan],
                expectedKinds: ["computers", "patch-device-failures", "patch-status"],
                olderThan: week, now: now),
            [.scan])
        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile, olderThan: week, expectedKinds: ["patch-status"], now: now),
            [])
    }

    /// School collects no heavy-tier kind, and a `collect_skip` source is not expected.
    func testASchoolWorkspaceAndASkippedSourceRaiseNoPrompt() throws {
        _ = try makeWorkspace(config: """
            profiles:
              jamf_school: \(profile)
            """)
        pinSkipExpensiveCollectionsOff(self)
        XCTAssertEqual(
            WorkspaceStore.staleTiers(
                profile: profile,
                expectedKinds: WorkspaceStore.expectedKinds(
                    profile: profile, jamfCLIVersion: nil, auth: nil),
                now: now),
            [])

        let dataDir = try makeWorkspace(config: """
            jamf_cli:
              collect_skip:
                - update_status
            """)
        try snapshot("computers", in: dataDir)
        try recordFailure("update-status", exitCode: 1)
        let expected = WorkspaceStore.expectedKinds(
            profile: profile, jamfCLIVersion: nil,
            auth: .init(authMethod: "oauth2", isTenantLevel: false))

        XCTAssertFalse(
            WorkspaceStore.staleTiers(profile: profile, expectedKinds: expected, now: now)
                .contains(.inventory))
    }

    /// A failure recorded for `kind` the way collect records one.
    private func recordFailure(
        _ kind: String, exitCode: Int32, cause: FailureCause? = nil
    ) throws {
        StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            .record(.failed(exitCode: exitCode), report: kind, at: Date(), cause: cause)
    }

    /// A retry cannot fix Managed Software Update Plans turned off, so update-status never
    /// lands; the health banner names it with its cause, and the prompt's button would only
    /// force the inventory tier again.
    func testAKindThatFailsForAPermanentCauseDoesNotKeepItsTierStale() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        try recordFailure("update-status", exitCode: 0, cause: FailureCause(
            kind: .softwareUpdatePlansOff, names: [], hint: nil, exitCode: 0))

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: ["computers", "update-status"],
            now: now)

        XCTAssertEqual(stale, [])
    }

    func testARetryableFailureStillKeepsItsTierStale() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        try recordFailure("update-status", exitCode: 1, cause: FailureCause(
            kind: .other, names: [], hint: nil, exitCode: 1))

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: ["computers", "update-status"],
            now: now)

        XCTAssertEqual(stale, [.inventory])
    }

    /// A first collect landed computers and the server refused one kind for a missing
    /// privilege: the prompt must not read "couldn't be collected" over it.
    func testAKindRefusedOnTheFirstCollectDoesNotReadAsCouldntBeCollected() throws {
        let dataDir = try makeWorkspace()
        try snapshot("computers", in: dataDir)
        try recordFailure("profile-status", exitCode: 5, cause: FailureCause(
            kind: .missingPermission, names: ["Read Computers"], hint: nil, exitCode: 5))
        try recordFailure("policy-status", exitCode: 8)
        let expected = ["computers", "profile-status", "policy-status"]

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: week, expectedKinds: expected, now: now)
        let noData = WorkspaceStore.tiersWithNoData(
            profile: profile, among: [.inventory], expectedKinds: expected, olderThan: week,
            now: now)

        XCTAssertEqual(stale, [])
        XCTAssertEqual(noData, [])
    }

    /// The resolver behind the prompt reads the same inputs as the health strip.
    func testTheProfileResolverAppliesCollectSkipAndTheAuthMethod() throws {
        _ = try makeWorkspace(config: """
            jamf_cli:
              collect_skip:
                - update_device_failures
            """)
        pinSkipExpensiveCollectionsOff(self)

        let expected = WorkspaceStore.expectedKinds(
            profile: profile, jamfCLIVersion: nil,
            auth: .init(authMethod: "oauth2", isTenantLevel: false))

        XCTAssertFalse(expected.contains("update-device-failures"))
        XCTAssertFalse(expected.contains("ddm-status"), "Platform-only on an oauth2 profile")
        XCTAssertFalse(expected.contains("dashboard"), "unknown jamf-cli version")
        XCTAssertTrue(expected.contains("ddm-device-status"))
    }
}

/// Fresh snapshots for every inventory- and scan-tier kind but `skipping`, the
/// dashboard as its page: what a heavy-tier refresh that landed everything leaves.
func landHeavyTierSnapshots(in dataDir: URL, skipping: Set<String> = []) throws {
    for kind in CollectionTier.mappedKinds where !skipping.contains(kind) {
        guard let tier = CollectionTier.tier(forReport: kind), tier != .refresh else { continue }
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = kind == ReportEngine.dashboardKind ? "html" : "json"
        try Data("[]".utf8).write(to: dir.appendingPathComponent("\(kind)_fresh.\(ext)"))
    }
}

/// Turns the Settings skip-expensive toggle off for one test, so the scan tier
/// expects its kinds whatever an earlier run left in the defaults.
func pinSkipExpensiveCollectionsOff(_ test: XCTestCase) {
    let key = "skipExpensiveCollections"
    let saved = AppSupport.defaults.object(forKey: key) as? Bool
    AppSupport.defaults.set(false, forKey: key)
    test.addTeardownBlock {
        if let saved {
            AppSupport.defaults.set(saved, forKey: key)
        } else {
            AppSupport.defaults.removeObject(forKey: key)
        }
    }
}
