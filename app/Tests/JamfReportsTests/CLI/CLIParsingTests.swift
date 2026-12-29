import XCTest
import ArgumentParser
@testable import JamfReports

/// v2.4.0 CLI: dispatch routing + per-subcommand argument parsing.
final class CLIParsingTests: XCTestCase {

    func testKnownSubcommandRouting() {
        XCTAssertTrue(JamfReportsCLI.isKnownSubcommand("generate"))
        XCTAssertTrue(JamfReportsCLI.isKnownSubcommand("collect"))
        XCTAssertTrue(JamfReportsCLI.isKnownSubcommand("school-check"))
        // Retired: it wrote a `school_columns` block that nothing reads.
        XCTAssertFalse(JamfReportsCLI.isKnownSubcommand("school-scaffold"))
        XCTAssertTrue(JamfReportsCLI.isKnownSubcommand("--help"))
        // ArgumentParser's built-in `help` subcommand, as in `jamf-reports help generate`
        // (docs/wiki/07-Command-Line.md); before this it opened the app instead.
        XCTAssertTrue(JamfReportsCLI.isKnownSubcommand("help"))
        XCTAssertFalse(JamfReportsCLI.isKnownSubcommand("-NSDocumentRevisionsDebugMode"))
        // Not a subcommand, but `routesToCLI` still sends it to the CLI (below).
        XCTAssertFalse(JamfReportsCLI.isKnownSubcommand("/some/file.txt"))
    }

    /// #207 G31: any first argument that is not a flag goes to the CLI, so a removed or
    /// mistyped subcommand fails there instead of opening the app. Launch Services
    /// arguments start with `-` and still open it.
    func testEveryWordRoutesToTheCLIAndLaunchArgumentsDoNot() {
        for arg in ["school-scaffold", "genrate", "generate", "help", "--help", "-h", "--version"] {
            XCTAssertTrue(JamfReportsCLI.routesToCLI(arg), arg)
        }
        for arg in ["-psn_0_12345", "-NSDocumentRevisionsDebugMode", "-AppleLanguages"] {
            XCTAssertFalse(JamfReportsCLI.routesToCLI(arg), arg)
        }
        // Two dashes is never Launch Services: a mistyped `--word` fails in the CLI with 64.
        for arg in ["--foo", "--verison"] { XCTAssertTrue(JamfReportsCLI.routesToCLI(arg), arg) }
        // A bare path is a word too: the app declares no document types, so the CLI rejects it.
        XCTAssertTrue(JamfReportsCLI.routesToCLI("/some/file.txt"))
    }

    /// What the routed word then gets: ArgumentParser's error and a non-zero exit.
    func testARemovedSubcommandFailsInTheCLI() {
        XCTAssertThrowsError(try JamfReportsCLI.parseAsRoot(["school-scaffold"])) { error in
            XCTAssertNotEqual(JamfReportsCLI.exitCode(for: error), .success)
        }
    }

    func testAllThirteenSubcommandsRegistered() {
        XCTAssertEqual(JamfReportsCLI.subcommandNames.count, 13)
        XCTAssertEqual(JamfReportsCLI.configuration.subcommands.count, 13)
    }

    func testTierParsing() {
        XCTAssertEqual(try CLIRun.parseTiers("refresh,inventory").count, 2)
        XCTAssertEqual(try CLIRun.parseTiers(nil), Set(CollectionTier.allCases))
        XCTAssertEqual(try CLIRun.parseTiers(""), Set(CollectionTier.allCases))
        XCTAssertEqual(try CLIRun.parseTiers("refresh, scan"), [.refresh, .scan])
    }

