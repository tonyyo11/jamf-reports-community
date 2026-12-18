import Foundation

/// The device list's sentences, as pure functions so each is tested without a view.
enum DeviceListText {
    /// "Engineering · 12": the group's name and its rows. The list's total is in the page's
    /// kicker; "12 of 40" read as 40 devices in the group.
    static func groupHeader(_ group: DeviceGroup, field: DeviceGroupField?) -> String {
        let title = DeviceColumns.groupTitle(group.name, field: field, screen: true)
        return L("\(title) · \(group.rows.count)")
    }

    /// Under the filter line while grouped by reason: a device with two reasons is in one group.
    static func reasonGroupingNote(_ group: DeviceGroupField?) -> String? {
        group == .reason ? L("Each device is listed under its first reason.") : nil
    }

    // MARK: - Filters in force

    /// The warning lines the Devices list and Fleet show above their content: each source that
    /// could not be read, then what reading the Mac inventory skipped or could not parse.
    static func problemLines(unreadable: [DeviceSource: String], warnings: [String]) -> [String] {
        DeviceSource.allCases.compactMap { source in
            unreadable[source].map { L("\(sourceName(source)) could not be read: \($0)") }
        } + warnings
    }

    /// The query in words, then the collect dates: "Stale: Macs: no check-in for more than 30
    /// days · as of Dec 9". `leftOut` counts the devices the fleet scope's chip keeps off this
    /// list, so the chip says how many.
    static func filters(
        _ query: DeviceQuery, rule: StaleRule, sources: Set<DeviceSource>, asOf: String?,
        leftOut: Int? = nil
    ) -> String {
        // Every platform but macOS is what a mobile count opens: one word, not six names.
        var parts = DevicePlatform.isMobile(query.platforms) ? [L("Mobile")]
            : query.platforms.sorted { $0.rawValue < $1.rawValue }.map(platformName)
        parts += query.predicates.map { predicate in
            guard predicate == FleetScope.keptPredicate, let leftOut else {
                return words(predicate, rule: rule, sources: sources)
            }
            return leftOut == 1
                ? L("\(leftOut) unmanaged device left out")
                : L("\(leftOut) unmanaged devices left out")
        }
        let search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty { parts.append(L("Search: \(search)")) }
        if parts.isEmpty { parts.append(L("All devices")) }
        if let asOf { parts.append(asOf) }
        return parts.joined(separator: " · ")
    }

    static func words(_ predicate: DevicePredicate, rule: StaleRule, sources: Set<DeviceSource>) -> String {
        switch predicate {
        case .needsAttention: L("Needs attention")
        case .reason(.stale): L("Stale: \(staleRule(rule, sources: sources))")
        case .reason(let reason): reason.screenTitle
        // Fleet's last-seen bands (`FleetDeviceMapTile`) in its own words; under a day takes in
        // the negative days a future date gives.
        case .ageBand(let over, 0?, _) where over < 0: L("Last seen under a day")
        case .ageBand(0, 6?, _): L("Last seen 1 to 6 days ago")
        case .ageBand(6, nil, true?): L("Last seen 7 days ago or more")
        case .ageBand(let over, let upTo?, _) where over < 0: L("In contact within \(upTo) days")
        case .ageBand(let over, let upTo?, _): L("No contact for \(over) to \(upTo) days")
        case .ageBand(let over, nil, _): L("No contact for over \(over) days")
        case .neverSeen: L("Never seen")
        case .reading(let fact, let state): L("\(fact.title): \(stateText(state))")
        case .field(let field, let value): L("\(fieldTitle(field)): \(value)")
        case .layerState(let layer, let kind): L("\(layerName(layer)): \(layerStateText(kind))")
        case FleetScope.keptPredicate: L("Unmanaged devices left out")
        case .anyOf(let options):
            checkedWords(options) ?? L("Any of: \(anyOfList(options, rule: rule, sources: sources))")
        case .change(let filter): filter.kind.label
        case .noPrestage: L("No prestage")
        case .changed(let window, let fact): changedWords(window, fact)
        }
    }

