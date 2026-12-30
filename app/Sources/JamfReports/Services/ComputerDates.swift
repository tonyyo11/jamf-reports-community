import Foundation

/// The three Jamf Pro dates of one Mac in a `computers` snapshot, with the identifiers that
/// find it from a row of another snapshot.
struct ComputerDates: Sendable, Hashable {
    var jamfID: String?
    var serial: String?
    /// `general.lastCheckIn`: the Jamf binary checking in.
    var checkIn: Date?
    /// `general.reportDate`: the Jamf binary submitting inventory.
    var inventory: Date?
    /// `general.lastContact`: any contact, MDM included. Nil before Jamf Pro 11.30 and for a
    /// Mac with no contact since it was first recorded.
    var contact: Date?
    /// `general.name` and `operatingSystem.version`, for the sheets that list a Mac.
    var name: String?
    var osVersion: String?
    /// The raw FileVault value (`FileVaultValue`); nil for a never-inventoried Mac.
    var fileVault: String?
    var neverInventoried: Bool
    var hardwareEncrypted: Bool?
    /// The managed flag as text (`DeviceInventoryService.managedFlag(ofComputer:)`); blank when
    /// the row carries none. Read by `FleetScope` only, and no part of the Mac's identity: two
    /// Macs that differ only here are equal and hash alike.
    var managedFlag: ManagedFlagText

    init(
        jamfID: String? = nil, serial: String? = nil,
        checkIn: Date? = nil, inventory: Date? = nil, contact: Date? = nil,
        name: String? = nil, osVersion: String? = nil,
        fileVault: String? = nil, neverInventoried: Bool = false, hardwareEncrypted: Bool? = nil,
        managedState: String = ""
    ) {
        self.managedFlag = ManagedFlagText(text: managedState)
        self.fileVault = fileVault
        self.neverInventoried = neverInventoried
        self.hardwareEncrypted = hardwareEncrypted
        self.name = name
        self.osVersion = osVersion
        self.jamfID = jamfID
        self.serial = serial
        self.checkIn = checkIn
        self.inventory = inventory
        self.contact = contact
    }

    /// One element of a `computers` snapshot. Jamf Pro's v4 inventory renamed
    /// `lastContactTime` to `lastCheckIn`; the older name is read for a snapshot that has it,
    /// and so are the flat `last_check_in` and `last_contact` of the fixtures and exports that
    /// have no `general` section. Jamf's own `general.lastContact` is a different field: any
    /// contact, MDM included. The FileVault, never-inventoried and hardware fields are read
    /// only with `security`: the HTML report builds this about nine times per Mac.
    init(item: [String: Any], security: Bool = false) {
        let general = item["general"] as? [String: Any] ?? [:]
        let text = Self.text
        func date(_ values: [String: Any], _ keys: [String]) -> Date? {
            text(values, keys).flatMap(DeviceInventoryService.parseDate)
        }
        let checkIn = date(general, ["lastCheckIn", "lastContactTime", "lastContactDate"])
            ?? date(item, ["lastContactDate", "last_check_in", "last_contact"])
        let (jamfID, serial) = Self.identifiers(of: item)
        self.init(
            jamfID: jamfID,
            serial: serial,
            checkIn: checkIn,
            inventory: date(general, ["reportDate", "lastReportDate"])
                ?? date(item, ["lastReportDate"]),
            contact: date(general, ["lastContact"]),
            name: text(general, ["name"]) ?? text(item, ["name"]),
            osVersion: text(item["operatingSystem"] as? [String: Any] ?? [:], ["version"])
                ?? text(item, ["operatingSystemVersion"]) ?? text(general, ["osVersion"]),
            managedState: DeviceInventoryService.managedFlag(ofComputer: item))
        guard security else { return }
        neverInventoried = NeverInventoried.isNeverInventoried(computer: item)
        hardwareEncrypted = HardwareEncryption.isHardwareEncrypted(computer: item)
        if !neverInventoried { fileVault = FileVaultValue.raw(computer: item) }
    }

    /// Only what `UnmanagedKeys` joins on: the Jamf ID, the serial and the managed flag. The
    /// Devices loader has already parsed every row's dates, name and version into its record, so
    /// the keys skip a second parse of them (the date formatter is most of a row's cost).
    init(identifiersOf item: [String: Any]) {
        let (jamfID, serial) = Self.identifiers(of: item)
        self.init(
            jamfID: jamfID, serial: serial,
            managedState: DeviceInventoryService.managedFlag(ofComputer: item))
    }

    /// The one reading of a row's Jamf ID and serial, for `init(item:)` and `init(identifiersOf:)`.
    private static func identifiers(of item: [String: Any]) -> (jamfID: String?, serial: String?) {
        let general = item["general"] as? [String: Any] ?? [:]
        let hardware = item["hardware"] as? [String: Any] ?? [:]
        return (
            jamfID(of: item),
            text(hardware, ["serialNumber"]) ?? text(general, ["serialNumber"]))
    }

    /// A row's Jamf ID: the top-level `id`, where Jamf Pro's list puts it, else `general.id`
    /// (older snapshots and fixtures). The Devices record reads it from here too, so the keys,
    /// the dates and the record cannot name one Mac by two IDs.
    static func jamfID(of item: [String: Any]) -> String? {
        let general = item["general"] as? [String: Any] ?? [:]
        return numericID(item["id"]) ?? numericID(general["id"])
    }

