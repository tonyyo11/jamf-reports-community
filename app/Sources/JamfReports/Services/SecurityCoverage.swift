import Foundation

/// The coverage row's figures: how many Macs (and mobile devices) have each security layer, from
/// the device store's per-device layer state. Pure over the workspace's products and the store's
/// devices, so every figure is asserted without a view. Each figure is the total of the
/// `DeviceQuery` that is also its link, counted by `DeviceQuery.count`, so a number and the
/// list it opens cannot disagree. The left-out figure alone can differ from its list
/// (`LeftOut`), and its row says so.
enum SecurityCoverage {
    /// A count, the denominator it is read against, and the query that lists those devices.
    struct Figure: Sendable, Equatable {
        let count: Int
        /// Nil for a figure read against nothing (a line's own device count).
        let of: Int?
        /// Lists exactly the counted devices; its total is `count`. `LeftOut.figure` is the one
        /// exception.
        let query: DeviceQuery
        /// Lists the devices behind `of`.
        let ofQuery: DeviceQuery?
    }

    /// What a counted layer shows in place of a figure when its list cannot be read for the line.
    enum LayerResult: Sendable, Equatable {
        case figure(Figure)
        case notCollected(NotCollectedReason)
        /// The list is newer than the inventory by more than `hours`, so the match is left out.
        case withheld(hours: Int)
    }

    struct LayerFigure: Sendable, Equatable {
        let layer: SecurityLayer
        let result: LayerResult
    }

    /// Why Every layer and Missing a layer give way to a dash: one reason, chosen in the order a
    /// layer not collected, a layer withheld, a low match, and within a kind Protect first.
    enum NotCombined: Sendable, Equatable {
        case layerNotCollected(SecurityLayer)
        case layerWithheld(SecurityLayer)
        case lowMatch(SecurityLayer)
    }

    /// The devices the scope leaves out, and the list the figure opens. The count is the keys'
    /// answer, the one every figure of the line is made from; the list is the Unmanaged devices,
    /// which is by the device's own flag and so can hold other devices (a Mac the keys keep under
    /// a flag that says unmanaged, or one they leave out under a blank flag). The row says so
    /// when the devices left out are not the devices the list holds.
    struct LeftOut: Sendable, Equatable {
        let count: Int
        /// The Unmanaged list and its own count.
        let listed: Figure
        /// The devices left out are not the devices the list holds. Compared by device, not by
        /// count: one Mac left out under a blank flag and one kept Mac whose flag says unmanaged
        /// are two different devices and two counts of one.
        let differs: Bool

        /// What the row shows: the keys' count, linking the Unmanaged list unchanged (it carries
        /// its own count, so the list states no difference; the row's caption does).
        var figure: Figure { Figure(count: count, of: nil, query: listed.query, ofQuery: nil) }

        /// The link opens a list with devices in it.
        var opensDevices: Bool { listed.count > 0 }
    }

