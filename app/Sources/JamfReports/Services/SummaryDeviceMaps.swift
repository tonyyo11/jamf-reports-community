import Foundation

/// The daily summary's aggregate device maps (environment model P9-R3), built from the
/// snapshots the MDM summary writers already read. A map with no entries is nil, a bucket with
/// no device is left out (absent is not zero), and a device missing the field a map keys on
/// is left out of that map only.
enum SummaryDeviceMaps {

    /// The summary fields one writer sets; every one nil when nothing reports it.
    struct Fields: Sendable, Equatable {
        var osMajor: [String: Int]?
        var modelFamily: [String: Int]?
        var formFactor: [String: Int]?
        var lastSeen: LastSeenBuckets?
        var osVersion: [String: Int]?
    }

    private static let families = [
        "MacBook Air", "MacBook Pro", "MacBook", "Mac mini", "iMac", "Mac Pro", "Mac Studio",
    ].sorted { $0.count > $1.count }

    /// The marketing model's family by prefix, longest first; a model that matches none (an
    /// identifier such as `Mac14,13`) is `Other`, and no model text at all is nil, not "Other".
    static func modelFamily(_ marketingName: String?) -> String? {
        let name = marketingName?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty else { return nil }
        return families.first { name.range(of: $0, options: [.anchored, .caseInsensitive]) != nil }
            ?? "Other"
    }

    /// `"macOS 26"` from a platform word and a version; nil when the version has no major.
    static func osMajorKey(platform: String, version: String?) -> String? {
        let isDigit: (Character) -> Bool = { $0.isASCII && $0.isWholeNumber }
        let text = (version ?? "").drop { !isDigit($0) }
        let skipped = (version ?? "").prefix(upTo: text.startIndex)
        let digits = text.prefix(while: isDigit)
        // A non-ASCII digit before the first ASCII one is not a version this reads.
        guard !platform.isEmpty, !skipped.contains(where: \.isNumber), let major = Int(digits) else { return nil }
        return "\(platform) \(major)"
    }

    /// `"macOS 26.3.1"`: the version's leading run of digits and dots, spelled as
    /// `OSVersionName` spells it ("26.7.0" is "26.7"). Nil exactly when `osMajorKey` is, so a
    /// platform's versions always sum to its majors.
    static func osVersionKey(platform: String, version: String?) -> String? {
        guard osMajorKey(platform: platform, version: version) != nil else { return nil }
        let isDigit: (Character) -> Bool = { $0.isASCII && $0.isWholeNumber }
        let text = (version ?? "").drop { !isDigit($0) }
        var token = String(text.prefix { isDigit($0) || $0 == "." })
        while token.hasSuffix(".") { token.removeLast() }
        return "\(platform) \(OSVersionName.normalized(token))"
    }

    /// The `osMajorCounts` key a version key counts toward ("macOS 26.3" is "macOS 26").
    static func majorKey(ofVersionKey key: String) -> String? {
        guard let space = key.lastIndex(of: " ") else { return nil }
        return osMajorKey(platform: String(key[..<space]), version: String(key[space...]))
    }

    static func computers(
        _ records: [DeviceInventoryRecord], rule: StaleRule, judging: JudgingDate
    ) -> (
        osMajor: [String: Int], modelFamily: [String: Int], lastSeen: LastSeenBuckets.Counts?,
        osVersion: [String: Int]
    ) {
        let ages = records.compactMap { FleetDeviceStore.judged($0).staleAge(rule, judging: judging) }
        return (
            tally(records.map { osMajorKey(platform: "macOS", version: $0.osVersion) }),
            tally(records.map { modelFamily($0.marketingModel) }),
            buckets(ages.compactMap { age -> Int? in
                if case .days(let days) = age { return days }
                return nil
            }, never: ages.filter { $0 == .never }.count),
            tally(records.map { osVersionKey(platform: "macOS", version: $0.osVersion) }))
    }