    /// "Changed in the last 7 days"; with a kind, "OS version: changed in the last 7 days".
    static func changedWords(_ window: ChangeWindow, _ fact: ChangeFact?) -> String {
        let days = window == .days7
        guard let fact else {
            return days ? L("Changed in the last 7 days") : L("Changed in the last 30 days")
        }
        let kind = TimelineText.factTitle(fact)
        return days ? L("\(kind): changed in the last 7 days")
            : L("\(kind): changed in the last 30 days")
    }

    /// A window's menu item; one that starts before the history says so.
    static func changeWindowTitle(_ window: ChangeWindow, enabled: Bool) -> String {
        switch (window, enabled) {
        case (.days7, true): L("Last 7 days")
        case (.days30, true): L("Last 30 days")
        case (.days7, false): L("Last 7 days (history starts later)")
        case (.days30, false): L("Last 30 days (history starts later)")
        }
    }

    /// One rollout under the bar: "macOS 26.6 → 26.7: 461 Macs on 3 December".
    static func rolloutLine(_ group: ChangeLogGroup) -> String {
        let change = TimelineText.change(
            group.fact, a: group.a, b: group.b,
            platform: group.source == .jamfProComputer ? "macOS" : "OS")
        let day = TimelineText.day(group.day)
        let count = group.keys.count
        return group.source == .jamfProComputer
            ? L("\(change): \(count) Macs on \(day)") : L("\(change): \(count) devices on \(day)")
    }

    /// The sentence for a `changed` filter's window: "history from 2 November", the rollouts it
    /// holds, capped, and what the log could not say. Empty for no `changed` filter.
    static func changeLogNotes(_ match: ChangeLogMatch, sources: Set<DeviceSource>) -> [String] {
        var notes: [String] = []
        let first = match.firstDay.filter { sources.isEmpty || sources.contains($0.key) }.values.min()
        if let first { notes.append(L("History from \(TimelineText.day(first))")) }
        let shown = match.groups.suffix(rolloutCap)
        notes += shown.map(rolloutLine)
        if match.groups.count > shown.count {
            notes.append(L("Showing \(shown.count) of \(match.groups.count) rollouts"))
        }
        if match.largeDay {
            notes.append(L("A day in this window moved so many devices that its snapshot may be incomplete."))
        }
        if match.unreadable {
            notes.append(L("A month of the change log could not be read, so this list may miss devices."))
        }
        return notes
    }

    static let rolloutCap = 3

    private static func anyOfList(
        _ options: [DevicePredicate], rule: StaleRule, sources: Set<DeviceSource>
    ) -> String {
        options.map { words($0, rule: rule, sources: sources) }.joined(separator: ", ")
    }

    /// "Managed reported" for the pair of an on and an off reading of one fact, and "Jamf
    /// Protect checked" for a record and a no record of one layer: the two ends of "of the
    /// Macs that said, or that were checked", which "Any of: Managed: On, Managed: Off" does
    /// not say. Nil for any other options.
    private static func checkedWords(_ options: [DevicePredicate]) -> String? {
        guard options.count == 2 else { return nil }
        switch (options[0], options[1]) {
        case let (.reading(fact, .on), .reading(other, .off)) where fact == other:
            return L("\(fact.title) reported")
        case let (.layerState(layer, .record), .layerState(other, .noRecord)) where layer == other:
            return L("\(layerName(layer)) checked")
        default: return nil
        }
    }

