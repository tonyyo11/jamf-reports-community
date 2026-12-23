import Foundation

/// The set of devices a figure counts: the whole fleet, or the fleet without the devices Jamf
/// marks unmanaged (`devices.exclude_unmanaged`). One predicate says a device is unmanaged and
/// one partition returns what a figure counts, what it left out and what it could not tell.
/// With the switch off every function returns its input and counts nothing left out, so a
/// caller never branches on the setting itself.
struct FleetScope: Sendable, Equatable {
    /// `devices.exclude_unmanaged`; false when absent or not a boolean.
    var excludesUnmanaged: Bool
    /// True when config.yaml was there and could not be read (`load`): the figures count every
    /// device, and a screen with a footnote says the Macs could not be counted.
    var unreadable = false

    static let whole = FleetScope(excludesUnmanaged: false)

    /// The note for a scope that could not be read; nil when it could.
    var unreadableNote: FleetScopeNote? { unreadable ? FleetScopeNote(macsLeftOut: nil) : nil }

    /// The saved config.yaml only, read the way the decoder reads it (`true` and `false` in any
    /// case, quoted or not; anything else is off). Never an unsaved edit. When the file is there
    /// and cannot be read the scope is whole with `unreadable` set, since a silent "off" would
    /// count every device while the admin believes the switch is on.
    static func load(profile: String) -> FleetScope {
        // No workspace folder yet is a workspace with no config.yaml: nothing to be unreadable.
        if let folder = ProfileService.workspaceURL(for: profile),
           !FileManager.default.fileExists(atPath: folder.path) { return .whole }
        guard let raw = DeviceInventoryService.savedConfigMapping(profile: profile) else {
            AppLogger.event(
                .platform, .error,
                "devices.exclude_unmanaged: config.yaml could not be read, so the fleet scope is unknown")
            var scope = FleetScope.whole
            scope.unreadable = true
            return scope
        }
        return FleetScope(raw: raw)
    }

    /// From a `ConfigLoader.rawMapping`.
    init(raw root: [String: Any]) {
        excludesUnmanaged =
            ConfigLoader.rawValue(at: ["devices", "exclude_unmanaged"], in: root) as? Bool ?? false
    }

    init(excludesUnmanaged: Bool) { self.excludesUnmanaged = excludesUnmanaged }

    init(config: ReportConfig?) {
        excludesUnmanaged = config?.devices?.excludeUnmanaged ?? false
    }

    // MARK: - The predicate and the partition

    /// Explicit false only; an unknown state is kept. Text goes through `BinaryMissing.managed`.
    func keeps(managed: Bool?) -> Bool {
        !excludesUnmanaged || managed != false
    }

    func keeps(managedText: String) -> Bool {
        keeps(managed: BinaryMissing.managed(managedText))
    }

    /// The items a figure counts, how many it left out, and how many had no readable state (kept).
    func partition<T>(
        _ items: [T], managed: (T) -> Bool?
    ) -> (kept: [T], leftOut: Int, unknown: Int) {
        guard excludesUnmanaged else { return (items, 0, 0) }
        var kept: [T] = []
        var unknown = 0
        for item in items {
            switch managed(item) {
            case false?: continue
            case nil: unknown += 1; kept.append(item)
            case true?: kept.append(item)
            }
        }
        return (kept, items.count - kept.count, unknown)
    }

    // MARK: - Rows with no managed flag

    /// Nil with the switch off, so a summary reads no `computers` file it does not need (reading
    /// it records a source). The Devices loader builds the same keys with the switch off
    /// (`UnmanagedKeys.make`), since it has read both files already and a store's facts outlive
    /// a switch change.
    /// The Macs' managed state: the `computers` text when it is not blank (parseable or not),
    /// else the `device-compliance` flag, as the Devices record's own text reads. Only the
    /// binary-missing judgement (`DeviceInventoryRecord.unmanagedInAnySource`) takes either
    /// source's "unmanaged": a Mac that `computers` calls managed and compliance calls unmanaged
    /// is kept here and still counts there when it never checked in. A source the
    /// caller could not read is nil, and nil when neither could be read: the figure then says so
    /// instead of counting zero Macs left out.
    func unmanagedKeys(
        computers: [[String: Any]]?, compliance: [[String: Any]]?
    ) -> UnmanagedKeys? {
        guard excludesUnmanaged else { return nil }
        return UnmanagedKeys.make(computers: computers, compliance: compliance)
    }

