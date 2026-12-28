import XCTest
@testable import JamfReports

/// A config.yaml that does not load says why. The pin reader keeps the `LoadError` it used to
/// drop, Config Doctor shows one row with the reason and no Confirm, and the checkpoint and the
/// `check` commands print one English line with it. Each shape is the real file on disk, on a
/// workspace this Mac pinned while the file read and on one it never pinned.
final class ConfigUnreadableReasonTests: XCTestCase {

    private enum Shape: String, CaseIterable {
        case missing, tooLarge, folder, symbolicLink, hardLink, notYAML, notUTF8, notReadable

        /// What is wrong, as the Doctor row's detail and `ConfigLoader.screenReason` say it.
        var reason: String {
            switch self {
            case .missing: return "config.yaml is missing, so it was not read."
            case .tooLarge: return "config.yaml is larger than the app reads, so it was not read."
            case .folder: return "config.yaml is not a regular file, so it was not read."
            case .symbolicLink: return "config.yaml is a link to another file, so it was not read."
            case .hardLink: return "config.yaml has another hard link, so it was not read."
            case .notYAML:
                return "config.yaml is not valid YAML (it must hold a mapping of settings), so it "
                    + "was not read."
            case .notUTF8, .notReadable:
                return "config.yaml is not UTF-8 text, or this Mac was not allowed to read it, so "
                    + "it was not read."
            }
        }

        /// What to do, as the Doctor row's hint and `check --json`'s `fix` say it. A missing file
        /// has no Restore default button to point at: the Config screen shows none for it.
        var repair: String {
            switch self {
            case .missing: return "Restore a copy of the file."
            case .tooLarge:
                return "Restore a smaller copy of the file, or use Restore default config in Config."
            case .symbolicLink: return "Replace the link with a copy of the file."
            case .hardLink: return "Replace it with a copy of the file that nothing else links to."
            case .folder, .notYAML, .notUTF8, .notReadable:
                return "Restore a copy of the file, or use Restore default config in Config."
            }
        }

        /// What `ConfigLoader.screenText` says where no row has a place for the repair.
        var screen: String { reason + " " + repair }

        /// The same refusal for a log line or the terminal: English, no path.
        var english: String {
            switch self {
            case .missing: return "config.yaml is missing, so the app did not read it; "
                + "restore a copy of the file"
            case .tooLarge: return "config.yaml is larger than the app reads, so the app did "
                + "not read it; restore a smaller copy of the file"
            case .folder: return "config.yaml is not a regular file, so the app did not read "
                + "it; restore a copy of the file"
            case .symbolicLink: return "config.yaml is a link, so the app did not read it; "
                + "replace the link with a copy of the file"
            case .hardLink: return "config.yaml has another hard link, so the app did not read "
                + "it; replace it with a copy of the file that nothing else links to"
            case .notYAML: return "config.yaml is not valid YAML, so the app did not read it; "
                + "restore a copy of the file"
            case .notUTF8, .notReadable: return "config.yaml is not UTF-8 text or could not be "
                + "opened, so the app did not read it; restore a copy of the file"
            }
        }

        /// Which `LoadError` the pin reader must carry.
        func matches(_ error: ConfigLoader.LoadError) -> Bool {
            switch (self, error) {
            case (.missing, .fileNotFound), (.tooLarge, .fileTooLarge),
                 (.folder, .notRegularFile), (.notUTF8, .encodingError),
                 (.notReadable, .encodingError), (.notYAML, .decodeError):
                return true
            case (.symbolicLink, .linked(_, let hard)): return !hard
            case (.hardLink, .linked(_, let hard)): return hard
            default: return false
            }
        }
    }

    private let fileManager = FileManager.default
    private let profile = "reasonws"
    private let readable = "shared_workspace:\n  enabled: true\nnotify:\n  url: \"https://hooks.example.com/a\"\n"
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!

