import Foundation

/// The ADE device list (amendment part 1): one `device-enrollments devices <id>` call per
/// instance in the newest `device-enrollment-instances` snapshot of the same local day, merged
/// into one `{instances, results}` payload for `saveCollectedPayload`. The list is the size of
/// the fleet, so each call keeps the run's kind limit, and the walk stops on its first failure:
/// a list that timed out once will time out again.
extension ReportEngine {
    static let adeDevicesKind = "ade-devices"
    static let prestageScopeKind = "computer-prestage-scope"

    /// 1 to 20 ASCII digits: an id a peer-writable snapshot hands to a command line.
    static func isNumericID(_ text: String) -> Bool {
        (1...20).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func adeDevicesArguments(profile: String, id: String) -> [String] {
        ["-p", profile, "pro", "device-enrollments", "devices", id, "--output", "json"]
    }

    enum ADEDevicesWalk {
        case result(KindCollectResult)
        /// No usable instances snapshot of today: nothing run, saved or recorded.
        case skipped
        /// The run was asked to stop between calls: nothing saved, nothing recorded.
        case stopped
    }

    /// The instance ids to walk, or the `[skip]` reason. A missing, unreadable or older-day
    /// snapshot is never read as "no instances".
    static func adeInstanceIDs(dataDir: URL, day: Date) -> (ids: [String]?, skip: String?) {
        let kind = enrollmentInstancesKind
        guard let dir = try? WorkspacePaths.confinedFolder([kind], under: dataDir),
              FileManager.plantedNewestSnapshot(in: dir, fileExtension: "json") == nil,
              let url = FileManager.newestJSONFile(in: dir) else {
            return (nil, "no readable \(kind) snapshot")
        }
        guard let stamp = FileManager.snapshotDate(of: url, now: day),
              Calendar.current.isDate(stamp, inSameDayAs: day) else {
            return (nil, "the \(kind) snapshot is not from today")
        }
        guard let data = BoundedFile.readSnapshotLogged(url),
              let object = try? JSONSerialization.jsonObject(
                  with: data, options: [.fragmentsAllowed]),
              let rows = listRows(of: object) else {
            return (nil, "the \(kind) snapshot could not be read")
        }
        let ids = rows.map { ($0 as? [String: Any]).flatMap { idText($0["id"]) } }
        // One instance the walk cannot address would leave a list that reads as complete.
        guard ids.allSatisfy({ $0.map(isNumericID) == true }) else {
            return (nil, "an instance in the \(kind) snapshot has no usable ID")
        }
        return (Array(Set(ids.compactMap { $0 })).sorted(), nil)
    }

    static func collectADEDevices(
        profile: String, supportsQuietFlags: Bool, bin: URL, bridge: CLIBridge, dataDir: URL,
        recordManifest: Bool, keepAccountNames: Bool, useCachedData: Bool,
        stateStore: StateFileStore?, collectStart: Date, kindTimeout: TimeInterval,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> ADEDevicesWalk {
        let kind = adeDevicesKind
        let (found, skip) = adeInstanceIDs(dataDir: dataDir, day: collectStart)
        guard let ids = found else {
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[skip] \(kind): \(skip ?? "no instances snapshot")"))
            return .skipped
        }
        onLine(.init(timestamp: Date(), level: .info,
                     text: "[info] collecting \(kind) for \(profile)"))
        let start = Date()
        func recordTime() {
            stateStore?.recordDuration(
                report: kind, seconds: Int(Date().timeIntervalSince(start).rounded()))
        }
        var results: [Any] = []
        for id in ids {
            if runStop?() != nil { return .stopped }
            let watcher = StderrSignalWatcher()
            guard let (exitCode, data) = await invokeWithRetry(
                kind: kind, arguments: adeDevicesArguments(profile: profile, id: id),
                supportsQuietFlags: supportsQuietFlags, bin: bin, bridge: bridge,
                timeout: callTimeout(for: kind, kindTimeout: kindTimeout),
                onLine: watcher.forwarding(to: onLine), beforeRetry: { watcher.reset() })
            else {
                recordTime()
                stateStore?.record(.failed(exitCode: nil), report: kind, at: collectStart)
                return .result(KindCollectResult(
                    outcome: CollectOutcome(kind: kind, exitCode: launchFailureExitCode),
                    saved: false))
            }
            // Any failed instance fails the kind (exit 7 included), and the walk stops there.
            if exitCode != 0 {
                recordTime()
                return .result(try recordUnlandedAttempt(
                    kind: kind, exitCode: exitCode, data: data,
                    sawForbidden: watcher.sawForbidden,
                    sawKeychainLocked: watcher.sawKeychainLocked,
                    sawUnreachable: watcher.sawUnreachableServer,
                    exit4MayBeNotSetUp: false, useCachedData: useCachedData,
                    dataDir: dataDir, stateStore: stateStore, collectStart: collectStart,
                    onLine: onLine))
            }
            guard let rows = adeRows(data) else {
                recordTime()
                onLine(.init(timestamp: Date(), level: .warn, text:
                    "[warn] \(kind): instance \(id) answered with another shape, or a count "
                        + "that does not match its rows — snapshot not saved"))
                stateStore?.record(.failed(exitCode: exitCode), report: kind,
                                   at: collectStart, cause: .unexpectedOutput)
                return .result(KindCollectResult(
                    outcome: CollectOutcome(kind: kind, exitCode: exitCode), saved: false))
            }
            results += rows
        }
        let seconds = Int(Date().timeIntervalSince(start).rounded())
        onLine(.init(timestamp: Date(), level: .info, text: "[info] \(kind) took \(seconds)s"))
        stateStore?.recordDuration(report: kind, seconds: seconds)
        let merged: [String: Any] = ["instances": ids.count, "results": results]
        let payload = (try? JSONSerialization.data(withJSONObject: merged)) ?? Data()
        return .result(try saveCollectedPayload(
            kind: kind, data: payload, outcome: CollectOutcome(kind: kind, exitCode: 0),
            isPartialFailure: false, dataDir: dataDir, recordManifest: recordManifest,
            keepAccountNames: keepAccountNames, stateStore: stateStore,
            collectStart: collectStart, onLine: onLine))
    }

    /// One instance's rows: the captured `{totalCount, results}` envelope (its count must match
    /// its rows), a bare array, or `null`. nil for any other shape.
    static func adeRows(_ data: Data) -> [Any]? {
        guard let json = jsonPayload(from: data),
              let object = try? JSONSerialization.jsonObject(
                  with: json, options: [.fragmentsAllowed]),
              let rows = listRows(of: object) else { return nil }
        if let envelope = object as? [String: Any], let total = envelope["totalCount"],
           wholeCount(total) != rows.count {
            return nil
        }
        return rows
    }
}
