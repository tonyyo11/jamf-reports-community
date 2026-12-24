import Foundation

/// What the device list shows: platforms, predicates, search, grouping, sort and the summary
/// figure a link carries. The list, the count links and the export all call `apply`, so a count
/// and the list it opens are the same function over the same data.
struct DeviceQuery: Codable, Sendable, Equatable {
    /// Empty: every platform.
    var platforms: Set<DevicePlatform> = []
    /// Joined with "and".
    var predicates: [DevicePredicate] = []
    var search = ""
    var group: DeviceGroupField?
    var sort = DeviceSort(column: DeviceSort.name, ascending: true)
    var shown: ShownFigure?
    /// The figure behind the link counts every device whatever `devices.exclude_unmanaged` says,
    /// so the list opens with unmanaged devices included and shows the figure's devices. Kept
    /// on the link, not the figure: a link from counts of failures has no count to carry.
    var listsWholeFleet = false

    static let userInfoKey = "deviceQuery"

    func apply(to devices: [FleetDevice], resolved: DeviceQueryInputs) -> DeviceQueryResult {
        let needle = normalizedSearch
        let rows = devices.filter { matches($0, needle: needle, resolved: resolved) }
        let sorted = sort.sorted(rows, reasonOrder: resolved.reasonOrder)
        guard let group else {
            return DeviceQueryResult(rows: sorted, groups: nil, total: rows.count)
        }
        return DeviceQueryResult(
            rows: sorted, groups: Self.groups(sorted, by: group, order: resolved.reasonOrder),
            total: rows.count)
    }

    /// How many devices `apply` keeps: the same filter, with no sort and no row array, so a
    /// count and the list it opens cannot disagree.
    func count(in devices: [FleetDevice], resolved: DeviceQueryInputs) -> Int {
        let needle = normalizedSearch
        return devices.reduce(0) { $0 + (matches($1, needle: needle, resolved: resolved) ? 1 : 0) }
    }

    private var normalizedSearch: String {
        Self.folded(search.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func matches(
        _ device: FleetDevice, needle: String, resolved: DeviceQueryInputs
    ) -> Bool {
        (platforms.isEmpty || platforms.contains(device.platform))
            && predicates.allSatisfy { $0.matches(device, resolved: resolved) }
            && (needle.isEmpty || Self.searchable(device).contains(needle))
    }

    /// The fields Group by offers: those with at least two distinct non-empty values over the
    /// whole workspace, so the control does not change as filters change.
    static func offeredGroupFields(in devices: [FleetDevice]) -> [DeviceGroupField] {
        [.department, .building, .site, .location].filter { field in
            Set(devices.compactMap { field.value(of: $0) }).count >= 2
        }
    }

    private static func searchable(_ device: FleetDevice) -> String {
        folded([device.name, device.serial, device.user, device.assetTag, device.sourceID]
            .compactMap { $0 }.joined(separator: "\n"))
    }

    /// Case and accents dropped, so "rene" finds "René" as the other searches do.
    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Groups in the field's order (reasons by severity, names alphabetically), "Not set" last.
    private static func groups(
        _ rows: [FleetDevice], by field: DeviceGroupField, order: [AttentionReason]
    ) -> [DeviceGroup] {
        let byName = Dictionary(grouping: rows) { field.value(of: $0) ?? "" }
        let names: [String]
        if field == .reason {
            names = order.map(\.key).filter { byName[$0] != nil }
        } else {
            names = byName.keys.filter { !$0.isEmpty }.sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
        }
        return (names + (byName[""] == nil ? [] : [""])).map {
            DeviceGroup(name: $0, rows: byName[$0] ?? [])
        }
    }

    // MARK: - Links

    /// The tab key beside the query, as JSON, for `.navigateToTab`'s user info.
    func navigationUserInfo() -> [String: String] {
        var info = ["tab": Tab.devices.rawValue]
        if let data = try? JSONEncoder().encode(self) {
            info[Self.userInfoKey] = String(decoding: data, as: UTF8.self)
        }
        return info
    }

    /// Opens the device list with this query. Senders check `WorkspaceStore.opensDeviceList`.
    @MainActor func open() {
        NotificationCenter.default.post(
            name: .navigateToTab, object: nil, userInfo: navigationUserInfo())
    }

    /// Nil without a query, or when a carried `ChangeFilter` fails the stamp checks of
    /// `ChangeFilter.init?(json:)`: the user info can come from anywhere that posts.
    init?(userInfo: [AnyHashable: Any]?) {
        guard let json = userInfo?[Self.userInfoKey] as? String,
              let decoded = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)),
              decoded.predicates.allSatisfy(\.changeFiltersAreValid) else { return nil }
        self = decoded
    }

