import Foundation

/// Finds the inventory record (a Jamf Pro computer or mobile device, a Jamf School device) a
/// probe row describes, by identifier only. Same rule as
/// `DeviceRecordMerger`: a candidate shares an identifier with the probe and no identifier
/// they both carry differs. A name never decides. An identifier value on more than
/// `DeviceRecordMerger.maxRecordsPerSharedIdentifier` records is a placeholder and joins nothing.
struct DeviceCorrelation: Sendable {
    enum Match: Equatable, Sendable {
        case matched(Int, via: DeviceIdentifier)
        case unmatched
        /// The positions of every record the row could be.
        case ambiguous([Int])
        case noIdentifier
    }

    private let records: [DeviceInventoryRecord]
    private let index: [DeviceIdentifier: [String: [Int]]]

    init(records: [DeviceInventoryRecord]) {
        self.records = records
        var index: [DeviceIdentifier: [String: [Int]]] = [:]
        for (position, record) in records.enumerated() {
            for (kind, value) in record.identifiers {
                index[kind, default: [:]][value, default: []].append(position)
            }
        }
        self.index = index
    }

    /// The identifiers of `record`, a record of this list, that `match` can use: one held by more
    /// than `DeviceRecordMerger.maxRecordsPerSharedIdentifier` records is a placeholder.
    func usableIdentifiers(
        of record: DeviceInventoryRecord
    ) -> [(kind: DeviceIdentifier, value: String)] {
        let cap = DeviceRecordMerger.maxRecordsPerSharedIdentifier
        return record.identifiers.filter { (index[$0.kind]?[$0.value]?.count ?? 0) <= cap }
    }

    /// The positions of the records with none of `kinds` usable: nothing a row could match.
    func positionsWithoutUsable(_ kinds: Set<DeviceIdentifier>) -> Set<Int> {
        Set(records.indices.filter { position in
            !usableIdentifiers(of: records[position]).contains { kinds.contains($0.kind) }
        })
    }

    /// `probe` carries the identifiers of the row to place (a record with only those set).
    func match(_ probe: DeviceInventoryRecord) -> Match {
        let identifiers = probe.identifiers
        guard !identifiers.isEmpty else { return .noIdentifier }
        let cap = DeviceRecordMerger.maxRecordsPerSharedIdentifier
        var via: [Int: DeviceIdentifier] = [:]
        // Strongest first, so a candidate keeps the strongest identifier it shares.
        for (kind, value) in identifiers {
            guard let holders = index[kind]?[value], holders.count <= cap else { continue }
            for position in holders
            where via[position] == nil && !probe.disagrees(with: records[position]) {
                via[position] = kind
            }
        }
        let strong = via.filter { $0.value.isStrong }
        let pool = strong.isEmpty ? via : strong
        switch pool.count {
        case 0: return .unmatched
        case 1: return pool.first.map { .matched($0.key, via: $0.value) } ?? .unmatched
        default: return .ambiguous(pool.keys.sorted())
        }
    }
}

/// Which Protect computers are Jamf Pro computers, or on a Jamf School workspace (2.11) Jamf
/// School devices. Protect's `uuid` is taken to be the hardware UUID, the inventory's `udid`
/// (Protect writes it lowercased; identifiers compare lowercased); `hostname` is never matched.
struct ProtectProCorrelation: Sendable {
    /// The inventory Protect is matched against.
    enum Inventory: Sendable {
        case jamfPro, jamfSchool

        var product: String { self == .jamfPro ? "Jamf Pro" : "Jamf School" }
    }

    var inventory = Inventory.jamfPro
    var protectCount = 0
    /// How many inventory records the match ran against.
    var inventorySize = 0
    /// Records the scope left out that could have matched (a UDID or serial). With
    /// `inventorySize` 0 and this above 0 the inventory is not missing: the setting left every
    /// Mac out, and collecting it again would change nothing.
    var leftOutSize = 0
    var matched = 0
    var ambiguous = 0
    var noIdentifier = 0
    /// Protect rows that matched a Jamf Pro computer an earlier row already claimed.
    var duplicates = 0
    var notInPro: [ProtectComputerRow] = []
    var proWithoutProtect: [DeviceInventoryRecord] = []
    /// Each matched Protect row and the position of its record in the list `build` was given;
    /// on a duplicate only the first row in file order. `protectIndex` is the row's position in
    /// `protect`, which `ProtectAgentHealth.macs` follows.
    var pairs: [Pair] = []
    /// Positions of the records some ambiguous Protect row could be.
    var ambiguousRecords = Set<Int>()
    /// Positions of the records with no usable UDID or serial: no Protect row can reach them.
    var noIdentifierRecords = Set<Int>()

