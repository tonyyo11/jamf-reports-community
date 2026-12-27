import Foundation

// MARK: - Top-level config

/// Decoded representation of `config.yaml`, matching `DEFAULT_CONFIG` keys exactly.
///
/// All fields are optional at the Swift level to allow partial configs created
/// by `scaffold` or hand-edited by users. `ReportConfig.merged(with:)` folds in
/// defaults before any sheet-generation logic runs.
struct ReportConfig: Decodable, Sendable {
    var securityAgents: [SecurityAgentConfig]?
    var jamfCli: JamfCLIConfig?
    var compliance: ComplianceConfig?
    var customEas: [CustomEAConfig]?
    var exceptions: [ConfigException]?
    var sheets: SheetsConfig?
    var thresholds: ThresholdsConfig?
    var output: OutputConfig?
    var charts: ChartsConfig?
    var branding: BrandingConfig?
    var platform: PlatformConfig?
    var protect: ProtectConfig?
    var backup: BackupConfig?
    var schoolCli: SchoolCLIConfig?
    var profiles: ProfilesConfig?
    var notify: NotifyConfig?
    var alerts: AlertsConfig?
    var retention: RetentionConfig?
    var sharedWorkspace: SharedWorkspaceConfig?
    var ai: AIConfig?
    var html: HTMLReportConfig?
    var securityPolicy: SecurityControlPolicy?
    var display: DisplayConfig?
    var devices: DevicesConfig?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case securityAgents = "security_agents"
        case jamfCli = "jamf_cli"
        case compliance
        case customEas = "custom_eas"
        case exceptions
        case sheets
        case thresholds
        case output
        case charts
        case branding
        case platform
        case protect
        case backup
        case schoolCli = "school_cli"
        case profiles
        case notify
        case alerts
        case retention
        case sharedWorkspace = "shared_workspace"
        case ai
        case html
        case securityPolicy = "security_policy"
        case display
        case devices
    }

    /// Produce a config with all optional fields filled in from hardcoded defaults,
    /// mirroring the Python script's `DEFAULT_CONFIG` deep-merge.
    func withDefaults() -> ReportConfig {
        var r = self
        if r.securityAgents == nil { r.securityAgents = [] }
        if r.jamfCli == nil { r.jamfCli = JamfCLIConfig() }
        if r.compliance == nil { r.compliance = ComplianceConfig() }
        if r.customEas == nil { r.customEas = [] }
        if r.sheets == nil { r.sheets = SheetsConfig() }
        if r.thresholds == nil { r.thresholds = ThresholdsConfig() }
        if r.output == nil { r.output = OutputConfig() }
        if r.charts == nil { r.charts = ChartsConfig() }
        if r.branding == nil { r.branding = BrandingConfig() }
        if r.platform == nil { r.platform = PlatformConfig() }
        return r
    }
}

// MARK: - devices

/// `devices:` in config.yaml: which devices a figure counts.
struct DevicesConfig: Decodable, Sendable {
    /// `exclude_unmanaged`: leave devices Jamf marks unmanaged out of the figures. Absent or not
    /// a boolean reads as off rather than failing the decode, and Config Doctor names it.
    var excludeUnmanaged: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case excludeUnmanaged = "exclude_unmanaged"
    }

    init(excludeUnmanaged: Bool? = nil) { self.excludeUnmanaged = excludeUnmanaged }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        excludeUnmanaged = try? container.decodeIfPresent(Bool.self, forKey: .excludeUnmanaged)
    }
}

// MARK: - security_agents (list, not dict)

struct SecurityAgentConfig: Decodable, Sendable {
    let name: String
    let column: String
    let connectedValue: String  // key is `connected_value`, NOT `installed_value`

    /// The column as `SecurityAgentCoverage` reads it, trimmed.
    var trimmedColumn: String { column.trimmingCharacters(in: .whitespacesAndNewlines) }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, column
        case connectedValue = "connected_value"
    }
}

// MARK: - jamf_cli

struct JamfCLIConfig: Decodable, Sendable {
    var dataDir: String?
    var profile: String?             // key is `profile`, NOT `jamf_profile`
    var useCachedData: Bool?
    var requireManifest: Bool?       // PR-10 / threat-model T-11
    /// Age limit (hours) past which a cached jamf-cli snapshot is treated as
    /// ABSENT rather than silently served as current. `nil` → default 168h
    /// (7 days). `0` or negative → unlimited (legacy keep-forever behavior).
    var maxCacheAgeHours: Int?
    /// Sources `collect` never runs: any but the core ones (`ReportEngine.optionalKinds`).
    /// Read only through `SharedConfigPin.collectSkip`; written by the Data Sources switches
    /// (`CollectSkipConfigWriter`), and a Config screen save keeps it.
    var collectSkip: [String]?
    /// Opt-in sources (`ReportEngine.serverHealthOptInKinds`) turned on; off unless listed. Read
    /// only through `SharedConfigPin.collectOptIn`; a value that is not a list reads as empty.
    var collectOptIn: [String]?
    /// `keep_account_names`: keep the account names jamf-cli returns in saved snapshots. Absent
    /// or not a boolean reads as false (`ReportEngine.reducingComputers`).
    var keepAccountNames: Bool?
    /// `run_budget_minutes`: how long a scheduled run may hold the lock before it leaves the
    /// rest for the next run. `scan_budget_minutes`: the same for one pass of a per-device
    /// scan. Absent or not a whole number reads as the default.
    var runBudgetMinutes: Int?
    var scanBudgetMinutes: Int?

    static let defaultRunBudgetMinutes = 45
    static let defaultScanBudgetMinutes = 30
    static let runBudgetRange = 10...240
    static let scanBudgetRange = 5...240

    var resolvedRunBudgetMinutes: Int {
        min(max(runBudgetMinutes ?? Self.defaultRunBudgetMinutes,
                Self.runBudgetRange.lowerBound), Self.runBudgetRange.upperBound)
    }
    var resolvedScanBudgetMinutes: Int {
        min(max(scanBudgetMinutes ?? Self.defaultScanBudgetMinutes,
                Self.scanBudgetRange.lowerBound), Self.scanBudgetRange.upperBound)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case dataDir = "data_dir"
        case profile
        case useCachedData = "use_cached_data"
        case requireManifest = "require_manifest"
        case maxCacheAgeHours = "max_cache_age_hours"
        case collectSkip = "collect_skip"
        case collectOptIn = "collect_opt_in"
        case keepAccountNames = "keep_account_names"
        case runBudgetMinutes = "run_budget_minutes"
        case scanBudgetMinutes = "scan_budget_minutes"
    }

    var keepsAccountNames: Bool { keepAccountNames ?? false }

    var resolvedProfile: String { profile?.trimmingCharacters(in: .whitespaces) ?? "" }
    var isCachedDataEnabled: Bool { useCachedData ?? true }

    /// PR-10 / threat-model T-11: when true, the Swift engine aborts on
    /// snapshot integrity violations (`.mismatch` / `.corrupt`) rather than
    /// warn-and-continue. Default false preserves PR-7's behavior for
    /// users who upgrade without re-scaffolding their config.yaml; new
    /// workspaces seeded by `workspace-init` get `true`.
    var isManifestRequired: Bool { requireManifest ?? false }

    /// Resolved cache age limit in hours. Absent key → 168h (7 days) so
    /// ancient cache surfaces as absent instead of rendering as current.
    /// `0` or negative preserves the keep-forever escape hatch (returned
    /// verbatim; downstream treats `<= 0` as unlimited).
    var resolvedMaxCacheAgeHours: Int { maxCacheAgeHours ?? Self.defaultMaxCacheAgeHours }

    static let defaultMaxCacheAgeHours = 168
}

extension ReportConfig {
    /// The cache-age limit a screen judges a snapshot by. A config that did not load is the
    /// default, never "no limit": a snapshot weeks old must not read as current.
    static func cacheAgeHours(_ config: ReportConfig?) -> Int {
        config?.jamfCli?.resolvedMaxCacheAgeHours ?? JamfCLIConfig.defaultMaxCacheAgeHours
    }
}

/// One list item that reads as nil, not as a failed decode, when it is not a string.
struct StringOrIgnored: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(String.self)
    }
}

/// A list item read as the text retry in `decodeConfig` reads it: a string, or an unquoted number
/// as its digits (`26`, `26.10` stays as written). A quoted `"true"` arrives as a boolean and keeps
/// its text. Mappings, lists and nulls read as nil.
struct TextOrIgnored: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        value = (try? single.decode(String.self)) ?? (try? single.decode(Int.self)).map(String.init)
            ?? (try? single.decode(Bool.self)).map { $0 ? "true" : "false" }
    }

    /// The same test on a raw document value, for Config Doctor.
    static func readsAsText(_ raw: Any) -> Bool { raw is String || raw is Int || raw is Bool }
}

extension KeyedDecodingContainer {
    /// A text list that keeps its text and number items; any other item is dropped, a non-list
    /// reads as nil.
    func lenientStrings(forKey key: Key) -> [String]? {
        (try? decodeIfPresent([TextOrIgnored].self, forKey: key))?.compactMap(\.value)
    }
}

extension CustomEAConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        column = try c.decode(String.self, forKey: .column)
        type = try c.decode(EAType.self, forKey: .type)
        trueValue = try c.decodeIfPresent(String.self, forKey: .trueValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        warningThreshold = try c.decodeIfPresent(Int.self, forKey: .warningThreshold)
        criticalThreshold = try c.decodeIfPresent(Int.self, forKey: .criticalThreshold)
        currentVersions = c.lenientStrings(forKey: .currentVersions)
        warningDays = try c.decodeIfPresent(Int.self, forKey: .warningDays)
    }
}

extension SheetsConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        only = c.lenientStrings(forKey: .only)
        skip = c.lenientStrings(forKey: .skip)
        order = c.lenientStrings(forKey: .order)
    }
}

extension PlatformConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        complianceBenchmarks = c.lenientStrings(forKey: .complianceBenchmarks)
    }
}

extension JamfCLIConfig {
    /// A mistyped `keep_account_names` reads as false rather than failing the whole decode; the
    /// other keys decode as the synthesized initializer did.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dataDir = try c.decodeIfPresent(String.self, forKey: .dataDir)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        useCachedData = try c.decodeIfPresent(Bool.self, forKey: .useCachedData)
        requireManifest = try c.decodeIfPresent(Bool.self, forKey: .requireManifest)
        maxCacheAgeHours = try c.decodeIfPresent(Int.self, forKey: .maxCacheAgeHours)
        collectSkip = try? c.decodeIfPresent([StringOrIgnored].self, forKey: .collectSkip)?
            .compactMap(\.value)
        keepAccountNames = try? c.decodeIfPresent(Bool.self, forKey: .keepAccountNames)
        // A non-string item is dropped and the rest kept, as the pin reads the list; a non-list is nil.
        collectOptIn = (try? c.decodeIfPresent([StringOrIgnored].self, forKey: .collectOptIn))?
            .compactMap(\.value)
        runBudgetMinutes = try? c.decodeIfPresent(Int.self, forKey: .runBudgetMinutes)
        scanBudgetMinutes = try? c.decodeIfPresent(Int.self, forKey: .scanBudgetMinutes)
    }
}