    struct Line: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case macs, mobile }

        let kind: Kind
        /// Every device of the line.
        let devices: Figure
        let managed: Figure
        /// With the scope on, the devices it leaves out: Managed would read every kept device as
        /// managed, so the row draws this in its place. Nil off.
        var leftOut: LeftOut? = nil
        /// Devices whose managed reading is absent, drawn beside Managed when above 0.
        let managedNotReported: Int
        /// Each counted layer of the line, Protect first. A mobile line has no Protect.
        let layers: [LayerFigure]
        let everyLayer: Figure?
        let missing: Figure?
        /// Set exactly when `everyLayer` and `missing` are nil, but for a line with no kept
        /// device, which has no layer figures and carries no reason.
        let notCombined: NotCombined?
        let noIdentifierOrAmbiguous: Figure
    }

    /// The collect date of each list the row reads; nil where there is none.
    struct Dates: Sendable, Equatable {
        var inventory: Date?
        var protect: Date?
        var securityCloud: Date?

        init(inventory: Date? = nil, protect: Date? = nil, securityCloud: Date? = nil) {
            (self.inventory, self.protect, self.securityCloud) = (inventory, protect, securityCloud)
        }
    }

    /// Which halves of "when a device lost a layer is not recorded yet" the caption words.
    enum SinceWhen: Sendable, Equatable { case macs, mobile, macsAndMobile }

    struct Result: Sendable, Equatable {
        let macs: Line?
        let mobile: Line?
        let counted: Set<SecurityLayer>
        let inventory: ProtectProCorrelation.Inventory
        /// The counted layers whose list is withheld, with the limit in hours.
        let withheld: [SecurityLayer: Int]
        /// Protect computers that match the inventory; nil when withheld or not read.
        let protectMatch: MobileSummary.Share?
        /// Security Cloud's Apple rows that match a device; nil when withheld or not read.
        let securityCloudMatch: MobileSummary.Share?
        /// Counted layers whose share is low, Protect first.
        let lowMatch: [SecurityLayer]
        let otherPlatformRows: Int
        let unrecognisedPlatformRows: Int
        /// Only the dates of the inventory and of the counted layers.
        let dates: Dates
        let differentDays: Bool
        let sinceWhen: SinceWhen?

        var hasLine: Bool { macs != nil || mobile != nil }
    }

    enum NoticePlace: Equatable {
        case row
        case part(Tab)
    }

    /// The fixed lines for a workspace the row cannot cover.
    enum Notice: Sendable, Equatable {
        case noInventory
        case schoolSecurityCloudNotMatched

        var text: String {
            switch self {
            case .noInventory:
                L("Coverage against inventory is not possible: this workspace has no Jamf Pro or Jamf School.")
            case .schoolSecurityCloudNotMatched:
                L("Jamf Security Cloud is not matched on Jamf School: Jamf School devices reach Security Cloud by management ID, which is not collected.")
            }
        }
    }

    /// Protect first: the order every list of layers uses.
    static let layerOrder: [SecurityLayer] = [.protect, .securityCloud]

    // MARK: - Which layers, and whether the row is expected

    /// The layers the row counts: the products in the workspace, less Security Cloud on Jamf
    /// School, which cannot match there. Whatever Sidebar Visibility hides still counts, so two
    /// admins of one workspace quote the same figures.
    static func countedLayers(products: EnvironmentProducts) -> Set<SecurityLayer> {
        var layers = Set<SecurityLayer>()
        if products.has(.protect) { layers.insert(.protect) }
        if products.has(.securityCloud), !products.isSchool { layers.insert(.securityCloud) }
        return layers
    }

    /// Whether the workspace has an inventory, a counted layer, and a line that could hold a
    /// device. A function of the workspace alone, so the store load does not wait on the row it
    /// feeds. Mobile devices carry only the Security Cloud layer; a workspace known to have no
    /// Macs needs it. An unknown composition assumes a line could.
    static func rowExpected(
        products: EnvironmentProducts, composition: EnvironmentComposition
    ) -> Bool {
        let counted = countedLayers(products: products)
        guard hasInventory(products), !counted.isEmpty else { return false }
        return composition != .mobileOnly || counted.contains(.securityCloud)
    }

    /// The line a workspace the row cannot cover reads, or nil. Never both on one page: the
    /// Jamf School line is the row's caption when the row is expected, else the Security Cloud
    /// part's.
    static func notice(in place: NoticePlace, products: EnvironmentProducts) -> Notice? {
        let schoolCloud = products.isSchool && products.has(.securityCloud)
        let expected = rowExpected(products: products, composition: products.composition)
        switch place {
        case .row:
            return schoolCloud && expected ? .schoolSecurityCloudNotMatched : nil
        case .part(let part):
            if (part == .protectDashboard || part == .securityCloud) && !hasInventory(products) {
                return .noInventory
            }
            return part == .securityCloud && schoolCloud && !expected
                ? .schoolSecurityCloudNotMatched : nil
        }
    }

    static func hasInventory(_ products: EnvironmentProducts) -> Bool {
        products.has(.jamfPro) || products.has(.jamfSchool)
    }

    // MARK: - The figures

    /// `devices` is the store's; `protect` and `securityCloud` its two matches, the latter nil
    /// when withheld or not run. A line with no device is nil. `layerHistory` is the set of
    /// layers whose history the change log keeps (empty until it records any). `scope` leaves
    /// unmanaged devices out of every figure and its link.
    static func compute(
        devices: [FleetDevice], counted: Set<SecurityLayer>,
        inventory: ProtectProCorrelation.Inventory, protect: ProtectProCorrelation?,
        securityCloud: SecurityCloudCorrelation?, withheld: [SecurityLayer: Int], dates: Dates,
        layerHistory: Set<SecurityLayer>, scope: FleetScope = .whole
    ) -> Result {
        let held = withheld.filter { counted.contains($0.key) }
        let protectMatch = counted.contains(.protect) && held[.protect] == nil
            ? protect?.matchedShare : nil
        let cloudMatch = counted.contains(.securityCloud) && held[.securityCloud] == nil
            ? securityCloud?.appleShare : nil
        let low = layerOrder.filter {
            ($0 == .protect ? protectMatch : cloudMatch)?.isLowMatch == true
        }
        let macLayers = layerOrder.filter(counted.contains)
        let macs = line(
            .macs, layers: macLayers, devices: devices, withheld: held, low: low, scope: scope)
        let mobile = counted.contains(.securityCloud)
            ? line(.mobile, layers: [.securityCloud], devices: devices, withheld: held, low: low,
                   scope: scope)
            : nil
        let shown = Dates(
            inventory: dates.inventory, protect: counted.contains(.protect) ? dates.protect : nil,
            securityCloud: counted.contains(.securityCloud) ? dates.securityCloud : nil)
        return Result(
            macs: macs, mobile: mobile, counted: counted, inventory: inventory, withheld: held,
            protectMatch: protectMatch, securityCloudMatch: cloudMatch, lowMatch: low,
            otherPlatformRows: counted.contains(.securityCloud)
                ? securityCloud?.otherPlatformRows ?? 0 : 0,
            unrecognisedPlatformRows: counted.contains(.securityCloud)
                ? securityCloud?.unrecognisedPlatformRows ?? 0 : 0,
            dates: shown, differentDays: differentDays(shown),
            sinceWhen: sinceWhen(
                macs: macs != nil, mobile: mobile != nil,
                macsHistoryKept: macLayers.allSatisfy(layerHistory.contains)))
    }

    /// Two of the dates on different local days.
    private static func differentDays(_ dates: Dates) -> Bool {
        let days = [dates.inventory, dates.protect, dates.securityCloud]
            .compactMap { $0 }.map { Calendar.current.startOfDay(for: $0) }
        return Set(days).count > 1
    }

    /// The Macs half stays while the change log has no history for a counted Mac layer; the
    /// mobile half stays for good, since the log records Macs only.
    private static func sinceWhen(macs: Bool, mobile: Bool, macsHistoryKept: Bool) -> SinceWhen? {
        let macsHalf = macs && !macsHistoryKept
        switch (macsHalf, mobile) {
        case (true, true): return .macsAndMobile
        case (true, false): return .macs
        case (false, true): return .mobile
        case (false, false): return nil
        }
    }

    private static func line(
        _ kind: Line.Kind, layers: [SecurityLayer], devices: [FleetDevice],
        withheld: [SecurityLayer: Int], low: [SecurityLayer], scope: FleetScope
    ) -> Line? {
        guard !layers.isEmpty else { return nil }
        let counter = Counter(
            devices: devices, platforms: kind == .macs ? [.macOS] : DevicePlatform.mobile,
            scope: scope)
        let total = counter.figure([])
        let leftOut = scope.excludesUnmanaged ? counter.leftOut() : nil
        // A line the scope left no kept device still draws its left-out figure: a kept count of
        // zero is measured, not absent (Decision 6). No device of the platform at all is nil.
        guard total.count > 0 || (leftOut?.count ?? 0) > 0 else { return nil }
        let noneKept = total.count == 0
        let managedOn = DevicePredicate.reading(.managed, .on)
        // A query holding "managed is off" is never narrowed by the scope (it lists the
        // unmanaged devices), so with the scope on no denominator or branch may hold it. A kept
        // device can still read off (a Mac the keys keep under a flag that says unmanaged): it is
        // in `devices` and in no sub-figure, as a device with no reported flag is, and the
        // every-layer and missing counts stay a split of the denominator.
        let scoped = scope.excludesUnmanaged
        let managedKnown = scoped
            ? managedOn : DevicePredicate.anyOf([managedOn, .reading(.managed, .off)])
        let results = layers.map {
            LayerFigure(layer: $0, result: layerResult($0, counter: counter, withheld: withheld))
        }
        let reason = notCombined(results, low: low)
        // Every layer plus Missing a layer is `denominator`: each device in it is managed with
        // a record for every layer, or matches one branch of the OR.
        let denominator = [managedKnown] + layers.map(checked)
        let every = reason == nil && !noneKept ? counter.figure(
            denominator + [managedOn] + layers.map { .layerState($0, .record) },
            of: denominator) : nil
        let missing = reason == nil && !noneKept ? counter.figure(
            denominator + [.anyOf((scoped ? [] : [.reading(.managed, .off)]) + layers.map {
                .layerState($0, .noRecord)
            })], of: denominator) : nil
        return Line(
            kind: kind, devices: total, managed: counter.figure([managedOn], of: [managedKnown]),
            leftOut: leftOut,
            managedNotReported: counter.figure([.reading(.managed, .notReported)]).count,
            layers: noneKept ? [] : results, everyLayer: every, missing: missing,
            notCombined: noneKept ? nil : reason,
            noIdentifierOrAmbiguous: counter.figure([.anyOf(layers.flatMap {
                [.layerState($0, .noIdentifier), .layerState($0, .ambiguous)]
            })]))
    }

    /// The layer was read and each device is a record or no record for it.
    private static func checked(_ layer: SecurityLayer) -> DevicePredicate {
        .anyOf([.layerState(layer, .record), .layerState(layer, .noRecord)])
    }

    private static func layerResult(
        _ layer: SecurityLayer, counter: Counter, withheld: [SecurityLayer: Int]
    ) -> LayerResult {
        if let hours = withheld[layer] { return .withheld(hours: hours) }
        if let reason = counter.notCollectedReason(layer) { return .notCollected(reason) }
        return .figure(counter.figure([.layerState(layer, .record)], of: [checked(layer)]))
    }

    private static func notCombined(
        _ results: [LayerFigure], low: [SecurityLayer]
    ) -> NotCombined? {
        func first(_ test: (LayerResult) -> Bool) -> SecurityLayer? {
            results.first { test($0.result) }?.layer
        }
        if let layer = first({ if case .notCollected = $0 { true } else { false } }) {
            return .layerNotCollected(layer)
        }
        if let layer = first({ if case .withheld = $0 { true } else { false } }) {
            return .layerWithheld(layer)
        }
        return results.map(\.layer).first(where: low.contains).map(NotCombined.lowMatch)
    }

    /// Counts a line's devices through `DeviceQuery`, so each figure's link is its own query.
    private struct Counter {
        let devices: [FleetDevice]
        let platforms: Set<DevicePlatform>
        let scope: FleetScope

        func figure(_ predicates: [DevicePredicate], of denominator: [DevicePredicate]? = nil)
            -> Figure {
            var query = scope.queryScope(DeviceQuery(platforms: platforms, predicates: predicates))
            let count = query.count(in: devices, resolved: .none)
            query.shown = ShownFigure(count: count, figure: .other)
            let ofQuery = denominator.map {
                scope.queryScope(DeviceQuery(platforms: platforms, predicates: $0))
            }
            return Figure(
                count: count, of: ofQuery?.count(in: devices, resolved: .none), query: query,
                ofQuery: ofQuery)
        }

        /// The devices of the line's platforms the scope leaves out, with the Unmanaged list.
        func leftOut() -> LeftOut {
            let out = devices.filter { platforms.contains($0.platform) && !scope.keeps($0) }
            let list = figure([.reading(.managed, .off)])
            // The rows the link's list shows, by the key the list itself identifies a device by.
            let listed = list.query.apply(to: devices, resolved: .none).rows
            return LeftOut(
                count: out.count, listed: list,
                differs: Set(out.map(\.key)) != Set(listed.map(\.key)))
        }

        /// The reason the layer's list is unusable for this line's devices: every device that has
        /// an entry says not collected. One Mac among read ones is left out of the figures
        /// instead (its state is in no figure's predicate); nil when the layer was read.
        func notCollectedReason(_ layer: SecurityLayer) -> NotCollectedReason? {
            var first: NotCollectedReason?
            for device in devices where platforms.contains(device.platform) && scope.keeps(device) {
                guard let state = device.layers[layer] else { continue }
                guard case .notCollected(let reason) = state else { return nil }
                first = first ?? reason
            }
            return first
        }
    }
}

