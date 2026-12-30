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
        var loadError: PostureReadFailure? = nil
        /// The counts under the workspace's policy: P0/P1, the score and the tiles' sub-lines.
        var fleetCounts: SecurityFleetCounts = .empty
        /// Every Mac's counts, for P0 and P1 (a product's own counts); nil unless the scope
        /// recounted the shares over the kept Macs, when `fleetCounts` is not them.
        var wholeFleetCounts: SecurityFleetCounts?
        /// Every Mac the scope counts, the agent factor's denominator (a product's own count
        /// covers them all); nil with the switch off, where the fleet's own total is that.
        var wholeFleetMacs: Int?
        /// What the scope left out of the shares, and which figures stay whole fleet (P0 and P1,
        /// and the shares themselves when the rows could not recount them); nil with the switch
        /// off.
        var scopeNote: FleetScopeNote?
        /// What P0 and P1 count.
        var actionCounts: SecurityFleetCounts { wholeFleetCounts ?? fleetCounts }
        var policy: SecurityControlPolicy = .default
        /// What the score counts (`ReportConfig.resolvedScoreFactors`) and what each factor
        /// measured (`SecurityScoreInputs.measures`); empty leaves the score with no data.
        var scoreFactors: [SecurityScoreFactor] = []
        var scoreMeasures: [String: SecurityScoreMeasure] = [:]
        /// The names config.yaml lists, which number the factors' look-alike names.
        var configured = ConfiguredNames()
        /// `thresholds.stale_device_days` and the basis the factor counted under (`stale_basis`,
        /// or the check-in alone without a `computers` snapshot), for the check-in factor's label.
        var staleDays: Int?
        var staleBasis: [StaleBasis] = StaleBasis.default
        /// Macs behind a fix for an actively exploited vulnerability, from the cached SOFA
        /// feed; nil when no feed is cached.
        var exposure: ExploitedExposure?
        /// A SOFA feed is cached and could not be read, which is not "none cached".
        var exposureUnreadable = false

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
        static func failed(_ failure: PostureReadFailure) -> Snapshot {
            var s = empty
            s.loadError = failure
            return s
        }
    }

    enum LoadError: Error, Equatable {
        case noSnapshot
        case decodeFailed(String)
    }

    /// The sentence the error card shows for `failure`.
    static func text(for failure: PostureReadFailure) -> String {
        switch failure {
        case .configUnreadable:
            L("Couldn't read the latest security snapshot — config.yaml could not be read, so the data folder is not known (Config Doctor says why).")
        case .folderNotUsed:
            L("Couldn't read the latest security snapshot — its folder is not used (check jamf_cli.data_dir, and that the folder is not a link).")
        case .damaged(let reason):
            L("Couldn't read the latest security snapshot — \(reason).")
        case .unreadable:
            L("Couldn't read the latest security snapshot.")
        }
    }

    /// Returns the newest snapshot for `profile`. Returns `.empty` (not throws)
    /// when no snapshot exists — that's a normal state pre-first-collect and
    /// the view should render a "Run Collect" prompt rather than an error.
    /// `scope` counts the shares and the score over the kept Macs where the `security` rows can
    /// recount them, as the daily summary does.
    static func load(profile: String, scope: FleetScope = .whole) -> Snapshot {
        // A profile with no workspace has collected nothing; a data folder the path rules
        // refuse, a linked kind folder or a newest entry that is not a regular file is a read
        // that did not happen, which the screen says (class 16).
        guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
        let dir: URL
        switch WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
        case .success(let folder)?: dir = folder
        case .failure(let refusal)?: return .failed(PostureReadFailure(refusal))
        case nil: return .failed(.folderNotUsed)
        }
        let securityDir = dir.appendingPathComponent("security", isDirectory: true)
        if FileManager.isUnreadableSnapshotFolder(securityDir) {
            return .failed(.folderNotUsed)
        }
        guard let newest = FileManager.newestJSONFile(in: securityDir) else {
            return .empty
        }
        let policy = SecurityPolicyConfigLoader.load(profile: profile)
        let hardware = HardwareEncryption.index(dataDir: dir, for: policy)
        do {
            let items = try read(at: newest)
            let run = SummaryScopeRun.screen(
                scope: scope, dataDir: dir, securityTotal: summaryTotal(items))
            var snapshot = build(
                items: items, at: newest, policy: policy, hardware: hardware, run: run,
                scope: scope)
            let config = reportConfig(profile: profile)
            let factors = config?.resolvedScoreFactors
                ?? policy.resolvedScoreFactors(agents: [], baselines: [])
            snapshot.scoreFactors = factors
            snapshot.configured = ConfiguredNames(config: config)
            var feedUnreadable = false
            let feed = SOFAScoreFeed.load(
                dataDir: dir, recording: false, onUnreadable: { feedUnreadable = true })
            snapshot.exposureUnreadable = feedUnreadable
            // The version chart leaves Jamf's unmeasured rows out; no Mac in them is judged.
            let unmeasured = items.reduce(0) { total, item in
                guard case .osVersion(let row) = item,
                      !OSVersionName.isMeasured(row.osVersion) else { return total }
                return total + row.count
            }
            snapshot.exposure = feed.map {
                ExploitedExposure.compute(
                    snapshot.osVersions.map { ($0.osVersion, $0.count) }, feed: $0, now: Date(),
                    unmeasured: unmeasured)
            }
            if var note = snapshot.scopeNote {
                note.wholeFleetFigures = namedWholeFleetFigures(
                    note.wholeFleetFigures, snapshot: snapshot, factors: factors)
                snapshot.scopeNote = note
            }
            // One read of the `computers` dates for the share and the label beside it.
            let staleRule = config?.staleRule ?? StaleRule(days: 30)
            let dates = SecurityScoreInputs.computerDates(for: staleRule, dataDir: dir)
            snapshot.scoreMeasures = measures(
                for: factors, snapshot: snapshot, scope: scope, dataDir: dir, config: config,
                computerDates: dates)
            snapshot.staleDays = config?.thresholds?.resolvedStaleDays ?? 30
            snapshot.staleBasis = staleRule.applied(computers: dates).basis
            return snapshot
        } catch let LoadError.decodeFailed(reason) {
            return .failed(.damaged(reason))
        } catch {
            return .failed(.unreadable)
        }
    }

    /// The whole-fleet figures the note names for what the screen draws. With no kept Mac the
    /// empty state draws the Action Items card alone (`keepsActionItemsWithNoKeptMac`), so it
    /// names that card and nothing hidden; any other state names `wholeFleetFigures`.
    private static func namedWholeFleetFigures(
        _ named: [String], snapshot: Snapshot, factors: [SecurityScoreFactor]
    ) -> [String] {
        if snapshot.hasTotal, snapshot.totalDevices == 0 {
            return keepsActionItemsWithNoKeptMac(snapshot) ? [L("Action Items")] : []
        }
        return wholeFleetFigures(
            named, factors: factors, hasVersions: !snapshot.osVersions.isEmpty,
            hasExposure: snapshot.exposure != nil)
    }

    /// Whether the empty state also draws Action Items. With every Mac left out nothing is kept,
    /// but P0 and P1 are a product's own counts over every Mac, so they still stand.
    static func keepsActionItemsWithNoKeptMac(_ snapshot: Snapshot) -> Bool {
        allMacsLeftOutLine(snapshot.scopeNote) != nil && snapshot.wholeFleetCounts != nil
    }

    /// The figures the screen shows that count every Mac whatever the switch says: the note's own
    /// (Action Items, Agent coverage), the version distribution and exploited-vulnerability cards
    /// (the `os_version` rows are an aggregate) and the score's patch and benchmark factors.
    /// Each once, in that order.
    static func wholeFleetFigures(
        _ named: [String], factors: [SecurityScoreFactor], hasVersions: Bool,
        hasExposure: Bool = false
    ) -> [String] {
        let kinds = Set(factors.map(\.kind))
        let more = (hasVersions ? [L("macOS Version Distribution")] : [])
            + (hasExposure ? [L("Actively Exploited Vulnerabilities")] : [])
            + (kinds.contains(.patchCompliance) ? [L("Patch compliance")] : [])
            + (kinds.contains(.mscp) ? [L("Compliance benchmark")] : [])
        return named + more.filter { !named.contains($0) }
    }

    /// What `factors` measured, the one read behind the Security Posture score and the Scoring
    /// tab. The shares count the kept Macs; the agent factor, a product's own count, stays on
    /// the whole fleet, and the score reads the kept Macs' rows only when the shares do.
    /// `computerDates` is the caller's read (`SecurityScoreInputs.computerDates(for:dataDir:)`).
    static func measures(
        for factors: [SecurityScoreFactor], snapshot: Snapshot, scope: FleetScope, dataDir: URL,
        config: ReportConfig?, computerDates: ComputerDateIndex?
    ) -> [String: SecurityScoreMeasure] {
        let recounted = snapshot.wholeFleetCounts != nil
        let sources = SecurityScoreInputs.load(
            dataDir: dataDir, factors: factors, computerDates: computerDates,
            scope: recounted ? scope : .whole,
            keys: recounted ? SummaryScopeRun.keys(scope: scope, dataDir: dataDir) : nil,
            recording: false)
        func measured(
            _ factors: [SecurityScoreFactor], asOf: Date
        ) -> [String: SecurityScoreMeasure] {
            SecurityScoreInputs.measures(
                for: factors, fleet: snapshot.fleetCounts, wholeFleet: snapshot.wholeFleetCounts,
                wholeFleetMacs: snapshot.wholeFleetMacs, sources: sources, config: config,
                now: asOf)
        }
        // "Checked in" reads contact and staleness, counted to the newer Mac file's day; the
        // other factors stay on today.
        let checkedIn = factors.filter { $0.kind == .checkedIn }
        return measured(factors, asOf: Date())
            .merging(measured(checkedIn, asOf: collectDate(dataDir))) { $1 }
    }

    /// The newer day of the newest `computers` and `device-compliance` snapshots, never past
    /// now: a stamp carries no zone and can read ahead. With neither dated, now.
    private static func collectDate(_ dataDir: URL) -> Date {
        // A date only, so the shared picker without its read.
        let dated = ["computers", "device-compliance"]
            .compactMap { SnapshotKindRow(name: $0, nullIsEmpty: false).newestFile(in: dataDir) }
            .compactMap { FileManager.snapshotDate(of: $0) }
        let now = Date()
        return min(dated.max() ?? now, now)
    }

    /// The line that stands in for the empty state where the workspace has no Macs, which are
    /// all this report counts; nil for every other composition.
    static func mobileOnlyLine(composition: EnvironmentComposition) -> String? {
        composition == .mobileOnly
            ? L("This workspace has no Macs. Posture covers Macs; mobile readings are on Fleet and Devices.")
            : nil
    }

    /// The line that stands in for the empty state when the scope left every Mac out: the Macs
    /// are there and none is counted, so the screen must not ask for a collect (Decision 6). Called
    /// only for a snapshot with a total of zero; nil when no Mac was left out.
    static func allMacsLeftOutLine(_ note: FleetScopeNote?) -> String? {
        EnvironmentComposition.hasMacs(kept: 0, leftOut: note?.macsLeftOut)
            ? L("No Macs counted: every Mac is unmanaged and left out") : nil
    }

    /// The workspace's decoded config.yaml; nil when absent or unreadable (the score then
    /// counts the native factors).
    private static func reportConfig(profile: String) -> ReportConfig? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        return ConfigLoader.loadBestEffort(
            from: workspace.appendingPathComponent("config.yaml"),
            defaultsEffect: "the security score counts the built-in factors only")
    }

    /// Test seam: load directly from an arbitrary file URL.
    static func load(
        from url: URL, policy: SecurityControlPolicy, hardware: [String: Bool]
    ) throws -> Snapshot {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LoadError.noSnapshot
        }
        return build(items: try read(at: url), at: url, policy: policy, hardware: hardware)
    }

    // MARK: - Internals

    private static func read(at url: URL) throws -> [SecurityReportItem] {
        guard let data = BoundedFile.readSnapshotLogged(url) else {
            throw LoadError.decodeFailed(
                L("could not read \(ConfigSchema.displayText(url.lastPathComponent))"))
        }
        guard let items = try? JSONDecoder().decode(
            [SecurityReportItem].self, from: data.nullAsEmptyList) else {
            AppLogger.platform.warning(
                "SecurityPostureService: failed to decode security file \(url.lastPathComponent, privacy: .private)"
            )
            let name = ConfigSchema.displayText(url.lastPathComponent)
            throw LoadError.decodeFailed(L("failed to decode \(name)"))
        }
        return items
    }

    private static func summaryTotal(_ items: [SecurityReportItem]) -> Int? {
        for case .summary(let section) in items { return section.data.totalDevices }
        return nil
    }

    private static func build(
        items: [SecurityReportItem], at url: URL, policy: SecurityControlPolicy,
        hardware: [String: Bool], run: SummaryScopeRun? = nil, scope: FleetScope = .whole
    ) -> Snapshot {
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
        // The kept Macs' counts where the rows recount them (Decision 4), as the summary writer
        // takes them: `securityBasis` is the one function that picks the base.
        let basis = run.flatMap {
            ReportEngine.securityBasis(items: items, run: $0, hardware: hardware, policy: policy)
        }
        let fleet = basis?.shares
            ?? SecurityFleetCounts.build(items: items, hardware: hardware, policy: policy)
            ?? .empty
        // The filename stamp dates the collect; a sync re-stamp moves only the mtime.
        let collected = FileManager.snapshotDate(of: url)
        var sourceDates: [String: Date] = [:]
        if let collected { sourceDates["security"] = collected }
        return Snapshot(
            totalDevices: basis?.total ?? summary?.totalDevices ?? 0,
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
            wholeFleetCounts: basis?.recounted == true ? basis?.whole : nil,
            wholeFleetMacs: run?.macsScoped == true ? run?.wholeMacs : nil,
            scopeNote: scopeNote(run: run, basis: basis, scope: scope, items: items),
            policy: policy
        )
    }

    /// The footnote under the header: the Macs left out, and the figures that count every Mac.
    private static func scopeNote(
        run: SummaryScopeRun?, basis: ReportEngine.SecurityBasis?, scope: FleetScope,
        items: [SecurityReportItem]
    ) -> FleetScopeNote? {
        guard var run else { return scope.unreadableNote }
        // The shares are whole fleet when the rows could not recount them, as the summary marks.
        run.securityWholeFleet = basis?.recounted != true
        run.securityUnmatchedMacs = ReportEngine.unmatchedSecurityMacs(
            run: run, items: items, recounted: basis?.recounted == true)
        return FleetScopeNote(run: run, wholeFleet: [L("Action Items"), L("Agent coverage")])
    }

    /// "60%" → 60.0. Best-effort: returns 0 on any parse failure since the
    /// percentage is decorative (the count is the source of truth).
    private static func parsePct(_ raw: String) -> Double {
        let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: "% "))
        return Double(stripped) ?? 0
    }
}
