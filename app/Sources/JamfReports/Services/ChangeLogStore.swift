import Foundation

/// One day of one source: what `ChangeLogEdits.replaceDays` clears before new lines go in.
struct DayKey: Hashable, Sendable {
    var day: String
    var source: DeviceSource
}

/// `mark.json`: whose log this is, and the two local days that throttle work. An absent day
/// decodes as never, so adding one keeps schema 1.
struct ChangeLogMark: Codable, Sendable, Equatable {
    static let currentSchema = 1

    var schema = ChangeLogMark.currentSchema
    var workspace: String
    var dataDir: String
    var scanDay: String?
    var retryDay: String?
}

/// Everything one pass changes in the log, applied by `ChangeLogStore.apply` in one write per
/// month. A source with no `keep` entry has no departure removal, and a source with no
/// `horizon` entry has no pruning.
struct ChangeLogEdits: Sendable {
    /// New lines by local day, `yyyy-MM-dd`.
    var add: [String: [ChangeLogLine]] = [:]
    /// Days whose lines (all three kinds) are removed before `add` goes in.
    var replaceDays: Set<DayKey> = []
    /// Per source, the keys that stay. A `chg` or `seen` line whose key is outside the set and
    /// whose kind (the part before the first `:`) is in `keepKinds` is dropped.
    var keep: [DeviceSource: Set<String>] = [:]
    var keepKinds: [DeviceSource: Set<String>] = [:]
    /// Rewrites every existing month, so `keep` reaches months no other edit names (the
    /// whole-log removal scan). Without it `keep` applies only to the months being written.
    var scanAllMonths = false
    /// Per source, older key to newer key: a Mac that changed from an `id:` to a `udid:` key.
    var rekey: [DeviceSource: [String: String]] = [:]
    /// Per source, the oldest day still kept; an earlier line of that source is dropped.
    var horizon: [DeviceSource: String] = [:]
}

enum ChangeLogStoreError: Error, LocalizedError, Equatable {
    /// The `change-log` folder or the workspace's folder in it is a link or not a folder.
    case refused(String)
    case unreadable(month: String, SnapshotReadFailure)
    /// The month would be larger than the reader takes, so the log could never be read again.
    case tooLarge(month: String)
    case badDay(String)
    /// The log folder could not be listed, or its mark could not be read (an I/O error, not an
    /// absent or foreign mark).
    case folder(SnapshotReadFailure)
    /// The workspace's folder was removed while a pass ran; nothing was written.
    case workspaceGone

    var errorDescription: String? {
        switch self {
        case .workspaceGone: "change log: the workspace folder is gone, so nothing more was written"
        case .refused(let name): "change log: \(name) is not a plain folder, so it was not used"
        case .unreadable(let month, let failure):
            "change log: month \(month) could not be read (\(failure.text))"
        case .tooLarge(let month):
            "change log: month \(month) would be larger than the app reads, so its new lines were "
                + "not saved; the old file is kept"
        case .badDay(let day): "change log: \"\(day)\" is not a yyyy-MM-dd day"
        case .folder(let failure):
            "change log: the folder or its mark could not be read (\(failure.text))"
        }
    }
}

/// The per-Mac change log of one workspace: `change-log/<PerMacStoreKey>/` in the app's
/// Application Support folder, a `mark.json` and one `yyyy-MM.jsonl` per month. Folders are
/// 0700 and files 0600, nothing is read or written through a link, and every write goes
/// through `apply` or `write(_:)`. The log is an index the kept snapshots rebuild, so a line
/// this build cannot read is dropped when its month is rewritten.
struct ChangeLogStore: Sendable {
    let dataDir: URL
    let workspace: String
    let root: URL
    /// The read limit of one month file; a test lowers it.
    let monthLimit: Int

    init(
        dataDir: URL, workspace: String, root: URL = AppSupport.directory(),
        monthLimit: Int = BoundedFile.inventoryLimit
    ) {
        self.dataDir = dataDir
        self.workspace = workspace
        self.root = root
        self.monthLimit = monthLimit
    }

    private enum Entry { case missing, folder, other }

