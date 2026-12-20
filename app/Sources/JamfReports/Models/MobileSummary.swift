import Foundation

/// The day's mobile-device figures, `DailySummary.mobile` (mobile spec 4.2): every device that
/// is not a Mac, counted apart from the Mac fields. A share is `{met, of}` over the devices that
/// report the field, and a pair or count no device reports is absent, never 0.
struct MobileSummary: Codable, Sendable, Equatable {
    struct Share: Codable, Sendable, Equatable {
        let met: Int
        let of: Int

        /// `met / of` on 0-100; nil when no device reports the field.
        var pct: Double? { of > 0 ? Double(met) / Double(of) * 100 : nil }

        /// Under half of at least 5 (`of < 5` is too few to judge). Written `met < of - met`, not
        /// `met * 2 < of`, so no `met` up to `of` can overflow.
        var isLowMatch: Bool { of >= 5 && met < of - met }
    }

    var managed: Int
    var unmanaged: Int
    var supervised: Share?
    var passcode: Share?
    var dataProtection: Share?
    var activationLock: Share?
    var osCurrent: Share?
    /// Which definition `osCurrent` was judged by; absent on a file written before 2.13, which
    /// judged iOS and iPadOS only. Two shares compare only on equal bases.
    var osCurrentBasis: String?
    var stale: Int?
    /// The `stale_device_days` `stale` was counted at, and the devices by days since last seen,
    /// so a changed threshold recounts the day; absent before 2.13.
    var staleDays: Int?
    var staleAges: StaleAgeCounts?
    var jailbroken: Int?
    var updateErrors: Int?
    /// The devices these figures were counted over; absent before 2.13.
    var devices: Int?
    /// The same figures for each platform's devices (`platformKey`), from the same `build`
    /// over that platform's part of the list; absent before 2.13, and on a platform entry.
    /// A platform with no device has no entry. `updateErrors` is the pool's only: the scan
    /// names devices by serial, not by platform.
    var platforms: [String: MobileSummary]?

    /// Each device against its own platform feed (iOS, tvOS, visionOS), 2.13.
    static let perPlatformFeedBasis = "per-platform-feed"

    /// The `platforms` key for a platform word ("iOS", "iPadOS", "tvOS", "visionOS"); a device
    /// nothing places is "Other", so the platforms always add up to the pool.
    static func platformKey(_ word: String?) -> String {
        guard let word, !word.isEmpty else { return "Other" }
        return word
    }

    /// One device as the summary reads it. nil is "not reported"; School fills only the
    /// fields its rows carry.
    struct Device: Sendable {
        var managed: Bool?
        var supervised: Bool?
        var passcodeCompliant: Bool?
        var dataProtected: Bool?
        var activationLock: Bool?
        var jailbroken: Bool?
        /// The OS version and the SOFA feed that judges it; nil when neither is known.
        var os: OSReading?
        var lastSeen: Date?
        /// The platform word (`platformKey`); nil when nothing places the device.
        var platform: String?

        /// Jamf Pro lists the device as unmanaged; an unknown management state is not.
        var isUnmanaged: Bool { managed == false }
    }

    /// A device last seen MORE than `staleDays` whole days before `now`: the one stale rule for
    /// the summary, the Health Audit and the Mobile Devices filter.
    static func isStale(lastSeen: Date, staleDays: Int, now: Date) -> Bool {
        max(0, StaleRule.wholeDays(from: lastSeen, to: now)) > staleDays
    }

    /// A device's OS version with the mobile feed slug that judges it ("ios", "tvos",
    /// "visionos", `SOFAFeedService.mobileFeeds`).
    struct OSReading: Sendable, Equatable {
        let feed: String
        let version: String
    }

    /// The figures for `devices`, nil when there are none. `latestByFeed` is
    /// `SOFAFeedService.mobileLatestByMajor`; a device whose feed is not cached, or does not list
    /// its major, is left out of `osCurrent`. A device is stale when `lastSeen` is MORE than
    /// `staleDays` whole days before `now`.
    static func build(
        _ devices: [Device], latestByFeed: [String: [Int: String]], staleDays: Int, now: Date,
        updateErrors: Int? = nil
    ) -> MobileSummary? {
        guard var pool = figures(
            devices, latestByFeed: latestByFeed, staleDays: staleDays, now: now,
            updateErrors: updateErrors) else { return nil }
        pool.platforms = Dictionary(grouping: devices) { platformKey($0.platform) }
            .compactMapValues {
                figures($0, latestByFeed: latestByFeed, staleDays: staleDays, now: now)
            }
        return pool
    }

