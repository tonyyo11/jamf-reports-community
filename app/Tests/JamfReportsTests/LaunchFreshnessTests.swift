import XCTest
@testable import JamfReports

/// v2.2.0 launch-freshness features: Overview score-card persistence,
/// heavy-tier staleness detection, and the include-audit generate preference.
final class LaunchFreshnessTests: XCTestCase {

    /// The score-card tests read and write this suite, never `.standard`, which any store that
    /// changes its selection writes to.
    nonisolated(unsafe) private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = InMemoryDefaults(suiteName: "LaunchFreshnessTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.includeAuditKey)
        super.tearDown()
    }

    // MARK: - Score-card selection persistence

    func testScoreCardSelectionRoundTrips() {
        let selection: [TrendSeries.Metric] = [
            .stability, .activeDevices, .fileVault, .patch, .securityScore, .stale,
        ]
        WorkspaceStore.persistScoreCards(selection, defaults: defaults)
        XCTAssertEqual(WorkspaceStore.loadPersistedScoreCards(defaults: defaults), selection)
    }

    func testScoreCardLoadReturnsNilWhenNothingPersisted() {
        XCTAssertNil(WorkspaceStore.loadPersistedScoreCards(defaults: defaults))
    }

    func testScoreCardLoadIgnoresUnknownMetrics() {
        defaults.set("stability,not-a-real-metric,patch", forKey: WorkspaceStore.scoreCardsKey)
        XCTAssertEqual(
            WorkspaceStore.loadPersistedScoreCards(defaults: defaults), [.stability, .patch])
    }

    func testScoreCardLoadReturnsNilForAllUnknownMetrics() {
        defaults.set("bogus,also-bogus", forKey: WorkspaceStore.scoreCardsKey)
        XCTAssertNil(WorkspaceStore.loadPersistedScoreCards(defaults: defaults))
    }

    /// More than four metrics must round-trip — the v2.2.0 change removed the
    /// CustomizeView selection cap.
    func testMoreThanFourScoreCardsPersist() {
        let all = TrendSeries.Metric.allCases
        WorkspaceStore.persistScoreCards(all, defaults: defaults)
        XCTAssertEqual(WorkspaceStore.loadPersistedScoreCards(defaults: defaults), all)
        XCTAssertGreaterThan(all.count, 4)
    }

    // MARK: - Heavy-tier staleness

    private let allKinds = WorkspaceStore.expectedKinds(skipExpensive: false, authMethod: nil)

    func testStaleTiersDetectsWeekOldData() throws {
        let profile = "stalet\(Int.random(in: 10_000...99_999))"
        guard let root = WorkspacePathGuard.root(for: profile) else {
            throw XCTSkip("workspace root unavailable for test profile")
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        // Inventory expects computers (8 days old → stale) and ea-results (fresh):
        // one stale kind makes the tier stale. Scan expects update-device-failures
        // (absent here → never-collected, which #181 also reports as stale on an
        // existing workspace).
        let computersDir = dataDir.appendingPathComponent("computers", isDirectory: true)
        let eaDir = dataDir.appendingPathComponent("ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: computersDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: eaDir, withIntermediateDirectories: true)

        let oldFile = computersDir.appendingPathComponent("computers_old.json")
        try "[]".write(to: oldFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -8 * 86_400)],
            ofItemAtPath: oldFile.path
        )
        let freshFile = eaDir.appendingPathComponent("ea_fresh.json")
        try "[]".write(to: freshFile, atomically: true, encoding: .utf8)

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: 7 * 86_400,
            expectedKinds: ["computers", "ea-results", "update-device-failures"])

