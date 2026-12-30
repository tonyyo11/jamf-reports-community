import Foundation

/// Read-only loader for the Devices screen.
///
/// All file reads are constrained to `<workspaces-root>/<profile>/`. The service
/// never shells out; it reads the cached jamf-cli JSON snapshots that collect writes.
enum DeviceInventoryService {

    fileprivate struct ConfigHints {
        /// Nil when `jamf_cli.data_dir` is refused: nothing is read, never the default folder.
        var jamfCLIDataDir: URL?
        /// `thresholds.stale_device_days` (default 30). Drives `record.stale`
        /// so the Devices/Outreach screens agree with the Overview/Fleet tiles
        /// and the summary writer at any configured threshold.
        var staleDeviceDays: Int
        /// `thresholds.stale_basis`: which dates make a Mac stale.
        var staleBasis: [StaleBasis]
        var contactGapDays: Int
    }

    static func load(profile: String, demoMode: Bool) -> DeviceInventorySnapshot {
        if demoMode { return DemoData.fleetInventory }
        return AppLogger.signpost("Device inventory load") { loadFromDisk(profile: profile) }
    }

    private static func loadFromDisk(profile: String) -> DeviceInventorySnapshot {
        guard let root = validatedWorkspaceRoot(profile: profile) else {
            return emptySnapshot(
                warning: L("""
                    Workspace is missing or not contained in \
                    \(WorkspaceRootStore.displayPath(profile: profile))/
                    """)
            )
        }

        // One clock for the whole load, so rows from both snapshots age against the same instant.
        let now = Date()
        var warnings: [String] = []
        let config = loadConfigHints(root: root, warnings: &warnings)
        // A refused data folder (the only nil, said by the last warning) leaves the computers
        // file unread, which is not "none collected".
        var unreadable: [String: String] = [:]
        if config.jamfCLIDataDir == nil { unreadable["computers"] = warnings.last }
        let folders = linkedFolderWarnings(config: config, root: root)
        warnings.append(contentsOf: folders.map(\.text))
        var sourceFiles: [String] = []
        var computersDate: Date?
        // Nil for a file that is absent or unreadable, `[]` for one that read and held no rows:
        // the keys tell a missing source from an empty one (`UnmanagedKeys.make`).
        var computerRows: [[String: Any]]?
        var complianceRows: [[String: Any]]?
        var complianceDate: Date?
        var computersSource = "computers"
        var complianceSource = "device-compliance"
        var locations = LocationNames.Maps.empty

        if let computers = latestCachedJSON(
            dataDir: config.jamfCLIDataDir,
            names: ["computers-list", "computers_list", "computers"],
            root: root
        ) {
            locations = LocationNames.load(
                dataDir: config.jamfCLIDataDir, root: root, warnings: &warnings)
            let before = warnings.count
            if let rows = jsonRows(
                from: computers, root: root, nullIsEmpty: false, warnings: &warnings) {
                computerRows = rows
            } else {
                unreadable["computers"] = refusal(warnings, since: before)
            }
            computersSource = computers.lastPathComponent
            sourceFiles.append(displayPath(computers, root: root))
            // A file that did not read dates neither its rows nor the inventory.
            computersDate = FileManager.dateOfData(in: computers, read: computerRows != nil)
        } else if let why = unusableFolderReason(
            dataDir: config.jamfCLIDataDir, names: ["computers-list", "computers_list", "computers"]
        ) {
            unreadable["computers"] = why
        }

        if let compliance = latestCachedJSON(
            dataDir: config.jamfCLIDataDir,
            names: ["device-compliance", "device_compliance"],
            root: root
        ) {
            let before = warnings.count
            if let rows = jsonRows(from: compliance, root: root, warnings: &warnings) {
                complianceRows = rows
                complianceDate = FileManager.dateOfData(in: compliance, read: true)
            } else {
                unreadable["device-compliance"] = refusal(warnings, since: before)
            }
            complianceSource = compliance.lastPathComponent
            sourceFiles.append(displayPath(compliance, root: root))
        } else if let why = unusableFolderReason(
            dataDir: config.jamfCLIDataDir, names: ["device-compliance", "device_compliance"]
        ) {
            unreadable["device-compliance"] = why
        }

        var merger = records(
            computerRows: computerRows ?? [], complianceRows: complianceRows ?? [],
            snapshotDate: now, complianceDate: complianceDate,
            locations: locations, staleThresholdDays: config.staleDeviceDays,
            computersSource: computersSource, complianceSource: complianceSource)

        var patchFailuresRead = false
        var patchFailuresDate: Date?
        if let patchFailures = latestCachedJSON(
            dataDir: config.jamfCLIDataDir,
            names: ["patch-device-failures", "patch_device_failures"],
            root: root
        ) {
            let before = warnings.count
            if loadPatchFailures(patchFailures, root: root, into: &merger, warnings: &warnings) {
                patchFailuresRead = true
                patchFailuresDate = FileManager.dateOfData(in: patchFailures, read: true)
            } else {
                unreadable["patch-device-failures"] = refusal(warnings, since: before)
            }
            sourceFiles.append(displayPath(patchFailures, root: root))
        } else if let why = unusableFolderReason(
            dataDir: config.jamfCLIDataDir, names: ["patch-device-failures", "patch_device_failures"]
        ) {
            unreadable["patch-device-failures"] = why
        }

        let patchTitles = loadPatchTitles(
            dataDir: config.jamfCLIDataDir,
            root: root,
            sourceFiles: &sourceFiles,
            warnings: &warnings
        )

        warnings.append(contentsOf: leftOutWarnings(merger.leftOutRows))
        // A folder warning about a kind that was read all the same is advice, not a failed read.
        let kindRead = [
            "computers": computerRows != nil, "device-compliance": complianceRows != nil,
            "patch-device-failures": patchFailuresRead, "patch-status": patchTitles != nil,
        ]

        let policy = SecurityPolicyConfigLoader.load(profile: profile)
        let staleRule = StaleRule(days: config.staleDeviceDays, basis: config.staleBasis)
        // Scored once per device: scoring reads several values, and the sort compares many
        // times. The device store re-scores with the security agent's status.
        let devices = concurrentMap(merger.records) {
            let record = restatingStale($0, rule: staleRule, now: now)
            let risk = RiskScoringService.risk(
                for: record, policy: policy, staleRule: staleRule, judging: .now(now))
            return (record: record, score: risk.score)
        }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.record.displayName
                    .localizedStandardCompare(rhs.record.displayName) == .orderedAscending
            }
            .map(\.record)
        let uniqueSources = sourceFiles.reduce(into: [String]()) { acc, item in
            if !acc.contains(item) { acc.append(item) }
        }

        var fileDates: [String: Date] = [:]
        // An empty computers list beside compliance rows supplies no Mac, so it dates none.
        let complianceSupplies = computerRows?.isEmpty == true && complianceRows?.isEmpty == false
        fileDates["computers"] = complianceSupplies ? nil : computersDate
        fileDates["device-compliance"] = complianceDate
        fileDates["patch-device-failures"] = patchFailuresDate
        // A list that supplied Macs dates them before one that read and held none.
        let supplied = [
            computerRows?.isEmpty == false ? computersDate : nil,
            complianceRows?.isEmpty == false ? complianceDate : nil,
            devices.isEmpty ? nil : patchFailuresDate
        ]

