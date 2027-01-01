import XCTest
@testable import JamfReports

/// Config Doctor rows for what the YAML reader did not take as written.
final class ConfigDoctorReaderRowsTests: XCTestCase {

    private let fileManager = FileManager.default

    // MARK: - true/false keys read outside the decoder

    func testANonBooleanValueForAKeyReadOutsideTheDecoderIsStated() throws {
        let root = try ConfigLoader.rawMapping(fromYAML: """
            output:
              allow_absolute_paths: maybe
            html:
              track_history: yes
            """)
        let rows = ConfigDoctorService.fileReadBooleanRows(root)
        XCTAssertEqual(rows.map(\.id), ["config.value.output.allow_absolute_paths",
                                        "config.value.html.track_history"])
        XCTAssertEqual(rows.map(\.severity), [.warn, .warn])
        XCTAssertEqual(rows.first?.detail,
                       "\"maybe\" is not true or false, so the app reads it as false.")
        XCTAssertEqual(rows.last?.detail,
                       "\"yes\" is not true or false, so the app reads it as false.")
    }

    /// `html.with_workbook` is decoded, but a value that is not a boolean reads as off instead
    /// of failing the file, so the Doctor says so the way it does for `track_history`.
    func testANonBooleanWithWorkbookIsStated() throws {
        let root = try ConfigLoader.rawMapping(fromYAML: "html:\n  with_workbook: yes\n")
        let rows = ConfigDoctorService.fileReadBooleanRows(root)
        XCTAssertEqual(rows.map(\.id), ["config.value.html.with_workbook"])
        XCTAssertEqual(rows.first?.severity, .warn)
        XCTAssertEqual(rows.first?.detail,
                       "\"yes\" is not true or false, so the app reads it as false.")
        for yaml in ["html:\n  with_workbook: true\n", "html:\n  with_workbook: \"False\"\n",
                     "html:\n  track_history: true\n"] {
            XCTAssertEqual(ConfigDoctorService.fileReadBooleanRows(
                try ConfigLoader.rawMapping(fromYAML: yaml)), [], yaml)
        }
    }

    func testANonBooleanHeartbeatIsStated() throws {
        let root = try ConfigLoader.rawMapping(fromYAML: "notify:\n  heartbeat: daily\n")
        let rows = ConfigDoctorService.fileReadBooleanRows(root)
        XCTAssertEqual(rows.map(\.id), ["config.value.notify.heartbeat"])
        XCTAssertEqual(rows.first?.severity, .warn)
        XCTAssertEqual(ConfigDoctorService.fileReadBooleanRows(
            try ConfigLoader.rawMapping(fromYAML: "notify:\n  heartbeat: true\n")), [])
    }

    func testNonBooleanKeepAccountNamesIsStated() throws {
        for typed in ["yes", "1", "sometimes"] {
            let root = try ConfigLoader.rawMapping(
                fromYAML: "jamf_cli:\n  keep_account_names: \(typed)\n")
            XCTAssertEqual(ConfigDoctorService.fileReadBooleanRows(root).map(\.id),
                           ["config.value.jamf_cli.keep_account_names"], typed)
        }
    }

    private typealias Pass = ConfigDoctorService.AccountNamePass

    private func record(complete: Bool) -> ReportEngine.AccountNameReduceRecord {
        var record = ReportEngine.AccountNameReduceRecord(startedAt: Date())
        record.complete = complete
        record.reduced = 4
        record.left = complete ? 0 : 2
        record.completedAt = Date()
        return record
    }

    private func rows(
        configured: Bool = false, effective: Bool = false,
        setting: ConfigLoader.KeepAccountNamesSetting = .absent,
        record: ReportEngine.AccountNameReduceRecord? = nil, gateLocal: Bool = true,
        peer: String? = nil, shared: Bool = false
    ) -> [DoctorRow] {
        ConfigDoctorService.accountNameRows(
            profile: "names", configured: configured, effective: effective,
            pass: Pass(setting: setting, record: record, gateLocal: gateLocal, olderPeer: peer),
            onSharedStorage: { shared })
    }

    /// Local storage: silent once a pass completed, a warn while it has not (A1).
    func testTheAccountNameRowOnLocalStorageFollowsThePass() {
        XCTAssertEqual(rows(record: record(complete: true)), [])
        let never = rows()
        XCTAssertEqual(never.map(\.severity), [.warn])
        XCTAssertTrue(never.first?.detail.contains("has not run yet") ?? false)
        let partway = rows(record: record(complete: false))
        XCTAssertEqual(partway.map(\.severity), [.warn])
        XCTAssertTrue(partway.first?.detail.contains("4 reduced, 2 left") ?? false)
        XCTAssertTrue(partway.first?.detail.contains("the next collect continues it") ?? false)
        XCTAssertTrue(partway.first?.detail.contains("cannot be undone") ?? false)
    }

