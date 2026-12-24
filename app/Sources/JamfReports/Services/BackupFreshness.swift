import Foundation

/// Whether the Jamf Pro backups a backup schedule on this Mac promises have stopped landing.
/// Judged from the backups kept in the workspace folder, not from run records, so a run that read
/// ok and kept nothing, a quiet skip and a backup deleted since all show. A shared workspace's
/// folder holds every Mac's backups, so another Mac's backup keeps this Mac's promise; a Mac with
/// no backup schedule covering the workspace says nothing about it.
enum BackupFreshness {
    struct Stale: Equatable, Sendable {
        /// Whole days since the newest kept backup; nil when none is kept.
        let ageDays: Int?
        /// The schedule's own longest gap between two backups, in days.
        let everyDays: Int
        /// When it became stale, which a dismissal is tied to: fixed for a backup that ages;
        /// with none kept, each run that keeps nothing again is a new one.
        let since: Date
    }

    /// With no backup kept, the alert waits this long after the schedule last started, so a
    /// backup still being written is not read as none: jamf-cli gets two hours, and Jamf Protect
    /// follows it. Under a day, or a daily schedule would start the wait again at every run.
    static let noneKeptGrace: TimeInterval = 4 * 3600
    private static let day: TimeInterval = 86_400

    /// The longest gap in days between two fires of a cadence's launchd calendar entries. Nil for
    /// no entries and for a monthly cadence, which is not judged: its gap is 28 to 31 days.
    static func longestGapDays(_ entries: [[String: Int]]) -> Int? {
        guard !entries.isEmpty, !entries.contains(where: { $0["Day"] != nil }) else { return nil }
        let weekdays = Set(entries.compactMap { $0["Weekday"].map { $0 % 7 } }).sorted()
        guard let first = weekdays.first, let last = weekdays.last else { return 1 }
        let wrap = first + 7 - last
        return zip(weekdays, weekdays.dropFirst()).map { $1 - $0 }.reduce(wrap, max)
    }

    /// Stale once two gaps have passed since the newest kept backup (weekly: 14 days, daily: 2).
    /// With none kept: `noneKeptGrace` after the schedule last started.
    static func evaluate(
        newestKept: Date?, lastStarted: Date?, everyDays: Int, now: Date
    ) -> Stale? {
        if let newest = newestKept {
            let since = newest.addingTimeInterval(TimeInterval(2 * everyDays) * day)
            guard now >= since else { return nil }
            return Stale(
                ageDays: Int(now.timeIntervalSince(newest) / day), everyDays: everyDays,
                since: since)
        }
        guard let started = lastStarted else { return nil }
        let since = started.addingTimeInterval(noneKeptGrace)
        guard now >= since else { return nil }
        return Stale(ageDays: nil, everyDays: everyDays, since: since)
    }

    /// What jamf-cli's list says about the names judged here: with no config.yaml, any login reads
    /// as a Jamf Pro workspace that keeps no backup.
    struct Logins: Sendable {
        /// What the run of a schedule for more than one workspace backs up, picked as that run
        /// picks it: a login with no workspace of its own is left out.
        let inMultiRuns: Set<String>
        /// Jamf School, Jamf Protect and Jamf Security Cloud logins.
        let notJamfPro: Set<String>

        init(_ profiles: [JamfCLIProfile]) {
            inMultiRuns = Set(
                ProfileService.runnableWorkspaces(profiles, excluding: []).map(\.name))
            notJamfPro = Set(
                profiles.filter { $0.product != .pro && $0.product != .unknown }.map(\.name))
        }
    }

    /// What a look at one workspace found.
    enum Look: Sendable {
        /// Nothing to say: none is promised or expected, or it cannot be told.
        case nothing
        /// The schedule's time reads, and no backup is judged by it: a monthly one, or one that
        /// has kept none and not run.
        case readable
        /// The backups arrive.
        case healthy(newestKept: Date)
        /// None is kept and a run started less than `noneKeptGrace` ago: too early to say.
        case tooEarly
        /// `newestKept` is nil when none is kept, or when the schedule's time or the backups
        /// folder cannot be read.
        case stale(item: AttentionItem, newestKept: Date?)

        var item: AttentionItem? {
            guard case .stale(let item, _) = self else { return nil }
            return item
        }
    }

