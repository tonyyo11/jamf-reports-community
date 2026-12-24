import Foundation

// MARK: - mSCP band snapshot (persisted in summary.json)

/// Per-baseline compliance band counts persisted in `summary.json`.
///
/// Optional in all summary files — old summaries decode cleanly without it.
/// Keys match the `ComplianceBandingService.Band` label lowercased (camelCase)
/// so they are stable even if the display labels change.
struct MSCPBandCounts: Codable, Sendable, Equatable {
    /// Devices with 0 failures.
    let pass: Int
    /// Devices with 1–10 failures.
    let low: Int
    /// Devices with 11–30 failures.
    let medLow: Int
    /// Devices with 31–50 failures.
    let medium: Int
    /// Devices with >50 failures.
    let high: Int
    /// Devices with no row for this baseline EA.
    let noData: Int

    /// Total device count (including No Data).
    var total: Int { pass + low + medLow + medium + high + noData }

    private enum CodingKeys: String, CodingKey {
        case pass, low, medLow, medium, high, noData
    }
}

struct DailySummary: Codable, Identifiable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case date, totalDevices, fileVaultPct, compliancePct, staleCount,
             osCurrentPct, crowdstrikePct, patchPct, source, provenance,
             // v3.5 fleet-health expansion (all optional for backward compat)
             sipPct, firewallPct, gatekeeperPct, secureBootPct, bootstrapPct,
             xprotectPct, cvePct, mscpScorePct, securityScore,
             actionItemsP0, actionItemsP1, actionItemsP2,
             noBaselineActive,
             // True when compliancePct is the control-gap proxy (FileVault/SIP/
             // Firewall/Gatekeeper all passing) rather than a real compliance
             // EA / mSCP failure count. UI labels the metric accordingly.
             complianceIsProxy,
             // Per-baseline band counts for mSCP/STIG compliance trend charts.
             // Key = baseline name; value = band distribution for that date.
             mscpBands,
             // S4: baseline display name -> its failures_count_column (EA name).
             // Stable identity that bridges a baseline rename in multi-baseline orgs.
             mscpBandColumns,
             // R4: which of the digest's input kinds came from this collect
             // (live), an older snapshot (cache), or nowhere (absent).
             collectionSources,
             // Mobile device count for the Overview's "Devices" tile.
             mobileDeviceCount,
             // 2.7.0: which machine produced this day's data. Only written on a
             // shared workspace, where "whose collect was this?" is a real
             // diagnostic question — one Mac with a stale CSV or a misconfigured
             // tenant otherwise poisons a pooled history invisibly.
             collectedByHost,
             // How `patchPct` was computed. Absent on a summary written before
             // the device-weighted definition (epic #207 C1).
             patchPctBasis,
             // Which inputs `securityScore` was computed from (epic #207 H1).
             securityScoreBasis,
             // Every configured agent's coverage, by name (`crowdstrikePct` is the agent the
             // score counts as EDR).
             securityAgentCoverage,
             // The mobile devices' own figures, apart from the Mac fields (mobile spec 4.2).
             mobile,
             // Environment model P9: products that landed, Protect figures, aggregate maps.
             products, protectComputerCount, protectMatched, protectOpenAlerts,
             protectAlertCounts, securityCloudDeviceCount, securityCloudMatched,
             // Wave E: Protect agent currency (`ProtectAgentHealth`).
             protectSignaturesBehind, protectAgentBehind, protectDisconnected,
             securityCloudRiskCounts, osMajorCounts, modelFamilyCounts, mobileFormFactorCounts,
             lastSeenBuckets,
             // Server health (wave A): credential expiries as text, and the notification count.
             serverCredentialExpiries, jamfProNotificationCount, lapsPendingCount,
             adeSyncFailingCount,
             // Management Health's per-Mac section findings (batch 2), Jamf Pro only.
             macsIdentityCertExpiringCount, macsMultipleAdminsCount, macsLowDiskCount,
             // The four management shares and the definition they were counted under.
             management,
             // Deployment health (wave C): rows judged and at a level, with the levels used.
             appInstallersHealth, patchPolicyHealth,
             // Wave B2: what changed since the newest earlier-day snapshot.
             changes,
             // 2.13: the stale rule `staleCount` was measured under, and the Macs by stale
             // age, so a changed threshold recounts the day.
             staleRule, staleAges,
             // 2.13: the snapshot and instant the stale count was measured at.
             staleSource,
             // Devices per exact OS version ("macOS 26.3.1"); absent on days written before it.
             osVersionCounts,
             // 3.0: which devices the figures counted; written only while unmanaged devices
             // are left out, so a day without it counted the whole fleet.
             fleetScope,
             // 3.0: the figures kept from an earlier run, so a rule on today's figure skips
             // them; absent on a day that kept none and on days written before it.
             matchesCarried
    }

    var id: String { date }
    let date: String
    let totalDevices: Int
    /// Omitted when source data is absent or fails to decode; nil propagates to
    /// TrendStore so the chart skips the point rather than emitting a misleading 0%.
    let fileVaultPct: Double?
    /// Omitted by Python when the source is `"jamf-cli"` (CSV-only metric).
    /// Decoded as nil so `TrendStore.values(metric:)` skips the point rather
    /// than emitting a misleading 0%.
    let compliancePct: Double?
    /// Omitted when `device-compliance` was never collected — unknown is not
    /// zero. Surfaces render "—" and the stability index drops the stale
    /// component rather than treating an unmeasured fleet as fully fresh.
    private(set) var staleCount: Int?
    /// The rule `staleCount` was measured under; nil on a summary written before 2.13, whose
    /// rule is unknown.
    private(set) var staleRule: RecordedStaleRule?
    /// The Macs by stale age under `staleRule`'s basis; `TrendStore.resolvingStale` reads the
    /// count under today's threshold from it.
    private(set) var staleAges: StaleAgeCounts?
    /// The snapshot and instant `staleCount` was measured at; nil before 2.13 and on a day
    /// with no `device-compliance` snapshot to name.
    private(set) var staleSource: StaleSource?
    /// Omitted when source data is absent or fails to decode; nil propagates to
    /// TrendStore so the chart skips the point rather than emitting a misleading 0%.
    let osCurrentPct: Double?
    /// Omitted by Python when the source is `"jamf-cli"` (CSV-only metric).
    private(set) var crowdstrikePct: Double?
    /// Omitted when source data is absent or fails to decode; nil propagates to
    /// TrendStore so the chart skips the point rather than emitting a misleading 0%.
    private(set) var patchPct: Double?
    let source: String
    /// Optional run provenance (run-ID, jamf-cli version, tenant URL, operator).
    /// Absent in legacy Python-emitted summaries; present in Swift-emitted ones.
    private(set) var provenance: Provenance?

    // v3.5 fleet-health metric expansion. All optional — absent in pre-expansion
    // summaries and absent from data sources that cannot derive them.
    let sipPct: Double?
    let firewallPct: Double?
    let gatekeeperPct: Double?
    let secureBootPct: Double?
    let bootstrapPct: Double?
    let xprotectPct: Double?
    let cvePct: Double?
    let mscpScorePct: Double?
    /// Weighted composite from `SecurityScoreCalculator` (0–100).
    let securityScore: Double?
    /// P0 = required immediate action (FV/SIP/Firewall failures).
    let actionItemsP0: Int?
    /// P1 = routine remediation (CrowdStrike/XProtect failures).
    let actionItemsP1: Int?
    let actionItemsP2: Int?
    /// Active devices (≤30d check-in) with `No Baseline Set` mSCP version.
    let noBaselineActive: Int?
    /// True when `compliancePct` is the control-gap proxy rather than a real
    /// compliance EA / mSCP source. Absent (nil) in legacy summaries.
    let complianceIsProxy: Bool?
    /// Per-baseline mSCP band counts for trend charts.
    /// Key = baseline name (e.g. "NIST 800-53r5"). Absent in legacy summaries.
    let mscpBands: [String: MSCPBandCounts]?
    /// Baseline display name -> its `failures_count_column` (EA name), parallel
    /// to `mscpBands`. The stable identity used to bridge a baseline rename in
    /// multi-baseline orgs. Absent in legacy summaries.
    let mscpBandColumns: [String: String]?
    /// Per-input-kind provenance of this digest: kind -> "live" | "cache" |
    /// "absent". Absent in legacy summaries and generate-time rewrites.
    var collectionSources: [String: String]?
    /// Device count from the newest `mobile-devices-list` snapshot at collect
    /// time. Omitted when the mobile-devices snapshot is absent or fails to
    /// decode — unknown is not zero, and every summary already records the
    /// computer count (`totalDevices`) retroactively, so this field is the
    /// only piece needed to answer "how many managed Macs/mobile devices did
    /// we have on <past date>" from history.
    let mobileDeviceCount: Int?
    /// Machine that collected this day's data. Present only on a shared
    /// workspace; nil everywhere else, where the answer is trivially "this Mac".
    private(set) var collectedByHost: String?
    /// `deviceWeightedPatchBasis` when `patchPct` is `Σ on_latest / Σ total` over the
    /// titles that have devices. Nil on a summary written before 2.9, whose `patchPct`
    /// is the unweighted mean of each title's percentage — the two do not compare.
    private(set) var patchPctBasis: String?
    /// The metrics `securityScore` weighed, by `SecurityScore.Metric` raw value in score
    /// order, comma-separated (`SecurityScoreInputs.basis`). Nil on a summary written before
    /// 2.9, which scored FileVault, SIP and Firewall only; two scores compare only when the
    /// bases are equal.
    let securityScoreBasis: String?
    /// Percent of the fleet each configured `security_agents` entry reports connected, by
    /// agent name: `SecurityAgentCoverage` over `totalDevices`, one decimal, like
    /// `crowdstrikePct` (which is the entry the score counts as EDR, and stays for older
    /// readers). An agent no Mac reports is absent, not 0. Nil on a summary written before 2.9.
    private(set) var securityAgentCoverage: [String: Double]?
    /// Every device that is not a Mac (`MobileSummary`). Nil when the environment has no mobile
    /// devices or on a summary written before 2.11; `TrendStore` backfills recent days.
    private(set) var mobile: MobileSummary?
    /// Slot names whose collect landed a source that day, sorted (P9-R1). Nil before P9.
    private(set) var products: [String]?
    /// Jamf Protect figures (P9-R2); nil when Protect is absent or nothing measured them.
    private(set) var protectComputerCount: Int?
    private(set) var protectMatched: MobileSummary.Share?
    private(set) var protectOpenAlerts: Int?
    private(set) var protectAlertCounts: [String: Int]?
    /// Protect Macs behind the published signatures, behind the installer, and disconnected
    /// over a day (`ProtectAgentHealth`); nil when not measured or no Mac could be judged.
    private(set) var protectSignaturesBehind: MobileSummary.Share?
    private(set) var protectAgentBehind: MobileSummary.Share?
    private(set) var protectDisconnected: MobileSummary.Share?
    /// Jamf Security Cloud figures (P12); nil when it is absent or its risk list was not read.
    /// `securityCloudMatched` is rows matched to this environment's inventory over rows with an
    /// `externalId`; `securityCloudRiskCounts` is by lower-cased `riskCategory`.
    private(set) var securityCloudDeviceCount: Int?
    private(set) var securityCloudMatched: MobileSummary.Share?
    private(set) var securityCloudRiskCounts: [String: Int]?
    /// Aggregate maps (P9-R3); a key with no devices is left out, no devices means nil.
    private(set) var osMajorCounts: [String: Int]?
    /// `osMajorCounts` by exact version ("macOS 26.3.1", "iPadOS 18.6"); each platform's
    /// versions sum to its majors. Nil on a summary written before the field existed.
    private(set) var osVersionCounts: [String: Int]?
    private(set) var modelFamilyCounts: [String: Int]?
    private(set) var mobileFormFactorCounts: [String: Int]?
    private(set) var lastSeenBuckets: LastSeenBuckets?
    /// The Jamf Pro server's credential expiries by key (`ca`, `ade:<id>`, `vpp:<id>`); nil until
    /// measured.
    private(set) var serverCredentialExpiries: [String: CredentialExpiryEntry]?
    /// Jamf Pro notifications this login sees; nil unless the kind landed that day.
    private(set) var jamfProNotificationCount: Int?
    /// Local admin passwords waiting for rotation (opt-in); nil unless the kind landed that day.
    private(set) var lapsPendingCount: Int?
    /// ADE instances whose newest sync is failing; set only when that kind landed.
    private(set) var adeSyncFailingCount: Int?
    /// Management Health's "Identity certificate expiring", "More than one local admin" and
    /// boot volume at warning or critical Macs (`ManagementSummaryFigures`); nil until measured.
    private(set) var macsIdentityCertExpiringCount: Int?
    private(set) var macsMultipleAdminsCount: Int?
    private(set) var macsLowDiskCount: Int?
    /// Management Health's four shares of managed Macs (`ManagementSummary`); nil until measured.
    private(set) var management: ManagementSummary?
    /// App Installers deployments as judged on this day; nil unless the kind landed that day.
    private(set) var appInstallersHealth: DeploymentSummaryGroup?
    /// Patch policies as judged on this day; nil unless the kind landed that day.
    private(set) var patchPolicyHealth: DeploymentSummaryGroup?
    /// What changed since the newest earlier-day snapshot (wave B2); nil on a summary no
    /// routed collect measured it for.
    var changes: FleetChangeSummary?
    /// Which devices this day's figures counted, set only while `devices.exclude_unmanaged` is
    /// on. Nil is the whole fleet and is never back-filled; `scopeBasis(_:)` is the one reader
    /// every comparison uses, beside (never inside) a metric's own basis.
    private(set) var fleetScope: RecordedFleetScope?
    /// Which of `protectMatched` and `securityCloudMatched` this day kept from an earlier run
    /// instead of measuring (`CarriedMatches`); nil when it kept none.
    private(set) var matchesCarried: CarriedMatches?

    /// Value of `patchPctBasis` for the device-weighted definition.
    static let deviceWeightedPatchBasis = "device"

    /// This day for Present: the fields that name a Mac, a person, a tenant or a credential are
    /// cleared (`collectedByHost`, `provenance`) or renamed (`serverCredentialExpiries` keys become
    /// `credential-1…n` in key order), and `staleSource`, a snapshot file name nothing in Present
    /// reads, is cleared. `DailySummaryPresentingTests` classifies every stored field.
    func forPresenting() -> DailySummary {
        var presented = self
        presented.collectedByHost = nil
        presented.provenance = nil
        presented.staleSource = nil
        if let expiries = serverCredentialExpiries {
            let ordered = expiries.sorted { $0.key < $1.key }
            presented.serverCredentialExpiries = Dictionary(
                uniqueKeysWithValues: ordered.enumerated().map {
                    ("credential-\($0.offset + 1)", $0.element.value)
                })
        }
        return presented
    }

    /// This day's stale count under `rule`, read from its `staleAges` (or from `ages` measured
    /// again from its snapshot); nil when they cannot answer the rule.
    func recountingStale(under rule: StaleRule, ages: StaleAgeCounts? = nil) -> DailySummary? {
        guard let recordedCount = staleCount, let ages = ages ?? staleAges,
              let count = ages.count(atDays: rule.days) else { return nil }
        // The day's own ages must give back the count it recorded: a damaged part decodes to
        // empty, and an empty one would recount a stale fleet to 0.
        if ages == staleAges, let recorded = staleRule?.rule,
           ages.count(atDays: recorded.days) != recordedCount { return nil }
        var recounted = self
        recounted.staleCount = count
        recounted.staleRule = RecordedStaleRule(rule)
        recounted.staleAges = ages
        return recounted
    }

    /// This day with its ages as a build before the active verdict recorded them: the stale
    /// figures stay, and Active reads `totalDevices` minus `staleCount`
    /// (`TrendStore.resolvingStale`'s once-only walk).
    func withoutActivity() -> DailySummary {
        guard let ages = staleAges, ages != ages.withoutActivity else { return self }
        var older = self
        older.staleAges = ages.withoutActivity
        return older
    }

    /// This day on the device-weighted patch definition, with `patchPct` replaced by the
    /// figure re-derived from its `patch-status` snapshot (`TrendStore.resolvingPatch`).
    func withDeviceWeightedPatch(_ pct: Double) -> DailySummary {
        var resolved = self
        resolved.patchPct = pct
        resolved.patchPctBasis = Self.deviceWeightedPatchBasis
        return resolved
    }

    /// `date` as a day, parsed once at construction: Trends reads it per point per redraw.
    /// `.distantPast` for a summary whose date is not a day.
    let parsedDate: Date

    private static func day(_ text: String) -> Date {
        SummaryJSONParser.dateFormatter.date(from: text) ?? Date.distantPast
    }

    /// This summary with every value it lacks taken from `older`, the same day's earlier
    /// summary: a rebuild from the newest snapshots must not turn a value known this morning
    /// into nil because this run did not fetch its source. Values that belong together move
    /// together (a figure and its basis; the compliance figure, its bands and its proxy flag),
    /// and real mSCP compliance is never replaced by the control-gap proxy. A value this
    /// summary has always wins, and so do `date`, `totalDevices` and `source`;
    /// `collectionSources` is left to the caller (`ReportEngine.mergedSources`).
    /// This day with per-agent coverage taken from its dated `ea-results` snapshot
    /// (`TrendStore.resolvingAgentCoverage`), for a summary written before the app recorded
    /// it. A value the summary already has wins; `edrAgent` fills `crowdstrikePct` when that
    /// is missing too.
    func withBackfilledAgentCoverage(
        _ coverage: [String: Double], edrAgent: String?
    ) -> DailySummary {
        var resolved = self
        resolved.securityAgentCoverage = coverage.merging(
            securityAgentCoverage ?? [:]) { _, own in own }
        if crowdstrikePct == nil, let edrAgent { resolved.crowdstrikePct = coverage[edrAgent] }
        return resolved
    }

    /// This day with `mobile` taken from its dated `mobile-devices-list` snapshot
    /// (`TrendStore.resolvingMobile`), for a summary written without it.
    /// A day from before 2.13 with the rule it is taken to have been counted under.
    func assumingStaleRule(_ rule: StaleRule) -> DailySummary {
        guard staleCount != nil, staleRule == nil else { return self }
        var resolved = self
        resolved.staleRule = RecordedStaleRule(rule)
        return resolved
    }

    /// A mobile stale count from before 2.13, which records no threshold, with the threshold
    /// it is taken to have been counted at.
    func assumingMobileStaleDays(_ days: Int) -> DailySummary {
        guard var figures = mobile, figures.stale != nil, figures.staleDays == nil else {
            return self
        }
        figures.staleDays = days
        var resolved = self
        resolved.mobile = figures
        return resolved
    }

    /// This day with its mobile stale counts at `threshold` days, the pool's and each
    /// platform's, read from their `staleAges`; nil when there is none or it cannot answer.
    func recountingMobileStale(atDays threshold: Int) -> DailySummary? {
        guard let figures = mobile?.recountingStale(atDays: threshold) else { return nil }
        var resolved = self
        resolved.mobile = figures
        return resolved
    }

    func withBackfilledMobile(_ figures: MobileSummary) -> DailySummary {
        var resolved = self
        resolved.mobile = mobile ?? figures
        return resolved
    }

    /// Names a match share as kept from an earlier run (`true`) or measured by this one
    /// (`false`); a share left as `nil` keeps its mark. Only a share the day holds stays marked.
    private mutating func setCarried(protect: Bool? = nil, securityCloud: Bool? = nil) {
        var marks = matchesCarried ?? CarriedMatches()
        if let protect { marks.protect = protect }
        if let securityCloud { marks.securityCloud = securityCloud }
        matchesCarried = marks.holding(
            protect: protectMatched != nil, securityCloud: securityCloudMatched != nil,
            securityScore: securityScore != nil)
    }

    /// Each agent's coverage: this run's where it measured the agent, else the earlier one's.
    private func mergedAgentCoverage(_ older: [String: Double]?) -> [String: Double]? {
        guard let older else { return securityAgentCoverage }
        let merged = older.merging(securityAgentCoverage ?? [:]) { _, new in new }
        return merged.isEmpty ? nil : merged
    }

    /// This summary with `products` unioned in (nil leaves it) and the four Protect fields
    /// replaced by each group of `protect` that this run measured. A match this run withheld
    /// (`matchWithheld`) or landed no rows for was not measured, so the earlier share stays,
    /// marked, beside the new count.
    func withEnvironment(
        products added: [String]?, protect: ProtectSummaryFigures?,
        securityCloud: SecurityCloudSummaryFigures? = nil,
        serverHealth: ServerHealthSummaryFigures? = nil,
        deployments: [DeploymentHealth.Source: DeploymentSummaryGroup]? = nil,
        management: ManagementSummaryFigures? = nil
    ) -> DailySummary {
        var resolved = self
        if let added { resolved.products = Array(Set(products ?? []).union(added)).sorted() }
        if let computers = protect?.computers {
            resolved.protectComputerCount = computers.count
            if !computers.matchWithheld { resolved.protectMatched = computers.matched }
            resolved.setCarried(protect: computers.matchWithheld)
        } else {
            resolved.setCarried(protect: true)
        }
        if let alerts = protect?.alerts {
            resolved.protectOpenAlerts = alerts.open
            resolved.protectAlertCounts = alerts.counts
        }
        // Each finding this run measured replaces the earlier one, even when it could not be
        // judged; one it did not measure keeps the earlier value (as `protectMatched` does).
        if let agent = protect?.agent {
            if let measured = agent.signaturesBehind {
                resolved.protectSignaturesBehind = measured.share
            }
            if let measured = agent.agentBehind { resolved.protectAgentBehind = measured.share }
            if let measured = agent.disconnected { resolved.protectDisconnected = measured.share }
        }
        if let securityCloud {
            resolved.securityCloudDeviceCount = securityCloud.count
            if !securityCloud.matchWithheld {
                resolved.securityCloudMatched = securityCloud.matched
            }
            resolved.setCarried(securityCloud: securityCloud.matchWithheld)
            resolved.securityCloudRiskCounts = securityCloud.riskCounts
        } else {
            resolved.setCarried(securityCloud: true)
        }
        if let health = serverHealth, let expiries = health.expiries {
            // A measured ADE or volume purchasing list replaces every earlier key of its prefix;
            // `ca` stands unless re-measured.
            let earlier = (resolved.serverCredentialExpiries ?? [:])
                .filter { !(health.ssoMeasured && $0.key == "sso") }
                .filter { !(health.adeMeasured && $0.key.hasPrefix("ade:")) }
                .filter { !(health.vppMeasured && $0.key.hasPrefix(ServerHealth.vppKeyPrefix)) }
            let merged = earlier.merging(expiries) { $1 }
            resolved.serverCredentialExpiries = merged.isEmpty ? nil : merged
        }
        if let count = serverHealth?.notificationCount { resolved.jamfProNotificationCount = count }
        if let count = serverHealth?.lapsPendingCount { resolved.lapsPendingCount = count }
        if let count = serverHealth?.adeSyncFailingCount { resolved.adeSyncFailingCount = count }
        // Each count this run measured replaces the earlier one; one it did not keeps it.
        if let count = management?.identityCertExpiringCount {
            resolved.macsIdentityCertExpiringCount = count
        }
        if let count = management?.multipleAdminsCount { resolved.macsMultipleAdminsCount = count }
        if let count = management?.lowDiskCount { resolved.macsLowDiskCount = count }
        // The four shares come from one snapshot read, so a measured object replaces the day's
        // whole: a share absent today was not reported today, and yesterday's must not stand
        // beside today's under one definition.
        if let measured = management?.management { resolved.management = measured }
        // Each group this run measured replaces that group only; the other keeps its own.
        if let group = deployments?[.appInstallers] { resolved.appInstallersHealth = group }
        if let group = deployments?[.patchPolicy] { resolved.patchPolicyHealth = group }
        return resolved
    }

    /// A population figure is never taken across a change of scope: when the two days counted a
    /// population over different devices (`scopeDiffers`), nothing of that population comes from
    /// `older`, only whole-fleet aggregates fill, and `fleetScope` is always this run's (nil
    /// included), so the figures and the marker that describes them stay one day's. The same
    /// for a population this run measured as empty (`withholds`): its nil figures say none is
    /// kept, so the morning's would sit beside a count of zero. A match share (Protect, Security
    /// Cloud) is also kept only from a day that left out as many devices
    /// (`RecordedFleetScope.sameDevicesLeftOut`, which compares counts, not which devices):
    /// finalize may withhold a new match, and the share it keeps was counted over as many
    /// left-out devices as the marker beside it names.
    /// `keepingOlderScore`: this run could not measure a factor `older`'s score counted.
    func filling(
        from older: DailySummary, keepingOlderScore: Bool = false
    ) -> DailySummary {
        let differs = withholds(from: older)
        let olderIsReal = older.complianceIsProxy == false && complianceIsProxy != false
        // Compliance counts whole fleet on both days (`ScopeReach.none`), so a flip never blocks it.
        let olderComplianceWins = older.compliancePct != nil
            && (compliancePct == nil || olderIsReal)
        let patchFromOlder = patchPct == nil
        let staleFromOlder = staleCount == nil && !differs.macs
        let scoreFromOlder = !differs.security
            && (securityScore == nil || keepingOlderScore && older.securityScore != nil)
        let olderMacs = differs.macs ? nil : older
        let olderSecurity = differs.security ? nil : older
        let olderMobile = differs.mobile ? nil : older
        // Only the Mac part counts Macs; the benchmark and patch parts stand on their own.
        let olderChanges = differs.macs ? older.changes?.withoutComputers : older.changes
        // A share this run did not measure is kept from `older`, so it is marked whatever
        // `older` said; this day's own share keeps this day's mark. A run that withheld the match
        // marks it in `withEnvironment`, a run that measured it clears the mark there.
        // A run that could not read `computers` has no Macs to compare: finalize withholds its
        // matches and the day's earlier share stands (`ignoringMacs`).
        let macsUnread = fleetScope?.computersUnreadable == true
        let protectShare = protectMatched ?? (
            RecordedFleetScope.sameDevicesLeftOut(
                fleetScope, older.fleetScope, mobile: false, ignoringMacs: macsUnread)
                ? olderMacs?.protectMatched : nil)
        let securityCloudShare = securityCloudMatched
            ?? (differs.macs || differs.mobile
                || !RecordedFleetScope.sameDevicesLeftOut(
                    fleetScope, older.fleetScope, mobile: true, ignoringMacs: macsUnread)
                ? nil : older.securityCloudMatched)
        let carried = CarriedMatches(
            protect: protectMatched == nil
                ? protectShare != nil : matchesCarried?.protect ?? false,
            securityCloud: securityCloudMatched == nil
                ? securityCloudShare != nil : matchesCarried?.securityCloud ?? false,
            securityScore: scoreFromOlder || matchesCarried?.securityScore == true)
        // A breakdown comes with its total, never beside the other day's: the range check
        // rejects counts above the total. A `{met, of}` share stands alone.
        let protectAlertsFromOlder = protectOpenAlerts == nil && protectAlertCounts == nil
        let securityCloudFromOlder = securityCloudDeviceCount == nil
            && securityCloudRiskCounts == nil
        return DailySummary(
            date: date,
            totalDevices: totalDevices,
            fileVaultPct: fileVaultPct ?? olderSecurity?.fileVaultPct,
            compliancePct: olderComplianceWins ? older.compliancePct : compliancePct,
            staleCount: staleFromOlder ? older.staleCount : staleCount,
            osCurrentPct: osCurrentPct ?? olderMacs?.osCurrentPct,
            crowdstrikePct: crowdstrikePct ?? older.crowdstrikePct,
            patchPct: patchFromOlder ? older.patchPct : patchPct,
            source: source,
            provenance: provenance ?? older.provenance,
            sipPct: sipPct ?? olderSecurity?.sipPct,
            firewallPct: firewallPct ?? olderSecurity?.firewallPct,
            gatekeeperPct: gatekeeperPct ?? olderSecurity?.gatekeeperPct,
            secureBootPct: secureBootPct ?? olderSecurity?.secureBootPct,
            bootstrapPct: bootstrapPct ?? olderSecurity?.bootstrapPct,
            xprotectPct: xprotectPct ?? olderSecurity?.xprotectPct,
            cvePct: cvePct ?? olderSecurity?.cvePct,
            mscpScorePct: olderComplianceWins
                ? older.mscpScorePct : mscpScorePct ?? older.mscpScorePct,
            securityScore: scoreFromOlder ? older.securityScore : securityScore,
            actionItemsP0: actionItemsP0 ?? older.actionItemsP0,
            actionItemsP1: actionItemsP1 ?? older.actionItemsP1,
            actionItemsP2: actionItemsP2 ?? older.actionItemsP2,
            noBaselineActive: noBaselineActive ?? older.noBaselineActive,
            complianceIsProxy: olderComplianceWins ? older.complianceIsProxy : complianceIsProxy,
            mscpBands: olderComplianceWins ? older.mscpBands : mscpBands ?? older.mscpBands,
            mscpBandColumns: olderComplianceWins
                ? older.mscpBandColumns : mscpBandColumns ?? older.mscpBandColumns,
            collectionSources: collectionSources,
            mobileDeviceCount: mobileDeviceCount ?? olderMobile?.mobileDeviceCount,
            collectedByHost: collectedByHost ?? older.collectedByHost,
            patchPctBasis: patchFromOlder ? older.patchPctBasis : patchPctBasis,
            securityScoreBasis: scoreFromOlder ? older.securityScoreBasis : securityScoreBasis,
            securityAgentCoverage: mergedAgentCoverage(older.securityAgentCoverage),
            mobile: mobile.map { $0.filling(from: olderMobile?.mobile) } ?? olderMobile?.mobile,
            products: products.map { Array(Set($0).union(older.products ?? [])).sorted() }
                ?? older.products,
            protectComputerCount: protectComputerCount ?? older.protectComputerCount,
            protectMatched: protectShare,
            protectOpenAlerts: protectAlertsFromOlder ? older.protectOpenAlerts : protectOpenAlerts,
            protectAlertCounts: protectAlertsFromOlder
                ? older.protectAlertCounts : protectAlertCounts,
            protectSignaturesBehind: protectSignaturesBehind ?? older.protectSignaturesBehind,
            protectAgentBehind: protectAgentBehind ?? older.protectAgentBehind,
            protectDisconnected: protectDisconnected ?? older.protectDisconnected,
            securityCloudDeviceCount: securityCloudFromOlder
                ? older.securityCloudDeviceCount : securityCloudDeviceCount,
            // The share counts Macs and mobile devices both, so either population's scope or an
            // empty measurement of it stops the older share.
            securityCloudMatched: securityCloudShare,
            securityCloudRiskCounts: securityCloudFromOlder
                ? older.securityCloudRiskCounts : securityCloudRiskCounts,
            osMajorCounts: Self.mergedByPlatform(
                osMajorCounts, older.osMajorCounts, macs: !differs.macs, mobile: !differs.mobile),
            modelFamilyCounts: modelFamilyCounts ?? olderMacs?.modelFamilyCounts,
            mobileFormFactorCounts: mobileFormFactorCounts ?? olderMobile?.mobileFormFactorCounts,
            lastSeenBuckets: mergedLastSeen(
                older.lastSeenBuckets, macs: !differs.macs, mobile: !differs.mobile),
            serverCredentialExpiries: serverCredentialExpiries ?? older.serverCredentialExpiries,
            jamfProNotificationCount: jamfProNotificationCount ?? older.jamfProNotificationCount,
            lapsPendingCount: lapsPendingCount ?? older.lapsPendingCount,
            adeSyncFailingCount: adeSyncFailingCount ?? older.adeSyncFailingCount,
            macsIdentityCertExpiringCount: macsIdentityCertExpiringCount
                ?? older.macsIdentityCertExpiringCount,
            macsMultipleAdminsCount: macsMultipleAdminsCount ?? older.macsMultipleAdminsCount,
            macsLowDiskCount: macsLowDiskCount ?? older.macsLowDiskCount,
            // Unscoped: Management Health already leaves out every unmanaged Mac, so the object
            // fills from `older` on either side of a scope change, whole.
            management: management ?? older.management,
            appInstallersHealth: appInstallersHealth ?? older.appInstallersHealth,
            patchPolicyHealth: patchPolicyHealth ?? older.patchPolicyHealth,
            changes: changes.map { $0.filling(from: olderChanges) } ?? olderChanges,
            // The rule and ages travel with the count they describe.
            staleRule: staleFromOlder ? older.staleRule : staleRule,
            staleAges: staleFromOlder ? older.staleAges : staleAges,
            staleSource: staleFromOlder ? older.staleSource : staleSource,
            osVersionCounts: Self.mergedByPlatform(
                osVersionCounts, older.osVersionCounts, macs: !differs.macs, mobile: !differs.mobile),
            matchesCarried: carried,
            fleetScope: fleetScope
        )
    }

    /// Per platform group: a group this run measured replaces the older one, a group it did not
    /// measure keeps the older keys (Mac keys start "macOS"; every other key is mobile).
    /// `macs` and `mobile` say whether the older day counted that group over the same devices;
    /// a group it did not is never taken from it.
    private static func mergedByPlatform(
        _ current: [String: Int]?, _ older: [String: Int]?, macs: Bool = true, mobile: Bool = true
    ) -> [String: Int]? {
        func isMac(_ key: String) -> Bool { key.hasPrefix("macOS") }
        let usable = macs && mobile ? older : older?.filter { isMac($0.key) ? macs : mobile }
        // No device of either kind to count is nil, never an empty object in the file.
        guard let current else { return usable?.isEmpty == true ? nil : usable }
        var merged = current
        let hasMac = current.keys.contains(where: isMac)
        let hasMobile = current.keys.contains { !isMac($0) }
        for (key, count) in usable ?? [:] where isMac(key) ? !hasMac : !hasMobile {
            merged[key] = count
        }
        return merged
    }

    /// The computers and mobile halves each fall back to the older summary's half.
    private func mergedLastSeen(
        _ older: LastSeenBuckets?, macs: Bool = true, mobile: Bool = true
    ) -> LastSeenBuckets? {
        let macsOlder = macs ? older?.computers : nil
        let mobileOlder = mobile ? older?.mobile : nil
        let platformsOlder = mobile ? older?.mobilePlatforms : nil
        guard let current = lastSeenBuckets else {
            if macs && mobile { return older }
            guard macsOlder != nil || mobileOlder != nil || platformsOlder != nil else { return nil }
            return LastSeenBuckets(
                computers: macsOlder, mobile: mobileOlder, mobilePlatforms: platformsOlder)
        }
        return LastSeenBuckets(
            computers: current.computers ?? macsOlder,
            mobile: current.mobile ?? mobileOlder,
            // The platforms travel with the mobile half they split.
            mobilePlatforms: current.mobile == nil
                ? platformsOlder : current.mobilePlatforms)
    }

    init(
        date: String,
        totalDevices: Int,
        fileVaultPct: Double?,
        compliancePct: Double?,
        staleCount: Int?,
        osCurrentPct: Double?,
        crowdstrikePct: Double?,
        patchPct: Double?,
        source: String = "demo",
        provenance: Provenance? = nil,
        sipPct: Double? = nil,
        firewallPct: Double? = nil,
        gatekeeperPct: Double? = nil,
        secureBootPct: Double? = nil,
        bootstrapPct: Double? = nil,
        xprotectPct: Double? = nil,
        cvePct: Double? = nil,
        mscpScorePct: Double? = nil,
        securityScore: Double? = nil,
        actionItemsP0: Int? = nil,
        actionItemsP1: Int? = nil,
        actionItemsP2: Int? = nil,
        noBaselineActive: Int? = nil,
        complianceIsProxy: Bool? = nil,
        mscpBands: [String: MSCPBandCounts]? = nil,
        mscpBandColumns: [String: String]? = nil,
        collectionSources: [String: String]? = nil,
        mobileDeviceCount: Int? = nil,
        collectedByHost: String? = nil,
        patchPctBasis: String? = nil,
        securityScoreBasis: String? = nil,
        securityAgentCoverage: [String: Double]? = nil,
        mobile: MobileSummary? = nil,
        products: [String]? = nil,
        protectComputerCount: Int? = nil,
        protectMatched: MobileSummary.Share? = nil,
        protectOpenAlerts: Int? = nil,
        protectAlertCounts: [String: Int]? = nil,
        protectSignaturesBehind: MobileSummary.Share? = nil,
        protectAgentBehind: MobileSummary.Share? = nil,
        protectDisconnected: MobileSummary.Share? = nil,
        securityCloudDeviceCount: Int? = nil,
        securityCloudMatched: MobileSummary.Share? = nil,
        securityCloudRiskCounts: [String: Int]? = nil,
        osMajorCounts: [String: Int]? = nil,
        modelFamilyCounts: [String: Int]? = nil,
        mobileFormFactorCounts: [String: Int]? = nil,
        lastSeenBuckets: LastSeenBuckets? = nil,
        serverCredentialExpiries: [String: CredentialExpiryEntry]? = nil,
        jamfProNotificationCount: Int? = nil,
        lapsPendingCount: Int? = nil,
        adeSyncFailingCount: Int? = nil,
        macsIdentityCertExpiringCount: Int? = nil,
        macsMultipleAdminsCount: Int? = nil,
        macsLowDiskCount: Int? = nil,
        management: ManagementSummary? = nil,
        appInstallersHealth: DeploymentSummaryGroup? = nil,
        patchPolicyHealth: DeploymentSummaryGroup? = nil,
        changes: FleetChangeSummary? = nil,
        staleRule: RecordedStaleRule? = nil,
        staleAges: StaleAgeCounts? = nil,
        staleSource: StaleSource? = nil,
        osVersionCounts: [String: Int]? = nil,
        matchesCarried: CarriedMatches? = nil,
        fleetScope: RecordedFleetScope? = nil
    ) {
        self.fleetScope = fleetScope
        self.matchesCarried = matchesCarried?.holding(
            protect: protectMatched != nil, securityCloud: securityCloudMatched != nil,
            securityScore: securityScore != nil)
        self.changes = changes
        // A rule or ages without the count they describe say nothing.
        self.staleRule = staleCount == nil ? nil : staleRule
        self.staleAges = staleCount == nil ? nil : staleAges
        self.staleSource = staleCount == nil ? nil : staleSource
        self.date = date
        parsedDate = Self.day(date)
        self.totalDevices = totalDevices
        self.fileVaultPct = fileVaultPct
        self.compliancePct = compliancePct
        self.staleCount = staleCount
        self.osCurrentPct = osCurrentPct
        self.crowdstrikePct = crowdstrikePct
        self.patchPct = patchPct
        self.source = source
        self.provenance = provenance
        self.sipPct = sipPct
        self.firewallPct = firewallPct
        self.gatekeeperPct = gatekeeperPct
        self.secureBootPct = secureBootPct
        self.bootstrapPct = bootstrapPct
        self.xprotectPct = xprotectPct
        self.cvePct = cvePct
        self.mscpScorePct = mscpScorePct
        self.securityScore = securityScore
        self.actionItemsP0 = actionItemsP0
        self.actionItemsP1 = actionItemsP1
        self.actionItemsP2 = actionItemsP2
        self.noBaselineActive = noBaselineActive
        self.complianceIsProxy = complianceIsProxy
        self.mscpBands = mscpBands
        self.mscpBandColumns = mscpBandColumns
        self.collectionSources = collectionSources
        self.mobileDeviceCount = mobileDeviceCount
        self.collectedByHost = collectedByHost
        self.patchPctBasis = patchPctBasis
        self.securityScoreBasis = securityScoreBasis
        self.securityAgentCoverage = securityAgentCoverage
        self.mobile = mobile
        self.products = products
        self.protectComputerCount = protectComputerCount
        self.protectMatched = protectMatched
        self.protectOpenAlerts = protectOpenAlerts
        self.protectAlertCounts = protectAlertCounts
        self.protectSignaturesBehind = protectSignaturesBehind
        self.protectAgentBehind = protectAgentBehind
        self.protectDisconnected = protectDisconnected
        self.securityCloudDeviceCount = securityCloudDeviceCount
        self.securityCloudMatched = securityCloudMatched
        self.securityCloudRiskCounts = securityCloudRiskCounts
        self.osMajorCounts = osMajorCounts
        self.modelFamilyCounts = modelFamilyCounts
        self.mobileFormFactorCounts = mobileFormFactorCounts
        self.lastSeenBuckets = lastSeenBuckets
        self.serverCredentialExpiries = serverCredentialExpiries
        self.jamfProNotificationCount = jamfProNotificationCount
        self.lapsPendingCount = lapsPendingCount
        self.adeSyncFailingCount = adeSyncFailingCount
        self.macsIdentityCertExpiringCount = macsIdentityCertExpiringCount
        self.macsMultipleAdminsCount = macsMultipleAdminsCount
        self.macsLowDiskCount = macsLowDiskCount
        self.management = management
        self.appInstallersHealth = appInstallersHealth
        self.patchPolicyHealth = patchPolicyHealth
        self.osVersionCounts = osVersionCounts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        parsedDate = Self.day(date)
        totalDevices = try container.decode(Int.self, forKey: .totalDevices)
        fileVaultPct = try container.decodeIfPresent(Double.self, forKey: .fileVaultPct)
        compliancePct = try container.decodeIfPresent(Double.self, forKey: .compliancePct)
        staleCount = try container.decodeIfPresent(Int.self, forKey: .staleCount)
        osCurrentPct = try container.decodeIfPresent(Double.self, forKey: .osCurrentPct)
        crowdstrikePct = try container.decodeIfPresent(Double.self, forKey: .crowdstrikePct)
        patchPct = try container.decodeIfPresent(Double.self, forKey: .patchPct)
        source = try container.decode(String.self, forKey: .source)
        provenance = try container.decodeIfPresent(Provenance.self, forKey: .provenance)
        sipPct = try container.decodeIfPresent(Double.self, forKey: .sipPct)
        firewallPct = try container.decodeIfPresent(Double.self, forKey: .firewallPct)
        gatekeeperPct = try container.decodeIfPresent(Double.self, forKey: .gatekeeperPct)
        secureBootPct = try container.decodeIfPresent(Double.self, forKey: .secureBootPct)
        bootstrapPct = try container.decodeIfPresent(Double.self, forKey: .bootstrapPct)
        xprotectPct = try container.decodeIfPresent(Double.self, forKey: .xprotectPct)
        cvePct = try container.decodeIfPresent(Double.self, forKey: .cvePct)
        mscpScorePct = try container.decodeIfPresent(Double.self, forKey: .mscpScorePct)
        securityScore = try container.decodeIfPresent(Double.self, forKey: .securityScore)
        actionItemsP0 = try container.decodeIfPresent(Int.self, forKey: .actionItemsP0)
        actionItemsP1 = try container.decodeIfPresent(Int.self, forKey: .actionItemsP1)
        actionItemsP2 = try container.decodeIfPresent(Int.self, forKey: .actionItemsP2)
        noBaselineActive = try container.decodeIfPresent(Int.self, forKey: .noBaselineActive)
        complianceIsProxy = try container.decodeIfPresent(Bool.self, forKey: .complianceIsProxy)
        mscpBands = try container.decodeIfPresent(
            [String: MSCPBandCounts].self, forKey: .mscpBands)
        mscpBandColumns = try container.decodeIfPresent(
            [String: String].self, forKey: .mscpBandColumns)
        collectionSources = try container.decodeIfPresent(
            [String: String].self, forKey: .collectionSources)
        mobileDeviceCount = try container.decodeIfPresent(Int.self, forKey: .mobileDeviceCount)
        collectedByHost = try container.decodeIfPresent(String.self, forKey: .collectedByHost)
        patchPctBasis = try container.decodeIfPresent(String.self, forKey: .patchPctBasis)
        securityScoreBasis = try container.decodeIfPresent(
            String.self, forKey: .securityScoreBasis)
        securityAgentCoverage = try container.decodeIfPresent(
            [String: Double].self, forKey: .securityAgentCoverage)
        mobile = try container.decodeIfPresent(MobileSummary.self, forKey: .mobile)
        products = try container.decodeIfPresent([String].self, forKey: .products)
        protectComputerCount = try container.decodeIfPresent(
            Int.self, forKey: .protectComputerCount)
        protectMatched = try container.decodeIfPresent(
            MobileSummary.Share.self, forKey: .protectMatched)
        protectOpenAlerts = try container.decodeIfPresent(Int.self, forKey: .protectOpenAlerts)
        protectAlertCounts = try container.decodeIfPresent(
            [String: Int].self, forKey: .protectAlertCounts)
        protectSignaturesBehind = try container.decodeIfPresent(
            MobileSummary.Share.self, forKey: .protectSignaturesBehind)
        protectAgentBehind = try container.decodeIfPresent(
            MobileSummary.Share.self, forKey: .protectAgentBehind)
        protectDisconnected = try container.decodeIfPresent(
            MobileSummary.Share.self, forKey: .protectDisconnected)
        securityCloudDeviceCount = try container.decodeIfPresent(
            Int.self, forKey: .securityCloudDeviceCount)
        securityCloudMatched = try container.decodeIfPresent(
            MobileSummary.Share.self, forKey: .securityCloudMatched)
        securityCloudRiskCounts = try container.decodeIfPresent(
            [String: Int].self, forKey: .securityCloudRiskCounts)
        osMajorCounts = try container.decodeIfPresent([String: Int].self, forKey: .osMajorCounts)
        osVersionCounts = try container.decodeIfPresent(
            [String: Int].self, forKey: .osVersionCounts)
        modelFamilyCounts = try container.decodeIfPresent(
            [String: Int].self, forKey: .modelFamilyCounts)
        mobileFormFactorCounts = try container.decodeIfPresent(
            [String: Int].self, forKey: .mobileFormFactorCounts)
        lastSeenBuckets = try container.decodeIfPresent(
            LastSeenBuckets.self, forKey: .lastSeenBuckets)
        serverCredentialExpiries = try container.decodeIfPresent(
            [String: CredentialExpiryEntry].self, forKey: .serverCredentialExpiries)
        jamfProNotificationCount = try container.decodeIfPresent(
            Int.self, forKey: .jamfProNotificationCount)
        lapsPendingCount = try container.decodeIfPresent(Int.self, forKey: .lapsPendingCount)
        adeSyncFailingCount = try container.decodeIfPresent(
            Int.self, forKey: .adeSyncFailingCount)
        macsIdentityCertExpiringCount = try container.decodeIfPresent(
            Int.self, forKey: .macsIdentityCertExpiringCount)
        macsMultipleAdminsCount = try container.decodeIfPresent(
            Int.self, forKey: .macsMultipleAdminsCount)
        macsLowDiskCount = try container.decodeIfPresent(Int.self, forKey: .macsLowDiskCount)
        // A malformed object reads as absent: it must not hide the rest of the day.
        management = (try? container.decodeIfPresent(
            ManagementSummary.self, forKey: .management)) ?? nil
        // A malformed group reads as absent: it must not hide the rest of the day.
        appInstallersHealth = (try? container.decodeIfPresent(
            DeploymentSummaryGroup.self, forKey: .appInstallersHealth)) ?? nil
        patchPolicyHealth = (try? container.decodeIfPresent(
            DeploymentSummaryGroup.self, forKey: .patchPolicyHealth)) ?? nil
        // `RecordedFleetScope` never throws: an unreadable marker is a basis of its own.
        fleetScope = try container.decodeIfPresent(RecordedFleetScope.self, forKey: .fleetScope)
        // A malformed mark reads as none: it must not hide the day.
        matchesCarried = ((try? container.decodeIfPresent(
            CarriedMatches.self, forKey: .matchesCarried)) ?? nil)?
            .holding(
                protect: protectMatched != nil, securityCloud: securityCloudMatched != nil,
                securityScore: securityScore != nil)
        // A malformed part costs that part, never the day.
        changes = (try? container.decodeIfPresent(FleetChangeSummary.self, forKey: .changes))?
            .flatMap { $0.validated() }
        staleRule = staleCount == nil ? nil
            : (try? container.decodeIfPresent(RecordedStaleRule.self, forKey: .staleRule)) ?? nil
        staleAges = staleCount == nil ? nil
            : (try? container.decodeIfPresent(StaleAgeCounts.self, forKey: .staleAges)) ?? nil
        staleSource = staleCount == nil ? nil
            : (try? container.decodeIfPresent(StaleSource.self, forKey: .staleSource)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(date, forKey: .date)
        try container.encode(totalDevices, forKey: .totalDevices)
        try container.encodeIfPresent(fileVaultPct, forKey: .fileVaultPct)
        try container.encodeIfPresent(compliancePct, forKey: .compliancePct)
        try container.encodeIfPresent(staleCount, forKey: .staleCount)
        try container.encodeIfPresent(osCurrentPct, forKey: .osCurrentPct)
        try container.encodeIfPresent(crowdstrikePct, forKey: .crowdstrikePct)
        try container.encodeIfPresent(patchPct, forKey: .patchPct)
        try container.encode(source, forKey: .source)
        try container.encodeIfPresent(provenance, forKey: .provenance)
        try container.encodeIfPresent(sipPct, forKey: .sipPct)
        try container.encodeIfPresent(firewallPct, forKey: .firewallPct)
        try container.encodeIfPresent(gatekeeperPct, forKey: .gatekeeperPct)
        try container.encodeIfPresent(secureBootPct, forKey: .secureBootPct)
        try container.encodeIfPresent(bootstrapPct, forKey: .bootstrapPct)
        try container.encodeIfPresent(xprotectPct, forKey: .xprotectPct)
        try container.encodeIfPresent(cvePct, forKey: .cvePct)
        try container.encodeIfPresent(mscpScorePct, forKey: .mscpScorePct)
        try container.encodeIfPresent(securityScore, forKey: .securityScore)
        try container.encodeIfPresent(actionItemsP0, forKey: .actionItemsP0)
        try container.encodeIfPresent(actionItemsP1, forKey: .actionItemsP1)
        try container.encodeIfPresent(actionItemsP2, forKey: .actionItemsP2)
        try container.encodeIfPresent(noBaselineActive, forKey: .noBaselineActive)
        try container.encodeIfPresent(complianceIsProxy, forKey: .complianceIsProxy)
        try container.encodeIfPresent(mscpBands, forKey: .mscpBands)
        try container.encodeIfPresent(mscpBandColumns, forKey: .mscpBandColumns)
        try container.encodeIfPresent(collectionSources, forKey: .collectionSources)
        try container.encodeIfPresent(mobileDeviceCount, forKey: .mobileDeviceCount)
        try container.encodeIfPresent(collectedByHost, forKey: .collectedByHost)
        try container.encodeIfPresent(patchPctBasis, forKey: .patchPctBasis)
        try container.encodeIfPresent(securityScoreBasis, forKey: .securityScoreBasis)
        try container.encodeIfPresent(securityAgentCoverage, forKey: .securityAgentCoverage)
        try container.encodeIfPresent(mobile, forKey: .mobile)
        try container.encodeIfPresent(products, forKey: .products)
        try container.encodeIfPresent(protectComputerCount, forKey: .protectComputerCount)
        try container.encodeIfPresent(protectMatched, forKey: .protectMatched)
        try container.encodeIfPresent(protectOpenAlerts, forKey: .protectOpenAlerts)
        try container.encodeIfPresent(protectAlertCounts, forKey: .protectAlertCounts)
        try container.encodeIfPresent(protectSignaturesBehind, forKey: .protectSignaturesBehind)
        try container.encodeIfPresent(protectAgentBehind, forKey: .protectAgentBehind)
        try container.encodeIfPresent(protectDisconnected, forKey: .protectDisconnected)
        try container.encodeIfPresent(securityCloudDeviceCount, forKey: .securityCloudDeviceCount)
        try container.encodeIfPresent(securityCloudMatched, forKey: .securityCloudMatched)
        try container.encodeIfPresent(securityCloudRiskCounts, forKey: .securityCloudRiskCounts)
        try container.encodeIfPresent(osMajorCounts, forKey: .osMajorCounts)
        try container.encodeIfPresent(osVersionCounts, forKey: .osVersionCounts)
        try container.encodeIfPresent(modelFamilyCounts, forKey: .modelFamilyCounts)
        try container.encodeIfPresent(mobileFormFactorCounts, forKey: .mobileFormFactorCounts)
        try container.encodeIfPresent(lastSeenBuckets, forKey: .lastSeenBuckets)
        try container.encodeIfPresent(serverCredentialExpiries, forKey: .serverCredentialExpiries)
        try container.encodeIfPresent(jamfProNotificationCount, forKey: .jamfProNotificationCount)
        try container.encodeIfPresent(lapsPendingCount, forKey: .lapsPendingCount)
        try container.encodeIfPresent(adeSyncFailingCount, forKey: .adeSyncFailingCount)
        try container.encodeIfPresent(
            macsIdentityCertExpiringCount, forKey: .macsIdentityCertExpiringCount)
        try container.encodeIfPresent(macsMultipleAdminsCount, forKey: .macsMultipleAdminsCount)
        try container.encodeIfPresent(macsLowDiskCount, forKey: .macsLowDiskCount)
        try container.encodeIfPresent(management, forKey: .management)
        try container.encodeIfPresent(appInstallersHealth, forKey: .appInstallersHealth)
        try container.encodeIfPresent(patchPolicyHealth, forKey: .patchPolicyHealth)
        try container.encodeIfPresent(changes, forKey: .changes)
        try container.encodeIfPresent(staleRule, forKey: .staleRule)
        try container.encodeIfPresent(staleAges, forKey: .staleAges)
        try container.encodeIfPresent(staleSource, forKey: .staleSource)
        try container.encodeIfPresent(fleetScope, forKey: .fleetScope)
        try container.encodeIfPresent(matchesCarried, forKey: .matchesCarried)
    }
}