    /// Whether a row of a source with no managed flag (a `security` device row, an EA row) is
    /// kept. `.unmatched` rows are kept and counted by the caller: no key, a shared key, or a
    /// Mac `computers` does not list.
    func keeps(jamfID: String?, serial: String?, keys: UnmanagedKeys?) -> KeepResult {
        guard excludesUnmanaged, let keys else { return .kept }
        return keys.result(jamfID: jamfID, serial: serial)
    }

    /// The rows of a `computers` snapshot a figure counts: every row with the switch off or no
    /// keys, else all but the Macs the keys name as unmanaged. A row that cannot be placed stays.
    func keptComputers(_ items: [[String: Any]], keys: UnmanagedKeys?) -> [[String: Any]] {
        guard excludesUnmanaged, let keys else { return items }
        return items.filter {
            let mac = ComputerDates(item: $0)
            return keeps(jamfID: mac.jamfID, serial: mac.serial, keys: keys).isKept
        }
    }

    /// The Mac records a per-row screen counts, by the one rule the summary uses: the keys'
    /// answer for each record, and the record's own managed text only when no keys could be
    /// built. With the switch off every record is kept. `unknown` is the kept records whose own
    /// flag does not parse, as `partition(_:managed:)` counts it.
    func partition(
        _ records: [DeviceInventoryRecord], keys: UnmanagedKeys?
    ) -> (kept: [DeviceInventoryRecord], leftOut: Int, unknown: Int) {
        guard excludesUnmanaged, let keys else {
            return partition(records) { BinaryMissing.managed($0.managedState) }
        }
        let kept = records.filter { keys.keeps($0).isKept }
        let unknown = kept.filter { BinaryMissing.managed($0.managedState) == nil }.count
        return (kept, records.count - kept.count, unknown)
    }

    /// `partition(_:keys:)` for one record.
    func keeps(_ record: DeviceInventoryRecord, keys: UnmanagedKeys?) -> Bool {
        guard excludesUnmanaged, let keys else { return keeps(managedText: record.managedState) }
        return keys.keeps(record).isKept
    }

    enum KeepResult: Sendable, Equatable {
        case kept, leftOut, unmatched

        var isKept: Bool { self != .leftOut }
    }

    // MARK: - The Mac denominator

    /// The one place a kept Mac total is made. `aggregate` is the `security` summary's
    /// `total_devices` (else the `inventory-summary` sum); `macsLeftOut` counts the rows this
    /// login can read; `overview` is the same run's `pro overview` rows. Whether the aggregate
    /// already leaves unmanaged Macs out is read from those rows, never passed in: it does when
    /// Jamf reports unmanaged Macs and the aggregate equals Managed Computers, and then nothing
    /// is subtracted (they would be removed twice). With Macs left out and no readable overview
    /// the base is unknown, so the kept total is nil too: subtracting could remove them twice
    /// and not subtracting could leave them in. More rows left out than the aggregate holds
    /// means the two disagree: the kept total is nil (a dash and the unreadable caption), never
    /// a clamped zero.
    static func keptMacTotal(
        aggregate: Int, macsLeftOut: Int, overview: [Any]?
    ) -> MacTotals {
        let managed = SiteScope.fleetTotal(overview, resource: "Managed Computers")
        let unmanaged = SiteScope.fleetTotal(overview, resource: "Unmanaged Computers")
        if macsLeftOut > 0, managed == nil || unmanaged == nil {
            return MacTotals(kept: nil, wholeFleet: aggregate, aggregateAlreadyExcluded: false)
        }
        let alreadyExcluded = unmanaged.map { $0 > 0 } == true && managed == aggregate
        if let unmanaged, alreadyExcluded {
            // Managed plus unmanaged, both the overview's own counts: a login that sees only some
            // of the unmanaged Macs would otherwise undercount the fleet its agents report over.
            return MacTotals(
                kept: aggregate, wholeFleet: aggregate + unmanaged, aggregateAlreadyExcluded: true)
        }
        return MacTotals(
            kept: macsLeftOut > aggregate ? nil : aggregate - macsLeftOut,
            wholeFleet: aggregate, aggregateAlreadyExcluded: false)
    }

    /// The Mac counts one run's figures use under the scope.
    struct MacTotals: Sendable, Equatable {
        /// What a Mac figure counts; nil when the rows left out outnumber the aggregate.
        let kept: Int?
        /// Every Mac the fleet holds: the aggregate when it counts them all, else (managed-only)
        /// the overview's managed plus unmanaged. The denominator of a figure whose numerator
        /// counts every Mac (agent coverage), never `kept`. With Macs left out and no readable
        /// overview the base is unknown and it is the aggregate, the count the switch off uses.
        let wholeFleet: Int
        /// The aggregate was Managed Computers, so the scope subtracted nothing. Recorded as the
        /// `:managed-only` suffix of `macsBase`, which a rollup weight reads.
        let aggregateAlreadyExcluded: Bool
    }

