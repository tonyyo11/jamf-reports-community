import Foundation

/// Reads cached Platform API compliance snapshots from the workspace's
/// `compliance-rules/` and `compliance-devices/` directories and prepares
/// them for `ComplianceBenchmarksView`.
///
/// This service only reports on what is on disk — it never invokes jamf-cli.
/// Whether the snapshots exist is the collect path's job: `ReportEngine.collect`
/// runs the Platform-only kinds when the profile's auth method is `platform`, and
/// skips the environment-level ones on a tenant-level profile.
///
/// Rows decode through the private `RawRule` and `RawDevice` structs below, field by field.
struct ComplianceBenchmarksService: Sendable {

    /// Everything the view needs to render. `.empty` when the workspace has
    /// no cached compliance data — the view falls back to its locked or
    /// empty state in that case.
    struct Snapshot: Sendable, Equatable {
        let rules: [Rule]
        let devices: [Device]
        let rulesSourceFile: URL?
        let devicesSourceFile: URL?
        let snapshotDate: Date?
        /// Why the newest files could not be read; nil when they were, or when there are none.
        /// A read that did not happen is not "no snapshots yet", whatever rows survived.
        var loadError: PostureReadFailure? = nil
        /// The kinds (`compliance-rules`, `compliance-devices`) that did not read, so a screen
        /// tells a half that could not be read from one that is empty.
        var unreadableKinds: [String] = []

        struct Rule: Sendable, Equatable, Identifiable {
            let rule: String
            let passed: Int
            let failed: Int?
            let unknown: Int
            let devices: Int
            let passRate: String
            var ruleId: String = ""
            /// Benchmark title the row was collected under; empty before 2.8.1.
            var benchmark: String = ""
            /// A rule appears once per benchmark that contains it.
            var id: String { "\(benchmark)|\(ruleId.isEmpty ? rule : ruleId)" }
        }

        struct Device: Sendable, Equatable, Identifiable {
            let device: String
            let deviceId: String
            let rulesPassed: Int
            let rulesFailed: Int?
            let compliance: String
            var benchmark: String = ""
            /// A device appears once per benchmark it was evaluated against.
            var id: String { "\(benchmark)|\(deviceId.isEmpty ? device : deviceId)" }
        }

        var totalRules: Int { rules.count }
        var totalDevices: Int { devices.count }

        /// Benchmark titles in first-seen order; empty for snapshots from before 2.8.1.
        var benchmarks: [String] {
            var seen: Set<String> = []
            return (rules.map(\.benchmark) + devices.map(\.benchmark))
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }

        /// This snapshot limited to one benchmark's rows.
        func filtered(to benchmark: String) -> Snapshot {
            Snapshot(
                rules: rules.filter { $0.benchmark == benchmark },
                devices: devices.filter { $0.benchmark == benchmark },
                rulesSourceFile: rulesSourceFile,
                devicesSourceFile: devicesSourceFile,
                snapshotDate: snapshotDate,
                loadError: loadError,
                unreadableKinds: unreadableKinds
            )
        }

        /// Pass / Fail / Unknown across all rules. "Unknown" covers rules
        /// where the upstream returned no `failed` key — distinct from
        /// `failed == 0`, which means "evaluated and passing". Per-rule
        /// `unknown` counts (explicit unknown devices) are folded into the
        /// total unknown bucket regardless of branch.
        var ruleAggregate: (passed: Int, failed: Int, unknown: Int) {
            var passed = 0
            var failed = 0
            var unknown = 0
            for rule in rules {
                if let f = rule.failed {
                    passed += rule.passed
                    failed += f
                    unknown += rule.unknown
                } else {
                    unknown += rule.passed + rule.unknown
                }
            }
            return (passed, failed, unknown)
        }

        /// False when no device has reported a result for any rule: the pass / fail card says so
        /// and a per-rule list would be every rule with an empty bar.
        var hasRuleResults: Bool {
            let total = ruleAggregate
            return total.passed + total.failed + total.unknown > 0
        }

        /// Devices grouped by whether they have known failures, are fully
        /// passing, or are in an unknown state. Drives the device-table
        /// counter cards.
        var deviceAggregate: (failing: Int, passing: Int, unknown: Int) {
            var failing = 0
            var passing = 0
            var unknown = 0
            for device in devices {
                if let f = device.rulesFailed {
                    if f > 0 { failing += 1 } else { passing += 1 }
                } else {
                    unknown += 1
                }
            }
            return (failing, passing, unknown)
        }