/// Every sentence the coverage row draws. The row renders these values and words nothing itself,
/// so each assertion reads a string. Jamf's own values never pass through here.
enum SecurityCoverageText {
    // MARK: - Figures

    static func lineTitle(_ kind: SecurityCoverage.Line.Kind) -> String {
        switch kind {
        case .macs: L("Macs")
        case .mobile: L("Mobile devices")
        }
    }

    /// "940 of 1000 · 94.0%", or the bare count for a figure read against nothing.
    static func valueText(_ figure: SecurityCoverage.Figure, format: PercentFormat) -> String {
        guard let of = figure.of else { return "\(figure.count)" }
        return L("\(figure.count) of \(of)") + " · " + format.text(figure.count, of: of)
    }

    static func notReportedText(_ count: Int) -> String { L("Not reported: \(count)") }

    /// What a counted layer shows in place of its count when its list cannot be read.
    static func unavailableText(_ result: SecurityCoverage.LayerResult) -> String? {
        switch result {
        case .figure: nil
        case .withheld(let hours): withheldLine(hours: hours)
        case .notCollected(let reason):
            switch reason {
            // Collected, so "Not collected" would name a cause that is not true.
            case .noJoinKey, .unreadable, .mobileSnapshotUnreadable:
                DeviceListText.reasonText(reason)
            default: L("Not collected")
            }
        }
    }

