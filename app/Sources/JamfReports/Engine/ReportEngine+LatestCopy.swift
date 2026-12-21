import Foundation

/// `output.latest_copy`: once a run's files are on disk and sealed, each one is copied into
/// `Latest` in the reports folder under its own name with the run's time stamp removed
/// (`jamf_report_prod_2026-10-04_091500.xlsx` becomes `jamf_report_prod.xlsx`), so a dashboard or
/// script can open one name that never changes while the dated files stay as they are.
/// `sealRun` calls `writeLatestCopy` once after the manifest step, so every generate path (the
/// GUI, a scheduled run, the included CLI, School, the CSV folder) passes through it.
extension ReportEngine {

    static let latestCopyFailureMarker = "[warn] latest copy not written: "

    /// `name` without the time stamp that ends its stem, and with `_csv` or the extension kept:
    /// the name `output.timestamp_outputs: false` would have given the file. A name with no stamp
    /// comes back as it was.
    static func latestCopyName(of name: String) -> String {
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
        let named = beside.map { (source: $0, name: latestCopyName(of: $0.lastPathComponent)) }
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
        let written = named.filter { item in
            do {
                try installLatest(
                    item.source, as: item.name, in: latest, folder: folder, root: reports)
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

    /// One file or CSV folder, staged in `Latest` and swapped in at `name`.
    private static func installLatest(
        _ source: URL, as name: String, in latest: URL, folder: Int32, root: URL
    ) throws {
        let final = latest.appendingPathComponent(name)
        if isCSVFolderName(source.lastPathComponent) {
            try installLatestFolder(source, at: final, folder: folder, root: root)
            return
        }
        // The staged file is created through `folder`; the swap below is by path, so a `Latest`
        // replaced by a link after it was opened finds no staged file there and fails.
        let staged = AtomicInstall.stagedURL(for: final)
        do {
            try BoundedFile.copy(
                from: source, toName: staged.lastPathComponent, inFolder: folder, inside: root,
                keepingMode: true)
            try AtomicInstall.install(staged, at: final)
        } catch {
            AtomicInstall.discard(staged)
            throw error
        }
    }

    private static func installLatestFolder(
        _ source: URL, at final: URL, folder: Int32, root: URL
    ) throws {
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
        do {
            try AtomicInstall.install(
                staging, at: final, replacingFolderIf: Workbook.holdsOnlyCSVFiles)
        } catch let error as POSIXError where error.code == .ENOTEMPTY {
            throw LatestCopyError.folderNotReplaced
        }
        installed = true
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
        case folderNotReplaced
        case stagingFolderChanged
        case notYoursOrOpenToAll

        var errorDescription: String? {
            switch self {
            case .notAFolderOfCSVFiles: "the CSV folder holds more than CSV files"
            case .folderNotReplaced:
                "a folder of that name already holds more than CSV files; move it aside first"
            case .stagingFolderChanged: "the staging folder changed while it was being written"
            case .notYoursOrOpenToAll:
                "\(WorkspacePaths.latestFolderName) belongs to another user "
                    + "or is writable by everyone"
            }
        }
    }
}
