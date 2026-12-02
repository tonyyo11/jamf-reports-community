import Foundation

/// The Health Audit's findings: `pro audit` as the Jamf Pro login, plus the Platform checks that
/// only a Platform API login runs (`ReportEngine.platformAuditKind`), each finding once. The
/// Health Audit screen, the workbook's Audit Summary and the HTML report read them through here.
enum AuditRows {
    /// Whether this workspace's findings take the `audit-platform` snapshot: only while the
    /// Platform kinds run as another profile and the source is not turned off, so one left from
    /// an earlier setup, or from before the switch was turned off, is not shown.
    static func includesPlatform(config: ReportConfig?, workspace: String) -> Bool {
        guard let id = WorkspaceID(workspace) else { return false }
        return includesPlatform(
            route: ReportEngine.platformRoute(config: config, workspace: id),
            workspace: workspace,
            collectSkip: SharedConfigPin.collectSkip(
                configured: config?.jamfCli?.collectSkip, profile: workspace))
    }

    static func includesPlatform(
        route: PlatformRoute, workspace: String, collectSkip: Set<String>
    ) -> Bool {
        route.runsSeparately(from: workspace)
            && !collectSkip.contains(ReportEngine.platformAuditKind)
    }

    /// Shown where the Platform checks belong in the findings but their snapshot is missing or
    /// could not be read, so their absence is not read as "no findings".
    static let platformNotReadNote =
        "The Platform API checks are not in these findings: their snapshot is missing or could not be read."

    /// The category `pro audit --checks platform` gives its rows.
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
    /// `platform` nil means the Platform checks were not read: their rows, and earlier Platform
    /// rows of the audit, are unknown, so none of them is resolved.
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