    init(
        platforms: Set<DevicePlatform> = [], predicates: [DevicePredicate] = [],
        search: String = "",
        group: DeviceGroupField? = nil,
        sort: DeviceSort = DeviceSort(column: DeviceSort.name, ascending: true),
        shown: ShownFigure? = nil,
        listsWholeFleet: Bool = false
    ) {
        (self.platforms, self.predicates, self.search) = (platforms, predicates, search)
        (self.group, self.sort, self.shown) = (group, sort, shown)
        self.listsWholeFleet = listsWholeFleet
    }
}

indirect enum DevicePredicate: Codable, Hashable, Sendable {
    case needsAttention
    case reason(AttentionReason)
    /// Days since last contact in (over, upTo]; no upper bound also matches never contacted,
    /// unless `excludesNever` (Fleet's "7 days or more" band, whose never-seen row is apart). An
    /// older saved query has no `excludesNever` and decodes as nil.
    case ageBand(overDays: Int, upToDays: Int?, excludesNever: Bool? = nil)
    /// Never contacted (`StaleAge.never`).
    case neverSeen
    case reading(DeviceFact, ReadingState)
    case field(DeviceField, String)
    case anyOf([DevicePredicate])
    case change(ChangeFilter)
    case noPrestage(EnrollmentSafetyNet.Stamps)
    /// The layer's state for the device; a device with no entry for the layer matches nothing.
    case layerState(SecurityLayer, LayerState.Kind)
    /// Devices the change log says changed in the window, for any fact or one. An unknown window
    /// or fact fails the carried query's decode, so the whole link is refused.
    case changed(ChangeWindow, ChangeFact?)

    func matches(_ device: FleetDevice, resolved: DeviceQueryInputs) -> Bool {
        switch self {
        case .needsAttention: return !device.reasons.isEmpty
        case .reason(let reason): return device.reasons.contains(reason)
        case .ageBand(let over, let upTo, let excludesNever):
            switch device.staleAge {
            case nil: return false
            case .never?: return upTo == nil && excludesNever != true
            case .days(let days)?: return days > over && upTo.map { days <= $0 } ?? true
            }
        case .reading(let fact, let state):
            return device.readings[fact].map(state.matches) ?? false
        case .field(let field, let value): return field.value(of: device) == value
        case .anyOf(let options):
            // The scope's kept chip: a Mac the summary's keys placed is kept or left out by the
            // keys, the answer every per-row screen takes, not by its own managed reading.
            if let kept = device.scopeKept, options.count == FleetScope.keptOptions.count,
               options == FleetScope.keptOptions || Set(options) == FleetScope.keptOptionSet {
                return kept
            }
            return options.contains { $0.matches(device, resolved: resolved) }
        case .neverSeen: return device.staleAge == .never
        // Matches nothing while its set is still being resolved.
        case .change(let filter): return resolved.changeKeys[filter]?.contains(device.key) ?? false
        case .noPrestage: return resolved.noPrestageKeys?.contains(device.key) ?? false
        case .layerState(let layer, let kind): return device.layers[layer]?.kind == kind
        // Matches nothing while its set is still being resolved.
        case .changed: return resolved.changeLogMatches[self]?.keys.contains(device.key) ?? false
        }
    }

    fileprivate var changeFiltersAreValid: Bool {
        switch self {
        case .change(let filter): filter.json.flatMap(ChangeFilter.init(json:)) != nil
        case .anyOf(let options): options.allSatisfy(\.changeFiltersAreValid)
        default: true
        }
    }
}

