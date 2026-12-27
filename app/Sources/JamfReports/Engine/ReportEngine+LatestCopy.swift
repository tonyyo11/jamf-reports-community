import Foundation

/// `output.latest_copy`: once a run's files are on disk and sealed, each one is copied into
/// `Latest` in the reports folder under its own name with the run's time stamp removed
/// (`jamf_report_prod_2026-10-04_091500.xlsx` becomes `jamf_report_prod.xlsx`), so a dashboard or
/// script can open one name that never changes while the dated files stay as they are.
/// `sealRun` calls `writeLatestCopy` once after the manifest step, so every generate path (the
/// GUI, a scheduled run, the included CLI, School, the CSV folder) passes through it. Only what
/// the app put in `Latest` is ever replaced there, as its list records, and the copy it replaces
/// is removed. Once `Latest` is open, every step is by name in that folder, never by path.
extension ReportEngine {

    static let latestCopyFailureMarker = "[warn] latest copy not written: "
    static let latestLeftoverMarker = "[warn] old latest copy not removed: "
    /// The list in `Latest` of what the app put there, by name and content.
    static let latestListName = ".jamf-reports-latest.json"

    /// Tests step in between the move aside and the second look, where a peer Mac or a sync
    /// could.
    @TaskLocal static var latestMovedAside: (@Sendable (_ final: URL, _ aside: URL) -> Void)?