    private var configURL: URL { workspace.appendingPathComponent("config.yaml") }

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-reason-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        try? fileManager.removeItem(at: root)
    }

    // MARK: - Helpers

    /// Puts the file of `shape` at config.yaml, whatever was there.
    private func plant(_ shape: Shape) throws {
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        try? fileManager.removeItem(at: configURL)
        switch shape {
        case .missing: break
        case .tooLarge:
            try Data(repeating: 0x23, count: ConfigLoader.maxConfigBytes + 1).write(to: configURL)
        case .folder:
            try fileManager.createDirectory(at: configURL, withIntermediateDirectories: false)
        case .symbolicLink:
            let target = root.appendingPathComponent("elsewhere.yaml")
            try readable.write(to: target, atomically: true, encoding: .utf8)
            try fileManager.createSymbolicLink(at: configURL, withDestinationURL: target)
        case .hardLink:
            try readable.write(to: configURL, atomically: true, encoding: .utf8)
            try fileManager.linkItem(
                at: configURL, to: workspace.appendingPathComponent("second.yaml"))
        case .notYAML: try "- one\n- two\n".write(to: configURL, atomically: true, encoding: .utf8)
        case .notUTF8: try Data([0xFF, 0xFE, 0xFD, 0x00]).write(to: configURL)
        case .notReadable:
            try readable.write(to: configURL, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: configURL.path)
        }
    }

    /// The shapes this run can plant: a file with no read permission still reads for root.
    private var shapes: [Shape] {
        Shape.allCases.filter { $0 != .notReadable || geteuid() != 0 }
    }

    /// This Mac pins the workspace while config.yaml reads, as the first run on it does.
    private func pinWhileReadable() throws {
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        try? fileManager.removeItem(at: configURL)
        try readable.write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertNotNil(check().pinned)
        XCTAssertTrue(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
    }

    private func check(persist: Bool = true) -> SharedConfigPin.Check {
        SharedConfigPin.check(profile: profile, appSupport: appSupport, persist: persist)
    }

    private final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private func checkpointLines() -> [String] {
        let box = LineBox()
        SharedConfigPin.checkpoint(
            profile: profile, appSupport: appSupport, onLine: { box.add($0.text) })
        return box.all
    }

    private func assertNoPath(_ text: String, _ message: String) {
        XCTAssertFalse(text.contains(root.lastPathComponent), "\(message): \(text)")
        XCTAssertFalse(text.contains(NSTemporaryDirectory()), "\(message): \(text)")
    }

    // MARK: - The pin reader keeps the reason

    func testThePinReaderAnswersWhyForEachShape() throws {
        for shape in shapes {
            try plant(shape)
            switch SharedConfigPin.reading(workspace: workspace, profile: profile) {
            case .success: XCTFail("\(shape): read as a config")
            case .failure(let error):
                XCTAssertTrue(shape.matches(error), "\(shape): \(error)")
                XCTAssertEqual(ConfigLoader.screenText(for: error), shape.screen, "\(shape)")
                XCTAssertEqual(ConfigLoader.screenReason(for: error), shape.reason, "\(shape)")
                XCTAssertEqual(ConfigLoader.screenParts(for: error)?.repair, shape.repair, "\(shape)")
                XCTAssertEqual(ConfigLoader.unreadableText(for: error), shape.english, "\(shape)")
            }
        }
    }

    func testAReadableFileStillReadsAndTheOldReaderStillAnswersNilForTheRest() throws {
        try readable.write(to: configURL, atomically: true, encoding: .utf8)
        guard case .success(let pin) = SharedConfigPin.reading(workspace: workspace, profile: profile)
        else { return XCTFail("a readable config.yaml must read") }
        XCTAssertEqual(pin, SharedConfigPin.current(workspace: workspace, profile: profile))
        for shape in shapes {
            try plant(shape)
            XCTAssertNil(SharedConfigPin.current(workspace: workspace, profile: profile), "\(shape)")
        }
    }

    func testAPinnedWorkspaceCarriesTheReasonAndStillFailsClosedOnEveryKey() throws {
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try pinWhileReadable()
            try plant(shape)
            let result = check()
            XCTAssertNil(result.pinned, "\(shape)")
            XCTAssertEqual(
                Set(result.drifts.map(\.key)), Set(SharedConfigPin.Key.allCases), "\(shape)")
            let reason = try XCTUnwrap(result.unreadableConfig, "\(shape)")
            XCTAssertTrue(shape.matches(reason), "\(shape): \(reason)")
            XCTAssertNil(
                SharedConfigPin.effectiveNotify(
                    NotifyConfig(url: "https://hooks.example.com/a"), profile: profile,
                    appSupport: appSupport),
                "\(shape): no card is sent while the file cannot be read")
        }
    }

    func testAReadableConfigCarriesNoReason() throws {
        try pinWhileReadable()
        XCTAssertNil(check().unreadableConfig)
        try readable.replacingOccurrences(of: "/a", with: "/b")
            .write(to: configURL, atomically: true, encoding: .utf8)
        let drifted = check()
        XCTAssertNil(drifted.unreadableConfig)
        XCTAssertEqual(drifted.drifts.map(\.key), [.notifyURL])
    }

    // MARK: - Config Doctor: one row, the reason, no Confirm

    private func doctorRows() -> [DoctorRow] {
        ConfigDoctorService.run(profile: profile, includeProbes: false).rows
    }

    private func assertOneRowNamingTheReason(_ shape: Shape, _ context: String) {
        let rows = doctorRows()
        let parse = rows.filter { $0.id == "config.parse" }
        XCTAssertEqual(parse.count, 1, "\(context) \(shape): \(rows.map(\.id))")
        XCTAssertEqual(parse.first?.detail, shape.reason, "\(context) \(shape)")
        XCTAssertEqual(parse.first?.hint, shape.repair, "\(context) \(shape): the repair, once")
        XCTAssertEqual(parse.first?.severity, .fail, "\(context) \(shape)")
        XCTAssertFalse(
            rows.contains { $0.id.hasPrefix("shared_config.") },
            "\(context) \(shape): the 'changed since pinned' row says nothing the parse row does not")
        for row in rows {
            XCTAssertNil(row.action, "\(context) \(shape): \(row.id)")
            XCTAssertTrue(row.items.allSatisfy { $0.action == nil }, "\(context) \(shape): \(row.id)")
        }
        let words = ((parse.first?.detail ?? "") + " " + (parse.first?.hint ?? "")).lowercased()
        XCTAssertFalse(words.contains("by hand"), "\(context) \(shape): \(words)")
        XCTAssertNil(
            words.range(of: #"\bedit\b"#, options: .regularExpression),
            "\(context) \(shape): no instruction to edit the file: \(words)")
        XCTAssertFalse(words.contains("fix the yaml"), "\(context) \(shape): \(words)")
        assertNoPath(words, "\(context) \(shape)")
    }

    func testDoctorShowsOneRowWithTheReasonOnAWorkspaceThisMacPinned() throws {
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try pinWhileReadable()
            try plant(shape)
            assertOneRowNamingTheReason(shape, "pinned")
        }
    }

    func testDoctorShowsOneRowWithTheReasonOnAWorkspaceNoMacPinned() throws {
        for shape in shapes {
            try plant(shape)
            assertOneRowNamingTheReason(shape, "local")
        }
    }

    func testTheKeyPathOfAFileThatDecodesBadlyStillShowsAsBefore() throws {
        try "compliance:\n  baselines:\n    - {failures_count_column: \"Example Failures\"}\n"
            .write(to: configURL, atomically: true, encoding: .utf8)
        var keyPath: String?
        do { _ = try ConfigLoader.load(from: configURL) } catch let error as ConfigLoader.LoadError {
            keyPath = error.keyPathDetail
        }
        let detail = try XCTUnwrap(keyPath, "the file must fail to decode at a key")
        XCTAssertEqual(detail, "compliance.baselines[0]: missing 'name'")
        let parse = try XCTUnwrap(doctorRows().first { $0.id == "config.parse" })
        XCTAssertEqual(parse.detail, detail)
        XCTAssertEqual(parse.hint, "Fix the YAML at the location above, or restore defaults in Config.")
    }

    /// The Config screen's recovery card, which holds the Restore default config button, shows
    /// for a config.yaml that is there and does not load (`refreshEngineParseStatus` asks
    /// `isPresent`, an `lstat`), and not for one that is absent. A repair names the button only
    /// for a file the card shows.
    func testARepairNamesRestoreDefaultOnlyWhereTheConfigScreenShowsIt() throws {
        for shape in shapes {
            try plant(shape)
            let cardShows = ConfigLoader.isPresent(configURL)
            XCTAssertEqual(cardShows, shape != .missing, "\(shape)")
            XCTAssertFalse(
                shape.repair.contains("Restore default config") && !cardShows,
                "\(shape): the repair points at a button the screen does not show")
        }
    }

    // MARK: - check --json

    /// `fix` is the repair, present on every finding, so a script can read one key set.
    func testCheckJSONGivesTheReasonAndTheRepairAndTheSameKeysOnEveryFinding() throws {
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try pinWhileReadable()
            try plant(shape)
            let report = ConfigDoctorService.run(profile: profile, includeProbes: false)
            let findings = try findings(in: report)
            let parse = try XCTUnwrap(findings.first { $0["id"] as? String == "config.parse" })
            XCTAssertEqual(parse["detail"] as? String, shape.reason, "\(shape)")
            XCTAssertEqual(parse["fix"] as? String, shape.repair, "\(shape)")
            XCTAssertFalse(
                findings.contains { ($0["id"] as? String)?.hasPrefix("shared_config.") == true },
                "\(shape): nothing to confirm while the file cannot be read")
        }
    }

    func testEveryCheckJSONFindingCarriesTheSameKeys() throws {
        let rows = [
            DoctorRow(id: "a", severity: .fail, title: "A", detail: "d", hint: "h"),
            DoctorRow(id: "b", severity: .warn, title: "B", detail: "d", hint: nil),
            DoctorRow(id: "c", severity: .suggest, title: "C", detail: "d", hint: "h"),
            DoctorRow(id: "d", severity: .pass, title: "D", detail: "d", hint: nil),
        ]
        let found = try findings(in: DoctorReport(rows: rows))
        XCTAssertEqual(found.compactMap { $0["id"] as? String }, ["a", "b", "c"], "no pass row")
        for finding in found {
            XCTAssertEqual(
                Set(finding.keys), ["id", "severity", "title", "detail", "fix", "reason"],
                "\(finding)")
        }
        XCTAssertTrue(found[1]["fix"] is NSNull, "no repair reads null, not a missing key")
        XCTAssertTrue(found[1]["reason"] is NSNull)
        let item = try findings(
            in: DoctorReport(rows: ConfigDoctorService.backgroundItemRows(.notAllowed)))
        XCTAssertEqual(item.first?["reason"] as? String, "not_allowed")
    }

    private func findings(in report: DoctorReport) throws -> [[String: Any]] {
        let text = try CheckJSON.document(profile: profile, report: report, masker: CheckMasker())
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap((object as? [String: Any])?["findings"] as? [[String: Any]])
    }

    func testAReadableConfigStillOffersTheConfirmForAChangedKey() throws {
        try pinWhileReadable()
        try readable.replacingOccurrences(of: "/a", with: "/b")
            .write(to: configURL, atomically: true, encoding: .utf8)
        let row = try XCTUnwrap(doctorRows().first { $0.id == "shared_config.drift" })
        XCTAssertEqual(row.items.map(\.id), ["notify.url"])
        XCTAssertNotNil(row.items.first?.action)
        XCTAssertNil(row.action, "a per-key button, not one for all")
    }

    /// The reason does not depend on the product: the pin holds a School workspace and a
    /// Protect-only one, and the row is the same.
    func testASchoolAndAProtectOnlyWorkspaceGetTheRowToo() throws {
        let shapes: [(name: String, yaml: String)] = [
            ("school", "shared_workspace:\n  enabled: true\nprofiles:\n  jamf_school: \(profile)\n"),
            ("protect-only", "shared_workspace:\n  enabled: true\nprofiles:\n  protect: \(profile)\n"),
        ]
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try shape.yaml.write(to: configURL, atomically: true, encoding: .utf8)
            XCTAssertNotNil(check().pinned, shape.name)
            try plant(.symbolicLink)
            assertOneRowNamingTheReason(.symbolicLink, shape.name)
            try plant(.notYAML)
            assertOneRowNamingTheReason(.notYAML, shape.name)
        }
    }

    // MARK: - The checkpoint says it once, in English, with no Confirm

    func testTheCheckpointPrintsOneLineWithTheReasonAndNoConfirm() throws {
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try pinWhileReadable()
            try plant(shape)
            let lines = checkpointLines()
            XCTAssertEqual(lines.count, 1, "\(shape): \(lines)")
            let line = try XCTUnwrap(lines.first)
            XCTAssertEqual(
                line, "[warn] \(profile): \(shape.english). Shared settings use their safe values "
                    + "on this Mac until it reads", "\(shape)")
            XCTAssertFalse(line.contains("confirm"), "\(shape): nothing to confirm: \(line)")
            assertNoPath(line, "\(shape)")
            XCTAssertEqual(CLIRun.terminalSafe(line), line, "\(shape): safe for a terminal")
        }
    }

    func testOneScheduledRunSaysItOnceAndAnotherRunSaysItAgain() async throws {
        try pinWhileReadable()
        try plant(.symbolicLink)
        let box = LineBox()
        let report: @Sendable (CLIBridge.LogLine) -> Void = { box.add($0.text) }
        await SharedConfigPin.announcingOnce {
            SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport, onLine: report)
            SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport, onLine: report)
        }
        XCTAssertEqual(box.all.count, 1, "\(box.all)")
        SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport, onLine: report)
        XCTAssertEqual(box.all.count, 2, "outside a scheduled run every checkpoint reports")
    }

    func testAChangedKeyStillGetsItsConfirmLine() throws {
        try pinWhileReadable()
        try readable.replacingOccurrences(of: "/a", with: "/b")
            .write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(
            checkpointLines(),
            ["[warn] shared config changed notify.url: confirm on this Mac (Config Doctor)"])
    }

    // MARK: - The check commands

    /// What `body` writes to stderr, through the descriptor the commands write to.
    private func captureStderr(of body: () -> Int32) throws -> (code: Int32, text: String) {
        let output = fileManager.temporaryDirectory
            .appendingPathComponent("check-\(UUID().uuidString).txt")
        fileManager.createFile(atPath: output.path, contents: nil)
        defer { try? fileManager.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        let saved = dup(2)
        fflush(stderr)
        dup2(handle.fileDescriptor, 2)
        let code = body()
        fflush(stderr)
        dup2(saved, 2)
        close(saved)
        try handle.close()
        return (code, try String(contentsOf: output, encoding: .utf8))
    }

    func testCheckAndSchoolCheckPrintTheSameReasonWithNoPathAndExitOne() throws {
        for shape in shapes {
            try plant(shape)
            for run in [runCheck, runSchoolCheck] {
                let result = try captureStderr { run(profile) }
                XCTAssertEqual(result.code, 1, "\(shape)")
                XCTAssertEqual(
                    result.text, "[error] \(shape.english)\n", "\(shape)")
                assertNoPath(result.text, "\(shape)")
            }
        }
    }

    // MARK: - The banner

    func testTheBannerNamesTheReasonInPlaceOfTheKeys() throws {
        try pinWhileReadable()
        try plant(.hardLink)
        let state = WorkspaceStore.sharedConfigBanner(check: check())
        XCTAssertEqual(state.unreadable, Shape.hardLink.screen)
        XCTAssertFalse(state.held.isEmpty, "the strip still ranks as held keys do")
        let shown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], sharedConfig: state.held,
            sharedConfigUnreadable: state.unreadable))
        XCTAssertEqual(shown.text, "config.yaml could not be read")
        XCTAssertTrue(try XCTUnwrap(shown.detail).contains(Shape.hardLink.screen), "\(shown)")
        XCTAssertFalse(try XCTUnwrap(shown.detail).contains("until you confirm"), "\(shown)")
        // The sentence says the runs that need the file stop; it does not say they carry on.
        XCTAssertTrue(try XCTUnwrap(shown.detail).contains("stop"), "\(shown)")
        XCTAssertEqual(
            GlobalHealthBanner.primaryAction(
                freshness: [], canCollect: false, sharedConfig: state.held), .openConfigDoctor)
    }

    func testTheBannerStillAsksForTheConfirmOfAChangedKey() throws {
        try pinWhileReadable()
        try readable.replacingOccurrences(of: "/a", with: "/b")
            .write(to: configURL, atomically: true, encoding: .utf8)
        let state = WorkspaceStore.sharedConfigBanner(check: check())
        XCTAssertNil(state.unreadable)
        XCTAssertEqual(state.held, ["notify.url"])
        let shown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], sharedConfig: state.held,
            sharedConfigUnreadable: state.unreadable))
        XCTAssertEqual(shown.text, "Shared config needs confirming on this Mac")
    }

    /// The Jamf Pro backup held back by the same file is the entry that sent the operator here;
    /// beside it, or beside a stale or failing source, the strip still never offers a Confirm.
    func testTheStripSaysNoConfirmBesideTheBackupEntryOrADataIssue() throws {
        try pinWhileReadable()
        try plant(.symbolicLink)
        let state = WorkspaceStore.sharedConfigBanner(check: check())
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let backup = AttentionItem(
            code: .proBackupChoiceNeeded, message: ProBackup.unreadableChoiceMessage,
            firstSeen: date, lastSeen: date, count: 1, profile: profile, runLog: nil)
        func issue(_ kind: DataFreshnessIssue.Kind) -> DataFreshnessIssue {
            DataFreshnessIssue(
                snapshotKind: "security", tier: .refresh, kind: kind,
                lastSuccess: date, consecutiveFailures: kind == .failing ? 3 : 0, lastFailure: nil)
        }
        for freshness in [[], [issue(.stale)], [issue(.failing)]] {
            let shown = try XCTUnwrap(GlobalHealthBanner.headline(
                freshness: freshness, automation: [], sharedConfig: state.held,
                sharedConfigUnreadable: state.unreadable, attention: [backup]))
            let words = "\(shown.text) \(shown.detail ?? "")".lowercased()
            XCTAssertFalse(words.contains("confirm"), words)
            if freshness.isEmpty || freshness.first?.kind == .stale {
                XCTAssertEqual(shown.text, "config.yaml could not be read")
            }
            let action = GlobalHealthBanner.primaryAction(
                freshness: freshness, canCollect: true, sharedConfig: state.held,
                attention: [backup])
            XCTAssertFalse(action.label.lowercased().contains("confirm"), "\(action)")
            XCTAssertFalse(GlobalHealthBanner.attentionLeads(
                freshness: freshness, sharedConfig: state.held, automationFolderRefused: false,
                attention: [backup]), "the held entry ranks above the attention one")
        }
    }

    // MARK: - The parse row's other ways in

    /// Doctor's own load can read the file and the pin's read then fail (it changed in between):
    /// the shared-config rows answer with the parse row, so that run shows a row, not nothing.
    /// When Doctor's own load failed, its row is the one, and there is no second.
    func testTheSharedConfigRowsGiveTheParseRowWhenDoctorsOwnLoadReadTheFile() throws {
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try pinWhileReadable()
            try plant(shape)
            let rows = ConfigDoctorService.sharedConfigRows(
                profile: profile, appSupport: appSupport, parseRowShown: false)
            XCTAssertEqual(rows.map(\.id), ["config.parse"], "\(shape)")
            XCTAssertEqual(rows.first?.detail, shape.reason, "\(shape)")
            XCTAssertEqual(rows.first?.hint, shape.repair, "\(shape)")
            XCTAssertEqual(rows.first?.severity, .fail, "\(shape)")
            XCTAssertEqual(
                ConfigDoctorService.sharedConfigRows(
                    profile: profile, appSupport: appSupport).map(\.id), [],
                "\(shape): the caller that already has the parse row gets none")
        }
    }

    /// A reason with no sentence of its own (a decode error that is not a key path and not a
    /// top-level mapping) keeps the YAML hint, and the detail is the error's own text.
    func testAnotherDecodeErrorKeepsTheYAMLHint() {
        struct Odd: Error {}
        let error = ConfigLoader.LoadError.decodeError("config.yaml", Odd())
        XCTAssertNil(ConfigLoader.screenParts(for: error))
        let text = ConfigDoctorService.parseText(for: error)
        XCTAssertEqual(text.detail, error.localizedDescription)
        XCTAssertEqual(text.hint, ConfigDoctorService.yamlLocationHint)
    }

    /// `shared_workspace.enabled: maybe` fails the full decode at a key, but the pin's own reader
    /// reads the file: Doctor names the key as it always did, and the changed key keeps its
    /// Confirm. Not an unreadable file, so the "no Confirm" of one does not apply.
    func testAFileThatFailsTheFullDecodeAtAKeyKeepsItsKeyRowAndTheUsualConfirm() throws {
        try pinWhileReadable()
        try "shared_workspace:\n  enabled: maybe\nnotify:\n  url: \"https://hooks.example.com/a\"\n"
            .write(to: configURL, atomically: true, encoding: .utf8)
        let result = check(persist: false)
        XCTAssertNil(result.unreadableConfig)
        XCTAssertEqual(result.drifts.map(\.key), [.sharedEnabled])
        let rows = doctorRows()
        let parse = try XCTUnwrap(rows.first { $0.id == "config.parse" })
        XCTAssertTrue(parse.detail.contains("shared_workspace.enabled"), parse.detail)
        XCTAssertEqual(parse.hint, ConfigDoctorService.yamlLocationHint)
        let drift = try XCTUnwrap(rows.first { $0.id == "shared_config.drift" })
        XCTAssertEqual(drift.items.map(\.id), ["shared_workspace.enabled"])
        XCTAssertNotNil(drift.items.first?.action)
    }

    // MARK: - Data Sources: no Confirm pill for a file nobody can read

    /// The Environment card as Data Sources builds it from the pin's check.
    private func environmentCard(_ check: SharedConfigPin.Check) throws -> EnvironmentCardState {
        let config = try ConfigLoader.loadFromString(
            "profiles:\n  jamf_pro: \(profile)\n  platform: \(profile)-API\n"
                + "  protect: \(profile)-P\n")
        return EnvironmentCardState.build(
            workspace: profile,
            environment: EnvironmentProfiles.resolve(config: config, workspace: profile),
            resolve: { _ in nil }, newest: { _ in nil }, drifted: check.awaitsConfirm)
    }

    func testTheEnvironmentCardOffersNoConfirmWhileTheFileCannotBeRead() throws {
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try pinWhileReadable()
            try plant(shape)
            let result = check(persist: false)
            XCTAssertNotNil(result.unreadableConfig, "\(shape)")
            XCTAssertTrue(result.drifts.contains { $0.key == .platformProfile }, "\(shape): held")
            XCTAssertFalse(result.awaitsConfirm(.platformProfile), "\(shape)")
            XCTAssertEqual(
                try environmentCard(result).rows.filter(\.pinNeedsConfirming).map(\.slot), [],
                "\(shape): the Doctor row names why; there is nothing to confirm")
        }
    }

    func testTheEnvironmentCardStillOffersTheConfirmForAChangedKey() throws {
        try """
            shared_workspace:
              enabled: true
            profiles:
              jamf_pro: \(profile)
              protect: \(profile)-P
            """.write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertNotNil(check().pinned)
        try """
            shared_workspace:
              enabled: true
            profiles:
              jamf_pro: \(profile)
              protect: \(profile)-Q
            """.write(to: configURL, atomically: true, encoding: .utf8)
        let result = check(persist: false)
        XCTAssertNil(result.unreadableConfig)
        XCTAssertEqual(
            try environmentCard(result).rows.filter(\.pinNeedsConfirming).map(\.slot), [.protect])
    }

    // MARK: - Other screens that say why a config.yaml did not read

    /// The From config.yaml tab is the active workspace's own file: the reason and the repair,
    /// and no path (the loader's own text for these names it).
    func testTheFromFileTabSaysWhyWithoutAPath() throws {
        for shape in shapes where ![.missing, .notYAML].contains(shape) {
            try plant(shape)
            guard case .unavailable(let text) = ConfigFileReading.read(at: configURL) else {
                XCTFail("\(shape): nothing to show"); continue
            }
            XCTAssertEqual(text, shape.screen, "\(shape)")
            assertNoPath(text, "\(shape)")
        }
    }

    /// A merge names ANOTHER workspace's file. Restore default config restores the one open in
    /// the app, so the sentence gives the reason alone, with the workspace's name and no path.
    func testAMergeNamesWhyAnotherWorkspacesConfigDidNotReadAndOffersNoRestore() throws {
        for shape in [Shape.tooLarge, .notUTF8] {
            for name in ["Cloud", "OnPrem"] {
                let folder = root.appendingPathComponent(name, isDirectory: true)
                try? fileManager.removeItem(at: folder)
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                try "".write(
                    to: folder.appendingPathComponent("config.yaml"), atomically: true,
                    encoding: .utf8)
            }
            let source = root.appendingPathComponent("Cloud/config.yaml")
            try? fileManager.removeItem(at: source)
            switch shape {
            case .tooLarge:
                try Data(repeating: 0x23, count: ConfigLoader.maxConfigBytes + 1).write(to: source)
            default: try Data([0xFF, 0xFE, 0xFD, 0x00]).write(to: source)
            }
            XCTAssertThrowsError(
                try WorkspaceMergePlan.make(source: "Cloud", target: "OnPrem", root: root),
                "\(shape)"
            ) { error in
                guard case WorkspaceMergePlan.PlanError.unreadable(let area, let reason) = error
                else { return XCTFail("\(shape): \(error)") }
                XCTAssertEqual(area, "config", "\(shape)")
                XCTAssertEqual(reason, "Cloud/config.yaml: " + shape.reason, "\(shape)")
                XCTAssertFalse(reason.contains("Restore default"), "\(shape): \(reason)")
                assertNoPath(reason, "\(shape)")
            }
        }
    }

    // MARK: - A Confirm pressed after the file broke

    func testAConfirmShownBeforeTheFileBrokeSaysItCouldNotBeRead() throws {
        try pinWhileReadable()
        let entries = check().review
        XCTAssertFalse(entries.isEmpty, "the webhook is listed for review at first sight")
        try readable.replacingOccurrences(of: "/a", with: "/b")
            .write(to: configURL, atomically: true, encoding: .utf8)
        let shown = check().drifts
        XCTAssertFalse(shown.isEmpty)
        try plant(.symbolicLink)
        XCTAssertThrowsError(
            try SharedConfigPin.confirm(profile: profile, drifts: shown, appSupport: appSupport)
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .configUnreadable) }
        XCTAssertThrowsError(
            try SharedConfigPin.confirmShown(profile: profile, drifts: shown, appSupport: appSupport)
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .configUnreadable) }
        XCTAssertThrowsError(
            try SharedConfigPin.acknowledgeFirstSightReview(
                profile: profile, shown: entries, appSupport: appSupport)
        ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .configUnreadable) }
    }

    // MARK: - The export note

    /// The note is a toast, so it is the reason in the app's language (`screenReason`), not the
    /// English the log and the terminal print.
    func testTheExportNoteSaysTheFileCouldNotBeReadNotThatAKeyNeedsConfirming() throws {
        let folder = workspace.appendingPathComponent("Generated Reports")
        for shape in shapes {
            try? fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try pinWhileReadable()
            try plant(shape)
            let note = try XCTUnwrap(
                SharedConfigPin.outputFolderNote(profile: profile, folder: folder), "\(shape)")
            XCTAssertEqual(
                note, "Saved in the workspace's Generated Reports folder. " + shape.reason,
                "\(shape)")
            XCTAssertFalse(note.contains(shape.english), "\(shape): the log's English")
            XCTAssertFalse(note.contains("not confirmed"), "\(shape): \(note)")
            assertNoPath(note, "\(shape)")
        }
    }

    /// A readable config.yaml whose changed key is not a folder key says nothing about the
    /// folder, and neither does a clean workspace.
    func testTheExportNoteStaysQuietUnlessAFolderKeyIsHeld() throws {
        let folder = workspace.appendingPathComponent("Generated Reports")
        try pinWhileReadable()
        XCTAssertNil(SharedConfigPin.outputFolderNote(profile: profile, folder: folder))
        try readable.replacingOccurrences(of: "/a", with: "/b")
            .write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(check(persist: false).drifts.map(\.key), [.notifyURL])
        XCTAssertNil(SharedConfigPin.outputFolderNote(profile: profile, folder: folder))
    }
}
