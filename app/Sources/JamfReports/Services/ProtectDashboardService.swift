import Foundation

/// Reads Jamf Protect snapshots from the workspace's jamf-cli data directory
/// and aggregates them for the `ProtectView`. Handles cases where tenants
/// don't run Protect by gracefully returning empty state when no data exists.
struct ProtectDashboardService: Sendable {

    /// Everything the ProtectView needs from all protect snapshots combined.
    /// `isDetected` is true when at least one of the four protect data types
    /// was successfully loaded from disk.
    struct Snapshot: Sendable, Equatable {
        let isDetected: Bool
        let overviewItems: [ProtectOverviewItem]
        let alerts: [ProtectAlertRow]
        let computers: [ProtectComputerRow]
        let plans: [ProtectPlanRow]

        // Derived aggregates
        let totalComputers: Int
        let webProtectionActiveCount: Int
        let fullDiskAccessCount: Int
        let connectedCount: Int
        let highAlerts: Int
        let mediumAlerts: Int
        let lowAlerts: Int
        /// Protect's SEVERITY enum has no Critical; Informational is its lowest tier.
        let informationalAlerts: Int

        let sourceFile: URL?
        let snapshotDate: Date?
        /// Per-kind newest-file dates for the freshness chip row. Keys are the
        /// on-disk kind names (`protect-overview`, `protect-alerts`,
        /// `protect-computers`, `protect-plans`); a kind
        /// absent from disk is absent from the map.
        var sourceDates: [String: Date] = [:]
        /// Kinds whose newest file exists but could not be read or decoded (a planted link or
        /// pipe, an oversize file, bad JSON); never shown as "not detected" or as zero rows.
        var unreadableKinds: [String] = []
        /// Set when the data folder itself is not read: one the path rules refuse. Not the same
        /// fact as "no Protect data yet", which leaves this nil. A kind folder that is a link
        /// and a file that does not read or decode are `unreadableKinds`.
        var loadError: PostureReadFailure?
        /// Signatures, agent and connection currency (`ProtectAgentHealth`); nil with no computers.
        var agentHealth: ProtectAgentHealth?
        /// Sets no plan uses (`ProtectSetAttachment`); nil until a load reads them.
        var setAttachment: ProtectSetAttachment?

        /// Alerts that are not Resolved or AutoResolved; the severity counts are over these.
        var openAlertCount: Int { alerts.filter(\.isOpen).count }

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            CacheSource.from(snapshotDate: snapshotDate, kind: "protect-computers")
        }

        /// Empty state for when no protect data exists.
        static let empty = Snapshot(
            isDetected: false,
            overviewItems: [],
            alerts: [],
            computers: [],
            plans: [],
            totalComputers: 0,
            webProtectionActiveCount: 0,
            fullDiskAccessCount: 0,
            connectedCount: 0,
            highAlerts: 0,
            mediumAlerts: 0,
            lowAlerts: 0,
            informationalAlerts: 0,
            sourceFile: nil,
            snapshotDate: nil
        )

