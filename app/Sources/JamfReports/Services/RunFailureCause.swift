import Foundation

/// Why a scheduled run failed, as a closed word the run's status file can hold. A thrown
/// error ends the run with exit 1, so the exit code alone reads "usually a network error" for a
/// rotated secret, a missing jamf-cli or a refused folder alike. Only the word is stored, never
/// a sentence: a headless run has no string table, and a reader of the file shows its own text.
enum RunFailureCause: String, Sendable, CaseIterable {
    case signInRejected
    case permissionDenied
    case timedOut
    case keychainLocked
    case jamfCLIMissing
    case jamfCLITooOld
    case configUnreadable
    case folderRefused
    case diskFull
    /// A backup's alone: jamf-cli's backup exit code says neither an outage nor a refused
    /// sign-in, so its text does.
    case serverUnreachable
    /// `jamf_cli.require_manifest` is on and a saved snapshot failed its check.
    case snapshotCheck

    /// The cause an error that ended a run names, or nil when it names none (an outage, an
    /// unknown error): the row then keeps the exit code's wording. This names the causes a
    /// scheduled run's admin can act on; `CLIBridge.explainOperationError` words more (a rejected
    /// environment ID, an exit 2, 8, 404 or 429), and those stay with the exit code until they
    /// have a word here.
    init?(error: Error) {
        switch error {
        case ReportEngineError.authExpired:
            // Only an engine verdict (every live call a confirmed 401: `authExpired`, or a School
            // or Protect dead run whose every call was) says the credentials were refused:
            // jamf-cli also exits 3 for a server it could not reach while it asked for a token,
            // so a bare exit 3 is not a sign-in failure.
            self = .signInRejected
        case let ReportEngineError.collectFailed(_, exitCode):
            switch exitCode {
            case CLIBridge.exitCodePermissionDenied: self = .permissionDenied
            case CLIBridge.exitCodeTimedOut: self = .timedOut
            default: return nil
            }
        case let ReportEngineError.collectDead(_, _, cause):
            switch cause {
            case .noPermission: self = .permissionDenied
            case .keychainLocked: self = .keychainLocked
            case .credentialsRejected: self = .signInRejected
            case .outage, .rejectedID: return nil
            }
        case ReportEngineError.jamfCLINotFound, CLIBridgeError.executableNotFound:
            self = .jamfCLIMissing
        case ReportEngineError.jamfCLITooOld:
            self = .jamfCLITooOld
        case ReportEngineError.snapshotIntegrityViolation:
            self = .snapshotCheck
        case is ConfigLoader.LoadError, CLIBridgeError.configLoadFailed:
            self = .configUnreadable
        case ReportEngineError.reportFolderUnavailable, CLIBridgeError.workspaceMissing,
             CLIBridgeError.directoryOperationFailed:
            self = .folderRefused
        case CLIBridgeError.notEnoughSpace, CLIBridgeError.diskFull:
            self = .diskFull
        case let failure as ReportWriteFailure:
            self = CLIBridgeError.isDiskFull(failure.underlying) ? .diskFull : .folderRefused
        case let failure as AtomicInstall.OnlyCopyKept:
            self = CLIBridgeError.isDiskFull(failure.underlying) ? .diskFull : .folderRefused
        case let error as WorkspacePaths.PathError:
            switch error {
            case .configReadError: self = .configUnreadable
            case .invalidProfile: return nil
            case .resolutionEscaped, .disallowedAbsolutePath, .worldReadableFolder,
                 .symlinkedSubfolder, .mistyped: self = .folderRefused
            }
        default:
            if CLIBridgeError.isDiskFull(error) {
                self = .diskFull
                return
            }
            // An error that quotes jamf-cli's own text about a locked keychain.
            guard FailureCause.mentionsLockedKeychain(error.englishDescription) else { return nil }
            self = .keychainLocked
        }
    }

    /// Whether trying a failed backup again later the same day could get past it: jamf-cli timed
    /// out, the login keychain was locked, or the server was not reached. Everything else,
    /// wording this app does not know included, waits for a person: no retry, and the card
    /// promises none. A partial export (exit 7) was kept. `exit` is nil for a run that ended on
    /// an error, not on jamf-cli's exit code.
    static func backupRetryCouldHelp(_ cause: RunFailureCause?, exit: Int32?) -> Bool {
        guard exit != CLIBridge.exitCodePartialFailure else { return false }
        return cause == .serverUnreachable || cause == .timedOut || cause == .keychainLocked
    }

    /// The sentence for a row or a banner, in the app's language: `operation` failed, and why.
    /// A permission, a timeout or a failed snapshot check reads as its exit code does.
    func text(operation: String) -> String {
        switch self {
        case .signInRejected:
            L("\(operation) failed: the sign-in was rejected. Check the credentials in Data Sources: a secret or key that was rotated or has expired fails every run until it is replaced there.")
        case .permissionDenied:
            CLIBridge.explainExit(CLIBridge.exitCodePermissionDenied, operation: operation)
        case .timedOut:
            CLIBridge.explainExit(CLIBridge.exitCodeTimedOut, operation: operation)
        case .keychainLocked:
            L("\(operation) failed: \(CLIBridge.keychainLockedDetail)")
        case .jamfCLIMissing:
            L("\(operation) failed: jamf-cli was not found on this Mac, so the run stopped. Install it; the next run starts as normal.")
        case .jamfCLITooOld:
            L("\(operation) failed: the installed jamf-cli is older than this version of \(ProductName.display) can run. Update it in Settings.")
        case .configUnreadable:
            L("\(operation) failed: config.yaml could not be loaded, so the run stopped. Config Doctor says why.")
        case .folderRefused:
            L("\(operation) failed: a folder or file the run uses was refused or could not be created or moved. Check the workspace folder and the folders set in config.yaml, and their permissions.")
        case .diskFull:
            L("\(operation) failed: there was not enough free space on the disk. Free up space, or remove older backups in Backups.")
        case .serverUnreachable:
            L("\(operation) failed: \(FailureCause.unreachableLabel)")
        case .snapshotCheck:
            CLIBridge.explainExit(CLIBridge.exitCodeSnapshotCheck, operation: operation)
        }
    }
}
