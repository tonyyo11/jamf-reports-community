import CryptoKit
import Foundation
import Darwin
import OSLog

/// Discovers `~/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.*.plist`
/// files and parses them into `Schedule` model objects.
enum LaunchAgentService {

    /// Where macOS UserAgents live. We never touch system-wide LaunchDaemons.
    static let agentsDir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents", isDirectory: true)

    /// Result of a consolidation removal.
    struct ConsolidationRemovalResult: Sendable {
        let removed: [String]
        /// Kept: no plist at `<label>.plist`, a refused label, or nothing confirmed it gone.
        let rejected: [String]
        let archiveDir: URL?
        /// Labels whose plist carried a `--notify` webhook (redacted in the archive copy).
        var notifyLabels: [String] = []
        /// Labels `accept` turned down: left as they were, nothing archived or booted out.
        var declined: [String] = []
        var causes: [String: String] = [:]
    }

    /// A bounded `launchctl` call for a label: its exit code, or nil when the bound fired or it
    /// never ran, which never counts as an answer.
    typealias LaunchctlCall = @Sendable (String) -> Int32?

    /// `launchctl print gui/<uid>/<label>` for a service launchd has not loaded (W9 PR 0).
    static let notLoadedExit: Int32 = 113

    /// Archive, then remove, the plists `labels` name in `agents` (each `<label>.plist`
    /// exactly). For every caller (the R5 retire, the import's managed labels, the
    /// consolidation card):
    /// 1. A reserved managed label is refused unless `includingManaged`; the ticker's own label
    ///    always is.
    /// 2. The folder is held open without following a link and the plist opened through it
    ///    (`O_NOFOLLOW`, a regular file with one link); its `Label` must be `label`, `accept`
    ///    must take its bytes, and a `LimitLoadToSessionType` other than `Aqua` keeps it, since
    ///    `launchctl print gui/<uid>/<label>` says nothing about another domain.
    /// 3. A copy (`--notify` redacted) goes to `archiveDir` (0700, files 0600) before anything
    ///    else, or one already there with the same bytes is used.
    /// 4. It is removed only when `bootout` answered 0, or `loadedState` (`launchctl print`)
    ///    answered `notLoadedExit`, and the file at the name is still the one opened (device and
    ///    inode), holding the bytes read. Anything else keeps it, with the cause in `causes`:
    ///    bootout answers 5 both for "not loaded" and for a real error.
    static func archiveAndRemove(
        labels: [String], includingManaged: Bool = false, in agents: URL = agentsDir,
        archiveDir: URL = archivedAgentsDir(),
        bootout: LaunchctlCall = { launchctl("bootout", $0) },
        loadedState: LaunchctlCall = { launchctl("print", $0) },
        accept: (Data) -> Bool = { _ in true },
        now: () -> Date = Date.init
    ) -> ConsolidationRemovalResult {
        var removed: [String] = [], rejected: [String] = [], declined: [String] = []
        var notify: [String] = [], causes: [String: String] = [:]
        var didArchive = false
        let fd = open(agents.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        defer { if fd >= 0 { close(fd) } }
        var info = stat()
        let folder = fd >= 0 && fstat(fd, &info) == 0
            ? LegacyResidueCleanup.HeldFolder(
                url: agents, root: agents, fd: fd, identity: (info.st_dev, info.st_ino))
            : nil
        for label in labels {
            switch retireOne(
                label, in: folder, includingManaged: includingManaged, archiveDir: archiveDir,
                bootout: bootout, loadedState: loadedState, accept: accept, now: now) {
            case .removed(let carriedNotify):
                removed.append(label)
                didArchive = true
                if carriedNotify { notify.append(label) }
            case .declined:
                declined.append(label)
            case .kept(let cause, let archived):
                rejected.append(label)
                causes[label] = cause
                didArchive = didArchive || archived
            }
        }
        return ConsolidationRemovalResult(
            removed: removed.sorted(), rejected: rejected.sorted(),
            archiveDir: didArchive ? archiveDir : nil, notifyLabels: notify.sorted(),
            declined: declined.sorted(), causes: causes)
    }

    private enum RetireStep {
        case removed(carriedNotify: Bool)
        case declined
        case kept(cause: String, archived: Bool)
    }

    private static func retireOne(
        _ label: String, in folder: LegacyResidueCleanup.HeldFolder?, includingManaged: Bool,
        archiveDir: URL, bootout: LaunchctlCall, loadedState: LaunchctlCall,
        accept: (Data) -> Bool, now: () -> Date
    ) -> RetireStep {
        guard label != AutomationHealth.tickerLabel,
              includingManaged || !ManagedAutomation.owns(label) else {
            AppLogger.schedule.warning(
                "archiveAndRemove refused managed label \(label, privacy: .private)")
            return .kept(cause: "its label is reserved", archived: false)
        }
        let name = "\(label).plist"
        guard LaunchAgentWriter.isValidLabel(label), let folder else {
            return .kept(cause: "the LaunchAgents folder could not be opened without following "
                + "a link", archived: false)
        }
        guard let plist = HeldPlist(name, in: folder) else {
            return .kept(cause: "it is not a regular file with one link, or could not be read",
                         archived: false)
        }
        defer { close(plist.fd) }
        guard plistLabel(plist.bytes) == label else {
            return .kept(cause: "its Label is not its file name", archived: false)
        }
        guard accept(plist.bytes) else { return .declined }
        if let session = otherSessionType(plist.bytes) {
            return .kept(cause: "its LimitLoadToSessionType is \(session), a launchd domain "
                + "launchctl print gui/<uid> does not answer for", archived: false)
        }
        let copy = redactedPlistData(plist.bytes) ?? plist.bytes
        guard archive(copy, label: label, into: archiveDir, now: now()) else {
            return .kept(cause: "it could not be archived", archived: false)
        }
        if let cause = notGoneCause(label, bootout: bootout, loadedState: loadedState) {
            return .kept(cause: cause, archived: true)
        }
        guard folder.isStill, plist.isStill(name, in: folder),
              unlinkat(folder.fd, name, 0) == 0 else {
            return .kept(cause: "it changed or could not be removed after its job was unloaded",
                         archived: true)
        }
        return .removed(carriedNotify: copy != plist.bytes)
    }

    /// A plist opened once through the held folder without following a link: the descriptor,
    /// its device and inode, and its bytes.
    private struct HeldPlist {
        let fd: Int32
        let dev: dev_t
        let ino: ino_t
        let bytes: Data

        init?(_ name: String, in folder: LegacyResidueCleanup.HeldFolder) {
            let fd = openat(folder.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  let bytes = Self.read(fd)
            else { close(fd); return nil }
            (self.fd, dev, ino, self.bytes) = (fd, info.st_dev, info.st_ino, bytes)
        }

        /// The file at `name` is still this one and still holds the bytes read.
        func isStill(_ name: String, in folder: LegacyResidueCleanup.HeldFolder) -> Bool {
            var info = stat()
            return fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
                && info.st_dev == dev && info.st_ino == ino && Self.read(fd) == bytes
        }

        /// The whole file from offset 0, nil past `BoundedFile.documentLimit`.
        private static func read(_ fd: Int32) -> Data? {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = pread(fd, &buffer, buffer.count, off_t(data.count))
                guard n >= 0 else { return nil }
                if n == 0 { return data }
                data.append(contentsOf: buffer[0..<n])
                guard data.count <= BoundedFile.documentLimit else { return nil }
            }
        }
    }

    /// The plist's `LimitLoadToSessionType` when it is present and is not `Aqua` alone.
    private static func otherSessionType(_ data: Data) -> String? {
        guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let value = dict["LimitLoadToSessionType"] else { return nil }
        let types = (value as? String).map { [$0] } ?? (value as? [String]) ?? ["(unreadable)"]
        return types == ["Aqua"] ? nil
            : ConfigSchema.displayText(types.joined(separator: ", "))
    }

    /// Nil when launchd confirms `label` is not loaded now (W9 PR 0 codes), else why not.
    private static func notGoneCause(
        _ label: String, bootout: LaunchctlCall, loadedState: LaunchctlCall
    ) -> String? {
        guard let exit = bootout(label) else { return "launchctl bootout timed out" }
        if exit == 0 { return nil }
        guard let state = loadedState(label) else {
            return "launchctl print timed out after bootout answered \(exit)"
        }
        return state == notLoadedExit ? nil
            : "launchd did not confirm its job is unloaded (bootout \(exit), print \(state))"
    }

    /// Where retired plists are kept: this Mac's Application Support. They are per-machine and
    /// hold the old schedule's arguments, so they do not belong under a shared workspaces root.
    static func archivedAgentsDir() -> URL {
        AppSupport.directory().appendingPathComponent("archived-launchagents", isDirectory: true)
    }

    private static let archiveTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        return f
    }()

