import Foundation

/// How the Jamf Pro server is set up: SSO, client check-in, re-enrollment and log retention,
/// read as facts with their newest change, plus how many restricted-software records it
/// holds. One reader for the Audit card and the workbook tab.
/// It judges no value: a setting is never good or bad here.
struct ManagementSettings: Sendable, Equatable {

    enum Group: String, CaseIterable, Sendable {
        case sso = "sso-settings"
        case checkIn = "client-check-in"
        case reEnrollment = "re-enrollment"
        case logRetention = "log-flushing"
        case restrictedSoftware = "restricted-software"

        /// English; the card shows it through `LShown`.
        var name: String {
            switch self {
            case .sso: LK("SSO")
            case .checkIn: LK("Check-in")
            case .reEnrollment: LK("Re-enrollment")
            case .logRetention: LK("Log retention")
            case .restrictedSoftware: LK("Restricted software")
            }
        }

        /// Log retention and the restricted-software list have no history command.
        var hasHistory: Bool { self != .logRetention && self != .restrictedSoftware }

        /// Server-wide groups show on a mobile-only fleet; the side is the collect's own.
        var isServerWide: Bool { ReportEngine.sourceSides[rawValue] == .both }
    }

    enum Value: Sendable, Equatable {
        case flag(Bool)
        /// Jamf's own text (through `displayText`), shown as given.
        case text(String)
        case everyMinutes(Int)
        case atHour(Int)
        case period(Int, unit: String)
        /// A record count, never a grade.
        case count(Int)
    }

    struct Row: Sendable, Equatable {
        /// English (`LK`), or Jamf's text when `isJamfText` (a retention policy's name).
        let label: String
        var isJamfText = false
        let value: Value
    }

    struct Values: Sendable, Equatable {
        let rows: [Row]
        let lastChanged: Date?
        let historyRead: Bool
    }

    struct GroupState: Sendable, Equatable {
        let group: Group
        let fact: ServerHealth.FactState
        var asOf: Date? = nil

        var values: Values? {
            if case .value(.settings(let values), _) = fact { return values }
            return nil
        }

        var stale: Date? {
            if case .value(_, let stale) = fact { return stale }
            return nil
        }

        /// The record count of a group that is one (restricted software); nil for the others.
        var recordCount: Int? {
            if case .count(let count)? = values?.rows.first?.value { return count }
            return nil
        }
    }

    /// Changes within this many calendar days before `now`, inclusive, are "changed recently".
    static let recentDays = 30

    let groups: [GroupState]

    /// Nothing attempted for any group.
    var isEmpty: Bool { groups.allSatisfy { $0.fact == .notCollected } }

    /// The groups an environment shows: only the server-wide ones on a mobile-only fleet.
    func shown(mobileOnly: Bool) -> [GroupState] {
        groups.filter { $0.fact != .notCollected && (!mobileOnly || $0.group.isServerWide) }
    }

