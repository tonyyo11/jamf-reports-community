import Foundation

/// The settings kinds with a change history: after `get` lands, one `history` call reads the
/// newest change. That call never changes the kind's outcome and records nothing in `state/`.
extension ReportEngine {
    static let settingsHistoryKinds: Set<String> = [
        "sso-settings", "client-check-in", "re-enrollment",
    ]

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
    /// null with the cause in `historyError` when the call did not land.
    static func fillingSettingsHistory(
        kind: String, getPayload: Data, profile: String, supportsQuietFlags: Bool, bin: URL,
        bridge: CLIBridge, kindTimeout: TimeInterval,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async -> Data {
        let result = await invokeWithRetry(
            kind: kind, arguments: settingsHistoryArguments(profile: profile, kind: kind),
            supportsQuietFlags: supportsQuietFlags, bin: bin, bridge: bridge,
            timeout: callTimeout(for: kind, kindTimeout: kindTimeout), onLine: onLine)
        let history: Any?
        let historyError: String?
        if let (exitCode, data) = result, exitCode == 0,
           let json = jsonPayload(from: data),
           let object = try? JSONSerialization.jsonObject(
               with: json, options: [.fragmentsAllowed]) {
            history = object
            historyError = nil
        } else {
            history = nil
            historyError = result.map {
                FailureCause.classify(exitCode: $0.0, stdout: $0.1).label
            } ?? "launch failed"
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