    /// CLI flags whose following ProgramArguments value is a secret and must be
    /// redacted before the plist is archived. Only `--notify` carries one today:
    /// the Python launchagent writer embeds a Teams/Slack incoming-webhook URL
    /// (a posting credential) in ProgramArguments. The archive lives under the
    /// workspaces root, which operators commonly host on a cloud share — so the
    /// URL is scrubbed in the COPY. The live plist in LaunchAgents is untouched;
    /// restoring it means re-adding the webhook.
    ///
    /// MAINTENANCE CONTRACT: this set covers the credential-bearing flag
    /// vocabulary of the legacy plist formats `archiveAndRemove` retires. Any
    /// future flag that embeds a credential (API key, webhook URL, bearer
    /// token, etc.) in ProgramArguments MUST be added here, or it will ship
    /// unredacted into workspace archives (potentially on a cloud share). One
    /// flag per entry; the flag name only — not the value slot.
    private static let secretArgFlags: Set<String> = ["--notify"]

    /// `data` in `dir` (made 0700, a link there refused), written exclusively at 0600 and read
    /// back, or a copy of `label` already there with the same bytes, so an attempt that keeps
    /// the plist (and retries at the next run) adds no second copy.
    private static func archive(_ data: Data, label: String, into dir: URL, now: Date) -> Bool {
        let hash = SHA256.hash(data: data).hexString
        do {
            try WorkspacePaths.makeOwnerOnlyFolder(dir)
            let earlier = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasPrefix("\(label).") && $0.hasSuffix(".plist") }
                .prefix(LegacyResidueCleanup.maxEntries)
            if earlier.contains(where: {
                BoundedFile.fingerprint(dir.appendingPathComponent($0), inside: dir)?.sha256 == hash
            }) { return true }
            let stamp = archiveTimestampFormatter.string(from: now)
            // Two copies of other bytes within one second take the next free name.
            for n in 1...LegacyResidueCleanup.maxSuffix {
                let dest = dir.appendingPathComponent(
                    n == 1 ? "\(label).\(stamp).plist" : "\(label).\(stamp)-\(n).plist")
                do {
                    try AtomicInstall.write(data, to: dest, mode: 0o600, exclusive: true)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
                return BoundedFile.fingerprint(dest, inside: dir)?.sha256 == hash
            }
            return false
        } catch {
            AppLogger.schedule.error(
                "archive of \(label, privacy: .private) failed: \(error.englishDescription, privacy: .private)")
            return false
        }
    }

    static let redactedArgPlaceholder = "<redacted-on-archive>"

    /// The plist with secret values redacted, or nil when it has none to redact or can't be
    /// parsed. The slot after a `--notify` flag and the value of `--notify=<url>` are replaced
    /// whole; every other argument runs through `LogRedactor.redact`, whose `--notify` rule takes
    /// the flag inside a `zsh -c` string on any host. An `EnvironmentVariables` value holding a
    /// URL is replaced whole, and the others run through `redact`. A value that is already
    /// redacted is no change, so a copy redacted once reads as clean (nil) from then on.
    static func redactedPlistData(_ data: Data) -> Data? {
        guard let parsed = try? PropertyListSerialization.propertyList(
                  from: data, options: [], format: nil),
              var plist = parsed as? [String: Any] else {
            return nil
        }
        var redacted = false
        // `as? [Any]`: one member that is not a string must not skip the others.
        if var args = plist["ProgramArguments"] as? [Any] {
            var secretSlot = false
            for i in args.indices {
                guard let arg = args[i] as? String else { secretSlot = false; continue }
                let scrubbed: String
                if secretSlot {
                    scrubbed = redactedArgPlaceholder
                } else if let flag = secretArgFlags.first(where: { arg.hasPrefix($0 + "=") }) {
                    scrubbed = flag + "=" + redactedArgPlaceholder
                } else {
                    scrubbed = LogRedactor.redact(arg)
                }
                secretSlot = secretArgFlags.contains(arg)
                if scrubbed != arg { args[i] = scrubbed; redacted = true }
            }
            plist["ProgramArguments"] = args
        }
        // A value that holds a URL is blanked whole, whatever its host: the app posts to any.
        if var env = plist["EnvironmentVariables"] as? [String: Any] {
            for (key, value) in env {
                guard let text = value as? String else { continue }
                let scrubbed = text.contains("://")
                    ? redactedArgPlaceholder : LogRedactor.redact(text)
                if scrubbed != text { env[key] = scrubbed; redacted = true }
            }
            plist["EnvironmentVariables"] = env
        }
        guard redacted else { return nil }
        return try? PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
    }

