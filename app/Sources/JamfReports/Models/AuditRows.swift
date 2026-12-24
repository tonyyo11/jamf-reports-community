import Foundation

/// The Health Audit's findings: `pro audit` as the Jamf Pro login, plus the Platform checks that
/// only a Platform API login runs (`ReportEngine.platformAuditKind`), each finding once. The
/// Health Audit screen, the workbook's Audit Summary and the HTML report read them through here.
enum AuditRows {
    /// Where this workspace's Platform checks come from.
    enum PlatformSource: Equatable {
        /// The workspace's own `audit` holds them, or it has no Platform API profile.
        case inAudit
        /// They run as another profile, but `audit-platform` is turned off: unknown.
        case turnedOff
        /// The `audit-platform` snapshot holds them.
        case snapshot
        /// Where they run is unknown: config.yaml is there and did not load, or it names a
        /// Platform API profile this Mac cannot use (an invalid name, or one a peer changed in
        /// the shared config.yaml and this Mac has not confirmed).
        case unknown
    }

    /// For a screen's display read: a config.yaml that did not load is unknown, not absent.
    static func platformSource(
        read: (config: ReportConfig?, unreadable: Bool), workspace: String
    ) -> PlatformSource {
        read.unreadable ? .unknown : platformSource(config: read.config, workspace: workspace)
    }

    static func platformSource(config: ReportConfig?, workspace: String) -> PlatformSource {
        guard let id = WorkspaceID(workspace) else { return .inAudit }
        return platformSource(
            route: ReportEngine.platformRoute(config: config, workspace: id),
            workspace: workspace,
            collectSkip: SharedConfigPin.collectSkip(
                configured: config?.jamfCli?.collectSkip, profile: workspace))
    }

    static func platformSource(
        route: PlatformRoute, workspace: String, collectSkip: Set<String>
    ) -> PlatformSource {
        // No Platform profile at all leaves nothing to run; one that is named and unusable is
        // not "no findings".
        if case .unavailable(let why) = route, why != .noProfile {
            return .unknown
        }
        guard route.runsSeparately(from: workspace) else { return .inAudit }
        return collectSkip.contains(ReportEngine.platformAuditKind) ? .turnedOff : .snapshot
    }

    /// The Platform checks' findings for `drift`: none to add when the audit holds them, nil
    /// (unknown) when turned off, when the source is unknown or when `read` cannot read the
    /// snapshot.
    static func platformFindings(
        _ source: PlatformSource, read: () -> [AuditFinding]?
    ) -> [AuditFinding]? {
        switch source {
        case .inAudit: []
        case .turnedOff, .unknown: nil
        case .snapshot: read()
        }
    }

    /// Whether this workspace's findings take the `audit-platform` snapshot: only while the
    /// Platform kinds run as another profile and the source is not turned off, so one left from
    /// an earlier setup, or from before the switch was turned off, is not shown.
    static func includesPlatform(config: ReportConfig?, workspace: String) -> Bool {
        platformSource(config: config, workspace: workspace) == .snapshot
    }

    static func includesPlatform(
        route: PlatformRoute, workspace: String, collectSkip: Set<String>
    ) -> Bool {
        platformSource(route: route, workspace: workspace, collectSkip: collectSkip) == .snapshot
    }

    /// Shown where the Platform checks belong in the findings but their snapshot is missing or
    /// could not be read, so their absence is not read as "no findings".
    static let platformNotReadNote =
        "The Platform API checks are not in these findings: their snapshot is missing or could not be read."

    /// Shown above the Platform checks when the Jamf fleet dashboard, which holds the audit's own
    /// findings, is in the same report.
    static let auditInDashboardNote =
        "The audit's own findings are in the Jamf fleet dashboard above."

    /// Shown where the newest `pro audit` snapshot is not a list of findings (it holds `null`,
    /// whose empty answer is `[]`, or is truncated): damaged, not an audit that found nothing.
    static let auditNotReadNote =
        "The newest audit snapshot is not a list of findings, so its findings are not in this report."

    /// A screen's read of the newest snapshot of a kind.
    enum Newest<Row> {
        /// No snapshot of the kind: it has not run.
        case absent
        /// A list, empty or not: the command ran and returned these rows.
        case rows([Row])
        /// A snapshot is there and is not a list of `Row` (`null`, an object, a scalar, rows of
        /// another shape): neither "never ran" nor "found nothing".
        case notRead
    }