    /// The lead sentence of a line: Every layer over what it is read against, or the dash and
    /// why the two figures are not combined.
    static func leadText(_ line: SecurityCoverage.Line) -> String {
        if line.devices.count == 0 {
            switch line.kind {
            case .macs: return L("No Macs counted: every Mac is unmanaged and left out")
            case .mobile: return L("No mobile devices counted: every one is unmanaged and left out")
            }
        }
        guard let every = line.everyLayer, let of = every.of else {
            guard let reason = line.notCombined else { return "—" }
            return collectedButUnusableLead(reason, in: line) ?? notCombinedText(reason)
        }
        switch (line.kind, of == 1) {
        case (.macs, true): return L("\(every.count) of 1 Mac has every layer")
        case (.macs, false): return L("\(every.count) of \(of) Macs have every layer")
        case (.mobile, true): return L("\(every.count) of 1 mobile device has every layer")
        case (.mobile, false): return L("\(every.count) of \(of) mobile devices have every layer")
        }
    }

    /// The lead for a layer whose list was collected and cannot be read or matched: "is not
    /// collected" would name a cause that is not true. Nil for a layer that is not collected.
    private static func collectedButUnusableLead(
        _ reason: SecurityCoverage.NotCombined, in line: SecurityCoverage.Line
    ) -> String? {
        guard case .layerNotCollected(let layer) = reason,
              case .notCollected(let why)? = line.layers.first(where: { $0.layer == layer })?.result
        else { return nil }
        switch (why, layer) {
        case (.mobileSnapshotUnreadable, _):
            return L("Not combined: the mobile device snapshot could not be read")
        case (.noJoinKey(.mobileListWithoutUDID), _):
            return L("Not combined: the mobile device list carries no UDID")
        case (.unreadable, .protect):
            return L("Not combined: Jamf Protect could not be read")
        case (.unreadable, .securityCloud):
            return L("Not combined: Security Cloud could not be read")
        default: return nil
        }
    }

