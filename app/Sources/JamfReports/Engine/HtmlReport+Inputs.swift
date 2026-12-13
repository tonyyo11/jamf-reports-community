import Foundation

// MARK: - HtmlReport+Inputs
//
// What one HTML report reads, loaded once. The sections, the figures at the top and the
// appendix all take their numbers from the same values, so the report cannot say two
// different things about one snapshot.

extension HtmlReport {

    /// `profile-status` and `app-status`: the report window, the totals and one row per
    /// profile or app that errored.
    struct FailureReport {
        let days: Int?
        let totalErrors: Int?
        let uniqueItems: Int
        let uniqueDevices: Int?
        let failures: [[String: Any]]
    }

    /// One snapshot the report read and the date it stands for.
    struct DataSource {
        let label: String
        let kind: String
        let date: Date?
    }

    /// Every snapshot a report reads. A kind with no snapshot stays empty or nil.
    struct Inputs {
        var security: [[String: Any]] = []
        var overview: [[String: Any]] = []
        var patchStatus: [[String: Any]] = []
        var policyStatus: [[String: Any]] = []
        /// `classic-macos-profiles`: `{id, name}` only, so it counts profiles and nothing more.
        var profileList: [[String: Any]] = []
        var profileStatus: FailureReport?
        var appStatus: FailureReport?
        var deviceCompliance: [[String: Any]] = []
        /// `computers list`, with building and department names filled from their snapshots.
        var computers: [[String: Any]] = []
        var patchFailures: [[String: Any]] = []
        var patchVersions: [VersionVelocity] = []
        var patchVersionDates: VersionDatesRead = .absent
        /// The "now" the patch history was measured against (the run's, inside a report run).
        var patchHistoryNow = Date()
        var updateFailures: [[String: Any]] = []
        var auditFindings: [[String: Any]] = []
        /// The Platform checks belong in `auditFindings` but their snapshot was not read.
        var platformAuditNotRead = false
        /// When the Platform checks were saved, and whether a later run failed.
        var platformAuditStamp: AuditRows.PlatformStamp?
        var eaRows: [EAResultRow]?
        var fleet: SecurityFleetCounts?
        /// Oldest first, as `SummaryJSONParser.parseDirectory` returns them.
        var summaries: [DailySummary] = []
        /// Catalog object counts, only the kinds the workspace has.
        var catalogCounts: [(label: String, count: Int)] = []
        var sources: [DataSource] = []

        /// Macs in the fleet: the security summary's count, else the overview's.
        var totalDevices: Int = 0
        /// Macs in `computers` that are stale under the stale rule.
        var staleMacCount: Int = 0
        /// Macs in `computers` that are unmanaged and have never checked in (`BinaryMissing`).
        var binaryMissingCount: Int = 0
        /// Macs in `computers` that MDM reaches while their check-in or inventory lags.
        var contactGapCounts: [ContactGap: Int] = [:]
        /// The `computers` rows through `ManagementHealth`; nil with no snapshot.
        var management: ManagementHealth?
        /// The enrollment safety net; read only for the Needs attention sentence.
        var safetyNet: EnrollmentSafetyNet?
        /// The newest `device-enrollment-instances` snapshot, with its not-collected and
        /// could-not-be-read states.
        var enrollmentTokens = EnrollmentTokenSnapshot.empty
        /// The server's own credentials (`ServerHealth`); nil until read.
        var serverHealth: ServerHealth?
        /// P0 gaps as the newest daily summary counts them, else from the security snapshot.
        /// One figure for the tile, the attention list and the group headline, so a summary
        /// written by an older build cannot make the top of the report disagree with itself.
        var p0: Int?
        /// The Macs whose device rows fail FileVault, SIP or Firewall, behind the P0 figure.
        var p0Gaps = P0Gaps()
        /// The mobile device snapshot, read only for a report that lists `.mobileFleet`.
        var mobile: MobileFleetService.Snapshot?
        /// The collect's persisted site-scope verdict; only `limited` shows anything.
        var siteScope: SiteScope = .unknown
        /// App Installers deployments and patch policies (`DeploymentHealth`), and the levels.
        var deployments: [DeploymentHealth.Source: DeploymentHealth.SourceState] = [:]
        var deploymentLevels = DeploymentHealth.Levels.defaults
        /// Protect agent currency over the newest `protect-computers` file, or why there is none.
        var protectAgents: ProtectAgentsInput = .notConfigured
    }