    private static func text(_ values: [String: Any], _ keys: [String]) -> String? {
        keys.lazy.compactMap { values[$0] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private static func numericID(_ value: Any?) -> String? {
        let text: String? = switch value {
        case let value as String: value
        case _ as Bool: nil
        case let value as NSNumber: value.stringValue
        default: nil
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber)
        else { return nil }
        return trimmed
    }

    /// The Macs of a `computers` snapshot, and whether any of them carries a FileVault value
    /// (a snapshot collected without `diskEncryption` and `operatingSystem` carries none).
    static func decodeComputerSnapshot(_ data: Data) -> ComputerSnapshot? {
        decodeSnapshot(data, security: true).map { ComputerSnapshot(rows: $0) }
    }

    /// The Macs of a `computers` snapshot: a bare array, or an envelope with `results`.
    /// Nil when the data is neither.
    static func decodeSnapshot(_ data: Data, security: Bool = false) -> [ComputerDates]? {
        ReportEngine.snapshotRows(data, kinds: CoreDashboard.computersKinds)
            .map { decodeSnapshot(rows: $0, security: security) }
    }

    /// The Macs of rows `ReportEngine.snapshotRows` already parsed, for a caller that also needs
    /// the raw rows and so parses the file once.
    static func decodeSnapshot(rows: [[String: Any]], security: Bool = false) -> [ComputerDates] {
        rows.map { ComputerDates(item: $0, security: security) }
    }
}

/// A managed flag carried beside a Mac's dates without joining its `==` or hash, so a flag
/// read for the scope cannot change a drift diff, a change-filter set or a golden.
struct ManagedFlagText: Hashable, Sendable {
    var text: String
    static func == (_: Self, _: Self) -> Bool { true }
    func hash(into _: inout Hasher) {}
}

struct ComputerSnapshot: Sendable {
    let rows: [ComputerDates]
    let fileVaultReported: Bool
    /// Who the unmanaged scope leaves out of this file, as the daily summary decides it
    /// (`UnmanagedKeys`: the file's own rows and that day's `device-compliance`). In memory only.
    /// Nil when the file was read without a scope: each row then counts by its own flag.
    let keys: UnmanagedKeys?

    init(rows: [ComputerDates], fileVaultReported: Bool? = nil, keys: UnmanagedKeys? = nil) {
        self.rows = rows
        self.fileVaultReported = fileVaultReported ?? rows.contains { $0.fileVault != nil }
        self.keys = keys
    }
}

extension BinaryMissing {
    /// The rule for one element of a `computers` snapshot, which dates every Mac: the managed
    /// flag the Devices screen reads (`general.remoteManagement.managed`, `general.managed`,
    /// `isManaged`, `managed`) and no check-in date.
    static func isMissing(computer item: [String: Any]) -> Bool {
        isMissing(
            managedState: DeviceInventoryService.managedFlag(ofComputer: item),
            neverCheckedIn: ComputerDates(item: item).checkIn == nil,
            neverInventoried: NeverInventoried.isNeverInventoried(computer: item))
    }
}

/// Finds a Mac's dates from a row that carries a Jamf ID, a serial or both, by the identifiers
/// the Devices merge uses (`DeviceRecordMerger`): the Jamf ID first, then the serial. An
/// identifier two Macs share finds neither (a logic-board swap leaves two records on one
/// serial), and a serial never joins two records whose Jamf IDs differ. A computer name never
/// decides: two Macs can share one.
struct ComputerDateIndex: Sendable {
    private let byID: [String: ComputerDates]
    private let bySerial: [String: ComputerDates]
    /// Every identifier, shared ones included, for `contains`.
    private let allIDs: Set<String>
    private let idsBySerial: [String: [String?]]
    /// How many Macs the source listed, and the date of the file they came from where the reader
    /// set one: what dates an age counted from them (`JudgingDate`).
    let macCount: Int
    var collected: Date?

    init(_ computers: [ComputerDates]) {
        macCount = computers.count
        byID = Self.unique(computers) { $0.jamfID }
        bySerial = Self.unique(computers) { $0.serial }
        allIDs = Set(computers.compactMap { Self.key($0.jamfID) })
        var idsBySerial: [String: [String?]] = [:]
        for computer in computers {
            guard let serial = Self.key(computer.serial) else { continue }
            idsBySerial[serial, default: []].append(Self.key(computer.jamfID))
        }
        self.idsBySerial = idsBySerial
    }

    /// Nil when the data is not a `computers` snapshot.
    init?(snapshot data: Data) {
        guard let computers = ComputerDates.decodeSnapshot(data) else { return nil }
        self.init(computers)
    }

    func match(jamfID: String?, serial: String?) -> ComputerDates? {
        let id = Self.key(jamfID)
        if let id, let found = byID[id] { return found }
        guard let serial = Self.key(serial), let found = bySerial[serial] else { return nil }
        if let id, let theirs = Self.key(found.jamfID), theirs != id { return nil }
        return found
    }

    /// Whether any record could be this Mac under `match`'s rules, counting identifiers two
    /// records share, which `match` refuses. True with a nil `match` means "more than one".
    func contains(jamfID: String?, serial: String?) -> Bool {
        let id = Self.key(jamfID)
        if let id, allIDs.contains(id) { return true }
        guard let serial = Self.key(serial), let ids = idsBySerial[serial] else { return false }
        return id == nil || ids.contains { $0 == nil || $0 == id }
    }

    private static func unique(
        _ computers: [ComputerDates], by identifier: (ComputerDates) -> String?
    ) -> [String: ComputerDates] {
        var seen: [String: ComputerDates] = [:]
        var shared: Set<String> = []
        for computer in computers {
            guard let key = key(identifier(computer)) else { continue }
            if seen[key] != nil { shared.insert(key) } else { seen[key] = computer }
        }
        return seen.filter { !shared.contains($0.key) }
    }

    private static func key(_ identifier: String?) -> String? {
        let trimmed = identifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
