import Foundation

/// Global automation policy for the v2.2.0 managed-agent layer
/// ("set policy, not cron jobs").
///
/// Serialized to a single `@AppStorage` JSON string (`storageKey`). Every field
/// has a safe default, and decoding is lenient (a missing key keeps that field's
/// default) so adding a field in a later build never wipes a user's saved
/// policy.
///
/// `isManaged` is the master switch and defaults **off**: until the operator
/// opts in (Phase 5 Automation UI / Phase 6 migration), the ticker runs no
/// managed schedule at all, so existing hand-built schedules are untouched.
struct AutomationPolicy: Codable, Sendable, Equatable {

    /// Report cadence applied uniformly to all profiles.
    enum ReportsCadence: String, Codable, Sendable, CaseIterable {
        case off, daily, weekly, monthly
    }

    /// Master switch. When false, `ManagedAutomation.desiredSchedules` yields
    /// nothing, so the tick runs no managed schedule at all.
    var isManaged: Bool
    /// Daily light freshness collect (tiers refresh+inventory) for all profiles.
    /// This is what writes a daily `summary_<date>.json` per profile → a daily
    /// trend point.
    var freshnessEnabled: Bool
    /// Weekly heavy scan — only the two `--scan-failures` fan-outs
    /// (update-device-failures + patch-device-failures), the per-device-heavy
    /// queries kept off the daily path.
    var scanEnabled: Bool
    /// Weekday the weekly scan runs (0=Sunday … 6=Saturday).
    var scanWeekday: Int
    /// Report cadence for all profiles.
    var reportsCadence: ReportsCadence
    /// Weekday for weekly reports (0=Sunday … 6=Saturday).
    var reportsWeekday: Int
    /// Day of month (1…28) for monthly reports.
    var reportsDayOfMonth: Int
    /// Optional weekly configuration backup (`jamf-cli pro backup`).
    var backupsEnabled: Bool
    /// Weekday for the weekly backup (0=Sunday … 6=Saturday).
    var backupsWeekday: Int
    /// Shared base run time "HH:mm". Managed agents are staggered off this so
    /// on-prem Jamf Pro is not hit by all of them at once.
    var runTime: String
    /// Workspace IDs excluded from all managed automation (run-time exclusion — discovered set
    /// minus these). Stored under the JSON key `excludedProfiles`, the same values as before 2.12.
    var excludedWorkspaces: [String]
    /// Report grouping (v2.2.0 Phase 4). Each group's profiles roll up into ONE
    /// consolidated fleet report; profiles in no group get a per-profile report.
    /// Empty (default) → every profile reports on its own, preserving prior
    /// behaviour. A single org can combine prod/dev/sandbox into one "fleet"
    /// group; an MSP makes one group per customer.
    var reportGroups: [ReportGroup]

    static let storageKey = "automationPolicy"

    enum CodingKeys: String, CodingKey {
        case isManaged, freshnessEnabled, scanEnabled, scanWeekday, reportsCadence
        case reportsWeekday, reportsDayOfMonth, backupsEnabled, backupsWeekday, runTime
        case reportGroups
        case excludedWorkspaces = "excludedProfiles"
    }

    init(
        isManaged: Bool = false,
        freshnessEnabled: Bool = true,
        scanEnabled: Bool = true,
        scanWeekday: Int = 1,
        reportsCadence: ReportsCadence = .weekly,
        reportsWeekday: Int = 1,
        reportsDayOfMonth: Int = 1,
        backupsEnabled: Bool = false,
        backupsWeekday: Int = 0,
        runTime: String = "06:00",
        excludedWorkspaces: [String] = [],
        reportGroups: [ReportGroup] = []
    ) {
        self.isManaged = isManaged
        self.freshnessEnabled = freshnessEnabled
        self.scanEnabled = scanEnabled
        self.scanWeekday = scanWeekday
        self.reportsCadence = reportsCadence
        self.reportsWeekday = reportsWeekday
        self.reportsDayOfMonth = reportsDayOfMonth
        self.backupsEnabled = backupsEnabled
        self.backupsWeekday = backupsWeekday
        self.runTime = runTime
        self.excludedWorkspaces = excludedWorkspaces
        self.reportGroups = reportGroups
    }