    private static func entry(_ url: URL) -> Entry {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return errno == ENOENT ? .missing : .other }
        return (info.st_mode & S_IFMT) == S_IFDIR ? .folder : .other
    }

    private static func logFolder(_ root: URL) -> URL {
        root.appendingPathComponent("change-log", isDirectory: true)
    }

    private var logFolder: URL { Self.logFolder(root) }

    private var folder: URL {
        logFolder.appendingPathComponent(PerMacStoreKey.forDataDir(dataDir), isDirectory: true)
    }

    /// Both folders exist and are plain folders, not links.
    private var isUsable: Bool { Self.entry(logFolder) == .folder && Self.entry(folder) == .folder }

    private static func isMonth(_ text: String) -> Bool {
        let parts = Array(text.utf8)
        return parts.count == 7 && parts[4] == UInt8(ascii: "-")
            && parts.enumerated().allSatisfy { $0.offset == 4 || (48...57).contains($0.element) }
    }

    private static func isDay(_ text: String) -> Bool {
        let parts = Array(text.utf8)
        return parts.count == 10 && parts[7] == UInt8(ascii: "-") && isMonth(String(text.prefix(7)))
            && (48...57).contains(parts[8]) && (48...57).contains(parts[9])
    }

    private func monthURL(_ month: String) -> URL {
        folder.appendingPathComponent("\(month).jsonl")
    }

    // MARK: - Reading

    /// The months with a file, newest first. A log with no folder has none; a folder that is a
    /// link or not a folder, or one that cannot be listed, is a failure, never empty.
    func months() -> Result<[String], SnapshotReadFailure> {
        let log = Self.entry(logFolder), key = Self.entry(folder)
        guard log != .other, key != .other else { return .failure(SnapshotReadFailure(.readError)) }
        guard log == .folder, key == .folder else { return .success([]) }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch {
            return .failure(SnapshotReadFailure(error, file: folder))
        }
        return .success(names.compactMap { name -> String? in
            guard name.hasSuffix(".jsonl") else { return nil }
            let month = String(name.dropLast(6))
            return Self.isMonth(month) ? month : nil
        }.sorted(by: >))
    }

    /// A month's lines and how many non-blank lines were skipped. A month with no file has no
    /// lines; a link, a file over `monthLimit` or a read error is a failure, never empty.
    func lines(month: String)
        -> Result<(lines: [ChangeLogLine], skipped: Int), SnapshotReadFailure> {
        guard Self.isMonth(month), Self.entry(logFolder) != .other, Self.entry(folder) != .other
        else { return .failure(SnapshotReadFailure(.readError)) }
        return readMonth(monthURL(month))
    }

    private func readMonth(_ url: URL)
        -> Result<(lines: [ChangeLogLine], skipped: Int), SnapshotReadFailure> {
        do {
            let data = try BoundedFile.read(url, limit: monthLimit, followSymlinks: false)
            return .success(ChangeLogLine.decode(file: data))
        } catch BoundedFile.Failure.unreadable(ENOENT) {
            return .success(([], 0))
        } catch {
            return .failure(SnapshotReadFailure(error, file: url))
        }
    }

    // MARK: - The mark

    /// `missing` is no mark, or a file that is not a schema-1 mark: a mark holds only the
    /// workspace's identity and two throttle days, so the next write replaces it. `unreadable`
    /// is an I/O error, which says nothing about the file and removes nothing.
    private enum MarkRead {
        case missing, unknownSchema, unreadable(SnapshotReadFailure), valid(ChangeLogMark)
    }

    private static func readMark(in folder: URL) -> MarkRead {
        let url = folder.appendingPathComponent("mark.json")
        let data: Data
        do {
            data = try BoundedFile.read(
                url, limit: BoundedFile.documentLimit, followSymlinks: false)
        } catch BoundedFile.Failure.unreadable(ENOENT) {
            return .missing
        } catch {
            return .unreadable(SnapshotReadFailure(error, file: url))
        }
        struct Schema: Decodable { var schema: Int }
        let decoder = JSONDecoder()
        if let found = try? decoder.decode(Schema.self, from: data),
           found.schema != ChangeLogMark.currentSchema { return .unknownSchema }
        return (try? decoder.decode(ChangeLogMark.self, from: data)).map(MarkRead.valid) ?? .missing
    }

    /// The workspace's mark; nil when there is none, it is of another schema or it could not be
    /// read. Reading never removes anything: `prepare` clears a folder of an unknown schema.
    var mark: ChangeLogMark? {
        guard isUsable else { return nil }
        switch Self.readMark(in: folder) {
        case .valid(let mark): return mark
        case .missing, .unknownSchema: return nil
        case .unreadable(let failure):
            AppLogger.event(.collect, .error,
                "change log: the mark could not be read (\(failure.text))")
            return nil
        }
    }

    func write(_ mark: ChangeLogMark) throws {
        try ensureFolders()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try AtomicInstall.write(
            try encoder.encode(mark), to: folder.appendingPathComponent("mark.json"),
            mode: 0o600, sweeping: nil)
    }

    // MARK: - Writing

    private func ensureFolder(_ url: URL, name: String) throws {
        if case .other = Self.entry(url) { throw ChangeLogStoreError.refused(name) }
        // The re-mode goes through a descriptor opened without following a link, so one that
        // takes the name after the look above is refused, not followed.
        try WorkspacePaths.makeOwnerOnlyFolder(url)
    }

    private func ensureFolders() throws {
        try ensureFolder(logFolder, name: "change-log")
        // Excluded on every write: the log is an index the snapshots rebuild, so a backup of
        // it is only size (URLResourceValues.isExcludedFromBackup).
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = logFolder
        try excluded.setResourceValues(values)
        try ensureFolder(folder, name: "the workspace's folder")
    }

    /// The folders and a mark exist. A folder whose mark is of an unknown schema is removed
    /// first and rebuilt from the kept snapshots; a mark that cannot be read stops the write.
    private func prepare() throws {
        if isUsable {
            switch Self.readMark(in: folder) {
            case .unknownSchema: try FileManager.default.removeItem(at: folder)
            case .unreadable(let failure): throw ChangeLogStoreError.folder(failure)
            case .missing, .valid: break
            }
        }
        try ensureFolders()
        if mark == nil {
            try write(ChangeLogMark(
                workspace: workspace, dataDir: PerMacStoreKey.resolvedPath(dataDir)))
        }
    }

    /// The one write path for month files. A month whose lines did not change is not written, and
    /// one left with no line is removed. Every month is judged before any is written, so an apply
    /// that throws for one that cannot be read or would grow past the limit changes none.
    /// Returns the months written or removed.
    @discardableResult
    func apply(_ edits: ChangeLogEdits) throws -> [String] {
        let added = try Self.addedByMonth(edits)
        let replaced = try Set(edits.replaceDays.map { try Self.month(ofDay: $0.day) })
        let existing: [String]
        switch months() {
        case .success(let found): existing = found
        case .failure(let failure): throw ChangeLogStoreError.folder(failure)
        }
        var touched = Set(added.keys).union(replaced)
        // A rekey can reach any month, and a horizon every month up to its own.
        if edits.scanAllMonths { touched.formUnion(existing) }
        if edits.rekey.values.contains(where: { !$0.isEmpty }) { touched.formUnion(existing) }
        if let cut = edits.horizon.values.max() {
            touched.formUnion(existing.filter { $0 <= String(cut.prefix(7)) })
        }
        guard !touched.isEmpty else { return [] }
        try prepare()
        /// The month's new bytes: nil when nothing changed, empty when no line is left.
        func edited(_ month: String) throws -> Data? {
            let old: [ChangeLogLine]
            switch readMonth(monthURL(month)) {
            case .success(let read): old = read.lines
            case .failure(let failure):
                throw ChangeLogStoreError.unreadable(month: month, failure)
            }
            let new = Self.edited(old, edits, adding: added[month] ?? [])
            guard new != old else { return nil }
            let body = new.map { $0.jsonLine() + Data([UInt8(ascii: "\n")]) }
                .reduce(into: Data()) { $0.append($1) }
            guard body.count <= monthLimit else { throw ChangeLogStoreError.tooLarge(month: month) }
            return body
        }
        var changed = touched.sorted()
        // Read again below, not held: a new key can touch every month of a large fleet.
        if changed.count > 1 { changed = try changed.filter { try edited($0) != nil } }
        var written: [String] = []
        for month in changed {
            guard let body = try edited(month) else { continue }
            if body.isEmpty {
                try FileManager.default.removeItem(at: monthURL(month))
            } else {
                try AtomicInstall.write(body, to: monthURL(month), mode: 0o600, sweeping: nil)
            }
            written.append(month)
        }
        return written
    }

    private static func month(ofDay day: String) throws -> String {
        guard isDay(day) else { throw ChangeLogStoreError.badDay(day) }
        return String(day.prefix(7))
    }

    private static func addedByMonth(_ edits: ChangeLogEdits) throws -> [String: [ChangeLogLine]] {
        var byMonth: [String: [ChangeLogLine]] = [:]
        for (day, lines) in edits.add.sorted(by: { $0.key < $1.key }) {
            byMonth[try month(ofDay: day), default: []] += lines
        }
        return byMonth
    }

    /// One month's lines after the edits: rekey, replaced days, new lines, then the keep and
    /// horizon filters over the result.
    private static func edited(
        _ old: [ChangeLogLine], _ edits: ChangeLogEdits, adding: [ChangeLogLine]
    ) -> [ChangeLogLine] {
        let replaced = edits.replaceDays
        var lines = old.compactMap { line -> ChangeLogLine? in
            guard !replaced.contains(DayKey(day: line.day, source: line.source)) else { return nil }
            return line.rekeyed(edits.rekey[line.source])
        }
        lines += adding
        return lines.filter { line in
            if let cut = edits.horizon[line.source], line.day < cut { return false }
            guard let key = line.key, let stay = edits.keep[line.source],
                  let kinds = edits.keepKinds[line.source] else { return true }
            return stay.contains(key) || !kinds.contains(String(key.prefix { $0 != ":" }))
        }
    }

    // MARK: - Removal

    /// Removes the workspace's log folder. A log that is not there is not an error.
    static func removeWorkspace(
        dataDir: URL, root: URL = AppSupport.directory()
    ) throws {
        guard Self.entry(logFolder(root)) == .folder else { return }
        let folder = logFolder(root)
            .appendingPathComponent(PerMacStoreKey.forDataDir(dataDir), isDirectory: true)
        guard entry(folder) != .missing else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// Removes every other log folder whose mark names `workspace` but another data folder:
    /// the workspace's data folder moved, and its old log is of no use.
    static func removeMoved(
        workspace: String, keeping dataDir: URL, root: URL = AppSupport.directory()
    ) throws {
        let parent = logFolder(root)
        guard entry(parent) == .folder else { return }
        let current = PerMacStoreKey.forDataDir(dataDir)
        let names = try FileManager.default.contentsOfDirectory(atPath: parent.path)
        for name in names where name != current {
            let folder = parent.appendingPathComponent(name, isDirectory: true)
            guard entry(folder) == .folder,
                  case .valid(let mark) = readMark(in: folder), mark.workspace == workspace
            else { continue }
            try FileManager.default.removeItem(at: folder)
        }
    }
}

extension ChangeLogLine {
    fileprivate var day: String {
        switch self {
        case .day(let line): line.d
        case .change(let line): line.d
        case .seen(let line): line.d
        }
    }

    fileprivate var source: DeviceSource {
        switch self {
        case .day(let line): line.s
        case .change(let line): line.s
        case .seen(let line): line.s
        }
    }

    /// The device key of a `chg` or `seen` line; a `day` line has none.
    fileprivate var key: String? {
        switch self {
        case .day: nil
        case .change(let line): line.k
        case .seen(let line): line.k
        }
    }

    fileprivate func rekeyed(_ map: [String: String]?) -> ChangeLogLine {
        guard let map, let key, let newer = map[key] else { return self }
        switch self {
        case .day: return self
        case .change(var line):
            line.k = newer
            return .change(line)
        case .seen(var line):
            line.k = newer
            return .seen(line)
        }
    }
}
