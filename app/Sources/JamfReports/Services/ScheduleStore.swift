import Foundation

/// One hand-built schedule as persisted. Managed schedules are never stored —
/// they are derived from `AutomationPolicy` on every tick.
struct ScheduleRecord: Codable, Sendable, Equatable {
    var label: String
    var name: String
    /// The owning workspace ID; "" when `allWorkspaces`. The JSON keys stay `profile`,
    /// `allProfiles` and `excludedProfiles`, so a file written before 2.12 decodes to the same
    /// values and an older build still reads one written now.
    var workspace: String
    var allWorkspaces: Bool
    var excludedWorkspaces: [String]
    /// `Schedule.RunMode.rawValue`. Stored as a string so an unknown future
    /// mode decodes and is skipped rather than failing the whole file.
    var mode: String
    /// `CollectionTier.rawValue`s, sorted; nil = mode default.
    var tiers: [String]?
    /// Cadence string in the `LaunchAgentWriter.calendarIntervals(for:)` form.
    var schedule: String
    var enabled: Bool

    init?(schedule: Schedule) {
        guard let label = LaunchAgentWriter.label(for: schedule),
              !ManagedAutomation.owns(label) else { return nil }
        self.label = label
        self.name = schedule.name
        self.allWorkspaces = schedule.isMulti
        self.workspace = schedule.isMulti ? "" : schedule.profile
        self.excludedWorkspaces = schedule.excludedProfiles ?? []
        self.mode = schedule.mode.rawValue
        self.tiers = schedule.tiers.map { $0.map(\.rawValue).sorted() }
        self.schedule = schedule.schedule
        self.enabled = schedule.enabled
    }

    enum CodingKeys: String, CodingKey {
        case label, name, mode, tiers, schedule, enabled
        case workspace = "profile"
        case allWorkspaces = "allProfiles"
        case excludedWorkspaces = "excludedProfiles"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decode(String.self, forKey: .label)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? label
        workspace = try c.decodeIfPresent(String.self, forKey: .workspace) ?? ""
        allWorkspaces = try c.decodeIfPresent(Bool.self, forKey: .allWorkspaces) ?? false
        excludedWorkspaces =
            try c.decodeIfPresent([String].self, forKey: .excludedWorkspaces) ?? []
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
            ?? Schedule.RunMode.jamfCLIOnly.rawValue
        tiers = try c.decodeIfPresent([String].self, forKey: .tiers)
        schedule = try c.decodeIfPresent(String.self, forKey: .schedule) ?? "Daily 06:00"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    func toSchedule() -> Schedule {
        let runMode = Schedule.RunMode(stored: mode) ?? .jamfCLIOnly
        let tierSet: Set<CollectionTier>? = tiers.map {
            Set($0.compactMap(CollectionTier.init(rawValue:)))
        }
        return Schedule(
            name: name,
            profile: workspace,
            schedule: schedule,
            cadence: "custom",
            mode: runMode,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: enabled,
            launchAgentLabel: label,
            multiTarget: allWorkspaces ? MultiTarget(scope: .all, sequential: true) : nil,
            tiers: tierSet,
            excludedProfiles: allWorkspaces ? excludedWorkspaces : nil,
            retiredCSVAssisted: mode == Schedule.RunMode.retiredCSVAssistedRaw
        )
    }
}

/// JSON file of `ScheduleRecord`s. Writes are atomic and 0o600. `upsert` and `remove` re-read the
/// file just before they write, so a stale copy does not replace a newer file; they take no lock,
/// so two processes writing at the same moment (the app and `schedules add`) can lose a record.
///
/// A file that is there and cannot be read is not an empty store. What acts on "nothing is
/// scheduled" (unregistering the background item, a write that would replace the file, a merge
/// plan, the tick's list) goes through `read()`, which throws; `loadOrEmpty()` is for what a
/// screen shows.
struct ScheduleStore: Sendable {
    /// A schedule is a few hundred bytes; this is far past any file a person wrote.
    static let readLimit = 4 * 1024 * 1024

    struct ReadFailure: LocalizedError, Equatable {
        enum Cause: Equatable { case unreadable, undecodable }
        /// Why the bytes could not be had; nil when they were, and are not schedule data.
        let failure: BoundedFile.Failure?
        /// The bytes that were judged not to be schedule data, held from the read so a save copies
        /// what was judged, not whatever the path holds later. nil when they were not had.
        var bytes: Data? = nil

        var cause: Cause { failure == nil ? .undecodable : .unreadable }

        /// Fixed English words for a log line, a run record or the terminal: never the path or
        /// the system's own message.
        var reason: String { failure?.refusalReason ?? "it is not valid schedule data" }

