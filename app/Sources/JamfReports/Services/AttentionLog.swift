import Foundation
import os

/// The attention items one run raises and clears (2.11), kept in status files so the app can
/// point an admin at them. Bound to the running task (`current`), so an emit site deep in the
/// engine records through `raise`/`clear` beside its `[warn]` line with no recorder of its own.
///
/// A commit merges the run's changes into the workspace's open set (the `attention` array of the
/// status file in `automation/` written last, by `attention_at`) and writes the result into the
/// run's own status file, else into the app record (`WorkspaceStore.appCollectRunLabel`'s).
/// It never creates `automation/`, so a workspace a run refused before recording is not written.
final class AttentionLog: Sendable {
    @TaskLocal static var current: AttentionLog?

    /// The run's own status file and the name of its Run History log.
    struct Record: Sendable {
        let statusURL: URL
        let runLog: String?
    }

    private struct State: Sendable {
        var changes: [AttentionCode: AttentionChange] = [:]
        /// The names beside a raised message (`AttentionItem.kinds`).
        var kinds: [AttentionCode: [String]] = [:]
        var record: Record?
        var unusable: [AttentionCode: Set<String>] = [:]
        /// The kinds a report of this run read and could use, or looked for and found none of.
        var readable: Set<String> = []
    }

    let profile: String
    /// Without a record of its own, commit into the app record; false for a scheduled run,
    /// which records only once its recorder exists.
    let usesAppRecord: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(profile: String, usesAppRecord: Bool) {
        self.profile = profile
        self.usesAppRecord = usesAppRecord
    }

    var changes: [AttentionCode: AttentionChange] { state.withLock { $0.changes } }

    /// Commit into this run's status file, naming its log for Run History.
    func record(into statusURL: URL, runLog: String?) {
        state.withLock { $0.record = Record(statusURL: statusURL, runLog: runLog) }
    }

    /// An empty log that commits where this one does, for what a run learns after it ended.
    func following() -> AttentionLog {
        let next = AttentionLog(profile: profile, usesAppRecord: usesAppRecord)
        if let record = state.withLock({ $0.record }) {
            next.record(into: record.statusURL, runLog: record.runLog)
        }
        return next
    }

    /// Records `code` for the current run, beside its `[warn]` line. A no-op outside a run.
    static func raise(_ code: AttentionCode, _ message: String, kinds: [String]? = nil) {
        guard let log = current else { return }
        let clean = AttentionItem.sanitized(message, profile: log.profile)
        log.state.withLock {
            $0.changes[code] = .raised(clean)
            $0.kinds[code] = kinds
        }
    }

    /// `raise` for a message the app wrote itself, a literal or a constant that is one
    /// (`AttentionFixedMessageScanTests`): it has no name to hide, so it reads in full even when
    /// the names could not be gathered, which is often what it says.
    static func raise(_ code: AttentionCode, fixed message: String) {
        guard let log = current else { return }
        let capped = String(message.prefix(AttentionItem.maxMessageLength))
        log.state.withLock { $0.changes[code] = .raised(capped) }
    }

    /// A scheduled run whose recorder could not open its log has no status file of its own, so the
    /// item goes into the one its label names (when `automation/` exists and the label is one
    /// this app wrote); the next run that records clears it.
    static func raiseRunLogNotWritten(workspace: URL, label: String) {
        guard LaunchAgentWriter.isValidLabel(label),
              let folder = existingAutomationFolder(in: workspace) else { return }
        current?.record(into: folder.appendingPathComponent("\(label)_status.json"), runLog: nil)
        raise(.runLogNotWritten, fixed: LK("This run could not write its run log."))
    }

    /// The check behind `codes` ran and passed.
    static func clear(_ codes: AttentionCode...) {
        guard let log = current else { return }
        log.state.withLock { state in
            for code in codes { state.changes[code] = .cleared }
        }
    }