// MARK: - ComplianceFramework

/// Controlled vocabulary for the `compliance.framework` config key.
///
/// Auditors must select from this list or use `.custom` for non-standard frameworks.
/// String raw values are the display labels rendered in HTML reports and exception lists.
enum ComplianceFramework: String, CaseIterable, Codable, Sendable {
    case nist80053r5Mod   = "NIST 800-53r5 Moderate"
    case nist80053r5High  = "NIST 800-53r5 High"
    case disaSTIGmacOS    = "DISA STIG macOS"
    case cisLevel1        = "CIS Level 1"
    case cisLevel2        = "CIS Level 2"
    case cmmcL2           = "CMMC Level 2"
    case fedRAMPModerate  = "FedRAMP Moderate"
    case custom           = "Custom"

    /// Parse a user-supplied string to a `ComplianceFramework` case.
    ///
    /// Matching is case-insensitive on the raw value. Simplified aliases are also accepted:
    /// - `"nist-800-53"`, `"nist 800-53"` → `.nist80053r5Mod`
    /// - `"stig"`, `"disa-stig"` → `.disaSTIGmacOS`
    /// - `"cis-l1"`, `"cis-level-1"` → `.cisLevel1`
    /// - `"cis-l2"`, `"cis-level-2"` → `.cisLevel2`
    /// - `"cmmc"`, `"cmmc-l2"` → `.cmmcL2`
    /// - `"fedramp"`, `"fedramp-mod"` → `.fedRAMPModerate`
    ///
    /// Returns `nil` when the string does not match any known case or alias.
    static func parse(rawValue: String) -> ComplianceFramework? {
        let normalized = rawValue.trimmingCharacters(in: .whitespaces)
        guard !normalized.isEmpty else { return nil }
        let lower = normalized.lowercased()

        // Exact match on raw values (case-insensitive)
        for c in allCases {
            if c.rawValue.lowercased() == lower { return c }
        }

        // Simplified aliases
        switch lower {
        case "nist-800-53", "nist 800-53", "nist800-53", "nist80053",
             "nist-800-53r5", "nist 800-53r5 moderate":
            return .nist80053r5Mod
        case "nist-800-53r5-high", "nist 800-53r5 high", "nist80053high":
            return .nist80053r5High
        case "stig", "disa-stig", "disa stig", "disa stig macos":
            return .disaSTIGmacOS
        case "cis-l1", "cis-level-1", "cis level 1", "cis1":
            return .cisLevel1
        case "cis-l2", "cis-level-2", "cis level 2", "cis2":
            return .cisLevel2
        case "cmmc", "cmmc-l2", "cmmc l2", "cmmc level 2":
            return .cmmcL2
        case "fedramp", "fedramp-mod", "fedramp moderate", "fedramp-moderate":
            return .fedRAMPModerate
        case "custom":
            return .custom
        default:
            return nil
        }
    }
}

// MARK: - compliance

/// A single mSCP/STIG baseline entry under `compliance.baselines`.
///
/// `failuresCountColumn` is the EA name whose integer value is the per-device
/// failure count for this baseline. Must match the `ea_name` field in
/// `ea-results` snapshots exactly (case-sensitive).
///
/// `failuresListColumn` is the optional EA name carrying the list of failed rule IDs
/// (`FailedRuleList` reads it); when set it enables the count-vs-list accuracy cross-check.
///
/// `ruleCount`, when a positive Int, is the validity bound for the failure count:
/// a parsed count greater than the baseline's total rule count is a garbage EA
/// value (broken audit script) and is treated as No Data rather than banding the
/// device High.
struct ComplianceBaselineConfig: Decodable, Sendable {
    var name: String
    var failuresCountColumn: String
    /// Optional EA column carrying the pipe-delimited failed-rule-ID list.
    var failuresListColumn: String?
    /// Total rule count for this baseline. When positive, a parsed failure count
    /// above this value is rejected as unparseable (No Data).
    var ruleCount: Int?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name
        case failuresCountColumn = "failures_count_column"
        case failuresListColumn = "failures_list_column"
        case ruleCount = "rule_count"
    }

    /// `failuresListColumn` defaults to `nil` so existing positional call sites
    /// `(name:failuresCountColumn:ruleCount:)` keep compiling unchanged.
    init(
        name: String,
        failuresCountColumn: String,
        failuresListColumn: String? = nil,
        ruleCount: Int? = nil
    ) {
        self.name = name
        self.failuresCountColumn = failuresCountColumn
        self.failuresListColumn = failuresListColumn
        self.ruleCount = ruleCount
    }
}

struct ComplianceConfig: Decodable, Sendable {
    var enabled: Bool?
    var failuresCountColumn: String?   // key is `failures_count_column`
    var failuresListColumn: String?    // key is `failures_list_column`
    var baselineLabel: String?
    var framework: String?             // key is `framework`; surfaces in Compliance Posture sheet
    /// Per-baseline list for multi-baseline mSCP/STIG tracking.
    ///
    /// When non-empty, each entry maps a baseline label to the EA column that
    /// carries its per-device failure count. The first entry is the "primary"
    /// baseline: its data drives `compliancePct` in the daily summary and the
    /// Compliance Benchmark trend.
    ///
    /// Backward compat: when absent, `MSCPComplianceService` synthesizes a
    /// single baseline from `failures_count_column` + `baseline_label` (the
    /// pre-baselines config shape). If both are absent the service returns no
    /// real-data result and the proxy remains active.
    var baselines: [ComplianceBaselineConfig]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled
        case failuresCountColumn = "failures_count_column"
        case failuresListColumn = "failures_list_column"
        case baselineLabel = "baseline_label"
        case framework
        case baselines
    }

    var isEnabled: Bool { enabled ?? false }
    /// The compliance framework label as configured. Returns empty when no
    /// framework has been chosen. Renderers should treat empty as "no framework
    /// configured" and either omit the label or show "Not configured" — they
    /// should NOT assume any specific framework on the user's behalf.
    var resolvedFramework: String {
        framework?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// Parse `framework` against the controlled vocabulary.
    /// Returns `nil` when the value is absent, empty, or does not match any known case.
    var parsedFramework: ComplianceFramework? {
        let raw = framework?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !raw.isEmpty else { return nil }
        return ComplianceFramework.parse(rawValue: raw)
    }

    /// Display label for the framework.
    ///
    /// Prefers the canonical `ComplianceFramework` raw value when the configured string
    /// matches a known case. Falls back to the operator's literal string when it doesn't
    /// match, or `"Not configured"` when no framework has been set.
    var displayFramework: String {
        if let parsed = parsedFramework { return parsed.rawValue }
        let raw = framework?.trimmingCharacters(in: .whitespaces) ?? ""
        return raw.isEmpty ? "Not configured" : raw
    }

    /// Normalized baseline list for `MSCPComplianceService`.
    ///
    /// Returns `baselines` when non-empty. Otherwise synthesizes a single
    /// entry from the legacy `failures_count_column` + `baseline_label`
    /// fields. Returns `[]` when neither is configured.
    var resolvedBaselines: [ComplianceBaselineConfig] {
        if let list = baselines, !list.isEmpty { return list }
        guard let col = failuresCountColumn,
              !col.trimmingCharacters(in: .whitespaces).isEmpty
        else { return [] }
        let label = baselineLabel?.trimmingCharacters(in: .whitespaces)
        let listCol = failuresListColumn?.trimmingCharacters(in: .whitespaces)
        return [ComplianceBaselineConfig(
            name: label.flatMap { $0.isEmpty ? nil : $0 } ?? "Compliance",
            failuresCountColumn: col,
            failuresListColumn: listCol.flatMap { $0.isEmpty ? nil : $0 },
            ruleCount: nil
        )]
    }
}

// MARK: - custom_eas (list, not dict)

struct CustomEAConfig: Decodable, Sendable {
    let name: String
    let column: String
    let type: EAType
    var trueValue: String?          // key is `true_value`
    var warningThreshold: Int?      // key is `warning_threshold`
    var criticalThreshold: Int?     // key is `critical_threshold`
    var currentVersions: [String]?  // key is `current_versions` (list)
    var warningDays: Int?            // key is `warning_days`

    enum EAType: String, Decodable, Sendable, CaseIterable, Identifiable {
        case boolean, percentage, version, text, date
        var id: String { rawValue }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, column, type
        case trueValue = "true_value"
        case warningThreshold = "warning_threshold"
        case criticalThreshold = "critical_threshold"
        case currentVersions = "current_versions"
        case warningDays = "warning_days"
    }
}

// MARK: - sheets

struct SheetsConfig: Decodable, Sendable {
    var only: [String]?
    var skip: [String]?
    /// User-defined tab order. Sheets listed here appear first in the specified order;
    /// remaining sheets append in their default order. Combined with `only`/`skip`:
    /// skipped sheets stay removed; `only` limits to the allowed subset; `order` controls
    /// position within the survivors.
    var order: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case only, skip, order
    }

    /// Apply `only`, `skip`, and `order` to a sheet plan.
    ///
    /// - Parameter plan: Ordered pairs of (name, closure) from the dashboard.
    /// - Returns: Reordered and filtered plan ready for sequential execution.
    /// - Note: Names in `order` that don't match any plan entry are silently skipped.
    ///   An empty `only` is no restriction, which is what `config.example.yaml` ships.
    func applyTo<T>(_ plan: [(name: String, write: T)]) -> [(name: String, write: T)] {
        let skipSet = Set((skip ?? []).map { $0.lowercased() })
        let onlySet = only.flatMap { $0.isEmpty ? nil : Set($0.map { $0.lowercased() }) }

        var survivors = plan.filter { entry in
            let lower = entry.name.lowercased()
            if skipSet.contains(lower) { return false }
            if let only = onlySet, !only.contains(lower) { return false }
            return true
        }

        guard let orderedNames = order, !orderedNames.isEmpty else { return survivors }

        let survivorNames = Set(survivors.map { $0.name.lowercased() })
        var result: [(name: String, write: T)] = []

        for name in orderedNames {
            let lower = name.lowercased()
            guard survivorNames.contains(lower) else { continue }
            if let idx = survivors.firstIndex(where: { $0.name.lowercased() == lower }) {
                result.append(survivors.remove(at: idx))
            }
        }
        result += survivors
        return result
    }

    /// True when these lists keep a tab called `name`.
    func keeps(_ name: String) -> Bool { !applyTo([(name: name, write: ())]).isEmpty }
}

// MARK: - thresholds

