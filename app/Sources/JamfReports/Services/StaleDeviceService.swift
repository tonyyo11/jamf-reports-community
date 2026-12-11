import Foundation

/// Stale device bucketing service for the v3.5 "Offline Outreach Report" workflow.
/// Buckets devices by days-since-checkin tiers and surfaces manager/email/department
/// for outreach workflows. One-click email list generation for each tier.
struct StaleDeviceService: Sendable {

    enum Tier: String, CaseIterable, Sendable {
        case recent   // 0 … staleDays (default 0-30)
        case offline  // staleDays … 3× (default 31-90)
        case inactive // 3× … 6× (default 91-180)
        case dormant  // > 6× (default 180+)

        var label: String {
            switch self {
            case .recent:  return L("Recent")
            case .offline: return L("Offline")
            case .inactive: return L("Inactive")
            case .dormant:  return L("Dormant")
            }
        }

        var colorHex: UInt32 {
            switch self {
            case .recent:  return 0x30D158  // green - Theme.Colors.ok
            case .offline: return 0xE8B614  // gold - Theme.Colors.goldBright
            case .inactive: return 0xFF9F0A  // warn - Theme.Colors.warn
            case .dormant:  return 0xFF453A  // danger - Theme.Colors.danger
            }
        }

        /// Tier boundaries as multiples of the configured stale threshold.
        /// At the default `staleDays == 30` these reduce exactly to the historical
        /// 30 / 90 / 180 boundaries (recent 0-30, offline 31-90, inactive 91-180,
        /// dormant 181+); at any other threshold they scale as 1× / 3× / 6×.
        func contains(_ days: Int, staleDays: Int = 30) -> Bool {
            StaleRule(days: staleDays).band(forDays: days) == band
        }

        /// The stale rule's age band this tier is.
        var band: StaleBand {
            switch self {
            case .recent: .recent
            case .offline: .stale
            case .inactive: .older
            case .dormant: .oldest
            }
        }

        static func tier(for days: Int?, staleDays: Int = 30) -> Tier {
            guard let days else { return .recent }
            for tier in Self.allCases {
                if tier.contains(days, staleDays: staleDays) { return tier }
            }
            return .recent
        }

        /// The tier of a Mac's stale age (`StaleRule`): a Mac that never had a counted date is
        /// the most stale there is, and one the rule has no date for is recent, as a Mac with
        /// no day count always was.
        static func tier(forAge age: StaleAge?, staleDays: Int = 30) -> Tier {
            switch age {
            case nil: .recent
            case .never?: .dormant
            case .days(let days)?: tier(for: days, staleDays: staleDays)
            }
        }
    }

    struct Snapshot: Sendable {
        let totalDevices: Int
        let tierCounts: [Tier: Int]
        let devicesByTier: [Tier: [DeviceInventoryRecord]]
        let sourceFile: URL?
        /// Most-recent device check-in date. Fed to `PageHeader.lastModified`
        /// for human display only — not used for freshness. See `dataCollectedDate`.
        let snapshotDate: Date?
        /// Mtime of the newest source file (JSON/CSV) loaded by
        /// `DeviceInventoryService`. Used for `cacheSource` freshness; distinct
        /// from `snapshotDate` (which reflects device activity, not collection time).
        let dataCollectedDate: Date?
        /// `thresholds.stale_basis`, the dates the tiers' stale age counts.
        var staleBasis: [StaleBasis] = StaleBasis.default
        /// Macs enrolled but without the Jamf binary (`BinaryMissing`). They are in no tier
        /// and not in `totalDevices`: nothing here, a wait or an email, gets the binary on.
        var binaryMissingCount = 0

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            CacheSource.from(snapshotDate: dataCollectedDate, kind: "computers")
        }

