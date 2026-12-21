import Foundation

/// The wording of a device's Timeline (change log spec section 9), apart from the view so each
/// sentence tests on its own. Names and OS versions show as stored; every sentence is one whole
/// localized string.
enum TimelineText {
    /// How many changes the Timeline draws before "Show all".
    static let lineCap = 60

    static func day(_ day: String) -> String {
        guard let date = ChangeLogDays.localDate(day) else { return day }
        return date.formatted(.dateTime.day().month(.wide))
    }

    static func shortDay(_ day: String) -> String {
        guard let date = ChangeLogDays.localDate(day) else { return day }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func heading(_ day: TimelineDay) -> String {
        let name = Self.day(day.day)
        switch (day.rebuilt, day.provisional) {
        case (true, _): return L("\(name) · rebuilt")
        case (false, true): return L("\(name) · seen in one collect so far")
        case (false, false): return name
        }
    }

    // MARK: - Header

    static func historyFrom(_ result: TimelineResult) -> String {
        guard let first = result.historyFrom else {
            return L("No history yet. It starts after the next collect.")
        }
        guard let before = result.rebuiltBefore else { return L("History from \(day(first))") }
        return L("History from \(day(first)) · days before \(day(before)) rebuilt from kept snapshots")
    }

    /// `scheduled` is nil while the schedule list cannot be read: the line then says nothing
    /// about a schedule.
    static func building(_ progress: BuildProgress, scheduled: Bool?) -> String {
        switch scheduled {
        case true?:
            L("Building history from kept snapshots: \(progress.done) of \(progress.total) days done. Earlier days appear after later scheduled runs.")
        case false?:
            L("Earlier days appear once this workspace runs on a schedule.")
        case nil:
            L("Building history from kept snapshots: \(progress.done) of \(progress.total) days done.")
        }
    }

    static func unreadMonth(_ month: String) -> String {
        let name = ChangeLogDays.localDate(month + "-01")
            .map { $0.formatted(.dateTime.month(.wide).year()) } ?? month
        return L("History for \(name) could not be read.")
    }

    // MARK: - Lines

    /// One change in words. `platform` names the OS ("macOS", "iOS"); stored values that are
    /// fixed English words (`on`, `off`, `stale`) are mapped here, names and versions are not.
    static func change(_ fact: ChangeFact, a: String, b: String, platform: String) -> String {
        let on = b == FleetDevice.on
        switch fact {
        case .seen: return L("First recorded")
        case .name: return L("Renamed from \"\(a)\" to \"\(b)\"")
        case .os: return L("\(platform) \(a) → \(b)")
        case .user: return L("User changed from \"\(a)\" to \"\(b)\"")
        case .department: return L("Department changed from \"\(a)\" to \"\(b)\"")
        case .building: return L("Building changed from \"\(a)\" to \"\(b)\"")
        case .site: return L("Site changed from \"\(a)\" to \"\(b)\"")
        case .location: return L("Location changed from \"\(a)\" to \"\(b)\"")
        case .managed: return on ? L("Now managed") : L("No longer managed")
        case .supervised: return on ? L("Now supervised") : L("No longer supervised")
        case .fileVault: return on ? L("FileVault turned on") : ChangeKind.fileVaultOff.label
        case .stale: return b == "stale" ? ChangeKind.becameStale.label : ChangeKind.noLongerStale.label
        case .sip, .firewall, .gatekeeper, .bootstrapToken, .passcode, .dataProtection,
             .activationLock, .jailbreak:
            let title = deviceFact(fact)?.title ?? fact.rawValue
            return on ? L("\(title) turned on") : L("\(title) turned off")
        }
    }

    static func deviceFact(_ fact: ChangeFact) -> DeviceFact? { DeviceFact(rawValue: fact.rawValue) }

    /// "one of 461 Macs that day"; devices other than Macs say "devices".
    static func rollout(_ count: Int, source: DeviceSource) -> String {
        source == .jamfProComputer ? L("one of \(count) Macs that day") : L("one of \(count) devices that day")
    }

    /// The rule a stale line was judged under, only when it is not today's: Macs name the basis,
    /// mobile and School devices the days alone (their check uses `days` only).
    static func ruleLabel(_ key: String?, today: StaleRule, source: DeviceSource) -> String? {
        guard let key, let recorded = RecordedStaleRule(key: key), let rule = recorded.rule,
              rule != today else { return nil }
        let one = rule.days == 1
        if source == .jamfProComputer {
            return one ? L("rule then: \(rule.days) day since \(rule.basisPhrase)")
                : L("rule then: \(rule.days) days since \(rule.basisPhrase)")
        }
        return one ? L("rule then: \(rule.days) day") : L("rule then: \(rule.days) days")
    }

    static func noCollect(from: String, to: String) -> String {
        from == to ? L("No collect on \(day(to))")
            : L("No collect from \(day(from)) to \(day(to))")
    }

    static func notCompared(why: String) -> String {
        switch why {
        case "too_large": L("Not compared: the snapshot was over the read limit")
        case "identifiersDiffer": L("Not compared: device identifiers differed between the days")
        case "noCompliance": L("Not compared: there was no compliance file for the day")
        case "legacyLayout": L("Not compared: the snapshot uses an older layout")
        case "lightList": L("Not compared: only the short device list was collected")
        default: L("Not compared: the snapshot could not be read")
        }
    }

    /// "FileVault changed and changed back the next day on 3 Dec, 9 Dec and 14 Dec; ..."
    static func reversalNote(_ fact: ChangeFact, days: [String]) -> String {
        let title = deviceFact(fact)?.title ?? factTitle(fact)
        let list = Localization.joined(days.sorted().map(shortDay))
        return L("\(title) changed and changed back the next day on \(list); this may be the server reporting two ways.")
    }

    static func factTitle(_ fact: ChangeFact) -> String {
        switch fact {
        case .name: L("Name")
        case .os: L("OS version")
        case .user: L("User")
        case .department: L("Department")
        case .building: L("Building")
        case .site: L("Site")
        case .location: L("Location")
        case .stale: L("Stale")
        case .seen: L("First recorded")
        default: deviceFact(fact)?.title ?? fact.rawValue
        }
    }

    /// The value a fact has on "Now", as the log stores it; nil when the device has none or the
    /// fact is not one "Now" shows.
    static func nowValue(_ fact: ChangeFact, of device: FleetDevice) -> String? {
        switch fact {
        case .name: return device.name
        case .os: return device.osVersion.map(OSVersionName.normalized)
        case .user: return device.user
        case .department: return device.groups.department
        case .building: return device.groups.building
        case .site: return device.groups.site
        case .location: return device.groups.location
        default: return deviceFact(fact).flatMap { device.readings[$0]?.value }
        }
    }

    /// One line per fact whose "Now" value differs from the newest value the Timeline holds.
    static func nowDiffers(_ latest: [ChangeFact: String], device: FleetDevice) -> [String] {
        latest.compactMap { fact, logged -> (ChangeFact, String)? in
            guard fact != .stale, let now = nowValue(fact, of: device), now != logged
            else { return nil }
            return (fact, now)
        }.sorted { $0.0.rawValue < $1.0.rawValue }.map { fact, now in
            let shown = now == FleetDevice.on ? L("on") : now == FleetDevice.off ? L("off") : now
            return L("\(factTitle(fact)) reads \(shown) now; the change was not recorded because a collect in between did not report it.")
        }
    }

    static func showAll(_ total: Int) -> String {
        total == 1 ? L("Show all \(total) change") : L("Show all \(total) changes")
    }

    /// The spoken label of a day's group.
    static func accessibility(_ day: TimelineDay) -> String { heading(day) }
}