extension DailySummary {
    /// False when any number is non-finite or past `SummaryJSONParser.maxSummaryNumber`, a share
    /// is outside 0-100 (the writers cap every one), a count is negative, or a mobile share
    /// counts more devices than report the field.
    var numbersAreInRange: Bool {
        let limit = SummaryJSONParser.maxSummaryNumber
        let percents = [
            fileVaultPct, compliancePct, osCurrentPct, crowdstrikePct, patchPct, sipPct,
            firewallPct, gatekeeperPct, secureBootPct, bootstrapPct, xprotectPct, cvePct,
            mscpScorePct, securityScore,
        ].compactMap { $0 } + Array((securityAgentCoverage ?? [:]).values)
        let bands = (mscpBands ?? [:]).values.flatMap {
            [$0.pass, $0.low, $0.medLow, $0.medium, $0.high, $0.noData]
        }
        let figures: [Int] = [
            staleCount, actionItemsP0, actionItemsP1, actionItemsP2, noBaselineActive,
            mobileDeviceCount,
        ].compactMap { $0 }
        var derived: [Int] = (mobile?.counts ?? []) + environmentCounts
        derived += staleAges?.counts ?? []
        derived += fleetScope?.counts ?? []
        let counts: [Int] = [totalDevices] + bands + figures + derived
        return percents.allSatisfy { $0.isFinite && (0...100).contains($0) }
            // A count of devices is never negative; a summary with one is damaged.
            && counts.allSatisfy { (0...limit).contains($0) }
            && mobile?.sharesAreConsistent != false
            && environmentFieldsAreConsistent
    }