    struct Pair: Sendable {
        let protect: ProtectComputerRow
        let protectIndex: Int
        let recordIndex: Int
    }

    /// Protect computers that carry a UUID or serial: the denominator of the match.
    var identified: Int { protectCount - noIdentifier }

    /// matched of the identified computers less duplicates, so each Mac counts once; nil with no
    /// inventory or no identified Protect computer.
    var matchedShare: MobileSummary.Share? {
        let of = identified - duplicates
        return inventorySize > 0 && of > 0 ? .init(met: matched, of: of) : nil
    }

    /// `leftOut` are the Macs the scope leaves out of `pro`. They are matched too, so a Protect
    /// row that is one of them is not counted: it is a left-out Mac's, not a Protect Mac no
    /// inventory knows. A row two Macs could be, or none, stays, as the one rule keeps it.
    static func build(
        protect: [ProtectComputerRow], pro: [DeviceInventoryRecord],
        leftOut: [DeviceInventoryRecord] = []
    ) -> ProtectProCorrelation {
        let correlation = DeviceCorrelation(records: pro + leftOut)
        var result = ProtectProCorrelation(protectCount: protect.count)
        var claimed = Set<Int>()
        var dropped = 0
        for (index, row) in protect.enumerated() {
            var probe = DeviceInventoryRecord.empty(id: "protect", source: "protect")
            probe.udid = row.uuid
            probe.serial = row.serial ?? ""
            switch correlation.match(probe) {
            case .matched(let position, _) where position >= pro.count: dropped += 1
            case .matched(let position, _):
                if claimed.insert(position).inserted {
                    result.matched += 1
                    result.pairs.append(
                        Pair(protect: row, protectIndex: index, recordIndex: position))
                } else {
                    result.duplicates += 1
                }
            case .unmatched: result.notInPro.append(row)
            case .ambiguous(let positions):
                result.ambiguous += 1
                result.ambiguousRecords.formUnion(positions.filter { $0 < pro.count })
            case .noIdentifier: result.noIdentifier += 1
            }
        }
        result.protectCount -= dropped
        result.noIdentifierRecords = correlation.positionsWithoutUsable([.udid, .serial])
            .filter { $0 < pro.count }
        // A record with no UDID or serial can never match, so it is not inventory to match against.
        result.inventorySize = pro.filter {
            $0.identifier(.udid) != nil || $0.identifier(.serial) != nil
        }.count
        result.leftOutSize = leftOut.filter {
            $0.identifier(.udid) != nil || $0.identifier(.serial) != nil
        }.count
        result.proWithoutProtect = pro.enumerated()
            .filter { !claimed.contains($0.offset) }.map(\.element)
        return result
    }

    /// Against Jamf School devices by `udid`, then serial. Every device can match, but only
    /// Macs can run Protect, so `proWithoutProtect` lists the Macs no Protect computer claimed.
    ///
    /// Under `scope` the Macs Jamf School marks unmanaged are not inventory, as the Jamf Pro
    /// match leaves them out; every other platform stays, since the scope a day's Mac share
    /// records is the Macs'.
    static func build(
        protect: [ProtectComputerRow], school all: [SchoolFleetService.Device],
        scope: FleetScope = .whole
    ) -> ProtectProCorrelation {
        let school = all.filter { $0.platform != "macOS" || scope.keeps(managed: $0.isManaged) }
        let leftOut = all.filter { $0.platform == "macOS" && !scope.keeps(managed: $0.isManaged) }
        // The position is the id: two School rows can share an `id` when neither has a udid.
        func record(_ device: SchoolFleetService.Device, _ position: Int) -> DeviceInventoryRecord {
            var record = DeviceInventoryRecord.empty(id: "\(position)", source: "school")
            record.name = device.name
            record.serial = device.serial
            record.udid = device.udid
            record.osVersion = device.os
            return record
        }
        let records = school.enumerated().map { record($1, $0) }
        let macs = Set(school.indices.filter { school[$0].platform == "macOS" }.map { "\($0)" })
        var result = build(
            protect: protect, pro: records,
            leftOut: leftOut.enumerated().map { record($1, school.count + $0) })
        result.inventory = .jamfSchool
        result.proWithoutProtect.removeAll { !macs.contains($0.id) }
        return result
    }

