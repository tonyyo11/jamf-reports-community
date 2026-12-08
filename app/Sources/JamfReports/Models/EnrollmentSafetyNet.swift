import Foundation

/// The enrollment safety net (amendment part 1): whether a wiped ADE Mac would be forced back
/// under management. It joins three lists, the ADE device list, the computer prestage scope
/// map and the newest `computers` snapshot, and judges only when all three are from the same
/// local day and the login is known to see every computer. One reader for the Management
/// health card, the workbook tab, the HTML report and the Computers filter.
///
/// Until PR 3b every device-list row not in inventory counts as "assigned, never enrolled".
struct EnrollmentSafetyNet: Sendable, Equatable {

    /// What the two snapshots decode to, through `ServerHealth.loadFact`.
    enum Input: Sendable, Equatable {
        case devices(instances: Int, rows: [Device])
        /// Serial keys (`HardwareEncryption.serialKey`) of every Mac a prestage holds.
        case scope(Set<String>)
    }

    struct Device: Sendable, Equatable {
        /// As Jamf gives it, through `ConfigSchema.displayText` (a peer can write the snapshot).
        let serial: String
        let key: String?
        let model: String
        let profileStatus: String

        var isMac: Bool { model.hasPrefix("Mac") || model.hasPrefix("iMac") }

        /// A row with no model is a Mac when inventory, which lists Macs only, holds its serial.
        func isMac(inventory: Set<String>) -> Bool {
            isMac || (model.trimmingCharacters(in: .whitespaces).isEmpty
                      && key.map(inventory.contains) == true)
        }
    }

    enum Section: Sendable, Equatable {
        case judged
        /// The server has no ADE instance: nothing to judge.
        case noInstances
        case notJudged(String)
    }

    enum RuleState: Sendable, Equatable {
        case judged
        case notJudged(String)
    }

    /// The snapshots a list was built from, so Computers can tell when they were replaced.
    struct Stamps: Codable, Sendable, Hashable {
        var devices: Date?
        var scope: Date?
        var computers: Date?

        static let userInfoKey = "safetyNetStamps"

        var json: String? {
            (try? Self.encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
        }

        init(devices: Date?, scope: Date?, computers: Date?) {
            (self.devices, self.scope, self.computers) = (devices, scope, computers)
        }

        init?(json: String) {
            guard let value = try? Self.decoder.decode(Self.self, from: Data(json.utf8))
            else { return nil }
            self = value
        }

        /// The stamps a navigation asks Computers to open with; only a post to Computers.
        static func pending(from userInfo: [AnyHashable: Any]?, destination: Tab) -> String? {
            destination == .devices ? userInfo?[userInfoKey] as? String : nil
        }

        private static var encoder: JSONEncoder {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = [.sortedKeys]
            return encoder
        }
        private static var decoder: JSONDecoder {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return decoder
        }
    }

    var section: Section
    /// Finding A: enrolled, in no prestage.
    var noPrestage: RuleState = .notJudged("")
    var noPrestageDevices: [Device] = []
    /// Facts, nil when not judged.
    var neverEnrolled: Int?
    var notOnADEList: Int?
    /// Device-list rows that are not Macs; counted once, never listed.
    var notMacs: Int?
    var stamps = Stamps(devices: nil, scope: nil, computers: nil)

    /// The serial keys finding A lists, for the Computers filter.
    var noPrestageKeys: Set<String> { Set(noPrestageDevices.compactMap(\.key)) }

    /// The privileges to name when jamf-cli names none.
    static let devicesPrivilege = "Read Device Enrollment Program Instances"
    static let scopePrivilege = "Read Computer PreStage Enrollments"

    /// The card and tab list this many serials, then "N of M".
    static let shownSerials = 10

    // MARK: - Loading

