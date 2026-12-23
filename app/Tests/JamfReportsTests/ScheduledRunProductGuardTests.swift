import Foundation
import XCTest
@testable import JamfReports

/// A schedule on a profile of another product ends its retries, writes nothing in the
/// workspace and posts nothing, while an unresolved or Jamf Pro profile runs as before.
final class ScheduledRunProductGuardTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "protect-only"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sched-product-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile), withIntermediateDirectories: true)
        // A folder with a config.yaml is a workspace; only it gets a refused-run record.
        try "thresholds:\n  stale_device_days: 30\n".write(
            to: workspaces.appendingPathComponent("\(profile)/config.yaml"),
            atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        ProfileAuthMethod.invalidateCache()
    }

    override func tearDownWithError() throws {
        ProfileAuthMethod.invalidateCache()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func schedule(_ mode: Schedule.RunMode, profile: String? = nil) -> Schedule {
        Schedule(
            name: "guard", profile: profile ?? self.profile, schedule: "manual", cadence: "custom",
            mode: mode,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: nil, multiTarget: nil, tiers: nil, excludedProfiles: nil)
    }

    private var automation: URL {
        root.appendingPathComponent("Jamf-Reports/\(profile)/automation")
    }

    func testARefusedScheduleSucceedsEndsItsRetriesAndLeavesOneMarkedRecord() async throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        let modes: [Schedule.RunMode] = [.jamfCLIFull, .snapshotOnly, .backup]
        for mode in modes {
            let outcome = await runSchedule(schedule(mode), verbose: false)
            XCTAssertEqual(outcome.exitCode, 0, "\(mode)")
            XCTAssertTrue(outcome.endsRetries, "\(mode): the tick must not retry it")
            XCTAssertTrue(outcome.succeeded, "\(mode)")
            XCTAssertFalse(outcome.ranToEnd, "\(mode): a refusal never retires a legacy plist")
            XCTAssertTrue(outcome.notRetiredReason?.contains("refused") == true, "\(mode)")
        }
        let runs = RunHistoryService.list(profile: profile)
        XCTAssertEqual(runs.count, modes.count, "one Run History entry per refused run")
        for run in runs {
            XCTAssertEqual(run.exitCode, 0)
            XCTAssertEqual(run.status, .warn, "Run History must not read a refusal as OK")
            let text = try String(contentsOf: run.logURL, encoding: .utf8)
            XCTAssertTrue(text.contains("[skip] scheduled"), text)
            XCTAssertTrue(text.contains("Exclude this profile from the schedule"), text)
            XCTAssertFalse(text.contains("Confirm it there"), "nothing waits for a Confirm")
        }
        let statuses = try FileManager.default.contentsOfDirectory(atPath: automation.path)
            .filter { $0.hasSuffix("_status.json") }
        XCTAssertEqual(statuses.count, modes.count)
        for name in statuses {
            let data = try Data(contentsOf: automation.appendingPathComponent(name))
            let payload = try XCTUnwrap(
                JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(payload["refused"] as? Bool, true, name)
        }
        let stateDir = root.appendingPathComponent(
            "Jamf-Reports/\(profile)/jamf-cli-data/state").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir),
                       "a refused run is not a failed source: no .fail file")
    }

    func testARefusedRunInAFolderWithoutConfigWritesNothingInIt() async throws {
        let leftover = "protect-leftover"
        let folder = root.appendingPathComponent("Jamf-Reports/\(leftover)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ProductGuardSeed.seed(profile: leftover, product: "protect", in: root)
        var leftoverSchedule = schedule(.snapshotOnly)
        leftoverSchedule.profile = leftover
        let outcome = await runSchedule(leftoverSchedule, verbose: false)
        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testARefusedRunInAProfileWithNoWorkspaceCreatesNoFolder() async throws {
        let ghost = "protect-ghost"
        try ProductGuardSeed.seed(profile: ghost, product: "protect", in: root)
        var ghostSchedule = schedule(.snapshotOnly)
        ghostSchedule.profile = ghost
        let outcome = await runSchedule(ghostSchedule, verbose: false)
        XCTAssertEqual(outcome.exitCode, 0)
        let folder = root.appendingPathComponent("Jamf-Reports/\(ghost)").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder))
    }

    /// A run that cannot open its run log leaves nothing in Run History, so it raises a Needs
    /// attention item in the run's own status file, and the next run that records clears it.
    func testARunThatCannotWriteItsRunLogRaisesAnItemTheNextRecordedRunClears() async throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try WorkspacePaths.makeOwnerOnlySubfolder(["automation", "logs"], under: workspace)
        let logs = workspace.appendingPathComponent("automation/logs", isDirectory: true)
        func setMode(_ mode: Int16) throws {
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: mode)], ofItemAtPath: logs.path)
        }
        addTeardownBlock { try? setMode(0o700) }
        try setMode(0)
        _ = await runSchedule(schedule(.jamfCLIOnly), verbose: false)
        XCTAssertTrue(AttentionLog.openItems(profile: profile).contains { $0.code == .runLogNotWritten },
                      "\(AttentionLog.openItems(profile: profile))")

        try setMode(0o700)
        _ = await runSchedule(schedule(.jamfCLIOnly), verbose: false)
        XCTAssertFalse(AttentionLog.openItems(profile: profile).contains { $0.code == .runLogNotWritten })
    }

    func testAScheduleThatReadsOnlyTheCacheIsNotRefused() async throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        _ = await runSchedule(schedule(.jamfCLIOnly), verbose: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: automation.path),
                      "jamf-cli-only sends no command and still records its run")
    }

    func testRefusalIsTheSameRuleAsTheRouterAndSchedulesAdd() throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        XCTAssertNotNil(CollectRouter.runRefusal(
            profile: profile, operation: "Collect", config: nil))
        let school = try ConfigLoader.loadFromString(
            "school_cli:\n  enabled: true\n  profile: \(profile)\n")
        XCTAssertNil(CollectRouter.runRefusal(
            profile: profile, operation: "Collect", config: school),
                     "a School workspace is not a Pro run")
        XCTAssertThrowsError(try Schedules.Add.record(
            name: "x", profile: profile, allProfiles: false, exclude: nil,
            mode: "snapshot-only", cadence: "Daily 06:20", tiers: nil, disabled: false))
        XCTAssertNoThrow(try Schedules.Add.record(
            name: "x", profile: profile, allProfiles: true, exclude: nil,
            mode: "snapshot-only", cadence: "Daily 06:20", tiers: nil, disabled: false))
    }

    /// A School login nobody has collected has no config.yaml, so the first check lets it
    /// through, and the scheduled run creates the workspace and reads the config it wrote before
    /// it routes (as `collect` does). Another product's login with no config.yaml is still
    /// refused, in the shared gate and in the run itself.
    func testAFirstScheduledRunOfASchoolLoginIsNotRefusedButAnotherProductsIs() async throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        try ProductGuardSeed.seed(profile: "fresh-protect", product: "protect", in: root)
        XCTAssertNil(
            CollectRouter.scheduleRunRefusal(schedule(.jamfCLIFull, profile: "fresh-school")))
        XCTAssertNotNil(
            CollectRouter.scheduleRunRefusal(schedule(.jamfCLIFull, profile: "fresh-protect")))
        let school = await runSchedule(
            schedule(.jamfCLIFull, profile: "fresh-school"), verbose: false)
        XCTAssertFalse(school.notRetiredReason?.contains("refused") == true, "\(school)")
        let protect = await runSchedule(
            schedule(.jamfCLIFull, profile: "fresh-protect"), verbose: false)
        XCTAssertTrue(protect.notRetiredReason?.contains("refused") == true, "\(protect)")
    }

    private func runLog(of profile: String) throws -> String {
        let logs = root.appendingPathComponent("Jamf-Reports/\(profile)/automation/logs")
        return try FileManager.default.contentsOfDirectory(atPath: logs.path)
            .compactMap {
                try? String(contentsOf: logs.appendingPathComponent($0), encoding: .utf8)
            }
            .joined(separator: "\n")
    }

    /// The first run of a School login with no workspace creates it with a School config and
    /// routes as School; read as Jamf Pro it would fail "Collect is a Jamf Pro command" on every
    /// tick, with exit 1 and a retry.
    func testAFirstScheduledRunOfASchoolLoginCreatesItsWorkspaceAndRoutesItAsSchool() async throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        let config = root.appendingPathComponent("Jamf-Reports/fresh-school/config.yaml")
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        let outcome = await runSchedule(
            schedule(.jamfCLIFull, profile: "fresh-school"), verbose: false)
        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.contains("jamf_school"), text)
        let log = try runLog(of: "fresh-school")
        XCTAssertNotEqual(outcome.exitCode, 0, "no jamf-cli here, so the collect cannot succeed")
        XCTAssertFalse(outcome.notRetiredReason?.contains("refused") == true, "\(outcome)")
        XCTAssertFalse(log.contains("is a Jamf Pro command"), "\(outcome)\n\(log)")
        XCTAssertFalse(log.contains("[skip]"), "\(outcome)\n\(log)")
        XCTAssertTrue(log.contains("routing fresh-school → Jamf School collect"), log)
        // Tests have no jamf-cli, so the collect itself ends there, after the routing.
        XCTAssertTrue(log.contains("jamf-cli not found"), log)
    }

    /// A stored backup schedule for the same login is skipped as a School workspace, not run as
    /// `pro backup`; `schedules add` already refuses it.
    func testAFirstScheduledBackupOfASchoolLoginIsSkippedAsSchool() async throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        let outcome = await runSchedule(
            schedule(.backup, profile: "fresh-school"), verbose: false)
        XCTAssertEqual(outcome.exitCode, 0, "\(outcome)")
        XCTAssertFalse(outcome.ranToEnd)
        XCTAssertTrue(try runLog(of: "fresh-school").contains("Jamf School"), "\(outcome)")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: schoolConfig("fresh-school").path),
            "a run that does nothing makes no workspace config")
    }

    /// Below the version floor a run stops before it touches anything, a workspace included.
    func testAFirstScheduledRunBelowTheVersionFloorMakesNoWorkspace() async throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        let saved = JamfCLIInstaller.installedVersionProbe
        defer { JamfCLIInstaller.installedVersionProbe = saved }
        JamfCLIInstaller.installedVersionProbe = { "1.28.0" }
        let outcome = await runSchedule(
            schedule(.jamfCLIFull, profile: "fresh-school"), verbose: false)
        XCTAssertEqual(outcome.exitCode, 1, "\(outcome)")
        XCTAssertTrue(try runLog(of: "fresh-school").contains("below 1.29.0"), "\(outcome)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: schoolConfig("fresh-school").path))
    }

    private func schoolConfig(_ profile: String) -> URL {
        root.appendingPathComponent("Jamf-Reports/\(profile)/config.yaml")
    }

    /// Hands out its answers in order, then the last one again, and counts the asks.
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: [ProfileAuthMethod.Resolved?]
        private(set) var asks = 0
        init(_ answers: [ProfileAuthMethod.Resolved?]) { remaining = answers }
        func next() -> ProfileAuthMethod.Resolved? {
            lock.withLock {
                asks += 1
                return remaining.count > 1 ? remaining.removeFirst() : remaining.first ?? nil
            }
        }
    }

    /// `resolve` never caches an unknown, so one `config list` that failed is asked again once:
    /// a School login that was not told apart from Jamf Pro would run without its workspace.
    func testAnUnknownFirstProbeIsAskedOnceMoreBeforeTheLoginIsTakenForJamfPro() throws {
        let school = try XCTUnwrap(ProductGuardSeed.seed(
            profile: "fresh-school", product: "school", in: root))
        let pro = try XCTUnwrap(ProductGuardSeed.seed(
            profile: "fresh-pro", product: "pro", in: root))
        func expect(
            _ verdict: CollectRouter.UnpreparedSchoolCheck, asks: Int, _ profile: String,
            _ answers: [ProfileAuthMethod.Resolved?], _ message: String = "", line: UInt = #line
        ) {
            let given = Answers(answers)
            XCTAssertEqual(CollectRouter.unpreparedSchoolCheck(
                profile: profile, config: nil, resolved: { _ in given.next() }),
                verdict, message, line: line)
            XCTAssertEqual(given.asks, asks, message, line: line)
        }
        expect(.school, asks: 2, "fresh-school", [nil, school])
        expect(.school, asks: 1, "fresh-school", [school])
        expect(.jamfPro, asks: 1, "fresh-pro", [pro])
        expect(.unknown, asks: 2, "fresh-school", [nil], "both asks unknown: said so")
        let folder = root.appendingPathComponent("Jamf-Reports/fresh-school")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "thresholds:\n  stale_device_days: 30\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        expect(.notApplicable, asks: 0, "fresh-school", [school], "a config.yaml: nothing to ask")
    }

    /// A scheduled first run asks the product once (twice when the first ask is unknown) before it
    /// sets the workspace up, and hands that verdict to the refusal check, which must not ask
    /// again: an unknown verdict followed by a School answer on a later ask let the run through
    /// as Jamf Pro and it failed at that tick.
    func testTheRefusalCheckUsesTheVerdictItIsGivenAndDoesNotAskAgain() throws {
        let school = try XCTUnwrap(ProductGuardSeed.seed(
            profile: "fresh-school", product: "school", in: root))
        let known = Answers([])
        XCTAssertNil(CollectRouter.runRefusal(
            profile: "fresh-school", operation: "Scheduled collect run", config: nil,
            beforeWorkspaceSetup: true, schoolCheck: .school, resolved: { _ in known.next() }),
            "a School login the caller already told: the run creates its workspace")
        XCTAssertEqual(known.asks, 0, "the verdict was not asked for again")
        let unknown = Answers([school])
        XCTAssertNotNil(CollectRouter.runRefusal(
            profile: "fresh-school", operation: "Scheduled collect run", config: nil,
            beforeWorkspaceSetup: true, schoolCheck: .unknown, resolved: { _ in unknown.next() }),
            "an unknown verdict is not turned into School by a later ask: the Pro run is refused")
        XCTAssertEqual(unknown.asks, 1, "only the product gate asked")
    }

    /// The flag lets a School login through only when there is no config.yaml: a nil config
    /// for a file that failed to decode is not "no file", whatever the caller passes.
    func testTheWorkspaceSetupFlagNeverLetsAnUndecodableConfigThrough() throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        XCTAssertNil(CollectRouter.runRefusal(
            profile: "fresh-school", operation: "Collect", config: nil,
            beforeWorkspaceSetup: true), "no config.yaml: the run creates it")
        let folder = root.appendingPathComponent("Jamf-Reports/fresh-school")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "thresholds: [unclosed\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertNotNil(CollectRouter.runRefusal(
            profile: "fresh-school", operation: "Collect", config: nil,
            beforeWorkspaceSetup: true), "a config.yaml that does not decode")
    }
}