    /// `code`'s open item as the current run would leave it; nil with none.
    static func openItem(_ code: AttentionCode) -> (message: String, kinds: [String]?)? {
        guard let log = current else { return nil }
        let (change, kinds) = log.state.withLock { ($0.changes[code], $0.kinds[code]) }
        switch change {
        case .raised(let text): return (text, kinds)
        case .cleared: return nil
        case nil:
            return openItems(profile: log.profile, code: code).first
                .map { ($0.message, $0.kinds) }
        }
    }

    /// A report's loader read `kinds` (one snapshot's spellings) and could use it, or found no
    /// file of it. One that does not say so leaves the kind's item open. A no-op outside a run.
    static func noteReadable(_ kinds: [String]) {
        current?.state.withLock { $0.readable.formUnion(kinds.map(BoundedFile.kindName)) }
    }

    /// A reader looked for `kinds` (one snapshot's spellings) under `dataDir` and got no file.
    /// That counts only when the data folder was listed (a missing one, an unmounted share say,
    /// answers nothing) and no folder of theirs is one it could not use.
    static func noteNone(_ kinds: [String], in dataDir: URL) {
        // The data folder itself may be a link, so its target is the one listed.
        let listed = FileManager.snapshotFolderEntries(
            in: dataDir.resolvingSymlinksInPath(), includingPropertiesForKeys: nil) != nil
        let unusable = kinds.contains {
            FileManager.isUnreadableSnapshotFolder(
                dataDir.appendingPathComponent($0, isDirectory: true))
        }
        if listed, !unusable { noteReadable(kinds) }
    }

    static func wasReadable(anyOf names: [String]) -> Bool {
        let wanted = names.map(BoundedFile.kindName)
        return current?.state.withLock { !$0.readable.isDisjoint(with: wanted) } ?? false
    }

    /// The kinds this run could not use, by the item that names them, `kinds` now among them:
    /// a later report of the run may drop a name carried over, never one of these.
    static func unusable(adding kinds: [String], for code: AttentionCode) -> Set<String> {
        guard let log = current else { return Set(kinds) }
        return log.state.withLock { state in
            state.unusable[code, default: []].formUnion(kinds)
            return state.unusable[code] ?? []
        }
    }

    /// Runs `body` with a log for `profile` bound, then commits it. Inside a run already
    /// recording for `profile`, `body` joins that run instead.
    static func recording<T: Sendable>(
        profile: String,
        usesAppRecord: Bool = true,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        if current?.profile == profile { return try await body() }
        let log = AttentionLog(profile: profile, usesAppRecord: usesAppRecord)
        defer { log.commit() }
        return try await $current.withValue(log, operation: body)
    }

    /// Writes this run's changes; nothing when there are none or nowhere to write them.
    func commit(now: Date = Date()) {
        let (changes, kinds, record) = state.withLock { ($0.changes, $0.kinds, $0.record) }
        guard !changes.isEmpty, let workspace = ProfileService.workspaceURL(for: profile),
              let folder = Self.existingAutomationFolder(in: workspace) else { return }
        guard let target = record?.statusURL ?? (usesAppRecord
            ? folder.appendingPathComponent("\(WorkspaceStore.appCollectRunLabel)_status.json")
            : nil) else { return }
        let records = Self.records(inFolder: folder)
        let newest = Self.newest(of: records, now: now)
        let merged = AttentionItem.merging(
            Self.kept(Self.openSet(in: records, now: now), of: profile, now: now), changes,
            kinds: kinds, profile: profile, runLog: record?.runLog, now: now)
        // Stamped after the set it merged, so a peer whose clock runs ahead cannot make this
        // commit read as older and lose it.
        let next = Self.after(newest.map { Self.rank($0.at, now: now) })
        guard Self.write(merged, at: max(now.timeIntervalSince1970, next), into: target),
              records.contains(where: { Self.isAhead($0.at, now: now) }) else { return }
        // A set stamped by a clock that is wrong is in this one now. Left there, it would be the
        // newest again once its day had come, over all that was raised and cleared since. Its
        // file gets the merged set too, so whichever a sync brings first holds all of it.
        let left = records.map(\.at).filter { !Self.isAhead($0, now: now) }.max()
        let real = max(now.timeIntervalSince1970, Self.after(left))
        // The newest last: until then it stands before the older ones ahead. One that cannot be
        // rewritten keeps this commit's stamp after it, and the others get theirs.
        let ahead = records.filter { Self.isAhead($0.at, now: now) && $0.url != target }
            .sorted { $0.at < $1.at }
        let rewritten = ahead.map { Self.write(merged, at: real, into: $0.url, over: $0.at) }
        guard !rewritten.contains(false) else { return }
        Self.write(merged, at: Self.after(real), into: target)
    }