    /// Nil when the ADE device list was never attempted. `records` is the inventory (nil: the
    /// `computers` snapshot could not be read); only the rows it described count as in it.
    static func load(
        dataDir: URL, records: [DeviceInventoryRecord]?, maxCacheAgeHours: Int?,
        now: Date = Date()
    ) -> EnrollmentSafetyNet? {
        let devices = ServerHealth.loadFact(
            kind: ReportEngine.adeDevicesKind, dataDir: dataDir, now: now,
            maxAgeHours: maxCacheAgeHours
        ) { object, stale in decodeDevices(object).map { .value(.enrollment($0), stale: stale) } }
        if devices.0 == .notCollected { return nil }
        let scope = ServerHealth.loadFact(
            kind: ReportEngine.prestageScopeKind, dataDir: dataDir, now: now,
            maxAgeHours: maxCacheAgeHours
        ) { object, stale in decodeScope(object).map { .value(.enrollment($0), stale: stale) } }
        let computersDir = dataDir.appendingPathComponent("computers", isDirectory: true)
        let computersDay = FileManager.newestJSONFile(in: computersDir)
            .flatMap { FileManager.snapshotDate(of: $0, now: now) }.map { min($0, now) }
        let siteScope = (try? WorkspacePaths.confinedFolder(["state"], under: dataDir))
            .flatMap { SiteScopeRecord.loadRecord(stateDir: $0) }
        return judge(
            devices: devices, scope: scope, computersDay: computersDay,
            records: records, siteScope: siteScope)
    }

    static func decodeDevices(_ object: Any) -> Input? {
        guard let dict = object as? [String: Any],
              let instances = wholeCount(dict["instances"]),
              let rows = dict["rows"] as? [Any] else { return nil }
        return .devices(instances: instances, rows: rows.compactMap { item in
            guard let row = item as? [String: Any] else { return nil }
            let serial = row["serialNumber"] as? String
            return Device(
                serial: serial.map(ConfigSchema.displayText) ?? "",
                key: HardwareEncryption.serialKey(serial),
                model: (row["model"] as? String).map(ConfigSchema.displayText) ?? "",
                profileStatus: (row["profileStatus"] as? String)
                    .map(ConfigSchema.displayText) ?? "")
        })
    }

    static func decodeScope(_ object: Any) -> Input? {
        guard let map = (object as? [String: Any])?["serialsByPrestageId"] as? [String: Any]
        else { return nil }
        return .scope(Set(map.keys.compactMap(HardwareEncryption.serialKey)))
    }

    // MARK: - Judging

    /// The pure join. Section state first (the device list, the inventory's day, the login's
    /// scope), then each rule on its own inputs.
    static func judge(
        devices: (ServerHealth.FactState, asOf: Date?),
        scope: (ServerHealth.FactState, asOf: Date?),
        computersDay: Date?, records: [DeviceInventoryRecord]?, siteScope: SiteScopeRecord?,
        calendar: Calendar = .current
    ) -> EnrollmentSafetyNet {
        var net = EnrollmentSafetyNet(section: .judged)
        net.stamps = Stamps(devices: devices.asOf, scope: scope.asOf, computers: computersDay)
        guard case .value(.enrollment(.devices(let instances, let rows)), nil) = devices.0,
              let listDay = devices.asOf else {
            net.section = .notJudged(reason(
                devices.0, source: ServerHealth.sourceName(ReportEngine.adeDevicesKind),
                privilege: devicesPrivilege))
            return net
        }
        // Before the instance count, so a site-limited login never reads "no instances".
        if let refusal = siteScopeRefusal(siteScope) {
            net.section = .notJudged(refusal)
            return net
        }
        guard instances > 0 else {
            net.section = .noInstances
            return net
        }
        guard let records else {
            net.section = .notJudged(L("Not judged: inventory could not be read"))
            return net
        }
        guard let computersDay else {
            net.section = .notJudged(L("Not judged: inventory not collected"))
            return net
        }
        guard calendar.isDate(computersDay, inSameDayAs: listDay) else {
            net.section = .notJudged(L("Not judged: inventory is from \(day(computersDay))"))
            return net
        }
        let inventory = records.filter(\.carriesDates)
        let inInventory = Set(inventory.compactMap { HardwareEncryption.serialKey($0.serial) })
        // Unmanaged and binary-missing Macs are not enrolled, as Management health reads them.
        let enrolled = Set(inventory.filter {
            !$0.isBinaryMissing && !BinaryMissing.isUnmanaged($0.managedState)
        }.compactMap { HardwareEncryption.serialKey($0.serial) })
        let macs = rows.filter { $0.isMac(inventory: inInventory) }
        net.notMacs = rows.count - macs.count
        // A row with no serial cannot be matched to inventory, so no rule judges it.
        net.neverEnrolled = macs.filter { $0.key.map { !inInventory.contains($0) } ?? false }.count
        let listed = Set(rows.compactMap(\.key))
        net.notOnADEList = enrolled.subtracting(listed).count
        net.noPrestage = .judged
        guard case .value(.enrollment(.scope(let held)), nil) = scope.0,
              let scopeDay = scope.asOf else {
            net.noPrestage = .notJudged(reason(
                scope.0, source: ServerHealth.sourceName(ReportEngine.prestageScopeKind),
                privilege: scopePrivilege))
            return net
        }
        guard calendar.isDate(scopeDay, inSameDayAs: listDay) else {
            net.noPrestage = .notJudged(L("Not judged: prestage scope is from \(day(scopeDay))"))
            return net
        }
        net.noPrestageDevices = macs
            .filter { $0.key.map { enrolled.contains($0) && !held.contains($0) } ?? false }
            .sorted { $0.serial < $1.serial }
        return net
    }

