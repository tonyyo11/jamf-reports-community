import XCTest
@testable import JamfReports

/// The `[plan]` block at the top of a collect's log: what the run will fetch, what it leaves
/// alone and why, and whether the device scan runs. It is built from the decisions the loop
/// then acts on, so the integration tests check it against the run's own log.
final class CollectPlanTests: XCTestCase {

    private let profile = "planprofile"
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func inputs(
        tiers: Set<CollectionTier> = Set(CollectionTier.allCases), force: Bool = false,
        skipExpensive: Bool = false, nonPlatformAuth: String? = nil, tenantLevel: Bool = false,
        collectSkip: Set<String> = [], installedVersion: String? = "1.40.0",
        optIn: Set<String> = [], platformRunsSeparately: Bool = false
    ) -> ReportEngine.CollectPlanInputs {
        var planInputs = ReportEngine.CollectPlanInputs(
            tiers: tiers, force: force, skipExpensive: skipExpensive,
            nonPlatformAuth: nonPlatformAuth, tenantLevel: tenantLevel, collectSkip: collectSkip,
            installedVersion: installedVersion, now: now)
        planInputs.optInKinds = optIn
        planInputs.platformRunsSeparately = platformRunsSeparately
        return planInputs
    }

    private var matrix: [(args: [String], kind: String)] {
        ReportEngine.collectCommandMatrix(profile: profile, staleDays: 30)
    }

    private func skip(
        _ kind: String, in plan: [ReportEngine.PlannedKind]
    ) -> ReportEngine.CollectSkipReason? {
        XCTAssertTrue(plan.contains { $0.kind == kind }, "\(kind) is not in the matrix")
        return plan.first { $0.kind == kind }?.skip
    }

