import Foundation

/// A metric key an alert rule can target, mapped to a `DailySummary` value.
///
/// Raw values are the snake_case, config-facing keys documented in
/// `config.example.yaml`. Percentage metrics are on a 0–100 scale (the same
/// scale `DailySummary` stores); count/total metrics are whole numbers bridged
/// to `Double` so a single comparison path serves both.
enum AlertMetric: String, CaseIterable, Sendable {
    case fileVaultPct = "filevault_pct"
    case compliancePct = "compliance_pct"
    case osCurrentPct = "os_current_pct"
    case patchPct = "patch_pct"
    case sipPct = "sip_pct"
    case firewallPct = "firewall_pct"
    case gatekeeperPct = "gatekeeper_pct"
    case secureBootPct = "secure_boot_pct"
    case bootstrapPct = "bootstrap_pct"
    case xprotectPct = "xprotect_pct"
    case cvePct = "cve_pct"
    case mscpScorePct = "mscp_score_pct"
    case securityScore = "security_score"
    case staleCount = "stale_count"
    case actionItemsP0 = "action_items_p0"
    case totalDevices = "total_devices"
    // Mobile devices (`DailySummary.mobile`); each pct is `met / of`.
    case mobileOSCurrentPct = "mobile_os_current_pct"
    case mobilePasscodePct = "mobile_passcode_pct"
    case mobileSupervisedPct = "mobile_supervised_pct"
    case mobileDataProtectionPct = "mobile_data_protection_pct"
    case mobileStaleCount = "mobile_stale_count"
    case mobileJailbrokenCount = "mobile_jailbroken_count"
    // Jamf Protect (`DailySummary.protect*`); absent without a Protect collect.
    case protectComputerCount = "protect_computer_count"
    case protectMatchedPct = "protect_matched_pct"
    case protectOpenAlertCount = "protect_open_alert_count"
    case protectHighAlertCount = "protect_high_alert_count"
    case protectSignaturesBehindCount = "protect_signatures_behind_count"
    case protectAgentBehindCount = "protect_agent_behind_count"
    case protectDisconnectedCount = "protect_disconnected_count"
    // Jamf Security Cloud (`DailySummary.securityCloud*`); absent without a Security Cloud collect.
    case securityCloudDeviceCount = "security_cloud_device_count"
    case securityCloudMatchedPct = "security_cloud_matched_pct"
    case securityCloudHighRiskCount = "security_cloud_high_risk_count"
    // Jamf Pro server health. The credential metric is evaluated once per credential
    // (`MetricAlertEvaluator.evaluateCredentials`), not through `value(in:)`.
    case serverCredentialDaysLeft = "server_credential_days_left"
    case jamfProNotificationCount = "jamf_pro_notification_count"
    case lapsPendingCount = "laps_pending_count"
    case adeSyncFailingCount = "ade_sync_failing_count"
    // Deployment health (`DailySummary.appInstallersHealth`, `patchPolicyHealth`): rows at the
    // warning or critical level, judged at the levels the group records.
    case appInstallersAtLevelCount = "app_installers_at_level_count"
    case patchPoliciesAtLevelCount = "patch_policies_at_level_count"
    // Management Health (`DailySummary.management`): shares of managed Macs, `met / of`.
    case mdmProfileNotExpiredPct = "mdm_profile_not_expired_pct"
    case userApprovedMdmPct = "user_approved_mdm_pct"
    case automatedEnrollmentPct = "automated_enrollment_pct"
    case attestedPct = "attested_pct"