    /// Judged only when the login sees every computer: `notApplicable` (an API client has no
    /// site), or `whole` from a verdict that compared the computer side.
    static func siteScopeRefusal(_ record: SiteScopeRecord?) -> String? {
        switch record?.scope {
        case .notApplicable?: return nil
        case .whole? where record?.computersCompared == true: return nil
        case .limited?: return L("Not judged: this login sees only some sites")
        default: return L("Not judged: not yet known whether this login sees every computer")
        }
    }

    /// The words for a source that is not current: a refusal names the privilege.
    static func reason(
        _ state: ServerHealth.FactState, source: String, privilege: String
    ) -> String {
        switch state {
        case .notPermitted(let names):
            return L("Not permitted: ")
                + (names.isEmpty ? privilege : ServerHealth.privilegeText(names))
        case .notConfigured: return L("Not judged: \(source) is not set up on this server")
        case .failed(let cause): return L("Not judged: \(source) could not be collected (\(cause))")
        case .value(_, let stale?):
            return L("Not judged: \(source) is from \(day(stale)), no longer current")
        case .unreadable, .notCollected, .value:
            return L("Not judged: \(source) could not be read")
        }
    }

    static func day(_ date: Date) -> String { ServerHealth.day(date) }
}

/// The words for the safety net; the card, the tab and the HTML report share them, so they
/// cannot disagree. English under `Localization.english` for reports.
extension EnrollmentSafetyNet {
    static var title: String { L("Enrollment safety net") }
    static var noPrestageTitle: String {
        L("Enrolled, in no prestage: a wipe will not bring it back under management")
    }
    static var noInstancesText: String {
        L("No Automated Device Enrollment instances on this server")
    }

    /// The section's state when it judged nothing, else nil.
    var sectionNote: String? {
        switch section {
        case .judged: nil
        case .noInstances: Self.noInstancesText
        case .notJudged(let reason): reason
        }
    }

    /// The facts as lines, each only when judged.
    var factLines: [String] {
        var lines: [String] = []
        if let count = neverEnrolled {
            lines.append(count == 1 ? L("Assigned, never enrolled: 1 Mac")
                         : L("Assigned, never enrolled: \(count) Macs"))
        }
        if let count = notOnADEList {
            lines.append(count == 1 ? L("Enrolled, not on this server's ADE list: 1 Mac")
                         : L("Enrolled, not on this server's ADE list: \(count) Macs"))
        }
        if let count = notMacs, count > 0 {
            lines.append(count == 1 ? L("Not Macs, not judged: 1 device")
                         : L("Not Macs, not judged: \(count) devices"))
        }
        return lines
    }

    /// "C02X, C02Y, … (10 of 23)": the first `shownSerials` serials of finding A.
    var noPrestageSerialsLine: String? {
        guard !noPrestageDevices.isEmpty else { return nil }
        let shown = noPrestageDevices.prefix(Self.shownSerials).map(\.serial)
        let list = shown.joined(separator: ", ")
        return noPrestageDevices.count > shown.count
            ? list + " " + L("(\(shown.count) of \(noPrestageDevices.count))") : list
    }

    /// The HTML "Needs attention" sentence while finding A is above zero.
    var attentionSentence: String? {
        let count = noPrestageDevices.count
        guard noPrestage == .judged, count > 0 else { return nil }
        return count == 1
            ? "1 enrolled Mac is in no prestage, so a wipe will not bring it back under management."
            : "\(count) enrolled Macs are in no prestage, so a wipe will not bring them back "
                + "under management."
    }
}
