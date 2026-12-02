import Foundation

/// The per-Mac record of what the legacy-residue passes did or left:
/// `~/Library/Logs/JamfReports/legacy-cleanup.log`, outside every workspace, since the passes
/// clean this Mac's own files. Lines carry counts and labels, never file contents.
enum LegacyResidueLog {
    static let fileName = "legacy-cleanup.log"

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
}