    /// The next stamp after `at`.
    private static func after(_ at: Double?) -> Double { at.map { $0 + 0.001 } ?? 0 }

    /// What a stamp counts for beside others. More than a year ahead it stands behind them all: the
    /// limit moves with the clock, so there is always a later stamp that counts.
    private static func rank(_ at: Double, now: Date) -> Double {
        isPastTheLimit(at, now: now) ? 0 : at
    }

    private static func isPastTheLimit(_ at: Double, now: Date) -> Bool {
        at > now.timeIntervalSince1970 + 366 * 86_400
    }

    private static func isAhead(_ at: Double, now: Date) -> Bool {
        BackupMaintenance.isDatedAhead(Date(timeIntervalSince1970: at), now: now)
    }

    // MARK: - Reading

    /// `profile`'s open items, as the status file that recorded attention last holds them; only
    /// those of `code` when one is given.
    static func openItems(profile: String, code: AttentionCode? = nil) -> [AttentionItem] {
        guard let workspace = ProfileService.workspaceURL(for: profile),
              let folder = existingAutomationFolder(in: workspace) else { return [] }
        let now = Date()
        let items = openSet(in: records(inFolder: folder), now: now)
        // Picked first: cleaning one message reads several files.
        return onePerCode(items.filter { $0.profile == profile && code ?? $0.code == $0.code })
            .map { item in
                var clean = item
                clean.message = AttentionItem.cleaned(item.message, profile: profile)
                // The next commit stores it so, and it ages from then on.
                clean.lastSeen = min(item.lastSeen, now)
                return clean
            }
    }

    private struct StoredRecord {
        let url: URL
        let at: Double
        let items: [AttentionItem]
    }

    private static func newest(of records: [StoredRecord], now: Date) -> StoredRecord? {
        records.max { (rank($0.at, now: now), $0.at) < (rank($1.at, now: now), $1.at) }
    }

    /// The newest set's items, then those of each set past the limit, which stands behind it until
    /// a commit gives it the right date. To a clock years behind every set is past it, and only
    /// the newest counts.
    private static func openSet(in records: [StoredRecord], now: Date) -> [AttentionItem] {
        guard let latest = newest(of: records, now: now) else { return [] }
        guard !isPastTheLimit(latest.at, now: now) else { return latest.items }
        return latest.items
            + records.filter { isPastTheLimit($0.at, now: now) }.flatMap(\.items)
    }

