import Foundation

/// A device the fleet views can deep-link to.
struct DeviceRef: Sendable, Hashable, Identifiable {
    let id: String
    let name: String
}

/// Reads the latest `ddm-device-status` snapshot (written by the per-device
/// scan phase in `ReportEngine+DeviceScan`) and aggregates it for the DDM
/// screen, the Devices panel and the workbook. Pure over the snapshot.
struct DDMDeviceStatusService: Sendable {

    static let kind = "ddm-device-status"

    struct IdentifierSummary: Sendable, Equatable, Identifiable {
        var id: String { identifier }
        let identifier: String
        let active: Int
        let inactive: Int
        let invalid: Int
        /// Same identifier both active and inactive on ONE device.
        let mixed: Int
        let devices: [DeviceRef]
        /// Devices on which the identifier is not plainly active (inactive, invalid or mixed).
        var issues: Int { inactive + invalid + mixed }
        /// Only an invalid declaration is a failure; an inactive or mixed one is a state.
        var failures: Int { invalid }
        /// Every device carrying the identifier; each is in exactly one of the four states.
        var deviceCount: Int { devices.count }
    }

    /// The identifier list split for display: `notable` is every identifier on more than one
    /// device or not plainly active (failures first); `quietSingles` is the long tail that sits on
    /// one device and is healthy. A failing single-device identifier is never in the tail.
    struct IdentifierOverview: Sendable, Equatable {
        let notable: [IdentifierSummary]
        let quietSingles: [IdentifierSummary]
        var totalCount: Int { notable.count + quietSingles.count }
        var withFailuresCount: Int { notable.filter { $0.failures > 0 }.count }
    }

    /// One row of the identifier list: a blueprint's declarations together, or one identifier
    /// on its own. Jamf names a blueprint's declarations "Blueprint_<UUID>_s1_c1_sys_act1", so
    /// one blueprint was 42 near-identical rows.
    struct IdentifierGroup: Sendable, Equatable, Identifiable {
        /// "Blueprint_<UUID>" for a group, the identifier itself for a single.
        let id: String
        let entries: [IdentifierSummary]
        var isBlueprint: Bool { entries.count > 1 }
        var invalid: Int { entries.reduce(0) { $0 + $1.invalid } }
        /// Devices carrying any of the group's declarations, counted once when the group is made.
        let deviceCount: Int

        init(id: String, entries: [IdentifierSummary]) {
            self.id = id
            self.entries = entries
            deviceCount = Set(entries.flatMap(\.devices)).count
        }
    }

    /// What the Blueprints screen draws from the rows. Built once per load, off the main thread:
    /// a view body that worked these out would do it again on every redraw.
    struct Aggregates: Sendable {
        var overview = IdentifierOverview(notable: [], quietSingles: [])
        /// `overview.notable`, grouped.
        var groups: [IdentifierGroup] = []
        var failingDeclarationCount = 0
        var pendingVersions: [(version: String, devices: [DeviceRef])] = []
        var failureReasons: [(reason: String, devices: [DeviceRef])] = []
    }

