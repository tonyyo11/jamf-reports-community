import Foundation

/// Reads the latest `pro report security --output json` snapshot from the
/// workspace's jamf-cli data directory and prepares it for the
/// `SecurityPostureView`. Decoupled from the SwiftUI view so it stays
/// unit-testable.
///
/// The view consumes a single `Snapshot` value containing both raw counts
/// (for KPI tiles) and the OS-version distribution (for the donut). The
/// `SecurityScore` is computed by `SecurityScoreCalculator` from the workspace's factors and
/// what each measured, which `load` reads with the snapshot.
struct SecurityPostureService: Sendable {

    /// Everything the SecurityPostureView needs from a single security
    /// snapshot. `nil` fields mean "data not present in this snapshot" — the
    /// view should hide the corresponding tile rather than zero it.
    struct Snapshot: Sendable, Equatable {
        let totalDevices: Int
        let fileVaultEncrypted: Int?
        let sipEnabled: Int?
        let firewallEnabled: Int?
        let gatekeeperEnabled: Int?
        let osVersions: [OSVersion]
        let sourceFile: URL?
        let snapshotDate: Date?
        /// Per-kind newest-file dates for the freshness chip row. Single-kind
        /// screen — one `security` entry when a snapshot exists.
        var sourceDates: [String: Date] = [:]
        /// False when the summary carried no `total_devices`; `totalDevices` is then not a count.
        var hasTotal = true
        /// Non-nil only when a snapshot file existed but could not be read/decoded —
        /// a true failure, distinct from `.empty` (no data collected yet).
        var loadError: String? = nil
        /// The counts under the workspace's policy: P0/P1, the score and the tiles' sub-lines.
        var fleetCounts: SecurityFleetCounts = .empty
        var policy: SecurityControlPolicy = .default
        /// What the score counts (`ReportConfig.resolvedScoreFactors`) and what each factor
        /// measured (`SecurityScoreInputs.measures`); empty leaves the score with no data.
        var scoreFactors: [SecurityScoreFactor] = []
        var scoreMeasures: [String: SecurityScoreMeasure] = [:]
        /// `thresholds.stale_device_days` and `stale_basis`, for the check-in factor's label.
        var staleDays: Int?
        var staleBasis: [StaleBasis] = StaleBasis.default
        /// Macs behind a fix for an actively exploited vulnerability, from the cached SOFA
        /// feed; nil when no feed is cached.
        var exposure: ExploitedExposure?

        struct OSVersion: Sendable, Equatable, Identifiable {
            let osVersion: String
            let count: Int
            let pct: Double
            var id: String { osVersion }
        }

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            CacheSource.from(snapshotDate: snapshotDate, kind: "security")
        }

        /// Empty snapshot used when no data file exists for the active profile.
        /// Hides every KPI but renders an explanatory empty state in the view.
        static let empty = Snapshot(
            totalDevices: 0,
            fileVaultEncrypted: nil,
            sipEnabled: nil,
            firewallEnabled: nil,
            gatekeeperEnabled: nil,
            osVersions: [],
            sourceFile: nil,
            snapshotDate: nil
        )

