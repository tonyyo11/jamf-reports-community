import Foundation

/// One source's day of device facts for the change log: which files make the day, and what they
/// say. Pure reads off the main actor; each file is read once, at its kind's limit, through
/// `SnapshotPair.read`, and the rows go through the converters the Devices list uses, so the log
/// and the list cannot read one value two ways.
enum ChangeLogFacts {

    // MARK: - Which files make a day

    /// The files of `day` for `source`. A day with no file the reader can name comes back as a
    /// `readError`: the file listed a moment ago is gone (retention) or cannot be opened.
    static func dayFiles(
        _ source: DeviceSource, day: String, dataDir: URL, maxCacheAgeHours: Int
    ) -> Result<DayFiles, NotComparedWhy> {
        let gone = NotComparedWhy.unreadable(SnapshotReadFailure(.readError))
        switch source {
        case .jamfProComputer:
            return macFiles(day: day, dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours)
        case .jamfProMobile:
            let details = datedFiles([MobileFleetService.legacyInventoryKind], on: day,
                                     in: dataDir).last?.url
            let list = datedFiles([MobileFleetService.deviceKind], on: day, in: dataDir).last?.url
            guard let file = details ?? list else { return .failure(gone) }
            return .success(DayFiles(file: file, complianceFile: details == nil ? nil : list))
        case .jamfSchool:
            guard let file = datedFiles([SchoolFleetService.devicesKind], on: day, in: dataDir)
                .last?.url else { return .failure(gone) }
            return .success(DayFiles(file: file, complianceFile: nil))
        }
    }

    /// The `computers` file of the day and the `device-compliance` file paired with it: the
    /// newest of the day, else the newest earlier one within the cache age, the pairing the stale
    /// recount uses (`TrendStore.measureStaleDays`). Records known only from compliance would
    /// read as departures, so a Mac day with none is `noCompliance`.
    private static func macFiles(
        day: String, dataDir: URL, maxCacheAgeHours: Int
    ) -> Result<DayFiles, NotComparedWhy> {
        guard let computers = datedFiles(["computers"], on: day, in: dataDir).last else {
            if let legacy = legacyMacFile(on: day, in: dataDir) {
                return .failure(.legacyLayout(file: legacy.lastPathComponent))
            }
            return .failure(.unreadable(SnapshotReadFailure(.readError)))
        }
        let kinds = ["device-compliance", "device_compliance"]
        let sameDay = datedFiles(kinds, on: day, in: dataDir).last?.url
        guard let compliance = sameDay ?? earlierFile(
            of: kinds, before: day, within: maxCacheAgeHours, in: dataDir)
        else { return .failure(.noCompliance) }
        return .success(DayFiles(file: computers.url, complianceFile: compliance))
    }

    /// The newest file of `kinds` stamped before `day` and no more than `hours` before its end.
    private static func earlierFile(
        of kinds: [String], before day: String, within hours: Int, in dataDir: URL
    ) -> URL? {
        guard let start = SummaryJSONParser.dateFormatter.date(from: day),
              let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else {
            return nil
        }
        return kinds.flatMap { TrendStore.datedSnapshots(of: $0, in: dataDir) }
            .filter { $0.date < start && TrendStore.within(hours, from: $0.date, to: end) }
            .max { $0.date < $1.date }?.url
    }

    /// The Devices list also reads `computers-list`, `computers_list` and flat `<name>_*.json`
    /// files; the log does not. A Mac workspace with only those gets a `legacyLayout` day, dated
    /// by the newest such file's stamp.
    private static func legacyMacFile(on day: String, in dataDir: URL) -> URL? {
        legacyMacFiles(in: dataDir).filter { ChangeLogLine.dayString($0.date) == day }
            .max { $0.date < $1.date }?.url
    }

    /// The dated flat `<name>_*.json` files at the top of the data folder, which the Devices list
    /// reads as Mac lists. The `computers-list` folders are `datedFiles`' business.
    private static func flatMacFiles(in dataDir: URL) -> [(url: URL, date: Date)] {
        let names = ["computers-list", "computers_list", "computers"]
        return (FileManager.snapshotFolderEntries(in: dataDir) ?? []).compactMap { url in
            let name = url.lastPathComponent
            guard url.pathExtension.lowercased() == "json", FileManager.isSelectableSnapshot(url),
                  names.contains(where: { name == "\($0).json" || name.hasPrefix("\($0)_") }),
                  let date = CloudStorage.trustedSnapshotTimestamp(of: url) else { return nil }
            return (url: url, date: date)
        }
    }

    private static func legacyMacFiles(in dataDir: URL) -> [(url: URL, date: Date)] {
        flatMacFiles(in: dataDir)
            + ["computers-list", "computers_list"].flatMap {
                TrendStore.datedSnapshots(of: $0, in: dataDir)
            }
    }

