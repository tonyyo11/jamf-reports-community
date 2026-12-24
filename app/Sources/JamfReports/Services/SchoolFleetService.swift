import Foundation

/// What a Jamf School workspace's snapshots say about its devices: the Devices list,
/// the Overview and Fleet Overview on a School workspace and the Getting Started checklist read
/// it. Reads the newest `school-devices`, `school-dep-devices` and `school-overview` snapshots
/// (jamf-cli's flattened lowerCamelCase rows); a field of an unexpected type reads as unknown.
/// History comes from the School daily summary (`ReportEngine.writeSchoolSummary`); these are
/// today's counts.
enum SchoolFleetService {

    static let devicesKind = "school-devices"
    static let depDevicesKind = "school-dep-devices"
    static let overviewKind = "school-overview"
    static let usersKind = "school-users"
    /// `school groups list`: the tenant's user groups. A jamf-cli 1.38.0 source.
    static let userGroupsKind = "school-user-groups"
    static let groupsKind = "school-device-groups"
    static let classesKind = "school-classes"
    static let deviceDetailKind = ReportEngine.schoolDeviceDetailKind

    struct Device: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
        let serial: String
        let model: String
        /// jamf-cli's `os`, "iOS 27.0.1" or "macOS 26.6.2".
        let os: String
        let isManaged: Bool?
        let isSupervised: Bool?
        let lastCheckin: Date?
        let inTrash: Bool
        /// jamf-cli's `udid`, for the Protect match; "" when the row has none.
        var udid = ""

        /// The platform word in `os` ("iOS", "iPadOS", "macOS", "tvOS"), or "Unknown". A value the
        /// summary compares, so it stays English; a view shows it through `LShown`.
        var platform: String { SchoolFleetService.platform(ofOS: os) }

        /// Whole days since the last check-in, or nil when it is unknown.
        func daysSinceCheckin(now: Date) -> Int? {
            lastCheckin.map { max(0, StaleRule.wholeDays(from: $0, to: now)) }
        }

