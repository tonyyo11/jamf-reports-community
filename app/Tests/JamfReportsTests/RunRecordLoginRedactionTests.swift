import os
import XCTest
@testable import JamfReports

/// A run record on a shared workspace is read by the other Macs, so the logins a workspace's
/// products use besides its own are hidden where the record is written, whatever their length
/// and whether the word is one the logs use.
@MainActor
final class RunRecordLoginRedactionTests: XCTestCase {
    private var root: URL!
    private var xdgBefore: String?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-record-login-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        // Shared text seeds from the jamf-cli config: an empty one here, never this Mac's.
        xdgBefore = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        setenv("XDG_CONFIG_HOME", root.path, 1)
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        if let xdgBefore { setenv("XDG_CONFIG_HOME", xdgBefore, 1) } else {
            unsetenv("XDG_CONFIG_HOME")
        }
        try? FileManager.default.removeItem(at: root)
    }

    /// The text of a finished record holding `lines`, in a workspace `ws-name` whose config.yaml
    /// is `config`.
    private func record(_ lines: [String], config: String) throws -> String {
        let workspace = root.appendingPathComponent("ws-name", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let label = CLIRunSignals.cliLabel(
            workspace: try XCTUnwrap(WorkspaceID("ws-name")), kind: .collect)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        lines.forEach(recorder.record)
        recorder.finish(outcome: .ok, exitCode: 0)
        return try String(contentsOf: recorder.logURL, encoding: .utf8)
    }

    private let threeCharacterAndLogWords = """
        profiles:
          jamf_pro: ws-name
          platform: abc
          protect: collect
          security_cloud: exit

        """

    func testALoginIsHiddenWhateverItsLengthOrWord() throws {
        let text = try record(
            [
                "[info] collecting patch-software for abc",
                "[info] collecting protect-alerts for collect",
                "[error] profile 'exit' not found",
                "[info] running protect collect for collect",
            ], config: threeCharacterAndLogWords)

        XCTAssertFalse(text.contains("for abc"), text)
        XCTAssertFalse(text.contains("for collect"), text)
        XCTAssertFalse(text.contains("'exit'"), text)
        XCTAssertTrue(
            text.contains("[info] collecting patch-software for REDACTED_PLATFORM_LOGIN"), text)
        XCTAssertTrue(text.contains("collecting protect-alerts for REDACTED_PROTECT_LOGIN"), text)
    }

    /// The marker, the workspace's own name and a longer word are not a login.
    func testMarkersTheWorkspaceNameAndLongerWordsStay() throws {
        let text = try record(
            ["[info] collecting jamf-cli snapshots for ws-name", "[partial] abcdef did not land"],
            config: threeCharacterAndLogWords)

        XCTAssertTrue(text.contains("[info] collecting jamf-cli snapshots for ws-name"), text)
        XCTAssertTrue(text.contains("[partial] abcdef did not land"), text)
    }

    /// Run History reads the footer's exit code and duration, so a login named `exit` or
    /// `after` must not rewrite it.
    func testTheFooterStillReadsWhenALoginIsOneOfItsWords() throws {
        let text = try record([], config: threeCharacterAndLogWords)

        let footer = try XCTUnwrap(RunHistoryService.footer(in: text), text)
        XCTAssertEqual(footer.exitCode, 0)
    }

    /// A login that is a product or log word is hidden where a line names it, not wherever the
    /// word is.
    func testAWordLoginIsHiddenOnlyWhereALineNamesIt() throws {
        let text = try record(
            [
                "[info] running protect collect for protect",
                "[error] Jamf Pro refused (profile pro): error: 401",
            ],
            config: "profiles:\n  jamf_pro: ws-name\n  protect: protect\n  platform: pro\n"
                + "  security_cloud: error\n")

        XCTAssertTrue(
            text.contains("running protect collect for REDACTED_PROTECT_LOGIN"), text)
        XCTAssertTrue(
            text.contains("Jamf Pro refused (profile REDACTED_PLATFORM_LOGIN): error: 401"), text)
    }

    /// A login is not found inside a host name or a longer name, only a word a sentence ends on.
    func testADistinctLoginLeavesHostsAndLongerNames() throws {
        let text = try record(
            ["[error] acme.jamfcloud.com and acme_eu: no access for acme."],
            config: "profiles:\n  jamf_pro: ws-name\n  protect: acme\n")

        XCTAssertTrue(
            text.contains("acme.jamfcloud.com and acme_eu: no access for REDACTED_PROTECT_LOGIN."),
            text)
    }

    /// jamf-cli writes its own bracketed words, and a printed login is cut at 60 characters.
    func testALoginInABracketAndALongOneAreHidden() throws {
        let long = String(repeating: "q", count: 70)
        let text = try record(
            [
                "[acme-protect] token expired",
                "[info] backing up Jamf Protect configuration (profile "
                    + "\(ConfigSchema.displayText(long)))",
            ],
            config: "profiles:\n  jamf_pro: ws-name\n  protect: acme-protect\n"
                + "  platform: \(long)\n")

        XCTAssertFalse(text.contains("acme-protect"), text)
        XCTAssertFalse(text.contains("qqqqqqqqqq"), text)
        XCTAssertTrue(text.contains("[REDACTED_PROTECT_LOGIN] token expired"), text)
        XCTAssertTrue(text.contains("(profile REDACTED_PLATFORM_LOGIN)"), text)
    }

    /// The size cap keeps a peer's config.yaml from compiling megabytes into a pattern, never
    /// at the price of a form the app prints: many bytes can still be few characters.
    func testALoginOfManyBytesThatPrintsWholeOrCutIsHidden() throws {
        for count in [33, 100] {
            let login = String(repeating: "👍🏽", count: count)
            let printed = ConfigSchema.displayText(login)
            XCTAssertEqual(printed == login, count == 33, "\(count): whole, then cut")
            XCTAssertGreaterThan(printed.utf8.count, 256)

            let text = try record(
                ["[error] profile '\(printed)' not found"],
                config: "profiles:\n  jamf_pro: ws-name\n  platform: \(login)\n")

            XCTAssertFalse(text.contains("👍🏽"), "\(count): \(text)")
            XCTAssertTrue(text.contains("REDACTED_PLATFORM_LOGIN"), "\(count): \(text)")
        }
    }

    /// A folder name writes `/` as `%2F`, so it is neither the login nor its cut form; the app
    /// prints it whole all the same.
    func testALongLoginsFolderNameIsHidden() {
        let flags = String(repeating: "\u{1F1FA}\u{1F1F8}", count: 20)
        let login = flags + "/" + flags
        let rules = RunRecordLogins(logins: [(login, "PRO")], own: "ws-name")

        let shown = rules.hiding(in: "at \(ProfileName.pathComponent(login)) now")

        // The whole line: a search for half a flag finds nothing in a run of flags.
        XCTAssertEqual(shown, "at REDACTED_PRO_LOGIN now")
    }

    /// The attention items other Macs read from a status file hide the same logins.
    func testAnAttentionMessageHidesAShortLogin() throws {
        let workspace = root.appendingPathComponent("ws-name", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: ws-name\n  protect: abc\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)

        let message = AttentionItem.sanitized("profile 'abc' not found", profile: "ws-name")

        XCTAssertEqual(message, "profile 'REDACTED_PROTECT_LOGIN' not found")
    }

    /// A short login is often an ordinary word too: only a line that names it hides it, and
    /// only as written.
    func testAShortLoginThatIsAWordLeavesOrdinaryWords() throws {
        let text = try record(
            [
                "[warn] did not read it; waiting for it to finish",
                "[info] collecting protect-alerts for IT",
            ], config: "profiles:\n  jamf_pro: ws-name\n  protect: IT\n")

        XCTAssertTrue(text.contains("did not read it; waiting for it to finish"), text)
        XCTAssertTrue(
            text.contains("collecting protect-alerts for REDACTED_PROTECT_LOGIN"), text)
    }

    /// The placeholder names the product, so what stood there can be read back from config.yaml
    /// and two products run as one login show as one.
    func testEachPlaceholderNamesItsProducts() throws {
        let text = try record(
            ["[info] as acme-edr", "[info] as acme-api"],
            config: "profiles:\n  jamf_pro: ws-name\n  protect: acme-edr\n"
                + "  platform: acme-api\n  security_cloud: acme-api\n")

        XCTAssertTrue(text.contains("as REDACTED_PROTECT_LOGIN"), text)
        XCTAssertTrue(text.contains("as REDACTED_PLATFORM_SECURITY_CLOUD_LOGIN"), text)
    }

    private func workspace(config: String) throws -> URL {
        let workspace = root.appendingPathComponent("ws-name", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        return workspace
    }

    /// What leaves the Mac hides what a record hides, on every line.
    func testSharedTextHidesAShortLogin() throws {
        _ = try workspace(config: "profiles:\n  jamf_pro: ws-name\n  protect: abc\n")

        let shared = LogRedactor.redactedForSharing(
            "[info] started\n[error] profile 'abc' not found\n[warn] retry for abc",
            profile: "ws-name", scopeIDs: { _ in [] }, serverHosts: { _ in [] })

        XCTAssertEqual(
            shared, "[info] started\n[error] profile 'REDACTED_PROTECT_LOGIN' not found\n"
                + "[warn] retry for REDACTED_PROTECT_LOGIN")
    }

    /// A record an earlier build wrote still holds the login; the bundle hides it.
    func testABundledLogHidesAShortLogin() throws {
        let workspace = try workspace(
            config: "profiles:\n  jamf_pro: ws-name\n  protect: abc\n")
        let logs = workspace.appendingPathComponent("automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data("[error] profile 'abc' not found\n".utf8)
            .write(to: logs.appendingPathComponent("earlier.log"))
        let out = root.appendingPathComponent("out", isDirectory: true)
        let sources = DiagnosticBundleService.Sources(
            workspaceName: "ws-name", workspaceRoot: workspace, logsDir: logs,
            summariesDir: workspace.appendingPathComponent("summaries"),
            configURL: workspace.appendingPathComponent("config.yaml"),
            dataDir: workspace.appendingPathComponent("jamf-cli-data"), cliProfile: "ws-name")

        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: out, profileSlug: "ws-name", options: .init(), now: Date())

        let unpacked = root.appendingPathComponent("unpacked", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
        try ditto.run()
        ditto.waitUntilExit()
        let log = try String(
            contentsOf: unpacked.appendingPathComponent("logs/earlier.log"), encoding: .utf8)
        XCTAssertEqual(log, "[error] profile 'REDACTED_PROTECT_LOGIN' not found\n")
    }

    /// Run History reads the refusal line by its exact text, so no login rewrites it.
    func testTheRefusalLineKeepsItsWordsWhenALoginIsOneOfThem() throws {
        let text = try record(
            [ScheduledRunRecorder.refusedLine, "[info] as guard"],
            config: "profiles:\n  jamf_pro: ws-name\n  protect: guard\n")

        XCTAssertTrue(text.contains(ScheduledRunRecorder.refusedLine), text)
        XCTAssertTrue(text.contains("as REDACTED_PROTECT_LOGIN"), text)
    }

    /// The app's collect reads the list off the main actor before it opens the record.
    func testAnAppCollectRecordHidesTheLogin() async throws {
        let folder = try workspace(
            config: "profiles:\n  jamf_pro: ws-name\n  protect: acme-edr\n")

        _ = try await WorkspaceStore.recordingCollect(
            profile: "ws-name", honesty: CollectHonestyWatcher()
        ) { onLine in
            onLine(.init(timestamp: Date(), level: .info, text: "[info] as acme-edr"))
            return 0
        }

        let logs = folder.appendingPathComponent("automation/logs")
        let file = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "log" })
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("as REDACTED_PROTECT_LOGIN"), text)
    }

    /// jamf-cli names a login inside brackets or parentheses.
    func testAShortLoginInBracketsOrParenthesesIsHidden() throws {
        let text = try record(
            [
                "[error] [abc] token expired",
                "[warn] protect (abc): 401",
                "[info] (a collect) and [abcdef] stay",
            ], config: threeCharacterAndLogWords)

        XCTAssertTrue(text.contains("[REDACTED_PLATFORM_LOGIN] token expired"), text)
        XCTAssertTrue(text.contains("(REDACTED_PLATFORM_LOGIN): 401"), text)
        XCTAssertTrue(text.contains("(a collect) and [abcdef] stay"), text)
    }

    /// The classifier reads a marker in any case, so a login spelled so leaves it too.
    func testAShortLoginLeavesAnUpperCaseMarker() throws {
        let text = try record(
            ["  [WARN] retry for WARN"], config: "profiles:\n  jamf_pro: ws-name\n  protect: WARN\n")

        XCTAssertTrue(text.contains("  [WARN] retry for REDACTED_PROTECT_LOGIN"), text)
    }

    /// A login spelled like a marker leaves every marker, wherever it stands on the line, and
    /// is still hidden where it is named.
    func testALoginNamedLikeAMarkerLeavesTheMarkers() throws {
        let text = try record(
            [
                "  [fail] Sheet: unexpected error",
                "  [fatal] could not start",
                "[info] asked (fail) with --include-profile=abc",
            ],
            config: """
                profiles:
                  jamf_pro: ws-name
                  platform: abc
                  protect: fail
                  security_cloud: fatal

                """)

        XCTAssertTrue(text.contains("  [fail] Sheet"), text)
        XCTAssertTrue(text.contains("  [fatal] could not start"), text)
        XCTAssertTrue(text.contains("(REDACTED_PROTECT_LOGIN)"), text)
        XCTAssertTrue(text.contains("--include-profile=REDACTED_PLATFORM_LOGIN"), text)
    }

    func testAShortLoginIsHiddenAfterAColonToo() throws {
        let text = try record(
            ["[info] profile: abc", "[info] login: abc"],
            config: "profiles:\n  jamf_pro: ws-name\n  protect: abc\n")

        XCTAssertTrue(text.contains("profile: REDACTED_PROTECT_LOGIN"), text)
        XCTAssertTrue(text.contains("login: REDACTED_PROTECT_LOGIN"), text)
    }

    func testASchoolLoginLeftInAProWorkspaceIsNamedAsSchools() throws {
        let text = try record(
            ["[info] as abc"], config: "school_cli:\n  enabled: true\n  profile: abc\n")

        XCTAssertTrue(text.contains("as REDACTED_SCHOOL_LOGIN"), text)
    }

    /// A login that starts a longer one never takes part of it.
    func testTheLongerOfTwoLoginsIsHiddenWhole() throws {
        let text = try record(
            ["[info] as acme eu"],
            config: "profiles:\n  jamf_pro: ws-name\n  protect: acme\n  platform: acme eu\n")

        XCTAssertTrue(text.contains("as REDACTED_PLATFORM_LOGIN"), text)
        XCTAssertFalse(text.contains(" eu"), text)
    }

    /// A login written after `=`, in curly quotes, braces or angle brackets is named there too.
    func testAShortLoginInOtherNamingShapesIsHidden() {
        let logins = RunRecordLogins(logins: [("ops", "PROTECT")], own: "ws-name")
        let named = [
            "profile=ops", "-p=ops", "--profile=ops", "login=ops", "“ops”", "‘ops’", "{ops}",
            "<ops>",
        ]

        for shape in named {
            let hidden = shape.replacingOccurrences(of: "ops", with: "REDACTED_PROTECT_LOGIN")
            XCTAssertEqual(
                logins.hiding(in: "[info] \(shape) failed"),
                "[info] \(hidden) failed",
                shape)
        }
        XCTAssertEqual(logins.hiding(in: "[info] the ops team"), "[info] the ops team")
    }

    /// A long login of one product does not put that product's shorter logins ahead of another
    /// product's longer one.
    func testALoginInsideALongerOneOfAnotherProductWaitsItsTurn() {
        let logins = RunRecordLogins(
            logins: [("acme-protect-tenant-long-name", "PROTECT"), ("acme", "PROTECT"),
                     ("acme eu", "PLATFORM")],
            own: "ws-name")

        XCTAssertEqual(logins.hiding(in: "[info] as acme eu"), "[info] as REDACTED_PLATFORM_LOGIN")
    }

    // MARK: - The workspace's own slot naming another login

    /// A `profiles.jamf_pro` that names another login refuses the run before collect, and the
    /// refusal is what its record holds: the login is hidden there like any other.
    func testARefusedScheduledRunsRecordHidesTheLoginItNames() async throws {
        try configure("profiles:\n  jamf_pro: alpha-tenant\n")
        let schedule = Schedule(
            name: "daily", profile: "ws-name", schedule: "manual", cadence: "custom",
            mode: .jamfCLIFull, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: nil, multiTarget: nil, tiers: nil,
            excludedProfiles: nil)

        _ = await runSchedule(schedule, verbose: false)

        let run = try XCTUnwrap(RunHistoryService.list(profile: "ws-name").first)
        let log = try String(contentsOf: run.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("names 'REDACTED_PRO_LOGIN' but this workspace is"), log)
        XCTAssertFalse(log.contains("alpha-tenant"), log)
    }

    func testALoginTheWorkspacesOwnSlotNamesIsHidden() throws {
        let school = try record(
            ["[skip] profiles.jamf_school names 'other-school'"],
            config: "profiles:\n  jamf_school: other-school\n")
        XCTAssertTrue(school.contains("names 'REDACTED_SCHOOL_LOGIN'"), school)

        let shared = LogRedactor.redactedForSharing(
            "[info] as other-school", profile: "ws-name",
            scopeIDs: { _ in [] }, serverHosts: { _ in [] })
        XCTAssertFalse(shared.contains("other-school"), shared)
        XCTAssertTrue(shared.hasPrefix("[info] as workspace-"), shared)
    }

    /// An old-shape file can name another login in `jamf_cli.profile`; a backup says it ignores
    /// it, and a login too short to hide anywhere is still hidden in that line.
    func testTheIgnoredJamfCLIProfileOfABackupIsHidden() throws {
        for owner in ["old-login", "abc"] {
            try configure("jamf_cli:\n  profile: \(owner)\n")
            let said = OSAllocatedUnfairLock(initialState: [String]())
            _ = try CLIBridge.backupProfile(
                for: "ws-name",
                environment: EnvironmentProfiles.read(workspace: "ws-name"),
                onLine: { line in said.withLock { $0.append(line.text) } })
            let lines = said.withLock { $0 }
            XCTAssertTrue(lines.joined().contains(owner), "\(lines)")

            let text = try record(lines, config: "jamf_cli:\n  profile: \(owner)\n")

            XCTAssertTrue(text.contains("to 'REDACTED_PRO_LOGIN'; ignored"), text)
            XCTAssertEqual(
                EnvironmentProfiles.read(workspace: "ws-name").seedLogins(workspace: "ws-name"),
                [owner])
        }
    }

    /// jamf-cli starts a line with the profile it is about: a short login there is hidden too,
    /// on a wrapped line as well, and a longer word, another case or a mid-line word stays.
    func testAShortLoginThatStartsALineIsHidden() throws {
        try configure("profiles:\n  jamf_pro: ws-name\n  protect: ops\n")
        let rules = RunRecordLogins(profile: "ws-name")
        for line in [
            "ops: refused", "ops : refused", "ops=refused", "ops\trefused", "    ops: refused",
            "[error] ops: refused", "first line\n  ops: refused",
        ] {
            XCTAssertEqual(
                rules.hiding(in: line),
                line.replacingOccurrences(of: "ops", with: "REDACTED_PROTECT_LOGIN"), line)
        }
        for line in ["devops: refused", "ops team refused", "the ops: value", "Ops: refused"] {
            XCTAssertEqual(rules.hiding(in: line), line)
        }
        // A login that is a log or product word of four letters or more starts lines of its own
        // accord (`backup: …`, `[skip] protect: …`), so only a short one is read as a prefix.
        let words = RunRecordLogins(
            logins: [("backup", "PLATFORM"), ("protect", "PROTECT")], own: "ws-name")
        for line in ["backup: refused", "[skip] protect: changed", "  protect: <string>"] {
            XCTAssertEqual(words.hiding(in: line), line)
        }
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                "ops: refused", profile: "ws-name", scopeIDs: { _ in [] },
                serverHosts: { _ in [] }),
            "REDACTED_PROTECT_LOGIN: refused")
    }

    /// A config.yaml the full decode rejects still names its MDM and legacy logins in its text.
    func testTheOwnerLoginsOfAConfigTheFullDecodeRejectsAreHidden() throws {
        for (keys, login, marker) in [
            ("profiles:\n  jamf_pro: acme-east\n", "acme-east", "REDACTED_PRO_LOGIN"),
            ("profiles:\n  jamf_school: acme-south\n", "acme-south", "REDACTED_SCHOOL_LOGIN"),
            ("jamf_cli:\n  profile: acme-old\n", "acme-old", "REDACTED_PRO_LOGIN"),
            ("school_cli:\n  profile: acme-campus\n", "acme-campus", "REDACTED_SCHOOL_LOGIN"),
        ] {
            let config = keys + "notify: \"not a mapping\"\n"
            try configure(config)
            XCTAssertNotNil(EnvironmentProfiles.read(workspace: "ws-name").unreadable)

            let text = try record(["[info] as \(login)"], config: config)

            XCTAssertTrue(text.contains("[info] as \(marker)"), text)
            XCTAssertFalse(text.contains("as \(login)"), text)
        }
    }

    /// A pin that holds the workspace Protect-only takes the MDM login out of the slots; the one
    /// config.yaml names is still hidden.
    func testALoginAProtectOnlyPinDropsIsStillSeeded() throws {
        let shared = "shared_workspace:\n  enabled: true\n"
        try configure(shared + "jamf_cli:\n  profile: acme-old\n")
        let appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let pin = try XCTUnwrap(SharedConfigPin.current(
            fromYAML: shared + "profiles:\n  protect: ws-name\n", profile: "ws-name"))
        try SharedConfigPin.save(pin, profile: "ws-name", appSupport: appSupport)

        let environment = EnvironmentProfiles.read(workspace: "ws-name")

        XCTAssertNil(environment.jamfPro, "the pin holds the product")
        let logins = environment.seedLogins(workspace: "ws-name")
        XCTAssertTrue(logins.contains("acme-old"), "\(logins)")
    }

    /// A login from a peer's config.yaml is not compiled into a pattern past 256 bytes, however
    /// few characters the bytes make.
    func testAnOversizedLoginIsNotCompiled() {
        for long in [
            String(repeating: "q", count: 257),
            "a" + String(repeating: "\u{301}", count: 400) + "bcde",
        ] {
            let rules = RunRecordLogins(logins: [(long, "PROTECT")], own: "ws-name")

            XCTAssertEqual(rules.hiding(in: "as \(long) now"), "as \(long) now")
        }
    }

    /// A caller that seeds no profile can still hand over login rules: a login too short for the
    /// name seeds is then hidden where a line names it, and the workspace's own name stays.
    func testLoginRulesHandedOverAreAppliedWithNoProfileSeeded() throws {
        try configure("jamf_cli:\n  profile: abc\n")
        let line = "config.yaml sets jamf_cli.profile to 'abc' but this workspace is 'ws-name'."
        func shared(_ rules: [RunRecordLogins]) -> String {
            LogRedactor.redactedForSharing(
                line, profiles: [], localWorkspaces: { [] }, loginRules: rules)
        }

        XCTAssertEqual(shared([]), line)
        XCTAssertEqual(
            shared([RunRecordLogins(profile: "ws-name")]),
            line.replacingOccurrences(of: "'abc'", with: "'REDACTED_PRO_LOGIN'"))
    }

    private func configure(_ config: String) throws {
        let workspace = root.appendingPathComponent("ws-name", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    /// A pinned login that config.yaml no longer names is still the one this Mac uses.
    func testAPinnedLoginTheFileNoLongerNamesIsSeeded() throws {
        let workspace = root.appendingPathComponent("ws-name", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: ws-name\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let pin = try XCTUnwrap(SharedConfigPin.current(
            fromYAML: "profiles:\n  jamf_pro: ws-name\n  protect: pinned-protect\n"
                + "  platform: abc\n",
            profile: "ws-name"))
        try SharedConfigPin.save(pin, profile: "ws-name", appSupport: appSupport)

        let logins = EnvironmentProfiles.read(workspace: "ws-name")
            .seedLogins(workspace: "ws-name")

        XCTAssertTrue(logins.contains("pinned-protect"), "\(logins)")
        let shared = LogRedactor.redactedForSharing(
            "[info] as pinned-protect, then as abc", profile: "ws-name",
            scopeIDs: { _ in [] }, serverHosts: { _ in [] })
        XCTAssertFalse(shared.contains("pinned-protect"), shared)
        XCTAssertTrue(shared.hasSuffix("then as REDACTED_PLATFORM_LOGIN"), shared)
    }
}