struct ThresholdsConfig: Decodable, Sendable {
    var staleDeviceDays: Int?          // key is `stale_device_days`
    var checkinOverdueDays: Int?
    var criticalDiskPercent: Int?
    var warningDiskPercent: Int?
    var certWarningDays: Int?
    var profileErrorWarning: Int?
    /// Which dates make a Mac stale (`stale_basis`). Never fails the decode: a word it does not
    /// know is skipped and named by Config Doctor.
    var staleBasis: StaleBasisSetting?
    var contactGapDays: WholeNumberSetting?   // key is `contact_gap_days`
    /// The failed share at which a deployment or patch policy is at warning and at critical.
    var deploymentFailureWarningPercent: Int?
    var deploymentFailureCriticalPercent: Int?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case staleDeviceDays = "stale_device_days"
        case checkinOverdueDays = "checkin_overdue_days"
        case criticalDiskPercent = "critical_disk_percent"
        case warningDiskPercent = "warning_disk_percent"
        case certWarningDays = "cert_warning_days"
        case profileErrorWarning = "profile_error_warning"
        case staleBasis = "stale_basis"
        case contactGapDays = "contact_gap_days"
        case deploymentFailureWarningPercent = "deployment_failure_warning_percent"
        case deploymentFailureCriticalPercent = "deployment_failure_critical_percent"
    }

    var resolvedStaleDays: Int { StaleRule.bounded(staleDeviceDays ?? 30) }
    var resolvedCheckinOverdueDays: Int { checkinOverdueDays ?? 7 }
    var resolvedCriticalDisk: Int { criticalDiskPercent ?? 90 }
    var resolvedWarningDisk: Int { warningDiskPercent ?? 80 }
    var resolvedCertWarningDays: Int { certWarningDays ?? 90 }
    var resolvedDiskLevels: ManagementHealth.DiskLevels {
        .init(warning: resolvedWarningDisk, critical: resolvedCriticalDisk)
    }
    var resolvedProfileErrorWarning: Int { profileErrorWarning ?? 10 }
    var resolvedStaleBasis: [StaleBasis] { staleBasis?.resolved ?? StaleBasis.default }

    /// `contact_gap_days` when it is a whole number from 1 to 365, else 14.
    var resolvedContactGapDays: Int {
        contactGapDays?.value.flatMap { ContactGap.dayRange.contains($0) ? $0 : nil }
            ?? ContactGap.defaultDays
    }

    var staleRule: StaleRule { StaleRule(days: resolvedStaleDays, basis: resolvedStaleBasis) }

    /// Each level outside 1-100 (or absent) takes its own default; then a warning above
    /// critical takes both defaults. Warning equal to critical is valid (every such row is
    /// critical). The one reader of the two keys: every surface and Config Doctor use it.
    var resolvedDeploymentLevels: DeploymentHealth.Levels {
        let defaults = DeploymentHealth.Levels.defaults
        let warning = Self.usableDeploymentPercent(deploymentFailureWarningPercent)
            ?? defaults.warning
        let critical = Self.usableDeploymentPercent(deploymentFailureCriticalPercent)
            ?? defaults.critical
        return warning > critical ? defaults : .init(warning: warning, critical: critical)
    }

    /// A typed deployment level the app uses as written (1-100); nil means the default applies.
    static func usableDeploymentPercent(_ value: Int?) -> Int? {
        value.flatMap { (1...100).contains($0) ? $0 : nil }
    }
}

/// `thresholds.stale_basis` as typed: a date or a list of dates. Never throws (the `AlertRule`
/// pattern), because a thrown error would fail the whole config.yaml decode.
struct StaleBasisSetting: Decodable, Sendable, Equatable {
    /// Each item as typed, in order. An item that is not text reads as an empty word.
    var words: [String]
    /// True when the value was neither text nor a list.
    var wrongShape = false

    init(words: [String], wrongShape: Bool = false) {
        self.words = words
        self.wrongShape = wrongShape
    }

    init(from decoder: Decoder) throws {
        let single = try? decoder.singleValueContainer()
        if let text = single.flatMap({ try? $0.decode(String.self) }) {
            self.init(words: [text])
        } else if var items = try? decoder.unkeyedContainer() {
            var found: [String] = []
            // `decode` moves past the item whether or not it reads, so this ends.
            while !items.isAtEnd {
                found.append((try? items.decode(Word.self))?.text ?? "")
            }
            self.init(words: found)
        } else {
            self.init(words: [], wrongShape: true)
        }
    }

    private struct Word: Decodable {
        let text: String?

        init(from decoder: Decoder) throws {
            text = (try? decoder.singleValueContainer())
                .flatMap { try? $0.decode(String.self) }
        }
    }

    /// The dates the app knows, each once.
    var known: [StaleBasis] {
        let parsed = words.compactMap(StaleBasis.parse)
        return StaleBasis.allCases.filter(parsed.contains)
    }

    /// The words that name no date.
    var skipped: [String] { words.filter { StaleBasis.parse($0) == nil } }

    /// What the app counts: the known dates, or the default when there are none.
    var resolved: [StaleBasis] { known.isEmpty ? StaleBasis.default : known }
}

/// A whole-number setting as typed. Never throws, so text where a number belongs costs that
/// setting, not the config.yaml decode.
struct WholeNumberSetting: Decodable, Sendable, Equatable {
    /// The number; nil when the value was not a whole number.
    var value: Int?
    /// What was typed, for a Config Doctor row.
    var typed: String

    init(value: Int?, typed: String) {
        self.value = value
        self.typed = typed
    }

    init(from decoder: Decoder) throws {
        guard let single = try? decoder.singleValueContainer() else {
            self.init(value: nil, typed: "")
            return
        }
        if let number = try? single.decode(Int.self) {
            self.init(value: number, typed: String(number))
        } else if let text = try? single.decode(String.self) {
            // YAMLCodec has no float branch: 14.5 and a quoted "14" both arrive as text.
            self.init(value: Int(text.trimmingCharacters(in: .whitespaces)), typed: text)
        } else if let flag = try? single.decode(Bool.self) {
            self.init(value: nil, typed: String(flag))
        } else {
            self.init(value: nil, typed: "")
        }
    }
}

extension ThresholdsConfig {
    /// A count that is not a whole number (`30.0`, `"30 days"`) reads as unset, so its default
    /// applies and Config Doctor names it, instead of failing the decode of the whole file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        staleDeviceDays = c.wholeNumber(.staleDeviceDays)
        checkinOverdueDays = c.wholeNumber(.checkinOverdueDays)
        criticalDiskPercent = c.wholeNumber(.criticalDiskPercent)
        warningDiskPercent = c.wholeNumber(.warningDiskPercent)
        certWarningDays = c.wholeNumber(.certWarningDays)
        profileErrorWarning = c.wholeNumber(.profileErrorWarning)
        staleBasis = try c.decodeIfPresent(StaleBasisSetting.self, forKey: .staleBasis)
        contactGapDays = try c.decodeIfPresent(WholeNumberSetting.self, forKey: .contactGapDays)
        deploymentFailureWarningPercent = c.wholeNumber(.deploymentFailureWarningPercent)
        deploymentFailureCriticalPercent = c.wholeNumber(.deploymentFailureCriticalPercent)
    }
}

extension KeyedDecodingContainer {
    /// The key's whole number through `WholeNumberSetting`; nil when absent or not one.
    func wholeNumber(_ key: Key) -> Int? {
        ((try? decodeIfPresent(WholeNumberSetting.self, forKey: key)) ?? nil)?.value
    }
}

extension StaleBasisSetting {
    /// From a value of `ConfigLoader.rawMapping`: text, a list, or anything else (wrong shape).
    init(raw: Any?) {
        switch raw {
        case nil, is NSNull: self.init(words: [])
        case let text as String: self.init(words: [text])
        case let items as [Any]: self.init(words: items.map { $0 as? String ?? "" })
        default: self.init(words: [], wrongShape: true)
        }
    }
}

extension WholeNumberSetting {
    /// From a value of `ConfigLoader.rawMapping`. A boolean is not a number even though
    /// `NSNumber` would read it as one.
    init?(raw: Any?) {
        switch raw {
        case nil, is NSNull: return nil
        case let flag as Bool: self.init(value: nil, typed: String(flag))
        case let number as Int: self.init(value: number, typed: String(number))
        case let text as String:
            self.init(value: Int(text.trimmingCharacters(in: .whitespaces)), typed: text)
        default: self.init(value: nil, typed: "")
        }
    }
}

extension ReportConfig {
    /// The stale rule of this config: `thresholds.stale_device_days` and `stale_basis`.
    var staleRule: StaleRule { thresholds?.staleRule ?? StaleRule(days: 30) }
    var contactGapDays: Int { thresholds?.resolvedContactGapDays ?? ContactGap.defaultDays }
}

// MARK: - output

struct OutputConfig: Decodable, Sendable {
    var outputDir: String?          // key is `output_dir`
    var timestampOutputs: Bool?
    var archiveEnabled: Bool?
    var archiveDir: String?
    var keepLatestRuns: Int?        // key is `keep_latest_runs`
    /// `csv_folder`: write a folder of CSVs, one per workbook tab, beside every report workbook.
    var csvFolder: Bool?
    /// `timestamp_authority`: an RFC 3161 authority's https URL; each run's manifest hash is
    /// sent there and the reply saved as `<stem>.tsr`. Absent is off.
    var timestampAuthority: String?
    /// `file_prefix`: what every generated report's name starts with (default `jamf`).
    var filePrefix: String?
    /// `latest_copy`: after a run, also copy each file it made into `Latest` in the reports
    /// folder, named without the time stamp.
    var latestCopy: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case outputDir = "output_dir"
        case timestampOutputs = "timestamp_outputs"
        case archiveEnabled = "archive_enabled"
        case archiveDir = "archive_dir"
        case keepLatestRuns = "keep_latest_runs"
        case csvFolder = "csv_folder"
        case timestampAuthority = "timestamp_authority"
        case filePrefix = "file_prefix"
        case latestCopy = "latest_copy"
    }

    var resolvedOutputDir: String { outputDir?.trimmingCharacters(in: .whitespaces) ?? "Generated Reports" }
    var isArchiveEnabled: Bool { archiveEnabled ?? true }
    /// Never below 1: `archiveOldRuns` keeps this many, so 0 archived the report just written
    /// and a negative number trapped in `dropFirst`.
    var resolvedKeepLatestRuns: Int { max(1, keepLatestRuns ?? 10) }
    var writesCSVFolder: Bool { csvFolder ?? false }
    var writesLatestCopy: Bool { latestCopy ?? false }
    /// `file_prefix` when it can start a file name, else `jamf` (`ExportNaming.validFilePrefix`).
    var resolvedFilePrefix: String {
        ExportNaming.validFilePrefix(filePrefix) ?? ExportNaming.defaultFilePrefix
    }
    /// `timestamp_authority` when it is an https URL with a host; anything else is off.
    var timestampAuthorityURL: URL? {
        let typed = (timestampAuthority ?? "").trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: typed), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }
}