        return DeviceInventorySnapshot(
            devices: devices,
            patchTitles: patchTitles ?? [],
            sourceFiles: uniqueSources,
            warnings: warnings,
            advisories: Set(folders.filter { kindRead[$0.kind] == true }.map(\.text)),
            // The file that supplied the Macs; with none, a list that read. Never patch titles.
            generatedDate: supplied.lazy.compactMap { $0 }.first ?? fileDates["computers"]
                ?? fileDates["device-compliance"] ?? fileDates["patch-device-failures"],
            computersDate: computersDate,
            isDemo: false,
            securityPolicy: policy,
            staleDays: config.staleDeviceDays,
            staleBasis: staleRule.basis,
            contactGapDays: config.contactGapDays,
            unreadable: unreadable,
            keys: UnmanagedKeys.make(
                computers: computerRows, compliance: complianceRows,
                computerDates: merger.computerDates),
            fileDates: fileDates,
            judging: JudgingDate(
                [
                    .init(date: computersDate, suppliesDevices: computerRows?.isEmpty == false),
                    .init(date: complianceDate, suppliesDevices: complianceRows?.isEmpty == false)
                ], run: now)
        )
    }

    /// The Mac records of one day's `computers` and `device-compliance` rows, merged one per Mac.
    /// The one body of the newest-file load, of a per-day read and of the management readers
    /// (`ManagementReport.merged`): `snapshotDate` is the instant the rows age against, and
    /// `computersSource` and `complianceSource` are the file names the records and the left-out
    /// warning carry. `complianceDate` is the day of the `device-compliance` file, which its
    /// day counts are true on (`recordFromCompliance`); nil when the file's date is unknown or a
    /// caller reads no count's age. The merger comes back open so a caller can add more sources
    /// before taking `records` and `leftOutRows`.
    static func records(
        computerRows: [[String: Any]], complianceRows: [[String: Any]], snapshotDate: Date,
        complianceDate: Date? = nil,
        locations: LocationNames.Maps = .empty, staleThresholdDays: Int = 30,
        computersSource: String = "computers", complianceSource: String = "device-compliance"
    ) -> DeviceRecordMerger {
        var merger = DeviceRecordMerger()
        // Converted across the cores, merged in file order: the merge assigns record IDs.
        // Safe across threads: the shared formatters are only read (DateFormatter is thread-safe
        // since macOS 10.9), and each row builds its own record.
        typealias Converted = (DeviceInventoryRecord, ComputerDates)
        let computers = concurrentMap(computerRows) { row -> Converted in
            let dates = ComputerDates(item: row)
            return (
                recordFromComputer(
                    row, source: computersSource, staleThresholdDays: staleThresholdDays,
                    now: snapshotDate, locations: locations, dates: dates),
                dates)
        }
        for (record, _) in computers { merger.computerRecordIndex.append(merger.upsert(record)) }
        merger.computerDates = computers.map(\.1)
        for item in complianceRows {
            merger.upsert(recordFromCompliance(
                item, source: complianceSource, staleThresholdDays: staleThresholdDays,
                now: snapshotDate, complianceDate: complianceDate))
        }
        return merger
    }

    /// The rows of a snapshot's bytes: the top-level array, or the first list under an envelope
    /// key; `null` is no rows, as it was for every reader before the empty form was ruled per
    /// command, unless `nullIsEmpty` is false: a file the app wrote, whose empty form is `[]`, so
    /// `null` there is not read. Nil for anything else, an object with no known key and a list of
    /// no records included, so none of them reads as an empty fleet. The one reader of a
    /// snapshot's shape, for the newest-file load and a per-day read.
    static func rows(decoding data: Data, nullIsEmpty: Bool = true) -> [[String: Any]]? {
        // A bare number or string parses with fragments allowed and is no list: it stays nil.
        guard let object = try? JSONSerialization.jsonObject(
            with: data, options: .fragmentsAllowed),
              object is NSNull || object is [Any] || object is [String: Any] else { return nil }
        if object is NSNull { return nullIsEmpty ? [] : nil }
        if let rows = object as? [[String: Any]] { return rows }
        if let dict = object as? [String: Any] {
            // One page of a longer list is not read, as for every other reader.
            if dict["results"] is [Any], ReportEngine.wholeResults(dict) == nil { return nil }
            for key in ["results", "computers", "devices", "data", "error_devices", "failed_plans"] {
                if let rows = dict[key] as? [[String: Any]] { return rows }
            }
        }
        return nil
    }

    /// A merged record's `stale` from the stale rule. The merge keeps the newest source's
    /// dates but ORs the flags, so a Mac an older snapshot saw past the threshold would stay
    /// stale after a newer one saw it check in. A record with none of the rule's dates keeps
    /// the flag its sources set.
    static func restatingStale(
        _ record: DeviceInventoryRecord, rule: StaleRule, now: Date = Date()
    ) -> DeviceInventoryRecord {
        var record = record
        record.stale = record.isStale(rule, judging: .now(now))
        return record
    }

    /// The managed flag of one `computers` element as text, read from the first of
    /// `general.remoteManagement.managed`, `general.managed`, `isManaged` and `managed` that
    /// is set; blank when none is. The one reader, for the Devices record and the HTML report.
    static func managedFlag(ofComputer item: [String: Any]) -> String {
        let general = item["general"] as? [String: Any] ?? [:]
        let remote = general["remoteManagement"] as? [String: Any] ?? [:]
        return [remote["managed"], general["managed"], item["isManaged"], item["managed"]]
            .lazy.compactMap { clean($0) }.first ?? ""
    }

    /// The managed flag of one `device-compliance` row as text, blank when the row carries none.
    /// The one reader, for the Devices record and `UnmanagedKeys`.
    static func managedFlag(ofCompliance item: [String: Any]) -> String {
        clean(item["managed"]) ?? ""
    }

    private static func emptySnapshot(warning: String) -> DeviceInventorySnapshot {
        DeviceInventorySnapshot(
            devices: [],
            patchTitles: [],
            sourceFiles: [],
            warnings: [warning],
            generatedDate: nil,
            isDemo: false
        )
    }

    /// Newest file date per on-disk kind name, read or not: what tells a change of files.
    /// A date shown or judged by comes from the load (`DeviceInventorySnapshot.fileDates`).
    /// Returns an empty map in demo mode or when the workspace is missing.
    static func sourceDates(profile: String, demoMode: Bool) -> [String: Date] {
        if demoMode { return [:] }
        guard let root = validatedWorkspaceRoot(profile: profile) else { return [:] }
        var warnings: [String] = []
        let config = loadConfigHints(root: root, warnings: &warnings)
        var dates: [String: Date] = [:]

        // The filename stamp is when the collect ran, mtime only when there is no stamp to read.
        for entry in snapshotKinds {
            if let url = latestCachedJSON(
                   dataDir: config.jamfCLIDataDir, names: entry.names, root: root
               ),
               // A link's name is not the date of data that was read.
               FileManager.isRegularFile(url),
               let d = FileManager.snapshotDate(of: url) {
                dates[entry.kind] = d
            }
        }
        return dates
    }
}

// MARK: - Workspace validation

extension DeviceInventoryService {

