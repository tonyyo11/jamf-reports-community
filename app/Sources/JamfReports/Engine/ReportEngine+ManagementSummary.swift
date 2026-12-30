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
    /// The four `{met, of}` shares Trends and the alert keys read; nil when none was judged.
    var management: ManagementSummary?
}

/// The `management` object of a Jamf Pro day's summary: four `{met, of}` shares over the managed
/// Macs that reported the field, and the definition they were counted under. A share no Mac
/// reported is absent, never 0 of 0, and a day written before this object has none (a gap on
/// Trends, never 0).
struct ManagementSummary: Codable, Equatable, Sendable {
    /// What `basis` pins: the managed-Macs population (`ManagementHealth.init`'s filter, which
    /// reads `BinaryMissing.isMissing` and `isUnmanaged`, so a Mac that never checked in or is
    /// never inventoried is out of it), the four source fields (`mdmProfileExpiration`, `userApprovedMDM`, `enrolledViaADE`,
    /// `attestationStatus`) and the hardware-that-cannot-attest exclusion. A change to
    /// `addProfile`, `addFlags`, `addAttestation` or that filter bumps it, so Trends and alerts
    /// never compare two definitions. No config value moves these shares. "1" counted one
    /// record per raw `computers` row, "2" counted one per Mac (`ManagementReport.merged`), "3"
    /// also says whether `device-compliance` completed the Macs (`basis(withCompliance:)`), "4"
    /// leaves out a never-checked-in Mac that `computers` calls managed and `device-compliance`
    /// calls unmanaged (`DeviceInventoryRecord.unmanagedInAnySource`).
    static let definition = "4"

    /// The marker a day carries: the definition, with `+compliance` when the compliance snapshot
    /// completed the Macs' dates and flags. A day with no readable compliance snapshot counts
    /// the Macs from `computers` alone, a different measurement, so Trends breaks the line there
    /// and a drop alert never fires on the change.
    static func basis(withCompliance: Bool) -> String {
        withCompliance ? definition + "+compliance" : definition
    }

    /// Text from a file a peer can write: compared, never shown, read as nil past this length.
    static let maxBasisLength = 64

    /// The definition the shares were counted under (`definition` when written by this build).
    var basis: String?
    /// Managed Macs whose MDM profile has not expired, of those with a known expiry.
    var mdmProfileNotExpired: MobileSummary.Share?
    /// Managed Macs with user-approved MDM, of those that reported it.
    var userApprovedMdm: MobileSummary.Share?
    /// Managed Macs enrolled through Automated Device Enrollment, of those that reported it.
    var automatedEnrollment: MobileSummary.Share?
    /// Managed Macs whose attestation succeeded, of those that can attest and reported a status.
    var attested: MobileSummary.Share?

    var shares: [MobileSummary.Share] {
        [mdmProfileNotExpired, userApprovedMdm, automatedEnrollment, attested].compactMap { $0 }
    }

    /// Whether a share can be true: counts that are not negative, no more met than judged, and
    /// none past `SummaryJSONParser.maxSummaryNumber`. The reader keeps no other share.
    static func isPlausible(_ share: MobileSummary.Share) -> Bool {
        share.met >= 0 && share.met <= share.of && share.of <= SummaryJSONParser.maxSummaryNumber
    }
}

// The memberwise init stays: initializers declared in an extension do not remove it.
extension ManagementSummary {
    /// The four shares of one `ManagementHealth`, the calculator the Health Audit card and the
    /// workbook read; nil when it judged none of them. The workbook, the HTML report and this
    /// summary read one record per Mac (`ManagementReport.merged`), as the card does. The basis
    /// is the computers-only one; a caller that merged `device-compliance` rows in sets
    /// `basis(withCompliance:)`.
    init?(health: ManagementHealth) {
        func share(_ finding: ManagementHealth.Finding, inverted: Bool) -> MobileSummary.Share? {
            health.figures[finding].map { figure in
                let met = inverted ? figure.evaluated - figure.count : figure.count
                return MobileSummary.Share(met: met, of: figure.evaluated)
            }
        }
        basis = Self.definition
        mdmProfileNotExpired = share(.profileExpired, inverted: true)
        userApprovedMdm = share(.notUserApproved, inverted: true)
        automatedEnrollment = share(.notEnrolledViaADE, inverted: true)
        attested = share(.attested, inverted: false)
        if shares.isEmpty { return nil }
    }

