import Foundation

/// Reads the latest `pro report patch-status` and `patch-status --scan-failures`
/// snapshots from the workspace's jamf-cli data directory and prepares them for
/// the `PatchView`. Decoupled from the SwiftUI view so it stays unit-testable.
///
/// The view consumes a single `Snapshot` value containing both patch titles
/// (for the main table) and device failures (for the Recent Failures table).
/// Fleet compliance is device-weighted across titles (`fleetCompliancePct`).
struct PatchStatusService: Sendable {

    /// Everything the PatchView needs from both patch status snapshots.
    /// `nil` sourceFile and snapshotDate mean "data not present" — the view
    /// should render an empty state rather than error.
    struct Snapshot: Sendable, Equatable {
        let titles: [PatchStatusRow]
        let failures: [PatchFailureRow]
        let sourceFile: URL?
        let snapshotDate: Date?
        /// Per-kind newest-file dates for the freshness chip row. Keys are the
        /// on-disk kind names (`patch-status`, `patch-device-failures`); a kind
        /// absent from disk is absent from the map.
        var sourceDates: [String: Date] = [:]

        // MARK: - Computed aggregates

        var totalTitles: Int {
            titles.count
        }

        /// Titles where on_latest / total >= 90%. Titles with total == 0 are excluded
        /// (no devices enrolled for that patch title — neither compliant nor failing).
        var compliantTitleCount: Int {
            titles.filter { title in
                title.total > 0 && Double(title.onLatest) / Double(title.total) * 100.0 >= 90.0
            }.count
        }

        /// Titles where on_latest / total < 50%. Titles with total == 0 are excluded.
        var failingTitleCount: Int {
            titles.filter { title in
                title.total > 0 && Double(title.onLatest) / Double(title.total) * 100.0 < 50.0
            }.count
        }

        /// `PatchStatusService.fleetCompliancePct(titles)`; nil when no title has devices.
        var fleetCompliancePct: Double? {
            PatchStatusService.fleetCompliancePct(titles)
        }

        /// True when a failure scan was read, so a title with none shows 0, not a dash.
        var failuresScanned = false

        /// True when a failure scan file is on disk and could not be read or decoded. Its count
        /// is unknown, which is not "not run": the screens say so. Its date is still the file's,
        /// as the freshness chip shows the newest file on disk.
        var failuresUnreadable = false

        /// The `patch-status` folder is a link, a plain file or cannot be listed, its newest entry
        /// is a link, or its newest file does not read or decode, or the data folder set in the
        /// configuration was refused: the titles were not read, and no older file stands in for
        /// them. Not "never collected", which is a folder not there.
        var summaryUnreadable = false
        /// Why the data folder was refused, when it was: the screen names the setting and
        /// offers no collect, which would refuse the same folder.
        var folderRefusal: WorkspacePaths.DataDirRefusal?

        /// Distinct failing devices per patch title; nil when no failure scan was read. A
        /// failure row names its patch policy, not the title, and no snapshot links the two by
        /// ID, so a policy counts for the title it is named after: exactly, or "<title> …"
        /// with the longest such title winning ("Firefox 130.0" is Firefox's).
        // shortcut: a policy named unlike its title counts for none; join on the policy's
        // softwareTitleConfigurationId once a collect kind carries patch policies.
        var failingDevicesByTitle: [String: Int]? {
            guard failuresScanned else { return nil }
            let names = Set(titles.map(\.title)).sorted { $0.count > $1.count }
            var devices: [String: Set<String>] = [:]
            for row in failures {
                guard let title = names.first(where: {
                    row.policy == $0 || row.policy.hasPrefix($0 + " ")
                }) else { continue }
                devices[title, default: []].insert(row.deviceId.isEmpty ? row.device : row.deviceId)
            }
            return devices.mapValues(\.count)
        }

        /// Total unique devices that have at least one patch failure; nil when no failure scan
        /// was read, since the empty list then means "not scanned", not "none failing".
        var devicesWithFailures: Int? {
            guard failuresScanned else { return nil }
            return Set(failures.map { $0.deviceId.isEmpty ? $0.device : $0.deviceId }).count
        }

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            // A summary that could not be read says so in its own note, and with no date there is
            // no age to judge: "no live data fetched yet" would be false.
            if snapshotDate == nil, summaryUnreadable { return .fresh }
            return CacheSource.from(snapshotDate: snapshotDate, kind: "patch-status")
        }