    /// `name` without the time stamp that ends its stem, and with `_csv` or the extension kept:
    /// the name `output.timestamp_outputs: false` would have given the file. A name with no stamp
    /// comes back as it was.
    static func latestCopyName(of name: String, profile: String) -> String {
        let stem: String
        let tail: String
        if isCSVFolderName(name) {
            stem = String(name.dropLast(csvFolderSuffix.count))
            tail = csvFolderSuffix
        } else {
            let url = URL(fileURLWithPath: name)
            stem = url.deletingPathExtension().lastPathComponent
            tail = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        }
        // A profile may itself end like a stamp: a name that holds the profile and nothing after
        // it carries none. Told from the name, since some writers stamp even with
        // `output.timestamp_outputs` false.
        let part = ExportNaming.profilePart(profile)
        guard part.isEmpty || ExportNaming.reportNameParts(stem)?.rest != part,
              let stamp = stem.firstMatch(of: #/_\d{4}-\d{2}-\d{2}_\d{6}$/#),
              stamp.range.lowerBound > stem.startIndex else { return name }
        return String(stem[..<stamp.range.lowerBound]) + tail
    }

    /// True for a name the generate steps give a report (`<prefix>_report_<profile>`, a School
    /// report or the inventory CSV), so a file a person named in a save panel is not copied.
    private static func isGeneratedReportName(_ name: String) -> Bool {
        let stem = isCSVFolderName(name)
            ? String(name.dropLast(csvFolderSuffix.count))
            : URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        return ExportNaming.reportNameParts(stem) != nil
    }

    /// Copies the generated files of `artifacts` that sit in the workspace's reports folder into
    /// `Latest` there, each staged beside its old copy and then swapped in (`AtomicInstall`), a
    /// CSV folder as a whole. A copy that cannot be made is one `[warn]` line naming it and never
    /// `[partial]`, as for a CSV folder that was not written: the dated files are on disk and a
    /// retry would not change why. Files written outside the reports folder (an explicit
    /// `--output` elsewhere, a folder chosen on the Generate sheet) are not copied, and one
    /// `[warn]` line says how many.
    static func writeLatestCopy(
        artifacts: [URL], config: ReportConfig?, profile: String,
        now: Date, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        guard config?.output?.writesLatestCopy == true, !artifacts.isEmpty else { return }
        // The run already warned if `output_dir` was refused; the folder it fell back to is used.
        guard let reports = WorkspacePaths.reportsDir(for: profile, onLine: nil) else {
            warnLatest("the workspace has no reports folder", onLine: onLine)
            return
        }
        let here = reports.standardizedFileURL.path
        let beside = artifacts.filter {
            $0.deletingLastPathComponent().standardizedFileURL.path == here
        }
        if beside.count < artifacts.count {
            warnLatest(
                "\(artifacts.count - beside.count) file(s) of this run were written outside the "
                    + "reports folder and are not copied", onLine: onLine)
        }
        let named = beside
            .map { (source: $0, name: latestCopyName(of: $0.lastPathComponent, profile: profile)) }
            .filter { isGeneratedReportName($0.name) }
        guard !named.isEmpty else { return }
        let latest: URL
        let folder: Int32
        do {
            let place = reports.appendingPathComponent(
                WorkspacePaths.latestFolderName, isDirectory: true)
            (latest, folder) = try ReportWriteFailure.naming(place) {
                try openLatest(in: reports, profile: profile)
            }
        } catch {
            let why = error is WorkspacePaths.PathError
                ? "\(WorkspacePaths.latestFolderName) is not used: "
                    + WorkspacePaths.refusal(of: error)
                : error.englishDescription
            warnLatest(why, onLine: onLine)
            return
        }
        defer { close(folder) }
        AtomicInstall.removeStaleStaging(inFolder: folder, now: now, scope: .workspace)
        // A list that is there and cannot be read fails each name that needs it, with the cause:
        // nothing in `Latest` is then replaced.
        let listed = Result { try readList(folder) }
            .mapError { LatestCopyError.listUnreadable($0.englishDescription) as any Error }
        let written = named.filter { item in
            do {
                let added = try installLatest(
                    item.source, as: item.name, in: latest, folder: folder, root: reports,
                    listed: listed, onLine: onLine)
                // Saved as each copy lands, so a run stopped here leaves the earlier ones listed.
                record(added, in: folder, onLine: onLine)
                return true
            } catch {
                warnLatest("\(item.name): \(error.englishDescription)", onLine: onLine)
                return false
            }
        }.count
        if written > 0 {
            onLine?(.init(timestamp: Date(), level: .ok,
                          text: "[ok] latest copy written: \(written) of \(named.count) files and "
                              + "folders in \(WorkspacePaths.latestFolderName)"))
        }
    }

    private static func warnLatest(
        _ reason: String, marker: String = latestCopyFailureMarker,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        let message = marker + reason.replacingOccurrences(of: "\n", with: " ")
        AppLogger.report.warning("\(message, privacy: .private)")
        if let onLine {
            onLine(.init(timestamp: Date(), level: .warn, text: message))
        } else {
            print(message)
        }
    }

    /// `Latest` as a real folder this user owns, open as a descriptor every copy is made through.
    /// It is made when absent, owner-only inside the workspace and at the default mode in a shared
    /// `output_dir` (`WorkspacePaths.createFolder`), as the archive folder is. A link is refused
    /// (`O_NOFOLLOW`, and `latestFolder` before it), and so is a folder another user owns or
    /// anyone can write to, since that user could plant links in it. The owner check covers local
    /// accounts only: on a synced or shared volume every peer's entry shows this user's id.
    private static func openLatest(in reports: URL, profile: String) throws -> (URL, Int32) {
        let latest = try WorkspacePaths.latestFolder(in: reports)
        try WorkspacePaths.createFolder(latest, inside: ProfileService.workspaceURL(for: profile))
        let descriptor = open(latest.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IWOTH == 0 else {
            close(descriptor)
            throw LatestCopyError.notYoursOrOpenToAll
        }
        return (latest, descriptor)
    }

    /// One file or CSV folder, staged in `Latest` and put at `name`. Returns the list entries
    /// for what was installed.
    private static func installLatest(
        _ source: URL, as name: String, in latest: URL, folder: Int32, root: URL,
        listed: Result<[String: String], any Error>,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) throws -> [String: String] {
        if isCSVFolderName(source.lastPathComponent) {
            return try installLatestFolder(
                source, as: name, in: latest, folder: folder, root: root, listed: listed,
                onLine: onLine)
        }
        let staged = AtomicInstall.stagedName(for: name)
        // A failed copy removes its own file.
        try BoundedFile.copy(
            from: source, toName: staged, inFolder: folder, inside: root, keepingMode: true)
        let made = stampEntry(staged, in: folder)
        do {
            let hash = try contentHash(staged, in: folder)
            try replaceOurs(
                staged, as: name, in: latest, folder: folder, listed: listed, onLine: onLine)
            return [name: hash]
        } catch {
            // Only the file this run made: another may have taken its name.
            if made != nil, stampEntry(staged, in: folder) == made { unlinkat(folder, staged, 0) }
            throw error
        }
    }

    private static func installLatestFolder(
        _ source: URL, as name: String, in latest: URL, folder: Int32, root: URL,
        listed: Result<[String: String], any Error>,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) throws -> [String: String] {
        // A folder the run wrote holds only CSV files; one that holds more is not copied.
        guard Workbook.holdsOnlyCSVFiles(source) else { throw LatestCopyError.notAFolderOfCSVFiles }
        let staging = AtomicInstall.stagedName(for: name)
        guard mkdirat(folder, staging, 0o700) == 0 else { throw posixFailure() }
        let directory = openFolder(staging, in: folder)
        guard directory >= 0 else {
            let failure = posixFailure()
            unlinkat(folder, staging, AT_REMOVEDIR)
            throw failure
        }
        var installed = false
        defer {
            // Emptied through the descriptor, so only the folder made here is: one put at its
            // name by someone else stays, unless it is empty.
            if !installed {
                for child in childNames(inFolder: directory) ?? [] { unlinkat(directory, child, 0) }
                unlinkat(folder, staging, AT_REMOVEDIR)
            }
            close(directory)
        }
        let copied = try copyCSVFiles(of: source, into: directory, root: root)
        // A staging folder swapped for another before this point is refused.
        var held = stat(), named = stat()
        guard fstat(directory, &held) == 0,
              fstatat(folder, staging, &named, AT_SYMLINK_NOFOLLOW) == 0,
              held.st_ino == named.st_ino, held.st_dev == named.st_dev
        else { throw LatestCopyError.stagingFolderChanged }
        // Only the files copied here are installed and listed; a volume's own `._` files are not
        // the run's.
        guard let there = childNames(inFolder: directory) else {
            throw LatestCopyError.unreadableFolder
        }
        guard Set(there.filter { !isMetadata($0) }) == Set(copied) else {
            throw LatestCopyError.stagingFolderChanged
        }
        var entries: [String: String] = [:]
        for child in copied {
            entries["\(name)/\(child)"] = try contentHash(child, in: directory)
        }
        try replaceOurs(
            staging, as: name, in: latest, folder: folder, listed: listed, onLine: onLine)
        installed = true
        return entries
    }

    /// Puts `staged` at `name`. What is there is checked where it lies, so a person's file is
    /// never moved, then moved aside and compared, so what is replaced is what was checked.
    /// The app's own old copy is removed once the new one is in place. Nothing that appears at
    /// `name` meanwhile is written over.
    private static func replaceOurs(
        _ staged: String, as name: String, in latest: URL, folder: Int32,
        listed: Result<[String: String], any Error>,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) throws {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            try AtomicInstall.installExclusive(staged, as: name, inFolder: folder)
            return
        }
        let listed = try listed.get()
        // Stamped before the read, so a change made while it is hashed shows too.
        let seen = fileStamps(name, in: folder)
        guard try isOurs(name, in: folder, listed: listed) else {
            throw LatestCopyError.notPutThereByTheApp
        }
        let aside = asideName(for: name)
        try AtomicInstall.installExclusive(name, as: aside, inFolder: folder)
        let moved: [String: Stamp]
        do {
            latestMovedAside?(
                latest.appendingPathComponent(name), latest.appendingPathComponent(aside))
            // Size and time here; the content is hashed again as each file is removed.
            guard let seen, let now = fileStamps(aside, in: folder),
                  now.mapValues(\.content) == seen.mapValues(\.content)
            else { throw LatestCopyError.changedWhileChecked }
            moved = now
            try AtomicInstall.installExclusive(staged, as: name, inFolder: folder)
        } catch {
            try putBack(aside, at: name, in: folder)
            throw error
        }
        // Finder rewrites its own files, so a listed digest of one is stale: its stamp checks it.
        let hashes = moved.keys.filter { !isMetadata($0) }
            .reduce(into: [String: String]()) { found, key in
                found[key] = listed[key.isEmpty ? name : "\(name)/\(key)"]
            }
        if let why = removeReplaced(aside, stamps: moved, hashes: hashes, in: folder) {
            warnLatest("\(aside): \(why)", marker: latestLeftoverMarker, onLine: onLine)
        }
    }

    /// What tells one entry from another: its size and modification time (`folder` for a
    /// folder), and its file number. A rename keeps the first; some shares give a new number.
    struct Stamp: Equatable {
        let content: String
        let inode: ino_t
    }

    static func stampEntry(_ name: String, in folder: Int32) -> Stamp? {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        guard info.st_mode & S_IFMT != S_IFDIR else {
            return Stamp(content: "folder", inode: info.st_ino)
        }
        let time = info.st_mtimespec
        return Stamp(
            content: "\(info.st_size) \(time.tv_sec).\(time.tv_nsec)", inode: info.st_ino)
    }

    /// The stamp of `entry` (key ""), and of each entry in it for a folder; nil when one of
    /// them cannot be read.
    static func fileStamps(_ entry: String, in folder: Int32) -> [String: Stamp]? {
        guard let own = stampEntry(entry, in: folder) else { return nil }
        var stamps = ["": own]
        guard own.content == "folder" else { return stamps }
        let directory = openFolder(entry, in: folder)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        guard let children = childNames(inFolder: directory) else { return nil }
        for child in children {
            guard let stamp = stampEntry(child, in: directory) else { return nil }
            stamps[child] = stamp
        }
        return stamps
    }

    /// Moves `aside` back to `name`; where that cannot be done without writing over something,
    /// it keeps a name the staging sweep never matches and the error names it.
    private static func putBack(_ aside: String, at name: String, in folder: Int32) throws {
        do {
            try AtomicInstall.installExclusive(aside, as: name, inFolder: folder)
        } catch {
            let kept = AtomicInstall.recover(
                aside, of: name, inFolder: folder, because: error.englishDescription)
            throw LatestCopyError.notPutBack(kept)
        }
    }

    /// Where what is at `name` waits while it is checked: a visible name the staging sweep
    /// never matches, since a run stopped here may leave a person's file under it.
    static func asideName(for name: String) -> String {
        "\(name).aside-\(UUID().uuidString.prefix(8))"
    }

    private static func posixFailure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// Removes the replaced copy, each entry only while it is still what was moved aside: a
    /// folder's files, then the folder, which stays when anything else is in it. A listed file
    /// is hashed again first (`hashes`, by the stamp's key), since a save can keep the size and
    /// time. The removal itself is by name, so a writer swapping an entry in that last moment is
    /// not seen. Returns why some of it is still there, nil when it is gone.
    static func removeReplaced(
        _ aside: String, stamps: [String: Stamp], hashes: [String: String], in folder: Int32
    ) -> String? {
        var kept: String?
        func failed() -> String { String(cString: strerror(errno)) }
        func remove(_ name: String, as key: String, in directory: Int32, if stamped: Stamp) {
            guard let now = stampEntry(name, in: directory) else {
                if errno != ENOENT { kept = failed() }
                return
            }
            do {
                guard now == stamped,
                      try hashes[key].map({ try contentHash(name, in: directory) == $0 }) ?? true,
                      // Stamped again: reading a large file gives a writer time.
                      stampEntry(name, in: directory) == stamped
                else {
                    kept = "it changed after it was checked"
                    return
                }
            } catch {
                kept = "it could not be read again: \(error.englishDescription)"
                return
            }
            if unlinkat(directory, name, 0) != 0 { kept = failed() }
        }
        guard let own = stamps[""] else { return "it could not be read" }
        guard own.content == "folder" else {
            remove(aside, as: "", in: folder, if: own)
            return kept
        }
        guard stampEntry(aside, in: folder) == own else { return "it changed after it was checked" }
        let directory = openFolder(aside, in: folder)
        guard directory >= 0 else { return failed() }
        defer { close(directory) }
        for (name, stamped) in stamps where !name.isEmpty {
            remove(name, as: name, in: directory, if: stamped)
        }
        if kept == nil, unlinkat(folder, aside, AT_REMOVEDIR) != 0 { kept = failed() }
        return kept
    }

    /// Whether what is at `name` is what the app put there: a file with the listed content, or
    /// a listed CSV folder holding every listed file and no other, each with its content. Throws
    /// when it cannot be read, which says nothing about whose it is.
    private static func isOurs(
        _ name: String, in folder: Int32, listed: [String: String]
    ) throws -> Bool {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw posixFailure() }
        if info.st_mode & S_IFMT == S_IFREG {
            guard let expected = listed[name] else { return false }
            return try contentHash(name, in: folder) == expected
        }
        let prefix = "\(name)/"
        let recorded = Set(listed.keys.filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
            .filter { !isMetadata($0) })
        guard info.st_mode & S_IFMT == S_IFDIR, !recorded.isEmpty else { return false }
        let directory = openFolder(name, in: folder)
        guard directory >= 0 else { throw LatestCopyError.unreadableFolder }
        defer { close(directory) }
        guard let children = childNames(inFolder: directory) else {
            throw LatestCopyError.unreadableFolder
        }
        var present: Set<String> = []
        for child in children {
            // A folder of such a name is not one of them.
            if isMetadata(child), isPlainFile(child, in: directory) { continue }
            guard let expected = listed[prefix + child],
                  try contentHash(child, in: directory) == expected else { return false }
            present.insert(child)
        }
        // A listed file that is gone was removed by a person: the folder is theirs now.
        return present == recorded
    }