    /// The kinds a block lists under the line that starts with `header`, continuation lines
    /// included.
    private func kinds(under header: String, in lines: [String]) -> [String]? {
        guard let start = lines.firstIndex(where: { $0.hasPrefix(header) }) else { return nil }
        var payload = ""
        for (offset, line) in lines[start...].enumerated() {
            if offset > 0, !line.hasPrefix("[plan]   ") { break }
            let text = offset == 0
                ? line.range(of: "): ").map { String(line[$0.upperBound...]) }
                    ?? line.range(of: " sources: ").map { String(line[$0.upperBound...]) } ?? ""
                : String(line.dropFirst("[plan]   ".count))
            payload += text + " "
        }
        return payload.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Decisions

    func testEachSkipHasItsOwnReasonInTheLoopsOrder() {
        let plan = ReportEngine.planCollect(
            commands: matrix,
            inputs: inputs(
                tiers: [.refresh, .inventory], nonPlatformAuth: "oauth2",
                collectSkip: ["update-status", "security"], installedVersion: "1.29.0"),
            lastRun: { $0 == "security" || $0 == "overview" ? self.now : nil })

        XCTAssertEqual(skip("update-status", in: plan), .collectSkip)
        XCTAssertEqual(skip("security", in: plan), .collectSkip,
                       "collect_skip is reported ahead of cadence")
        XCTAssertEqual(skip("compliance-rules", in: plan), .platformOnly(authMethod: "oauth2"))
        XCTAssertEqual(skip("dashboard", in: plan),
                       .needsJamfCLI(required: "1.31.0", installed: "1.29.0"))
        XCTAssertEqual(skip("patch-device-failures", in: plan), .tierNotSelected(.scan))
        XCTAssertEqual(skip("overview", in: plan),
                       .notDue(lastRun: now, cadence: .seconds(43_200)))
        XCTAssertNil(skip("computers", in: plan), "never collected: due")
    }

    /// The app's background refresh keeps a source that keeps timing out on hold; Collect now
    /// (forced) still runs it.
    func testTheBackgroundRefreshKeepsTheTimeoutHold() {
        let until = now.addingTimeInterval(3600)
        func plan(force: Bool) -> [ReportEngine.PlannedKind] {
            ReportEngine.planCollect(
                commands: matrix, inputs: inputs(tiers: [.refresh], force: force),
                timeoutHold: { $0 == "patch-status" ? until : nil }, lastRun: { _ in nil })
        }
        let background = plan(force: WorkspaceStore.backgroundRefreshForces)
        XCTAssertEqual(skip("patch-status", in: background), .repeatedTimeouts(retryAfter: until))
        XCTAssertNil(skip("overview", in: background),
                     "a source past its cadence is still collected")
        XCTAssertNil(skip("patch-status", in: plan(force: true)))
    }

    func testForceBypassesCadenceButNotCollectSkipOrTheTierSet() {
        let plan = ReportEngine.planCollect(
            commands: matrix,
            inputs: inputs(
                tiers: [.refresh], force: true, collectSkip: ["update-status"]),
            lastRun: { _ in self.now })
        XCTAssertNil(skip("overview", in: plan))
        XCTAssertEqual(skip("update-status", in: plan), .collectSkip)
        XCTAssertEqual(skip("computers", in: plan), .tierNotSelected(.inventory))
    }

    /// A kind that never lands has no last success, so cadence alone runs it in every collect
    /// of its tier. A hold keeps an unforced collect off it; Collect now (`force`) still tries.
    func testAKindOnTimeoutHoldIsSkippedUntilTheHoldEndsUnlessForced() {
        let until = now.addingTimeInterval(3_600)
        func plan(force: Bool = false, at time: Date? = nil) -> [ReportEngine.PlannedKind] {
            var planInputs = inputs(tiers: [.refresh], force: force)
            if let time {
                planInputs = ReportEngine.CollectPlanInputs(
                    tiers: planInputs.tiers, force: force, skipExpensive: false,
                    nonPlatformAuth: nil, tenantLevel: false, collectSkip: [],
                    installedVersion: nil, now: time)
            }
            return ReportEngine.planCollect(
                commands: matrix, inputs: planInputs,
                timeoutHold: { $0 == "patch-status" ? until : nil },
                lastRun: { _ in nil })
        }
        XCTAssertEqual(skip("patch-status", in: plan()), .repeatedTimeouts(retryAfter: until))
        XCTAssertNil(skip("overview", in: plan()), "only the held kind waits")
        XCTAssertNil(skip("patch-status", in: plan(force: true)))
        XCTAssertNil(skip("patch-status", in: plan(at: until)), "due again once the hold ends")
        XCTAssertFalse(ReportEngine.CollectSkipReason.repeatedTimeouts(retryAfter: until).isNotDue)
    }

    // MARK: - Server health

    /// The title configurations land on each day's first run, as patch policies do, so a
    /// policy's target package is judged against titles from its own day.
    func testTheTitleConfigurationsAreCollectedOnEachDaysFirstRun() {
        let kind = ReportEngine.patchTitleConfigurationsKind
        let dayStart = Calendar.current.startOfDay(for: now)
        let early = ReportEngine.CollectPlanInputs(
            tiers: [.refresh], force: false, skipExpensive: false, nonPlatformAuth: nil,
            tenantLevel: false, collectSkip: [], installedVersion: "1.38.0",
            now: dayStart.addingTimeInterval(3_600))
        func plan(last: Date) -> [ReportEngine.PlannedKind] {
            ReportEngine.planCollect(commands: matrix, inputs: early, lastRun: { _ in last })
        }
        XCTAssertNil(skip(kind, in: plan(last: dayStart.addingTimeInterval(-3_600))),
                     "an hour after yesterday's run, but the day's first")
        XCTAssertNotNil(skip(kind, in: plan(last: dayStart.addingTimeInterval(1_800))),
                        "already collected today and not due")
    }

    /// The management-settings sources follow every server-health rule: the version gate, the
    /// Platform skip and `collect_skip`.
    func testTheSettingsSourcesSkipAsTheServerHealthKindsDo() {
        for kind in ReportEngine.serverStateKinds {
            func plan(
                supported: Bool = true, platform: Bool = false, skipList: Set<String> = []
            ) -> [ReportEngine.PlannedKind] {
                var planInputs = inputs(
                    tiers: [.inventory, .refresh], force: true, collectSkip: skipList,
                    installedVersion: supported ? "1.38.0" : "1.37.0")
                planInputs.workspaceAuthIsPlatform = platform
                return ReportEngine.planCollect(
                    commands: matrix, inputs: planInputs, lastRun: { _ in nil })
            }
            XCTAssertNil(skip(kind, in: plan()), kind)
            XCTAssertEqual(skip(kind, in: plan(supported: false)),
                           .needsJamfCLI(required: "1.38.0", installed: "1.37.0"), kind)
            XCTAssertEqual(skip(kind, in: plan(platform: true)), .serverHealthNotOnGateway, kind)
            XCTAssertEqual(skip(kind, in: plan(skipList: [kind])), .collectSkip, kind)
            XCTAssertTrue(ReportEngine.optionalKinds().contains(kind), kind)
            XCTAssertTrue(ReportEngine.untilFirstLandingKinds.contains(kind), kind)
        }
    }

    func testServerHealthSkipsComeInTheirOrder() {
        func plan(
            supported: Bool = true, platform: Bool = false, force: Bool = false,
            hold: ReportEngine.CollectSkipReason? = nil, lastRun: Date? = nil
        ) -> [ReportEngine.PlannedKind] {
            var planInputs = inputs(
                tiers: [.inventory], force: force, installedVersion: supported ? "1.38.0" : "1.37.0")
            planInputs.workspaceAuthIsPlatform = platform
            return ReportEngine.planCollect(
                commands: matrix, inputs: planInputs,
                advisoryHold: { $0 == "certificate-authority" ? hold : nil },
                lastRun: { _ in lastRun })
        }
        let kind = "certificate-authority"
        XCTAssertNil(skip(kind, in: plan()), "the default inputs never skip it")
        XCTAssertEqual(skip(kind, in: plan(supported: false)), .needsJamfCLI(required: "1.38.0", installed: "1.37.0"))
        XCTAssertEqual(skip(kind, in: plan(platform: true)), .serverHealthNotOnGateway)
        XCTAssertEqual(skip(kind, in: plan(supported: false, platform: true)),
                       .serverHealthNotOnGateway, "the gateway reason comes first")
        XCTAssertEqual(skip(kind, in: plan(hold: .notPermitted)), .notPermitted)
        XCTAssertEqual(skip(kind, in: plan(hold: .notConfigured)), .notConfigured)
        XCTAssertNil(skip(kind, in: plan(force: true, hold: .notPermitted)),
                     "Collect now probes at once")
        XCTAssertEqual(skip(kind, in: plan(supported: false, hold: .notPermitted)),
                       .needsJamfCLI(required: "1.38.0", installed: "1.37.0"), "the hold is a schedule reason, after the profile's")
        XCTAssertNil(skip("computers", in: plan(supported: false, platform: true)),
                     "only the server-health kinds are affected")
        XCTAssertNil(skip(ReportEngine.jamfProVersionKind,
                          in: plan(supported: false, platform: true)),
                     "the Platform API serves the server version, at any supported jamf-cli")
    }

    /// Action logs are an opt-in source of jamf-cli 1.40.0 (`pro action-logs`), and the one opt-in
    /// source whose call keeps the run's kind limit: the list is walked with `--all`.
    func testActionLogsNeedJamfCLI140AndKeepTheKindLimit() {
        let kind = ServerHealth.actionLogsKind
        XCTAssertTrue(ReportEngine.serverHealthOptInKinds.contains(kind))
        XCTAssertFalse(ReportEngine.serverStateKinds.contains(kind), "never collected by default")
        XCTAssertEqual(ReportEngine.minimumJamfCLI[kind], "1.40.0")
        for installed in ["1.39.0", nil] {
            let plan = ReportEngine.planCollect(
                commands: matrix,
                inputs: inputs(tiers: [.inventory], installedVersion: installed, optIn: [kind]),
                lastRun: { _ in nil })
            XCTAssertEqual(skip(kind, in: plan),
                           .needsJamfCLI(required: "1.40.0", installed: installed))
        }
        XCTAssertEqual(ReportEngine.callTimeout(for: kind, kindTimeout: 3_600), 3_600)
        XCTAssertEqual(ReportEngine.callTimeout(for: "api-integrations", kindTimeout: 3_600),
                       ReportEngine.serverHealthTimeout)
        XCTAssertEqual(CollectionTier.tier(forReport: kind), .inventory)
        XCTAssertTrue(matrix.contains {
            $0.kind == kind && $0.args == ["-p", profile, "pro", "action-logs", "list", "--all",
                                           "--output", "json"]
        })
    }

    func testTheServerVersionGetsTheShortCallLimit() {
        XCTAssertEqual(ReportEngine.callTimeout(for: ReportEngine.jamfProVersionKind,
                                                kindTimeout: 3_600),
                       ReportEngine.serverHealthTimeout)
    }

    func testAnOptInSourceRunsOnlyWhenListedAndEveryOtherSkipComesFirst() {
        func plan(
            optIn: Set<String> = [], supported: Bool = true, platform: Bool = false
        ) -> [ReportEngine.PlannedKind] {
            var planInputs = inputs(
                tiers: [.inventory], installedVersion: supported ? "1.40.0" : "1.37.0",
                optIn: optIn)
            planInputs.workspaceAuthIsPlatform = platform
            return ReportEngine.planCollect(
                commands: matrix, inputs: planInputs, lastRun: { _ in nil })
        }
        for kind in ReportEngine.serverHealthOptInKinds.sorted() {
            let required = ReportEngine.minimumJamfCLI[kind] ?? "none"
            XCTAssertEqual(skip(kind, in: plan()), .notOptedIn, kind)
            XCTAssertNil(skip(kind, in: plan(optIn: [kind])), kind)
            XCTAssertEqual(skip(kind, in: plan(optIn: [kind], supported: false)),
                           .needsJamfCLI(required: required, installed: "1.37.0"), "an unsupported jamf-cli is the first reason")
            XCTAssertEqual(skip(kind, in: plan(supported: false)), .needsJamfCLI(required: required, installed: "1.37.0"))
            XCTAssertEqual(skip(kind, in: plan(platform: true)), .serverHealthNotOnGateway)
        }
        XCTAssertNil(skip("certificate-authority", in: plan()), "the built-in sources need none")
        XCTAssertEqual(ReportEngine.CollectSkipReason.notOptedIn.planLabel,
                       "not turned on (jamf_cli.collect_opt_in)")
        XCTAssertFalse(ReportEngine.CollectSkipReason.notOptedIn.isNotDue)
    }

    func testServerHealthSkipTextsAreTheSpecsAndIsNotDueIsFalse() {
        typealias Reason = ReportEngine.CollectSkipReason
        XCTAssertEqual(Reason.notPermitted.skipDetail,
                       "not permitted for this login; checked again weekly")
        XCTAssertEqual(Reason.notConfigured.planLabel, "not set up")
        XCTAssertEqual(Reason.needsJamfCLI(required: "1.38.0", installed: "1.37.0").skipDetail,
                       "needs jamf-cli 1.38.0 or later (installed: 1.37.0)")
        XCTAssertEqual(Reason.serverHealthNotOnGateway.planLabel, "Platform API profile")
        for reason in [Reason.notPermitted, .notConfigured,
                       .needsJamfCLI(required: "1.38.0", installed: "1.37.0"),
                       .serverHealthNotOnGateway] {
            XCTAssertFalse(reason.isNotDue)
        }
    }

    /// Every server-health source is gated in the one table (1.38.0, or 1.40.0 for the action
    /// log); unknown counts as older.
    func testTheServerHealthSourcesAreInTheVersionTable() {
        for kind in ReportEngine.serverHealthKinds {
            let floor = kind == ReportEngine.actionLogsKind ? "1.40.0" : "1.38.0"
            XCTAssertEqual(ReportEngine.minimumJamfCLI[kind], floor, kind)
            XCTAssertTrue(ReportEngine.jamfCLIAllows(kind, installed: "1.40.2"), kind)
            XCTAssertNil(ReportEngine.jamfCLISkip(kind, installed: floor), kind)
            for version in ["1.37.9", "\(floor)-rc1", "garbage", nil] as [String?] {
                XCTAssertEqual(ReportEngine.jamfCLISkip(kind, installed: version),
                               .needsJamfCLI(required: floor, installed: version), kind)
            }
        }
    }

    // MARK: - Slow sources last

    func testSourcesThatWereSlowLastTimeRunLastShortestFirst() {
        let plan = ReportEngine.planCollect(
            commands: matrix, inputs: inputs(tiers: [.refresh, .inventory]),
            lastRun: { $0 == "security" ? self.now : nil })
        let took = ["ea-results": 900, "overview": 300, "computers": 120, "security": 999]
        let ordered = ReportEngine.slowLast(plan) { took[$0] }

        XCTAssertEqual(ordered.suffix(2).map(\.kind), ["overview", "ea-results"])
        let rest = ordered.dropLast(2).map(\.kind)
        XCTAssertEqual(
            rest, plan.map(\.kind).filter { $0 != "overview" && $0 != "ea-results" },
            "everything else keeps the matrix order: at the threshold is not slow, and a "
                + "skipped source is not moved")
        XCTAssertEqual(
            ReportEngine.slowLastLine(ordered) { took[$0] },
            "[plan] running last (slow on their last run): overview 300s, ea-results 900s")
    }

    func testAPlanWithNoSlowSourceKeepsTheMatrixOrder() {
        let plan = ReportEngine.planCollect(
            commands: matrix, inputs: inputs(), lastRun: { _ in nil })
        XCTAssertEqual(ReportEngine.slowLast(plan) { _ in nil }, plan)
        XCTAssertEqual(ReportEngine.slowLast(plan) { _ in 5 }, plan)
        XCTAssertNil(ReportEngine.slowLastLine(plan) { _ in 5 })
    }

    func testASchoolKindOnTimeoutHoldIsSkippedUnlessForced() {
        let until = now.addingTimeInterval(3_600)
        func plan(force: Bool) -> [ReportEngine.PlannedKind] {
            ReportEngine.planSchoolCollect(
                profile: "school", tiers: [.refresh], force: force, installedVersion: "1.38.0", now: now,
                timeoutHold: { $0 == SchoolFleetService.devicesKind ? until : nil }) { _ in nil }
        }
        XCTAssertEqual(
            skip(SchoolFleetService.devicesKind, in: plan(force: false)),
            .repeatedTimeouts(retryAfter: until))
        XCTAssertNil(skip(SchoolFleetService.devicesKind, in: plan(force: true)))
    }

    func testSettingsSkipsThePerDeviceKinds() {
        let plan = ReportEngine.planCollect(
            commands: matrix, inputs: inputs(skipExpensive: true), lastRun: { _ in nil })
        let skipped = plan.filter { $0.skip == .settingsSkipExpensive }.map(\.kind)
        XCTAssertEqual(
            Set(skipped),
            ReportEngine.expensivePerDeviceKinds.intersection(matrix.map(\.kind)))
        XCTAssertFalse(skipped.isEmpty)
    }

    func testTheSkipLineKeepsItsWording() {
        XCTAssertEqual(
            ReportEngine.CollectSkipReason.notDue(lastRun: nil, cadence: .seconds(60)).skipDetail,
            "not due (last: never, cadence: 60s)")
        XCTAssertEqual(
            ReportEngine.CollectSkipReason.platformOnly(authMethod: "oauth2").skipDetail,
            "requires a Platform API profile (auth-method is oauth2)")
        XCTAssertEqual(ReportEngine.CollectSkipReason.collectSkip.skipDetail,
                       "listed in jamf_cli.collect_skip")
        XCTAssertEqual(ReportEngine.CollectSkipReason.tierNotSelected(.scan).skipDetail,
                       "tier scan not selected")
        XCTAssertNil(ReportEngine.CollectSkipReason.settingsSkipExpensive.skipDetail,
                     "one aggregate line already names these")
    }

    // MARK: - jamf-cli version gate

    func testTheDashboardFollowsTheVersionTable() {
        for (version, gated) in [("1.30.2", true), ("1.31.0", false), (nil, true)] as
            [(String?, Bool)] {
            let plan = ReportEngine.planCollect(
                commands: matrix, inputs: inputs(installedVersion: version),
                lastRun: { _ in nil })
            XCTAssertEqual(
                skip("dashboard", in: plan),
                gated ? .needsJamfCLI(required: "1.31.0", installed: version) : nil,
                version ?? "unknown")
        }
    }

    /// The Protect sources jamf-cli added after the floor are skipped below their version,
    /// forced or not, with nothing recorded; collect_skip is reported first.
    func testProtectSourcesBelowTheirJamfCLIVersionAreSkippedEvenWhenForced() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plan-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateFileStore(directory: dir)
        let commands = ReportEngine.protectCommandMatrix(profile: profile)
        func plan(_ version: String?, forced: Bool, skip: Set<String> = [])
            -> [String: ReportEngine.CollectSkipReason?] {
            let planned = ReportEngine.$addOnCollectForced.withValue(forced) {
                ReportEngine.planAddOn(
                    commands: commands, collectSkip: skip, installedVersion: version,
                    stateStore: store, now: now)
            }
            return Dictionary(uniqueKeysWithValues: planned.map { ($0.kind, $0.skip) })
        }
        let signatures = ReportEngine.protectSignatureVersionsKind
        let installer = ReportEngine.protectInstallerKind
        for forced in [false, true] {
            let old = plan("1.34.0", forced: forced)
            XCTAssertEqual(old[signatures], .needsJamfCLI(required: "1.38.0", installed: "1.34.0"))
            XCTAssertEqual(old[installer], .needsJamfCLI(required: "1.35.0", installed: "1.34.0"))
            XCTAssertEqual(old["protect-computers"], .some(nil), "ungated kinds still run")
            let mid = plan("1.37.0", forced: forced)
            XCTAssertEqual(mid[signatures], .needsJamfCLI(required: "1.38.0", installed: "1.37.0"))
            XCTAssertEqual(mid[installer], .some(nil))
            let current = plan("1.38.0", forced: forced)
            XCTAssertEqual(current[signatures], .some(nil))
            let unknown = plan(nil, forced: forced)
            XCTAssertEqual(unknown[signatures], .needsJamfCLI(required: "1.38.0", installed: nil))
        }
        XCTAssertEqual(plan("1.34.0", forced: true, skip: [signatures])[signatures], .collectSkip)
        XCTAssertNil(store.lastRun(report: signatures), "a skip records nothing")
        XCTAssertNil(store.lastFailureExitCode(for: signatures))
        XCTAssertEqual(
            ReportEngine.CollectSkipReason.needsJamfCLI(required: "1.38.0", installed: nil)
                .skipDetail, "needs jamf-cli 1.38.0 or later (installed: unknown)")
    }

