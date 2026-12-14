import XCTest
@testable import JamfReports

/// The change log's noise gate on real data (change log step 6). It reads every kept day of a
/// workspace's device snapshots, compares each day with the one before it, and prints what the
/// reader would show. Skipped unless `JRC_CHANGELOG_WORKSPACE` names a `jamf-cli-data` folder.
/// Writes nothing. `JRC_CHANGELOG_SYNTHETIC=1` prints the numbers and applies no gate: a
/// generated fleet's reversal rate is made up, so the gate runs on real or NFR data only.
///
/// A debug run gates counts only; its times and memory are not the release build's.
final class ChangeLogRealDataTests: XCTestCase {

    func testSkipsWithoutTheVariable() {
        XCTAssertThrowsError(try ChangeLogRealData.dataFolder(environment: [:])) {
            XCTAssertTrue($0 is XCTSkip, "an unset variable must skip, not pass: \($0)")
        }
        XCTAssertThrowsError(try ChangeLogRealData.dataFolder(
            environment: ["JRC_CHANGELOG_WORKSPACE": "  "])) {
            XCTAssertTrue($0 is XCTSkip)
        }
    }

    func testMeasuresTheNamedWorkspace() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = try ChangeLogRealData.dataFolder(environment: environment)
        let reports = try ChangeLogRealData.measure(dataDir: folder)
        XCTAssertFalse(reports.isEmpty, "no device snapshots under \(folder.path)")
        for report in reports { print(report.text) }
        guard environment["JRC_CHANGELOG_SYNTHETIC"] != "1" else {
            print("[change log gate] synthetic data: numbers printed, no gate applied")
            return
        }
        let failures = reports.flatMap { $0.gateFailures() }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// An unreadable day is one `notCompared` line, and the day after it compares with the day
    /// before it, as the app's log does, not as a new baseline.
    func testADayAfterAnUnreadableDayComparesWithTheDayBeforeIt() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-changelog-gap-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
            .resolvingSymlinksInPath()
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = TestFixtures.dir("jamf-cli-data")
            .appendingPathComponent("computers-v4/computers-v4.json")
        var rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [[String: Any]])
        let compliance = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: compliance, withIntermediateDirectories: true)
        func write(_ data: Data, _ stamp: String) throws {
            try data.write(to: folder.appendingPathComponent("computers_\(stamp).json"))
            try Data("[]".utf8).write(
                to: compliance.appendingPathComponent("device-compliance_\(stamp).json"))
        }
        func setVersions(_ version: String) throws -> Data {
            for index in rows.indices { rows[index]["operatingSystem"] = ["version": version] }
            return try JSONSerialization.data(withJSONObject: rows)
        }
        try write(setVersions("26.1"), "20261210T060000")
        try write(Data("not json".utf8), "20261211T060000")
        try write(setVersions("26.2"), "20261212T060000")

        let report = try XCTUnwrap(
            ChangeLogRealData.measure(dataDir: dataDir).first { $0.source == .jamfProComputer })
        XCTAssertEqual(report.baselineDays, 1)
        XCTAssertEqual(report.comparedDays, 1, "the day after the gap compares with the day before")
        XCTAssertEqual(report.notCompared.values.reduce(0, +), 1)
        XCTAssertGreaterThan(report.facts[.os]?.written ?? 0, 0)
    }

    // MARK: - The analysis over lines

    private func line(_ day: String, _ key: String, _ fact: ChangeFact, _ a: String, _ b: String)
        -> ChangeLogLine {
        .change(ChangeLine(d: day, s: .jamfProComputer, k: key, f: fact, a: a, b: b))
    }

    private func compared(_ day: String, prior: String?, n: Int) -> ChangeLogLine {
        .day(DayLine(
            d: day, s: .jamfProComputer, st: prior == nil ? .baseline : .compared, by: .build,
            file: "computers_\(day).json", prior: prior, n: n))
    }

    func testAnalysisCountsAReversalASurvivorAndARollout() {
        var lines: [ChangeLogLine] = [
            compared("2026-12-01", prior: nil, n: 0),
            compared("2026-12-02", prior: "2026-12-01", n: 100),
            compared("2026-12-03", prior: "2026-12-02", n: 100),
            line("2026-12-02", "udid:a", .fileVault, "on", "off"),
            line("2026-12-03", "udid:a", .fileVault, "off", "on"),
            line("2026-12-03", "udid:b", .name, "old", "new"),
        ]
        for index in 0..<20 {
            lines.append(line("2026-12-03", "udid:r\(index)", .os, "26.6", "26.7"))
        }
        let report = ChangeLogRealData.analyse(
            lines, source: .jamfProComputer, label: "test")
        XCTAssertEqual(report.facts[.fileVault]?.reversals, 1)
        XCTAssertEqual(report.facts[.fileVault]?.surviving, 0)
        XCTAssertEqual(report.facts[.name]?.surviving, 1)
        XCTAssertEqual(report.facts[.name]?.nonRollout, 1)
        XCTAssertEqual(report.facts[.os]?.surviving, 20)
        XCTAssertEqual(report.facts[.os]?.nonRollout, 0)
        XCTAssertEqual(report.rolloutGroups, 1)
        XCTAssertEqual(report.deviceDays, 200)
        XCTAssertEqual(report.nonRolloutRate, 1.0 / 200.0, accuracy: 1e-9)
        XCTAssertTrue(report.gateFailures().contains { $0.contains("fileVault") },
                      "one reversal and no survivor breaks the 5% limit")
    }

    func testAnalysisFlagsAnOSChangeWhoseTwoFormsAreOneVersion() {
        let lines: [ChangeLogLine] = [
            compared("2026-12-02", prior: "2026-12-01", n: 10),
            line("2026-12-02", "udid:a", .os, "26.7", "26.7.0"),
        ]
        let report = ChangeLogRealData.analyse(lines, source: .jamfProComputer, label: "test")
        XCTAssertEqual(report.equalOSChanges, 1)
        XCTAssertTrue(report.gateFailures().contains { $0.contains("os") })
    }

    func testAnalysisFailsAHighNonRolloutRateAndPassesALowOne() {
        func report(changes: Int) -> ChangeLogRealData.Report {
            var lines: [ChangeLogLine] = [compared("2026-12-02", prior: "2026-12-01", n: 100)]
            for index in 0..<changes {
                lines.append(line("2026-12-02", "udid:\(index)", .name, "a\(index)", "b\(index)"))
            }
            return ChangeLogRealData.analyse(lines, source: .jamfProComputer, label: "test")
        }
        XCTAssertTrue(report(changes: 5).gateFailures().contains { $0.contains("non-rollout") })
        XCTAssertEqual(report(changes: 4).gateFailures(), [])
    }

    func testAnalysisCountsAChangeUndoneWithinSevenDays() {
        let lines: [ChangeLogLine] = [
            compared("2026-12-02", prior: "2026-12-01", n: 10),
            compared("2026-12-03", prior: "2026-12-02", n: 10),
            compared("2026-12-09", prior: "2026-12-03", n: 10),
            line("2026-12-02", "udid:a", .user, "x", "y"),
            line("2026-12-09", "udid:a", .user, "y", "x"),
        ]
        let report = ChangeLogRealData.analyse(lines, source: .jamfProComputer, label: "test")
        XCTAssertEqual(report.facts[.user]?.undoneWithinSeven, 1)
    }
}