    enum ProtectAgentsInput {
        case notConfigured
        case notCollected
        case unreadable
        case noComputers
        case health(ProtectAgentHealth)

        var health: ProtectAgentHealth? {
            if case .health(let health) = self { return health }
            return nil
        }
    }

    /// Loads what the sections in `sections` and the figures at the top need.
    func loadInputs(for sections: Set<SectionID>) -> Inputs {
        var inputs = Inputs()
        var sources: [DataSource] = []

        func track(_ label: String, _ kind: String) -> URL? {
            guard let url = newestSnapshotURL(kind: kind) else { return nil }
            sources.append(.init(label: label, kind: kind, date: FileManager.snapshotDate(of: url)))
            return url
        }
        func rows(_ label: String, _ kinds: [String]) -> [[String: Any]] {
            for kind in kinds {
                guard let url = newestSnapshotURL(kind: kind),
                      let data = BoundedFile.readLogged(url, inside: dataDir),
                      let parsed = (try? JSONSerialization.jsonObject(with: data))
                        as? [[String: Any]], !parsed.isEmpty
                else { continue }
                sources.append(
                    .init(label: label, kind: kind, date: FileManager.snapshotDate(of: url)))
                return parsed
            }
            return []
        }

        inputs.security = rows("Security report", ["security"])
        inputs.overview = rows("Overview", ["overview"])
        inputs.patchStatus = rows("Patch status", ["patch-status"])
        inputs.policyStatus = rows("Policy status", ["policy-status"])
        inputs.profileList = rows("Configuration profiles", ["classic-macos-profiles"])
        inputs.profileStatus = failureReport(
            rows("Profile status", ["profile-status"]), uniqueKey: "unique_profiles")
        inputs.appStatus = failureReport(
            rows("App status", ["app-status"]), uniqueKey: "unique_apps")
        inputs.deviceCompliance = rows("Device compliance", ["device-compliance"])
        inputs.patchFailures = rows(
            "Patch device failures", ["patch-device-failures", "patch-failures"])
        inputs.updateFailures = Self.updateFailureRows(
            from: rows("Update device failures", ["update-device-failures", "update-failures"]))
        inputs.auditFindings = rows("Audit", ["audit-findings", "audit"])
        if let workspace, AuditRows.includesPlatform(config: config, workspace: workspace.name) {
            // Not `rows`: an empty list is the checks all passing, not a missing snapshot.
            let kind = ReportEngine.platformAuditKind
            if let url = newestSnapshotURL(kind: kind),
               let data = BoundedFile.readLogged(url, inside: dataDir),
               let platform = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                sources.append(.init(
                    label: "Platform audit checks", kind: kind,
                    date: FileManager.snapshotDate(of: url)))
                inputs.auditFindings = AuditRows.merged(inputs.auditFindings, platform: platform)
                inputs.platformAuditStamp = AuditRows.platformStamp(
                    dataDir: dataDir, snapshot: FileManager.snapshotDate(of: url))
            } else {
                inputs.platformAuditNotRead = true
            }
        }

        let buildings = rows("Buildings", ["buildings"])
        let departments = rows("Departments", ["departments"])
        // Read only for a report that shows the section or its Needs attention sentences.
        if sections.contains(.protectAgents) || sections.contains(.needsAttention) {
            inputs.protectAgents = loadProtectAgents()
        }
        inputs.computers = resolvingLocationNames(
            rows("Computers", ["computers", "computers-inventory"]),
            buildings: buildings, departments: departments)