    static func newest<Row: Decodable>(_ data: Data?, of rows: Row.Type) -> Newest<Row> {
        guard let data else { return .absent }
        return (try? JSONDecoder().decode([Row].self, from: data.unwrappingResults))
            .map(Newest.rows) ?? .notRead
    }

    /// When the `audit-platform` snapshot was saved, and whether a later run of it failed: a
    /// failed run leaves the old snapshot on disk, so its counts would read as current.
    struct PlatformStamp: Equatable {
        let date: Date
        let lastRunFailed: Bool

        /// nil without a snapshot date: an absent date is not shown as a made-up one.
        init?(snapshot: Date?, failedAt: Date?) {
            guard let snapshot else { return nil }
            date = snapshot
            lastRunFailed = failedAt.map { $0 > snapshot } ?? false
        }

        /// English text for the workbook and the HTML report.
        var note: String {
            "Platform API checks as of \(ISO8601Time.string(date))"
                + (lastRunFailed ? "; the last run of them failed, so these may be out of date" : "")
        }
    }

    /// The stamp for the snapshot dated `snapshot`, with the failure `StateFileStore` holds for
    /// the kind (`collect` records it; a success clears it).
    static func platformStamp(dataDir: URL, snapshot: Date?) -> PlatformStamp? {
        let state = StateFileStore(directory: dataDir.appendingPathComponent("state"))
        return PlatformStamp(
            snapshot: snapshot,
            failedAt: state.failures(report: ReportEngine.platformAuditKind)?.last)
    }

    /// The category `pro audit --checks platform` gives its rows (captured from jamf-cli 1.38).
    /// A Platform check jamf-cli files under another category would not be recognised.
    static let platformCategory = "platform"

    /// One finding's identity: its category and name, trimmed and lowercased.
    static func key(category: String?, name: String?) -> String {
        [category ?? "", name ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .joined(separator: "|")
    }

    /// `audit`, then the `platform` rows it does not already hold.
    static func merged(_ audit: [[String: Any]], platform: [[String: Any]]) -> [[String: Any]] {
        let held = Set(audit.map(rowKey))
        return audit + platform.filter { !held.contains(rowKey($0)) }
    }

    static func merged(_ audit: [AuditFinding], platform: [AuditFinding]) -> [AuditFinding] {
        let held = Set(audit.map(\.driftKey))
        return audit + platform.filter { !held.contains($0.driftKey) }
    }

    /// What changed since the previous audit. A finding is resolved only when neither the audit
    /// nor the Platform checks hold it now: a merged history can have the Platform rows in either
    /// (a Platform API login's own `audit` includes them). A finding is new only against an
    /// earlier snapshot of its own kind, so the first Platform snapshot is not read as all new.
    /// `platform` nil means the Platform checks were not read or are turned off: their rows, and
    /// earlier Platform rows of the audit, are unknown, so none of them is resolved.
    static func drift(
        audit now: [AuditFinding], before: [AuditFinding]?,
        platform platformNow: [AuditFinding]?, platformBefore: [AuditFinding]?
    ) -> (new: Set<String>, resolved: [AuditFinding]) {
        let nowKeys = Set((now + (platformNow ?? [])).map(\.driftKey))
        let earlier = (before ?? []) + (platformBefore ?? [])
        let earlierKeys = Set(earlier.map(\.driftKey))
        var new: Set<String> = []
        if before != nil { new.formUnion(Set(now.map(\.driftKey)).subtracting(earlierKeys)) }
        if let platformNow, platformBefore != nil {
            new.formUnion(Set(platformNow.map(\.driftKey)).subtracting(earlierKeys))
        }
        let unknown = platformNow == nil
            ? Set((platformBefore ?? []).map(\.driftKey)).union(
                (before ?? []).filter(isPlatformCheck).map(\.driftKey))
            : []
        var listed: Set<String> = []
        let resolved = earlier.filter {
            !nowKeys.contains($0.driftKey) && !unknown.contains($0.driftKey)
                && listed.insert($0.driftKey).inserted
        }
        return (new, resolved)
    }

    private static func isPlatformCheck(_ finding: AuditFinding) -> Bool {
        finding.category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == platformCategory
    }

    private static func rowKey(_ row: [String: Any]) -> String {
        key(category: row["category"] as? String, name: row["name"] as? String)
    }
}
