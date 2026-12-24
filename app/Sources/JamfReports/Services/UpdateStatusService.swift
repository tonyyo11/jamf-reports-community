import Foundation

/// Reads the latest `pro report update-status` snapshot from the workspace's
/// jamf-cli data directory and prepares it for the `UpdatesView`. Decoupled
/// from the SwiftUI view so it stays unit-testable.
///
/// Handles both summary-only and with-failures shapes. Detects which shape
/// based on presence of `errorDevices` or `failedPlans` arrays.
struct UpdateStatusService: Sendable {

    struct Snapshot: Sendable, Equatable {
        let total: Int
        let planTotal: Int
        let statusBreakdown: [Slice]
        let planStateBreakdown: [Slice]
        var errorDevices: [UpdateErrorDevice]
        var failedPlans: [UpdateFailedPlan]
        let sourceFile: URL?
        let snapshotDate: Date?
        /// Per-kind newest-file dates for the freshness chip row. Keyed by the
        /// on-disk kind name — `update-status` always, plus
        /// `update-device-failures` when the snapshot is a `--scan-failures` run.
        var sourceDates: [String: Date] = [:]
        /// True only when the snapshot came from a `--scan-failures` run.
        /// Without the scan, `errorDevices`/`failedPlans` are empty because
        /// the data was never fetched — NOT because nothing is failing.
        /// KPIs must not render those empty arrays as "0 failures".
        var scanFailuresAvailable: Bool = false
        /// A failure scan file is on disk and could not be read or decoded.
        var scanFailuresUnreadable: Bool = false
        /// The `update-status` folder is a link, a plain file or cannot be listed, its newest entry
        /// is a link, or its newest file does not read or decode, or the data folder set in the
        /// configuration was refused: the summary was not read, and no older file stands in for
        /// it.
        var summaryUnreadable: Bool = false
        /// Why the data folder was refused, when it was: the screen names the setting and
        /// offers no collect, which would refuse the same folder.
        var folderRefusal: WorkspacePaths.DataDirRefusal?
        /// The file carried `plan_total`. Without it `planTotal` is 0 for want of a figure, and
        /// a screen must not read that 0 as "no plans".
        var planTotalReported: Bool = true

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            lhs.total == rhs.total
                && lhs.planTotal == rhs.planTotal
                && lhs.statusBreakdown == rhs.statusBreakdown
                && lhs.planStateBreakdown == rhs.planStateBreakdown
                && lhs.errorDevices.count == rhs.errorDevices.count
                && lhs.failedPlans.count == rhs.failedPlans.count
                && lhs.sourceFile == rhs.sourceFile
                && lhs.snapshotDate == rhs.snapshotDate
                && lhs.sourceDates == rhs.sourceDates
                && lhs.scanFailuresAvailable == rhs.scanFailuresAvailable
                && lhs.scanFailuresUnreadable == rhs.scanFailuresUnreadable
                && lhs.summaryUnreadable == rhs.summaryUnreadable
                && lhs.folderRefusal == rhs.folderRefusal
                && lhs.planTotalReported == rhs.planTotalReported
        }

        /// A snapshot was read and Jamf Pro reported no update statuses and no plans.
        var collectedWithNoData: Bool {
            sourceFile != nil && total == 0 && planTotal == 0 && planTotalReported
        }

        /// Failed/exception plan count derived from `plan_state_summary`,
        /// which every update-status snapshot carries. This is the number the
        /// plan-state donut shows — the "Failing Plans" KPI uses it so the two
        /// can never disagree. PlanCanceled is a user action, not a failure.
        var plansFailedFromStates: Int? { plans { $0.isFailure } }

        /// Completed plan count from `plan_state_summary`, read the way the donut reads a state.
        var plansCompletedFromStates: Int? { plans { $0 == .completed } }

        /// Plans in a state whose kind `matches`; nil when plans exist but no state summary came
        /// with them, since the count is then unknown, not 0.
        private func plans(_ matches: (PlanStateKind) -> Bool) -> Int? {
            guard !planStateBreakdown.isEmpty || (planTotalReported && planTotal == 0)
            else { return nil }
            return planStateBreakdown
                .filter { matches(UpdateStatusService.planStateKind(for: $0.label)) }
                .reduce(0) { $0 + $1.count }
        }

