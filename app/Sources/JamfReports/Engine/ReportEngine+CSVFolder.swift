import Foundation

/// What a generate run produced besides the workbook it wrote.
struct GeneratedReport: Sendable {
    let failures: [SheetFailure]
    /// The CSV folder written beside the workbook, nil when none was.
    let csvFolder: URL?
}

/// The CSV folder: one CSV per workbook tab in a folder beside the workbook. It serializes the
/// cells the tabs' writers already put on the `Workbook`, so no tab has a second row builder, and
/// `sheets.only/skip/order` have already been applied to the tabs it reads.
extension Worksheet {
    /// The tab's rows as CSV text, padded to the widest row. Cell text was guarded when it was
    /// written (`CellValue.safe`), so only RFC 4180 quoting is applied here, never a second guard.
    /// Nil for a tab with no cells (the Charts tab holds images only).
    func csvText(percentFormat: PercentFormat = .standard) -> String? {
        let cells = dedupedCells
        guard !cells.isEmpty else { return nil }
        let width = (cells.map(\.col).max() ?? 0) + 1
        var rows: [Int: [Int: String]] = [:]
        for cell in cells {
            rows[cell.row, default: [:]][cell.col] =
                Self.csvCellText(cell.value, cell.format, percentFormat)
        }
        let last = rows.keys.max() ?? 0
        return (0...last).map { index in
            let row = rows[index] ?? [:]
            return (0..<width).map { StaleDeviceService.csvQuoted(row[$0] ?? "") }
                .joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }

    /// What the cell shows in Excel: a percentage format displays the fraction as `83.3%`.
    private static func csvCellText(
        _ value: CellValue, _ format: CellFormat?, _ percentFormat: PercentFormat
    ) -> String {
        switch value {
        case .blank: return ""
        case .string(let text): return text
        case .bool(let flag): return flag ? "true" : "false"
        case .int(let number): return String(number)
        case .double(let number):
            switch format {
            case .pct, .pctGreen, .pctYellow, .pctRed: return percentFormat.text(number * 100)
            default: return number == number.rounded() && abs(number) < 1e15
                ? String(Int(number)) : String(number)
            }
        }
    }
}

extension Workbook {
    enum CSVFolderError: Error, LocalizedError {
        case stagingFolderNotMade(String)
        case folderNotReplaced(String)
        case folderNotTrashed(String, holding: [String], reason: String)
        case notInTrash
        case changedMeanwhile
        case archivedInPlace

        var errorDescription: String? {
            switch self {
            case .stagingFolderNotMade(let name): return "could not make a staging folder for \(name)"
            case .folderNotReplaced(let name):
                return "\(name) already exists and holds files a run did not write, or could not "
                    + "be read; move it aside first"
            case .folderNotTrashed(let name, let files, let reason):
                return "\(name) could not be moved to the Trash (\(reason)); move it aside first. "
                    + Workbook.onlyItHolds(files)
            case .notInTrash: return "macOS did not say where it put the folder"
            case .changedMeanwhile: return "it changed while it was copied"
            case .archivedInPlace: return "the archive folder is the folder it is in"
            }
        }
    }

    /// Moves a folder to the Trash and returns where it is there. The call needs no window, so a
    /// scheduled run makes it too.
    @discardableResult
    static func moveToTrash(_ url: URL) throws -> URL {
        var landed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
        return try confirmTrashed(url, at: landed as URL?)
    }

    /// A call that ends well is not taken at its word: the folder has left its place, and the
    /// system named another where it is not known to be missing. (A Trash this app may not look
    /// into answers with another error than "no such file".)
    static func confirmTrashed(_ url: URL, at landed: URL?) throws -> URL {
        var info = stat()
        guard lstat(url.path, &info) != 0, let landed,
              lstat(landed.path, &info) == 0 || errno != ENOENT
        else { throw CSVFolderError.notInTrash }
        return landed
    }

    /// `moveToTrash`, which uses the person's own Trash whatever a test does with the home folder:
    /// a test puts its own step here, and one that does not finds no Trash.
    @TaskLocal static var trash: @Sendable (URL) throws -> Void = { url in
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil { throw CocoaError(.featureUnsupported) }
        #endif
        try moveToTrash(url)
    }