    /// Short human label for the alert card (never a percentage sign — the
    /// message string carries units).
    var label: String {
        switch self {
        case .fileVaultPct: return "FileVault"
        case .compliancePct: return "Compliance"
        case .osCurrentPct: return "OS currency"
        case .patchPct: return "Patch"
        case .sipPct: return "SIP"
        case .firewallPct: return "Firewall"
        case .gatekeeperPct: return "Gatekeeper"
        case .secureBootPct: return "Secure Boot"
        case .bootstrapPct: return "Bootstrap Token"
        case .xprotectPct: return "XProtect"
        case .cvePct: return "CVE remediation"
        case .mscpScorePct: return "mSCP score"
        case .securityScore: return "Security score"
        case .staleCount: return "Stale devices"
        case .actionItemsP0: return "P0 action items"
        case .totalDevices: return "Total Macs"
        case .mobileOSCurrentPct: return "Mobile OS currency"
        case .mobilePasscodePct: return "Mobile passcode compliance"
        case .mobileSupervisedPct: return "Supervised mobile devices"
        case .mobileDataProtectionPct: return "Mobile data protection"
        case .mobileStaleCount: return "Stale mobile devices"
        case .mobileJailbrokenCount: return "Jailbroken mobile devices"
        case .protectComputerCount: return "Jamf Protect computers"
        case .protectMatchedPct: return "Jamf Protect match with inventory"
        case .protectOpenAlertCount: return "Jamf Protect open alerts"
        case .protectHighAlertCount: return "Jamf Protect high alerts"
        case .protectSignaturesBehindCount: return "Jamf Protect signatures behind"
        case .protectAgentBehindCount: return "Jamf Protect agents behind the installer"
        case .protectDisconnectedCount: return "Jamf Protect disconnected over a day"
        case .securityCloudDeviceCount: return "Security Cloud devices"
        case .securityCloudMatchedPct: return "Security Cloud match with inventory"
        case .securityCloudHighRiskCount: return "Security Cloud high-risk devices"
        case .serverCredentialDaysLeft: return "Server credential days left"
        case .jamfProNotificationCount: return "Jamf Pro notifications"
        case .lapsPendingCount: return "LAPS rotations pending"
        case .adeSyncFailingCount: return "ADE syncs failing"
        case .appInstallersAtLevelCount: return "App Installers deployments at a level"
        case .patchPoliciesAtLevelCount: return "Patch policies at a level"
        case .mdmProfileNotExpiredPct: return "MDM profile not expired"
        case .userApprovedMdmPct: return "User-approved MDM"
        case .automatedEnrollmentPct: return "Automated Device Enrollment"
        case .attestedPct: return "Attested"
        }
    }

    /// Whether `comparison` means something for this metric: days left only falls, so only
    /// `below` can warn about it. `resolvedRules` and Config Doctor both ask.
    func accepts(_ comparison: AlertRule.Comparison) -> Bool {
        self != .serverCredentialDaysLeft || comparison == .below
    }

    /// True for percentage metrics (0–100). Used only for message formatting.
    var isPercentage: Bool {
        switch self {
        case .staleCount, .actionItemsP0, .totalDevices, .mobileStaleCount,
             .mobileJailbrokenCount, .protectComputerCount, .protectOpenAlertCount,
             .protectHighAlertCount, .securityCloudDeviceCount,
             .securityCloudHighRiskCount, .serverCredentialDaysLeft,
             .jamfProNotificationCount, .lapsPendingCount, .adeSyncFailingCount,
             .appInstallersAtLevelCount, .patchPoliciesAtLevelCount,
             .protectSignaturesBehindCount,
             .protectAgentBehindCount, .protectDisconnectedCount: return false
        default: return true
        }
    }