    /// `listRows` holds, per item, the `mobile-devices-list` row it came from, for a row whose
    /// own sections name no model (the flat list older jamf-cli wrote); the same per-device
    /// reading the report's counts use.
    static func mobile(
        _ items: [MobileDeviceInventoryItem], listRows: [MobileDeviceListRow?] = [], now: Date
    ) -> (
        osMajor: [String: Int], formFactor: [String: Int], lastSeen: LastSeenBuckets.Counts?,
        lastSeenByPlatform: [String: LastSeenBuckets.Counts]?,
        osVersion: [String: Int]
    ) {
        let parser = DateParser()
        let forms = items.enumerated().map { index, item in
            MobileFleetService.formFactor(
                of: item, listRow: listRows.indices.contains(index) ? listRows[index] : nil)
        }
        let platforms = zip(items, forms).map {
            mobilePlatform(deviceType: $0.deviceType, form: $1)
        }
        let osKeys = zip(items, platforms).map { item, platform in
            osMajorKey(platform: platform, version: item.general?.osVersion)
        }
        let ages: [PlatformAge] = zip(items, platforms).compactMap { item, platform in
            item.general?.lastInventoryUpdateDate.flatMap(parser.parse)
                .map { (MobileSummary.platformKey(platform), wholeDays(from: $0, to: now)) }
        }
        return (
            tally(osKeys), tally(forms.map(formFactorKey)),
            buckets(ages.map(\.days), never: 0), bucketsByPlatform(ages),
            tally(zip(items, platforms).map {
                osVersionKey(platform: $1, version: $0.general?.osVersion)
            }))
    }

    static func school(
        _ devices: [SchoolFleetService.Device], now: Date
    ) -> (
        osMajor: [String: Int], computersLastSeen: LastSeenBuckets.Counts?,
        mobileLastSeen: LastSeenBuckets.Counts?,
        mobileLastSeenByPlatform: [String: LastSeenBuckets.Counts]?,
        osVersion: [String: Int]
    ) {
        func days(_ list: [SchoolFleetService.Device]) -> [Int] {
            list.compactMap { $0.lastCheckin.map { wholeDays(from: $0, to: now) } }
        }
        let macs = devices.filter { $0.platform == "macOS" }
        let others = devices.filter { !["macOS", "Unknown"].contains($0.platform) }
        let keys = devices.map {
            $0.platform == "Unknown" ? nil : osMajorKey(platform: $0.platform, version: $0.os)
        }
        let ages: [PlatformAge] = others.compactMap { device in
            device.lastCheckin.map {
                (MobileSummary.platformKey(device.platform), wholeDays(from: $0, to: now))
            }
        }
        let versionKeys = devices.map {
            $0.platform == "Unknown" ? nil : osVersionKey(platform: $0.platform, version: $0.os)
        }
        return (
            tally(keys), buckets(days(macs), never: 0), buckets(days(others), never: 0),
            bucketsByPlatform(ages), tally(versionKeys))
    }

    /// The fields a Jamf Pro summary carries, from the raw `computers` and `mobile-devices-list`
    /// snapshots; either may be absent. With `scope` on, the Macs the keys name as unmanaged and
    /// the mobile devices that report unmanaged are left out of every map.
    static func jamfPro(
        computersData: Data?, mobileData: Data?, rule: StaleRule, judging: JudgingDate,
        mobileDay: Date, scope: FleetScope = .whole, keys: UnmanagedKeys? = nil
    ) -> Fields {
        var fields = Fields()
        var os: [String: Int] = [:]
        var versions: [String: Int] = [:]
        var seen = LastSeenBuckets()
        if let all = computersData.flatMap({
            try? JSONSerialization.jsonObject(with: $0.unwrappingResults) })
            as? [[String: Any]], case let items = scope.keptComputers(all, keys: keys),
            !items.isEmpty {
            let result = computers(
                items.map {
                    DeviceInventoryService.recordFromComputer(
                        $0, source: "computers", now: judging.day)
                },
                rule: rule, judging: judging)
            os = result.osMajor
            versions = result.osVersion
            fields.modelFamily = nilIfEmpty(result.modelFamily)
            seen.computers = result.lastSeen
        }
        if let all = mobileData.map(mobileRows),
           case let rows = scope.partition(all, managed: { MobileSummary.managedFlag(of: $0.item) })
               .kept,
           !rows.isEmpty {
            let result = mobile(rows.map(\.item), listRows: rows.map(\.list), now: mobileDay)
            os.merge(result.osMajor, uniquingKeysWith: +)
            versions.merge(result.osVersion, uniquingKeysWith: +)
            fields.formFactor = nilIfEmpty(result.formFactor)
            seen.mobile = result.lastSeen
            seen.mobilePlatforms = result.lastSeenByPlatform
        }
        fields.osMajor = nilIfEmpty(os)
        fields.osVersion = nilIfEmpty(versions)
        fields.lastSeen = seen.computers == nil && seen.mobile == nil ? nil : seen
        return fields
    }

