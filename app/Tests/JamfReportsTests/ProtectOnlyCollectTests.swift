import XCTest
@testable import JamfReports

/// A `profiles:` block with only `protect` is a workspace that collects Protect, writes a
/// daily summary, and still refuses every Jamf Pro command.
final class ProtectOnlyCollectTests: XCTestCase {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private struct Boom: Error {}

    private let ws = "protectws"
    private var config: ReportConfig {
        get throws { try ConfigLoader.loadFromString("profiles:\n  protect: \(ws)\n") }
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProtectOnly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(ws, isDirectory: true),
            withIntermediateDirectories: true)
        try "profiles:\n  protect: \(ws)\n".write(
            to: root.appendingPathComponent(ws).appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    private func run(
        landed: Int = 1, throwing: Bool = false, calls: Box, lines: Box? = nil,
        gate: @escaping CollectRouter.Gate = CollectRouter.realGate
    ) async throws {
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: ws), config: try config, now: .testNoon,
            proCollect: { _, _, _, _, _, _, _ in calls.add("pro"); return .collected },
            schoolCollect: { _, _, _, _, _, _, _ in calls.add("school") },
            protectCollect: { profile, dataDir, _, _ in
                calls.add("protect \(profile)")
                if throwing { throw Boom() }
                return landed > 0 ? ["protect-alerts"] : []
            },
            resolved: { _ in nil }, gate: gate, onLine: { lines?.add($0.text) })
    }

    private func summary() throws -> [String: Any] {
        let dir = try WorkspacePaths.summariesDir(for: ws)
        let day = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let data = try Data(contentsOf: dir.appendingPathComponent("summary_\(day).json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testProtectOnlyCollectsProtectAndWritesASummary() async throws {
        _ = try makeRoot()
        let calls = Box(), lines = Box()
        try await run(calls: calls, lines: lines)
        XCTAssertEqual(calls.all, ["protect \(ws)"])
        XCTAssertTrue(lines.all.contains { $0.contains("routing \(ws) → Jamf Protect collect") })
        let obj = try summary()
        XCTAssertEqual(obj["totalDevices"] as? Int, 0)
        XCTAssertEqual(obj["source"] as? String, "jamf-cli")
        XCTAssertNil(obj["mobileDeviceCount"])
        XCTAssertNil(obj["mobile"])
        XCTAssertNil(obj["fileVaultPct"])
        XCTAssertEqual((obj["collectionSources"] as? [String: String])?["protect-alerts"], "live")
    }

    func testASecondFullCollectTheSameDayIsStoppedByTheDayGuard() async throws {
        _ = try makeRoot()
        let calls = Box()
        try await run(calls: calls)
        try await run(calls: calls)
        XCTAssertEqual(calls.all, ["protect \(ws)"])
    }

    func testAThrowingProtectCollectFailsTheRun() async throws {
        _ = try makeRoot()
        do {
            try await run(throwing: true, calls: Box())
            XCTFail("expected a throw")
        } catch is Boom {}
    }

    func testNoLandedSourceIsADeadRunWithNoSummary() async throws {
        _ = try makeRoot()
        do {
            try await run(landed: 0, calls: Box())
            XCTFail("expected collectDead")
        } catch let error as ReportEngineError {
            guard case .collectDead = error else { return XCTFail("got \(error)") }
        }
        XCTAssertThrowsError(try summary())
    }

    // MARK: - The cause of a dead run (the router reads it back from the state store)

    private func protectKinds() -> [String] {
        ReportEngine.protectCommandMatrix(profile: ws).map(\.kind)
    }

    /// Runs the real Protect collect against `stub`, through the router, and returns the cause of
    /// the dead verdict it throws (nil when it did not throw one).
    private func deadCause(
        stub: URL, skip: [String] = []
    ) async throws -> ReportEngine.DeadRunCause? {
        let yaml = "profiles:\n  protect: \(ws)\n"
            + (skip.isEmpty ? "" : "jamf_cli:\n  collect_skip: [\(skip.joined(separator: ", "))]\n")
        do {
            try await CollectRouter.run(
                workspace: WorkspaceID(validating: ws),
                config: try ConfigLoader.loadFromString(yaml), now: .testNoon,
                proCollect: { _, _, _, _, _, _, _ in .collected },
                schoolCollect: { _, _, _, _, _, _, _ in },
                protectCollect: { profile, dataDir, skip, onLine in
                    try await ReportEngine.protectCollect(
                        profile: profile, dataDir: dataDir, collectSkip: skip,
                        locateJamfCLI: { stub }, readVersion: { _ in "1.38.0" },
                        now: .testNoon, onLine: onLine)
                },
                resolved: { _ in nil }, gate: CollectRouter.realGate, onLine: { _ in })
            return nil
        } catch ReportEngineError.collectDead(_, _, let cause) {
            return cause
        }
    }

    private func installStub(_ root: URL, exit: Int, stderr: String? = nil) throws -> URL {
        let url = root.appendingPathComponent("stub-cli")
        let line = stderr.map { "echo '\($0)' >&2\n" } ?? ""
        try "#!/bin/sh\n\(line)exit \(exit)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// UNCAPTURED fixture: exit 3 is the contract for a rejected sign-in; jamf-cli's text for a
    /// rejected Protect login is not captured.
    func testAProtectLoginRejectedOnEveryCallNamesTheCredentials() async throws {
        let root = try makeRoot()
        let cause = try await deadCause(stub: try installStub(root, exit: 3))
        XCTAssertEqual(cause, .credentialsRejected)
    }

    /// A failure record that cannot be written leaves its kind out of the store; the verdict
    /// still counts what the run saw, so one unreachable call keeps the outage.
    func testAFailureThatCannotBeRecordedStillCountsInTheVerdict() async throws {
        let root = try makeRoot()
        let unrecorded = try XCTUnwrap(protectKinds().first)
        // The store refuses to write where a folder stands.
        try FileManager.default.createDirectory(
            at: try WorkspacePaths.stateDir(for: ws)
                .appendingPathComponent("\(unrecorded).fail"),
            withIntermediateDirectories: true)
        let url = root.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        case " $* " in
          *" protect overview "*) echo 'dial tcp: lookup protect.example: no such host' >&2 ;;
        esac
        exit 3

        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)

        let cause = try await deadCause(stub: url)

        XCTAssertEqual(cause, .outage)
    }

    /// An answer that is not JSON is no rejection, beside calls that were.
    func testAnUnreadableProtectAnswerKeepsTheOutage() async throws {
        let root = try makeRoot()
        let url = root.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        case " $* " in
          *" protect overview "*) printf 'not json'; exit 0 ;;
        esac
        exit 3

        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)

        let cause = try await deadCause(stub: url)

        XCTAssertEqual(cause, .outage)
    }

    func testAProtectCollectThatCouldNotConnectIsStillAnOutage() async throws {
        let root = try makeRoot()
        let stub = try installStub(
            root, exit: 3, stderr: "dial tcp: lookup protect.example: no such host")
        let cause = try await deadCause(stub: stub)
        XCTAssertEqual(cause, .outage)
    }

    func testAProtectCollectWhoseCallsFailedForAnotherReasonIsAnOutage() async throws {
        let root = try makeRoot()
        let cause = try await deadCause(stub: try installStub(root, exit: 1))
        XCTAssertEqual(cause, .outage)
    }

    /// A kind not attempted this run keeps an old record: it is not part of this verdict.
    func testAnOldRecordOfAKindThatDidNotRunDoesNotChangeTheVerdict() async throws {
        let root = try makeRoot()
        let kinds = protectKinds()
        let skipped = try XCTUnwrap(kinds.first)
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: ws))
        store.record(
            .failed(exitCode: 1), report: skipped,
            at: Date.testNoon.addingTimeInterval(-86_400))
        let cause = try await deadCause(stub: try installStub(root, exit: 3), skip: [skipped])
        XCTAssertEqual(cause, .credentialsRejected)
    }

    /// Every call that ran has to be a bare rejection: a landed kind (even signature or
    /// installer metadata) proves the login works, and a launch failure or an outage is not a
    /// rejection.
    func testTheVerdictNeedsEveryAnswerToBeARejection() {
        let rejected = ReportEngine.CollectOutcome(
            kind: "protect-alerts", exitCode: 3, cause: .other)
        func cause(
            _ attempts: [ReportEngine.CollectOutcome], landed: [String] = []
        ) -> ReportEngine.DeadRunCause {
            ReportEngine.protectDeadRunCause(attempts: attempts, landed: landed)
        }

        XCTAssertEqual(cause([rejected]), .credentialsRejected)
        XCTAssertEqual(
            cause([rejected], landed: [ReportEngine.protectSignatureVersionsKind]), .outage)
        XCTAssertEqual(cause([]), .outage)
        for other in [
            ReportEngine.CollectOutcome(
                kind: "protect-overview", exitCode: ReportEngine.launchFailureExitCode),
            ReportEngine.CollectOutcome(
                kind: "protect-overview", exitCode: 3, cause: .serverUnreachable),
        ] {
            XCTAssertEqual(cause([rejected, other]), .outage)
        }
    }

    /// A Protect-only run that every call fails for want of permission names that, as a School
    /// or Jamf Pro run does: the dead verdict goes through `deadRunCause`.
    func testAProtectCollectRefusedOnEveryCallForPermissionNamesThePermission() async throws {
        let root = try makeRoot()
        let cause = try await deadCause(stub: try installStub(root, exit: 5))
        XCTAssertEqual(cause, .noPermission)
    }

    func testASummaryThatCountedMacsIsNotReplaced() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProtectOnlySummary-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let day = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let file = dir.appendingPathComponent("summary_\(day).json")
        let counted = DailySummary(
            date: day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli")
        XCTAssertTrue(ReportEngine.writeSummaryFile(counted, to: file, onLine: nil))
        let environment = EnvironmentProfiles.resolve(config: try config, workspace: ws)
        let outcome = ReportEngine.finalizeEnvironmentSummary(
            summariesDir: dir, dataDir: dir, environment: environment,
            workspace: try WorkspaceID(validating: ws), landed: [.protect: ["protect-alerts"]],
            day: .testNoon, scopeKeys: nil, onLine: { _ in })
        XCTAssertEqual(outcome, .wrote)
        let data = try Data(contentsOf: file)
        let kept = try SummaryJSONParser.decode(data)
        XCTAssertEqual(kept.totalDevices, 5)
        XCTAssertEqual(kept.products, ["protect"])
    }

    func testProCommandsRefuseAProtectOnlyEnvironment() async throws {
        let config = try config
        let sentence = "'\(ws)' holds only a Jamf Protect profile; "
        XCTAssertEqual(
            CollectRouter.backupRefusal(profile: ws, config: config),
            sentence + "Backup needs Jamf Pro.")
        let audit = await CLIBridge.refusesProCommand(
            profile: ws, operation: "Audit", onLine: nil,
            environment: EnvironmentProfiles.resolve(config: config, workspace: ws),
            resolved: { _ in nil })
        XCTAssertEqual(audit, sentence + "Audit needs Jamf Pro.")
        XCTAssertThrowsError(try CLIBridge.backupProfile(
            for: ws, environment: EnvironmentProfiles.resolve(config: config, workspace: ws),
            onLine: { _ in }))
        XCTAssertNil(CollectRouter.runRefusal(profile: ws, operation: "Collect", config: config))
    }

    func testNoProAuthProbeForAProtectOnlyWorkspace() throws {
        _ = try makeRoot()
        XCTAssertTrue(ProfileAuthMethod.skipsProAuthProbe(profile: ws))
    }

    func testCLIDeviceLookupRefusesAProtectOnlyWorkspace() async throws {
        _ = try makeRoot()
        let refusal = await Device.refusal(profile: ws)
        XCTAssertEqual(refusal, "'\(ws)' holds only a Jamf Protect profile; "
            + "Device lookup needs Jamf Pro.")
    }

    private func backupSchedule(_ profile: String) -> Schedule {
        Schedule(
            name: "b", profile: profile, schedule: "Mon 07:00", cadence: "custom", mode: .backup,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.\(profile).b",
            multiTarget: nil, tiers: nil, excludedProfiles: nil)
    }

    /// A run record exists, is not marked refused, and no failure was recorded.
    private func assertPlainExitZeroRecord(in folder: URL) throws {
        let dir = folder.appendingPathComponent("automation")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix("_status.json") }
        XCTAssertFalse(files.isEmpty, "no run record")
        for file in files {
            let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains("refused"), text)
            XCTAssertTrue(text.contains("\"exit_code\":0") && text.contains("\"success\":true"), text)
        }
    }

    /// R13: a scheduled backup with nothing to back up is the #213 quiet skip, not a refusal.
    func testAScheduledBackupOfAProtectOnlyWorkspaceIsAQuietSkip() async throws {
        let root = try makeRoot()
        let outcome = await runSchedule(backupSchedule(ws), verbose: false)
        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertTrue(outcome.endsRetries)
        XCTAssertFalse(outcome.ranToEnd, "a skip never retires a legacy plist")
        XCTAssertTrue(outcome.notRetiredReason?.contains("refused or skipped") == true)
        let folder = root.appendingPathComponent(ws)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .contains("backups"))
        try assertPlainExitZeroRecord(in: folder)
    }

    func testAScheduledSchoolBackupIsStillAQuietSkip() async throws {
        let root = try makeRoot()
        try "school_cli:\n  enabled: true\n  profile: \(ws)\n".write(
            to: root.appendingPathComponent(ws).appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let outcome = await runSchedule(backupSchedule(ws), verbose: false)
        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertTrue(outcome.endsRetries)
        XCTAssertFalse(outcome.ranToEnd, "a skip never retires a legacy plist")
        XCTAssertTrue(outcome.notRetiredReason?.contains("refused or skipped") == true)
        try assertPlainExitZeroRecord(in: root.appendingPathComponent(ws))
    }

    /// With a Protect profile the scheduled School backup is no longer skipped: it reaches the
    /// bridge, which finds no jamf-cli in a test process and fails instead (2.12).
    func testAScheduledSchoolBackupWithProtectRunsTheBackup() async throws {
        let root = try makeRoot()
        let yaml = "school_cli:\n  enabled: true\n  profile: \(ws)\n"
            + "protect:\n  enabled: true\n  profile: p\n"
        try yaml.write(
            to: root.appendingPathComponent(ws).appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let outcome = await runSchedule(backupSchedule(ws), verbose: false)
        XCTAssertEqual(outcome.exitCode, 1, "the backup ran and found no jamf-cli")
    }

    /// Same store, same empty snapshots: a Jamf Pro workspace runs the sweep, a Protect-only
    /// one does not, so the Protect-only check alone is what stops it.
    @MainActor
    func testTheLaunchAuditSweepSkipsAProtectOnlyWorkspaceAndOnlyThat() async throws {
        let root = try makeRoot()
        let pro = root.appendingPathComponent("prows", isDirectory: true)
        try FileManager.default.createDirectory(at: pro, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: prows\n".write(
            to: pro.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        for (name, expectsAudit) in [("prows", true), (ws, false)] {
            let store = WorkspaceStore(demoMode: false)
            store.profile = name
            XCTAssertTrue(store.canRefreshAutomatically(profileSlug: name), name)
            let called = Box()
            await store.autoRefreshAuditIfStale(audit: { _ in called.add("audit"); return 0 })
            XCTAssertEqual(called.all.isEmpty, !expectsAudit, name)
        }
    }

    func testAnUnconfirmedProfilesProtectPinFailsTheRunWithoutCollecting() async throws {
        let root = try makeRoot()
        let name = "pinned\(Int.random(in: 1000...9999))"
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("config.yaml")
        func write(_ protect: String) throws {
            try "shared_workspace:\n  enabled: true\nprofiles:\n  protect: \(protect)\n"
                .write(to: file, atomically: true, encoding: .utf8)
        }
        try write("someone-elses")
        _ = SharedConfigPin.check(profile: name)
        try write(name)
        let calls = Box()
        do {
            try await CollectRouter.run(
                workspace: WorkspaceID(validating: name), config: try ConfigLoader.load(from: file),
                now: .testNoon,
                protectCollect: { profile, _, _, _ in calls.add(profile); return ["protect-alerts"] },
                resolved: { _ in nil }, onLine: { _ in })
            XCTFail("expected protectNotConfirmed")
        } catch let error as ReportEngineError {
            guard case .protectNotConfirmed = error else { return XCTFail("got \(error)") }
        }
        XCTAssertTrue(calls.all.isEmpty)
    }

    // MARK: - Retention sweep runs in the router

    private func retentionConfigText(_ extra: String) -> String {
        extra + "retention:\n  enabled: true\n  mode: archive\n  snapshot_keep_days: 365\n"
    }

    private func marker(_ root: URL) -> URL {
        root.appendingPathComponent(ws).appendingPathComponent(".retention-last")
    }

    private func routeWith(
        _ text: String, root: URL, gate: @escaping CollectRouter.Gate = CollectRouter.realGate
    ) async throws {
        let file = root.appendingPathComponent(ws).appendingPathComponent("config.yaml")
        try text.write(to: file, atomically: true, encoding: .utf8)
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: ws), config: try ConfigLoader.load(from: file),
            now: .testNoon,
            schoolCollect: { _, _, _, _, _, _, _ in },
            protectCollect: { _, _, _, _ in ["protect-alerts"] },
            resolved: { _ in nil }, gate: gate, onLine: { _ in })
    }

    func testAProtectOnlyRunSweepsRetention() async throws {
        let root = try makeRoot()
        try await routeWith(retentionConfigText("profiles:\n  protect: \(ws)\n"), root: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker(root).path))
    }

    func testASchoolRunSweepsRetention() async throws {
        let root = try makeRoot()
        try await routeWith(
            retentionConfigText("school_cli:\n  enabled: true\n  profile: \(ws)\n"), root: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker(root).path))
    }

    func testAGateStopSweepsNothing() async throws {
        let root = try makeRoot()
        try await routeWith(
            retentionConfigText("profiles:\n  protect: \(ws)\n"), root: root,
            gate: { _, _, _, _, _, _ in .stop(.alreadyCollected) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker(root).path))
    }

    func testAGateStopOfAProtectOnlyRunLogsNoJamfProSkip() async throws {
        _ = try makeRoot()
        let lines = Box()
        try await run(calls: Box(), lines: lines, gate: { _, _, _, _, _, _ in .stop(.alreadyCollected) })
        XCTAssertFalse(lines.all.contains { $0.contains("Jamf Pro") }, "\(lines.all)")
    }

    // MARK: - Unconfirmed Protect-only on a pinned workspace

    /// A shared workspace pinned as Jamf Pro whose file now says the workspace's own name is its
    /// Protect login: a peer's edit, not yet confirmed on this Mac. With `pinsProduct: false`
    /// the pin is one from before the product was pinned, so the file's shape is all there is
    /// to judge and only the Protect login's own Confirm stands between it and a run; the older
    /// tests below use that. With `true` the pin holds Jamf Pro and keeps it until `product` is
    /// confirmed too.
    private func unconfirmedProtectOnly(_ root: URL, pinsProduct: Bool = false) throws -> String {
        let name = "unconf\(Int.random(in: 1000...9999))"
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("config.yaml")
        try "shared_workspace:\n  enabled: true\nprofiles:\n  jamf_pro: \(name)\n"
            .write(to: file, atomically: true, encoding: .utf8)
        _ = SharedConfigPin.check(profile: name)
        if !pinsProduct {
            let support = AppSupport.directory()
            var pin = try XCTUnwrap(SharedConfigPin.load(profile: name, appSupport: support))
            pin.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.product.rawValue }
            pin.product = ""
            try SharedConfigPin.save(pin, profile: name, appSupport: support)
        }
        try "shared_workspace:\n  enabled: true\nprofiles:\n  protect: \(name)\n"
            .write(to: file, atomically: true, encoding: .utf8)
        return name
    }

    func testAnUnconfirmedProtectOnlyBlockDoesNotCountAsProtectOnly() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root)
        let environment = EnvironmentProfiles.read(workspace: name)
        XCTAssertTrue(environment.isProtectOnly)
        XCTAssertFalse(environment.isConfirmedProtectOnly(workspace: name))
        XCTAssertFalse(ProfileAuthMethod.skipsProAuthProbe(profile: name))
        try SharedConfigPin.confirm(profile: name, keys: [.protectProfile])
        XCTAssertTrue(environment.isConfirmedProtectOnly(workspace: name))
    }

    /// A refused run (not a quiet skip): the health reader holds the reason and it never retries.
    func testAnUnconfirmedProtectOnlyBlockIsARefusedScheduledBackup() async throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root)
        let outcome = await runSchedule(backupSchedule(name), verbose: false)
        XCTAssertTrue(outcome.endsRetries)
        let input = try XCTUnwrap(LaunchAgentService.healthInputs(
            schedules: [backupSchedule(name)], statusProfile: name).first)
        XCTAssertTrue(try XCTUnwrap(input.refusal).contains("awaiting confirmation"))
    }

    /// The refusal comes before the pin checkpoint, the claim and retention: the gate is never
    /// asked and no Protect collect runs.
    func testAnUnconfirmedProtectOnlyBlockIsRefusedBeforeTheGate() async throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root)
        let asked = Box(), calls = Box()
        do {
            try await CollectRouter.run(
                workspace: WorkspaceID(validating: name), config: try configAt(root, name),
                now: .testNoon,
                protectCollect: { profile, _, _, _ in calls.add(profile); return ["protect-alerts"] },
                resolved: { _ in nil },
                gate: { _, _, _, _, _, _ in asked.add("gate"); return .stop(.alreadyCollected) },
                onLine: { _ in })
            XCTFail("expected protectNotConfirmed")
        } catch let error as ReportEngineError {
            guard case .protectNotConfirmed = error else { return XCTFail("got \(error)") }
        }
        XCTAssertTrue(asked.all.isEmpty, "the gate was asked")
        XCTAssertTrue(calls.all.isEmpty)
    }

    /// A second Mac must be able to list the folder to confirm it; runs still need the Confirm.
    func testAnUnconfirmedProtectOnlyLoginIsListedButNotRunnableUntilConfirmed() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root)
        var login = JamfCLIProfile(name: name, url: "", schedules: 0, status: .idle)
        login.product = .protect
        XCTAssertEqual(
            ProfileService.droppingPairedProductProfiles([login], under: root).map(\.name), [name])
        XCTAssertEqual(
            ProfileService.runnableWorkspaces([login], excluding: [], under: root).map(\.name), [])
        try SharedConfigPin.confirm(profile: name, keys: [.protectProfile])
        XCTAssertEqual(
            ProfileService.runnableWorkspaces([login], excluding: [], under: root).map(\.name), [name])
    }

    // MARK: - The same edit against a pin that holds the product

    /// A peer turning a pinned Jamf Pro workspace into a Protect-only one changes nothing here
    /// until this Mac confirms `product`: the workspace keeps running as Jamf Pro and the Protect
    /// login waits for its own Confirm, so a Mac needs both for the Protect-only shape.
    func testAPinnedJamfProWorkspaceIsNotProtectOnlyUntilTheProductIsConfirmed() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root, pinsProduct: true)
        let held = EnvironmentProfiles.read(workspace: name)
        XCTAssertFalse(held.isProtectOnly)
        XCTAssertEqual(held.jamfPro, name)
        XCTAssertFalse(held.isConfirmedProtectOnly(workspace: name))
        XCTAssertFalse(ProfileAuthMethod.skipsProAuthProbe(profile: name))
        XCTAssertTrue(EnvironmentProfiles.read(workspace: name, pinned: false).isProtectOnly)
        try SharedConfigPin.confirm(profile: name, keys: [.protectProfile])
        let half = EnvironmentProfiles.read(workspace: name)
        XCTAssertFalse(half.isProtectOnly, "the Protect login alone does not change the product")
        XCTAssertEqual([half.jamfPro, half.protect], [name, name])
        try SharedConfigPin.confirm(profile: name, keys: [.product])
        let confirmed = EnvironmentProfiles.read(workspace: name)
        XCTAssertTrue(confirmed.isProtectOnly)
        XCTAssertTrue(confirmed.isConfirmedProtectOnly(workspace: name))
    }

    /// Not refused: the workspace is Jamf Pro on this Mac, so a scheduled backup runs as one.
    func testAPinnedJamfProWorkspaceIsNotARefusedScheduledBackup() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root, pinsProduct: true)
        XCTAssertNil(CollectRouter.scheduleRunRefusal(backupSchedule(name)))
        let input = try XCTUnwrap(LaunchAgentService.healthInputs(
            schedules: [backupSchedule(name)], statusProfile: name).first)
        XCTAssertNil(input.refusal)
    }

    /// The gate is asked, as for any Jamf Pro run, and the unconfirmed Protect login collects
    /// nothing.
    func testAPinnedJamfProWorkspaceAsksTheGateAndCollectsNoProtect() async throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root, pinsProduct: true)
        let asked = Box(), calls = Box()
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: name), config: try configAt(root, name),
            now: .testNoon,
            protectCollect: { profile, _, _, _ in calls.add(profile); return ["protect-alerts"] },
            resolved: { _ in nil },
            gate: { _, _, _, _, _, _ in asked.add("gate"); return .stop(.alreadyCollected) },
            onLine: { _ in })
        XCTAssertEqual(asked.all, ["gate"])
        XCTAssertTrue(calls.all.isEmpty)
    }

    /// A Mac must be able to list the folder to confirm it, a pinned Jamf Pro one included;
    /// runs follow the pinned product until both keys are confirmed.
    func testAPinnedJamfProWorkspaceIsListedButNotRunnableUntilBothAreConfirmed() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root, pinsProduct: true)
        var login = JamfCLIProfile(name: name, url: "", schedules: 0, status: .idle)
        login.product = .protect
        func listed() -> [String] {
            ProfileService.droppingPairedProductProfiles([login], under: root).map(\.name)
        }
        func runnable() -> [String] {
            ProfileService.runnableWorkspaces([login], excluding: [], under: root).map(\.name)
        }
        XCTAssertEqual(listed(), [name])
        XCTAssertEqual(runnable(), [])
        try SharedConfigPin.confirm(profile: name, keys: [.protectProfile])
        XCTAssertEqual(runnable(), [])
        try SharedConfigPin.confirm(profile: name, keys: [.product])
        XCTAssertEqual(runnable(), [name])
    }

    func testAPinnedJamfProWorkspaceIsNotRefusedAndAutomaticCollectsKeepRunning() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root, pinsProduct: true)
        let config = try configAt(root, name)
        XCTAssertNil(CollectRouter.runRefusal(
            profile: name, operation: "Collect", config: config, resolved: { _ in nil }))
        XCTAssertNil(CollectRouter.scheduleRunRefusal(snapshotSchedule(name)))
    }

    @MainActor
    func testAPinnedJamfProWorkspaceKeepsTheJamfProTabsUntilTheProductIsConfirmed() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root, pinsProduct: true)
        let store = WorkspaceStore(demoMode: false)
        store.profile = name
        store.refreshEnvironmentProducts()
        XCTAssertTrue(store.environmentProducts.has(.jamfPro))
        try SharedConfigPin.confirm(profile: name, keys: [.protectProfile])
        store.refreshEnvironmentProducts()
        XCTAssertFalse(store.environmentProducts.isProtectOnly)
        try SharedConfigPin.confirm(profile: name, keys: [.product])
        store.refreshEnvironmentProducts()
        XCTAssertTrue(store.environmentProducts.isProtectOnly)
        XCTAssertEqual(store.availableMetrics, TrendSeries.Metric.protectMetrics)
        XCTAssertEqual(RefreshCoordinator.probeKind(for: .refresh, profile: name), "protect-overview")
    }

    // MARK: - Product gates (S1, S3, S5, S7, S8)

    private func snapshotSchedule(_ profile: String) -> Schedule {
        var schedule = backupSchedule(profile)
        schedule.mode = .snapshotOnly
        return schedule
    }

    private func configAt(_ root: URL, _ name: String) throws -> ReportConfig {
        try ConfigLoader.load(from: root.appendingPathComponent(name).appendingPathComponent("config.yaml"))
    }

    /// S1: the router would throw after the run record opened and write no `.fail`, so the tick
    /// retried every hour; the pre-check takes the refused path instead.
    func testAnUnconfirmedProtectOnlyEditIsTheRefusedRunConvention() async throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root)
        let config = try configAt(root, name)
        let reason = try XCTUnwrap(CollectRouter.runRefusal(
            profile: name, operation: "Collect", config: config))
        XCTAssertTrue(reason.contains("awaiting confirmation"), reason)
        XCTAssertNotNil(CollectRouter.scheduleRunRefusal(snapshotSchedule(name)))
        let outcome = await runSchedule(snapshotSchedule(name), verbose: false)
        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertTrue(outcome.endsRetries, "no retry is due")
        let input = try XCTUnwrap(LaunchAgentService.healthInputs(
            schedules: [snapshotSchedule(name)], statusProfile: name).first)
        XCTAssertEqual(input.refusal, reason, "failing with the reason, not overdue")
        XCTAssertTrue(WorkspaceStore.refusedBeforeAutomaticCollect(profile: name, config: config))
        try SharedConfigPin.confirm(profile: name, keys: [.protectProfile])
        XCTAssertNil(CollectRouter.runRefusal(
            profile: name, operation: "Collect", config: config, resolved: { _ in nil }))
    }

    func testAConfirmedProtectOnlyLoginOfAnotherProductIsRefusedBeforeTheRun() throws {
        let root = try makeRoot()
        let config = try configAt(root, ws)
        let school = ProfileAuthMethod.Resolved(
            authMethod: "apikey", isTenantLevel: false, product: .school)
        XCTAssertNotNil(CollectRouter.runRefusal(
            profile: ws, operation: "Collect", config: config, resolved: { _ in school }))
        let protect = ProfileAuthMethod.Resolved(
            authMethod: "oauth2", isTenantLevel: false, product: .protect)
        XCTAssertNil(CollectRouter.runRefusal(
            profile: ws, operation: "Collect", config: config, resolved: { _ in protect }))
    }

    /// S3: a peer plants `<root>/<Name>/config.yaml` naming itself as the Protect login.
    func testAPlantedProtectOnlyFolderWaitsForAConfirmAndTheAddSheetPathDoesNot() throws {
        let root = try makeRoot()
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        let support = root.appendingPathComponent(".support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let planted = "planted"
        let folder = root.appendingPathComponent(planted, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "profiles:\n  protect: \(planted)\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertEqual(
            SharedConfigPin.check(profile: planted, appSupport: support).drifts.map(\.key),
            [.protectProfile])
        XCTAssertFalse(ProfileService.isProtectOnlyWorkspace(planted, root: root, appSupport: support))
        var login = JamfCLIProfile(name: planted, url: "", schedules: 0, status: .idle)
        login.product = .protect
        XCTAssertTrue(ProfileService.neverAWorkspace(login, under: root, appSupport: support))
        XCTAssertEqual(
            ProfileService.skippedReason(login, under: root, appSupport: support),
            "its Jamf Protect login is not confirmed on this Mac (Config Doctor)")
        try SharedConfigPin.confirm(profile: planted, keys: [.protectProfile], appSupport: support)
        XCTAssertTrue(ProfileService.isProtectOnlyWorkspace(planted, root: root, appSupport: support))

        try OnboardingFlow.createProtectOnlyEnvironment(login: "created", appSupport: support)
        XCTAssertTrue(ProfileService.isProtectOnlyWorkspace("created", root: root, appSupport: support))
        var created = JamfCLIProfile(name: "created", url: "", schedules: 0, status: .idle)
        created.product = .protect
        XCTAssertFalse(ProfileService.neverAWorkspace(created, under: root, appSupport: support))
    }

    /// An all-profiles run says why it leaves each profile out, a login that is no workspace too.
    func testARunSaysWhyItLeavesAProfileOut() throws {
        let root = try makeRoot()
        let support = root.appendingPathComponent(".support", isDirectory: true)
        func reason(_ status: JamfCLIProfile.Status, protect: Bool = false) -> String {
            var profile = JamfCLIProfile(name: "acme", url: "", schedules: 0, status: status)
            if protect { profile.product = .protect }
            return ProfileService.skippedReason(profile, under: root, appSupport: support)
        }
        XCTAssertEqual(reason(.error), "not usable")
        XCTAssertEqual(reason(.idle), "no workspace (add it from Data Sources)")
        XCTAssertEqual(
            reason(.idle, protect: true),
            "a Jamf Protect or Jamf Security Cloud login, not a workspace of its own")
    }

    /// A listing keeps a workspace this Mac pinned as Protect-only when a peer adds a Jamf Pro
    /// login to its config.yaml: the file's shape alone says Jamf Pro, and a Protect login that
    /// is not a Protect-only workspace is never listed, so the workspace would vanish from the
    /// app while every run still treats it as Protect-only.
    func testAListingKeepsAPinnedProtectOnlyWorkspaceAfterAPeerAddsAJamfProLogin() throws {
        let root = try makeRoot()
        // The sync tool's marker makes the folder shared, so a pin exists to hold the product.
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        let support = root.appendingPathComponent(".support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let name = "created"
        try OnboardingFlow.createProtectOnlyEnvironment(login: name, appSupport: support)
        XCTAssertEqual(
            SharedConfigPin.pinnedProduct(profile: name, appSupport: support), .protectOnly,
            "the pin holds the product this Mac created")
        try "profiles:\n  protect: \(name)\n  jamf_pro: \(name)\n".write(
            to: root.appendingPathComponent(name).appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        var login = JamfCLIProfile(name: name, url: "", schedules: 0, status: .idle)
        login.product = .protect

        XCTAssertTrue(ProfileService.isProtectOnlyWorkspace(
            name, root: root, appSupport: support, confirmedOnly: false))
        XCTAssertFalse(ProfileService.neverAWorkspace(
            login, under: root, appSupport: support, confirmedOnly: false))
        XCTAssertTrue(ProfileService.isProtectOnlyWorkspace(name, root: root, appSupport: support),
                      "and the confirmed check still follows the pin")
    }

    /// The same holds whatever a peer writes into the file: another Jamf Pro login or both MDM
    /// slots (the file refuses, so the pin is not applied to it), no Protect login at all, or a
    /// file that does not load. What this Mac pinned still lists the workspace; a run of it is
    /// refused or held as before, and a workspace with no pin is not kept.
    func testAListingKeepsAPinnedProtectOnlyWorkspaceWhateverAPeerWritesInItsConfig() throws {
        let name = "created"
        let edits = [
            "profiles:\n  protect: \(name)\n  jamf_pro: other\n",
            "profiles:\n  protect: \(name)\n  jamf_pro: \(name)\n  jamf_school: \(name)\n",
            "profiles:\n  jamf_pro: other\n",
            "output: \"not a mapping\"\n",
        ]
        for edit in edits {
            let (root, support) = try pinnedProtectOnlyRoot(name)
            try edit.write(
                to: root.appendingPathComponent(name).appendingPathComponent("config.yaml"),
                atomically: true, encoding: .utf8)
            var login = JamfCLIProfile(name: name, url: "", schedules: 0, status: .idle)
            login.product = .protect
            XCTAssertTrue(
                ProfileService.isProtectOnlyWorkspace(
                    name, root: root, appSupport: support, confirmedOnly: false), edit)
            XCTAssertFalse(
                ProfileService.neverAWorkspace(
                    login, under: root, appSupport: support, confirmedOnly: false), edit)
            XCTAssertFalse(
                ProfileService.isProtectOnlyWorkspace(name, root: root, appSupport: support),
                "a run does not treat it as Protect-only on a file that does not say so: \(edit)")
        }
    }

    /// A pinned Protect-only workspace whose config.yaml a peer then rewrote (another Jamf Pro
    /// login), under the app's own store, as the Add sheet and Config Doctor read it.
    private func peerEditedPinnedProtectOnly(_ name: String) throws -> JamfCLIProfile {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProtectOnlyListing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try OnboardingFlow.createProtectOnlyEnvironment(login: name)
        XCTAssertEqual(
            SharedConfigPin.pinnedProduct(profile: name, appSupport: AppSupport.directory()),
            .protectOnly)
        try "profiles:\n  protect: \(name)\n  jamf_pro: other\n".write(
            to: root.appendingPathComponent(name).appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        var login = JamfCLIProfile(name: name, url: "", schedules: 0, status: .idle)
        login.product = .protect
        return login
    }

    /// The Add sheet asks the listing's question, so a Protect login that is a listed workspace
    /// is not offered again as a login to add to the current workspace.
    func testTheAddSheetDoesNotOfferALoginAListedProtectOnlyWorkspaceOwns() throws {
        let login = try peerEditedPinnedProtectOnly("created")
        let rows = AddSheetPlan.unassigned(
            profiles: [login], workspaces: [], paired: [], unusable: [:])
        guard case .unavailable(let why)? = rows.first?.use else {
            return XCTFail("offered as \(String(describing: rows.first?.use))")
        }
        XCTAssertEqual(why, "This Jamf Protect login is an environment of its own.")
        let listed = AddSheetDiscovery.workspaceNames(
            listed: [login], under: ProfileService.workspacesRoot(), cliNames: [login.name])
        XCTAssertEqual(listed, ["created"], "the sheet counts it as a workspace, as the list does")

        // `load` cannot run under test (it needs the CLI's profile list), so its use of the filter
        // is read from the source.
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Services/AddSheetPlan.swift"),
            encoding: .utf8)
        let load = try XCTUnwrap(source.range(of: "static func load(currentWorkspace"))
        XCTAssertTrue(
            source[load.upperBound...].prefix(900).contains("workspaceNames(listed: listed"),
            "load asks the filter the test above drives")
    }

    /// Config Doctor does not say the app no longer lists a login the list keeps.
    func testDoctorDoesNotSayTheAppNoLongerListsAListedProtectOnlyWorkspace() throws {
        let login = try peerEditedPinnedProtectOnly("created")
        let config = try ConfigLoader.loadFromString(
            "protect:\n  enabled: true\n  profile: created\n")
        XCTAssertTrue(ConfigDoctorService.protectProfileFolderRows(
            profile: "prod", config: config, discovered: { [login] }).isEmpty)
    }

    func testAListingDoesNotKeepAProtectLoginThisMacNeverPinnedAsProtectOnly() throws {
        let root = try makeRoot()
        let support = root.appendingPathComponent(".support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try "profiles:\n  protect: \(ws)\n  jamf_pro: other\n".write(
            to: root.appendingPathComponent(ws).appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        XCTAssertFalse(ProfileService.isProtectOnlyWorkspace(
            ws, root: root, appSupport: support, confirmedOnly: false))
    }

    /// What this Mac pinned as Jamf Pro is not listed as Protect-only because a peer's file now
    /// names a Protect login: the listing asks the pin for Protect-only, not for any product.
    func testAListingDoesNotKeepAWorkspaceThisMacPinnedAsJamfPro() throws {
        let name = "pinned-pro"
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProtectOnlyPro-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(name, isDirectory: true)
        let support = root.appendingPathComponent(".support", isDirectory: true)
        for folder in [root.appendingPathComponent(".stfolder"), workspace, support] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let config = workspace.appendingPathComponent("config.yaml")
        try "profiles:\n  jamf_pro: \(name)\n".write(to: config, atomically: true, encoding: .utf8)
        _ = SharedConfigPin.check(profile: name, appSupport: support)
        XCTAssertEqual(SharedConfigPin.pinnedProduct(profile: name, appSupport: support), .jamfPro)
        try "profiles:\n  protect: \(name)\n  jamf_pro: other\n".write(
            to: config, atomically: true, encoding: .utf8)
        XCTAssertFalse(ProfileService.isProtectOnlyWorkspace(
            name, root: root, appSupport: support, confirmedOnly: false))
    }

    /// A shared root holding one Protect-only workspace this Mac created, so a pin holds its
    /// product.
    private func pinnedProtectOnlyRoot(_ name: String) throws -> (root: URL, support: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProtectOnlyPinned-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        let support = root.appendingPathComponent(".support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try OnboardingFlow.createProtectOnlyEnvironment(login: name, appSupport: support)
        XCTAssertEqual(
            SharedConfigPin.pinnedProduct(profile: name, appSupport: support), .protectOnly)
        return (root, support)
    }

    /// S5: the refusal comes from config.yaml, not from a `config list` probe.
    func testSchoolRefusesProCommandsFromConfigAloneAndBackupKeepsItsOwnSentence() async throws {
        for text in ["profiles:\n  jamf_school: \(ws)\n", "school_cli:\n  enabled: true\n  profile: \(ws)\n"] {
            let config = try ConfigLoader.loadFromString(text)
            let environment = EnvironmentProfiles.resolve(config: config, workspace: ws)
            let refusal = await CLIBridge.refusesProCommand(
                profile: ws, operation: "Audit", onLine: nil, environment: environment,
                resolved: { _ in nil })
            XCTAssertEqual(refusal, "Audit is a Jamf Pro command; '\(ws)' is a Jamf School workspace")
            XCTAssertEqual(
                CollectRouter.backupRefusal(profile: ws, config: config),
                CollectRouter.schoolBackupReason(profile: ws))
        }
    }

    /// S2: an unconfirmed Protect-only edit leaves this Mac showing the workspace as it was.
    @MainActor
    func testAnUnconfirmedProtectOnlyEditKeepsTheJamfProTabsAndConfirmedOneDropsThem() throws {
        let root = try makeRoot()
        let name = try unconfirmedProtectOnly(root)
        let store = WorkspaceStore(demoMode: false)
        store.profile = name
        store.refreshEnvironmentProducts()
        XCTAssertTrue(store.environmentProducts.has(.jamfPro))
        XCTAssertFalse(store.environmentProducts.isProtectOnly)
        try SharedConfigPin.confirm(profile: name, keys: [.protectProfile])
        store.refreshEnvironmentProducts()
        XCTAssertTrue(store.environmentProducts.isProtectOnly)
        XCTAssertEqual(store.availableMetrics, TrendSeries.Metric.protectMetrics)
        XCTAssertEqual(RefreshCoordinator.probeKind(for: .refresh, profile: name), "protect-overview")
    }

    /// S7: config.yaml unreadable and the login is Protect, so there is no Jamf Pro to show.
    @MainActor
    func testAnUnreadableConfigWithAProtectLoginIsProtectOnly() throws {
        let root = try makeRoot()
        let name = "noconfig"
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        let store = WorkspaceStore(demoMode: false)
        var login = JamfCLIProfile(name: name, url: "", schedules: 0, status: .idle)
        login.product = .protect
        store.profiles = [login]
        store.profile = name
        store.refreshEnvironmentProducts()
        XCTAssertTrue(store.environmentProducts.isProtectOnly)
        let resolved = ProfileAuthMethod.Resolved(
            authMethod: "oauth2", isTenantLevel: false, product: .protect)
        XCTAssertEqual(
            WorkspaceStore.expectedKinds(profile: name, jamfCLIVersion: "1.35.0", auth: resolved,
                                         protectPinAllows: { _, _ in true }), [])
    }

    /// S8
    @MainActor
    func testGenerateOffersNoJamfProTemplateOrAuditToAProtectOnlyEnvironment() {
        let state = GenerateSheetState()
        state.includeAudit = true
        state.noJamfPro = true
        XCTAssertEqual(state.offeredTemplates.map(\.identifier), ["custom"])
        XCTAssertEqual(state.selectedTemplateID, "custom")
        XCTAssertFalse(state.request().runsAudit)
    }

    /// A Jamf School workspace has no Jamf Pro product either; ReportsView sets both flags,
    /// school first, and the School template must survive the second (beta 2690).
    @MainActor
    func testGenerateOnASchoolWorkspaceKeepsTheSchoolTemplate() {
        let state = GenerateSheetState()
        state.schoolWorkspace = true
        state.noJamfPro = true
        XCTAssertEqual(state.offeredTemplates.map(\.identifier), [SchoolTemplate().identifier])
        XCTAssertEqual(state.selectedTemplateID, SchoolTemplate().identifier)
    }
}