    /// The saved config.yaml as the decoder's raw mapping. Empty when the workspace has no
    /// config.yaml (every default applies); nil when the workspace or the file is there but
    /// cannot be read, so a caller says "could not be read" instead of reading it as off.
    /// Unsaved edits never reach it (`FleetScope.load`).
    static func savedConfigMapping(profile: String) -> [String: Any]? {
        guard let root = validatedWorkspaceRoot(profile: profile) else { return nil }
        var warnings: [String] = []
        return configMapping(root: root, warnings: &warnings)
    }

    /// The one reader of a workspace's config.yaml for the screens and `FleetScope.load`.
    /// A file that is missing is the defaults (`[:]`); one that is a link (dangling or not), has
    /// another hard link, is not a regular file, is over the size limit, not text or not YAML is
    /// nil with the reason in `warnings`: the loader refuses each, so the screens must too.
    static func configMapping(root: URL, warnings: inout [String]) -> [String: Any]? {
        let url = root.appendingPathComponent("config.yaml")
        guard ConfigLoader.isPresent(url) else { return [:] }
        guard let file = validatedFile(url, root: root) else {
            warnings.append(L("""
                config.yaml is not a regular file inside the workspace; its settings were not read
                """))
            return nil
        }
        let before = warnings.count
        // The loader's own limit: the screens and the report must read the same file alike.
        guard let text = readText(
            file, root: root, maxBytes: ConfigLoader.maxConfigBytes, warnings: &warnings)
        else {
            // `readData` names a size or type refusal itself.
            if warnings.count == before {
                warnings.append(L("config.yaml could not be read; its settings were not read"))
            }
            return nil
        }
        do {
            return try ConfigLoader.rawMapping(fromYAML: text)
        } catch {
            warnings.append(L("config.yaml is not valid YAML; its settings were not read"))
            return nil
        }
    }
}

fileprivate extension DeviceInventoryService {

    static func validatedWorkspaceRoot(profile: String) -> URL? {
        guard ProfileService.isValid(profile),
              let declared = ProfileService.workspaceURL(for: profile) else {
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: declared.path, isDirectory: &isDir),
              isDir.boolValue else {
            return nil
        }
        let standardized = declared.standardizedFileURL
        let resolved = declared.resolvingSymlinksInPath().standardizedFileURL
        return isInside(resolved, root: standardized) ? resolved : nil
    }

    /// A folder inside the workspace, refused when the entry itself is a link: another Mac on a
    /// shared workspace can plant one, and resolving it first hid that (#207 M4).
    /// The snapshot kinds Devices reads, with the folder names each may have.
    static let snapshotKinds: [(kind: String, names: [String])] = [
        ("computers", ["computers-list", "computers_list", "computers"]),
        ("device-compliance", ["device-compliance", "device_compliance"]),
        ("patch-device-failures", ["patch-device-failures", "patch_device_failures"]),
        ("patch-status", ["patch-status", "patch_status"]),
    ]

    /// One warning per folder Devices reads that is a link: `validatedDirectory` refuses it,
    /// and without this the screen would go blank with no reason given. Each comes with its
    /// kind, so the caller can tell advice about a kind it read from a failed read.
    static func linkedFolderWarnings(
        config: ConfigHints, root: URL
    ) -> [(kind: String, text: String)] {
        guard let dataDir = config.jamfCLIDataDir else { return [] }
        var linked: [(kind: String, text: String)] = []
        // A plain file where a folder belongs, or a folder the app cannot list, reads as none.
        var unusable: [(kind: String, text: String)] = []
        for entry in snapshotKinds {
            for name in entry.names {
                let folder = dataDir.appendingPathComponent(name, isDirectory: true)
                let shown = displayPath(folder, root: root)
                let warning: String
                if isLink(folder) {
                    warning = L("""
                        Ignoring \(shown) — it is a symbolic link, and Devices reads only \
                        real folders, since another Mac on a shared folder could plant a link. \
                        Replace it with the folder itself.
                        """)
                    linked.append((entry.kind, warning))
                } else if FileManager.kindFolderProblem(folder) != nil {
                    warning = L("""
                        Ignoring \(shown) — it is not a folder Devices can read (a plain \
                        file, or a folder it cannot list). Replace it with the folder itself.
                        """)
                    unusable.append((entry.kind, warning))
                }
            }
        }
        return linked + unusable
    }

    /// Why a kind whose folders gave no file is not a kind never collected: one of its folders
    /// is a link, a plain file or cannot be listed. Nil when none is, or no data folder is set.
    static func unusableFolderReason(dataDir: URL?, names: [String]) -> String? {
        guard let dataDir, names.contains(where: {
            FileManager.kindFolderProblem(dataDir.appendingPathComponent($0, isDirectory: true)) != nil
        }) else { return nil }
        return L("its folder is a link, a plain file or cannot be listed")
    }

    static func validatedDirectory(_ url: URL, root: URL) -> URL? {
        guard !isLink(url),
              let resolved = secureURL(url, root: root),
              let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey]),
              values.isDirectory == true else {
            return nil
        }
        return resolved
    }

    /// A regular file inside the workspace, refused when the entry itself is a link.
    static func validatedFile(_ url: URL, root: URL) -> URL? {
        guard !isLink(url),
              let resolved = secureURL(url, root: root),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true else {
            return nil
        }
        return resolved
    }

    /// Whether the entry at `url` is a symbolic link, judged with `lstat` before anything
    /// resolves it.
    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    static func secureURL(_ url: URL, root: URL) -> URL? {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        return isInside(resolved, root: root) ? resolved : nil
    }

    static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    static func displayPath(_ url: URL, root: URL) -> String {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        let suffix = path.dropFirst(rootPath.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let shown = path.hasPrefix(rootPath)
            ? WorkspaceRootStore.displayPath(profile: profileName(ofWorkspace: root),
                                             subpath: suffix)
            : url.lastPathComponent
        // A folder or file name comes from a data folder other Macs can write to.
        return ConfigSchema.fullDisplayText(shown).text
    }

    /// The profile a workspace folder belongs to: its name decoded (`a%2Fb` is `a/b`).
    static func profileName(ofWorkspace root: URL) -> String {
        ProfileName.name(fromPathComponent: root.lastPathComponent) ?? root.lastPathComponent
    }
}

// MARK: - Config/path discovery

fileprivate extension DeviceInventoryService {

    /// Reads config.yaml through the engine's loader, so a value reads as the decoder would
    /// read it.
    static func loadConfigHints(root: URL, warnings: inout [String]) -> ConfigHints {
        let values = configMapping(root: root, warnings: &warnings) ?? [:]

        let profile = profileName(ofWorkspace: root)
        // A refused data_dir reads nothing, never the default folder in its place.
        let jamfCLIDataDir: URL?
        do {
            jamfCLIDataDir = try WorkspacePaths.dataDir(for: profile)
        } catch {
            jamfCLIDataDir = nil
            let why = WorkspacePaths.RefusalReason(
                of: error, workspace: ProfileService.workspaceURL(for: profile)).shownText
            warnings.append(L("jamf_cli.data_dir is not used: \(why); no snapshot was read"))
        }

        return ConfigHints(
            jamfCLIDataDir: jamfCLIDataDir,
            // Read as the decoder reads it (`WholeNumberSetting`), so a quoted "45" is 45 here too.
            staleDeviceDays: WholeNumberSetting(
                raw: ConfigLoader.rawValue(at: ["thresholds", "stale_device_days"], in: values))?
                .value.map(StaleRule.bounded) ?? 30,
            staleBasis: StaleBasisSetting(
                raw: ConfigLoader.rawValue(at: ["thresholds", "stale_basis"], in: values)).resolved,
            contactGapDays: WholeNumberSetting(
                raw: ConfigLoader.rawValue(at: ["thresholds", "contact_gap_days"], in: values))?
                .value.flatMap { ContactGap.dayRange.contains($0) ? $0 : nil }
                ?? ContactGap.defaultDays
        )
    }
}