        static let empty = Snapshot(
            titles: [],
            failures: [],
            sourceFile: nil,
            snapshotDate: nil
        )

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            lhs.titles == rhs.titles &&
            lhs.failures == rhs.failures &&
            lhs.sourceFile == rhs.sourceFile &&
            lhs.snapshotDate == rhs.snapshotDate &&
            lhs.sourceDates == rhs.sourceDates &&
            lhs.failuresScanned == rhs.failuresScanned &&
            lhs.failuresUnreadable == rhs.failuresUnreadable &&
            lhs.summaryUnreadable == rhs.summaryUnreadable &&
            lhs.folderRefusal == rhs.folderRefusal
        }
    }

    /// Returns the newest snapshot for `profile`. Returns `.empty` when no
    /// snapshot exists — that's a normal state pre-first-collect and the view
    /// should render a "Run Collect" prompt rather than an error.
    static func load(profile: String) -> Snapshot {
        let found = WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui)
        guard case .success(let dir)? = found else {
            // No workspace has collected nothing; a refused data folder is a read that did not
            // happen, which the screen says apart from "never collected".
            guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
            var refused = Snapshot.empty
            refused.summaryUnreadable = true
            refused.failuresUnreadable = true
            if case .failure(let why)? = found { refused.folderRefusal = why }
            return refused
        }
        return load(dataDir: dir)
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    static func load(dataDir dir: URL) -> Snapshot {
        let patchDir = dir.appendingPathComponent("patch-status", isDirectory: true)
        // The workbook's pick, under every name the scan is saved as.
        let failureKinds = CoreDashboard.patchFailureKinds

        // As `UpdateStatusService.load(dataDir:)`: a folder that cannot be read as one is not
        // "never collected", and a planted link at the newest stamp does not let an older file
        // stand in. The summary's folder is asked as the scan's is.
        let summaryFolderUnreadable = FileManager.isUnreadableSnapshotFolder(patchDir)
        let scanFolderUnreadable = CoreDashboard.hasUnusableSnapshotFolder(
            names: failureKinds, dataDir: dir)
        let failuresURL = scanFolderUnreadable
            ? nil : CoreDashboard.newestSnapshot(
                names: failureKinds, dataDir: dir, recording: false)
        let titlesURL = summaryFolderUnreadable ? nil : FileManager.newestJSONFile(in: patchDir)
        let loaded = titlesURL.flatMap { load(from: $0, failuresURL: failuresURL) }
        var snapshot = loaded ?? .empty
        // Carried with no summary too: the empty state says it. A summary file that is there and
        // does not load is unreadable, not a collect never run.
        snapshot.failuresUnreadable = snapshot.failuresUnreadable || scanFolderUnreadable
        snapshot.summaryUnreadable = summaryFolderUnreadable || (titlesURL != nil && loaded == nil)
        // With no summary the scan is not opened below, so its file is asked here.
        if loaded == nil, let failuresURL, readFailures(at: failuresURL) == nil {
            snapshot.failuresUnreadable = true
        }
        // The chips show the newest file on disk, readable or not, as `UpdateStatusService` does.
        if loaded == nil {
            if let titlesURL, let date = FileManager.snapshotDate(of: titlesURL) {
                snapshot.sourceDates["patch-status"] = date
            }
            if let failuresURL, let date = FileManager.snapshotDate(of: failuresURL) {
                snapshot.sourceDates["patch-device-failures"] = date
            }
        }
        return snapshot
    }

    /// The scan's rows, or nil when the file is there and cannot be read or decoded. Written by the
    /// app, `[]` for a clean scan: a `null` file is damaged, not a scan with no failures.
    private static func readFailures(at url: URL) -> [PatchFailureRow]? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = BoundedFile.readSnapshotLogged(url) else { return nil }
        guard let rows = try? JSONDecoder().decode([PatchFailureRow].self, from: data) else {
            AppLogger.collect.warning(
                "PatchStatusService: failed to decode patch-device-failures file \(url.lastPathComponent, privacy: .private)"
            )
            return nil
        }
        return rows
    }

    /// Test seam: load directly from arbitrary file URLs.
    static func load(from titlesURL: URL, failuresURL: URL? = nil) -> Snapshot? {
        guard FileManager.default.fileExists(atPath: titlesURL.path) else {
            return nil
        }

        guard let titlesData = BoundedFile.readSnapshotLogged(titlesURL) else { return nil }

        guard let titles = (try? JSONDecoder().decode(
            [PatchStatusRow].self, from: titlesData.nullAsEmptyList)) else {
            AppLogger.collect.warning(
                "PatchStatusService: failed to decode patch-status file \(titlesURL.lastPathComponent, privacy: .private)"
            )
            return nil
        }

        var failures: [PatchFailureRow] = []
        var failuresScanned = false
        var failuresUnreadable = false
        // No `fileExists` first: it follows a link, so a dangling one would read as never run.
        if let failuresURL {
            if let decodedFailures = readFailures(at: failuresURL) {
                failures = decodedFailures
                failuresScanned = true
            } else {
                failuresUnreadable = true
            }
        }

        let mtime = FileManager.snapshotDate(of: titlesURL)

        var sourceDates: [String: Date] = [:]
        if let mtime { sourceDates["patch-status"] = mtime }
        if let failuresURL,
           let fmtime = FileManager.snapshotDate(of: failuresURL) {
            sourceDates["patch-device-failures"] = fmtime
        }

        var snapshot = Snapshot(
            titles: titles,
            failures: failures,
            sourceFile: titlesURL,
            snapshotDate: mtime,
            sourceDates: sourceDates
        )
        snapshot.failuresScanned = failuresScanned
        snapshot.failuresUnreadable = failuresUnreadable
        return snapshot
    }

    // MARK: - Fleet compliance

    /// The one patch-compliance definition (epic #207 C1): `Σ on_latest / Σ total * 100`
    /// over titles with `total > 0`, so each title weighs in by its device count. A title
    /// nobody has carries no signal, and some jamf-cli builds emit a parseable "0%" for it,
    /// so it joins neither sum. jamf-cli can count a device twice across patch policies
    /// (`PatchVelocityBuilder` clamps the same way), so each title's `on_latest` is held
    /// between 0 and its own `total`: the figure never passes 100. Nil, never 0, when no
    /// title has devices.
    static func fleetCompliancePct(_ titles: [PatchStatusRow]) -> Double? {
        fleetComplianceCounts(titles).map { Double($0.onLatest) / Double($0.devices) * 100.0 }
    }

    /// The two sums behind `fleetCompliancePct`; nil when no title has devices.
    static func fleetComplianceCounts(
        _ titles: [PatchStatusRow]
    ) -> (onLatest: Int, devices: Int)? {
        let counted = titles.filter { $0.total > 0 && hasUsableCounts($0) }
        let devices = counted.reduce(0) { $0 + $1.total }
        guard devices > 0 else { return nil }
        let onLatest = counted.reduce(0) { $0 + min(max($1.onLatest, 0), $1.total) }
        return (onLatest, devices)
    }

    /// False for a row whose total is negative or either count is past
    /// `SummaryJSONParser.maxSummaryNumber`. A planted snapshot with totals near `Int.max`
    /// would otherwise trap the sum, and the newest snapshot is read by every collect and by
    /// the Patch screen. A negative `onLatest` stays usable: the sums clamp it to none.
    static func hasUsableCounts(_ row: PatchStatusRow) -> Bool {
        let limit = SummaryJSONParser.maxSummaryNumber
        return (0...limit).contains(row.total) && row.onLatest <= limit
    }

    // MARK: - Internals

    /// Parse "83%" into 83.0, "100%" into 100.0, etc.
    /// Nil for "N/A", blank or any other text: Jamf did not measure it, which is not 0%.
    static func parseCompliancePct(_ raw: String) -> Double? {
        let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: "% "))
        guard let value = Double(stripped), value.isFinite else { return nil }
        return value
    }

    /// Lowest share first; a title with no measured share sorts last.
    static func sortsBefore(_ lhs: PatchStatusRow, _ rhs: PatchStatusRow) -> Bool {
        guard let lhsPct = parseCompliancePct(lhs.compliancePct) else { return false }
        guard let rhsPct = parseCompliancePct(rhs.compliancePct) else { return true }
        return lhsPct < rhsPct
    }

    // MARK: - CSV export

    /// Column header for the standalone patch-compliance CSV. Matches the
    /// engine's "Patch Compliance" workbook sheet (`CoreDashboard.writePatch`).
    static let complianceCSVHeader = "Title,Latest,On Latest,On Other,Total,Compliance %"

    /// Render `titles` as a standalone CSV with the same column shape and row
    /// order as the engine's "Patch Compliance" sheet, so an admin can export
    /// the patch report on its own without generating a full workbook.
    static func complianceCSV(_ titles: [PatchStatusRow]) -> String {
        var lines = [complianceCSVHeader]
        for t in titles {
            let cells = [
                t.title, t.latest, String(t.onLatest),
                String(t.onOther), String(t.total), t.compliancePct,
            ]
            lines.append(cells.map(StaleDeviceService.csvField).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
