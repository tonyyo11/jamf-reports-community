import SwiftUI
import XCTest
@testable import JamfReports

/// A `jamf_cli.data_dir` the path rules refuse is never swapped for `<workspace>/jamf-cli-data`:
/// each reader reads nothing, even with snapshots sitting in the default folder.
@MainActor
final class DataFolderRefusalTests: XCTestCase {
    private let profile = "refuseddataprof"

    /// A refused folder fails before any file is looked for, so the Audit banner for a failed
    /// read cannot say a snapshot "exists": that claim holds for neither a refused folder nor
    /// (always) a damaged file.
    func testTheAuditBannersForAFailedReadClaimNoSnapshot() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/AuditView.swift"),
            encoding: .utf8)
        XCTAssertFalse(source.contains("snapshot exists but couldn't be read"))
        XCTAssertTrue(source.contains("Couldn't read the duplicate-serials data"))
        XCTAssertTrue(source.contains("Couldn't read the mdm-command-health data"))
    }

    private func workspace(dataDir: String) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Refused-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  data_dir: \"\(dataDir)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        // A snapshot in the default folder, which a fallback would have read.
        let computers = workspace.appendingPathComponent("jamf-cli-data/computers", isDirectory: true)
        try FileManager.default.createDirectory(at: computers, withIntermediateDirectories: true)
        try Data(#"[{"id":"1","general":{"name":"Planted"}}]"#.utf8).write(
            to: computers.appendingPathComponent("computers_20261101T060000.json"))
        return workspace
    }

    private func store() -> WorkspaceStore {
        let store = WorkspaceStore(demoMode: false, tickerRegistrar: StubTickerRegistrar())
        store.profile = profile
        return store
    }

    /// A profile with no workspace is not a refused folder.
    func testNoWorkspaceIsNotARefusedFolder() {
        let none = AuditView.heldSnapshots("../escape")
        XCTAssertFalse(none.audit || none.platform || none.hygiene)
        XCTAssertNil(none.refused)
    }

    /// The Audit screen's warning names the folder. The mobile card must not add "collect again",
    /// which would refuse it too, on a Mac-only fleet as much as any other.
    func testTheAuditMobileCardDoesNotSayCollectAgainForARefusedFolder() throws {
        _ = try workspace(dataDir: "/etc")
        let found = mobileDevicesFindings(profile: profile, staleDays: 30, now: Date())
        XCTAssertFalse(found.listUnreadable)
    }

    func testTheOverviewOffersNoHeavyRefreshForARefusedFolder() throws {
        _ = try workspace(dataDir: "/etc")
        XCTAssertEqual(
            WorkspaceStore.staleTiers(profile: profile, expectedKinds: ["computers"]), [])
    }

    func testTheCollectingLineOffersNoCollectForARefusedFolder() throws {
        var signals = CollectingSignals()
        signals.folderRefusal = .folderNotUsed
        signals.peerText = "Another Mac collected this folder"
        let inputs = CollectingLine.inputs(
            health: nil, signals: signals, profile: profile, demo: false, collecting: false,
            evaluatedProfile: nil, issues: [], scheduleCovered: nil, nextDue: nil,
            canOpenAutomation: true)
        let status = try XCTUnwrap(CollectingStatus.build(inputs))
        XCTAssertEqual(status.leadText, SourcesView.dataFolderNotUsedText(.folderNotUsed))
        XCTAssertEqual(status.actions, [])
        XCTAssertTrue(status.isWarning)
        XCTAssertEqual(status.facts, [], "a shared-folder peer note would still show")
    }

    /// The collecting line never hides a schedule fault, a refused folder included.
    func testTheRefusedCollectingLineStillShowsAScheduleFault() throws {
        var signals = CollectingSignals()
        signals.folderRefusal = .folderNotUsed
        let fault = AutomationHealthIssue(
            label: "l", displayName: "Daily collect", kind: .overdue, isMulti: false,
            expectedFire: Date().addingTimeInterval(-172_800),
            lastRunFinishedAt: Date().addingTimeInterval(-432_000), lastRunExitCode: nil,
            reason: nil)
        let inputs = CollectingLine.inputs(
            health: nil, signals: signals, profile: profile, demo: false, collecting: false,
            evaluatedProfile: profile, issues: [fault], scheduleCovered: true, nextDue: nil,
            canOpenAutomation: true)
        let status = try XCTUnwrap(CollectingStatus.build(inputs))
        XCTAssertNotNil(status.fault)
        XCTAssertEqual(status.actions, [.openAutomation])
        var noRoute = inputs
        noRoute.canOpenAutomation = false
        XCTAssertEqual(try XCTUnwrap(CollectingStatus.build(noRoute)).actions, [])
    }

    func testTheCollectingLineReadsTheRefusalFromTheWorkspace() throws {
        _ = try workspace(dataDir: "/etc")
        XCTAssertEqual(CollectingSignals.refusal(for: profile), .folderNotUsed)
        _ = try workspace(dataDir: "jamf-cli-data")
        XCTAssertNil(CollectingSignals.refusal(for: profile))
    }

    func testTheOverviewChecklistOffersNoCollectForARefusedFolder() {
        let why = SourcesView.dataFolderNotUsedText(.folderNotUsed)
        let list = GettingStartedChecklist.build(
            connected: true, collected: false, customized: false, scheduled: false,
            reported: false, folderNotUsed: why)
        let step = list.steps[1]
        XCTAssertEqual(step.kind, .collect)
        XCTAssertEqual(step.detail, why)
        XCTAssertEqual(step.actionLabel, L("Config Doctor"))
        XCTAssertEqual(step.destinationTab, Tab.audit.rawValue)
    }

    /// A reason added without a catalog entry would reach the screen in English.
    func testEveryRefusalReasonHasADisplayStringInTheCatalog() throws {
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings")
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        let keys = Set(try XCTUnwrap(json["strings"] as? [String: Any]).keys)
        for reason in WorkspacePaths.RefusalReason.allCases {
            XCTAssertTrue(keys.contains(reason.shownText), "no catalog entry: \(reason)")
        }
    }

    /// The log and Config Doctor's CLI output keep the English words the screen maps.
    func testEachRefusedPathMapsToItsReason() {
        let url = URL(fileURLWithPath: "/etc")
        let cases: [(WorkspacePaths.PathError, WorkspacePaths.RefusalReason)] = [
            (.disallowedAbsolutePath(url), .reserved),
            (.worldReadableFolder(url), .worldReadable),
            (.disallowedAbsolutePath(URL(fileURLWithPath: "/tmp/x")), .outsideWorkspace),
            (.resolutionEscaped("../x", url), .escapes),
            (.symlinkedSubfolder("backups"), .symlinked),
        ]
        for (error, expected) in cases {
            XCTAssertEqual(WorkspacePaths.RefusalReason(of: error), expected, "\(error)")
            XCTAssertEqual(WorkspacePaths.refusal(of: error), expected.logText)
        }
        XCTAssertEqual(
            WorkspacePaths.RefusalReason(of: CocoaError(.fileReadNoSuchFile)), .configUnreadable)
    }

    func testTheSchoolOverviewChecklistOffersNoCollectForARefusedFolder() {
        let why = SourcesView.dataFolderNotUsedText(.folderNotUsed)
        let refused = GettingStartedChecklist.buildSchool(
            connected: true, collected: false, scheduled: false, reported: false,
            folderNotUsed: why).steps[1]
        XCTAssertEqual(refused.kind, .collect)
        XCTAssertFalse(refused.done)
        XCTAssertEqual(refused.detail, why)
        XCTAssertTrue(refused.blockedByFolder)
        XCTAssertEqual(refused.actionLabel, L("Go to Sources"))
        XCTAssertEqual(refused.destinationTab, Tab.sources.rawValue)
        let usable = GettingStartedChecklist.buildSchool(
            connected: true, collected: false, scheduled: false, reported: false).steps[1]
        XCTAssertFalse(usable.blockedByFolder)
        XCTAssertEqual(usable.actionLabel, L("Collect now"))
        XCTAssertEqual(usable.detail, L("Pull a snapshot from Jamf School to list its devices."))
    }

    func testNoScreenOffersCollectNowForARefusedFolder() async throws {
        _ = try workspace(dataDir: "/etc")
        addTeardownBlock { @MainActor in AutomationHealthModel.shared.clearWorkspaceState() }
        let store = store()
        await store.refreshDataFreshness()
        XCTAssertEqual(AutomationHealthModel.shared.dataFolderRefusal, .folderNotUsed)
        XCTAssertNil(store.collectEmptyAction(tiers: [.refresh]))
        XCTAssertNil(store.firstCollectEmptyAction())
        _ = try workspace(dataDir: "jamf-cli-data")
        await store.refreshDataFreshness()
        XCTAssertNil(AutomationHealthModel.shared.dataFolderRefusal)
        XCTAssertNotNil(store.collectEmptyAction(tiers: [.refresh]))
        XCTAssertNotNil(store.firstCollectEmptyAction())
    }

    /// The banner keeps the age of stale data and drops "run Collect" with the button.
    func testTheRefusedBannerKeepsTheAgeAndNeverSaysRunCollect() {
        let old = CacheSource.stale(at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(CollectNowBanner.shownSource(old, refused: true), old)
        XCTAssertEqual(CollectNowBanner.shownSource(.neverFetchedLive, refused: true), .fresh)
        XCTAssertEqual(
            CollectNowBanner.shownSource(.neverFetchedLive, refused: false), .neverFetchedLive)
    }

    func testTheTrackerReadsTheRefusalAndDemoReadsNothing() async throws {
        _ = try workspace(dataDir: "/etc")
        let live = await CollectingSignals.read(profile: profile, demoMode: false)
        XCTAssertEqual(live.folderRefusal, .folderNotUsed)
        let demo = await CollectingSignals.read(profile: profile, demoMode: true)
        XCTAssertNil(demo.folderRefusal)
        XCTAssertNil(CollectingSignals.refusal(for: "../escape"))
    }

    /// A School workspace has no Health Audit: Data Sources says what Config Doctor would.
    func testDataSourcesSaysTheRefusalAndTheDoctorsRemedy() throws {
        let workspace = try workspace(dataDir: "/etc")
        try "profiles:\n  jamf_school: \(profile)\njamf_cli:\n  data_dir: \"/etc\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let text = try XCTUnwrap(SourcesView.resolutionErrorText(for: profile))
        XCTAssertTrue(text.contains(WorkspacePaths.RefusalReason.reserved.shownText), text)
        XCTAssertTrue(text.contains("Use a path inside the workspace"), text)
        XCTAssertFalse(text.contains("Check the profile name"), text)
        _ = try self.workspace(dataDir: "jamf-cli-data")
        XCTAssertNil(SourcesView.resolutionErrorText(for: profile))
    }

    func testAWorkspaceWithoutHealthAuditIsNotSentToConfigDoctor() throws {
        XCTAssertFalse(Tab.schoolTabs.contains(.audit))
        XCTAssertTrue(Tab.schoolTabs.contains(.sources))
        var signals = CollectingSignals()
        signals.folderRefusal = .folderNotUsed
        let inputs = CollectingLine.inputs(
            health: nil, signals: signals, profile: profile, demo: false, collecting: false,
            evaluatedProfile: nil, issues: [], scheduleCovered: nil, nextDue: nil,
            canOpenAutomation: true, doctorAvailable: false)
        let text = try XCTUnwrap(CollectingStatus.build(inputs)).leadText
        XCTAssertFalse(text.contains("Config Doctor"), text)
        XCTAssertTrue(text.contains("Data Sources"), text)
    }

    /// Both cards' buttons leave the collect alone for a refused folder.
    func testBothOverviewCardsRouteARefusedFolderAwayFromCollect() throws {
        // The Overview collects only for an unrefused step, so a refused one with Health Audit
        // hidden reaches `default` (Data Sources) rather than a collect.
        let overview = try sourceLines("Views/OverviewView.swift")
        XCTAssertTrue(overview.contains(
            "case .collect where !step.blockedByFolder:\nrunFirstCollect()\n"))
        XCTAssertTrue(overview.contains(
            "case .collect where step.destinationTab == Tab.audit.rawValue:\n"
                + "AutomationHealthModel.shared.openConfigDoctorRequested = true\n"
                + "navigate(to: .audit)\ndefault:"))
        let school = try sourceLines("Views/SchoolOverviewView.swift")
        XCTAssertTrue(school.contains(
            "case .collect where step.blockedByFolder:\nnavigate(to: .sources)\ncase .collect:"))
        for source in [overview, school] {
            XCTAssertTrue(source.contains("folderNotUsed: refusal.map"))
        }
    }

    /// A source file with each line trimmed, for a view too large to render here.
    private func sourceLines(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/\(name)")
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
    }

    func testTheHealthStripOffersNoCollectForARefusedFolder() throws {
        let source = try sourceLines("App/ContentView.swift")
        XCTAssertTrue(source.contains("onCollectNow: collectNowAction,"))
        XCTAssertTrue(source.contains(
            "guard AutomationHealthModel.shared.dataFolderRefusal == nil else { return nil }"))
    }

    func testTheCollectBannerOffersNoButtonForARefusedFolder() async throws {
        let view = CollectNowBanner(source: .stale(at: Date(timeIntervalSinceNow: -864_000)))
            .environment(store())
        var text = try await AccessibilityTree.text(of: view, showing: "Stale data")
        XCTAssertTrue(text.contains { $0.contains("Collect now") }, "\(text)")
        AutomationHealthModel.shared.dataFolderRefusal = .folderNotUsed
        defer { AutomationHealthModel.shared.dataFolderRefusal = nil }
        text = try await AccessibilityTree.text(of: view, showing: "Stale data")
        XCTAssertTrue(text.contains { $0.contains("Stale data") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("Collect now") }, "\(text)")
        let never = VStack {
            Text(verbatim: "sentinel")
            CollectNowBanner(source: .neverFetchedLive)
        }.environment(store())
        text = try await AccessibilityTree.text(of: never, showing: "sentinel")
        XCTAssertTrue(text.contains("sentinel"), "\(text)")
        XCTAssertFalse(text.contains { $0.contains("run Collect") }, "\(text)")
        AutomationHealthModel.shared.dataFolderRefusal = nil
        text = try await AccessibilityTree.text(of: never, showing: "run Collect")
        XCTAssertTrue(text.contains { $0.contains("run Collect") }, "\(text)")
    }

    func testAProfileSwitchForgetsTheRefusal() {
        AutomationHealthModel.shared.dataFolderRefusal = .folderNotUsed
        AutomationHealthModel.shared.clearWorkspaceState()
        XCTAssertNil(AutomationHealthModel.shared.dataFolderRefusal)
    }

    func testDataSourcesStillNamesARefusedOutputFolder() throws {
        let folder = try workspace(dataDir: "jamf-cli-data")
        try "output:\n  output_dir: \"/etc\"\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let text = try XCTUnwrap(SourcesView.resolutionErrorText(for: profile))
        XCTAssertTrue(text.hasPrefix("Couldn't resolve"), text)
    }

    /// An opt-in held for confirmation is already set, and an unlisted folder hides whether it
    /// is: setting it is the remedy for neither.
    func testOnlyAHeldOptInIsNotToldToSetIt() {
        let held: [WorkspacePaths.RefusalReason] =
            [.unconfirmed, .unconfirmedRecordUnreadable, .folderNotListed]
        for reason in WorkspacePaths.RefusalReason.allCases {
            XCTAssertEqual(reason.remedy.contains("allow_absolute_paths: true"),
                           !held.contains(reason), "\(reason)")
        }
    }

    /// With the workspaces folder unlisted every opt-in reads as held, so the refusal names the
    /// folder that cannot be listed and not a setting that may already be there.
    func testAnUnlistedWorkspacesFolderIsNamedAsTheReason() throws {
        let folder = try workspace(dataDir: "jamf-cli-data")
        let workspaces = folder.deletingLastPathComponent().path
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: workspaces)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: workspaces)
        }
        let outside = URL(fileURLWithPath: "/tmp/x")
        XCTAssertEqual(
            WorkspacePaths.RefusalReason(
                of: WorkspacePaths.PathError.disallowedAbsolutePath(outside), workspace: folder),
            .folderNotListed)
    }

    /// A folder that did not read as typed is neither a refused one nor an unreadable file, on
    /// Data Sources, in a run record and on Config Doctor.
    func testAMistypedDataFolderKeepsItsOwnReasonAndRemedy() throws {
        let folder = try workspace(dataDir: "jamf-cli-data")
        let config = folder.appendingPathComponent("config.yaml")
        let text = "jamf_cli:\n  profile: p\n\tdata_dir: mine\n"
        try text.write(to: config, atomically: true, encoding: .utf8)
        let path = try XCTUnwrap(MistypedPath.find(["jamf_cli", "data_dir"], in: text))

        XCTAssertThrowsError(try WorkspacePaths.dataDir(for: profile)) { error in
            XCTAssertEqual(
                WorkspacePaths.RefusalReason(of: error, workspace: folder), .mistyped(path))
            XCTAssertEqual(WorkspacePaths.refusal(of: error), path.reason)
            XCTAssertEqual(WorkspacePaths.dataDirRefusalKind(error), .folderNotUsed)
            XCTAssertEqual(
                ConfigLoader.unreadableText(for: error), "jamf_cli.data_dir: \(path.reason)")
        }
        XCTAssertEqual(
            SourcesView.resolutionErrorText(for: profile),
            "jamf_cli.data_dir is not used on this Mac: \(path.reason). "
                + "Correct the line, then run the check again.")
        let rows = ConfigDoctorService.valueRows(
            profile: profile, config: try ConfigLoader.load(from: config))
            .filter { $0.title == "jamf_cli.data_dir" }
        XCTAssertEqual(rows.map { $0.detail.contains(path.reason) }, [true])
    }

    func testEveryReasonShowsTheLoggedWordsThroughTheCatalog() {
        for reason in WorkspacePaths.RefusalReason.allCases {
            XCTAssertEqual(reason.shownText, reason.logText, "\(reason)")
            Localization.$isPseudo.withValue(true) {
                XCTAssertTrue(reason.shownText.contains("\u{27E6}"), "\(reason)")
                XCTAssertFalse(reason.logText.contains("\u{27E6}"), "\(reason)")
            }
        }
    }

    /// The Overview's empty cards give the folder, not a collect that would refuse it.
    func testTheOverviewCardsAskForNoCollectUnderARefusedFolder() async throws {
        _ = try workspace(dataDir: "/etc")
        AutomationHealthModel.shared.dataFolderRefusal = .folderNotUsed
        defer { AutomationHealthModel.shared.dataFolderRefusal = nil }
        let step = "incomplete. " + SourcesView.dataFolderNotUsedText(.folderNotUsed)
        let view = OverviewView().environment(store())
        let text = try await AccessibilityTree.nodes(of: view) { nodes in
            let shown = nodes.flatMap(\.texts)
            return shown.contains("Since last collect") && shown.contains { $0.contains(step) }
        }.flatMap(\.texts)
        XCTAssertTrue(text.contains("Since last collect"), "\(text)")
        XCTAssertTrue(text.contains { $0.contains(step) }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("A collect writes") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("No comparison yet") }, "\(text)")
    }

    /// The audit would run, save nothing and report success.
    func testRunAuditIsOffForARefusedFolder() throws {
        let source = try sourceLines("Views/AuditView.swift")
        XCTAssertTrue(source.contains(
            ".disabled(isRunningAudit || workspace.demoMode || dataFolderRefusal != nil)"))
        XCTAssertTrue(source.contains(
            "isRunningHygiene || workspace.demoMode || dataFolderRefusal != nil)"))
        // Each also refuses a second start: Refresh reaches them while a run goes.
        // The flag is set on the next line, not inside the Task: two Refreshes arrive together.
        for flag in ["isRunningAudit", "isRunningHygiene"] {
            let guarded = "guard !workspace.demoMode, dataFolderRefusal == nil, !\(flag) "
                + "else { return }\n\(flag) = true"
            XCTAssertTrue(source.contains(guarded), flag)
        }
    }

    /// A stand-in jamf-cli that only notes what it was asked, in `calls.log` beside it.
    private func stubCLI(in folder: URL) throws -> URL {
        let calls = folder.appendingPathComponent("calls.log")
        let stub = folder.appendingPathComponent("stub-cli")
        try "#!/bin/sh\necho \"$*\" >> '\(calls.path)'\n"
            .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return stub
    }

    /// An audit, a group analysis and a collect save only under the data folder, so for a
    /// refused one they stop before jamf-cli is run, the sign-in check included.
    func testNoRunIsStartedForARefusedFolder() async throws {
        let folder = try workspace(dataDir: "/etc")
        _ = useTemporaryTickLock()
        let stub = try stubCLI(in: folder)
        let (profile, bridge) = (profile, CLIBridge())
        await ExecutableLocator.$standIn.withValue(stub) {
            for run in ["audit", "analyze", "collect"] {
                do {
                    switch run {
                    case "audit":
                        _ = try await bridge.audit(profile: profile, category: nil) { _ in }
                    case "analyze":
                        _ = try await bridge.groupHygiene(profile: profile) { _ in }
                    default:
                        _ = try await bridge.collect(profile: profile, force: true) { _ in }
                    }
                    XCTFail("\(run) ran")
                } catch CLIBridgeError.dataFolderRefused {
                } catch {
                    XCTFail("\(run): \(error)")
                }
            }
        }
        let calls = folder.appendingPathComponent("calls.log")
        XCTAssertEqual((try? String(contentsOf: calls, encoding: .utf8)) ?? "", "")
    }

    /// A workspace a collect has yet to create, or one with no config.yaml, is not refused.
    func testAFirstCollectIsNotARefusedFolder() async throws {
        let seeded = try workspace(dataDir: "jamf-cli-data")
        let bare = seeded.deletingLastPathComponent().appendingPathComponent(profile + "bare")
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        _ = useTemporaryTickLock()
        let stub = try stubCLI(in: seeded)
        let calls = seeded.appendingPathComponent("calls.log")
        let (names, bridge) = ([profile + "new", profile + "bare"], CLIBridge())
        await ExecutableLocator.$standIn.withValue(stub) {
            for name in names {
                try? FileManager.default.removeItem(at: calls)
                do {
                    _ = try await bridge.collect(profile: name, force: true) { _ in }
                } catch CLIBridgeError.dataFolderRefused {
                    XCTFail("\(name) was refused")
                } catch {
                    // The stub answers nothing; only the refusal matters here.
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: calls.path), name)
            }
        }
    }

    /// Peers read a run record and the card leaves the Mac, so neither quotes the folder or
    /// the typed value, which the error's own description does.
    func testARefusedFolderIsToldWithoutItsPathForARunRecord() {
        let planted = URL(fileURLWithPath: "/opt/jrc-refused-planted/data")
        let errors: [WorkspacePaths.PathError] = [
            .disallowedAbsolutePath(planted), .worldReadableFolder(planted),
            .resolutionEscaped("../jrc-refused-planted", planted),
            .symlinkedSubfolder("jrc-refused-planted"),
        ]
        for error in errors {
            let told = ConfigLoader.unreadableText(for: error)
            XCTAssertFalse(told.contains("jrc-refused-planted"), told)
            XCTAssertTrue(told.hasPrefix("the app does not use a folder this run needs: "), told)
        }
    }

    /// config.yaml can arrive while a collect signs in (a shared folder syncing), after the
    /// folder was asked about. The collect's own read then refuses, and peers read its record.
    func testAFolderRefusedDuringSignInKeepsItsPathOutOfTheRunRecord() async throws {
        let folder = try workspace(dataDir: "jamf-cli-data")
        let planted = folder.deletingLastPathComponent()
            .appendingPathComponent("jrc-refused-planted").path
        let stub = folder.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        printf 'jamf_cli:\\n  data_dir: "%s"\\n' '\(planted)' > '\(folder.path)/config.yaml'
        echo '{"token":"stub"}'
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        _ = useTemporaryTickLock()
        let (profile, bridge) = (profile, CLIBridge())
        try await ExecutableLocator.$standIn.withValue(stub) {
            _ = try await WorkspaceStore.recordingCollect(
                profile: profile, honesty: CollectHonestyWatcher()
            ) { recorded in
                try await bridge.collect(profile: profile, force: true, onLine: recorded)
            }
        }
        let automation = folder.appendingPathComponent("automation")
        let record = try XCTUnwrap(FileManager.default.enumerator(atPath: automation.path))
            .compactMap { $0 as? String }
            .compactMap { try? String(contentsOf: automation.appendingPathComponent($0),
                                      encoding: .utf8) }
            .joined()
        XCTAssertTrue(record.contains("collect failed: the app does not use a folder"), record)
        XCTAssertFalse(record.contains("jrc-refused-planted"), record)
    }

    /// The command line's collect: nothing is written to the refused folder or to the default
    /// one, and the run record and the failure card say why without the path. A scheduled
    /// collect takes the same `CollectRouter.run` and words its error the same way.
    func testACommandLineCollectUnderARefusedFolderRecordsAndCardsWhy() async throws {
        let folder = try workspace(dataDir: "jamf-cli-data")
        let outside = folder.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("jrc-refused-planted", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let configURL = folder.appendingPathComponent("config.yaml")
        try ("jamf_cli:\n  data_dir: \"\(outside.path)\"\n"
            + "notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n")
            .write(to: configURL, atomically: true, encoding: .utf8)
        let config = try ConfigLoader.load(from: configURL)
        _ = useTemporaryTickLock()
        let stub = try stubCLI(in: folder)
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        let recorder = try XCTUnwrap(
            ScheduledRunRecorder(
            workspace: folder, label: "com.github.tonyyo11.jamf-reports-community.refused.cli"))
        let signals = CLIRunSignals(
            profile: profile, workspace: folder, config: config,
            mode: CLIRunSignals.mode(for: .collect), kind: .collect,
            recorder: recorder, honesty: CollectHonestyWatcher(), startedAt: .testNoon)
        let profile = profile
        await ExecutableLocator.$standIn.withValue(stub) {
            do {
                try await CollectRouter.run(
                    workspace: try WorkspaceID(validating: profile),
                    tiers: Set(CollectionTier.allCases), force: true, config: config,
                    now: .testNoon, onLine: { _ in })
                XCTFail("collected")
            } catch {
                await signals.finishFailure(error)
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        let fallback = folder.appendingPathComponent("jamf-cli-data")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: fallback.path), ["computers"])
        let log = try String(contentsOf: recorder.logURL, encoding: .utf8)
        let card = WebhookCapture.posted.joined()
        for told in [log, card] {
            XCTAssertTrue(told.contains("the app does not use a folder this run needs"), told)
            XCTAssertFalse(told.contains("jrc-refused-planted"), told)
        }
    }

    /// The sidebar's line: the folder was not looked at, so nothing is said about syncing.
    func testARefusedFolderIsNotNeverSynced() throws {
        _ = try workspace(dataDir: "/etc")
        let sync = WorkspaceStore.lastSync(profile: profile)
        XCTAssertEqual(
            WorkspaceStore.syncLabel(newest: sync.newest, refused: sync.refused),
            L("Data folder not read"))
        let sidebar = try sourceLines("Views/Sidebar.swift")
        XCTAssertTrue(sidebar.contains("WorkspaceStore.lastSync(profile: profile)"))
        XCTAssertTrue(sidebar.contains(
            "syncLabel(\nnewest: sync.newest, refused: sync.refused, now: context.date)"))
    }

    /// The run functions ask the stored refusal, so the Refresh's own read has to update it: a
    /// folder mended while the load went on would otherwise start nothing and say nothing.
    func testTheRefreshReadUpdatesTheStoredRefusal() throws {
        let source = try sourceLines("Views/AuditView.swift")
        XCTAssertTrue(source.contains(
            "guard workspace.profile == asked else { return }\n"
                + "dataFolderRefusal = refused\n"
                + "guard refused == nil else { return }\nrun()"))
    }

    /// An older checklist read can resume after a newer one, so only the newest assigns.
    func testOnlyTheNewestChecklistReadAssigns() throws {
        let source = try sourceLines("Views/OverviewView.swift")
        XCTAssertTrue(source.contains(
            "guard ProfileService.isValid(profile) else { return }\n"
                + "checklistTicket += 1\nlet ticket = checklistTicket\n"))
        XCTAssertTrue(source.contains("guard !Task.isCancelled, ticket == checklistTicket,"))
    }

    /// Renders `view`, mends config.yaml once `why` shows, sends Refresh and returns the text
    /// of the screen after it.
    private func textAfterMendingAndRefresh(
        _ view: some View, folder: URL, why: String, loaded: ([String]) -> Bool
    ) async throws -> [String] {
        var mended = false
        let nodes = try await AccessibilityTree.nodes(of: view) { nodes in
            let refused = nodes.flatMap(\.texts).contains { $0.contains(why) }
            if !mended, refused {
                mended = true
                try? "jamf_cli:\n  data_dir: \"jamf-cli-data\"\n".write(
                    to: folder.appendingPathComponent("config.yaml"), atomically: true,
                    encoding: .utf8)
                NotificationCenter.default.post(name: .refreshActiveTab, object: nil)
                return false
            }
            return mended && !refused && loaded(nodes.flatMap(\.texts))
        }
        XCTAssertTrue(mended, "the refusal never showed: \(why)")
        return nodes.flatMap(\.texts)
    }

    /// Refresh reads config.yaml again, so a mended folder needs no reopening of the screen.
    func testRefreshOnAuditNoticesAMendedDataFolder() async throws {
        let why = SourcesView.dataFolderNotUsedText(.folderNotUsed)
        for (tab, never) in [(0, "Last audit: Never"), (1, "Last analysis: Never")] {
            let folder = try workspace(dataDir: "/etc")
            let text = try await textAfterMendingAndRefresh(
                AuditView(selectedTab: tab).environment(store()), folder: folder, why: why,
                loaded: { $0.contains(never) })
            XCTAssertFalse(text.contains { $0.contains(why) }, "\(tab): \(text)")
            XCTAssertTrue(text.contains(never), "\(tab): \(text)")
        }
    }

    func testRefreshOnDataSourcesNoticesAMendedDataFolder() async throws {
        let folder = try workspace(dataDir: "/etc")
        let why = WorkspacePaths.RefusalReason.reserved.shownText
        let cached = { (texts: [String]) in texts.contains { $0.contains("1 cached") } }
        let text = try await textAfterMendingAndRefresh(
            SourcesView().environment(store()), folder: folder, why: why, loaded: cached)
        XCTAssertFalse(text.contains { $0.contains(why) }, "\(text)")
        XCTAssertTrue(cached(text), "\(text)")
    }

    /// A second workspace beside `folder`, with a usable data folder.
    private func workspaceBeside(_ folder: URL) throws -> String {
        let name = profile + "b"
        let other = folder.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "jamf_cli:\n  data_dir: \"jamf-cli-data\"\n".write(
            to: other.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        return name
    }

    /// Shows an Audit tab, runs `act` once it has been up a moment, and returns the status line
    /// each of the `asked` Refreshes left when it decided. A started run sets the line before
    /// the decision is told, and is then waited for, so none outlives the test.
    private func statusAfterRefresh(
        tab: Int, store: WorkspaceStore, asked: Int = 1, act: () -> Void
    ) async throws -> [String?] {
        var decided: [String?] = []
        AuditView.refreshDecided = { decided.append(store.globalStatus) }
        defer { AuditView.refreshDecided = nil }
        let host = NSHostingView(rootView: AuditView(selectedTab: tab).environment(store))
        host.frame = NSRect(
            x: 0, y: 0, width: PageScaffold<EmptyView>.minSupportedWidth, height: 3000)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        var turns = 0
        let deadline = ContinuousClock.now + .seconds(60)
        while decided.count < asked, ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            turns += 1
            if turns == 10 { act() }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(decided.count, asked, "tab \(tab): the Refresh never decided")
        while decided.contains(where: { $0 != nil }), store.toast == nil,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        return decided
    }

    private func refresh() {
        NotificationCenter.default.post(name: .refreshActiveTab, object: nil)
    }

    func testARefreshAskedInOneWorkspaceRunsNothingInTheNext() async throws {
        for tab in [0, 1] {
            let other = try workspaceBeside(try workspace(dataDir: "jamf-cli-data"))
            let store = store()
            let status = try await statusAfterRefresh(tab: tab, store: store) {
                refresh()
                store.profile = other
            }
            XCTAssertEqual(status, [nil], "\(tab)")
            XCTAssertNil(store.toast, "\(tab): \(store.toast?.message ?? "")")
        }
    }

    /// The control for the test above: the same Refresh with no switch does run.
    func testARefreshOnAuditRunsInTheWorkspaceItWasAskedIn() async throws {
        for (tab, started) in [(0, "audit · "), (1, "group-tools analyze · ")] {
            _ = try workspace(dataDir: "jamf-cli-data")
            let store = store()
            let status = try await statusAfterRefresh(tab: tab, store: store) { refresh() }
            XCTAssertEqual(status, [started + profile], "\(tab)")
            // A run with no jamf-cli ends in a failure toast.
            XCTAssertNotNil(store.toast, "\(tab)")
        }
    }

    /// A collect that ends while the Refresh loads brings a newer load of the same workspace;
    /// the run it was asked for still happens.
    func testARefreshStillRunsWhenACollectEndsWhileItLoads() async throws {
        for (tab, started) in [(0, "audit · "), (1, "group-tools analyze · ")] {
            _ = try workspace(dataDir: "jamf-cli-data")
            let store = store()
            let status = try await statusAfterRefresh(tab: tab, store: store) {
                refresh()
                store.beginCollect(for: store.profile)
                store.endCollect(for: store.profile)
            }
            XCTAssertEqual(status, [started + profile], "\(tab)")
            XCTAssertNotNil(store.toast, "\(tab)")
        }
    }

    /// Two Refreshes over a refused folder: the first one's load is replaced before it has read
    /// the folder, and still nothing runs.
    func testTwoRefreshesOverARefusedFolderRunNothing() async throws {
        for tab in [0, 1] {
            _ = try workspace(dataDir: "/etc")
            let store = store()
            let status = try await statusAfterRefresh(tab: tab, store: store, asked: 2) {
                refresh()
                refresh()
            }
            XCTAssertEqual(status, [nil, nil], "\(tab)")
            XCTAssertNil(store.toast, "\(tab): \(store.toast?.message ?? "")")
        }
    }

    func testAHiddenHealthAuditSendsTheRefusedCollectStepToDataSources() async throws {
        _ = try workspace(dataDir: "/etc")
        let defaults = try healthAuditHidden()
        AutomationHealthModel.shared.dataFolderRefusal = .folderNotUsed
        defer { AutomationHealthModel.shared.dataFolderRefusal = nil }
        let store = store()
        store.profiles = [JamfCLIProfile(name: profile, url: "", schedules: 0, status: .idle)]
        let why = SourcesView.dataFolderNotUsedText(.folderNotUsed, doctorAvailable: false)
        let view = OverviewView().environment(store).defaultAppStorage(defaults)
        let text = try await AccessibilityTree.text(of: view, showing: "incomplete. " + why)
        XCTAssertTrue(text.contains { $0.contains("incomplete. " + why) }, "\(text)")
        XCTAssertTrue(text.contains("Go to Sources"), "\(text)")
        // The parenthesised form is the checklist's and the header line's own sentence; the
        // cards' reasons are built in services that do not see hidden tabs.
        XCTAssertFalse(text.contains { $0.contains("(Config Doctor says why)") }, "\(text)")
    }

    private func healthAuditHidden() throws -> UserDefaults {
        let suite = "JRC-Refused-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(InMemoryDefaults(suiteName: suite))
        defaults.set(Tab.audit.rawValue, forKey: "hiddenTabs")
        return defaults
    }

    func testAHiddenHealthAuditKeepsDevicesAndDataSourcesFromConfigDoctor() async throws {
        _ = try workspace(dataDir: "/etc")
        let defaults = try healthAuditHidden()
        let why = SourcesView.dataFolderNotUsedText(.folderNotUsed, doctorAvailable: false)
        var text = try await AccessibilityTree.text(
            of: DeviceListView().environment(store()).defaultAppStorage(defaults), showing: why)
        XCTAssertTrue(text.contains { $0.contains(why) }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("Config Doctor") }, "\(text)")
        text = try await AccessibilityTree.text(
            of: SourcesView().environment(store()).defaultAppStorage(defaults),
            showing: "Data folder not read")
        XCTAssertTrue(text.contains { $0.contains("Data folder not read") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("(Config Doctor says why)") }, "\(text)")
    }

    /// The other screens with the card share the view that reads tab visibility.
    func testEveryRefusedFolderCardReadsTabVisibility() throws {
        for name in ["DDMBlueprint", "DeviceList", "Outreach", "Patch", "Updates"] {
            let source = try sourceLines("Views/\(name)View.swift")
            XCTAssertTrue(source.contains("RefusedFolderCard("), name)
            XCTAssertFalse(source.contains("ReadFailureCard(refusedFolder:"), name)
        }
        // (5) A managed change of hidden tabs rebuilds the checklist under the Overview.
        XCTAssertTrue(try sourceLines("Views/OverviewView.swift").contains(
            ".onChange(of: hiddenTabsRaw) { _, _ in Task { await reloadChecklist() } }"))
    }

    /// A refused move to Health Audit must not leave Config Doctor asked for on a later visit.
    func testARefusedMoveToAuditDropsTheConfigDoctorRequest() throws {
        XCTAssertTrue(try sourceLines("App/ContentView.swift").contains(
            "if newTab == .audit {\n"
                + "AutomationHealthModel.shared.openConfigDoctorRequested = false\n}"))
    }

    func testBothChecklistsRebuildWhenTheRefusalChanges() throws {
        for file in ["Views/OverviewView.swift", "Views/SchoolOverviewView.swift"] {
            XCTAssertTrue(
                try sourceLines(file).contains(".onChange(of: collecting.folderRefusal)"), file)
        }
    }

    func testDevicesNamesARefusedFolderAndAsksForNoCollect() async throws {
        for school in [false, true] {
            let folder = try workspace(dataDir: "/etc")
            if school {
                try "profiles:\n  jamf_school: \(profile)\njamf_cli:\n  data_dir: \"/etc\"\n"
                    .write(to: folder.appendingPathComponent("config.yaml"), atomically: true,
                           encoding: .utf8)
            }
            let store = store()
            store.refreshEnvironmentProducts()
            let why = SourcesView.dataFolderNotUsedText(
                .folderNotUsed, doctorAvailable: !school)
            let text = try await AccessibilityTree.text(
                of: DeviceListView().environment(store), showing: why)
            XCTAssertTrue(text.contains { $0.contains(why) }, "school \(school): \(text)")
            XCTAssertFalse(
                text.contains { $0.contains("Collect data to list") }, "school \(school): \(text)")
        }
    }

    func testTheLaunchAuditSweepRunsNoAuditForARefusedFolder() async throws {
        actor Calls { var count = 0; func hit() { count += 1 } }
        for (folder, expected) in [("/etc", 0), ("jamf-cli-data", 1)] {
            _ = try workspace(dataDir: folder)
            let calls = Calls()
            await store().autoRefreshAuditIfStale(audit: { _ in await calls.hit(); return 0 })
            let count = await calls.count
            XCTAssertEqual(count, expected, folder)
        }
    }

    /// Data Sources does not send a School workspace to itself for the reason.
    func testDataSourcesDoesNotSendYouToDataSources() async throws {
        let folder = try workspace(dataDir: "/etc")
        try "profiles:\n  jamf_school: \(profile)\njamf_cli:\n  data_dir: \"/etc\"\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let text = try await AccessibilityTree.text(
            of: SourcesView().environment(store()), showing: "Data folder not read")
        XCTAssertTrue(text.contains { $0.contains("Data folder not read") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("(Data Sources says why)") }, "\(text)")
        XCTAssertTrue(
            text.contains { $0.contains(WorkspacePaths.RefusalReason.reserved.shownText) },
            "\(text)")
    }

    func testConfigDoctorSaysWhyTheDataFolderIsRefused() throws {
        func row() -> DoctorRow? {
            ConfigDoctorService.run(profile: profile, includeProbes: false)
                .rows.first { $0.id == "config.value.jamf_cli.data_dir" }
        }
        _ = try workspace(dataDir: "jamf-cli-data")
        XCTAssertNil(row())
        _ = try workspace(dataDir: "/etc")
        let refused = try XCTUnwrap(row())
        XCTAssertEqual(refused.severity, .warn)
        XCTAssertTrue(
            refused.detail.contains("that folder is reserved by macOS or holds credentials"),
            refused.detail)
        XCTAssertEqual(refused.hint?.contains("allow_absolute_paths"), true)
        _ = try workspace(dataDir: "../outside")
        XCTAssertEqual(
            row()?.detail.contains("a relative path must stay inside the workspace"), true)
    }

    /// A refused folder is findings nobody could read, not an audit or analysis never run.
    func testTheAuditSaysTheFolderIsRefusedAndNotThatNothingRan() async throws {
        _ = try workspace(dataDir: "/etc")
        let refused = SourcesView.dataFolderNotUsedText(.folderNotUsed)
        for (tab, header) in [(0, "Last audit: not read"), (1, "Last analysis: not read")] {
            let text = try await AccessibilityTree.text(
                of: AuditView(selectedTab: tab).environment(store()), showing: header)
            XCTAssertTrue(text.contains { $0.contains(refused) }, "\(tab): \(text)")
            XCTAssertTrue(text.contains { $0.contains(header) }, "\(tab): \(text)")
            for claim in ["No audit findings yet", "No unused groups identified"] {
                XCTAssertFalse(text.contains { $0.contains(claim) }, "\(tab): \(text)")
            }
        }
    }

    /// The collect refuses the same folder, so the screen names the setting and offers none.
    private func assertNamesTheFolderAndOffersNoCollect(_ view: some View) async throws {
        _ = try workspace(dataDir: "/etc")
        let text = try await AccessibilityTree.text(
            of: view.environment(store()), showing: "Data folder not read")
        XCTAssertTrue(text.contains { $0.contains("Data folder not read") }, "\(text)")
        XCTAssertTrue(text.contains { $0.contains("jamf_cli.data_dir is not used") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("Collect now") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("jamf-reports collect") }, "\(text)")
    }

    func testDDMBlueprintsOffersNoCollectForARefusedFolder() async throws {
        try await assertNamesTheFolderAndOffersNoCollect(DDMBlueprintView())
    }

    func testOutreachOffersNoCollectForARefusedFolder() async throws {
        try await assertNamesTheFolderAndOffersNoCollect(OutreachView())
    }

    func testPatchOffersNoCollectForARefusedFolder() async throws {
        try await assertNamesTheFolderAndOffersNoCollect(PatchView())
    }

    func testUpdatesOffersNoCollectForARefusedFolder() async throws {
        try await assertNamesTheFolderAndOffersNoCollect(UpdatesView())
    }

    func testRefusedDataFolderReadsNothingFromTheDefaultFolder() throws {
        _ = try workspace(dataDir: "/etc")
        XCTAssertThrowsError(try WorkspacePaths.dataDir(for: profile), "a system folder is refused")

        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertTrue(inventory.devices.isEmpty, "the planted default-folder Mac is not read")
        XCTAssertEqual(inventory.warnings.filter { $0.hasPrefix("jamf_cli.data_dir is not used: ") }
                        .count, 1, "\(inventory.warnings)")
        XCTAssertFalse(inventory.warnings.contains { $0.contains("/etc") }, "never the typed value")
        XCTAssertTrue(DeviceInventoryService.sourceDates(profile: profile, demoMode: false).isEmpty)
        XCTAssertNil(DeviceInventoryService.cachedComputerRecordsSplit(profile: profile))

        XCTAssertTrue(SourcesView.newestSnapshots(kinds: ["computers"], profile: profile).isEmpty)
    }

    /// Outreach has its own empty state: a refused folder is not "none collected".
    func testARefusedFolderIsNotNoInventoryOnOutreach() throws {
        _ = try workspace(dataDir: "/etc")
        let snapshot = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        XCTAssertTrue(snapshot.notRead?.hasPrefix("jamf_cli.data_dir is not used: ") ?? false,
                      "\(snapshot.unreadable)")
    }

    /// A refused data folder is a read that did not happen: the three loaders that own an
    /// unreadable state say so, instead of "nothing detected", and the fleet DDM count is
    /// unknown, not zero. A profile with no workspace has collected nothing.
    func testARefusedFolderRoutesDDMBlueprintsToUnreadableNotToLockedOrEmpty() throws {
        _ = try workspace(dataDir: "/etc")
        let unreadable = DDMBlueprintView.deviceDataUnreadable(
            DDMDeviceStatusService.load(profile: profile),
            fleetCounts: DDMDeviceStatusService.fleetDDMCounts(profile: profile))
        XCTAssertTrue(unreadable)
        for platform in [false, true] {
            XCTAssertEqual(
                DDMBlueprintView.decideLockState(
                    isDemoMode: false, platformAvailable: platform, hasPlatformData: false,
                    hasDeviceData: false, ddmEnabledCount: 0, hasDeviceSnapshot: false,
                    deviceUnreadable: unreadable), .unreadable, "platform: \(platform)")
        }
    }

    func testRefusedDataFolderReadsAsUnreadableNotAsNothingDetected() throws {
        _ = try workspace(dataDir: "/etc")
        XCTAssertTrue(DuplicateSerialService.load(profile: profile).readFailed)
        XCTAssertTrue(MDMCommandHealthService.load(profile: profile).readFailed)
        XCTAssertTrue(DDMDeviceStatusService.load(profile: profile).readFailed)
        XCTAssertNil(DDMDeviceStatusService.fleetDDMCounts(profile: profile))
        // The mSCP baselines come from the same folder: a refused one is not "no results yet",
        // which would hand the screen to the proxy as if nothing had been collected.
        let baselines = [
            ComplianceBaselineConfig(name: "STIG", failuresCountColumn: "stig", ruleCount: nil)]
        XCTAssertTrue(
            MSCPComplianceService.loadChecked(profile: profile, baselines: baselines).unreadable)

        let none = "noworkspaceprof"
        XCTAssertFalse(
            MSCPComplianceService.loadChecked(profile: none, baselines: baselines).unreadable)
        XCTAssertFalse(DuplicateSerialService.load(profile: none).readFailed)
        XCTAssertFalse(MDMCommandHealthService.load(profile: none).readFailed)
        XCTAssertFalse(DDMDeviceStatusService.load(profile: none).readFailed)
        XCTAssertEqual(DDMDeviceStatusService.fleetDDMCounts(profile: none)?.total, 0)
    }

    /// The Patch Compliance and OS Updates loaders: a refused folder is a summary and a scan that
    /// could not be read, which the screens say apart from "No patch data yet", and a profile
    /// with no workspace is still a collect never run.
    func testARefusedDataFolderIsUnreadableToPatchComplianceAndOSUpdates() throws {
        _ = try workspace(dataDir: "/etc")
        let patch = PatchStatusService.load(profile: profile)
        XCTAssertTrue(patch.summaryUnreadable)
        XCTAssertTrue(patch.failuresUnreadable)
        XCTAssertEqual(PatchView.emptyTitle(patch), "Patch status could not be read")
        let update = UpdateStatusService.load(profile: profile)
        XCTAssertTrue(update.summaryUnreadable)
        XCTAssertTrue(update.scanFailuresUnreadable)
        XCTAssertEqual(UpdatesView.screenState(update), .summaryUnreadable)

        let none = "noworkspaceprof"
        XCTAssertFalse(PatchStatusService.load(profile: none).summaryUnreadable)
        XCTAssertEqual(PatchView.emptyTitle(PatchStatusService.load(profile: none)),
                       "No patch data yet")
        let unrun = UpdateStatusService.load(profile: none)
        XCTAssertFalse(unrun.summaryUnreadable)
        XCTAssertEqual(UpdatesView.screenState(unrun), .neverCollected)

        // A valid name with no folder yet reads an empty folder; a name `WorkspaceID` refuses is
        // no workspace at all, and the loaders' `hasWorkspace` guard is what keeps it "never
        // collected" instead of a refused folder.
        for invalid in ["", "../escape"] {
            XCTAssertFalse(PatchStatusService.load(profile: invalid).summaryUnreadable, invalid)
            XCTAssertFalse(UpdateStatusService.load(profile: invalid).summaryUnreadable, invalid)
        }
    }

    /// The School and Mobile screens: a refused folder is lists that could not be read, not a
    /// product that collected nothing.
    func testARefusedDataFolderIsUnreadableToTheSchoolAndMobileScreens() throws {
        _ = try workspace(dataDir: "/etc")
        let school = SchoolFleetService.load(profile: profile)
        XCTAssertTrue(school.unreadable.contains(SchoolFleetService.devicesKind))
        XCTAssertFalse(school.nothingCollected)
        XCTAssertFalse(school.hasCollectedSnapshot, "a refused folder proves no collect")
        XCTAssertNotNil(SchoolDeviceHealth(school, scanTurnedOff: false))
        XCTAssertTrue(MobileFleetService.load(profile: profile).inventoryUnreadable)

        for none in ["noworkspaceprof", "../escape"] {
            XCTAssertTrue(SchoolFleetService.load(profile: none).nothingCollected, none)
            XCTAssertFalse(MobileFleetService.load(profile: none).inventoryUnreadable, none)
        }
    }

    func testTheDefaultDataFolderIsNotReadAsUnreadable() throws {
        _ = try workspace(dataDir: "jamf-cli-data")
        XCTAssertFalse(PatchStatusService.load(profile: profile).summaryUnreadable)
        XCTAssertFalse(UpdateStatusService.load(profile: profile).summaryUnreadable)
        XCTAssertFalse(DuplicateSerialService.load(profile: profile).readFailed)
        XCTAssertFalse(MDMCommandHealthService.load(profile: profile).readFailed)
        XCTAssertFalse(DDMDeviceStatusService.load(profile: profile).readFailed)
        XCTAssertEqual(DDMDeviceStatusService.fleetDDMCounts(profile: profile)?.total, 1)
    }

    /// The Data Sources date and the inventory's collected date are the stamp in the file name,
    /// and a manifest or a `.partial` file beside it is not a newer snapshot.
    func testTheNewestSnapshotIsDatedByItsStampAndSkipsAManifest() throws {
        let workspace = try workspace(dataDir: "jamf-cli-data")
        let computers = workspace.appendingPathComponent("jamf-cli-data/computers")
        try Data("{}".utf8).write(to: computers.appendingPathComponent(SnapshotManifest.fileName))
        try Data("[]".utf8).write(
            to: computers.appendingPathComponent("computers_20261102T060000.json.partial"))
        let stamp = try XCTUnwrap(CloudStorage.snapshotTimestamp(stem: "computers_20261101T060000"))

        XCTAssertEqual(
            SourcesView.newestSnapshots(kinds: ["computers"], profile: profile)["computers"], stamp)
        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(inventory.generatedDate, stamp)
    }

    /// Across a kind's old and new folder names the stamp in a name still beats a file time:
    /// the Data Sources date is the one the inventory's picker would take.
    func testAStampedSnapshotBeatsAnUnstampedOneUnderAnOlderFolderName() throws {
        let workspace = try workspace(dataDir: "jamf-cli-data")
        let older = workspace.appendingPathComponent("jamf-cli-data/computers-list")
        try FileManager.default.createDirectory(at: older, withIntermediateDirectories: true)
        let unstamped = older.appendingPathComponent("computers-list.json")
        try Data("[]".utf8).write(to: unstamped)
        let stamp = try XCTUnwrap(CloudStorage.snapshotTimestamp(stem: "computers_20261101T060000"))
        try FileManager.default.setAttributes(
            [.modificationDate: stamp.addingTimeInterval(10 * 86_400)],
            ofItemAtPath: unstamped.path)

        XCTAssertEqual(
            SourcesView.newestSnapshots(kinds: ["computers"], profile: profile)["computers"], stamp)
        XCTAssertEqual(
            DeviceInventoryService.load(profile: profile, demoMode: false).generatedDate, stamp)
    }

    /// The same workspace with the default data folder reads the Mac, so the test above is
    /// about the refusal, not a broken fixture.
    func testTheDefaultDataFolderStillReads() throws {
        _ = try workspace(dataDir: "jamf-cli-data")
        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(inventory.devices.count, 1)
        XCTAssertFalse(SourcesView.newestSnapshots(kinds: ["computers"], profile: profile).isEmpty)
    }

    /// The device-detail cache's old fixed folder is read only beside a data folder that
    /// resolved, never under a refused one.
    func testTheLegacyDeviceCacheIsNotReadUnderARefusedDataFolder() async throws {
        let workspace = try workspace(dataDir: "/etc")
        let legacy = workspace.appendingPathComponent("jamf-cli-data/devices", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data(#"{"general":{"name":"Planted"}}"#.utf8)
            .write(to: legacy.appendingPathComponent(deviceCacheFilename("C02TEST")))
        let profile = self.profile
        let result = await CLIBridge().singleDeviceDetail(
            profile: profile, deviceID: "C02TEST", cacheSubdir: "devices",
            jamfCLIArgs: { ["pro", "device", $0] }, locateJamfCLI: { nil })
        XCTAssertNil(result, "the planted legacy cache is not read")
    }

    /// The three Trends backfills leave the summaries as recorded under a refused data folder,
    /// with a mobile snapshot in the default folder that a fallback would have read.
    func testTheTrendsBackfillsLeaveSummariesAsRecorded() throws {
        let workspace = try workspace(dataDir: "/etc")
        let config = "jamf_cli:\n  data_dir: \"/etc\"\nsecurity_agents:\n  - name: \"EDR\"\n"
            + "    column: \"EDR\"\n    connected_value: \"Running\"\n"
        try config.write(to: workspace.appendingPathComponent("config.yaml"), atomically: true,
                         encoding: .utf8)
        let mobile = workspace.appendingPathComponent(
            "jamf-cli-data/mobile-devices-list", isDirectory: true)
        try FileManager.default.createDirectory(at: mobile, withIntermediateDirectories: true)
        try Data(#"[{"general":{"managed":true},"hardware":{"model":"iPad"}}]"#.utf8)
            .write(to: mobile.appendingPathComponent("mobile-devices-list_20261101T060000.json"))
        let summary = try SummaryJSONParser.decode(Data(
            #"{"date":"2026-11-01","totalDevices":3,"source":"jamf-cli","patchPct":50}"#.utf8))
        XCTAssertNil(TrendStore.resolvingMobile([summary], profile: profile).first?.mobile)
        XCTAssertNil(TrendStore.resolvingAgentCoverage([summary], profile: profile)
            .first?.securityAgentCoverage)
        let patched = TrendStore.resolvingPatch([summary], profile: profile).first
        XCTAssertEqual(patched?.patchPct, 50)
        XCTAssertEqual(patched?.patchPctBasis, summary.patchPctBasis)
    }

    /// `check` names the refusal through the one seam, never the raw path error.
    func testCheckWarnsAboutTheRefusedDataFolder() throws {
        _ = try workspace(dataDir: "/etc")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("check-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        let saved = dup(2)
        fflush(stderr)
        dup2(handle.fileDescriptor, 2)
        _ = runCheck(profile: profile)
        fflush(stderr)
        dup2(saved, 2)
        close(saved)
        try handle.close()
        let text = try String(contentsOf: output, encoding: .utf8)
        XCTAssertTrue(text.contains("[warn] jamf_cli.data_dir is not used: "), text)
        XCTAssertFalse(text.contains("/etc"), "the typed value is not echoed")
    }
}
