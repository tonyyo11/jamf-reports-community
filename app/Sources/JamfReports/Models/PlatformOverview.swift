import Foundation

/// The cross-platform overview: one section per platform the newest daily summary's
/// `osMajorCounts` names ("macOS 26" is platform macOS, major 26), with the share of each major
/// over the last weeks. Every figure comes from the summaries; one a summary lacks is nil (left
/// out), never 0. Shares are of the devices reporting an OS version, the map's own total. Keys
/// are data: nothing here is localized, and "Other" is the view's word to translate.
struct PlatformOverview: Equatable, Sendable {
    struct Platform: Equatable, Sendable {
        struct Version: Equatable, Sendable {
            /// A map key, or `PlatformOverview.otherKey` for the pooled bar.
            let key: String
            let count: Int
            let percent: Double
            /// The pooled bar only: its newest major ("macOS 11"), shown as "macOS 11 or older".
            var orOlder: String? = nil
        }
        struct Point: Equatable, Sendable {
            let date: Date
            let percent: Double
        }
        struct Series: Equatable, Sendable {
            /// A map key, or `PlatformOverview.otherKey` for the pooled older majors.
            let key: String
            let points: [Point]
        }

        let name: String
        /// Devices reporting a version on the newest day.
        let devices: Int
        /// The newest day's majors, newest first; the majors "Other" pools in the adoption chart
        /// are one last bar, its count and share the sum of theirs.
        let versions: [Version]
        /// The newest `drawnMajors` majors seen in the window, then "Other" when more were.
        let adoption: [Series]
        /// Majors seen in the window, and how many of them "Other" holds (0 when none).
        let versionsSeen: Int
        let versionsPooled: Int
        /// macOS only: `modelFamilyCounts` families ("Other" not counted), `osCurrentPct` and
        /// `actionItemsP0`, each nil when the summary lacks it.
        let modelFamilies: Int?
        let onCurrentRelease: Double?
        let securityGaps: Int?

        var isMac: Bool { name == PlatformOverview.macPlatform }
    }

    let platforms: [Platform]
    /// Platforms past `ManagementHealth.maxShownValues` that the map names and no card shows;
    /// the map is peer-writable.
    var platformsOmitted = 0
    /// Every non-Mac device together (`MobileSummary`); OS current judges each device against
    /// its own platform's SOFA feed.
    let mobileOSCurrent: MobileSummary.Share?
    let mobileJailbroken: Int?

    static let otherKey = "Other"
    static let macPlatform = "macOS"
    static let drawnMajors = 4
    static let windowWeeks = 12

    static let empty = PlatformOverview(platforms: [], mobileOSCurrent: nil, mobileJailbroken: nil)

    var isEmpty: Bool { platforms.isEmpty }

    /// What the section draws for a chosen platform: its card alone, or none and the platform
    /// named when no card exists for it (no device reports a version, or it fell past the cap).
    struct Showing: Equatable, Sendable {
        let overview: PlatformOverview
        let unlisted: DevicePlatform?
    }

    /// No choice returns the overview as it is. A choice keeps the card of that platform, with
    /// the all-mobile figures dropped: beside a one-platform card they would read as its own.
    func showing(_ choice: DevicePlatform?) -> Showing {
        guard let choice else { return Showing(overview: self, unlisted: nil) }
        let cards = platforms.filter { DevicePlatform(word: $0.name) == choice }
        guard !cards.isEmpty else { return Showing(overview: .empty, unlisted: choice) }
        return Showing(
            overview: PlatformOverview(
                platforms: cards, mobileOSCurrent: nil, mobileJailbroken: nil),
            unlisted: nil)
    }

    /// `"macOS 26"` as platform and major; nil when the last word is not a whole number.
    static func parts(_ key: String) -> (platform: String, major: Int)? {
        let words = key.split(separator: " ")
        guard words.count > 1, let last = words.last, last.allSatisfy(\.isNumber),
              let major = Int(last) else { return nil }
        return (words.dropLast().joined(separator: " "), major)
    }