    /// The fields a School summary carries (`osMajor`, `osVersion` and `lastSeen` only).
    static func schoolFields(_ devices: [SchoolFleetService.Device], now: Date) -> Fields {
        let result = school(devices, now: now)
        let seen = LastSeenBuckets(
            computers: result.computersLastSeen, mobile: result.mobileLastSeen,
            mobilePlatforms: result.mobileLastSeenByPlatform)
        return Fields(
            osMajor: nilIfEmpty(result.osMajor),
            lastSeen: seen.computers == nil && seen.mobile == nil ? nil : seen,
            osVersion: nilIfEmpty(result.osVersion))
    }

    // MARK: - Helpers

    /// Row by row, so one malformed device does not drop the list; a bad row is skipped.
    private static func mobileRows(
        _ data: Data
    ) -> [(item: MobileDeviceInventoryItem, list: MobileDeviceListRow?)] {
        guard let objects = (try? JSONSerialization.jsonObject(with: data.unwrappingResults))
            as? [Any] else {
            return []
        }
        return objects.compactMap { object in
            guard JSONSerialization.isValidJSONObject(object),
                  let row = try? JSONSerialization.checkedData(withJSONObject: object),
                  let item = try? JSONDecoder().decode(MobileDeviceInventoryItem.self, from: row)
            else { return nil }
            return (item, try? JSONDecoder().decode(MobileDeviceListRow.self, from: row))
        }
    }

    private static func nilIfEmpty(_ map: [String: Int]) -> [String: Int]? {
        map.isEmpty ? nil : map
    }

    private static func tally(_ keys: [String?]) -> [String: Int] {
        keys.compactMap { $0 }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private typealias PlatformAge = (platform: String, days: Int)

    /// `buckets` over each platform's devices; nil when no device has a known date.
    private static func bucketsByPlatform(
        _ ages: [PlatformAge]
    ) -> [String: LastSeenBuckets.Counts]? {
        let map = Dictionary(grouping: ages, by: \.platform)
            .compactMapValues { buckets($0.map(\.days), never: 0) }
        return map.isEmpty ? nil : map
    }

    private static func wholeDays(from date: Date, to now: Date) -> Int {
        max(0, StaleRule.wholeDays(from: date, to: now))
    }

    /// Under one day is 0 whole days, under seven is 1-6; a bucket nobody is in is nil, and no
    /// bucket at all is a nil `Counts`.
    private static func buckets(_ known: [Int], never: Int) -> LastSeenBuckets.Counts? {
        func count(_ n: Int) -> Int? { n > 0 ? n : nil }
        let result = LastSeenBuckets.Counts(
            underOneDay: count(known.filter { $0 < 1 }.count),
            underSevenDays: count(known.filter { $0 >= 1 && $0 < 7 }.count),
            sevenDaysOrMore: count(known.filter { $0 >= 7 }.count),
            never: count(never))
        return result.values.isEmpty ? nil : result
    }

    /// The form factor's platform; the device's own OS type only for a device the form factor
    /// cannot place (Jamf reports iPads with `deviceType` "iOS", so it cannot come first).
    static func mobilePlatform(
        deviceType: String?, form: MobileFleetService.FormFactor
    ) -> String {
        switch form {
        case .iPad: return "iPadOS"
        case .iPhone: return "iOS"
        case .appleTV: return "tvOS"
        case .visionPro: return "visionOS"
        case .other:
            switch (deviceType ?? "").lowercased() {
            case "ios": return "iOS"
            case "ipados": return "iPadOS"
            case "tvos": return "tvOS"
            case "visionos": return "visionOS"
            default: return ""
            }
        }
    }

    private static func formFactorKey(_ form: MobileFleetService.FormFactor) -> String {
        switch form {
        case .iPad: "iPad"
        case .iPhone: "iPhone"
        case .appleTV: "Apple TV"
        case .visionPro: "Vision Pro"
        case .other: "Other"
        }
    }
}
