import Foundation

/// The per-Mac record of what the legacy-residue passes did or left:
/// `~/Library/Logs/JamfReports/legacy-cleanup.log`, outside every workspace, since the passes
/// clean this Mac's own files. Lines carry counts and labels, never file contents.
enum LegacyResidueLog {
    static let fileName = "legacy-cleanup.log"
    /// In Application Support: the day each `appendOncePerDay` key last logged.
    static let daysFileName = "legacy-cleanup-days.json"

    static func logsDirectory(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        #if DEBUG
        // A test process never writes the real log (AppSupport gives it a folder of its own).
        if NSClassFromString("XCTestCase") != nil {
            return AppSupport.directory().appendingPathComponent("Logs", isDirectory: true)
        }
        #endif
        return home.appendingPathComponent("Library/Logs/JamfReports", isDirectory: true)
    }

    static func append(_ line: String, in logsDir: URL = logsDirectory()) throws {
        // Owner-only: `createFolder` makes a missing one 0700, and one launchd made before 2.8
        // at the default mode is tightened (crash logs and run output sit beside this log).
        try WorkspacePaths.createFolder(logsDir, inside: logsDir)
        guard chmod(logsDir.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM)
        }
        try FleetReportEmitter.appendLog(line, in: logsDir, fileName: fileName)
    }

    /// `append`, at most once per local day for `key`; true when it logged. The day is stamped
    /// only after the line is written, so a failed append logs again on the next call.
    @discardableResult
    static func appendOncePerDay(
        key: String, _ line: String, now: Date = Date(), in logsDir: URL = logsDirectory(),
        appSupport: URL = AppSupport.directory()
    ) throws -> Bool {
        let url = appSupport.appendingPathComponent(daysFileName)
        // An unreadable stamp file reads as no stamps: logging twice beats staying silent.
        // shortcut: no lock, so a tick and the GUI racing can both log; lock if that shows up.
        var days = (try? BoundedFile.read(url, limit: 256 * 1024, followSymlinks: false))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        let today = SummaryJSONParser.dateFormatter.string(from: now)
        guard days[key] != today else { return false }
        try append(line, in: logsDir)
        days[key] = today
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try AtomicInstall.write(try encoder.encode(days), to: url, mode: 0o600)
        return true
    }
}
