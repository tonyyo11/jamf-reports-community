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
        let folder = isCSVFolderName(name)
        let stem: String
        let tail: String
        if folder {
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

    /// Copies the files of `artifacts` that sit in the workspace's reports folder into `Latest`
    /// there, each beside its old copy and then swapped in (`AtomicInstall`), a CSV folder as a
    /// whole. A copy that cannot be made is one `[warn]` line naming it and never `[partial]`,
    /// as for a CSV folder that was not written: the dated files are on disk and a retry would
    /// not change why. A file outside the reports folder (an explicit `--output` elsewhere) is
    /// not copied.
    @discardableResult
    static func writeLatestCopy(
        artifacts: [URL], config: ReportConfig?, profile: String,
        now: Date = Date(), onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> Int {
        guard config?.output?.writesLatestCopy == true, !artifacts.isEmpty else { return 0 }
        // The run already warned if `output_dir` was refused; the folder it fell back to is used.
        guard let reports = WorkspacePaths.reportsDir(for: profile, onLine: nil) else {
            warnLatest("the workspace has no reports folder", onLine: onLine)
            return 0
        }
        let here = reports.standardizedFileURL.path
        let mine = artifacts.filter { $0.deletingLastPathComponent().standardizedFileURL.path == here }
        guard !mine.isEmpty else { return 0 }
        let latest: URL
        do {
            latest = try WorkspacePaths.latestFolder(in: reports)
            try makeLatestFolder(latest)
        } catch {
            let why = error is WorkspacePaths.PathError
                ? "\(WorkspacePaths.latestFolderName) is not used: "
                    + WorkspacePaths.refusal(of: error)
                : error.englishDescription
            warnLatest(why, onLine: onLine)
            return 0
        }
        AtomicInstall.removeStaleStaging(in: latest, now: now, scope: .workspace)
        var written = 0
        var used: Set<String> = []
        for source in mine {
            let name = latestCopyName(of: source.lastPathComponent)
            guard used.insert(name).inserted else {
                warnLatest("\(name): another file of this run has that name", onLine: onLine)
                continue
            }
            do {
                try installLatest(source, as: name, in: latest, root: reports)
                written += 1
            } catch {
                warnLatest("\(name): \(error.englishDescription)", onLine: onLine)
            }
        }
        if written > 0 {
            onLine?(.init(timestamp: Date(), level: .ok,
                          text: "[ok] latest copy written: \(written) "
                              + "item\(written == 1 ? "" : "s") in \(WorkspacePaths.latestFolderName)"))
        }
        return written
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

    /// `Latest` as a real folder: made when absent, an error when something else is there.
    private static func makeLatestFolder(_ latest: URL) throws {
        var info = stat()
        if lstat(latest.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else { throw POSIXError(.ENOTDIR) }
            return
        }
        try FileManager.default.createDirectory(
            at: latest, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    /// One file or CSV folder, staged in `Latest` and swapped in at `name`.
    private static func installLatest(_ source: URL, as name: String, in latest: URL, root: URL) throws {
        let final = latest.appendingPathComponent(name)
        // shortcut: `Latest` was checked once above; a peer that swaps it for a link between that
        // check and the swap sends this one file there. Upgrade with a descriptor-relative write.
        if isCSVFolderName(source.lastPathComponent) {
            try installLatestFolder(source, at: final, root: root)
            return
        }
        let staged = AtomicInstall.stagedURL(for: final)
        do {
            try BoundedFile.copy(from: source, to: staged, inside: root)
            var info = stat()
            if lstat(source.path, &info) == 0 { chmod(staged.path, info.st_mode & 0o777) }
            try AtomicInstall.install(staged, at: final)
        } catch {
            AtomicInstall.discard(staged)
            throw error
        }
    }

    private static func installLatestFolder(_ source: URL, at final: URL, root: URL) throws {
        // A folder the run wrote holds only CSV files; one that holds more is not copied.
        guard Workbook.holdsOnlyCSVFiles(source) else { throw LatestCopyError.notAFolderOfCSVFiles }
        let staging = AtomicInstall.stagedURL(for: final, isDirectory: true)
        try FileManager.default.createDirectory(
            at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var installed = false
        defer { if !installed { AtomicInstall.discard(staging) } }
        // The listing is capped as `holdsOnlyCSVFiles` and the Reports list cap theirs, and each
        // file is read through `BoundedFile.copy`, which refuses a link.
        guard let entries = FileManager.default.enumerator(
            at: source, includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
        else { throw LatestCopyError.notAFolderOfCSVFiles }
        var read = 0
        for case let entry as URL in entries where entry.pathExtension == "csv" {
            read += 1
            guard read <= ReportLibrary.maxFolderEntriesRead else {
                throw LatestCopyError.notAFolderOfCSVFiles
            }
            let copy = staging.appendingPathComponent(entry.lastPathComponent)
            try BoundedFile.copy(from: entry, to: copy, inside: root)
        }
        do {
            try AtomicInstall.install(staging, at: final, replacingFolderIf: Workbook.holdsOnlyCSVFiles)
        } catch let error as POSIXError where error.code == .ENOTEMPTY {
            throw LatestCopyError.folderNotReplaced
        }
        installed = true
    }

    private enum LatestCopyError: Error, LocalizedError {
        case notAFolderOfCSVFiles
        case folderNotReplaced

        var errorDescription: String? {
            switch self {
            case .notAFolderOfCSVFiles: "the CSV folder holds more than CSV files"
            case .folderNotReplaced:
                "a folder of that name already holds more than CSV files; move it aside first"
            }
        }
    }
}