    /// The metric's value in a summary, or nil when the source was absent /
    /// failed to decode. Int fields are bridged to `Double`.
    func value(in summary: DailySummary) -> Double? {
        switch self {
        case .fileVaultPct: return summary.fileVaultPct
        case .compliancePct: return summary.compliancePct
        case .osCurrentPct: return summary.osCurrentPct
        case .patchPct: return summary.patchPct
        case .sipPct: return summary.sipPct
        case .firewallPct: return summary.firewallPct
        case .gatekeeperPct: return summary.gatekeeperPct
        case .secureBootPct: return summary.secureBootPct
        case .bootstrapPct: return summary.bootstrapPct
        case .xprotectPct: return summary.xprotectPct
        case .cvePct: return summary.cvePct
        case .mscpScorePct: return summary.mscpScorePct
        case .securityScore: return summary.securityScore
        case .staleCount: return summary.staleCount.map(Double.init)
        case .actionItemsP0: return summary.actionItemsP0.map(Double.init)
        // A day with no Macs (a mobile-only fleet, or a collect that read none) measured no
        // count, so a `below` or `drops_more_than` rule on it never fires.
        case .totalDevices: return summary.totalDevices > 0 ? Double(summary.totalDevices) : nil
        // An absent pair (no device reports the field) is no value, so it never fires.
        case .mobileOSCurrentPct: return summary.mobile?.osCurrent?.pct
        case .mobilePasscodePct: return summary.mobile?.passcode?.pct
        case .mobileSupervisedPct: return summary.mobile?.supervised?.pct
        case .mobileDataProtectionPct: return summary.mobile?.dataProtection?.pct
        case .mobileStaleCount: return summary.mobile?.stale.map(Double.init)
        case .mobileJailbrokenCount: return summary.mobile?.jailbroken.map(Double.init)
        case .protectComputerCount: return summary.protectComputerCount.map(Double.init)
        case .protectMatchedPct: return summary.protectMatched?.pctOneDecimal
        case .protectOpenAlertCount: return summary.protectOpenAlerts.map(Double.init)
        // The alerts snapshot existed but held no open high alert: a real 0.
        case .protectHighAlertCount:
            return (summary.protectAlertCounts?["high"]
                ?? (summary.protectOpenAlerts != nil ? 0 : nil)).map(Double.init)
        // A finding not measured, or with no Mac judged, is absent, so it never fires.
        case .protectSignaturesBehindCount:
            return summary.protectSignaturesBehind.map { Double($0.met) }
        case .protectAgentBehindCount: return summary.protectAgentBehind.map { Double($0.met) }
        case .protectDisconnectedCount: return summary.protectDisconnected.map { Double($0.met) }
        case .securityCloudDeviceCount: return summary.securityCloudDeviceCount.map(Double.init)
        case .securityCloudMatchedPct: return summary.securityCloudMatched?.pctOneDecimal
        // Risk counts were recorded and none is HIGH: a real 0.
        case .securityCloudHighRiskCount: return summary.securityCloudHighRiskCount.map(Double.init)
        case .jamfProNotificationCount: return summary.jamfProNotificationCount.map(Double.init)
        case .lapsPendingCount: return summary.lapsPendingCount.map(Double.init)
        case .adeSyncFailingCount: return summary.adeSyncFailingCount.map(Double.init)
        // No group means the kind was not measured that day; a group with nothing at a level is
        // a measured 0.
        case .appInstallersAtLevelCount: return summary.appInstallersHealth.map { Double($0.atLevel) }
        case .patchPoliciesAtLevelCount: return summary.patchPolicyHealth.map { Double($0.atLevel) }
        // A share no managed Mac reported is absent (and one of 0 devices has no pct), so it
        // never fires.
        case .mdmProfileNotExpiredPct:
            return summary.management?.mdmProfileNotExpired?.pctOneDecimal
        case .userApprovedMdmPct: return summary.management?.userApprovedMdm?.pctOneDecimal
        case .automatedEnrollmentPct:
            return summary.management?.automatedEnrollment?.pctOneDecimal
        case .attestedPct: return summary.management?.attested?.pctOneDecimal
        // One value per credential, read by `evaluateCredentials`.
        case .serverCredentialDaysLeft: return nil
        }
    }
}

extension AlertMetric {
    /// Whether `summary` holds this metric's figure as one kept from an earlier run. Read
    /// for the current day only: a day that kept it was measured that day, so it stays a valid
    /// baseline (`value(in:)` is unchanged).
    func isCarried(in summary: DailySummary) -> Bool {
        switch self {
        case .protectMatchedPct: summary.matchesCarried?.protect == true
        case .securityCloudMatchedPct: summary.matchesCarried?.securityCloud == true
        case .securityScore: summary.matchesCarried?.securityScore == true
        default: false
        }
    }

    /// The Trends series that charts the same figure this rule reads; nil when Trends has none.
    var trendMetric: TrendSeries.Metric? {
        switch self {
        case .fileVaultPct: .fileVault
        case .compliancePct: .compliance
        case .osCurrentPct: .osCurrent
        case .patchPct: .patch
        case .sipPct: .sip
        case .firewallPct: .firewall
        case .gatekeeperPct: .gatekeeper
        case .securityScore: .securityScore
        case .staleCount: .stale
        case .totalDevices: .managedDevices
        case .mobileOSCurrentPct: .mobileOSCurrent
        case .mobilePasscodePct: .mobilePasscode
        case .mobileSupervisedPct: .mobileSupervised
        case .mobileDataProtectionPct: .mobileDataProtection
        case .mobileStaleCount: .mobileStale
        case .mobileJailbrokenCount: .mobileJailbroken
        case .protectComputerCount: .protectComputers
        case .protectMatchedPct: .protectMatched
        case .protectOpenAlertCount: .protectOpenAlerts
        case .protectSignaturesBehindCount: .protectSignaturesBehind
        case .protectAgentBehindCount: .protectAgentBehind
        case .protectDisconnectedCount: .protectDisconnected
        case .securityCloudDeviceCount: .securityCloudDevices
        case .securityCloudMatchedPct: .securityCloudMatched
        case .securityCloudHighRiskCount: .securityCloudHighRisk
        case .jamfProNotificationCount: .jamfProNotifications
        case .lapsPendingCount: .lapsPending
        case .adeSyncFailingCount: .adeSyncFailing
        case .appInstallersAtLevelCount: .appInstallersAtLevel
        case .patchPoliciesAtLevelCount: .patchPoliciesAtLevel
        case .mdmProfileNotExpiredPct: .mdmProfileNotExpired
        case .userApprovedMdmPct: .userApprovedMdm
        case .automatedEnrollmentPct: .automatedEnrollment
        case .attestedPct: .attested
        case .secureBootPct, .bootstrapPct, .xprotectPct, .cvePct, .mscpScorePct, .actionItemsP0,
             .protectHighAlertCount, .serverCredentialDaysLeft: nil
        }
    }
}