    /// `check` for each of `profiles`, as the background item asks it.
    static func checker(
        for profiles: [JamfCLIProfile], schedules: [Schedule]? = nil,
        tickState: @escaping () -> TickState = { TickState.load() }
    ) -> (String, Date) -> Look {
        let logins = Logins(profiles)
        return { profile, now in
            check(
                profile: profile, logins: logins, now: now,
                schedules: schedules, tickState: tickState())
        }
    }

    /// The items there are for `open`, the open workspace, and every other of `profiles`, since
    /// one schedule can cover them all.
    static func items(
        open: String, profiles: [JamfCLIProfile], now: Date = Date(),
        schedules: [Schedule]? = nil, tickState: TickState = TickState.load()
    ) -> [AttentionItem] {
        let logins = Logins(profiles)
        let others: [String] = profiles.map(\.name).filter { $0 != open }
        return ([open] + others).compactMap {
            item(
                profile: $0, logins: logins, now: now, schedules: schedules, tickState: tickState)
        }
    }

    /// The Needs attention item for `profile`, or nil. Nothing is said for a workspace no backup
    /// schedule on this Mac covers, one that holds no Jamf Pro (a Jamf Protect-only or Jamf School
    /// workspace has no Jamf Pro backup to expect), or a config.yaml or backups folder that does
    /// not read.
    static func item(
        profile: String, logins: Logins, now: Date = Date(),
        schedules: [Schedule]? = nil, tickState: TickState = TickState.load(),
        agentsDir: URL = LaunchAgentService.agentsDir
    ) -> AttentionItem? {
        check(
            profile: profile, logins: logins, now: now, schedules: schedules,
            tickState: tickState, agentsDir: agentsDir).item
    }

    /// Reads this Mac's own files and the workspace's, and starts no process. A schedule for this
    /// one workspace is judged whether or not `logins` names it.
    static func check(
        profile: String, logins: Logins, now: Date = Date(),
        schedules: [Schedule]? = nil, tickState: TickState = TickState.load(),
        agentsDir: URL = LaunchAgentService.agentsDir
    ) -> Look {
        // Hand-built schedules that cannot be read are said on the Schedules screen; the managed
        // ones are still judged here.
        let named = BackupMaintenance.backupSchedules(
            covering: profile,
            in: schedules ?? WorkspaceStore.loadScheduleList(baseProfile: profile).schedules)
        guard !named.isEmpty, !logins.notJamfPro.contains(profile) else { return .nothing }
        let folder = BackupMaintenance.backupsFolder(for: profile)
        var kept: [Date] = []
        switch folder {
        case .away: return .nothing
        case .notMade, .unusable: break
        case .usable(let root):
            // Gone since that look: not "none kept". The next look says what it is.
            guard let listed = BackupMaintenance.keptJamfProBackups(in: root, now: now)
            else { return .nothing }
            kept = listed.map(\.made)
        }
        // A workspace whose config.yaml is gone is left out of that run too, but the backups kept
        // show that it was in it.
        let inMultiRuns = logins.inMultiRuns.contains(profile)
            || (!kept.isEmpty && !ProfileService.hasWorkspace(profile))
        let covering = named.filter { !$0.isMulti || inMultiRuns }
        if folder == .unusable {
            guard !covering.isEmpty, expectsJamfProBackup(profile: profile),
                  ProBackup.currentSkipKind(profile: profile) != .declined else { return .nothing }
            let item = AttentionItem(
                code: .backupsFolderUnread, message: folderUnreadMessage(profile: profile),
                firstSeen: now, lastSeen: now, count: 1, profile: profile, runLog: nil,
                dismissKey: AttentionDismissals.key(of: ["backups"]))
            return .stale(item: item, newestKept: nil)
        }
        let times = covering.map { try? LaunchAgentWriter.calendarIntervals(for: $0.schedule) }
        let everyDays = times.compactMap { $0.flatMap(longestGapDays) }.min()
        guard !covering.isEmpty else { return .nothing }
        // The scheduler skips a time it cannot read. A monthly one is read, and not judged.
        let noneReadable = times.allSatisfy { $0 == nil }
        guard everyDays != nil || noneReadable else { return .readable }
        guard expectsJamfProBackup(profile: profile) else { return .nothing }
        let newest = kept.max()
        let lastStarted = covering.compactMap { $0.launchAgentLabel }
            .compactMap { tickState.lastStarted[$0] }.max()
            .flatMap { wasThere(profile, at: $0, now: now) ? $0 : nil }
        guard let everyDays else {
            guard ProBackup.currentSkipKind(profile: profile) != .declined else { return .nothing }
            // A file from before 2.8 under the schedule's label still fires.
            let oldFile = covering.compactMap(\.launchAgentLabel).contains {
                LaunchAgentWriter.isValidLabel($0) && FileManager.default.fileExists(
                    atPath: agentsDir.appendingPathComponent("\($0).plist").path)
            }
            let item = AttentionItem(
                code: .backupTimeUnread,
                message: timeUnreadMessage(profile: profile, oldFile: oldFile),
                firstSeen: now, lastSeen: now, count: 1, profile: profile, runLog: nil,
                dismissKey: AttentionDismissals.key(
                    of: covering.map { "\($0.launchAgentLabel ?? "") \($0.schedule)" }.sorted()
                        + (oldFile ? ["old file"] : [])))
            return .stale(item: item, newestKept: nil)
        }
        guard let stale = evaluate(
            newestKept: newest, lastStarted: lastStarted, everyDays: everyDays, now: now)
        else { return newest.map { .healthy(newestKept: $0) }
            ?? (lastStarted == nil ? .readable : .tooEarly) }
        // The operator's no on shared storage is an answer: the old backups are meant to age.
        guard ProBackup.currentSkipKind(profile: profile) != .declined else { return .nothing }
        let item = AttentionItem(
            code: .backupStale, message: message(profile: profile, stale: stale),
            firstSeen: stale.since, lastSeen: now, count: 1, profile: profile, runLog: nil)
        return .stale(item: item, newestKept: newest)
    }

