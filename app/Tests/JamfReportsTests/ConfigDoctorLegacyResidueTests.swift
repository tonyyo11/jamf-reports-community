import XCTest
@testable import JamfReports

/// Read-only Doctor rows for what earlier installs left (W9 PR 2). Each row is a pure function
/// of a folder and a storage verdict, so a test needs no sync provider; the one run-level test
/// proves the probes-off run builds none of them.
final class ConfigDoctorLegacyResidueTests: XCTestCase {

    private var dir: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        try super.setUpWithError()
        dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("jrc-legacy-rows-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: dir)
        try super.tearDownWithError()
    }

    private func folder(_ name: String, under parent: URL? = nil) throws -> URL {
        let url = (parent ?? dir).appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    // MARK: R2 backups

    private func backup(_ name: String, in backups: URL, manifest: String?) throws {
        let url = try folder(name, under: backups)
        if let manifest { try write(manifest, to: url.appendingPathComponent("manifest.json")) }
    }

    func testBackupsWithAJamfProPartWarnOnSharedStorageOnly() throws {
        let backups = try folder("backups")
        try backup("a", in: backups, manifest: #"{"label":"scheduled-1"}"#)
        try backup("b", in: backups, manifest: #"{"products":{"pro":{"state":"ok"}}}"#)
        try backup("skipped", in: backups, manifest: #"{"products":{"pro":{"state":"skipped"}}}"#)
        try backup("nomanifest", in: backups, manifest: nil)
        let shared = ProBackup.SyncedStorageChoice(place: "on iCloud Drive", setting: .notChosen)

        let rows = ConfigDoctorService.proBackupResidueRows(backupsDir: backups, choice: shared)
        XCTAssertEqual(rows.map(\.id), ["backup.pro_on_shared_storage"])
        XCTAssertEqual(rows.first?.severity, .warn)
        XCTAssertTrue(rows.first?.detail.contains(": 2") == true, rows.first?.detail ?? "")

        XCTAssertEqual(
            ConfigDoctorService.proBackupResidueRows(backupsDir: backups, choice: nil), [],
            "local storage")
        XCTAssertEqual(
            ConfigDoctorService.proBackupResidueRows(
                backupsDir: backups,
                choice: ProBackup.SyncedStorageChoice(place: "on iCloud Drive", setting: .allowed)),
            [], "the operator allowed Jamf Pro backups here")
    }

    func testTheNewestBackupDateIsNotOneStillToCome() throws {
        let backups = try folder("backups")
        for (name, date) in [("a", 1_780_000_000.0), ("ahead", 4_070_908_800)] {
            try backup(name, in: backups, manifest: #"{"label":"scheduled-1"}"#)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: date)],
                ofItemAtPath: backups.appendingPathComponent(name).path)
        }
        let detail = ConfigDoctorService.proBackupResidueRows(
            backupsDir: backups,
            choice: ProBackup.SyncedStorageChoice(place: "on iCloud Drive", setting: .notChosen)
        ).first?.detail ?? ""
        XCTAssertTrue(detail.contains("2026"), detail)
        XCTAssertFalse(detail.contains("2099") || detail.contains("2098"), detail)
    }

    // MARK: R3 csv exports

    func testCSVExportsAreCountedAndSeverityFollowsStorage() throws {
        let snaps = try folder("snapshots")
        try write("x", to: snaps.appendingPathComponent("computers_20260101-010101.csv"))
        try write("x", to: snaps.appendingPathComponent("computers_20260102-010101.csv"))
        try write("x", to: snaps.appendingPathComponent("other.csv"))
        try fm.createSymbolicLink(
            at: snaps.appendingPathComponent("computers_link.csv"),
            withDestinationURL: snaps.appendingPathComponent("other.csv"))

        let local = ConfigDoctorService.csvExportRows(historicalDir: snaps, shared: false)
        XCTAssertEqual(local.map(\.id), ["snapshots.csv_exports"])
        XCTAssertEqual(local.first?.severity, .suggest)
        XCTAssertTrue(local.first?.detail.contains(": 2") == true, local.first?.detail ?? "")
        XCTAssertEqual(
            ConfigDoctorService.csvExportRows(historicalDir: snaps, shared: true).first?.severity,
            .warn)
        XCTAssertEqual(
            ConfigDoctorService.csvExportRows(
                historicalDir: dir.appendingPathComponent("none"), shared: true), [])
    }

    func testTheExportDatesAreTheDaysOnThisMac() throws {
        let snaps = try folder("snapshots")
        for (name, day, hour) in [("computers_a.csv", 3, 0), ("computers_b.csv", 5, 23)] {
            let url = snaps.appendingPathComponent(name)
            try write("x", to: url)
            let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(
                year: 2026, month: 3, day: day, hour: hour, minute: 30)))
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        let detail = ConfigDoctorService.csvExportRows(
            historicalDir: snaps, shared: false).first?.detail ?? ""
        XCTAssertTrue(detail.contains("dated 2026-03-03 to 2026-03-05."), detail)
    }

    // MARK: R7 diagnostics, R4 csv-inbox

    func testOldDiagnosticBundlesGetARowThatFollowsStorage() throws {
        let diag = try folder("diagnostics")
        try write("z", to: diag.appendingPathComponent("bundle.zip"))
        try write("z", to: diag.appendingPathComponent(".hidden"))

        XCTAssertEqual(
            ConfigDoctorService.oldDiagnosticsRows(workspace: dir, shared: false).first?.severity,
            .suggest)
        let shared = ConfigDoctorService.oldDiagnosticsRows(workspace: dir, shared: true)
        XCTAssertEqual(shared.map(\.id), ["workspace.old_diagnostics"])
        XCTAssertEqual(shared.first?.severity, .warn)
        XCTAssertEqual(ConfigDoctorService.oldDiagnosticsRows(workspace: nil, shared: true), [])
    }

    func testCSVInboxWarnsOnSharedStorageAndNamesInventoryExports() throws {
        let inbox = try folder("csv-inbox")
        try write("a", to: inbox.appendingPathComponent("export.csv"))
        let local = ConfigDoctorService.csvInboxRows(workspace: dir, shared: false)
        let shared = ConfigDoctorService.csvInboxRows(workspace: dir, shared: true)
        XCTAssertEqual(local.map(\.severity), [.suggest])
        XCTAssertEqual(shared.map(\.severity), [.warn])
        XCTAssertTrue(shared.first?.detail.contains("inventory exports") == true)
    }

    // MARK: Plists

    private func plist(_ label: String, args: [String], in agents: URL) throws {
        let body: [String: Any] = [
            "Label": label, "ProgramArguments": args,
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: body, format: .xml, options: 0)
        try data.write(to: agents.appendingPathComponent("\(label).plist"))
    }

    func testPlistRowsListEveryPrefixPlistExceptTickAndNeverWriteAnything() throws {
        let agents = try folder("LaunchAgents")
        let prefix = LaunchAgentWriter.labelPrefix
        let tick = "\(prefix).tick"
        try plist(tick, args: ["/Applications/JamfReports.app/Contents/MacOS/JamfReports"], in: agents)
        try plist("\(prefix).prod.daily", args: [
            "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
            "--profile", "prod", "--mode", "jamf-cli-only",
        ], in: agents)
        try plist(ManagedAutomation.label(for: .freshness), args: [
            "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
            "--all-profiles", "--mode", "snapshot-only",
        ], in: agents)
        try write("not a plist", to: agents.appendingPathComponent("\(prefix).broken.plist"))
        try write("x", to: agents.appendingPathComponent("com.other.tool.plist"))
        let before = try fm.contentsOfDirectory(atPath: agents.path).sorted()

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.severity == .warn })
        XCTAssertTrue(rows.allSatisfy { $0.id.hasPrefix("automation.legacy_plist") })
        let text = rows.map { $0.detail + ($0.hint ?? "") }.joined(separator: "\n")
        XCTAssertFalse(text.contains(tick), "the tick label is never listed")
        XCTAssertTrue(text.contains(ManagedAutomation.label(for: .freshness)), "reserved labels are")
        XCTAssertTrue(text.contains("\(prefix).broken.plist"), "an unreadable plist is named by file")
        XCTAssertTrue(text.contains("launchctl bootout gui/$UID"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: agents.path).sorted(), before)
    }

    /// The app runs an imported hourly file once a day, so removing the file loses times: the row
    /// says to note them.
    func testAPlistTimedOtherwiseSaysToNoteItsTimes() throws {
        let agents = try folder("LaunchAgents")
        let label = "\(LaunchAgentWriter.labelPrefix).prod.hourly"
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "ProgramArguments": sampleArgs,
                               "StartCalendarInterval": ["Minute": 30]],
            format: .xml, options: 0)
            .write(to: agents.appendingPathComponent("\(label).plist"))

