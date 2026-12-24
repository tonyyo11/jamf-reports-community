import XCTest
import os
@testable import JamfReports

/// Text the app stores or hands on with no one to tell is left out when something that names what
/// to hide could not be read: the names in it cannot all be hidden.
final class SharedTextGapTests: XCTestCase {
    private static let label = "com.github.tonyyo11.jamf-reports-community.acme.daily-report"
    private static let notShown = "names to hide could not be read"

    private var root: URL!
    private var workspace: URL!
    private var xdgBefore: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-shared-text-\(UUID().uuidString)", isDirectory: true)
        root = folder
        workspace = folder.appendingPathComponent("acme", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: acme\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
        xdgBefore = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        setenv("XDG_CONFIG_HOME", folder.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        if let xdgBefore { setenv("XDG_CONFIG_HOME", xdgBefore, 1) } else {
            unsetenv("XDG_CONFIG_HOME")
        }
        try super.tearDownWithError()
    }

    /// The workspace's config.yaml names logins to hide; locked, they cannot be gathered.
    private func lockConfig() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let path = workspace.appendingPathComponent("config.yaml").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
    }

    /// This Mac's own record of `workspace` is there and does not read.
    private func damageTheRecord(of workspace: URL) throws {
        let url = try XCTUnwrap(SharedConfigPin.storeURL(
            workspace: workspace.lastPathComponent, appSupport: AppSupport.directory()))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a pin".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    }

    /// A workspace of its own name, so its record on this Mac is this test's alone.
    private func workspaceNamingAProtectLogin() throws -> URL {
        let folder = root.appendingPathComponent(
            "gaprecord-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("protect:\n  enabled: true\n  profile: peerteam-protect\n".utf8)
            .write(to: folder.appendingPathComponent("config.yaml"))
        return folder
    }

    func testARunRecordStillHidesConfigLoginsWhenOnlyThisMacsRecordIsUnreadable() throws {
        let folder = try workspaceNamingAProtectLogin()
        try damageTheRecord(of: folder)

        let line = RunRecordLogins(workspace: folder)
            .hiding(in: "[warn] asked peerteam-protect, confirm it in Config Doctor")

        XCTAssertFalse(line.contains("peerteam"), line)
        XCTAssertTrue(line.contains("confirm it in Config Doctor"), line)
    }

    func testARunRecordIsStillWithheldWhenConfigIsUnreadBesideAnUnreadableRecord() throws {
        let folder = try workspaceNamingAProtectLogin()
        try damageTheRecord(of: folder)
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let path = folder.appendingPathComponent("config.yaml").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }

        let line = RunRecordLogins(workspace: folder)
            .hiding(in: "[warn] asked peerteam-protect, confirm it in Config Doctor")

        XCTAssertEqual(line, "[warn] " + AttentionItem.withheldText)
    }

    /// Only run-record text is let through: status text and AI input still go unshown.
    func testAStatusItemIsStillWithheldWhenOnlyThisMacsRecordIsUnreadable() throws {
        let folder = try workspaceNamingAProtectLogin()
        try damageTheRecord(of: folder)

        let stored = AttentionItem.sanitized("peerteam said no", profile: folder.lastPathComponent)

        XCTAssertFalse(stored.contains("peerteam"), stored)
        XCTAssertTrue(stored.contains(Self.notShown), stored)
    }

    func testAStatusItemKeepsItsTextWhenEveryNameWasGathered() {
        let stored = AttentionItem.sanitized("peerteam said no", profile: "acme")

        XCTAssertEqual(stored, "peerteam said no")
    }

    func testAStatusItemLeavesItsTextOutWhenANameWentUnread() throws {
        try lockConfig()

        let stored = AttentionItem.sanitized("peerteam said no", profile: "acme")

        XCTAssertFalse(stored.contains("peerteam"), stored)
        XCTAssertTrue(stored.contains(Self.notShown), stored)
    }

    /// Other Macs and headless runs read the status file: what is stored is English whatever the
    /// app's language is, and a screen translates it.
    func testTheStoredLineIsEnglishWhateverTheAppsLanguage() throws {
        try lockConfig()

        let stored = Localization.$isPseudo.withValue(true) {
            AttentionItem.sanitized("peerteam said no", profile: "acme")
        }

        XCTAssertEqual(stored, "Not shown: something that lists names to hide could not be read.")
    }

    func testARunRecordKeepsAMarkerAndNoTextWhenItsLoginsWentUnread() throws {
        try lockConfig()
        let recorder = try XCTUnwrap(
            ScheduledRunRecorder(workspace: workspace, label: Self.label))

        recorder.record("[fail] could not sign in as jdoe")

        let log = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertFalse(log.contains("jdoe"), log)
        XCTAssertTrue(log.contains("[fail] "), log)
        XCTAssertTrue(log.contains(Self.notShown), log)
    }

    func testARunRecordOpenedOffTheMainActorKnowsItsLoginsWentUnread() async throws {
        try lockConfig()
        let folder: URL = workspace
        let opened = await ScheduledRunRecorder.opened(workspace: folder, label: Self.label)
        let recorder = try XCTUnwrap(opened)

        recorder.record("[fail] could not sign in as jdoe")

        let log = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertFalse(log.contains("jdoe"), log)
        XCTAssertTrue(log.contains(Self.notShown), log)
    }

    func testAFailureExplanationIsGivenNoRunTextWhenANameWentUnread() throws {
        try lockConfig()

        let input = RunFailureInput.build(
            label: "peerteam nightly", exitCode: 1, runDate: Date(),
            rawLog: "[fail] peerteam said no", profile: "acme")

        XCTAssertFalse(input.label.contains("peerteam"), input.label)
        XCTAssertFalse(input.redactedLogExcerpt.contains("peerteam"), input.redactedLogExcerpt)
        XCTAssertTrue(input.redactedLogExcerpt.contains(Self.notShown), input.redactedLogExcerpt)
    }

    func testASchoolCheckGivesNoMessageOfJamfCLIWhenANameWentUnread() throws {
        try lockConfig()
        let body = try JSONSerialization.data(
            withJSONObject: ["error": "request failed", "message": "peerteam said no"])

        let verdict = SchoolPlatformCheck.verdict((1, body), profile: "acme")

        XCTAssertFalse(verdict.message.contains("peerteam"), verdict.message)
        XCTAssertTrue(verdict.message.contains(Self.notShown), verdict.message)
    }

    /// The check runs as the School login and hides the names of the workspace it is set up for.
    func testTheSchoolCheckRunsAsTheLoginAndHidesTheWorkspacesNames() async throws {
        try lockConfig()
        let body = try JSONSerialization.data(
            withJSONObject: ["error": "request failed", "message": "peerteam said no"])

        let verdict = await SchoolPlatformCheck.run(profile: "acme-school", workspace: "acme") {
            $0.contains("acme-school") ? (1, body) : nil
        }

        XCTAssertFalse(verdict.message.contains("peerteam"), verdict.message)
        XCTAssertTrue(verdict.message.contains(Self.notShown), verdict.message)
    }

    /// `fleet-reports.log` sits on the workspaces root other Macs read.
    func testTheFleetLogLineOfAFailedReportHidesNamesOrKeepsNoText() throws {
        let group = ReportGroup(name: "lab", workspaces: ["acme"])
        let error = NSError(
            domain: "t", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "no answer for jdoe@example.com"])

        let line = consolidatedFailureLine(group: group, error: error)
        XCTAssertTrue(line.hasPrefix("[warn] consolidated report for "), line)
        XCTAssertFalse(line.contains("jdoe@example.com"), line)

        try lockConfig()
        XCTAssertEqual(
            consolidatedFailureLine(group: group, error: error),
            "[warn] consolidated report failed (t 1). " + AttentionItem.withheldText)
    }