/// A refused schedule writes no status file, so it must not reach the dead-man switch.
final class ScheduledRunHealthProductGuardTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "protect-only"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sched-health-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        ProfileAuthMethod.invalidateCache()
    }

    override func tearDownWithError() throws {
        ProfileAuthMethod.invalidateCache()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func schedule(_ mode: Schedule.RunMode, multi: Bool = false) -> Schedule {
        Schedule(
            name: "guard-\(mode.rawValue)", profile: multi ? "" : profile, schedule: "Daily 06:20",
            cadence: "custom", mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.x.\(mode.rawValue)",
            multiTarget: multi ? MultiTarget(scope: .all) : nil, tiers: nil, excludedProfiles: nil)
    }

    func testARefusedScheduleIsFailingWithTheReasonNeverOverdue() throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        let schedules = [
            schedule(.jamfCLIFull), schedule(.snapshotOnly), schedule(.backup),
            schedule(.jamfCLIOnly), schedule(.snapshotOnly, multi: true)]
        let now = Date()
        let inputs = LaunchAgentService.healthInputs(
            schedules: schedules, statusProfile: nil, now: now)
        XCTAssertEqual(inputs.count, 5)
        XCTAssertEqual(inputs.map { $0.refusal != nil }, [true, true, true, false, false],
                       "a cache-only and an all-profiles schedule are not refused")
        // Two days on, with no status file anywhere: the old reading was overdue.
        let issues = AutomationHealth.evaluate(
            inputs: inputs, now: now.addingTimeInterval(86_400 * 2))
        let refused = issues.filter { $0.profile == profile && $0.reason != nil }
        XCTAssertEqual(refused.count, 3)
        XCTAssertTrue(refused.allSatisfy { $0.kind == .failing })
        XCTAssertTrue(refused.allSatisfy { $0.reason?.contains("'\(profile)' is a Jamf Protect profile") == true })
        XCTAssertTrue(issues.filter { $0.kind == .overdue }.allSatisfy { $0.reason == nil })
    }

    /// A refused run's record is exit 0, but it covers no fire: with the refusal gone the
    /// schedule reads overdue, and while it stands the reason shows.
    func testARefusedRecordNeitherSatisfiesAFireNorReadsAsSuccess() throws {
        let fm = FileManager.default
        let automation = root.appendingPathComponent("Jamf-Reports/\(profile)/automation")
        try fm.createDirectory(at: automation, withIntermediateDirectories: true)
        // After the workspace folder was created (a fire before it is never overdue), always.
        let now = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2099, month: 1, day: 5, hour: 12)))
        let finished = ISO8601DateFormatter().string(from: now.addingTimeInterval(-3_600))
        let sched = schedule(.snapshotOnly)
        let label = try XCTUnwrap(sched.launchAgentLabel)
        let status: [String: Any] = [
            "success": true, "exit_code": 0, "refused": true, "finished_at": finished]
        try JSONSerialization.data(withJSONObject: status)
            .write(to: automation.appendingPathComponent("\(label)_status.json"))

        for (refusal, expected) in [("nope", AutomationHealthIssue.Kind.failing), (nil, .overdue)] {
            let inputs = LaunchAgentService.healthInputs(
                schedules: [sched], statusProfile: nil, now: now, refusal: { _ in refusal })
            let input = try XCTUnwrap(inputs.first)
            XCTAssertNil(input.lastRunFinishedAt)
            XCTAssertNil(input.lastRunSuccess)
            let issues = AutomationHealth.evaluate(inputs: inputs, now: now)
            XCTAssertEqual(issues.first?.kind, expected)
            XCTAssertEqual(issues.first?.reason, refusal)
        }
    }

    func testAJamfProScheduleIsNotRefused() throws {
        try ProductGuardSeed.seed(profile: profile, product: "pro", in: root)
        XCTAssertNil(LaunchAgentService.healthInputs(
            schedules: [schedule(.jamfCLIFull)], statusProfile: nil).first?.refusal)
    }
}

