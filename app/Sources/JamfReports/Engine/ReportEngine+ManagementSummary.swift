import Foundation

/// The per-Mac section counts a Jamf Pro day's summary records, each the figure of its
/// Management Health finding; nil when the finding had no figure (its kind not collected or no
/// Mac reported it), so an earlier value stands.
struct ManagementSummaryFigures: Equatable, Sendable {
    /// `identityCertExpiring`.
    var identityCertExpiringCount: Int?
    /// `multipleLocalAdmins`.
    var multipleAdminsCount: Int?
    /// `bootVolumeWarning` plus `bootVolumeCritical`.
    var lowDiskCount: Int?
}

extension ReportEngine {
    /// One `ManagementHealth` over the newest `computers` snapshot and the section snapshots,
    /// built as the workbook builds it (`ManagementReport.health`) with the configured
    /// thresholds; nil when it judged none of the three.
    static func managementSummaryFigures(
        dataDir: URL, thresholds: ThresholdsConfig, now: Date
    ) -> ManagementSummaryFigures? {
        guard let file = FileManager.newestJSONFile(
                  in: dataDir.appendingPathComponent("computers", isDirectory: true)),
              FileManager.snapshotDate(of: file, now: now) != nil,
              let data = BoundedFile.readSnapshotLogged(file),
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let health = ManagementReport.health(
                  computers: rows, rule: thresholds.staleRule,
                  warningDays: thresholds.resolvedCertWarningDays, now: now,
                  sections: MacSectionFacts.load(dataDir: dataDir, now: now),
                  diskLevels: thresholds.resolvedDiskLevels)
        else { return nil }
        let figures = health.figures
        let warning = figures[.bootVolumeWarning]?.count
        let critical = figures[.bootVolumeCritical]?.count
        let result = ManagementSummaryFigures(
            identityCertExpiringCount: figures[.identityCertExpiring]?.count,
            multipleAdminsCount: figures[.multipleLocalAdmins]?.count,
            lowDiskCount: warning.flatMap { warning in critical.map { warning + $0 } })
        return result == ManagementSummaryFigures() ? nil : result
    }
}