    static func changedRecently(
        _ lastChanged: Date?, now: Date, calendar: Calendar = .current
    ) -> Bool {
        guard let lastChanged else { return false }
        // A change stamped after now (a peer's clock) counts as today.
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: min(lastChanged, now)),
            to: calendar.startOfDay(for: now)).day ?? Int.max
        return days <= recentDays
    }

    static func load(
        dataDir: URL, maxCacheAgeHours: Int?, now: Date = Date()
    ) -> ManagementSettings {
        ManagementSettings(groups: Group.allCases.map { group in
            let (fact, asOf) = ServerHealth.loadFact(
                kind: group.rawValue, dataDir: dataDir, now: now, maxAgeHours: maxCacheAgeHours
            ) { object, stale in
                decode(object, group: group).map { .value(.settings($0), stale: stale) }
            }
            return GroupState(group: group, fact: fact, asOf: asOf)
        })
    }

    /// A saved snapshot as rows; nil when it is not the reduction's shape.
    static func decode(_ object: Any, group: Group) -> Values? {
        guard let dict = object as? [String: Any] else { return nil }
        if group == .logRetention { return logRetention(dict) }
        if group == .restrictedSoftware { return restrictedSoftware(dict) }
        let rows = labels[group, default: []].compactMap { entry -> Row? in
            value(dict[entry.key], key: entry.key).map { Row(label: entry.label, value: $0) }
        }
        let lastChanged = (dict["lastChanged"] as? String).flatMap(ISO8601Time.parse)
        // No `historyRead` says nothing about the history: read as not read, never "unchanged".
        return Values(rows: rows, lastChanged: lastChanged,
                      historyRead: dict["historyRead"] as? Bool ?? false)
    }

    private static func logRetention(_ dict: [String: Any]) -> Values? {
        guard let policies = dict["retentionPolicies"] as? [Any] else { return nil }
        var rows: [Row] = []
        if let hour = wholeCount(dict["hourOfDay"]), hour < 24 {
            rows.append(Row(label: LK("Log flushing time"), value: .atHour(hour)))
        }
        for case let policy as [String: Any] in policies {
            guard let name = policy["displayName"] as? String,
                  let period = wholeCount(policy["retentionPeriod"]),
                  let unit = policy["retentionPeriodUnit"] as? String else { continue }
            rows.append(Row(label: ConfigSchema.displayText(name), isJamfText: true,
                            value: .period(period, unit: ConfigSchema.displayText(unit))))
        }
        return Values(rows: rows, lastChanged: nil, historyRead: false)
    }

    /// One row, the record count. A snapshot with no whole `total` is unreadable, never 0.
    private static func restrictedSoftware(_ dict: [String: Any]) -> Values? {
        guard let total = wholeCount(dict["total"]) else { return nil }
        return Values(rows: [Row(label: LK("Records"), value: .count(total))],
                      lastChanged: nil, historyRead: false)
    }

    private static func value(_ raw: Any?, key: String) -> Value? {
        if key == "checkInFrequency" { return wholeCount(raw).map(Value.everyMinutes) }
        if let text = raw as? String { return .text(ConfigSchema.displayText(text)) }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return .flag(number.boolValue)
        }
        return nil
    }

    /// The one table of keys and their English labels, in the order the tab and card list them.
    static let labels: [Group: [(key: String, label: String)]] = [
        .sso: [
            ("ssoEnabled", LK("SSO enabled")),
            ("configurationType", LK("Configuration type")),
            ("ssoBypassAllowed", LK("SSO bypass allowed")),
            ("ssoForEnrollmentEnabled", LK("SSO for enrollment")),
            ("ssoForMacOsSelfServiceEnabled", LK("SSO for macOS Self Service")),
            ("enrollmentSsoForAccountDrivenEnrollmentEnabled",
             LK("SSO for account-driven enrollment")),
            ("groupEnrollmentAccessEnabled", LK("Group enrollment access")),
        ],
        .checkIn: [
            ("checkInFrequency", LK("Check-in frequency")),
            ("createStartupScript", LK("Startup script")),
            ("startupLog", LK("Log startup actions")),
            ("startupPolicies", LK("Startup policies")),
            ("startupSsh", LK("Enable SSH at startup")),
            ("createHooks", LK("Login and logout hooks")),
            ("hookLog", LK("Log hook actions")),
            ("hookPolicies", LK("Login and logout policies")),
            ("enableLocalConfigurationProfiles", LK("Local configuration profiles")),
        ],
        .reEnrollment: [
            ("flushMDMQueue", LK("Clear MDM command queue")),
            ("isFlushPolicyHistoryEnabled", LK("Clear policy history")),
            ("isFlushLocationInformationEnabled", LK("Clear user and location information")),
            ("isFlushLocationInformationHistoryEnabled", LK("Clear user and location history")),
            ("isFlushExtensionAttributesEnabled", LK("Clear extension attribute values")),
            ("isFlushSoftwareUpdatePlansEnabled", LK("Clear software update plans")),
        ],
    ]

    /// The value as shown; Jamf's own text as given.
    static func text(_ value: Value) -> String {
        switch value {
        case .flag(let on): on ? L("On") : L("Off")
        case .text(let text): text
        case .everyMinutes(let minutes):
            minutes == 1 ? L("Every \(minutes) minute") : L("Every \(minutes) minutes")
        case .atHour(let hour): L("Runs at \(String(format: "%02d", hour)):00")
        case .period(let count, let unit): "\(count) \(unit)"
        case .count(let count): count == 1 ? L("\(count) record") : L("\(count) records")
        }
    }

    /// "Last changed" for the tab and the card's other lines.
    static func historyText(_ state: GroupState) -> String {
        guard let values = state.values else { return ServerHealth.text(for: state.fact) }
        if !state.group.hasHistory { return L("No change history for this group") }
        if !values.historyRead { return L("Change history not read") }
        return values.lastChanged.map(ServerHealth.day) ?? L("No change recorded")
    }
}