    /// Shared storage, or storage the strict gate refuses (a pin, `enabled: true`): the row
    /// offers the action, never says that the next collect continues it, and gives the counts
    /// of a pass that did not finish.
    func testTheAccountNameRowOnSharedStorageOffersTheAction() {
        for (shared, gateLocal) in [(true, true), (false, false)] {
            let row = rows(gateLocal: gateLocal, shared: shared)
            XCTAssertEqual(row.map(\.severity), [.warn])
            XCTAssertTrue(row.first?.detail.contains("Remove account names") ?? false)
            XCTAssertFalse(row.first?.detail.contains("next collect") ?? true)
            XCTAssertEqual(row.first?.action, .reduceAccountNames(profile: "names"))
        }
        let partway = rows(record: record(complete: false), shared: true)
        XCTAssertTrue(partway.first?.detail.contains("4 reduced, 2 left") ?? false)
    }

    /// A pass killed after its first record, and a finished pass another Mac wrote, have
    /// nothing left and nothing to retry on record: zero counts would say a removal ran and
    /// "did not finish" would be untrue of the second.
    func testARecordThatDoesNotSayWhatIsLeftGivesNoCounts() {
        for (reduced, folders) in [(0, 0), (7, 0), (0, 2)] {
            var bare = ReportEngine.AccountNameReduceRecord(startedAt: Date())
            bare.reduced = reduced
            // The first record already counts the folders it could not read: "0 left" beside
            // that would be untrue of a pass that never reached a file.
            bare.skipped.folderFailed = folders
            let local = rows(record: bare).first?.detail ?? ""
            XCTAssertTrue(local.contains("has not finished; the next collect"), local)
            let shared = rows(record: bare, shared: true).first?.detail ?? ""
            XCTAssertTrue(shared.contains("no record of a removal here that finished"), shared)
            for detail in [local, shared] {
                XCTAssertFalse(detail.contains("not checked"), detail)
                XCTAssertFalse(detail.contains("did not finish"), detail)
            }
        }
    }

    /// Files that could not be checked keep a pass unfinished on their own, and are counted.
    func testARecordWithOnlyUncheckedFilesGivesItsCounts() {
        var unchecked = ReportEngine.AccountNameReduceRecord(startedAt: Date())
        unchecked.skipped.unreadable = 3
        unchecked.completedAt = Date()
        for shared in [false, true] {
            let detail = rows(record: unchecked, shared: shared).first?.detail ?? ""
            XCTAssertTrue(detail.contains("0 left, 3 not checked"), detail)
        }
    }

    /// Every warn state carries the action; a kept or unreadable value never does.
    func testOnlyTheWarnStatesOfferTheAction() {
        let action = DoctorAction.reduceAccountNames(profile: "names")
        for row in [rows(), rows(record: record(complete: false)),
                    rows(record: record(complete: true), peer: "Mac-Old", shared: true)] {
            XCTAssertEqual(row.first?.action, action)
        }
        for row in [rows(setting: .keep), rows(setting: .notBoolean),
                    rows(configured: true, effective: true, setting: .keep, shared: true),
                    rows(configured: true, setting: .keep, shared: true)] {
            XCTAssertTrue(row.allSatisfy { $0.action == nil })
        }
    }

