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
        /// The failure scans ("patch", "update") whose newest file is there but cannot be read
        /// or is not a list of rows: the failures section says so, where no rows read as no
        /// failures.
        var unreadableFailureScans: [String] = []
        var auditFindings: [[String: Any]] = []
        /// The Platform checks `auditFindings` holds beyond the audit's own rows. The Jamf fleet
        /// dashboard is built from the audit and never shows these.
        var platformOnlyFindings: [[String: Any]] = []
        /// What the audit section lists when that is not all of `auditFindings`: with the
        /// dashboard embedded, the Platform checks alone, since the dashboard shows the audit's
        /// own rows. The glance and Needs attention count `auditFindings`, not this.
        var auditSectionFindings: [[String: Any]]?
        var auditShown: [[String: Any]] { auditSectionFindings ?? auditFindings }
        /// The Platform checks belong in `auditFindings` but their snapshot was not read.
        var platformAuditNotRead = false
        /// The Platform checks' snapshot is there (or a link stands where its folder should be)
        /// and cannot be read: `platformAuditNotRead` without the case of nothing collected.
        var platformAuditUnreadable = false
        /// The newest `audit` snapshot is not a list of rows (`null`, truncated, an object): not the
        /// `[]` an empty audit saves.
        var auditNotRead = false
        /// The newest computers snapshot reads and gives no list (the workbook's boundary).
        var computersUnread = false
        /// When the Platform checks were saved, and whether a later run failed.
        var platformAuditStamp: AuditRows.PlatformStamp?
        var eaRows: [EAResultRow]?
        var fleet: SecurityFleetCounts?
        /// The fleet over every Mac, which P0 and P1 count; `fleet` when the report has no scope.
        var wholeFleet: SecurityFleetCounts?
        /// Oldest first, as `SummaryJSONParser.parseDirectory` returns them.
        var summaries: [DailySummary] = []
        var newestSummaryNotRead = false
        /// The newest day's summary, for a figure stated as current. Nil while the newest file
        /// on disk is not read: an older day's count would pass for this one's.
        var latestSummary: DailySummary? { newestSummaryNotRead ? nil : summaries.last }
        /// Catalog object counts, only the kinds the workspace has.
        var catalogCounts: [(label: String, count: Int)] = []
        var sources: [DataSource] = []

        /// Macs in the fleet: the security summary's count, else the overview's. With
        /// `devices.exclude_unmanaged` on, the kept Macs when the `security` rows could recount
        /// them (`scopeRun`).
        var totalDevices: Int = 0
        /// The report `totalDevices` comes from, named where another source counts differently.
        var totalDevicesSource = "security report"
        /// Sources whose newest snapshot is older than `jamf_cli.max_cache_age_hours`, the limit
        /// server health, deployments and the safety net already judge by (a slower tier's kinds
        /// by their own cadence), oldest first. The report shows them as of their own date,
        /// never as collected with the rest. Empty at a limit of 0.
        var staleSources: [DataSource] = []
        /// Macs in `computers` that are stale under the stale rule, over the kept Macs.
        var staleMacCount: Int = 0
        /// Macs in `computers` that are unmanaged and have never checked in (`BinaryMissing`),
        /// whole fleet: the Needs attention sentence and its own line count every one.
        var binaryMissingCount: Int = 0
        /// The same Macs among the kept ones: what the daily summary's stale count still holds.
        /// nil with the switch off, when it is `binaryMissingCount`.
        var keptBinaryMissingCount: Int?
        /// Macs in `computers` that MDM reaches while their check-in or inventory lags, over the
        /// kept Macs.
        var contactGapCounts: [ContactGap: Int] = [:]
        /// The fleet scope this report counted under; nil with the switch off. The Step 10
        /// disclosure reads the left-out counts from it.
        var scopeRun: SummaryScopeRun?
        /// The `computers` rows a Mac figure counts; nil with the switch off or when the Macs
        /// could not be counted (then `computers`). `computers` stays every row, for the
        /// figures that count the whole fleet (binary missing, the safety net, Management Health).
        var keptComputers: [[String: Any]]?
        /// The `device-compliance` rows a Mac figure counts; nil as `keptComputers`.
        var keptDeviceCompliance: [[String: Any]]?
        /// The kept Macs plus the Macs without the Jamf binary, which the intervention list shows
        /// under their own reason whatever the scope; nil as `keptComputers`.
        var interventionComputers: [[String: Any]]?
        /// Every Mac in the fleet when a figure's numerator counts every Mac (agent coverage);
        /// nil when `totalDevices` is that count.
        var wholeFleetDevices: Int?
        /// `totalDevices` is the overview's server-wide count: no `security` summary to scope it.
        var totalIsWholeFleet = false
        /// Whether the `security` rows recounted the shares over the kept Macs; nil with the
        /// switch off or no `security` summary. False makes the note name Security Posture.
        var securityRecounted: Bool?
        /// The Macs the `security` rows cannot tie to a flag, in the figures they recounted.
        var securityUnmatchedMacs = 0
        /// Mobile devices left out of the mobile section; nil with the switch off or when the
        /// rows cannot say.
        var mobileLeftOut: Int?
        /// Mobile devices kept with no readable managed state; nil with the switch off.
        var mobileUnknown: Int?

        var macRows: [[String: Any]] { keptComputers ?? computers }
        var complianceRows: [[String: Any]] { keptDeviceCompliance ?? deviceCompliance }
        var interventionRows: [[String: Any]] { interventionComputers ?? computers }
        var agentFleetDevices: Int { wholeFleetDevices ?? totalDevices }
        /// True when the header's count (the `computers` rows) and the fleet total differ, which
        /// the header and the Computers tile then name by source (Decision 2026-12-14).
        var macCountsDiffer: Bool {
            scopeRun?.keptMacs == nil && !macRows.isEmpty && totalDevices > 0
                && macRows.count != totalDevices
        }
        /// The Macs the header names. With the switch on and a count this run, the kept total, a
        /// measured zero included (Decision 6); else the first positive source, the stored
        /// summary's total last.
        var macCount: Int? {
            if let kept = scopeRun?.keptMacs { return kept }
            return [macRows.count, totalDevices, latestSummary?.totalDevices ?? 0]
                .first { $0 > 0 }
        }
        /// The binary-missing Macs the stale figure includes. The figure is the newest summary's,
        /// so its scope decides: a whole-fleet day holds every one, a scoped day only the kept
        /// Macs', which this run can name only when it is scoped too (else none is claimed).
        var staleIncludedBinaryMissing: Int {
            guard latestSummary?.fleetScope?.scopesMacs == true else { return binaryMissingCount }
            return scopeRun?.macsScoped == true ? keptBinaryMissingCount ?? 0 : 0
        }
        /// The `computers` rows through `ManagementHealth`; nil with no snapshot.
        var management: ManagementHealth?
        /// Which Mac each `computers` row is and what the follow-up list says about it.
        var interventions = ManagementReport.Interventions.none
        /// The day device ages are counted to (`JudgingDate`).
        var judging = JudgingDate.now(Date())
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
        /// A confirmed Protect-only workspace, whose report has the Protect files and no other
        /// source.
        var protectOnly = false
        /// Why the alerts file answered nothing, or nil when it did (or was not asked).
        var protectAlertsGap: ProtectAlertsGap?
        /// The files a Protect-only report's figures and dates are from; the alerts section reads
        /// its file again.
        var protectAgentsFile: URL?
        var protectAlertsFile: URL?
        var openProtectAlerts = 0
        /// The read the count and the unread status came from; the detail lists the same rows.
        var protectAlertsRead: ProtectAlertsRead?

        /// The sources the report prints a "not read" sentence for, in the report's order, for the
        /// sections it shows: the flags the sentences come from, so the run says what the report
        /// says. A source never collected is not among them, and neither is one that no section
        /// of the report says anything about. The computers snapshot is named whatever the
        /// template shows: every one counts Macs from it. Needs attention says the audit and each
        /// failure scan whichever other sections a template shows, so it counts them; the Platform
        /// checks it does not mention, so they count with the audit section alone.
        func unreadSources(for sections: Set<SectionID>) -> [UnreadSource] {
            let attention = sections.contains(.needsAttention)
            var sources: [UnreadSource] = []
            if computersUnread { sources.append(.computersSnapshot) }
            if auditNotRead && (sections.contains(.auditEvidence) || attention) {
                sources.append(.auditSnapshot)
            }
            if platformAuditUnreadable && sections.contains(.auditEvidence) {
                sources.append(.platformAudit)
            }
            if sections.contains(.recentFailures) || attention {
                sources += unreadableFailureScans.compactMap(UnreadSource.init(failureScan:))
            }
            if protectOnly {
                sources += protectAgents.unreadSources
                if protectAlertsGap == .unreadable { sources.append(.protectAlerts) }
            }
            return sources
        }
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

        /// Whether the `protect-computers` file was read.
        var fileRead: Bool {
            switch self {
            case .noComputers, .health: true
            case .notConfigured, .notCollected, .unreadable: false
            }
        }

        /// What a Protect-only report could not check, one sentence each: with no Jamf Pro
        /// figure beside them, silence would read as all clear. No computers is an answer.
        var notCheckedSentences: [String] {
            switch self {
            case .notCollected:
                return ["No protect-computers snapshot was collected, so no agent was checked."]
            case .unreadable:
                return ["The newest protect-computers file could not be read, so no agent was "
                    + "checked."]
            case .notConfigured, .noComputers:
                return []
            case .health(let health):
                var sentences: [String] = []
                for finding in [
                    health.signaturesBehind, health.agentBehind, health.disconnected,
                ] {
                    // Any reason, a baseline too new to judge against included: not checked.
                    guard let reason = finding.notEvaluated else { continue }
                    let text = "Protect agents were not fully checked: \(reason.englishText)."
                    if !sentences.contains(text) { sentences.append(text) }
                }
                // A Mac missing a field leaves that check's count, not the fleet's.
                for (finding, field) in [
                    (health.signaturesBehind, "signature version"),
                    (health.agentBehind, "comparable agent version"),
                    (health.disconnected, "connection status"),
                ] {
                    guard let of = finding.share?.of, of < health.macs.count else { continue }
                    let n = health.macs.count - of
                    sentences.append(n == 1
                        ? "1 Mac reports no \(field), so it was not checked."
                        : "\(n) Macs report no \(field), so they were not checked.")
                }
                switch health.disconnectedTimeUnknown {
                case 0: break
                case 1: sentences.append(
                    "1 Mac is not connected to Protect, time of disconnection unknown.")
                case let n: sentences.append(
                    "\(n) Macs are not connected to Protect, time of disconnection unknown.")
                }
                return sentences
            }
        }

        /// Protect agent files that are there and could not be read.
        var unreadSources: [UnreadSource] {
            switch self {
            case .unreadable:
                return [.protectAgents]
            case .health(let health):
                let unread = [health.signaturesBehind, health.agentBehind].contains { finding in
                    if case .unreadable? = finding.notEvaluated { return true }
                    return false
                }
                return unread ? [.protectAgentBaselines] : []
            case .notConfigured, .notCollected, .noComputers:
                return []
            }
        }
    }

    enum ProtectAlertsRead {
        case notCollected, unreadable
        case rows([[String: Any]])
    }

    enum ProtectAlertsGap {
        case notCollected, unreadable

        var sentence: String {
            let why = self == .notCollected
                ? "No protect-alerts snapshot was collected"
                : "The newest protect-alerts file could not be read"
            return why + ", so no alert was checked."
        }
    }

    /// The sources older than the cache limit, oldest first. A kind collected on a slower tier
    /// (the weekly scan kinds) is judged by three of its own intervals when that is longer, as
    /// every other freshness chip is, so a healthy weekly run is never "older". A limit of 0 or
    /// less is the keep-forever setting.
    func staleSources(in sources: [DataSource]) -> [DataSource] {
        let limit = ReportConfig.cacheAgeHours(config)
        guard limit > 0 else { return [] }
        return sources.compactMap { source -> (DataSource, Date)? in
            guard source.kind != "snapshots/summaries", let date = source.date else { return nil }
            let tierHours = DataFreshnessHealth.tier(forKind: source.kind)
                .map { Int($0.staleAfter / 3600) } ?? 0
            return TrendStore.within(max(limit, tierHours), from: date, to: now)
                ? nil : (source, date)
        }
        .sorted { $0.1 < $1.1 }
        .map(\.0)
    }

    /// A file that was read, added to `sources` for the appendix and the header's dates: an
    /// unread file's name dates no data.
    private func recordSource(
        _ label: String, _ kind: String, _ url: URL?, read: Bool, into sources: inout [DataSource]
    ) {
        guard read else { return }
        sources.append(.init(
            label: label, kind: kind, date: FileManager.dateOfData(in: url, read: read)))
    }

    /// The deployment sources whose rows were read, each dated by the file they came from.
    func deploymentSources(
        _ states: [DeploymentHealth.Source: DeploymentHealth.SourceState],
        files: [DeploymentHealth.Source: URL]
    ) -> [DataSource] {
        var sources: [DataSource] = []
        for (label, source): (String, DeploymentHealth.Source) in [
            ("App Installers deployments", .appInstallers), ("Patch policies", .patchPolicy),
        ] {
            var read = false
            if case .rows? = states[source] { read = true }
            recordSource(label, source.kind, files[source], read: read, into: &sources)
        }
        return sources
    }

    /// Loads what the sections in `sections` and the figures at the top need.
    func loadInputs(for sections: Set<SectionID>) -> Inputs {
        if let workspace, EnvironmentProfiles.showsProtectOnlyReport(
            config: config, workspace: workspace.name) {
            return loadProtectOnlyInputs(for: sections)
        }
        var inputs = Inputs()
        var sources: [DataSource] = []
        // The file each `rows` call picked, by kinds, so a reader of the same rows asks which.
        var pickedFiles: [[String]: URL] = [:]

        func track(_ label: String, _ kind: String, _ url: URL?, read: Bool) {
            recordSource(label, kind, url, read: read, into: &sources)
        }
        /// The newest snapshot of `kinds`, whichever spelling it is saved under, as rows; an empty
        /// or unreadable newest file is no rows, not a reason to read an older one.
        func rows(_ label: String, _ kinds: [String]) -> [[String: Any]] {
            guard let url = CoreDashboard.newestSnapshot(names: kinds, dataDir: dataDir)
            else { return [] }
            pickedFiles[kinds] = url
            guard let data = BoundedFile.readNewestSnapshotLogged(
                url, kind: kinds, inside: dataDir) else { return [] }
            let object = try? JSONSerialization.jsonObject(
                with: data.unwrappingResults, options: .fragmentsAllowed)
            // `null` is the empty answer of a list some kinds print that way, and damage in a
            // kind whose empty answer is `[]`. A file that is cut off or is not a list is a read
            // that failed: recorded as a refused one is, so the section, the run log and Needs
            // attention say it was not read, not that it is clear.
            guard let parsed = object as? [[String: Any]] else {
                let neverNull = kinds.contains(where: ReportEngine.emptyIsNeverNullKinds.contains)
                if !(object is NSNull) || neverNull {
                    BoundedFile.noteOtherRefusal(
                        kind: CoreDashboard.spelling(of: url, in: kinds) ?? kinds[0],
                        reason: object is NSNull
                            ? BoundedFile.nullListReason : BoundedFile.notAListReason)
                } else {
                    AttentionLog.noteReadable(kinds)
                }
                return []
            }
            AttentionLog.noteReadable(kinds)
            guard !parsed.isEmpty else { return [] }
            sources.append(.init(
                label: label, kind: CoreDashboard.spelling(of: url, in: kinds) ?? kinds[0],
                date: FileManager.snapshotDate(of: url)))
            return parsed
        }

        /// `device-compliance` as the workbook and the summary read it: the newest snapshot of
        /// either spelling (`CoreDashboard.newestComplianceSnapshot`), a list or a `results`
        /// envelope. A file there that is neither is said in the run's log, not read as no rows.
        var complianceDate: Date?
        func complianceRows() -> [[String: Any]] {
            guard let url = CoreDashboard.newestComplianceSnapshot(dataDir: dataDir) else {
                return []
            }
            let bytes = BoundedFile.readNewestSnapshotLogged(
                url, kind: CoreDashboard.complianceKinds, inside: dataDir)
            guard let found = ReportEngine.snapshotRows(
                bytes, kinds: CoreDashboard.complianceKinds)
            else {
                // A read that failed was recorded by the read; a file that read and is not a
                // list is recorded here, as the other readers of the kind do.
                if bytes != nil {
                    BoundedFile.noteOtherRefusal(
                        kind: CoreDashboard.complianceKinds[0], reason: BoundedFile.notAListReason)
                }
                ManagementReport.noteComplianceUnreadable(onLine: onLine)
                return []
            }
            AttentionLog.noteReadable(CoreDashboard.complianceKinds)
            guard !found.isEmpty else { return [] }
            complianceDate = FileManager.snapshotDate(of: url)
            sources.append(.init(
                label: "Device compliance",
                kind: CoreDashboard.spelling(of: url, in: CoreDashboard.complianceKinds)
                    ?? CoreDashboard.complianceKinds[0],
                date: complianceDate))
            return found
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
        inputs.deviceCompliance = complianceRows()
        /// A failure scan's rows. An empty list is no failures; a file there that cannot be
        /// read, holds `null`, is not a list of rows or is not `isScan` (the screen's own test of
        /// the scan's shape; an update scan is refused when it is an empty list, which is no
        /// scan), is named in `unreadableFailureScans`, beside the rows another file of the same
        /// scan holds.
        func scanRows(
            _ label: String, _ kinds: [String], scan: String,
            isScan: (Any) -> Bool = { _ in true }
        ) -> [[String: Any]] {
            var unreadable = false
            defer { if unreadable { inputs.unreadableFailureScans.append(scan) } }
            // The report says the scan was not read; the run log says which check refused it, as
            // the workbook's scan tab does.
            // `reason` records the refusal for a file no read has already recorded.
            func refuse(_ why: String, reason: String? = nil) -> [[String: Any]] {
                unreadable = true
                if let reason { BoundedFile.noteOtherRefusal(kind: kinds[0], reason: reason) }
                AppLogger.collect.warning(
                    "\(kinds[0], privacy: .public) scan not usable in the HTML report: \(why, privacy: .public)")
                return []
            }
            // A link or a plain file where a scan folder should be hides its files, so no scan
            // is picked or another spelling's older file stands in for it: unread, as the
            // workbook's `loadScan` says. A folder that is not there is no scan. A refused file
            // inside a real folder is picked below, so the read records its refusal.
            if CoreDashboard.hasUnusableSnapshotFolder(names: kinds, dataDir: dataDir) {
                return refuse(
                    BoundedFile.folderNotUsedReason, reason: BoundedFile.folderNotUsedReason)
            }
            // The newest file of any spelling is the scan, the workbook's pick: an older
            // spelling's failure list is not today's when today's scan is a clean `[]`.
            guard let url = CoreDashboard.newestSnapshot(names: kinds, dataDir: dataDir)
            else { return [] }
            guard let data = BoundedFile.readNewestSnapshotLogged(
                    url, kind: kinds, inside: dataDir)
            else { return refuse("the newest file was not read") }
            guard let object = try? JSONSerialization.jsonObject(
                with: data, options: .fragmentsAllowed)
            else {
                return refuse("the newest file is not valid JSON",
                              reason: BoundedFile.notAListReason)
            }
            // The app writes `[]` for a clean scan, so `null` is a damaged file, not no failures.
            guard let parsed = object as? [[String: Any]] else {
                return refuse(
                    "the newest file is not a list of rows",
                    reason: object is NSNull
                        ? BoundedFile.nullListReason : BoundedFile.notAListReason)
            }
            guard isScan(parsed) else {
                return refuse("the newest file is not in the shape the screen reads",
                              reason: BoundedFile.unexpectedShapeReason)
            }
            AttentionLog.noteReadable(kinds)
            guard !parsed.isEmpty else { return [] }
            // One scan under every spelling, stamped with the first: only that name has a
            // collection tier, so a weekly scan is not judged by the cache limit and listed stale.
            sources.append(.init(
                label: label, kind: kinds[0], date: FileManager.snapshotDate(of: url)))
            return parsed
        }
        inputs.patchFailures = scanRows(
            "Patch device failures", CoreDashboard.patchFailureKinds, scan: "patch")
        inputs.updateFailures = Self.updateFailureRows(
            from: scanRows(
                "Update device failures", CoreDashboard.updateFailureKinds,
                scan: "update", isScan: CoreDashboard.isUpdateScan))
        let auditKinds = ["audit-findings", "audit"]
        inputs.auditFindings = rows("Audit", auditKinds)
        // `rows` reads the newest file across both spellings and skips one that is not a list, so
        // with no findings a newest audit that is not a list is a read that failed, not a clean
        // audit; a refusal recorded under either spelling says the same.
        inputs.auditNotRead = (inputs.auditFindings.isEmpty
                && newestSnapshotIsNotAList(kinds: auditKinds))
            || BoundedFile.refusalSentence(forAnyOf: auditKinds) != nil
            || FileManager.hasUnreadableSnapshotFolder(kinds: auditKinds, in: dataDir)
        if let workspace, AuditRows.includesPlatform(config: config, workspace: workspace.name) {
            // Not `rows`: an empty list is the checks all passing, not a missing snapshot. A `null`
            // file is neither: the empty answer is `[]`, so `null` is not read.
            let kind = ReportEngine.platformAuditKind
            let platformFile = newestSnapshotURL(kind: kind)
            let platformData = platformFile.flatMap {
                BoundedFile.readNewestSnapshotLogged($0, kind: [kind], inside: dataDir)
            }
            if let url = platformFile,
               let data = platformData,
               let platform = (try? JSONSerialization.jsonObject(
                   with: data, options: .fragmentsAllowed))
                    .flatMap({ $0 is NSNull ? nil : ReportEngine.recordRows(of: $0) }) {
                AttentionLog.noteReadable([kind])
                sources.append(.init(
                    label: "Platform audit checks", kind: kind,
                    date: FileManager.snapshotDate(of: url)))
                let own = inputs.auditFindings
                inputs.auditFindings = AuditRows.merged(own, platform: platform)
                inputs.platformOnlyFindings = Array(inputs.auditFindings.dropFirst(own.count))
                inputs.platformAuditStamp = AuditRows.platformStamp(
                    dataDir: dataDir, snapshot: FileManager.snapshotDate(of: url))
            } else {
                if platformData != nil {
                    BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
                }
                inputs.platformAuditNotRead = true
                inputs.platformAuditUnreadable = platformFile != nil
                    || FileManager.hasUnreadableSnapshotFolder(kinds: [kind], in: dataDir)
            }
        }

        let buildings = rows("Buildings", ["buildings"])
        let departments = rows("Departments", ["departments"])
        // Read only for a report that shows the section or its Needs attention sentences.
        if sections.contains(.protectAgents) || sections.contains(.needsAttention) {
            inputs.protectAgents = loadProtectAgents()
        }
        inputs.computers = resolvingLocationNames(
            rows("Computers", CoreDashboard.computersKinds),
            buildings: buildings, departments: departments)
        // A refused file is not this: it keeps its own record. Asked only when no row came out.
        inputs.computersUnread = inputs.computers.isEmpty
            && CoreDashboard(config: config, dataDir: dataDir, workbook: Workbook())
                .computersListError() != nil

        let secSummary = inputs.security.first { $0["section"] as? String == "summary" }
        let secData = secSummary?["data"] as? [String: Any] ?? [:]
        if let total = asInt(secData["total_devices"]) {
            inputs.totalDevices = total
        } else {
            inputs.totalDevices = overviewDeviceCount(inputs.overview)
            inputs.totalDevicesSource = "overview"
        }
        let run = makeScopeRun(inputs)
        inputs.scopeRun = run
        let security = scopedSecurityCounts(run: run)
        (inputs.fleet, inputs.wholeFleet, inputs.p0Gaps) = (
            security.fleet, security.whole, security.p0Gaps)
        if let run {
            inputs.securityRecounted = security.recounted
            inputs.securityUnmatchedMacs = security.unmatchedMacs
            applyScope(run, security: security, to: &inputs)
        }
        let warningDays = config.thresholds?.resolvedCertWarningDays
            ?? ManagementHealth.defaultWarningDays
        let runDate = self.run ?? now
        let computersDate = pickedFiles[CoreDashboard.computersKinds].flatMap {
            FileManager.snapshotDate(of: $0, now: runDate)
        }
        inputs.judging = JudgingDate(
            [
                .init(date: computersDate, suppliesDevices: !inputs.computers.isEmpty),
                .init(date: complianceDate, suppliesDevices: !inputs.deviceCompliance.isEmpty)
            ], run: runDate)
        let judging = inputs.judging
        let merged = ManagementReport.merged(
            computers: inputs.computers, compliance: inputs.deviceCompliance,
            complianceDate: complianceDate, now: now, onLine: onLine)
        inputs.management = ManagementReport.health(
            merged: merged, rule: config.staleRule, warningDays: warningDays,
            checkInsAsOf: judging, now: now,
            serverVersion: ManagementHealth.serverVersion(dataDir: dataDir),
            sections: MacSectionFacts.load(dataDir: dataDir, now: now),
            diskLevels: config.thresholds?.resolvedDiskLevels ?? .defaults)
        inputs.interventions = ManagementReport.Interventions(
            merged: merged, health: inputs.management)
        // A left-out Mac stays on the follow-up list only while the merged Mac is still without
        // the Jamf binary (`facts`), as the workbook's list has it: one the merge cleared is out
        // of scope, so a check-in only `device-compliance` carries does not list it as stale.
        if let run, run.macsScoped {
            inputs.interventionComputers = inputs.computers.filter {
                keepsMac($0, run: run) || inputs.interventions.facts(of: $0).binaryMissing
            }
        }
        // Counted one row per Mac, as the follow-up list holds them, so a Mac listed twice is one
        // Mac in a sentence as it is in the table.
        func perMac(_ rows: [[String: Any]]) -> [[String: Any]] {
            rowsOnePerMac(rows, interventions: inputs.interventions, judging: judging)
        }
        let macs = perMac(inputs.macRows)
        let found = inputs.interventions
        inputs.staleMacCount = staleComputers(macs, judging: judging, interventions: found).count
        inputs.binaryMissingCount = binaryMissingComputers(
            perMac(inputs.computers), interventions: found).count
        if run != nil {
            inputs.keptBinaryMissingCount = binaryMissingComputers(macs, interventions: found).count
        }
        inputs.contactGapCounts = contactGapCounts(
            macs, judging: judging, interventions: found)
        inputs.enrollmentTokens = EnrollmentTokenSnapshot.load(
            dataDir: dataDir, warningDays: warningDays, now: now)
        if sections.contains(.needsAttention) {
            // A computers snapshot that is there but does not read as a list is not an empty
            // inventory (`rows` returns [] for both), and a saved `null` is not one either: the
            // list of computers is `[]` when empty (`emptyIsNeverNullKinds`). With no pick at
            // all, a kind folder the picker refused is unread, not uncollected.
            let computersFile = pickedFiles[CoreDashboard.computersKinds]
            let computersRead = !inputs.computers.isEmpty
                || computersFile.map { url in
                    BoundedFile.readNewestSnapshotLogged(
                        url, kind: CoreDashboard.computersKinds, inside: dataDir
                    ).flatMap {
                        try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed)
                    }.map {
                        ReportEngine.snapshotRows(
                            object: $0, kinds: CoreDashboard.computersKinds) != nil
                    } ?? false
                } ?? (BoundedFile.refusalSentence(forAnyOf: CoreDashboard.computersKinds) == nil)
            inputs.safetyNet = EnrollmentSafetyNet.load(
                dataDir: dataDir,
                inventory: computersRead ? .init(
                    records: inputs.computers.map {
                        DeviceInventoryService.recordFromComputer($0, source: "computers", now: now)
                    },
                    day: computersFile.flatMap { FileManager.snapshotDate(of: $0, now: now) }
                ) : nil,
                maxCacheAgeHours: ReportConfig.cacheAgeHours(config), now: now)
        }
        let optIn = workspace.map {
            SharedConfigPin.collectOptIn(configured: config.jamfCli?.collectOptIn, profile: $0.name)
        } ?? []
        inputs.serverHealth = ServerHealth.load(
            dataDir: dataDir, warningDays: warningDays, now: now, optIn: optIn,
            maxAgeHours: ReportConfig.cacheAgeHours(config))
        if !(config.securityAgents ?? []).isEmpty,
           let url = newestSnapshotURL(kind: "ea-results"),
           let data = BoundedFile.readNewestSnapshotLogged(
               url, kind: ["ea-results"], inside: dataDir) {
            inputs.eaRows = EAResultRow.decodeNewest(data).rows
            track("Extension attribute results", "ea-results", url, read: inputs.eaRows != nil)
        }
        inputs.siteScope = SiteScope.persisted(dataDir: dataDir)
        // The section and the attention sentences are its only readers.
        if sections.contains(.deploymentHealth) || sections.contains(.needsAttention) {
            let loaded = DeploymentHealth.loadWithTitles(
                dataDir: dataDir, now: now, maxAgeHours: ReportConfig.cacheAgeHours(config))
            inputs.deployments = loaded.states
            sources += deploymentSources(loaded.states, files: loaded.files)
            inputs.deploymentLevels = config.thresholds?.resolvedDeploymentLevels ?? .defaults
        }
        inputs.summaries = loadDailySummaries()
        inputs.newestSummaryNotRead = noteNewestSummary()
        inputs.p0 = inputs.latestSummary?.actionItemsP0 ?? inputs.wholeFleet?.p0
        if let latest = inputs.latestSummary {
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
            let loaded = MobileFleetService.load(dataDir: dataDir)
            let (mobile, mobileLeftOut) = loaded.scoped(by: fleetScope)
            inputs.mobile = mobile
            inputs.mobileLeftOut = mobileLeftOut
            inputs.mobileUnknown = fleetScope.excludesUnmanaged
                ? loaded.unknownManagedState(by: fleetScope) : nil
            if mobile.totalDevices > 0 {
                sources.append(.init(
                    label: "Mobile devices", kind: MobileFleetService.deviceKind,
                    date: mobile.rowsDate))
            }
        }
        inputs.sources = sources
        inputs.staleSources = staleSources(in: sources)
        return inputs
    }

    /// The kept lists, the Mac total and the whole-fleet count for a scoped run. The Mac lists
    /// stay whole when the run could not count the Macs (`macsScoped`).
    func applyScope(
        _ run: SummaryScopeRun, security: SecurityCounts, to inputs: inout Inputs
    ) {
        if run.macsScoped {
            inputs.keptComputers = inputs.computers.filter { keepsMac($0, run: run) }
            inputs.keptDeviceCompliance = inputs.deviceCompliance.filter {
                keepsComplianceRow($0, run: run)
            }
        }
        // With no `security` summary the total stays the overview's, which is server-wide.
        if let total = security.total { inputs.totalDevices = total } else { inputs.totalIsWholeFleet = true }
        if run.wholeMacs > 0 { inputs.wholeFleetDevices = run.wholeMacs }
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
        guard let (dir, root) = summariesFolder else { return [] }
        let patched = TrendStore.resolvingPatch(
            SummaryJSONParser.parseDirectory(dir, inside: root), dataDir: dataDir)
        return TrendStore.resolvingStale(
            patched, rule: config.staleRule, dataDir: dataDir,
            computersMaxAgeHours: ReportConfig.cacheAgeHours(config))
    }

    /// Whether the newest daily summary on disk cannot be read, recorded as a refused snapshot
    /// is. `loadDailySummaries` skips such a file with a log line only, which left the report
    /// showing an older day's figures, or saying no collect had written a summary.
    private func noteNewestSummary() -> Bool {
        let kind = "daily-summaries"
        func refused(_ reason: String) -> Bool {
            BoundedFile.noteOtherRefusal(kind: kind, reason: reason)
            return true
        }
        guard let (dir, root) = summariesFolder else {
            return refused(BoundedFile.folderNotUsedReason)
        }
        guard let files = FileManager.snapshotFolderEntries(
            in: dir, includingPropertiesForKeys: nil)
        else {
            // No folder is no summary yet; one that is there and is not listed is not read.
            if (try? FileManager.default.attributesOfItem(atPath: dir.path)) != nil {
                return refused(BoundedFile.folderNotUsedReason)
            }
            AttentionLog.noteNone([kind], in: root)
            return false
        }
        guard let newest = SummaryJSONParser.newestSummaryFile(in: files, now: now) else {
            AttentionLog.noteReadable([kind])
            return false
        }
        switch BoundedFile.readLoggedResult(
            newest, limit: SummaryJSONParser.maxSummaryFileBytes, inside: root, sizeKind: kind) {
        case .failure(.tooLarge): return true  // the reader recorded the size
        case .failure(let failure): return refused(failure.refusalReason)
        case .success(let data):
            guard let day = try? SummaryJSONParser.decode(data).date,
                  SummaryJSONParser.isDay(day, of: newest)
            else { return refused(BoundedFile.unexpectedShapeReason) }
            AttentionLog.noteReadable([kind])
            return false
        }
    }

    /// The catalog's object kinds, each under every spelling the report reads it by.
    static let catalogKinds: [(label: String, kinds: [String])] = [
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

    /// Object counts for the catalog: software titles, EAs, policies, groups and the rest,
    /// the kinds with at least one object.
    private func catalogCounts() -> [(label: String, count: Int)] {
        Self.catalogKinds.compactMap { label, names in
            let count = loadJSONList(kinds: names).count
            return count > 0 ? (label, count) : nil
        }
    }
}

