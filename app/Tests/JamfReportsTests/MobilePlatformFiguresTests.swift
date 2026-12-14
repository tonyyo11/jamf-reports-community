import XCTest
@testable import JamfReports

/// The daily summary's mobile figures per platform (2.13): `mobile.platforms` and
/// `lastSeenBuckets.mobilePlatforms`, each platform's figures from the same `build` over its
/// part of the list, so every additive figure adds up to the pool's. Rows are jamf-cli's
/// `pro mobile-devices list` capture (3 iPhones, 3 iPads), with versions or models varied
/// where a case needs a platform or version the capture lacks, and School's captured row shape.
final class MobilePlatformFiguresTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!
    private var summariesDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = GoldenFleetWorkspace.freshRoot()
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private let now = ISO8601DateFormatter().date(from: "2026-10-19T12:00:00Z") ?? Date()

    /// iOS (26.5, 18.7.8) and tvOS (27.2.1, 26.6.1).
    private var latest: [String: [Int: String]] {
        func rows(_ platform: String, _ dir: String) -> [SOFAFeedService.OSFamilyRow] {
            SOFAFeedService.load(
                from: TestFixtures.dir(dir).appendingPathComponent("\(platform)_data_feed.json"),
                platform: platform)
        }
        return SOFAFeedService.mobileLatestByMajor(
            rows("ios", "sofa") + rows("tvos", "sofa-captured"))
    }

    /// The captured rows with the iPhones on 26.5, 18.1 and 7.1.2 and the iPads on 26.5, 8.1
    /// and 8.0.2, so iOS has a share of 1 of 2 and iPadOS 1 of 1.
    private func capturedRows() throws -> [[String: Any]] {
        let dir = TestFixtures.dir("jamf-cli-data-mobile-sections/mobile-devices-list")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil).first)
        var rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        var phones = ["26.5", "18.1"]
        var pads = ["26.5"]
        for index in rows.indices {
            let model = (rows[index]["hardware"] as? [String: Any])?["model"] as? String ?? ""
            var general = rows[index]["general"] as? [String: Any] ?? [:]
            if model.hasPrefix("iPhone"), !phones.isEmpty {
                general["osVersion"] = phones.removeFirst()
            } else if model.hasPrefix("iPad"), !pads.isEmpty {
                general["osVersion"] = pads.removeFirst()
            }
            rows[index]["general"] = general
        }
        XCTAssertTrue(phones.isEmpty && pads.isEmpty, "the capture has the iPhones and iPads")
        return rows
    }

    /// `row` as another device: its hardware and type replaced, everything else as captured.
    private func varied(
        _ row: [String: Any], deviceType: String, model: String, identifier: String,
        os: String
    ) -> [String: Any] {
        var row = row
        row["deviceType"] = deviceType
        var hardware = row["hardware"] as? [String: Any] ?? [:]
        hardware["model"] = model
        hardware["modelIdentifier"] = identifier
        row["hardware"] = hardware
        var general = row["general"] as? [String: Any] ?? [:]
        general["osVersion"] = os
        row["general"] = general
        return row
    }

    private func figures(_ rows: [[String: Any]]) throws -> MobileSummary {
        try XCTUnwrap(MobileSummary.fromMobileDevicesList(
            JSONSerialization.data(withJSONObject: rows), latestByFeed: latest, staleDays: 30,
            now: now))
    }

    /// Every figure that adds up by definition does: devices, the management counts, stale,
    /// jailbroken, each share's met and of, and the stale ages. `updateErrors` is the pool's
    /// only, so no platform has one.
    private func assertPlatformsAddUp(
        _ pool: MobileSummary, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let parts = Array(try XCTUnwrap(pool.platforms, file: file, line: line).values)
        XCTAssertFalse(parts.isEmpty, file: file, line: line)
        func sum(_ value: (MobileSummary) -> Int?) -> Int? {
            let values = parts.compactMap(value)
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        func share(_ key: KeyPath<MobileSummary, MobileSummary.Share?>) -> MobileSummary.Share? {
            let values = parts.compactMap { $0[keyPath: key] }
            return values.isEmpty ? nil : .init(
                met: values.map(\.met).reduce(0, +), of: values.map(\.of).reduce(0, +))
        }
        XCTAssertEqual(sum(\.devices), pool.devices, "devices", file: file, line: line)
        XCTAssertEqual(sum(\.managed), pool.managed, "managed", file: file, line: line)
        XCTAssertEqual(sum(\.unmanaged), pool.unmanaged, "unmanaged", file: file, line: line)
        XCTAssertEqual(sum(\.stale), pool.stale, "stale", file: file, line: line)
        XCTAssertEqual(sum(\.jailbroken), pool.jailbroken, "jailbroken", file: file, line: line)
        for key: KeyPath<MobileSummary, MobileSummary.Share?> in [
            \.supervised, \.passcode, \.dataProtection, \.activationLock, \.osCurrent,
        ] {
            XCTAssertEqual(share(key), pool[keyPath: key], "\(key)", file: file, line: line)
        }
        let ages = parts.compactMap(\.staleAges)
        XCTAssertEqual(
            ages.reduce(into: [String: Int]()) { $0.merge($1.days, uniquingKeysWith: +) },
            pool.staleAges?.days, "stale ages", file: file, line: line)
        XCTAssertTrue(parts.allSatisfy { $0.updateErrors == nil && $0.platforms == nil },
                      file: file, line: line)
    }

    // MARK: - The calculator

    func testIPhonesAndIPadsGetTheirOwnFiguresThatAddUpToThePool() throws {
        let pool = try figures(capturedRows())
        XCTAssertEqual(pool.devices, 6)
        XCTAssertEqual(pool.osCurrent, .init(met: 2, of: 3))
        let iPhone = try XCTUnwrap(pool.platforms?["iOS"])
        let iPad = try XCTUnwrap(pool.platforms?["iPadOS"])
        XCTAssertEqual(Set(pool.platforms.map { Array($0.keys) } ?? []), ["iOS", "iPadOS"])
        XCTAssertEqual(iPhone.devices, 3)
        XCTAssertEqual(iPad.devices, 3)
        XCTAssertEqual(iPhone.osCurrent, .init(met: 1, of: 2), "26.5 current, 18.1 behind")
        XCTAssertEqual(iPad.osCurrent, .init(met: 1, of: 1), "8.x is not in the feed")
        XCTAssertEqual(iPhone.stale, 3)
        XCTAssertEqual(iPhone.staleDays, 30)
        XCTAssertEqual(iPhone.osCurrentBasis, MobileSummary.perPlatformFeedBasis)
        try assertPlatformsAddUp(pool)
    }

    func testAPlatformWithOneDeviceIsCountedAndAnUnplacedDeviceIsOther() throws {
        var rows = try capturedRows()
        rows[0] = varied(rows[0], deviceType: "tvOS", model: "Apple TV 4K",
                         identifier: "AppleTV11,1", os: "26.5")
        rows[1] = varied(rows[1], deviceType: "watchOS", model: "Apple Watch",
                         identifier: "Watch6,1", os: "11.0")
        let pool = try figures(rows)
        let tv = try XCTUnwrap(pool.platforms?["tvOS"])
        XCTAssertEqual(tv.devices, 1)
        XCTAssertEqual(tv.osCurrent, .init(met: 0, of: 1), "behind tvOS 26.6.1, counts not 0%")
        let other = try XCTUnwrap(pool.platforms?["Other"])
        XCTAssertEqual(other.devices, 1, "nothing places a watchOS row")
        XCTAssertNil(pool.platforms?["visionOS"], "no Vision Pro: no entry, not zeros")
        try assertPlatformsAddUp(pool)
    }

    func testARecountMovesEveryPlatformToTheNewThreshold() throws {
        let day = DailySummary(
            date: "2026-10-19", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobile: try figures(capturedRows()))
        let recounted = try XCTUnwrap(day.recountingMobileStale(atDays: 1000))
        XCTAssertTrue(recounted.mobile?.platforms?.values.allSatisfy { $0.staleDays == 1000 }
            ?? false)
        try assertPlatformsAddUp(try XCTUnwrap(recounted.mobile))
    }

    func testASameDayRebuildFillsEachPlatformFromItsOwnEarlierFigures() throws {
        let morning = try figures(capturedRows())
        let evening = try XCTUnwrap(MobileSummary.fromMobileDevicesList(
            JSONSerialization.data(withJSONObject: capturedRows()), latestByFeed: [:],
            staleDays: 30, now: now))
        XCTAssertNil(evening.platforms?["iOS"]?.osCurrent, "no feed cached this run")
        let merged = evening.filling(from: morning)
        XCTAssertEqual(merged.platforms?["iOS"]?.osCurrent, .init(met: 1, of: 2))
        XCTAssertEqual(merged.platforms?["iPadOS"]?.osCurrent, .init(met: 1, of: 1))
        try assertPlatformsAddUp(merged)
        let older = MobileSummary(managed: 6, unmanaged: 0)
        XCTAssertNil(older.filling(from: morning).platforms,
                     "platforms are this run's: another run's would not add up to this pool")
    }

    func testAFreshSummaryWithPlatformsReplacesOneWithout() throws {
        func day(_ mobile: MobileSummary) -> DailySummary {
            DailySummary(
                date: "2026-10-19", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", mobileDeviceCount: 6, mobile: mobile)
        }
        let withPlatforms = try figures(capturedRows())
        var without = withPlatforms
        without.platforms = nil
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(
            existing: day(without), fresh: day(withPlatforms)))
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(
            existing: day(withPlatforms), fresh: day(without)))
    }

    // MARK: - The written summary

    private func writeMobileList(_ rows: [[String: Any]]) throws {
        try GoldenFleetWorkspace.writeSnapshot(
            kind: MobileFleetService.deviceKind, dataDir: dataDir,
            at: now.addingTimeInterval(-3_600), rows: rows)
    }

    private func writeMacs() throws {
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
            TestFixtures.dir("jamf-cli-data/inventory-summary")
                .appendingPathComponent("inventory-summary.json"))) as? [[String: Any]])
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "inventory-summary", dataDir: dataDir,
            at: now.addingTimeInterval(-3_600), rows: rows)
    }

    private func written() throws -> (summary: DailySummary, json: [String: Any]) {
        let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(summariesDir: summariesDir, liveKinds: nil, day: now), .wrote)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: summariesDir, includingPropertiesForKeys: nil).first)
        let data = try Data(contentsOf: file)
        return (try SummaryJSONParser.decode(data),
                try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]))
    }

    func testAMobileOnlyFleetWritesThePlatformsAndTheirLastSeenBuckets() throws {
        try writeMobileList(capturedRows())
        let (summary, json) = try written()
        XCTAssertEqual(summary.totalDevices, 0)
        let mobile = try XCTUnwrap(summary.mobile)
        XCTAssertEqual(mobile.platforms?["iPadOS"]?.devices, 3)
        try assertPlatformsAddUp(mobile)
        let seen = try XCTUnwrap(summary.lastSeenBuckets?.mobilePlatforms)
        XCTAssertEqual(seen["iOS"]?.sevenDaysOrMore, 3)
        XCTAssertEqual(seen["iPadOS"]?.sevenDaysOrMore, 3)
        XCTAssertEqual(seen.values.map(\.total).reduce(0, +),
                       summary.lastSeenBuckets?.mobile?.total)
        let platforms = (json["mobile"] as? [String: Any])?["platforms"] as? [String: Any]
        XCTAssertEqual((platforms?["iOS"] as? [String: Any])?["devices"] as? Int, 3)
    }

    /// The diagnostic bundle copies summaries whole through `redactJSON`: the new keys and their
    /// counts pass through unchanged and nothing is added.
    func testTheBundleRedactorPassesThePlatformBlocksThroughUnchanged() throws {
        try writeMobileList(capturedRows())
        let (_, json) = try written()
        let redacted = try XCTUnwrap(DiagnosticRedactor().redactJSON(json) as? [String: Any])
        for key in ["mobile", "lastSeenBuckets"] {
            let original = try XCTUnwrap(json[key] as? NSDictionary)
            XCTAssertNotNil(original[key == "mobile" ? "platforms" : "mobilePlatforms"])
            XCTAssertEqual(redacted[key] as? NSDictionary, original, key)
        }
    }

    func testAMixedFleetWritesThePlatformsBesideTheMacFigures() throws {
        try writeMacs()
        try writeMobileList(capturedRows())
        let (summary, _) = try written()
        XCTAssertEqual(summary.totalDevices, 101)
        XCTAssertEqual(summary.mobile?.platforms?["iOS"]?.devices, 3)
        XCTAssertNil(summary.mobile?.platforms?["iOS"]?.osCurrent, "no SOFA in the workspace")
        try assertPlatformsAddUp(try XCTUnwrap(summary.mobile))
        XCTAssertNotNil(summary.lastSeenBuckets?.mobilePlatforms?["iPadOS"])
    }

    func testAMacOnlyFleetWritesNoPlatformBlockAtAll() throws {
        try writeMacs()
        let (summary, json) = try written()
        XCTAssertEqual(summary.totalDevices, 101)
        XCTAssertNil(summary.mobile)
        XCTAssertNil(json["mobile"], "no mobile object, not an empty platforms map")
        XCTAssertNil((json["lastSeenBuckets"] as? [String: Any])?["mobilePlatforms"])
    }

    func testAnOldSummaryReadsThePlatformsAsAbsentAndGainsNoKeys() throws {
        let old = #"""
        {"date":"2026-10-19","totalDevices":0,"source":"jamf-cli","mobileDeviceCount":6,
         "mobile":{"managed":6,"unmanaged":0,"passcode":{"met":4,"of":6},"stale":6},
         "lastSeenBuckets":{"mobile":{"sevenDaysOrMore":6}}}
        """#
        let summary = try SummaryJSONParser.decode(Data(old.utf8))
        XCTAssertNil(summary.mobile?.platforms)
        XCTAssertNil(summary.mobile?.devices)
        XCTAssertNil(summary.lastSeenBuckets?.mobilePlatforms)
        XCTAssertEqual(summary.mobile?.passcode, .init(met: 4, of: 6))
        let text = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        XCTAssertFalse(text.contains("platforms"), text)
        XCTAssertFalse(text.contains("\"devices\""), text)
        XCTAssertFalse(text.contains("mobilePlatforms"), text)
    }

    func testAPlatformShareOutOfRangeRefusesTheDay() {
        let json = #"""
        {"date":"2026-10-19","totalDevices":0,"source":"jamf-cli",
         "mobile":{"managed":3,"unmanaged":0,"platforms":{"iOS":{"managed":3,"unmanaged":0,
         "passcode":{"met":4,"of":3}}}}}
        """#
        XCTAssertThrowsError(try SummaryJSONParser.decode(Data(json.utf8)))
    }

    // MARK: - Jamf School

    private func checkin(daysAgo: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date.testNoon.addingTimeInterval(
            -(Double(daysAgo) * 86_400) - 3_600))
    }

    /// The reproduce check on a recount must pass for what the writers record: the Mac ages
    /// leave out a Mac with no check-in, the mobile ages include every dated device.
    func testWriterBuiltSummariesGiveBackTheirRecordedStaleCounts() throws {
        try SchoolRows.write([
            SchoolRows.device(1, ["os": "macOS 14.3", "lastCheckin": checkin(daysAgo: 5)]),
            SchoolRows.device(2, ["os": "macOS 14.3", "lastCheckin": checkin(daysAgo: 40)]),
            SchoolRows.device(3, ["os": "macOS 14.3"]),
            SchoolRows.device(4, ["os": "iPadOS 26.5", "lastCheckin": checkin(daysAgo: 40)]),
            SchoolRows.device(5, ["os": "iPadOS 26.5", "lastCheckin": checkin(daysAgo: 30)]),
            SchoolRows.device(6, ["os": "iOS 26.5", "lastCheckin": checkin(daysAgo: 2_000)]),
            SchoolRows.device(7, ["os": "iOS 26.5", "lastCheckin": checkin(daysAgo: -3)]),
        ], kind: SchoolFleetService.devicesKind, into: dataDir)
        let summary = try XCTUnwrap(ReportEngine.schoolSummary(
            from: SchoolFleetService.load(dataDir: dataDir, now: .testNoon),
            date: "2026-06-15", staleDays: 30, now: .testNoon, sofaRows: [],
            collectionSources: nil, collectedByHost: nil))
        XCTAssertEqual(summary.staleCount, 1)
        XCTAssertEqual(summary.staleAges?.count(atDays: 30), summary.staleCount)
        XCTAssertEqual(summary.recountingStale(under: StaleRule(days: 60))?.staleCount, 0)
        let mobile = try XCTUnwrap(summary.mobile)
        for pool in [mobile] + Array((mobile.platforms ?? [:]).values) {
            let days = try XCTUnwrap(pool.staleDays)
            XCTAssertEqual(pool.staleAges?.count(atDays: days), pool.stale)
            XCTAssertNotNil(pool.recountingStale(atDays: 60))
        }
    }

    func testASchoolSummarySplitsItsMobileDevicesByPlatformWord() throws {
        try SchoolRows.write([
            SchoolRows.device(1, ["os": "macOS 14.3", "lastCheckin": checkin(daysAgo: 5)]),
            SchoolRows.device(2, ["os": "iPadOS 26.5", "lastCheckin": checkin(daysAgo: 40)]),
            SchoolRows.device(3, ["os": "iPadOS 18.1", "isManaged": false,
                                  "lastCheckin": checkin(daysAgo: 3)]),
            SchoolRows.device(4, ["os": "iOS 26.5", "lastCheckin": checkin(daysAgo: 0)]),
            SchoolRows.device(5, ["os": "tvOS 26.6.1", "lastCheckin": checkin(daysAgo: 2)]),
        ], kind: SchoolFleetService.devicesKind, into: dataDir)
        let summary = try XCTUnwrap(ReportEngine.schoolSummary(
            from: SchoolFleetService.load(dataDir: dataDir, now: .testNoon),
            date: "2026-06-15", staleDays: 30, now: .testNoon,
            sofaRows: SOFAFeedService.load(
                from: TestFixtures.dir("sofa").appendingPathComponent("ios_data_feed.json"),
                platform: "ios"),
            collectionSources: nil, collectedByHost: nil))
        let mobile = try XCTUnwrap(summary.mobile)
        XCTAssertEqual(
            Set(mobile.platforms.map { Array($0.keys) } ?? []), ["iPadOS", "iOS", "tvOS"])
        let iPad = try XCTUnwrap(mobile.platforms?["iPadOS"])
        XCTAssertEqual(iPad.devices, 2)
        XCTAssertEqual(iPad.unmanaged, 1)
        XCTAssertEqual(iPad.stale, 1, "40 days since check-in")
        XCTAssertEqual(iPad.osCurrent, .init(met: 1, of: 2))
        XCTAssertNil(iPad.passcode, "School rows carry no passcode field")
        XCTAssertNil(mobile.platforms?["tvOS"]?.osCurrent, "no tvOS feed given")
        try assertPlatformsAddUp(mobile)
        let seen = try XCTUnwrap(summary.lastSeenBuckets?.mobilePlatforms)
        XCTAssertEqual(seen["iPadOS"]?.total, 2)
        XCTAssertEqual(seen["iOS"]?.underOneDay, 1)
        XCTAssertNil(seen["macOS"], "Macs stay in the computers half")
    }
}