/// The device sets two predicates need, worked out by `FleetDeviceStore.resolve`; nil while
/// still being resolved.
struct DeviceQueryInputs: Sendable, Equatable {
    /// Each `change` filter's devices; a filter still being resolved is absent.
    var changeKeys: [ChangeFilter: Set<String>] = [:]
    /// Each `change` filter's comparison and its Macs not in today's list, for the banner.
    var changeResults: [ChangeFilter: ChangeFilterResult] = [:]
    var notInList: [ChangeFilter: Int] = [:]
    /// Each `changed` predicate's devices from the change log, with its rollouts, first days and
    /// notes; one still being resolved is absent.
    var changeLogMatches: [DevicePredicate: ChangeLogMatch] = [:]
    var noPrestageKeys: Set<String>?
    /// The safety net could not be loaded (not collected, undecodable or out of date), so
    /// `noPrestageKeys` is empty because nothing is known, not because every Mac has a prestage.
    var noPrestageUnavailable = false
    /// The order reasons group and sort in (`DeviceRules.reasonOrder`).
    var reasonOrder = AttentionReason.allInOrder

    static let none = DeviceQueryInputs()
}

enum ReadingState: String, Codable, Sendable {
    case on, off, some, noneOf, notReported, notCollected

    /// `some` and `noneOf` read a count (patch failures): above zero, or zero.
    func matches(_ reading: Reading<String>) -> Bool {
        switch (self, reading) {
        case (.on, .value(let value)): value == FleetDevice.on
        case (.off, .value(let value)): value == FleetDevice.off
        case (.some, .value(let value)): Int(value).map { $0 > 0 } ?? false
        case (.noneOf, .value(let value)): Int(value) == 0
        case (.notReported, .notReported), (.notCollected, .notCollected): true
        default: false
        }
    }
}

enum DeviceField: String, Codable, Sendable {
    case osVersion, model, modelFamily, enrollmentMethod
    /// "macOS 15": the platform and major, as the summary's OS maps key a version row.
    case osMajor
    /// "15.4": the release, with "15.4.0" read as "15.4" as the macOS Distribution rows count it.
    case osRelease
    /// The risk category of the device's Security Cloud row, keyed as the summary counts it
    /// (`SecurityRiskRow.riskCounts`): trimmed and lower-cased; blank is none.
    case securityCloudRisk