extension AlertRule.Comparison {
    /// Whether `value` is past a fixed `level`: under it for `below`, over it for `above`. A
    /// `drops_more_than` rule has no fixed level and is never crossed here. The webhook check and
    /// the Overview's issues block share it.
    func isCrossed(_ value: Double, level: Double) -> Bool {
        switch self {
        case .below: return value < level
        case .above: return value > level
        case .dropsMoreThan: return false
        }
    }
}

/// A `below` or `above` alert rule's level, drawn on the Trends chart of the same figure.
struct AlertLevel: Equatable, Sendable {
    let metric: TrendSeries.Metric
    let threshold: Double
    /// True for `below`: the shortfall is under the line.
    let isBelow: Bool

    /// The levels of an enabled `alerts:` block. A `drops_more_than` rule has no fixed level.
    static func levels(in alerts: AlertsConfig?) -> [AlertLevel] {
        guard let alerts, alerts.isEnabled else { return [] }
        return alerts.resolvedRules.compactMap { rule in
            guard let metric = rule.metric.flatMap(AlertMetric.init(rawValue:))?.trendMetric,
                  let comparison = rule.when.flatMap(AlertRule.Comparison.init(rawValue:)),
                  comparison != .dropsMoreThan, let threshold = rule.threshold else { return nil }
            return AlertLevel(metric: metric, threshold: threshold, isBelow: comparison == .below)
        }
    }

    /// The workspace's levels; none when config.yaml is missing. `unreadable` is true when it
    /// exists and does not decode, so Trends can say why it draws no level (as
    /// `WorkspaceStore.overviewRules` does for the Overview).
    static func load(profile: String) -> (levels: [AlertLevel], unreadable: Bool) {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return ([], false) }
        let url = workspace.appendingPathComponent("config.yaml")
        // `isPresent`, not `fileExists`: a dangling link is a config that does not load.
        guard ConfigLoader.isPresent(url) else { return ([], false) }
        guard let config = try? ConfigLoader.load(from: url) else {
            AppLogger.event(
                .ui, .error, "config.yaml does not decode: Trends shows no alert levels")
            return ([], true)
        }
        return (levels(in: config.alerts), false)
    }
}

/// A single tripped alert — one `MetricAlertEvaluator.evaluate` result.
struct MetricAlertHit: Sendable, Equatable {
    /// Human label for the metric (e.g. "FileVault").
    let metricLabel: String
    /// The rule that tripped, restated ("below 90", "drops_more_than 5").
    let ruleDescription: String
    /// The fresh value that tripped the rule (0–100 for percentages).
    let current: Double
    /// The prior value used by a `drops_more_than` rule; nil for below/above.
    let prior: Double?
    /// One-line message suitable for a webhook fact value.
    let message: String
    /// For a server-credential hit: which credential (`ca`, `ade:<id>`, `vpp:<id>`), its
    /// `expires` text and `hit` or `expired`. Together with the rule they are the dedup identity.
    var credentialKey: String? = nil
    var expires: String? = nil
    var credentialState: String? = nil
}

/// Pure metric-threshold evaluator (2.6 "trust trio" #1). No I/O.
///
/// Percentage metrics are compared on a 0–100 scale (the scale `DailySummary`
/// stores); count/total metrics compare as whole numbers. A rule whose metric
/// is absent from `current` never fires — missing data is not an alert (a
/// separate dead-man feature covers absence). A `drops_more_than` rule with no
/// usable `prior` also never fires.
enum MetricAlertEvaluator {

