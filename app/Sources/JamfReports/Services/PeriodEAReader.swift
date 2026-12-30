import Foundation

/// Decoded results files, so an open sheet decodes each one once. A value: a reading takes a
/// copy and hands back what it used.
struct PeriodEACache: Sendable {
    /// A file as it was when decoded: the same path with other bytes is another file.
    private struct File: Hashable {
        let path: String
        let size: Int
        let modified: Date
    }
    private var held: [File: PeriodEASnapshot] = [:]
    private var used: Set<File> = []

    /// The held decode of `url`, or `decode`'s. A file that gave no reading is never held.
    mutating func snapshot(of url: URL, decode: () -> PeriodEASnapshot?) -> PeriodEASnapshot? {
        guard let values = try? url.resourceValues(
                  forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate
        else { return decode() }
        let file = File(path: url.path, size: size, modified: modified)
        used.insert(file)
        if let hit = held[file] { return hit }
        let made = decode()
        held[file] = made
        return made
    }

    /// Drops what nothing has asked for since the last call.
    mutating func dropUnused() {
        held = held.filter { used.contains($0.key) }
        used = []
    }
}

/// Turns dated `ea-results` snapshots into per-boundary extension-attribute values.
enum PeriodEAReader {

    /// Told of each results file just before it is decoded, so a test can count the decodes
    /// and see the thread they ran on.
    @TaskLocal static var onDecode: (@Sendable (URL) -> Void)?

    /// Groups one snapshot's rows by EA name, then by device identifier. The
    /// identifier prefers computer_id and falls back through serial and device
    /// name, matching how `MSCPComplianceService.primaryIdentifier` joins rows
    /// across the differing shapes jamf-cli has emitted.
    static func snapshot(from data: Data, at date: Date) -> PeriodEASnapshot? {
        // A cut-off file is a part of the fleet, so no value of the day comes from it.
        let decoded = EAResultRow.decodeSnapshot(data)
        guard let rows = decoded.rows, !EAResultRow.isSalvageReason(decoded.reason)
        else { return nil }
        var byEA: [String: [String: String]] = [:]
        for row in rows {
            guard let name = row.eaName else { continue }
            let id = row.computerId ?? row.serial ?? row.device ?? row.computerName
            guard let id, !id.isEmpty else { continue }
            byEA[name, default: [:]][id.lowercased()] = row.value?.stringValue ?? ""
        }
        return PeriodEASnapshot(date: date, valuesByEA: byEA)
    }

    /// Newest `ea-results` snapshot on or before `date`'s day, if one exists. `unread` gets the
    /// date of a file that is there and gives no reading: refused, cut off or not a list.
    static func load(
        dataDir: URL, on date: Date, unread: (Date) -> Void = { _ in }
    ) -> PeriodEASnapshot? {
        var cache = PeriodEACache()
        return load(dataDir: dataDir, on: date, cache: &cache, unread: unread)
    }