        static let empty: Snapshot = {
            var tierCounts: [Tier: Int] = [:]
            var devicesByTier: [Tier: [DeviceInventoryRecord]] = [:]
            for tier in Tier.allCases {
                tierCounts[tier] = 0
                devicesByTier[tier] = []
            }
            return Snapshot(
                totalDevices: 0,
                tierCounts: tierCounts,
                devicesByTier: devicesByTier,
                sourceFile: nil,
                snapshotDate: nil,
                dataCollectedDate: nil
            )
        }()
    }

    /// Load devices for the profile and build stale device tiers.
    /// Returns `.empty` when no device data is available.
    static func snapshot(profile: String, demoMode: Bool, staleDays: Int = 30) -> Snapshot {
        let deviceSnapshot = DeviceInventoryService.load(profile: profile, demoMode: demoMode)
        return snapshot(
            from: deviceSnapshot.devices,
            staleDays: staleDays,
            staleBasis: deviceSnapshot.staleBasis,
            dataCollectedDate: deviceSnapshot.generatedDate
        )
    }

    /// Pure function test seam: build snapshot from device records.
    /// `staleDays` is the configured `thresholds.stale_device_days` (default 30);
    /// tier boundaries scale from it, and a Mac's tier follows its stale age under
    /// `staleBasis` (`StaleRule`). `dataCollectedDate` should be the source-file
    /// mtime from `DeviceInventoryService` so that `cacheSource` reflects collection
    /// time, not device activity time.
    static func snapshot(
        from records: [DeviceInventoryRecord],
        staleDays: Int = 30,
        staleBasis: [StaleBasis] = StaleBasis.default,
        dataCollectedDate: Date? = nil,
        now: Date = Date()
    ) -> Snapshot {
        let binaryMissing = records.filter(\.isBinaryMissing).count
        let records = records.filter { !$0.isBinaryMissing }
        guard !records.isEmpty else {
            // Preserve dataCollectedDate so cacheSource reflects collection time
            // even when no devices have been inventoried yet.
            guard let collected = dataCollectedDate else { return .empty }
            let base = Snapshot.empty
            return Snapshot(
                totalDevices: base.totalDevices,
                tierCounts: base.tierCounts,
                devicesByTier: base.devicesByTier,
                sourceFile: nil,
                snapshotDate: nil,
                dataCollectedDate: collected,
                staleBasis: staleBasis,
                binaryMissingCount: binaryMissing
            )
        }

        var tierCounts: [Tier: Int] = [:]
        var devicesByTier: [Tier: [DeviceInventoryRecord]] = [:]

        // Initialize all tiers
        for tier in Tier.allCases {
            tierCounts[tier] = 0
            devicesByTier[tier] = []
        }

        // Bucket devices by stale age; the age is computed once per record, as the sort
        // would otherwise repeat it.
        let rule = StaleRule(days: staleDays, basis: staleBasis)
        var ages: [String: StaleAge] = [:]
        for record in records {
            let age = record.staleAge(rule, now: now)
            ages[record.id] = age
            let tier = Tier.tier(forAge: age, staleDays: staleDays)
            tierCounts[tier, default: 0] += 1
            devicesByTier[tier, default: []].append(record)
        }

        // Sort devices within each tier: most-stale first (descending by stale age)
        for tier in Tier.allCases {
            devicesByTier[tier]?.sort { lhs, rhs in
                (ages[lhs.id] ?? .days(0)) > (ages[rhs.id] ?? .days(0))
            }
        }

        // Find most recent lastContact date for snapshotDate
        let contactDates = records.compactMap { record -> Date? in
            guard !record.lastContact.isEmpty else { return nil }
            return DeviceInventoryService.parseDate(record.lastContact)
        }
        let mostRecentContact = contactDates.max()

        return Snapshot(
            totalDevices: records.count,
            tierCounts: tierCounts,
            devicesByTier: devicesByTier,
            sourceFile: nil,
            snapshotDate: mostRecentContact,
            dataCollectedDate: dataCollectedDate,
            staleBasis: staleBasis,
            binaryMissingCount: binaryMissing
        )
    }

    // MARK: - CSV export

    /// Column header for the standalone outreach CSV.
    static let outreachCSVHeader = "Device Name,Serial,Username,Email,Last Check-in,Stale Tier"

    /// Render all stale-tier records as a standalone CSV across every tier.
    /// Rows are ordered by tier (offline → inactive → dormant → recent) then by
    /// most-stale first within each tier — matching the on-screen table order.
    ///
    /// Every cell is formula-injection-neutralized (leading `=`, `+`, `-`, `@`
    /// get a tab prefix) and RFC 4180–quoted when needed, matching the contract
    /// of `PatchStatusService.complianceCSV`.
    static func outreachCSV(_ snapshot: Snapshot) -> String {
        var lines = [outreachCSVHeader]
        for tier in [Tier.offline, .inactive, .dormant, .recent] {
            for device in snapshot.devicesByTier[tier] ?? [] {
                let cells = [
                    device.name,
                    device.serial,
                    device.user,
                    device.email,
                    device.lastContact,
                    tier.label,
                ]
                lines.append(cells.map(csvField).joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The addresses to copy for a mail client's recipient line, joined with "; ".
    struct RecipientList: Equatable {
        let list: String
        let count: Int
        /// Entries left out because they hold more than one address or a display name.
        let skipped: Int

        /// What the Outreach screen shows after the copy.
        var confirmation: String {
            guard skipped > 0 else {
                return count == 1 ? L("Copied \(count) email") : L("Copied \(count) emails")
            }
            return count == 1
                ? L("Copied \(count) email, skipped \(skipped) that are not a single address")
                : L("Copied \(count) emails, skipped \(skipped) that are not a single address")
        }
    }

    /// An Email field comes from Jamf, so `a@corp.gov; attacker@evil.com` would add a
    /// recipient when pasted. An entry with `;`, `,`, `<`, `>` or whitespace inside is
    /// skipped and counted; a blank entry is no entry.
    static func recipientList(from emails: [String]) -> RecipientList {
        let separators = CharacterSet(charactersIn: ";,<>").union(.whitespacesAndNewlines)
        var kept: [String] = []
        var skipped = 0
        for email in emails {
            let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.unicodeScalars.contains(where: separators.contains) {
                skipped += 1
            } else {
                kept.append(trimmed)
            }
        }
        return RecipientList(
            list: kept.joined(separator: "; "), count: kept.count, skipped: skipped)
    }

    /// Neutralizes spreadsheet formula injection: a value that starts with `=`, `+`, `-`, `@`,
    /// tab or carriage return gets a tab prefix. The one guard every spreadsheet and CSV sink
    /// uses (`CellValue.safe` and `csvField`). A whole plain negative number (`-5`, `-2.5`)
    /// is left as written: a spreadsheet reads it as a number, never a formula, and Jamf uses
    /// them for unresolved IDs and "no baseline" counts.
    ///
    /// Tests unicode scalars, not `Character`s: Swift reads "\r\n" as one Character equal
    /// to neither "\r" nor "\n", and a sign plus a combining mark as one Character that is
    /// not the sign.
    static func formulaGuarded(_ value: String) -> String {
        guard let first = value.unicodeScalars.first,
              "=+-@\t\r".unicodeScalars.contains(first),
              !isPlainNegativeNumber(value) else { return value }
        return "\t" + value
    }

    /// `-`, one or more ASCII digits, then at most one `.` followed by one or more digits.
    /// Nothing else: no exponent, space, grouping or second sign, so `-1+1` stays guarded.
    static func isPlainNegativeNumber(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.first == "-", scalars.count > 1 else { return false }
        let isDigit = { (s: Unicode.Scalar) in ("0"..."9").contains(s) }
        let parts = scalars.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count)
            && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(isDigit) }
    }

    /// RFC 4180 quoting for a field that is already guarded.
    static func csvQuoted(_ field: String) -> String {
        guard field.unicodeScalars.contains(where: { ",\"\n\r".unicodeScalars.contains($0) })
        else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Escape a value for CSV output: `formulaGuarded`, then `csvQuoted`. The one
    /// implementation every CSV writer uses.
    static func csvField(_ value: String) -> String {
        csvQuoted(formulaGuarded(value))
    }
}
