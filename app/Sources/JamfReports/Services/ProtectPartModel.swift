import Foundation

/// The decisions the Jamf Protect part makes that need device data or carry fixed wording, as
/// pure functions the view only renders: the linked "no Protect record" counts, the match card's
/// fixed lines, the agent version cap and which date heads the page.
enum ProtectPartModel {
    // MARK: - Match card

    enum MatchCard: Sendable, Equatable {
        /// The workspace has no Jamf Pro or Jamf School: a fixed line, and the store is not read.
        case noInventory
        /// The list is newer than the inventory by more than `hours`, so the match is left out.
        case withheld(hours: Int)
        /// The store's match.
        case fromStore

        /// The fixed sentence of a card that draws one; nil for the store's own figures.
        var text: String? {
            switch self {
            case .noInventory:
                L("This workspace has no Jamf Pro or Jamf School, so Protect computers are not matched to inventory.")
            case .withheld(let hours): SecurityCoverageText.withheldLine(hours: hours)
            case .fromStore: nil
            }
        }
    }

    /// With no inventory nothing can be older than the list, so that case wins.
    static func matchCard(hasInventory: Bool, withheldHours: Int?) -> MatchCard {
        guard hasInventory else { return .noInventory }
        return withheldHours.map(MatchCard.withheld) ?? .fromStore
    }

    // MARK: - Macs with no Protect record

    struct Count: Sendable, Equatable {
        let n: Int
        /// "Jamf Pro" or "Jamf School": the inventory the Macs are in.
        let product: String
        /// Opens Devices on exactly these Macs; nil where nothing opens (no device list, or
        /// none to list).
        let query: DeviceQuery?
    }

    enum NoRecordLines: Sendable, Equatable {
        /// No inventory: nothing to be missing from.
        case none
        /// Both lines give way to the withheld wording, with no link: every Mac reads not
        /// collected, so a link would list none.
        case withheld(hours: Int)
        case lines(noRecord: Count, noIdentifierOrAmbiguous: Count)
    }

    /// Macs only: Protect has no mobile devices. `noRecord.n` is the coverage row's figure,
    /// counted by the same `DeviceQuery.count` the link lists with.
    static func noRecordLines(
        devices: [FleetDevice], inventory: ProtectProCorrelation.Inventory, withheldHours: Int?,
        opensDeviceList: Bool, hasInventory: Bool, scope: FleetScope = .whole
    ) -> NoRecordLines {
        guard hasInventory else { return .none }
        if let withheldHours { return .withheld(hours: withheldHours) }
        func count(_ predicate: DevicePredicate) -> Count {
            let query = scope.queryScope(
                DeviceQuery(platforms: [.macOS], predicates: [predicate]))
            let n = query.count(in: devices, resolved: .none)
            var link = query
            link.shown = ShownFigure(count: n, figure: .other)
            return Count(
                n: n, product: inventory.product, query: opensDeviceList && n > 0 ? link : nil)
        }
        return .lines(
            noRecord: count(.layerState(.protect, .noRecord)),
            noIdentifierOrAmbiguous: count(.anyOf([
                .layerState(.protect, .noIdentifier), .layerState(.protect, .ambiguous),
            ])))
    }

    static func noRecordText(_ count: Count) -> String {
        count.n == 1
            ? L("\(count.n) \(count.product) Mac has no Protect record.")
            : L("\(count.n) \(count.product) Macs have no Protect record.")
    }

    static func noIdentifierText(_ count: Count) -> String {
        L("No identifier or ambiguous: \(count.n)")
    }

    /// What the screen's no-record counts and scoped match are made from. `snapshotRevision`
    /// rises each time the Protect snapshot lands: the counts copy its rows when they start, so
    /// a snapshot that lands after the store has loaded must start them again.
    static func noRecordKey(
        source: String, storeRevision: Int, storeLoaded: Bool, withheld: Int?, hasInventory: Bool,
        school: Bool, opensDeviceList: Bool, snapshotRevision: Int
    ) -> String {
        "\(source)|\(storeRevision)|\(storeLoaded)|\(withheld.map(String.init) ?? "")"
            + "|\(hasInventory)|\(school)|\(opensDeviceList)|\(snapshotRevision)"
    }

    // MARK: - Match under the scope

    /// The match the screen shows and the note under it. With the switch on the match is built
    /// by the entry point the summary writes its share with, over the kept Macs on both sides, so
    /// the screen and the day show one figure and the note names only what was left out. The one
    /// difference: the screen derives the Macs left out from the newest files of any age, where
    /// the day withholds its share when those files do not leave out the Macs the day did. nil
    /// match means the store's own (whole-fleet) match stands: the switch is off, or no inventory
    /// could be read to rebuild it; the note then says that match counts every device.
    static func matchUnderScope(
        protect: [ProtectComputerRow], profile: String, demoMode: Bool, school: Bool,
        devices: [FleetDevice], scope: FleetScope
    ) -> (match: ProtectProCorrelation?, note: FleetScopeNote?) {
        let match = scope.excludesUnmanaged ? ProtectProCorrelation.load(
            protect: protect, profile: profile, demoMode: demoMode, school: school,
            scope: scope) : nil
        return (match, FleetScopeNote.matchShare(
            devices: devices, scope: scope, macsOnly: true,
            wholeFleetFigure: match == nil ? L("Protect match") : nil, rebuilt: match != nil))
    }

    // MARK: - Agent versions

    struct AgentVersionRow: Sendable, Equatable {
        let version: String
        let count: Int
    }

    struct AgentVersionRows: Sendable, Equatable {
        let rows: [AgentVersionRow]
        /// "Showing 8 of M versions" when there are more than the cap.
        let note: String?
    }

    /// The first `cap` rows of a list already in order. "Unknown" is a row like any other.
    static func agentVersionRows(
        _ counts: [(version: String, count: Int)], cap: Int = 8
    ) -> AgentVersionRows {
        let rows = counts.prefix(cap).map { AgentVersionRow(version: $0.version, count: $0.count) }
        let note = counts.count > cap ? L("Showing \(cap) of \(counts.count) versions") : nil
        return AgentVersionRows(rows: Array(rows), note: note)
    }

    // MARK: - Header date

    /// With an inventory and the store loaded, the page is dated as the coverage row dates the
    /// match: `layerDates[.protect]`, which may be absent. Everywhere else (no inventory, or the
    /// interval before the store lands) it is the service's date.
    static func headerDate(
        layerDates: [SecurityLayer: Date], serviceDate: Date?, hasInventory: Bool,
        storeLoaded: Bool
    ) -> (date: Date?, fromStore: Bool) {
        hasInventory && storeLoaded
            ? (layerDates[.protect], true) : (serviceDate, false)
    }
}
