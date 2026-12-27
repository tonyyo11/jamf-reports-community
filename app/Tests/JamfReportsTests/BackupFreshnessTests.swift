import XCTest
@testable import JamfReports

/// A backup schedule on this Mac promises a Jamf Pro backup every cadence. The check reads the
/// backups kept in the workspace folder, so it sees what a run record cannot: a run that read ok
/// and kept nothing, a quiet skip, a backup deleted since. Two cadences without one is the alert.
final class BackupFreshnessTests: XCTestCase {

    private let workspaceName = "freshness"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400
    private var root: URL!
    private var workspace: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-freshness-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        workspace = root.appendingPathComponent(workspaceName, isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("backups"), withIntermediateDirectories: true)
        // `now` is fixed; without this the folder is made after it once that day has come.
        try age(workspace)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try writeConfig("profiles:\n  jamf_pro: \(workspaceName)\n")
    }

    /// Makes `folder` a workspace added long before `now`.
    private func age(_ folder: URL) throws {
        try FileManager.default.setAttributes(
            [.creationDate: now.addingTimeInterval(-400 * day)], ofItemAtPath: folder.path)
    }

    private func writeConfig(_ text: String) throws {
        try text.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    /// A backup folder the way a run leaves it: a manifest with the date and the Jamf Pro part.
    private func backup(
        _ name: String, daysAgo: Double, pro: String? = "ok", fileCount: Int = 3,
        hostStamp: String? = nil
    ) throws {
        let folder = workspace.appendingPathComponent("backups/\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let created = ISO8601DateFormatter().string(from: now.addingTimeInterval(-daysAgo * day))
        let products = pro.map { #","products":{"pro":{"state":"\#($0)"}}"# } ?? ""
        let manifest = #"{"label":"scheduled-\#(name)","created_at":"\#(created)","# +
            #""file_count":\#(fileCount)\#(products)}"#
        try manifest.write(
            to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        if let hostStamp {
            try hostStamp.write(
                to: folder.appendingPathComponent(BackupMaintenance.ownerStampName),
                atomically: true, encoding: .utf8)
        }
    }

    private func schedule(
        _ cadence: String = "Mon 07:00", profile: String? = nil, all: Bool = false,
        list: [String]? = nil, excluding: [String]? = nil, enabled: Bool = true,
        mode: Schedule.RunMode = .backup, label: String = "com.example.backup"
    ) -> Schedule {
        var made = Schedule(
            name: "backup", profile: profile ?? workspaceName, schedule: cadence,
            cadence: "custom", mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: enabled, launchAgentLabel: label)
        if all { made.multiTarget = MultiTarget(scope: .all) }
        if let list { made.multiTarget = MultiTarget(scope: .list(list)) }
        made.excludedProfiles = excluding
        return made
    }

    private func item(
        _ schedules: [Schedule], started: [String: Date] = [:]
    ) -> AttentionItem? {
        var state = TickState()
        state.lastStarted = started
        return BackupFreshness.item(
            profile: workspaceName, logins: .init([listed(workspaceName)]), now: now, schedules: schedules,
            tickState: state)
    }

    // MARK: The cadence

    func testTheLongestGapIsTheScheduleOwnGapBetweenTwoBackups() {
        func entries(_ days: [Int]?) -> [[String: Int]] {
            guard let days else { return [["Hour": 6, "Minute": 0]] }
            return days.map { ["Weekday": $0, "Hour": 6, "Minute": 0] }
        }
        XCTAssertEqual(BackupFreshness.longestGapDays(entries(nil)), 1, "daily")
        XCTAssertEqual(BackupFreshness.longestGapDays(entries([1])), 7, "weekly")
        XCTAssertEqual(BackupFreshness.longestGapDays(entries([1, 2, 3, 4, 5])), 3, "weekdays")
        XCTAssertEqual(BackupFreshness.longestGapDays(entries([1, 4])), 4, "Monday and Thursday")
        XCTAssertEqual(BackupFreshness.longestGapDays(entries([0])), 7)
        XCTAssertEqual(BackupFreshness.longestGapDays(entries([7])), 7, "Sunday is 0 or 7")
        XCTAssertNil(BackupFreshness.longestGapDays([["Day": 1, "Hour": 3, "Minute": 0]]),
                     "a monthly cadence is not judged")
        XCTAssertNil(BackupFreshness.longestGapDays([]))
    }

    func testStaleAfterTwoGapsWeeklyFourteenDaysDailyTwo() {
        func stale(_ age: Double, every: Int) -> BackupFreshness.Stale? {
            BackupFreshness.evaluate(
                newestKept: now.addingTimeInterval(-age * day), lastStarted: nil,
                everyDays: every, now: now)
        }
        XCTAssertNil(stale(13.9, every: 7))
        XCTAssertEqual(stale(14, every: 7)?.ageDays, 14)
        XCTAssertNil(stale(1.9, every: 1))
        XCTAssertEqual(stale(2, every: 1)?.ageDays, 2)
        XCTAssertEqual(stale(20, every: 7)?.everyDays, 7)
    }

    func testNoneKeptWaitsOutARunAfterTheScheduleLastStarted() {
        func stale(startedHoursAgo: Double?) -> BackupFreshness.Stale? {
            BackupFreshness.evaluate(
                newestKept: nil,
                lastStarted: startedHoursAgo.map { now.addingTimeInterval(-$0 * 3600) },
                everyDays: 7, now: now)
        }
        XCTAssertNil(stale(startedHoursAgo: nil), "never started: no promise yet")
        XCTAssertNil(stale(startedHoursAgo: 2), "a backup may still be being written")
        let late = stale(startedHoursAgo: 5)
        XCTAssertNotNil(late)
        XCTAssertNil(late?.ageDays)
    }

    func testTheStaleDateDoesNotMoveSoADismissalHolds() throws {
        try backup("old", daysAgo: 20)
        let first = try XCTUnwrap(item([schedule()]))
        let later = try XCTUnwrap(BackupFreshness.item(
            profile: workspaceName, logins: .init([listed(workspaceName)]), now: now.addingTimeInterval(3 * day),
            schedules: [schedule()], tickState: TickState()))
        XCTAssertEqual(first.firstSeen, later.firstSeen)
        let defaults = try XCTUnwrap(InMemoryDefaults(suiteName: "jrc-freshness"))
        AttentionDismissals.dismiss([first], in: defaults)
        XCTAssertTrue(AttentionDismissals.isDismissed(later, in: defaults))
    }

    /// A file from before 2.8 under the schedule's label still fires, so "no backup runs" would
    /// be untrue.
    func testAnOldScheduleFileStillThereIsNotSaidToRunNothing() throws {
        let agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let label = "\(LaunchAgentWriter.labelPrefix).alpha.backup"
        let unread = schedule("3× weekly · Mon 08:00", label: label)
        func raised() -> AttentionItem? {
            BackupFreshness.item(
                profile: workspaceName, logins: .init([listed(workspaceName)]), now: now,
                schedules: [unread], tickState: TickState(), agentsDir: agents)
        }
        func message() -> String? { raised()?.message }
        let without = raised()?.dismissKey
        XCTAssertEqual(message()?.hasPrefix("No Jamf Pro backup of"), true, message() ?? "nil")
        try "x".write(
            to: agents.appendingPathComponent("\(label).plist"), atomically: true, encoding: .utf8)
        XCTAssertEqual(
            message(), "Only an old schedule file may still back up \(workspaceName): the app "
                + "cannot read the schedule's time. See Config Doctor.")
        XCTAssertNotEqual(raised()?.dismissKey, without, "dismissing one does not hide the other")
    }

    /// A long workspace name is what gets cut, never the sentence that says what to do.
    func testALongNameNeverCutsTheSentence() {
        let name = String(repeating: "w", count: 60)
        let messages = [
            (BackupFreshness.timeUnreadMessage(profile: name, oldFile: false),
             "Delete the schedule and add it again."),
            (BackupFreshness.timeUnreadMessage(profile: name, oldFile: true), "See Config Doctor."),
            (BackupFreshness.folderUnreadMessage(profile: name), "See Config Doctor."),
        ]
        for (message, ending) in messages {
            XCTAssertTrue(message.hasSuffix(ending), message)
            XCTAssertLessThanOrEqual(message.count, AttentionItem.maxMessageLength)
        }
        XCTAssertTrue(messages.allSatisfy { $0.0.contains("www…") })
    }

    /// English stays under the limit for the stale-backup sentence and the one for a workspace
    /// that cannot run; other languages do not, so both are cut in the name the same way.
    func testTheOtherSentencesCutTheNameToo() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for (file, uses) in [("BackupFreshness", 3), ("EnvironmentAttention", 1)] {
            let source = try String(contentsOf: app.appendingPathComponent(
                "Sources/JamfReports/Services/\(file).swift"), encoding: .utf8)
            XCTAssertEqual(
                source.components(separatedBy: "AttentionItem.message(naming:").count - 1, uses,
                file)
        }
    }

    /// In every language each of those sentences leaves at least 30 characters for the name.
    func testEveryBackupSentenceLeavesRoomForAName() {
        let sentences = LocalizationCatalogTests.translatable.filter {
            $0.key.contains("Jamf Pro backup of %@") || $0.key.contains("may still back up %@")
                || $0.key.hasPrefix("Nothing runs for %@")
                || $0.key.hasPrefix("Backups of %@ cannot")
        }
        XCTAssertEqual(sentences.count, 10, "\(sentences.map(\.key))")
        for entry in sentences {
            for (language, units) in entry.units {
                for unit in units {
                    let room = AttentionItem.maxMessageLength - (unit.value.count - "%@".count)
                    XCTAssertGreaterThanOrEqual(room, 30, "\(language): \(unit.value)")
                }
            }
        }
    }

    /// The scheduler skips a time it cannot read, so no backup comes from it, however new the
    /// ones kept are. That is said, and never judged by a gap nobody wrote.
    func testAScheduleWhoseTimeCannotBeReadIsSaid() throws {
        let unread = schedule("3× weekly · Mon 08:00")
        var keys: Set<String?> = []
        for kept in [nil, 30.0, 0.5] {
            if let kept { try backup("kept", daysAgo: kept) }
            let what = "newest kept: \(String(describing: kept))"
            let raised = try XCTUnwrap(item([unread]), what)
            XCTAssertEqual(raised.code, .backupTimeUnread, what)
            XCTAssertEqual(raised.code.destination, .automation, "where it is added again")
            XCTAssertEqual(
                raised.message, "No Jamf Pro backup of \(workspaceName) runs: its schedule's time "
                    + "cannot be read. Delete the schedule and add it again.")
            keys.insert(raised.dismissKey)
        }
        XCTAssertEqual(keys.count, 1, "a dismissal holds while other backups arrive")
        XCTAssertFalse(keys.contains(nil))
        XCTAssertFalse(
            keys.contains(try XCTUnwrap(item([schedule("2× weekly · Mon 08:00")])).dismissKey),
            "and ends with that schedule")
        XCTAssertFalse(
            keys.contains(try XCTUnwrap(
                item([schedule("3× weekly · Mon 08:00", label: "com.example.new")])).dismissKey),
            "or with one that took its place")
        XCTAssertNil(item([schedule("3× weekly · Mon 08:00", enabled: false)]), "switched off")
        try backup("kept", daysAgo: 30)
        XCTAssertEqual(
            item([unread, schedule("Mon 07:00", label: "com.example.second")])?.code, .backupStale,
            "judged by the one that can be read")
        XCTAssertNil(
            item([unread, schedule("1st 07:00", label: "com.example.second")]),
            "a monthly time is read, and not judged")
    }

    /// Dismissed, put right and back again, it is a new one.
    func testADismissedUnreadTimeIsSaidAgainOnceItHadBeenPutRight() throws {
        let defaults = try XCTUnwrap(InMemoryDefaults(suiteName: "unread-time-\(UUID())"))
        let raised = try XCTUnwrap(item([schedule("3× weekly · Mon 08:00")]))
        XCTAssertEqual(raised.code, .backupTimeUnread)
        AttentionDismissals.dismiss([raised], in: defaults)
        XCTAssertTrue(AttentionDismissals.isDismissed(raised, in: defaults))
        AttentionDismissals.forgetCleared([], profiles: [workspaceName], in: defaults)
        XCTAssertFalse(AttentionDismissals.isDismissed(raised, in: defaults))
    }

    /// A backups folder that is there and cannot be used keeps no backup and shows none. That is
    /// said; it is neither "none kept" nor nothing to say.
    func testABackupsFolderThatCannotBeUsedIsSaid() throws {
        let folder = workspace.appendingPathComponent("backups", isDirectory: true)
        let away = root.appendingPathComponent("elsewhere", isDirectory: true)
        let inside = workspace.appendingPathComponent("kept-here", isDirectory: true)
        try backup("kept", daysAgo: 1)
        XCTAssertNil(item([schedule()]), "a new one is kept")
        XCTAssertEqual(doctorRows([schedule()]), [])
        func assertSaid(_ what: String) throws {
            XCTAssertEqual(BackupMaintenance.backupsFolder(for: workspaceName), .unusable, what)
            let raised = try XCTUnwrap(item([schedule()]), what)
            XCTAssertEqual(raised.code, .backupsFolderUnread, what)
            XCTAssertEqual(raised.code.destination, .backups, what)
            XCTAssertTrue(AttentionDismissals.workedOut.contains(raised.code), what)
            XCTAssertEqual(
                raised.message, "Backups of \(workspaceName) cannot be kept or checked: the "
                    + "backups folder is a link or cannot be read. See Config Doctor.")
            XCTAssertNotNil(item([schedule("1st 07:00")]), "whatever the schedule's time: \(what)")
            XCTAssertNil(item([]), "no backup is scheduled here: \(what)")
            let listing = BackupLibrary().listing(profile: workspaceName)
            XCTAssertEqual(listing.problem, .unusable, what)
            XCTAssertTrue(listing.backups.isEmpty, "none to delete through it: \(what)")
            XCTAssertEqual(doctorRows([schedule()]), [.fail], what)
            XCTAssertEqual(doctorRows([schedule(all: true)]), [.fail], "all workspaces: \(what)")
            XCTAssertEqual(doctorRows([]), [], "none is expected: \(what)")
            XCTAssertNil(
                BackupFreshness.item(
                    profile: workspaceName, logins: .init([]), now: now,
                    schedules: [schedule(all: true)], tickState: TickState()),
                "a run for all leaves out a workspace no login names: \(what)")
        }
        for (target, what) in [(away, "a link"), (inside, "a link inside the workspace")] {
            try FileManager.default.moveItem(at: folder, to: target)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
            try assertSaid(what)
            try FileManager.default.removeItem(at: folder)
            try FileManager.default.moveItem(at: target, to: folder)
        }
        try FileManager.default.moveItem(at: folder, to: away)
        try Data("x".utf8).write(to: folder)
        try assertSaid("a file")
        try FileManager.default.removeItem(at: folder)

        XCTAssertEqual(BackupMaintenance.backupsFolder(for: workspaceName), .notMade)
        XCTAssertNil(item([schedule()]), "none yet, and no run has started")
        XCTAssertNil(BackupLibrary().listing(profile: workspaceName).problem)
        try FileManager.default.moveItem(at: away, to: folder)
        XCTAssertEqual(BackupLibrary().listing(profile: workspaceName).backups.count, 1)
        XCTAssertEqual(doctorRows([schedule()]), [])

        chmod(folder.path, 0o000)
        defer { chmod(folder.path, 0o700) }
        try XCTSkipIf(
            FileManager.default.isReadableFile(atPath: folder.path), "the folder stayed readable")
        try assertSaid("one this Mac may not open")
        chmod(workspace.path, 0o000)
        defer { chmod(workspace.path, 0o700) }
        XCTAssertEqual(
            BackupMaintenance.backupsFolder(for: workspaceName), .unusable, "nor its workspace")
    }

    /// A workspace each: the app holds one to the product it first had.
    func testAFolderThatCannotBeUsedIsSaidOnlyWhereABackupIsExpected() throws {
        let shared = "shared_workspace:\n  enabled: true\nbackup:\n  pro_on_synced_storage: "
        for (name, config, isSaid) in [
            ("fresh-pro", "profiles:\n  jamf_pro: fresh-pro\n", true),
            ("fresh-school", "profiles:\n  jamf_school: fresh-school\n", false),
            ("fresh-protect", "profiles:\n  protect: fresh-protect-login\n", false),
            ("fresh-chosen", shared + "true\n", true),
            ("fresh-declined", shared + "false\n", false),
        ] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try config.write(
                to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(
                at: folder.appendingPathComponent("backups"), withDestinationURL: workspace)
            let made = [schedule(profile: name)]
            XCTAssertEqual(BackupMaintenance.backupsFolder(for: name), .unusable, name)
            let raised = BackupFreshness.item(
                profile: name, logins: .init([listed(name)]), now: now, schedules: made,
                tickState: TickState())
            XCTAssertEqual(raised?.code, isSaid ? .backupsFolderUnread : nil, name)
            XCTAssertEqual(doctorRows(made, of: name), isSaid ? [.fail] : [], name)
        }
    }

    /// Config Doctor's rows about the folder, from a whole run.
    private func doctorRows(
        _ schedules: [Schedule], of profile: String? = nil
    ) -> [DoctorSeverity] {
        ConfigDoctorService.run(
            profile: profile ?? workspaceName, includeProbes: false, schedules: schedules
        ).rows.filter { $0.id == "backups.folder_unusable" }.map(\.severity)
    }

    /// With the share that holds the workspace away, nothing is known of its backups.
    func testAWorkspaceThatIsAwayIsNotAnUnusableFolder() throws {
        try FileManager.default.moveItem(
            at: workspace, to: root.appendingPathComponent("unmounted", isDirectory: true))
        XCTAssertEqual(BackupMaintenance.backupsFolder(for: workspaceName), .away)
        XCTAssertNil(item([schedule()]))
        XCTAssertNil(
            BackupLibrary().listing(profile: workspaceName).problem, "it may have none yet")
        XCTAssertEqual(doctorRows([schedule()]), [])
        let parked = root.appendingPathExtension("parked")
        try FileManager.default.moveItem(at: root, to: parked)
        addTeardownBlock { try? FileManager.default.removeItem(at: parked) }
        XCTAssertEqual(BackupLibrary().listing(profile: workspaceName).problem, .away)
        try FileManager.default.moveItem(at: parked, to: root)
        try FileManager.default.moveItem(
            at: root.appendingPathComponent("unmounted"), to: workspace)
        try backup("kept", daysAgo: 1)
        let back = BackupLibrary().listing(profile: workspaceName)
        XCTAssertNil(back.problem, "looked at again, it is there")
        XCTAssertEqual(back.backups.count, 1)
    }

    // MARK: What is kept

    func testABackupOlderThanTwoCadencesRaisesOneSentenceNamingAgeAndCadence() throws {
        try backup("20261001", daysAgo: 20)
        let raised = try XCTUnwrap(item([schedule()]))
        XCTAssertEqual(raised.code, .backupStale)
        XCTAssertEqual(raised.code.destination, .backups)
        XCTAssertEqual(raised.profile, workspaceName)
        XCTAssertEqual(
            raised.message,
            "The newest Jamf Pro backup of \(workspaceName) is 20 days old; "
                + "this Mac is scheduled to make one every 7 days.")
        XCTAssertLessThanOrEqual(raised.message.count, AttentionItem.maxMessageLength)
        XCTAssertEqual(raised.firstSeen, now.addingTimeInterval(-6 * day), "14 days after it")
    }

    func testAFreshBackupRaisesNothing() throws {
        try backup("recent", daysAgo: 3)
        XCTAssertNil(item([schedule()]))
    }

    func testAnotherMacsBackupInTheSharedFolderKeepsThePromise() throws {
        try backup("mine", daysAgo: 30, hostStamp: SharedWorkspace.currentHost.id)
        try backup("theirs", daysAgo: 3, hostStamp: "another-mac")
        XCTAssertNil(item([schedule()]))
    }

    /// Mac A made the backups and has been off since. Mac B, with no backup schedule of its own,
    /// says nothing about A's; with one, its item speaks for itself.
    func testAMacSaysNothingAboutAnotherMacsScheduleAndNamesItsOwn() throws {
        try backup("theirs", daysAgo: 21, hostStamp: "another-mac")
        XCTAssertNil(item([]))
        let own = try XCTUnwrap(item([schedule()]))
        XCTAssertTrue(own.message.contains("this Mac is scheduled"), own.message)
    }

    func testAJamfProPartThatFailedOrWasSkippedIsNotKept() throws {
        try backup("old", daysAgo: 20)
        try backup("failed", daysAgo: 1, pro: "failed")
        try backup("skipped", daysAgo: 1, pro: "skipped")
        try backup("empty", daysAgo: 1, fileCount: 0)
        let raised = try XCTUnwrap(item([schedule()]))
        XCTAssertTrue(raised.message.contains("is 20 days old"), raised.message)
    }

    func testABackupDatedInTheFutureDoesNotHideAStaleWorkspace() throws {
        try backup("old", daysAgo: 20)
        try backup("forged", daysAgo: -400)
        XCTAssertNotNil(item([schedule()]))
    }

    func testNoneKeptSaysSoOnceTheRunHasHadTimeToEnd() throws {
        let label = "com.example.backup"
        XCTAssertNil(item([schedule()]), "never started: an overdue row covers a missed fire")
        XCTAssertNil(item([schedule()], started: [label: now.addingTimeInterval(-2 * 3600)]))
        let raised = try XCTUnwrap(item(
            [schedule()], started: [label: now.addingTimeInterval(-2 * day)]))
        XCTAssertEqual(
            raised.message,
            "No Jamf Pro backup of \(workspaceName) is kept; this Mac is scheduled to make one every 7 days.")
    }

    /// A daily schedule starts again within a day, so a wait of a day would never end.
    func testADailyScheduleThatKeepsNothingIsSaidBetweenTwoRuns() throws {
        let raised = try XCTUnwrap(item(
            [schedule("Daily 02:00")],
            started: ["com.example.backup": now.addingTimeInterval(-10 * 3600)]))
        XCTAssertEqual(
            raised.message,
            "No Jamf Pro backup of \(workspaceName) is kept; this Mac is scheduled to make one every day.")
    }

    func testABackupsFolderThatCannotBeListedIsNotReadAsNoneKept() throws {
        try backup("old", daysAgo: 30)
        let folder = workspace.appendingPathComponent("backups")
        addTeardownBlock { chmod(folder.path, 0o700) }
        chmod(folder.path, 0)
        try XCTSkipIf(
            FileManager.default.isReadableFile(atPath: folder.path), "root lists it anyway")
        let raised = item(
            [schedule()], started: ["com.example.backup": now.addingTimeInterval(-2 * day)])
        XCTAssertEqual(raised?.code, .backupsFolderUnread, "not one that keeps none")
    }

    /// A folder that is refused has an item of its own; a workspace that is not there has none.
    func testNoneKeptIsSaidOnlyWhereTheFolderIsKnownToBeAbsent() throws {
        let started = ["com.example.backup": now.addingTimeInterval(-2 * day)]
        let folder = workspace.appendingPathComponent("backups")
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(
            item([schedule()], started: started)?.code, .backupStale, "no folder: none is kept")

        let elsewhere = root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        XCTAssertEqual(
            item([schedule()], started: started)?.code, .backupsFolderUnread,
            "a link is refused, not read")

        try FileManager.default.removeItem(at: workspace)
        XCTAssertNil(item([schedule()], started: started), "the workspace is not there")
    }

    func testADailyScheduleReadsEveryDay() throws {
        try backup("old", daysAgo: 3)
        let raised = try XCTUnwrap(item([schedule("Daily 02:00")]))
        XCTAssertEqual(
            raised.message,
            "The newest Jamf Pro backup of \(workspaceName) is 3 days old; "
                + "this Mac is scheduled to make one every day.")
    }

    // MARK: Who is scheduled to back up

    func testNoScheduleOnThisMacCoveringTheWorkspaceMeansNoAlert() throws {
        try backup("old", daysAgo: 30)
        XCTAssertNil(item([]), "no schedule, no alert")
        XCTAssertNil(item([schedule(enabled: false)]))
        XCTAssertNil(item([schedule(mode: .jamfCLIFull)]))
        XCTAssertNil(item([schedule(profile: "another")]))
        XCTAssertNil(item([schedule(all: true, excluding: [workspaceName])]))
        XCTAssertNil(item([schedule(list: ["another"])]))
        XCTAssertNotNil(item([schedule(all: true)]))
        XCTAssertNotNil(item([schedule(list: [workspaceName])]))
        XCTAssertNotNil(item([schedule(all: true, excluding: ["another"])]))
    }

    func testTheMostFrequentCoveringScheduleSetsTheCadence() throws {
        try backup("old", daysAgo: 3)
        let weekly = schedule(all: true, label: "weekly")
        XCTAssertNil(item([weekly]))
        XCTAssertNotNil(item([weekly, schedule("Daily 02:00", label: "daily")]))
    }

    func testAWorkspaceWithNoJamfProHasNoBackupToExpect() throws {
        try backup("old", daysAgo: 30)
        XCTAssertNotNil(item([schedule()]))
        // Jamf Protect only: the scheduled backup quietly skips it ("Nothing to back up"), and
        // that skip is neither a kept backup nor a missing one.
        try writeConfig("profiles:\n  protect: \(workspaceName)\n")
        let ranNineDaysAgo = ["com.example.backup": now.addingTimeInterval(-9 * day)]
        XCTAssertNil(item([schedule()], started: ranNineDaysAgo))
        XCTAssertNil(item([schedule("3× weekly · Mon 08:00")]), "nor is its unread time said")
        try writeConfig("profiles:\n  jamf_school: \(workspaceName)\n")
        XCTAssertNil(item([schedule()]))
    }

    /// Turning Jamf Pro backups off on shared storage is an answer, not a backup that is missing;
    /// not having answered yet still leaves the workspace without one.
    func testBackupsTurnedOffOnSharedStorageAreNotMissing() throws {
        try backup("old", daysAgo: 30)
        let shared = "shared_workspace:\n  enabled: true\nprofiles:\n  jamf_pro: \(workspaceName)\n"
        try writeConfig(shared + "backup:\n  pro_on_synced_storage: false\n")
        XCTAssertNil(item([schedule()]))
        XCTAssertNil(item([schedule("3× weekly · Mon 08:00")]), "nor is a schedule of theirs")
        try writeConfig(shared)
        XCTAssertNotNil(item([schedule()]))
        try writeConfig(shared + "backup:\n  pro_on_synced_storage: true\n")
        XCTAssertNotNil(item([schedule()]), "a choice this Mac has not confirmed makes no backup")
    }

    /// One schedule for every workspace: each that has gone stale is listed by name, whichever
    /// is open.
    func testEveryWorkspaceTheScheduleCoversIsChecked() throws {
        let other = root.appendingPathComponent("elsewhere", isDirectory: true)
        let kept = other.appendingPathComponent("backups/old", isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: elsewhere\n".write(
            to: other.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-20 * day))
        try #"{"label":"scheduled-x","created_at":"\#(stamp)","file_count":3}"#.write(
            to: kept.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try backup("fresh", daysAgo: 1)

        let items = BackupFreshness.items(
            open: workspaceName, profiles: [listed(workspaceName), listed("elsewhere")], now: now,
            schedules: [schedule(all: true)], tickState: TickState())
        XCTAssertEqual(items.map(\.profile), ["elsewhere"])
        XCTAssertTrue(items.first?.message.contains("elsewhere") == true)
    }

    private func listed(_ name: String, _ product: JamfCLIProduct = .unknown) -> JamfCLIProfile {
        var profile = JamfCLIProfile(name: name, url: "", schedules: 0, status: .ok)
        profile.product = product
        return profile
    }

    /// An all-profiles run leaves these out, so no backup of them is due: a jamf-cli login with no
    /// workspace, and a Security Cloud login, also one whose name has a folder. With no
    /// config.yaml of their own they read as Jamf Pro with no backup kept.
    func testALoginTheRunLeavesOutIsNotSaidToMissABackup() throws {
        try backup("fresh", daysAgo: 1)
        let folder = root.appendingPathComponent("risk", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "jamf_cli:\n  data_dir: jamf-cli-data\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        try age(folder)
        var state = TickState()
        state.lastStarted = ["com.example.backup": now.addingTimeInterval(-2 * day)]
        let logins = [
            listed(workspaceName), listed("unassigned"), listed("risk", .securityCloud),
        ]
        let covering = [
            schedule(all: true), schedule(list: [workspaceName, "unassigned", "risk"]),
        ]
        for schedule in covering {
            XCTAssertEqual(
                BackupFreshness.items(
                    open: workspaceName, profiles: logins, now: now, schedules: [schedule],
                    tickState: state).map(\.message), [])
            // The webhook card's own check of the same names.
            let started = state
            let check = BackupFreshness.checker(
                for: logins, schedules: [schedule], tickState: { started })
            XCTAssertEqual(logins.compactMap { check($0.name, now).item?.message }, [])
        }
    }

    /// A schedule for one workspace is judged whether or not the profile list names it: jamf-cli
    /// may not have answered.
    func testAWorkspacesOwnScheduleIsJudgedWithoutTheProfileList() throws {
        try backup("old", daysAgo: 20)
        func raised(_ schedule: Schedule) -> [String?] {
            BackupFreshness.items(
                open: workspaceName, profiles: [], now: now, schedules: [schedule],
                tickState: TickState()).map(\.profile)
        }
        XCTAssertEqual(raised(schedule()), [workspaceName])
        XCTAssertEqual(raised(schedule(all: true)), [], "no run of it is known to cover this one")
    }

    /// The run of a schedule for all workspaces leaves out one that lost its config.yaml, so its
    /// backups stop. Those it has show it was in that run.
    func testAWorkspaceThatLostItsConfigIsStillRaisedForItsOldBackups() throws {
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("config.yaml"))
        func raised() -> [String?] {
            BackupFreshness.items(
                open: workspaceName, profiles: [listed(workspaceName)], now: now,
                schedules: [schedule(all: true)], tickState: TickState()).map(\.profile)
        }
        XCTAssertEqual(raised(), [])
        try backup("old", daysAgo: 20)
        XCTAssertEqual(raised(), [workspaceName])
    }

    /// With no config.yaml a Jamf School login reads as Jamf Pro, so jamf-cli's own word for the
    /// product decides; a Jamf Pro workspace that lost its config.yaml is still judged.
    func testALoginOfAnotherProductIsNotJudgedAndALostConfigDoesNotHideOneThatIs() throws {
        var state = TickState()
        state.lastStarted = ["com.example.backup": now.addingTimeInterval(-2 * day)]
        let started = state
        func raised(_ product: JamfCLIProduct) -> Bool {
            let check = BackupFreshness.checker(
                for: [listed(workspaceName, product)], schedules: [schedule()],
                tickState: { started })
            return check(workspaceName, now).item != nil
        }
        for config in [true, false] {
            if !config {
                try FileManager.default.removeItem(
                    at: workspace.appendingPathComponent("config.yaml"))
            }
            for product in [JamfCLIProduct.school, .protect, .securityCloud] {
                XCTAssertFalse(raised(product), "\(product), config.yaml there: \(config)")
            }
            XCTAssertTrue(raised(.pro), "config.yaml there: \(config)")
            XCTAssertTrue(raised(.unknown), "config.yaml there: \(config)")
        }
    }

    /// The schedule's last run could not back up a workspace added after it.
    func testAWorkspaceAddedSinceTheLastRunIsNotSaidToMissABackup() throws {
        let started = now.addingTimeInterval(-2 * day)
        func added(_ date: Date) throws {
            try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: workspace.path)
        }
        try added(started.addingTimeInterval(3600))
        XCTAssertNil(item([schedule(all: true)], started: ["com.example.backup": started]))
        try added(started.addingTimeInterval(-3600))
        XCTAssertNotNil(item([schedule(all: true)], started: ["com.example.backup": started]))
        try added(now.addingTimeInterval(30 * day))
        XCTAssertNotNil(
            item([schedule(all: true)], started: ["com.example.backup": started]),
            "a date still to come says nothing")
    }

    /// A workspace the same run does back up is still raised, at the same four hours.
    func testAWorkspaceInTheRunThatKeepsNoneIsStillRaised() throws {
        func raised(hours: Double, excluding: [String]? = nil) -> [String?] {
            var state = TickState()
            state.lastStarted = ["com.example.backup": now.addingTimeInterval(-hours * 3600)]
            return BackupFreshness.items(
                open: "unassigned", profiles: [listed("unassigned"), listed(workspaceName)],
                now: now, schedules: [schedule(all: true, excluding: excluding)],
                tickState: state).map(\.profile)
        }
        XCTAssertEqual(raised(hours: 3.9), [])
        XCTAssertEqual(raised(hours: 4), [workspaceName])
        XCTAssertEqual(raised(hours: 4, excluding: [workspaceName]), [])
        var state = TickState()
        state.lastStarted = ["com.example.backup": now.addingTimeInterval(-4 * 3600)]
        let started = state
        let check = BackupFreshness.checker(
            for: [listed(workspaceName)], schedules: [schedule(all: true)],
            tickState: { started })
        XCTAssertNotNil(check(workspaceName, now).item, "the card is sent for it too")
    }

    /// With none kept, a look inside the wait after a run's start says so, and nothing else does.
    func testALookInsideTheWaitIsTooEarly() throws {
        func look(hours: Double) -> String {
            var state = TickState()
            state.lastStarted = ["com.example.backup": now.addingTimeInterval(-hours * 3600)]
            let started = state
            let check = BackupFreshness.checker(
                for: [listed(workspaceName)], schedules: [schedule("Daily 02:00")],
                tickState: { started })
            switch check(workspaceName, now) {
            case .nothing: return "nothing"
            case .readable: return "readable"
            case .healthy: return "healthy"
            case .tooEarly: return "too early"
            case .stale: return "stale"
            }
        }
        XCTAssertEqual(look(hours: 3.9), "too early")
        XCTAssertEqual(look(hours: 4), "stale")
        try backup("fresh", daysAgo: 1)
        XCTAssertEqual(look(hours: 1), "healthy")
    }

    /// A group filter's members are not known here, and a schedule with no label never runs.
    func testAScheduleThatCannotBeTiedToTheWorkspaceIsNotJudged() throws {
        try backup("old", daysAgo: 30)
        var filtered = schedule()
        filtered.multiTarget = MultiTarget(scope: .filter("group-*"))
        XCTAssertNil(item([filtered]))
        var unlabelled = schedule()
        unlabelled.launchAgentLabel = nil
        XCTAssertNil(item([unlabelled]))
    }

    func testWithNoneKeptTheLatestStartOfTheCoveringSchedulesCounts() throws {
        let latest = now.addingTimeInterval(-6 * 3600)
        let raised = try XCTUnwrap(item(
            [schedule(label: "a"), schedule(label: "b")],
            started: ["a": now.addingTimeInterval(-3 * day), "b": latest]))
        XCTAssertEqual(
            raised.firstSeen, latest.addingTimeInterval(BackupFreshness.noneKeptGrace))
    }

    func testAConfigThatDoesNotReadRaisesNothing() throws {
        try backup("old", daysAgo: 30)
        try writeConfig("profiles: [this, is, not, a, mapping\n")
        XCTAssertNil(item([schedule()]))
    }
}

extension XCTestCase {
    /// `profile`, a workspace added long ago, has a daily backup scheduled on this Mac that
    /// started five hours ago and kept nothing, in the files the app reads by default. With `all`
    /// the schedule is for every workspace and names none.
    func scheduleABackupThatKeepsNothing(for profile: String, all: Bool = false) throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("backups"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSinceNow: -400 * 86_400)], ofItemAtPath: workspace.path)
        let label = "\(LaunchAgentWriter.labelPrefix).\(profile).backup"
        var schedule = Schedule(
            name: "backup", profile: all ? "" : profile, schedule: "Daily 02:00", cadence: "custom",
            mode: .backup, next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: label)
        if all { schedule.multiTarget = MultiTarget(scope: .all) }
        _ = AppSupport.directory()
        try ScheduleStore().save([try XCTUnwrap(ScheduleRecord(schedule: schedule))])
        var state = TickState()
        state.lastStarted[label] = Date(timeIntervalSinceNow: -5 * 3600)
        try state.save()
    }
}
