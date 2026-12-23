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

    /// The item of each of `profiles` that has one: the open workspace's and every other's, since
    /// one schedule can cover them all.
    static func items(
        profiles: [String], now: Date = Date(),
        schedules: [Schedule]? = nil, tickState: TickState = TickState.load()
    ) -> [AttentionItem] {
        profiles.compactMap {
            item(profile: $0, now: now, schedules: schedules, tickState: tickState)
        }
    }

    /// The Needs attention item for `profile`, or nil. Nothing is said for a workspace no backup
    /// schedule on this Mac covers, one that holds no Jamf Pro (a Jamf Protect-only or Jamf School
    /// workspace has no Jamf Pro backup to expect), or a config.yaml or backups folder that does
    /// not read.
    static func item(
        profile: String, now: Date = Date(),
        schedules: [Schedule]? = nil, tickState: TickState = TickState.load()
    ) -> AttentionItem? {
        check(profile: profile, now: now, schedules: schedules, tickState: tickState)?.item
    }

    /// `item` with the date of the newest backup kept, nil when none is. Reads this Mac's own
    /// files and the workspace's, and starts no process.
    static func check(
        profile: String, now: Date = Date(),
        schedules: [Schedule]? = nil, tickState: TickState = TickState.load()
    ) -> (item: AttentionItem, newestKept: Date?)? {
        // Hand-built schedules that cannot be read are said on the Schedules screen; the managed
        // ones are still judged here.
        let covering = BackupMaintenance.backupSchedules(
            covering: profile,
            in: schedules ?? WorkspaceStore.loadScheduleList(baseProfile: profile).schedules)
        let gaps = covering.compactMap { schedule in
            (try? LaunchAgentWriter.calendarIntervals(for: schedule.schedule))
                .flatMap(longestGapDays)
        }
        guard let everyDays = gaps.min(), expectsJamfProBackup(profile: profile) else {
            return nil
        }
        // A backup dated after tomorrow comes from a clock that is wrong; it must not hide a
        // stale workspace for ever.
        guard let kept = BackupMaintenance.keptJamfProBackupDates(profile: profile)
        else { return nil }
        let newest = kept.filter { $0 <= now.addingTimeInterval(day) }.max()
        let lastStarted = covering.compactMap { $0.launchAgentLabel }
            .compactMap { tickState.lastStarted[$0] }.max()
        guard let stale = evaluate(
            newestKept: newest, lastStarted: lastStarted, everyDays: everyDays, now: now)
        else { return nil }
        // The operator's no on shared storage is an answer: the old backups are meant to age.
        guard ProBackup.currentSkipKind(profile: profile) != .declined else { return nil }
        let item = AttentionItem(
            code: .backupStale, message: message(profile: profile, stale: stale),
            firstSeen: stale.since, lastSeen: now, count: 1, profile: profile, runLog: nil)
        return (item, newest)
    }

    private static func expectsJamfProBackup(profile: String) -> Bool {
        let config: ReportConfig?
        do { config = try routingConfig(profile: profile) } catch { return false }
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        return environment.jamfPro != nil && environment.refusal(workspace: profile) == nil
    }

    /// One sentence naming the age, whose schedule it is and its gap, never a grade. The item is
    /// this Mac's own: another Mac on a shared workspace judges its own schedules.
    static func message(profile: String, stale: Stale) -> String {
        let name = ConfigSchema.displayText(profile)
        let text: String
        switch (stale.ageDays, stale.everyDays) {
        case (let age?, 1):
            text = L("""
                The newest Jamf Pro backup of \(name) is \(age) days old; \
                this Mac is scheduled to make one every day.
                """)
        case (let age?, let every):
            text = L("""
                The newest Jamf Pro backup of \(name) is \(age) days old; \
                this Mac is scheduled to make one every \(every) days.
                """)
        case (nil, 1):
            text = L("No Jamf Pro backup of \(name) is kept; this Mac is scheduled to make one every day.")
        case (nil, let every):
            text = L("""
                No Jamf Pro backup of \(name) is kept; \
                this Mac is scheduled to make one every \(every) days.
                """)
        }
        return String(text.prefix(AttentionItem.maxMessageLength))
    }
}