    /// D13: a token that is not a tier is a usage error (exit 64), not a widened run.
    func testUnknownTierTokenIsAUsageError() throws {
        for csv in ["garbage", "refresh,bogus"] {
            XCTAssertThrowsError(try CLIRun.parseTiers(csv), csv) { error in
                XCTAssertTrue(error is ValidationError, csv)
                XCTAssertEqual(JamfReportsCLI.exitCode(for: error).rawValue, 64, csv)
            }
        }
        let cmd = try Collect.parse(["--profile", "dummy", "--tiers", "bogus"])
        XCTAssertThrowsError(try CLIRun.parseTiers(cmd.tiers))
    }

    /// D13: `--version` prints the version and exits 0; a mistyped `--word` exits 64.
    func testVersionAndMistypedFlag() {
        XCTAssertThrowsError(try JamfReportsCLI.parseAsRoot(["--version"])) { error in
            XCTAssertEqual(JamfReportsCLI.exitCode(for: error).rawValue, 0)
            XCTAssertEqual(JamfReportsCLI.message(for: error), AppVersionState.currentVersion)
        }
        for arg in ["--verison", "--foo"] {
            XCTAssertThrowsError(try JamfReportsCLI.parseAsRoot([arg]), arg) { error in
                XCTAssertEqual(JamfReportsCLI.exitCode(for: error).rawValue, 64, arg)
            }
        }
    }

    /// D13: the one parser for the flags a schedule writes. A bad value is a usage error; the
    /// arguments of a pre-2.8 plist (no `--mode`, `--tiers` or `--label`) still parse.
    func testScheduledRunArguments() throws {
        let base = ["jamf-reports", "--scheduled-run", "--profile", "dummy"]
        let legacy = try ScheduledRunArguments.parse(base, allProfiles: false)
        XCTAssertEqual(legacy.mode, .jamfCLIOnly)
        XCTAssertNil(legacy.tiers)
        XCTAssertNil(legacy.label)
        let agent = "\(LaunchAgentWriter.labelPrefix).dummy.nightly"
        let full = try ScheduledRunArguments.parse(
            base + ["--mode", "jamf-cli-full", "--tiers", "refresh,scan",
                    "--label", agent], allProfiles: false)
        XCTAssertEqual(full.mode, .jamfCLIFull)
        XCTAssertEqual(full.tiers, [.refresh, .scan])
        XCTAssertEqual(full.label, agent)
        XCTAssertEqual(
            try ScheduledRunArguments.parse(base + ["--mode", "csv-assisted"], allProfiles: false)
                .mode, .jamfCLIFull)
        let bad: [[String]] = [
            ["--mode", "bogus"], ["--mode"], ["--mode", "--verbose"], ["--tiers", "bogus"],
            ["--label", "has space"], ["--label", ".."],
        ]
        for extra in bad {
            XCTAssertThrowsError(try ScheduledRunArguments.parse(base + extra, allProfiles: false),
                                 "\(extra)")
        }
        XCTAssertThrowsError(try ScheduledRunArguments.parse(
            base + ["--all-profiles", "--exclude-profiles", "ok,a%0Ab"], allProfiles: true))
        // Without --all-profiles the exclusion list is not read at all.
        XCTAssertNoThrow(try ScheduledRunArguments.parse(
            base + ["--exclude-profiles", "a%0Ab"], allProfiles: false))
        XCTAssertEqual(try ScheduledRunArguments.parse(
            base + ["--all-profiles", "--exclude-profiles", "ok, two,"], allProfiles: true)
            .excludeProfiles, "ok, two,")
    }

    func testCollectParsesProfileAndTiers() throws {
        let cmd = try Collect.parse(["--profile", "dummy", "--tiers", "refresh,scan"])
        XCTAssertEqual(cmd.profile, "dummy")
        XCTAssertEqual(cmd.tiers, "refresh,scan")
    }

    func testCommandsRequireProfile() {
        XCTAssertThrowsError(try Collect.parse([]))
        XCTAssertThrowsError(try Check.parse([]))
        XCTAssertThrowsError(try Generate.parse([]))
    }