// MARK: - Current source lookup

private extension DeviceInventoryService {

    /// The snapshot the reports read (`CoreDashboard.newestSnapshot`), so Devices shows the same
    /// day: a newest file that is a link is the answer and its read is refused, never passed over
    /// for an older one, and a kind folder that cannot be used gives none (`unusableFolderReason`
    /// says why). An undated flat `<name>.json`, which only Devices reads, is asked last.
    static func latestCachedJSON(dataDir: URL?, names: [String], root: URL) -> URL? {
        guard let dir = dataDir.flatMap({ validatedDirectory($0, root: root) }) else { return nil }
        if let pick = CoreDashboard.newestSnapshot(
            names: names, dataDir: dir, recording: false) { return pick }
        guard unusableFolderReason(dataDir: dir, names: names) == nil else { return nil }
        return FileManager.newestSnapshot(
            among: names.map { dir.appendingPathComponent("\($0).json") }
                .filter { validatedFile($0, root: root) != nil })
    }
}

// MARK: - Inventory sources

private extension DeviceInventoryService {

    internal static func loadPatchFailures(
        _ url: URL,
        root: URL,
        into merger: inout DeviceRecordMerger,
        warnings: inout [String]
    ) -> Bool {
        // The app writes `[]` for a clean scan: a `null` file is not read, never "no failures".
        guard let rows = jsonRows(
            from: url, root: root, nullIsEmpty: false, warnings: &warnings) else { return false }
        for item in rows {
            merger.upsert(recordFromPatchFailure(item, source: url.lastPathComponent))
        }
        return true
    }
}

extension DeviceInventoryService {
    /// `transform` over `items` across the cores, in `items` order. `transform` reads its
    /// argument and immutable values only: it runs on several threads at once.
    static func concurrentMap<Element, Result>(
        _ items: [Element], _ transform: @escaping (Element) -> Result
    ) -> [Result] {
        let count = items.count
        guard count > 0 else { return [] }
        let chunks = min(count, ProcessInfo.processInfo.activeProcessorCount * 4)
        var results = [Result?](repeating: nil, count: count)
        results.withUnsafeMutableBufferPointer { buffer in
            let shared = ConcurrentMapInput(items: items, buffer: buffer, transform: transform)
            DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                for index in (chunk * count / chunks)..<((chunk + 1) * count / chunks) {
                    shared.buffer[index] = shared.transform(shared.items[index])
                }
            }
        }
        return results.compactMap { $0 }
    }
}

/// `concurrentMap`'s input across threads. Unchecked: `items` is only read, each `buffer` slot
/// is written by one chunk, and nothing reads `buffer` until every chunk has finished.
private struct ConcurrentMapInput<Element, Result>: @unchecked Sendable {
    let items: [Element]
    let buffer: UnsafeMutableBufferPointer<Result?>
    let transform: (Element) -> Result
}

// MARK: - Record mapping

extension DeviceInventoryService {

    static func recordFromComputer(
        _ item: [String: Any],
        source: String,
        staleThresholdDays: Int = 30,
        now: Date = Date(),
        locations: LocationNames.Maps = .empty,
        dates decoded: ComputerDates? = nil
    ) -> DeviceInventoryRecord {
        let flat = flattened(item)
        let name = first(flat, ["general.name", "name", "general.displayName"])
        let serial = first(flat, ["hardware.serialNumber", "serialNumber", "general.serialNumber"])
        // `ComputerDates.jamfID` first: the keys and the dates read the same two keys the same way.
        let jamfID = ComputerDates.jamfID(of: item)
            ?? firstNumericID(flat, ["computerId", "computer_id", "general.computerId"])
        var record = DeviceInventoryRecord.empty(id: recordID(name: name, serial: serial, jamfID: jamfID), source: source)
        record.jamfID = jamfID
        record.managementID = nilIfEmpty(first(flat, ["general.managementId", "managementId"]))
        // The MDM UDID, not `hardware.provisioningUdid`, which is a different identifier.
        record.udid = nilIfEmpty(first(flat, ["udid", "general.udid", "hardware.udid"]))
        record.name = name
        record.serial = serial
        record.osVersion = first(flat, ["operatingSystem.version", "operatingSystemVersion", "general.osVersion"])
        record.model = first(flat, ["hardware.modelIdentifier", "hardware.model", "modelIdentifier", "general.model"])
        record.marketingModel = first(flat, ["hardware.model"])
        record.user = first(flat, ["userAndLocation.username", "location.username", "username"])
        record.email = first(flat, ["userAndLocation.email", "userAndLocation.emailAddress", "location.emailAddress"])
        // Tenants that keep the address in "Username" and leave "Email" blank
        // (2.8.0 field pass) would otherwise give Offline Outreach nothing to mail.
        if record.email.isEmpty, record.user.contains("@") { record.email = record.user }
        record.department = first(flat, ["userAndLocation.department", "location.department", "department"])
        record.building = first(flat, ["userAndLocation.building", "location.building", "building"])
        // `computers list` carries only the IDs; the names come from their snapshots.
        let names = LocationNames.resolve(
            departmentID: nilIfEmpty(first(flat, ["userAndLocation.departmentId"])),
            buildingID: nilIfEmpty(first(flat, ["userAndLocation.buildingId"])),
            departments: locations.departments, buildings: locations.buildings)
        if record.department.isEmpty, let name = names.department { record.department = name }
        if record.building.isEmpty, let name = names.building { record.building = name }
        record.site = first(flat, ["general.site.name", "site.name", "site"])
        record.ipAddress = first(flat, ["general.lastIpAddress", "general.lastReportedIpV4", "general.lastReportedIp", "general.ipAddress", "ipAddress"])
        record.assetTag = first(flat, ["general.assetTag", "assetTag"])
        record.managedState = managedLabel(managedFlag(ofComputer: item))
        // Jamf Pro's v4 inventory renamed lastContactTime to lastCheckIn. Its general.lastContact
        // is a separate field, null on most Macs, so it is not a substitute.
        record.lastContact = first(flat, ["general.lastCheckIn", "general.lastContactTime", "general.lastContactDate", "lastContactDate"])
        record.lastInventory = first(flat, ["general.reportDate", "general.lastReportDate", "lastReportDate"])
        let dates = decoded ?? ComputerDates(item: item)
        record.checkInDate = dates.checkIn
        record.inventoryDate = dates.inventory
        record.contactDate = dates.contact
        record.carriesDates = true
        record.neverInventoried = NeverInventoried.isNeverInventoried(computer: item)
        record.daysSinceContact = daysSince(label: record.lastContact, now: now)
        // Counted against `now`, so `now` is when it was true.
        record.checkInDaysAsOf = record.daysSinceContact == nil ? nil : now
        record.stale = (record.daysSinceContact ?? 0) > staleThresholdDays
        record.fileVault = FileVaultValue.raw(computer: item) ?? ""
        record.sip = first(flat, ["security.sipStatus", "security.systemIntegrityProtection"])
        record.firewall = first(flat, ["security.firewallEnabled", "operatingSystem.activeDirectoryStatus.firewallEnabled"])
        record.gatekeeper = first(flat, ["security.gatekeeperStatus"])
        // Jamf Pro reports escrow as bootstrapTokenEscrowedStatus; the older key only for
        // snapshots that carry it. bootstrapTokenAllowed says escrow is allowed, not done.
        record.bootstrapToken = first(
            flat, ["security.bootstrapTokenEscrowedStatus", "security.bootstrapTokenEscrowed"])
        // Jamf fills these with false and blanks before the first inventory; none is a reading.
        if record.neverInventoried {
            record.fileVault = ""
            record.sip = ""
            record.firewall = ""
            record.gatekeeper = ""
            record.bootstrapToken = ""
        }
        record.hardwareEncrypted = HardwareEncryption.isHardwareEncrypted(computer: item)
        record.management = ManagementFacts(item: item)
        return record
    }

