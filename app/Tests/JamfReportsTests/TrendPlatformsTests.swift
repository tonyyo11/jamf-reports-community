import XCTest
@testable import JamfReports

/// The platforms a Trends history holds, in heading order (spec 1.3): the union over all loaded
/// history, counted from one reference summary each.
@MainActor
final class TrendPlatformsTests: XCTestCase {

    private nonisolated(unsafe) var root: URL!
    private nonisolated(unsafe) var anchor = Date()
    /// Unique per test: the mobile backfill remembers a decoded snapshot by file path.
    private let profile = "trendplat-" + String(UUID().uuidString.lowercased().prefix(8))

    override func setUpWithError() throws {
        try super.setUpWithError()
        anchor = GoldenFleetClock.anchorNoon()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-TrendPlat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: - Builders (through the app's own writers)

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func devices(_ word: String?, _ count: Int) -> [MobileSummary.Device] {
        (0..<count).map { _ in MobileSummary.Device(managed: true, platform: word) }
    }

    /// One day: `macs` Macs and the mobile block `MobileSummary.build` writes for `mobile`.
    private func day(
        _ date: String, macs: Int = 0, source: String = "jamf-cli",
        mobile: [MobileSummary.Device]? = nil
    ) -> DailySummary {
        let block = mobile.flatMap {
            MobileSummary.build($0, latestByFeed: [:], staleDays: 30, now: now)
        }
        return DailySummary(
            date: date, totalDevices: macs, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: source, mobileDeviceCount: block?.managed, mobile: block)
    }

    private func keys(_ summaries: [DailySummary]) -> [String] {
        TrendPlatforms.ordered(summaries).map(\.key)
    }

    // MARK: - Union over history

    func testUnionOverHistoryKeepsHeadingsWhenTheNewestDayHasNoMobileBlock() {
        let summaries = [
            day("2026-10-18", macs: 5, mobile: devices("iPadOS", 3) + devices("iOS", 2)),
            day("2026-10-19", macs: 10),
        ]
        XCTAssertEqual(Set(keys(summaries)), ["macOS", "iPadOS", "iOS"])
    }

    func testPreviousDaysCountsKeepTheOrder() {
        let summaries = [
            day("2026-10-18", macs: 5, mobile: devices("iPadOS", 900)),
            day("2026-10-19", macs: 40),
        ]
        XCTAssertEqual(TrendPlatforms.ordered(summaries), [
            TrendPlatform(key: "iPadOS", devices: 900), TrendPlatform(key: "macOS", devices: 40),
        ], "a newest day with no mobile block does not zero the platforms")
    }

    func testAPlatformThatWentToZeroKeepsItsHeadingAndSortsLast() {
        let summaries = [
            day("2026-10-18", mobile: devices("iPadOS", 4) + devices("tvOS", 9)),
            day("2026-10-19", mobile: devices("iPadOS", 4)),
        ]
        XCTAssertEqual(TrendPlatforms.ordered(summaries), [
            TrendPlatform(key: "iPadOS", devices: 4), TrendPlatform(key: "tvOS", devices: 0),
        ])
    }

    // MARK: - Which words are headings

    func testUnknownWordIsDroppedAndOtherKept() {
        let summaries = [day("2026-10-19", mobile:
            devices("iPadOS", 3) + devices(nil, 2) + devices("unknown", 5))]
        XCTAssertEqual(keys(summaries), ["iPadOS", "Other"])
    }

    func testSixKeysAllAppearNoCap() {
        let words = ["iPadOS", "iOS", "tvOS", "visionOS", "watchOS"]
        let summaries = [day("2026-10-19", macs: 1, mobile:
            words.flatMap { devices($0, 2) } + devices(nil, 2))]
        XCTAssertEqual(keys(summaries).count, 7)
        XCTAssertEqual(Set(keys(summaries)), Set(["macOS", "Other"] + words))
    }

    func testALowercaseOrMacOSKeyIsDropped() {
        let summaries = [day("2026-10-19", mobile:
            devices("iPadOS", 1) + devices("ipados", 3) + devices("macOS", 4)
            + devices("IOS", 2))]
        XCTAssertEqual(keys(summaries), ["iPadOS"])
    }

    func testADroppedKeyAddsNothing() {
        let with = day("2026-10-19", macs: 3, mobile: devices("iOS", 2) + devices("ipados", 7))
        let without = day("2026-10-19", macs: 3, mobile: devices("iOS", 2))
        XCTAssertEqual(TrendPlatforms.ordered([with]), TrendPlatforms.ordered([without]))
    }

    // MARK: - Order

    func testIPadOSBeforeIOSOnATie() {
        let summaries = [day("2026-10-19", mobile: devices("iOS", 5) + devices("iPadOS", 5))]
        XCTAssertEqual(keys(summaries), ["iPadOS", "iOS"])
    }

    func testMacOSWinsATie() {
        let summaries = [day("2026-10-19", macs: 5, mobile: devices("iPadOS", 5))]
        XCTAssertEqual(keys(summaries), ["macOS", "iPadOS"])
    }

    func testOtherIsLast() {
        let summaries = [day("2026-10-19", mobile:
            devices(nil, 5) + devices("watchOS", 5) + devices("visionOS", 5))]
        XCTAssertEqual(keys(summaries), ["visionOS", "watchOS", "Other"])
    }

    func testMobileOnlyHasNoMacEntry() {
        let summaries = [day("2026-10-19", macs: 0, mobile: devices("iPadOS", 2))]
        XCTAssertEqual(keys(summaries), ["iPadOS"])
    }

    func testMoreDevicesFirstAcrossMacsAndMobile() {
        let summaries = [day("2026-10-19", macs: 7, mobile:
            devices("iOS", 20) + devices("iPadOS", 3))]
        XCTAssertEqual(keys(summaries), ["iOS", "macOS", "iPadOS"])
    }

    func testNoSummariesListNothing() {
        XCTAssertEqual(TrendPlatforms.ordered([]), [])
    }

    // MARK: - The store reads it

    func testAStoreBuiltFromSummariesHasItsPlatformsAtOnce() {
        let store = TrendStore(summaries: [
            day("2026-10-19", macs: 4, mobile: devices("iPadOS", 6)),
        ])
        XCTAssertEqual(store.platforms.map(\.key), ["iPadOS", "macOS"])
    }

    func testPlatformsCoverAllHistoryNotTheShownRange() {
        let store = TrendStore(summaries: [
            day("2026-01-05", mobile: devices("tvOS", 2)),
            day("2026-10-19", mobile: devices("iPadOS", 6)),
        ], range: .w4)
        XCTAssertEqual(store.filteredSummaries.count, 1)
        XCTAssertEqual(store.platforms.map(\.key), ["iPadOS", "tvOS"])
    }

    func testAProfileSwitchClearsThePlatforms() {
        let store = TrendStore(summaries: [day("2026-10-19", mobile: devices("iPadOS", 6))])
        let generation = store.beginLoading()
        store.apply(
            TrendStore.TrendSnapshot(
                summaries: [day("2026-10-19", mobile: devices("iPadOS", 6))],
                latestSnapshotDate: nil, hasEverFetchedLive: true, bandSeries: [:],
                baselineNames: []),
            profile: profile, range: .all, generation: generation)
        XCTAssertEqual(store.platforms.map(\.key), ["iPadOS"])
        store.clearForProfileSwitch(to: "another-" + profile)
        XCTAssertEqual(store.platforms, [])
    }

    /// The first phase loads a day with no mobile block; the backfill reads that day's own
    /// `mobile-devices-list` snapshot and the headings appear.
    func testPlatformsUpdateAfterBackfillAddsDays() async throws {
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        let dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let summariesDir = workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        let when = GoldenFleetClock.timestamp(
            dayOffset: -1, hour: 9, minute: 0, relativeTo: anchor)
        let date = GoldenFleetClock.daySummaryString(when)
        try JSONSerialization.data(withJSONObject: [
            "date": date, "totalDevices": 0, "source": "jamf-cli",
        ]).write(to: summariesDir.appendingPathComponent("summary_\(date).json"))
        let rows: [[String: Any]] = ["iPad13,1", "iPhone14,2"].enumerated().map { index, model in
            ["mobileDeviceId": "\(index)", "deviceType": "iOS",
             "hardware": ["modelIdentifier": model],
             "general": ["managed": true, "osVersion": "18.7.8"],
             "security": ["passcodeCompliant": true]]
        }
        _ = try GoldenFleetWorkspace.writeSnapshot(
            kind: MobileFleetService.deviceKind, dataDir: dataDir, at: when, rows: rows)

        let store = TrendStore()
        let generation = store.beginLoading()
        store.apply(
            TrendStore.computeSnapshot(profile: profile), profile: profile, range: .all,
            generation: generation)
        XCTAssertEqual(store.platforms, [])

        await store.backfillHistory(profile: profile)

        XCTAssertEqual(Set(store.platforms.map(\.key)), ["iPadOS", "iOS"])
    }

    // MARK: - Jamf School

    /// No captured School row for an Apple TV exists yet, so the word is synthetic.
    func testASchoolSummaryWithATvOSWordListsTvOS() {
        let summaries = [day("2026-10-19", source: "jamf-school", mobile:
            devices("iOS", 4) + devices("tvOS", 2))]
        XCTAssertEqual(TrendPlatforms.ordered(summaries), [
            TrendPlatform(key: "iOS", devices: 4), TrendPlatform(key: "tvOS", devices: 2),
        ])
    }

    // MARK: - Lens choices (spec 2.1, 2.6)

    func testLensChoicesDropsAPlatformWithNoDevices() {
        let summaries = [
            day("2026-10-18", mobile: devices("iPadOS", 4) + devices("tvOS", 9)),
            day("2026-10-19", mobile: devices("iPadOS", 4)),
        ]
        XCTAssertEqual(TrendPlatforms.ordered(summaries).map(\.key), ["iPadOS", "tvOS"])
        XCTAssertEqual(TrendPlatforms.lensChoices(TrendPlatforms.ordered(summaries)), [.iPadOS])
    }

    func testLensChoicesDropsOtherAndKeepsOrder() {
        let summaries = [day("2026-10-19", macs: 2, mobile:
            devices("iOS", 6) + devices(nil, 9) + devices("iPadOS", 4))]
        XCTAssertEqual(TrendPlatforms.ordered(summaries).map(\.key),
                       ["Other", "iOS", "iPadOS", "macOS"], "Other heads by its devices")
        XCTAssertEqual(
            TrendPlatforms.lensChoices(TrendPlatforms.ordered(summaries)), [.iOS, .iPadOS, .macOS])
    }

    func testLensChoicesKeepsMacOSAboveZero() {
        let summaries = [day("2026-10-19", macs: 3, mobile: devices("iPadOS", 1))]
        XCTAssertEqual(
            TrendPlatforms.lensChoices(TrendPlatforms.ordered(summaries)), [.macOS, .iPadOS])
        XCTAssertEqual(TrendPlatforms.lensChoices(
            [TrendPlatform(key: "macOS", devices: 0)]), [])
    }

    func testAPlatformAtZeroDoesNotCountTowardTheTwo() {
        let summaries = [
            day("2026-10-18", mobile: devices("iPadOS", 4) + devices("tvOS", 9)),
            day("2026-10-19", mobile: devices("iPadOS", 4)),
        ]
        let store = WorkspaceStore(
            demoMode: true, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] })
        store.revalidateLens(
            platforms: TrendPlatforms.lensChoices(TrendPlatforms.ordered(summaries)),
            for: store.profile)
        XCTAssertEqual(store.lensPlatforms.count, 1)
        XCTAssertFalse(store.showsPlatformLens)
    }
}