    /// Evaluate `rules` against the fresh `current` summary, using `prior` for
    /// `drops_more_than`. Returns one hit per tripped rule, in rule order.
    static func evaluate(
        rules: [AlertRule],
        current: DailySummary,
        prior: DailySummary?,
        format: PercentFormat = .standard
    ) -> [MetricAlertHit] {
        rules.filter { $0.resolvedMetric != .serverCredentialDaysLeft }.compactMap { rule in
            hit(for: rule, current: current, prior: prior, format: format)
        }
    }

    /// One hit per stored credential that is expired, or has fewer days left than a
    /// `server_credential_days_left` rule's threshold. Days are whole calendar days from `now`;
    /// an expired credential always hits, once per expiry text, so a renewal re-arms it.
    static func evaluateCredentials(
        rules: [AlertRule], current: DailySummary, now: Date, calendar: Calendar = .current
    ) -> [MetricAlertHit] {
        // The map comes from a summary another Mac can write: only the keys the writer makes,
        // and no more of them than it makes.
        // Capped per prefix as the writer caps them, so ADE tokens never crowd out the others.
        let written: [(key: String, value: CredentialExpiryEntry)] =
            (current.serverCredentialExpiries ?? [:])
                .filter { isWrittenCredentialKey($0.key) }.sorted { $0.key < $1.key }
        // Spelled out: Swift 6.1 and 6.2 cannot type-check this as one flatMap with ternaries.
        func keys(withPrefix prefix: String) -> [(key: String, value: CredentialExpiryEntry)] {
            let isSingle = prefix == "ca" || prefix == "sso"
            let matching = written.filter { isSingle ? $0.key == prefix : $0.key.hasPrefix(prefix) }
            return Array(matching.prefix(isSingle ? 1 : ReportEngine.maxADEInstances))
        }
        let prefixes: [String] = ["ca", "sso", "ade:", ServerHealth.vppKeyPrefix]
        var entries: [(key: String, value: CredentialExpiryEntry)] = []
        for prefix in prefixes { entries += keys(withPrefix: prefix) }
        var hits: [MetricAlertHit] = []
        // An expired credential is one line however many rules cover it.
        var expiredSeen: Set<String> = []
        for rule in rules where rule.resolvedMetric == .serverCredentialDaysLeft {
            guard rule.resolvedComparison == .below, let threshold = rule.threshold else { continue }
            for (key, entry) in entries {
                let credential = CredentialExpiry(
                    key: key, label: key, raw: entry.expires, warningDays: 0, now: now,
                    calendar: calendar)
                guard let left = credential.daysLeft, credential.state != .notReported else {
                    continue
                }
                let expired = credential.state == .expired
                // The ledger forgets an entry past this window, so evaluation stops here too:
                // otherwise a long-expired credential would post again after the prune.
                guard left >= -MetricAlertLedger.credentialRetentionDays else { continue }
                guard expired || Double(left) < threshold else { continue }
                if expired, !expiredSeen.insert("\(key)|\(entry.expires)").inserted { continue }
                hits.append(MetricAlertHit(
                    metricLabel: AlertMetric.serverCredentialDaysLeft.label,
                    ruleDescription: "below \(trim(threshold))",
                    current: Double(left), prior: nil,
                    message: credentialMessage(key, credential, expired: expired),
                    credentialKey: key, expires: entry.expires,
                    credentialState: expired ? "expired" : "hit"))
            }
        }
        return hits
    }

    private static func isWrittenCredentialKey(_ key: String) -> Bool {
        key == "ca" || key == "sso" || ["ade:", ServerHealth.vppKeyPrefix].contains { prefix in
            key.hasPrefix(prefix) && ReportEngine.isSafeKeyPart(String(key.dropFirst(prefix.count)))
        }
    }

    /// The credential's kind, never an ID or a name.
    static func credentialName(_ key: String) -> String {
        switch key.split(separator: ":").first.map(String.init) ?? key {
        case "ca": return "Built-in CA"
        case "sso": return "SSO signing certificate"
        case "ade": return "ADE token"
        case "vpp": return "Volume purchasing token"
        default: return "Server credential"
        }
    }

