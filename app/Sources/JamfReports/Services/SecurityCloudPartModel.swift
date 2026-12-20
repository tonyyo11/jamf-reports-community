import Foundation

/// What the Jamf Security Cloud part draws, from the values the view read: the store's risk list,
/// its match and its devices, and the collect plan's word on whether the source runs. A pure
/// value, so the tests assert it and the view only renders it. Jamf's own values (category,
/// status, connector and deployment state, OS type) are carried as written and never localized.
struct SecurityCloudPartModel: Sendable, Equatable {
    enum State: Sendable, Equatable {
        case heldUntilConfirm
        case skipped(reason: String)
        /// The store has not loaded yet.
        case loading
        case neverCollected
        case unreadable(String)
        /// A collected list with no row: a measured zero.
        case empty(collected: Date?)
        case data
    }

    struct Category: Sendable, Equatable {
        /// The first spelling seen in the list.
        let label: String
        /// Trimmed and lower-cased, as `SecurityRiskRow.riskCounts` keys it.
        let key: String
        let rows: Int
        /// Devices whose winning row has this category; nil where no device can carry one.
        let matchedDevices: Int?
        /// Opens Devices for those devices; nil without them, without a list to open or with none.
        let query: DeviceQuery?
    }

    struct FieldRow: Sendable, Equatable {
        /// Jamf's field name.
        let field: String
        let value: String
        let rows: Int
    }

    enum Match: Sendable, Equatable {
        case share(MobileSummary.Share?, otherPlatformRows: Int, unrecognisedPlatformRows: Int)
        case withheld(hours: Int)
        /// The mobile device snapshot is on disk and could not be read: a share over the Macs
        /// alone would read every iPhone and iPad row as unmatched.
        case mobileListUnreadable
        /// Jamf School, or no inventory: nothing to match against.
        case notMatchable
    }

    /// The one line the part keeps from the over-time chart, which lives on Trends.
    struct OverTime: Sendable, Equatable {
        let high: Int
        let medium: Int
        let date: Date?
        let opens: Tab
    }

    /// What the collect plan and the pin say about the source, read off the main actor.
    struct Gate: Sendable, Equatable {
        let confirmed: Bool
        let skipReason: String?
    }

    let state: State
    /// Rows in the list, every one of them.
    let totalRows: Int
    let categories: [Category]
    /// Rows with no risk category.
    let noCategory: Int
    let otherFields: [FieldRow]
    let match: Match
    let overTime: OverTime?
    /// Under the fleet scope: what the matched-device counts and the match share leave out (the
    /// share counts every device only where the store's own match stands). nil with the switch
    /// off or without a risk list.
    var scopeNote: FleetScopeNote?

    /// Known categories first in this order, others after in alphabetical order. The one order
    /// every list of risk categories uses.
    static let knownCategoryKeys = ["high", "medium", "low", "secured", "secure"]

    static func orderedKeys(_ keys: [String]) -> [String] {
        let known = knownCategoryKeys.filter(keys.contains)
        return known + Set(keys).subtracting(known).sorted()
    }

    /// The demo workspace has no pin and no jamf-cli, so it never asks: the source runs.
    static func gate(demoMode: Bool, read: () -> Gate) -> Gate {
        demoMode ? Gate(confirmed: true, skipReason: nil) : read()
    }

    /// The match the screen shows under the scope: the entry point the summary writes its share
    /// with, over the kept devices on both sides. nil with the switch off or no risk list (the
    /// store's whole-fleet match stands), or when no inventory could be read to rebuild it.
    static func correlationUnderScope(
        read: SecurityRiskRead?, profile: String, demoMode: Bool, scope: FleetScope
    ) -> SecurityCloudCorrelation? {
        guard scope.excludesUnmanaged, case .rows(let rows)? = read else { return nil }
        if demoMode { return DemoData.keptSecurityCloudCorrelation }
        return SecurityCloudCorrelation.load(
            rows: rows, profile: profile, mobile: MobileFleetService.load(profile: profile),
            scope: scope, mobileScope: scope)
    }