    static func notCombinedText(_ reason: SecurityCoverage.NotCombined) -> String {
        switch reason {
        case .layerNotCollected(.protect): L("Not combined: Jamf Protect is not collected")
        case .layerNotCollected(.securityCloud):
            L("Not combined: Security Cloud is not collected")
        case .layerWithheld(.protect):
            L("Not combined: the inventory is older than the Jamf Protect list")
        case .layerWithheld(.securityCloud):
            L("Not combined: the inventory is older than the Security Cloud list")
        case .lowMatch(.protect): L("Not combined: Jamf Protect match is low")
        case .lowMatch(.securityCloud): L("Not combined: Security Cloud match is low")
        }
    }

    static var everyLayerLabel: String { L("Every layer") }
    static var missingLabel: String { L("Missing a layer") }
    static var managedLabel: String { L("Managed") }
    /// Where Managed would read every kept device as managed (`Line.leftOut`).
    static var leftOutLabel: String { L("Unmanaged left out") }

    /// The line under the left-out figure when the list it opens holds other devices: the figure
    /// is the keys' answer, the list is by each device's own flag. Nil when they are the same,
    /// and when the row draws no link to name: the list is empty, or the workspace has no
    /// device list to open (`linked` false).
    static func leftOutCaption(
        _ leftOut: SecurityCoverage.LeftOut, linked: Bool = true
    ) -> String? {
        guard linked, leftOut.differs, leftOut.opensDevices else { return nil }
        return L("The link opens the devices whose own flag says unmanaged: \(leftOut.listed.count). They are not the devices counted here.")
    }
    /// Whether a figure's row links to Devices: when the list it opens holds devices. An
    /// ordinary figure opens the devices it counts. The left-out row passes its `LeftOut`: its
    /// figure is the keys' count and its link opens the Unmanaged list, so a 0 left out beside
    /// a kept Mac whose own flag says unmanaged still links, and a count with an empty list
    /// does not.
    static func rowOpensDevices(
        _ figure: SecurityCoverage.Figure, leftOut: SecurityCoverage.LeftOut?
    ) -> Bool {
        leftOut?.opensDevices ?? (figure.count > 0)
    }
    static var noIdentifierLabel: String { L("No identifier or ambiguous") }

