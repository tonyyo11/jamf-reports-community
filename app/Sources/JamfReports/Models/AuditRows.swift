import Foundation

/// The Health Audit's findings: `pro audit` as the Jamf Pro login, plus the Platform checks that
/// only a Platform API login runs (`ReportEngine.platformAuditKind`), each finding once. The
/// Health Audit screen, the workbook's Audit Summary and the HTML report read them through here.
enum AuditRows {
    /// Whether this workspace's findings take the `audit-platform` snapshot: only while the
    /// Platform kinds run as another profile, so one left from an earlier setup is not shown.
    static func includesPlatform(config: ReportConfig?, workspace: String) -> Bool {
        guard let id = WorkspaceID(workspace) else { return false }
        return ReportEngine.platformRoute(config: config, workspace: id)
            .runsSeparately(from: workspace)
    }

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
    static func drift(
        audit now: [AuditFinding], before: [AuditFinding]?,
        platform platformNow: [AuditFinding], platformBefore: [AuditFinding]?
    ) -> (new: Set<String>, resolved: [AuditFinding]) {
        let nowKeys = Set((now + platformNow).map(\.driftKey))
        let earlier = (before ?? []) + (platformBefore ?? [])
        let earlierKeys = Set(earlier.map(\.driftKey))
        var new: Set<String> = []
        if before != nil { new.formUnion(Set(now.map(\.driftKey)).subtracting(earlierKeys)) }
        if platformBefore != nil {
            new.formUnion(Set(platformNow.map(\.driftKey)).subtracting(earlierKeys))
        }
        var listed: Set<String> = []
        let resolved = earlier.filter {
            !nowKeys.contains($0.driftKey) && listed.insert($0.driftKey).inserted
        }
        return (new, resolved)
    }

    private static func rowKey(_ row: [String: Any]) -> String {
        key(category: row["category"] as? String, name: row["name"] as? String)
    }
}
