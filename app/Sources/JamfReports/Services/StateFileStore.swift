import Foundation
import CryptoKit

/// PR-22 T-5: persistent record of "when did we last successfully fetch
/// jamf-cli report `<kind>`."
///
/// One file per report under the configured state directory:
/// `<state-dir>/<report>.last`. Format is a single line of ISO-8601
/// RFC 3339 UTC at seconds precision (no fractional seconds, no trailing
/// newline). This format was chosen because:
///
/// - Operators can `cat overview.last` and immediately recognize the
///   value. The state files become part of diagnostic bundles and need to
///   be readable without parsing tools.
/// - Seconds precision is enough — cadences are minutes-to-days. Sub-
///   second precision would force a `floor()` at every comparison site
///   to keep the `isDue` boundary stable. Truncating at write time gets
///   the same property for free.
/// - Byte-stable across reads. T-14 hashes state files into the snapshot
///   manifest; ISO-8601 strings hash deterministically as long as the
///   tz suffix and precision stay fixed.
///
/// Reads NEVER throw — missing, empty, malformed, or IO-failed all return
/// `nil` ("never fetched"). The resolver treats `nil` as "due now," so a
/// corrupt state file degrades gracefully into "fetch this report on next
/// collect" rather than crashing the loop.
///
/// Writes ARE allowed to throw because a silent persist failure would
/// cause the next `collect` to refetch the report immediately and the
/// one after that, and so on — the cadence would never stabilize. Callers
/// in T-8 should log the throw rather than swallow it.
///
/// No report-kind validation here. Trust the caller. The kind is whatever
/// `ReportEngine.knownCollectKinds` knows about; validation belongs in
/// the resolver, not in storage.
struct StateFileStore: Sendable {

    /// Directory holding `<report>.last` files. Typically
    /// `WorkspacePaths.stateDir(for:)` but tests pass arbitrary URLs.
    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    // MARK: - Read

    /// Return the timestamp of the last successful fetch of `report`, or
    /// `nil` if no file exists, the file is empty, or the contents cannot
    /// be parsed as ISO-8601. Reads do not throw — `nil` means "treat as
    /// never fetched" and the cadence resolver does the right thing.
    func lastRun(report: String) -> Date? {
        let url = fileURL(for: report)
        guard let raw = BoundedFile.stateText(url, inside: trustedRoot) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ISO8601Time.parse(trimmed)
    }