    /// `complianceDate` is the day of the snapshot the row came from, which a row's own
    /// `days_since_contact` is true on; nil when the file's date is unreadable, which leaves the
    /// count with no time (`ContactGap.of` then rules nothing out). A count worked out from the
    /// row's `last_contact` was true at `now`.
    static func recordFromCompliance(
        _ item: [String: Any],
        source: String,
        staleThresholdDays: Int = 30,
        now: Date = Date(),
        complianceDate: Date? = nil
    ) -> DeviceInventoryRecord {
        let name = clean(item["name"]) ?? clean(item["device"]) ?? ""
        let serial = clean(item["serial"]) ?? clean(item["serial_number"]) ?? ""
        let jamfID = firstNumericID(item, ["id", "jamf_id", "device_id"])
        var record = DeviceInventoryRecord.empty(id: recordID(name: name, serial: serial, jamfID: jamfID), source: source)
        record.jamfID = jamfID
        record.name = name
        record.serial = serial
        record.osVersion = clean(item["os_version"]) ?? clean(item["operating_system"]) ?? ""
        record.lastContact = clean(item["last_contact"]) ?? clean(item["last_checkin"]) ?? ""
        record.checkInDate = parseDate(record.lastContact)
        let reported = intValue(item["days_since_contact"])
        record.daysSinceContact = reported ?? daysSince(label: record.lastContact, now: now)
        record.checkInDaysAsOf = record.daysSinceContact == nil ? nil
            : reported == nil ? now : complianceDate
        record.managedState = managedLabel(managedFlag(ofCompliance: item))
        // jamf-cli's own `stale` flag is a 14-day cut: it decides only a row with no day count.
        if let days = record.daysSinceContact {
            record.stale = days > staleThresholdDays
        } else {
            record.stale = boolValue(item["stale"])
        }
        return record
    }

    static func recordFromPatchFailure(_ item: [String: Any], source: String) -> DeviceInventoryRecord {
        let name = clean(item["device"]) ?? clean(item["name"]) ?? ""
        let serial = clean(item["serial"]) ?? ""
        let jamfID = firstNumericID(
            item,
            ["device_id", "deviceId", "computer_id", "computerId"]
        )
        let title = clean(item["policy"]) ?? clean(item["title"]) ?? clean(item["patch_title"]) ?? "Patch title"
        let status = clean(item["last_action"]) ?? clean(item["status"]) ?? clean(item["state"]) ?? "Needs attention"
        let failure = DevicePatchFailure(
            title: title,
            status: status,
            date: clean(item["status_date"]) ?? clean(item["updated"]) ?? clean(item["last_event"]) ?? "",
            latestVersion: clean(item["latest"]) ?? clean(item["version"]) ?? ""
        )
        var record = DeviceInventoryRecord.empty(id: recordID(name: name, serial: serial, jamfID: jamfID), source: source)
        record.jamfID = jamfID
        record.name = name
        record.serial = serial
        record.osVersion = clean(item["os_version"]) ?? ""
        record.user = clean(item["username"]) ?? ""
        record.patchFailures = [failure]
        return record
    }
}

// MARK: - Patch title summary

private extension DeviceInventoryService {

    static func loadPatchTitles(
        dataDir: URL?,
        root: URL,
        sourceFiles: inout [String],
        warnings: inout [String]
    ) -> [PatchTitleSummary]? {
        guard let url = latestCachedJSON(
            dataDir: dataDir,
            names: ["patch-status", "patch_status"],
            root: root
        ) else {
            return nil
        }
        sourceFiles.append(displayPath(url, root: root))
        // An unreadable file has already added its warning; `patchTitles` has no reader that
        // could tell it from an empty one. It dates nothing.
        guard let rows = jsonRows(from: url, root: root, warnings: &warnings) else { return nil }
        return rows.map { item in
            let total = intValue(item["total"]) ?? 0
            let latestCount = intValue(item["on_latest"]) ?? intValue(item["installed"]) ?? 0
            return PatchTitleSummary(
                title: clean(item["title"]) ?? clean(item["name"]) ?? "Patch title",
                latestVersion: clean(item["latest"]) ?? clean(item["latest_version"]) ?? "",
                compliant: latestCount,
                total: total,
                complianceLabel: clean(item["compliance_pct"]) ?? percentLabel(latestCount, total)
            )
        }
    }
}

// MARK: - JSON parsing

private extension DeviceInventoryService {

    /// The warning a failed read just added (the size refusal, a parse failure), or a plain
    /// sentence when it added none.
    static func refusal(_ warnings: [String], since count: Int) -> String {
        warnings.count > count ? warnings[warnings.count - 1] : L("The snapshot could not be read")
    }

    /// A file's name for a warning or log line. The name is peer-written text (a synced data
    /// folder), shown on screen and kept in the log, so control characters and line breaks are
    /// dropped: a name with one must not split or forge a line.
    private static func shownName(_ url: URL) -> String {
        ConfigSchema.displayText(url.lastPathComponent)
    }

    /// The rows in `url`; nil when the file could not be read or parsed, so a caller can tell
    /// an unreadable snapshot from an empty one.
    static func jsonRows(
        from url: URL,
        root: URL,
        nullIsEmpty: Bool = true,
        warnings: inout [String]
    ) -> [[String: Any]]? {
        guard let file = validatedFile(url, root: root) else {
            warnings.append(L("Skipped \(shownName(url)); it is not a regular file"))
            return nil
        }
        guard let data = readData(
            file, root: root, maxBytes: BoundedFile.limit(for: file), warnings: &warnings)
        else { return nil }
        guard let rows = rows(decoding: data, nullIsEmpty: nullIsEmpty) else {
            warnings.append(L("Could not parse \(shownName(url))"))
            return nil
        }
        return rows
    }

