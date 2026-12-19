import Foundation

/// One linked row of a Fleet card. Its count is its query's own `apply(...).total` over the
/// store's devices, so a row and the Devices list it opens are the same function.
struct FleetCountRow: Sendable, Equatable, Identifiable {
    /// A stable value (a role, a raw enrolment method); never shown.
    let id: String
    let label: String
    let count: Int
    /// Nil for a count the device list cannot filter to; the row then says why (`help`).
    let query: DeviceQuery?
    var help: CountHelp? = nil

    /// A count the device list cannot filter to.
    init(unlinked id: String, label: String, count: Int, help: CountHelp) {
        (self.id, self.label, self.count, self.query, self.help) = (id, label, count, nil, help)
    }

    /// `scope` is added to the query before it is counted, so the count and the list the link
    /// opens leave out the same devices.
    init(
        id: String, label: String, query: DeviceQuery, in devices: [FleetDevice],
        scope: FleetScope = .whole
    ) {
        var query = scope.queryScope(query)
        // shortcut: `apply` also sorts the matching rows; a count-only path would be a second
        // calculator. Off the main actor, a pass per row; revisit if a large fleet shows it.
        let count = query.apply(to: devices, resolved: DeviceQueryInputs.none).total
        query.shown = ShownFigure(count: count, figure: .fleet)
        self.id = id
        self.label = label
        self.count = count
        self.query = query
    }
}

/// A store-backed card: its rows over `total` devices in scope, or the Group 2 line saying the
/// fact was not collected. A card with no device in scope is not drawn.
enum FleetCard: Sendable, Equatable {
    case rows([FleetCountRow], total: Int)
    case notCollected(String)
}

/// Fleet's store-backed cards, worked out off the main actor from `FleetDeviceStore.devices`.
struct FleetCounts: Sendable, Equatable {
    var fileVault: FleetCard?
    var dataProtection: FleetCard?
    var supervision: FleetCard?
    var enrollment: FleetCard?
    var school: SchoolCounts?
    /// The School tiles count every device: Managed and Supervised are the figures the scope
    /// would empty (a kept device is managed or unknown), so they stay whole fleet and the
    /// screen says so.
    var schoolWholeFleet = false
    /// What the live scope left out of these cards' counts, counted over the store's devices: the
    /// header's note describes the summary's figures, which another run may have counted
    /// differently. nil with the switch off, and for School, whose tiles stay whole fleet.
    var scopeNote: FleetScopeNote?
    /// "<source> could not be read: <why>" for each source whose snapshot the store could not
    /// read, as the Devices list says it: its rows are missing from every card.
    var unreadable: [String] = []

    /// The workspace's data folder could not be read: the store names no source, and marks
    /// every fact unreadable with the one reason.
    static func folderUnreadable(_ notCollected: [DeviceFact: NotCollectedReason]) -> String? {
        let reasons = Set(DeviceFact.allCases.map { notCollected[$0] })
        guard reasons.count == 1, case .unreadable(let why)?? = reasons.first else { return nil }
        return why
    }

    /// Managed and Supervised as the School Devices tiles count them, with the devices
    /// reporting each (the percentages' denominators).
    struct SchoolCounts: Sendable, Equatable {
        var managed: FleetCountRow
        var managedReporting: Int
        var supervised: FleetCountRow
        var supervisedReporting: Int
    }

    /// Under a scope that leaves unmanaged devices out, the cards total and count the kept
    /// devices and each row's link carries the scope. The School tiles stay whole fleet.
    init(
        devices all: [FleetDevice], isSchool: Bool, unreadable: [DeviceSource: String] = [:],
        warnings: [String] = [], notCollected: [DeviceFact: NotCollectedReason] = [:],
        scope: FleetScope = .whole
    ) {
        let devices = all.filter(scope.keeps)
        self.unreadable = DeviceListText.problemLines(unreadable: unreadable, warnings: warnings)
            + (Self.folderUnreadable(notCollected).map { [$0] } ?? [])
        if isSchool {
            school = Self.school(all)
            schoolWholeFleet = scope.excludesUnmanaged
        } else {
            scopeNote = Self.leftOutNote(all, scope: scope)
            fileVault = Self.card(.fileVault, platforms: [.macOS], devices) {
                Self.onOffRows(.fileVault, platforms: [.macOS], devices, scope: scope)
            }
            dataProtection = Self.card(.dataProtection, platforms: DevicePlatform.mobile, devices) {
                Self.onOffRows(
                    .dataProtection, platforms: DevicePlatform.mobile, devices, scope: scope)
            }
            supervision = Self.card(.managed, platforms: DevicePlatform.mobile, devices) {
                Self.supervisionRows(devices, scope: scope)
            }
            let mobile = Self.inScope(DevicePlatform.mobile, devices)
            enrollment = mobile.isEmpty
                ? nil : .rows(Self.enrollmentRows(devices, scope: scope), total: mobile.count)
        }
    }

    /// The devices `scope` leaves out of the cards, by population; a population the store has
    /// no device of says nothing. An unreadable config.yaml is the header's note.
    static func leftOutNote(_ all: [FleetDevice], scope: FleetScope) -> FleetScopeNote? {
        guard scope.excludesUnmanaged else { return nil }
        let macs = all.filter { $0.platform == .macOS }
        let mobile = all.filter { DevicePlatform.mobile.contains($0.platform) }
        return FleetScopeNote(
            macsLeftOut: macs.isEmpty ? nil : macs.filter { !scope.keeps($0) }.count,
            mobileLeftOut: mobile.isEmpty ? nil : mobile.filter { !scope.keeps($0) }.count,
            macsAbsent: macs.isEmpty)
    }