    // Lenient decoding: a key absent from older saved JSON falls back to the
    // default for that field instead of failing the whole decode.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutomationPolicy()
        isManaged = try c.decodeIfPresent(Bool.self, forKey: .isManaged) ?? d.isManaged
        freshnessEnabled = try c.decodeIfPresent(Bool.self, forKey: .freshnessEnabled) ?? d.freshnessEnabled
        scanEnabled = try c.decodeIfPresent(Bool.self, forKey: .scanEnabled) ?? d.scanEnabled
        scanWeekday = try c.decodeIfPresent(Int.self, forKey: .scanWeekday) ?? d.scanWeekday
        reportsCadence = try c.decodeIfPresent(ReportsCadence.self, forKey: .reportsCadence) ?? d.reportsCadence
        reportsWeekday = try c.decodeIfPresent(Int.self, forKey: .reportsWeekday) ?? d.reportsWeekday
        reportsDayOfMonth = try c.decodeIfPresent(Int.self, forKey: .reportsDayOfMonth) ?? d.reportsDayOfMonth
        backupsEnabled = try c.decodeIfPresent(Bool.self, forKey: .backupsEnabled) ?? d.backupsEnabled
        backupsWeekday = try c.decodeIfPresent(Int.self, forKey: .backupsWeekday) ?? d.backupsWeekday
        runTime = try c.decodeIfPresent(String.self, forKey: .runTime) ?? d.runTime
        excludedWorkspaces = try c.decodeIfPresent([String].self, forKey: .excludedWorkspaces)
            ?? d.excludedWorkspaces
        reportGroups = try c.decodeIfPresent([ReportGroup].self, forKey: .reportGroups) ?? d.reportGroups
    }

    /// Parse a stored `@AppStorage` JSON string. Any decode failure (corrupt or
    /// empty value) returns the all-defaults policy.
    static func parse(_ raw: String) -> AutomationPolicy {
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AutomationPolicy.self, from: data) else {
            return AutomationPolicy()
        }
        return decoded
    }

    /// Encode to a JSON string for `@AppStorage`. Returns "" on the (practically
    /// impossible) encode failure, which `parse` reads back as defaults.
    func serialize() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }

    /// Read the current policy straight from `UserDefaults` — for non-View
    /// callers (e.g. the ticker) that can't use `@AppStorage`.
    static func current(defaults: UserDefaults = AppSupport.defaults) -> AutomationPolicy {
        guard let raw = defaults.string(forKey: storageKey) else { return AutomationPolicy() }
        return parse(raw)
    }
}

/// The "Run automatically" choice both setup flows offer: whether to turn managed automation
/// on and the three schedule fields they expose. On by default.
struct AutomationSetupChoice: Equatable, Sendable {
    var enabled = true
    var scanWeekday = AutomationPolicy().scanWeekday
    var reportsCadence = AutomationPolicy().reportsCadence
    var runTime = AutomationPolicy().runTime

    /// `base` with managed automation on and these schedule fields; `base` unchanged when
    /// the choice is off, so setup never switches automation off.
    func applied(to base: AutomationPolicy) -> AutomationPolicy {
        guard enabled else { return base }
        var policy = base
        policy.isManaged = true
        policy.scanWeekday = scanWeekday
        policy.reportsCadence = reportsCadence
        policy.reportsWeekday = scanWeekday
        policy.runTime = runTime
        return policy
    }
}

/// A named set of profiles that roll up into one consolidated fleet report.
struct ReportGroup: Codable, Sendable, Equatable, Identifiable {
    var id: String { name }
    var name: String
    /// Workspace IDs, stored under the JSON key `profiles` as before 2.12.
    var workspaces: [String]

    init(name: String, workspaces: [String]) {
        self.name = name
        self.workspaces = workspaces
    }

    enum CodingKeys: String, CodingKey {
        case name
        case workspaces = "profiles"
    }
}


extension AutomationPolicy {
    /// `from` replaced by `to` in every report group, de-duplicated; exclusions merge through
    /// `mergingExclusion`.
    func replacingWorkspace(
        _ from: String, with to: String, keepTargetExcluded: Bool
    ) -> AutomationPolicy {
        var policy = self
        policy.excludedWorkspaces = excludedWorkspaces.mergingExclusion(
            from, into: to, keepTarget: keepTargetExcluded)
        policy.reportGroups = reportGroups.map {
            ReportGroup(name: $0.name, workspaces: $0.workspaces.replacingWorkspace(from, with: to))
        }
        return policy
    }
}

extension Array where Element == String {
    /// Each `from` becomes `to`, keeping the first of any repeat.
    func replacingWorkspace(_ from: String, with to: String) -> [String] {
        var seen = Set<String>()
        return map { $0 == from ? to : $0 }.filter { seen.insert($0).inserted }
    }

    func excludesBoth(_ from: String, _ to: String) -> Bool { contains(from) && contains(to) }

    /// An exclusion list after `from` merges into `to`: `from` goes, and `to` stays excluded
    /// only when both were. Earlier hints told users to exclude either twin, so excluding the
    /// merged workspace on one side's word would stop a fleet that was still collecting.
    /// `keepTarget` is decided when the merge is planned (`excludesBoth`): after a crash the
    /// list no longer shows whether both were excluded, and a rerun must not drop `to`.
    func mergingExclusion(_ from: String, into to: String, keepTarget: Bool) -> [String] {
        filter { $0 != from && ($0 != to || keepTarget) }
    }
}