    // MARK: - Lines

    func testThePlanNamesWhatRunsAndGroupsWhatDoesNot() {
        let plan = ReportEngine.planCollect(
            commands: matrix,
            inputs: inputs(
                tiers: [.refresh, .inventory], nonPlatformAuth: "oauth2",
                collectSkip: ["update-status"], installedVersion: "1.29.0"),
            lastRun: { $0 == "overview" ? self.now : nil })
        let lines = ReportEngine.collectPlanLines(
            profile: profile, plan: plan, deviceScan: .tierNotSelected)

        let running = plan.filter { $0.skip == nil }.map(\.kind)
        let header = "[plan] profile \(profile) — collecting \(running.count) sources: security"
        XCTAssertTrue(lines[0].hasPrefix(header), lines[0])
        XCTAssertEqual(kinds(under: "[plan] profile", in: lines), running)
        XCTAssertEqual(kinds(under: "[plan] skipping 1 source (jamf_cli.collect_skip)", in: lines),
                       ["update-status"])
        XCTAssertEqual(kinds(under: "[plan] skipping 1 source (not due)", in: lines), ["overview"])
        let platformOnly = plan.filter {
            $0.skip == .platformOnly(authMethod: "oauth2")
        }.map(\.kind)
        XCTAssertEqual(platformOnly.count, ReportEngine.platformOnlyKinds.count)
        XCTAssertEqual(
            kinds(under: "[plan] skipping \(platformOnly.count) sources (requires a Platform API "
                  + "profile, auth-method is oauth2)", in: lines),
            platformOnly)
        XCTAssertEqual(
            lines.last, "[plan] device scan: not selected (tier scan is not in this run)")
    }