    /// True when a success, failure or duration file for `report` is there, whether or not
    /// it parses: a collect has tried it.
    func wasAttempted(report: String) -> Bool {
        [fileURL(for: report), failureURL(for: report), tookURL(for: report)]
            .contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Write

    /// Atomically record that `report` was successfully fetched at `date`.
    /// Creates the state directory on first write — first fetch after
    /// `workspace-init` must not fail because the dir doesn't exist yet.
    ///
    /// `date` is truncated to second precision before writing so a
    /// `recordRun → lastRun → isDue` round-trip is stable. Without
    /// truncation, callers who pass `Date()` would see sub-millisecond
    /// drift back across the `elapsed >= cadence` boundary, which would
    /// flap reports near their cadence boundary in/out of "due."
    func recordRun(report: String, at date: Date) throws {
        try makeDirectory()
        let truncated = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
        let body = ISO8601Time.string(truncated)
        guard let data = body.data(using: .utf8) else {
            throw StateFileError.encodingFailed(report: report)
        }
        let url = fileURL(for: report)
        try atomicWrite(data: data, to: url)
        // Keep the state manifest in sync after every write, so the audit flags a .last file
        // changed by something other than this writer (corruption, a sync conflict, an edit
        // that left the manifest alone). The hash is unkeyed: a writer that rewrites both
        // files is not detected (threat model T-21). try? so a manifest failure never undoes
        // the .last write that succeeded; the audit re-runs catch a desync.
        try? rewriteManifest()
    }

    /// Removes `report`'s last-run stamp, so the kind reads as never fetched.
    func clearRun(report: String) {
        try? FileManager.default.removeItem(at: fileURL(for: report))
        try? rewriteManifest()
    }

    // MARK: - Failure tracking (2.8 data-freshness health)

    /// Consecutive-failure record for one report kind.
    struct FailureRecord: Sendable, Equatable {
        let count: Int
        let last: Date
    }

    /// Read the consecutive-failure record for `report`, or nil when the kind
    /// has no recorded failure. Like `lastRun`, reads never throw — a missing
    /// or malformed file means "no known failures".
    func failures(report: String) -> FailureRecord? {
        guard let parts = validFailureFields(report: report),
              let count = Int(parts[0]),
              let date = ISO8601Time.parse(String(parts[1])) else { return nil }
        return FailureRecord(count: count, last: date)
    }

    /// The exit code of the most recent failure for `report`, or nil when there
    /// is no failure record, or the record predates exit-code memory (the
    /// two-field form), or the failure carried no exit code at all (a launch
    /// failure — the process never ran, so there is nothing to remember).
    ///
    /// Distinct from "the kind failed": a caller deciding *how* to react needs
    /// the code, and must be able to tell "auth expired" from "we don't know".
    func lastFailureExitCode(for report: String) -> Int32? {
        guard let parts = validFailureFields(report: report), parts.count == 3 else { return nil }
        return Int32(parts[2])
    }

    /// How many failures in a row ended in a timeout (`CLIBridge.exitCodeTimedOut`, or jamf-cli
    /// giving up on a server that never answered, `FailureCause.serverTimedOut`), newest
    /// included; 0 for
    /// a kind whose last failure was anything else, and for a record that predates the count.
    /// Kept in `<report>.timeouts`, beside the `.fail` file rather than in it: an older build
    /// reads only the two- and three-field forms of `.fail` and would see a longer one as no
    /// record at all.
    ///
    /// Kinds that make the same request share one streak (`sharedRequestKinds`): on a 5,900-Mac
    /// fleet `patch-status` and `patch-device-failures` each waited 12 minutes, twice, on the
    /// one patch-title request neither could get an answer to.
    func consecutiveTimeouts(for report: String) -> Int {
        // While patch-status is collected title by title it no longer makes the shared
        // request, so the failures scan's timeouts are not its own.
        if report == "patch-status", patchByTitleUntil() != nil {
            return ownConsecutiveTimeouts(for: report)
        }
        // Saturating: a count read from a damaged or planted file can be Int.max.
        return Self.sharedRequestKinds(report).reduce(0) {
            let (sum, overflow) = $0.addingReportingOverflow(ownConsecutiveTimeouts(for: $1))
            return overflow ? Int.max : sum
        }
    }

    /// The kinds whose first request is the same one as `report`'s, `report` included.
    static func sharedRequestKinds(_ report: String) -> [String] {
        let patchTitles = ["patch-status", "patch-device-failures"]
        return patchTitles.contains(report) ? patchTitles : [report]
    }

    private func ownConsecutiveTimeouts(for report: String) -> Int {
        guard lastFailureExitCode(for: report) == CLIBridge.exitCodeTimedOut
                || cause(for: report)?.serverTimedOut == true,
              let text = BoundedFile.stateText(timeoutsURL(for: report), inside: trustedRoot),
              let count = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return 0 }
        return max(count, 0)
    }

    /// Whitespace-split fields of `<report>.fail` when the record is
    /// structurally sound: a positive count, a parseable timestamp, and either
    /// the legacy two-field form or the three-field form carrying an exit code.
    /// Anything else reads as no record at all — a corrupt counter must not be
    /// able to silence the alarm it exists to raise.
    /// How long an unforced collect leaves alone a kind whose last failures all timed out.
    /// Under a day: the failure is stamped with its run's start, so a daily schedule that
    /// starts a few seconds earlier the next day must find the hold over.
    static let timeoutHold: TimeInterval = 72_000
    /// The hold once `chronicTimeouts` in a row have timed out: a server that has not answered
    /// for days is tried weekly, not daily, so it stops costing every day's run its wait.
    static let chronicTimeoutHold: TimeInterval = 7 * 86_400
    static let chronicTimeouts = 4