    /// `matchIsScoped`: `correlation` is `correlationUnderScope`'s, so the share counts the kept
    /// devices; false means it is the store's, which counts every device.
    static func make(
        read: SecurityRiskRead?, correlation: SecurityCloudCorrelation?, devices: [FleetDevice],
        withheldHours: Int?, skipReason: String?, confirmed: Bool, collected: Date?,
        matchable: Bool, opensDeviceList: Bool, scope: FleetScope = .whole,
        matchIsScoped: Bool = false, mobileUnreadable: Bool = false
    ) -> SecurityCloudPartModel {
        let state = state(
            read: read, skipReason: skipReason, confirmed: confirmed, collected: collected)
        guard state == .data, case .rows(let rows)? = read else {
            return SecurityCloudPartModel(
                state: state, totalRows: 0, categories: [], noCategory: 0, otherFields: [],
                match: .notMatchable, overTime: nil)
        }
        // A device count needs a device the list was joined against: with no inventory, or a
        // Security Cloud layer that is not collected on any device, 0 would be an absent figure.
        let joined = devices.contains {
            [.record, .noRecord].contains($0.layers[.securityCloud]?.kind)
        }
        let carriesDevices = matchable && withheldHours == nil && !mobileUnreadable && joined
        let match: Match
        if !matchable {
            match = .notMatchable
        } else if let withheldHours {
            match = .withheld(hours: withheldHours)
        } else if mobileUnreadable {
            match = .mobileListUnreadable
        } else {
            match = .share(
                correlation?.appleShare, otherPlatformRows: correlation?.otherPlatformRows ?? 0,
                unrecognisedPlatformRows: correlation?.unrecognisedPlatformRows ?? 0)
        }
        return SecurityCloudPartModel(
            state: state, totalRows: rows.count,
            categories: categories(
                rows, devices: carriesDevices ? devices.filter(scope.keeps) : nil,
                opensDeviceList: opensDeviceList, scope: scope),
            noCategory: rows.filter { key(of: $0.riskCategory) == nil }.count,
            otherFields: otherFields(rows), match: match,
            overTime: overTime(rows, collected: collected),
            scopeNote: carriesDevices
                ? FleetScopeNote.matchShare(
                    devices: devices, scope: scope, macsOnly: false,
                    wholeFleetFigure: matchIsScoped ? nil : L("Security Cloud match"),
                    rebuilt: matchIsScoped)
                : nil)
    }

    private static func state(
        read: SecurityRiskRead?, skipReason: String?, confirmed: Bool, collected: Date?
    ) -> State {
        if !confirmed { return .heldUntilConfirm }
        if let skipReason { return .skipped(reason: skipReason) }
        switch read {
        case nil: return .loading
        case .notCollected(.neverCollected)?: return .neverCollected
        case .notCollected(let reason)?: return .unreadable(unreadableText(reason))
        case .rows(let rows)?: return rows.isEmpty ? .empty(collected: collected) : .data
        }
    }

    /// `read` gives `.unreadable` with its sentence for every refusal; a reason of any other
    /// kind is a bug upstream, shown by its name rather than hidden.
    private static func unreadableText(_ reason: NotCollectedReason) -> String {
        if case .unreadable(let why) = reason { return why }
        return String(describing: reason)
    }

    private static func key(of category: String?) -> String? {
        let key = category?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return key.isEmpty ? nil : key
    }

    private static func categories(
        _ rows: [SecurityRiskRow], devices: [FleetDevice]?, opensDeviceList: Bool,
        scope: FleetScope
    ) -> [Category] {
        var labels: [String: String] = [:]
        for row in rows {
            guard let key = key(of: row.riskCategory), labels[key] == nil else { continue }
            labels[key] = row.riskCategory?.trimmingCharacters(in: .whitespaces)
        }
        let counts = SecurityRiskRow.riskCounts(rows) ?? [:]
        // One pass over the devices, not one per category: a fleet is tens of thousands.
        let perCategory = devices.map { list in
            list.reduce(into: [String: Int]()) { counted, device in
                guard let key = DeviceField.securityCloudRisk.value(of: device) else { return }
                counted[key, default: 0] += 1
            }
        }
        return orderedKeys(Array(labels.keys)).map { key in
            let matched = perCategory.map { $0[key] ?? 0 }
            let query = matched.flatMap { count in
                opensDeviceList && count > 0
                    ? scope.queryScope(DeviceQuery(
                        predicates: [.field(.securityCloudRisk, key)],
                        shown: ShownFigure(count: count, figure: .other))) : nil
            }
            return Category(
                label: labels[key] ?? key, key: key, rows: counts[key] ?? 0,
                matchedDevices: matched, query: query)
        }
    }