/// The measurement. Pure over `ChangeLogLine`s (`analyse`), plus the reads that make the lines
/// from a data folder (`measure`).
enum ChangeLogRealData {

    /// The upper end of the 1 to 2% non-rollout change rate the brief measured on one real
    /// fleet; the gate allows twice it.
    static let briefNonRolloutRate = 0.02
    static let rolloutMinimum = 20
    static let reversalShare = 0.05
    private static let maxCacheAgeHours = 168

    static func dataFolder(environment: [String: String]) throws -> URL {
        let path = environment["JRC_CHANGELOG_WORKSPACE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !path.isEmpty else {
            throw XCTSkip("JRC_CHANGELOG_WORKSPACE names no jamf-cli-data folder")
        }
        // Resolved, so a snapshot's path and the folder `read` confines it to agree.
        return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    }

    struct FactStats {
        var written = 0
        var surviving = 0
        var nonRollout = 0
        var reversals = 0
        var undoneWithinSeven = 0
    }

    struct Report {
        var label: String
        var source: DeviceSource
        var facts: [ChangeFact: FactStats] = [:]
        var comparedDays = 0
        var baselineDays = 0
        var notCompared: [String: Int] = [:]
        var deviceDays = 0
        var rolloutGroups = 0
        var equalOSChanges = 0
        /// Mac days whose `computers` file had no `device-compliance` file stamped the same day,
        /// of the Mac days with a `computers` file.
        var macDaysWithoutSameDayCompliance = 0
        var macDays = 0
        var fileVaultFieldPairs = 0
        var fileVaultFieldDiffers = 0
        var readSeconds: [Double] = []
        var peakFootprint: UInt64 = 0