    // MARK: - Private

    /// Every JRC plist still in `~/Library/LaunchAgents`, parsed, plus the
    /// filenames that would not parse. Import reads this once; the
    /// consolidation card reads it to show what is still loaded.
    static func installedLegacy(
        in dir: URL = agentsDir
    ) -> (schedules: [Schedule], unparseable: [String]) {
        let prefix = "\(LaunchAgentWriter.labelPrefix)."
        let urls = ((try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension == "plist" && $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var schedules: [Schedule] = []
        var unparseable: [String] = []
        for url in urls {
            if let s = parse(url) {
                schedules.append(s)
            } else {
                unparseable.append(url.lastPathComponent)
            }
        }
        return (schedules, unparseable)
    }

    /// Parse one plist into a Schedule. Returns nil if the plist is malformed
    /// or the label doesn't match the expected naming convention.
    static func parse(_ url: URL) -> Schedule? {
        guard let data = try? BoundedFile.read(url, limit: BoundedFile.documentLimit),
              let plist = try? PropertyListSerialization
                .propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String,
              LaunchAgentWriter.isValidLabel(label) else {
            return nil
        }

        guard let labelParts = profileAndSlug(from: label) else { return nil }
        let args = plist["ProgramArguments"] as? [String] ?? []
        let enabled = !((plist["Disabled"] as? Bool) ?? false)
        let cadence = describeCadence(plist["StartCalendarInterval"])
        let mode = runMode(from: args) ?? .jamfCLIOnly
        let retired = modeArgument(in: args) == Schedule.RunMode.retiredCSVAssistedRaw
        let statusURL = labelParts.isMulti
            ? multiStatusFileURL(from: args, label: label)
            : statusFileURL(from: args, profile: labelParts.profile, label: label)
        let runStatus = labelParts.isMulti
            ? readMultiRunStatus(from: statusURL, label: label)
            : readRunStatus(from: statusURL, profile: labelParts.profile)
        let logSummary = readLogSummary(
            from: plist,
            profile: labelParts.profile,
            label: label,
            isMulti: labelParts.isMulti
        )
        let lastDate = runStatus?.finishedAt ?? logSummary.date
        let nextDate = enabled ? nextRunDate(from: plist["StartCalendarInterval"]) : nil

        return Schedule(
            name: humanName(from: labelParts.slug, mode: mode),
            profile: labelParts.isMulti ? "" : labelParts.profile,
            schedule: cadence,
            cadence: "custom",
            mode: mode,
            next: nextDate.map(FileDisplay.shortDate) ?? "—",
            last: lastDate.map(FileDisplay.shortDate) ?? "—",
            lastStatus: lastStatus(from: runStatus, logSummary: logSummary),
            artifacts: runStatus?.artifacts ?? [],
            enabled: enabled,
            launchAgentLabel: label,
            nextDate: nextDate,
            lastDate: lastDate,
            multiTarget: labelParts.isMulti ? (multiTarget(from: args) ?? MultiTarget(scope: .all)) : nil,
            tiers: tiers(from: args),
            excludedProfiles: excludedProfiles(from: args),
            retiredCSVAssisted: retired
        )
    }

    // MARK: - Dead-man switch (2.6 trust trio #2)

    /// The raw fields the overdue evaluator needs for one scheduled agent —
    /// deliberately smaller than `Schedule` (which carries only display strings
    /// for last/next and so can't answer "should it have fired by now?").
    struct ScheduleHealthInput: Sendable, Equatable {
        let label: String
        let displayName: String
        let enabled: Bool
        /// Owning profile slug for a per-profile (non-multi) agent; "" for multi.
        /// Used to scope the dead-man banner so a DIFFERENT profile's agent
        /// doesn't surface as this workspace's own.
        let profile: String
        /// True for the global all-profiles managed/multi agents, which cover
        /// every profile and so surface on each profile's Overview.
        let isMulti: Bool
        /// Most recent time this schedule should have fired at/before the probe.
        let expectedFire: Date?
        /// Newest run artifact's finish time, if any run has ever recorded one.
        let lastRunFinishedAt: Date?
        /// Newest run artifact's success flag (nil when no artifact recorded).
        let lastRunSuccess: Bool?
        /// Newest run artifact's process exit code, when the record carries a
        /// numeric one. Drives the plain-language cause on a failing row;
        /// nil falls back to the generic "reported failure" wording.
        let lastRunExitCode: Int32?
        /// Why the newest run failed, when the run recorded a cause. A cause is more exact than
        /// the exit code: a thrown error ends every run with exit 1.
        let lastRunCause: RunFailureCause?
        /// When the workspace this input is evaluated for came into existence —
        /// a fire before it cannot have been missed. nil when unknown.
        let activeSince: Date?
        /// Why the product guard refuses this schedule's runs (`CollectRouter.scheduleRunRefusal`),
        /// or nil. Such a schedule never runs and writes no status file.
        let refusal: String?
        /// What the row says about a schedule that still runs (`CollectRouter.scheduleRunWarning`).
        let warning: String?
        /// From when a finished run answers for `expectedFire`: the fire itself, or the start of
        /// its day when a start already paid that day (`TickScheduler.fireAnsweredFrom`). nil
        /// means `expectedFire`.
        let answeredFrom: Date?
        /// When the schedule is next due after the probe; nil with no calendar entries.
        let nextFire: Date?

        /// Whether the schedule will run: enabled and not refused by the product guard. The
        /// next-run readers share it, so a row and the Overview's next date cannot disagree.
        var runs: Bool { enabled && refusal == nil }
        /// The refusal is the unreadable time alone, so Run now still works.
        let unreadableTime: Bool
        /// A status file is there, so Run History has a log for this schedule.
        let hasRunRecord: Bool

        init(
            label: String,
            displayName: String,
            enabled: Bool,
            profile: String = "",
            isMulti: Bool = false,
            expectedFire: Date?,
            lastRunFinishedAt: Date?,
            lastRunSuccess: Bool?,
            lastRunExitCode: Int32? = nil,
            lastRunCause: RunFailureCause? = nil,
            activeSince: Date? = nil,
            refusal: String? = nil,
            warning: String? = nil,
            answeredFrom: Date? = nil,
            nextFire: Date? = nil,
            unreadableTime: Bool = false,
            hasRunRecord: Bool = false
        ) {
            self.label = label
            self.displayName = displayName
            self.enabled = enabled
            self.profile = profile
            self.isMulti = isMulti
            self.expectedFire = expectedFire
            self.lastRunFinishedAt = lastRunFinishedAt
            self.lastRunSuccess = lastRunSuccess
            self.lastRunExitCode = lastRunExitCode
            self.lastRunCause = lastRunCause
            self.activeSince = activeSince
            self.refusal = refusal
            self.warning = warning
            self.answeredFrom = answeredFrom
            self.nextFire = nextFire
            self.unreadableTime = unreadableTime
            self.hasRunRecord = hasRunRecord
        }
    }

    /// Health inputs from the schedules the tick evaluates. `statusProfile`
    /// keeps the 2.6 rule: a multi schedule's status is read from THAT
    /// profile's own record, never a different profile's later success — and
    /// that same profile's workspace is the one whose age bounds "overdue". A schedule whose
    /// profile the product guard refuses (`refusal`) or whose stored time cannot be parsed
    /// carries the reason, so it reads as failing, not overdue. Off the main actor: it can spawn `jamf-cli config list`.
    static func healthInputs(
        schedules: [Schedule], statusProfile: String?, now: Date = Date(),
        tickState: TickState = TickState(),
        refusal: (Schedule) -> String? = CollectRouter.scheduleRunRefusal,
        warning: (Schedule) -> String? = CollectRouter.scheduleRunWarning,
        agentsDir: URL = agentsDir
    ) -> [ScheduleHealthInput] {
        schedules.compactMap { schedule in
            guard let label = schedule.launchAgentLabel else { return nil }
            let parsed = try? LaunchAgentWriter.calendarIntervals(for: schedule.schedule)
            let entries = parsed ?? []
            let expected = entries.isEmpty ? nil : lastScheduledFireDate(from: entries, before: now)
            let unreadable = unreadableTimeReason(
                schedule.schedule, label: label, agentsDir: agentsDir)
            let status: ParsedRunStatus?
            if schedule.isMulti {
                status = multiRunStatus(label: label, args: [], statusProfile: statusProfile)
            } else {
                status = readRunStatus(
                    from: statusFileURL(from: [], profile: schedule.profile, label: label),
                    profile: schedule.profile)
            }
            let owner = schedule.isMulti ? statusProfile : schedule.profile
            // A refused run accounts for no fire: were the refusal to clear, the schedule must
            // read overdue, not covered by the record of a run that never began.
            let ran = status.flatMap { $0.refused ? nil : $0 }
            let refused = refusal(schedule)
            return ScheduleHealthInput(
                label: label, displayName: schedule.name, enabled: schedule.enabled,
                profile: schedule.profile, isMulti: schedule.isMulti, expectedFire: expected,
                lastRunFinishedAt: ran?.finishedAt, lastRunSuccess: ran?.success,
                lastRunExitCode: ran?.exitCode, lastRunCause: ran?.failureCause,
                activeSince: owner.flatMap(workspaceCreationDate(profile:)),
                refusal: refused ?? unreadable,
                warning: warning(schedule),
                answeredFrom: expected.map {
                    // Read in addition to the status file, so it can only clear an overdue.
                    TickScheduler.fireAnsweredFrom(
                        fire: $0, mode: schedule.mode, entries: entries,
                        lastStarted: tickState.lastStarted[label],
                        paidDay: tickState.paidDay[label],
                        dayFirstStarted: tickState.dayFirstStarted[label], now: now)
                },
                nextFire: nextRunDate(from: entries, now: now),
                unreadableTime: refused == nil && unreadable != nil,
                hasRunRecord: status != nil)
        }
    }

    /// A stored time nothing can parse never comes due: a fault to say, not to skip. The words
    /// the health strip and the Schedules screen show; nil for a time that reads. An imported
    /// pre-2.8 plist under the schedule's label stays loaded and may still fire, so they say so.
    static func unreadableTimeReason(
        _ cadence: String, label: String? = nil, runNowWorks: Bool = true,
        agentsDir: URL = agentsDir
    ) -> String? {
        if (try? LaunchAgentWriter.calendarIntervals(for: cadence)) != nil { return nil }
        let shown = ConfigSchema.displayText(cadence)
        // shortcut: a plist under another file name is not seen here; Config Doctor lists it.
        if let label, LaunchAgentWriter.isValidLabel(label),
           FileManager.default.fileExists(
               atPath: agentsDir.appendingPathComponent("\(label).plist").path) {
            return runNowWorks
                ? L("""
                    The app cannot read this schedule's time, “\(shown)”, so it will not run it on \
                    schedule, but an older schedule file on this Mac may still run it. Run now still \
                    works. Config Doctor shows how to remove that file; note its times first, then \
                    delete this schedule and add one for each time.
                    """)
                : L("""
                    The app cannot read this schedule's time, “\(shown)”, so it will not run it on \
                    schedule, but an older schedule file on this Mac may still run it. Config Doctor \
                    shows how to remove that file; note its times first, then delete this schedule and \
                    add one for each time.
                    """)
        }
        return runNowWorks
            ? L("""
                The app cannot read this schedule's time, “\(shown)”, so it cannot run on its \
                schedule; Run now still works. Delete the schedule and add it again.
                """)
            : L("""
                The app cannot read this schedule's time, “\(shown)”, so it cannot run on its \
                schedule. Delete the schedule and add it again.
                """)
    }

    /// The unreadable-time schedules the product guard lets Run now start. Off the main actor:
    /// the guard can spawn `jamf-cli config list`.
    static func runNowStarts(
        _ schedules: [Schedule],
        refusal: (Schedule) -> String? = CollectRouter.scheduleRunRefusal
    ) -> Set<Schedule.ID> {
        Set(schedules.filter { unreadableTimeReason($0.schedule) != nil && refusal($0) == nil }
            .map(\.id))
    }

    /// Creation date of a profile's workspace directory; nil when it does not
    /// exist. Internal so the wiring into `healthInputs` is testable.
    static func workspaceCreationDate(profile: String) -> Date? {
        guard let url = ProfileService.workspaceURL(for: profile) else { return nil }
        return (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    /// Resolve a MULTI (managed, all-profiles) agent's run status.
    ///
    /// Managed all-profiles agents carry no `--status-file`, so
    /// `readMultiRunStatus` (which requires one) always yields nil for them;
    /// the run instead records status per profile at
    /// `<workspace>/automation/<label>_status.json`.
    ///
    /// - `statusProfile` provided: read ONLY that profile's own record —
    ///   label-exact AND profile-exact, never a different profile's file for
    ///   the same label. A failing agent stays failing until this profile's
    ///   own next run of it succeeds (or the overdue branch takes over).
    /// - `statusProfile` nil: fall back to scanning every local profile's
    ///   record for this label and take the newest finish
    ///   (`newestMultiRunStatus`) so a managed agent isn't read as perpetually
    ///   overdue by the fleet-wide, profile-less caller.
    private static func multiRunStatus(
        label: String, args: [String], statusProfile: String?
    ) -> ParsedRunStatus? {
        let statusURL = multiStatusFileURL(from: args, label: label)
        if let status = readMultiRunStatus(from: statusURL, label: label) {
            return status
        }
        if let statusProfile {
            return readRunStatus(
                from: statusFileURL(from: [], profile: statusProfile, label: label),
                profile: statusProfile
            )
        }
        return newestMultiRunStatus(label: label)
    }

    /// Pure filter behind `healthInputs(schedules:statusProfile:)` callers that
    /// scope to one profile — unit-tested directly.
    static func filterHealthInputs(
        _ inputs: [ScheduleHealthInput], forProfile profile: String
    ) -> [ScheduleHealthInput] {
        inputs.filter { $0.isMulti || $0.profile == profile }
    }

    private static func plistLabel(_ data: Data) -> String? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any])?["Label"] as? String
    }

    private struct LabelParts {
        let profile: String
        let slug: String
        let isMulti: Bool
    }

    private static func profileAndSlug(from label: String) -> LabelParts? {
        let prefix = "\(LaunchAgentWriter.labelPrefix)."
        guard label.hasPrefix(prefix) else { return nil }
        let tail = String(label.dropFirst(prefix.count))
        if tail.hasPrefix("multi.") {
            let slug = String(tail.dropFirst("multi.".count))
            guard !slug.isEmpty else { return nil }
            return LabelParts(profile: "", slug: slug, isMulti: true)
        }
        let parts = tail.components(separatedBy: ".")
        // S-03: after PR-3 every valid profile and slug is dot-free, so a
        // well-formed non-multi label has exactly 2 components after the
        // prefix (profile + slug). A label with `parts.count > 2` is a
        // legacy plist written before the validator was tightened — the
        // old behavior was to take `parts.first` as the profile and
        // join the rest as the slug, which silently re-attributed the
        // plist to a different (valid-by-itself) profile. Reject so the
        // Schedules UI cannot operate on a mis-attributed legacy plist;
        // the file on disk is preserved untouched.
        guard parts.count == 2 else { return nil }
        guard let profile = parts.first, ProfileService.isValid(profile) else { return nil }
        let slug = parts[1]
        guard !slug.isEmpty else { return nil }
        return LabelParts(profile: profile, slug: slug, isMulti: false)
    }

    private static func multiTarget(from args: [String]) -> MultiTarget? {
        let flags: [String]
        // Legacy arm: pre-PR-20 plists written by the old Python CLI used the `multi`
        // keyword as args[1]. Load-bearing for any plist created before the native
        // LaunchAgentWriter was introduced — do NOT remove.
        if args.count >= 2, args[1] == "multi" {
            flags = Array(args.dropFirst(2).prefix { $0 != "--" })
        // Legacy arm: pre-PR-20 plists written by the Python CLI's `multi-launchagent-run`
        // subcommand embedded the subcommand name literally. Load-bearing for those
        // plists — do NOT remove.
        } else if let runIndex = args.firstIndex(of: "multi-launchagent-run") {
            flags = Array(args.dropFirst(runIndex + 1))
        } else {
            return nil
        }
        var scope: MultiTarget.Scope = .all
        var sequential = false
        var i = 0
        while i < flags.count {
            switch flags[i] {
            // Legacy aliases: the native writer only emits `--sequential`, but pre-PR-20
            // plists may carry `--multi-sequential`. Both arms are load-bearing.
            case "--sequential", "--multi-sequential":
                sequential = true
            // Legacy aliases: native writer emits `--filter`; pre-PR-20 plists may carry
            // `--multi-filter`. Both arms are load-bearing.
            case "--filter", "--multi-filter":
                if i + 1 < flags.count {
                    scope = .filter(flags[i + 1])
                    i += 1
                }
            // Legacy aliases: native writer emits `--profiles`; pre-PR-20 plists may carry
            // `--multi-profiles`. Both arms are load-bearing.
            case "--profiles", "--multi-profiles":
                if i + 1 < flags.count {
                    let profiles = flags[i + 1]
                        .split(separator: ",")
                        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { ProfileService.isValid($0) }
                    // The flag decides the scope even when no name survives: falling back
                    // to `.all` would widen a list-scoped schedule to every profile.
                    scope = .list(profiles)
                    i += 1
                }
            default:
                break
            }
            i += 1
        }
        return MultiTarget(scope: scope, sequential: sequential)
    }

    private static func modeArgument(in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: "--mode"), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func runMode(from args: [String]) -> Schedule.RunMode? {
        modeArgument(in: args).flatMap(Schedule.RunMode.init(stored:))
    }

    /// Parse `--tiers <csv>` into a `CollectionTier` set (PR-23 T-19).
    ///
    /// Returns `nil` when the flag is absent — pre-PR-23 plists omit it and
    /// `HeadlessRun.swift` defaults a missing tier set to all tiers.
    ///
    /// Unknown tier tokens are dropped with a warning rather than failing
    /// the parse, so a plist written by a newer build still loads on an
    /// older one. If *every* token is unknown (corruption, or a cross-
    /// version rename), the whole flag is treated as absent (`nil` → all
    /// tiers) rather than yielding an empty set — an empty set would mean
    /// "collect nothing", and silently halting all collection is the worse
    /// failure mode.
    private static func tiers(from args: [String]) -> Set<CollectionTier>? {
        guard let idx = args.firstIndex(of: "--tiers"), idx + 1 < args.count else {
            return nil
        }
        var result: Set<CollectionTier> = []
        for token in args[idx + 1].split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let tier = CollectionTier(rawValue: trimmed) {
                result.insert(tier)
            } else {
                AppLogger.schedule.warning(
                    "LaunchAgentService.parse: unknown tier '\(trimmed, privacy: .private)' in --tiers; dropped"
                )
            }
        }
        return result.isEmpty ? nil : result
    }

