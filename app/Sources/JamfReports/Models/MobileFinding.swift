import Foundation

/// The seven mobile conditions the Health Audit's "Mobile Devices" card counts (mobile spec 5):
/// the Mobile Devices screen filters to the devices behind each one, and the HTML report's
/// "Needs attention" states each from the daily summary's `MobileSummary`. Every reading goes
/// through `MobileSummary.device` and `MobileSummary.isStale`, the rules the summary counts
/// with, so a card, a filter and a sentence cannot disagree. A device that does not report the
/// field a rule judges is not counted either way (`isAffected` is nil).
enum MobileFinding: String, CaseIterable, Sendable, Identifiable {
    case jailbreak, unmanaged, passcode, dataProtection, osBehind, updateErrors, stale

    var id: String { rawValue }

    /// The Health Audit category all seven share.
    /// English: it is matched, and sent to the audit insight; views show it with `LShown`.
    static var category: String { LK("Mobile devices") }

    /// What the rules judge devices against.
    struct Context: Sendable, Equatable {
        /// Each mobile feed's newest release per major (`SOFAFeedService.mobileLatestByMajor`);
        /// a device whose feed is missing is not judged for `osBehind`.
        var latestByFeed: [String: [Int: String]] = [:]
        var staleDays: Int
        var now: Date
        /// The devices in the update scan's non-computer error rows; nil when no scan has
        /// run, which leaves `updateErrors` unjudged.
        var updateErrors: UpdateErrors?
    }

    // MARK: - Wording

    func name(staleDays: Int) -> String {
        switch self {
        case .jailbreak: L("Jailbreak detected")
        case .unmanaged: L("Not managed")
        case .passcode: L("Passcode not compliant")
        case .dataProtection: L("Data protection off")
        case .osBehind: L("OS behind the current release")
        case .updateErrors: L("Software update errors")
        case .stale: L("No inventory update in more than \(staleDays) days")
        }
    }

    /// The filter chip's and menu's label.
    var filterLabel: String {
        switch self {
        case .jailbreak: L("Jailbreak detected")
        case .unmanaged: L("Not managed")
        case .passcode: L("Passcode not compliant")
        case .dataProtection: L("Data protection off")
        case .osBehind: L("OS behind")
        case .updateErrors: L("Update errors")
        case .stale: L("Stale inventory")
        }
    }

    /// The Health Audit severity word: high, medium and low in the spec.
    var severity: String {
        switch self {
        case .jailbreak: "CRITICAL"
        case .stale: "INFO"
        default: "WARNING"
        }
    }

    func recommendation(staleDays: Int) -> String {
        switch self {
        case .jailbreak:
            L("A jailbroken device can bypass the protections MDM relies on. Take it out of use, investigate it, and re-enroll it only after it is restored.")
        case .unmanaged:
            L("Jamf Pro lists these devices as unmanaged: no profile or restriction is enforced on them. Re-enroll them, or retire the records.")
        case .passcode:
            L("These devices do not meet the passcode requirement. Check that a passcode configuration profile is scoped to them.")
        case .dataProtection:
            L("Data protection is off on these devices, usually because no passcode is set. Require a passcode with a configuration profile.")
        case .osBehind:
            L("These devices run an older OS than the newest release of their major version. Push the update, or check that nothing defers it.")
        case .updateErrors:
            L("The software update scan found errors on these devices. Open OS Updates for the products and status, and check that the device can reach Apple.")
        case .stale:
            L("These devices have not submitted inventory for more than \(staleDays) days (last inventory update). Check that they are on, enrolled and reach Jamf Pro.")
        }
    }

    /// The HTML report's "Needs attention" line for `count` devices (above zero).
    func sentence(count: Int, staleDays: Int) -> String {
        let one = count == 1
        let devices = one ? L("1 mobile device") : L("\(count) mobile devices")
        switch self {
        case .jailbreak: return (one ? L("\(devices) has a jailbreak detected.") : L("\(devices) have a jailbreak detected."))
        case .unmanaged: return (one ? L("\(devices) is not managed.") : L("\(devices) are not managed."))
        case .passcode:
            return (one ? L("\(devices) does not meet the passcode requirement.") : L("\(devices) do not meet the passcode requirement."))
        case .dataProtection: return (one ? L("\(devices) has data protection off.") : L("\(devices) have data protection off."))
        case .osBehind:
            return (one ? L("\(devices) is behind the current release of its OS.") : L("\(devices) are behind the current release of their OS."))
        case .updateErrors:
            return (one ? L("\(devices) has software update errors.") : L("\(devices) have software update errors."))
        case .stale:
            return (one ? L("\(devices) has not updated inventory for more than \(staleDays) days.") : L("\(devices) have not updated inventory for more than \(staleDays) days."))
        }
    }

    /// "3 fewer than on 2026-10-18", for the card's change against the previous summary.
    /// With no `date` it reads "3 fewer": the Overview's rows sit under a caption that names
    /// both days.
    static func changeText(current: Int, previous: Int, since date: String?) -> String {
        let difference = current - previous, size = abs(difference)
        guard let date else {
            if difference == 0 { return L("No change") }
            return difference < 0 ? L("\(size) fewer") : L("\(size) more")
        }
        if difference == 0 { return L("No change since \(date)") }
        return (difference < 0 ? L("\(size) fewer than on \(date)") : L("\(size) more than on \(date)"))
    }