/// A config.yaml that exists but does not decode cannot say which product the profile is, so
/// the run fails with the decode error instead of being read as Jamf Pro and refused.
final class ScheduledRunUndecodableConfigTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "school-broken"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sched-undecodable-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        ProfileAuthMethod.invalidateCache()
    }

    override func tearDownWithError() throws {
        ProfileAuthMethod.invalidateCache()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func schedule(_ mode: Schedule.RunMode) -> Schedule {
        Schedule(
            name: "broken", profile: profile, schedule: "manual", cadence: "custom", mode: mode,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: nil, multiTarget: nil, tiers: nil, excludedProfiles: nil)
    }

    private func writeConfig(_ yaml: String) throws {
        let url = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("config.yaml")
        try yaml.write(to: url, atomically: true, encoding: .utf8)
    }

    func testAnUndecodableConfigFailsTheRunInsteadOfRefusingItWithExitZero() async throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        try writeConfig("school_cli:\n  enabled: true\nthresholds: not-a-mapping\n")
        XCTAssertThrowsError(try ConfigLoader.load(from: try XCTUnwrap(
            ProfileService.workspaceURL(for: profile)).appendingPathComponent("config.yaml")))
        for mode in [Schedule.RunMode.jamfCLIFull, .snapshotOnly] {
            let outcome = await runSchedule(schedule(mode), verbose: false)
            XCTAssertEqual(outcome.exitCode, 1, "\(mode)")
            XCTAssertFalse(outcome.endsRetries, "\(mode): the tick must retry it")
        }
    }

    /// A config.yaml that is a link to nothing is a config.yaml that cannot load, not an absent
    /// one: the run fails with exit 1 and a record that says it is a link, as an undecodable
    /// file does, instead of routing as Jamf Pro on no file. (It has no readable notify block,
    /// so no card can go.)
    func testADanglingConfigLinkFailsTheRunWithARecord() async throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("config.yaml").path,
            withDestinationPath: root.appendingPathComponent("gone.yaml").path)
        for mode in [Schedule.RunMode.jamfCLIFull, .snapshotOnly] {
            let outcome = await runSchedule(schedule(mode), verbose: false)
            XCTAssertEqual(outcome.exitCode, 1, "\(mode)")
            XCTAssertFalse(outcome.endsRetries, "\(mode): the tick must retry it")
        }
        let logs = try WorkspacePaths.runHistoryDir(for: profile)
        let log = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: logs.path)
            .first { $0.hasSuffix(".log") })
        let text = try String(contentsOf: logs.appendingPathComponent(log), encoding: .utf8)
        XCTAssertTrue(text.contains("config.yaml is a link"), text)
        XCTAssertTrue(text.contains("replace the link with a copy of the file"), text)
        XCTAssertFalse(text.contains(root.path), "no path in the record")
    }

    /// Read as nil, a School profile would back up as Jamf Pro, so a backup fails like the
    /// other modes; a profile of another product is still refused once the file decodes.
    func testABackupFailsLikeTheOtherModes() async throws {
        try writeConfig("thresholds: not-a-mapping\n")
        let failed = await runSchedule(schedule(.backup), verbose: false)
        XCTAssertEqual(failed.exitCode, 1)
        XCTAssertFalse(failed.endsRetries, "the tick must retry it")
        let logs = try WorkspacePaths.runHistoryDir(for: profile)
        let log = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: logs.path)
            .first { $0.hasSuffix(".log") })
        let text = try String(contentsOf: logs.appendingPathComponent(log), encoding: .utf8)
        XCTAssertTrue(text.contains("config.yaml does not decode"), text)

        try writeConfig("jamf_cli:\n  profile: \(profile)\n")
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        let refused = await runSchedule(schedule(.backup), verbose: false)
        XCTAssertEqual(refused.exitCode, 0)
        XCTAssertTrue(refused.endsRetries)
    }

    /// A refusal gate: on a decode error it stands aside so the run's body fails with its
    /// record and card, instead of refusing against a config read as nil.
    func testScheduleRunRefusalStandsAsideForAnUndecodableConfig() throws {
        try writeConfig("school_cli:\n  enabled: true\nthresholds: not-a-mapping\n")
        XCTAssertNil(CollectRouter.scheduleRunRefusal(schedule(.snapshotOnly)))
    }

    func testTheFailureIsInRunHistoryWithTheDecodeError() async throws {
        try writeConfig("thresholds: not-a-mapping\n")
        _ = await runSchedule(schedule(.snapshotOnly), verbose: false)
        let logs = try WorkspacePaths.runHistoryDir(for: profile)
        let log = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: logs.path)
            .first { $0.hasSuffix(".log") })
        let text = try String(contentsOf: logs.appendingPathComponent(log), encoding: .utf8)
        XCTAssertTrue(text.contains("config.yaml does not decode"), text)
        XCTAssertTrue(text.contains("thresholds"), "the key path stays: \(text)")
    }

    /// notify lives in the file that failed to decode; its own failure card must still go out.
    func testTheFailureCardAndTheOverdueDigestStillReadTheNotifyBlock() async throws {
        WebhookCapture.start()
        addTeardownBlock { WebhookCapture.stop() }
        try writeConfig(
            "thresholds: not-a-mapping\nnotify:\n  enabled: true\n  provider: teams\n"
                + "  url: \"\(WebhookCapture.webhookURL)\"\n")
        let outcome = await runSchedule(schedule(.snapshotOnly), verbose: false)
        XCTAssertEqual(outcome.exitCode, 1)
        let posted = WebhookCapture.posted
        XCTAssertEqual(posted.count, 1, "one failure card")
        XCTAssertTrue(posted.first?.contains("Failed") == true, "\(posted)")

        let targets = notifyTargets(in: [profile]) { _ in false }
        XCTAssertEqual(targets.map(\.profile), [profile], "the digest reaches this workspace")
    }

    func testAnAbsentConfigStillRunsAsBefore() async throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        let outcome = await runSchedule(schedule(.snapshotOnly), verbose: false)
        XCTAssertEqual(outcome.exitCode, 0, "a Protect login with no config is still refused")
    }
}