    /// A value that is not an object throws (the day reads it as no object, never as a refused
    /// day); a figure that does not read, or cannot be true (`isPlausible`), costs its own line
    /// (`RecordedFleetScope` reads its counts the same way).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func share(_ key: CodingKeys) -> MobileSummary.Share? {
            let value = (try? container.decodeIfPresent(MobileSummary.Share.self, forKey: key))
                ?? nil
            return value.flatMap { Self.isPlausible($0) ? $0 : nil }
        }
        let text = (try? container.decodeIfPresent(String.self, forKey: .basis)) ?? nil
        basis = text.flatMap { !$0.isEmpty && $0.count <= Self.maxBasisLength ? $0 : nil }
        mdmProfileNotExpired = share(.mdmProfileNotExpired)
        userApprovedMdm = share(.userApprovedMdm)
        automatedEnrollment = share(.automatedEnrollment)
        attested = share(.attested)
    }
}

extension ReportEngine {
    /// The newest `device-compliance` rows (`CoreDashboard.newestComplianceSnapshot`, the pick the
    /// workbook and the HTML report make) under the age rule `computers` is read by, which
    /// complete the Macs' dates and flags as on the card. None when the report was not collected
    /// or is past the limit; none, with a line in the run's log, when it is there and does not
    /// read as a list. An empty newest list is the answer, not a reason to read an older one. The
    /// file's day comes with the rows, which a count of days in them is true on.
    private static func managementCompliance(
        dataDir: URL, landed: Set<String>, maxCacheAgeHours: Int, now: Date,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> (rows: [[String: Any]], date: Date?) {
        guard let file = CoreDashboard.newestComplianceSnapshot(dataDir: dataDir) else {
            return ([], nil)
        }
        let kind = CoreDashboard.spelling(of: file, in: CoreDashboard.complianceKinds)
            ?? CoreDashboard.complianceKinds[0]
        guard (try? requireWithinCacheAge(
            file, kind: kind, maxCacheAgeHours: landed.contains(kind) ? 0 : maxCacheAgeHours,
            now: now)) != nil
        else { return ([], nil) }
        guard let rows = snapshotRows(
            BoundedFile.readNewestSnapshotLogged(
                file, kind: CoreDashboard.complianceKinds, inside: dataDir),
            kinds: CoreDashboard.complianceKinds)
        else {
            ManagementReport.noteComplianceUnreadable(onLine: onLine)
            return ([], nil)
        }
        return (rows, FileManager.snapshotDate(of: file, now: now))
    }

    /// One `ManagementHealth` over the newest `computers` snapshot and the section snapshots,
    /// built as the workbook builds it (`ManagementReport.health`) with the configured
    /// thresholds; nil when it judged none of the three counts or four shares, or when
    /// `computers` did not land this run and its newest snapshot is past `maxCacheAgeHours`
    /// (`<= 0` is no limit), as the server-health figures refuse an old snapshot. The per-Mac
    /// section snapshots count at any age (`MacSectionFacts.load`).
    static func managementSummaryFigures(
        dataDir: URL, thresholds: ThresholdsConfig, landed: Set<String>, maxCacheAgeHours: Int,
        now: Date, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> ManagementSummaryFigures? {
        // The shared age rule (`latestSnapshotURL`), as the server-health figures apply it; a
        // snapshot that landed this run is current whatever the limit.
        guard let file = try? latestSnapshotURL(
                  kind: "computers", dataDir: dataDir,
                  maxCacheAgeHours: landed.isDisjoint(with: CoreDashboard.computersKinds)
                      ? maxCacheAgeHours : 0, now: now),
              FileManager.snapshotDate(of: file, now: now) != nil,
              let data = BoundedFile.readNewestSnapshotLogged(
                  file, kind: CoreDashboard.computersKinds, inside: dataDir),
              let rows = (try? JSONSerialization.jsonObject(with: data.unwrappingResults))
                  as? [[String: Any]]
        else { return nil }
        let compliance = managementCompliance(
            dataDir: dataDir, landed: landed, maxCacheAgeHours: maxCacheAgeHours,
            now: now, onLine: onLine)
        guard let health = ManagementReport.health(
            computers: rows, compliance: compliance.rows, complianceDate: compliance.date,
            rule: thresholds.staleRule,
            warningDays: thresholds.resolvedCertWarningDays, checkInsAsOf: .now(now), now: now,
            sections: MacSectionFacts.load(dataDir: dataDir, now: now),
            diskLevels: thresholds.resolvedDiskLevels, onLine: onLine)
        else { return nil }
        var management = ManagementSummary(health: health)
        management?.basis = ManagementSummary.basis(withCompliance: !compliance.rows.isEmpty)
        let figures = health.figures
        let warning = figures[.bootVolumeWarning]?.count
        let critical = figures[.bootVolumeCritical]?.count
        let result = ManagementSummaryFigures(
            identityCertExpiringCount: figures[.identityCertExpiring]?.count,
            multipleAdminsCount: figures[.multipleLocalAdmins]?.count,
            lowDiskCount: warning.flatMap { warning in critical.map { warning + $0 } },
            management: management)
        return result == ManagementSummaryFigures() ? nil : result
    }
}
