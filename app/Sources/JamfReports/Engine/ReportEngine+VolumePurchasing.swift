import Foundation

/// Volume purchasing locations: the list, and a `get` for a location whose list row lacks the
/// token expiry or licence counts (one Jamf Pro 11.34 server left them off the list).
extension ReportEngine {
    static let volumePurchasingKind = "volume-purchasing-locations"
    /// The most locations one run fetches one by one; the summary keeps as many `vpp:` keys.
    static let maxVolumePurchasingDetails = 20
    /// The fields only `get` may carry.
    static let volumePurchasingDetailKeys = [
        "tokenExpiration", "totalPurchasedLicenses", "totalUsedLicenses",
    ]

    /// How long the `get` walk may keep starting calls. `runStop` bounds a scheduled run only;
    /// this bounds a GUI collect too, which holds the tick lock while it walks.
    @TaskLocal static var volumePurchasingWalkBudget: TimeInterval = serverHealthTimeout

    static func volumePurchasingGetArguments(profile: String, id: String) -> [String] {
        ["-p", profile, "pro", "volume-purchasing-locations", "get", id, "--output", "json"]
    }

    /// An id from a jamf-cli row as text: a string as given (trimmed) or a whole number, so `2`
    /// and `"2"` are one location or instance (the `get` match and the reductions read it here).
    static func idText(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return wholeCount(value).map(String.init)
    }

    enum VolumePurchasingDetail {
        /// The list to save, with what `get` added.
        case payload(Data)
        /// A `get` failed: this is the kind's result, and nothing is saved.
        case unlanded(KindCollectResult)
        /// The run was asked to stop between calls: nothing saved, nothing recorded.
        case stopped
    }

    /// Fills each list row that lacks a detail field from `get <id>`, one call at a time. A list
    /// it cannot read goes back unchanged, so the usual "not JSON" and reduction paths decide.
    static func fillingVolumePurchasingDetails(
        payload: Data, profile: String, supportsQuietFlags: Bool, bin: URL, bridge: CLIBridge,
        kindTimeout: TimeInterval, useCachedData: Bool, dataDir: URL,
        stateStore: StateFileStore?, collectStart: Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> VolumePurchasingDetail {
        let kind = volumePurchasingKind
        guard let json = jsonPayload(from: payload),
              let object = try? JSONSerialization.jsonObject(
                  with: json, options: [.fragmentsAllowed]),
              var rows = listRows(of: object) else { return .payload(payload) }
        let lacking = rows.indices.filter { index in
            guard let row = rows[index] as? [String: Any] else { return false }
            return volumePurchasingDetailKeys.contains { row[$0] == nil || row[$0] is NSNull }
        }
        guard !lacking.isEmpty else { return .payload(payload) }
        if lacking.count > maxVolumePurchasingDetails {
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] \(kind): fetched \(maxVolumePurchasingDetails) of \(lacking.count) "
                    + "locations lacking fields"))
        }
        var gone: Set<Int> = []
        var unaskable = 0
        let walkStart = Date()
        let walked = Array(lacking.prefix(maxVolumePurchasingDetails))
        for (position, index) in walked.enumerated() {
            // Past the budget the rest land with their fields left out (not reported).
            if Date().timeIntervalSince(walkStart) >= volumePurchasingWalkBudget {
                onLine(.init(timestamp: Date(), level: .info, text:
                    "[info] \(kind): asked for \(position) of \(walked.count) locations within "
                        + "\(Int(volumePurchasingWalkBudget)) s; the rest read as not reported"))
                break
            }
            guard var row = rows[index] as? [String: Any],
                  let id = idText(row["id"]),
                  // The id is server data in a positional slot: never a flag.
                  isSafeKeyPart(id), CLIBridge.isSafeDeviceIdentifier(id) else {
                unaskable += 1
                continue
            }
            if runStop?() != nil { return .stopped }
            let watcher = StderrSignalWatcher()
            guard let (exitCode, data) = await invokeWithRetry(
                kind: kind, arguments: volumePurchasingGetArguments(profile: profile, id: id),
                supportsQuietFlags: supportsQuietFlags, bin: bin, bridge: bridge,
                timeout: callTimeout(for: kind, kindTimeout: kindTimeout),
                onLine: watcher.forwarding(to: onLine), beforeRetry: { watcher.reset() })
            else {
                stateStore?.record(.failed(exitCode: nil), report: kind, at: collectStart)
                return .unlanded(KindCollectResult(
                    outcome: CollectOutcome(kind: kind, exitCode: launchFailureExitCode),
                    saved: false))
            }
            if exitCode == CLIBridge.exitCodeNotFound {
                // Deleted between the list and the `get`: the location is gone, not the feature.
                onLine(.init(timestamp: Date(), level: .info, text:
                    "[info] \(kind): location \(id) no longer exists — left out"))
                gone.insert(index)
                continue
            }
            guard exitCode == 0, !data.isEmpty else {
                return .unlanded(try recordUnlandedAttempt(
                    kind: kind, exitCode: exitCode, data: data,
                    sawForbidden: watcher.sawForbidden,
                    sawKeychainLocked: watcher.sawKeychainLocked,
                    sawUnreachable: watcher.sawUnreachableServer, useCachedData: useCachedData,
                    dataDir: dataDir, stateStore: stateStore, collectStart: collectStart,
                    onLine: onLine))
            }
            guard let detailJSON = jsonPayload(from: data),
                  let detail = (try? JSONSerialization.jsonObject(
                      with: detailJSON, options: [.fragmentsAllowed])) as? [String: Any],
                  idText(detail["id"]) == id else {
                onLine(.init(timestamp: Date(), level: .warn, text:
                    "[warn] \(kind): location \(id) answered with another shape — "
                        + "snapshot not saved"))
                stateStore?.record(.failed(exitCode: exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return .unlanded(KindCollectResult(
                    outcome: CollectOutcome(kind: kind, exitCode: exitCode), saved: false))
            }
            for key in volumePurchasingDetailKeys
            where (row[key] == nil || row[key] is NSNull) && !(detail[key] is NSNull) {
                if let value = detail[key] { row[key] = value }
            }
            rows[index] = row
        }
        if unaskable > 0 {
            // An [info] line, not [partial]: like the cap, a retry cannot ask for these ids.
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] \(kind): \(unaskable) location(s) have an id that cannot be asked for; "
                    + "their fields read as not reported"))
        }
        let kept = rows.indices.filter { !gone.contains($0) }.map { rows[$0] }
        guard let merged = try? JSONSerialization.data(withJSONObject: kept) else {
            return .payload(payload)
        }
        return .payload(merged)
    }
}