        XCTAssertEqual(stale, [.inventory, .scan],
                       "computers (8d) makes inventory stale; never-collected scan is stale too (#181)")
    }

    /// #181: a workspace that exists but has never collected reports BOTH heavy
    /// tiers as stale, so the Overview prompt is reachable on a fresh
    /// workspace. (Inverts the pre-2.2.1 behavior, which treated never-collected
    /// as not-stale and left a new user with no collect affordance at all.)
    func testStaleTiersReportsNeverCollectedTiersWhenWorkspaceExists() throws {
        let profile = "stalen\(Int.random(in: 10_000...99_999))"
        guard let root = WorkspacePathGuard.root(for: profile) else {
            throw XCTSkip("workspace root unavailable for test profile")
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("jamf-cli-data", isDirectory: true),
            withIntermediateDirectories: true
        )

        let stale = WorkspaceStore.staleTiers(
            profile: profile, olderThan: 7 * 86_400, expectedKinds: allKinds)
        XCTAssertEqual(stale, [.inventory, .scan],
                       "never-collected tiers must surface the prompt on an existing workspace")
    }

    /// #181 boundary: no workspace directory at all → nothing reported. The
    /// Overview "Configuration incomplete" init banner owns that state; the
    /// heavy-tier prompt must not stack on top of it.
    func testStaleTiersEmptyWhenWorkspaceMissing() {
        let profile = "stalem\(Int.random(in: 10_000...99_999))"
        XCTAssertFalse(WorkspaceStore.workspaceExists(profile: profile))
        XCTAssertTrue(WorkspaceStore.staleTiers(
            profile: profile, olderThan: 7 * 86_400, expectedKinds: allKinds).isEmpty)
    }

    /// "Attempted but produced no data": a fresh snapshot in ANY kind proves a
    /// recent collect, so a stale tier with no probe snapshot at all is
    /// classified no-data (drives the "couldn't be collected" prompt copy).
    func testTiersWithNoDataRequiresRecentCollectEvidence() throws {
        let profile = "stalend\(Int.random(in: 10_000...99_999))"
        guard let root = WorkspacePathGuard.root(for: profile) else {
            throw XCTSkip("workspace root unavailable for test profile")
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let computersDir = root.appendingPathComponent(
            "jamf-cli-data/computers", isDirectory: true
        )
        try FileManager.default.createDirectory(at: computersDir, withIntermediateDirectories: true)

        let expected = ["computers", "update-device-failures"]
        // No snapshots anywhere → no evidence of a collect → nothing classified.
        XCTAssertTrue(WorkspaceStore.tiersWithNoData(
            profile: profile, among: [.inventory, .scan], expectedKinds: expected,
            olderThan: 7 * 86_400).isEmpty)

        // A fresh computers snapshot → recent collect; the scan kind
        // (update-device-failures) was tried and failed → scan produced no data.
        try "[]".write(
            to: computersDir.appendingPathComponent("computers_now.json"),
            atomically: true, encoding: .utf8
        )
        StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            .record(.failed(exitCode: 1), report: "update-device-failures", at: Date())
        let noData = WorkspaceStore.tiersWithNoData(
            profile: profile, among: [.inventory, .scan], expectedKinds: expected,
            olderThan: 7 * 86_400)
        XCTAssertEqual(noData, [.scan],
                       "inventory's kind (computers) has data; scan's does not")
    }

    func testNewestSnapshotAgeNilForMissingKind() {
        XCTAssertNil(WorkspaceStore.newestSnapshotAge(
            profile: "definitely-not-a-real-profile-xyz", kind: "audit"
        ))
    }

    // MARK: - Include-audit preference

    @MainActor
    func testIncludeAuditPreferencePersists() {
        AppSupport.defaults.removeObject(forKey: GenerateSheetState.includeAuditKey)

        let state = GenerateSheetState()
        XCTAssertFalse(state.includeAudit, "defaults to off")

        state.includeAudit = true
        XCTAssertTrue(AppSupport.defaults.bool(forKey: GenerateSheetState.includeAuditKey))

        // A fresh state instance (e.g. reopening the sheet) sees the persisted value.
        let secondState = GenerateSheetState()
        XCTAssertTrue(secondState.includeAudit)
    }
}