    /// Whether `profile`'s workspace was there when a schedule started: that run could not back up
    /// one added since. True when the folder's date cannot be read, or is still to come.
    private static func wasThere(_ profile: String, at start: Date, now: Date) -> Bool {
        let made = try? ProfileService.workspaceURL(for: profile)?
            .resourceValues(forKeys: [.creationDateKey]).creationDate
        return made.map { $0 <= start || BackupMaintenance.isDatedAhead($0, now: now) } ?? true
    }

    private static func expectsJamfProBackup(profile: String) -> Bool {
        let config: ReportConfig?
        do { config = try routingConfig(profile: profile) } catch { return false }
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        return environment.jamfPro != nil && environment.refusal(workspace: profile) == nil
    }

    static func folderUnreadMessage(profile: String) -> String {
        AttentionItem.message(naming: ConfigSchema.displayText(profile)) { name in
            L("""
                Backups of \(name) cannot be kept or checked: the backups folder is a link or \
                cannot be read. Make it a folder this Mac can open.
                """)
        }
    }

    static func timeUnreadMessage(profile: String, oldFile: Bool) -> String {
        AttentionItem.message(naming: ConfigSchema.displayText(profile)) { name in
            oldFile
                ? L("""
                    Only an old schedule file may still back up \(name): the app cannot read the \
                    schedule's time. See Config Doctor.
                    """)
                : L("""
                    No Jamf Pro backup of \(name) runs: its schedule's time cannot be read. \
                    Delete the schedule and add it again.
                    """)
        }
    }

    /// One sentence naming the age, whose schedule it is and its gap, never a grade. The item is
    /// this Mac's own: another Mac on a shared workspace judges its own schedules.
    static func message(profile: String, stale: Stale) -> String {
        AttentionItem.message(naming: ConfigSchema.displayText(profile)) { name in
            switch (stale.ageDays, stale.everyDays) {
            case (let age?, 1):
                L("""
                    The newest Jamf Pro backup of \(name) is \(age) days old; \
                    this Mac is scheduled to make one every day.
                    """)
            case (let age?, let every):
                L("""
                    The newest Jamf Pro backup of \(name) is \(age) days old; \
                    this Mac is scheduled to make one every \(every) days.
                    """)
            case (nil, 1):
                L("No Jamf Pro backup of \(name) is kept; this Mac is scheduled to make one every day.")
            case (nil, let every):
                L("""
                    No Jamf Pro backup of \(name) is kept; \
                    this Mac is scheduled to make one every \(every) days.
                    """)
            }
        }
    }
}
