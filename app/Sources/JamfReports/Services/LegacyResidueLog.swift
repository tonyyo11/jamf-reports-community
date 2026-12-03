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
        // A folder launchd made before 2.8 at the default mode is tightened too.
        try WorkspacePaths.makeOwnerOnlyFolder(logsDir)
        try FleetReportEmitter.appendLog(line, in: logsDir, fileName: fileName)
    }

    /// `append`, at most once per local day for `key`; true when it logged. The day is stamped
    /// BEFORE the line is written (as `claimDay` does), and a day that cannot be stamped appends
    /// nothing: it would repeat on every wake until the log's 1 MB cap emptied it.
    @discardableResult
    static func appendOncePerDay(
        key: String, _ line: String, now: Date = Date(), in logsDir: URL = logsDirectory(),
        appSupport: URL = AppSupport.directory()
    ) throws -> Bool {
        let url = appSupport.appendingPathComponent(daysFileName)
        // An unreadable stamp file reads as no stamps: logging twice beats staying silent.
        // shortcut: no lock, so a tick and the GUI racing can both log; lock if that shows up.
        var days = readDays(url)
        let today = SummaryJSONParser.dateFormatter.string(from: now)
        guard days[key] != today else { return false }
        days[key] = today
        try writeDays(days, to: url)
        try append(line, in: logsDir)
        return true
    }

    /// True at most once per local day for `key`, with the day stamped first in the file
    /// `appendOncePerDay` keeps. False when the day cannot be stamped, so a pass that skips on
    /// false does not run on every wake while Application Support cannot be written.
    static func claimDay(
        key: String, now: Date = Date(), appSupport: URL = AppSupport.directory()
    ) -> Bool {
        let url = appSupport.appendingPathComponent(daysFileName)
        var days = readDays(url)
        let today = SummaryJSONParser.dateFormatter.string(from: now)
        guard days[key] != today else { return false }
        days[key] = today
        do { try writeDays(days, to: url) } catch { return false }
        return true
    }

    private static func readDays(_ url: URL) -> [String: String] {
        (try? BoundedFile.read(url, limit: 256 * 1024, followSymlinks: false))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private static func writeDays(_ days: [String: String], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try AtomicInstall.write(try encoder.encode(days), to: url, mode: 0o600)
    }
}
