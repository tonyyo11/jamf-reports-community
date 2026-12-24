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

        /// The tier's first and last day under `staleDays`, from the stale rule's own bounds
        /// (0-30, 31-90, 91-180, 181 and on at the default); the oldest tier has no last day.
        /// The Outreach tiles and the workbook and prompt labels are built from this one answer.
        func days(staleDays: Int) -> (first: Int, last: Int?) {
            let bounds = StaleRule(days: staleDays).bounds(of: band)
            return (max(0, bounds.over + 1), bounds.upTo)
        }

        /// The range as the Executive Summary row label and the AI prompt print it: "0-30d",
        /// "31-90d", "91-180d", "180d+" at the default. The oldest tier reads "Nd+" with N the
        /// last day of the tier before it, as that label always has: readers find the row by
        /// its text, so it stays. `separator` is the dash the caller's text uses.
        func dayRange(staleDays: Int, separator: String) -> String {
            let days = days(staleDays: staleDays)
            guard let last = days.last else { return "\(days.first - 1)d+" }
            return "\(days.first)\(separator)\(last)d"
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

        static func tier(for days: Int, staleDays: Int = 30) -> Tier {
            for tier in Self.allCases {
                if tier.contains(days, staleDays: staleDays) { return tier }
            }
            return .recent
        }

        /// The tier of a Mac's stale age (`StaleRule`): a Mac that never had a counted date is
        /// the most stale there is. A Mac with no counted date, or a date in the future, is in
        /// no tier unless the source flags it stale: it is neither recent nor stale, the
        /// verdict `StaleRule.isActive` gives, so no consumer reads it as recent. A flagged Mac
        /// has no age to place, so it takes the first stale tier, which it is at least. The
        /// Outreach tiles and the Executive Summary both place a Mac by this, and a caller that
        /// gets nil counts the Mac apart rather than under `.recent`.
        static func tier(
            forAge age: StaleAge?, staleDays: Int = 30, flagged: Bool = false
        ) -> Tier? {
            switch age {
            case nil: flagged ? .offline : nil
            case .never?: .dormant
            case .days(let days)? where days < 0: nil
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
        /// Macs in no tier because the rule counts no usable date for them: none and the source
        /// does not flag them stale (a flagged one is Offline), or one in the future (flagged
        /// or not). Like `binaryMissingCount` they are not in `totalDevices`, so the tiles add
        /// up to it; the Devices list and the CSV hold them.
        var undatedDevices: [DeviceInventoryRecord] = []
        /// Macs the fleet scope left out of the tiers and `totalDevices`; they stay in the
        /// Devices list. Counted over the Macs with their binary, so a left-out Mac with no
        /// binary is in `binaryMissingCount` alone.
        var macsLeftOut = 0
        /// What the screen says about them; nil with the switch off.
        var scopeNote: FleetScopeNote?
        /// The date the tiers judged each Mac's age at, which the cells and the CSV count from
        /// too: the computers snapshot's own date, as on the Devices list.
        var judgedAt: Date?
        /// The inventory's files that were there and did not read, by kind, with why
        /// (`DeviceInventorySnapshot.unreadable`).
        var unreadable: [String: String] = [:]
        /// Why the data folder was refused, when it was: the screen names the setting and
        /// offers no collect, which would refuse the same folder.
        var folderRefusal: WorkspacePaths.DataDirRefusal?
        /// Why the computers snapshot could not be read, so a screen with no Macs says that and
        /// not that none were collected.
        var notRead: String? { unreadable["computers"] }
        /// The other unread lists, one line each.
        var otherUnreadLines: [String] {
            unreadable.filter { $0.key != "computers" }.sorted { $0.key < $1.key }
                .map { L("\(Self.listName($0.key)) could not be read: \($0.value)") }
        }
        /// `unreadable` is keyed by the collect's folder names, which no reader should see.
        private static func listName(_ kind: String) -> String {
            switch kind {
            case "device-compliance": L("Device compliance report")
            case "patch-device-failures": L("Patch failures")
            default: kind
            }
        }

        var undatedCount: Int { undatedDevices.count }

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            CacheSource.from(
                snapshotDate: dataCollectedDate, kind: "computers", unread: !unreadable.isEmpty)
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
    static func snapshot(
        profile: String, demoMode: Bool, staleDays: Int = 30, scope: FleetScope = .whole
    ) -> Snapshot {
        let deviceSnapshot = DeviceInventoryService.load(profile: profile, demoMode: demoMode)
        // The Devices list judges a Mac from its check-in date at the computers snapshot's date,
        // and drops the day count the loader took at its own clock (`FleetDeviceStore.judged`).
        // So does this screen, or one Mac is Recent here and in no tier there.
        let dates = DeviceInventoryService.readDates(
            profile: profile, demoMode: demoMode, inventory: deviceSnapshot)
        var built = snapshot(
            from: deviceSnapshot.devices.map(FleetDeviceStore.judged),
            staleDays: staleDays,
            staleBasis: deviceSnapshot.staleBasis,
            dataCollectedDate: deviceSnapshot.generatedDate,
            now: demoMode ? DemoData.referenceDate
                : dates["computers"] ?? dates["device-compliance"] ?? Date(),
            scope: scope,
            keys: deviceSnapshot.keys
        )
        built.unreadable = deviceSnapshot.unreadable
        if !demoMode, case .failure(let refusal)? =
            WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
            built.folderRefusal = refusal
        }
        return built
    }

    /// Pure function test seam: build snapshot from device records.
    /// `staleDays` is the configured `thresholds.stale_device_days` (default 30);
    /// tier boundaries scale from it, and a Mac's tier follows its stale age under
    /// `staleBasis` (`StaleRule`). `dataCollectedDate` should be the source-file
    /// date from `DeviceInventoryService` so that `cacheSource` reflects collection
    /// time, not device activity time. `scope` leaves unmanaged Macs out of the tiers after the
    /// Macs with no binary are counted from every record; the left-out Macs are in
    /// `macsLeftOut` and stay in the Devices list. `keys` are the ones the summary leaves Macs
    /// out by (`DeviceInventorySnapshot.keys`); without them a record's own flag decides.
    static func snapshot(
        from records: [DeviceInventoryRecord],
        staleDays: Int = 30,
        staleBasis: [StaleBasis] = StaleBasis.default,
        dataCollectedDate: Date? = nil,
        now: Date = Date(),
        scope: FleetScope = .whole,
        keys: UnmanagedKeys? = nil
    ) -> Snapshot {
        let binaryMissing = records.filter(\.isBinaryMissing).count
        let split = scope.partition(records.filter { !$0.isBinaryMissing }, keys: keys)
        let records = split.kept
        guard !records.isEmpty else {
            // Preserve dataCollectedDate so cacheSource reflects collection time even when no
            // devices have been inventoried yet. With no date and no Mac left out nothing was
            // read; a left-out count is a measured zero kept (Decision 6), date or not.
            if dataCollectedDate == nil, split.leftOut == 0 { return .empty }
            let base = Snapshot.empty
            return Snapshot(
                totalDevices: base.totalDevices,
                tierCounts: base.tierCounts,
                devicesByTier: base.devicesByTier,
                sourceFile: nil,
                snapshotDate: nil,
                dataCollectedDate: dataCollectedDate,
                staleBasis: staleBasis,
                binaryMissingCount: binaryMissing,
                macsLeftOut: split.leftOut,
                scopeNote: scopeNote(scope, split.leftOut, split.unknown),
                judgedAt: now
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
        var undated: [DeviceInventoryRecord] = []
        for record in records {
            let age = record.staleAge(rule, now: now)
            ages[record.id] = age
            guard let tier = Tier.tier(forAge: age, staleDays: staleDays, flagged: record.stale)
            else { undated.append(record); continue }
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
            totalDevices: records.count - undated.count,
            tierCounts: tierCounts,
            devicesByTier: devicesByTier,
            sourceFile: nil,
            snapshotDate: mostRecentContact,
            dataCollectedDate: dataCollectedDate,
            staleBasis: staleBasis,
            binaryMissingCount: binaryMissing,
            undatedDevices: undated,
            macsLeftOut: split.leftOut,
            scopeNote: scopeNote(scope, split.leftOut, split.unknown),
            judgedAt: now
        )
    }

    /// The tiers count Macs only, so the note names no mobile figure.
    private static func scopeNote(_ scope: FleetScope, _ leftOut: Int, _ unknown: Int) -> FleetScopeNote? {
        scope.excludesUnmanaged
            ? FleetScopeNote(macsLeftOut: leftOut, macsUnknown: unknown) : scope.unreadableNote
    }

    // MARK: - CSV export

    /// Column header for the standalone outreach CSV.
    static let outreachCSVHeader = "Device Name,Serial,Username,Email,Last Check-in,Stale Tier"

    /// The Stale Tier of a Mac that is in no tier (`Snapshot.undatedDevices`). A value in a file a
    /// reader may filter on, so it is never translated.
    static let outreachCSVNotCounted = "Not counted"

    /// Render all stale-tier records as a standalone CSV across every tier.
    /// Rows are ordered by tier (offline → inactive → dormant → recent) then by
    /// most-stale first within each tier — matching the on-screen table order. The Macs in no
    /// tier follow, with the Stale Tier `outreachCSVNotCounted`.
    ///
    /// Every cell is formula-injection-neutralized (leading `=`, `+`, `-`, `@`
    /// get a tab prefix) and RFC 4180–quoted when needed, matching the contract
    /// of `PatchStatusService.complianceCSV`.
    static func outreachCSV(_ snapshot: Snapshot) -> String {
        var lines = [outreachCSVHeader]
        func append(_ device: DeviceInventoryRecord, tier: String) {
            let cells = [
                device.name, device.serial, device.user, device.email, device.lastContact, tier,
            ]
            lines.append(cells.map(csvField).joined(separator: ","))
        }
        for tier in [Tier.offline, .inactive, .dormant, .recent] {
            for device in snapshot.devicesByTier[tier] ?? [] { append(device, tier: tier.label) }
        }
        for device in snapshot.undatedDevices { append(device, tier: outreachCSVNotCounted) }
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

    // The CSV and cell escapes live in `CSVFields`; these forward for the existing callers.
    static func formulaGuarded(_ value: String) -> String { CSVFields.formulaGuarded(value) }
    static func isPlainNegativeNumber(_ value: String) -> Bool {
        CSVFields.isPlainNegativeNumber(value)
    }
    static func csvQuoted(_ field: String) -> String { CSVFields.csvQuoted(field) }
    static func csvField(_ value: String) -> String { CSVFields.csvField(value) }
}
