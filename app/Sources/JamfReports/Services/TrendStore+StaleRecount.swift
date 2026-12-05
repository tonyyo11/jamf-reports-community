import CryptoKit
import Foundation
import Synchronization

/// Every day's stale counts under today's `thresholds.stale_device_days` and `stale_basis`, so
/// a changed rule reaches past days instead of stepping the series. A day's own `staleAges`
/// answer any threshold on its basis; a day on another basis is measured again from its own
/// `device-compliance` snapshot when one is kept, else it keeps what it recorded, and a
/// recorded rule that differs is a definition change. A day written before 2.13 records no
/// rule: it counts as measured under the first rule a later day records (the rule in force at
/// the upgrade), so the upgrade alone moves no history.
extension TrendStore {
    /// The rule a summary's stale count is read under: the workspace's, on Jamf School the
    /// threshold alone, since School counts the last check-in only.
    nonisolated static func staleRule(for config: ReportConfig?, profile: String) -> StaleRule {
        let rule = config?.staleRule ?? StaleRule(days: 30)
        let school = ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
        return school ? StaleRule(days: rule.days) : rule
    }

    /// `resolvingStale(_:rule:dataDir:)` for `profile`, with its config and data folder. A
    /// config.yaml that is there but does not load leaves every day as recorded: its rule is
    /// unknown, and the defaults would recount history under a rule nobody set.
    nonisolated static func resolvingStale(
        _ summaries: [DailySummary], profile: String
    ) -> [DailySummary] {
        guard summaries.contains(where: { $0.staleCount != nil || $0.mobile?.stale != nil }),
              let workspace = ProfileService.workspaceURL(for: profile) else { return summaries }
        let file = workspace.appendingPathComponent("config.yaml")
        let config: ReportConfig?
        do {
            config = try ConfigLoader.load(from: file)
        } catch {
            guard !FileManager.default.fileExists(atPath: file.path) else { return summaries }
            config = nil
        }
        return resolvingStale(
            summaries, rule: staleRule(for: config, profile: profile),
            dataDir: WorkspacePaths.dataDirOrLog(for: profile, category: .report),
            computersMaxAgeHours: config?.jamfCli?.resolvedMaxCacheAgeHours ?? 168)
    }

    /// `summaries` with each stale count under `rule`, where the day can be counted again. On
    /// the main thread only ages already measured are used, so a screen never waits on a
    /// snapshot; the loads off it measure the rest.
    nonisolated static func resolvingStale(
        _ summaries: [DailySummary], rule: StaleRule, dataDir: URL?,
        computersMaxAgeHours: Int = 168, budget: TimeInterval? = nil
    ) -> [DailySummary] {
        let upgradeRule = summaries.sorted { $0.date < $1.date }
            .first { $0.staleRule != nil }?.staleRule?.rule
        // Nothing records a rule yet: every day was counted under the rule in force.
        let recorded: (DailySummary) -> StaleRule? = { $0.staleRule?.rule ?? upgradeRule ?? rule }
        let needSnapshot = Set(summaries.filter {
            $0.staleCount != nil && recorded($0) != rule && !sameBasis($0, rule)
        }.map(\.date))
        let budget = budget ?? (Thread.isMainThread ? 0 : staleMeasureBudget)
        let measured = dataDir.map {
            snapshotStaleAges(
                days: needSnapshot, rule: rule, dataDir: $0, budget: budget,
                computersMaxAgeHours: computersMaxAgeHours)
        } ?? [:]
        return summaries.map { summary in
            var resolved = summary
            if recorded(summary) != rule, summary.staleCount != nil {
                let ages = sameBasis(summary, rule) ? nil : measured[summary.date]
                if sameBasis(summary, rule) || ages != nil,
                   let recounted = summary.recountingStale(under: rule, ages: ages) {
                    resolved = recounted
                } else if let upgradeRule {
                    // Not counted again: it shows as counted under another rule.
                    resolved = summary.assumingStaleRule(upgradeRule)
                }
            }
            return resolved.recountingMobileStale(atDays: rule.days) ?? resolved
        }
    }

    /// True when the day's own ages are on `rule`'s basis.
    private nonisolated static func sameBasis(_ summary: DailySummary, _ rule: StaleRule) -> Bool {
        summary.staleAges != nil && summary.staleRule?.rule?.basis == rule.basis
    }

    /// The longest one load spends measuring days again; the rest wait for the next load,
    /// keeping what they recorded meanwhile.
    nonisolated static let staleMeasureBudget: TimeInterval = 10