    /// A14-A16: after a complete pass the row returns only for a peer below 2.12 (or one that
    /// does not say) that collected since; it names that Mac.
    func testAnOlderPeerBringsTheRowBack() throws {
        XCTAssertEqual(rows(record: record(complete: true), shared: true), [])
        let back = rows(record: record(complete: true), peer: "Mac-Old", shared: true)
        XCTAssertEqual(back.map(\.severity), [.warn])
        XCTAssertTrue(back.first?.detail.contains("Mac-Old") ?? false)

        let hosts = fileManager.temporaryDirectory
            .appendingPathComponent("hosts-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: hosts, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: hosts) }
        let since = Date(timeIntervalSince1970: 1_790_000_000)
        func host(_ id: String, _ name: String, version: String?, collected: TimeInterval) throws {
            var object: [String: Any] = [
                "host": ["id": id, "name": name],
                "lastCollectAt": ISO8601DateFormatter().string(
                    from: since.addingTimeInterval(collected))]
            if let version { object["appVersion"] = version }
            try JSONSerialization.data(withJSONObject: object)
                .write(to: hosts.appendingPathComponent("\(id).json"))
        }
        let peer = { ConfigDoctorService.accountNamesOlderPeer(
            hostsDir: hosts, since: since, me: "me") }
        try host("me", "This Mac", version: "2.11.0", collected: 60)
        try host("new", "Mac-New", version: "2.12.0", collected: 60)
        try host("before", "Mac-Before", version: "2.11.0", collected: -3_600)
        XCTAssertNil(peer(), "A16: this Mac, a 2.12 peer, a collect before the pass")
        try host("old", "Mac-Old", version: "2.11.2", collected: -60)
        XCTAssertEqual(peer(), "Mac-Old", "A14: a 2.11 peer during the pass")
        try fileManager.removeItem(at: hosts.appendingPathComponent("old.json"))
        try host("noversion", "Mac-Unknown", version: nil, collected: 60)
        XCTAssertEqual(peer(), "Mac-Unknown", "A15: no appVersion")
    }

    /// Read from disk: the value as typed, the record the pass wrote, and the strict gate.
    func testThePassStateIsReadFromTheWorkspace() throws {
        let workspaces = fileManager.temporaryDirectory
            .appendingPathComponent("names-doctor-\(UUID().uuidString)", isDirectory: true)
        let workspace = workspaces.appendingPathComponent("namesdoc", isDirectory: true)
        let state = workspace.appendingPathComponent("jamf-cli-data/state", isDirectory: true)
        try fileManager.createDirectory(at: state, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? fileManager.removeItem(at: workspaces)
        }
        let config = workspace.appendingPathComponent("config.yaml")
        try "jamf_cli:\n  keep_account_names: yes\n".write(
            to: config, atomically: true, encoding: .utf8)
        var pass = ConfigDoctorService.accountNamePass(profile: "namesdoc")
        XCTAssertEqual(pass.setting, .notBoolean)
        XCTAssertTrue(pass.gateLocal)
        XCTAssertNil(pass.record)

        let version = ReportEngine.accountNameReducerVersion
        try "shared_workspace:\n  enabled: true\n".write(
            to: config, atomically: true, encoding: .utf8)
        let record = #"{"version":\#(version),"startedAt":"2026-01-01T00:00:00Z","complete":true,"#
            + #""checked":3,"reduced":1,"skipped":{"permanent":0,"unreadable":0,"#
            + #""writeFailed":0,"placeholder":0,"folderFailed":0},"left":0}"#
        try Data(record.utf8).write(
            to: state.appendingPathComponent(ReportEngine.accountNamesResultFile))
        pass = ConfigDoctorService.accountNamePass(profile: "namesdoc")
        XCTAssertEqual(pass.setting, .absent)
        XCTAssertFalse(pass.gateLocal, "enabled: true refuses the automatic pass")
        XCTAssertEqual(pass.record?.reduced, 1)
        XCTAssertEqual(pass.record?.complete, false,
                       "a complete record on shared storage needs this Mac's own copy")
        var own = try XCTUnwrap(pass.record)
        own.complete = true
        let ownURL = ReportEngine.ownAccountNameRecordURL(
            workspace: "namesdoc", appSupport: AppSupport.directory())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(own).write(to: ownURL)
        defer { try? fileManager.removeItem(at: ownURL) }
        XCTAssertEqual(ConfigDoctorService.accountNamePass(profile: "namesdoc").record?.complete,
                       true, "this Mac's own copy of the same pass")
    }

    /// Every host file is read: a peer cannot hide an older Mac behind 200 newer ones.
    func testEveryHostRecordIsRead() throws {
        let hosts = fileManager.temporaryDirectory
            .appendingPathComponent("hosts-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: hosts, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: hosts) }
        let since = Date(timeIntervalSince1970: 1_790_000_000)
        let collected = ISO8601DateFormatter().string(from: since.addingTimeInterval(60))
        func host(_ id: String, _ version: String) throws {
            try JSONSerialization.data(withJSONObject: [
                "host": ["id": id, "name": id], "lastCollectAt": collected,
                "appVersion": version,
            ]).write(to: hosts.appendingPathComponent("\(id).json"))
        }
        for index in 0..<250 { try host(String(format: "a%03d", index), "2.13.0") }
        try host("zz-old", "2.11.0")
        XCTAssertEqual(ConfigDoctorService.accountNamesOlderPeer(
            hostsDir: hosts, since: since, me: "me"), "zz-old")
    }

    /// Files the pass can never use let it complete; the row still names them.
    func testFilesSkippedForGoodAreNamedAfterACompletePass() {
        var done = record(complete: true)
        done.skipped.permanent = 2
        for shared in [false, true] {
            let row = rows(record: done, shared: shared)
            XCTAssertEqual(row.map(\.severity), [.warn], "\(shared)")
            XCTAssertTrue(row.first?.detail.contains("2 files") ?? false, "\(shared)")
            XCTAssertNil(row.first?.action, "another pass cannot change them")
        }
    }

    /// The workspaces root the Doctor was asked about, not the default one.
    func testThePassStateFollowsTheGivenWorkspacesRoot() throws {
        let given = fileManager.temporaryDirectory
            .appendingPathComponent("names-root-\(UUID().uuidString)", isDirectory: true)
        let other = fileManager.temporaryDirectory
            .appendingPathComponent("names-other-\(UUID().uuidString)", isDirectory: true)
        let workspace = given.appendingPathComponent("namesroot", isDirectory: true)
        let state = workspace.appendingPathComponent("jamf-cli-data/state", isDirectory: true)
        try fileManager.createDirectory(at: state, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: other, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", other.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? fileManager.removeItem(at: given)
            try? fileManager.removeItem(at: other)
        }
        try "shared_workspace:\n  enabled: true\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true,
            encoding: .utf8)
        let record = #"{"version":\#(ReportEngine.accountNameReducerVersion),"#
            + #""startedAt":"2026-01-01T00:00:00Z","complete":true,"#
            + #""checked":3,"reduced":1,"skipped":{"permanent":0,"unreadable":0,"#
            + #""writeFailed":0,"placeholder":0,"folderFailed":0},"left":0}"#
        try Data(record.utf8).write(
            to: state.appendingPathComponent(ReportEngine.accountNamesResultFile))
        let pass = ConfigDoctorService.accountNamePass(profile: "namesroot", workspaceRoot: given)
        XCTAssertEqual(pass.record?.reduced, 1)
        XCTAssertFalse(pass.gateLocal)
    }

    /// The pass refuses while another workspace set to a snapshot folder here keeps names; the
    /// row says so instead of promising the next collect.
    func testASharedDataFolderThatKeepsNamesIsNamed() {
        for (shared, record) in [(false, nil), (false, record(complete: false)),
                                 (true, nil)] as [(Bool, ReportEngine.AccountNameReduceRecord?)] {
            let row = ConfigDoctorService.accountNameRows(
                profile: "names", configured: false, effective: false,
                pass: Pass(setting: .absent, record: record, gateLocal: true, olderPeer: nil,
                           heldBy: .init(workspace: "keeper", why: .keeps)),
                onSharedStorage: { shared })
            XCTAssertEqual(row.map(\.severity), [.suggest], "\(shared)")
            XCTAssertEqual(
                row.first?.detail,
                "Workspace 'keeper' shares a snapshot folder with this workspace, and "
                    + "jamf_cli.keep_account_names is true in its config.yaml. If that is set to "
                    + "false, the app can remove the names from the saved snapshots of both "
                    + "workspaces. Until that changes, the pass that removes account names from "
                    + "snapshots saved before 2.12 removes nothing here. A removal cannot be "
                    + "undone.", "\(shared)")
            XCTAssertNil(row.first?.hint, "\(shared)")
            XCTAssertFalse(row.first?.detail.contains("next collect") ?? true, "\(shared)")
            XCTAssertNil(row.first?.action, "\(shared)")
        }
    }

    /// A17 and the other values that turn the pass off.
    func testAKeptOrUnreadableValueSaysThePassIsOff() {
        let waiting = rows(configured: true, setting: .keep, shared: true)
        XCTAssertEqual(waiting.map(\.severity), [.suggest])
        XCTAssertTrue(waiting.first?.detail.contains("not confirmed") ?? false)
        XCTAssertTrue(waiting.first?.detail.contains("still removed") ?? false)
        XCTAssertTrue(waiting.first?.detail.contains("is off while it is true") ?? false)

        let typed = rows(setting: .notBoolean)
        XCTAssertEqual(typed.map(\.severity), [.suggest])
        XCTAssertTrue(
            typed.first?.detail.hasSuffix(
                "The pass that removes account names from snapshots saved before 2.12 is off "
                    + "while the app cannot tell from config.yaml whether "
                    + "jamf_cli.keep_account_names is true or false.") ?? false,
            typed.first?.detail ?? "none")
        // A typed true beside a skipped line is no confirmed true: the row does not say it is.
        let unclear = rows(configured: true, setting: .notBoolean)
        XCTAssertFalse(
            unclear.first?.detail.contains("is true in config.yaml") ?? true,
            unclear.first?.detail ?? "none")

        let kept = rows(configured: true, effective: true, setting: .keep)
        XCTAssertEqual(kept.map(\.id), ["snapshots.account_names"])
        XCTAssertTrue(kept.first?.title.contains("kept") ?? false)
        XCTAssertFalse(kept.first?.detail.contains("retention") ?? true)
        let keptShared = rows(configured: true, effective: true, setting: .keep, shared: true)
        XCTAssertEqual(keptShared.map(\.id),
                       ["snapshots.account_names", "snapshots.account_names_shared"])
        XCTAssertEqual(keptShared.last?.severity, .warn)
    }

    /// yes, on and 1 opt in to absolute paths, as they always have; the row suggests true.
    func testAnOptInSpelledOtherThanTrueIsASuggestion() throws {
        for value in ["yes", "ON", "1"] {
            let yaml = "output:\n  allow_absolute_paths: \(value)\n"
            let rows = ConfigDoctorService.fileReadBooleanRows(
                try ConfigLoader.rawMapping(fromYAML: yaml))
            XCTAssertEqual(rows.map(\.severity), [.suggest], value)
            XCTAssertEqual(rows.first?.detail, "\"\(value)\" opts in, as true does.", value)
            XCTAssertEqual(rows.first?.hint, "Write true: the rest of config.yaml reads only true "
                + "and false.", value)
        }
    }

    func testTrueFalseAndAbsentKeysGiveNoRow() throws {
        for yaml in [
            "output:\n  allow_absolute_paths: \"true\"\nhtml:\n  track_history: False\n",
            "output:\n  allow_absolute_paths:\n",
            "output:\n  allow_absolute_paths: no\n",
            "output:\n  allow_absolute_paths: \"OFF\"\n",
            "other: 1\n",
        ] {
            let root = try ConfigLoader.rawMapping(fromYAML: yaml)
            XCTAssertEqual(ConfigDoctorService.fileReadBooleanRows(root), [], yaml)
        }
    }

    func testReaderRowsReadTheWorkspaceConfig() throws {
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-doctor-reader-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("doctor", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        try "output:\n  allow_absolute_paths: on\n    stray: 1\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertEqual(
            ConfigDoctorService.readerRows(profile: "doctor", workspaceRoot: root).map(\.id),
            ["config.parse_note.0", "config.value.output.allow_absolute_paths"])
        XCTAssertEqual(ConfigDoctorService.readerRows(profile: "absent", workspaceRoot: root), [])
    }

    // MARK: - Lines the reader skipped

    func testEachParseNoteIsAWarningNamingItsLine() throws {
        let notes = try YAMLCodec.decode("""
            thresholds:
              stale_device_days: 10
              stale_device_days: 45
            output:
              output_dir: Elsewhere
                 keep_latest_runs: 3
            """).parseNotes
        let rows = ConfigDoctorService.parseNoteRows(notes)
        XCTAssertEqual(rows, [
            DoctorRow(
                id: "config.parse_note.0", severity: .warn, title: "config.yaml line 2",
                detail: "\"stale_device_days\" is set again on line 3, and that value is the "
                    + "one read.",
                hint: "Remove one of the two lines."),
            DoctorRow(
                id: "config.parse_note.1", severity: .warn, title: "config.yaml line 6",
                detail: "Indented 5 spaces where 2 spaces were expected, so it was not read.",
                hint: "Line it up with the other keys of its block."),
        ])
    }

    func testEveryKindOfNoteHasAHint() {
        let kinds: [YAMLCodec.ParseNote.Kind] = [
            .indentation(found: 1, expected: 0), .noKey, .tab(spaces: 0),
            .duplicateKey("a", readLine: 2), .blockScalar(key: "a", indicator: "|"), .orphanItems,
            .unclosedFlow, .secondDocument, .nestingTooDeep,
        ]
        let hints = ConfigDoctorService.parseNoteRows(kinds.map { .init(line: 1, kind: $0) })
            .compactMap(\.hint)
        XCTAssertEqual(hints.count, kinds.count)
        XCTAssertEqual(Set(hints).count, kinds.count)
    }

    func testMoreThanTwentyNotesEndInOneRowSayingHowManyMore() {
        let notes = (1...23).map { YAMLCodec.ParseNote(line: $0, kind: .noKey) }
        let rows = ConfigDoctorService.parseNoteRows(notes)
        XCTAssertEqual(rows.count, 21)
        XCTAssertEqual(rows.last?.id, "config.parse_note.more")
        XCTAssertEqual(rows.last?.severity, .warn)
        XCTAssertEqual(rows.last?.detail, "3 more lines in config.yaml were not read as written.")
        XCTAssertEqual(ConfigDoctorService.parseNoteRows(Array(notes.prefix(21))).last?.detail,
                       "1 more line in config.yaml was not read as written.")
        XCTAssertEqual(ConfigDoctorService.parseNoteRows(Array(notes.prefix(20))).count, 20)
    }

    /// `protect.backup_on_synced_storage` reads as off for anything but a boolean.
    func testAProtectBackupOptInThatIsNotABooleanReadsAsFalse() throws {
        let root = try ConfigLoader.rawMapping(
            fromYAML: "protect:\n  backup_on_synced_storage: yes please\n")
        let rows = ConfigDoctorService.fileReadBooleanRows(root)
        XCTAssertEqual(rows.map(\.id), ["config.value.protect.backup_on_synced_storage"])
        XCTAssertEqual(rows.first?.severity, .warn)
        XCTAssertEqual(ConfigDoctorService.fileReadBooleanRows(
            try ConfigLoader.rawMapping(fromYAML: "protect:\n  backup_on_synced_storage: true\n")),
            [])
    }

    // MARK: - Merged workspace folders

    private typealias Record = ReportEngine.AccountNameReduceRecord

    /// A workspaces root holding "namesdoc", on storage other Macs reach unless `shared` is
    /// false, with a removal this Mac ran on record: its `seen`, and the folders left waiting.
    private func mergedRoot(
        shared: Bool = true, settings: String = "", seen: [String]? = nil, waiting: Int = 0
    ) throws -> URL {
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("names-merged-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let workspace = root.appendingPathComponent("namesdoc", isDirectory: true)
        let state = workspace.appendingPathComponent("jamf-cli-data/state", isDirectory: true)
        try fileManager.createDirectory(at: state, withIntermediateDirectories: true)
        try write("jamf_cli:\n  profile: \"namesdoc\"\n" + settings
            + (shared ? "shared_workspace:\n  enabled: true\n" : ""),
                  workspace.appendingPathComponent("config.yaml"))
        // Before this Mac's record: the test app-support folder follows the root.
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        var record = Record(startedAt: Date())
        record.completedAt = Date()
        record.complete = waiting == 0
        record.waiting = waiting
        record.seen = seen
        let own = ReportEngine.ownAccountNameRecordURL(
            workspace: "namesdoc", appSupport: AppSupport.directory())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for url in [own, state.appendingPathComponent(ReportEngine.accountNamesResultFile)] {
            try encoder.encode(record).write(to: url)
        }
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            WorkspaceMergeJournal.clearStarted(
                target: "namesdoc", appSupport: AppSupport.directory())
            try? FileManager.default.removeItem(at: own)
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    private func write(_ text: String, _ url: URL) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// A merged folder with `files` snapshots; `keep` is its own setting, nil writes no config.
    private func merged(
        _ root: URL, _ name: String, files: Int = 1, keep: String? = "false"
    ) throws {
        let folder = root.appendingPathComponent("_merged/\(name)", isDirectory: true)
        if let keep {
            try write("jamf_cli:\n  keep_account_names: \(keep)\n",
                      folder.appendingPathComponent("workspace/config.yaml"))
        }
        for index in 1...files {
            try write("[]", folder.appendingPathComponent(
                "archive/snapshots/computers/computers_2025-01-0\(index)T000000.json"))
        }
    }

    /// The two files of an unfinished merge into "namesdoc"; `noted` adds this Mac's note.
    private func unfinishedMerge(_ root: URL, _ name: String, noted: Bool) throws {
        let automation = root.appendingPathComponent("namesdoc/automation", isDirectory: true)
        let plan = Data("plan".utf8)
        let hash = WorkspaceMergeJournal.sha256Hex(plan)
        let folder = "/elsewhere/_merged/\(name)"
        try WorkspaceMergeJournal.write(
            .init(done: 0, planSHA256: hash, mergedFolder: folder),
            to: automation.appendingPathComponent(".merge-journal.json"))
        try plan.write(to: automation.appendingPathComponent(".merge-plan.json"))
        guard noted else { return }
        try WorkspaceMergeJournal.markStarted(
            planSHA256: hash, target: "namesdoc", mergedFolder: folder, done: 0,
            appSupport: AppSupport.directory())
    }

    private func doctorRows(_ root: URL) -> [DoctorRow] {
        ConfigDoctorService.accountNameRows(
            profile: "namesdoc", configured: false, effective: false,
            pass: ConfigDoctorService.accountNamePass(profile: "namesdoc", workspaceRoot: root),
            onSharedStorage: { false })
    }

    private func namesRow(_ root: URL) -> DoctorRow? {
        doctorRows(root).first { $0.id == "snapshots.account_names" }
    }

    private func peerClaim(_ root: URL) throws {
        let stamp = ISO8601DateFormatter()
        try write(#"{"host":{"id":"other-mac","name":"Other"},"operation":"collect","#
            + #""startedAt":"\#(stamp.string(from: Date()))","#
            + #""expiresAt":"\#(stamp.string(from: Date().addingTimeInterval(3600)))","#
            + #""pid":1,"appVersion":"3.0"}"#,
            root.appendingPathComponent("peer/automation/.workspace-claim.json"))
    }

    func testAnotherMacsRunBringsNoRowBackOnceEverythingIsChecked() throws {
        let root = try mergedRoot(seen: ["merged/old-20260101-120000#1"])
        try merged(root, "old-20260101-120000")
        XCTAssertNil(namesRow(root))
        try peerClaim(root)
        XCTAssertNil(namesRow(root), "nothing waits: every folder was checked")
        // A merge that is still running there: its Mac comes before Start over.
        try unfinishedMerge(root, "new-20260101-120000", noted: false)
        XCTAssertTrue(namesRow(root)?.detail.hasPrefix(
            "Merged workspace folders wait while Other is") ?? false)
    }

    func testANewFolderThatKeepsItsNamesAsksForNoRemoval() throws {
        let root = try mergedRoot(seen: [])
        try merged(root, "own-20260101-120000", keep: "true")
        XCTAssertEqual(doctorRows(root).map(\.id), ["snapshots.merged_folders_kept"])
        try merged(root, "own-20260101-120000", keep: "false")
        XCTAssertNotNil(namesRow(root), "its setting now lets a pass change it")
    }

    func testAMergedFolderBringsBackTheSharedWorkspacesRow() throws {
        let root = try mergedRoot()
        XCTAssertNil(namesRow(root))
        try merged(root, "old-20260101-120000")
        let row = try XCTUnwrap(namesRow(root), "a folder the record does not list")
        XCTAssertTrue(row.detail.contains("waiting to be checked"), row.detail)
        XCTAssertEqual(row.action, .reduceAccountNames(profile: "namesdoc"))
    }

    func testAFileThatArrivesLaterBringsTheRowBack() throws {
        let seen = ["merged/old-20260101-120000#1", "kept/own-20260101-120000"]
        let root = try mergedRoot(seen: seen)
        try merged(root, "old-20260101-120000")
        try merged(root, "own-20260101-120000", keep: "true")
        XCTAssertNil(namesRow(root))
        try merged(root, "own-20260101-120000", files: 2, keep: "true")
        XCTAssertNil(namesRow(root), "a kept folder's files are not counted")
        try merged(root, "old-20260101-120000", files: 2)
        XCTAssertNotNil(namesRow(root), "one more file than was listed")

        let local = try mergedRoot(shared: false, seen: seen)
        try merged(local, "old-20260101-120000", files: 2)
        XCTAssertNil(namesRow(local), "the next collect lists the files again")
    }

    func testTheRowAndToastNameTheMergeToFinish() throws {
        let root = try mergedRoot(waiting: 1)
        try merged(root, "old-20260101-120000")
        try write("plan", root.appendingPathComponent("namesdoc/automation/.merge-plan.json"))
        let row = try XCTUnwrap(namesRow(root))
        XCTAssertEqual(row.severity, .warn)
        XCTAssertTrue(row.detail.hasPrefix(
            "Merged workspace folders wait: the record of a merge into 'namesdoc'"), row.detail)
        XCTAssertNil(row.action)
        XCTAssertTrue(row.hint?.contains("Environment card is not shown") ?? false)
        XCTAssertEqual(row.names, ["namesdoc"])
    }

    func testTheRowOffersResumeOnlyWhereTheMergeBegan() throws {
        let root = try mergedRoot(waiting: 1)
        try merged(root, "old-20260101-120000")
        try unfinishedMerge(root, "old-20260101-120000", noted: true)
        var row = try XCTUnwrap(namesRow(root))
        XCTAssertTrue(row.detail.hasSuffix(
            "Choose Resume or Start over on its Environment card."), row.detail)
        XCTAssertNil(row.action)

        // A plan file that is not the journal's own: the card offers Start over alone.
        let plan = root.appendingPathComponent("namesdoc/automation/.merge-plan.json")
        try Data("changed".utf8).write(to: plan)
        row = try XCTUnwrap(namesRow(root))
        XCTAssertFalse(row.detail.contains("Resume"), row.detail)
        XCTAssertTrue(row.detail.hasSuffix("or choose Start over here."), row.detail)
        try Data("plan".utf8).write(to: plan)

        WorkspaceMergeJournal.clearStarted(target: "namesdoc", appSupport: AppSupport.directory())
        row = try XCTUnwrap(namesRow(root))
        XCTAssertTrue(row.detail.hasSuffix(
            "Finish it on the Mac that began it, or choose Start over here."), row.detail)
        XCTAssertFalse(row.detail.contains("Resume"), row.detail)

        let stamp = ISO8601DateFormatter()
        try write(#"{"host":{"id":"other-mac","name":"Other"},"operation":"collect","#
            + #""startedAt":"\#(stamp.string(from: Date()))","#
            + #""expiresAt":"\#(stamp.string(from: Date().addingTimeInterval(3600)))","#
            + #""pid":1,"appVersion":"3.0"}"#,
            root.appendingPathComponent("peer/automation/.workspace-claim.json"))
        row = try XCTUnwrap(namesRow(root))
        XCTAssertTrue(row.detail.hasPrefix("Merged workspace folders wait while Other is"),
                      row.detail)
        XCTAssertNil(row.hint)
        XCTAssertNil(row.action)
        XCTAssertEqual(row.names, ["Other"])
    }

    func testConfigDoctorCountsMobileSnapshotsNotChecked() throws {
        let data = fileManager.temporaryDirectory
            .appendingPathComponent("unchecked-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: data) }
        XCTAssertEqual(ConfigDoctorService.lostModeUncheckedRows(dataDir: data), [], "no list")
        func rows(_ counts: String, version: Int = 1) throws -> [DoctorRow] {
            try write(#"{"version":\#(version),"files":{},\#(counts)}"#,
                      data.appendingPathComponent("state/\(ReportEngine.lostModeCheckedFile)"))
            return ConfigDoctorService.lostModeUncheckedRows(dataDir: data)
        }
        let row = try XCTUnwrap(try rows(#""cloud":2,"other":3"#).first)
        XCTAssertEqual(row.severity, .suggest)
        XCTAssertEqual(row.title, "Mobile device snapshots not yet checked for Lost Mode text")
        XCTAssertTrue(row.detail.contains("2 snapshots stored only in the cloud"), row.detail)
        XCTAssertTrue(row.detail.contains("3 snapshots were not reached"), row.detail)
        XCTAssertNil(row.action)

        let one = try XCTUnwrap(try rows(#""cloud":1,"other":0"#).first)
        XCTAssertTrue(one.detail.hasPrefix("As of the last collect, 1 snapshot stored only"),
                      one.detail)
        XCTAssertFalse(one.detail.contains("not reached"), one.detail)

        let huge = try XCTUnwrap(try rows(#""cloud":0,"other":\#(Int.max)"#).first)
        XCTAssertTrue(huge.detail.contains("1000000 snapshots"), huge.detail)

        XCTAssertEqual(try rows(#""cloud":-4,"other":-1"#), [])
        XCTAssertEqual(try rows(#""cloud":0,"other":0"#), [])
        XCTAssertEqual(try rows(#""cloud":2,"other":3"#, version: 9), [], "another version")
    }

    func testTheRowCountsMergedFoldersWhileNamesAreKept() throws {
        let root = try mergedRoot(settings: "  keep_account_names: true\n")
        try merged(root, "old-20260101-120000")
        try merged(root, "new-20260101-120000")
        try unfinishedMerge(root, "new-20260101-120000", noted: false)
        try merged(root, "own-20260101-120000", keep: "true")
        try merged(root, "bare-20260101-120000", keep: nil)
        try merged(root, "read-20260101-120000")
        let data = root.appendingPathComponent(
            "_merged/read-20260101-120000/workspace/jamf-cli-data").path
        try fileManager.createDirectory(atPath: data, withIntermediateDirectories: true)
        try write("jamf_cli:\n  keep_account_names: true\n",
                  root.appendingPathComponent("reader/config.yaml"))
        var pass = ConfigDoctorService.accountNamePass(profile: "namesdoc", workspaceRoot: root)
        // A temporary folder is refused as a configured data folder, so the lookup is given.
        pass.merged = SavedCopyFolders.find(
            root: root, appSupport: AppSupport.directory(),
            dataDirOf: {
                $0.lastPathComponent == "reader" ? URL(fileURLWithPath: data) : nil
            })
        let rows = ConfigDoctorService.accountNameRows(
            profile: "namesdoc", configured: false, effective: false, pass: pass,
            onSharedStorage: { false })

        let detail = try XCTUnwrap(rows.first).detail
        XCTAssertTrue(detail.contains("1 of them came from a workspace"), detail)
        XCTAssertTrue(detail.hasSuffix("Other Macs may use the same folders."), detail)
        let kept = try XCTUnwrap(rows.first { $0.id == "snapshots.merged_folders_kept" })
        XCTAssertEqual(kept.severity, .suggest)
        XCTAssertNil(kept.action)
        for part in ["because jamf_cli.keep_account_names is true",
                     "because its settings do not clearly allow removing them.",
                     "because a workspace in use may keep account names in it."] {
            XCTAssertTrue(kept.detail.contains("1 merged workspace folder kept its account "
                + "names, " + part), "\(part): \(kept.detail)")
        }
    }

    /// `maybe` in a merged folder's own file, and in a workspace in use that has its data there.
    func testAnUnclearSettingKeepsAMergedFoldersNames() throws {
        let root = try mergedRoot(settings: "  keep_account_names: false\n")
        try merged(root, "own-20260101-120000", keep: "maybe")
        try merged(root, "read-20260101-120000")
        let data = root.appendingPathComponent(
            "_merged/read-20260101-120000/workspace/jamf-cli-data").path
        try fileManager.createDirectory(atPath: data, withIntermediateDirectories: true)
        try write("jamf_cli:\n  keep_account_names: maybe\n",
                  root.appendingPathComponent("reader/config.yaml"))
        let found = SavedCopyFolders.find(
            root: root, appSupport: AppSupport.directory(),
            dataDirOf: {
                $0.lastPathComponent == "reader" ? URL(fileURLWithPath: data) : nil
            })
        XCTAssertEqual(
            try XCTUnwrap(ConfigDoctorService.keptMergedRows(found).first).detail,
            "1 merged workspace folder kept its account names, because its settings do not "
                + "clearly allow removing them. 1 merged workspace folder kept its account "
                + "names, because a workspace in use may keep account names in it.")
    }

    func testTheRowNamesSeveralMergedFoldersAWorkspaceUses() throws {
        var merged = SavedCopyFolders.Found()
        merged.ready = [
            .init(name: "a", kept: .workspace), .init(name: "b", kept: .workspace),
            .init(name: "c", kept: .unknown), .init(name: "d", kept: .unknown),
        ]
        XCTAssertEqual(
            try XCTUnwrap(ConfigDoctorService.keptMergedRows(merged).first).detail,
            "2 merged workspace folders kept their account names, because their settings do not "
                + "clearly allow removing them. 2 merged workspace folders kept their account "
                + "names, because a workspace in use may keep account names in them.")
    }

    /// A merged folder a linked workspace uses is not one to move to the Trash.
    func testNoTrashAdviceForAMergedFolderInUse() throws {
        let name = "old-20260101-120000"
        func kept(keep: String, linked: Bool) throws -> [DoctorRow] {
            let root = try mergedRoot(shared: false, settings: "  keep_account_names: true\n")
            try merged(root, name, keep: keep)
            if linked {
                try fileManager.createSymbolicLink(
                    atPath: root.appendingPathComponent("old").path,
                    withDestinationPath: "_merged/\(name)/workspace")
            }
            return ConfigDoctorService.accountNameRows(
                profile: "namesdoc", configured: true, effective: true,
                pass: ConfigDoctorService.accountNamePass(
                    profile: "namesdoc", workspaceRoot: root),
                onSharedStorage: { false })
        }

        for linked in [false, true] {
            let rows = try kept(keep: "false", linked: linked)
            XCTAssertEqual(rows.contains { $0.detail.contains("Trash") }, !linked, "\(linked)")
            let row = try XCTUnwrap(try kept(keep: "true", linked: linked)
                .first { $0.id == "snapshots.merged_folders_kept" })
            XCTAssertEqual(row.hint == nil, linked, "\(linked)")
        }
    }
}