    func testALongListWrapsUnderTheLimitAndLosesNothing() {
        let longProfile = String(repeating: "p", count: 60)
        let plan = ReportEngine.planCollect(
            commands: matrix,
            inputs: inputs(
                optIn: ReportEngine.serverHealthOptInKinds, platformRunsSeparately: true),
            lastRun: { _ in nil })
        let lines = ReportEngine.collectPlanLines(
            profile: longProfile, plan: plan, deviceScan: .due)

        XCTAssertGreaterThan(lines.count, 3, "37 kinds do not fit on one line")
        for line in lines {
            XCTAssertLessThanOrEqual(line.count, 200, line)
            XCTAssertTrue(line.hasPrefix("[plan]"), line)
        }
        XCTAssertEqual(kinds(under: "[plan] profile", in: lines), plan.map(\.kind))
        XCTAssertEqual(lines.last, "[plan] device scan: due")
    }

    /// SOFA and the patch release dates are fetched after the matrix on the tier set alone,
    /// so the plan names them or the log would show two sources it never announced.
    func testTheSourcesFetchedAfterTheMatrixAreInThePlan() {
        XCTAssertEqual(ReportEngine.sourcesAfterMatrix(tiers: [.refresh], collectSkip: []),
                       ["sofa", "patch-release-dates"])
        XCTAssertEqual(
            ReportEngine.sourcesAfterMatrix(tiers: [.inventory, .scan], collectSkip: []), [])

        let plan = ReportEngine.planCollect(
            commands: matrix, inputs: inputs(tiers: [.refresh]), lastRun: { _ in nil })
        let lines = ReportEngine.collectPlanLines(
            profile: profile, plan: plan, afterMatrix: ["sofa", "patch-release-dates"],
            deviceScan: .tierNotSelected)
        let running = plan.filter { $0.skip == nil }.map(\.kind) + ["sofa", "patch-release-dates"]
        XCTAssertEqual(kinds(under: "[plan] profile", in: lines), running)
        XCTAssertTrue(lines[0].contains("collecting \(running.count) sources"), lines[0])
    }