extension OutputConfig {
    /// `keep_latest_runs` that is not a whole number reads as unset (10), as the thresholds do.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outputDir = try c.decodeIfPresent(String.self, forKey: .outputDir)
        timestampOutputs = try c.decodeIfPresent(Bool.self, forKey: .timestampOutputs)
        archiveEnabled = try c.decodeIfPresent(Bool.self, forKey: .archiveEnabled)
        archiveDir = try c.decodeIfPresent(String.self, forKey: .archiveDir)
        keepLatestRuns = c.wholeNumber(.keepLatestRuns)
        // A mistyped value reads as off instead of failing the whole config.yaml decode.
        csvFolder = try? c.decodeIfPresent(Bool.self, forKey: .csvFolder)
        timestampAuthority = try? c.decodeIfPresent(String.self, forKey: .timestampAuthority)
        filePrefix = try? c.decodeIfPresent(String.self, forKey: .filePrefix)
        latestCopy = try? c.decodeIfPresent(Bool.self, forKey: .latestCopy)
    }
}

// MARK: - charts

struct ChartsConfig: Decodable, Sendable {
    var enabled: Bool?
    var savePng: Bool?
    var embedInXlsx: Bool?
    var historicalCsvDir: String?   // key is `historical_csv_dir`
    var osAdoption: OSAdoptionConfig?
    var complianceTrend: ComplianceTrendConfig?
    var deviceStateTrend: DeviceStateTrendConfig?
    /// `plain`, `guided` or `annotated` (`ChartStory`); anything else reads as `guided`, and a
    /// value that is not text never fails the decode.
    var story: StringOrIgnored?
    /// `standard` or `colour_blind_safe` (`ChartColourSet`); anything else reads as `standard`.
    var palette: StringOrIgnored?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled
        case story, palette
        case savePng = "save_png"
        case embedInXlsx = "embed_in_xlsx"
        case historicalCsvDir = "historical_csv_dir"
        case osAdoption = "os_adoption"
        case complianceTrend = "compliance_trend"
        case deviceStateTrend = "device_state_trend"
    }

    var isEnabled: Bool { enabled ?? true }
}

struct OSAdoptionConfig: Decodable, Sendable {
    var perMajorCharts: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case perMajorCharts = "per_major_charts"
    }
}

struct ComplianceTrendConfig: Decodable, Sendable {
    var enabled: Bool?

    /// Absent means on, as `config.example.yaml` documents; `false` turns the chart off.
    var isEnabled: Bool { enabled ?? true }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled
    }
}

struct DeviceStateTrendConfig: Decodable, Sendable {
    var enabled: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled
    }
}

// MARK: - branding

struct BrandingConfig: Decodable, Sendable {
    var orgName: String?
    var logoPath: String?
    var accentColor: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case orgName = "org_name"
        case logoPath = "logo_path"
        case accentColor = "accent_color"
    }

    var resolvedOrgName: String { orgName?.trimmingCharacters(in: .whitespaces) ?? "" }
    var resolvedAccentColor: String { accentColor?.trimmingCharacters(in: .whitespaces) ?? "#2D5EA2" }

    /// The accent both reports use: the typed colour when it is `#RGB` or `#RRGGBB`, else
    /// `#2D5EA2`. Anything else could break out of the workbook's styles XML, the report's
    /// CSS or a chart's JS string (P9-A-02).
    var sanitizedAccentColor: String {
        let value = resolvedAccentColor
        let digits = value.dropFirst()
        guard value.first == "#", [3, 6].contains(digits.count),
              digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return "#2D5EA2" }
        return value
    }

    /// `sanitizedAccentColor` as 0xRRGGBB (`#RGB` spread to six digits), for the Config
    /// screen's swatch, which shows the colour the reports will use.
    var sanitizedAccentRGB: UInt32 {
        var digits = String(sanitizedAccentColor.dropFirst())
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        return UInt32(digits, radix: 16) ?? 0x2D5EA2
    }
}

// MARK: - protect

/// Configuration for Jamf Protect integration.
/// Protect uses a separate GraphQL API with its own OAuth2 credentials,
/// managed by jamf-cli via a named `--profile`. When `enabled` is false
/// (or absent), all protect commands are skipped silently.
struct ProtectConfig: Decodable, Sendable {
    var enabled: Bool?
    var profile: String?
    /// `backup_on_synced_storage`: back Protect up even when the workspace is on storage other
    /// Macs reach. Absent or anything but a boolean reads as off; Config Doctor names a value
    /// that is not one. On a shared workspace `SharedConfigPin` decides what this Mac uses.
    var backupOnSyncedStorage: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, profile
        case backupOnSyncedStorage = "backup_on_synced_storage"
    }

    init(enabled: Bool? = nil, profile: String? = nil, backupOnSyncedStorage: Bool? = nil) {
        self.enabled = enabled
        self.profile = profile
        self.backupOnSyncedStorage = backupOnSyncedStorage
    }

    /// A mistyped `backup_on_synced_storage` reads as off rather than failing the whole decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        profile = try container.decodeIfPresent(String.self, forKey: .profile)
        backupOnSyncedStorage = try? container.decodeIfPresent(
            Bool.self, forKey: .backupOnSyncedStorage)
    }

    var isEnabled: Bool { enabled ?? false }
    var backsUpOnSyncedStorage: Bool { backupOnSyncedStorage ?? false }
    var resolvedProfile: String { profile?.trimmingCharacters(in: .whitespaces) ?? "" }
}

// MARK: - backup

/// `backup:` settings for the Jamf Pro half of a backup.
struct BackupConfig: Decodable, Sendable {
    /// `pro_on_synced_storage`: back Jamf Pro up even when the workspace is on storage other
    /// Macs reach. Absent means the operator has not chosen yet (the app asks). A value that is
    /// not a boolean, or a `backup:` that is not a mapping, reads as false: a typo fails toward
    /// keeping Jamf Pro off shared storage, and Config Doctor names it. On a shared workspace
    /// `SharedConfigPin` decides what this Mac uses.
    var proOnSyncedStorage: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case proOnSyncedStorage = "pro_on_synced_storage"
    }

    init(proOnSyncedStorage: Bool? = nil) { self.proOnSyncedStorage = proOnSyncedStorage }

    /// A mistyped value or block costs this block only, never the whole config.yaml decode.
    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            proOnSyncedStorage = false
            return
        }
        if let typed = try? container.decodeIfPresent(Bool.self, forKey: .proOnSyncedStorage) {
            proOnSyncedStorage = typed
        } else {
            proOnSyncedStorage = container.contains(.proOnSyncedStorage)
                && ((try? container.decodeNil(forKey: .proOnSyncedStorage)) != true) ? false : nil
        }
    }
}

// MARK: - school_cli

/// Configuration for Jamf School integration.
/// School uses API-key auth (no bearer token), managed by jamf-cli via a named `--profile`.
/// When `enabled` is false (or absent), all school commands are skipped and the profile
/// is treated as Jamf Pro for collect routing. Written by `OnboardingFlow.writeSchoolConfig`
/// on the Jamf School onboarding path, where `profile` is the workspace's own profile.
struct SchoolCLIConfig: Decodable, Sendable {
    var enabled: Bool?
    var profile: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, profile
    }

    var isEnabled: Bool { enabled ?? false }
    var resolvedProfile: String { profile?.trimmingCharacters(in: .whitespaces) ?? "" }

    /// School is this workspace's product: enabled, and the profile is blank or the
    /// workspace's own.
    func isPrimary(forWorkspace workspace: String) -> Bool {
        isEnabled && (resolvedProfile.isEmpty || resolvedProfile == workspace)
    }

    /// Enabled, but naming a jamf-cli profile other than the workspace's own: a School login
    /// recorded in a Jamf Pro workspace, which the app does not use there.
    func isForeign(toWorkspace workspace: String) -> Bool {
        isEnabled && !isPrimary(forWorkspace: workspace)
    }
}

// MARK: - profiles

/// `profiles:` — the jamf-cli profile that serves each product in this workspace (environment).
/// A blank or absent slot is a product the environment does not have. When the block is present
/// the old keys (`jamf_cli.profile`, `protect.enabled/profile`, `school_cli`) are not read for
/// profiles; `EnvironmentProfiles.resolve` is the one reader of both forms. Slots decode like
/// `jamf_cli.profile`: an unquoted number reads as its digits, any other non-text value fails the
/// decode, which Config Doctor reports.
struct ProfilesConfig: Decodable, Sendable, Equatable {
    var jamfPro: String?
    var platform: String?
    var jamfSchool: String?
    var protect: String?
    var securityCloud: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case jamfPro = "jamf_pro"
        case platform
        case jamfSchool = "jamf_school"
        case protect
        case securityCloud = "security_cloud"
    }
}

// MARK: - notify (opt-in webhook digest)

/// `notify:` block — opt-in scheduled-run webhook digest. OFF by default; the
/// operator must set `enabled: true`, a `provider`, and an `https://` `url`.
struct NotifyConfig: Decodable, Sendable {
    enum Provider: String, Decodable, Sendable, CaseIterable { case teams, slack }

    /// Payload verbosity. `full` (default) sends metric names/values, error text,
    /// and schedule names; `minimal` sends event facts only (counts and statuses,
    /// no values or free text) — for headless deployments that want the webhook
    /// as a doorbell, not a data channel.
    enum Detail: String, Decodable, Sendable, CaseIterable { case full, minimal }

    var enabled: Bool?
    var provider: String?
    var url: String?
    var detail: String?
    /// `heartbeat`: the background tick posts one short "still running" card a day. Absent or
    /// anything but a boolean reads as off; Config Doctor names a value that is not one.
    var heartbeat: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, provider, url, detail, heartbeat
    }

    init(
        enabled: Bool? = nil, provider: String? = nil, url: String? = nil, detail: String? = nil,
        heartbeat: Bool? = nil
    ) {
        self.enabled = enabled
        self.provider = provider
        self.url = url
        self.detail = detail
        self.heartbeat = heartbeat
    }

    /// A mistyped `heartbeat` reads as off rather than failing the whole config.yaml decode:
    /// it is a switch, and a scheduled run must not stop over it.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        provider = try container.decodeIfPresent(String.self, forKey: .provider)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        heartbeat = try? container.decodeIfPresent(Bool.self, forKey: .heartbeat)
    }

    var isEnabled: Bool { enabled ?? false }
    var sendsHeartbeat: Bool { heartbeat ?? false }
    var resolvedProvider: Provider {
        Provider(rawValue: (provider ?? "teams").lowercased()) ?? .teams
    }
    /// Absent means `full`. A value that is neither `full` nor `minimal` means `minimal`: a
    /// privacy setting nobody could read must fail toward sending less.
    var resolvedDetail: Detail {
        Detail(rawValue: (detail ?? "full").lowercased()) ?? .minimal
    }
    var resolvedURL: String { url?.trimmingCharacters(in: .whitespaces) ?? "" }
    /// Usable only when enabled AND a usable https URL is present — the gate
    /// every send path checks so an off/misconfigured block silently no-ops.
    var isUsable: Bool { isEnabled && resolvedURL.lowercased().hasPrefix("https://") }
}