    static var noIdentifierHelp: String {
        L("These devices carry no identifier to match on, or match the same product row as another device.")
    }

    // MARK: - Match

    /// "Not matched: the inventory is more than N hours older than this list." on the row and on
    /// the Security Cloud part's card.
    static func withheldLine(hours: Int) -> String {
        hours == 1
            ? L("Not matched: the inventory is more than 1 hour older than this list.")
            : L("Not matched: the inventory is more than \(hours) hours older than this list.")
    }

    /// Said once on each part's match card: Config Doctor and Trends read the daily summary,
    /// not the device store the card reads.
    static var differsLine: String {
        L("Config Doctor and Trends count every row against the inventory as it stood at the last collect, so their figure can differ.")
    }

    static func otherPlatformText(_ count: Int) -> String {
        count == 1 ? L("1 other-platform row not counted")
            : L("\(count) other-platform rows not counted")
    }

    static func unrecognisedPlatformText(_ count: Int) -> String {
        count == 1 ? L("1 row with no OS type not counted")
            : L("\(count) rows with no OS type not counted")
    }

    /// The lines under the row's lines: each counted layer's match or why it has none, then
    /// what Security Cloud leaves out.
    static func matchLines(_ result: SecurityCoverage.Result) -> [String] {
        var lines: [String] = []
        for layer in SecurityCoverage.layerOrder where result.counted.contains(layer) {
            if let hours = result.withheld[layer] {
                lines.append(withheldLine(hours: hours))
            } else if let share = layer == .protect
                ? result.protectMatch : result.securityCloudMatch {
                lines.append(matchLine(layer, share))
            }
        }
        if result.otherPlatformRows > 0 {
            lines.append(otherPlatformText(result.otherPlatformRows))
        }
        if result.unrecognisedPlatformRows > 0 {
            lines.append(unrecognisedPlatformText(result.unrecognisedPlatformRows))
        }
        return lines
    }