    /// The group's label is hidden in the shared lines, as its members' names are.
    func testTheFleetLogLinesHideTheGroupsLabel() throws {
        let group = ReportGroup(name: "harbor-east", workspaces: ["acme"])
        let folder = try XCTUnwrap(root).appendingPathComponent("_fleet-reports")
        var logged: [String] = []
        try emitFleetFiles(
            group: group, lookbackDays: 7, timestamp: "t", outputDir: folder,
            say: { _ in }, log: { logged.append($0) })
        XCTAssertEqual(logged.count, 1, "\(logged)")
        XCTAssertFalse(logged.joined().contains("harbor-east"), "\(logged)")

        let failed = consolidatedFailureLine(group: group, error: NSError(domain: "t", code: 1))
        XCTAssertTrue(failed.hasPrefix("[warn] consolidated report for "), failed)
        XCTAssertFalse(failed.contains("harbor-east"), failed)
    }

    /// The line a failed run keeps and writes is the shared one, not the error as thrown.
    func testAFailedConsolidatedReportKeepsAndLogsTheSharedLine() throws {
        let summaries = workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        let day = DailySummary(
            date: "2026-12-21", totalDevices: 10, fileVaultPct: 90, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        try JSONEncoder().encode(day)
            .write(to: summaries.appendingPathComponent("summary_2026-12-21.json"))
        // A folder that takes no new file fails the report; its log is there already.
        let reports = try XCTUnwrap(root).appendingPathComponent("_fleet-reports")
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let log = reports.appendingPathComponent(FleetReportEmitter.logFileName)
        try Data().write(to: log)
        try XCTSkipIf(getuid() == 0, "a read-only folder does not stop root")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: reports.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: reports.path)
        }
        var policy = AutomationPolicy()
        policy.reportGroups = [ReportGroup(name: "harbor-east", workspaces: ["acme"])]
        let recorded = OSAllocatedUnfairLock(initialState: [String]())