    /// The stale rule per source listed: "Macs: no check-in or inventory update for more than 30
    /// days; Mobile: no inventory update for more than 30 days".
    static func staleRule(_ rule: StaleRule, sources: Set<DeviceSource>) -> String {
        let days = rule.days
        let one = days == 1
        return DeviceSource.allCases.filter(sources.contains).map { source in
            switch source {
            case .jamfProComputer:
                one ? L("Macs: no \(rule.basisPhrase) for more than \(days) day")
                    : L("Macs: no \(rule.basisPhrase) for more than \(days) days")
            case .jamfProMobile:
                one ? L("Mobile: no inventory update for more than \(days) day")
                    : L("Mobile: no inventory update for more than \(days) days")
            case .jamfSchool:
                one ? L("Jamf School: no check-in for more than \(days) day")
                    : L("Jamf School: no check-in for more than \(days) days")
            }
        }.joined(separator: "; ")
    }

    /// "as of Dec 9" when the listed sources were collected the same day, else each source's
    /// date: "Macs as of Dec 9, mobile as of Dec 7". Nil with no collect date.
    static func asOf(_ collected: [DeviceSource: Date], sources: Set<DeviceSource>) -> String? {
        let dates = DeviceSource.allCases.filter(sources.contains).compactMap { source in
            collected[source].map { (source, $0) }
        }
        guard let first = dates.first else { return nil }
        if dates.allSatisfy({ Calendar.current.isDate($0.1, inSameDayAs: first.1) }) {
            return L("as of \(day(first.1))")
        }
        return dates.map { source, date in
            switch source {
            case .jamfProComputer: L("Macs as of \(day(date))")
            case .jamfProMobile: L("mobile as of \(day(date))")
            case .jamfSchool: L("Jamf School as of \(day(date))")
            }
        }.joined(separator: ", ")
    }

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func stateText(_ state: ReadingState) -> String {
        switch state {
        case .on: L("On")
        case .off: L("Off")
        case .some: L("1 or more")
        case .noneOf: L("none")
        case .notReported: L("Not reported")
        case .notCollected: L("Not collected")
        }
    }

    static func layerName(_ layer: SecurityLayer) -> String {
        switch layer {
        case .protect: L("Jamf Protect")
        case .securityCloud: L("Jamf Security Cloud")
        }
    }

    /// The coverage row's name for a layer's own list: the count is Macs listed in that product,
    /// not the Jamf Pro inventory check the Overview agent tiles count.
    static func listedInName(_ layer: SecurityLayer) -> String {
        switch layer {
        case .protect: L("In Jamf Protect")
        case .securityCloud: L("In Jamf Security Cloud")
        }
    }

    static func layerStateText(_ kind: LayerState.Kind) -> String {
        switch kind {
        case .record: L("record")
        case .noRecord: L("no record")
        case .noIdentifier: L("no identifier")
        case .ambiguous: L("ambiguous")
        case .notCollected: L("not collected")
        }
    }

    /// What a layer's state says, in words: the column's cell and the device page's line.
    static func layerWords(_ state: LayerState) -> String {
        if case .notCollected(let reason) = state { return reasonText(reason) }
        return layerStateText(state.kind)
    }

    /// The device page's line for a layer; nil for a record, which has its own section.
    static func layerLine(_ layer: SecurityLayer, _ state: LayerState) -> String? {
        switch state {
        case .record: nil
        case .noRecord:
            layer == .protect
                ? L("No Jamf Protect record for this Mac")
                : L("No Jamf Security Cloud record for this device")
        default: layerWords(state).prefix(1).uppercased() + layerWords(state).dropFirst()
        }
    }

    static func fieldTitle(_ field: DeviceField) -> String {
        switch field {
        case .osVersion, .osMajor, .osRelease: L("OS")
        case .model: L("Model")
        case .modelFamily: L("Model family")
        case .enrollmentMethod: L("Enrollment method")
        case .securityCloudRisk: L("Security Cloud risk")
        }
    }

    static func groupFieldTitle(_ field: DeviceGroupField) -> String {
        switch field {
        case .reason: L("Reason")
        case .department: L("Department")
        case .building: L("Building")
        case .site: L("Site")
        case .location: L("Location")
        }
    }

    // MARK: - Platforms and sources