    func value(of device: FleetDevice) -> String? {
        switch self {
        case .osVersion: device.osVersion
        case .model: device.model
        case .modelFamily: SummaryDeviceMaps.modelFamily(device.model)
        case .enrollmentMethod: device.enrollmentMethod
        case .osMajor:
            SummaryDeviceMaps.osMajorKey(platform: device.platform.rawValue, version: device.osVersion)
        case .osRelease: device.osVersion.map(OSVersionName.normalized)
        case .securityCloudRisk:
            device.securityCloud?.riskCategory
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}

enum DeviceGroupField: String, Codable, Sendable {
    case reason, department, building, site, location

    /// Nil or empty is "Not set". A device is grouped under its first reason.
    func value(of device: FleetDevice) -> String? {
        let value: String? = switch self {
        case .reason: device.reasons.first?.key
        case .department: device.groups.department
        case .building: device.groups.building
        case .site: device.groups.site
        case .location: device.groups.location
        }
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct DeviceSort: Codable, Sendable, Equatable {
    /// One of the column names below, or a `DeviceFact` raw value.
    var column: String
    var ascending: Bool

    static let name = "name", platform = "platform", serial = "serial", os = "os"
    static let lastContact = "lastContact", reason = "reason", user = "user", model = "model"
    static let risk = "risk"
    static let securityCloudRisk = "securityCloudRisk"

    /// Missing values sort last either way; ties keep the name, then the key, order.
    func sorted(
        _ devices: [FleetDevice], reasonOrder: [AttentionReason] = AttentionReason.allInOrder
    ) -> [FleetDevice] {
        devices.sorted { lhs, rhs in
            if let before = SortValue.precedes(
                sortValue(lhs, reasonOrder), sortValue(rhs, reasonOrder), ascending: ascending) {
                return before
            }
            let names = (lhs.name ?? "").localizedStandardCompare(rhs.name ?? "")
            return names == .orderedSame ? lhs.key < rhs.key : names == .orderedAscending
        }
    }

    private func sortValue(
        _ device: FleetDevice, _ reasonOrder: [AttentionReason]
    ) -> SortValue? {
        func text(_ value: String?) -> SortValue? { SortValue.nonEmpty(value) }
        switch column {
        case Self.name: return text(device.name)
        case Self.platform: return .text(device.platform.rawValue)
        case Self.serial: return text(device.serial)
        case Self.os: return text(device.osVersion)
        case Self.lastContact:
            return device.lastContact.map { .number($0.date.timeIntervalSince1970) }
        case Self.reason:
            return device.reasons.first
                .flatMap { reasonOrder.firstIndex(of: $0) }
                .map { .number(Double($0)) }
        case Self.user: return text(device.user)
        case Self.model: return text(device.model)
        case Self.securityCloudRisk: return text(DeviceField.securityCloudRisk.value(of: device))
        // By level, then score within it; score tops out at 100.
        case Self.risk:
            return device.riskLevel.map {
                .number(Double($0.sortKey * 1_000 + (device.riskScore ?? 0)))
            }
        default:
            guard let fact = DeviceFact(rawValue: column) else { return nil }
            return device.readings[fact]?.value.map {
                Double($0).map(SortValue.number) ?? .text($0)
            }
        }
    }
}

/// The summary figure a link carries, so the list can state any difference from it.
struct ShownFigure: Codable, Sendable, Equatable {
    var count: Int
    var figure: Figure

    /// `fleet`: a Fleet count, from the summary written at collect time.
    /// `activeMacsNotStale`: the Active count of a day the older definition counted, every Mac
    /// that was not stale, so it holds Macs the list it opens leaves out.
    enum Figure: String, Codable, Sendable, Equatable {
        case staleMacs, activeMacs, activeMacsNotStale, fleet, other
    }
}

struct DeviceQueryResult: Sendable, Equatable {
    var rows: [FleetDevice]
    var groups: [DeviceGroup]?
    var total: Int
}

struct DeviceGroup: Sendable, Equatable {
    /// "" is "Not set".
    var name: String
    var rows: [FleetDevice]
}

extension AttentionReason {
    /// A stable name for a group and a stored value; never shown.
    var key: String {
        switch self {
        case .management(let finding): "management.\(finding.rawValue)"
        default: "\(self)"
        }
    }
}

// MARK: - Taking a link

extension DeviceQuery {
    /// The query a navigation asks the Devices list to open with; nil for another tab or a post
    /// that carries none.
    static func pending(from userInfo: [AnyHashable: Any]?, destination: Tab) -> DeviceQuery? {
        guard destination == .devices else { return nil }
        return DeviceQuery(userInfo: userInfo)
    }

    /// A post to Devices whose carried query was refused (unreadable, or a change list that
    /// fails its checks), so the user hears why the list did not change.
    static func refusedLink(_ userInfo: [AnyHashable: Any]?, destination: Tab) -> Bool {
        destination == .devices && userInfo?[userInfoKey] != nil
            && DeviceQuery(userInfo: userInfo) == nil
    }
}