    /// Every P9 and P12 count, the matched pairs included, for the shared range check.
    private var environmentCounts: [Int] {
        let maps = [
            protectAlertCounts, securityCloudRiskCounts, osMajorCounts, modelFamilyCounts,
            mobileFormFactorCounts, osVersionCounts,
        ].compactMap { $0 }.flatMap { $0.values }
        let pairs = [
            protectMatched, securityCloudMatched, protectSignaturesBehind, protectAgentBehind,
            protectDisconnected,
        ].compactMap { $0 }
            .flatMap { [$0.met, $0.of] }
        let deployments = [appInstallersHealth, patchPolicyHealth].compactMap { $0 }
            .flatMap { [$0.judged, $0.atWarning, $0.atCritical, $0.minimumInScope] }
        // Built in steps: one long `+` chain is too slow for the Swift 6.1 type checker.
        let singles: [Int?] = [protectComputerCount, protectOpenAlerts, securityCloudDeviceCount,
                               jamfProNotificationCount, lapsPendingCount, adeSyncFailingCount,
                               macsIdentityCertExpiringCount, macsMultipleAdminsCount,
                               macsLowDiskCount]
        var counts: [Int] = singles.compactMap { $0 }
        counts += maps
        counts += pairs
        counts += deployments
        counts += lastSeenBuckets?.computers?.values ?? []
        counts += lastSeenBuckets?.mobile?.values ?? []
        counts += lastSeenBuckets?.mobilePlatforms?.values.flatMap(\.values) ?? []
        return counts
    }