    /// nil when there is no Jamf Pro `computers` snapshot (or, for Jamf School, no
    /// `school-devices` snapshot) to match against. `computers` is a read of that snapshot the
    /// caller already made under the same scope and keys, so a run that also matches Security
    /// Cloud parses a large file once; without one this reads it. `schoolSnapshot` is the same
    /// for the School device list.
    static func load(
        protect: [ProtectComputerRow], profile: String, demoMode: Bool, school: Bool = false,
        scope: FleetScope = .whole, keys: UnmanagedKeys? = nil,
        computers: DeviceInventoryService.ComputerRecordsRead? = nil,
        schoolSnapshot: SchoolFleetService.Snapshot? = nil
    ) -> ProtectProCorrelation? {
        if school, !demoMode {
            let snapshot = schoolSnapshot ?? SchoolFleetService.load(profile: profile)
            guard snapshot.devicesDate != nil else { return nil }
            return build(protect: protect, school: snapshot.devices, scope: scope)
        }
        if demoMode { return build(protect: protect, pro: DemoData.outreachRecords) }
        let split = computers != nil ? computers?.split : DeviceInventoryService
            .cachedComputerRecordsSplit(profile: profile, scope: scope, keys: keys)
        return split.map { build(protect: protect, pro: $0.kept, leftOut: $0.leftOut) }
    }
}

extension DeviceInventoryService.ComputerRecordsRead {
    /// The Macs of a read that gave some; nil for no snapshot and for one that cannot be read.
    var split: (kept: [DeviceInventoryRecord], leftOut: [DeviceInventoryRecord])? {
        guard case .read(let kept, let leftOut, _) = self else { return nil }
        return (kept, leftOut)
    }
}

/// Which Security Cloud risk rows are devices of this environment's inventory, by `externalId`
/// (the device UDID; Security Cloud writes it lowercased, Jamf Pro uppercase, so identifiers
/// compare lowercased). The inventory is the Jamf Pro computers and mobile devices; Jamf School
/// devices are never matched, since they reach Security Cloud by management ID, which the reduced
/// rows do not keep. A name never joins and a row with no `externalId` is counted apart.
struct SecurityCloudCorrelation: Sendable {
    var securityCount = 0
    var inventorySize = 0
    var matched = 0
    var ambiguous = 0
    var noIdentifier = 0
    /// Rows that matched a device an earlier row already claimed, as Protect counts them.
    var duplicates = 0
    /// Each device and the row that describes it: the row with the newest `lastDnsTraffic`, a
    /// row with none after every dated one, ties in file order. `rowIndex` is the position in
    /// `rows`, `recordIndex` the position in the inventory `build` was given.
    var pairs: [Pair] = []
    /// Positions of the records some ambiguous row could be.
    var ambiguousRecords = Set<Int>()
    /// Positions of the records with no usable UDID: no row can reach them.
    var noIdentifierRecords = Set<Int>()
    /// Identified rows that matched no device and whose `osType` is named but not one of Apple's
    /// five (`SecurityRiskRow.isApplePlatform`); the screens count them apart. A row that
    /// matched a device is Apple whatever its `osType`, since inventory holds Apple devices only.
    var otherPlatformRows = 0
    /// Identified rows that matched no device and carry no `osType`, or a blank one: not known to
    /// be another platform, so not counted as one. Left out of the Apple share.
    var unrecognisedPlatformRows = 0
    private var appleIdentified = 0
    private var appleMatched = 0
    private var appleDuplicates = 0

    struct Pair: Equatable, Sendable {
        let rowIndex: Int
        let recordIndex: Int
    }

    /// Rows that carry an `externalId`: the denominator of the match.
    var identified: Int { securityCount - noIdentifier }

    /// matched of the identified rows less duplicates, so each device counts once; nil with no
    /// inventory or no identified row. Spans every row: the summary, Config Doctor and Trends
    /// read it.
    var matchedShare: MobileSummary.Share? {
        let of = identified - duplicates
        return inventorySize > 0 && of > 0 ? .init(met: matched, of: of) : nil
    }

    /// `matchedShare` over the Apple rows alone, the figure the Security screens show.
    var appleShare: MobileSummary.Share? {
        let of = appleIdentified - appleDuplicates
        return inventorySize > 0 && of > 0 ? .init(met: appleMatched, of: of) : nil
    }