    /// The subfolder `name` of the folder open as `folder`, never through a link; negative
    /// with `errno` set when it cannot be opened.
    private static func openFolder(_ name: String, in folder: Int32) -> Int32 {
        openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    /// Finder and SMB leave these files beside others, so they say nothing about whose a
    /// folder is.
    private static func isMetadata(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._")
    }

    private static func isPlainFile(_ name: String, in folder: Int32) -> Bool {
        var info = stat()
        return fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            && info.st_mode & S_IFMT == S_IFREG
    }

    private static func childNames(inFolder folder: Int32) -> [String]? {
        BoundedFile.entryNames(inFolder: folder, limit: ReportLibrary.maxFolderEntriesRead)
    }

    /// The names in `folder`, hidden ones too; nil when it cannot be listed whole or holds more
    /// than a CSV folder is read, so it is never taken for an empty one.
    private static func childNames(_ folder: URL) -> [String]? {
        var unreadable = false
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, _ in unreadable = true; return false })
        else { return nil }
        var names: [String] = []
        for case let entry as URL in entries {
            names.append(entry.lastPathComponent)
            guard names.count <= ReportLibrary.maxFolderEntriesRead else { return nil }
        }
        return unreadable ? nil : names
    }

    /// The SHA-256 of the regular file `name`, never through a link, up to a size no report
    /// reaches.
    private static func contentHash(_ name: String, in folder: Int32) throws -> String {
        try BoundedFile.sha256Hex(name: name, inFolder: folder, limit: maxHashedBytes)
    }

    private static let maxHashedBytes = 512 * 1_048_576

    /// Empty when there is no list; throws when there is one that cannot be read, which makes
    /// nothing in `Latest` ours. Entries that are not names in `Latest` are dropped.
    private static func readList(_ folder: Int32) throws -> [String: String] {
        var info = stat()
        guard fstatat(folder, latestListName, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            guard errno == ENOENT else { throw posixFailure() }
            return [:]
        }
        let data = try BoundedFile.read(
            name: latestListName, inFolder: folder, limit: maxListBytes)
        return try JSONDecoder().decode([String: String].self, from: data)
            .filter { isListName($0.key) }
    }

    /// A file or folder in `Latest`, or a file in one of its folders (`folder/file`).
    private static func isListName(_ key: String) -> Bool {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count <= 2 && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static let maxListBytes = 4 * 1_048_576

    /// Merges `added` into the list as it is now (another Mac may have written it) and replaces
    /// it in one step. A list that cannot be read or written leaves those copies unlisted, so
    /// the next run keeps them and says so.
    private static func record(
        _ added: [String: String], in folder: Int32,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        do {
            var list = try readList(folder)
            let folders = Set(added.keys.compactMap { key in
                key.firstIndex(of: "/").map { String(key[...$0]) }
            })
            list = list.filter { entry in !folders.contains { entry.key.hasPrefix($0) } }
            list.merge(added) { _, new in new }
            try AtomicInstall.write(
                JSONEncoder().encode(list), name: latestListName, inFolder: folder)
        } catch {
            warnLatest("the list of copies was not saved: \(error.englishDescription)",
                       onLine: onLine)
        }
    }

    /// Each `.csv` of `source` copied into the open folder `directory`. A listing that fails or
    /// finds none is not an empty export, so the last copy stays. The listing is capped as
    /// `holdsOnlyCSVFiles` and the Reports list cap theirs, and each file is read through
    /// `BoundedFile.copy`, which refuses a link.
    private static func copyCSVFiles(
        of source: URL, into directory: Int32, root: URL
    ) throws -> [String] {
        let files = (childNames(source) ?? [])
            .filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".csv") }
        guard !files.isEmpty else { throw LatestCopyError.noCSVRead }
        for name in files {
            try BoundedFile.copy(
                from: source.appendingPathComponent(name), toName: name, inFolder: directory,
                inside: root, keepingMode: true)
        }
        return files
    }

    private enum LatestCopyError: Error, LocalizedError {
        case notAFolderOfCSVFiles
        case notPutThereByTheApp
        case changedWhileChecked
        case notPutBack(String)
        case listUnreadable(String)
        case unreadableFolder
        case noCSVRead
        case stagingFolderChanged
        case notYoursOrOpenToAll

        var errorDescription: String? {
            switch self {
            case .notAFolderOfCSVFiles: "the CSV folder holds more than CSV files"
            case .notPutThereByTheApp:
                "what is there is not the copy the app made, so it is left as it is; move it "
                    + "away to have a copy written"
            case .listUnreadable(let cause):
                "\(WorkspacePaths.latestFolderName)'s list of copies cannot be read (\(cause)), so "
                    + "nothing there is replaced; if it stays, move "
                    + "\(WorkspacePaths.latestFolderName) away to have a new one written"
            case .changedWhileChecked:
                "what is there changed while it was checked, so it is left as it is"
            case .notPutBack(let kept):
                "what was there could not be put back; it is now \(kept) in "
                    + WorkspacePaths.latestFolderName
            case .unreadableFolder: "the folder there cannot be listed"
            case .noCSVRead: "no CSV file could be listed in the run's folder"
            case .stagingFolderChanged: "the staging folder changed while it was being written"
            case .notYoursOrOpenToAll:
                "\(WorkspacePaths.latestFolderName) belongs to another user "
                    + "or is writable by everyone"
            }
        }
    }
}