    static func build(_ summaries: [DailySummary], weeks: Int = windowWeeks) -> PlatformOverview {
        let days = summaries.filter { $0.parsedDate != .distantPast }
            .sorted { $0.parsedDate < $1.parsedDate }
        guard let newest = days.last, let current = newest.osMajorCounts.map(byPlatform),
              !current.isEmpty else { return .empty }
        let start = Calendar(identifier: .gregorian)
            .date(byAdding: .weekOfYear, value: -weeks, to: newest.parsedDate) ?? newest.parsedDate
        let window = days.filter { $0.parsedDate >= start }
            .compactMap { day in day.osMajorCounts.map { (day.parsedDate, byPlatform($0)) } }

        func devices(_ name: String) -> Int { current[name]?.values.reduce(0, +) ?? 0 }
        // The most devices first, so an iPad fleet does not open on its two Macs and the card
        // cap drops the smallest platforms; macOS wins a tie.
        let names = current.keys.sorted {
            if devices($0) != devices($1) { return devices($0) > devices($1) }
            if ($0 == macPlatform) != ($1 == macPlatform) { return $0 == macPlatform }
            return $0 < $1
        }
        let platforms = names.prefix(ManagementHealth.maxShownValues).compactMap { name -> Platform? in
            guard let today = current[name] else { return nil }
            let total = today.values.reduce(0, +)
            let isMac = name == macPlatform
            return Platform(
                name: name, devices: total,
                versions: today.sorted { $0.key > $1.key }.map {
                    .init(key: "\(name) \($0.key)", count: $0.value,
                          percent: Double($0.value) / Double(total) * 100)
                },
                adoption: [], versionsSeen: 0, versionsPooled: 0,
                modelFamilies: isMac ? newest.modelFamilyCounts.flatMap {
                    let families = $0.filter {
                        $0.key != otherKey && SummaryJSONParser.isDeviceCount($0.value)
                    }.count
                    return families > 0 ? families : nil
                } : nil,
                onCurrentRelease: isMac ? newest.osCurrentPct.flatMap {
                    (0...100).contains($0) ? $0 : nil
                } : nil,
                securityGaps: isMac ? newest.actionItemsP0.flatMap {
                    (0...SummaryJSONParser.maxSummaryNumber).contains($0) ? $0 : nil
                } : nil
            ).withAdoption(window.map { ($0.0, $0.1[name]) })
        }
        let hasMobile = names.contains { $0 != macPlatform }
        return PlatformOverview(
            platforms: platforms,
            platformsOmitted: max(0, names.count - ManagementHealth.maxShownValues),
            mobileOSCurrent: hasMobile ? newest.mobile?.osCurrent : nil,
            mobileJailbroken: hasMobile ? newest.mobile?.jailbroken : nil)
    }

    /// Platform to major to count; a count outside `SummaryJSONParser.isDeviceCount` or a key
    /// with no major is skipped (summaries are peer-writable; the writer produces neither).
    private static func byPlatform(_ map: [String: Int]) -> [String: [Int: Int]] {
        var result: [String: [Int: Int]] = [:]
        for (key, count) in map where SummaryJSONParser.isDeviceCount(count) {
            guard let (platform, major) = parts(key) else { continue }
            let name = ConfigSchema.displayText(platform)
            guard !name.isEmpty else { continue }
            result[name, default: [:]][major, default: 0] += count
        }
        return result
    }
}

private extension PlatformOverview.Platform {
    /// A day whose map lacks this platform has no point; a major absent on a day the platform
    /// was measured is 0, since the tally writes only majors that have devices.
    func withAdoption(_ days: [(Date, [Int: Int]?)]) -> Self {
        let measured = days.compactMap { date, majors -> (Date, [Int: Int], Int)? in
            guard let majors else { return nil }
            let total = majors.values.reduce(0, +)
            return total > 0 ? (date, majors, total) : nil
        }
        let seen = Set(measured.flatMap(\.1.keys)).sorted(by: >)
        let drawnCount = min(seen.count, PlatformOverview.drawnMajors)
        let drawn = Array(seen.prefix(drawnCount))
        let pooled = Set(seen.dropFirst(drawnCount))
        let pooledToday = versions.filter { version in
            PlatformOverview.parts(version.key).map { pooled.contains($0.major) } ?? false
        }
        var bars = versions.filter { !pooledToday.contains($0) }
        if let newestPooled = pooledToday.first {
            bars.append(Version(
                key: PlatformOverview.otherKey, count: pooledToday.map(\.count).reduce(0, +),
                percent: pooledToday.map(\.percent).reduce(0, +), orOlder: newestPooled.key))
        }
        func series(_ key: String, _ count: ([Int: Int]) -> Int) -> Series {
            Series(key: key, points: measured.map { date, majors, total in
                Point(date: date, percent: Double(count(majors)) / Double(total) * 100)
            })
        }
        var adoption = drawn.map { major in series("\(name) \(major)") { $0[major] ?? 0 } }
        if !pooled.isEmpty {
            adoption.append(series(PlatformOverview.otherKey) { majors in
                majors.filter { pooled.contains($0.key) }.values.reduce(0, +)
            })
        }
        return Self(
            name: name, devices: devices, versions: bars, adoption: adoption,
            versionsSeen: seen.count, versionsPooled: pooled.count, modelFamilies: modelFamilies,
            onCurrentRelease: onCurrentRelease, securityGaps: securityGaps)
    }
}

extension PlatformOverview.Platform {
    /// The platform's devices in the device list.
    var query: DeviceQuery { DeviceQuery(platforms: [DevicePlatform(word: name)]) }

    /// A version row's devices, carrying its count; the pooled "or older" bar opens nothing.
    func query(for version: Version) -> DeviceQuery? {
        guard version.key != PlatformOverview.otherKey, version.orOlder == nil else { return nil }
        var query = query
        query.predicates = [.field(.osMajor, version.key)]
        query.shown = ShownFigure(count: version.count, figure: .other)
        return query
    }
}