    /// `leftOut` are the devices the scope leaves out of `records`; a row that is one of them is
    /// not counted (see `ProtectProCorrelation.build`).
    static func build(
        rows: [SecurityRiskRow], inventory records: [DeviceInventoryRecord],
        leftOut: [DeviceInventoryRecord] = []
    ) -> SecurityCloudCorrelation {
        let correlation = DeviceCorrelation(records: records + leftOut)
        // Only a UDID can match, so a record with none is not inventory to match against.
        var result = SecurityCloudCorrelation(
            inventorySize: records.filter { $0.identifier(.udid) != nil }.count)
        result.noIdentifierRecords = correlation.positionsWithoutUsable([.udid])
            .filter { $0 < records.count }
        var claimed = Set<Int>()
        var counted = 0
        for index in visitOrder(rows) {
            let row = rows[index]
            let match = correlation.match(udidRecord(row.externalId, source: "security-cloud"))
            if case .matched(let position, _) = match, position >= records.count { continue }
            counted += 1
            result.tally(
                match, rowIndex: index, osType: row.osType, claimed: &claimed,
                keptCount: records.count)
        }
        result.securityCount = counted
        return result
    }

    /// Newest `lastDnsTraffic` first, so a device with an old HIGH row and a current SECURED row
    /// reads SECURED; the order decides only which row is paired, not any count.
    private static func visitOrder(_ rows: [SecurityRiskRow]) -> [Int] {
        rows.indices.sorted { a, b in
            switch (rows[a].lastDnsTraffic, rows[b].lastDnsTraffic) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a < b
            }
        }
    }

    private mutating func tally(
        _ match: DeviceCorrelation.Match, rowIndex: Int, osType: String?, claimed: inout Set<Int>,
        keptCount: Int
    ) {
        if case .noIdentifier = match {
            noIdentifier += 1
            return
        }
        var apple = SecurityRiskRow.isApplePlatform(osType)
        if case .matched = match { apple = true }
        if apple {
            appleIdentified += 1
        } else if osType?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            unrecognisedPlatformRows += 1
        } else {
            otherPlatformRows += 1
        }
        switch match {
        case .matched(let position, _):
            if claimed.insert(position).inserted {
                matched += 1
                if apple { appleMatched += 1 }
                pairs.append(Pair(rowIndex: rowIndex, recordIndex: position))
            } else {
                duplicates += 1
                if apple { appleDuplicates += 1 }
            }
        case .ambiguous(let positions):
            ambiguous += 1
            ambiguousRecords.formUnion(positions.filter { $0 < keptCount })
        case .unmatched, .noIdentifier: break
        }
    }

    /// A record carrying only a UDID, for a device whose snapshot offers nothing else to join on.
    static func udidRecord(_ udid: String?, source: String) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: source, source: source)
        record.udid = udid ?? ""
        return record
    }

    /// Against Jamf Pro: the `computers` snapshot plus the mobile devices' `general.udid`; nil
    /// when neither snapshot exists, and when either is on disk and unreadable (the match
    /// would read the devices it cannot see as unmatched). Protect's match stays computers
    /// only. `read` is a read of
    /// the `computers` snapshot the caller already made under the same scope and keys (see
    /// `ProtectProCorrelation.load`); without one this reads it.
    static func load(
        rows: [SecurityRiskRow], profile: String, mobile: MobileFleetService.Snapshot,
        scope: FleetScope = .whole, mobileScope: FleetScope = .whole, keys: UnmanagedKeys? = nil,
        computers read: DeviceInventoryService.ComputerRecordsRead? = nil
    ) -> SecurityCloudCorrelation? {
        // An unreadable `computers` file is not "no Macs": a match over the mobile devices alone
        // would replace one that counts both, so the caller keeps the one it holds. An unreadable
        // mobile list is not "no mobile devices" either.
        guard !mobile.inventoryUnreadable else { return nil }
        let computers: (kept: [DeviceInventoryRecord], leftOut: [DeviceInventoryRecord])?
        switch read ?? DeviceInventoryService.readComputerRecordsSplit(
            profile: profile, scope: scope, keys: keys) {
        case .unreadable: return nil
        case .absent: computers = nil
        case .read(let kept, let leftOut, _): computers = (kept, leftOut)
        }
        guard computers != nil || mobile.isDetected else { return nil }
        let split = mobileScope.partition(
            mobile.richDevices, managed: MobileSummary.managedFlag(of:))
        let leftOutMobile = mobile.richDevices.filter {
            !mobileScope.keeps(managed: MobileSummary.managedFlag(of: $0))
        }
        func udid(_ device: MobileDeviceInventoryItem) -> DeviceInventoryRecord {
            udidRecord(device.general?.udid, source: "mobile")
        }
        return build(
            rows: rows, inventory: (computers?.kept ?? []) + split.kept.map(udid),
            leftOut: (computers?.leftOut ?? []) + leftOutMobile.map(udid))
    }
}