    func testScaffoldParsesCsvAndOut() throws {
        let cmd = try Scaffold.parse(["--csv", "/tmp/x.csv", "--out", "/tmp/config.yaml"])
        XCTAssertEqual(cmd.csv, "/tmp/x.csv")
        XCTAssertEqual(cmd.out, "/tmp/config.yaml")
    }

    func testDeviceParsesIdAndProfile() throws {
        let cmd = try Device.parse(["--profile", "dummy", "--id", "ABC123"])
        XCTAssertEqual(cmd.profile, "dummy")
        XCTAssertEqual(cmd.id, "ABC123")
    }

    func testCapabilitiesJsonFlag() throws {
        XCTAssertTrue(try Capabilities.parse(["--json"]).json)
        XCTAssertFalse(try Capabilities.parse([]).json)
    }

    func testResolveTemplateDefaultsToFullInstance() throws {
        XCTAssertEqual(try CLIRun.resolveTemplate(nil).identifier, "full-instance")
    }

    func testResolveTemplateMatchesKnownIdentifier() throws {
        XCTAssertEqual(try CLIRun.resolveTemplate("executive").identifier, "executive")
    }

    func testResolveTemplateRejectsCustom() {
        // `custom` needs a sheet selection the CLI can't supply — must reject, not downgrade.
        XCTAssertThrowsError(try CLIRun.resolveTemplate("custom"))
    }

    func testResolveTemplateRejectsUnknown() {
        XCTAssertThrowsError(try CLIRun.resolveTemplate("nonsense"))
    }

    // MARK: - routingConfig (the product-routing read every CLI collect, backup and schedule uses)

    func testRoutingConfigIsNilForMissingWorkspace() throws {
        let slug = "no-such-workspace-\(UUID().uuidString.prefix(8).lowercased())"
        if let workspace = ProfileService.workspaceURL(for: slug) {
            try? FileManager.default.removeItem(at: workspace)
        }
        XCTAssertNil(try routingConfig(profile: slug))
    }