        let records = [try sampleRecord(label, "Daily 06:00")]
        func rows() -> [DoctorRow] {
            ConfigDoctorService.legacyPlistRows(agentsDir: agents, records: records)
        }
        let row = try XCTUnwrap(rows().first)

        XCTAssertTrue(row.detail.contains("twice"), row.detail)
        XCTAssertTrue(row.hint?.contains("Note the times") == true, row.hint ?? "no hint")

        try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "ProgramArguments": sampleArgs,
                               "StartCalendarInterval": ["Hour": 6, "Minute": 0]],
            format: .xml, options: 0)
            .write(to: agents.appendingPathComponent("\(label).plist"))
        let same = try XCTUnwrap(rows().first)
        XCTAssertTrue(same.hint?.contains("To stop it for good") == true, same.hint ?? "no hint")
    }

    /// The row speaks for what the app does now, which is its own record, not the file.
    func testTheRowFollowsTheAppsRecordNotTheFile() throws {
        let agents = try folder("LaunchAgents")
        let label = "\(LaunchAgentWriter.labelPrefix).prod.daily"
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "ProgramArguments": sampleArgs,
                               "StartCalendarInterval": ["Hour": 6, "Minute": 0]],
            format: .xml, options: 0)
            .write(to: agents.appendingPathComponent("\(label).plist"))
        func row(_ time: String, enabled: Bool = true, listRead: Bool = true) throws -> String {
            // Another schedule first: the row follows its own record, not the first one.
            let records = [
                try sampleRecord("\(LaunchAgentWriter.labelPrefix).prod.other", "Daily 23:00"),
                try sampleRecord(label, time, enabled: enabled),
            ]
            let rows = ConfigDoctorService.legacyPlistRows(
                agentsDir: agents, records: listRead ? records : nil)
            let row = try XCTUnwrap(rows.first)
            return row.detail + " " + (row.hint ?? "")
        }

        let moved = try row("Daily 09:00")
        XCTAssertTrue(moved.contains("twice") && moved.contains("Note the times"), moved)
        let unread = try row("2× weekly · Mon 08:00")
        XCTAssertTrue(unread.contains("cannot read") && unread.contains("Note the times"), unread)
        let same = try row("Daily 06:00")
        XCTAssertTrue(same.contains("To stop it for good"), same)
        let off = try row("Daily 06:00", enabled: false)
        XCTAssertTrue(off.contains("off in the app") && !off.contains("twice"), off)
        let unlisted = try row("Daily 06:00", listRead: false)
        XCTAssertTrue(
            unlisted.contains("cannot read its schedule list")
                && unlisted.contains("Note the times"), unlisted)
    }

    /// A schedule deleted in the app, or a file that arrived after the import ran: nothing in
    /// the app runs it, so it is no second copy and may be all that runs.
    func testAPlistWithNoScheduleInTheAppIsNotCalledACopy() throws {
        let agents = try folder("LaunchAgents")
        try plist("\(LaunchAgentWriter.labelPrefix).prod.daily", args: sampleArgs, in: agents)

        let row = try XCTUnwrap(ConfigDoctorService.legacyPlistRows(agentsDir: agents).first)

        XCTAssertTrue(row.detail.contains("no schedule for this file"), row.detail)
        XCTAssertFalse(row.detail.contains("twice"), row.detail)
        XCTAssertTrue(row.hint?.contains("Rebuild the schedule") == true, row.hint ?? "no hint")
    }

    /// With the background item off the app runs nothing, so no command removes the file.
    func testAPlistTheAppCannotReadIsNotSimplyStopped() throws {
        let dir = try folder("Unread")
        // A dot in the slug: a label releases before 2.8 allowed and the app cannot read now.
        try plist("\(LaunchAgentWriter.labelPrefix).prod.weekly.report",
                  args: ["/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                         "--scheduled-run"],
                  in: dir)
        func row(itemOn: Bool) throws -> DoctorRow {
            try XCTUnwrap(ConfigDoctorService.legacyPlistRows(
                agentsDir: dir, records: [], itemOn: itemOn).first)
        }
        let on = try row(itemOn: true)
        XCTAssertTrue(on.detail.contains("cannot import it"), on.detail)
        XCTAssertTrue(on.hint?.hasPrefix("Rebuild the schedule") == true, on.hint ?? "no hint")
        let off = try row(itemOn: false).hint ?? ""
        XCTAssertTrue(off.contains("Login Items"), off)
        XCTAssertFalse(off.contains("launchctl"), off)
    }

    func testWithTheBackgroundItemOffNoRowRemovesAnImportedPlist() throws {
        let agents = try folder("LaunchAgents")
        let label = "\(LaunchAgentWriter.labelPrefix).prod.daily"
        try plist(label, args: sampleArgs, in: agents)

        let row = try XCTUnwrap(ConfigDoctorService.legacyPlistRows(
            agentsDir: agents, records: [try sampleRecord(label, "Daily 06:00")], itemOn: false
        ).first)

        XCTAssertTrue(row.detail.contains("background item is off"), row.detail)
        XCTAssertTrue(row.hint?.contains("Login Items") == true, row.hint ?? "no hint")
        XCTAssertFalse(row.hint?.contains("launchctl") == true, row.hint ?? "")
        // No record, no schedule list and a refused import may be all that runs too.
        func hint(_ records: [ScheduleRecord]?) throws -> String {
            try XCTUnwrap(ConfigDoctorService.legacyPlistRows(
                agentsDir: agents, records: records, itemOn: false).first?.hint)
        }
        for text in [try hint([]), try hint(nil)] {
            XCTAssertTrue(text.contains("Login Items"), text)
            XCTAssertFalse(text.contains("launchctl"), text)
        }
        let refusedDir = try folder("Refused")
        try plist("\(LaunchAgentWriter.labelPrefix).multi.bad",
                  args: ["/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                         "multi", "--profiles", "prod,lab"],
                  in: refusedDir)
        let refused = try XCTUnwrap(ConfigDoctorService.legacyPlistRows(
            agentsDir: refusedDir, records: [], itemOn: false).first)
        XCTAssertTrue(refused.detail.contains("was not imported"), refused.detail)
        XCTAssertFalse(refused.hint?.contains("launchctl") == true, refused.hint ?? "")
        // A reserved automation label is held too.
        let reservedDir = try folder("Reserved")
        try plist("\(LaunchAgentWriter.labelPrefix).multi.managed-scan",
                  args: ["/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                         "--scheduled-run"],
                  in: reservedDir)
        let reserved = try XCTUnwrap(ConfigDoctorService.legacyPlistRows(
            agentsDir: reservedDir, records: [], itemOn: false).first?.hint)
        XCTAssertTrue(reserved.contains("Login Items"), reserved)
        // A schedule turned off in the app runs neither way, so its file keeps the command.
        let turnedOff = try XCTUnwrap(ConfigDoctorService.legacyPlistRows(
            agentsDir: agents, records: [try sampleRecord(label, "Daily 06:00", enabled: false)],
            itemOn: false).first?.hint)
        XCTAssertTrue(turnedOff.contains("launchctl"), turnedOff)
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/JamfReports/Services/ConfigDoctorService+LegacyResidue.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("records: ScheduleStore().readLogged(),"))
        XCTAssertTrue(text.contains(
            "itemOn: LoginItemsCall.run { SMAppServiceRegistrar().status }?.isRunning == true)"))
    }

    private func sampleRecord(
        _ label: String, _ time: String, enabled: Bool = true
    ) throws -> ScheduleRecord {
        try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: label, profile: "prod", schedule: time, cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: enabled, launchAgentLabel: label)))
    }

    func testThePlistCommandNamesTheFileFoundNotTheLabel() throws {
        let agents = try folder("LaunchAgents")
        let prefix = LaunchAgentWriter.labelPrefix
        try plist("\(prefix).prod.daily", args: [
            "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
            "--profile", "prod", "--mode", "jamf-cli-only",
        ], in: agents)
        let renamed = agents.appendingPathComponent("\(prefix).renamed.plist")
        try fm.moveItem(at: agents.appendingPathComponent("\(prefix).prod.daily.plist"), to: renamed)

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        XCTAssertEqual(rows.count, 1)
        let hint = rows.first?.hint ?? ""
        XCTAssertTrue(hint.contains(ProfileName.shellWord(renamed.path)), hint)
        XCTAssertFalse(hint.contains("prod.daily.plist"), hint)
    }

    private let sampleArgs = [
        "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
        "--profile", "prod", "--mode", "jamf-cli-only",
    ]

    func testALinkedPlistGetsARowButNoCommand() throws {
        let agents = try folder("LaunchAgents")
        let prefix = LaunchAgentWriter.labelPrefix
        try plist("\(prefix).prod.daily", args: sampleArgs, in: agents)
        let target = agents.appendingPathComponent("\(prefix).prod.daily.plist")
        let link = agents.appendingPathComponent("\(prefix).link.plist")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        XCTAssertEqual(rows.count, 2)
        let linked = try XCTUnwrap(rows.first { $0.detail.contains("\(prefix).link.plist") })
        XCTAssertTrue(linked.detail.contains("not a plain file"), linked.detail)
        XCTAssertFalse(linked.hint?.contains("mv ") ?? false, linked.hint ?? "")
        XCTAssertTrue(rows.first { $0.detail.contains("prod.daily.plist") && $0.id != linked.id }?
            .hint?.contains("launchctl bootout") == true)
    }

    func testTwoFilesWithOneLabelEachGetTheirOwnCommand() throws {
        let agents = try folder("LaunchAgents")
        let prefix = LaunchAgentWriter.labelPrefix
        try plist("\(prefix).prod.daily", args: sampleArgs, in: agents)
        let copy = agents.appendingPathComponent("\(prefix).copy.plist")
        try fm.copyItem(at: agents.appendingPathComponent("\(prefix).prod.daily.plist"), to: copy)

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.contains { $0.hint?.contains("\(prefix).copy.plist") == true })
        XCTAssertTrue(rows.contains { $0.hint?.contains("\(prefix).prod.daily.plist") == true })
    }

    func testAFileNameWithHiddenCharactersKeepsItsRowAndLosesTheCommand() throws {
        let agents = try folder("LaunchAgents")
        let name = "\(LaunchAgentWriter.labelPrefix).evil\u{1B}[31m.plist"
        try write("not a plist", to: agents.appendingPathComponent(name))

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        XCTAssertEqual(rows.count, 1)
        XCTAssertFalse(rows[0].hint?.contains("launchctl") ?? false, rows[0].hint ?? "")
        XCTAssertFalse(rows[0].detail.unicodeScalars.contains { $0.value == 0x1B })
    }

    func testAListingOverTheCapSaysNPlus() throws {
        let agents = try folder("LaunchAgents")
        let cap = ConfigDoctorService.legacyListingCap
        for i in 0...cap {
            try write("x", to: agents.appendingPathComponent(
                "\(LaunchAgentWriter.labelPrefix).n\(String(format: "%04d", i)).plist"))
        }

        let rows = ConfigDoctorService.legacyPlistRows(agentsDir: agents)

        let more = try XCTUnwrap(rows.last)
        XCTAssertEqual(more.id, "automation.legacy_plist.more")
        XCTAssertTrue(more.detail.contains("\(cap - ConfigDoctorService.legacyPlistRowCap)+"),
                      more.detail)
    }

    func testNoRowAsksToMoveBackupsWhileConfigYamlCannotBeRead() throws {
        let backups = try folder("backups")
        try backup("a", in: backups, manifest: #"{"label":"scheduled-1"}"#)
        XCTAssertEqual(
            ConfigDoctorService.proBackupResidueRows(
                backupsDir: backups,
                choice: ProBackup.SyncedStorageChoice(
                    place: BackupMaintenance.unreadableConfigPlace, setting: .configUnreadable)),
            [], "a local disk is only treated as shared; nothing to move until the file reads")
    }

    func testABackupWithNoReadableManifestIsNamed() throws {
        let backups = try folder("backups")
        try backup("a", in: backups, manifest: #"{"label":"scheduled-1"}"#)
        try backup("nomanifest", in: backups, manifest: nil)
        let rows = ConfigDoctorService.proBackupResidueRows(
            backupsDir: backups,
            choice: ProBackup.SyncedStorageChoice(place: "on iCloud Drive", setting: .notChosen))
        XCTAssertTrue(rows.first?.detail.contains("could not be read: 1") == true,
                      rows.first?.detail ?? "")
    }

    func testTheOldCLIRootIsDroppedWhenItIsASensitiveFolder() throws {
        let prefs = dir.appendingPathComponent("jamf-reports.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["workspacesRootPath": "/etc"], format: .xml, options: 0)
            .write(to: prefs)
        XCTAssertNil(ConfigDoctorService.legacyCLIRoot(preferences: prefs))
    }

    // MARK: Wiring

    func testTheProbesOffRunBuildsNoResidueRows() throws {
        let rootURL = dir.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let diag = try folder("diagnostics", under: try folder("resrows", under: rootURL))
        try write("z", to: diag.appendingPathComponent("bundle.zip"))
        setenv("JRC_TEST_WORKSPACES_ROOT", rootURL.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let on = ConfigDoctorService.run(profile: "resrows", includeProbes: true)
        let off = ConfigDoctorService.run(profile: "resrows", includeProbes: false)
        XCTAssertTrue(on.rows.contains { $0.id == "workspace.old_diagnostics" })
        XCTAssertFalse(off.rows.contains { $0.id == "workspace.old_diagnostics" })
        XCTAssertFalse(off.rows.contains { $0.id.hasPrefix("automation.legacy_plist") })
        XCTAssertEqual(off.failCount, on.failCount)
    }
}