extension HtmlReport {
    /// A confirmed Protect-only workspace's inputs: the Protect agents. No Jamf Pro snapshot that
    /// is still in the data folder from before the workspace dropped Jamf Pro is read, and no
    /// daily summary: the newest can be a Jamf Pro day, and the sentences and header facts that
    /// read it (devices, stale Macs) are Jamf Pro figures.
    private func loadProtectOnlyInputs(for sections: Set<SectionID>) -> Inputs {
        var inputs = Inputs()
        inputs.protectOnly = true
        let agents = sections.contains(.protectAgents) || sections.contains(.needsAttention)
        if agents, protectDir != nil {
            inputs.protectAgentsFile = newestSnapshotURL(kind: "protect-computers")
            inputs.protectAgents = loadProtectAgents(reading: inputs.protectAgentsFile)
        }
        guard let dir = protectDir else { return inputs }
        let alerts = sections.contains(.protectAlerts) || sections.contains(.needsAttention)
        if alerts {
            // The rows come from the file the date names, read once.
            inputs.protectAlertsFile = newestProtectAlerts(dataDir: dir)
            let read = readProtectAlerts(dataDir: dir, reading: inputs.protectAlertsFile)
            inputs.protectAlertsRead = read
            switch read {
            case .notCollected: inputs.protectAlertsGap = .notCollected
            case .unreadable: inputs.protectAlertsGap = .unreadable
            case .rows(let rows):
                inputs.openProtectAlerts = rows.filter {
                    ProtectAlertRow.isOpen(status: $0["status"] as? String)
                }.count
            }
        }
        // The appendix's rows and the header's dates come from the files this report read.
        inputs.sources = protectSources(inputs)
        inputs.staleSources = staleSources(in: inputs.sources)
        return inputs
    }