    /// Parse `--exclude-profiles <csv>` back into a sorted, validated profile
    /// list, so a plist imported from an older release keeps its exclusions.
    ///
    /// Returns `nil` when the flag is absent (mirrors `tiers(from:)`). An
    /// all-invalid CSV also collapses to `nil` rather than an empty-but-non-nil
    /// array, so "no exclusions" has a single representation.
    private static func excludedProfiles(from args: [String]) -> [String]? {
        guard let idx = args.firstIndex(of: "--exclude-profiles"), idx + 1 < args.count else {
            return nil
        }
        let profiles = Set(
            args[idx + 1]
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter(ProfileService.isValid)
        ).sorted()
        return profiles.isEmpty ? nil : profiles
    }

    // MARK: - Cadence / Next Run

    /// Convert a `StartCalendarInterval` value (dict or array of dicts) into a
    /// human-readable string for the table.
    private static func describeCadence(_ raw: Any?) -> String {
        let entries = calendarEntries(from: raw)
        if let first = entries.first {
            if entries.count == 5,
               Set(entries.compactMap { $0["Weekday"] }) == Set(1...5) {
                return "Weekdays \(formatTime(first))"
            }
            if entries.count > 1 {
                return "\(entries.count)× weekly · " + formatCalendar(first)
            }
            return formatCalendar(first)
        }
        return "manual"
    }