    static func readText(
        _ url: URL,
        root: URL,
        maxBytes: Int,
        warnings: inout [String]
    ) -> String? {
        guard let data = readData(url, root: root, maxBytes: maxBytes, warnings: &warnings) else {
            return nil
        }
        // UTF-8 only, as `ConfigLoader.readText` reads a config.yaml: a file the loader refuses
        // must not give the screens and the report a scope.
        guard let text = String(data: data, encoding: .utf8) else {
            warnings.append(L("Skipped \(shownName(url)); it is not UTF-8 text"))
            return nil
        }
        return text
    }

    static func readData(
        _ url: URL,
        root: URL,
        maxBytes: Int,
        warnings: inout [String]
    ) -> Data? {
        guard let file = validatedFile(url, root: root) else { return nil }
        // One descriptor for the type check and the read, opened below the workspace, so neither a
        // file nor a folder swapped for a link after the check is what gets read.
        do {
            return try BoundedFile.read(file, limit: maxBytes, followSymlinks: false, inside: root)
        } catch BoundedFile.Failure.tooLarge {
            let megabytes = maxBytes / 1_048_576
            warnings.append(L("Skipped \(shownName(file)); file is larger than \(megabytes) MB"))
        } catch BoundedFile.Failure.notRegular {
            warnings.append(L("Skipped \(shownName(file)); it is not a regular file"))
        } catch {
            warnings.append(L("Could not read \(shownName(file))"))
        }
        return nil
    }
}

// MARK: - Timestamps

extension DeviceInventoryService {