    /// The Macs by stale age under `rule` for each of `days`, from the newest
    /// `device-compliance` snapshot stamped that local day, judged as of its stamp. A rule that
    /// counts the inventory or contact date also needs a `computers` snapshot no older than
    /// `jamf_cli.max_cache_age_hours` before it (what the summary writer would have read; 0 or
    /// less is no limit); without one the day is left out, never measured on the check-in
    /// alone. Each pair of files is measured once per Mac (`StaleAgesStore`).
    nonisolated static func snapshotStaleAges(
        days: Set<String>, rule: StaleRule, dataDir: URL,
        budget: TimeInterval = staleMeasureBudget, computersMaxAgeHours: Int = 168
    ) -> [String: StaleAgeCounts] {
        guard !days.isEmpty else { return [:] }
        var newestFirstByDay: [String: [(url: URL, date: Date)]] = [:]
        for snapshot in datedSnapshots(of: "device-compliance", in: dataDir).reversed() {
            let day = SummaryJSONParser.dateFormatter.string(from: snapshot.date)
            if days.contains(day) { newestFirstByDay[day, default: []].append(snapshot) }
        }
        guard !newestFirstByDay.isEmpty else { return [:] }
        let computers = rule.needsComputers ? datedSnapshots(of: "computers", in: dataDir) : []
        let store = StaleAgesStore(dataDir: dataDir)
        store.keepOnly(snapshotNames: Set(
            datedSnapshots(of: "device-compliance", in: dataDir).map(\.url.lastPathComponent)))
        let started = Date()
        var measured: [String: StaleAgeCounts] = [:]
        // Newest days first, so a load that runs out of time has the recent history.
        for day in newestFirstByDay.keys.sorted(by: >) {
            for snapshot in newestFirstByDay[day] ?? [] {
                let computersFile = rule.needsComputers
                    ? computers.last { $0.date <= snapshot.date
                        && (computersMaxAgeHours <= 0
                            || snapshot.date.timeIntervalSince($0.date)
                                <= Double(computersMaxAgeHours) * 3_600) }
                    : nil
                if rule.needsComputers, computersFile == nil { break }
                let key = StaleAgesStore.key(
                    snapshot.url, computers: computersFile?.url, basis: rule.basis)
                let ages: StaleAgeCounts?
                if let hit = store.entry(key) {
                    ages = hit
                } else {
                    guard Date().timeIntervalSince(started) < budget else { break }
                    ages = measure(snapshot, computers: computersFile?.url, rule: rule, dataDir: dataDir)
                    store.record(key, ages)
                }
                if let ages {
                    measured[day] = ages
                    break
                }
            }
        }
        store.save()
        return measured
    }

    private nonisolated static func measure(
        _ snapshot: (url: URL, date: Date), computers: URL?, rule: StaleRule, dataDir: URL
    ) -> StaleAgeCounts? {
        guard let data = BoundedFile.readLogged(snapshot.url, inside: dataDir, category: .report),
              let rows = try? JSONDecoder().decode([DeviceComplianceRow].self, from: data)
        else { return nil }
        var index: ComputerDateIndex?
        if let computers {
            index = BoundedFile.readLogged(computers, inside: dataDir, category: .report)
                .flatMap(ComputerDateIndex.init(snapshot:))
            guard index != nil else { return nil }
        }
        return StaleAgeCounts.measure(rows, rule: rule, computers: index, now: snapshot.date).ages
    }
}

/// This Mac's memory of each snapshot's ages, in Application Support (never the workspace,
/// which other Macs may share), one file per data folder. A snapshot never changes once
/// written, so an entry keyed by its name and size stays right; `nil` records a file that
/// could not be used, which is not retried. Counts only, never a device.
private final class StaleAgesStore: @unchecked Sendable {
    private static let memory = Mutex<[String: [String: StaleAgeCounts?]]>([:])
    private let file: URL
    private var entries: [String: StaleAgeCounts?]
    private var changed = false

    init(dataDir: URL) {
        let path = dataDir.resolvingSymlinksInPath().standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }
        let file = AppSupport.directory().appendingPathComponent("stale-ages", isDirectory: true)
            .appendingPathComponent(digest.joined() + ".json")
        self.file = file
        if let held = Self.memory.withLock({ $0[file.path] }) {
            entries = held
        } else {
            entries = (try? BoundedFile.read(
                file, limit: BoundedFile.deviceDetailLimit, followSymlinks: false))
                .flatMap { try? JSONDecoder().decode([String: StaleAgeCounts?].self, from: $0) }
                ?? [:]
        }
    }

    static func key(_ snapshot: URL, computers: URL?, basis: [StaleBasis]) -> String {
        func part(_ url: URL?) -> String {
            guard let url else { return "" }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            return "\(url.lastPathComponent):\(size)"
        }
        return [part(snapshot), part(computers), basis.map(\.rawValue).joined(separator: ",")]
            .joined(separator: "|")
    }

    func entry(_ key: String) -> StaleAgeCounts?? { entries[key] }

    /// Forgets the entries of snapshots that are gone (retention moved them), so the file
    /// holds at most one entry per kept snapshot and basis.
    func keepOnly(snapshotNames names: Set<String>) {
        let kept = entries.filter { key, _ in
            names.contains(String(key.prefix { $0 != ":" }))
        }
        if kept.count != entries.count {
            entries = kept
            changed = true
        }
    }

    func record(_ key: String, _ ages: StaleAgeCounts?) {
        entries[key] = .some(ages)
        changed = true
    }

    /// Writes what this load measured; a failed write only costs measuring again.
    func save() {
        Self.memory.withLock { $0[file.path] = entries }
        guard changed, let data = try? JSONEncoder().encode(entries) else { return }
        do {
            try AutomationStateFile.write(data, to: file)
        } catch {
            AppLogger.report.notice("stale ages not kept on this Mac: \(error.localizedDescription)")
        }
    }
}