    /// `counts` only while it was worked out for the store's current, loaded devices: a
    /// workspace switch clears the store and raises its revision, so older counts never show.
    static func current(
        _ counts: (revision: Int, value: FleetCounts)?, revision: Int, loaded: Bool
    ) -> FleetCounts? {
        guard loaded, let counts, counts.revision == revision else { return nil }
        return counts.value
    }

    /// Nil with no device in scope; the not-collected line when every device in scope holds
    /// `fact` as not collected; otherwise the rows.
    static func card(
        _ fact: DeviceFact, platforms: Set<DevicePlatform>, _ devices: [FleetDevice],
        rows: () -> [FleetCountRow]
    ) -> FleetCard? {
        let scoped = inScope(platforms, devices)
        guard !scoped.isEmpty else { return nil }
        let reasons = scoped.map { device -> NotCollectedReason? in
            if case .notCollected(let reason)? = device.readings[fact] { return reason }
            return nil
        }
        if let first = reasons.first ?? nil, reasons.allSatisfy({ $0 != nil }),
           let line = DeviceListText.notCollectedLine([(fact, first)]) {
            return .notCollected(line)
        }
        return .rows(rows(), total: scoped.count)
    }

    static func inScope(
        _ platforms: Set<DevicePlatform>, _ devices: [FleetDevice]
    ) -> [FleetDevice] {
        devices.filter { platforms.contains($0.platform) }
    }

    /// On, off and not reported, each linked.
    static func onOffRows(
        _ fact: DeviceFact, platforms: Set<DevicePlatform>, _ devices: [FleetDevice],
        scope: FleetScope = .whole
    ) -> [FleetCountRow] {
        [(ReadingState.on, L("On")), (.off, L("Off")), (.notReported, L("Not reported"))]
            .map { state, label in
                FleetCountRow(
                    id: state.rawValue, label: label,
                    query: DeviceQuery(platforms: platforms, predicates: [.reading(fact, state)]),
                    in: devices, scope: scope)
            }
    }

    /// `MobileFleetService.supervisionRole`'s buckets over the mobile devices: unmanaged wins,
    /// and a device with management or (when managed) supervision not reported is Unknown. The
    /// four rows add up to the mobile devices whose management was collected. With the scope on
    /// the Unmanaged row is dropped: the devices it counts are left out, and its link would list
    /// them beside rows that do not.
    static func supervisionRows(
        _ devices: [FleetDevice], scope: FleetScope = .whole
    ) -> [FleetCountRow] {
        let managed = DevicePredicate.reading(.managed, .on)
        let managedUnknown = DevicePredicate.reading(.managed, .notReported)
        let rows: [(MobileFleetService.SupervisionRole, [DevicePredicate])] = [
            (.supervised, [managed, .reading(.supervised, .on)]),
            (.unsupervised, [managed, .reading(.supervised, .off)]),
            (.unmanaged, [.reading(.managed, .off)]),
            (.unknown, [.anyOf([managedUnknown, .reading(.supervised, .notReported)]),
                        .anyOf([managedUnknown, managed])]),
        ]
        let shown = rows.filter { !scope.excludesUnmanaged || $0.0 != .unmanaged }
        return shown.map { role, predicates in
            FleetCountRow(
                id: role.rawValue, label: supervisionLabel(role),
                query: DeviceQuery(platforms: DevicePlatform.mobile, predicates: predicates),
                in: devices, scope: scope)
        }
    }

    static func supervisionLabel(_ role: MobileFleetService.SupervisionRole) -> String {
        switch role {
        case .supervised: L("Supervised")
        case .unsupervised: L("Unsupervised")
        case .unmanaged: L("Unmanaged")
        case .unknown: L("Unknown")
        }
    }

    /// One row per raw `deviceOwnershipType` the mobile devices report, linked on that raw value
    /// (Macs fill the same field), most devices first.
    static func enrollmentRows(
        _ devices: [FleetDevice], scope: FleetScope = .whole
    ) -> [FleetCountRow] {
        let mobile = inScope(DevicePlatform.mobile, devices.filter(scope.keeps))
        let rows = Set(mobile.compactMap(\.enrollmentMethod)).map { raw in
            FleetCountRow(
                id: raw, label: MobileFleetService.Snapshot.enrollmentMethodLabel(for: raw),
                query: DeviceQuery(
                    platforms: DevicePlatform.mobile, predicates: [.field(.enrollmentMethod, raw)]),
                in: devices, scope: scope)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
        // shortcut: unlinked until a missing-field predicate exists (awaiting a decision).
        let missing = mobile.count - rows.map(\.count).reduce(0, +)
        return missing > 0 ? rows + [FleetCountRow(
            unlinked: "notReported", label: L("Not reported"), count: missing,
            help: .enrollmentNotReported)] : rows
    }

    /// The School tiles' rule (`SchoolTileValues`): Managed is managed on; Supervised
    /// is managed and supervised, over managed devices reporting supervision.
    static func school(_ devices: [FleetDevice]) -> SchoolCounts? {
        guard !devices.isEmpty else { return nil }
        let managed = DevicePredicate.reading(.managed, .on)
        let total = { (predicates: [DevicePredicate]) in
            DeviceQuery(predicates: predicates)
                .apply(to: devices, resolved: DeviceQueryInputs.none).total
        }
        return SchoolCounts(
            managed: FleetCountRow(
                id: "managed", label: L("Managed"),
                query: DeviceQuery(predicates: [managed]), in: devices),
            managedReporting: total([.anyOf([managed, .reading(.managed, .off)])]),
            supervised: FleetCountRow(
                id: "supervised", label: L("Supervised"),
                query: DeviceQuery(predicates: [managed, .reading(.supervised, .on)]),
                in: devices),
            supervisedReporting: total([
                managed, .anyOf([.reading(.supervised, .on), .reading(.supervised, .off)])]))
    }
}