    func testRoutingConfigThrowsOnUnparseableYAML() throws {
        let slug = "collect-routing-bad-\(UUID().uuidString.prefix(8).lowercased())"
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: slug))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        // A top-level YAML sequence (not a mapping) trips YAMLCodec.decode's
        // `CodecError.invalidTopLevel` guard — a reliably-unparseable config,
        // unlike a stray scalar that ReportConfig's all-optional fields would
        // just decode around.
        try "- one\n- two\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        // Nil would route a School profile as Jamf Pro, so a file that exists fails.
        XCTAssertThrowsError(try routingConfig(profile: slug))
    }

    func testRoutingConfigLoadsValidSchoolConfig() throws {
        let slug = "collect-routing-school-\(UUID().uuidString.prefix(8).lowercased())"
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: slug))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let yaml = "school_cli:\n  enabled: true\n  profile: \"\(slug)\"\n"
        try yaml.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let config = try XCTUnwrap(try routingConfig(profile: slug))
        XCTAssertEqual(ProfileProductType.detect(from: config, profile: slug).type, .jamfSchool,
                        "a real config must route School — not the nil-degrades-to-Pro default")
    }

    // MARK: - backupOutputIsPrunable (shared by the scheduled and CLI backup
    // paths — they used to spell this rule out separately and drifted)

    func testBackupOutputIsPrunableOnlyForFinalizedExports() {
        // 0 = success, 7 = partial export still finalized to backups/<ts>/.
        // Everything else left nothing on disk to prune.
        let cases: [(Int32, Bool)] = [
            (0, true), (CLIBridge.exitCodePartialFailure, true),
            (1, false), (3, false), (4, false), (5, false), (6, false),
        ]
        for (code, expected) in cases {
            XCTAssertEqual(CLIBridge.backupOutputIsPrunable(exit: code), expected,
                            "exit \(code)")
        }
    }

    /// An error thrown out of `run()` reaches ArgumentParser, which exits 1: the shell never
    /// sees 3 for expired credentials from `collect` (docs/wiki/07-Command-Line.md says so).
    func testAnEngineErrorExitsOneNotThree() {
        let expired = ReportEngineError.authExpired(profile: "p", failedCount: 2)
        XCTAssertEqual(JamfReportsCLI.exitCode(for: expired), ExitCode(1))
    }

    func testTerminalSafeEscapesControlsAndKeepsTabsAndNewlines() {
        // ESC clear-screen, OSC 52 clipboard write ending in BEL, DEL, C1 CSI, CR.
        let hostile = "Mac\u{1B}[2J\u{1B}]52;c;aGk=\u{07}\u{7F}\u{9B}31m\r\tok\n"
        XCTAssertEqual(
            CLIRun.terminalSafe(hostile),
            #"Mac\u001b[2J\u001b]52;c;aGk=\u0007\u007f\u009b31m\u000d"# + "\tok\n")
        XCTAssertEqual(CLIRun.terminalSafe("Büro-Mac — 15.7 ✓"), "Büro-Mac — 15.7 ✓")
        // Right-to-left override and isolate, and a line separator, reorder or split a line.
        XCTAssertEqual(
            CLIRun.terminalSafe("Mac\u{202E}gpj.exe\u{2066}x\u{2028}y"),
            #"Mac\u202egpj.exe\u2066x\u2028y"#)
    }

    func testTerminalSafeJSONDecodesToTheSameValue() throws {
        let name = "Mac\u{7F}\u{85}\u{9B}"
        let json = try JSONSerialization.data(withJSONObject: ["name": name])
        let shown = CLIRun.terminalSafe(String(decoding: json, as: UTF8.self))
        XCTAssertFalse(shown.unicodeScalars.contains { (0x7F...0x9F).contains($0.value) }, shown)
        let decoded = try JSONSerialization.jsonObject(with: Data(shown.utf8)) as? [String: String]
        XCTAssertEqual(decoded?["name"], name)
    }

    func testWriteLeavesBytesUnchangedWhenNotATerminal() throws {
        let pipe = Pipe()
        CLIRun.write("a\u{1B}[2Jb\n", to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let read = pipe.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(String(decoding: read, as: UTF8.self), "a\u{1B}[2Jb\n")
    }
}

/// D7: the root guard and the bootstrap decision both read `argv[1]` through one predicate.
final class RootGuardTests: XCTestCase {
    private func refusal(_ uid: uid_t, _ args: [String]) -> String? {
        JamfReportsCLI.rootRefusal(effectiveUID: uid, arguments: ["jamf-reports"] + args)
    }

    func testRootIsRefusedAtEveryEntryExceptHelpAndVersion() {
        let refused = [["--tick"], ["--scheduled-run", "--profile", "x"], ["collect"],
                       ["schedules", "--help"], ["genrate"], [], ["-psn_0_1"]]
        for args in refused { XCTAssertNotNil(refusal(0, args), "\(args)") }
        for args in [["--help"], ["-h"], ["help"], ["--version"], ["--version", "x"]] {
            XCTAssertNil(refusal(0, args), "\(args)")
        }
    }

    func testANonRootUserIsNeverRefused() {
        for args in [["--tick"], ["collect"], []] { XCTAssertNil(refusal(501, args), "\(args)") }
    }

    /// The upgrade page tells admins that a run started as root exits 1 and names the fix.
    func testARefusedRootRunExitsOneAndNamesTheFix() throws {
        var written = ""
        let status = JamfReportsCLI.refuseRoot(
            effectiveUID: 0, arguments: ["jamf-reports", "collect"]) { written += $0 }

        XCTAssertEqual(status, 1)
        XCTAssertEqual(
            written,
            "error: jamf-reports runs as the logged-in user, not root. From a Jamf policy, "
                + "run it with: launchctl asuser <uid> sudo -H -u <user> jamf-reports …\n")
        XCTAssertNil(JamfReportsCLI.refuseRoot(
            effectiveUID: 501, arguments: ["jamf-reports", "collect"]) { written += $0 })

        // A process cannot be run as root here, so the entry point's text is held to it: it asks
        // for the user it really runs as and exits with that status, after the relaunch and
        // before the first step that writes anything.
        let entry = URL(fileURLWithPath: #filePath)
            .appendingPathComponent("../../../../Sources/JamfReports/App/HeadlessRun.swift")
            .standardized
        let code = try String(contentsOf: entry, encoding: .utf8)
            .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: " ").replacing(/\s+/, with: "")
        let body = try XCTUnwrap(code.components(separatedBy: "funcrunJamfReports()async{").last)
        let steps = [
            "CLIInstaller.relaunchPath(",
            "ifletstatus=JamfReportsCLI.refuseRoot(effectiveUID:geteuid(),"
                + "arguments:CommandLine.arguments){exit(status)}",
            "CrashReporter.install()",
        ]
        let places = try steps.map { step in
            try XCTUnwrap(body.range(of: step)?.lowerBound, "\(step) is not in the entry point")
        }
        XCTAssertEqual(places, places.sorted())
        XCTAssertFalse(body[..<places[1]].contains("return"))
    }

    /// The CLI speaks the name it was started by: the last part of `argv[0]`, and nothing else
    /// of it.
    func testTheCommandWordFollowsTheNameTheRunWasStartedBy() {
        let name = ProductName.token
        for started in [
            "junco", name, "/usr/local/bin/junco", "./junco",
            "/Applications/\(name).app/Contents/MacOS/\(name)",
        ] {
            XCTAssertEqual(JamfReportsCLI.commandName(startedAs: started), "junco", started)
        }
        for started in [
            "jamf-reports", "/usr/local/bin/jamf-reports", ".build/debug/JamfReports",
            "/Applications/\(name).app/Contents/MacOS/JamfReports", "/x/junco/xctest", "junco-old",
            "",
        ] {
            XCTAssertEqual(
                JamfReportsCLI.commandName(startedAs: started), "jamf-reports", started)
        }
        XCTAssertEqual(JamfReportsCLI.commandName(startedAs: nil), "jamf-reports")
    }

    func testTheRootRefusalNamesTheCommandTheRunWasStartedBy() {
        XCTAssertEqual(
            JamfReportsCLI.rootRefusal(
                effectiveUID: 0, arguments: ["/usr/local/bin/junco", "collect"]),
            "error: junco runs as the logged-in user, not root. From a Jamf policy, "
                + "run it with: launchctl asuser <uid> sudo -H -u <user> junco …")
    }

    func testOnlyASubcommandOtherThanVerifyRegistersTheBackgroundItem() {
        for arg in JamfReportsCLI.subcommandNames where arg != "verify" {
            XCTAssertTrue(JamfReportsCLI.registersBackgroundItem(arg), arg)
        }
        for arg in ["verify", "help", "--help", "-h", "--version", "genrate", nil] {
            XCTAssertFalse(JamfReportsCLI.registersBackgroundItem(arg), arg ?? "nil")
        }
    }

    /// `runIncludedCLI` and `schedules add` both start the ticker through `bootstrapTicker`, so a
    /// run a harness isolated with its own root imports no old agents and registers no item.
    func testAnIsolatedDebugRunBootstrapsNothingAndEveryOtherRunBootstrapsOnce() {
        var calls = 0
        JamfReportsCLI.bootstrapTicker(environment: ["JRC_TEST_WORKSPACES_ROOT": "/row"]) {
            calls += 1
        }
        XCTAssertEqual(calls, 0, "the journey table's rows never touch the Mac's own agents")
        for environment in [[:], ["JRC_TEST_WORKSPACES_ROOT": ""], ["JRC_WORKSPACES_ROOT": "/x"]] {
            JamfReportsCLI.bootstrapTicker(environment: environment) { calls += 1 }
        }
        XCTAssertEqual(calls, 3, "an empty or another variable does not isolate a run")
    }
}