// MARK: - alerts (metric-threshold webhook alerting)

/// `alerts:` block — opt-in metric-threshold alerting (2.6 "trust trio" #1).
/// OFF by default. When enabled AND `notify:` is usable, a scheduled run that
/// COLLECTED evaluates its rules against the fresh `DailySummary` and posts one
/// webhook attention card if any rule trips. Alerts reuse the `notify:` webhook
/// — they add no URL of their own.
struct AlertsConfig: Decodable, Sendable {
    var enabled: Bool?
    var rules: [AlertRule]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, rules
    }

    var isEnabled: Bool { enabled ?? false }

    /// Rules that are complete enough to evaluate. A rule is dropped if it has
    /// no metric, no operator, an unknown metric/operator, or no usable
    /// threshold — so a half-edited rule silently no-ops rather than mis-firing.
    /// A threshold must be finite (rejects a "nan"/"inf" string that parsed to a
    /// non-finite Double), non-negative (a negative threshold is meaningless
    /// for every operator: below/above on 0–100 metrics and drops_more_than
    /// expects a positive drop) and at most `AlertRule.maxThreshold`. A drop rule's
    /// `lookback_days` must be 1 to `AlertRule.maxLookbackDays`.
    var resolvedRules: [AlertRule] {
        (rules ?? []).filter { rule in
            guard let metric = rule.metric, let known = AlertMetric(rawValue: metric),
                  let when = rule.when, let comparison = AlertRule.Comparison(rawValue: when),
                  known.accepts(comparison),
                  let threshold = rule.threshold,
                  threshold.isFinite, threshold >= 0,
                  threshold <= AlertRule.maxThreshold,
                  rule.lookbackIsAccepted else { return false }
            return true
        }
    }
}

/// A single alert rule. `when` is one of "below" | "above" | "drops_more_than";
/// `lookback_days` is only meaningful for `drops_more_than` (compares the fresh
/// value against a prior summary at least that many days older).
struct AlertRule: Decodable, Sendable, Equatable {
    enum Comparison: String, Decodable, Sendable, CaseIterable {
        case below, above
        case dropsMoreThan = "drops_more_than"
    }

    /// The largest threshold a rule may carry. Percent metrics top out at 100 and the count
    /// metrics (stale, P0, total devices) at a fleet's size, so a billion is far past any real
    /// rule: a larger value is a typo (`1e19`), and the rule is dropped.
    static let maxThreshold: Double = 1_000_000_000

    /// The longest `lookback_days` a drop rule may carry: ten years, a typo guard. The daily
    /// summaries are kept for ever unless `retention.include_summaries` is on, so a long
    /// lookback can still find its prior; a value past ten years never will.
    static let maxLookbackDays = 3650

    var metric: String?
    var when: String?
    var threshold: Double?
    var lookbackDays: Int?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case metric, when, threshold
        case lookbackDays = "lookback_days"
    }

    /// Memberwise-style init retained for tests and programmatic construction
    /// (a custom `init(from:)` would otherwise suppress the synthesized one).
    init(metric: String? = nil, when: String? = nil,
         threshold: Double? = nil, lookbackDays: Int? = nil) {
        self.metric = metric
        self.when = when
        self.threshold = threshold
        self.lookbackDays = lookbackDays
    }

    /// Tolerant decode. The `alerts:` block is the only place a `Double`
    /// (`threshold`) reaches the config schema, and `YAMLCodec` has no float
    /// branch — a fractional YAML scalar (`threshold: 90.5`) arrives here as the
    /// JSON STRING "90.5" while an integer scalar (`threshold: 90`) arrives as a
    /// JSON number. Both shapes must decode, and NOTHING malformed in an alerts
    /// rule may throw out of init (a thrown error kills the WHOLE config decode
    /// → every collect/generate aborts). Every field degrades to nil; a rule
    /// with a nil/garbage threshold is dropped later by `resolvedRules`.
    init(from decoder: Decoder) throws {
        // A malformed rule may not even be a keyed mapping (e.g. a bare scalar
        // or a nested object where a scalar was expected). Fail soft to all-nil.
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init()
            return
        }
        // Delegating initializer: one branch calls self.init(), so every branch
        // must delegate — compute locals, then delegate once.
        let metric = (try? c.decodeIfPresent(String.self, forKey: .metric)) ?? nil
        let when = (try? c.decodeIfPresent(String.self, forKey: .when)) ?? nil
        self.init(
            metric: metric,
            when: when,
            threshold: AlertRule.tolerantDouble(c, .threshold),
            lookbackDays: AlertRule.tolerantInt(c, .lookbackDays)
        )
    }

    /// Decode a numeric field that may arrive as a JSON number OR a string
    /// (the YAMLCodec fractional/quoted-scalar case). Number → string(Double)
    /// → nil; never throws. A non-parseable string yields nil so the rule drops.
    private static func tolerantDouble(
        _ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys
    ) -> Double? {
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(i) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return Double(s.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// Same tolerance for `lookback_days` — a quoted "7" would otherwise throw.
    private static func tolerantInt(
        _ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys
    ) -> Int? {
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return Int(s.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// Default 7 — only consulted by `drops_more_than`.
    var resolvedLookbackDays: Int { lookbackDays ?? 7 }

    /// False for a drop rule whose `lookback_days` is below 1 (its cutoff would fall on today or
    /// later, so the prior would be the day before) or past `maxLookbackDays`. `below` and
    /// `above` have no lookback, so the key is never read for them.
    var lookbackIsAccepted: Bool {
        guard resolvedComparison == .dropsMoreThan, let days = lookbackDays else { return true }
        return (1...Self.maxLookbackDays).contains(days)
    }
    var resolvedComparison: Comparison? { when.flatMap(Comparison.init(rawValue:)) }
    var resolvedMetric: AlertMetric? { metric.flatMap(AlertMetric.init(rawValue:)) }
}

// MARK: - ai (macOS 27 opt-in intelligence layer)

/// `ai:` block — opt-in on-device fleet-insight generation (macOS 27+).
/// OFF by default; inert on every OS below 27. Mirrors the `notify:` pattern:
/// the struct decodes on every toolchain (config parsing is independent of
/// FoundationModels availability); the actual model code is gated elsewhere.
///
/// Apple Foundation Models is on-device only: the `fm` CLI lists exactly one
/// model ("system — On-device Apple Foundation Model"), and the Private Cloud
/// Compute tier this block once carried was never reachable anyway — PCC needs
/// an Apple-granted entitlement tied to App Store distribution, which a
/// Developer ID build cannot obtain. The `pcc` tier, the `lock_on_device`
/// override that existed to refuse it, and the never-built `external` tier with
/// its `external:` sub-block are gone; on-device is the default and the only
/// behaviour.
///
/// A config that still names `tier: pcc` or `tier: external` decodes to
/// `.onDevice` via `resolvedTier`'s unknown-value fallback, and a stale
/// `lock_on_device` key or `external:` sub-block is ignored — none of them
/// breaks an existing workspace, and the next Settings save drops them.
struct AIConfig: Decodable, Sendable {
    enum Tier: String, Decodable, Sendable, CaseIterable {
        case onDevice = "on_device"
    }

    enum ReasoningLevel: String, Decodable, Sendable, CaseIterable {
        case light, moderate, deep
    }

    var enabled: Bool?
    var tier: String?
    var reasoningLevel: String?
    /// `include_in_reports` (2.10): the model-written summary in reports generated from the
    /// app. Off when absent, so turning on the insight cards keeps reports statistical.
    var includeInReports: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, tier
        case reasoningLevel = "reasoning_level"
        case includeInReports = "include_in_reports"
    }

    var isEnabled: Bool { enabled ?? false }
    var resolvedTier: Tier {
        Tier(rawValue: (tier ?? "on_device").lowercased()) ?? .onDevice
    }
    var resolvedReasoningLevel: ReasoningLevel {
        ReasoningLevel(rawValue: (reasoningLevel ?? "light").lowercased()) ?? .light
    }
    /// Usable only when enabled — the on/off gate every generator-construction
    /// site checks so a disabled block never spins up any model. On-device needs
    /// no URL/key, so `isEnabled` is the whole test.
    var isUsable: Bool { isEnabled }
    /// Whether a report generated from the app gets the AI summary: AI on, and asked for.
    var writesReportSummary: Bool { isUsable && (includeInReports ?? false) }
}

// MARK: - retention (snapshot archive/cleanup)

/// `retention:` block — admin-controlled snapshot lifecycle (v2.2.0).
///
/// **OFF by default** — raw jamf-cli snapshots are kept indefinitely so per-device
/// history stays available (the old jamf_reports_cli generated graphs from raw
/// data, not just summaries). When enabled, the default mode is `archive`: old
/// snapshots are MOVED to an archive folder (still on disk; the admin decides
/// whether to trash them), not deleted. `delete` mode removes them outright.
/// Summaries (the durable trend source) are never touched unless
/// `include_summaries` is explicitly true.
struct RetentionConfig: Decodable, Sendable {
    enum Mode: String, Decodable, Sendable, CaseIterable { case archive, delete }

    var enabled: Bool?
    var mode: String?
    var snapshotKeepDays: Int?
    var snapshotKeepCount: Int?
    var includeSummaries: Bool?
    var archiveDir: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled
        case mode
        case snapshotKeepDays = "snapshot_keep_days"
        case snapshotKeepCount = "snapshot_keep_count"
        case includeSummaries = "include_summaries"
        case archiveDir = "archive_dir"
    }

    var isEnabled: Bool { enabled ?? false }
    var resolvedMode: Mode { Mode(rawValue: (mode ?? "archive").lowercased()) ?? .archive }
    /// Snapshots older than this many days are archived/deleted. <= 0 turns the age rule off, so
    /// age protects nothing and only `keepCount` does: with a count floor the sweep acts on every
    /// older file; with no floor either, retention is inactive and removes nothing. Default 365.
    var keepDays: Int { snapshotKeepDays ?? 365 }
    /// Always keep at least this many newest files per kind regardless of age.
    /// 0 = no count floor. Default 0.
    var keepCount: Int { max(0, snapshotKeepCount ?? 0) }
    var includesSummaries: Bool { includeSummaries ?? false }
    var resolvedArchiveDir: String { archiveDir?.trimmingCharacters(in: .whitespaces) ?? "" }
}

// MARK: - shared_workspace (multi-machine coordination)

/// `shared_workspace:` block (2.7.0) — how this workspace behaves when more
/// than one Mac writes to it.
///
/// Unlike the workspace root itself (per-machine, in preferences — a sync
/// provider mounts the same folder at a different path under each user's
/// home), these settings live in the workspace's own `config.yaml` so every
/// machine sharing the folder reads the same policy.
struct SharedWorkspaceConfig: Decodable, Sendable {
    /// Tri-state. Absent means auto: coordination turns on when the workspace
    /// resolves to a synced volume. Set explicitly to force it on for a share
    /// the provider detection does not recognise, or off for a single-Mac
    /// folder that merely happens to live under a synced path.
    var enabled: Bool?
    var claimTtlMinutes: Int?
    var minCollectIntervalHours: Int?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled
        case claimTtlMinutes = "claim_ttl_minutes"
        case minCollectIntervalHours = "min_collect_interval_hours"
    }

    /// Resolve the tri-state against a detected provider.
    func isEnabled(workspaceIsSynced: Bool) -> Bool { enabled ?? workspaceIsSynced }

    /// How long a claim stays valid. Floored at 5 minutes so a typo cannot
    /// produce a lease that expires before the collect it guards; capped at
    /// 12 hours so a crashed machine cannot hold the folder for a week.
    var claimTTL: TimeInterval {
        let minutes = min(max(claimTtlMinutes ?? 45, 5), 720)
        return TimeInterval(minutes * 60)
    }

    /// Skip a collect when another host collected inside this window.
    ///
    /// 0 disables the check — each machine then collects on its own schedule,
    /// which is a legitimate choice when they cover different tenants. Capped
    /// at a week for the same reason `claimTTL` is capped: this value lives in
    /// the *shared* config, so one mistyped digit (`120` for `12`) would stand
    /// every Mac down for five days, and nobody would see a failure — only an
    /// absence of runs.
    var minCollectInterval: TimeInterval {
        TimeInterval(min(max(0, minCollectIntervalHours ?? 12), 168) * 3600)
    }
}