    /// `entries` in order, with every blueprint that has two or more declarations collapsed
    /// into one group at the place of its first declaration.
    static func grouped(_ entries: [IdentifierSummary]) -> [IdentifierGroup] {
        func blueprint(_ identifier: String) -> String? {
            identifier.firstMatch(of: /^(Blueprint_[0-9A-Fa-f-]{36})_/).map { String($0.output.1) }
        }
        let members = Dictionary(grouping: entries) { blueprint($0.identifier) ?? "" }
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let key = blueprint(entry.identifier), let group = members[key], group.count > 1
            else { return IdentifierGroup(id: entry.identifier, entries: [entry]) }
            return seen.insert(key).inserted ? IdentifierGroup(id: key, entries: group) : nil
        }
    }

    struct Snapshot: Sendable, Equatable {
        let records: [DDMDeviceStatusRecord]
        let isDetected: Bool
        let readFailed: Bool
        let snapshotDate: Date?
        let sourceDates: [String: Date]

        static let empty = Snapshot(records: [], isDetected: false, readFailed: false,
                                    snapshotDate: nil, sourceDates: [:])
        static let unreadable = Snapshot(records: [], isDetected: false, readFailed: true,
                                         snapshotDate: nil, sourceDates: [:])

        var ddmReportedCount: Int { records.filter(\.ddmReported).count }

        func record(forDeviceId id: String) -> DDMDeviceStatusRecord? {
            records.first { $0.deviceId == id }
        }

        /// The oldest row's scan time; nil when no row has a known one.
        var oldestScannedAt: Date? {
            DeviceScanPasses.oldestScan(records, fileStamp: snapshotDate)
        }

        /// Most affected devices first, then most devices, then identifier.
        var byIdentifier: [IdentifierSummary] {
            var order: [String] = []
            var perId: [String: Tally] = [:]
            for r in records where r.ddmReported {
                let device = DeviceRef(id: r.deviceId, name: r.name)
                let grouped = Dictionary(grouping: r.declarations, by: \.identifier)
                for (identifier, decls) in grouped {
                    if perId[identifier] == nil { order.append(identifier) }
                    let anyInvalid = decls.contains { $0.valid == false }
                    let states = Set(decls.compactMap(\.active))
                    // Changed where it is stored: a tally taken out, appended to and put back
                    // copies the whole device list every time, which grows with the square of
                    // the fleet.
                    if anyInvalid { perId[identifier, default: Tally()].invalid += 1 }
                    else if states.count == 2 { perId[identifier, default: Tally()].mixed += 1 }
                    else if states == [false] { perId[identifier, default: Tally()].inactive += 1 }
                    else { perId[identifier, default: Tally()].active += 1 }
                    perId[identifier, default: Tally()].devices.append(device)
                }
            }
            return order.compactMap { id -> IdentifierSummary? in
                guard let v = perId[id] else { return nil }
                return IdentifierSummary(identifier: id, active: v.active, inactive: v.inactive,
                                         invalid: v.invalid, mixed: v.mixed, devices: v.devices)
            }.sorted(by: Self.worstFirst)
        }

        /// Field-by-field comparator (avoids a heterogeneous tuple comparison,
        /// which Swift 6.1's type-checker can time out on).
        private static func worstFirst(_ a: IdentifierSummary, _ b: IdentifierSummary) -> Bool {
            if a.failures != b.failures { return a.failures > b.failures }
            if a.issues != b.issues { return a.issues > b.issues }
            if a.deviceCount != b.deviceCount { return a.deviceCount > b.deviceCount }
            return a.identifier < b.identifier
        }

        var identifierOverview: IdentifierOverview { Self.overview(of: byIdentifier) }

        var failingDeclarationCount: Int { Self.failures(in: byIdentifier) }

        /// Everything the screen derives, from one pass over the rows.
        var aggregates: Aggregates {
            let all = byIdentifier
            let overview = Self.overview(of: all)
            return Aggregates(
                overview: overview,
                groups: DDMDeviceStatusService.grouped(overview.notable),
                failingDeclarationCount: Self.failures(in: all),
                pendingVersions: pendingVersions, failureReasons: failureReasons)
        }

        private static func failures(in all: [IdentifierSummary]) -> Int {
            all.reduce(0) { $0 + $1.failures }
        }

        private static func overview(of all: [IdentifierSummary]) -> IdentifierOverview {
            let isQuiet: (IdentifierSummary) -> Bool = { $0.deviceCount == 1 && $0.issues == 0 }
            return IdentifierOverview(notable: all.filter { !isQuiet($0) },
                                      quietSingles: all.filter(isQuiet))
        }

        var pendingVersions: [(version: String, devices: [DeviceRef])] {
            bucket(records, key: { $0.softwareUpdate.pendingOSVersion })
                .map { (version: $0.key, devices: $0.devices) }
        }

        var failureReasons: [(reason: String, devices: [DeviceRef])] {
            bucket(records, key: { $0.softwareUpdate.failureReason })
                .map { (reason: $0.key, devices: $0.devices) }
        }

        /// Groups by a string key, largest bucket first, first-seen order on ties.
        private func bucket(
            _ rows: [DDMDeviceStatusRecord], key: (DDMDeviceStatusRecord) -> String?
        ) -> [(key: String, devices: [DeviceRef])] {
            var order: [String] = []
            var by: [String: [DeviceRef]] = [:]
            for r in rows {
                guard let k = key(r), !k.isEmpty else { continue }
                if by[k] == nil { order.append(k) }
                by[k, default: []].append(DeviceRef(id: r.deviceId, name: r.name))
            }
            return order.map { (key: $0, devices: by[$0] ?? []) }
                .enumerated()
                .sorted {
                    ($1.element.devices.count, $0.offset) < ($0.element.devices.count, $1.offset)
                }
                .map(\.element)
        }
    }

    static func load(profile: String) -> Snapshot {
        guard let dir = WorkspacePaths.dataDirOrLog(for: profile, category: .ui) else {
            // No workspace has collected nothing; a refused data folder is a read that did not
            // happen, which the screens say apart from "nothing detected".
            return WorkspacePaths.hasWorkspace(for: profile) ? .unreadable : .empty
        }
        return load(dataDir: dir)
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    static func load(dataDir dir: URL) -> Snapshot {
        let kindDir = dir.appendingPathComponent(kind, isDirectory: true)
        // A link, a plain file or a folder that cannot be listed where the kind folder should be
        // is a read that did not happen, not a scan that found nothing.
        if FileManager.isUnreadableSnapshotFolder(kindDir) { return .unreadable }
        return load(url: FileManager.newestJSONFile(in: kindDir))
    }

    static func load(url: URL?) -> Snapshot {
        guard let url else { return .empty }
        guard let data = BoundedFile.readSnapshotLogged(url) else {
            return FileManager.default.fileExists(atPath: url.path) ? .unreadable : .empty
        }
        guard let rows = try? JSONDecoder().decode([DDMDeviceStatusRecord].self, from: data) else {
            AppLogger.collect.warning(
                "DDMDeviceStatusService: decode failed \(url.lastPathComponent, privacy: .private)"
            )
            return .unreadable
        }
        // The scan writes a row per `computers` entry, so a device listed there twice would
        // count twice in every aggregate above. One row per device; the first one wins.
        var seen = Set<String>()
        let records = rows.filter { seen.insert($0.deviceId).inserted }
        let date = CloudStorage.trustedSnapshotTimestamp(of: url)
        return Snapshot(records: records, isDetected: true, readFailed: false, snapshotDate: date,
                        sourceDates: date.map { [kind: $0] } ?? [:])
    }

    /// "DDM enabled N of M" from inventory alone — costs zero jamf-cli calls,
    /// so the screen can say DDM is on before the scan has ever run.
    /// Nil when the newest `computers` file is there but cannot be read: unknown, not zero.
    static func fleetDDMCounts(profile: String) -> (enabled: Int, total: Int)? {
        guard let dir = WorkspacePaths.dataDirOrLog(for: profile, category: .ui) else {
            // Unknown, not zero, for a refused data folder (the doc line above).
            return WorkspacePaths.hasWorkspace(for: profile) ? nil : (0, 0)
        }
        return fleetDDMCounts(dataDir: dir)
    }

    static func fleetDDMCounts(dataDir dir: URL) -> (enabled: Int, total: Int)? {
        let computersDir = dir.appendingPathComponent("computers", isDirectory: true)
        if FileManager.isUnreadableSnapshotFolder(computersDir) { return nil }
        return fleetDDMCounts(computersURL: FileManager.newestJSONFile(in: computersDir))
    }

    static func fleetDDMCounts(computersURL: URL?) -> (enabled: Int, total: Int)? {
        guard let computersURL else { return (0, 0) }
        guard let data = BoundedFile.readSnapshotLogged(computersURL),
              let rows = try? JSONDecoder().decode(
                  [ReportEngine.DeviceScanTarget].self,
                  from: ReportEngine.listBytes(data, kinds: ["computers"]))
        else { return FileManager.default.fileExists(atPath: computersURL.path) ? nil : (0, 0) }
        return (rows.filter(\.ddmEnabled).count, rows.count)
    }
}

/// One identifier's devices while `Snapshot.byIdentifier` counts them.
private struct Tally {
    var active = 0, inactive = 0, invalid = 0, mixed = 0
    var devices: [DeviceRef] = []
}