    private static func credentialMessage(
        _ key: String, _ credential: CredentialExpiry, expired: Bool
    ) -> String {
        let name = credentialName(key)
        let left = credential.daysLeft ?? 0
        if expired {
            return left >= 0 ? "\(name) has expired"
                : "\(name) expired \(-left) day\(left == -1 ? "" : "s") ago"
        }
        let day = ServerHealth.expiryDay(credential).map { " (\($0))" } ?? ""
        return "\(name) expires in \(left) day\(left == 1 ? "" : "s")\(day)"
    }
    private static func hit(
        for rule: AlertRule,
        current: DailySummary,
        prior: DailySummary?,
        format pf: PercentFormat
    ) -> MetricAlertHit? {
        guard let metric = rule.resolvedMetric,
              let comparison = rule.resolvedComparison,
              let threshold = rule.threshold else { return nil }
        // A figure the run kept from earlier in the day (a match share, the security score) is
        // not its own: the rule waits for a run that measures it, and its dedup key stays
        // unspent.
        guard !metric.isCarried(in: current) else {
            AppLogger.event(.webhook, .notice,
                "alert rule for \(metric.rawValue) skipped — figure kept from an earlier run")
            return nil
        }
        // C3: a resolved rule whose metric is absent from today's summary never
        // fires (missing data is not an alert), but log once so a never-populated
        // metric is distinguishable from a metric that's present-and-not-tripped.
        // The metric key is not PII; evaluate stays otherwise deterministic.
        guard let value = metric.value(in: current) else {
            AppLogger.event(.webhook, .notice,
                "alert rule for \(metric.rawValue) skipped — metric not present in today's summary")
            return nil
        }
        switch comparison {
        case .below:
            guard comparison.isCrossed(value, level: threshold) else { return nil }
            return makeHit(metric: metric, current: current, value: value, prior: nil,
                           ruleDescription: "below \(trim(threshold))",
                           message: "\(shown(value, metric, pf, beside: threshold)) — "
                               + "below threshold \(trim(threshold))")
        case .above:
            guard comparison.isCrossed(value, level: threshold) else { return nil }
            return makeHit(metric: metric, current: current, value: value, prior: nil,
                           ruleDescription: "above \(trim(threshold))",
                           message: "\(shown(value, metric, pf, beside: threshold)) — "
                               + "above threshold \(trim(threshold))")
        case .dropsMoreThan:
            guard let priorSummary = prior,
                  let priorValue = metric.value(in: priorSummary) else { return nil }
            guard sameBasis(metric, current, priorSummary) else { return nil }
            let drop = priorValue - value
            guard drop > threshold else { return nil }
            let unit = metric.isPercentage ? "pp" : ""
            let dropText = metric.isPercentage
                ? trimmedZero(pf.numberText(drop, beside: threshold)) : trim(drop)
            let msg = "\(shown(value, metric, pf)) — dropped \(dropText)\(unit) vs "
                + "\(priorSummary.date) (\(shown(priorValue, metric, pf)))"
            return makeHit(metric: metric, current: current, value: value, prior: priorValue,
                           ruleDescription: "drops_more_than \(trim(threshold)) "
                               + "over \(rule.resolvedLookbackDays)d",
                           message: msg)
        }
    }

    /// Whether a drop in `metric` compares like with like. A compliance_pct drop isn't
    /// comparable across a measurement-basis change: the 4-control proxy (~96%) and a
    /// real mSCP failure count (~67%) are different scales, so enabling
    /// compliance.baselines would fabricate a huge false drop. Likewise a patch_pct drop
    /// across the per-title mean and the device-weighted figure (`patchPctBasis`, epic
    /// #207 C1), and a security_score drop across a change in the metrics it weighs
    /// (`securityScoreBasis`, epic #207 H1): adding EDR coverage to a score moves it without
    /// the fleet changing. Absent (nil) basis on both sides is treated as unchanged and
    /// still fires. A change of the devices a figure counts (`scopeReach`: unmanaged devices
    /// left out on one day and not the other) is a change of basis for every figure of that
    /// population, checked first and with no default, so a flip of the setting never fires a
    /// `drops_more_than` rule.
    static func sameBasis(
        _ metric: AlertMetric, _ current: DailySummary, _ prior: DailySummary
    ) -> Bool {
        guard DailySummary.scopeComparable(metric.scopeReach, current, prior) else { return false }
        switch metric {
        case .compliancePct: return current.complianceIsProxy == prior.complianceIsProxy
        case .patchPct: return current.patchPctBasis == prior.patchPctBasis
        case .securityScore: return current.securityScoreBasis == prior.securityScoreBasis
        case .mobileOSCurrentPct:
            return MobileSummary.osCurrentComparable(current.mobile, prior.mobile)
        // A stale_count drop across a changed threshold or basis is the rule, not the fleet.
        case .staleCount: return DailySummary.staleComparable(current, prior)
        case .mobileStaleCount: return DailySummary.mobileStaleComparable(current, prior)
        // A change of the levels or the floor moves the count without the fleet changing
        // (`TrendStore.comparablePoints` compares on the same `basis`).
        case .appInstallersAtLevelCount:
            return current.appInstallersHealth?.basis == prior.appInstallersHealth?.basis
        case .patchPoliciesAtLevelCount:
            return current.patchPolicyHealth?.basis == prior.patchPolicyHealth?.basis
        // A rule behind a share changed with the constant, not the fleet; the scope plays no
        // part (`ScopeReach.none`), so only the marker decides.
        case .mdmProfileNotExpiredPct, .userApprovedMdmPct, .automatedEnrollmentPct, .attestedPct:
            return current.management?.basis == prior.management?.basis
        default: return true
        }
    }