// MARK: - exceptions (list, not dict)

/// A single documented compliance exception or waiver entry under `exceptions:` in config.yaml.
///
/// The HTML renderer marks a row "Expired" when `expires_date` is a `yyyy-MM-dd` date that has
/// passed, and "Not valid" when it is typed but cannot be read. No `expires_date` is no expiry.
struct ConfigException: Decodable, Sendable, Equatable {
    let id: String
    let description: String
    let signedOffBy: String
    let signedOffDate: String
    var expiresDate: String?
    var linkedFinding: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, description
        case signedOffBy = "signed_off_by"
        case signedOffDate = "signed_off_date"
        case expiresDate = "expires_date"
        case linkedFinding = "linked_finding"
    }

    /// The typed expiry as a day; nil when there is none or it cannot be read.
    func expiryDay(in timeZone: TimeZone = .current) -> Date? {
        let typed = (expiresDate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !DeviceInventoryService.lacksFullYear(typed) else { return nil }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timeZone
        // Read at noon: where the clocks jump at midnight, that day has no midnight to parse.
        day.dateFormat = "yyyy-MM-dd HH"
        return day.date(from: "\(typed) 12")
    }

    /// A typed expiry that cannot be read makes the exception not valid, never one without expiry.
    var hasUnreadExpiry: Bool { !(expiresDate ?? "").isEmpty && expiryDay() == nil }

    init(
        id: String,
        description: String,
        signedOffBy: String,
        signedOffDate: String,
        expiresDate: String? = nil,
        linkedFinding: String? = nil
    ) {
        self.id = id
        self.description = description
        self.signedOffBy = signedOffBy
        self.signedOffDate = signedOffDate
        self.expiresDate = expiresDate
        self.linkedFinding = linkedFinding
    }
}

// MARK: - html

/// Configuration for the HTML instance report (`html:` top-level block).
struct HTMLReportConfig: Decodable, Sendable {
    var sectionLimits: HTMLSectionLimits?
    /// `with_workbook`: write the HTML report beside every report workbook. Absent or
    /// anything but a boolean reads as off; Config Doctor names a value that is not one.
    var withWorkbook: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case sectionLimits = "section_limits"
        case withWorkbook = "with_workbook"
    }

    init(sectionLimits: HTMLSectionLimits? = nil, withWorkbook: Bool? = nil) {
        self.sectionLimits = sectionLimits
        self.withWorkbook = withWorkbook
    }

    /// A mistyped `with_workbook` falls back to off rather than failing the whole
    /// config.yaml decode: it is a switch, and a scheduled run must not stop over it.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sectionLimits = try container.decodeIfPresent(
            HTMLSectionLimits.self, forKey: .sectionLimits)
        withWorkbook = try? container.decodeIfPresent(Bool.self, forKey: .withWorkbook)
    }

    var writesWithWorkbook: Bool { withWorkbook ?? false }
}

/// Configurable display caps for HTML report sections.
///
/// `protectAlerts` is bounded [1, 200]; values outside this range are clamped
/// silently.
struct HTMLSectionLimits: Decodable, Sendable {
    var protectAlerts: Int?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case protectAlerts = "protect_alerts"
    }

    /// Maximum protect alerts to display per run. Clamped to [1, 200].
    var resolvedProtectAlerts: Int {
        let raw = protectAlerts ?? 25
        if raw < 1 || raw > 200 {
            AppLogger.collect.warning(
                "html.section_limits.protect_alerts=\(raw) out of [1,200]; clamped."
            )
            return max(1, min(200, raw))
        }
        return raw
    }
}

// MARK: - platform

struct PlatformConfig: Decodable, Sendable {
    var complianceBenchmarks: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case complianceBenchmarks = "compliance_benchmarks"
    }

    /// Configured titles, trimmed, with blanks and repeats dropped. A title listed twice was
    /// collected twice and its rows saved twice.
    var benchmarkTitles: [String] {
        var seen: Set<String> = []
        return (complianceBenchmarks ?? []).compactMap { raw in
            let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return !title.isEmpty && seen.insert(title).inserted ? title : nil
        }
    }
}

// MARK: - YAML loader

/// Minimal YAML-to-Decodable bridge using the existing `YAMLCodec` infrastructure.
/// Falls back to property-by-property scanning via `WorkspacePaths.configValue` for
/// simple scalars, but for full `ReportConfig` deserialization we convert the YAML
/// document to JSON first.
/// Tests written against the older `ConfigDecoder` symbol resolve via this
/// top-level alias. Production callers prefer `ConfigLoader`.
typealias ConfigDecoder = ConfigLoader

enum ConfigLoader {

    enum LoadError: Error, LocalizedError {
        case fileNotFound(URL)
        case encodingError(URL)
        case decodeError(String, Error)
        case fileTooLarge(URL, bytes: Int)
        case notRegularFile(URL)
        /// A link at the name (`hard` false), or a file with another hard link (`hard` true):
        /// what is read, copied or rewritten through it may be another file, so the file itself
        /// is what the app uses.
        case linked(URL, hard: Bool)
        /// The workspace's folder, or the one it is in, is there and cannot be listed. A shared
        /// setting then has nothing to be checked against (`SharedConfigPin`).
        case folderNotListed

        var errorDescription: String? {
            switch self {
            case .fileNotFound(let u): return "config.yaml not found at \(u.path)"
            case .encodingError(let u): return "Could not read config.yaml at \(u.path)"
            case .notRegularFile(let u):
                return "config.yaml at \(u.path) is not a regular file"
            case .linked(let u, let hard):
                return "config.yaml at \(u.path) is "
                    + (hard ? "a file with another hard link" : "a link to another file")
                    + ", so the app did not use it; " + ConfigLoader.linkedAdvice(hard: hard)
            case .folderNotListed: return ConfigLoader.unreadableText(for: self)
            case .fileTooLarge(let u, let bytes):
                return "config.yaml at \(u.path) is \(bytes) bytes, over the "
                    + "\(ConfigLoader.maxConfigBytes / 1_048_576) MB limit"
            case .decodeError(let ctx, let e):
                if let detail = ConfigLoader.describeDecodingFailure(e) {
                    return "Config decode failed (\(ctx)): \(detail)"
                }
                return "Config decode failed (\(ctx)): \(e.englishDescription)"
            }
        }

        /// The YAML key path + problem, when the underlying error is a
        /// `DecodingError` — e.g. `compliance.baselines[0]: missing
        /// 'name'`. Nil for non-decoding failures.
        var keyPathDetail: String? {
            guard case .decodeError(_, let underlying) = self else { return nil }
            return ConfigLoader.describeDecodingFailure(underlying)
        }
    }

    /// Render a `DecodingError` as a YAML key path plus a one-phrase problem
    /// statement. The decoder always knows exactly where it gave up — "the
    /// file may be corrupt" threw that information away (#181 field report).
    static func describeDecodingFailure(_ error: Error) -> String? {
        guard let decoding = error as? DecodingError else { return nil }
        func path(_ keys: [CodingKey]) -> String {
            // A key is text the file's author typed (a map key can be any text), so each is
            // cleaned here and every screen, refusal and run record gets the same detail.
            let joined = keys.map { key in
                key.intValue.map { "[\($0)]" } ?? ConfigSchema.displayText(key.stringValue)
            }.joined(separator: ".")
            return joined.replacingOccurrences(of: ".[", with: "[")
        }
        switch decoding {
        case .keyNotFound(let key, let context):
            let location = path(context.codingPath)
            return location.isEmpty
                ? "missing '\(key.stringValue)'"
                : "\(location): missing '\(key.stringValue)'"
        case .typeMismatch(_, let context):
            return "\(path(context.codingPath)): value has the wrong type"
        case .valueNotFound(_, let context):
            return "\(path(context.codingPath)): null where a value is required"
        case .dataCorrupted(let context):
            let location = path(context.codingPath)
            return location.isEmpty
                ? "file is not valid YAML"
                : "\(location): invalid value"
        @unknown default:
            return nil
        }
    }

    /// The part of a load failure that is safe to show: the key path and problem of a decode
    /// error, nil for anything else (a path, a system error), which the file may name.
    static func displayDetail(of error: Error) -> String? {
        if case .linked(_, let hard)? = error as? LoadError { return linkedDetail(hard: hard) }
        return (error as? LoadError)?.keyPathDetail ?? describeDecodingFailure(error)
    }

    /// What to do about a config.yaml that is a link (`hard` false) or has another hard link:
    /// English, no path, no final period. The file itself must not be a link, whatever folder
    /// holds it.
    static func linkedAdvice(hard: Bool) -> String {
        hard ? "replace it with a copy of the file that nothing else links to"
            : "replace the link with a copy of the file"
    }

    /// `unreadableText`'s fallback: `error.englishDescription`, except a refused link, whose own
    /// text names the path, so it gets its sentence without it. Other `LoadError` cases keep the
    /// path, so a log line, a run record or a console calls `unreadableText`. English.
    static func logText(for error: Error) -> String {
        guard case .linked(_, let hard)? = error as? LoadError else {
            return error.englishDescription
        }
        return (hard ? "config.yaml has another hard link" : "config.yaml is a link")
            + ", so the app did not read it; " + linkedAdvice(hard: hard)
    }

