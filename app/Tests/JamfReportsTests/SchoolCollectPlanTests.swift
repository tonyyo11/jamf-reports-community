import XCTest
@testable import JamfReports

final class SchoolCollectPlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(
        tiers: Set<CollectionTier>, force: Bool = false, lastRun: Date? = nil,
        version: String? = "1.38.0"
    ) -> [ReportEngine.PlannedKind] {
        ReportEngine.planSchoolCollect(
            profile: "school", tiers: tiers, force: force, installedVersion: version,
            now: now) { _ in lastRun }
    }

    func test_scanOnlyRun_collectsNothing() {
        let planned = plan(tiers: [.scan])
        XCTAssertEqual(planned.count, ReportEngine.schoolCommandMatrix(profile: "school").count)
        XCTAssertTrue(planned.allSatisfy { $0.skip == .tierNotSelected(.inventory) })
    }

    func test_freshnessTiers_collectEveryKindWhenNeverCollected() {
        XCTAssertTrue(plan(tiers: [.refresh, .inventory]).allSatisfy { $0.skip == nil })
        XCTAssertTrue(plan(tiers: [.refresh]).allSatisfy { $0.skip == nil })
    }

    func test_recentCollect_isNotDue_unlessForced() {
        let anHourAgo = now.addingTimeInterval(-3_600)
        XCTAssertTrue(plan(tiers: [.refresh, .inventory], lastRun: anHourAgo)
            .allSatisfy { $0.skip?.isNotDue == true })
        XCTAssertTrue(plan(tiers: [.refresh, .inventory], force: true, lastRun: anHourAgo)
            .allSatisfy { $0.skip == nil })
    }

    func test_yesterdaysCollect_isDue() {
        let yesterday = now.addingTimeInterval(-86_400)
        XCTAssertTrue(plan(tiers: [.refresh, .inventory], lastRun: yesterday)
            .allSatisfy { $0.skip == nil })
    }

    private func blueprintsSkip(missing: Bool, force: Bool = false) -> ReportEngine.CollectSkipReason? {
        ReportEngine.planSchoolCollect(
            profile: "school", tiers: [.refresh, .inventory], force: force,
            installedVersion: "1.38.0", now: now, platformFieldsMissing: missing) { _ in nil }
            .first { $0.kind == ReportEngine.schoolBlueprintsKind }?.skip
    }

    func test_blueprints_skipWithoutPlatformFields_otherKindsStillRun() {
        XCTAssertEqual(blueprintsSkip(missing: true), .schoolNoPlatform)
        XCTAssertEqual(blueprintsSkip(missing: true, force: true), .schoolNoPlatform)
        let others = ReportEngine.planSchoolCollect(
            profile: "school", tiers: [.refresh], force: false,
            installedVersion: "1.38.0", now: now, platformFieldsMissing: true) { _ in nil }
            .filter { $0.kind != ReportEngine.schoolBlueprintsKind }
        XCTAssertTrue(others.allSatisfy { $0.skip == nil })
    }

    func test_blueprints_collectWhenPlatformFieldsPresentOrUnknown() {
        XCTAssertNil(blueprintsSkip(missing: false))
    }

    func test_blueprints_skipWording_andPlanLine() {
        let text = ReportEngine.CollectSkipReason.schoolNoPlatform.skipDetail
        XCTAssertEqual(
            text,
            "the Jamf School profile has no Platform API fields (Data Sources › Add Platform API)")
        let plan = ReportEngine.planSchoolCollect(
            profile: "school", tiers: [.refresh], force: true,
            installedVersion: "1.38.0", now: now, platformFieldsMissing: true) { _ in nil }
        let lines = ReportEngine.collectPlanLines(profile: "school", fixedPlan: plan)
        XCTAssertTrue(lines.contains {
            $0.contains("skipping 1 source (the School profile has no Platform API fields): "
                + "school-blueprints")
        }, lines.joined(separator: "\n"))
    }

    func test_blueprintsCommand_isTheSchoolBlueprintsList() {
        let entry = ReportEngine.schoolCommandMatrix(profile: "s")
            .first { $0.kind == "school-blueprints" }
        XCTAssertEqual(entry?.args, ["-p", "s", "school", "blueprints", "list", "--output", "json"])
    }

    func test_planLines_nameTheSkipReason() {
        let lines = ReportEngine.collectPlanLines(
            profile: "school", fixedPlan: plan(tiers: [.scan]))
        XCTAssertTrue(lines[0].contains("collecting 0 sources"), lines[0])
        XCTAssertTrue(
            lines.contains { $0.contains("skipping 12 sources (tier inventory not selected)") },
            lines.joined(separator: "\n"))
    }

    // MARK: - User groups need jamf-cli 1.38.0 (D3)

    private func userGroups(_ planned: [ReportEngine.PlannedKind]) -> ReportEngine.PlannedKind? {
        planned.first { $0.kind == SchoolFleetService.userGroupsKind }
    }

    func test_userGroupsCommand_isTheSchoolGroupsList() {
        XCTAssertEqual(
            ReportEngine.schoolCommandMatrix(profile: "s")
                .first { $0.kind == "school-user-groups" }?.args,
            ["-p", "s", "school", "groups", "list", "--output", "json"])
    }

    func test_userGroups_runOnJamfCLI138_andLater() {
        for version in ["1.38.0", "1.38.1", "1.40.0"] {
            XCTAssertNil(userGroups(plan(tiers: [.refresh], version: version))?.skip, version)
        }
    }

    func test_userGroups_skipBelow138_orWhenTheVersionIsUnknown_evenForced() throws {
        for version in ["1.37.0", "1.29.0", nil] {
            for force in [false, true] {
                let planned = plan(tiers: [.refresh, .inventory], force: force, version: version)
                XCTAssertEqual(
                    userGroups(planned)?.skip, .needsJamfCLI(required: "1.38.0", installed: version),
                    "\(version ?? "nil") force \(force)")
                let others = planned.filter { $0.kind != SchoolFleetService.userGroupsKind }
                XCTAssertEqual(others.count, 11)
                XCTAssertTrue(others.allSatisfy { $0.skip == nil }, "the other sources still run")
            }
        }
    }

    /// The gate sits ahead of the tier test: a scan-only run on 1.37.0 names the real reason.
    func test_userGroups_gateComesBeforeTheTier() {
        XCTAssertEqual(
            userGroups(plan(tiers: [.scan], version: "1.37.0"))?.skip,
            .needsJamfCLI(required: "1.38.0", installed: "1.37.0"))
        XCTAssertEqual(userGroups(plan(tiers: [.scan]))?.skip, .tierNotSelected(.inventory))
    }

    func test_userGroups_collectSkipStillWinsOverTheGate() {
        let planned = ReportEngine.planSchoolCollect(
            profile: "school", tiers: [.refresh], force: true,
            collectSkip: [SchoolFleetService.userGroupsKind], installedVersion: "1.37.0",
            now: now) { _ in nil }
        XCTAssertEqual(userGroups(planned)?.skip, .collectSkip)
    }

    func test_userGroups_planLineNamesTheVersion() {
        let lines = ReportEngine.collectPlanLines(
            profile: "school", fixedPlan: plan(tiers: [.refresh], version: "1.37.0"))
        XCTAssertTrue(lines.contains {
            $0.contains("skipping 1 source (needs jamf-cli 1.38.0 or later): school-user-groups")
        }, lines.joined(separator: "\n"))
        XCTAssertEqual(
            ReportEngine.CollectSkipReason.needsJamfCLI(required: "1.38.0", installed: nil)
                .skipDetail, "needs jamf-cli 1.38.0 or later (installed: unknown)")
    }

    func test_userGroups_isAnOrdinarySwitchableSource() {
        XCTAssertFalse(ReportEngine.isCoreKind(SchoolFleetService.userGroupsKind))
        XCTAssertTrue(ReportEngine.optionalKinds().contains(SchoolFleetService.userGroupsKind))
    }
}