    /// Writes one `<tab name>.csv` per tab into `folder`, replacing a folder of that name as a
    /// whole (`AtomicInstall`): the files are staged in a hidden sibling first, so a failure
    /// leaves the old folder and no half-written one, and a link at the folder's name is
    /// replaced, never written through. A folder holding a file this run writes no name for goes
    /// to the Trash first, which `note` gets a log line for, and stays where it is when that fails:
    /// it is never deleted. Returns how many files were written; a workbook whose
    /// tabs hold no cells writes nothing and leaves `folder` alone. Two tabs whose names differ
    /// only by case or accents get `_2`, `_3`, ... as tab names do, since the volume would
    /// otherwise make them one file.
    @discardableResult
    func writeCSVFolder(
        to folder: URL, now: Date = Date(), note: (CLIBridge.LogLine) -> Void = { _ in }
    ) throws -> Int {
        let fm = FileManager.default
        let parent = folder.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        AtomicInstall.removeStaleStaging(in: parent, now: now)
        let staging = AtomicInstall.stagedURL(for: folder, isDirectory: true)
        try fm.createDirectory(
            at: staging, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        var installed = false
        defer { if !installed { AtomicInstall.discard(staging) } }

        // Files are created through the staging folder's descriptor, so swapping the folder for
        // a link after it was made cannot send them elsewhere.
        let directory = open(staging.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        var written = 0
        var used: Set<String> = []
        for sheet in worksheets {
            guard let text = sheet.csvText(percentFormat: percentFormat) else { continue }
            let name = Self.uniqueFileName(ProfileName.pathComponent(sheet.name), used: &used)
            try Self.createFile(Data(text.utf8), named: name, inFolder: directory)
            written += 1
        }
        guard written > 0 else { return 0 }
        // The folder installed is the one written to.
        var held = stat(), named = stat()
        guard fstat(directory, &held) == 0, lstat(staging.path, &named) == 0,
              held.st_ino == named.st_ino, held.st_dev == named.st_dev else {
            throw CSVFolderError.stagingFolderNotMade(folder.lastPathComponent)
        }
        try Self.swapIn(staging, for: folder, note: note)
        installed = true
        return written
    }

    /// Puts `staging` at `folder`'s name, with the old folder in the Trash when it holds more.
    private static func swapIn(
        _ staging: URL, for folder: URL, note: (CLIBridge.LogLine) -> Void
    ) throws {
        // False for no folder and for a link, which the swap replaces as a link.
        if Self.holdsOnlyCSVFiles(folder) {
            let lost = try Self.trashIfLosing(folder, to: staging)
            if !lost.isEmpty { note(Self.trashedLine(folder.lastPathComponent, holding: lost)) }
        }
        do {
            // Asked again at the swap: a file that came in since is not lost with the folder.
            let kept = try AtomicInstall.installFolder(staging, at: folder) {
                Self.holdsOnlyCSVFiles($0) ? Self.reasonToKeep($0, against: $1)
                    : "it holds something other than CSV files, or could not be read"
            }
            if let kept { note(Self.keptLine(folder.lastPathComponent, as: kept)) }
        } catch let error as POSIXError where error.code == .ENOTEMPTY {
            throw CSVFolderError.folderNotReplaced(folder.lastPathComponent)
        }
    }

    /// Moves `old` to the Trash when `new`, about to take its name, lacks a file it holds, and
    /// returns those names: none when nothing is lost and `old` is still there to be replaced.
    /// Throws with `old` as it was when it cannot be listed or moved.
    static func trashIfLosing(_ old: URL, to new: URL) throws -> [String] {
        guard let lost = files(in: old, missingFrom: new) else {
            throw CSVFolderError.folderNotReplaced(old.lastPathComponent)
        }
        guard !lost.isEmpty else { return [] }
        do { try trash(old) } catch {
            throw CSVFolderError.folderNotTrashed(
                old.lastPathComponent, holding: lost, reason: error.englishDescription)
        }
        return lost
    }

    /// Why removing `old` could lose something, for a log line; nil when `new` has a file for
    /// everything in it. A link has none: it would answer for the files of the folder it points to.
    static func reasonToKeep(_ old: URL, against new: URL) -> String? {
        guard AtomicInstall.isRealFolder(new) else { return "the other could not be seen" }
        guard let lost = files(in: old, missingFrom: new) else { return "it could not be listed" }
        return lost.isEmpty ? nil : "it holds a file the other does not"
    }

    /// The entries of `old` that are not a file `new` has one for, Finder's `.DS_Store` aside.
    /// The volume is asked, so names that differ only by case are one name only where it says so.
    /// Nil when `old` cannot be listed.
    private static func files(in old: URL, missingFrom new: URL) -> [String]? {
        RunManifest.entries(of: old)?.filter {
            !FileManager.isRegularFile($0)
                || !FileManager.isRegularFile(new.appendingPathComponent($0.lastPathComponent))
        }.map(\.lastPathComponent)
    }

    static func trashedLine(_ name: String, holding lost: [String]) -> CLIBridge.LogLine {
        .init(timestamp: Date(), level: .info,
              text: "[info] moved the earlier \(name) to the Trash. " + onlyItHolds(lost))
    }

    static func keptLine(
        _ name: String, as kept: AtomicInstall.Kept, inArchive: Bool = false
    ) -> CLIBridge.LogLine {
        .init(timestamp: Date(), level: .warn,
              text: "[warn] what is left of the earlier \(name) "
                  + (inArchive ? "in the archive folder " : "") + "was kept as "
                  + SecurityPolicyConfigLoader.stripped(kept.place.lastPathComponent)
                  + ": " + kept.why)
    }

    /// Ends a log line with up to five names. Anyone who can write to the folder chose them, and
    /// they can name a person: `DiagnosticRedactor` cuts them from shared text by these words.
    private static func onlyItHolds(_ files: [String]) -> String {
        let shown = files.prefix(5).map(ConfigSchema.displayText).joined(separator: ", ")
        return "Files only it holds: " + shown
            + (files.count > 5 ? " and \(files.count - 5) more" : "")
    }

    /// True for a folder an earlier run could have written: only regular `.csv` files (and
    /// Finder's `.DS_Store`), at most `ReportLibrary.maxFolderEntriesRead`, links not followed.
    /// A person's own folder of that name, with anything else in it, is never swapped out.
    static func holdsOnlyCSVFiles(_ folder: URL) -> Bool {
        // A listing that fails is not an empty folder.
        var unreadable = false
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, _ in unreadable = true; return false })
        else { return false }
        var read = 0
        for case let url as URL in entries {
            read += 1
            var info = stat()
            let name = url.lastPathComponent
            guard read <= ReportLibrary.maxFolderEntriesRead,
                  lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  name == ".DS_Store" || name.lowercased().hasSuffix(".csv") else { return false }
        }
        return !unreadable
    }