    static func nextRunDate(from raw: Any?, now: Date = Date()) -> Date? {
        calendarEntries(from: raw)
            .compactMap { nextDate(for: $0, after: now) }
            .min()
    }

    /// How far back to search for the most recent past fire. A monthly schedule
    /// (Day-of-month entry) still resolves within this window; a malformed plist
    /// can't loop `nextDate` forward past `now` more than this many steps.
    private static let lastFireSearchWindowDays = 35

    /// The most recent time a `StartCalendarInterval` schedule SHOULD have fired
    /// at or before `now`, across all its entries — the past-looking counterpart
    /// of `nextRunDate`. Returns nil for a manual/empty/garbage interval.
    ///
    /// Implementation note: rather than `Calendar.nextDate(direction: .backward)`
    /// — whose `matchingPolicy` semantics differ subtly going backward — this
    /// steps the SAME forward `nextDate(for:after:)` used by `nextRunDate`
    /// (proven correct forward) from `now - window`, keeping the last fire that
    /// is still `<= now`. Identical matching logic, no backward edge cases. The
    /// `<=` (not `<`) means a fire exactly at `now` counts as "already fired".
    static func lastScheduledFireDate(from raw: Any?, before now: Date = Date()) -> Date? {
        let entries = calendarEntries(from: raw)
        guard !entries.isEmpty else { return nil }
        let windowStart = now.addingTimeInterval(
            -Double(lastFireSearchWindowDays) * 86_400
        )
        var latest: Date?
        // Cap the outer loop too: real schedules have a handful of calendar
        // entries (launchd itself struggles with large arrays), so 64 is far
        // beyond any legitimate plist while bounding attacker-chosen work.
        for entry in entries.prefix(64) {
            var cursor = windowStart
            // Cap iterations defensively so a pathological entry can't spin.
            for _ in 0..<(lastFireSearchWindowDays * 24 + 8) {
                guard let next = nextDate(for: entry, after: cursor),
                      next <= now else { break }
                if latest == nil || next > latest! { latest = next }
                cursor = next
            }
        }
        return latest
    }