    // MARK: - The Devices list

    /// The query with the scope added: managed is not off. `DevicePredicate` has no negation and
    /// a new case would change the saved-query format, so it reads as "on, not reported or not
    /// collected". A count and the list it opens both call this. A query that asks for the
    /// unmanaged Macs, Macs with no Jamf binary or the enrollment safety net is returned as it
    /// is: those lists keep seeing every Mac, and a Mac with no binary is often unmanaged too.
    func queryScope(_ query: DeviceQuery) -> DeviceQuery {
        guard excludesUnmanaged, !query.predicates.contains(Self.keptPredicate),
              !query.predicates.contains(where: Self.seesEveryMac) else {
            return query
        }
        var scoped = query
        scoped.predicates.append(Self.keptPredicate)
        return scoped
    }

    /// Predicates whose list the scope never narrows, looked for inside `anyOf` too.
    static func seesEveryMac(_ predicate: DevicePredicate) -> Bool {
        switch predicate {
        case .reason(.noJamfBinary), .reason(.unmanaged), .noPrestage, .reading(.managed, .off):
            true
        case .anyOf(let options): options.contains(where: seesEveryMac)
        default: false
        }
    }

    /// Whether the Devices list counts the device: the same predicate `queryScope` adds.
    func keeps(_ device: FleetDevice) -> Bool {
        !excludesUnmanaged || Self.keptPredicate.matches(device, resolved: .none)
    }

    static let keptOptions: [DevicePredicate] = [
        .reading(.managed, .on), .reading(.managed, .notReported),
        .reading(.managed, .notCollected),
    ]

    static let keptPredicate = DevicePredicate.anyOf(keptOptions)

    /// `keptOptions` as a set: a held query may list them in another order.
    static let keptOptionSet = Set(keptOptions)
}

/// The Macs whose managed flag says false, found from a row that carries a Jamf ID, a serial or
/// both, by the same rules as `ComputerDateIndex` (a shared identifier matches nothing).
struct UnmanagedKeys: Sendable {
    private let index: ComputerDateIndex
    /// How many Macs `unplacedCount` holds for each serial.
    private let unplacedBySerial: [String: Int]
    enum Source: String, Sendable, Hashable, CaseIterable { case computers, compliance }

    /// Every Mac either source lists.
    let macCount: Int
    /// Macs a row carrying their own identifiers can place (`isPlaced`). The counts below cover
    /// these only: a Mac no row can place is `.unmatched` and kept, so counting it as left out
    /// would make the figures disagree.
    let placedCount: Int
    /// Placed Macs whose flag is false, by `computers` first and `device-compliance` second.
    let unmanagedCount: Int
    /// Placed Macs with no parseable flag in either source.
    let unknownCount: Int
    /// Of the unmanaged Macs, the `computers` rows that never checked in: the ones with no Jamf
    /// binary (`BinaryMissing.isMissing(computer:)`), which stay under Outreach whatever the scope
    /// says. A Mac only `device-compliance` lists has no dates and is not counted, and one whose
    /// compliance row dates a contact has checked in.
    let unmanagedNoBinaryCount: Int
    /// Macs the join cannot place (no identifier of their own that no other Mac shares): kept
    /// whatever their flag says, so a note names them.
    var unplacedCount: Int { macCount - placedCount }
    /// A source the caller could not read: the counts come from the other one alone, and the
    /// screen says they could not be fully counted.
    let unreadable: Set<Source>

