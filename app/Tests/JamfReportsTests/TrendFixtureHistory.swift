import Foundation
@testable import JamfReports

/// Fourteen days of one workspace's summaries for the Trends tests and renders, built through
/// the app's own writers (`MobileSummary.build`, `DailySummary(...)`). Day 0 is 2026-11-01.
///
/// - Macs every day; Protect, Security Cloud, server and deployment figures from day 4.
/// - Days 2 and 3 record no mobile block, Protect, Security Cloud or server figure at all.
/// - iPadOS and iOS every recorded day; tvOS starts on day 5 (a late start); visionOS has days
///   0 and 1, then returns on day 10 (an early island); Other has no entry on days 5 to 8,
///   while the day's mobile block exists (a run of no devices).
/// - The newest day's shares include 2499 of 2500 (Protect) and 1129 of 2000 (Security
///   Cloud); the day before is 2498 of 2500.
enum TrendFixtureHistory {
    static let dayCount = 14
    /// The `now` the stale count and the OS currency are judged at.
    static let now = Date(timeIntervalSince1970: 1_793_000_000)

    private static let latestByFeed: [String: [Int: String]] = [
        "ios": [18: "18.4"], "tvos": [18: "18.4"], "visionos": [2: "2.4"],
    ]

    /// Day 0 is 2026-11-01; days past November roll into later months.
    static func date(_ day: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let first = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))
            ?? .distantPast
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: calendar.date(byAdding: .day, value: day, to: first) ?? first)
    }

    static func summaries() -> [DailySummary] { summaries(days: dayCount) }

    /// `days` summaries on consecutive dates, the fourteen-day shape repeated, for timing.
    static func summaries(days: Int) -> [DailySummary] {
        (0..<days).map { summary($0 % dayCount, dated: $0) }
    }

    private static func summary(_ day: Int, dated: Int) -> DailySummary {
        let recorded = !(2...3).contains(day)
        let fromDay4 = day >= 4
        let mobile = recorded ? MobileSummary.build(
            mobileDevices(day), latestByFeed: latestByFeed, staleDays: 30, now: now) : nil
        return DailySummary(
            date: date(dated), totalDevices: 100, fileVaultPct: 90, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: mobile?.managed, mobile: mobile,
            protectComputerCount: fromDay4 ? 2500 : nil,
            protectMatched: fromDay4 ? .init(met: 2486 + day, of: 2500) : nil,
            protectOpenAlerts: fromDay4 ? 4 : nil,
            securityCloudDeviceCount: fromDay4 ? 2000 : nil,
            securityCloudMatched: fromDay4 ? .init(met: 1129 - (dayCount - 1 - day) * 3, of: 2000)
                : nil,
            serverCredentialExpiries: fromDay4
                ? ["token": CredentialExpiryEntry(expires: "2027-03-01", asOf: date(dated))] : nil,
            jamfProNotificationCount: fromDay4 ? 3 : nil,
            lapsPendingCount: fromDay4 ? 2 : nil,
            appInstallersHealth: fromDay4 ? DeploymentSummaryGroup(
                figures: .init(judged: 20, atWarning: 2, atCritical: 1),
                levels: .init(warning: 10, critical: 25)) : nil)
    }

    private static func mobileDevices(_ day: Int) -> [MobileSummary.Device] {
        var devices = platform("iPadOS", feed: "ios", count: 12, met: 6 + day / 4, version: "18")
            + platform("iOS", feed: "ios", count: 8, met: 5 + day / 5, version: "18")
        if day >= 5 { devices += platform("tvOS", feed: "tvos", count: 4, met: 2, version: "18") }
        if day <= 1 || day >= 10 {
            devices += platform("visionOS", feed: "visionos", count: 2, met: 1, version: "2")
        }
        if !(5...8).contains(day) {
            devices += (0..<3).map { _ in MobileSummary.Device(managed: true, platform: nil) }
        }
        return devices
    }

    /// `count` managed devices of one platform; the first `met` of them pass every check and
    /// run the newest release of their major, the rest fail and run an older one.
    private static func platform(
        _ word: String, feed: String, count: Int, met: Int, version major: String
    ) -> [MobileSummary.Device] {
        (0..<count).map { index in
            let ok = index < met
            return MobileSummary.Device(
                managed: true, supervised: ok, passcodeCompliant: ok, dataProtected: ok,
                os: .init(feed: feed, version: "\(major).\(ok ? "4" : "1")"),
                lastSeen: now.addingTimeInterval(-86_400), platform: word)
        }
    }
}