    private static func otherFields(_ rows: [SecurityRiskRow]) -> [FieldRow] {
        let columns: [(String, KeyPath<SecurityRiskRow, String?>)] = [
            ("status", \.status), ("connectorState", \.connectorState),
            ("deploymentState", \.deploymentState), ("osType", \.osType),
        ]
        return columns.flatMap { field, path in
            let counts = Dictionary(
                grouping: rows.compactMap { row -> String? in
                    let value = row[keyPath: path]?.trimmingCharacters(in: .whitespaces) ?? ""
                    return value.isEmpty ? nil : value
                }, by: { $0 }
            ).mapValues(\.count)
            return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
                .map { FieldRow(field: field, value: $0.key, rows: $0.value) }
        }
    }

    private static func overTime(_ rows: [SecurityRiskRow], collected: Date?) -> OverTime? {
        // No category on any row is absent, not zero: Trends leaves the figure out the same way.
        guard let counts = SecurityRiskRow.riskCounts(rows) else { return nil }
        return OverTime(
            high: counts["high"] ?? 0, medium: counts["medium"] ?? 0, date: collected,
            opens: .trends)
    }

    /// The header's platform list as the screens name platforms, most rows first; nil with no
    /// `osType`. Two raw values that name one platform (`MAC_OS`, `macOS`) show once.
    var coversLine: String? {
        var names: [String] = []
        for row in otherFields where row.field == "osType" {
            let name = SecurityRiskRow.platformName(row.value)
            if !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? nil : L("Covers: \(Localization.joined(names))")
    }

    static func rowsText(_ rows: Int, of total: Int) -> String {
        total == 1 ? L("\(rows) of 1 row") : L("\(rows) of \(total) rows")
    }

    static func devicesText(_ count: Int) -> String {
        count == 1 ? L("1 matched device") : L("\(count) matched devices")
    }

    static func noCategoryText(_ count: Int) -> String { L("No risk category: \(count)") }

    static func overTimeText(_ line: OverTime) -> String {
        guard let date = line.date else { return L("High: \(line.high) · Medium: \(line.medium)") }
        let day = IssuesBlockText.day(date, yearUnlessCurrent: true)
        return L("High: \(line.high) · Medium: \(line.medium) on \(day)")
    }

    /// The match card's lines: the figure, then what it leaves out, then why it can differ from
    /// the figures Config Doctor and Trends show. Empty where no card is drawn.
    static func matchLines(_ match: Match) -> [String] {
        switch match {
        case .notMatchable:
            return []
        case .withheld(let hours):
            return [SecurityCoverageText.withheldLine(hours: hours)]
        case .mobileListUnreadable:
            return [L("No match figure: the mobile device snapshot could not be read.")]
        case .share(let share, let other, let unrecognised):
            var lines = [share.map {
                $0.of == 1
                    ? L("\($0.met) of 1 Security Cloud device matches a Jamf Pro device.")
                    : L("\($0.met) of \($0.of) Security Cloud devices match a Jamf Pro device.")
            } ?? L("No match figure yet: no inventory device or no row with an identifier.")]
            if other > 0 { lines.append(SecurityCoverageText.otherPlatformText(other)) }
            if unrecognised > 0 {
                lines.append(SecurityCoverageText.unrecognisedPlatformText(unrecognised))
            }
            lines.append(SecurityCoverageText.differsLine)
            return lines
        }
    }

    /// The sentence for a state that draws no card; empty for `.data`.
    static func stateText(_ state: State) -> String {
        switch state {
        case .heldUntilConfirm:
            return L("Jamf Security Cloud is not collected until its profile is confirmed in Config Doctor.")
        case .skipped(let reason):
            return reason == CollectSourcesPlan.collectSkipText
                ? L("Turned off in collect_skip.") : reason
        case .loading:
            return L("Reading Jamf Security Cloud data.")
        case .neverCollected:
            return L("No Jamf Security Cloud data yet. It arrives with the next collect.")
        case .unreadable(let reason):
            return L("The Security Cloud risk list could not be read: \(reason).")
        case .empty(let date?):
            return L("Jamf Security Cloud returned no devices on \(date.formatted(date: .abbreviated, time: .omitted)).")
        case .empty(nil):
            return L("Jamf Security Cloud returned no devices.")
        case .data:
            return ""
        }
    }
}