    fileprivate init(
        computers: [[String: Any]], compliance: [[String: Any]], unreadable: Set<Source> = [],
        computerDates: [ComputerDates]? = nil
    ) {
        self.unreadable = unreadable
        var byComplianceSerial: [String: String] = [:]
        var complianceIDs: [String: String] = [:]
        // A Mac whose own row has no check-in has still checked in when its compliance row dates
        // a contact: the merged record Outreach judges carries it (`isBinaryMissing`).
        var contactedByCompliance: Set<String> = []
        var sharedSerials: Set<String> = []
        for row in compliance {
            guard let serial = Self.key(row["serial"] as? String) else { continue }
            if byComplianceSerial[serial] != nil { sharedSerials.insert(serial) }
            byComplianceSerial[serial] = DeviceInventoryService.managedFlag(ofCompliance: row)
            let record = DeviceInventoryService.recordFromCompliance(row, source: "")
            complianceIDs[serial] = record.jamfID
            if record.daysSinceContact != nil || !record.lastContact.isEmpty {
                contactedByCompliance.insert(serial)
            }
        }
        for serial in sharedSerials {
            byComplianceSerial[serial] = nil
            contactedByCompliance.remove(serial)
        }
        // The merged record never joins two Jamf IDs, so a row for another one gives this Mac
        // neither its flag nor its contact. A row with no ID joins by serial.
        func joins(_ mac: ComputerDates, _ serial: String) -> Bool {
            guard let theirs = complianceIDs[serial], let mine = mac.jamfID else { return true }
            return mine == theirs
        }
        var macs: [ComputerDates] = []
        var seenSerials: Set<String> = []
        // The rows decoded already (the loader's), else the identifiers and flag of each row.
        let decoded = computerDates?.count == computers.count
            ? computerDates ?? [] : computers.map { ComputerDates(identifiersOf: $0) }
        for var mac in decoded {
            var text = mac.managedFlag.text
            if let serial = Self.key(mac.serial) {
                seenSerials.insert(serial)
                if text.isEmpty, joins(mac, serial) { text = byComplianceSerial[serial] ?? "" }
            }
            mac.managedFlag.text = text
            macs.append(mac)
        }
        // A Mac only `device-compliance` lists: its flag is the only one there is.
        for row in compliance {
            guard let serial = Self.key(row["serial"] as? String), !seenSerials.contains(serial),
                  !sharedSerials.contains(serial) else { continue }
            seenSerials.insert(serial)
            macs.append(ComputerDates(
                serial: serial, managedState: byComplianceSerial[serial] ?? ""))
        }
        let index = ComputerDateIndex(macs)
        // One lookup per Mac: the join normalises the identifiers each time it is asked.
        let isPlaced = macs.map { Self.isPlaced($0, in: index) }
        let placed = zip(macs, isPlaced).filter(\.1).map(\.0)
        self.index = index
        unplacedBySerial = zip(macs, isPlaced).filter { !$0.1 }
            .reduce(into: [:]) { counts, pair in
                if let serial = Self.key(pair.0.serial) { counts[serial, default: 0] += 1 }
            }
        macCount = macs.count
        placedCount = placed.count
        unmanagedCount = placed.filter { BinaryMissing.managed($0.managedFlag.text) == false }.count
        unknownCount = placed.filter { BinaryMissing.managed($0.managedFlag.text) == nil }.count
        // `macs` starts with one entry per `computers` row, so the prefix is the dated Macs.
        // Counted by Outreach's rule on the flag the figures above use (`computers` first, else
        // `device-compliance`), so a flag-less row that only compliance calls unmanaged is left out
        // of the figures and listed there as binary missing. A contact only `device-compliance`
        // dates counts as a check-in, as in Outreach's merged record, so that Mac is not counted.
        unmanagedNoBinaryCount = zip(zip(macs, isPlaced).prefix(computers.count), computers)
            .filter { pair, row in
                // The unmanaged test first: it is cheap, and the row's dates are decoded only
                // for the few Macs that pass it. Never-inventoried only matters to a Mac that
                // reads as managed, which this count leaves out.
                guard pair.1, BinaryMissing.managed(pair.0.managedFlag.text) == false else {
                    return false
                }
                let contacted = Self.key(pair.0.serial).map {
                    contactedByCompliance.contains($0) && joins(pair.0, $0)
                } ?? false
                return BinaryMissing.isMissing(
                    managedState: pair.0.managedFlag.text,
                    neverCheckedIn: ComputerDates(item: row).checkIn == nil && !contacted)
            }.count
    }

    /// A row carrying all of the Mac's own identifiers finds it. This is the lookup `result`
    /// makes for every row, so the Macs the counts subtract are the Macs the rows drop; a Mac
    /// whose serial another shares but whose ID is its own is placed, and a row keyed by the
    /// shared serial alone is still `.unmatched` and kept.
    private static func isPlaced(_ mac: ComputerDates, in index: ComputerDateIndex) -> Bool {
        index.match(jamfID: mac.jamfID, serial: mac.serial) != nil
    }

    /// How many of the Macs `unplacedCount` holds carry the serial. The rows of another source
    /// (`security`) that name a Mac with it include those Macs.
    func unplaced(serial: String?) -> Int {
        Self.key(serial).flatMap { unplacedBySerial[$0] } ?? 0
    }

    fileprivate func result(jamfID: String?, serial: String?) -> FleetScope.KeepResult {
        guard Self.key(jamfID) != nil || Self.key(serial) != nil,
              let mac = index.match(jamfID: jamfID, serial: serial) else { return .unmatched }
        return BinaryMissing.managed(mac.managedFlag.text) == false ? .leftOut : .kept
    }