    /// The measured-value line says when the figure counted fewer devices than the fleet has
    /// (`(4 unmanaged left out)`, or `(unmanaged left out)` when the day could not count them),
    /// beside the value, never in the label or rule that name the hit. English: it is webhook text.
    private static func makeHit(
        metric: AlertMetric, current day: DailySummary, value: Double, prior: Double?,
        ruleDescription: String, message: String
    ) -> MetricAlertHit {
        let counts = day.leftOutCounts(metric.scopeReach)
        let known = counts.compactMap { $0 }
        let suffix = known.count == counts.count
            ? " (\(known.reduce(0, +)) unmanaged left out)" : " (unmanaged left out)"
        return MetricAlertHit(
            metricLabel: metric.label, ruleDescription: ruleDescription,
            current: value, prior: prior,
            message: (counts.isEmpty ? message : message + suffix) + baseSuffix(metric, day)
        )
    }

    /// `(0 of 1 reporting managed Mac)` after a stored share: 0% over one device must show its
    /// base. The share and its noun are the ones Trends prints for the same figure
    /// (`TrendStore.share`, `ShareNoun.forMetric`). English: it is webhook text.
    private static func baseSuffix(_ metric: AlertMetric, _ day: DailySummary) -> String {
        guard let trend = metric.trendMetric, let noun = ShareNoun.forMetric(trend),
              let share = TrendStore.share(trend, in: day),
              let text = Localization.english({ PercentFormat.countText(share, noun: noun) })
        else { return "" }
        return " (\(text))"
    }

    /// Stable per-rule dedup identity for a hit. `metricLabel` maps 1:1 to the
    /// metric and `ruleDescription` restates the operator, the threshold and, for a drop rule,
    /// the lookback, so two runs that trip the same rule produce the same key — the per-day ledger
    /// uses it to card each rule at most once per day. Derived from the hit's own
    /// fields (no separate rule handle needed).
    static func dedupKey(for hit: MetricAlertHit) -> String {
        guard let key = hit.credentialKey else { return "\(hit.metricLabel)|\(hit.ruleDescription)" }
        return "\(hit.metricLabel)|\(hit.ruleDescription)|\(key)|\(hit.expires ?? "")"
            + "|\(hit.credentialState ?? "")"
    }

    /// A value with its unit for the message: a percentage through the workspace's format,
    /// kept apart from the threshold it is compared with; a count as typed.
    private static func shown(
        _ value: Double, _ metric: AlertMetric, _ format: PercentFormat,
        beside threshold: Double? = nil
    ) -> String {
        guard metric.isPercentage else { return trim(value) }
        return trimmedZero(
            threshold.map { format.text(value, beside: $0) } ?? format.text(value))
    }

    /// Cards have always read "90%", not "90.0%", for a whole figure.
    private static func trimmedZero(_ text: String) -> String {
        text.replacingOccurrences(of: #"\.0(?=%|$)"#, with: "", options: .regularExpression)
    }

    /// Drop a trailing ".0" so whole numbers read cleanly ("90" not "90.0"). `Int(exactly:)` is
    /// nil outside Int's range and for inf/nan, which a shared summary.json can carry, where
    /// `Int(_:)` would trap.
    static func trim(_ value: Double) -> String {
        if let whole = Int(exactly: value) { return String(whole) }
        return String(format: "%.1f", value)
    }
}