    private static func nextDate(for entry: [String: Int], after now: Date) -> Date? {
        let cal = Calendar.current
        var components = DateComponents()
        components.hour = entry["Hour"] ?? 0
        components.minute = entry["Minute"] ?? 0
        components.second = 0
        if let weekday = entry["Weekday"] {
            components.weekday = calendarWeekday(fromLaunchdWeekday: weekday)
        }
        if let day = entry["Day"] {
            components.day = day
        }
        return cal.nextDate(
            after: now,
            matching: components,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        )
    }

    private static func calendarWeekday(fromLaunchdWeekday value: Int) -> Int {
        value == 0 || value == 7 ? 1 : value + 1
    }

    private static func calendarEntries(from raw: Any?) -> [[String: Int]] {
        if let dict = raw as? [String: Int] {
            return [dict]
        }
        if let dict = raw as? [String: Any] {
            return [intDictionary(from: dict)]
        }
        if let array = raw as? [[String: Int]] {
            return array
        }
        if let array = raw as? [[String: Any]] {
            return array.map(intDictionary)
        }
        return []
    }

    private static func intDictionary(from dict: [String: Any]) -> [String: Int] {
        dict.reduce(into: [:]) { result, item in
            if let value = item.value as? Int {
                result[item.key] = value
            } else if let value = item.value as? NSNumber {
                result[item.key] = value.intValue
            }
        }
    }

    private static func formatCalendar(_ d: [String: Int]) -> String {
        let timeStr = formatTime(d)
        if let weekday = d["Weekday"] {
            let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            let dayName = names[safe: weekday] ?? "Day\(weekday)"
            return "\(dayName) \(timeStr)"
        }
        if let day = d["Day"] {
            return "Day \(day) \(timeStr)"
        }
        return "Daily \(timeStr)"
    }

    private static func formatTime(_ d: [String: Int]) -> String {
        let h = d["Hour"] ?? 0
        let m = d["Minute"] ?? 0
        return String(format: "%02d:%02d", h, m)
    }

    private static func humanName(from slug: String, mode: Schedule.RunMode) -> String {
        if slug.isEmpty {
            switch mode {
            case .snapshotOnly: return "Snapshot"
            case .jamfCLIOnly: return "Jamf CLI Report"
            case .jamfCLIFull: return "Full Automation"
            case .backup: return "Configuration Backup"
            }
        }
        return RunHistoryService.displayName(fromSlug: slug)
    }

    // MARK: - Run Status