    /// The keys' answer for one Devices record, whatever the switch says: the per-row screens
    /// ask it for the left-out Macs they count, and the Devices list for a held kept chip.
    func keeps(_ record: DeviceInventoryRecord) -> FleetScope.KeepResult {
        result(jamfID: record.jamfID, serial: record.serial)
    }

    /// The keys over the rows of the two sources, built whatever the switch says
    /// (`FleetScope.unmanagedKeys` is the switch-guarded entry). A source the caller could not
    /// read is nil; nil when neither could be read. `computerDates` are the `computers` rows
    /// already decoded (`DeviceRecordMerger.computerDates`), used when there is one per row.
    static func make(
        computers: [[String: Any]]?, compliance: [[String: Any]]?,
        computerDates: [ComputerDates]? = nil
    ) -> UnmanagedKeys? {
        guard computers != nil || compliance != nil else { return nil }
        var unreadable: Set<Source> = []
        if computers == nil { unreadable.insert(.computers) }
        if compliance == nil { unreadable.insert(.compliance) }
        return UnmanagedKeys(
            computers: computers ?? [], compliance: compliance ?? [], unreadable: unreadable,
            computerDates: computerDates)
    }

    static func key(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

/// What a surface says about the devices a scope left out. Every count is `Int?`: nil means the
/// number could not be read (never 0), and the whole note is nil with the switch off, so a
/// renderer that skips a nil note prints nothing then.
struct FleetScopeNote: Sendable, Equatable {
    var macsLeftOut: Int?
    var mobileLeftOut: Int?
    var macsUnknown: Int?
    /// Mobile devices with no readable managed state, kept like the Macs in `macsUnknown`.
    var mobileUnknown: Int?
    /// Sources the Mac counts could not read; any entry means "could not be fully counted".
    var unreadableSources: Set<UnmanagedKeys.Source> = []
    /// Devices a row-level join could not place (devices, not device-by-EA rows).
    var unmatched: Int?
    /// Figures that stay whole-fleet, named for the caption.
    var wholeFleetFigures: [String] = []
    /// The workspace has no Macs: the note says nothing about them, where a nil `macsLeftOut`
    /// would read "could not be counted".
    var macsAbsent = false
    /// Mobile devices exist and the scope could not tell any of them apart, so their
    /// `mobileLeftOut` is nil because it could not be counted, not because there are none.
    var mobileUncounted = false
    /// The saved switch changed after the run these figures come from: true when it was turned
    /// on since, false when turned off since, nil when it agrees or is not known.
    var switchedSinceRun: Bool?
    /// Of the Macs left out, how many have no Jamf binary and so stay under Outreach (Decision 6);
    /// nil or 0 says nothing.
    var macsLeftOutNoBinary: Int?
    /// Jamf School devices of no known platform that were left out: neither the Macs' nor the
    /// mobile devices' count holds them. nil or 0 says nothing.
    var unplatformedLeftOut: Int?
    /// The whole screen counts every device (a page of whole-fleet figures), so the note says
    /// that of the screen and names no figure.
    var coversWholeScreen = false
    /// The match this note sits beside was rebuilt on screen from the newest collected files, of
    /// any age and without the keys the day's summary resolved, so it can differ from the
    /// summary's own share when a file is older than the cache limit.
    var readsNewestFiles = false

    /// The switch is on and every count of devices it left out was read and is 0: nothing was
    /// hidden, so the note is no loss to draw. A count that could not be read, a source that
    /// could not be read and a flip since the run are not a measured zero.
    var leftNothingOut: Bool {
        // A nil mobile or unplatformed count is none here: the writer sets a mobile count with its
        // key and flags a count it could not make as `mobileUncounted` (no key), and a Mac source
        // that could not be read is `unreadableSources`. A marker with the key and no readable
        // count (the decoder keeps only counts of 0 and up) is `mobileUncounted` too.
        (macsAbsent || macsLeftOut == 0) && !mobileUncounted && (mobileLeftOut ?? 0) == 0
            && (unplatformedLeftOut ?? 0) == 0 && unreadableSources.isEmpty
            && switchedSinceRun == nil && (macsLeftOut != nil || mobileLeftOut != nil)
    }

    /// A note that only says devices are counted whole: nothing was left out, so nothing in it
    /// is a count of devices the switch hid.
    var countsEveryDevice: Bool {
        (coversWholeScreen || !wholeFleetFigures.isEmpty) && macsAbsent && mobileLeftOut == nil
            && !mobileUncounted && switchedSinceRun == nil && unreadableSources.isEmpty
            && unplatformedLeftOut == nil
    }
}