    /// When an unforced collect may try `report` again: `timeoutHold` (20 h) after its last failure,
    /// once `WorkspaceStore.repeatedTimeoutsBeforeBackoff` failures in a row timed out. nil
    /// for any other kind. A landed snapshot clears the count.
    func timeoutHoldUntil(report: String, now: Date = Date()) -> Date? {
        // While patch-status is collected title by title, the failures scan would only wait
        // on the request that does not answer: it has no per-title form.
        if report == "patch-device-failures", let until = patchByTitleUntil() { return until }
        let streak = consecutiveTimeouts(for: report)
        guard streak >= WorkspaceStore.repeatedTimeoutsBeforeBackoff,
              let last = Self.sharedRequestKinds(report)
                .filter({ ownConsecutiveTimeouts(for: $0) > 0 })
                .compactMap({ failures(report: $0)?.last }).max(),
              // A peer can write the state folder: a planted future failure holds nothing.
              last.timeIntervalSince(now) <= SharedWorkspace.clockSkewTolerance
        else { return nil }
        return last.addingTimeInterval(
            streak >= Self.chronicTimeouts ? Self.chronicTimeoutHold : Self.timeoutHold)
    }

    /// How long an advisory kind (refused or not set up) is left alone before a quiet re-probe.
    static let advisoryHold: TimeInterval = 7 * 86_400

    /// A server-health kind whose newest failure is not a fault to fix: the feature is not set
    /// up on the server, or the API role lacks its privilege and it has never landed.
    func isAdvisory(kind: String) -> Bool {
        guard ReportEngine.notSetUpOnExit4Kinds.contains(kind),
              let cause = cause(for: kind) else { return false }
        switch cause.kind {
        case .notConfiguredOnServer:
            // Quiet until its first landing only, for a kind that is quiet that long.
            return !ReportEngine.untilFirstLandingKinds.contains(kind)
                || lastRun(report: kind) == nil
        case .missingPermission:
            return ReportEngine.serverHealthKinds.contains(kind) && lastRun(report: kind) == nil
        default: return false
        }
    }

    /// The advisory server-health kinds of `profile` with the cause on file, for the screens.
    static func advisoryCauses(profile: String) -> [String: FailureCause] {
        guard let dir = try? WorkspacePaths.stateDir(for: profile) else { return [:] }
        let store = StateFileStore(directory: dir)
        return ReportEngine.notSetUpOnExit4Kinds.reduce(into: [:]) { result, kind in
            if store.isAdvisory(kind: kind) { result[kind] = store.cause(for: kind) }
        }
    }

    /// When an unforced collect may re-probe an advisory kind: a week after its last failure.
    func advisoryHoldUntil(report: String, now: Date = Date()) -> Date? {
        guard isAdvisory(kind: report), let last = failures(report: report)?.last,
              // A peer can write the state folder: a planted future stamp holds nothing.
              last.timeIntervalSince(now) <= SharedWorkspace.clockSkewTolerance
        else { return nil }
        return last.addingTimeInterval(Self.advisoryHold)
    }

    private func validFailureFields(report: String) -> [Substring]? {
        guard let raw = BoundedFile.stateText(failureURL(for: report), inside: trustedRoot)
        else { return nil }
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard parts.count == 2 || parts.count == 3,
              let count = Int(parts[0]), count > 0,
              ISO8601Time.parse(String(parts[1])) != nil else { return nil }
        return parts
    }