    private static func figures(
        _ devices: [Device], latestByFeed: [String: [Int: String]], staleDays: Int, now: Date,
        updateErrors: Int? = nil
    ) -> MobileSummary? {
        guard !devices.isEmpty else { return nil }
        func share(_ values: [Bool?]) -> Share? {
            let reported = values.compactMap { $0 }
            guard !reported.isEmpty else { return nil }
            return Share(met: reported.filter { $0 }.count, of: reported.count)
        }
        func count(_ values: [Bool?]) -> Int? { share(values)?.met }
        let seen = devices.compactMap(\.lastSeen)
        let current = devices.compactMap(\.os).map {
            SOFAFeedService.isCurrent($0.version, feed: $0.feed, in: latestByFeed)
        }
        let osShare = share(current)
        return MobileSummary(
            managed: devices.filter { $0.managed == true }.count,
            unmanaged: devices.filter(\.isUnmanaged).count,
            supervised: share(devices.filter { $0.managed == true }.map(\.supervised)),
            passcode: share(devices.map(\.passcodeCompliant)),
            dataProtection: share(devices.map(\.dataProtected)),
            activationLock: share(devices.map(\.activationLock)),
            osCurrent: osShare,
            osCurrentBasis: osShare == nil ? nil : perPlatformFeedBasis,
            stale: seen.isEmpty ? nil : seen.filter {
                isStale(lastSeen: $0, staleDays: staleDays, now: now)
            }.count,
            staleDays: seen.isEmpty ? nil : staleDays,
            staleAges: seen.isEmpty ? nil : StaleAgeCounts(lastSeen: seen, now: now),
            jailbroken: count(devices.map(\.jailbroken)),
            updateErrors: updateErrors,
            devices: devices.count)
    }

    /// A jailbreak status other than "none" (`MobileFleetService.jailbreakStatus`): the one test
    /// the summary, the findings and the Mobile Devices tiles share.
    static func isJailbroken(status: String) -> Bool {
        !status.localizedCaseInsensitiveContains("none")
    }

    /// A row's managed flag; nil is not reported. The one reader: the summary, the scope's
    /// partition and the Devices list's reading all call it.
    static func managedFlag(of item: MobileDeviceInventoryItem) -> Bool? { item.general?.managed }

    /// The Jamf Pro reading of one `mobile-devices-list` row (`MobileFleetService` accessors).
    /// The form factor picks the feed: an Apple TV is judged against tvOS, a Vision Pro against
    /// visionOS, and a device nothing places against iOS, as before tvOS and visionOS counted.
    /// `listRow` is the list row with the item's id, for an inventory row that names no model.
    static func device(
        _ item: MobileDeviceInventoryItem, listRow: MobileDeviceListRow? = nil
    ) -> Device {
        let form = MobileFleetService.formFactor(of: item, listRow: listRow)
        let platform = SummaryDeviceMaps.mobilePlatform(deviceType: item.deviceType, form: form)
        let feed = SOFAFeedService.mobileFeed(platform: platform) ?? "ios"
        return Device(
            managed: managedFlag(of: item),
            supervised: item.general?.supervised,
            passcodeCompliant: MobileFleetService.passcodeCompliant(of: item),
            dataProtected: MobileFleetService.dataProtected(of: item),
            activationLock: MobileFleetService.activationLockEnabled(of: item),
            jailbroken: MobileFleetService.jailbreakStatus(of: item)
                .map { isJailbroken(status: $0) },
            os: MobileFleetService.firstNonBlank(item.general?.osVersion)
                .map { OSReading(feed: feed, version: $0) },
            lastSeen: item.general?.lastInventoryUpdateDate.flatMap(DateParser().parse),
            platform: platform)
    }

    /// The Jamf School reading of one device: its rows carry no passcode, data protection,
    /// Activation Lock or jailbreak field, and staleness is by last check-in. The platform word
    /// in `os` picks the feed (no School Apple TV or Vision Pro row has been captured yet).
    static func device(_ school: SchoolFleetService.Device) -> Device {
        let feed = SOFAFeedService.mobileFeed(platform: school.platform)
        let version = school.os.drop { !$0.isNumber }
        return Device(
            managed: school.isManaged, supervised: school.isSupervised,
            os: feed.flatMap {
                version.isEmpty ? nil : OSReading(feed: $0, version: String(version))
            },
            lastSeen: school.lastCheckin, platform: school.platform)
    }

