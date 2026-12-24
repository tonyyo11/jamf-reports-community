import ArgumentParser
import Foundation
import XCTest
@testable import JamfReports

/// The included CLI's 2.11 product rules: the commands that call a Jamf Pro API refuse another
/// product's profile with one reason, before anything is created in its workspace. `run()`
/// ends a refusal with `CLIRun.fail`, which exits the process, so these call the `refusal`
/// each command passes to it.
final class CLIProductGuardTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let protect = "protect-only"
    private let school = "school-ws"
    private let pro = "pro-ws"
    private let schoolProtect = "school-protect-ws"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cli-guard-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaces, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        ProfileAuthMethod.invalidateCache()
        try workspace(protect, config: "jamf_cli:\n  profile: \(protect)\n")
        try workspace(pro, config: "jamf_cli:\n  profile: \(pro)\n")
        try workspace(schoolProtect, config: "school_cli:\n  enabled: true\n"
            + "protect:\n  enabled: true\n  profile: school-protect-login\n")
        try workspace(school, config: """
            school_cli:
              enabled: true
              profile: \(school)
            html:
              with_workbook: true

            """)
    }

    override func tearDownWithError() throws {
        ProfileAuthMethod.invalidateCache()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func workspace(_ slug: String, config: String) throws {
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: slug))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try config.write(
            to: dir.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func automation(_ slug: String) throws -> URL {
        try XCTUnwrap(ProfileService.workspaceURL(for: slug)).appendingPathComponent("automation")
    }

    // MARK: - collect, backup, device

    func testCollectRefusesAProtectProfileBeforeAnyRunRecord() throws {
        try ProductGuardSeed.seed(profile: protect, product: "protect", in: root)
        let refusal = try XCTUnwrap(Collect.refusal(
            profile: protect, config: try routingConfig(profile: protect)))
        XCTAssertTrue(refusal.contains("'\(protect)' is a Jamf Protect profile"), refusal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try automation(protect).path),
                       "a refusal must leave no Run History record")
    }

    func testCollectDoesNotRefuseAJamfProOrSchoolWorkspace() throws {
        try ProductGuardSeed.seed(profile: pro, product: "pro", in: root)
        XCTAssertNil(Collect.refusal(profile: pro, config: try routingConfig(profile: pro)))
        XCTAssertNil(Collect.refusal(
            profile: school, config: try routingConfig(profile: school)))
    }

    func testBackupAndDeviceRefuseAProtectProfile() async throws {
        try ProductGuardSeed.seed(profile: protect, product: "protect", in: root)
        let backup = try XCTUnwrap(try Backup.refusal(profile: protect))
        XCTAssertTrue(backup.hasPrefix("Backup is a Jamf Pro command; '\(protect)' is"), backup)
        let device = await Device.refusal(profile: protect)
        XCTAssertTrue(try XCTUnwrap(device).hasPrefix("Device lookup is a Jamf Pro command"))
    }

    func testBackupAndDeviceLetAJamfProProfileThrough() async throws {
        try ProductGuardSeed.seed(profile: pro, product: "pro", in: root)
        XCTAssertNil(try Backup.refusal(profile: pro))
        let device = await Device.refusal(profile: pro)
        XCTAssertNil(device)
    }

    /// The School reason comes from config.yaml, so it holds where jamf-cli is not installed
    /// (no resolvable auth method), instead of "jamf-cli not found".
    func testBackupRefusesAJamfSchoolWorkspaceWithoutJamfCLI() throws {
        XCTAssertEqual(
            try Backup.refusal(profile: school), CollectRouter.schoolBackupReason(profile: school))
    }

    /// With a Protect profile, `backup` takes a School workspace and backs up Protect alone.
    func testBackupTakesAJamfSchoolWorkspaceWithProtect() throws {
        XCTAssertNil(try Backup.refusal(profile: schoolProtect))
    }

    // MARK: - undecodable config.yaml

    private func writeBroken(_ slug: String) throws {
        try workspace(slug, config: "school_cli:\n  enabled: true\nthresholds: not-a-mapping\n")
    }

    func testBackupAndSchedulesAddFailOnAnUndecodableConfig() throws {
        let broken = "school-broken"
        try writeBroken(broken)
        XCTAssertThrowsError(try routingConfig(profile: broken))
        XCTAssertThrowsError(try Backup.refusal(profile: broken))
        XCTAssertThrowsError(try Schedules.Add.record(
            name: "x", profile: broken, allProfiles: false, exclude: nil,
            mode: "snapshot-only", cadence: "Daily 06:20", tiers: nil, disabled: false)) {
            XCTAssertTrue("\($0)".contains("config.yaml does not decode"), "\($0)")
            XCTAssertTrue("\($0)".contains("`jamf-reports check --profile \(broken)`"), "\($0)")
        }
        // A schedule of no command reads no routing config.
        XCTAssertNoThrow(try Schedules.Add.record(
            name: "x", profile: broken, allProfiles: false, exclude: nil,
            mode: "jamf-cli-only", cadence: "Daily 06:20", tiers: nil, disabled: false))
    }

    func testCollectPreparedFailsOnAnUndecodableConfig() async throws {
        let broken = "school-broken-2"
        try writeBroken(broken)
        do {
            _ = try await Collect.prepared(profile: broken)
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue("\(error)".contains("config.yaml does not decode"), "\(error)")
            XCTAssertTrue("\(error)".contains("`jamf-reports check --profile \(broken)`"), "\(error)")
        }
    }

    /// `fileExists` follows a link, so a dangling config.yaml link read as no file and routed
    /// as Jamf Pro. Every reader that routes on it now fails closed.
    func testADanglingConfigLinkFailsInsteadOfRoutingAsJamfPro() async throws {
        let slug = "dangling-ws"
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: slug))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: dir.appendingPathComponent("config.yaml").path,
            withDestinationPath: root.appendingPathComponent("gone.yaml").path)
        XCTAssertThrowsError(try routingConfig(profile: slug))
        XCTAssertNotNil(ProBackup.readConfig(profile: slug).failure)
        let device = await Device.refusal(profile: slug)
        XCTAssertTrue(device?.contains("config.yaml is a link") == true, device ?? "nil")
        XCTAssertNil(try routingConfig(profile: "no-such-ws"), "a missing file still collects")
    }

    /// `device`'s Pro-command gate reads config.yaml with `try?`; the command fails an
    /// undecodable file first, as `collect` and `backup` do.
    func testDeviceRefusesAnUndecodableConfig() async throws {
        let broken = "school-broken-3"
        try writeBroken(broken)
        let refusal = await Device.refusal(profile: broken)
        XCTAssertTrue(refusal?.contains("config.yaml does not decode") == true, refusal ?? "nil")
        XCTAssertTrue(
            refusal?.hasSuffix("Run `jamf-reports check --profile \(broken)` for what to fix.")
                == true, refusal ?? "nil")
    }

    /// The GUI's Pro commands refuse an undecodable file with its decode error. `backup` alone
    /// passes `allowingUnreadable` (#347), and then still refuses a profile jamf-cli reports as
    /// School, through `resolved`.
    func testTheProGateRefusesAnUndecodableConfigAndBackupsStillRefusesASchoolLogin() async throws {
        let broken = "school-broken-5"
        try writeBroken(broken)
        let resolved = try ProductGuardSeed.seed(profile: broken, product: "school", in: root)
        let gate = await CLIBridge.refusesProCommand(
            profile: broken, operation: "Health audit", onLine: nil, resolved: { _ in resolved })
        XCTAssertTrue(gate?.contains("config.yaml could not be parsed") == true, gate ?? "nil")
        let backup = await CLIBridge.refusesProCommand(
            profile: broken, operation: "Backup", onLine: nil, allowingUnreadable: true,
            resolved: { _ in resolved })
        XCTAssertNotNil(backup, "a School login is no Jamf Pro answer: the refusal stands")
    }

    /// The auto-remediation and catch-up collects run no collect on an undecodable config.yaml.
    func testRemediationAndCatchUpSkipAnUndecodableConfig() async throws {
        let broken = "school-broken-4"
        try writeBroken(broken)
        let calls = ProductGuardLines()
        let remediated = await WorkspaceStore.remediateOne(
            profile: broken, tiers: [.refresh], collect: { profile, _, _ in
                calls.add(.init(timestamp: Date(), level: .info, text: profile))
            })
        XCTAssertFalse(remediated)
        let refused = await WorkspaceStore.catchUpOne(broken) { profile, _ in
            calls.add(.init(timestamp: Date(), level: .info, text: profile))
        }
        XCTAssertFalse(refused)
        XCTAssertEqual(calls.all, [], "no collect ran")
    }

    /// `fail` and the thrown refusals print the decode error, which can quote a config value.
    func testUndecodableConfigTextIsRedacted() {
        struct Quoting: Error, CustomStringConvertible {
            var description: String { "bad line: client_secret: hunter2hunter2hunter2" }
        }
        let text = CLIRun.undecodableConfigText(Quoting())
        XCTAssertTrue(text.contains("config.yaml does not decode"), text)
        XCTAssertFalse(text.contains("hunter2hunter2hunter2"), text)
    }

    /// Every refusal of a command that names a profile ends with the same pointer, once; `check`
    /// itself prints the plain text.
    func testTheConfigRefusalEndsWithOnePointerToCheck() {
        struct Plain: Error {}
        let plain = CLIRun.undecodableConfigText(Plain())
        let text = CLIRun.undecodableConfigRefusal(Plain(), profile: "p")
        XCTAssertEqual(
            text, plain + ". Run `jamf-reports check --profile p` for what to fix.")
        XCTAssertEqual(text.components(separatedBy: "jamf-reports check").count, 2, text)
    }

    /// The pointer is pasted into a shell: a name with a space, a quote, a `$` or a leading dash
    /// is quoted as `ProfileName.profileOption` quotes it, so the line runs the profile it names.
    func testThePointerToCheckQuotesAProfileNameForTheShell() {
        struct Plain: Error {}
        let plain = CLIRun.undecodableConfigText(Plain())
        for (name, option) in [
            ("Acme Labs", "--profile 'Acme Labs'"), ("it's", #"--profile 'it'\''s'"#),
            ("$HOME", "--profile '$HOME'"), ("-lead", "--profile=-lead"),
        ] {
            let text = CLIRun.undecodableConfigRefusal(Plain(), profile: name)
            XCTAssertEqual(text, plain + ". Run `jamf-reports check \(option)` for what to fix.")
        }
    }

    /// An error thrown out of `run()` (a collect's rethrow, for one) prints
    /// through `CLIRun.end`, redacted, with ArgumentParser's exit code.
    func testAnErrorThrownOutOfRunIsRedactedWithItsCode() throws {
        struct Quoting: Error, CustomStringConvertible {
            var description: String { "bad line: client_secret: hunter2hunter2hunter2" }
        }
        let thrown = try XCTUnwrap(CLIRun.failure(for: Quoting()))
        XCTAssertEqual(thrown.code, 1)
        XCTAssertFalse(thrown.text.contains("hunter2hunter2hunter2"), thrown.text)
        XCTAssertTrue(thrown.text.contains("bad line"), thrown.text)
        XCTAssertEqual(CLIRun.failure(for: ValidationError("x"))?.code, 64)
        let partial = try XCTUnwrap(CLIRun.failure(for: ExitCode(7)))
        XCTAssertEqual(partial.code, 7)
        XCTAssertEqual(partial.text, "")
        XCTAssertNil(CLIRun.failure(for: CleanExit.helpRequest()), "help prints as before")
    }

    // MARK: - html and generate

    func testHtmlRefusesAJamfSchoolWorkspace() throws {
        let schoolConfig = try XCTUnwrap(try routingConfig(profile: school))
        let refusal = try XCTUnwrap(Html.refusal(config: schoolConfig, profile: school))
        XCTAssertTrue(refusal.contains("jamf-reports generate"), refusal)
        let proConfig = try XCTUnwrap(try routingConfig(profile: pro))
        XCTAssertNil(Html.refusal(config: proConfig, profile: pro))
    }

    /// The School workbook, whatever the template, and no HTML beside it although
    /// `html.with_workbook` is on.
    func testGenerateOnAJamfSchoolWorkspaceWritesTheSchoolWorkbookOnly() async throws {
        // The default folder: --output under the temp directory is a refused sensitive path.
        try TestFixtures.saveEmptyList(
            "school-ibeacons", in: XCTUnwrap(ProfileService.workspaceURL(for: school))
                .appendingPathComponent("jamf-cli-data"))
        let cmd = try Generate.parse(["--profile", school, "--template", "executive"])
        try await cmd.run()
        let reports = try XCTUnwrap(ProfileService.workspaceURL(for: school))
            .appendingPathComponent("Generated Reports")
        let files = try FileManager.default.contentsOfDirectory(atPath: reports.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".xlsx") }.count, 1, "\(files)")
        XCTAssertTrue(files.filter { $0.hasSuffix(".html") }.isEmpty, "\(files)")
    }

    // MARK: - schedules

    func testSchedulesListPrintsTheEffectiveMode() throws {
        func record(_ mode: String) throws -> ScheduleRecord {
            try JSONDecoder().decode(
                ScheduleRecord.self,
                from: Data(#"{"label":"l","mode":"\#(mode)"}"#.utf8))
        }
        XCTAssertEqual(Schedules.List.effectiveMode(of: try record("csv-assisted")),
                       "jamf-cli-full (was csv-assisted)")
        XCTAssertEqual(Schedules.List.effectiveMode(of: try record("backup")), "backup")
        XCTAssertEqual(Schedules.List.effectiveMode(of: try record("from-the-future")),
                       "from-the-future")
    }

    /// The same first-run rule as `collect`: a School login with no workspace yet may be
    /// scheduled, another product's login may not.
    func testSchedulesAddTakesAFirstSchoolRunButNotAnotherProductsLogin() throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        try ProductGuardSeed.seed(profile: "fresh-protect", product: "protect", in: root)
        func add(_ profile: String) throws -> ScheduleRecord {
            try Schedules.Add.record(
                name: "x", profile: profile, allProfiles: false, exclude: nil,
                mode: "jamf-cli-full", cadence: "Daily 06:20", tiers: nil, disabled: false)
        }
        XCTAssertNoThrow(try add("fresh-school"))
        XCTAssertThrowsError(try add("fresh-protect"))
    }

    func testSchedulesAddRefusesBackupForAJamfSchoolWorkspace() throws {
        func add(_ mode: String, all: Bool = false) throws -> ScheduleRecord {
            try Schedules.Add.record(
                name: "x", profile: school, allProfiles: all, exclude: nil,
                mode: mode, cadence: "Daily 06:20", tiers: nil, disabled: false)
        }
        // The same rule and words as the `backup` command.
        let backupRefusal = try Backup.refusal(profile: school)
        XCTAssertThrowsError(try add("backup")) {
            XCTAssertEqual("\($0)", backupRefusal)
        }
        // School collects and generates; an all-profiles schedule skips per profile at run time.
        XCTAssertNoThrow(try add("snapshot-only"))
        XCTAssertNoThrow(try add("backup", all: true))
    }
}