    /// Increment the consecutive-failure count for `report`.
    ///
    /// Written on the cache-fallback branch of `ReportEngine.collect`, which is
    /// where a per-kind collect failure used to vanish into a log warning. The
    /// count is what lets `DataFreshnessHealth` distinguish a one-off server
    /// hiccup from a kind that has been quietly failing for months.
    ///
    /// Best-effort by design (`try?` at the call site): losing a failure count
    /// must never undo a collect that otherwise succeeded.
    ///
    /// `exitCode` is appended as a third field so the *reason* for the newest
    /// failure survives the run alongside the count. Omitted when the caller has
    /// no code to record (a launch failure), which keeps the record in the
    /// original two-field form and reads back as "unknown" rather than as a
    /// fabricated exit 0.
    func recordFailure(
        report: String, at date: Date, exitCode: Int32? = nil, timedOut: Bool? = nil
    ) throws {
        try makeDirectory()
        // Saturates: a count read back from a damaged file can be Int.max.
        let next = min(failures(report: report)?.count ?? 0, Int.max - 1) + 1
        let truncated = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
        var body = "\(next) \(ISO8601Time.string(truncated))"
        if let exitCode { body += " \(exitCode)" }
        guard let data = body.data(using: .utf8) else {
            throw StateFileError.encodingFailed(report: report)
        }
        try atomicWrite(data: data, to: failureURL(for: report))
        try recordTimeoutStreak(
            report: report, timedOut: timedOut ?? (exitCode == CLIBridge.exitCodeTimedOut))
    }

    /// Counts a timeout on top of the previous failure's streak; any other failure ends it.
    private func recordTimeoutStreak(report: String, timedOut: Bool) throws {
        guard timedOut else {
            try? FileManager.default.removeItem(at: timeoutsURL(for: report))
            return
        }
        let next = min(readTimeoutStreak(report: report), Int.max - 1) + 1
        try atomicWrite(data: Data(String(next).utf8), to: timeoutsURL(for: report))
    }

    /// The stored streak regardless of the `.fail` file, which this write has just replaced.
    private func readTimeoutStreak(report: String) -> Int {
        guard let text = BoundedFile.stateText(timeoutsURL(for: report), inside: trustedRoot)
        else { return 0 }
        return max(Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, 0)
    }

    /// Drop the failure record and its cause for `report` — called on every success so the
    /// count means *consecutive* failures rather than lifetime failures.
    func clearFailures(report: String) {
        try? FileManager.default.removeItem(at: failureURL(for: report))
        try? FileManager.default.removeItem(at: causeURL(for: report))
        try? FileManager.default.removeItem(at: timeoutsURL(for: report))
    }

    /// The result of one collect attempt for a single report kind.
    enum KindOutcome: Sendable {
        /// A snapshot was written to disk. Anything short of that — a non-zero
        /// exit, a launch failure, or exit 0 carrying output that isn't JSON —
        /// is `.failed`, because the operator's question is "is the data
        /// there?", not "did the process return?".
        case landed
        /// `exitCode` is jamf-cli's own code when the process ran, and nil when
        /// it never launched — the two are different diagnoses and the store is
        /// the only place either survives the run.
        case failed(exitCode: Int32?)
    }

    /// Apply one collect attempt's result to this kind's state.
    ///
    /// The two rules that make the counters mean anything live here rather than
    /// at the five `ReportEngine.collect` branches that used to write the store
    /// directly: a landing advances the cadence boundary AND clears the failure
    /// streak, and everything else increments it.
    ///
    /// Consolidating them is also what makes those rules reachable by tests.
    /// `collect` resolves jamf-cli through `ExecutableLocator`, which has no
    /// injectable seam on purpose — the CWD fallback was removed so a planted
    /// binary can never be handed the API secret — so the collect loop itself
    /// cannot be run in the suite. Adding a test-only executable override to
    /// `collect` would reopen exactly that hole, so the bookkeeping moved to
    /// where it can be tested instead.
    ///
    /// Never throws: a state-write failure must not undo a snapshot already on
    /// disk. The worst case is one redundant fetch next cycle. A failed write is logged.
    func record(
        _ outcome: KindOutcome, report: String, at date: Date, cause: FailureCause? = nil
    ) {
        func logged(_ what: String, _ write: () throws -> Void) -> Bool {
            do {
                try write()
                return true
            } catch {
                AppLogger.collect.error(
                    """
                    state: \(what, privacy: .public) of \(report, privacy: .public) not written: \
                    \(error.englishDescription, privacy: .private)
                    """)
                return false
            }
        }
        switch outcome {
        case .landed:
            _ = logged("run") { try recordRun(report: report, at: date) }
            clearFailures(report: report)
        case .failed(let exitCode):
            _ = logged("failure") {
                try recordFailure(
                    report: report, at: date, exitCode: exitCode, timedOut: cause?.isTimeout)
            }
            // A cause left from an earlier failure would mislabel this one: it goes when there is
            // no new cause and when the new one could not be written.
            if let cause,
               logged("cause", { try writeCause(cause, report: report, at: date) }) { return }
            try? FileManager.default.removeItem(at: causeURL(for: report))
        }
    }

