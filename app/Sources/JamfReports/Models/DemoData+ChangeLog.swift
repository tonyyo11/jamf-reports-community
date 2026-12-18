import Foundation

/// The demo's change log: fixed lines for real demo devices (`fleetInventory`, the demo mobile
/// devices and the demo School fleet), each consistent with the device's facts on its screens,
/// so the Timeline and the Changed filter have history without a disk. It holds a rollout, a
/// gap, a day the history build could not compare, rebuilt days, a one-day reversal, a new
/// device and a change on the newest day. The demo has no Protect or Security Cloud lines: the
/// log does not record layer presence yet.
extension DemoData {
    /// The demo's history starts here and ends on `referenceDate`'s day.
    nonisolated static var changeLogDays: [String] {
        let last = ChangeLogLine.dayString(referenceDate)
        return (0..<30).reversed().compactMap { ChangeLogDays.shift(last, by: -$0) }
    }

    private static let noCollectDays: Set<String> = ["2026-04-02", "2026-04-03", "2026-04-04"]
    private static let tooLargeDay = "2026-04-08"
    /// Days up to here were rebuilt from kept snapshots; later days were recorded at collect.
    private static let lastRebuiltDay = "2026-04-14"
    private static let rolloutDay = "2026-04-14"
    private static let staleRuleKey = RecordedStaleRule(StaleRule(days: 30)).key

    nonisolated static func changeLogProvider(school: Bool) -> ChangeLogReader.Provider {
        let lines = school ? schoolChangeLog : proChangeLog
        let byMonth = Dictionary(grouping: lines) { String($0.day.prefix(7)) }
        return ChangeLogReader.Provider(
            months: { .success(byMonth.keys.sorted(by: >)) },
            lines: { .success((byMonth[$0] ?? [], 0)) },
            keptDays: { _ in nil })
    }

    nonisolated static let proChangeLog: [ChangeLogLine] = {
        let macs = fleetInventory.devices
        var lines = dayLines(.jamfProComputer, count: macs.count)
        lines += macStories(macs)
        let phones = FleetDeviceStore.mobileDevices(
            makeDemoSnapshot(), collected: referenceDate, sites: [:]).map(\.device)
        lines += dayLines(.jamfProMobile, count: phones.count)
        lines += deviceLines(.jamfProMobile, phones, tail: "2026-04-22")
        lines += staleLines(.jamfProMobile, phones) { device, offset in
            device.lastContact.map {
                MobileSummary.isStale(
                    lastSeen: $0.date, staleDays: 30, now: moved(referenceDate, by: -offset))
            }
        }
        return lines
    }()

    nonisolated static let schoolChangeLog: [ChangeLogLine] = {
        let devices = FleetDeviceStore.schoolDevices(schoolSnapshot, locations: [:])
        var lines = dayLines(.jamfSchool, count: devices.count)
        lines += rolloutLines(.jamfSchool, devices.filter { $0.platform == .macOS })
        lines += deviceLines(.jamfSchool, devices, tail: "2026-04-22")
        lines += staleLines(.jamfSchool, devices) { device, offset in
            device.lastContact.map {
                SchoolFleetService.isStale(
                    lastCheckin: $0.date, atDays: 30, now: moved(schoolCollectedAt, by: -offset))
            }
        }
        return lines
    }()

    // MARK: - Days