    /// `load(dataDir:on:unread:)`, taking a file already decoded from `cache`.
    static func load(
        dataDir: URL, on date: Date, cache: inout PeriodEACache, unread: (Date) -> Void = { _ in }
    ) -> PeriodEASnapshot? {
        let dir = dataDir.appendingPathComponent("ea-results", isDirectory: true)
        let files = FileManager.snapshotFolderEntries(
            in: dir, includingPropertiesForKeys: nil, options: []) ?? []
        let dated = files
            .filter {
                $0.pathExtension.lowercased() == "json" && $0.lastPathComponent != "manifest.json"
            }
            .compactMap { url -> (Date, URL)? in
                guard let d = CloudStorage.snapshotTimestamp(of: url) else { return nil }
                return (d, url)
            }
        // A period's boundary is its day's midnight, so the whole of that day counts.
        let calendar = Calendar(identifier: .gregorian)
        let nextDay = calendar.date(
            byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date
        let candidate = dated.filter { $0.0 < nextDay }.sorted { $0.0 < $1.0 }.last
        // A period that ends before the newest file reads an older day: a file too large is
        // logged by name, and is the kind's refusal only when it is the newest.
        guard let candidate else { return nil }
        let newest = dated.map(\.0).max()
        let decoded = cache.snapshot(of: candidate.1) {
            onDecode?(candidate.1)
            return BoundedFile.readLogged(
                candidate.1, inside: dataDir, record: candidate.0 == newest
            ).flatMap { snapshot(from: $0, at: candidate.0) }
        }
        if decoded == nil { unread(candidate.0) }
        return decoded
    }
}

extension PeriodEASnapshot {
    /// How many devices reported an attribute, and how many distinct values they
    /// gave. The ratio is what separates a status from an identifier.
    func cardinality(of ea: String) -> (devices: Int, distinct: Int) {
        guard let values = valuesByEA[ea] else { return (0, 0) }
        return (values.count, Set(values.values).count)
    }
}

extension PeriodMetricCatalog {
    /// Below this many reporting devices, "every value is distinct" is
    /// coincidence rather than evidence.
    static let identifierMinimumSample = 8

    /// Above this share of distinct values, an attribute is a serial, hostname
    /// or certificate subject rather than a status worth tabulating.
    static let identifierDistinctRatio = 0.8

    /// True when an attribute's values look like per-device identifiers.
    ///
    /// This is the one place an otherwise-aggregate report can carry per-device
    /// data, so the picker warns before such an attribute is chosen rather than
    /// after it reaches a workbook someone forwards.
    static func looksLikeIdentifier(distinct: Int, devices: Int) -> Bool {
        guard devices >= identifierMinimumSample else { return false }
        return Double(distinct) / Double(devices) >= identifierDistinctRatio
    }
}

extension PeriodReportModel {
    static func eaRow(
        metric: PeriodMetric, name: String, match: String?,
        period: ReportPeriod, snapshots: [PeriodEASnapshot]
    ) -> Row {
        let cal = Calendar(identifier: .gregorian)
        func values(_ target: Date) -> [String: String]? {
            snapshots.first { cal.isDate($0.date, inSameDayAs: target) }?.valuesByEA[name]
        }
        let startValues = values(period.start.resolved)
        let endValues = values(period.end.resolved)

        if let match {
            func count(_ v: [String: String]?) -> Double? {
                guard let v else { return nil }
                return Double(v.values.filter {
                    RiskScoringService.SecurityAgentCheck(value: $0, connectedValue: match)
                        .isConnected == true
                }.count)
            }
            let s = count(startValues), e = count(endValues)
            return Row(metricID: metric.id, label: metric.label, unit: .count,
                       startValue: s, endValue: e,
                       change: (s != nil && e != nil) ? e! - s! : nil,
                       startDate: period.start.resolved, endDate: period.end.resolved)
        }

        let start = cappedDistribution(startValues)
        let end = cappedDistribution(endValues)
        return Row(metricID: metric.id, label: metric.label, unit: .distribution,
                   startValue: nil, endValue: nil, change: nil,
                   startDate: period.start.resolved, endDate: period.end.resolved,
                   startDistribution: start.kept, endDistribution: end.kept,
                   startOmitted: start.omitted, endOmitted: end.omitted)
    }

    /// Most common values first, capped. Truncation is returned rather than
    /// silently applied — a shortened table that does not say so reads as the
    /// whole picture.
    private static func cappedDistribution(
        _ values: [String: String]?
    ) -> (kept: [String: Int], omitted: Int) {
        guard let values else { return ([:], 0) }
        let counts = Dictionary(
            values.values.map { ($0.isEmpty ? "(empty)" : $0, 1) }, uniquingKeysWith: +)
        guard counts.count > maxDistinctValues else { return (counts, 0) }
        let kept = counts.sorted { ($0.value, $0.key) > ($1.value, $1.key) }
            .prefix(maxDistinctValues)
        return (Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) }),
                counts.count - kept.count)
    }
}
