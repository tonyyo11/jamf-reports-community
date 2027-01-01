import Foundation
import XCTest
@testable import JamfReports

/// `check` and `check --json` are pasted into issues and kept in CI logs, so every value they
/// print goes through one mask (`CheckMasker`) and one escape (`CLIRun.terminalSafe`). The class:
/// a value printed beside the seam, not through it. Three of its sites were a finding's `id`,
/// the data folder's path, and the hosts and other workspaces' names a run could not hide
/// because the mask was never told them.
final class CheckMaskingClassTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/\(path)"),
            encoding: .utf8)
    }

    /// The text from `start` to the first line that is only a closing brace at column 0.
    private func body(_ text: String, from start: String) throws -> String {
        let begin = try XCTUnwrap(text.range(of: start), "lost \(start)")
        let end = text.range(of: "\n}\n", range: begin.upperBound..<text.endIndex)
        return String(text[begin.lowerBound..<(end?.lowerBound ?? text.endIndex)])
    }

    /// The `id` is built from EA, agent and baseline names, which a script reads and the document
    /// keeps as a whole; the parts a row declares go through the mask the text beside them does.
    func testAFindingIdIsMaskedWithTheTextBesideIt() throws {
        let rows = [DoctorRow(
            id: "custom_ea.Avas-Studio./Users/jdoe.ea_results", idParts: ["Avas-Studio./Users/jdoe"],
            severity: .warn, title: "t", detail: "no rows for Avas-Studio", hint: nil,
            names: ["Avas-Studio"])]
        let text = try CheckJSON.document(
            profile: "acme", report: DoctorReport(rows: rows), masker: CheckMasker())
        XCTAssertFalse(text.localizedCaseInsensitiveContains("Avas-Studio"), text)
        // A mask that answered nothing would pass every line above.
        XCTAssertTrue(text.contains("no rows for "), text)
        XCTAssertFalse(text.contains("custom_ea..ea_results"), text)
        XCTAssertFalse(text.contains("jdoe"), text)
        XCTAssertTrue(text.contains("custom_ea."), text)
        XCTAssertTrue(text.contains(".ea_results"), text)
    }

    /// The mask knows nothing of a run's server hosts or the other workspaces' names unless the
    /// entry point hands them over, so each `check` entry point does, before its first line.
    func testEveryCheckEntryPointPreparesTheMaskBeforeItsFirstLine() throws {
        let headless = try source("App/HeadlessRun.swift")
        for function in ["func runCheck(profile: String)", "func runSchoolCheck(profile: String)",
                         "func runTreatAsShared("] {
            let text = try body(headless, from: function)
            let prepare = try XCTUnwrap(
                text.range(of: "prepareCheckLines(for: profile"),
                "\(function) never prepares the mask")
            let first = try XCTUnwrap(text.range(of: "checkLine("))
            XCTAssertLessThan(prepare.lowerBound, first.lowerBound,
                              "\(function) prints before it prepares the mask")
        }
        let helper = try body(headless, from: "private func prepareCheckLines(")
        XCTAssertTrue(helper.contains("CheckMasker.shared.prepare(profile: profile"),
                      "the check commands' helper never prepares the mask")
        let utility = try source("CLI/UtilityCommands.swift")
        let run = try body(utility, from: "struct Check: AsyncParsableCommand")
        XCTAssertTrue(run.contains("masker: CheckMasker.prepared(for: profile)"),
                      "check --json writes a document with a mask nobody prepared")
        // The refusal of a name the app does not take quotes what was typed, before `runCheck`.
        for command in ["struct Check: AsyncParsableCommand",
                        "struct TreatAsSharedCommand: AsyncParsableCommand",
                        "struct SchoolCheck: AsyncParsableCommand"] {
            let text = try body(utility, from: command)
            XCTAssertTrue(text.contains("CheckMasker.requireValidProfile(profile)"),
                          "\(command) refuses a profile name with text nobody masked")
            XCTAssertFalse(text.contains("CLIRun.requireValidProfile"), command)
        }
    }

    /// A `data_dir` is from config.yaml, which a peer on a shared workspace can write, and a path
    /// is not text `terminalSafe` is meant to keep: a line feed in it started a line of its own.
    func testNoCheckLineInterpolatesTheDataFolderPathRaw() throws {
        let headless = try source("App/HeadlessRun.swift")
        for function in ["func runCheck(profile: String)", "func runSchoolCheck(profile: String)"] {
            let text = try body(headless, from: function)
            for line in text.split(separator: "\n") where line.contains("\\(dataDir.path)") {
                XCTFail("a check line prints the data folder's path as it is: \(line)")
            }
            // A Foundation error names the file it failed on, and the file is the peer's.
            XCTAssertEqual(
                text.components(separatedBy: "error.englishDescription").count,
                text.components(separatedBy: "fullDisplayText(error.englishDescription)").count,
                "\(function) prints an error's description without cleaning the name in it")
        }
    }

    // MARK: - what a prepared mask knows

    /// The jamf-cli config, the connections and the timestamp authority name the hosts a run
    /// reaches; the generic patterns catch only `https://host` and `*.jamfcloud.com`, so a bare
    /// on-prem host with a port reached the output.
    private func prepared(
        hosts: [String] = ["jss.example.org:8443", "jss.example.org"],
        workspaces: [String] = ["acme-prod", "Acme-Prod", "other-site", "Other-Site-Protect"]
    ) -> CheckMasker {
        let masker = CheckMasker()
        masker.prepare(
            profile: "acme-prod", serverHosts: { _ in hosts }, localWorkspaces: { workspaces })
        return masker
    }

    func testABareServerHostAndAnotherWorkspacesNameAreMasked() {
        let shown = prepared().mask(
            "[warn] jss.example.org:8443 refused; other-site shares acme-prod "
                + "with Other-Site-Protect")
        XCTAssertFalse(shown.contains("jss.example.org"), shown)
        XCTAssertFalse(shown.localizedCaseInsensitiveContains("other-site"), shown)
        XCTAssertTrue(shown.contains("acme-prod"), "the run's own workspace stays: \(shown)")
    }

    func testAnUnpreparedMaskHidesNothingItWasNotTold() {
        let shown = CheckMasker().mask("[warn] jss.example.org:8443 refused for other-site")
        XCTAssertTrue(shown.contains("other-site"), "why every entry point prepares the mask")
    }

    func testTheJSONDocumentMasksTheHostAndTheNamesInEveryString() throws {
        let rows = [DoctorRow(
            id: "custom_ea.other-site.jss.example.org.ea_results",
            idParts: ["other-site.jss.example.org"], severity: .warn, title: "other-site",
            detail: "calls jss.example.org:8443 from /Users/jdoe.admin/acme-prod",
            hint: "ask other-site")]
        let text = try CheckJSON.document(
            profile: "acme-prod", report: DoctorReport(rows: rows), masker: prepared())
        for leaked in ["jss.example.org", "other-site", "jdoe"] {
            XCTAssertFalse(text.localizedCaseInsensitiveContains(leaked), "\(leaked): \(text)")
        }
        XCTAssertTrue(text.contains("acme-prod"), "the profile stays: \(text)")
    }

    func testOnePreparedMaskGivesOneNameOnePlaceholderAcrossLines() {
        let masker = prepared()
        let first = masker.mask("[warn] other-site is behind")
        let second = masker.mask("[warn] other-site again")
        // Not [1]: a mask that returns nothing then fails here and does not stop the run.
        func word(_ text: String) -> Substring {
            text.split(separator: " ").dropFirst().first ?? ""
        }
        XCTAssertTrue(first.hasSuffix(" is behind"), "the rest of the line stays: \(first)")
        XCTAssertEqual(word(first), word(second), "\(first) / \(second)")
        XCTAssertNotEqual(word(first), "other-site", "the name is masked at all: \(first)")
        let third = masker.mask("[warn] Other-Site-Protect is behind")
        XCTAssertNotEqual(word(third), word(first), "a different name gets its own placeholder")
        XCTAssertNotEqual(word(third), "Other-Site-Protect", third)
    }

    // MARK: - a row lists what it prints that the mask cannot know

    /// A Mac's name comes from `automation/hosts`, a folder the peers write; every row that prints
    /// one lists it in `names`, as the other rows that print a `Host.display` do.
    func testTheAccountNamesRowListsTheOlderPeerItPrints() {
        var record = ReportEngine.AccountNameReduceRecord(startedAt: Date())
        record.complete = true
        let rows = ConfigDoctorService.accountNameRows(
            profile: "names", configured: false, effective: false,
            pass: .init(
                setting: .absent, record: record, gateLocal: false, olderPeer: "Avas-Studio"),
            onSharedStorage: { true })
        XCTAssertEqual(rows.map(\.id), ["snapshots.account_names"])
        XCTAssertTrue(rows[0].detail.contains("Avas-Studio"), "the row prints the name")
        XCTAssertEqual(rows[0].names, ["Avas-Studio"])
    }

    /// A merged folder's name holds the merged workspace's, which no mask can seed once that
    /// workspace is gone: the row lists it, and no line of the pass names it. The workspace with
    /// the merge to repair is named, and is one the masks know.
    func testMergedFolderNamesStayOutOfSharedText() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("names-shared-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? fm.removeItem(at: root)
        }
        let merged = "zz-source-20260101-120000"
        let workspace = root.appendingPathComponent("target", isDirectory: true)
        let logs = workspace.appendingPathComponent("automation/logs", isDirectory: true)
        for folder in [logs, workspace.appendingPathComponent("jamf-cli-data"),
                       root.appendingPathComponent("_merged")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("jamf_cli:\n  profile: \"target\"\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("_merged/\(merged)"), withDestinationURL: logs)

        let rows = ConfigDoctorService.accountNameRows(
            profile: "target", configured: false, effective: false,
            pass: ConfigDoctorService.accountNamePass(profile: "target", workspaceRoot: root),
            onSharedStorage: { false })
        XCTAssertTrue(rows.first?.detail.contains("'\(merged)' is a link") ?? false, "\(rows)")
        let document = try CheckJSON.document(
            profile: "target", report: DoctorReport(rows: rows), masker: CheckMasker())

        final class Lines: @unchecked Sendable { var text: [String] = [] }
        let lines = Lines()
        let other = root.appendingPathComponent("other-team/automation", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: \"other-team\"\n".utf8).write(
            to: root.appendingPathComponent("other-team/config.yaml"))
        try Data("plan".utf8).write(to: other.appendingPathComponent(".merge-plan.json"))
        _ = ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: "target"), mode: .automatic,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root, hasPin: { _ in false }),
            onLine: { lines.text.append($0.text) })
        let log = lines.text.joined(separator: "\n")
        XCTAssertTrue(log.contains("waiting on a merge into workspace 'other-team'"), log)
        let waiting = try CheckJSON.document(
            profile: "target",
            report: DoctorReport(rows: ConfigDoctorService.accountNameRows(
                profile: "target", configured: false, effective: false,
                pass: ConfigDoctorService.accountNamePass(profile: "target", workspaceRoot: root),
                onSharedStorage: { false })),
            masker: CheckMasker())

        try Data(log.utf8).write(to: logs.appendingPathComponent("run.log"))
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        // The names the bundle seeds.
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(LogRedactor.workspaceNameSeeds(profiles: ["target"]))
        let entries = try DiagnosticBundleService.stageFiles(
            sources: .init(
                workspaceName: "target", workspaceRoot: workspace, logsDir: logs,
                summariesDir: workspace.appendingPathComponent("summaries"),
                configURL: workspace.appendingPathComponent("config.yaml"),
                dataDir: workspace.appendingPathComponent("jamf-cli-data")),
            into: staging, redactor: redactor, options: .init(), now: Date())
        let staged = try entries.filter { $0.path.hasPrefix("logs/") }.map {
            try String(contentsOf: staging.appendingPathComponent($0.path), encoding: .utf8)
        }
        XCTAssertTrue(staged.joined().contains("merged folders not checked"), "\(entries)")
        for text in [document, waiting, log] + staged {
            XCTAssertFalse(text.contains("zz-source"), text)
        }
        for text in [waiting] + staged {
            XCTAssertFalse(text.contains("other-team"), text)
        }
    }

    /// A workspace of two or three characters is no name a mask seeded from the workspaces on this
    /// Mac keeps, so the row that prints it lists it.
    func testTheSharedProfileRowListsTheOtherWorkspaceItPrints() throws {
        let config = try ConfigLoader.loadFromString("profiles:\n  platform: shared-tenant\n")
        func environment(_ workspace: String) -> EnvironmentProfiles {
            EnvironmentProfiles.resolve(config: config, workspace: workspace)
        }
        let rows = ConfigDoctorService.profileSharedRows(
            profile: "ws", environment: environment("ws"),
            others: [("it", environment("it"))], confirmed: { _, _, _ in true })
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.detail.contains("'it'"), row.detail)
        XCTAssertEqual(row.names, ["it"])
    }

    /// The reasons whose text names the workspace that holds the removal back.
    private static let namedReasons: [ReportEngine.AccountNameReduceVeto.Why] =
        [.keeps, .notBoolean, .unreadable, .noDataFolder, .mistypedArchive]

    private func heldRow(
        by name: String, why: ReportEngine.AccountNameReduceVeto.Why
    ) throws -> DoctorRow {
        try XCTUnwrap(ConfigDoctorService.accountNameRows(
            profile: "ws", configured: false, effective: false,
            pass: .init(
                setting: .absent, record: nil, gateLocal: true,
                heldBy: .init(workspace: name, why: why)),
            onSharedStorage: { false }).first)
    }

    private func checkText(_ report: DoctorReport) throws -> String {
        let pipe = Pipe()
        _ = printDoctorReport(report, to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let bytes = try XCTUnwrap(try pipe.fileHandleForReading.readToEnd())
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The first row's `detail`, decoded: the document writes `/` as `\/`.
    private func checkJSONDetail(_ report: DoctorReport) throws -> String {
        let document = try CheckJSON.document(
            profile: "ws", report: report, masker: CheckMasker())
        let json = try JSONSerialization.jsonObject(with: Data(document.utf8))
        let rows = (json as? [String: Any])?["findings"] as? [[String: Any]]
        return try XCTUnwrap(rows?.first?["detail"] as? String)
    }

    /// The account-name row names the workspace that holds the removal back: one character, a
    /// short name, and one a folder name encodes.
    func testTheRowListsTheWorkspaceThatHoldsTheRemovalBack() throws {
        for name in ["a", "é", "7", "a ", " a", "it", "Acme/Prod"] {
            for why in Self.namedReasons {
                let row = try heldRow(by: name, why: why)
                XCTAssertTrue(row.detail.contains("'\(name)'"), row.detail)
                XCTAssertEqual(row.names, [name])
                let report = DoctorReport(rows: [row])
                for shown in [try checkText(report), try checkJSONDetail(report)] {
                    XCTAssertFalse(shown.contains("'\(name)'"), "\(why): \(shown)")
                    XCTAssertTrue(shown.contains("workspace-"), shown)
                    XCTAssertTrue(shown.contains("A removal cannot be undone."), shown)
                    if why == .keeps || why == .notBoolean {
                        XCTAssertTrue(shown.contains("shares a snapshot folder"), shown)
                    }
                }
            }
        }
    }

    func testAOneCharacterNameIsHiddenInQuotesAndTheSameLetterOutsideThemStays() {
        let shown = CheckMasker().mask("a é 7 beside 'a', 'é' and '7'", names: ["a", "é", "7"])
        XCTAssertTrue(shown.hasPrefix("a é 7 beside workspace-"), shown)
        for quoted in ["'a'", "'é'", "'7'"] {
            XCTAssertFalse(shown.contains(quoted), shown)
        }
    }

    func testAnEmptyOrAllSpaceNameLeavesEmptyQuotesAsTheyAre() {
        let text = "set to '' here, and \"\" there"
        XCTAssertEqual(CheckMasker().mask(text, names: ["", " ", "  "]), text)
    }

    private func twinRow(run me: String, platform: String, oauth2: String) throws -> DoctorRow {
        let discovered = [
            JamfCLIProfile(
                name: platform, url: "us.api.jamfcloud.com", schedules: 0, status: .idle,
                authMethod: "platform", product: .pro, platformLevel: .environment),
            JamfCLIProfile(
                name: oauth2, url: "acme.jamfcloud.com", schedules: 0, status: .idle,
                authMethod: "oauth2", product: .pro, platformLevel: nil),
        ]
        return try XCTUnwrap(ConfigDoctorService.platformTwinRows(
            profile: me, discovered: discovered, hasWorkspace: { _ in true },
            learn: { _ in "https://acme.jamfcloud.com" }).first)
    }

    /// The twin row names this run's workspace and the other one, and lists the other one only.
    func testTheTwinRowListsTheOtherWorkspaceAndNotTheRunsOwn() throws {
        for other in ["a", "it", "acme-east"] {
            for runsPlatform in [true, false] {
                let row = try twinRow(
                    run: "ws", platform: runsPlatform ? "ws" : other,
                    oauth2: runsPlatform ? other : "ws")
                XCTAssertEqual(row.names, [other])
                let report = DoctorReport(rows: [row])
                let document = try CheckJSON.document(
                    profile: "ws", report: report, masker: CheckMasker())
                for shown in [try checkText(report), document] {
                    XCTAssertFalse(shown.contains("'\(other)'"), shown)
                    XCTAssertTrue(shown.contains("'ws'"), shown)
                    XCTAssertTrue(shown.contains("workspace-"), shown)
                    XCTAssertTrue(shown.contains("Nothing is changed until you merge."), shown)
                }
            }
        }
    }

    /// A one-character name is matched with its quotes (`CheckMasker`), so a row that lists a
    /// workspace in `names` quotes the name wherever it prints it.
    func testTheRowsThatListAWorkspaceQuoteItsName() throws {
        let name = "zz-team"
        var printed: [(text: String, names: [String])] = []
        func add(_ rows: [DoctorRow], id: String) throws {
            let row = try XCTUnwrap(rows.first { $0.id == id }, id)
            printed.append(
                ([row.title, row.detail, row.hint ?? ""].joined(separator: " "), row.names))
        }

        for why in Self.namedReasons {
            try add([heldRow(by: name, why: why)], id: "snapshots.account_names")
        }

        let config = try ConfigLoader.loadFromString(
            "profiles:\n  jamf_pro: ws\n  platform: shared-tenant\n")
        func environment(_ workspace: String) -> EnvironmentProfiles {
            EnvironmentProfiles.resolve(config: config, workspace: workspace)
        }
        try add(
            ConfigDoctorService.profileSharedRows(
                profile: "ws", environment: environment("ws"),
                others: [(name, environment(name))], confirmed: { _, _, _ in true }),
            id: "environment.profile_shared")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quoted-names-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        for (folder, yaml) in [("ws", "profiles:\n  jamf_pro: ws\n  platform: shared-tenant\n"),
                               (name, "profiles: [\n")] {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try yaml.write(
                to: url.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        }
        try add(
            ConfigDoctorService.profileSharedRows(profile: "ws", config: config),
            id: "environment.profile_shared_unchecked")

        let waits: [SavedCopyFolders.Wait] = [
            .merge(workspace: name, beganHere: true), .merge(workspace: name, beganHere: false),
            .record(workspace: name), .folder(name, isLink: true),
            .folder(name, isLink: false),
        ]
        for wait in waits {
            let text = try XCTUnwrap(ConfigDoctorService.mergedWaitText([wait]))
            printed.append(
                ([text.detail, text.hint ?? ""].joined(separator: " "), text.names))
        }

        try add(
            [twinRow(run: "ws", platform: "ws", oauth2: name)], id: "platform.twin")

        for (text, names) in printed {
            XCTAssertEqual(names, [name], text)
            XCTAssertTrue(text.contains("'\(name)'"), text)
            XCTAssertFalse(
                text.replacingOccurrences(of: "'\(name)'", with: "").contains(name), text)
        }
    }

    /// Each `names:` argument of the Config Doctor row builders, as the rest of its line, in file
    /// order, marked with what it holds.
    private static let listedNames: [String: [String]] = [
        "ConfigDoctorService+Environment.swift": [
            "[otherName]",  // workspace
            "[jamfProHost, platformHost]",  // host
            "unreadable)]",  // workspace
            "names)",  // the helper passing `unreadable` on
        ],
        "ConfigDoctorService+MergedFolders.swift": [
            #"(pass.olderPeer.map { [$0] } ?? []) + (wait?.names ?? []))]"#,  // Mac, and the wait's
            "[mac])",  // Mac
            "[name])",  // workspace
            "[name])",  // workspace
            #"folder == "_merged" ? [] : [name])"#,  // workspace
        ],
        "ConfigDoctorService+Products.swift": [
            #"veto.workspace.map { [ConfigSchema.displayText($0)] } ?? [])]"#,  // workspace
            #"[pair.platform.name, pair.twin.name].filter { $0 != profile }"#,  // workspace
        ],
        "ConfigDoctorService.swift": [
            #"baselines.map(\.name))"#,  // not a row: baseline labels
            #"baselines.map(\.name))"#,  // not a row: baseline labels
            #"inputs.otherHosts.map(\.host.display)"#,  // Mac
            "[claim.host.display]",  // Mac
            "[claim.host.display]",  // Mac
            #"ahead.map(\.0)"#,  // Mac
            "inputs.conflictCopies.flatMap(Self.conflictCopyOwners)",  // Mac
        ],
    ]

    func testEveryNamesArgumentOfTheRowBuildersIsListed() throws {
        let services = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Services", isDirectory: true)
        // A `[String]` after the colon declares a property or a parameter.
        let argument = try NSRegularExpression(pattern: #"\bnames:(?!\s*\[String\])\s*(.*)"#)
        var found: [String: [String]] = [:]
        for file in try FileManager.default.contentsOfDirectory(atPath: services.path)
        where file.hasPrefix("ConfigDoctorService") && file.hasSuffix(".swift") {
            let source = try String(
                contentsOf: services.appendingPathComponent(file), encoding: .utf8)
            let code = source.split(separator: "\n")
                .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
                .joined(separator: "\n")
            let sites = argument
                .matches(in: code, range: NSRange(code.startIndex..., in: code))
                .compactMap { Range($0.range(at: 1), in: code).map { String(code[$0]) } }
            if !sites.isEmpty { found[file] = sites }
        }
        for file in Set(found.keys).union(Self.listedNames.keys).sorted() {
            XCTAssertEqual(
                found[file, default: []], Self.listedNames[file, default: []],
                "\(file): for a row that lists a workspace, quote the name in the row and add it "
                    + "to this test (testTheRowsThatListAWorkspaceQuoteItsName). Add every new "
                    + "`names:` argument to listedNames with what it holds.")
        }
    }

    /// The two hosts are what the servers report, so they sit in the app's memory and in no
    /// config the mask is seeded from.
    func testThePlatformHostRowListsTheHostsItPrints() throws {
        let config = try ConfigLoader.loadFromString("profiles:\n  jamf_pro: ws\n  platform: ws-API\n")
        let rows = ConfigDoctorService.platformHostRows(
            profile: "ws", environment: EnvironmentProfiles.resolve(config: config, workspace: "ws"),
            hosts: ("https://jss.contoso.example", "https://jamf.fabrikam.example:8443"))
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.detail.contains("jss.contoso.example"), row.detail)
        // The row prints each host without its port, so that is what the mask is told.
        for host in ["jss.contoso.example", "jamf.fabrikam.example"] {
            XCTAssertTrue(row.detail.contains(host), row.detail)
            XCTAssertTrue(row.names.contains(host), "\(host) not in \(row.names)")
        }
    }

    /// A webhook's host and the timestamp authority's print bare in the shared-config rows, from
    /// config.yaml and from the pin; the pin's copy can be a value config.yaml no longer holds.
    func testTheWebhookAndTimestampHostsOfAPinAreKnownHosts() throws {
        let pin = try XCTUnwrap(SharedConfigPin.current(fromYAML: """
            notify:
              url: https://hooks.contoso.example:8443/services/T00/B00/secret
            output:
              timestamp_authority: https://tsa.fabrikam.example/ts
            """, profile: nil))
        let hosts = CheckMasker.hosts(of: [pin, nil])
        XCTAssertTrue(hosts.contains("hooks.contoso.example:8443"), "\(hosts)")
        XCTAssertTrue(hosts.contains("hooks.contoso.example"), "\(hosts)")
        XCTAssertTrue(hosts.contains("tsa.fabrikam.example"), "\(hosts)")
        XCTAssertFalse(hosts.contains { $0.contains("secret") }, "never the path: \(hosts)")
        XCTAssertEqual(CheckMasker.hosts(of: [nil]), [])
    }

    /// The serial pattern runs before the names, and a Mac named after its serial lost half of
    /// its name to it: `ACME-serial-xxxx`, with `ACME` left.
    func testAPeersNameThatHoldsASerialIsMaskedWhole() {
        let name = "ACME-C02XK1Y2JG5H"
        let shown = CheckMasker().mask("[warn] \(name) collected here", names: [name])
        XCTAssertFalse(shown.localizedCaseInsensitiveContains("ACME"), shown)
        XCTAssertFalse(shown.contains("C02XK1Y2JG5H"), shown)
        XCTAssertTrue(shown.hasPrefix("[warn] "), shown)
        XCTAssertTrue(shown.hasSuffix(" collected here"), shown)
    }

    // MARK: - the id is a contract

    /// A script reads `id`; the fixed words of it are not another workspace's name.
    func testAWorkspaceNamedLikeAnIdWordLeavesTheFixedPartOfTheIdAlone() throws {
        let masker = prepared(workspaces: ["Shared", "Server", "Custom", "Security", "acme-prod"])
        let ids = ["shared_config.drift", "server_health.cert", "custom_ea.Foo.true_value",
                   "security_agent.Bar.column.structural"]
        let rows = ids.map {
            DoctorRow(id: $0, severity: .warn, title: "t", detail: "d", hint: nil)
        }
        let text = try CheckJSON.document(
            profile: "acme-prod", report: DoctorReport(rows: rows), masker: masker)
        for id in ["shared_config.drift", "server_health.cert", "custom_ea.", "security_agent."] {
            XCTAssertTrue(text.contains("\"\(id)"), "\(id) rewritten: \(text)")
        }
    }

    // MARK: - the escape and the refusal line

    /// The invisible format characters a terminal draws as nothing: the deprecated bidi and
    /// shaping controls, the interlinear annotation marks and the Mongolian vowel separator.
    func testTheEscapeCoversTheRestOfTheInvisibleFormatCharacters() {
        for value: UInt32 in [0x206A, 0x206F, 0x2065, 0xFFF9, 0xFFFB, 0x180E] {
            let scalar = Unicode.Scalar(value)!
            let shown = CLIRun.terminalSafe("a\(scalar)b")
            XCTAssertFalse(shown.unicodeScalars.contains(scalar), String(value, radix: 16))
            XCTAssertTrue(shown.contains("\\u"), String(value, radix: 16))
        }
        XCTAssertEqual(CLIRun.terminalSafe("Zoë\ttab"), "Zoë\ttab", "ordinary text is kept")
    }

    /// config.yaml names a key, a peer writes the key, and a key may hold a line feed.
    func testTheConfigRefusalLineIsOneLine() {
        struct Refused: LocalizedError {
            var errorDescription: String? { "key 'a\n[ok] forged row\u{202E}' is not text" }
        }
        let line = configRefusalLine(Refused())
        XCTAssertFalse(line.contains("\n"), line)
        XCTAssertFalse(line.contains("\u{202E}"), line)
        XCTAssertTrue(line.hasPrefix("[error] "), line)
    }

    func testAPathWithALineBreakIsOneLineOfText() {
        let url = URL(fileURLWithPath: "/w/inside\n[ok] forged row\u{202E}")
        let text = checkPathText(url)
        XCTAssertFalse(text.contains("\n"), text)
        XCTAssertFalse(text.contains("\u{202E}"), text)
        XCTAssertTrue(text.hasPrefix("/w/inside"), text)
    }
}
