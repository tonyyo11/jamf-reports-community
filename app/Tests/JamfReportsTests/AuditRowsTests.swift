import XCTest
@testable import JamfReports

/// The Platform audit checks (`audit-platform`): collected only when the Platform kinds run as
/// another profile, and read beside `audit` once, with their own drift.
final class AuditRowsTests: XCTestCase {

    private func finding(_ category: String, _ name: String) -> AuditFinding {
        AuditFinding(name: name, affected: 1, category: category, recommendation: "", severity: "WARNING")
    }

    // MARK: - Merge

    func testPlatformRowsJoinTheAuditOnce() {
        let audit: [[String: Any]] = [
            ["category": "security", "name": "No FileVault"],
            ["category": "platform", "name": "Undeployed blueprints"],
        ]
        let platform: [[String: Any]] = [
            ["category": "Platform ", "name": "undeployed blueprints"],
            ["category": "platform", "name": "Empty platform scope"],
        ]
        let merged = AuditRows.merged(audit, platform: platform)
        XCTAssertEqual(merged.map { $0["name"] as? String },
                       ["No FileVault", "Undeployed blueprints", "Empty platform scope"])
    }

    func testTypedMergeUsesTheSameKey() {
        let merged = AuditRows.merged(
            [finding("security", "No FileVault")],
            platform: [finding("security", "no filevault"), finding("platform", "Empty platform scope")])
        XCTAssertEqual(merged.map(\.name), ["No FileVault", "Empty platform scope"])
    }

    // MARK: - Drift

    /// The first Platform snapshot after pairing has nothing to compare with: none of its rows is new.
    func testTheFirstPlatformSnapshotIsNotAllNew() {
        let drift = AuditRows.platformDrift(
            now: [finding("platform", "Empty platform scope")], before: nil, auditKeys: [])
        XCTAssertTrue(drift.new.isEmpty)
        XCTAssertTrue(drift.resolved.isEmpty)
    }

    func testPlatformDriftAgainstItsOwnPreviousSnapshot() {
        let scope = finding("platform", "Empty platform scope")
        let blueprints = finding("platform", "Undeployed blueprints")
        let monitor = finding("platform", "Compliance benchmarks in MONITOR mode")
        let drift = AuditRows.platformDrift(
            now: [scope, monitor], before: [scope, blueprints], auditKeys: [])
        XCTAssertEqual(drift.new, [monitor.driftKey])
        XCTAssertEqual(drift.resolved.map(\.name), ["Undeployed blueprints"])
    }

    /// A row the Jamf Pro audit also holds drifts with the audit, not twice.
    func testRowsTheAuditHoldsAreLeftToIt() {
        let blueprints = finding("platform", "Undeployed blueprints")
        let drift = AuditRows.platformDrift(
            now: [blueprints], before: [], auditKeys: [blueprints.driftKey])
        XCTAssertTrue(drift.new.isEmpty)
        let gone = AuditRows.platformDrift(
            now: [], before: [blueprints], auditKeys: [blueprints.driftKey])
        XCTAssertTrue(gone.resolved.isEmpty)
    }

    // MARK: - When the kind applies

    func testOnlyAnotherProfileRunsThePlatformChecksSeparately() {
        XCTAssertTrue(PlatformRoute.profile("example-platform").runsSeparately(from: "example"))
        XCTAssertFalse(PlatformRoute.profile("example").runsSeparately(from: "example"))
        XCTAssertFalse(PlatformRoute.workspaceProfile.runsSeparately(from: "example"))
        XCTAssertFalse(PlatformRoute.unavailable("none").runsSeparately(from: "example"))
    }

    /// A Platform API workspace (both slots its own profile) and one with no block take no
    /// `audit-platform` rows, so a snapshot left from an earlier pairing is not shown.
    func testAWorkspaceThatRunsThePlatformChecksItselfTakesNoPlatformRows() throws {
        let own = try ConfigLoader.loadFromString(
            "profiles:\n  jamf_pro: example\n  platform: example\n")
        XCTAssertFalse(AuditRows.includesPlatform(config: own, workspace: "example"))
        XCTAssertFalse(AuditRows.includesPlatform(config: nil, workspace: "example"))
        let noSlot = try ConfigLoader.loadFromString("profiles:\n  jamf_pro: example\n")
        XCTAssertFalse(AuditRows.includesPlatform(config: noSlot, workspace: "example"))
    }

    // MARK: - Collect plan

    private func plan(platformRunsSeparately: Bool) -> ReportEngine.CollectSkipReason? {
        var inputs = ReportEngine.CollectPlanInputs(
            tiers: Set(CollectionTier.allCases), force: true, skipExpensive: false,
            nonPlatformAuth: nil, tenantLevel: false, collectSkip: [],
            installedVersion: nil, now: Date())
        inputs.platformRunsSeparately = platformRunsSeparately
        let commands = ReportEngine.collectCommandMatrix(profile: "example", staleDays: 30)
        let planned = ReportEngine.planCollect(
            commands: commands, inputs: inputs, lastRun: { _ in nil })
        return planned.first { $0.kind == ReportEngine.platformAuditKind }?.skip
    }

    func testThePlanRunsThePlatformChecksOnlyForAnotherProfile() {
        XCTAssertEqual(plan(platformRunsSeparately: false), .platformChecksInAudit)
        XCTAssertNil(plan(platformRunsSeparately: true))
    }

    func testTheCommandRunsThePlatformChecksAsThePlatformProfile() throws {
        let commands = ReportEngine.collectCommandMatrix(
            profile: "example", platformProfile: "example-platform", staleDays: 30)
        let args = try XCTUnwrap(commands.first { $0.kind == ReportEngine.platformAuditKind }?.args)
        XCTAssertEqual(Array(args.prefix(4)), ["-p", "example-platform", "pro", "audit"])
        XCTAssertTrue(args.contains("--checks"))
        XCTAssertEqual(args[(args.firstIndex(of: "--checks") ?? 0) + 1], "platform")
    }

    func testFreshnessExpectsThePlatformChecksOnlyForAnotherProfile() {
        XCTAssertFalse(WorkspaceStore.expectedKinds(skipExpensive: false, authMethod: "platform")
            .contains(ReportEngine.platformAuditKind))
        XCTAssertTrue(WorkspaceStore.expectedKinds(
            skipExpensive: false, authMethod: "platform", platformRunsSeparately: true)
            .contains(ReportEngine.platformAuditKind))
    }
}