    // MARK: - Which days a source has

    /// The kind folders a source's days come from. A Mac day also counts a legacy list file
    /// (`legacyLayout`); a mobile day counts the inventory-details and the list folder.
    private static func dayKinds(_ source: DeviceSource) -> [String] {
        switch source {
        case .jamfProComputer: ["computers", "computers-list", "computers_list"]
        case .jamfProMobile: [MobileFleetService.legacyInventoryKind, MobileFleetService.deviceKind]
        case .jamfSchool: [SchoolFleetService.devicesKind]
        }
    }

    /// Every local day `source` has a selectable, trusted-stamp snapshot on, oldest first. Nil
    /// when the data folder or a kind folder that exists cannot be listed (a volume that is not
    /// mounted, a link): unreadable is never empty, so nothing is pruned from it. A kind folder
    /// that is not there is a kind never collected, and is no days.
    static func snapshotDays(_ source: DeviceSource, in dataDir: URL) -> [String]? {
        guard (try? FileManager.default.contentsOfDirectory(atPath: dataDir.path)) != nil
        else { return nil }
        var dates: [Date] = []
        for kind in dayKinds(source) {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            var info = stat()
            if lstat(dir.path, &info) != 0, errno == ENOENT { continue }
            guard let entries = FileManager.snapshotFolderEntries(in: dir) else { return nil }
            dates += entries.filter {
                $0.pathExtension.lowercased() == "json" && FileManager.isSelectableSnapshot($0)
            }.compactMap { CloudStorage.trustedSnapshotTimestamp(of: $0) }
        }
        if source == .jamfProComputer { dates += flatMacFiles(in: dataDir).map(\.date) }
        return Array(Set(dates.map(ChangeLogLine.dayString))).sorted()
    }

    /// The selectable snapshots of `kinds` whose trusted stamp is on `day`, oldest first.
    static func datedFiles(
        _ kinds: [String], on day: String, in dataDir: URL
    ) -> [(url: URL, date: Date)] {
        kinds.flatMap { TrendStore.datedSnapshots(of: $0, in: dataDir) }
            .filter { ChangeLogLine.dayString($0.date) == day }
            .sorted { $0.date < $1.date }
    }

    // MARK: - What a day says

    /// The facts of one day. `snapshotDate` is the filename stamp the day is judged at;
    /// `limitOverride` replaces the device files' read limit and is for tests only.
    static func dayFacts(
        _ source: DeviceSource, files: DayFiles, dataDir: URL, inputs: DayInputs,
        policy: SecurityControlPolicy, snapshotDate: Date, limitOverride: Int? = nil
    ) -> Result<DayFacts, NotComparedWhy> {
        AppLogger.signpost("Change log day read") {
            let reader = DayReader(dataDir: dataDir, limitOverride: limitOverride)
            let day = Day(source: source, files: files, snapshotDate: snapshotDate)
            switch source {
            case .jamfProComputer:
                return macDay(day, reader: reader, inputs: inputs, policy: policy)
            case .jamfProMobile:
                return mobileDay(day, reader: reader, inputs: inputs)
            case .jamfSchool:
                return schoolDay(day, reader: reader, inputs: inputs)
            }
        }
    }

    private struct Day {
        let source: DeviceSource
        let files: DayFiles
        let snapshotDate: Date
    }

    private struct Entry {
        var device: FleetDevice
        var serverID: String?
        var stale: DayStaleInputs
    }

    private struct DayReader {
        let dataDir: URL
        let limitOverride: Int?

        func bytes(_ url: URL) -> Result<Data, SnapshotReadFailure> {
            SnapshotPair.read(url, limit: limitOverride ?? BoundedFile.limit(for: url),
                              dataDir: dataDir)
        }

        /// A device file's rows through `decode`: for Pro, a top-level list or a known envelope
        /// around one; for School, the one School list reader (`SchoolFleetService.listRows`).
        func rows(
            _ url: URL, decode: (Data) -> [[String: Any]]?
        ) -> Result<[[String: Any]], SnapshotReadFailure> {
            switch bytes(url) {
            case .failure(let failure): return .failure(failure)
            case .success(let data):
                guard let rows = decode(data) else {
                    return .failure(SnapshotReadFailure(.undecodable, file: url))
                }
                return .success(rows)
            }
        }

        static func proRows(_ data: Data) -> [[String: Any]]? {
            DeviceInventoryService.rows(decoding: data, strict: true)
        }

        /// The computers file: jamf-cli prints `[]` for no Macs, so `null` is a damaged file, and
        /// a day built from it would read as every Mac having left.
        static func proComputerRows(_ data: Data) -> [[String: Any]]? {
            DeviceInventoryService.rows(decoding: data, strict: true, nullIsEmpty: false)
        }

