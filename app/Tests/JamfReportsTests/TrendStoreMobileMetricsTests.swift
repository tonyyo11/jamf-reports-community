import XCTest
@testable import JamfReports

/// The Trends mobile metrics (mobile spec 4.1): read from each day's `mobile` object, offered by
/// the device types the history carries, and backfilled from same-day `mobile-devices-list`
/// snapshots for days summarized without them (4.3).
@MainActor
final class TrendStoreMobileMetricsTests: XCTestCase {

    private nonisolated(unsafe) var root: URL!
    private nonisolated(unsafe) var dataDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = GoldenFleetWorkspace.freshRoot()
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dataDir.appendingPathComponent(MobileFleetService.deviceKind),
            withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func day(
        _ date: String, macs: Int, mobile: MobileSummary? = nil, scope: RecordedFleetScope? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: macs, fileVaultPct: macs > 0 ? 90 : nil,
            compliancePct: nil, staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil,
            patchPct: nil, source: "jamf-cli", mobileDeviceCount: mobile.map(\.managed),
            mobile: mobile, fleetScope: scope)
    }

    /// A day whose run left unmanaged mobile devices out.
    private static let mobileOut = RecordedFleetScope(
        mobileKey: RecordedFleetScope.unmanagedOut, mobileLeftOut: 8)

    private let schoolMobile = MobileSummary(
        managed: 4, unmanaged: 0, supervised: .init(met: 3, of: 4), stale: 1)

    // MARK: - Metrics

    func testRawValuesPolaritiesAndUnitsFollowTheSpec() {
        let expected: [(TrendSeries.Metric, String, FleetInsightInput.Polarity, String)] = [
            (.mobileManaged, "mobileManaged", .neutral, ""),
            (.mobileOSCurrent, "mobileOSCurrent", .higherIsBetter, "%"),
            (.mobilePasscode, "mobilePasscode", .higherIsBetter, "%"),
            (.mobileSupervised, "mobileSupervised", .higherIsBetter, "%"),
            (.mobileDataProtection, "mobileDataProtection", .higherIsBetter, "%"),
            (.mobileStale, "mobileStale", .lowerIsBetter, ""),
            (.mobileJailbroken, "mobileJailbroken", .lowerIsBetter, ""),
        ]
        XCTAssertEqual(TrendSeries.Metric.mobileMetrics, expected.map(\.0))
        for (metric, raw, polarity, unit) in expected {
            XCTAssertEqual(metric.rawValue, raw)
            XCTAssertEqual(TrendSeries.Metric(rawValue: raw), metric)
            XCTAssertEqual(metric.polarity, polarity, raw)
            XCTAssertEqual(metric.unit, unit, raw)
            XCTAssertTrue(metric.displayLabel.localizedCaseInsensitiveContains("mobile"))
        }
        XCTAssertTrue(TrendSeries.Metric.allCases.allSatisfy { !$0.isMobile },
                      "the Overview's score cards are M4")
    }

    func testPointsReadTheMobileObjectAndSkipAnAbsentPair() {
        let store = TrendStore(summaries: [day("2026-10-19", macs: 0, mobile: schoolMobile)])
        XCTAssertEqual(store.points(metric: .mobileSupervised).map(\.value), [75])
        XCTAssertEqual(store.points(metric: .mobileStale).map(\.value), [1])
        XCTAssertEqual(store.points(metric: .mobileManaged).map(\.value), [4])
        XCTAssertTrue(store.points(metric: .mobilePasscode).isEmpty, "School carries no passcode")
    }

    // MARK: - Platform lines

    private let figures = TrendSeries.MobileFigure.allCases

    /// One day whose mobile block carries the given platform entries.
    private func platformDay(
        _ date: String, _ platforms: [String: MobileSummary]?
    ) -> DailySummary {
        var pool = MobileSummary(managed: 30, unmanaged: 0)
        pool.platforms = platforms
        return day(date, macs: 0, mobile: pool)
    }

    private let iPadEntry = MobileSummary(
        managed: 12, unmanaged: 1, supervised: .init(met: 9, of: 12),
        passcode: .init(met: 6, of: 12), dataProtection: .init(met: 3, of: 12),
        osCurrent: .init(met: 4, of: 8), osCurrentBasis: MobileSummary.perPlatformFeedBasis,
        stale: 5, staleDays: 30, jailbroken: 2)

    func testPlatformLineReadsThePlatformEntry() {
        let store = TrendStore(summaries: [platformDay("2026-10-19", ["iPadOS": iPadEntry])])
        let expected: [(TrendSeries.MobileFigure, Double)] = [
            (.managed, 12), (.osCurrent, 50), (.passcode, 50), (.supervised, 75),
            (.dataProtection, 25), (.stale, 5), (.jailbroken, 2),
        ]
        for (figure, value) in expected {
            XCTAssertEqual(
                store.points(metric: .mobilePlatform("iPadOS", figure)).map(\.value), [value],
                "\(figure)")
        }
    }

    func testADayWithoutTheEntryHasNoPointNeverZero() {
        let store = TrendStore(summaries: [
            platformDay("2026-10-18", ["iOS": iPadEntry]),
            platformDay("2026-10-19", ["iPadOS": iPadEntry]),
        ])
        for figure in figures {
            let ipad = store.points(metric: .mobilePlatform("iPadOS", figure))
            XCTAssertEqual(
                ipad.map(\.date), [SummaryJSONParser.dateFormatter.date(from: "2026-10-19")],
                "\(figure): the 18th has no iPadOS entry, so no point")
            XCTAssertTrue(store.points(metric: .mobilePlatform("tvOS", figure)).isEmpty)
        }
    }

    func testATwoTwelveShapedDayHasNoPlatformPoint() {
        let store = TrendStore(summaries: [platformDay("2026-10-19", nil)])
        for figure in figures {
            XCTAssertTrue(store.points(metric: .mobilePlatform("iPadOS", figure)).isEmpty)
        }
        XCTAssertFalse(store.offers(.mobilePlatform("iPadOS", .managed)))
        XCTAssertTrue(store.offers(.mobileManaged))
    }

    func testABackfilledDayHasStaleButNoOSCurrent() throws {
        let sofa = dataDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofa, withIntermediateDirectories: true)
        try TestFixtures.copyFile(
            TestFixtures.dir("sofa").appendingPathComponent("ios_data_feed.json"),
            to: sofa.appendingPathComponent("ios_data_feed.json"))
        // Both devices were last seen on 2026-10-01, 45 days before this snapshot.
        try writeSnapshot(passcode: [true, false], at: instant("2026-11-15", hour: 9))
        let store = TrendStore(summaries: TrendStore.resolvingMobile(
            [day("2026-11-15", macs: 5)], dataDir: dataDir, staleDays: 30))
        XCTAssertEqual(store.points(metric: .mobilePlatform("iOS", .stale)).map(\.value), [2])
        XCTAssertEqual(store.points(metric: .mobilePlatform("iOS", .passcode)).map(\.value), [50])
        XCTAssertTrue(store.points(metric: .mobilePlatform("iOS", .osCurrent)).isEmpty)
    }

    func testForwardedMembersEqualTheInnerFigureForAllSevenFigures() {
        for figure in figures {
            let line = TrendSeries.Metric.mobilePlatform("tvOS", figure)
            let inner = figure.metric
            XCTAssertEqual(line.unit, inner.unit, "\(figure)")
            XCTAssertEqual(line.isDeviceCount, inner.isDeviceCount, "\(figure)")
            XCTAssertEqual(line.maxY, inner.maxY, "\(figure)")
            XCTAssertEqual(line.minY, inner.minY, "\(figure)")
            XCTAssertEqual(line.polarity, inner.polarity, "\(figure)")
            XCTAssertEqual(line.dataRequirement, inner.dataRequirement, "\(figure)")
            XCTAssertEqual(line.colorHex, inner.colorHex, "\(figure)")
            XCTAssertEqual(line.displayLabel, "tvOS: \(inner.displayLabel)", "\(figure)")
        }
    }

    /// 40-day-old iPads are stale at 30 days and current at 60: the entry's own ages move.
    func testStaleRecountAtANewThresholdMovesThePlatformLine() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let old = now.addingTimeInterval(-40 * 86_400)
        let devices = [
            MobileSummary.Device(managed: true, lastSeen: old, platform: "iPadOS"),
            MobileSummary.Device(managed: true, lastSeen: old, platform: "iPadOS"),
            MobileSummary.Device(managed: true, lastSeen: now, platform: "iOS"),
        ]
        let built = try XCTUnwrap(MobileSummary.build(
            devices, latestByFeed: [:], staleDays: 30, now: now))
        let line = TrendSeries.Metric.mobilePlatform("iPadOS", .stale)
        let at30 = day("2026-10-19", macs: 0, mobile: built)
        XCTAssertEqual(TrendStore(summaries: [at30]).points(metric: line).map(\.value), [2])
        let at60 = try XCTUnwrap(at30.recountingMobileStale(atDays: 60))
        XCTAssertEqual(TrendStore(summaries: [at60]).points(metric: line).map(\.value), [0])
    }

    /// A platform entry from before the rule was recorded takes the first recorded rule, so the
    /// unknown start is not a change; a real change of rule is.
    func testUnknownRuleFillAppliesToThePlatformLine() {
        func entry(_ days: Int?) -> [String: MobileSummary] {
            ["iPadOS": MobileSummary(managed: 1, unmanaged: 0, stale: 2, staleDays: days)]
        }
        let summaries = [
            platformDay("2026-10-17", entry(nil)), platformDay("2026-10-18", entry(30)),
            platformDay("2026-10-19", entry(45)),
        ]
        let line = TrendSeries.Metric.mobilePlatform("iPadOS", .stale)
        let changed = TrendStore.definitionChangeDates(of: line, in: summaries)
        XCTAssertEqual(changed.map { SummaryJSONParser.dateFormatter.string(from: $0) },
                       ["2026-10-19"])
        XCTAssertNotNil(TrendStore.definitionChangeReason(of: line, in: summaries))
    }

    func testOSCurrentBasisChangeMarksAPlatformLine() {
        func entry(_ basis: String?) -> [String: MobileSummary] {
            ["iOS": MobileSummary(
                managed: 1, unmanaged: 0, osCurrent: .init(met: 1, of: 2), osCurrentBasis: basis)]
        }
        let summaries = [
            platformDay("2026-10-18", entry("ios-only")),
            platformDay("2026-10-19", entry(MobileSummary.perPlatformFeedBasis)),
        ]
        let line = TrendSeries.Metric.mobilePlatform("iOS", .osCurrent)
        XCTAssertEqual(TrendStore.definitionChangeDates(of: line, in: summaries).count, 1)
        XCTAssertEqual(
            TrendStore.definitionChangeReason(of: line, in: summaries),
            TrendStore.definitionChangeReason(of: .mobileOSCurrent, in: [
                day("2026-10-18", macs: 0, mobile: MobileSummary(
                    managed: 1, unmanaged: 0, osCurrent: .init(met: 1, of: 2),
                    osCurrentBasis: "ios-only")),
                day("2026-10-19", macs: 0, mobile: MobileSummary(
                    managed: 1, unmanaged: 0, osCurrent: .init(met: 1, of: 2),
                    osCurrentBasis: MobileSummary.perPlatformFeedBasis)),
            ]))
    }

    func testRawValueIsUniqueForWordsHoldingColonOrComma() {
        let words = ["iPadOS", "a:b", "a%3Ab", "a,b", "a%2Cb", "a:b:managed", "a", ""]
        let raws = words.flatMap { word in
            figures.map { TrendSeries.Metric.mobilePlatform(word, $0).rawValue }
        }
        XCTAssertEqual(Set(raws).count, words.count * figures.count)
        for raw in raws {
            XCTAssertFalse(raw.contains(","), raw)
            XCTAssertEqual(
                raw.split(separator: ":", omittingEmptySubsequences: false).count, 3, raw)
        }
        XCTAssertEqual(TrendSeries.Metric.mobilePlatform("iPadOS", .managed).rawValue,
                       "platform:iPadOS:managed")
    }

    func testInitRawValueRefusesAPlatformValue() {
        let raw = TrendSeries.Metric.mobilePlatform("iPadOS", .managed).rawValue
        XCTAssertNil(TrendSeries.Metric(rawValue: raw))
    }

    func testOfferedOnMobileOnlyAndNotOnMacsOnlyComposition() {
        let line = TrendSeries.Metric.mobilePlatform("iPadOS", .managed)
        let policy = SecurityControlPolicy.default
        XCTAssertTrue(line.isOffered(under: policy, in: .mobileOnly))
        XCTAssertTrue(line.isOffered(under: policy, in: .mixed))
        XCTAssertFalse(line.isOffered(under: policy, in: .macsOnly))
        XCTAssertFalse(line.isOffered(under: policy, in: .unknown))
        XCTAssertFalse(line.isMobile)
        XCTAssertTrue(line.isPlatformLine)
    }

    // MARK: - Offered by composition

    func testAMacOnlyHistoryOffersNoMobileMetric() {
        let store = TrendStore(summaries: [day("2026-10-19", macs: 10)])
        XCTAssertTrue(TrendSeries.Metric.mobileMetrics.allSatisfy { !store.offers($0) })
        XCTAssertTrue(store.offers(.fileVault))
        XCTAssertTrue(store.offers(.managedDevices))
    }

    func testAMobileOnlyHistoryOffersNoMacMetricAndOnlyTheMobileFiguresItCarries() {
        let store = TrendStore(summaries: [day("2026-10-19", macs: 0, mobile: schoolMobile)])
        for mac in [TrendSeries.Metric.fileVault, .stale, .osCurrent, .patch] {
            XCTAssertFalse(store.offers(mac), mac.rawValue)
        }
        XCTAssertFalse(store.offers(.managedDevices), "no Macs, so no Managed Computers figure")
        XCTAssertEqual(TrendSeries.Metric.mobileMetrics.filter(store.offers),
                       [.mobileManaged, .mobileSupervised, .mobileStale])
    }

    func testAMixedHistoryOffersBothAndAnEmptyOneKeepsTheMacMetrics() {
        let mixed = TrendStore(summaries: [
            day("2026-10-18", macs: 10), day("2026-10-19", macs: 10, mobile: schoolMobile),
        ])
        XCTAssertTrue(mixed.offers(.fileVault))
        XCTAssertTrue(mixed.offers(.mobileSupervised))
        let empty = TrendStore(summaries: [])
        XCTAssertTrue(empty.offers(.fileVault), "a load in flight keeps the selection")
        XCTAssertFalse(empty.offers(.mobileManaged))
    }

    func testASchoolWorkspaceListsOnlyTheMobileFiguresSchoolCanFill() {
        let school = TrendSeries.Metric.schoolMetrics.filter(\.isMobile)
        XCTAssertEqual(school, [.mobileManaged, .mobileSupervised, .mobileStale, .mobileOSCurrent])
    }

    // MARK: - Backfill

    private func instant(_ day: String, hour: Double) throws -> Date {
        let midnight = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: day))
        return midnight.addingTimeInterval(hour * 3600)
    }

    private func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .iso8601)
        return formatter.string(from: date)
    }

    /// One managed device per `passcode` value, all reporting an iOS version the feed tracks.
    private func writeSnapshot(
        passcode: [Bool], at date: Date, suffix: String = ""
    ) throws {
        let rows: [[String: Any]] = passcode.enumerated().map { index, compliant in
            ["mobileDeviceId": "\(index)", "deviceType": "iOS",
             "general": ["managed": true, "supervised": true, "osVersion": "18.7.8",
                         "lastInventoryUpdateDate": "2026-10-01T09:00:00.000Z"],
             "security": ["passcodeCompliant": compliant]]
        }
        let url = dataDir.appendingPathComponent(MobileFleetService.deviceKind)
            .appendingPathComponent("\(MobileFleetService.deviceKind)_\(stamp(date))\(suffix).json")
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
    }

    private func backfill(_ summaries: [DailySummary]) -> [String: MobileSummary] {
        let resolved = TrendStore.resolvingMobile(summaries, dataDir: dataDir, staleDays: 30)
        return Dictionary(uniqueKeysWithValues: resolved.compactMap { s in
            s.mobile.map { (s.date, $0) }
        })
    }

    func testADayTakesTheNewestSnapshotOfThatDayAndNeverOSCurrency() throws {
        let sofa = dataDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofa, withIntermediateDirectories: true)
        try TestFixtures.copyFile(
            TestFixtures.dir("sofa").appendingPathComponent("ios_data_feed.json"),
            to: sofa.appendingPathComponent("ios_data_feed.json"))
        try writeSnapshot(passcode: [false, false], at: instant("2026-10-10", hour: 8))
        try writeSnapshot(passcode: [true, false], at: instant("2026-10-10", hour: 20))

        let figures = try XCTUnwrap(backfill([day("2026-10-10", macs: 5)])["2026-10-10"])
        XCTAssertEqual(figures.passcode, .init(met: 1, of: 2))
        XCTAssertNil(figures.osCurrent, "judged against today's feed it would read as behind")
        XCTAssertNil(figures.updateErrors)
        XCTAssertEqual(figures.stale, 0, "judged as of the snapshot's own stamp")
    }

    func testAFIFOSnapshotFillsNothingAndDoesNotBlock() throws {
        let kind = MobileFleetService.deviceKind
        let pipe = dataDir.appendingPathComponent(kind)
            .appendingPathComponent("\(kind)_\(stamp(try instant("2026-10-10", hour: 8))).json")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        let done = expectation(description: "backfill returned")
        let dir: URL = dataDir
        let summary = day("2026-10-10", macs: 5)
        DispatchQueue.global().async {
            XCTAssertNil(TrendStore.resolvingMobile([summary], dataDir: dir, staleDays: 30)
                .first?.mobile)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testOnlyASameDaySnapshotFillsADay() throws {
        try writeSnapshot(passcode: [true], at: instant("2026-10-09", hour: 12))
        try writeSnapshot(passcode: [true], at: instant("2026-10-11", hour: 0.5))
        XCTAssertTrue(backfill([day("2026-10-10", macs: 5)]).isEmpty)
    }

    func testAConflictCopyIsSkippedAndARecordedObjectWins() throws {
        try writeSnapshot(passcode: [true], at: instant("2026-10-10", hour: 9))
        try writeSnapshot(passcode: [false], at: instant("2026-10-10", hour: 21), suffix: " 2")
        let recorded = MobileSummary(managed: 9, unmanaged: 0)
        let resolved = backfill([day("2026-10-10", macs: 5), day("2026-10-11", macs: 5,
                                                                   mobile: recorded)])
        XCTAssertEqual(resolved["2026-10-10"]?.passcode, .init(met: 1, of: 1))
        XCTAssertEqual(resolved["2026-10-11"], recorded)
    }

    func testOnlyTheNewestTwentyOneDaysAreRead() throws {
        var summaries: [DailySummary] = []
        for offset in 0..<22 {
            let date = try instant("2026-09-01", hour: 12 + Double(offset) * 24)
            try writeSnapshot(passcode: [true], at: date)
            summaries.append(day(SummaryJSONParser.dateFormatter.string(from: date), macs: 5))
        }
        let filled = backfill(summaries)
        XCTAssertEqual(filled.count, TrendStore.mobileBackfillMaxDays)
        XCTAssertNil(filled["2026-09-01"], "the oldest day stays absent")
    }

    // MARK: - Backfill with unmanaged devices left out

    /// The engine's own summary for the fleet as it is, read back through the backfill.
    private func backfilledScopedDay(_ fleet: FleetScopeWorkspace) throws -> DailySummary {
        let day = try fleet.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertNil(day.mobile, "set up: the engine stored no mobile figures")
        XCTAssertEqual(day.fleetScope?.scopesMobile, true, "set up")
        return try XCTUnwrap(
            TrendStore.resolvingMobile([day], dataDir: fleet.dataDir, staleDays: 30).first)
    }

    func testADayWithEveryMobileDeviceLeftOutIsNotRefilledFromTheWholeList() throws {
        let fleet = try FleetScopeWorkspace(profile: "backfill-all-out", test: self)
        try fleet.install(allMobileOut: true)
        XCTAssertNil(try backfilledScopedDay(fleet).mobile, "left-out devices came back")
    }

    func testADayWhoseKeptMobileDevicesReportNothingIsNotRefilled() throws {
        let fleet = try FleetScopeWorkspace(profile: "backfill-kept-silent", test: self)
        try fleet.install()
        // One unmanaged device that reports, one kept row with neither section.
        try fleet.write("mobile-devices-list", rows: [
            ["mobileDeviceId": "1", "deviceType": "iOS",
             "general": ["managed": false, "supervised": true]],
            ["mobileDeviceId": "2", "deviceType": "iOS"],
        ])
        XCTAssertNil(try backfilledScopedDay(fleet).mobile, "left-out devices came back")
    }

    func testAScopedDayWhoseMobileDevicesCouldNotBeScopedIsNotRefilled() throws {
        try writeSnapshot(passcode: [true], at: instant("2026-10-10", hour: 12))
        let unscoped = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 4)
        XCTAssertTrue(backfill([day("2026-10-10", macs: 5, scope: unscoped)]).isEmpty)
    }

    func testOnlyTheUnscopedDaysAreFilledAndTheOrderStays() throws {
        try writeSnapshot(passcode: [true], at: instant("2026-10-10", hour: 12))
        try writeSnapshot(passcode: [true], at: instant("2026-10-11", hour: 12))
        let resolved = TrendStore.resolvingMobile(
            [day("2026-10-11", macs: 5, scope: Self.mobileOut), day("2026-10-10", macs: 5)],
            dataDir: dataDir, staleDays: 30)
        XCTAssertEqual(resolved.map(\.date), ["2026-10-11", "2026-10-10"])
        XCTAssertEqual(resolved.map { $0.mobile != nil }, [false, true])
    }

    func testAScopedSummaryStaysEmptyBesideAnUnscopedOneOfItsDate() throws {
        try writeSnapshot(passcode: [true], at: instant("2026-10-10", hour: 12))
        let resolved = TrendStore.resolvingMobile(
            [day("2026-10-10", macs: 5, scope: Self.mobileOut), day("2026-10-10", macs: 5)],
            dataDir: dataDir, staleDays: 30)
        XCTAssertEqual(resolved.map { $0.mobile != nil }, [false, true])
    }

    func testScopedDaysDoNotUseUpTheDaysTheBackfillReads() throws {
        var summaries: [DailySummary] = []
        for offset in 0...TrendStore.mobileBackfillMaxDays {
            let date = try instant("2026-09-01", hour: 12 + Double(offset) * 24)
            try writeSnapshot(passcode: [true], at: date)
            summaries.append(day(
                SummaryJSONParser.dateFormatter.string(from: date), macs: 5,
                scope: offset == 0 ? nil : Self.mobileOut))
        }
        XCTAssertEqual(backfill(summaries).keys.sorted(), ["2026-09-01"])
    }

    func testAScopedDayShowsAsAGapInTrendsAndInOverviewHealth() throws {
        // Enough stale devices for the built-in level to be crossed.
        let devices = Array(repeating: true, count: IssueRule.minimumStaleDevices)
        try writeSnapshot(passcode: devices, at: instant("2026-12-09", hour: 12))
        try writeSnapshot(passcode: devices, at: instant("2026-12-10", hour: 12))
        let resolved = TrendStore.resolvingMobile(
            [day("2026-12-09", macs: 5), day("2026-12-10", macs: 5, scope: Self.mobileOut)],
            dataDir: dataDir, staleDays: 30)
        let store = TrendStore(summaries: resolved)
        XCTAssertTrue(store.currentPoints(metric: .mobileManaged).isEmpty, "a gap, not a figure")
        XCTAssertEqual(store.points(metric: .mobileManaged).count, 1, "a gap, not zero")
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        let health = OverviewHealth.build(summaries: resolved, rules: [], products: products)
        XCTAssertFalse(health.crossed.contains { $0.figure == .staleDevices })
        XCTAssertEqual(
            health.notMeasured.first { $0.figure == .staleDevices }?.state,
            .notMeasured(lastMeasured: "2026-12-09"))
    }

    // MARK: - The share behind a point

    /// `share(_:in:)` reads the four mobile shares, their platform lines and the two match
    /// shares; the three "behind" figures are stored as shares but drawn as counts of Macs.
    func testShareReaderCoversSixShareFiguresAndNotTheBehindCounts() throws {
        var mobile = MobileSummary(
            managed: 30, unmanaged: 0, supervised: .init(met: 3, of: 4),
            passcode: .init(met: 5, of: 6), dataProtection: .init(met: 7, of: 8),
            osCurrent: .init(met: 1, of: 2), stale: 4, jailbroken: 1)
        mobile.platforms = ["iPadOS": iPadEntry]
        let summary = DailySummary(
            date: "2026-10-19", totalDevices: 5, fileVaultPct: 90, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobile: mobile,
            protectMatched: .init(met: 2499, of: 2500),
            protectSignaturesBehind: .init(met: 3, of: 2500),
            protectAgentBehind: .init(met: 4, of: 2500),
            protectDisconnected: .init(met: 5, of: 2500),
            securityCloudMatched: .init(met: 1129, of: 2000))
        let expected: [(TrendSeries.Metric, MobileSummary.Share?)] = [
            (.mobileSupervised, .init(met: 3, of: 4)), (.mobilePasscode, .init(met: 5, of: 6)),
            (.mobileDataProtection, .init(met: 7, of: 8)), (.mobileOSCurrent, .init(met: 1, of: 2)),
            (.mobilePlatform("iPadOS", .supervised), .init(met: 9, of: 12)),
            (.mobilePlatform("iPadOS", .osCurrent), .init(met: 4, of: 8)),
            (.protectMatched, .init(met: 2499, of: 2500)),
            (.securityCloudMatched, .init(met: 1129, of: 2000)),
            (.mobileManaged, nil), (.mobileStale, nil), (.mobileJailbroken, nil),
            (.mobilePlatform("iPadOS", .stale), nil), (.mobilePlatform("tvOS", .passcode), nil),
            (.protectSignaturesBehind, nil), (.protectAgentBehind, nil),
            (.protectDisconnected, nil), (.fileVault, nil),
        ]
        for (metric, share) in expected {
            XCTAssertEqual(TrendStore.share(metric, in: summary), share, metric.rawValue)
        }
        let store = TrendStore(summaries: [summary], range: .all)
        for (metric, share) in expected where share != nil {
            XCTAssertEqual(store.points(metric: metric).map(\.share), [share], metric.rawValue)
        }
    }
}
