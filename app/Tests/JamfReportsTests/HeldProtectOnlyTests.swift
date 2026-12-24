import XCTest
import os
@testable import JamfReports

/// A Protect-only workspace whose Protect login waits for a Confirm on this Mac. No run uses the
/// login, so each run is refused; it still has to say why, with advice that helps, and what the
/// app shows of the workspace is what this Mac accepted it as, never a Jamf Pro one.
final class HeldProtectOnlyTests: XCTestCase {

    private let profile = "heldprotect"
    private var root: URL!
    private var configURL: URL { root.appendingPathComponent("\(profile)/config.yaml") }

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-heldprotect-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try write()
        _ = SharedConfigPin.check(profile: profile, origin: .person)
        XCTAssertEqual(try pin().product, "protect_only", "set up: accepted as Protect-only")
        XCTAssertEqual(
            try pin().unconfirmed, [SharedConfigPin.Key.protectProfile.rawValue],
            "set up: its login waits")
    }

    private func write(shared: Bool = true, extra: String = "") throws {
        try """
        shared_workspace:
          enabled: \(shared)
        profiles:
          protect: \(profile)
        \(extra)
        """.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private func pin() throws -> SharedConfigPin {
        try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: AppSupport.directory()))
    }

    private func pinURL() throws -> URL {
        try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: AppSupport.directory()))
    }

    private func damageTheRecord() throws {
        try Data("not a pin".utf8).write(to: try pinURL())
    }

    /// A report reads no Jamf Pro snapshot for it, as its workbook does not.
    func testItsReportsAreProtectOnlyWhileItsLoginWaits() {
        XCTAssertTrue(EnvironmentProfiles.showsProtectOnlyReport(workspace: profile))
    }

    private func environment() -> EnvironmentProfiles {
        EnvironmentProfiles.read(workspace: profile)
    }

    private func runTheSchedule() async throws -> String {
        let schedule = Schedule(
            name: "held", profile: profile, schedule: "manual", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: nil, multiTarget: nil, tiers: nil,
            excludedProfiles: nil)
        let outcome = await runSchedule(schedule, verbose: false)
        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertTrue(outcome.endsRetries)
        let run = try XCTUnwrap(RunHistoryService.list(profile: profile).first)
        return try String(contentsOf: run.logURL, encoding: .utf8)
    }

    private var openCodes: [AttentionCode] { AttentionLog.openItems(profile: profile).map(\.code) }

    // MARK: - The scheduled run

    func testAScheduledRunWithAnUnreadableRecordSaysSoAndListsIt() async throws {
        try damageTheRecord()
        let log = try await runTheSchedule()
        XCTAssertTrue(log.contains("[warn] \(profile): this Mac cannot read its record"), log)
        XCTAssertTrue(
            log.contains("skipped for '\(profile)': profiles.protect is not confirmed: this Mac "
                + "cannot read its record"), log)
        XCTAssertTrue(log.contains("Confirm it there and the schedule runs again."), log)
        XCTAssertFalse(log.contains("was changed"), "nothing is known to have changed: \(log)")
        XCTAssertFalse(log.contains("Exclude this profile"), log)
        XCTAssertEqual(openCodes, [.sharedConfigPinUnreadable])
    }

    /// The record reads again and the login still waits: the run says that, and the item goes.
    func testAScheduledRunWithALoginThatWaitsAsksForTheConfirmAndClearsTheOldItem() async throws {
        let good = try Data(contentsOf: try pinURL())
        try damageTheRecord()
        _ = try await runTheSchedule()
        XCTAssertEqual(openCodes, [.sharedConfigPinUnreadable])

        try good.write(to: try pinURL())
        let log = try await runTheSchedule()
        XCTAssertTrue(log.contains("profiles.protect in the shared config.yaml is not confirmed on this Mac"), log)
        XCTAssertTrue(log.contains("Confirm it there and the schedule runs again."), log)
        XCTAssertFalse(log.contains("Exclude this profile"), log)
        XCTAssertEqual(openCodes, [])
    }

    // MARK: - A collect in the app

    func testACollectSaysTheRecordCannotBeReadBeforeItIsRefused() async throws {
        try damageTheRecord()
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let attention = AttentionLog(profile: profile, usesAppRecord: false)
        let workspace = try WorkspaceID(validating: profile)
        let config = try ConfigLoader.load(from: configURL)
        do {
            try await AttentionLog.$current.withValue(attention) {
                try await CollectRouter.run(
                    workspace: workspace, config: config, now: .testNoon,
                    protectCollect: { _, _, _, _ in XCTFail("no send"); return [] },
                    resolved: { _ in nil },
                    gate: { _, _, _, _, _, _ in
                        XCTFail("no gate")
                        return .stop(.alreadyCollected)
                    },
                    onLine: { line in lines.withLock { $0.append(line.text) } })
            }
            XCTFail("expected a refusal")
        } catch ReportEngineError.protectNotConfirmed(let reason) {
            XCTAssertTrue(reason.contains("this Mac cannot read its record"), reason)
        }
        let said = lines.withLock { $0 }
        let first = try XCTUnwrap(said.first)
        XCTAssertTrue(first.hasPrefix("[warn] \(profile): this Mac cannot read"), "\(said)")
        guard case .raised? = attention.changes[.sharedConfigPinUnreadable]
        else { return XCTFail("\(attention.changes)") }
    }

    /// The app's hourly collect stands down before a run record opens: the item is its only word.
    /// It is written once, not every hour, and goes when the record reads again.
    func testAnAutomaticCollectThatStandsDownListsTheUnreadableRecordOnce() throws {
        let automation = root.appendingPathComponent("\(profile)/automation")
        try FileManager.default.createDirectory(at: automation, withIntermediateDirectories: true)
        let good = try Data(contentsOf: try pinURL())
        let config = try ConfigLoader.load(from: configURL)
        func standDown() -> Bool {
            WorkspaceStore.refusedBeforeAutomaticCollect(profile: profile, config: config)
        }
        try damageTheRecord()
        XCTAssertTrue(standDown())
        XCTAssertEqual(openCodes, [.sharedConfigPinUnreadable])
        let record = automation.appendingPathComponent(
            "\(WorkspaceStore.appCollectRunLabel)_status.json")
        let written = try Data(contentsOf: record)
        XCTAssertTrue(standDown())
        XCTAssertEqual(try Data(contentsOf: record), written, "nothing new, nothing written")

        try good.write(to: try pinURL())
        XCTAssertTrue(standDown(), "the login still waits")
        XCTAssertEqual(openCodes, [])
    }

    // MARK: - The CLI's reports

    /// The check runs before the run's own attention log opens, so it keeps its item itself, and a
    /// record that is gone from a workspace that is no longer shared takes the item with it.
    func testACLIReportListsTheUnreadableRecordAndClearsItOnceTheRecordIsGone() throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("\(profile)/automation"),
            withIntermediateDirectories: true)
        _ = try CLIRun.loadProfile(profile)
        XCTAssertEqual(openCodes, [])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                atPath: root.appendingPathComponent("\(profile)/automation").path),
            [], "a report with nothing to say writes no status file")

        try damageTheRecord()
        _ = try CLIRun.loadProfile(profile)
        XCTAssertEqual(openCodes, [.sharedConfigPinUnreadable])

        try FileManager.default.removeItem(at: try pinURL())
        try write(shared: false)
        _ = try CLIRun.loadProfile(profile)
        XCTAssertEqual(openCodes, [])
    }

    /// `collect` is refused before its run's own log opens, so the refusal says it.
    func testACLICollectListsTheUnreadableRecordWhenItIsRefused() throws {
        // The status file goes where earlier runs of the workspace left theirs.
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("\(profile)/automation"),
            withIntermediateDirectories: true)
        let config = try ConfigLoader.load(from: configURL)
        XCTAssertNotNil(Collect.refusalBeforeWorkspace(profile: profile, config: config))
        XCTAssertEqual(openCodes, [], "the login waits, and the record reads")
        try damageTheRecord()
        XCTAssertNotNil(Collect.refusalBeforeWorkspace(profile: profile, config: config))
        XCTAssertEqual(openCodes, [.sharedConfigPinUnreadable])
    }

    // MARK: - What the app shows and reports

    /// A first look that could not be saved is still what this Mac accepted: until it is saved the
    /// workspace is shown as the Protect-only one it was seen as.
    func testAFirstLookThatCouldNotBeSavedStillMakesItProtectOnly() throws {
        let locked = root.appendingPathComponent(".locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        chmod(locked.path, 0o500)
        addTeardownBlock { chmod(locked.path, 0o700) }
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: locked.path), "the folder stayed writable")
        XCTAssertFalse(SharedConfigPin.runsAsProtectOnly(profile: profile, appSupport: locked))
        _ = SharedConfigPin.check(profile: profile, appSupport: locked, origin: .person)
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: locked), "not saved")
        XCTAssertTrue(SharedConfigPin.runsAsProtectOnly(profile: profile, appSupport: locked))
    }

    private func assertShownAsProtectOnly(_ why: String) async throws {
        let environment = environment()
        XCTAssertTrue(environment.isProtectOnly, why)
        XCTAssertFalse(environment.isConfirmedProtectOnly(workspace: profile), "\(why): no send")
        XCTAssertTrue(environment.showsProtectOnly(workspace: profile), why)
        XCTAssertNil(WorkspaceConfigRead.readEnvironment(profile: profile).profiles.jamfPro, why)
        XCTAssertEqual(
            RefreshCoordinator.probeKind(for: .refresh, profile: profile), "protect-overview", why)
        XCTAssertTrue(ProfileAuthMethod.skipsProAuthProbe(profile: profile), why)

        let data = root.appendingPathComponent("\(profile)/jamf-cli-data", isDirectory: true)
        let kind = data.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: kind, withIntermediateDirectories: true)
        try Data(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#.utf8)
            .write(to: kind.appendingPathComponent("protect-overview.json"))
        let out = root.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
        try await ReportEngine(
            config: try ConfigLoader.load(from: configURL), dataDir: data,
            workspace: try WorkspaceID(validating: profile))
            .generate(outputURL: out, locateJamfCLI: { nil })
        XCTAssertEqual(try SheetsSettingsTests.tabs(of: out), ["Cover", "Protect Overview"], why)
    }

    /// The other readers of the same answer: Data Sources and its switches, and Config Doctor.
    /// `protect-computers` is always collected in a Protect-only workspace, an add-on elsewhere.
    private func assertItsSettingsAreReadAsProtectOnly(_ why: String) throws {
        let yaml = """
            profiles:
              protect: \(profile)
            jamf_cli:
              collect_skip: [protect-computers]
            sheets:
              skip: [Fleet Overview]
            """
        let config = try ConfigLoader.loadFromString(yaml)
        let rows = ConfigDoctorService.valueRows(
            config, raw: try ConfigLoader.rawMapping(fromYAML: yaml), workspace: nil,
            profile: profile)
        XCTAssertTrue(rows.contains { $0.title == "sheets.skip" }, "\(why): not one of its tabs")
        XCTAssertTrue(rows.contains { $0.detail.contains("is always collected") }, "\(why)")
        let plan = CollectSourcesPlanAssembly.build(
            profile: profile, config: config, installedVersion: nil, skipExpensive: false,
            authResolver: { _ in nil }, advisoryCauses: { _ in [:] }, fleetState: { .unknown }
        ).plan
        XCTAssertTrue(plan.protectOnly, why)
        XCTAssertFalse(plan.sources.contains { $0.kind == "overview" }, why)
        XCTAssertThrowsError(try CollectSkipConfigWriter.setCollecting(
            "protect-computers", false, profile: profile)) {
            guard case CollectSkipConfigWriter.WriteError.coreSource = $0
            else { return XCTFail("\(why): \($0)") }
        }
    }

    @MainActor
    private static func assertTheAuditSweepLeavesAlone(_ profile: String, _ why: String) async {
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        XCTAssertTrue(store.canRefreshAutomatically(profileSlug: profile), "the sweep gets there")
        let asked = OSAllocatedUnfairLock(initialState: 0)
        await store.autoRefreshAuditIfStale(audit: { _ in asked.withLock { $0 += 1 }; return 0 })
        XCTAssertEqual(asked.withLock { $0 }, 0, why)
    }

    func testAHeldLoginDoesNotTurnTheWorkspaceIntoAJamfProOne() async throws {
        try await assertShownAsProtectOnly("a login that waits")
        try assertItsSettingsAreReadAsProtectOnly("a login that waits")
        await Self.assertTheAuditSweepLeavesAlone(profile, "a login that waits")
    }

    /// The product follows the shared file while the record cannot be read (decided 2026-12-20).
    func testAnUnreadableRecordDoesNotTurnTheWorkspaceIntoAJamfProOne() async throws {
        try damageTheRecord()
        try await assertShownAsProtectOnly("an unreadable record")
        try assertItsSettingsAreReadAsProtectOnly("an unreadable record")
        await Self.assertTheAuditSweepLeavesAlone(profile, "an unreadable record")
        let refusal = try XCTUnwrap(CollectRouter.runRefusal(
            profile: profile, operation: "Collect", config: try ConfigLoader.load(from: configURL)))
        XCTAssertTrue(refusal.contains("this Mac cannot read its record"), refusal)
    }

    /// A record from before products were kept takes the product from the file as another Mac wrote
    /// it. Its own Protect login says what this Mac had: none, or an add-on's beside Jamf Pro.
    func testAPeersEditDoesNotHideAJamfProWorkspaceWhoseRecordHoldsNoProduct() throws {
        for login in ["", "corp-protect"] {
            var older = try pin()
            older.protectProfile = login
            older.product = ""
            older.unconfirmed = []
            older.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.product.rawValue }
            try SharedConfigPin.save(older, profile: profile, appSupport: AppSupport.directory())
            _ = SharedConfigPin.check(profile: profile)
            XCTAssertEqual(try pin().product, "protect_only", "\(login): taken from the file")
            XCTAssertTrue(environment().isProtectOnly, login)
            XCTAssertFalse(environment().showsProtectOnly(workspace: profile), login)
            XCTAssertEqual(
                WorkspaceConfigRead.readEnvironment(profile: profile).profiles.jamfPro, profile,
                login)
        }
    }

    /// A workspace this Mac accepted as Jamf Pro is one until its product is confirmed.
    func testAJamfProWorkspaceAPeerMadeProtectOnlyIsNotShownAsOne() throws {
        try FileManager.default.removeItem(at: try pinURL())
        try "shared_workspace:\n  enabled: true\nprofiles:\n  jamf_pro: \(profile)\n".write(
            to: configURL, atomically: true, encoding: .utf8)
        _ = SharedConfigPin.check(profile: profile, origin: .person)
        try write()
        XCTAssertFalse(environment().showsProtectOnly(workspace: profile))
        XCTAssertEqual(
            WorkspaceConfigRead.readEnvironment(profile: profile).profiles.jamfPro, profile)
    }
}