    /// The classified cause of `report`'s newest failure (spec §9.3), or nil when none is
    /// recorded. Reads never throw, like `failures(report:)`.
    func cause(for report: String) -> FailureCause? {
        guard let data = BoundedFile.stateData(causeURL(for: report), inside: trustedRoot)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(FailureCause.self, from: data)
    }

    private func writeCause(_ cause: FailureCause, report: String, at date: Date) throws {
        try makeDirectory()
        var stamped = cause
        stamped.recordedAt = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try atomicWrite(data: try encoder.encode(stamped), to: causeURL(for: report))
    }

    /// Per-kind collection state for every kind in `kinds`, for the freshness
    /// evaluator. Kinds with neither a success nor a failure still yield a
    /// state (all-nil) so a never-collected kind is visible rather than absent.
    func collectionStates(for kinds: [String]) -> [KindCollectionState] {
        kinds.map { kind in
            let failure = failures(report: kind)
            return KindCollectionState(
                kind: kind,
                lastSuccess: lastRun(report: kind),
                consecutiveFailures: failure?.count ?? 0,
                lastFailure: failure?.last,
                cause: cause(for: kind)
            )
        }
    }

    // MARK: - Manifest (T-14)

    /// Rebuild `<state-dir>/manifest.json` from the current `.last`
    /// contents. Called from `recordRun` after every successful state
    /// write so the manifest always reflects the latest state.
    ///
    /// The file format matches `SnapshotManifest`'s decoder — algorithm
    /// "sha256", `files` map of filename → hex digest — plus a
    /// `version: 2` field that distinguishes state-aware manifests from
    /// pre-PR-22 Python-written v1 manifests. Verification uses the same
    /// `SnapshotManifest.verify(snapshot:data:)` API as JSON snapshots.
    func rewriteManifest() throws {
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent(
            SnapshotManifest.fileName, isDirectory: false
        )
        guard fm.fileExists(atPath: directory.path) else {
            // Nothing to manifest — clean up any stale file from before
            // the directory was deleted by an operator clearing cache.
            try? fm.removeItem(at: manifestURL)
            return
        }
        let entries = (try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let lastFiles = entries
            .filter { $0.pathExtension == "last" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var files: [String: String] = [:]
        for url in lastFiles {
            guard let data = BoundedFile.stateData(url, inside: trustedRoot) else { continue }
            files[url.lastPathComponent] = Self.sha256Hex(data)
        }

        let payload = StateManifestPayload(
            version: SnapshotManifest.currentSchemaVersion,
            algorithm: "sha256",
            files: files
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(payload)
        try atomicWrite(data: data, to: manifestURL)
    }

    private struct StateManifestPayload: Encodable {
        let version: Int
        let algorithm: String
        let files: [String: String]
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // MARK: - Errors

    enum StateFileError: Error, LocalizedError {
        case encodingFailed(report: String)

        var errorDescription: String? {
            switch self {
            case .encodingFailed(let r):
                "Could not encode state for report '\(r)' as UTF-8"
            }
        }
    }

    // MARK: - Internals

    /// The folder above `directory`: reads open below it, so a `state` folder swapped for a link
    /// is refused rather than followed.
    private var trustedRoot: URL { directory.deletingLastPathComponent() }

    private func fileURL(for report: String) -> URL {
        directory.appendingPathComponent("\(report).last", isDirectory: false)
    }

    /// `.fail` rather than `.last` so `rewriteManifest` — which hashes only
    /// `.last` files — is unaffected by failure bookkeeping.
    private func failureURL(for report: String) -> URL {
        directory.appendingPathComponent("\(report).fail", isDirectory: false)
    }

    /// Until when `patch-status` is collected title by title (`ReportEngine.patchByTitlePeriod`
    /// after the run that last had to); nil when it is not, or the stamp is ahead of now.
    func patchByTitleUntil(now: Date = Date()) -> Date? {
        guard let text = BoundedFile.stateText(patchByTitleURL, inside: trustedRoot),
              let stamp = ISO8601Time.parse(text),
              stamp.timeIntervalSince(now) <= SharedWorkspace.clockSkewTolerance else { return nil }
        return stamp.addingTimeInterval(ReportEngine.patchByTitlePeriod)
    }

    func recordPatchByTitle(at date: Date) {
        try? makeDirectory()
        try? atomicWrite(data: Data(ISO8601Time.string(date).utf8), to: patchByTitleURL)
    }

    func clearPatchByTitle() { try? FileManager.default.removeItem(at: patchByTitleURL) }

    private var patchByTitleURL: URL {
        directory.appendingPathComponent("patch-status.by-title", isDirectory: false)
    }

    /// How many seconds `report`'s last attempt took, landed or not (`<report>.took`, outside
    /// the manifest); nil when none was recorded. `ReportEngine.slowLast` orders a run by it.
    func lastDuration(for report: String) -> Int? {
        BoundedFile.stateText(tookURL(for: report), inside: trustedRoot)
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Best effort: a duration that cannot be written only costs the next run its ordering.
    func recordDuration(report: String, seconds: Int) {
        try? makeDirectory()
        try? atomicWrite(data: Data(String(max(seconds, 0)).utf8), to: tookURL(for: report))
    }

    /// The per-device scan's open round (`device-scan.round`, outside the manifest); nil when
    /// none is open or the file cannot be read, which starts the next round afresh.
    func deviceScanRound() -> DeviceScanRound? {
        BoundedFile.stateData(roundURL, limit: DeviceScanRound.fileLimit, inside: trustedRoot)
            .flatMap { try? JSONDecoder().decode(DeviceScanRound.self, from: $0) }
    }

    func recordDeviceScanRound(_ round: DeviceScanRound) throws {
        try makeDirectory()
        try atomicWrite(data: JSONEncoder().encode(round), to: roundURL)
    }

    func clearDeviceScanRound() {
        try? FileManager.default.removeItem(at: roundURL)
    }

    private var roundURL: URL {
        directory.appendingPathComponent("device-scan.round", isDirectory: false)
    }

    private func tookURL(for report: String) -> URL {
        directory.appendingPathComponent("\(report).took", isDirectory: false)
    }

    /// `<report>.timeouts`: the consecutive-timeout count (see `consecutiveTimeouts`).
    private func timeoutsURL(for report: String) -> URL {
        directory.appendingPathComponent("\(report).timeouts", isDirectory: false)
    }

    /// `<report>.cause.json`; outside the manifest, which hashes `.last` files only.
    private func causeURL(for report: String) -> URL {
        directory.appendingPathComponent("\(report).cause.json", isDirectory: false)
    }

    /// Write `data` to `url` through a staged sibling and an atomic install, so a crash
    /// mid-write leaves the prior contents intact and a link at `url` is replaced.
    /// Owner-only, as `WorkspacePermissionHardener` leaves the workspace.
    private func atomicWrite(data: Data, to url: URL) throws {
        try AtomicInstall.write(data, to: url, mode: 0o600)
    }

    private func makeDirectory() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }
}