    /// The detail of a sentence about a file that was not read, for a log line or a screen's own
    /// sentence ("config.yaml could not be parsed — <detail>"). A screen shows it through
    /// `LShown`, which finds it by this exact English, so rewording it rewords its two
    /// `shownKeys` too (`LocalizationCatalogTests` checks both).
    static func linkedDetail(hard: Bool) -> String {
        (hard ? "the file has another hard link" : "the file is a link")
            + ", so the app did not read it; " + linkedAdvice(hard: hard)
    }

    /// A config.yaml that did not load, said for a row that has a place for each part: what is
    /// wrong and what to do about it, in the app's language, and never a path (the loader's own
    /// text for a missing, oversized, unreadable or not-a-file config.yaml names it, and a
    /// screenshot carries it). nil for a decode error that names a key and for any other error,
    /// which show their own text. A missing file's repair leaves out Restore default config: the
    /// Config screen shows its recovery card only for a file that is there.
    static func screenParts(for error: Error) -> (reason: String, repair: String)? {
        switch error as? LoadError {
        case .linked(_, let hard)?:
            return hard
                ? (L("config.yaml has another hard link, so it was not read."),
                   L("Replace it with a copy of the file that nothing else links to."))
                : (L("config.yaml is a link to another file, so it was not read."),
                   L("Replace the link with a copy of the file."))
        case .fileNotFound?:
            return (L("config.yaml is missing, so it was not read."),
                    L("Restore a copy of the file."))
        case .fileTooLarge?:
            return (L("config.yaml is larger than the app reads, so it was not read."),
                    L("Restore a smaller copy of the file, or use Restore default config in Config."))
        case .notRegularFile?:
            return (L("config.yaml is not a regular file, so it was not read."),
                    L("Restore a copy of the file, or use Restore default config in Config."))
        case .encodingError?:
            return (L("config.yaml is not UTF-8 text, or this Mac was not allowed to read it, so it was not read."),
                    L("Restore a copy of the file, or use Restore default config in Config."))
        case .folderNotListed?:
            return (L("""
                    This Mac cannot list the workspace's folder, or the one it is in. Shared \
                    settings it cannot check use their safe values.
                    """),
                    L("Give your account permission to read both folders."))
        case .decodeError(_, let underlying)? where underlying is YAMLCodec.CodecError:
            return (L("config.yaml is not valid YAML (it must hold a mapping of settings), so it was not read."),
                    L("Restore a copy of the file, or use Restore default config in Config."))
        case .decodeError?, nil:
            return nil
        }
    }

    /// The reason alone, for a sentence about a config.yaml that is not the active workspace's:
    /// the repair of `screenParts` (a button on this workspace's Config screen) would not mend it.
    static func screenReason(for error: Error) -> String {
        screenParts(for: error)?.reason ?? error.localizedDescription
    }

    /// The text a screen shows for a config.yaml that did not load, where it has no separate
    /// place for the repair: the reason and the repair as one sentence pair. The one place a
    /// screen formats `LoadError`, so no screen shows an English sentence of a refusal.
    static func screenText(for error: Error) -> String {
        guard let parts = screenParts(for: error) else { return error.localizedDescription }
        return L("\(parts.reason) \(parts.repair)")
    }

    /// `screenText` for a log line, a run record or the terminal: English, no path, no final
    /// period, and the repair a person can do without the app's screens. A refused link keeps
    /// `logText`'s sentence; a decode error that names a key and any other error keep theirs.
    static func unreadableText(for error: Error) -> String {
        if let refused = refusedFolderText(error) { return refused }
        switch error as? LoadError {
        case .fileNotFound?:
            return "config.yaml is missing, so the app did not read it; restore a copy of the file"
        case .fileTooLarge?:
            return "config.yaml is larger than the app reads, so the app did not read it; "
                + "restore a smaller copy of the file"
        case .notRegularFile?:
            return "config.yaml is not a regular file, so the app did not read it; "
                + "restore a copy of the file"
        case .encodingError?:
            return "config.yaml is not UTF-8 text or could not be opened, so the app did not "
                + "read it; restore a copy of the file"
        case .folderNotListed?:
            return "the workspace's folder, or the one it is in, cannot be listed; "
                + "give your account permission to read both"
        case .decodeError(_, let underlying)? where underlying is YAMLCodec.CodecError:
            return "config.yaml is not valid YAML, so the app did not read it; "
                + "restore a copy of the file"
        case .linked?, .decodeError?, nil:
            return logText(for: error)
        }
    }

    /// A refused folder's own text quotes the path or the typed value, and peers read the record.
    private static func refusedFolderText(_ error: Error) -> String? {
        switch error as? WorkspacePaths.PathError {
        case .resolutionEscaped, .disallowedAbsolutePath, .worldReadableFolder,
             .symlinkedSubfolder:
            let why = WorkspacePaths.RefusalReason(of: error)
            // With no workspace, an opt-in held for confirmation reads as one not set.
            return "the app does not use a folder this run needs: " + (why == .outsideWorkspace
                ? "it is outside the workspace and not allowed on this Mac (Config Doctor)"
                : why.logText)
        case .invalidProfile, .configReadError, .mistyped, nil:
            return nil
        }
    }

    /// The sentence a refused run, a run record or a webhook card carries for a config.yaml that
    /// does not load: the decoder's key path and problem, or "the file may be corrupt". Never the
    /// error's own text, which names the path (peers can read a run record) or quotes a line.
    static func undecodableText(_ error: Error) -> String {
        if case .linked(_, let hard)? = error as? LoadError {
            return (hard ? "config.yaml has another hard link" : "config.yaml is a link")
                + ", so the product cannot be told and nothing ran: " + linkedAdvice(hard: hard)
        }
        return "config.yaml does not decode, so the product cannot be told and nothing ran: "
            + (displayDetail(of: error) ?? "the file may be corrupt")
    }

    /// A workspace's config for a screen that holds only its name. `unreadable` is true when
    /// config.yaml is there and does not load, so a screen can say so instead of reading the
    /// defaults as the user's choice.
    static func read(profile: String) -> (config: ReportConfig?, unreadable: Bool) {
        guard let url = ProfileService.workspaceURL(for: profile)?
            .appendingPathComponent("config.yaml") else { return (nil, false) }
        guard isPresent(url) else { return (nil, false) }
        guard let config = try? load(from: url) else { return (nil, true) }
        return (config, false)
    }

    /// Decode a `ReportConfig` directly from a YAML string: for tests, and for a write that
    /// checks the text it is about to rewrite (`name` is the file the error names).
    static func loadFromString(_ yaml: String, name: String = "<string>") throws -> ReportConfig {
        do {
            return try decodeConfig(try YAMLCodec.decode(yaml))
        } catch {
            throw LoadError.decodeError(name, error)
        }
    }

    /// The largest config.yaml `load` reads. Real files are a few KB; the folder may be shared
    /// with other Macs and sync tools.
    static let maxConfigBytes = 4 * 1_048_576