        /// What a screen shows, in the app's language: the reason and what to do. The CLI prints
        /// it through `englishDescription`, so it reads the same there in English.
        var errorDescription: String? {
            let text: String
            switch failure {
            case .notRegular?: text = L("schedules.json is not a regular file, so it was not read.")
            case .tooLarge?:
                text = L("schedules.json is larger than the app reads, so it was not read.")
            case .unreadable(let code)? where code == ELOOP || code == EMLINK:
                text = L("schedules.json is a link, or has another hard link, so it was not read.")
            case .unreadable?: text = L("schedules.json could not be opened, so it was not read.")
            case nil: text = L("schedules.json is not valid schedule data, so it was not read.")
            }
            let repair = L("Restore a copy of the file.")
            return L("\(text) \(repair)")
        }
    }

    /// The reader refuses a file past `readLimit`, so a write past it would leave a list the app
    /// then calls unreadable and every hand-built schedule would stop.
    enum WriteFailure: LocalizedError, Equatable {
        case tooLarge
        /// The invalid file could not be copied aside, so the list was not replaced.
        case copyFailed

        var errorDescription: String? {
            switch self {
            case .tooLarge:
                L("""
                    The schedule list is larger than the app reads, so it was not saved. \
                    Remove schedules you do not use.
                    """)
            case .copyFailed:
                L("""
                    schedules.json is not valid schedule data and a copy of it could not be made, \
                    so it was not replaced. Check the free space and the folder permissions, \
                    then try again.
                    """)
            }
        }
    }

    static var defaultURL: URL { AppSupport.directory().appendingPathComponent("schedules.json") }
    let url: URL
    /// How the encoded list reaches the file: a test replaces it to fail a save the way a full
    /// disk does, after everything before the write has happened.
    let writeData: @Sendable (Data, URL) throws -> Void

    init(
        url: URL = ScheduleStore.defaultURL,
        writeData: @escaping @Sendable (Data, URL) throws -> Void = ScheduleStore.writeAtomically
    ) {
        self.url = url
        self.writeData = writeData
    }

    static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    /// `[]` only when there is no file. Never changes the file: a copy aside is for a writer.
    func read() throws -> [ScheduleRecord] {
        let data: Data
        do {
            data = try BoundedFile.read(url, limit: Self.readLimit)
        } catch BoundedFile.Failure.unreadable(ENOENT) {
            return []
        } catch let failure as BoundedFile.Failure {
            throw ReadFailure(failure: failure)
        }
        do {
            return try JSONDecoder().decode([ScheduleRecord].self, from: data)
        } catch {
            throw ReadFailure(failure: nil, bytes: data)
        }
    }

    /// `read()` with the failure logged, nil when it fails: for a caller that goes on without
    /// an answer and must not mistake it for an empty store.
    func readLogged() -> [ScheduleRecord]? {
        let read = loadWithReason()
        return read.unreadable == nil ? read.records : nil
    }

    /// What a screen lists, and why when the file cannot be read (in the app's language): no
    /// records is then "unknown", which the screen says instead of counting zero. The failure is
    /// logged. Not for a decision.
    func loadWithReason() -> (records: [ScheduleRecord], unreadable: String?) {
        do {
            return (try read(), nil)
        } catch {
            AppLogger.schedule.error("\(error.englishDescription, privacy: .private)")
            return ([], error.localizedDescription)
        }
    }

    /// What a screen shows. Not for a decision: an unreadable store lists nothing here.
    func loadOrEmpty() -> [ScheduleRecord] { readLogged() ?? [] }

    /// What a write starts from. A file that reads but is not valid schedule data starts the
    /// write from an empty list, and `invalid` holds why: `commit` copies that file aside once
    /// the new list is known to be savable. One that cannot be read throws, since a save never
    /// replaces a file nobody saw. Changes nothing on disk.
    func readForUpdate() throws -> (records: [ScheduleRecord], invalid: ReadFailure?) {
        do {
            return (try read(), nil)
        } catch let failure as ReadFailure {
            if failure.cause == .undecodable { return ([], failure) }
            // The reason is fixed words with no path, so it is safe to show in the log.
            AppLogger.schedule.error(
                "schedule write refused: \(failure.reason, privacy: .public)")
            throw failure
        }
    }

    func save(_ records: [ScheduleRecord]) throws { _ = try commit(records, replacing: nil) }

