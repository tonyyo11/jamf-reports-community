import CryptoKit
import Foundation

/// Where a workspace's small automation state files live (`DayMarker`, `MetricAlertLedger`).
/// Normally `<workspace>/automation/<file>`. When `automation` is refused (a symbolic link), the
/// file moves to this Mac's Application Support, keyed by the workspace, so once-per-day and
/// once-per-hour de-duplication still works: reading a refused file as "sent" muted alerts, and
/// reading it as "not sent" repeated them on every 300 s wake.
enum AutomationStateFile {

    /// True when the workspace's `automation` folder is refused by `WorkspacePaths.confinedFolder`.
    static func isRefused(in workspace: URL) -> Bool {
        (try? WorkspacePaths.confinedFolder(["automation"], under: workspace)) == nil
    }

    static func url(named fileName: String, in workspace: URL) -> URL {
        // A linked folder keeps this Mac's state here too, as a refused `automation` does;
        // `isRefused` stays about that folder alone, which Config Doctor names.
        if WorkspacePaths.linkedRunWarning(workspace: workspace) != nil {
            return fallbackURL(named: fileName, in: workspace)
        }
        do {
            return try WorkspacePaths.confinedFolder(["automation"], under: workspace)
                .appendingPathComponent(fileName)
        } catch {
            // The folder name only: the workspace path is not for the log.
            AppLogger.collect.warning(
                "\("automation", privacy: .public) folder refused; its state is kept on this Mac")
            return fallbackURL(named: fileName, in: workspace)
        }
    }

    /// Creates the folder if needed (0700) and writes atomically, owner-only (0600).
    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try AtomicInstall.write(data, to: url, mode: 0o600)
    }

    // MARK: - Exclusive claim

    /// Creates `url` with `O_CREAT|O_EXCL|O_NOFOLLOW` (0600): true when this caller made it, false
    /// when it exists and is younger than `staleAfter`. An older file belongs to a sender that
    /// died, so it is removed and the claim retried once; so is one dated more than
    /// `SharedWorkspace.clockSkewTolerance` ahead of `now`, which would otherwise never age. A
    /// folder at the name is never entered or removed: it throws, because nothing here can
    /// make that name a claim. Two callers that take the same stale claim in the same instant can
    /// both win; that needs a crash first and costs one card.
    static func claimExclusively(
        _ url: URL, staleAfter: TimeInterval, now: Date = Date()
    ) throws -> Bool {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        for attempt in 0..<2 {
            let descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
            if descriptor >= 0 {
                close(descriptor)
                return true
            }
            guard errno == EEXIST else { throw claimError(url, String(cString: strerror(errno))) }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }   // gone meanwhile: retry
            guard info.st_mode & S_IFMT != S_IFDIR else {
                throw claimError(url, "a folder is at the claim name")
            }
            let age = now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec)
            let dated = age < -SharedWorkspace.clockSkewTolerance
            guard dated || age >= staleAfter, attempt == 0 else { return false }
            guard unlink(url.path) == 0 else {
                throw claimError(url, "cannot remove it: " + String(cString: strerror(errno)))
            }
        }
        return false
    }

    /// The app's words, so not a Cocoa error: shared text cuts a Cocoa error's sentence.
    private struct ClaimError: LocalizedError { let errorDescription: String? }

    private static func claimError(_ url: URL, _ reason: String) -> ClaimError {
        ClaimError(errorDescription: "claim \(url.lastPathComponent): \(reason)")
    }

    static func releaseClaim(_ url: URL) {
        unlink(url.path)
    }

    // MARK: - Fallback

    private static var fallbackFolder: URL {
        AppSupport.directory().appendingPathComponent("automation-fallback", isDirectory: true)
    }

    /// Keyed by a SHA-256 of the resolved workspace path and the file name, so two workspaces
    /// never share a file and no path appears in the name.
    private static func fallbackURL(named fileName: String, in workspace: URL) -> URL {
        let key = workspace.resolvingSymlinksInPath().standardizedFileURL.path + "\n" + fileName
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }
        return fallbackFolder.appendingPathComponent(digest.joined() + ".state")
    }
}