    /// The bytes of a config.yaml, read from one descriptor that was checked to be a regular
    /// file (a FIFO at the name cannot hang the read) and never past the cap: a file that grows
    /// between a size check and a read is still caught. Every read of a workspace's
    /// config.yaml goes through here or `readText(at:)`. A link at the name, and a file with
    /// another hard link, are refused (`LoadError.linked`), so what is read, copied or rewritten
    /// is the file itself and not another file's text; a linked folder above the name is still
    /// followed (a moved or synced workspace). `followSymlinks: true` reads through a link at the
    /// name, for a caller that names a file that is not a workspace's config.yaml.
    static func readData(at url: URL, followSymlinks: Bool = false) throws -> Data {
        do {
            return try BoundedFile.read(url, limit: maxConfigBytes, followSymlinks: followSymlinks)
        } catch BoundedFile.Failure.tooLarge {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            throw LoadError.fileTooLarge(url, bytes: size ?? maxConfigBytes + 1)
        } catch BoundedFile.Failure.notRegular {
            throw LoadError.notRegularFile(url)
        } catch BoundedFile.Failure.unreadable(let code) {
            if code == ELOOP || code == EMLINK { throw LoadError.linked(url, hard: code == EMLINK) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// `readData(at:followSymlinks:)` as UTF-8 text; bytes that are not UTF-8 throw
    /// `LoadError.encodingError`.
    static func readText(at url: URL, followSymlinks: Bool = false) throws -> String {
        guard let text = String(
            data: try readData(at: url, followSymlinks: followSymlinks), encoding: .utf8)
        else { throw LoadError.encodingError(url) }
        return text
    }

    /// Something is at `url`, a link included, dangling or not: `fileExists` follows a link, so
    /// a dangling one would read as no config.yaml, which routes as Jamf Pro. Absent only when
    /// `lstat` says ENOENT or ENOTDIR: a folder this user cannot search (EACCES) holds a file
    /// that cannot be read, not no file.
    static func isPresent(_ url: URL) -> Bool { lookup(url) != .absent }

    /// What `lstat` says about `url`, for a caller that changes something on the answer (the
    /// permissions sweep, which makes a folder a workspace). A lookup that failed is not an
    /// absence: `unsearchable` is a folder this user cannot search (EACCES, EPERM), which proves
    /// nothing about what is in it and which no retry changes; `failed` is anything else (a share
    /// that timed out), which a retry may pass.
    enum Lookup: Equatable, Sendable {
        case present, absent, unsearchable
        case failed(Int32)
    }

    static func lookup(_ url: URL) -> Lookup {
        var info = stat()
        if lstat(url.path, &info) == 0 { return .present }
        switch errno {
        case ENOENT, ENOTDIR: return .absent
        case EACCES, EPERM: return .unsearchable
        case let code: return .failed(code)
        }
    }

    /// The config at `url`: nil when nothing is there, a throw for anything there that does not
    /// load (a link included, a dangling one too, as `linked`).
    static func loadIfPresent(from url: URL) throws -> ReportConfig? {
        guard isPresent(url) else { return nil }
        return try load(from: url)
    }

    /// `loadIfPresent` for a screen or a sweep that falls back to defaults by design. A file that
    /// is there but does not load is not an absent one, so it gives nil with one warning that
    /// names the effect (`defaultsEffect`, English) and the cause. A run that writes or removes
    /// something refuses on that failure instead of calling this.
    static func loadBestEffort(
        from url: URL, defaultsEffect: String,
        warn: (_ effect: String, _ reason: String) -> Void = { effect, reason in
            AppLogger.collect.warning("""
                config.yaml could not be read, so \(effect, privacy: .public): \
                \(reason, privacy: .private)
                """)
        }
    ) -> ReportConfig? {
        do {
            return try loadIfPresent(from: url)
        } catch {
            // Not the error's own text: it names the path, and a run log can be read by peers.
            warn(defaultsEffect, displayDetail(of: error) ?? "the file may be corrupt")
            return nil
        }
    }

    /// The text of the config.yaml at `url`, or why it could not be read, as a `LoadError`: the
    /// one classification for `load` and for a reader that tells a person why (`SharedConfigPin`).
    /// Nothing at the name is `fileNotFound`; a link, a size, a kind of file and bytes that are not
    /// UTF-8 keep their own cases, and any other failure to read (a permission) is `encodingError`.
    static func loadedText(from url: URL) -> Result<String, LoadError> {
        // `isPresent` is an `lstat`: a dangling link is something at the name, refused as a link
        // below, not "not found" (`fileExists` follows the link).
        guard isPresent(url) else { return .failure(.fileNotFound(url)) }
        do {
            return .success(try readText(at: url))
        } catch let error as LoadError {
            return .failure(error)
        } catch {
            return .failure(.encodingError(url))
        }
    }

    /// Load and decode `config.yaml` at `url`, merging defaults via `withDefaults()`. A link at
    /// the name or a file with another hard link throws `LoadError.linked`.
    static func load(from url: URL) throws -> ReportConfig {
        let text = try loadedText(from: url).get()
        // Convert YAML → JSON via YAMLCodec, then decode with JSONDecoder.
        // This avoids pulling in a full YAML library and re-uses the existing codec.
        do {
            return try decodeConfig(try YAMLCodec.decode(text))
        } catch let e as LoadError {
            throw e
        } catch {
            throw LoadError.decodeError(url.lastPathComponent, error)
        }
    }

    /// The document as the decoder sees it, before decoding: a repeated key holds its last
    /// value here too.
    static func rawMapping(fromYAML text: String) throws -> [String: Any] {
        nodeToJSONObject(try YAMLCodec.decode(text).root) as? [String: Any] ?? [:]
    }

    /// The value at `path` in a `rawMapping`, typed as the decoder sees it: `as? Bool` holds
    /// only for `true`/`false` (any case, quoted or not), `as? Int` only for an unquoted
    /// number. Nil when a step is missing.
    static func rawValue(at path: [String], in root: [String: Any]) -> Any? {
        var node: Any = root
        for key in path {
            guard let mapping = node as? [String: Any], let next = mapping[key] else { return nil }
            node = next
        }
        return node
    }

    /// `jamf_cli.keep_account_names` as typed, for the account-name pass, which may run only on
    /// `absent` or `notKept` (false).
    enum KeepAccountNamesSetting: Equatable, Sendable {
        case absent, notKept, keep, notBoolean
    }

    /// Read beside the decoder, from the parsed node: `true` and `false` (any case, quoted or
    /// not) are booleans, anything else is `notBoolean`. So is any value when the parse left a
    /// note, or when the text (comments aside) names the key but the parse has none: a line the
    /// reader skipped, or a later `jamf_cli:` block that replaced the first. A typed keep must
    /// never read as absent.
    static func keepAccountNamesSetting(text: String) -> KeepAccountNamesSetting {
        guard let document = try? YAMLCodec.decode(text), document.parseNotes.isEmpty,
              case .mapping(let root) = document.root else { return .notBoolean }
        let key = "keep_account_names"
        // The decoder reads only this exact spelling; another case or a hyphen is a keep it
        // would lose, so it refuses.
        func folded(_ text: String) -> String {
            text.lowercased().replacingOccurrences(of: "-", with: "_")
        }
        guard case .mapping(let jamfCLI)? = root.value(for: "jamf_cli"),
              let value = jamfCLI.value(for: key),
              !jamfCLI.entries.contains(where: { $0.key != key && folded($0.key) == key }) else {
            return folded(YAMLCodec.removingComments(from: text)).contains(key)
                ? .notBoolean : .absent
        }
        switch value {
        case .scalar(.bool(let flag)): return flag ? .keep : .notKept
        case .scalar(.string(let typed)) where typed.lowercased() == "true": return .keep
        case .scalar(.string(let typed)) where typed.lowercased() == "false": return .notKept
        default: return .notBoolean
        }
    }

    /// What `shared_workspace.enabled` says: the one answer for the readers that treat a workspace
    /// as shared whenever they cannot tell it is not (`SharedConfigPin`, `BackupMaintenance`,
    /// `AccountNameReduceGate`). `disabled` is the file's word, which each reader weighs against
    /// the storage and this Mac's pin; `unreadable` is shared for all three.
    enum SharedWorkspaceSwitch: Equatable, Sendable {
        case enabled, disabled, unreadable
    }

    /// `text` is config.yaml's text, nil when the file could not be read. `true` and `false` (any
    /// case, quoted or not) are `enabled` and `disabled`, as is an absent key, an empty `enabled:`
    /// (the decoder's auto) or an empty `shared_workspace:`. Everything else is `unreadable`: no
    /// text, text that is not a YAML mapping, a `shared_workspace` that is not a mapping and an
    /// `enabled` that is neither a boolean nor empty.
    static func sharedWorkspaceSwitch(text: String?) -> SharedWorkspaceSwitch {
        guard let text, let document = try? YAMLCodec.decode(text),
              case .mapping(let root) = document.root else { return .unreadable }
        let block: YAMLCodec.YAMLMapping
        switch root.value(for: "shared_workspace") {
        case nil, .scalar(.null)?: return .disabled
        case .mapping(let mapping)?: block = mapping
        default: return .unreadable
        }
        switch block.value(for: "enabled") {
        case nil, .scalar(.null)?: return .disabled
        case .scalar(.bool(let flag))?: return flag ? .enabled : .disabled
        case .scalar(.string(let typed))? where typed.lowercased() == "true": return .enabled
        case .scalar(.string(let typed))? where typed.lowercased() == "false": return .disabled
        default: return .unreadable
        }
    }

    /// `sharedWorkspaceSwitch(text:)` for the config.yaml in `workspace`; nil when there is none.
    /// A link, dangling or not, is something at the name and reads as `unreadable`.
    static func sharedWorkspaceSwitch(workspace: URL) -> SharedWorkspaceSwitch? {
        let url = workspace.appendingPathComponent("config.yaml")
        guard isPresent(url) else { return nil }
        return sharedWorkspaceSwitch(text: try? readText(at: url))
    }

    /// A raw value as the decoder reads it into a text field: a string, or an unquoted number
    /// as its digits (the `decodeConfig` retry). Nil for anything else.
    static func textValue(_ value: Any?) -> String? {
        (value as? String) ?? (value as? Int).map(String.init)
    }

    // MARK: - YAML → JSON conversion

    /// Values `decodeConfig` reads again as text before it gives up. A hand-made file with dozens
    /// of custom EAs needs a few dozen; a peer-written file of thousands would cost thousands of
    /// passes over up to `maxConfigBytes`.
    static let maxTextRetries = 256
    /// The decoding the retries may do in all, as passes times the document's size.
    static let maxRetryBytes = 16 * 1_048_576
    /// Retries a file gets however large it is (up to `maxConfigBytes`).
    static let minTextRetries = 8

    /// A quoted `"true"`, `"false"` or `"null"` reads as a boolean or null, so a hand-quoted
    /// `enabled: "true"` works. Where the decoder wants text instead (`true_value: "true"`, which
    /// the Config screen writes), that value is read again as the text it was and the decode
    /// retried, once per such value. An unquoted number where text is wanted (`true_value: 1`,
    /// `current_versions: [26]`, `profile: 2026`) is retried as its digits the same way. A file
    /// that decodes on the first pass is unaffected. Past `maxTextRetries` such values, or past
    /// about `maxRetryBytes` of decoding in all (never fewer than `minTextRetries`), the decode
    /// fails with the error naming the next one: each retry decodes the whole file again.
    private static func decodeConfig(_ document: YAMLCodec.YAMLDocument) throws -> ReportConfig {
        var asText: Set<[String]> = []
        var allowed = maxTextRetries
        while true {
            let object = nodeToJSONObject(document.root, keepingText: asText)
            let data = try JSONSerialization.checkedData(withJSONObject: object, options: [])
            if asText.isEmpty {
                allowed = min(
                    maxTextRetries, max(minTextRetries, maxRetryBytes / max(data.count, 1)))
            }
            do {
                return try JSONDecoder().decode(ReportConfig.self, from: data).withDefaults()
            } catch let error as DecodingError {
                guard case .typeMismatch(let type, let context) = error, type == String.self
                else { throw error }
                let path = context.codingPath.map { key in
                    key.intValue.map { "[\($0)]" } ?? key.stringValue
                }
                guard asText.count < allowed,
                      isTextRetryable(node(at: path, in: document.root)),
                      asText.insert(path).inserted
                else { throw error }
            }
        }
    }

    /// A string the scalar reader typed as a boolean or null, or an unquoted number.
    private static func isTextRetryable(_ node: YAMLCodec.YAMLValue?) -> Bool {
        switch node {
        case .scalar(.string)?, .scalar(.int)?: true
        default: false
        }
    }

    /// The YAML node a decoding path names; a repeated key gives its last value, as here.
    private static func node(
        at path: [String], in root: YAMLCodec.YAMLValue
    ) -> YAMLCodec.YAMLValue? {
        var node = root
        for step in path {
            if let items = node.sequence, let index = Int(step.dropFirst().dropLast()),
               step.hasPrefix("["), items.indices.contains(index) {
                node = items[index]
            } else if let next = node.mapping?.value(for: step) {
                node = next
            } else {
                return nil
            }
        }
        return node
    }

    /// `asText` holds the paths (a key, or `[n]` for a list item) of strings kept as text.
    private static func nodeToJSONObject(
        _ node: YAMLCodec.YAMLValue, keepingText asText: Set<[String]> = [], at path: [String] = []
    ) -> Any {
        switch node {
        case .scalar(.string(let text)) where asText.contains(path):
            return text
        case .scalar(.int(let number)) where asText.contains(path):
            return String(number)
        case .scalar(let scalar):
            return scalarToJSON(scalar)
        case .mapping(let mapping):
            var dict: [String: Any] = [:]
            for entry in mapping.entries {
                // A `profile` value or a `profiles` slot is a jamf-cli profile name, which can be
                // spelled `true` or `null`. YAMLCodec already types an unquoted token, so a
                // string stays a string.
                if entry.key == "profile" || path == ["profiles"],
                   case .scalar(.string(let name)) = entry.value {
                    dict[entry.key] = name
                } else {
                    dict[entry.key] = nodeToJSONObject(
                        entry.value, keepingText: asText, at: path + [entry.key])
                }
            }
            return dict
        case .sequence(let items):
            return items.enumerated().map { index, item in
                nodeToJSONObject(item, keepingText: asText, at: path + ["[\(index)]"])
            }
        }
    }

    private static func scalarToJSON(_ scalar: YAMLCodec.YAMLScalar) -> Any {
        switch scalar {
        case .string(let s):
            // Coerce only YAML 1.2 boolean tokens (true/false) and nulls.
            // "yes"/"no" are plain strings in YAML 1.2 and must not be coerced.
            switch s.lowercased() {
            case "true": return true
            case "false": return false
            case "null", "~": return NSNull()
            default: return s
            }
        case .int(let i): return i
        case .bool(let b): return b
        case .null: return NSNull()
        }
    }
}