        let secSummary = inputs.security.first { $0["section"] as? String == "summary" }
        let secData = secSummary?["data"] as? [String: Any] ?? [:]
        inputs.totalDevices = asInt(secData["total_devices"])
            ?? overviewDeviceCount(inputs.overview)
        inputs.staleMacCount = staleComputers(inputs.computers, now: now).count
        inputs.binaryMissingCount = binaryMissingComputers(inputs.computers).count
        inputs.contactGapCounts = contactGapCounts(inputs.computers, now: now)
        let warningDays = config.thresholds?.resolvedCertWarningDays
            ?? ManagementHealth.defaultWarningDays
        inputs.management = ManagementReport.health(
            computers: inputs.computers, rule: config.staleRule, warningDays: warningDays,
            now: now, serverVersion: ManagementHealth.serverVersion(dataDir: dataDir),
            sections: MacSectionFacts.load(dataDir: dataDir, now: now),
            diskLevels: config.thresholds?.resolvedDiskLevels ?? .defaults)
        inputs.enrollmentTokens = EnrollmentTokenSnapshot.load(
            dataDir: dataDir, warningDays: warningDays, now: now)
        if sections.contains(.needsAttention) {
            // A computers snapshot that is there but does not read as a list is not an empty
            // inventory (`rows` returns [] for both).
            let computersRead = !inputs.computers.isEmpty
                || newestSnapshotURL(kind: "computers").map { _ in
                    (loadJSONData(kind: "computers").flatMap {
                        try? JSONSerialization.jsonObject(with: $0)
                    } as? [Any]) != nil
                } ?? true
            inputs.safetyNet = EnrollmentSafetyNet.load(
                dataDir: dataDir,
                records: computersRead ? inputs.computers.map {
                    DeviceInventoryService.recordFromComputer($0, source: "computers", now: now)
                } : nil,
                maxCacheAgeHours: config.jamfCli?.resolvedMaxCacheAgeHours, now: now)
        }
        let optIn = workspace.map {
            SharedConfigPin.collectOptIn(configured: config.jamfCli?.collectOptIn, profile: $0.name)
        } ?? []
        inputs.serverHealth = ServerHealth.load(
            dataDir: dataDir, warningDays: warningDays, now: now, optIn: optIn,
            maxAgeHours: config.jamfCli?.resolvedMaxCacheAgeHours)
        (inputs.fleet, inputs.p0Gaps) = securityCounts()
        if !(config.securityAgents ?? []).isEmpty,
           let url = track("Extension attribute results", "ea-results"),
           let data = BoundedFile.readLogged(url, inside: dataDir) {
            inputs.eaRows = EAResultRow.decodeSnapshot(data).rows
        }
        inputs.siteScope = SiteScope.persisted(dataDir: dataDir)
        // The section and the attention sentences are its only readers.
        if sections.contains(.deploymentHealth) || sections.contains(.needsAttention) {
            _ = track("App Installers deployments", DeploymentHealth.Source.appInstallers.kind)
            _ = track("Patch policies", DeploymentHealth.Source.patchPolicy.kind)
            inputs.deployments = DeploymentHealth.load(
                dataDir: dataDir, now: now, maxAgeHours: config.jamfCli?.resolvedMaxCacheAgeHours)
            inputs.deploymentLevels = config.thresholds?.resolvedDeploymentLevels ?? .defaults
        }
        inputs.summaries = loadDailySummaries()
        inputs.p0 = inputs.summaries.last?.actionItemsP0 ?? inputs.fleet?.p0
        if let latest = inputs.summaries.last {
            sources.append(.init(
                label: "Daily summaries", kind: "snapshots/summaries", date: latest.parsedDate))
        }
        if sections.contains(.orgInfo) { inputs.catalogCounts = catalogCounts() }
        if sections.contains(.patchVersionHistory) {
            let history = PatchVelocityBuilder.computeWithVersions(
                dataDir: dataDir, releaseRows: PatchReleaseDateService.load(dataDir: dataDir))
            inputs.patchVersions = history.versions
            inputs.patchVersionDates = history.versionDates
            inputs.patchHistoryNow = history.now
        }
        if sections.contains(.mobileFleet) {
            let mobile = MobileFleetService.load(dataDir: dataDir)
            inputs.mobile = mobile
            if mobile.totalDevices > 0 {
                sources.append(.init(
                    label: "Mobile devices", kind: MobileFleetService.deviceKind,
                    date: mobile.sourceDates[MobileFleetService.deviceKind]
                        ?? mobile.snapshotDate))
            }
        }
        inputs.sources = sources
        return inputs
    }

    /// The `{summary, failures}` envelope of `profile-status` and `app-status`; nil for any
    /// other shape.
    func failureReport(_ snapshot: [[String: Any]], uniqueKey: String) -> FailureReport? {
        guard let envelope = snapshot.first,
              envelope["summary"] != nil || envelope["failures"] != nil else { return nil }
        let summary = envelope["summary"] as? [String: Any] ?? [:]
        let failures = envelope["failures"] as? [[String: Any]] ?? []
        return FailureReport(
            days: asInt(summary["days"]),
            totalErrors: asInt(summary["total_errors"]),
            uniqueItems: asInt(summary[uniqueKey]) ?? failures.count,
            uniqueDevices: asInt(summary["unique_devices"]),
            failures: failures)
    }

    /// The daily summaries beside the data directory, oldest first, each patch figure on the
    /// device-weighted definition (`TrendStore.resolvingPatch`) and each stale count under
    /// today's rule (`TrendStore.resolvingStale`), as every other surface reads them.
    func loadDailySummaries() -> [DailySummary] {
        let dir = dataDir.deletingLastPathComponent()
            .appendingPathComponent("snapshots/summaries", isDirectory: true)
        let patched = TrendStore.resolvingPatch(SummaryJSONParser.parseDirectory(dir), dataDir: dataDir)
        return TrendStore.resolvingStale(
            patched, rule: config.staleRule, dataDir: dataDir,
            computersMaxAgeHours: config.jamfCli?.resolvedMaxCacheAgeHours ?? 168)
    }

    /// Object counts for the catalog: software titles, EAs, policies, groups and the rest,
    /// the kinds with at least one object.
    private func catalogCounts() -> [(label: String, count: Int)] {
        let kinds: [(String, [String])] = [
            ("Software Titles", ["software-installs"]),
            ("Extension Attributes", ["computer-extension-attributes"]),
            ("Policies", ["policies", "classic-policies"]),
            ("Smart Groups", ["smart-computer-groups", "computer-smart-groups", "smart-groups"]),
            ("Scripts", ["scripts"]),
            ("Packages", ["packages"]),
            ("Categories", ["categories"]),
            ("ADE Instances", [
                "device-enrollment-instances", "classic-device-enrollments", "device-enrollments",
            ]),
            ("Sites", ["sites"]),
            ("Buildings", ["buildings"]),
            ("Departments", ["departments"]),
            ("iOS Profiles", ["classic-ios-profiles", "ios-profiles"]),
        ]
        return kinds.compactMap { label, names in
            let count = loadJSONList(kinds: names).count
            return count > 0 ? (label, count) : nil
        }
    }
}

extension HtmlReport {
    /// The newest `protect-computers` file through this report's picker, measured once; the
    /// Protect agents section and the attention sentences both read it.
    func loadProtectAgents() -> ProtectAgentsInput {
        guard let dir = protectDir else { return .notConfigured }
        guard let file = newestSnapshotURL(kind: "protect-computers") else { return .notCollected }
        guard let data = BoundedFile.readLogged(file, inside: dir),
              let rows = try? JSONDecoder().decode([ProtectComputerRow].self, from: data)
        else { return .unreadable }
        guard let result = ProtectAgentHealthLoader.load(
            dataDir: dir, computers: rows, computersFile: file) else { return .noComputers }
        return .health(result.health)
    }
}