    func testCountsAreSingularOrZeroWithoutAnEmptyList() {
        XCTAssertEqual(
            ReportEngine.collectPlanLines(profile: "a", running: ["school-overview"]),
            ["[plan] profile a — collecting 1 source: school-overview"])
        XCTAssertEqual(
            ReportEngine.collectPlanLines(profile: "a", running: []),
            ["[plan] profile a — collecting 0 sources"])
    }

    func testSchoolAndProtectListTheirKinds() {
        let protect = ["protect-overview", "protect-alerts", "protect-computers"]
        XCTAssertEqual(
            ReportEngine.collectPlanLines(profile: "prot", running: protect),
            ["[plan] profile prot — collecting 3 sources: "
                + "protect-overview, protect-alerts, protect-computers"])
    }

    // MARK: - Device scan

    func testTheDeviceScanPlanFollowsTheTierSettingsAndCadence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-plan-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = StateFileStore(directory: dir)
        let all = Set(CollectionTier.allCases)
        func plan(
            _ tiers: Set<CollectionTier> = all, skipExpensive: Bool = false, force: Bool = false
        ) -> DeviceScanPlan {
            ReportEngine.planDeviceScan(
                tiers: tiers, skipExpensive: skipExpensive, force: force,
                stateStore: store, now: now)
        }