        var surviving: Int { facts.values.reduce(0) { $0 + $1.surviving } }
        var nonRollout: Int { facts.values.reduce(0) { $0 + $1.nonRollout } }
        var nonRolloutRate: Double { deviceDays == 0 ? 0 : Double(nonRollout) / Double(deviceDays) }

        /// The spec's three Rollout 1 conditions, one string per failure.
        func gateFailures() -> [String] {
            var failures: [String] = []
            for (fact, stats) in facts.sorted(by: { $0.key.rawValue < $1.key.rawValue })
            where Double(stats.reversals) > reversalShare * Double(stats.surviving) {
                failures.append(
                    "\(label) \(fact.rawValue): \(stats.reversals) reversals exceed 5% of "
                        + "\(stats.surviving) surviving changes")
            }
            if equalOSChanges > 0 {
                failures.append(
                    "\(label) os: \(equalOSChanges) changes whose two forms normalise to one "
                        + "version")
            }
            if nonRolloutRate > 2 * briefNonRolloutRate {
                failures.append(
                    "\(label): surviving non-rollout change rate \(nonRolloutRate) is over "
                        + "\(2 * briefNonRolloutRate) (the brief's \(briefNonRolloutRate) twice)")
            }
            return failures
        }

        var text: String {
            var out = ["[change log] \(label): \(comparedDays) compared days, "
                + "\(baselineDays) baseline, \(deviceDays) device-days, "
                + "\(rolloutGroups) rollout groups"]
            let reasons = notCompared.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            out.append("[change log] \(label): not compared: "
                + (reasons.isEmpty ? "none" : reasons.joined(separator: ", ")))
            for (fact, stats) in facts.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                let share = stats.surviving == 0
                    ? "n/a" : String(format: "%.1f%%", 100 * Double(stats.undoneWithinSeven)
                        / Double(stats.surviving))
                out.append("[change log] \(label) \(fact.rawValue): written \(stats.written), "
                    + "surviving \(stats.surviving), non-rollout \(stats.nonRollout), "
                    + "reversals \(stats.reversals), undone within 7 days \(share)")
            }
            out.append(String(format: "[change log] %@: non-rollout rate %.4f per device-day "
                + "(limit %.2f), os changes with equal forms %d", label, nonRolloutRate,
                2 * briefNonRolloutRate, equalOSChanges))
            if source == .jamfProComputer {
                out.append("[change log] \(label): Mac days with no same-day compliance file "
                    + "\(macDaysWithoutSameDayCompliance) of \(macDays); FileVault answering "
                    + "field differs on \(fileVaultFieldDiffers) of \(fileVaultFieldPairs) "
                    + "device pairs")
            }
            if !readSeconds.isEmpty {
                let total = readSeconds.reduce(0, +)
                out.append(String(format: "[change log] %@: T (debug, information only) mean "
                    + "%.2f s, max %.2f s over %d reads; peak footprint %llu MB", label,
                    total / Double(readSeconds.count), readSeconds.max() ?? 0,
                    readSeconds.count, peakFootprint / 1_048_576))
            }
            return out.joined(separator: "\n")
        }
    }

    // MARK: - The lines of a workspace

    /// One report per source with at least one dated snapshot, judged under the workspace's
    /// stale rule, as the app writes the log.
    static func measure(dataDir: URL) throws -> [Report] {
        let rule = try staleRule(dataDir: dataDir)
        return DeviceSource.allCases.compactMap { source in
            let days = Self.days(of: source, in: dataDir)
            guard !days.isEmpty else { return nil }
            return run(source: source, days: days, dataDir: dataDir, rule: rule)
        }
    }

    /// The rule in the `config.yaml` beside the data folder, or the 30-day default when there is
    /// none; a config that is there and does not load throws, so a gate never runs under a
    /// rule nobody set.
    static func staleRule(dataDir: URL) throws -> StaleRule {
        let file = dataDir.deletingLastPathComponent().appendingPathComponent("config.yaml")
        guard FileManager.default.fileExists(atPath: file.path) else { return StaleRule(days: 30) }
        return try ConfigLoader.load(from: file).staleRule
    }

    private static func kinds(of source: DeviceSource) -> [String] {
        switch source {
        case .jamfProComputer: ["computers", "computers-list", "computers_list"]
        case .jamfProMobile: [MobileFleetService.deviceKind, MobileFleetService.legacyInventoryKind]
        case .jamfSchool: [SchoolFleetService.devicesKind]
        }
    }

    private static func days(of source: DeviceSource, in dataDir: URL) -> [String] {
        let found = kinds(of: source).flatMap { TrendStore.datedSnapshots(of: $0, in: dataDir) }
            .map { ChangeLogLine.dayString($0.date) }
        return Array(Set(found)).sorted()
    }

    /// Each readable day is compared with the last readable one before it: a day that cannot be
    /// read is a `notCompared` line and the next readable day compares with the day before the
    /// gap, as `ChangeLogCompare.compare` does in the app.
    private static func run(
        source: DeviceSource, days: [String], dataDir: URL, rule: StaleRule
    ) -> Report {
        let workspace = dataDir.deletingLastPathComponent().lastPathComponent
        var report = Report(label: "\(source.rawValue) \(workspace)", source: source)
        var lines: [ChangeLogLine] = []
        var prior: DayFacts?
        var priorFields: [String: Int] = [:]
        func gap(_ why: NotComparedWhy, _ day: String, _ file: String) {
            lines.append(ChangeLogCompare.notCompared(
                why, source: source, day: day, file: file, by: .build))
        }
        for day in days {
            // A day's rows are autoreleased Foundation objects; the app drains them per task,
            // and a loop in one test method would hold every day's until it returned.
            autoreleasepool {
                let files: DayFiles
                switch ChangeLogFacts.dayFiles(
                    source, day: day, dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours) {
                case .failure(let why):
                    gap(why, day, "")
                    return
                case .success(let found): files = found
                }
                if source == .jamfProComputer {
                    report.macDays += 1
                    let sameDay = ChangeLogFacts.datedFiles(
                        ["device-compliance", "device_compliance"], on: day, in: dataDir)
                    if sameDay.isEmpty { report.macDaysWithoutSameDayCompliance += 1 }
                }
                guard let stamp = CloudStorage.trustedSnapshotTimestamp(of: files.file) else {
                    gap(.unreadable(SnapshotReadFailure(.readError)), day,
                        files.file.lastPathComponent)
                    return
                }
                let started = Date()
                let result = ChangeLogFacts.dayFacts(
                    source, files: files, dataDir: dataDir,
                    inputs: DayInputs(day: day, dataDir: dataDir), policy: .default,
                    snapshotDate: stamp)
                report.readSeconds.append(Date().timeIntervalSince(started))
                switch result {
                case .failure(let why):
                    gap(why, day, files.file.lastPathComponent)
                case .success(let facts):
                    lines += ChangeLogCompare.compare(
                        prior: prior, current: facts, keep: nil, rule: rule,
                        by: .build)
                    prior = facts
                    if source == .jamfProComputer {
                        let fields = fileVaultFields(in: files.file, dataDir: dataDir)
                        for (key, field) in fields {
                            guard let was = priorFields[key] else { continue }
                            report.fileVaultFieldPairs += 1
                            if was != field { report.fileVaultFieldDiffers += 1 }
                        }
                        priorFields = fields
                    }
                }
                report.peakFootprint = max(report.peakFootprint, footprint())
            }
        }
        var out = analyse(lines, source: source, label: report.label)
        out.macDays = report.macDays
        out.macDaysWithoutSameDayCompliance = report.macDaysWithoutSameDayCompliance
        out.fileVaultFieldPairs = report.fileVaultFieldPairs
        out.fileVaultFieldDiffers = report.fileVaultFieldDiffers
        out.readSeconds = report.readSeconds
        out.peakFootprint = report.peakFootprint
        return out
    }

    // MARK: - FileVault's answering field

    /// The order `FileVaultValue.raw(computer:)` reads, copied so the index of the field that
    /// answered can be named; `answeringField` checks itself against `raw` on every row.
    private static let fileVaultPaths: [[String]] = [
        ["diskEncryption", "bootPartitionEncryptionDetails", "partitionFileVault2State"],
        ["operatingSystem", "fileVault2Status"],
        ["diskEncryption", "fileVault2Enabled"],
    ]

    /// The index of the first field that has a value, by Mac (the row's `udid`), for the Macs
    /// that have one.
    private static func fileVaultFields(in file: URL, dataDir: URL) -> [String: Int] {
        guard case .success(let data) = SnapshotPair.read(
            file, limit: BoundedFile.limit(for: file), dataDir: dataDir),
            let rows = DeviceInventoryService.rows(decoding: data) else { return [:] }
        var fields: [String: Int] = [:]
        for row in rows {
            let field = answeringField(row)
            // The copy above is the seam this measurement leans on: stop at a drift.
            precondition((field == nil) == (FileVaultValue.raw(computer: row) == nil),
                         "FileVaultValue's fields changed; update fileVaultPaths")
            guard let field, let udid = (row["udid"] as? String)?.lowercased(), !udid.isEmpty
            else { continue }
            fields[udid] = field
        }
        return fields
    }

    private static func answeringField(_ row: [String: Any]) -> Int? {
        for (index, path) in fileVaultPaths.enumerated() {
            var node: Any? = row
            for key in path { node = (node as? [String: Any])?[key] }
            switch node {
            case let text as String where !text.trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty: return index
            case is Bool, is NSNumber: return index
            default: continue
            }
        }
        return nil
    }

    // MARK: - The counts

    /// The report of one source's lines, as the reader would show them: reversals cancelled
    /// first, rollouts grouped from what is left.
    static func analyse(_ lines: [ChangeLogLine], source: DeviceSource, label: String) -> Report {
        var report = Report(label: label, source: source)
        let view = ChangeLogView.visible(lines, rolloutMinimum: rolloutMinimum)
        for case .day(let day) in lines {
            switch day.st {
            case .compared:
                report.comparedDays += 1
                report.deviceDays += day.n ?? 0
            case .baseline: report.baselineDays += 1
            case .notCompared: report.notCompared[day.why ?? "unknown", default: 0] += 1
            }
        }
        let inRollout = Set(view.groups.map { Move(day: $0.day, fact: $0.fact, a: $0.a, b: $0.b) })
        report.rolloutGroups = view.groups.count
        var all: [ChangeLine] = []
        for case .change(let change) in lines {
            all.append(change)
            report.facts[change.f, default: FactStats()].written += 1
            if change.f == .os,
               OSVersionName.normalized(change.a) == OSVersionName.normalized(change.b) {
                report.equalOSChanges += 1
            }
        }
        for (_, byFact) in view.reversals {
            for (fact, dates) in byFact {
                report.facts[fact, default: FactStats()].reversals += dates.count
            }
        }
        var later: [Track: [ChangeLine]] = [:]
        for change in all {
            later[Track(key: change.k, fact: change.f), default: []].append(change)
        }
        for case .change(let change) in view.lines {
            report.facts[change.f, default: FactStats()].surviving += 1
            if !inRollout.contains(Move(day: change.d, fact: change.f, a: change.a, b: change.b)) {
                report.facts[change.f, default: FactStats()].nonRollout += 1
            }
            let undone = later[Track(key: change.k, fact: change.f)]?.contains {
                $0.a == change.b && $0.b == change.a
                    && (1...7).contains(daysBetween(change.d, $0.d))
            } ?? false
            if undone { report.facts[change.f, default: FactStats()].undoneWithinSeven += 1 }
        }
        return report
    }

    private struct Move: Hashable {
        var day: String
        var fact: ChangeFact
        var a: String
        var b: String
    }

    private struct Track: Hashable {
        var key: String
        var fact: ChangeFact
    }

    private static func daysBetween(_ from: String, _ to: String) -> Int {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let start = formatter.date(from: from), let end = formatter.date(from: to) else {
            return .min
        }
        return Calendar(identifier: .gregorian).dateComponents([.day], from: start, to: end).day
            ?? .min
    }

    /// The process's physical footprint now, as Activity Monitor counts memory.
    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