        static func failed(_ failure: PostureReadFailure) -> Snapshot {
            var snapshot = Snapshot.empty
            snapshot.loadError = failure
            return snapshot
        }

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            // Loose equality: compare aggregates and metadata, not full arrays
            lhs.isDetected == rhs.isDetected &&
            lhs.totalComputers == rhs.totalComputers &&
            lhs.webProtectionActiveCount == rhs.webProtectionActiveCount &&
            lhs.fullDiskAccessCount == rhs.fullDiskAccessCount &&
            lhs.connectedCount == rhs.connectedCount &&
            lhs.highAlerts == rhs.highAlerts &&
            lhs.mediumAlerts == rhs.mediumAlerts &&
            lhs.lowAlerts == rhs.lowAlerts &&
            lhs.informationalAlerts == rhs.informationalAlerts &&
            lhs.plans.count == rhs.plans.count &&
            lhs.sourceFile == rhs.sourceFile &&
            lhs.snapshotDate == rhs.snapshotDate &&
            lhs.sourceDates == rhs.sourceDates &&
            lhs.unreadableKinds == rhs.unreadableKinds &&
            lhs.loadError == rhs.loadError &&
            lhs.agentHealth == rhs.agentHealth &&
            lhs.setAttachment == rhs.setAttachment
        }
    }

    /// The sentence the error card and the partial-read banner show for `failure`.
    static func text(for failure: PostureReadFailure) -> String {
        switch failure {
        case .configUnreadable:
            L("Couldn't read the latest Jamf Protect snapshot — config.yaml could not be read, so the data folder is not known (Config Doctor says why).")
        case .folderNotUsed:
            L("Couldn't read the latest Jamf Protect snapshot — its folder is not used (check jamf_cli.data_dir, and that the folder is not a link).")
        case .damaged, .unreadable:
            // A file that does not read is `unreadableKinds`, which names its kind.
            L("Couldn't read the latest Jamf Protect snapshot.")
        }
    }

    /// Main load entry point — loads all protect data for the given profile. A data folder the
    /// path rules refuse is a read that did not happen, so it comes back in `loadError`, not as
    /// `.empty` ("Jamf Protect is not connected").
    static func load(profile: String) -> Snapshot {
        guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
        switch WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
        case .success(let dir)?: return load(dataDir: dir)
        case .failure(let refusal)?: return .failed(PostureReadFailure(refusal))
        case nil: return .failed(.folderNotUsed)
        }
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    static func load(dataDir dir: URL) -> Snapshot {
        let overviewURL = FileManager.newestJSONFile(in: dir.appendingPathComponent("protect-overview", isDirectory: true))
        let alertsURL = FileManager.newestJSONFile(in: dir.appendingPathComponent("protect-alerts", isDirectory: true))
        let computersURL = FileManager.newestJSONFile(in: dir.appendingPathComponent("protect-computers", isDirectory: true))
        let plansURL = FileManager.newestJSONFile(in: dir.appendingPathComponent("protect-plans", isDirectory: true))

        var snapshot = load(overviewURL: overviewURL, alertsURL: alertsURL,
                            computersURL: computersURL, plansURL: plansURL)
        // The baselines the agent findings compare with, measured against the same computers file.
        if let result = ProtectAgentHealthLoader.load(
            dataDir: dir, computers: snapshot.computers, computersFile: computersURL) {
            snapshot.agentHealth = result.health
            snapshot.unreadableKinds += result.unreadableKinds
        }
        snapshot.setAttachment = ProtectSetAttachment.load(dataDir: dir)
        // The picker drops a link at the newest stamp, which would read as "not detected".
        for kind in ["protect-overview", "protect-alerts", "protect-computers", "protect-plans"]
        where !snapshot.unreadableKinds.contains(kind)
            && ServerHealth.newestIsPlanted(dataDir: dir, kind: kind) {
            snapshot.unreadableKinds.append(kind)
        }
        for kind in [ReportEngine.protectSignatureVersionsKind, ReportEngine.protectInstallerKind] {
            // Not a file the agent loader refused as planted: the caption dates a file that was read.
            guard !ServerHealth.newestIsPlanted(dataDir: dir, kind: kind),
                  let url = FileManager.newestJSONFile(in: dir.appendingPathComponent(kind)),
                  let date = FileManager.snapshotDate(of: url) else { continue }
            snapshot.sourceDates[kind] = date
        }
        return snapshot
    }

    /// Test seam: load directly from specific URLs. Returns `.empty` when all URLs are nil.
    /// `plansURL` defaults to nil so pre-plans callers/tests keep compiling.
    static func load(overviewURL: URL?, alertsURL: URL?, computersURL: URL?,
                     plansURL: URL? = nil) -> Snapshot {
        guard overviewURL != nil || alertsURL != nil || computersURL != nil || plansURL != nil else {
            return .empty
        }

        // Track whether each file decoded successfully (even to an empty
        // array). A readable empty file is "detected" so the view renders
        // its sections instead of the empty state.
        var readSomething = false
        var unreadable: [String] = []
        func track(_ kind: String, _ url: URL?, _ read: (inout Bool) -> Void) {
            var read1 = false
            read(&read1)
            if read1 {
                readSomething = true
            } else if let url, FileManager.default.fileExists(atPath: url.path) {
                unreadable.append(kind)
            }
        }
        var overview: [ProtectOverviewItem] = []
        var alerts: [ProtectAlertRow] = []
        var computers: [ProtectComputerRow] = []
        var plans: [ProtectPlanRow] = []
        track("protect-overview", overviewURL) { overview = loadOverview(from: overviewURL, success: &$0) }
        track("protect-alerts", alertsURL) { alerts = loadAlerts(from: alertsURL, success: &$0) }
        track("protect-computers", computersURL) {
            computers = loadComputers(from: computersURL, success: &$0)
        }
        track("protect-plans", plansURL) { plans = loadPlans(from: plansURL, success: &$0) }

        let hasData = readSomething

        // Find the newest source file across all loaded data, by the date its name carries: a
        // sync re-stamp moves a file's modified time, not the collect it holds.
        let allURLs = [overviewURL, alertsURL, computersURL, plansURL].compactMap { $0 }
        let sourceFile = allURLs.max { FileManager.isOlderSnapshot($0, than: $1) }
        let snapshotDate = sourceFile.flatMap { FileManager.snapshotDate(of: $0) }

        // Compute aggregates
        let totalComputers = computers.count
        let webProtectionActiveCount = computers.filter { $0.webProtectionActive == true }.count
        let fullDiskAccessCount = computers.filter { $0.fullDiskAccess == true }.count
        let connectedCount = computers.filter { isConnected($0.connectionStatus) }.count

        let (high, medium, low, informational) = alertSeverityCounts(alerts)

        // Per-kind freshness for the chip row, based on file presence — honest
        // even when a kind's own decode failed (see PatchStatusService).
        var sourceDates: [String: Date] = [:]
        for (kind, url) in [
            ("protect-overview", overviewURL), ("protect-alerts", alertsURL),
            ("protect-computers", computersURL), ("protect-plans", plansURL),
        ] {
            guard let url, FileManager.default.fileExists(atPath: url.path),
                  let d = FileManager.snapshotDate(of: url) else { continue }
            sourceDates[kind] = d
        }

        return Snapshot(
            isDetected: hasData,
            overviewItems: overview,
            alerts: alerts,
            computers: computers,
            plans: plans,
            totalComputers: totalComputers,
            webProtectionActiveCount: webProtectionActiveCount,
            fullDiskAccessCount: fullDiskAccessCount,
            connectedCount: connectedCount,
            highAlerts: high,
            mediumAlerts: medium,
            lowAlerts: low,
            informationalAlerts: informational,
            sourceFile: sourceFile,
            snapshotDate: snapshotDate,
            sourceDates: sourceDates,
            unreadableKinds: unreadable
        )
    }

    // MARK: - Internals

    private static func loadOverview(
        from url: URL?, success: inout Bool
    ) -> [ProtectOverviewItem] {
        guard let url, let data = BoundedFile.readSnapshotLogged(url),
              let decoded = try? JSONDecoder().decode(
                  [ProtectOverviewItem].self, from: data.nullAsEmptyList)
        else { return [] }
        success = true
        return decoded
    }

    private static func loadAlerts(
        from url: URL?, success: inout Bool
    ) -> [ProtectAlertRow] {
        guard let url, let data = BoundedFile.readSnapshotLogged(url),
              let decoded = try? JSONDecoder().decode(
                  [ProtectAlertRow].self, from: data.nullAsEmptyList)
        else { return [] }
        success = true
        return decoded
    }

    private static func loadComputers(
        from url: URL?, success: inout Bool
    ) -> [ProtectComputerRow] {
        guard let url, let data = BoundedFile.readSnapshotLogged(url),
              let decoded = try? JSONDecoder().decode(
                  [ProtectComputerRow].self, from: data.nullAsEmptyList)
        else { return [] }
        success = true
        return decoded
    }

    private static func loadPlans(
        from url: URL?, success: inout Bool
    ) -> [ProtectPlanRow] {
        guard let url, let data = BoundedFile.readSnapshotLogged(url),
              let decoded = try? JSONDecoder().decode(
                  [ProtectPlanRow].self, from: data.nullAsEmptyList)
        else { return [] }
        success = true
        return decoded
    }

    /// Connection predicate: matches the canonical positive states only.
    /// Substring `contains("connected")` would also match "Disconnected", so
    /// we anchor on exact tokens after lowercasing and trimming whitespace.
    /// Document any new positive state (e.g. "online_paused") by adding it to
    /// `Self.connectedStates` rather than loosening the predicate.
    private static let connectedStates: Set<String> = ["connected", "online"]

    /// ProtectView's connection pill uses this too, so the rows and the KPI agree.
    static func isConnected(_ status: String?) -> Bool {
        guard let status else { return false }
        let normalized = status.lowercased().trimmingCharacters(in: .whitespaces)
        return Self.connectedStates.contains(normalized)
    }

    /// Distribution of endpoint agent versions across the fleet.
    /// Computers without a `version` field bucket under "Unknown" so the chart
    /// still surfaces them — an unreported version is operationally meaningful.
    /// Returns versions sorted descending by count, then by version string.
    static func agentVersionDistribution(
        _ computers: [ProtectComputerRow]
    ) -> [(version: String, count: Int)] {
        var counts: [String: Int] = [:]
        for computer in computers {
            let version = computer.version?.trimmingCharacters(in: .whitespaces) ?? ""
            let key = version.isEmpty ? "Unknown" : version
            counts[key, default: 0] += 1
        }
        return counts
            .map { (version: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.version > rhs.version
            }
    }

    /// Count open alerts by severity level (case-insensitive); a Resolved or AutoResolved alert
    /// is not counted. Protect's SEVERITY enum is High/Medium/Low/Informational — no Critical.
    static func alertSeverityCounts(
        _ alerts: [ProtectAlertRow]
    ) -> (high: Int, medium: Int, low: Int, informational: Int) {
        var high = 0, medium = 0, low = 0, informational = 0

        for alert in alerts where alert.isOpen {
            guard let severity = alert.severity?.lowercased() else { continue }
            switch severity {
            case let s where s.contains("high"):
                high += 1
            case let s where s.contains("medium") || s.contains("med"):
                medium += 1
            case let s where s.contains("low"):
                low += 1
            case let s where s.hasPrefix("info"):
                informational += 1
            default:
                break
            }
        }

        return (high, medium, low, informational)
    }

    // MARK: - Open alerts by age

    /// The bands an open alert's age falls in, `[lower, upper)`; an alert with no readable
    /// `created` is in `noDate`.
    enum AlertAgeBand: CaseIterable, Sendable, Equatable {
        case underDay, oneToSevenDays, sevenToThirtyDays, thirtyDaysOrMore, noDate

        var label: String {
            switch self {
            case .underDay: L("Under 24 hours")
            case .oneToSevenDays: L("1 to 7 days")
            case .sevenToThirtyDays: L("7 to 30 days")
            case .thirtyDaysOrMore: L("30 days or more")
            case .noDate: L("No date")
            }
        }
    }

    struct AgeBandCount: Sendable, Equatable {
        let band: AlertAgeBand
        let count: Int
    }

    /// Every band in order, over the open alerts, aged against `asOf`, the alerts snapshot's own
    /// date (never today, which would age a file as it sits). Nil with no date: "Not collected".
    /// A `created` after `asOf` is in the first band.
    static func openAlertAges(_ alerts: [ProtectAlertRow], asOf: Date?) -> [AgeBandCount]? {
        guard let asOf else { return nil }
        var counts: [AlertAgeBand: Int] = [:]
        for alert in alerts where alert.isOpen {
            counts[ageBand(created: alert.created, asOf: asOf), default: 0] += 1
        }
        return AlertAgeBand.allCases.map { AgeBandCount(band: $0, count: counts[$0] ?? 0) }
    }

    private static func ageBand(created: String?, asOf: Date) -> AlertAgeBand {
        guard let created, let date = ISO8601Time.parse(created) else { return .noDate }
        let day: TimeInterval = 86_400
        switch asOf.timeIntervalSince(date) {
        case ..<day: return .underDay
        case ..<(7 * day): return .oneToSevenDays
        case ..<(30 * day): return .sevenToThirtyDays
        default: return .thirtyDaysOrMore
        }
    }

    // MARK: - Recent alerts

    /// High, Medium, Low, Informational, then any other value alphabetically, then none. Trimmed
    /// and case-insensitive; the alert shows the value as written.
    private static func severityKey(_ severity: String?) -> (tier: Int, name: String) {
        let name = (severity ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if name.isEmpty { return (5, "") }
        let known = ["high", "medium", "low", "informational"]
        return (known.firstIndex(of: name) ?? 4, name)
    }

    /// Open before closed, then by severity, then newest first (an alert with no readable date
    /// last), then as listed; cut to `limit` after that order, so a closed alert never displaces
    /// an open one.
    static func recentAlerts(_ alerts: [ProtectAlertRow], limit: Int = 50) -> [ProtectAlertRow] {
        let keyed = alerts.enumerated().map {
            (index: $0.offset, alert: $0.element, severity: severityKey($0.element.severity),
             date: $0.element.created.flatMap(ISO8601Time.parse))
        }
        let sorted = keyed.sorted { lhs, rhs in
            if lhs.alert.isOpen != rhs.alert.isOpen { return lhs.alert.isOpen }
            if lhs.severity.tier != rhs.severity.tier { return lhs.severity.tier < rhs.severity.tier }
            if lhs.severity.name != rhs.severity.name { return lhs.severity.name < rhs.severity.name }
            switch (lhs.date, rhs.date) {
            case let (l?, r?) where l != r: return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.index < rhs.index
            }
        }
        return sorted.prefix(limit).map(\.alert)
    }
}
