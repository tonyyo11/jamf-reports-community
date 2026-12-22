import CryptoKit
import Foundation

/// `output.latest_copy`: once a run's files are on disk and sealed, each one is copied into
/// `Latest` in the reports folder under its own name with the run's time stamp removed
/// (`jamf_report_prod_2026-10-04_091500.xlsx` becomes `jamf_report_prod.xlsx`), so a dashboard or
/// script can open one name that never changes while the dated files stay as they are.
/// `sealRun` calls `writeLatestCopy` once after the manifest step, so every generate path (the
/// GUI, a scheduled run, the included CLI, School, the CSV folder) passes through it. Only what
/// the app put in `Latest` is ever replaced there, as its list records; the copy it replaces goes
/// to the Trash, or is removed where the volume has none.
extension ReportEngine {

    static let latestCopyFailureMarker = "[warn] latest copy not written: "
    /// The list in `Latest` of what the app put there, by name and content.
    static let latestListName = ".jamf-reports-latest.json"

    /// Where a replaced copy goes. Tests bind a folder of their own, so none lands in the Trash.
    @TaskLocal static var latestTrash: @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }

    /// `name` without the time stamp that ends its stem, and with `_csv` or the extension kept:
    /// the name `output.timestamp_outputs: false` would have given the file. A name with no stamp
    /// comes back as it was.
    static func latestCopyName(of name: String, stamped: Bool = true) -> String {
        // With stamps off no writer added one, so one that looks like it is the name's own.
        guard stamped else { return name }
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
        guard let stamp = stem.firstMatch(of: #/_\d{4}-\d{2}-\d{2}_\d{6}$/#),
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
        let stamped = config?.output?.timestampOutputs ?? true
        let named = beside
            .map { (source: $0, name: latestCopyName(of: $0.lastPathComponent, stamped: stamped)) }
            .filter { isGeneratedReportName($0.name) }
        guard !named.isEmpty else { return }
        let latest: URL
        let folder: Int32
        do {
            (latest, folder) = try openLatest(in: reports, profile: profile)
        } catch {
            let why = error is WorkspacePaths.PathError
                ? "\(WorkspacePaths.latestFolderName) is not used: "
                    + WorkspacePaths.refusal(of: error)
                : error.englishDescription
            warnLatest(why, onLine: onLine)
            return
        }
        defer { close(folder) }
        AtomicInstall.removeStaleStaging(in: latest, now: now, scope: .workspace)
        // nil when the list is there and cannot be read: then nothing in `Latest` is replaced.
        let listed = try? readList(latest)
        var added: [String: String] = [:]
        let written = named.filter { item in
            do {
                added.merge(try installLatest(
                    item.source, as: item.name, in: latest, folder: folder, root: reports,
                    listed: listed)) { _, new in new }
                return true
            } catch {
                warnLatest("\(item.name): \(error.englishDescription)", onLine: onLine)
                return false
            }
        }.count
        if !added.isEmpty { record(added, in: latest, onLine: onLine) }
        if written > 0 {
            onLine?(.init(timestamp: Date(), level: .ok,
                          text: "[ok] latest copy written: \(written) of \(named.count) files and "
                              + "folders in \(WorkspacePaths.latestFolderName)"))
        }
    }

    private static func warnLatest(
        _ reason: String, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        let message = latestCopyFailureMarker + reason.replacingOccurrences(of: "\n", with: " ")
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
        listed: [String: String]?
    ) throws -> [String: String] {
        let final = latest.appendingPathComponent(name)
        if isCSVFolderName(source.lastPathComponent) {
            return try installLatestFolder(
                source, at: final, folder: folder, root: root, listed: listed)
        }
        // The staged file is created through `folder`; the rename below is by path, so a `Latest`
        // replaced by a link after it was opened finds no staged file there and fails.
        let staged = AtomicInstall.stagedURL(for: final)
        do {
            try BoundedFile.copy(
                from: source, toName: staged.lastPathComponent, inFolder: folder, inside: root,
                keepingMode: true)
            guard let hash = contentHash(staged) else { throw LatestCopyError.unreadableCopy }
            try replaceOurs(staged, at: final, listed: listed)
            return [name: hash]
        } catch {
            AtomicInstall.discard(staged)
            throw error
        }
    }

    private static func installLatestFolder(
        _ source: URL, at final: URL, folder: Int32, root: URL, listed: [String: String]?
    ) throws -> [String: String] {
        // A folder the run wrote holds only CSV files; one that holds more is not copied.
        guard Workbook.holdsOnlyCSVFiles(source) else { throw LatestCopyError.notAFolderOfCSVFiles }
        let staging = AtomicInstall.stagedURL(for: final, isDirectory: true)
        let stagingName = staging.lastPathComponent
        guard mkdirat(folder, stagingName, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var installed = false
        defer { if !installed { AtomicInstall.discard(staging) } }
        let directory = openat(folder, stagingName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        try copyCSVFiles(of: source, into: directory, root: root)
        // A swap of the staging folder before this point is refused; the install below is by path.
        var held = stat(), named = stat()
        guard fstat(directory, &held) == 0,
              fstatat(folder, stagingName, &named, AT_SYMLINK_NOFOLLOW) == 0,
              held.st_ino == named.st_ino, held.st_dev == named.st_dev
        else { throw LatestCopyError.stagingFolderChanged }
        var entries: [String: String] = [:]
        guard let staged = childNames(staging) else { throw LatestCopyError.unreadableCopy }
        for child in staged {
            guard let hash = contentHash(staging.appendingPathComponent(child))
            else { throw LatestCopyError.unreadableCopy }
            entries["\(final.lastPathComponent)/\(child)"] = hash
        }
        try replaceOurs(staging, at: final, listed: listed)
        installed = true
        return entries
    }

    /// Puts `staged` at `final`. What is there is moved aside first and checked there, so nothing
    /// can change between the check and the swap: what the app put there is trashed (removed on
    /// a volume with no Trash) once the new copy is in place, anything else goes back.
    private static func replaceOurs(
        _ staged: URL, at final: URL, listed: [String: String]?
    ) throws {
        var info = stat()
        guard lstat(final.path, &info) == 0 else {
            try AtomicInstall.installExclusive(staged, at: final)
            return
        }
        guard let listed else { throw LatestCopyError.listUnreadable }
        let aside = asideURL(for: final)
        guard rename(final.path, aside.path) == 0 else { throw posixFailure() }
        guard isOurs(aside, name: final.lastPathComponent, listed: listed) else {
            if rename(aside.path, final.path) != 0 { AtomicInstall.recover(aside, of: final) }
            throw LatestCopyError.notPutThereByTheApp
        }
        guard rename(staged.path, final.path) == 0 else {
            let failure = posixFailure()
            if rename(aside.path, final.path) != 0 { AtomicInstall.recover(aside, of: final) }
            throw failure
        }
        trash(aside, replacing: final)
    }

    /// Where what is at `final` waits while it is checked: a visible name the staging sweep
    /// never matches, since a run stopped here may leave a person's file under it.
    static func asideURL(for final: URL) -> URL {
        final.deletingLastPathComponent().appendingPathComponent(
            "\(final.lastPathComponent).aside-\(UUID().uuidString.prefix(8))")
    }

    private static func posixFailure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// Trashes the replaced copy under a name a person can read in the Trash, else removes it.
    private static func trash(_ aside: URL, replacing final: URL) {
        let ext = final.pathExtension
        let stem = final.deletingPathExtension().lastPathComponent
        let named = final.deletingLastPathComponent().appendingPathComponent(
            "\(stem) (replaced)" + (ext.isEmpty ? "" : ".\(ext)"))
        // Only onto a free name: a person's file of that name is not to be written over.
        let target = (try? AtomicInstall.installExclusive(aside, at: named)) == nil ? aside : named
        do { try latestTrash(target) } catch { AtomicInstall.discard(target) }
    }

    /// Whether `entry`, moved aside from `name`, is what the app put there: a file with the
    /// listed content, or a listed CSV folder holding only listed files with theirs.
    private static func isOurs(_ entry: URL, name: String, listed: [String: String]) -> Bool {
        var info = stat()
        guard lstat(entry.path, &info) == 0 else { return false }
        if info.st_mode & S_IFMT == S_IFREG {
            return listed[name] != nil && contentHash(entry) == listed[name]
        }
        guard info.st_mode & S_IFMT == S_IFDIR,
              listed.keys.contains(where: { $0.hasPrefix("\(name)/") }),
              let children = childNames(entry)
        else { return false }
        return children.allSatisfy { child in
            // Finder and SMB leave these beside files; neither is a file a person wrote.
            if child == ".DS_Store" || child.hasPrefix("._") { return true }
            let hash = contentHash(entry.appendingPathComponent(child))
            return hash != nil && hash == listed["\(name)/\(child)"]
        }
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

    /// The SHA-256 of the regular file at `url`, never through a link; nil when it is not one,
    /// cannot be read or is larger than any report.
    private static func contentHash(_ url: URL) -> String? {
        guard let data = try? BoundedFile.read(url, limit: maxHashedBytes, followSymlinks: false)
        else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static let maxHashedBytes = 512 * 1_048_576

    /// Empty when there is no list; throws when there is one that cannot be read.
    private static func readList(_ latest: URL) throws -> [String: String] {
        let url = latest.appendingPathComponent(latestListName)
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return [:] }
        let data = try BoundedFile.read(url, limit: maxListBytes, followSymlinks: false)
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    private static let maxListBytes = 4 * 1_048_576

    /// Merges `added` into the list as it is now (another Mac may have written it) and replaces
    /// it in one step. A list that cannot be read or written leaves those copies unlisted, so
    /// the next run keeps them and says so.
    private static func record(
        _ added: [String: String], in latest: URL,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        do {
            var list = try readList(latest)
            let folders = Set(added.keys.compactMap { key in
                key.firstIndex(of: "/").map { String(key[...$0]) }
            })
            list = list.filter { entry in !folders.contains { entry.key.hasPrefix($0) } }
            list.merge(added) { _, new in new }
            try AtomicInstall.write(
                JSONEncoder().encode(list), to: latest.appendingPathComponent(latestListName),
                sweeping: nil)
        } catch {
            warnLatest("the list of copies was not saved: \(error.englishDescription)",
                       onLine: onLine)
        }
    }

    /// Each `.csv` of `source` copied into the open folder `directory`. The listing is capped as
    /// `holdsOnlyCSVFiles` and the Reports list cap theirs, and each file is read through
    /// `BoundedFile.copy`, which refuses a link.
    private static func copyCSVFiles(of source: URL, into directory: Int32, root: URL) throws {
        guard let entries = FileManager.default.enumerator(
            at: source, includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
        else { throw LatestCopyError.notAFolderOfCSVFiles }
        var read = 0
        for case let entry as URL in entries where entry.pathExtension.lowercased() == "csv" {
            read += 1
            guard read <= ReportLibrary.maxFolderEntriesRead else {
                throw LatestCopyError.notAFolderOfCSVFiles
            }
            try BoundedFile.copy(
                from: entry, toName: entry.lastPathComponent, inFolder: directory, inside: root,
                keepingMode: true)
        }
    }

    private enum LatestCopyError: Error, LocalizedError {
        case notAFolderOfCSVFiles
        case notPutThereByTheApp
        case listUnreadable
        case unreadableCopy
        case stagingFolderChanged
        case notYoursOrOpenToAll

        var errorDescription: String? {
            switch self {
            case .notAFolderOfCSVFiles: "the CSV folder holds more than CSV files"
            case .notPutThereByTheApp:
                "what is there is not the copy the app made, so it is left as it is; move it "
                    + "away to have a copy written"
            case .listUnreadable:
                "\(WorkspacePaths.latestFolderName)'s list of copies cannot be read, so nothing "
                    + "there is replaced; move \(WorkspacePaths.latestFolderName) away to have "
                    + "a new one written"
            case .unreadableCopy: "the new copy could not be read back"
            case .stagingFolderChanged: "the staging folder changed while it was being written"
            case .notYoursOrOpenToAll:
                "\(WorkspacePaths.latestFolderName) belongs to another user "
                    + "or is writable by everyone"
            }
        }
    }
}