    /// The one reader of a device timestamp, shared by Devices and Offline Outreach: ISO 8601
    /// with or without a fraction of any length, then the CSV export forms.
    static func parseDate(_ text: String) -> Date? {
        guard !text.isEmpty, !lacksFullYear(text) else { return nil }
        // Jamf Pro timestamps can carry milliseconds (device-compliance's do:
        // "2015-02-17T21:33:23.712Z"); a Mac that failed here had no contact age.
        if let date = ISO8601Time.parse(text) { return date }
        for formatter in exportDateFormatters {
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// A `yyyy` formatter reads "13/01/26" or "13-Jan-26" literally, as the year 13 or 26. No
    /// century is guessed, so every reader of typed text refuses a date with no four-digit year.
    static func lacksFullYear(_ text: String) -> Bool {
        // The year is looked for before the time only: a zone's "+0000" or a fraction is not one.
        let date = text[..<(text.firstRange(of: #/\d:\d\d/#)?.lowerBound ?? text.endIndex)]
        return hasShortYear(text) || !date.contains(#/\d{4}/#)
    }

    /// The numeric short-year forms ("13/01/26", "01.02.26"), which a sheet leaves blank and the
    /// run log counts. A version such as "1.2.3" is not one.
    static func hasShortYear(_ text: String) -> Bool {
        text.firstMatch(
            of: #/^\s*\d{1,3}[^\dA-Za-z:]+\d{1,2}[^\dA-Za-z:]+\d{2,3}(?!\d)/#) != nil
    }

    // Built once: this runs several times per computer.
    private static let exportDateFormatters: [DateFormatter] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "MM/dd/yyyy HH:mm", "MM/dd/yyyy",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // A formatter built per call read the zone at that moment; this one follows changes.
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }
}

// MARK: - Value helpers

private extension DeviceInventoryService {

    static func daysSince(label: String, now: Date) -> Int? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a day count: the start of "13 Jan 26" is not one.
        if let count = trimmed.wholeMatch(of: #/(\d+)( days?( ago)?)?/#), let days = Int(count.1) {
            return days
        }
        guard let date = parseDate(trimmed) else { return nil }
        // A contact date ahead of now (clock skew) is today, as the report reads it.
        return Calendar.current.dateComponents([.day], from: date, to: now).day.map { max($0, 0) }
    }

    static func flattened(_ dict: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        flatten(dict, prefix: "", into: &out)
        return out
    }

    static func flatten(_ dict: [String: Any], prefix: String, into out: inout [String: Any]) {
        for (key, value) in dict {
            let fullKey = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let nested = value as? [String: Any] {
                flatten(nested, prefix: fullKey, into: &out)
            } else {
                out[fullKey] = value
            }
        }
    }

    static func first(_ flat: [String: Any], _ candidates: [String]) -> String {
        for key in candidates {
            if let value = clean(flat[key]), !value.isEmpty { return value }
        }
        return ""
    }

    static func firstNumericID(_ values: [String: Any], _ candidates: [String]) -> String? {
        for key in candidates {
            if let value = numericID(values[key]) { return value }
        }
        return nil
    }

    static func numericID(_ value: Any?) -> String? {
        let raw: String?
        switch value {
        case let value as String:
            raw = value
        case _ as Bool:
            raw = nil
        case let value as NSNumber:
            raw = value.stringValue
        default:
            raw = nil
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return trimmed
    }

    static func clean(_ value: Any?) -> String? {
        switch value {
        case let value as String:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let value as Bool:
            return value ? "true" : "false"
        case let value as NSNumber:
            return value.stringValue
        default:
            return nil
        }
    }

    static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let text = clean(value) {
            return Int(text.trimmingCharacters(in: CharacterSet(charactersIn: " %")))
        }
        return nil
    }

    static func boolValue(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        let text = clean(value)?.lowercased() ?? ""
        return ["true", "yes", "1", "managed", "stale"].contains(text)
    }

    static func managedLabel(_ value: String) -> String {
        switch BinaryMissing.managed(value) {
        case true?: "Managed"
        case false?: "Unmanaged"
        case nil: value
        }
    }

}

// MARK: - Misc helpers

fileprivate extension DeviceInventoryService {

    static func recordID(name: String, serial: String, jamfID: String? = nil) -> String {
        let serialKey = normalizedKey(serial)
        if !serialKey.isEmpty { return "serial:\(serialKey)" }
        if let jid = jamfID?.trimmingCharacters(in: .whitespacesAndNewlines), !jid.isEmpty {
            return "jamf:\(jid)"
        }
        let nameKey = normalizedKey(name)
        return nameKey.isEmpty ? "device:unknown" : "name:\(nameKey)"
    }

    static func normalizedKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func nilIfEmpty(_ value: String) -> String? {
        value.isEmpty ? nil : value
    }

    static func percentLabel(_ numerator: Int, _ denominator: Int) -> String {
        guard denominator > 0 else { return "N/A" }
        return String(format: "%.1f%%", Double(numerator) / Double(denominator) * 100)
    }
}

// MARK: - Device identity

/// What says two inventory rows are one Mac, strongest first. A computer name is not
/// here: two Macs can share one.
enum DeviceIdentifier: CaseIterable, Sendable {
    case jamfID, managementID, udid, platformID, serial

    /// A serial is the weak one: it can sit on two Jamf records after a logic-board swap.
    var isStrong: Bool { self != .serial }
}

extension DeviceInventoryRecord {

    /// The record's value for `kind`, trimmed and lowercased; nil when no source carried one.
    func identifier(_ kind: DeviceIdentifier) -> String? {
        let raw: String? = switch kind {
        case .jamfID: numericJamfID
        case .managementID: managementID
        case .udid: udid
        case .platformID: platformID
        case .serial: serial
        }
        let key = DeviceInventoryService.normalizedKey(raw ?? "")
        return key.isEmpty ? nil : key
    }

    var identifiers: [(kind: DeviceIdentifier, value: String)] {
        DeviceIdentifier.allCases.compactMap { kind in identifier(kind).map { (kind, $0) } }
    }

    /// True when some identifier both records carry has two values.
    func disagrees(with other: DeviceInventoryRecord) -> Bool {
        DeviceIdentifier.allCases.contains { kind in
            guard let mine = identifier(kind), let theirs = other.identifier(kind) else {
                return false
            }
            return mine != theirs
        }
    }
}

extension DeviceInventoryService {

    /// What reading the newest `computers` snapshot gave. A file that is there and cannot be read
    /// is not an empty inventory: a caller falls back to the match it already holds, where an
    /// empty one would replace a good match with "no inventory".
    enum ComputerRecordsRead {
        case absent
        case unreadable
        /// `keys` are the ones the split used (the caller's, else those the newest files give);
        /// nil with the switch off.
        case read(
            kept: [DeviceInventoryRecord], leftOut: [DeviceInventoryRecord], keys: UnmanagedKeys?)
    }

    /// The Macs in the newest `computers` snapshot alone, unmerged, for the Protect match; nil
    /// when the workspace has no such snapshot or it cannot be read (see `readComputerRecordsSplit`
    /// to tell the two). The merged Devices load reads far more. They
    /// are split by the one rule that says who is left out (`UnmanagedKeys`, built from these
    /// rows and the newest `device-compliance` snapshot): a match keeps the left-out Macs to
    /// tell an add-on row of a left-out Mac from a row no Mac owns.
    static func cachedComputerRecordsSplit(
        profile: String, scope: FleetScope = .whole, keys resolved: UnmanagedKeys? = nil
    ) -> (kept: [DeviceInventoryRecord], leftOut: [DeviceInventoryRecord])? {
        guard case .read(let kept, let leftOut, _) = readComputerRecordsSplit(
            profile: profile, scope: scope, keys: resolved) else { return nil }
        return (kept, leftOut)
    }

    static func readComputerRecordsSplit(
        profile: String, scope: FleetScope = .whole, keys resolved: UnmanagedKeys? = nil
    ) -> ComputerRecordsRead {
        // What this read finds wrong goes to the log only, which stays English.
        Localization.english {
            computerRecordsSplit(profile: profile, scope: scope, keys: resolved)
        }
    }

    private static func computerRecordsSplit(
        profile: String, scope: FleetScope, keys resolved: UnmanagedKeys?
    ) -> ComputerRecordsRead {
        guard let root = validatedWorkspaceRoot(profile: profile) else { return .absent }
        var warnings: [String] = []
        let config = loadConfigHints(root: root, warnings: &warnings)
        guard let url = latestCachedJSON(
            dataDir: config.jamfCLIDataDir,
            names: CoreDashboard.computersKinds,
            root: root
        ) else {
            guard let why = unusableFolderReason(
                dataDir: config.jamfCLIDataDir, names: CoreDashboard.computersKinds)
            else { return .absent }
            AppLogger.event(.collect, .error,
                "device inventory: the computers snapshot could not be read for the match: \(why)")
            return .unreadable
        }
        var nameWarnings: [String] = []
        let locations = LocationNames.load(
            dataDir: config.jamfCLIDataDir, root: root, warnings: &nameWarnings)
        let before = warnings.count
        guard let rows = jsonRows(
            from: url, root: root, nullIsEmpty: false, warnings: &warnings) else {
            AppLogger.event(.collect, .error,
                "device inventory: could not read \(shownName(url)) for the match "
                    + "(\(refusal(warnings, since: before))); no inventory to match against")
            return .unreadable
        }
        // Said once the records exist: with no computers file there are none to be blank.
        // A names file that does not read leaves its names blank on them; the match has no other
        // place to say so.
        for warning in nameWarnings {
            AppLogger.event(.collect, .error,
                "device inventory: \(warning); its names are blank on the records for the match")
        }
        let records = rows.map {
            recordFromComputer($0, source: url.lastPathComponent, locations: locations)
        }
        guard scope.excludesUnmanaged else {
            return .read(kept: records, leftOut: [], keys: nil)
        }
        // Nil also when the file is there and cannot be read: the Macs are then placed by the
        // `computers` rows alone, and the log says so.
        func complianceRows() -> [[String: Any]]? {
            let names = CoreDashboard.complianceKinds
            guard let file = latestCachedJSON(
                dataDir: config.jamfCLIDataDir, names: names, root: root) else {
                if let why = unusableFolderReason(dataDir: config.jamfCLIDataDir, names: names) {
                    AppLogger.event(.collect, .error,
                        "device inventory: could not read \(names[0]) for the left-out Macs "
                            + "(\(why)); placed by the computers rows alone")
                }
                return nil
            }
            let before = warnings.count
            let rows = jsonRows(from: file, root: root, warnings: &warnings)
            if rows == nil {
                AppLogger.event(.collect, .error,
                    "device inventory: could not read \(shownName(file)) for the left-out Macs "
                        + "(\(refusal(warnings, since: before))); placed by the computers rows "
                        + "alone")
            }
            return rows
        }
        // The keys a day's summary resolved, when the caller has them: its figures and this split
        // then leave out the same Macs, whatever the newest files say now.
        let keys: UnmanagedKeys? = resolved
            ?? scope.unmanagedKeys(computers: rows, compliance: complianceRows())
        func isKept(_ record: DeviceInventoryRecord) -> Bool {
            scope.keeps(jamfID: record.jamfID, serial: record.serial, keys: keys).isKept
        }
        return .read(
            kept: records.filter(isKept), leftOut: records.filter { !isKept($0) }, keys: keys)
    }

    /// The rows of the newest snapshot under any of `names`; empty when there is none, and empty
    /// with the refusal added to `warnings` when it cannot be read. For `LocationNames.load`.
    static func cachedRows(
        dataDir: URL?, names: [String], root: URL, warnings: inout [String]
    ) -> [[String: Any]] {
        guard let url = latestCachedJSON(dataDir: dataDir, names: names, root: root) else {
            if let why = unusableFolderReason(dataDir: dataDir, names: names) {
                warnings.append(L("Could not read \(names[0]): \(why)"))
            }
            return []
        }
        return jsonRows(from: url, root: root, warnings: &warnings) ?? []
    }

    /// One line per source whose rows could not be tied to a single Mac. Counts only: the
    /// warning must not carry a device name.
    static func leftOutWarnings(_ rows: [String: Int]) -> [String] {
        rows.sorted { $0.key < $1.key }.map { source, count in
            let name = ConfigSchema.displayText(source)
            return count == 1
                ? L("""
                    \(name): left out \(count) row that could not be matched to one Mac, because \
                    the serial, ID or name they carry fits more than one.
                    """)
                : L("""
                    \(name): left out \(count) rows that could not be matched to one Mac, because \
                    the serial, ID or name they carry fits more than one.
                    """)
        }
    }
}

// MARK: - Merge helper

/// Folds the inventory sources into one record per Mac.
///
/// A row joins an existing record only when they share an identifier (Jamf ID, management
/// ID, UDID, Platform ID, serial) and no identifier they both carry differs. A computer name
/// never decides that alone, so two Macs that share a name stay two. A serial does not
/// outrank a differing Jamf ID either: one serial can sit on two records.
///
/// An identifier value carried by more than `maxRecordsPerSharedIdentifier` records is a
/// placeholder (a blank-ish serial such as `0`), not an identity: it stays on the records but
/// no longer joins rows, which keeps the merge linear. A row left with no other identifier
/// is placed by its name, like a row that carries none.
struct DeviceRecordMerger {
    /// The most records one identifier value may sit on and still join rows.
    static let maxRecordsPerSharedIdentifier = 50

    /// One entry per `computers` row, in file order, as `records` decoded them: the keys read
    /// each row's identifiers and flag from here instead of decoding the row a second time.
    var computerDates: [ComputerDates] = []
    /// One entry per `computers` row, in file order: the index in `records` of the Mac the row
    /// went to, nil for a row left out. Set by `DeviceInventoryService.records`.
    var computerRecordIndex: [Int?] = []

    /// The records carrying one identifier value. Past the cap it keeps no members: the value
    /// is shared, and listing thousands of records would cost O(n) per later upsert.
    private struct Holders {
        var members: [Int] = []
        var isShared = false

        mutating func add(_ idx: Int) {
            guard !isShared, !members.contains(idx) else { return }
            members.append(idx)
            if members.count > DeviceRecordMerger.maxRecordsPerSharedIdentifier {
                members = []
                isShared = true
            }
        }
    }

    private(set) var records: [DeviceInventoryRecord] = []
    /// The records of the Macs the `computers` file lists, in `records` order. A Mac only the
    /// compliance list names is not one of them: it has no inventory fields, and the readers
    /// that count or compare Macs by the computers file (the management shares, the Change Log)
    /// leave it out, so a day's Macs do not depend on what the compliance list adds.
    var computersRecords: [DeviceInventoryRecord] {
        let ofComputers = Set(computerRecordIndex.compactMap { $0 })
        return records.indices.filter(ofComputers.contains).map { records[$0] }
    }
    /// Rows left out per source file because nothing told which Mac they described.
    private(set) var leftOutRows: [String: Int] = [:]
    private var identifierIndex: [DeviceIdentifier: [String: Holders]] = [:]
    /// Records by name, kept to two: callers only ask for none, one or several.
    private var nameIndex: [String: [Int]] = [:]
    private var usedIDs: Set<String> = []
    /// Per base id, the highest `#n` suffix `uniqueID` has handed out; every smaller one is used.
    private var lastSuffix: [String: Int] = [:]

    private enum Placement { case merge(Int), append, leaveOut }

    /// The index in `records` of the Mac the row joined or became; nil when it was left out.
    @discardableResult
    mutating func upsert(_ record: DeviceInventoryRecord) -> Int? {
        var record = record
        record.osVersion = OSVersionName.normalized(record.osVersion)
        switch placement(of: record) {
        case .merge(let idx):
            records[idx].merge(record)
            index(idx)
            return idx
        case .append:
            record.id = uniqueID(for: record)
            records.append(record)
            index(records.count - 1)
            return records.count - 1
        case .leaveOut:
            leftOutRows[record.source, default: 0] += 1
            return nil
        }
    }

    private func placement(of record: DeviceInventoryRecord) -> Placement {
        let nameKey = DeviceInventoryService.normalizedKey(record.name)
        let identifiers = record.identifiers.filter { !isShared($0.kind, $0.value) }
        if identifiers.isEmpty {
            // A row the cap left with no identifier still carries them, so the named record
            // must not contradict one (another serial or Jamf ID is another Mac).
            let byName = placementByName(nameKey)
            if !record.identifiers.isEmpty, case .merge(let index) = byName,
               records[index].disagrees(with: record) {
                return .append
            }
            return byName
        }
        let candidates = compatibleRecords(sharing: identifiers, with: record)
        if candidates.isEmpty {
            // A name-only record made earlier is this Mac's only trace: take it over, but only
            // when it is the one record with that name.
            let named = nameKey.isEmpty ? [] : nameIndex[nameKey] ?? []
            if named.count == 1, records[named[0]].identifiers.isEmpty { return .merge(named[0]) }
            return .append
        }
        // Prefer the records that share something other than a serial.
        let strong = candidates.filter { $0.value }.keys
        let pool = (strong.isEmpty ? Array(candidates.keys) : Array(strong)).sorted()
        if pool.count == 1 { return .merge(pool[0]) }
        // Several records fit (one serial on two Jamf records). The name only chooses among
        // them because an identifier already ties the row to each.
        let named = pool.filter {
            !nameKey.isEmpty && DeviceInventoryService.normalizedKey(records[$0].name) == nameKey
        }
        return named.count == 1 ? .merge(named[0]) : .leaveOut
    }

    /// A row with no identifier joins the one record with its name. With no such record it is
    /// the only evidence of that Mac. With several, it is one of them and nothing says which, so
    /// it is left out rather than counted as another Mac.
    private func placementByName(_ nameKey: String) -> Placement {
        guard !nameKey.isEmpty else { return .append }
        let named = nameIndex[nameKey] ?? []
        switch named.count {
        case 0: return .append
        case 1: return .merge(named[0])
        default: return .leaveOut
        }
    }

    /// Records sharing an identifier with `record` and disagreeing on none, each marked with
    /// whether the shared identifier is more than a serial.
    private func compatibleRecords(
        sharing identifiers: [(kind: DeviceIdentifier, value: String)],
        with record: DeviceInventoryRecord
    ) -> [Int: Bool] {
        var sharesStrong: [Int: Bool] = [:]
        for (kind, value) in identifiers {
            for idx in identifierIndex[kind]?[value]?.members ?? [] {
                sharesStrong[idx] = (sharesStrong[idx] ?? false) || kind.isStrong
            }
        }
        return sharesStrong.filter { !records[$0.key].disagrees(with: record) }
    }

    private func isShared(_ kind: DeviceIdentifier, _ value: String) -> Bool {
        identifierIndex[kind]?[value]?.isShared ?? false
    }

    /// Adds record `idx` to the identifier and name indexes. A merge only fills a blank, never
    /// changes a value, so nothing needs removing: O(1) per upsert.
    private mutating func index(_ idx: Int) {
        for (kind, value) in records[idx].identifiers {
            identifierIndex[kind, default: [:]][value, default: Holders()].add(idx)
        }
        let nameKey = DeviceInventoryService.normalizedKey(records[idx].name)
        if !nameKey.isEmpty {
            var holders = nameIndex[nameKey] ?? []
            if holders.count < 2, !holders.contains(idx) {
                holders.append(idx)
                nameIndex[nameKey] = holders
            }
        }
    }

    /// `Identifiable` needs a distinct id per row, and two Macs can share the serial or name
    /// the id is built from. Returns an id no earlier row has and records it as used.
    private mutating func uniqueID(for record: DeviceInventoryRecord) -> String {
        let base = record.id
        guard usedIDs.contains(base) else { usedIDs.insert(base); return base }
        let tie = record.identifier(.jamfID) ?? record.identifier(.managementID)
            ?? record.identifier(.udid) ?? "2"
        var candidate = "\(base)#\(tie)"
        var count = lastSuffix[base] ?? 2
        while usedIDs.contains(candidate) {
            count += 1
            candidate = "\(base)#\(count)"
            lastSuffix[base] = count
        }
        usedIDs.insert(candidate)
        return candidate
    }
}