        /// A lookup file's rows and whether it could not be read. No file is no rows and not
        /// unread; `null`, which jamf-cli writes for an empty list, is no rows, in either
        /// decoder. The decoder is the caller's choice: Pro's six-key reader or the School one.
        func lookup(
            _ url: URL?, decode: (Data) -> [[String: Any]]?
        ) -> (rows: [[String: Any]], unread: Int) {
            guard let url else { return ([], 0) }
            guard case .success(let data) = SnapshotPair.read(
                url, limit: BoundedFile.limit(for: url), dataDir: dataDir),
                  let rows = decode(data)
            else { return ([], 1) }
            return (rows, 0)
        }
    }

    private static func macDay(
        _ day: Day, reader: DayReader, inputs: DayInputs, policy: SecurityControlPolicy
    ) -> Result<DayFacts, NotComparedWhy> {
        guard let complianceFile = day.files.complianceFile else { return .failure(.noCompliance) }
        let computers: [[String: Any]]
        let compliance: [[String: Any]]
        switch reader.rows(day.files.file, decode: DayReader.proComputerRows) {
        case .failure(let failure): return .failure(.unreadable(failure))
        case .success(let rows): computers = rows
        }
        switch reader.rows(complianceFile, decode: DayReader.proRows) {
        case .failure(let failure): return .failure(.unreadable(failure))
        case .success(let rows): compliance = rows
        }
        let departments = reader.lookup(inputs.departments, decode: DayReader.proRows)
        let buildings = reader.lookup(inputs.buildings, decode: DayReader.proRows)
        let merger = DeviceInventoryService.records(
            computerRows: computers, complianceRows: compliance, snapshotDate: day.snapshotDate,
            complianceDate: day.snapshotDate,
            locations: LocationNames.Maps(
                departments: LocationNames.idToName(departments.rows),
                buildings: LocationNames.idToName(buildings.rows)),
            computersSource: day.files.file.lastPathComponent,
            complianceSource: complianceFile.lastPathComponent)
        // The Macs the computers file lists, as the management readers and the drift read them:
        // a computers file with none (a partial collect, a site-limited login) is a day with no
        // Macs whatever the compliance list names, and compliance rows only enrich the Macs it
        // lists, so one day's extra compliance-only Macs never read as a different identifier kind.
        let entries = merger.computersRecords.map { record in
            Entry(
                device: FleetDeviceConverters.device(
                    mac: record, collected: day.snapshotDate, policy: policy,
                    patchCollected: false),
                serverID: record.jamfID,
                stale: .mac(FleetDeviceStore.judged(record).staleInputs,
                            binaryMissing: record.isBinaryMissing))
        }
        return .success(assemble(day, entries, lookupUnread: departments.unread + buildings.unread))
    }