    /// The Protect files a Protect-only report read, each dated by its own name.
    func protectSources(_ inputs: Inputs) -> [DataSource] {
        var sources: [DataSource] = []
        recordSource(
            "Protect agents", "protect-computers", inputs.protectAgentsFile,
            read: inputs.protectAgents.fileRead, into: &sources)
        recordSource(
            "Protect alerts", "protect-alerts", inputs.protectAlertsFile,
            read: inputs.protectAlertsFile != nil && inputs.protectAlertsGap == nil,
            into: &sources)
        return sources
    }

    /// The newest `protect-computers` file through this report's picker, measured once; the
    /// Protect agents section and the attention sentences both read it.
    func loadProtectAgents() -> ProtectAgentsInput {
        loadProtectAgents(
            reading: protectDir == nil ? nil : newestSnapshotURL(kind: "protect-computers"))
    }

    /// `picked` is the caller's pick, nil when it found none. It is not picked again: a file
    /// that arrived since would be read with no date to name it.
    func loadProtectAgents(reading picked: URL?) -> ProtectAgentsInput {
        guard let dir = protectDir else { return .notConfigured }
        guard let file = picked else {
            return BoundedFile.refusalSentence(forAnyOf: ["protect-computers"]) == nil
                ? .notCollected : .unreadable
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(
                file, kind: ["protect-computers"], inside: dir) else { return .unreadable }
        guard let rows = try? JSONDecoder().decode(
                  [ProtectComputerRow].self, from: data.nullAsEmptyList)
        else {
            BoundedFile.noteOtherRefusal(
                kind: "protect-computers", reason: BoundedFile.notAListReason)
            return .unreadable
        }
        AttentionLog.noteReadable(["protect-computers"])
        guard let result = ProtectAgentHealthLoader.load(
            dataDir: dir, computers: rows, computersFile: file) else { return .noComputers }
        return .health(result.health)
    }
}