    /// "84% → 81%", for a share against the previous summary; the same printed share is no
    /// change.
    static func shareChangeText(
        current: Double, previous: Double, format: PercentFormat
    ) -> String {
        let (was, now) = (format.text(previous), format.text(current))
        return was == now ? L("No change") : "\(was) → \(now)"
    }

    // MARK: - The rule

    /// True when `device` shows the condition, false when it reports the field and does not,
    /// nil when it does not report the field (or, for `osBehind`, runs a major the feed does
    /// not track; for `updateErrors`, when no scan has run). `serial` and `name` identify the
    /// device in the update scan.
    func isAffected(
        _ device: MobileSummary.Device, serial: String?, name: String?, context: Context
    ) -> Bool? {
        switch self {
        case .jailbreak: return device.jailbroken
        case .unmanaged: return device.managed == nil ? nil : device.isUnmanaged
        case .passcode: return device.passcodeCompliant.map { !$0 }
        case .dataProtection: return device.dataProtected.map { !$0 }
        case .osBehind:
            return device.os
                .flatMap {
                    SOFAFeedService.isCurrent($0.version, feed: $0.feed, in: context.latestByFeed)
                }
                .map { !$0 }
        case .updateErrors:
            return context.updateErrors.map { $0.contains(serial: serial, name: name) }
        case .stale:
            return device.lastSeen.map {
                MobileSummary.isStale(
                    lastSeen: $0, staleDays: context.staleDays, now: context.now)
            }
        }
    }

    /// The finding's count in a daily summary; nil when the summary does not carry it.
    func count(in summary: MobileSummary) -> Int? {
        switch self {
        case .jailbreak: summary.jailbroken
        case .unmanaged: summary.unmanaged
        case .passcode: summary.passcode.map { $0.of - $0.met }
        case .dataProtection: summary.dataProtection.map { $0.of - $0.met }
        case .osBehind: summary.osCurrent.map { $0.of - $0.met }
        case .updateErrors: summary.updateErrors
        case .stale: summary.stale
        }
    }

    // MARK: - Update scan rows

    /// The devices the update scan lists with errors, other than computers. A row names its
    /// device by serial; a row with no serial falls back to the name, and only such a row is
    /// matched by name, so a name two devices share does not pull in a row that has a serial.
    struct UpdateErrors: Sendable, Equatable {
        private(set) var serials: Set<String> = []
        private(set) var namesWithoutSerial: Set<String> = []

        /// Devices with errors; one with errors for two products counts once.
        var count: Int { serials.count + namesWithoutSerial.count }

        init(rows: [(serial: String?, name: String?)]) {
            for row in rows {
                if let serial = Self.key(row.serial) {
                    serials.insert(serial)
                } else if let name = Self.key(row.name) {
                    namesWithoutSerial.insert(name)
                }
            }
        }

        /// True when a row names the device by its serial, or, for a row with no serial, by
        /// its name. A device with no serial can match only by name.
        func contains(serial: String?, name: String?) -> Bool {
            if let serial = Self.key(serial), serials.contains(serial) { return true }
            if let name = Self.key(name), namesWithoutSerial.contains(name) { return true }
            return false
        }

        private static func key(_ text: String?) -> String? {
            MobileFleetService.firstNonBlank(text)?.uppercased()
        }
    }

    /// The scan's mobile error devices; nil when the data is not a `--scan-failures`
    /// snapshot (a summary-only snapshot's empty list says nothing).
    static func updateErrors(in scanData: Data) -> UpdateErrors? {
        guard let scan = try? JSONDecoder().decode([UpdateFailuresReport].self, from: scanData)
            .first else { return nil }
        return UpdateErrors(rows: scan.errorDevices
            .filter { $0.deviceType.uppercased() != "COMPUTER" }
            .map { (serial: $0.serial, name: $0.name) })
    }

    // MARK: - Navigation

    /// The devices behind the finding in the device list, carrying the count shown. Jamf
    /// School devices are every device of a School workspace, so no platform is set there.
    func query(shown count: Int, isSchool: Bool = false) -> DeviceQuery {
        DeviceQuery(
            platforms: isSchool ? [] : DevicePlatform.mobile,
            predicates: [.reason(AttentionReason(mobile: self) ?? .stale)],
            shown: ShownFigure(count: count, figure: .other))
    }

    /// The `.navigateToTab` userInfo key that carries a filter's raw value.
    static let userInfoKey = "mobileFilter"

    /// The post that opens Mobile Devices with this filter applied.
    func navigationUserInfo() -> [String: String] {
        ["tab": Tab.mobileFleet.rawValue, Self.userInfoKey: rawValue]
    }

    /// The filter a navigation asks Mobile Devices to open with: only a post to that tab
    /// carries one, so a request meant for another tab cannot wait for a later visit.
    static func pending(from userInfo: [AnyHashable: Any]?, destination: Tab) -> String? {
        guard destination == .mobileFleet else { return nil }
        return userInfo?[userInfoKey] as? String
    }
}