        var cacheSource: CacheSource {
            CacheSource.from(snapshotDate: snapshotDate, kind: "compliance-rules")
        }

        static let empty = Snapshot(
            rules: [],
            devices: [],
            rulesSourceFile: nil,
            devicesSourceFile: nil,
            snapshotDate: nil
        )

        static func failed(_ failure: PostureReadFailure) -> Snapshot {
            Snapshot(rules: [], devices: [], rulesSourceFile: nil, devicesSourceFile: nil,
                     snapshotDate: nil, loadError: failure)
        }
    }

    /// The sentence the error card and the partial-read banner show for `failure`.
    static func text(for failure: PostureReadFailure) -> String {
        switch failure {
        case .configUnreadable:
            L("Couldn't read the latest compliance benchmarks snapshot — config.yaml could not be read, so the data folder is not known (Config Doctor says why).")
        case .folderNotUsed:
            L("Couldn't read the latest compliance benchmarks snapshot — its folder is not used (check jamf_cli.data_dir, and that the folder is not a link).")
        case .damaged(let name):
            L("Couldn't read the latest compliance benchmarks snapshot — \(name) may be corrupt.")
        case .unreadable:
            L("Couldn't read the latest compliance benchmarks snapshot.")
        }
    }

    /// Rules worst first: most failures, a rule with no failure count (unknown) after every
    /// counted one, then by rule name. The screen cuts the list, so the order decides which
    /// rules it shows.
    static func rankedRules(_ rules: [Snapshot.Rule]) -> [Snapshot.Rule] {
        rules.sorted { lhs, rhs in
            if lhs.failed != rhs.failed { return failsMore(lhs.failed, rhs.failed) }
            let byName = lhs.rule.localizedCaseInsensitiveCompare(rhs.rule)
            if byName != .orderedSame { return byName == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    /// Devices worst first: most failed rules, unknown after every counted one, then by name.
    static func rankedDevices(_ devices: [Snapshot.Device]) -> [Snapshot.Device] {
        devices.sorted { lhs, rhs in
            if lhs.rulesFailed != rhs.rulesFailed {
                return failsMore(lhs.rulesFailed, rhs.rulesFailed)
            }
            let byName = lhs.device.localizedCaseInsensitiveCompare(rhs.device)
            if byName != .orderedSame { return byName == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    /// True when `lhs` ranks ahead of `rhs`; nil (unknown) ranks behind every count.
    private static func failsMore(_ lhs: Int?, _ rhs: Int?) -> Bool {
        switch (lhs, rhs) {
        case let (l?, r?): return l > r
        case (_?, nil): return true
        default: return false
        }
    }

    /// Returns the newest compliance snapshot for `profile`. Returns
    /// `.empty` when no compliance data has been collected — that's the
    /// expected state pre-first-collect or on a tenant without Platform
    /// API access. The view renders its locked or empty state.
    static func load(profile: String) -> Snapshot {
        // As the posture screens: a data folder the path rules refuse, a linked kind folder or
        // a file that does not decode is a read that did not happen, not "none collected".
        guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
        switch WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
        case .success(let dir)?: return load(dataDir: dir)
        case .failure(let refusal)?: return .failed(PostureReadFailure(refusal))
        case nil: return .failed(.folderNotUsed)
        }
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    static func load(dataDir dir: URL) -> Snapshot {
        let rulesDir = dir.appendingPathComponent("compliance-rules", isDirectory: true)
        let devicesDir = dir.appendingPathComponent("compliance-devices", isDirectory: true)
        // A kind folder the rules refuse is not read, and the other kind still is: the Overview's
        // failing-rules card needs the rules alone, so a linked devices folder must not blank it.
        let rulesRefused = FileManager.isUnreadableSnapshotFolder(rulesDir)
        let devicesRefused = FileManager.isUnreadableSnapshotFolder(devicesDir)
        var snapshot = load(
            rulesURL: rulesRefused ? nil : FileManager.newestJSONFile(in: rulesDir),
            devicesURL: devicesRefused ? nil : FileManager.newestJSONFile(in: devicesDir))
        if rulesRefused || devicesRefused {
            snapshot.loadError = .folderNotUsed
            snapshot.unreadableKinds += (rulesRefused ? ["compliance-rules"] : [])
                + (devicesRefused ? ["compliance-devices"] : [])
        }
        return snapshot
    }

    /// Test seam. A file that is there and does not decode names itself in `loadError`; rows
    /// that did decode (the other file's) are kept, so the screen shows what it has and says
    /// what it lacks.
    static func load(rulesURL: URL?, devicesURL: URL?) -> Snapshot {
        var damaged: String?
        var unread: [String] = []
        func rows<Row>(_ url: URL?, kind: String, _ decode: (URL) -> [Row]?) -> [Row] {
            guard let url else { return [] }
            guard let decoded = decode(url) else {
                damaged = damaged ?? ConfigSchema.displayText(url.lastPathComponent)
                unread.append(kind)
                return []
            }
            return decoded
        }
        let rules = rows(rulesURL, kind: "compliance-rules", decodeRules(at:))
        let devices = rows(devicesURL, kind: "compliance-devices", decodeDevices(at:))
        // The filename stamp, not the mtime: a sync provider re-stamps mtimes when
        // it downloads, which made an old snapshot read as fresh.
        let dates = [(rulesURL, "compliance-rules"), (devicesURL, "compliance-devices")]
            .compactMap { FileManager.dateOfData(in: $0.0, read: !unread.contains($0.1)) }
        return Snapshot(
            rules: rules,
            devices: devices,
            rulesSourceFile: rulesURL,
            devicesSourceFile: devicesURL,
            snapshotDate: dates.max(),
            loadError: damaged.map { .damaged($0) },
            unreadableKinds: unread
        )
    }

    // MARK: - Internals

    static func decodeRules(at url: URL) -> [Snapshot.Rule]? {
        LenientElement<RawRule>.rows(at: url, logging: .platform, nullIsEmpty: false)
            .map(rules(from:))
    }

    /// The rules in bytes already read; nil when they are not a list of rows.
    static func decodeRules(in data: Data) -> [Snapshot.Rule]? {
        LenientElement<RawRule>.rows(in: data).map { rules(from: $0.rows) }
    }

    private static func rules(from items: [RawRule]) -> [Snapshot.Rule] {
        items.map { raw in
            Snapshot.Rule(
                rule: raw.rule ?? "",
                passed: raw.passed ?? 0,
                failed: raw.failed,
                unknown: raw.unknown ?? 0,
                devices: raw.devices ?? 0,
                passRate: raw.passRate ?? "",
                ruleId: raw.ruleId ?? "",
                benchmark: raw.benchmark ?? ""
            )
        }
    }

    private static func decodeDevices(at url: URL) -> [Snapshot.Device]? {
        guard let items = LenientElement<RawDevice>.rows(
            at: url, logging: .platform, nullIsEmpty: false)
        else {
            return nil
        }
        return items.map { raw in
            Snapshot.Device(
                device: raw.device ?? "",
                deviceId: raw.deviceId ?? "",
                rulesPassed: raw.rulesPassed ?? 0,
                rulesFailed: raw.rulesFailed,
                compliance: raw.compliance ?? "",
                benchmark: raw.benchmark ?? ""
            )
        }
    }

    /// Field by field, so one value of another type (a count as text, a number for a title)
    /// costs that field, not the list.
    private struct RawRule: Decodable {
        let rule: String?
        let passed: Int?
        let failed: Int?
        let unknown: Int?
        let devices: Int?
        let passRate: String?
        let ruleId: String?
        let benchmark: String?

        enum CodingKeys: String, CodingKey {
            case rule, passed, failed, unknown, devices, passRate, ruleId, benchmark
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            rule = c.lenientText(forKey: .rule)
            passed = c.lenientCount(forKey: .passed)
            failed = c.lenientCount(forKey: .failed)
            unknown = c.lenientCount(forKey: .unknown)
            devices = c.lenientCount(forKey: .devices)
            passRate = c.lenientText(forKey: .passRate)
            ruleId = c.lenientText(forKey: .ruleId)
            benchmark = c.lenientText(forKey: .benchmark)
        }
    }

    private struct RawDevice: Decodable {
        let device: String?
        let deviceId: String?
        let rulesPassed: Int?
        let rulesFailed: Int?
        let compliance: String?
        let benchmark: String?

        enum CodingKeys: String, CodingKey {
            case device, deviceId, rulesPassed, rulesFailed, compliance, benchmark
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            device = c.lenientText(forKey: .device)
            deviceId = c.lenientText(forKey: .deviceId)
            rulesPassed = c.lenientCount(forKey: .rulesPassed)
            rulesFailed = c.lenientCount(forKey: .rulesFailed)
            compliance = c.lenientText(forKey: .compliance)
            benchmark = c.lenientText(forKey: .benchmark)
        }
    }
}