    /// Counts are not negative, the matched pair has met <= of (of >= 0 follows from met >= 0), and no severity has more open
    /// alerts than the total.
    private var environmentFieldsAreConsistent: Bool {
        if environmentCounts.contains(where: { $0 < 0 }) { return false }
        for pair in [protectMatched, protectSignaturesBehind, protectAgentBehind,
                     protectDisconnected].compactMap({ $0 }) where pair.met > pair.of {
            return false
        }
        if let protectOpenAlerts, let protectAlertCounts,
           protectAlertCounts.values.contains(where: { $0 > protectOpenAlerts }) { return false }
        if let securityCloudMatched,
           securityCloudMatched.met < 0 || securityCloudMatched.met > securityCloudMatched.of {
            return false
        }
        if let securityCloudDeviceCount, let securityCloudRiskCounts,
           securityCloudRiskCounts.values.contains(where: { $0 > securityCloudDeviceCount }) {
            return false
        }
        for group in [appInstallersHealth, patchPolicyHealth].compactMap({ $0 })
        where !group.isConsistent { return false }
        return true
    }
}

struct SummaryJSONParser {
    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.calendar = Calendar(identifier: .iso8601)
        // Use system timezone to match Calendar.current in TrendStore
        return f
    }()

    /// Whether `profile` has a summary file for `day` (local time).
    static func hasSummary(profile: String, on day: Date) -> Bool {
        guard let dir = try? WorkspacePaths.summariesDir(for: profile) else { return false }
        let name = "summary_\(dateFormatter.string(from: day)).json"
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
    }

    /// The `yyyy-MM-dd` of the newest canonical `summary_*.json` for `profile`, nil when none.
    static func newestSummaryDay(profile: String) -> String? {
        guard let dir = try? WorkspacePaths.summariesDir(for: profile),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return nil }
        // A peer can write a future-dated name; it must not stay "newest" for years.
        let tomorrow = dateFormatter.string(from: Date().addingTimeInterval(86_400))
        return names.filter(CloudStorage.isCanonicalSummaryFilename)
            .map { String($0.dropFirst("summary_".count).prefix(10)) }
            .filter { $0 <= tomorrow }.max()
    }

    /// Devices (Macs plus mobile) in the newest canonical summary for `profile`, by the date in
    /// its name. Nil when there is no readable summary. A School or mobile-only day writes
    /// `totalDevices` 0 beside its `mobileDeviceCount`, so the sum is what the fleet holds.
    static func newestDeviceCount(profile: String) -> Int? {
        guard let day = newestSummaryDay(profile: profile),
              let dir = try? WorkspacePaths.summariesDir(for: profile),
              let summary = try? parse(dir.appendingPathComponent("summary_\(day).json"))
        else { return nil }
        return summary.totalDevices + (summary.mobileDeviceCount ?? 0)
    }

    /// Real summaries are a few KB; anything near this is corrupt or hostile.
    /// Bounds the whole-file read (T-26 — the workspace sits on synced storage
    /// other software can write to).
    static let maxSummaryFileBytes = 2 * 1024 * 1024

    /// A summary number past this magnitude is corrupt or hostile: percentages sit in 0...100
    /// and counts are devices. Screens round these to an Int for labels (`Int(1e30)` traps) and
    /// add counts across profiles (two of `Int.max` overflow), and never see the file.
    static let maxSummaryNumber = 1_000_000_000

    /// A map count a screen adds up: 1 through `maxSummaryNumber`, so no sum can overflow even
    /// for a summary that never passed `decode`.
    static func isDeviceCount(_ value: Int) -> Bool { (1...maxSummaryNumber).contains(value) }

    struct NumberOutOfRange: LocalizedError {
        var errorDescription: String? {
            "a number is outside ±\(SummaryJSONParser.maxSummaryNumber)"
        }
    }

    /// With `root`, no link between it and the file is followed (`BoundedFile.read`'s `inside:`).
    static func parse(_ url: URL, inside root: URL? = nil) throws -> DailySummary {
        do {
            return try decode(try BoundedFile.read(
                url, limit: maxSummaryFileBytes, followSymlinks: false, inside: root))
        } catch BoundedFile.Failure.tooLarge {
            throw CocoaError(.fileReadTooLarge, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    /// The summary in `data`; throws when it does not decode or holds a number past
    /// `maxSummaryNumber`.
    static func decode(_ data: Data) throws -> DailySummary {
        let summary = try JSONDecoder().decode(DailySummary.self, from: data)
        guard summary.numbersAreInRange else { throw NumberOutOfRange() }
        return summary
    }

    /// Opens each file from the workspace the folder sits in (`WorkspacePaths.readRoot(for:)`), so
    /// a link below that workspace is refused; a caller with a root of its own passes it.
    static func parseDirectory(_ dir: URL) -> [DailySummary] {
        parseDirectory(dir, now: Date(), inside: WorkspacePaths.readRoot(for: dir))
    }

    static func parseDirectory(_ dir: URL, inside root: URL) -> [DailySummary] {
        parseDirectory(dir, now: Date(), inside: root)
    }

    /// A `dir` that is itself a link reads as empty (`snapshotFolderEntries`, the rule every
    /// listing of a snapshot folder applies): the folder is where the run wrote the summaries,
    /// and a link would lead somewhere it did not. `root` is the folder each file is opened from
    /// (`WorkspacePaths.readRoot`), so none is opened through a link below it; nil opens with no
    /// root.
    static func parseDirectory(_ dir: URL, now: Date, inside root: URL? = nil) -> [DailySummary] {
        parseDirectoryNoting(dir, now: now, inside: root).days
    }

    /// The newest day's file in a summaries folder listing, which holds it whether or not it can
    /// be read: the names sort by day, and one dated past tomorrow is left out on purpose.
    static func newestSummaryFile(in files: [URL], now: Date) -> URL? {
        let limit = dateFormatter.string(
            from: now.addingTimeInterval(CloudStorage.futureStampLimit))
        return files.filter {
            CloudStorage.isCanonicalSummaryFilename($0.lastPathComponent)
                && $0.lastPathComponent <= "summary_\(limit).json"
        }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Whether the date inside a summary is the day its file name says, a real day: a name and
    /// a body that disagree is a planted pair, and it is not that day's file.
    static func isDay(_ date: String, of url: URL) -> Bool {
        CloudStorage.summaryDate(of: url).map(dateFormatter.string(from:)) == date
    }

    /// `parseDirectory`, plus the newest date among the days it left out for being dated past the
    /// limit (nil when none was), so a consumer that writes a run log can say it left a day out.
    static func parseDirectoryNoting(
        _ dir: URL, now: Date, inside root: URL? = nil
    ) -> (days: [DailySummary], later: String?) {
        guard let files = FileManager.snapshotFolderEntries(
            in: dir, includingPropertiesForKeys: nil, options: []
        ) else { return ([], nil) }

        // A peer can write a future-dated summary; it must not stay "newest" for years.
        let tomorrow = dateFormatter.string(from: now.addingTimeInterval(CloudStorage.futureStampLimit))
        let summaries = files
            .filter { CloudStorage.isCanonicalSummaryFilename($0.lastPathComponent) }
            .compactMap { url -> DailySummary? in
                do {
                    let summary = try parse(url, inside: root)
                    guard isDay(summary.date, of: url) else { return nil }
                    return summary
                } catch {
                    AppLogger.collect.warning(
                        "SummaryJSONParser: skipping corrupt summary \(url.lastPathComponent, privacy: .private): \(error.englishDescription, privacy: .private)"
                    )
                    return nil
                }
            }
        let later = summaries.map(\.date).filter { $0 > tomorrow }.max()
        if let later {
            AppLogger.collect.warning(
                "SummaryJSONParser: leaving out a summary dated \(later, privacy: .private)")
        }
        return (summaries.filter { $0.date <= tomorrow }.sorted { $0.date < $1.date }, later)
    }
}