        emitConsolidatedReports(policy: policy) { line in recorded.withLock { $0.append(line) } }

        let lines = recorded.withLock { $0 }
        XCTAssertEqual(lines.count, 1, "\(lines)")
        let line = lines.first ?? ""
        XCTAssertTrue(line.hasPrefix("[warn] consolidated report for "), line)
        let written = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(written.contains(line), written)
        // The system names the report file, which the app names after the group.
        XCTAssertTrue(line.contains("fleet-REDACTED_GROUP-"), line)
        XCTAssertFalse(line.contains("harbor-east"), line)
        XCTAssertFalse(written.contains("harbor-east"), written)
    }

    /// The masks read 200 workspaces' names. One under both roots is one of them.
    func testAWorkspaceUnderBothRootsCountsOnceTowardTheCap() throws {
        let second = ProfileService.defaultSearchRoot
        let names = (0..<120).map { String(format: "peer%03d", $0) }
        addTeardownBlock {
            // Test-owned, and another test expects it not to exist.
            try? FileManager.default.removeItem(at: second)
        }
        for base in [try XCTUnwrap(root), second] {
            for name in names {
                let folder = base.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true)
                try Data("{}\n".utf8).write(to: folder.appendingPathComponent("config.yaml"))
            }
        }

        let (forms, listed) = LogRedactor.noticingGaps { LogRedactor.localWorkspaceNameForms() }

        XCTAssertTrue(listed)
        XCTAssertTrue(forms.contains("peer119"))
    }

    /// Over the cap every folder was read, so the note says there are too many workspaces, not
    /// that a list went unread.
    func testMoreThan200WorkspacesSaysTooManyNotUnread() throws {
        let base = try XCTUnwrap(root)
        let folders = (0..<201).map {
            base.appendingPathComponent(String(format: "many%03d", $0), isDirectory: true)
        }
        // The next listing after they are gone clears the note for the tests that follow.
        addTeardownBlock {
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
            _ = LogRedactor.localWorkspaceNameForms()
        }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}\n".utf8).write(to: folder.appendingPathComponent("config.yaml"))
        }

        let stored = AttentionItem.sanitized("a peer's line", profile: "many000")

        XCTAssertEqual(stored, AttentionItem.withheldText)
        XCTAssertTrue(stored.contains("more than 200"), stored)
        XCTAssertEqual(
            LogRedactor.gapWarning,
            "There are more than 200 workspaces, so some names may not be hidden.")

        for folder in folders { try FileManager.default.removeItem(at: folder) }
        _ = LogRedactor.localWorkspaceNameForms()
        XCTAssertFalse(LogRedactor.tooManyWorkspaces)
        XCTAssertEqual(
            LogRedactor.gapWarning,
            "Something that lists names to hide could not be read, so some names may not be "
                + "hidden.")
    }

    /// A run record keeps the sentence that was true when it was written, so the guard in front
    /// of the model knows both.
    func testAStoredWithheldLineIsSeenWhateverHoldsNow() {
        for sentence in AttentionItem.withheldTexts {
            let input = RunFailureInput.build(
                label: "daily", exitCode: 1, runDate: Date(), rawLog: "[error] \(sentence)",
                profile: nil)
            XCTAssertEqual(input.withheldSentence, sentence)
        }
    }

    /// The reason is spelled where it is chosen; a message that spells it again says the wrong
    /// one with more than 200 workspaces.
    func testNoMessageSpellsTheReasonOnItsOwn() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports")
        let walker = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil))
        var spelled = Set<String>()
        for case let file as URL in walker where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.lowercased().contains("lists names to hide could not be read") {
                spelled.insert(file.lastPathComponent)
            }
        }
        XCTAssertEqual(
            spelled, ["AttentionItem.swift", "LogRedactor.swift", "SystemActions.swift"])
    }

    /// A model's account of a withheld log would read as one of the run.
    func testTheModelIsNotRunOnAWithheldLog() async throws {
#if canImport(FoundationModels) && compiler(>=6.4)
        guard #available(macOS 27, *) else { throw XCTSkip("the on-device explainer needs 27") }
        try lockConfig()
        let input = RunFailureInput.build(
            label: "daily", exitCode: 1, runDate: Date(), rawLog: "[error] x", profile: "acme")
        let explainer = FoundationModelsRunFailureExplainer(
            config: AIConfig(enabled: true, tier: "onDevice"))
        do {
            _ = try await explainer.explain(input)
            XCTFail("the model answered")
        } catch FleetInsightError.generationFailed(let message) {
            XCTAssertEqual(message, AttentionItem.withheldText)
        }
#else
        throw XCTSkip("no FoundationModels in this toolchain")
#endif
    }

    /// The readers of a run record find a marker indented or in any case.
    func testAWithheldRunRecordLineKeepsAnIndentedMarker() throws {
        try lockConfig()
        let rules = RunRecordLogins(workspace: workspace)

        XCTAssertEqual(
            rules.hiding(in: "  [ERROR] jdoe\u{2028}jdoe"),
            "  [ERROR] " + AttentionItem.withheldText)
    }

    func testAWithheldRunRecordStillEndsAsRunHistoryReadsIt() throws {
        try lockConfig()
        let recorder = try XCTUnwrap(
            ScheduledRunRecorder(workspace: workspace, label: Self.label))

        recorder.record("[fail] jdoe")
        recorder.finish(outcome: .failed, exitCode: 1, refused: true)

        let lines = try String(contentsOf: recorder.logURL, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertFalse(lines.contains { $0.contains("jdoe") }, "\(lines)")
        XCTAssertTrue(lines.contains(ScheduledRunRecorder.refusedLine), "\(lines)")
        XCTAssertNotNil(RunFooter.parse(lines.last ?? ""), "\(lines)")
    }

    func testASourceTimingPathIsLeftOutWhenANameWentUnreadWhileSeeding() throws {
        var dependencies = timingDependencies(directory: root)
        dependencies.localWorkspaces = {
            LogRedactor.noteGap()
            return []
        }
        let redactor = SourceTimingService.PathRedactor(
            profile: "acme", current: dependencies.current("acme", nil).current, rows: [],
            dependencies: dependencies)

        let shown = redactor.redact("/api/peerteam/devices")

        XCTAssertEqual(shown, AttentionItem.withheldText)
    }

    func testASourceTimingPathIsLeftOutWhenANameWentUnreadWhileRedacting() throws {
        try lockConfig()
        let dependencies = timingDependencies(directory: root)
        let redactor = SourceTimingService.PathRedactor(
            profile: "acme", current: dependencies.current("acme", nil).current, rows: [],
            dependencies: dependencies)

        let shown = redactor.redact("/api/peerteam/devices")
        // The second call reads the cache.
        let again = redactor.redact("/api/peerteam/devices")

        XCTAssertEqual(shown, AttentionItem.withheldText)
        XCTAssertEqual(again, AttentionItem.withheldText)
    }

    func testAFixedAlertIsCappedLikeAnyOther() {
        let log = AttentionLog(profile: "acme", usesAppRecord: false)

        AttentionLog.$current.withValue(log) {
            AttentionLog.raise(.runLogNotWritten, fixed: String(repeating: "x", count: 200))
        }

        XCTAssertEqual(
            log.changes[.runLogNotWritten],
            .raised(String(repeating: "x", count: AttentionItem.maxMessageLength)))
    }

    /// Reading back cleans a message and holds none back: that was decided when it was written,
    /// and a fixed one was kept in full because a name could not be read.
    func testAStoredAlertReadsBackInFullWhileANameCannotBeRead() throws {
        let folder = workspace.appendingPathComponent("automation", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try lockConfig()
        let log = AttentionLog(profile: "acme", usesAppRecord: true)
        AttentionLog.$current.withValue(log) {
            AttentionLog.raise(.runLogNotWritten, fixed: LK("This run could not write its run log."))
            AttentionLog.raise(.webhookRejected, "webhook rejected")
        }
        log.commit()

        let read = Dictionary(
            uniqueKeysWithValues: AttentionLog.openItems(profile: "acme").map { ($0.code, $0.message) })
        XCTAssertEqual(read[.runLogNotWritten], "This run could not write its run log.")
        XCTAssertEqual(read[.webhookRejected], AttentionItem.withheldText)
        XCTAssertEqual(AttentionItem.cleaned("see https://x.example/y", profile: "acme"), "see <url>")
    }

    private func record(_ write: (ScheduledRunRecorder) -> Void) throws -> String {
        let recorder = try XCTUnwrap(
            ScheduledRunRecorder(workspace: workspace, label: Self.label))
        write(recorder)
        return try String(contentsOf: recorder.logURL, encoding: .utf8)
    }

    /// With the names in config.yaml unread, a run record still says why the file does not load,
    /// in a sentence the app words itself: no path, name or file text.
    func testEveryAppWordedConfigRefusalIsWrittenWhenNamesWentUnread() throws {
        try lockConfig()
        let url = URL(fileURLWithPath: "/peerteam/config.yaml")
        let refusals: [(error: ConfigLoader.LoadError, sentence: String)] = [
            (.linked(url, hard: false),
             "config.yaml is a link, so the app did not read it; "
                + "replace the link with a copy of the file"),
            (.linked(url, hard: true),
             "config.yaml has another hard link, so the app did not read it; "
                + "replace it with a copy of the file that nothing else links to"),
            (.fileNotFound(url),
             "config.yaml is missing, so the app did not read it; restore a copy of the file"),
            (.fileTooLarge(url, bytes: 9),
             "config.yaml is larger than the app reads, so the app did not read it; "
                + "restore a smaller copy of the file"),
            (.notRegularFile(url),
             "config.yaml is not a regular file, so the app did not read it; "
                + "restore a copy of the file"),
            (.encodingError(url),
             "config.yaml is not UTF-8 text or could not be opened, so the app did not read it; "
                + "restore a copy of the file"),
            (.decodeError("peerteam", YAMLCodec.CodecError.invalidTopLevel),
             "config.yaml is not valid YAML, so the app did not read it; "
                + "restore a copy of the file"),
        ]

        let text = try record { recorder in
            for refusal in refusals {
                recorder.record(configRefusal: refusal.error, or: "[error] peerteam")
            }
            recorder.record(
                configRefusal: ConfigLoader.LoadError.linked(url, hard: false),
                nothingRan: true, or: "[error] peerteam")
        }

        for refusal in refusals {
            XCTAssertTrue(text.contains("[error] " + refusal.sentence + "\n"), text)
        }
        XCTAssertTrue(
            text.contains("[error] config.yaml is a link, so the product cannot be told and "
                + "nothing ran: replace the link with a copy of the file\n"), text)
        XCTAssertFalse(text.contains("peerteam"), text)
    }

    /// A decode error can quote what another Mac wrote, so it stays withheld.
    func testAConfigKeyPathNamingALoginIsStillWithheld() throws {
        try lockConfig()
        let error = ConfigLoader.LoadError.decodeError(
            "peerteam-login", CocoaError(.coderReadCorrupt))

        let text = try record {
            $0.record(configRefusal: error, nothingRan: true,
                      or: "[error] 'acme': profiles.peerteam-login does not decode")
        }

        XCTAssertFalse(text.contains("peerteam"), text)
        XCTAssertTrue(text.contains("[error] " + AttentionItem.withheldText), text)
    }

    func testAConfigRefusalIsRecordedAsWrittenWhenNamesWereGathered() throws {
        let error = ConfigLoader.LoadError.linked(workspace, hard: false)

        let text = try record {
            $0.record(configRefusal: error, or: "[error] 'acme': the whole message")
        }

        XCTAssertTrue(text.contains("[error] 'acme': the whole message\n"), text)
    }

    /// A pattern too large to compile hides none of its names.
    func testASeedThatDoesNotCompileIsAGap() throws {
        let data = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let huge = String(repeating: "a", count: 17_000_000)
        try Data("[{\"serialNumber\":\"\(huge)\"}]".utf8)
            .write(to: data.appendingPathComponent("computers.json"))

        let listed = LogRedactor.noticingGaps {
            _ = DiagnosticRedactor().seedFromWorkspace(data)
        }.listed

        XCTAssertFalse(listed)
    }
}