    private static func records(inFolder folder: URL) -> [StoredRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.lastPathComponent.hasSuffix("_status.json") }
            .compactMap(stored(in:))
    }

    /// What a commit carries over from `items`: all of `profile`'s, and of others what a
    /// workspace can have. The file may be another Mac's, so the length is held here too, and a
    /// sighting still to come is one of now.
    private static func kept(
        _ items: [AttentionItem], of profile: String, now: Date
    ) -> [AttentionItem] {
        let own = onePerCode(items.filter { $0.profile == profile })
        let others = onePerCode(items.filter { $0.profile != profile }).prefix(maxOtherItems)
        return (own + others).map { item in
            var item = item
            item.message = String(item.message.prefix(AttentionItem.maxMessageLength))
            item.lastSeen = min(item.lastSeen, now)
            return item
        }
    }

    static let maxOtherItems = 100

    /// A commit writes one item for each workspace and code; of more, the first counts.
    private static func onePerCode(_ items: [AttentionItem]) -> [AttentionItem] {
        var seen = Set<String>()
        return items.filter { seen.insert("\($0.code.rawValue)|\($0.profile)").inserted }
    }

    /// `fields` without a value that a rewrite of the file could not write.
    private static func writable(_ fields: [String: Any]) -> [String: Any] {
        fields.filter { JSONSerialization.isValidJSONObject([$0.key: $0.value]) }
    }

    /// The `attention` keys of the status file at `url`, for a rewrite to carry over.
    static func storedKeys(in url: URL) -> [String: Any] {
        guard let data = try? BoundedFile.read(
                  url, limit: BoundedFile.documentLimit, followSymlinks: false),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return writable(json.filter { [attentionKey, attentionAtKey].contains($0.key) })
    }

    private static let attentionKey = "attention"
    private static let attentionAtKey = "attention_at"

    /// Decodes the attention keys leniently: a file without them is no record, and an item a
    /// newer build wrote with a code this one does not know is left out.
    private struct Stored: Decodable {
        let attention: [Lossy]?
        let attentionAt: Double?

        enum CodingKeys: String, CodingKey {
            case attention
            case attentionAt = "attention_at"
        }
    }

    private struct Lossy: Decodable {
        let item: AttentionItem?
        init(from decoder: any Decoder) throws { item = try? AttentionItem(from: decoder) }
    }

    private static func stored(in url: URL) -> StoredRecord? {
        guard let data = try? BoundedFile.read(
                  url, limit: BoundedFile.documentLimit, followSymlinks: false) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let stored = try? decoder.decode(Stored.self, from: data),
              let at = stored.attentionAt, let items = stored.attention else { return nil }
        // One worked out at each refresh is never written here, whatever a file says.
        return StoredRecord(url: url, at: at, items: items
            .compactMap { $0.item?.clampingCount() }
            .filter { !AttentionDismissals.workedOut.contains($0.code) })
    }

    // MARK: - Writing

    /// Sets the attention keys of `target` and leaves the rest of that run's record as it is.
    /// With `stamp`, only while the file still has it: false once another Mac has written it.
    @discardableResult
    private static func write(
        _ items: [AttentionItem], at: Double, into target: URL, over stamp: Double? = nil
    ) -> Bool {
        var payload: [String: Any] = [
            "label": String(target.lastPathComponent.dropLast("_status.json".count)),
        ]
        if let data = try? BoundedFile.read(
               target, limit: BoundedFile.documentLimit, followSymlinks: false),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            payload = writable(existing)
        }
        // Read as `stamp` was: the two JSON readers differ on a long number.
        if let stamp, stored(in: target)?.at != stamp { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            payload[attentionKey] = try JSONSerialization.jsonObject(
                with: encoder.encode(items))
            payload[attentionAtKey] = at
            // Nobody could read it back, the run's own record with it.
            guard try JSONSerialization.data(withJSONObject: payload).count
                <= BoundedFile.documentLimit else { throw CocoaError(.fileReadTooLarge) }
            try ScheduledRunRecorder.replaceStatusFile(at: target, with: payload)
            return true
        } catch {
            AppLogger.schedule.error(
                """
                AttentionLog: could not write \(target.lastPathComponent, privacy: .private): \
                \(error.englishDescription, privacy: .private)
                """)
            return false
        }
    }

    /// `automation/` when it exists and is not a link; never created here.
    private static func existingAutomationFolder(in workspace: URL) -> URL? {
        guard let folder = try? WorkspacePaths.confinedFolder(["automation"], under: workspace)
        else { return nil }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
            && isDirectory.boolValue ? folder : nil
    }
}