    /// Writes `records`. Every check that can refuse them (the encoding, the size against
    /// `readLimit`) runs before anything is touched. A file that is not valid schedule data is
    /// then COPIED to `schedules.json.broken-<stamp>`, never moved: a save that fails leaves the
    /// old file where it was, and the list still reads as unknown, which keeps the background
    /// item. A failed write removes the copy while the file still holds what it copied, so a
    /// failure leaves nothing behind; a copy that cannot be made refuses the write. Once the list
    /// is written the save has happened: a permissions step that fails after it is logged, since
    /// "could not save" would be untrue and the copy is then the only record of the old file.
    /// Returns the copy, for the caller to tell the user.
    private func commit(
        _ records: [ScheduleRecord], replacing invalid: ReadFailure?
    ) throws -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(records)
        guard data.count <= Self.readLimit else { throw WriteFailure.tooLarge }
        let copy = try invalid.map { try copyAside($0) }
        do {
            try writeData(data, url)
        } catch {
            // The copy goes only while the file still holds what it copied: a write that
            // replaced the file before it failed leaves the copy as the only record of it.
            if let copy, FileManager.default.contentsEqual(atPath: url.path, andPath: copy.path) {
                try? FileManager.default.removeItem(at: copy)
            }
            AppLogger.schedule.error(
                "schedule write failed: \(error.englishDescription, privacy: .private)")
            throw error
        }
        if let copy {
            AppLogger.schedule.error(
                """
                schedules.json is not valid schedule data — copied to \
                \(copy.lastPathComponent, privacy: .private)
                """
            )
        }
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            AppLogger.schedule.error(
                """
                schedules.json was saved; its permissions could not be set: \
                \(error.englishDescription, privacy: .private)
                """)
        }
        return copy
    }

    /// A copy that cannot be made refuses the write: the file is the operator's only copy of the
    /// list. The copy holds the bytes the read judged and goes in through
    /// `AtomicInstall.write(exclusive:)`, which never replaces an entry at the name: one that is
    /// taken, by a second copy in the same second or by another writer, makes the next number
    /// try. Nothing already at a copy name is ever removed, and a failed write of the copy
    /// leaves no partial file.
    private func copyAside(_ invalid: ReadFailure) throws -> URL {
        let stamp = ScheduledRunRecorder.timestamp(from: Date())
        guard let bytes = invalid.bytes else {
            AppLogger.schedule.error("schedule write refused: the invalid bytes were not held")
            throw WriteFailure.copyFailed
        }
        for number in 1...Self.copyNameLimit {
            let copy = url.appendingPathExtension(
                number == 1 ? "broken-\(stamp)" : "broken-\(stamp)-\(number)")
            do {
                try AtomicInstall.write(bytes, to: copy, mode: 0o600, exclusive: true)
                return copy
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch {
                AppLogger.schedule.error(
                    """
                    schedule write refused: the invalid schedules.json could not be copied \
                    aside: \(error.englishDescription, privacy: .private)
                    """)
                throw WriteFailure.copyFailed
            }
        }
        AppLogger.schedule.error("schedule write refused: no free name for the copy aside")
        throw WriteFailure.copyFailed
    }

    /// Names tried for one copy, `broken-<stamp>` then `-2`, `-3` and so on.
    private static let copyNameLimit = 100

    /// Writes `record`. The result is the copy of an invalid file the write made (see
    /// `commit`): a caller that talks to the user says so with `setAsideNotice`. The compiler
    /// warns on a dropped result, and `ScheduleStoreReadScanTests` fails on a bare call in
    /// `Sources`.
    func upsert(_ record: ScheduleRecord) throws -> URL? {
        let start = try readForUpdate()
        var records = start.records.filter { $0.label != record.label }
        records.append(record)
        return try commit(records.sorted { $0.label < $1.label }, replacing: start.invalid)
    }

    /// Removes `label`; the result is as for `upsert`.
    func remove(label: String) throws -> URL? {
        let start = try readForUpdate()
        return try commit(start.records.filter { $0.label != label }, replacing: start.invalid)
    }

    /// What a write that copied the file aside tells the user. The name carries no folder.
    static func setAsideNotice(_ aside: URL) -> String {
        L("""
            The schedule list was not valid data, so it was kept as \(aside.lastPathComponent) \
            and a new list was started.
            """)
    }
}

extension ScheduleStore {
    /// Records naming `from` name `to`; exclusions merge through `mergingExclusion`.
    /// Labels are never changed, so tick state and status files stay linked.
    /// `keepTargetIn` holds the labels whose list excluded both when the merge was planned.
    func retarget(from: String, to: String, keepTargetIn: Set<String>) throws {
        let records = try read()
        let next = records.map { record in
            var record = record
            if record.workspace == from { record.workspace = to }
            record.excludedWorkspaces = record.excludedWorkspaces.mergingExclusion(
                from, into: to, keepTarget: keepTargetIn.contains(record.label))
            return record
        }
        if next != records { try save(next) }
    }
}
