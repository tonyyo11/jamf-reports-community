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

    /// What changed in the Platform checks since their own previous snapshot: nothing without one,
    /// so the first snapshot after pairing is not read as all new. Rows `audit` holds are its own.
    static func platformDrift(
        now: [AuditFinding], before: [AuditFinding]?, auditKeys: Set<String>
    ) -> (new: Set<String>, resolved: [AuditFinding]) {
        guard let before else { return ([], []) }
        let nowKeys = Set(now.map(\.driftKey)).subtracting(auditKeys)
        return (nowKeys.subtracting(before.map(\.driftKey)),
                before.filter { !nowKeys.contains($0.driftKey) && !auditKeys.contains($0.driftKey) })
    }

    private static func rowKey(_ row: [String: Any]) -> String {
        key(category: row["category"] as? String, name: row["name"] as? String)
    }
}