    /// Both files are read and both must decode. The inventory rows come from the newest file
    /// that carries them (`MobileFleetService.inventoryChoice`, the choice the Devices list
    /// makes), so rich rows in the list file count; a day with none is the light list.
    private static func mobileDay(
        _ day: Day, reader: DayReader, inputs: DayInputs
    ) -> Result<DayFacts, NotComparedWhy> {
        let urls = [day.files.file, day.files.complianceFile].compactMap { $0 }
        var bytes: [URL: Data] = [:]
        for url in urls {
            switch reader.bytes(url) {
            case .failure(let failure): return .failure(.unreadable(failure))
            case .success(let data): bytes[url] = data
            }
        }
        let choice = MobileFleetService.inventoryChoice(among: urls) { bytes[$0] }
        for url in urls where url != choice?.url {
            let data = bytes[url] ?? Data()
            guard (try? MobileFleetService.listRows(decoding: data)) != nil
                    || (try? MobileFleetService.inventoryRows(decoding: data)) != nil
            else { return .failure(.unreadable(SnapshotReadFailure(.undecodable, file: url))) }
        }
        guard let choice, !choice.devices.isEmpty else { return .failure(.lightList) }
        let sites = reader.lookup(inputs.sites, decode: DayReader.proRows)
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [], richDevices: choice.devices, profiles: [],
            sourceFile: nil, snapshotDate: nil, inventoryCollected: true)
        let entries = FleetDeviceStore.mobileDevices(
            snapshot, collected: day.snapshotDate,
            sites: LocationNames.idToName(sites.rows)).map {
            Entry(device: $0.device, serverID: $0.device.sourceID,
                  stale: .mobile(lastSeen: $0.device.lastContact?.date))
        }
        return .success(assemble(day, entries, lookupUnread: sites.unread))
    }

    private static func schoolDay(
        _ day: Day, reader: DayReader, inputs: DayInputs
    ) -> Result<DayFacts, NotComparedWhy> {
        let rows: [[String: Any]]
        switch reader.rows(day.files.file, decode: SchoolFleetService.listRows(from:)) {
        case .failure(let failure): return .failure(.unreadable(failure))
        case .success(let value): rows = value
        }
        let locations = reader.lookup(
            inputs.schoolLocations, decode: SchoolFleetService.listRows(from:))
        let dep = reader.lookup(
            inputs.schoolDepDevices, decode: SchoolFleetService.listRows(from:))
        var snapshot = SchoolFleetService.devicesSnapshot(rows: rows, date: day.snapshotDate)
        snapshot.depDevices = dep.rows.enumerated().map {
            SchoolFleetService.depDevice(from: $1, index: $0)
        }
        let devices = FleetDeviceStore.schoolDevicesBeforeUnique(
            snapshot, locations: SchoolFleetService.locations(rows: locations.rows))
        let entries = zip(snapshot.devices, devices).map { source, device in
            Entry(device: device, serverID: source.id,
                  stale: .school(lastCheckin: source.lastCheckin))
        }
        return .success(assemble(day, entries, lookupUnread: locations.unread + dep.unread))
    }

    // MARK: - From devices to facts

    private static func assemble(_ day: Day, _ entries: [Entry], lookupUnread: Int) -> DayFacts {
        var counts: [String: Int] = [:]
        for entry in entries { counts[entry.device.key, default: 0] += 1 }
        let repeated = Set(counts.filter { $0.value > 1 || isPositional($0.key, day.source) }.keys)
        var facts = DayFacts(
            source: day.source, day: ChangeLogLine.dayString(day.snapshotDate),
            file: day.files.file.lastPathComponent,
            complianceFile: day.files.complianceFile?.lastPathComponent, keyKinds: [:],
            repeatedKeys: repeated, devices: [:], serverIDs: [:], staleInputs: [:],
            snapshotDate: day.snapshotDate, lookupUnread: lookupUnread)
        for key in counts.keys { facts.keyKinds[keyKind(key), default: 0] += 1 }
        for entry in entries where !repeated.contains(entry.device.key) {
            let key = entry.device.key
            facts.devices[key] = fields(of: entry.device)
            facts.staleInputs[key] = entry.stale
            if let id = serverID(entry.serverID, source: day.source) { facts.serverIDs[key] = id }
        }
        return facts
    }

    /// `udid`, `serial` or `id`: the part of a key before its first colon.
    static func keyKind(_ key: String) -> String {
        String(key.prefix { $0 != ":" })
    }

    /// A key built from a row position or a name, which two days cannot say is one device:
    /// an empty ID part, `row-N`, `name:…`, `device:unknown`, or an ID the merge suffixed `#n`.
    static func isPositional(_ key: String, _ source: DeviceSource) -> Bool {
        let prefix = "id:\(source.rawValue):"
        guard key.hasPrefix(prefix) else { return false }
        let part = key.dropFirst(prefix.count)
        return part.isEmpty || part.hasPrefix("row-") || part.hasPrefix("name:")
            || part.hasPrefix("device:") || part.contains("#")
    }

    /// A non-empty server ID, never School's `row-N` fallback.
    private static func serverID(_ raw: String?, source: DeviceSource) -> String? {
        guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        return source == .jamfSchool && id.hasPrefix("row-") ? nil : id
    }

    /// The facts a device reports, in the form they are stored and compared: text trimmed, a name
    /// of at most 200 characters, the OS only when measured and without a trailing `.0`, and a
    /// reading only when it holds a value.
    private static func fields(of device: FleetDevice) -> [ChangeFact: String] {
        var facts: [ChangeFact: String] = [:]
        func put(_ fact: ChangeFact, _ text: String?) {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { facts[fact] = String(trimmed.prefix(200)) }
        }
        put(.name, device.name)
        if let os = device.osVersion, OSVersionName.isMeasured(os) {
            put(.os, OSVersionName.normalized(os))
        }
        put(.user, device.user)
        put(.department, device.groups.department)
        put(.building, device.groups.building)
        put(.site, device.groups.site)
        put(.location, device.groups.location)
        for (fact, reading) in device.readings {
            if let changeFact = ChangeFact(rawValue: fact.rawValue), let value = reading.value {
                facts[changeFact] = value
            }
        }
        return facts
    }
}

extension DayInputs {
    /// The newest selectable file of `day` for each lookup kind, from the day's own files: a
    /// rename or a missing lookup on another day never reaches this one.
    init(day: String, dataDir: URL) {
        func newest(_ kinds: String...) -> URL? {
            ChangeLogFacts.datedFiles(kinds, on: day, in: dataDir).last?.url
        }
        self.init(
            departments: newest("departments"), buildings: newest("buildings"),
            sites: newest("sites"),
            schoolLocations: newest("school-locations", "school_locations"),
            schoolDepDevices: newest(SchoolFleetService.depDevicesKind))
    }
}