    private struct ParsedRunStatus {
        let finishedAt: Date?
        let success: Bool?
        /// The run's process exit code as recorded by `ScheduledRunRecorder`
        /// (`exit_code`). Carried so a failing row can name the CAUSE
        /// (auth / privileges / throttling) instead of only "reported failure".
        let exitCode: Int32?
        /// `sheet_failures` — count of workbook sheets that failed to write
        /// on an otherwise-successful run (a report written without a source it could not
        /// read counts none: its `outcome` is partial). nil for status files written
        /// before this field existed (back-compat, reads as "no failures").
        let sheetFailures: Int?
        /// The product guard ended the run before it began (exit 0, not a success).
        let refused: Bool
        /// `outcome`, read first when present; nil for an older record or an unknown word.
        let outcome: RunOutcome?
        /// `failure_cause`: one of the closed words, nil for an older record, no cause or a word
        /// this build does not know. Never free text, so a peer-writable file shows no sentence.
        let failureCause: RunFailureCause?
        let artifacts: [String]

        init(payload: [String: Any], artifacts: [String]) {
            finishedAt = LaunchAgentService.dateValue(payload["finished_at"])
            success = payload["success"] as? Bool
            exitCode = LaunchAgentService.exitCodeValue(payload["exit_code"])
            sheetFailures = payload["sheet_failures"] as? Int
            // Absent means not refused: only a refused run writes the key.
            refused = payload["refused"] as? Bool ?? false
            outcome = (payload["outcome"] as? String).flatMap(RunOutcome.init(rawValue:))
            failureCause = (payload["failure_cause"] as? String)
                .flatMap(RunFailureCause.init(rawValue:))
            self.artifacts = artifacts
        }
    }

    private struct ParsedLogSummary {
        let date: Date?
        let exitCode: Int32?
        let hasFailureMarker: Bool
        let hasPartialMarker: Bool
    }

    private static func statusFileURL(
        from args: [String],
        profile: String,
        label: String
    ) -> URL? {
        guard let root = WorkspacePathGuard.root(for: profile) else { return nil }
        let rawPath: String
        if let idx = args.firstIndex(of: "--status-file"), idx + 1 < args.count {
            rawPath = args[idx + 1]
        } else {
            rawPath = root
                .appendingPathComponent("automation", isDirectory: true)
                .appendingPathComponent("\(label)_status.json")
                .path
        }
        return validatedWorkspaceURL(rawPath, profile: profile)
    }

    private static func multiStatusFileURL(from args: [String], label: String) -> URL? {
        guard let idx = args.firstIndex(of: "--status-file"), idx + 1 < args.count else {
            return nil
        }
        return validatedMultiLogURL(args[idx + 1], label: label)
    }

    private static func readRunStatus(
        from url: URL?,
        profile: String
    ) -> ParsedRunStatus? {
        guard let root = WorkspacePathGuard.root(for: profile),
              let url,
              WorkspacePathGuard.validate(url, under: root) != nil,
              let data = try? BoundedFile.read(
                  url, limit: BoundedFile.documentLimit, followSymlinks: false),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return ParsedRunStatus(
            payload: payload, artifacts: artifactLabels(from: payload, root: root))
    }

    private static func readMultiRunStatus(from url: URL?, label: String) -> ParsedRunStatus? {
        guard let url,
              validatedMultiLogURL(url.path, label: label) != nil,
              let data = try? BoundedFile.read(
                  url, limit: BoundedFile.documentLimit, followSymlinks: false),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return ParsedRunStatus(payload: payload, artifacts: [])
    }

    /// Fallback run status for a multi (all-profiles) agent whose plist has no
    /// `--status-file`: the managed scheduled run records status per profile at
    /// `<workspace>/automation/<label>_status.json`. Scan every local profile
    /// for that label and return the record with the newest `finishedAt`.
    private static func newestMultiRunStatus(label: String) -> ParsedRunStatus? {
        var best: ParsedRunStatus?
        for profile in ProfileService.discoverLocal().map(\.name) {
            let url = statusFileURL(from: [], profile: profile, label: label)
            // A refused profile's record is no run of this schedule; skip it so a profile that
            // ran still counts.
            guard let status = readRunStatus(from: url, profile: profile),
                  !status.refused, let finished = status.finishedAt else { continue }
            if let bestFinished = best?.finishedAt, finished <= bestFinished { continue }
            best = status
        }
        return best
    }

    private static func readLogSummary(
        from plist: [String: Any],
        profile: String,
        label: String,
        isMulti: Bool
    ) -> ParsedLogSummary {
        let urls = ["StandardOutPath", "StandardErrorPath"]
            .compactMap { plist[$0] as? String }
            .compactMap {
                isMulti
                    ? validatedMultiLogURL($0, label: label)
                    : validatedWorkspaceURL($0, profile: profile)
            }
            .filter { fileSize($0) > 0 }

        let newestDate = urls
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate }
            .max()

        var exitCode: Int32?
        var hasFailureMarker = false
        var hasPartialMarker = false