    /// Every platform the workspace has, in a fixed order, with how many of `listed` (the
    /// devices every filter but the platform keeps) are on it; 0 keeps a chosen platform in
    /// its own menu.
    static func platformCounts(
        _ workspace: [FleetDevice], listed: [FleetDevice]
    ) -> [(platform: DevicePlatform, count: Int)] {
        let present = Set(workspace.map(\.platform))
        let counts = Dictionary(grouping: listed, by: \.platform).mapValues(\.count)
        return DevicePlatform.allCases.filter(present.contains).map { ($0, counts[$0] ?? 0) }
    }

    /// The platform's own name ("iPadOS"); "Other" for a platform the source did not name.
    static func platformName(_ platform: DevicePlatform) -> String {
        platform == .unknown ? L("Other") : platform.rawValue
    }

    static func sourceName(_ source: DeviceSource) -> String {
        switch source {
        case .jamfProComputer: L("Jamf Pro computers")
        case .jamfProMobile: L("Jamf Pro mobile devices")
        case .jamfSchool: L("Jamf School devices")
        }
    }

    // MARK: - Not collected

    static func reasonText(_ reason: NotCollectedReason) -> String {
        switch reason {
        case .neverCollected: L("never collected")
        case .turnedOff: L("turned off")
        case .needsProduct(let product): L("needs \(product)")
        case .needsPlatformAPI: L("needs the Platform API")
        case .unreadable: L("could not be read")
        case .collectFailed(let date):
            L("collect failed \(date.formatted(date: .abbreviated, time: .omitted))")
        case .noJoinKey(.mobileListWithoutUDID):
            L("not matchable: the mobile device list carries no UDID")
        case .inventoryOlderThanSource(let hours):
            hours == 1
                ? L("not matched: the inventory is more than \(hours) hour older than this list")
                : L("not matched: the inventory is more than \(hours) hours older than this list")
        }
    }

    /// A reason the line shows as a warning, not as an ordinary absence.
    static func isWarning(_ reason: NotCollectedReason) -> Bool {
        switch reason {
        case .unreadable, .collectFailed: true
        default: false
        }
    }

    /// "Not collected in this workspace: Patch failures (never collected)": the facts with no
    /// data whose columns the list does not draw. Nil when there are none.
    /// Each undrawn fact some device holds as not collected, with the first reason met.
    static func notCollected(
        in devices: [FleetDevice], shown: [DeviceColumn]
    ) -> [DeviceFact: NotCollectedReason] {
        var found: [DeviceFact: NotCollectedReason] = [:]
        for device in devices {
            for (fact, reading) in device.readings
            where found[fact] == nil && !shown.contains(.fact(fact)) {
                if case .notCollected(let reason) = reading { found[fact] = reason }
            }
        }
        return found
    }

    /// The facts not collected in this workspace that are not drawn as a column, in fact order.
    static func listedNotCollected(
        _ notCollected: [DeviceFact: NotCollectedReason], shown: [DeviceColumn]
    ) -> [(fact: DeviceFact, reason: NotCollectedReason)] {
        DeviceFact.allCases.filter { !shown.contains(.fact($0)) }.compactMap { fact in
            notCollected[fact].map { (fact, $0) }
        }
    }

    /// One item per reason: the facts held back for the same reason share one ("A, B and C
    /// (needs Jamf Protect)"). First-seen order.
    static func notCollectedItems(
        _ listed: [(fact: DeviceFact, reason: NotCollectedReason)]
    ) -> [String] {
        var order: [String] = []
        var titles: [String: [String]] = [:]
        for (fact, reason) in listed {
            let text = reasonText(reason)
            if titles[text] == nil { order.append(text) }
            titles[text, default: []].append(fact.title)
        }
        return order.map { text in
            L("\(Localization.joined(titles[text] ?? [])) (\(text))")
        }
    }

