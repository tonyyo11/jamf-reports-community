import Foundation

extension CLIBridge {
    /// The longest jamf-cli 1.40 waits on one read that never answers: three attempts of
    /// `--timeout` (120 s) and the 5 s and 10 s pauses between them (`--timeout-retries 2`).
    nonisolated static let jamfCLIRetryWaitCeiling: TimeInterval = 3 * 120 + 5 + 10

    /// jamf-cli's own variable for the number of times it sends a read again. A binary older
    /// than 1.40 ignores an unknown variable, where it would reject an unknown flag.
    nonisolated static let timeoutRetriesKey = "JAMF_CLI_TIMEOUT_RETRIES"

    /// `environment` for a child the app stops after `timeout`. A limit shorter than
    /// `jamfCLIRetryWaitCeiling` (the 180 s lookups, device calls and server-health reads) would
    /// kill jamf-cli in the middle of a retry and lose the error it prints at 120 s, so those
    /// children do not retry. A collect kind (60 minutes), a backup (2 hours) and a call with no
    /// limit keep jamf-cli's default of two. The one place a launch site picks this, so a new
    /// short-limit call cannot forget it (`CLIBridgeRetryBudgetScanTests`).
    nonisolated static func limiting(
        retriesFor timeout: TimeInterval?, in environment: [String: String]
    ) -> [String: String] {
        var limited = environment
        // A long limit keeps jamf-cli's default, so a value passed in is dropped, not forwarded.
        guard let timeout, timeout < jamfCLIRetryWaitCeiling else {
            limited[timeoutRetriesKey] = nil
            return limited
        }
        limited[timeoutRetriesKey] = "0"
        return limited
    }
}