        struct Slice: Sendable, Equatable, Identifiable {
            let label: String
            let count: Int
            let colorHex: UInt32
            var id: String { label }
        }

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            // As `PatchStatusService.Snapshot.cacheSource`.
            if snapshotDate == nil, summaryUnreadable { return .fresh }
            return CacheSource.from(
                snapshotDate: snapshotDate,
                kind: scanFailuresAvailable ? "update-device-failures" : "update-status")
        }

        /// Empty snapshot used when no data file exists for the active profile.
        static let empty = Snapshot(
            total: 0,
            planTotal: 0,
            statusBreakdown: [],
            planStateBreakdown: [],
            errorDevices: [],
            failedPlans: [],
            sourceFile: nil,
            snapshotDate: nil
        )
    }

    /// Returns the newest snapshot for `profile`. Returns `.empty` when no
    /// snapshot exists — that's a normal state pre-first-collect.
    static func load(profile: String) -> Snapshot {
        let found = WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui)
        guard case .success(let dir)? = found else {
            // No workspace has collected nothing; a refused data folder is a read that did not
            // happen, which the screen says apart from "never collected".
            guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
            var refused = Snapshot.empty
            refused.summaryUnreadable = true
            refused.scanFailuresUnreadable = true
            if case .failure(let why)? = found { refused.folderRefusal = why }
            return refused
        }
        return load(dataDir: dir)
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    static func load(dataDir dir: URL) -> Snapshot {
        // The workbook's pick, under every name the scan is saved as.
        let failureKinds = CoreDashboard.updateFailureKinds
        // A link or a plain file where the scan folder should be, a folder that cannot be listed,
        // or a newest entry that is a link is a scan nobody could read, not one never run; the
        // picker would drop that link and let an older scan stand in for it.
        let statusDir = dir.appendingPathComponent("update-status", isDirectory: true)
        let scanFolderUnreadable = CoreDashboard.hasUnusableSnapshotFolder(
            names: failureKinds, dataDir: dir)
        let summaryFolderUnreadable = FileManager.isUnreadableSnapshotFolder(statusDir)
        var snapshot = load(
            statusURL: summaryFolderUnreadable ? nil : FileManager.newestJSONFile(in: statusDir),
            failuresURL: scanFolderUnreadable
                ? nil : CoreDashboard.newestSnapshot(
                names: failureKinds, dataDir: dir, recording: false)
        )
        if scanFolderUnreadable { snapshot.scanFailuresUnreadable = true }
        if summaryFolderUnreadable {
            snapshot.summaryUnreadable = true
            // A scan that stands in for it dated both kinds; the summary's chip is not that date.
            snapshot.sourceDates["update-status"] = nil
        }
        return snapshot
    }

    /// The summary kind lands twice a day; the `--scan-failures` kind lands
    /// weekly under its own directory, which this loader never read before
    /// 2.8.0 — the failed-plan tables stayed empty and the chip read "never"
    /// on every jamf-cli-only workspace. Totals come from the summary when it
    /// exists; the failure arrays only ever come from the scan.
    static func load(statusURL: URL?, failuresURL: URL?) -> Snapshot {
        let scan = failuresURL.flatMap { load(from: $0) }
        let status = statusURL.flatMap { load(from: $0) }
        // A scan that alone could not be read still dates its file below, as a readable one does.
        var merged = status ?? scan ?? .empty
        // A summary file that is there and cannot be read is not a collect never run, and the
        // scan that stands in for it dated the summary's chip: the file's own date replaces that.
        if let statusURL, status == nil {
            merged.summaryUnreadable = true
            merged.sourceDates["update-status"] = FileManager.snapshotDate(of: statusURL)
        }
        if let scan, scan.scanFailuresAvailable {
            merged.errorDevices = scan.errorDevices
            merged.failedPlans = scan.failedPlans
            merged.scanFailuresAvailable = true
            merged.sourceDates["update-device-failures"] =
                scan.sourceDates["update-device-failures"]
        }
        // A file in the scan folder that decodes only as a status report (a malformed
        // `error_devices` does) is not a scan either.
        if let failuresURL, scan?.scanFailuresAvailable != true {
            merged.scanFailuresUnreadable = true
            // The chip shows the newest file on disk, readable or not.
            merged.sourceDates["update-device-failures"] =
                FileManager.snapshotDate(of: failuresURL)
        }
        return merged
    }

    /// Test seam: load directly from an arbitrary file URL.
    static func load(from url: URL) -> Snapshot? {
        guard let data = BoundedFile.readSnapshotLogged(url) else { return nil }

        // Try UpdateFailuresReport first (has more fields)
        if let failuresReport = try? JSONDecoder()
            .decode([UpdateFailuresReport].self, from: data.nullAsEmptyList).first {
            return decode(failures: failuresReport, url: url)
        }

        // Fall back to UpdateStatusReport
        if let statusReport = try? JSONDecoder()
            .decode([UpdateStatusReport].self, from: data.nullAsEmptyList).first {
            return decode(status: statusReport, url: url)
        }

        AppLogger.collect.warning(
            "UpdateStatusService: failed to decode update-status file \(url.lastPathComponent, privacy: .private)"
        )
        return nil
    }

    // MARK: - Internals

    private static func decode(failures: UpdateFailuresReport, url: URL) -> Snapshot {
        let mtime = FileManager.snapshotDate(of: url)

        var sourceDates: [String: Date] = [:]
        if let mtime {
            // A --scan-failures file carries both kinds' data; date both.
            sourceDates["update-status"] = mtime
            sourceDates["update-device-failures"] = mtime
        }

        return Snapshot(
            total: failures.total,
            planTotal: failures.planTotal ?? 0,
            statusBreakdown: makeStatusSlices(from: failures.statusSummary),
            planStateBreakdown: makePlanStateSlices(from: failures.planStateSummary ?? []),
            errorDevices: uniqueByID(failures.errorDevices),
            failedPlans: uniqueByID(failures.failedPlans),
            sourceFile: url,
            snapshotDate: mtime,
            sourceDates: sourceDates,
            scanFailuresAvailable: true,
            planTotalReported: failures.planTotal != nil
        )
    }

    /// A SwiftUI `Table` needs unique row ids; two byte-identical rows say nothing twice.
    private static func uniqueByID<Row: Identifiable>(_ rows: [Row]) -> [Row] {
        var seen = Set<Row.ID>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    private static func decode(status: UpdateStatusReport, url: URL) -> Snapshot {
        let mtime = FileManager.snapshotDate(of: url)

        var sourceDates: [String: Date] = [:]
        if let mtime { sourceDates["update-status"] = mtime }

        return Snapshot(
            total: status.total,
            planTotal: status.planTotal ?? 0,
            statusBreakdown: makeStatusSlices(from: status.statusSummary),
            planStateBreakdown: makePlanStateSlices(from: status.planStateSummary ?? []),
            errorDevices: [],
            failedPlans: [],
            sourceFile: url,
            snapshotDate: mtime,
            sourceDates: sourceDates,
            planTotalReported: status.planTotal != nil
        )
    }

    private static func makeStatusSlices(from summary: [UpdateStatusCount]) -> [Snapshot.Slice] {
        summary.map { item in
            Snapshot.Slice(
                label: item.status,
                count: item.count,
                colorHex: statusColor(for: item.status)
            )
        }
    }

    private static func makePlanStateSlices(from summary: [UpdateStateCount]) -> [Snapshot.Slice] {
        // States still in progress each take their own hue, in the order reported, so two of
        // them are not both blue on the donut.
        var inProgress = 0
        return summary.map { item in
            var color = planStateColor(for: item.state)
            if color == nil {
                color = inProgressHues[inProgress % inProgressHues.count]
                inProgress += 1
            }
            return Snapshot.Slice(label: item.state, count: item.count, colorHex: color ?? 0x007AFF)
        }
    }

    /// How a managed software update status reads, for its colour and its icon alike.
    enum StatusKind: Equatable { case installed, failed, inProgress, other }

    static func statusKind(for status: String) -> StatusKind {
        let upper = status.uppercased()
        switch upper {
        case "INSTALLED": return .installed
        case let s where s.contains("ERROR") || s.contains("FAILED"): return .failed
        case "DOWNLOADING", "INSTALLING", "IDLE": return .inProgress
        default: return .other
        }
    }

    private static func statusColor(for status: String) -> UInt32 {
        switch statusKind(for: status) {
        case .installed: 0x30D158  // green
        case .failed: 0xFF453A  // red
        case .inProgress: 0x007AFF  // blue
        case .other: 0x8E8E93  // gray
        }
    }

    /// Readable label for a plan state: `PlanCompleted` → `Completed`,
    /// `PLAN_FAILED` → `Failed`, `PendingPlanValidation` → `Pending Plan Validation`.
    /// Display only — matching, colouring and exports keep the raw value.
    static func planStateDisplayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let shouting = !trimmed.contains(where: \.isLowercase)
        var words = trimmed
            .split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " })
            .flatMap { camelCaseWords(String($0)) }
        if words.count > 1, words[0].caseInsensitiveCompare("plan") == .orderedSame {
            words.removeFirst()
        }
        guard !words.isEmpty else { return raw }
        // All-caps input carries no word casing to keep; mixed case keeps acronyms (DDM).
        return words
            .map { word -> String in
                shouting ? word.capitalized : word.prefix(1).uppercased() + word.dropFirst()
            }
            .joined(separator: " ")
    }

    /// Splits `PendingPlanValidation` at each lower→upper step, and an acronym
    /// from the word after it (`DDMPlan` → `DDM`, `Plan`).
    private static func camelCaseWords(_ token: String) -> [String] {
        let chars = Array(token)
        var words: [String] = []
        var current = ""
        for (index, char) in chars.enumerated() {
            if !current.isEmpty, char.isUppercase {
                let previous = chars[index - 1]
                let nextIsLower = index + 1 < chars.count && chars[index + 1].isLowercase
                let acronymEnds = previous.isUppercase && nextIsLower
                if previous.isLowercase || previous.isNumber || acronymEnds {
                    words.append(current)
                    current = ""
                }
            }
            current.append(char)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// Blue first, as before; none is a status colour.
    private static let inProgressHues: [UInt32] = [0x007AFF, 0xBF5AF2, 0x64D2FF, 0x5E5CE6, 0xAC8E68]

    /// How a plan state reads, for its colour, its pill and the counts alike.
    enum PlanStateKind: Equatable {
        case completed, failed, exception, canceled, inProgress

        /// A canceled plan is a user action, not a failure: gray on the donut, muted on the
        /// pill and left out of the Failing Plans count.
        var isFailure: Bool { self == .failed || self == .exception }
    }

    /// Case and underscores do not matter: `PlanCompleted`, `PLAN_COMPLETED` and `plancompleted`
    /// are one state.
    static func planStateKind(for state: String) -> PlanStateKind {
        let upper = state.uppercased().filter { $0 != "_" }
        switch upper {
        case "PLANCOMPLETED": return .completed
        case let s where s.contains("PLANFAILED"): return .failed
        case let s where s.contains("PLANEXCEPTION"): return .exception
        case let s where s.contains("PLANCANCELED") || s.contains("PLANCANCELLED"): return .canceled
        default: return .inProgress
        }
    }

    /// The colour of a finished plan state; nil for one still in progress. Failed, exception
    /// and canceled were all red, so the donut showed one red ring for three outcomes.
    static func planStateColor(for state: String) -> UInt32? {
        switch planStateKind(for: state) {
        case .completed: 0x30D158  // green
        case .failed: 0xFF453A  // red
        case .exception: 0xFF9F0A  // orange
        case .canceled: 0x8E8E93  // gray
        case .inProgress: nil
        }
    }
}