    /// "Not collected in this workspace (needs Jamf Protect): A, B and C" when several facts
    /// share one reason; otherwise the items, each with its reason.
    static func notCollectedLine(
        _ listed: [(fact: DeviceFact, reason: NotCollectedReason)]
    ) -> String? {
        guard !listed.isEmpty else { return nil }
        let reasons = Set(listed.map { reasonText($0.reason) })
        if listed.count > 1, let reason = reasons.first, reasons.count == 1 {
            let titles = Localization.joined(listed.map(\.fact.title))
            return L("Not collected in this workspace (\(reason)): \(titles)")
        }
        let items = notCollectedItems(listed).joined(separator: "; ")
        return L("Not collected in this workspace: \(items)")
    }

    // MARK: - Needs attention

    /// The facts a reason reads that a workspace can lack: Jamf Protect's. Every other reason
    /// reads its source's own rows.
    static let attentionFacts: [DeviceFact] = [.protectConnection, .protectSignatures, .protectAgent]

    /// What the attention check could not judge: each fact a reason reads that was not
    /// collected, and each source that could not be read.
    static func notChecked(
        notCollected: [DeviceFact: NotCollectedReason], unreadable: [DeviceSource: String]
    ) -> [String] {
        let facts = notCollectedItems(attentionFacts.compactMap { fact in
            notCollected[fact].map { (fact, $0) }
        })
        let sources = DeviceSource.allCases.filter { unreadable[$0] != nil }.map {
            L("\(sourceName($0)) (could not be read)")
        }
        return facts + sources
    }

    static func nothingToDo(notChecked: [String]) -> String {
        guard !notChecked.isEmpty else { return L("No device needs attention") }
        let list = notChecked.joined(separator: "; ")
        return L("No device needs attention among the checks that ran. Not checked: \(list)")
    }

    // MARK: - A summary figure and its list

    /// Shown under the filter line when a link's summary figure and the list's count differ.
    static func difference(
        _ shown: ShownFigure, listed: Int, noBinary: Int, undated: Int = 0
    ) -> String? {
        guard shown.count != listed else { return nil }
        switch shown.figure {
        case .staleMacs:
            let overview = L("The Overview counts \(shown.count) from compliance data, including Macs with no Jamf binary.")
            let list = listed == 1
                ? L("This list shows \(listed) stale Mac from the device inventory.")
                : L("This list shows \(listed) stale Macs from the device inventory.")
            let more = noBinary == 1
                ? L("\(noBinary) more is out of contact with no Jamf binary and is listed under that reason.")
                : L("\(noBinary) more are out of contact with no Jamf binary and are listed under that reason.")
            return [overview, list, more].joined(separator: " ")
        case .activeMacs where undated > 0:
            // The tile is every Mac that is not stale, so a Mac the rule cannot age counts there
            // and not here.
            let overview = L("The Overview counts \(shown.count) as active, every Mac that is not stale.")
            let list = listed == 1
                ? L("This list shows \(listed) Mac with a contact date in that time.")
                : L("This list shows \(listed) Macs with a contact date in that time.")
            let more = undated == 1
                ? L("\(undated) more has no usable contact date: none, one in the future, or no Jamf binary.")
                : L("\(undated) more have no usable contact date: none, one in the future, or no Jamf binary.")
            return [overview, list, more].joined(separator: " ")
        case .fleet:
            let fleet = [L("Fleet shows \(shown.count), counted when data was collected."),
                         L("This list shows \(listed) from the device inventory.")]
            guard noBinary > 0 else { return fleet.joined(separator: " ") }
            let more = noBinary == 1
                ? L("\(noBinary) more has no Jamf binary and is listed under that reason.")
                : L("\(noBinary) more have no Jamf binary and are listed under that reason.")
            return (fleet + [more]).joined(separator: " ")
        case .activeMacs:
            return [L("The Overview shows \(shown.count), counted when data was collected."),
                    L("This list shows \(listed) from the device inventory.")].joined(separator: " ")
        case .other:
            // Health Audit, Platform, mobile findings and others link here, not only the Overview.
            return [L("That count was \(shown.count) when data was collected."),
                    L("This list shows \(listed) from the device inventory.")].joined(separator: " ")
        }
    }
}
