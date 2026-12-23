import Foundation

/// The settings kinds with a change history: after `get` lands, one `history` call reads the
/// newest change. That call never changes the kind's outcome and records no failure or cause in
/// `state/`; its time counts in the kind's `<kind>.took`.
extension ReportEngine {
    static let settingsHistoryKinds: Set<String> = [
        "sso-settings", "client-check-in", "re-enrollment",
    ]

    /// The restricted-software list (jamf-cli 1.38.0+): saved as a record count only, since the
    /// names and ids name the software an organization blocks.
    static let restrictedSoftwareKind = "restricted-software"

    /// Literal command words per kind, so the help-contract test sees each argv.
    static func settingsHistoryArguments(profile: String, kind: String) -> [String] {
        let tail = ["history", "--sort", "date:desc", "--limit", "1", "--output", "json"]
        switch kind {
        case "client-check-in": return ["-p", profile, "pro", "client-check-in"] + tail
        case "re-enrollment": return ["-p", profile, "pro", "re-enrollment"] + tail
        default: return ["-p", profile, "pro", "sso-settings"] + tail
        }
    }

    /// `{get, history, historyError}` for the kind's reducer: `history` is the raw answer, or
    /// null with the cause in `historyError` when the call did not land. Best effort: one call,
    /// no retry, and a run asked to stop skips it; a failure is one `[info]` line.
    static func fillingSettingsHistory(
        kind: String, getPayload: Data, profile: String, supportsQuietFlags: Bool, bin: URL,
        bridge: CLIBridge, kindTimeout: TimeInterval,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async -> Data {
        let history: Any?
        let historyError: String?
        if runStop?() != nil {
            // Not `stopsRun`: that ends the source loop with the stopped-early marker, and
            // this source already landed its `get`.
            history = nil
            historyError = "the run was asked to stop"
        } else {
            let arguments = settingsHistoryArguments(profile: profile, kind: kind)
                + (supportsQuietFlags ? ["--no-hints", "--no-version-check"] : [])
            // jamf-cli's own lines stay out of the run log, so a refusal never reads like a
            // failed `get`. They are still read, for the outage or the locked keychain.
            let stderr = StderrSignalWatcher()
            let result = try? await bridge.runAndCapture(
                executable: bin, arguments: arguments,
                environment: CLIBridge.environmentForJamfCLI(),
                timeout: callTimeout(for: kind, kindTimeout: kindTimeout),
                onLine: stderr.forwarding(to: CLIBridge.noOpOnLine))
            if let (exitCode, data) = result, exitCode == 0,
               let json = jsonPayload(from: data),
               let object = try? JSONSerialization.jsonObject(
                   with: json, options: [.fragmentsAllowed]) {
                history = object
                historyError = nil
            } else {
                history = nil
                historyError = result.map {
                    FailureCause.classify(
                        exitCode: $0.0, stdout: $0.1,
                        sawKeychainLockedOnStderr: stderr.sawKeychainLocked,
                        sawUnreachableOnStderr: stderr.sawUnreachableServer).label
                } ?? "launch failed"
            }
        }
        if let historyError {
            onLine(.init(timestamp: Date(), level: .info,
                text: "[info] \(kind): change history not read (\(historyError))"))
        }
        let get = jsonPayload(from: getPayload).flatMap {
            try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed])
        }
        // A `get` that is not JSON goes through unchanged, so the usual "not JSON" path decides.
        guard let get else { return getPayload }
        let merged: [String: Any] = [
            "get": get, "history": history ?? NSNull(), "historyError": historyError ?? NSNull(),
        ]
        return (try? JSONSerialization.data(withJSONObject: merged)) ?? getPayload
    }
}