    /// The figures from the bytes of a `mobile-devices-list` snapshot, nil when it does not
    /// decode or no row has a GENERAL or SECURITY section (a row without either, such as an
    /// "Unknown" record or the flat list older jamf-cli wrote, says nothing a figure counts).
    static func fromMobileDevicesList(
        _ data: Data, latestByFeed: [String: [Int: String]], staleDays: Int, now: Date,
        updateErrors: Int? = nil
    ) -> MobileSummary? {
        guard let rows = try? JSONDecoder().decode(
            [MobileDeviceInventoryItem].self, from: data.nullAsEmptyList)
        else { return nil }
        return fromInventory(
            rows, latestByFeed: latestByFeed, staleDays: staleDays, now: now,
            updateErrors: updateErrors)
    }

    /// The same figures from rows a caller has already decoded, and partitioned by scope when
    /// the setting asks (`build` stays scope-free: School shares it).
    static func fromInventory(
        _ rows: [MobileDeviceInventoryItem], latestByFeed: [String: [Int: String]],
        staleDays: Int, now: Date, updateErrors: Int? = nil
    ) -> MobileSummary? {
        let devices = rows.filter(MobileFleetService.reportsPosture).map { device($0) }
        return build(
            devices, latestByFeed: latestByFeed, staleDays: staleDays, now: now,
            updateErrors: updateErrors)
    }

    /// This day's figures with each one it lacks taken from `older`, the same day's earlier
    /// summary; the device counts and the platforms are this run's, each platform filled from
    /// the older same platform, so the platforms keep adding up to the pool.
    func filling(from older: MobileSummary?) -> MobileSummary {
        guard let older else { return self }
        var merged = self
        merged.platforms = platforms.map { current in
            Dictionary(uniqueKeysWithValues: current.map {
                ($0.key, $0.value.filling(from: older.platforms?[$0.key]))
            })
        }
        merged.supervised = supervised ?? older.supervised
        merged.passcode = passcode ?? older.passcode
        merged.dataProtection = dataProtection ?? older.dataProtection
        merged.activationLock = activationLock ?? older.activationLock
        if osCurrent == nil {
            merged.osCurrent = older.osCurrent
            merged.osCurrentBasis = older.osCurrentBasis
        }
        if stale == nil {
            merged.stale = older.stale
            merged.staleDays = older.staleDays
            merged.staleAges = older.staleAges
        }
        merged.jailbroken = jailbroken ?? older.jailbroken
        merged.updateErrors = updateErrors ?? older.updateErrors
        return merged
    }

    /// This day's stale counts at `threshold` days, the pool's and each platform's, read
    /// from their `staleAges`; nil when the pool has none or cannot answer.
    func recountingStale(atDays threshold: Int) -> MobileSummary? {
        guard let recordedStale = stale, staleDays != threshold,
              let count = staleAges?.count(atDays: threshold) else { return nil }
        // Ages that do not give back the recorded count are damaged, not a smaller fleet.
        if let recorded = staleDays, staleAges?.count(atDays: recorded) != recordedStale {
            return nil
        }
        var resolved = self
        resolved.stale = count
        resolved.staleDays = threshold
        resolved.platforms = platforms?.mapValues { $0.recountingStale(atDays: threshold) ?? $0 }
        return resolved
    }

    var counts: [Int] {
        let own = [managed, unmanaged]
            + [stale, jailbroken, updateErrors, devices].compactMap { $0 }
            + shares.flatMap { [$0.met, $0.of] } + (staleAges?.counts ?? [])
        return own + (platforms?.values.flatMap(\.counts) ?? [])
    }

    /// Every pair has `0 <= met <= of`, the platforms' too.
    var sharesAreConsistent: Bool {
        shares.allSatisfy { 0 <= $0.met && $0.met <= $0.of }
            && (platforms?.values.allSatisfy(\.sharesAreConsistent) ?? true)
    }

    private var shares: [Share] {
        [supervised, passcode, dataProtection, activationLock, osCurrent].compactMap { $0 }
    }
}

extension MobileSummary {
    /// The share of devices reporting a last-seen date that are stale, as a percent; nil when
    /// `stale` or `staleAges` is absent or no device reports a date.
    var staleShare: Double? { StaleAgeCounts.share(stale: stale, of: staleAges?.total) }

    /// Whether both days' `osCurrent` shares were judged by one definition; a day with no share
    /// has nothing to compare, so it does not differ.
    static func osCurrentComparable(_ a: MobileSummary?, _ b: MobileSummary?) -> Bool {
        guard a?.osCurrent != nil, b?.osCurrent != nil else { return true }
        return a?.osCurrentBasis == b?.osCurrentBasis
    }
}
