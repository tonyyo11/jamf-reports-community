import Foundation

/// What the workbook's Management Health tab and the HTML report print from
/// `ManagementHealth`: the one place report rows are chosen, so neither counts for itself.
enum ManagementReport {
    typealias Finding = ManagementHealth.Finding

    /// The Macs of a raw `computers` snapshot, one record per Mac, and which Mac each raw row is.
    struct Merged {
        let records: [DeviceInventoryRecord]
        /// A raw row's `rowKey` to the id of its record. A key that rows of two Macs share is
        /// absent, so a lookup never names the wrong Mac.
        let owners: [String: String]
    }

    /// One record per Mac from a raw `computers` snapshot, merged as the Devices load merges them
    /// (`DeviceRecordMerger`), so two rows with one Jamf ID count once, as the Health Audit card
    /// counts them; one serial on two Jamf IDs stays two Macs there and here. The newest
    /// `device-compliance` rows (`compliance`) go in too, as on the card: a check-in date or
    /// managed flag the `computers` row lacks and they carry decides whether a Mac has the Jamf
    /// binary and is managed. A Mac only they list has no management fields and is not one of the
    /// Macs the shares count, so it is left out of `records`. A Mac whose rows disagree about its
    /// management facts keeps none (it stays in the managed population and is in no share). A row
    /// that fits more than one Mac is left out, as in the Devices load, and the run's log
    /// (`onLine`) and the app log say how many (counts only). `complianceDate` is the day of the
    /// `compliance` snapshot, which a check-in day count is true on (`ContactGap`); nil when the
    /// file's date is unreadable, which leaves the counts with no time.
    static func merged(
        computers: [[String: Any]], compliance: [[String: Any]], complianceDate: Date?, now: Date,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> Merged {
        let merger = DeviceInventoryService.records(
            computerRows: computers, complianceRows: compliance, snapshotDate: now,
            complianceDate: complianceDate)
        // The lines go to the log and the run, which stay English.
        let leftOut = Localization.english {
            DeviceInventoryService.leftOutWarnings(merger.leftOutRows)
        }
        for line in leftOut {
            AppLogger.event(.report, .notice, "management health: \(line)")
            onLine?(.init(
                timestamp: Date(), level: .warn, text: "[warn] Management Health: \(line)"))
        }
        var owners: [String: String] = [:]
        var shared: Set<String> = []
        for (dates, index) in zip(merger.computerDates, merger.computerRecordIndex) {
            guard let index else { continue }
            let key = rowKey(dates), id = merger.records[index].id
            if let known = owners[key], known != id { shared.insert(key) } else { owners[key] = id }
        }
        // Judged from their dates: the merge counted check-in days at its own clock.
        return Merged(
            records: merger.computersRecords.map(FleetDeviceStore.judged),
            owners: owners.filter { !shared.contains($0.key) })
    }

    /// Said once when a `device-compliance` snapshot is there and does not read as a list: the
    /// Macs are then counted from the `computers` snapshot alone, which can move a Mac in or out
    /// of the managed population.
    static func noteComplianceUnreadable(onLine: (@Sendable (CLIBridge.LogLine) -> Void)?) {
        let line = "the device-compliance snapshot could not be read; the Macs are counted from "
            + "the computers snapshot alone."
        AppLogger.event(.report, .notice, "management health: \(line)")
        onLine?(.init(timestamp: Date(), level: .warn, text: "[warn] Management Health: \(line)"))
    }

    /// What names a raw row across the merge and the list that is built from other rows of the
    /// same file: its Jamf ID, serial and name. A record's id gains a `#` suffix when another Mac
    /// holds the same serial, and a raw row's cannot, so the id is no key for a row.
    static func rowKey(_ dates: ComputerDates) -> String {
        [dates.jamfID, dates.serial, dates.name]
            .map { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .joined(separator: "\u{1F}")
    }

    /// The health of the Macs in a raw `computers` snapshot, one per Mac (`merged`); nil with no
    /// rows or no field judged. A Mac with a check-in date is aged from its latest date to
    /// `checkInsAsOf`; `complianceDate`, the day of the `compliance` file, matters only for a Mac
    /// with none, whose count of days has no time without it. It has no default, so a caller says
    /// which day it has (nil with no compliance rows or no date).
    static func health(
        computers: [[String: Any]], compliance: [[String: Any]], complianceDate: Date?,
        rule: StaleRule, warningDays: Int, checkInsAsOf: JudgingDate, now: Date,
        serverVersion: BinaryVersion? = nil,
        sections: MacSectionFacts, diskLevels: ManagementHealth.DiskLevels,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> ManagementHealth? {
        guard !computers.isEmpty else { return nil }
        return health(
            merged: merged(
                computers: computers, compliance: compliance, complianceDate: complianceDate,
                now: now, onLine: onLine),
            rule: rule,
            warningDays: warningDays, checkInsAsOf: checkInsAsOf, now: now,
            serverVersion: serverVersion, sections: sections, diskLevels: diskLevels)
    }

    /// The health of Macs already merged; nil with none or no field judged.
    static func health(
        merged: Merged, rule: StaleRule, warningDays: Int, checkInsAsOf: JudgingDate, now: Date,
        serverVersion: BinaryVersion? = nil, sections: MacSectionFacts,
        diskLevels: ManagementHealth.DiskLevels
    ) -> ManagementHealth? {
        guard !merged.records.isEmpty else { return nil }
        let health = ManagementHealth(
            records: merged.records, rule: rule, warningDays: warningDays,
            now: now, checkInsAsOf: checkInsAsOf, serverVersion: serverVersion,
            sections: sections, diskLevels: diskLevels)
        return health.judgedAnything ? health : nil
    }

    /// One Mac in one gap or warning finding.
    struct DetailRow {
        let record: DeviceInventoryRecord
        let finding: Finding
        /// What Jamf reported for it, as the value appears in the sheet.
        let value: String
        /// Days until the profile or identity certificate expires (negative once expired); nil
        /// for other findings.
        let days: Int?
    }

    /// Gap and warning findings only, gaps first, each in `Finding` order, Macs by name.
    static func detailRows(
        _ health: ManagementHealth, now: Date, calendar: Calendar = .current
    ) -> [DetailRow] {
        let findings = Finding.allCases.filter { $0.kind != .neutral }
            .sorted { ($0.kind == .gap ? 0 : 1) < ($1.kind == .gap ? 0 : 1) }
        let today = calendar.startOfDay(for: now)
        return findings.flatMap { finding -> [DetailRow] in
            let records = (health.figures[finding]?.records ?? []).sorted {
                ($0.name, $0.serial) < ($1.name, $1.serial)
            }
            return records.map { detailRow($0, finding, health, today: today, calendar: calendar) }
        }
    }

    private static func detailRow(
        _ record: DeviceInventoryRecord, _ finding: Finding, _ health: ManagementHealth,
        today: Date, calendar: Calendar
    ) -> DetailRow {
        func dated(_ expiry: Date?) -> DetailRow {
            let days = expiry.flatMap {
                calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: $0)).day
            }
            return DetailRow(
                record: record, finding: finding,
                value: expiry.map { CoreDashboard.dayText($0) } ?? "", days: days)
        }
        switch finding {
        case .profileExpired, .profileExpiringCheckingIn, .profileExpiringCheckInUnknown:
            return dated(record.management?.mdmProfileExpiration)
        // The soonest identity expiry: the one that put the Mac in the finding.
        case .identityCertExpired, .identityCertExpiring:
            return dated(health.identityCertificates(record)?.identityExpiries.min())
        case .attestationProblem:
            return DetailRow(
                record: record, finding: finding,
                value: record.management?.attestationStatus ?? "", days: nil)
        case .adminWithoutFileVault:
            let count = health.accounts(record)?.adminsWithoutFileVault
            return DetailRow(
                record: record, finding: finding,
                value: count.map { $0 == 1 ? "1 admin" : "\($0) admins" } ?? "", days: nil)
        case .bootVolumeWarning, .bootVolumeCritical:
            let used = health.bootPercentUsed(record)
            return DetailRow(
                record: record, finding: finding,
                value: used.map {
                    // 89.6 beside a critical level of 90 must not print as "90%".
                    PercentFormat.whole.text($0, beside: Double(health.diskLevels.critical))
                        + " used"
                } ?? "", days: nil)
        default:
            return DetailRow(record: record, finding: finding, value: "No", days: nil)
        }
    }

    /// The findings that put a Mac on the HTML report's intervention list.
    /// A Mac that is stale and cannot renew is already on that list for being stale.
    static let interventionFindings: [Finding] = [
        .profileExpired, .profileExpiringCheckingIn, .notUserApproved, .notMDMCapable,
    ]

    /// What the HTML report's follow-up list needs of the Macs: which Mac each raw row is, and
    /// the intervention findings of each Mac, both by merged record, so rows of two Macs that
    /// share a Jamf ID do not share findings and a Mac on two rows is one row on the list.
    struct Interventions {
        let owners: [String: String]
        /// By record id.
        let findings: [String: [Finding]]
        /// The merged Macs by record id: their dates and flags are what `device-compliance`
        /// completed, which the raw `computers` row may lack.
        let records: [String: DeviceInventoryRecord]

        static let none = Interventions(owners: [:], findings: [:])

        init(
            owners: [String: String], findings: [String: [Finding]],
            records: [String: DeviceInventoryRecord] = [:]
        ) {
            self.owners = owners
            self.findings = findings
            self.records = records
        }

        /// What the follow-up list reads of a raw row: its dates, the count of days since the
        /// check-in that `device-compliance` gives a Mac whose row has no check-in of its own and
        /// the day that count is true on, and whether the Jamf binary is missing.
        struct RowFacts {
            let dates: ComputerDates
            let checkInDays: Int?
            let checkInDaysAsOf: Date?
            let binaryMissing: Bool
        }

        /// The row's Mac as the Management Health card counts it: the merged record's dates and
        /// managed state when a record claims the row. A check-in only `device-compliance` carries
        /// keeps the Mac off "Jamf binary missing" and lets its findings list it, and a row with no
        /// managed flag that only `device-compliance` calls unmanaged is binary missing, as on the
        /// Devices list and Outreach. A row no record claims is judged on its own.
        func facts(of item: [String: Any]) -> RowFacts {
            var dates = ComputerDates(item: item)
            guard let id = owners[ManagementReport.rowKey(dates)], let record = records[id] else {
                return RowFacts(
                    dates: dates, checkInDays: nil, checkInDaysAsOf: nil,
                    binaryMissing: BinaryMissing.isMissing(computer: item))
            }
            // A row that dates its own check-in is aged from that date, as before; the count
            // is only for the Mac whose check-in `device-compliance` alone carries.
            let ownCheckIn = dates.checkIn != nil
            dates.checkIn = record.checkInDate
            dates.inventory = record.inventoryDate
            dates.contact = record.contactDate
            return RowFacts(
                dates: dates, checkInDays: ownCheckIn ? nil : record.daysSinceContact,
                checkInDaysAsOf: ownCheckIn ? nil : record.checkInDaysAsOf,
                binaryMissing: record.isBinaryMissing)
        }

        init(merged: Merged, health: ManagementHealth?) {
            var byID: [String: [Finding]] = [:]
            if let health {
                for finding in ManagementReport.interventionFindings {
                    for record in health.figures[finding]?.records ?? [] {
                        byID[record.id, default: []].append(finding)
                    }
                }
            }
            self.init(
                owners: merged.owners, findings: byID,
                records: Dictionary(
                    merged.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
        }

        /// The rows with each Mac once, in the order its first row appears, each with its Mac's
        /// record id (nil for a row no record claims). Of the rows of one Mac the newest by
        /// `age` stays, as the merge keeps the newest source's dates; a row with no age loses.
        func onePerMac(
            _ rows: [[String: Any]], age: ([String: Any]) -> StaleAge?
        ) -> [(item: [String: Any], owner: String?)] {
            guard !owners.isEmpty else { return rows.map { ($0, nil) } }
            var kept: [(item: [String: Any], owner: String?)] = []
            var placed: [String: (index: Int, age: StaleAge?)] = [:]
            for item in rows {
                guard let owner = owners[ManagementReport.rowKey(ComputerDates(item: item))] else {
                    kept.append((item, nil))
                    continue
                }
                let rowAge = age(item)
                guard let known = placed[owner] else {
                    placed[owner] = (kept.count, rowAge)
                    kept.append((item, owner))
                    continue
                }
                if let rowAge, known.age.map({ rowAge < $0 }) ?? true {
                    kept[known.index] = (item, owner)
                    placed[owner] = (known.index, rowAge)
                }
            }
            return kept
        }
    }

    // MARK: - Titles

    static func title(_ toggle: ManagementHealth.Toggle) -> String {
        switch toggle {
        case .recoveryLock: L("Recovery Lock")
        case .activationLock: L("Activation Lock")
        case .autoLoginDisabled: L("Automatic login disabled")
        case .remoteDesktop: L("Remote Desktop")
        case .lockdownMode: L("Lockdown Mode")
        case .awaitingConfiguration: L("Awaiting configuration")
        }
    }

    static func title(_ breakdown: ManagementHealth.Breakdown) -> String {
        switch breakdown {
        case .attestationProblem: L("Attestation problem")
        case .batteryHealth: L("Battery health, needs service")
        case .externalBootLevel: L("External boot level")
        case .appleEnrollmentType: L("Enrollment type")
        }
    }

    static func kindText(_ kind: ManagementHealth.Kind) -> String {
        switch kind {
        case .gap: L("Gap")
        case .warning: L("Warning")
        case .neutral: L("Count")
        }
    }

    // MARK: - Enrollment token

    /// The token's expiry day, from today and the whole days left.
    static func expiryDay(
        _ token: EnrollmentToken, now: Date, calendar: Calendar = .current
    ) -> Date? {
        token.daysLeft.flatMap {
            calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: now))
        }
    }

    static func stateText(_ state: EnrollmentToken.State) -> String {
        switch state {
        case .expired: L("Expired")
        case .expiring: L("Expiring")
        case .ok: L("OK")
        case .notReported: L("Not reported")
        }
    }

    /// The enrollment-token line of the Needs attention list; nil while no instance is
    /// expired or expiring. Counts and days only: an instance name is an organization's.
    static func tokenSentence(_ snapshot: EnrollmentTokenSnapshot) -> String? {
        let expired = snapshot.tokens.filter { $0.state == .expired }.count
        let expiring = snapshot.tokens.filter { $0.state == .expiring }
        guard expired > 0 || !expiring.isEmpty else { return nil }
        func tokens(_ count: Int) -> String {
            let noun = "Automated Device Enrollment token"
            return count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
        }
        var parts: [String] = []
        if expired > 0 {
            parts.append("\(tokens(expired)) \(expired == 1 ? "has" : "have") expired")
        }
        if !expiring.isEmpty {
            let soonest = expiring.compactMap(\.daysLeft).min()
                .map { $0 == 1 ? "1 day" : "\($0) days" } ?? "an unknown number of days"
            let subject = expired > 0 ? "\(expiring.count) more" : tokens(expiring.count)
            let verb = expiring.count == 1 ? "expires" : "expire"
            parts.append("\(subject) \(verb), the soonest in \(soonest)")
        }
        return parts.joined(separator: "; ") + "."
    }
}