        for url in urls {
            let tail = parseLogTail(from: url)
            if exitCode == nil {
                exitCode = tail.exitCode
            }
            hasFailureMarker = hasFailureMarker || tail.hasFailureMarker
            hasPartialMarker = hasPartialMarker || tail.hasPartialMarker
        }
        return ParsedLogSummary(
            date: newestDate,
            exitCode: exitCode,
            hasFailureMarker: hasFailureMarker,
            hasPartialMarker: hasPartialMarker
        )
    }

    private static func lastStatus(
        from runStatus: ParsedRunStatus?,
        logSummary: ParsedLogSummary
    ) -> Schedule.LastStatus {
        // A skip other than a refusal (a stand-down, a School backup skip) keeps today's rules.
        switch runStatus?.outcome {
        case .ok: return .ok
        case .partial: return .partial
        case .failed: return .fail
        case .skipped, nil: break
        }
        if runStatus?.refused == true { return .warn }
        if let success = runStatus?.success {
            // A successful run can still have failed to render some sheets —
            // check that BEFORE the ok/fail split so `.partial` is reachable.
            if success, let sheetFailures = runStatus?.sheetFailures, sheetFailures > 0 {
                return .partial
            }
            // The log's `[partial]` marker wins over a status file's flag, as in Run History.
            if success, logSummary.hasPartialMarker { return .partial }
            return success ? .ok : .fail
        }
        if let exitCode = logSummary.exitCode {
            if exitCode == 0 && logSummary.hasPartialMarker {
                return .partial
            }
            return exitCode == 0 ? .ok : .fail
        }
        return logSummary.hasFailureMarker ? .fail : .ok
    }

    private static func artifactLabels(
        from payload: [String: Any],
        root: URL
    ) -> [String] {
        var labels: [String] = []
        var seen: Set<String> = []
        addArtifact("xlsx_report_path", as: "XLSX", from: payload, root: root, labels: &labels, seen: &seen)
        addArtifact("html_report_path", as: "HTML", from: payload, root: root, labels: &labels, seen: &seen)
        addArtifact("inventory_csv_path", as: "CSV", from: payload, root: root, labels: &labels, seen: &seen)
        addArtifact("csv_folder_path", as: "CSV folder", from: payload, root: root, labels: &labels, seen: &seen)
        if labels.isEmpty {
            addReportArtifact(from: payload["report_path"], root: root, labels: &labels, seen: &seen)
        }
        if let exported = payload["exported_reports"] as? [String],
           exported.contains(where: { artifactExists($0, root: root) }) {
            appendUnique("EXPORTS", labels: &labels, seen: &seen)
        }
        return labels
    }

    private static func addArtifact(
        _ key: String,
        as label: String,
        from payload: [String: Any],
        root: URL,
        labels: inout [String],
        seen: inout Set<String>
    ) {
        guard let raw = payload[key] as? String, artifactExists(raw, root: root) else { return }
        appendUnique(label, labels: &labels, seen: &seen)
    }

    private static func addReportArtifact(
        from raw: Any?,
        root: URL,
        labels: inout [String],
        seen: inout Set<String>
    ) {
        guard let path = raw as? String,
              artifactExists(path, root: root) else { return }
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "xlsx": appendUnique("XLSX", labels: &labels, seen: &seen)
        case "html": appendUnique("HTML", labels: &labels, seen: &seen)
        case "csv": appendUnique("CSV", labels: &labels, seen: &seen)
        default: appendUnique("OUTPUT", labels: &labels, seen: &seen)
        }
    }

    private static func appendUnique(
        _ label: String,
        labels: inout [String],
        seen: inout Set<String>
    ) {
        guard seen.insert(label).inserted else { return }
        labels.append(label)
    }

    private static func artifactExists(_ rawPath: String, root: URL) -> Bool {
        let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath)
        guard let safeURL = WorkspacePathGuard.validate(url, under: root) else { return false }
        return FileManager.default.fileExists(atPath: safeURL.path)
    }

    /// Decode the run-status JSON's `exit_code` defensively.
    ///
    /// A missing, boolean, or non-numeric value yields nil — NEVER 0, which
    /// would read as "succeeded" and misreport the cause of a failure. JSON
    /// booleans bridge to `NSNumber` too, so they're rejected by CoreFoundation
    /// type id rather than by an `as? Bool` cast (which also matches 0/1
    /// numbers and would swallow the real `exit 1`).
    ///
    /// Internal (not private) purely so `AutomationHealthTests` can pin the
    /// missing/garbage-yields-nil contract without a real workspace on disk.
    static func exitCodeValue(_ raw: Any?) -> Int32? {
        guard let raw else { return nil }
        if let number = raw as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            // NaN/infinity have no meaningful `int64Value`; reject before
            // narrowing so a malformed record can't yield a plausible code.
            guard number.doubleValue.isFinite else { return nil }
            let value = number.int64Value
            guard value >= Int64(Int32.min), value <= Int64(Int32.max) else { return nil }
            return Int32(value)
        }
        if let text = raw as? String {
            return Int32(text.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func dateValue(_ raw: Any?) -> Date? {
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return ISO8601Time.parse(text)
    }

    static func parseLogTail(
        from url: URL
    ) -> (exitCode: Int32?, hasFailureMarker: Bool, hasPartialMarker: Bool) {
        guard let (data, _) = try? BoundedFile.readTail(url, limit: 2_048) else {
            return (nil, false, false)
        }
        // Lossy: the cut can land inside a character, and the footer is on the last line.
        let text = String(decoding: data, as: UTF8.self)

        var hasFailureMarker = false
        var hasPartialMarker = false
        // The footer is the last non-empty line only: a relayed line in a run killed before its
        // footer can read exactly like one.
        let parsedExitCode = RunHistoryService.footer(in: text)?.exitCode
        for line in text.components(separatedBy: "\n").reversed() {
            // Only at the start of a line, where a marker is written: a warning that quotes a
            // configured name holding "error:" is not a failed run.
            let lower = line.drop(while: \.isWhitespace).lowercased()
            hasFailureMarker = hasFailureMarker
                || ["[fatal]", "[error]", "[fail]", "error:", "traceback"]
                    .contains(where: lower.hasPrefix)
            hasPartialMarker = hasPartialMarker || RunHistoryService.isPartialRun(logTailText: line)
        }
        return (parsedExitCode, hasFailureMarker, hasPartialMarker)
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    private static func validatedWorkspaceURL(_ rawPath: String, profile: String) -> URL? {
        guard let root = WorkspacePathGuard.root(for: profile) else { return nil }
        let expanded = (rawPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        // Judged where it leads, returned as named: a link at the name must still be visible to
        // the reader, which refuses it.
        return WorkspacePathGuard.validate(url, under: root) == nil ? nil : url.standardizedFileURL
    }

    private static func validatedMultiLogURL(_ rawPath: String, label: String) -> URL? {
        let expanded = (rawPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/JamfReports/\(label)", isDirectory: true)
            .resolvingSymlinksInPath()
        let resolved = url.resolvingSymlinksInPath()
        let safePath = logDir.path
        let safePrefix = safePath + "/"
        guard resolved.path == safePath || resolved.path.hasPrefix(safePrefix) else { return nil }
        return url.standardizedFileURL
    }

    /// `launchctl <verb> <domain>/<uid>/<label>`, bounded at 30 s and drained like every other
    /// child; nil when the bound fired, it could not launch, or in a test process or an isolated
    /// harness run (which never run launchctl unless a test injects a call): the call is
    /// addressed by label, so a row's own home does not keep it off the Mac's launchd.
    static func launchctl(_ verb: String, _ label: String, domain: String = "gui") -> Int32? {
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil || WorkspaceRootStore.isIsolatedTestRun() {
            return nil
        }
        #endif
        guard LaunchAgentWriter.isValidLabel(label) else { return nil }
        let result = JamfCLIInstaller.runProcessSync(
            executable: URL(fileURLWithPath: "/bin/launchctl"),
            arguments: [verb, "\(domain)/\(getuid())/\(label)"],
            environment: CLIBridge.environmentForJamfCLI(), timeout: 30)
        return result.timedOut || result.exitCode < 0 ? nil : result.exitCode
    }
}