    private static func matchLine(_ layer: SecurityLayer, _ share: MobileSummary.Share) -> String {
        switch layer {
        case .protect:
            share.of == 1 ? L("Protect match: \(share.met) of 1 Protect computer")
                : L("Protect match: \(share.met) of \(share.of) Protect computers")
        case .securityCloud:
            share.of == 1 ? L("Security Cloud match: \(share.met) of 1 Security Cloud device")
                : L("Security Cloud match: \(share.met) of \(share.of) Security Cloud devices")
        }
    }

    /// One line per low share, Protect first. The product is the inventory's for Protect and
    /// Jamf Pro for Security Cloud, which is never counted on Jamf School.
    static func lowMatchLines(_ result: SecurityCoverage.Result) -> [String] {
        result.lowMatch.compactMap { layer in
            switch layer {
            case .protect:
                result.protectMatch.map {
                    lowMatchLine(layer, $0, product: result.inventory.product)
                }
            case .securityCloud:
                result.securityCloudMatch.map {
                    lowMatchLine(layer, $0, product: ProtectProCorrelation.Inventory.jamfPro.product)
                }
            }
        }
    }

    static func lowMatchLine(
        _ layer: SecurityLayer, _ share: MobileSummary.Share, product: String
    ) -> String {
        switch layer {
        case .protect:
            L("Only \(share.met) of \(share.of) Protect computers match this \(product) inventory, so “missing a layer” is more likely a matching problem than a missing product.")
        case .securityCloud:
            L("Only \(share.met) of \(share.of) Security Cloud devices match this \(product) inventory, so “missing a layer” is more likely a matching problem than a missing product.")
        }
    }

    // MARK: - Dates and since-when

    /// "Jamf Pro inventory Dec 9 · Jamf Protect Dec 9 · Jamf Security Cloud Dec 8"; each date
    /// is labelled by what it dates. Nil with no date.
    static func datesLine(_ result: SecurityCoverage.Result) -> String? {
        var parts: [String] = []
        if let date = result.dates.inventory {
            parts.append(L("\(result.inventory.product) inventory \(DeviceListText.day(date))"))
        }
        if let date = result.dates.protect {
            parts.append(L("Jamf Protect \(DeviceListText.day(date))"))
        }
        if let date = result.dates.securityCloud {
            parts.append(L("Jamf Security Cloud \(DeviceListText.day(date))"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static var differentDaysLine: String {
        L("Collected on different days. A Mac enrolled or removed in between can read as missing a layer.")
    }

    static func sinceWhenLine(_ since: SecurityCoverage.SinceWhen) -> String {
        switch since {
        case .macs: L("Counts are as of each date. When a Mac lost a layer is not recorded yet.")
        case .mobile:
            L("Counts are as of each date. When a mobile device lost a layer is not recorded yet.")
        case .macsAndMobile:
            L("Counts are as of each date. When a Mac or mobile device lost a layer is not recorded yet.")
        }
    }
}