    /// Creates `name` (0600) in the folder open as `directory`, exclusively and never through a
    /// link, and writes `data` to that one descriptor.
    private static func createFile(_ data: Data, named name: String, inFolder directory: Int32) throws {
        let fd = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// `<base>.csv`, or `<base>_2.csv` and on when the volume would read the name as one
    /// already used (`ProfileName.folderKey`: case and accents folded).
    private static func uniqueFileName(_ base: String, used: inout Set<String>) -> String {
        var candidate = base
        var suffix = 2
        while !used.insert(ProfileName.folderKey(candidate + ".csv")).inserted {
            candidate = "\(base)_\(suffix)"
            suffix += 1
        }
        return candidate + ".csv"
    }
}

extension ReportEngine {
    /// Marks the `[warn]` line for a CSV folder that was not written.
    static let csvFolderFailureMarker = "[warn] CSV folder not written: "

    /// The CSV folder's place for a workbook: the workbook's own name with `_csv`, so the pair
    /// share a stem (`report_prod_2026-10-04_091500.xlsx` and `report_prod_2026-10-04_091500_csv`),
    /// which is also how run rotation finds the folder to move with its workbook.
    static func csvFolderURL(besideWorkbook workbookURL: URL) -> URL {
        let stem = workbookURL.deletingPathExtension().lastPathComponent
        return workbookURL.deletingLastPathComponent()
            .appendingPathComponent(stem + csvFolderSuffix, isDirectory: true)
    }

    /// What a CSV folder's name ends in. The one test for "is this a CSV folder's name": never
    /// the extension, since a profile such as `acme.example.com` puts a dot in the name.
    static let csvFolderSuffix = "_csv"

    static func isCSVFolderName(_ name: String) -> Bool { name.hasSuffix(csvFolderSuffix) }

    /// Writes the CSV folder beside `workbookURL` when the caller asked (`requested`: the
    /// Generate sheet's format, the CLI flag) or `output.csv_folder` is on, from the tabs
    /// `workbook` holds. The workbook is already on disk when this runs, so a failure is one
    /// `[warn]` line and never an error, as for the companion HTML. Returns the folder written;
    /// on nil a caller that asked for it ends its run short, and one that did not keeps its result.
    @discardableResult
    static func writeCSVFolder(
        of workbook: Workbook, besideWorkbook workbookURL: URL, requested: Bool,
        config: ReportConfig, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> URL? {
        guard requested || config.output?.writesCSVFolder == true else { return nil }
        let folder = csvFolderURL(besideWorkbook: workbookURL)
        do {
            let count = try ReportWriteFailure.naming(folder) {
                try workbook.writeCSVFolder(to: folder) { onLine?($0) }
            }
            guard count > 0 else {
                onLine?(.init(timestamp: Date(), level: .warn,
                              text: csvFolderFailureMarker + "no tab holds any rows"))
                return nil
            }
            onLine?(.init(timestamp: Date(), level: .ok,
                          text: "[ok] CSV folder written: \(folder.lastPathComponent) "
                              + "(\(count) file\(count == 1 ? "" : "s"))"))
            return folder
        } catch {
            let reason = error.englishDescription.replacingOccurrences(of: "\n", with: " ")
            let message = csvFolderFailureMarker + reason
            AppLogger.report.warning("\(message, privacy: .private)")
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: message))
            } else {
                print(message)
            }
            return nil
        }
    }
}