        XCTAssertEqual(plan([.refresh]), .tierNotSelected)
        XCTAssertEqual(plan(skipExpensive: true), .turnedOff)
        XCTAssertEqual(plan(), .due, "never attempted")

        let recent = now.addingTimeInterval(-3600)
        store.record(.landed, report: ReportEngine.ddmDeviceStatusKind, at: recent)
        XCTAssertEqual(plan(), .due, "one scan kind still has no attempt")
        store.record(.landed, report: ReportEngine.mdmCommandHealthKind, at: recent)
        XCTAssertEqual(plan(), .notDue(lastAttempt: recent))
        XCTAssertEqual(plan(force: true), .due, "force bypasses the cadence floor")
        XCTAssertEqual(DeviceScanPlan.notDue(lastAttempt: nil).planText,
                       "device scan: not due (last attempt: never)")
        XCTAssertEqual(DeviceScanPlan.turnedOff.planText,
                       "device scan: turned off (Settings: Skip expensive collections)")
    }

    // MARK: - A real run

    /// A stub jamf-cli (not named `jamf-cli`: the codesign gate refuses that) that logs its
    /// argv and answers every command with an empty list.
    private func makeRun() throws -> (stub: URL, calls: URL, state: StateFileStore) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Plan-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let calls = root.appendingPathComponent("calls.log")
        let stub = bin.appendingPathComponent("stub-cli")
        try "#!/bin/sh\n[ \"$1 $2\" = \"config list\" ] && { printf '%s' '[{\"name\":\"\(profile)\"}]'; exit 0; }\nprintf '%s\\n' \"$*\" >> \"\(calls.path)\"\nprintf '[]'\nexit 0\n"
            .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try "jamf_cli:\n  profile: \"\(profile)\"\n  collect_skip: [update_status]\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let state = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        return (stub, calls, state)
    }

    private func run(
        _ stub: URL, tiers: Set<CollectionTier> = Set(CollectionTier.allCases),
        skipExpensive: Bool = false, force: Bool = false
    ) async -> [String] {
        let lines = LineCollector()
        _ = try? await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile, workspacePaths: WorkspacePaths.self, tiers: tiers,
            skipExpensive: skipExpensive, force: force,
            authConfirmationProbe: { _, _ in false }, locateJamfCLI: { stub },
            onLine: lines.append)
        return lines.texts
    }

    /// A matrix with a collect_skip entry and a not-due kind: the plan comes first, names the
    /// kinds that then run, in order, and the skips with their reasons; the run's own
    /// `collecting` and `[skip]` lines say the same, and jamf-cli is never asked for a skipped
    /// kind. The Refresh tier is left out so no SOFA feed is fetched.
    func testThePlanIsWhatTheRunThenDoes() async throws {
        let (stub, calls, state) = try makeRun()
        state.record(.landed, report: "computers", at: Date())
        let lines = await run(stub, tiers: [.inventory, .scan])

        let firstCollect = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("[info] collecting ") })
        let planLines = lines.filter { $0.hasPrefix("[plan]") }
        XCTAssertEqual(lines.firstIndex { $0.hasPrefix("[plan]") }, 0, "the plan opens the log")
        XCTAssertFalse(lines[firstCollect...].contains { $0.hasPrefix("[plan]") },
                       "all of the plan comes before the first command")

        let planned = try XCTUnwrap(kinds(under: "[plan] profile", in: planLines))
        let ran = lines.compactMap { line -> String? in
            guard line.hasPrefix("[info] collecting "),
                  line.hasSuffix(" for \(profile)") else { return nil }
            return String(line.dropFirst("[info] collecting ".count)
                .dropLast(" for \(profile)".count))
        }
        XCTAssertFalse(ran.isEmpty)
        XCTAssertEqual(planned, ran, "the kinds the plan names are the kinds that ran, in order")
        XCTAssertFalse(planned.contains("computers"))
        XCTAssertFalse(planned.contains("update-status"))
        XCTAssertEqual(kinds(under: "[plan] skipping 1 source (not due)", in: planLines),
                       ["computers"])
        XCTAssertEqual(
            kinds(under: "[plan] skipping 1 source (jamf_cli.collect_skip)", in: planLines),
            ["update-status"])
        XCTAssertEqual(
            kinds(under: "[plan] skipping 1 source (needs jamf-cli 1.31.0 or later)",
                  in: planLines), ["dashboard"])

        let skippedByTheRun = lines.compactMap { line -> String? in
            guard line.hasPrefix("[skip] "), !line.hasPrefix("[skip] device scan") else {
                return nil
            }
            return line.dropFirst("[skip] ".count).components(separatedBy: ":").first
        }
        let plannedSkips = planLines.filter { $0.hasPrefix("[plan] skipping") }
            .flatMap { kinds(under: $0, in: planLines) ?? [] }
        XCTAssertEqual(Set(skippedByTheRun), Set(plannedSkips),
                       "every skip the run logs is in the plan, and the plan adds none")
        XCTAssertTrue(skippedByTheRun.contains("computers"))

        XCTAssertTrue(planLines.contains("[plan] device scan: due"), "\(planLines)")
        let matrix = ReportEngine.collectCommandMatrix(
            profile: profile, staleDays: 30)
        let asked = ((try? String(contentsOf: calls, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
        // jamf-cli is given the matrix's arguments, then `--no-hints --no-version-check`.
        func wasAsked(_ args: [String]) -> Bool {
            let argv = args.joined(separator: " ")
            return asked.contains { $0 == argv || $0.hasPrefix(argv + " ") }
        }
        // The two benchmark reports ask `compliance-benchmarks list` first and run per title.
        for command in matrix where !ReportEngine.benchmarkReportKinds.contains(command.kind) {
            if ran.contains(command.kind) {
                XCTAssertTrue(wasAsked(command.args), "\(command.kind) was planned, not asked for")
                let left = state.lastRun(report: command.kind)
                    ?? state.failures(report: command.kind)?.last
                XCTAssertNotNil(left, "\(command.kind) ran, so it left state behind")
            } else {
                XCTAssertFalse(wasAsked(command.args), "\(command.kind) was asked for, unplanned")
            }
        }
    }

    /// A forced, tier-narrowed run with the per-device switch on says so in the plan.
    func testThePlanSaysWhySettingsAndTiersLeaveKindsOut() async throws {
        let (stub, _, _) = try makeRun()
        let lines = await run(stub, tiers: [.inventory, .scan], skipExpensive: true, force: true)
        let planLines = lines.filter { $0.hasPrefix("[plan]") }

        let perDevice = ReportEngine.expensivePerDeviceKinds
            .intersection(matrix.map(\.kind)).count
        XCTAssertGreaterThan(perDevice, 0)
        XCTAssertTrue(
            planLines.contains {
                $0.hasPrefix("[plan] skipping \(perDevice) sources (Settings: Skip expensive")
            }, "\(planLines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("[info] skipping per-device commands (") })
        XCTAssertTrue(
            planLines.contains(
                "[plan] device scan: turned off (Settings: Skip expensive collections)"),
            "\(planLines)")
        XCTAssertTrue(planLines.contains { $0.contains("(tier refresh not selected)") })
        let planned = try XCTUnwrap(kinds(under: "[plan] profile", in: planLines))
        XCTAssertFalse(planned.contains("ea-results"))
        XCTAssertFalse(planned.contains("patch-device-failures"))
    }

    /// A collect that does not inject `refreshSOFA` must not reach sofafeed.macadmins.io under
    /// XCTest: the default returns at once and creates nothing, where the real refresh would
    /// create `sofa/` before fetching.
    func testTheDefaultSOFARefreshDoesNothingUnderXCTest() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-SOFADefault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (snapshot, warnings) = await ReportEngine.defaultSOFARefresh(dir)
        XCTAssertTrue(snapshot.rows.isEmpty)
        XCTAssertTrue(warnings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("sofa").path))
    }

    func testWithoutAPlatformProfileTheMatrixIsUnchanged() {
        XCTAssertEqual(
            ReportEngine.collectCommandMatrix(profile: "ws", staleDays: 30).map(\.args),
            ReportEngine.collectCommandMatrix(
                profile: "ws", platformProfile: "ws", staleDays: 30).map(\.args))
    }

    func testOnlyThePlatformKindsTakeThePlatformProfile() {
        let matrix = ReportEngine.collectCommandMatrix(
            profile: "ws", platformProfile: "ws-API", staleDays: 30)
        XCTAssertFalse(matrix.filter { ReportEngine.platformOnlyKinds.contains($0.kind) }.isEmpty)
        for (args, kind) in matrix {
            let expected = ReportEngine.platformOnlyKinds.contains(kind) ? "ws-API" : "ws"
            XCTAssertEqual(Array(args.prefix(2)), ["-p", expected], kind)
        }
    }

    func testAnUnavailablePlatformSkipsOnlyThePlatformKinds() {
        let reason = EnvironmentProfiles.noPlatformReason
        var planInputs = inputs()
        planInputs.platformUnavailable = reason
        let plan = ReportEngine.planCollect(
            commands: matrix, inputs: planInputs, lastRun: { _ in nil })
        XCTAssertFalse(plan.filter { ReportEngine.platformOnlyKinds.contains($0.kind) }.isEmpty)
        for item in plan {
            if ReportEngine.platformOnlyKinds.contains(item.kind) {
                XCTAssertEqual(item.skip, .platformUnavailable(reason), item.kind)
            } else {
                XCTAssertNotEqual(item.skip, .platformUnavailable(reason), item.kind)
            }
        }
        let lines = ReportEngine.collectPlanLines(profile: "ws", plan: plan, deviceScan: .due)
        XCTAssertTrue(
            lines.contains { $0.contains("sources (\(reason))") }, "\(lines)")
    }

    // MARK: - Enrollment safety net

    /// The ADE list, the prestage scope and the instances it walks run whenever `computers` is
    /// planned, so all of them land on the same day; only their cadence gives way.
    func testTheSafetyNetSourcesArePhasedWithComputers() {
        let recent = now.addingTimeInterval(-3_600)
        func plan(computersDue: Bool, skipList: Set<String> = []) -> [ReportEngine.PlannedKind] {
            ReportEngine.planCollect(
                commands: matrix, inputs: inputs(tiers: [.inventory], collectSkip: skipList),
                lastRun: { kind in kind == "computers" && computersDue ? nil : recent })
        }
        let phased = [ReportEngine.enrollmentInstancesKind, ReportEngine.adeDevicesKind,
                      ReportEngine.prestageScopeKind]
        for kind in phased {
            XCTAssertNil(skip(kind, in: plan(computersDue: true)), kind)
            XCTAssertEqual(skip(kind, in: plan(computersDue: false))?.isNotDue, true, kind)
        }
        XCTAssertEqual(skip(ReportEngine.prestageScopeKind,
                            in: plan(computersDue: true, skipList: [ReportEngine.prestageScopeKind])),
                       .collectSkip, "only the cadence gives way")
        XCTAssertEqual(skip("sso-settings", in: plan(computersDue: true))?.isNotDue, true)
    }

    /// The walk reads the instances snapshot this run saves, so `slowLast` never puts it first.
    func testTheADEListStaysAfterTheInstancesWhenEitherIsSlow() {
        let planned = ReportEngine.planCollect(
            commands: matrix, inputs: inputs(tiers: [.inventory], force: true),
            lastRun: { _ in nil })
        func order(_ durations: [String: Int]) -> [String] {
            ReportEngine.slowLast(planned, lastDuration: { durations[$0] }).map(\.kind)
                .filter { [ReportEngine.enrollmentInstancesKind,
                           ReportEngine.adeDevicesKind].contains($0) }
        }
        let expected = [ReportEngine.enrollmentInstancesKind, ReportEngine.adeDevicesKind]
        XCTAssertEqual(order([:]), expected)
        XCTAssertEqual(order([ReportEngine.enrollmentInstancesKind: 600]), expected)
        XCTAssertEqual(order([ReportEngine.enrollmentInstancesKind: 900,
                              ReportEngine.adeDevicesKind: 300]), expected)
        XCTAssertEqual(order([ReportEngine.adeDevicesKind: 300]), expected)
    }

    /// Turning the instances off turns the ADE list off with it.
    func testTheADEListFollowsTheInstancesInCollectSkip() {
        XCTAssertTrue(ReportEngine.collectSkipKinds([ReportEngine.enrollmentInstancesKind])
            .contains(ReportEngine.adeDevicesKind))
        XCTAssertEqual(ReportEngine.sourceSides[ReportEngine.adeDevicesKind], .mac)
        XCTAssertEqual(ReportEngine.sourceSides[ReportEngine.prestageScopeKind], .mac)
        XCTAssertEqual(ReportEngine.callTimeout(for: ReportEngine.adeDevicesKind,
                                                kindTimeout: 3_600), 3_600)
        XCTAssertEqual(ReportEngine.callTimeout(for: ReportEngine.prestageScopeKind,
                                                kindTimeout: 3_600), 180)
    }

    // MARK: - Restricted software

    /// A Mac-only server-state source: quiet, short, inventory-tier, off on a mobile-only fleet.
    func testTheRestrictedSoftwareCountFollowsTheServerStateRules() {
        let kind = ReportEngine.restrictedSoftwareKind
        XCTAssertEqual(kind, "restricted-software")
        XCTAssertTrue(ReportEngine.serverStateKinds.contains(kind))
        XCTAssertEqual(ReportEngine.sourceSides[kind], .mac)
        XCTAssertEqual(CollectionTier.tier(forReport: kind), .inventory)
        XCTAssertEqual(ReportEngine.minimumJamfCLI[kind], "1.38.0")
        XCTAssertEqual(ReportEngine.callTimeout(for: kind, kindTimeout: 3_600), 180)
        var planInputs = inputs(tiers: [.inventory], force: true)
        XCTAssertNil(skip(kind, in: ReportEngine.planCollect(
            commands: matrix, inputs: planInputs, lastRun: { _ in nil })))
        planInputs.skippedSides = [.mac]
        XCTAssertEqual(skip(kind, in: ReportEngine.planCollect(
            commands: matrix, inputs: planInputs, lastRun: { _ in nil })), .noDevices(.mac))
        XCTAssertEqual(matrix.first { $0.kind == kind }?.args,
                       ["-p", profile, "pro", "classic-restricted-software", "list",
                        "--output", "json"])
    }
}

private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in self.lock.lock(); defer { self.lock.unlock() }; self.lines.append(line.text) }
    }
    var texts: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