        /// Stale when the last check-in is MORE than `days` days ago, the workspace's
        /// `thresholds.stale_device_days` rule. An unknown check-in is not stale.
        func isStale(atDays days: Int, now: Date) -> Bool {
            lastCheckin.map { SchoolFleetService.isStale(lastCheckin: $0, atDays: days, now: now) }
                ?? false
        }
    }

    /// The platform word of an `os` text ("iOS 27.0.1" is "iOS"), or "Unknown".
    static func platform(ofOS os: String) -> String {
        let word = os.prefix { !$0.isNumber && $0 != " " }
        return word.isEmpty ? "Unknown" : String(word)
    }

    /// A School device last seen MORE than `days` whole days before `now`: the one stale rule
    /// for the Devices list and the change log.
    static func isStale(lastCheckin: Date, atDays days: Int, now: Date) -> Bool {
        max(0, StaleRule.wholeDays(from: lastCheckin, to: now)) > days
    }

    struct DEPDevice: Identifiable, Sendable, Equatable {
        let id: String
        let serial: String
        let name: String
        let model: String
        let status: String
        let profile: String
        /// The ADE row's location, matched to `school-locations` names for Group by.
        var locationId: String? = nil
    }

    /// The count fields `SchoolDeviceHealth` reads; nil when a row has none of the right type.
    struct UserRow: Sendable, Equatable { let deviceCount: Int? }
    struct GroupRow: Sendable, Equatable { let members: Int?; let isSmart: Bool? }
    struct UserGroupRow: Sendable, Equatable { let members: Int? }
    struct ClassRow: Sendable, Equatable {
        let devices: Int?
        let students: Int?
        let teachers: Int?
    }

    /// One `school overview` line: a School resource and its count, as jamf-cli prints it.
    struct OverviewRow: Sendable, Equatable, Identifiable {
        let section: String
        let resource: String
        let value: String
        var id: String { section + "/" + resource }
    }

    struct Snapshot: Sendable, Equatable {
        /// Devices not in School's trash.
        var devices: [Device] = []
        var trashedCount = 0
        var depDevices: [DEPDevice] = []
        var overview: [OverviewRow] = []
        /// Users not in trash, user groups, device groups and classes; nil when no snapshot was
        /// read.
        var users: [UserRow]?
        var userGroups: [UserGroupRow]?
        var deviceGroups: [GroupRow]?
        var classes: [ClassRow]?
        /// Kinds whose newest snapshot exists but could not be read: unreadable, not empty.
        var unreadable: Set<String> = []
        /// The newest per-device scan; nil when none was read (see `unreadable` for one that
        /// could not be).
        var deviceDetail: SchoolDeviceDetail?
        /// When the last scan attempt failed, if its newest result is a failure.
        var deviceDetailFailedAt: Date?
        /// Lowercased UDIDs a pass of the open scan round attempted; nil with no round open.
        var deviceScanRoundAttempted: Set<String>?
        var devicesDate: Date?
        var depDate: Date?
        var overviewDate: Date?

        static let empty = Snapshot()

        /// A list was read, the ones with no date (users, groups, classes) included.
        var listRead = false
        /// True once any School snapshot was read.
        var isDetected: Bool {
            listRead || devicesDate != nil || depDate != nil || overviewDate != nil
        }
        /// No School list at all: one that could not be read is not one never collected.
        var nothingCollected: Bool { !isDetected && unreadable.isEmpty }
        /// The data folder config.yaml names is not used, so nothing says a snapshot is there.
        var dataFolderRefused = false
        /// A School snapshot is there, read or not: the checklist's collect step.
        var hasCollectedSnapshot: Bool { !nothingCollected && !dataFolderRefused }
        /// The newest snapshot's date: when School data was last collected.
        var collectedAt: Date? { [devicesDate, depDate, overviewDate].compactMap { $0 }.max() }

        /// Managed over the devices that report the flag; nil when none does, never 0.
        var managed: MobileSummary.Share? { Self.share(devices.map(\.isManaged)) }
        var unmanagedCount: Int { devices.filter { $0.isManaged == false }.count }
        /// Supervised over the managed devices that report it, the daily summary's rule.
        var supervised: MobileSummary.Share? {
            Self.share(devices.filter { $0.isManaged == true }.map(\.isSupervised))
        }

        private static func share(_ values: [Bool?]) -> MobileSummary.Share? {
            let reported = values.compactMap { $0 }
            return reported.isEmpty ? nil : .init(met: reported.filter { $0 }.count, of: reported.count)
        }

        func staleCount(atDays days: Int, now: Date = Date()) -> Int {
            devices.filter { $0.isStale(atDays: days, now: now) }.count
        }

        /// Devices with no usable check-in: neither stale nor fresh, so a stale figure counts them
        /// apart and reads nothing where every device is one.
        var undatedCount: Int { devices.filter { $0.lastCheckin == nil }.count }

        /// Device count per platform, largest first, then by name.
        var platformCounts: [(platform: String, count: Int)] {
            Dictionary(grouping: devices, by: \.platform)
                .map { ($0.key, $0.value.count) }
                .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        }
    }

    static func load(profile: String) -> Snapshot {
        guard let dataDir = WorkspacePaths.dataDirOrLog(for: profile, category: .ui) else {
            // A refused data folder is lists that could not be read; no workspace collected none.
            guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
            var refused = Snapshot()
            refused.dataFolderRefused = true
            refused.unreadable = [
                devicesKind, depDevicesKind, overviewKind, usersKind, userGroupsKind, groupsKind,
                classesKind, deviceDetailKind,
            ]
            return refused
        }
        return load(dataDir: dataDir)
    }

    static func load(dataDir: URL, now: Date = Date()) -> Snapshot {
        var snapshot = Snapshot()
        func read(_ kind: String, _ apply: (inout Snapshot, [[String: Any]], Date) -> Void) {
            switch readRows(kind: kind, in: dataDir) {
            case .missing: break
            case .unreadable: snapshot.unreadable.insert(kind)
            case .rows(let rows, let date):
                snapshot.listRead = true
                apply(&snapshot, rows, date)
            }
        }
        read(devicesKind) { snap, rows, date in
            let devices = devicesSnapshot(rows: rows, date: date)
            snap.devices = devices.devices
            snap.trashedCount = devices.trashedCount
            snap.devicesDate = date
        }
        read(depDevicesKind) { snap, rows, date in
            snap.depDevices = rows.enumerated().map { depDevice(from: $1, index: $0) }
            snap.depDate = date
        }
        read(overviewKind) { snap, rows, date in
            snap.overview = rows.compactMap(overviewRow)
            snap.overviewDate = date
        }
        read(usersKind) { snap, rows, _ in
            snap.users = partitionFleet(rows).members.map {
                UserRow(deviceCount: count($0, "deviceCount"))
            }
        }
        read(userGroupsKind) { snap, rows, _ in
            snap.userGroups = rows.map { UserGroupRow(members: count($0, "userCount")) }
        }
        read(groupsKind) { snap, rows, _ in
            snap.deviceGroups = rows.map {
                GroupRow(members: count($0, "members"), isSmart: flag($0, "isSmartGroup"))
            }
        }
        read(classesKind) { snap, rows, _ in
            snap.classes = rows.map {
                ClassRow(devices: count($0, "deviceCount"), students: count($0, "studentCount"),
                         teachers: count($0, "teacherCount"))
            }
        }
        read(deviceDetailKind) { snap, rows, date in
            snap.deviceDetail = SchoolDeviceDetail(snapshotRows: rows, date: date)
        }
        let state = StateFileStore(
            directory: dataDir.appendingPathComponent("state", isDirectory: true))
        snapshot.deviceDetailFailedAt = state.failures(report: deviceDetailKind)?.last
        snapshot.deviceScanRoundAttempted = DeviceScanPasses.round(in: state, now: now)
            .map { Set($0.attempted) }
        return snapshot
    }

    /// Only the scan's rows, for the workbook's Device Inventory columns; nil when missing or
    /// unreadable.
    static func loadDeviceDetail(dataDir: URL) -> SchoolDeviceDetail? {
        guard case .rows(let rows, let date) = readRows(kind: deviceDetailKind, in: dataDir)
        else { return nil }
        return SchoolDeviceDetail(snapshotRows: rows, date: date)
    }

    /// The devices of one `school-devices` file, or nil when it does not decode as a row list.
    static func devicesSnapshot(at file: URL, inside root: URL? = nil) -> Snapshot? {
        guard let rows = decodedRows(at: file, inside: root, record: false) else { return nil }
        guard let date = snapshotDate(of: file) else { return nil }
        return devicesSnapshot(rows: rows, date: date)
    }

    /// Every device not in the trash. The scope is applied by the caller, through
    /// `Snapshot.scoped(by:)`: the Devices list keeps the unmanaged devices (it offers them
    /// behind a chip), and the enrollment cross-check, the scan coverage and the Protect match
    /// compare against every device.
    static func devicesSnapshot(rows: [[String: Any]], date: Date) -> Snapshot {
        var snapshot = Snapshot()
        let (members, trashed) = partitionFleet(rows)
        snapshot.devices = members.enumerated().map { device(from: $1, index: $0) }
        snapshot.trashedCount = trashed
        snapshot.devicesDate = date
        return snapshot
    }

    // MARK: - Row readers

    static func device(from row: [String: Any], index: Int) -> Device {
        let serial = text(row, "serialNumber", "serial")
        return Device(
            id: nonEmpty(text(row, "udid"), serial, "row-\(index)"),
            name: text(row, "name", "deviceName"),
            serial: serial,
            model: text(row, "model"),
            os: text(row, "os"),
            isManaged: managedFlag(row),
            isSupervised: row["isSupervised"] as? Bool,
            lastCheckin: DateParser().parse(text(row, "lastCheckin")),
            inTrash: isTrashed(row),
            udid: text(row, "udid")
        )
    }

    /// A row in School's trash. Absent or not a boolean reads as not trashed.
    static func isTrashed(_ row: [String: Any]) -> Bool { row["inTrash"] as? Bool ?? false }

    /// A row's managed flag; absent or not a boolean is nil (unknown), never false. The one
    /// reader: `Device.isManaged`, the workbook's tabs and the scope's partition all call it.
    static func managedFlag(_ row: [String: Any]) -> Bool? { row["isManaged"] as? Bool }

    /// The one fleet rule for a device or user list: trashed rows (`isTrashed`, which also
    /// decides `Device.inTrash`) are counted apart and never in a fleet figure. Callers by
    /// kind (the fleet-scope reader scan pins the list): users (the Users tab, the loader's user
    /// list) read it as it is, since a user has no managed state and the scope never narrows
    /// them; device lists that follow the scope go through `partitionDevices`; the device scan
    /// targets and the loader's own device list read it raw (spec Decision 7).
    static func partitionFleet(
        _ rows: [[String: Any]]
    ) -> (members: [[String: Any]], trashed: Int) {
        let members = rows.filter { !isTrashed($0) }
        return (members, rows.count - members.count)
    }

    /// `partitionFleet` for a device list under the fleet scope: trashed rows first, then the
    /// devices Jamf School marks unmanaged (`isManaged` explicitly false; no flag is kept and
    /// counted by the caller as unknown). `leftOut` is nil with the switch off and when no row
    /// carries the flag: it could not be counted, which is not zero.
    static func partitionDevices(
        _ rows: [[String: Any]], scope: FleetScope
    ) -> (members: [[String: Any]], trashed: Int, leftOut: Int?) {
        let (live, trashed) = partitionFleet(rows)
        let split = scope.partition(live, managed: managedFlag)
        let counted = scope.excludesUnmanaged && split.unknown < live.count
        return (split.kept, trashed, counted ? split.leftOut : nil)
    }

    static func depDevice(from row: [String: Any], index: Int) -> DEPDevice {
        let serial = text(row, "serialNumber", "serial")
        return DEPDevice(
            id: nonEmpty(serial, "row-\(index)"),
            serial: serial,
            name: text(row, "deviceName", "name"),
            model: text(row, "model"),
            status: text(row, "status"),
            profile: text(row, "profileName"),
            locationId: Optional(text(row, "locationId")).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// Location ID to name from the newest `school-locations` snapshot; empty when there is none
    /// or it cannot be read. The names the workbook's Locations sheet reads.
    static func loadLocations(dataDir: URL) -> [String: String] {
        for kind in ["school-locations", "school_locations"] {
            guard case .rows(let rows, _) = readRows(kind: kind, in: dataDir) else { continue }
            return locations(rows: rows)
        }
        return [:]
    }

    /// Location ID to name from the rows of one `school-locations` file; a row with no ID or no
    /// name is skipped.
    static func locations(rows: [[String: Any]]) -> [String: String] {
        rows.reduce(into: [:]) { acc, row in
            let id = text(row, "id")
            let name = nonEmpty(text(row, "name"), text(row, "locationName"))
            if !id.isEmpty, !name.isEmpty { acc[id] = name }
        }
    }

    static func overviewRow(from row: [String: Any]) -> OverviewRow? {
        let resource = text(row, "resource")
        guard !resource.isEmpty else { return nil }
        return OverviewRow(
            section: text(row, "section"), resource: resource, value: text(row, "value"))
    }

    // MARK: - Helpers

    private enum RowsRead {
        case missing, unreadable
        case rows([[String: Any]], Date)
    }

    private static func readRows(kind: String, in dataDir: URL) -> RowsRead {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        // A folder that cannot be read as one, or a newer link in it, is unread, not missing.
        guard !ServerHealth.newestIsPlanted(dataDir: dataDir, kind: kind) else {
            return .unreadable
        }
        guard let file = FileManager.newestSnapshotFile(in: dir) else {
            AttentionLog.noteNone([kind], in: dataDir)
            return .missing
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(file, kind: [kind], inside: dataDir)
        else { return .unreadable }
        guard let rows = listRows(from: data) else {
            BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
            return .unreadable
        }
        // No trusted date (a far-future stamp): not read, rather than dated 0001-01-01.
        // Not recorded as a refusal: the workbook's School tabs read an undated list.
        guard let date = snapshotDate(of: file) else { return .unreadable }
        AttentionLog.noteReadable([kind])
        return .rows(rows, date)
    }

    /// A whole count of the right type; a boolean, string or fraction is not one.
    private static func count(_ row: [String: Any], _ key: String) -> Int? {
        wholeCount(row[key])
    }

    private static func flag(_ row: [String: Any], _ key: String) -> Bool? {
        guard let n = row[key] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
            return nil
        }
        return n.boolValue
    }

    private static func decodedRows(
        at file: URL, inside root: URL? = nil, record: Bool = true
    ) -> [[String: Any]]? {
        BoundedFile.readLogged(file, inside: root, record: record).flatMap(listRows(from:))
    }

    /// The rows of a School list as jamf-cli saved it: a list of records, `null`, which it
    /// prints for an empty Go slice, or a `results` envelope (`jamf-cli-json-shapes.md`). The
    /// lists captured so far were bare arrays, so an empty tenant's real answer is unseen. An
    /// empty list is an answer, an undecodable one is not: nil for anything else. The reading
    /// is `ReportEngine.recordRows`, the one the workbook's loader, the change log's School day
    /// and the server-health reductions use.
    static func listRows(from data: Data) -> [[String: Any]]? {
        guard let object = try? JSONSerialization.jsonObject(
            with: data, options: .fragmentsAllowed) else { return nil }
        return ReportEngine.recordRows(of: object)
    }

    private static func snapshotDate(of file: URL) -> Date? {
        FileManager.snapshotDate(of: file)
    }

    /// The first key holding a string or number, as text; "" when none does.
    static func text(_ row: [String: Any], _ keys: String...) -> String {
        for key in keys {
            if let s = row[key] as? String { return s }
            // `is Bool` is also true for a JSON 0 or 1, so test the CF type instead.
            if let n = row[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                return n.stringValue
            }
        }
        return ""
    }

    private static func nonEmpty(_ values: String...) -> String {
        values.first { !$0.isEmpty } ?? ""
    }
}
