import Foundation

/// A platform that heads Trends figures, with the devices it holds (the count orders headings).
struct TrendPlatform: Hashable, Sendable {
    let key: String
    let devices: Int
}

/// The platforms a Trends history holds, in heading order. One source for the picker headings
/// and the opening figure, so they never disagree about which platform is largest.
enum TrendPlatforms {
    static let macKey = DevicePlatform.macOS.rawValue
    /// `MobileSummary.platformKey`'s word for a device nothing places.
    static let otherKey = "Other"

    /// A `mobile.platforms` key becomes a heading only when it is, word for word, a mobile
    /// platform's name or "Other": the file is written by whoever can write the workspace, and
    /// `DevicePlatform(word:)` would accept "ipados" and "macOS" as second headings.
    private static let mobileKeys = Set(
        DevicePlatform.mobile.subtracting([.unknown]).map(\.rawValue) + [otherKey])

    /// Keys over every summary, so a newest day with no mobile block keeps the headings. Macs
    /// are the newest summary's `totalDevices`, listed when the fleet has any (a Mac the scope
    /// left out counts as one: `EnvironmentComposition.hasMacs`); each mobile key's count comes
    /// from the newest summary that has a `platforms` block (0 when it no longer lists the
    /// key), so the counts compare like with like. Most devices first, then macOS, the
    /// `DevicePlatform` order, "Other", then by name.
    static func ordered(_ summaries: [DailySummary]) -> [TrendPlatform] {
        let reference = summaries.filter { $0.mobile?.platforms != nil }
            .max { $0.date < $1.date }?.mobile?.platforms
        let keys = Set(summaries.compactMap { $0.mobile?.platforms?.keys }.joined())
            .intersection(mobileKeys)
        var found = keys.map { TrendPlatform(key: $0, devices: reference?[$0]?.devices ?? 0) }
        // Presence is the whole fleet; a heading whose kept count is 0 still stands (the lens
        // leaves it out: `lensChoices` offers platforms with devices to look at).
        if let newest = summaries.max(by: { $0.date < $1.date }), EnvironmentComposition.hasMacs(newest) {
            found.append(TrendPlatform(key: macKey, devices: newest.totalDevices))
        }
        let order = DevicePlatform.allCases.map(\.rawValue)
        func rank(_ key: String) -> Int { order.firstIndex(of: key) ?? order.count }
        return found.sorted {
            ($1.devices, rank($0.key), $0.key) < ($0.devices, rank($1.key), $1.key)
        }
    }

    /// The platforms the Overviews' lens offers: the heading list without the ones that hold no
    /// devices (a platform that went to zero keeps its Trends heading but is nothing to look at)
    /// and without "Other". Keys map exactly, as `mobileKeys` admits them; order is kept.
    static func lensChoices(_ platforms: [TrendPlatform]) -> [DevicePlatform] {
        platforms.filter { $0.devices > 0 }.compactMap { DevicePlatform(rawValue: $0.key) }
    }
}
