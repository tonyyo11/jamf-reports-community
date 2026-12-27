import Foundation

/// A report that could not be put in its place: the file, its folder, and the system's own reason.
/// A raw file error tells a run nothing about its cause, and the row then blames the network
/// (`RunFailureCause`); wrapped, it is the folder's cause, or the full disk's.
struct ReportWriteFailure: Error, LocalizedError {
    /// The names of the report and its folder, never a path.
    let file: String
    let folder: String
    let underlying: any Error

    /// The system's short reason, not its whole sentence: that one names the hidden file the
    /// report is staged under, whose random name makes every retry a new failure to the
    /// once-a-day card (`ScheduledRunSignals.failureFingerprint`). It is in the Mac's language,
    /// so text kept in English carries the code too, as `englishDescription` does. The names are
    /// quoted as the system quotes them: the redactor finds a synced folder's organization by its
    /// quote. They can come from config.yaml, so control characters are taken out.
    static func reason(of error: any Error) -> String {
        let system = error as NSError
        // A plain "could not be saved" (Cocoa 512) has none; the error under it does.
        let underneath: [NSError] = system.underlyingErrors.map { $0 as NSError }
        let given = system.localizedFailureReason
            ?? underneath.compactMap(\.localizedFailureReason).first
        var reason = given.map(Localization.oneLine) ?? L("the system gave no reason")
        if Localization.isEnglishOnly {
            reason += " " + Localization.codes(of: system)
            if given != nil, Localization.fileErrorDomains.contains(system.domain) {
                reason = "\(Localization.systemSentenceMarker) \(reason)"
            }
        }
        return reason
    }

    var errorDescription: String? {
        let reason = Self.reason(of: underlying)
        let file = ConfigSchema.fullDisplayText(file).text
        let folder = ConfigSchema.fullDisplayText(folder).text
        return L("“\(file)” could not be written in the folder “\(folder)”: \(reason)")
    }

    /// Runs `write`, the steps that put a report at `url`. Only a file-system error is wrapped: one
    /// of the app's own already says what went wrong.
    static func naming<T>(_ url: URL, _ write: () throws -> T) throws -> T {
        do { return try write() } catch {
            guard [NSCocoaErrorDomain, NSPOSIXErrorDomain].contains((error as NSError).domain)
            else { throw error }
            throw ReportWriteFailure(
                file: url.lastPathComponent,
                folder: url.deletingLastPathComponent().lastPathComponent, underlying: error)
        }
    }
}