    private static func moved(_ date: Date, by days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: date) ?? date
    }

    /// The days a source was compared, in order.
    private static var comparedDays: [String] {
        changeLogDays.filter { !noCollectDays.contains($0) && $0 != tooLargeDay }
    }

    private static func dayLines(_ source: DeviceSource, count: Int) -> [ChangeLogLine] {
        var prior: String?
        var lines: [ChangeLogLine] = []
        for day in changeLogDays where !noCollectDays.contains(day) {
            let by: WrittenBy = day <= lastRebuiltDay ? .build : .collect
            if day == tooLargeDay {
                lines.append(.day(DayLine(
                    d: day, s: source, st: .notCompared, why: "too_large", by: by, file: "demo")))
                continue
            }
            lines.append(.day(DayLine(
                d: day, s: source, st: prior == nil ? .baseline : .compared, by: by, file: "demo",
                prior: prior, n: count, rep: 0, joined: 0, left: 0, rekeyed: 0, large: false,
                rule: staleRuleKey)))
            prior = day
        }
        return lines
    }

    // MARK: - Macs

    private static func macStories(_ macs: [DeviceInventoryRecord]) -> [ChangeLogLine] {
        let newest = changeLogDays.last ?? ""
        var lines: [ChangeLogLine] = []
        func change(_ record: DeviceInventoryRecord?, _ day: String, _ fact: ChangeFact,
                    _ a: String, _ b: String) {
            guard let record else { return }
            lines.append(.change(ChangeLine(
                d: day, s: .jamfProComputer, k: FleetDeviceConverters.key(mac: record), f: fact,
                a: a, b: b)))
        }
        func named(_ name: String) -> DeviceInventoryRecord? { macs.first { $0.name == name } }

        // A rollout: Macs now on 15.4 that moved from 15.3.2 on one day.
        let onNewest = macs.filter {
            OSVersionName.normalized($0.osVersion) == "15.4" && ($0.daysSinceContact ?? 99) <= 10
        }.prefix(30)
        for record in onNewest { change(record, rolloutDay, .os, "15.3.2", "15.4") }

        change(named("MERIDIAN-RC-MBA"), "2026-04-16", .name, "RC-Design-MBA", "MERIDIAN-RC-MBA")
        change(named("MERIDIAN-DK-MBA"), "2026-04-12", .user, "t.nguyen", "d.kim")
        // FileVault off for one day and back: a reversal, dated in the note.
        change(named("MERIDIAN-JS-MBP"), "2026-04-09", .fileVault, FleetDevice.on, FleetDevice.off)
        change(named("MERIDIAN-JS-MBP"), "2026-04-10", .fileVault, FleetDevice.off, FleetDevice.on)
        // FileVault off since the newest collect: this device reads Not Enabled now.
        change(named("MERIDIAN-LV-MBA"), newest, .fileVault, FleetDevice.on, FleetDevice.off)

        for record in macs.suffix(40).filter({ ($0.daysSinceContact ?? 99) <= 5 }).suffix(3) {
            lines.append(.seen(SeenLine(
                d: "2026-04-20", s: .jamfProComputer, k: FleetDeviceConverters.key(mac: record))))
        }
        var stale = 0
        for record in macs.dropFirst(9) where stale < 8 {
            guard let days = record.daysSinceContact, let day = firstStale(daysSince: days)
            else { continue }
            change(record, day, .stale, "fresh", "stale")
            stale += 1
        }
        return lines
    }

    /// The day a Mac last in contact `daysSince` days before the newest day went past the 30-day
    /// rule (age 31); nil when that is before the history, or on a day with no comparison.
    private static func firstStale(daysSince: Int) -> String? {
        guard daysSince > 30, let newest = changeLogDays.last,
              let day = ChangeLogDays.shift(newest, by: 31 - daysSince),
              comparedDays.dropFirst().contains(day) else { return nil }
        return day
    }

    // MARK: - Mobile and School

    private static func deviceLines(
        _ source: DeviceSource, _ devices: [FleetDevice], tail day: String
    ) -> [ChangeLogLine] {
        devices.suffix(2).map {
            .seen(SeenLine(d: day, s: source, k: $0.key))
        }
    }

    private static func rolloutLines(
        _ source: DeviceSource, _ devices: [FleetDevice]
    ) -> [ChangeLogLine] {
        devices.filter { $0.osVersion.map(OSVersionName.normalized) == "15.4" }.prefix(25).map {
            .change(ChangeLine(
                d: rolloutDay, s: source, k: $0.key, f: .os, a: "15.3.2", b: "15.4"))
        }
    }

    /// A stale line on the first compared day each currently stale device passed the rule.
    private static func staleLines(
        _ source: DeviceSource, _ devices: [FleetDevice],
        isStale: (FleetDevice, Int) -> Bool?
    ) -> [ChangeLogLine] {
        var lines: [ChangeLogLine] = []
        let days = comparedDays
        let count = changeLogDays.count
        for device in devices where isStale(device, 0) == true {
            // The first compared day, after the baseline, on which the device was stale.
            guard let day = days.dropFirst().first(where: { day in
                let offset = count - 1 - (changeLogDays.firstIndex(of: day) ?? 0)
                return isStale(device, offset) == true
            }), isStale(device, count - 1) != true else { continue }
            lines.append(.change(ChangeLine(
                d: day, s: source, k: device.key, f: .stale, a: "fresh", b: "stale")))
            if lines.count >= 6 { break }
        }
        return lines
    }
}

private extension ChangeLogLine {
    var day: String {
        switch self {
        case .day(let line): line.d
        case .change(let line): line.d
        case .seen(let line): line.d
        }
    }
}