        /// A true read/decode failure (file present but unreadable), distinct from `.empty`.
        static func failed(_ reason: String) -> Snapshot {
            var s = empty
            s.loadError = reason
            return s
        }
    }

    enum LoadError: Error, Equatable {
        case noSnapshot
        case decodeFailed(String)
    }

    /// Returns the newest snapshot for `profile`. Returns `.empty` (not throws)
    /// when no snapshot exists — that's a normal state pre-first-collect and
    /// the view should render a "Run Collect" prompt rather than an error.
    static func load(profile: String) -> Snapshot {
        guard let dir = (try? WorkspacePaths.dataDir(for: profile)) else {
            return .empty
        }
        let securityDir = dir.appendingPathComponent("security", isDirectory: true)
        guard let newest = FileManager.newestJSONFile(in: securityDir) else {
            return .empty
        }
        let policy = SecurityPolicyConfigLoader.load(profile: profile)
        let hardware = HardwareEncryption.index(dataDir: dir, for: policy)
        do {
            var snapshot = try decode(at: newest, policy: policy, hardware: hardware)
            let config = reportConfig(profile: profile)
            let factors = config?.resolvedScoreFactors
                ?? policy.resolvedScoreFactors(agents: [], baselines: [])
            snapshot.scoreFactors = factors
            snapshot.scoreMeasures = SecurityScoreInputs.measures(
                for: factors, fleet: snapshot.fleetCounts,
                sources: SecurityScoreInputs.load(
                    dataDir: dir, factors: factors,
                    staleRule: config?.staleRule ?? StaleRule(days: 30)),
                config: config)
            snapshot.staleDays = config?.thresholds?.resolvedStaleDays ?? 30
            snapshot.staleBasis = config?.thresholds?.resolvedStaleBasis ?? StaleBasis.default
            snapshot.exposure = SOFAScoreFeed.load(dataDir: dir).map { feed in
                ExploitedExposure.compute(snapshot.osVersions.map { ($0.osVersion, $0.count) },
                                          feed: feed, now: Date())
            }
            return snapshot
        } catch let LoadError.decodeFailed(reason) {
            return .failed(L("Couldn't read the latest security snapshot — \(reason)."))
        } catch {
            return .failed(L("Couldn't read the latest security snapshot."))
        }
    }

    /// The line that stands in for the empty state where the workspace has no Macs, which are
    /// all this report counts; nil for every other composition.
    static func mobileOnlyLine(composition: EnvironmentComposition) -> String? {
        composition == .mobileOnly
            ? L("This workspace has no Macs. Posture covers Macs; mobile readings are on Fleet and Devices.")
            : nil
    }

    /// The workspace's decoded config.yaml; nil when absent or unreadable (the score then
    /// counts the native factors).
    private static func reportConfig(profile: String) -> ReportConfig? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        return try? ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
    }

    /// Test seam: load directly from an arbitrary file URL.
    static func load(
        from url: URL, policy: SecurityControlPolicy, hardware: [String: Bool]
    ) throws -> Snapshot {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LoadError.noSnapshot
        }
        return try decode(at: url, policy: policy, hardware: hardware)
    }

    // MARK: - Internals

    private static func decode(
        at url: URL, policy: SecurityControlPolicy, hardware: [String: Bool]
    ) throws -> Snapshot {
        guard let data = BoundedFile.readSnapshotLogged(url) else {
            throw LoadError.decodeFailed(
                L("could not read \(ConfigSchema.displayText(url.lastPathComponent))"))
        }
        guard let items = try? JSONDecoder().decode([SecurityReportItem].self, from: data) else {
            AppLogger.platform.warning(
                "SecurityPostureService: failed to decode security file \(url.lastPathComponent, privacy: .private)"
            )
            throw LoadError.decodeFailed(L("failed to decode \(url.lastPathComponent)"))
        }

        var summary: SecuritySummaryData?
        var osVersions: [Snapshot.OSVersion] = []

        for item in items {
            switch item {
            case .summary(let s):
                summary = s.data
            case .osVersion(let v):
                osVersions.append(.init(
                    osVersion: v.osVersion,
                    count: v.count,
                    pct: parsePct(v.pct)
                ))
            case .device, .unknown:
                continue
            }
        }
        let total = summary?.totalDevices ?? 0
        let fleet = SecurityFleetCounts.build(items: items, hardware: hardware, policy: policy)
            ?? .empty
        // The filename stamp dates the collect; a sync re-stamp moves only the mtime.
        let collected = FileManager.snapshotDate(of: url)
        var sourceDates: [String: Date] = [:]
        if let collected { sourceDates["security"] = collected }
        return Snapshot(
            totalDevices: total,
            fileVaultEncrypted: fleet.onCount(.fileVault, reported: summary?.fileVaultEncrypted),
            sipEnabled: fleet.onCount(.sip, reported: summary?.sipEnabled),
            firewallEnabled: fleet.onCount(.firewall, reported: summary?.firewallEnabled),
            gatekeeperEnabled: fleet.onCount(.gatekeeper, reported: summary?.gatekeeperEnabled),
            osVersions: OSVersionName.merged(osVersions.map {
                .init(version: $0.osVersion, count: $0.count, pct: $0.pct)
            }).map { Snapshot.OSVersion(osVersion: $0.version, count: $0.count, pct: $0.pct) }
                .sorted { $0.osVersion > $1.osVersion },
            sourceFile: url,
            snapshotDate: collected,
            sourceDates: sourceDates,
            hasTotal: summary?.totalDevices != nil,
            fleetCounts: fleet,
            policy: policy
        )
    }

    /// "60%" → 60.0. Best-effort: returns 0 on any parse failure since the
    /// percentage is decorative (the count is the source of truth).
    private static func parsePct(_ raw: String) -> Double {
        let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: "% "))
        return Double(stripped) ?? 0
    }
}
