import Foundation
import XCTest
@testable import JamfReports

/// The platform lens lives in memory on `WorkspaceStore`: it and the list the control offers
/// are cleared by every route to another workspace, and the list is the Trends platform list.
@MainActor
final class WorkspaceStorePlatformLensTests: XCTestCase {

    private let prod = "meridian-prod"
    private let edu = "meridianedu"
    private let sandbox = "meridian-sandbox"
    private let msp = "meridian-msp"
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private nonisolated(unsafe) var savedCards: String?

    override func setUp() {
        super.setUp()
        savedCards = UserDefaults.standard.string(forKey: WorkspaceStore.scoreCardsKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
        // The score-card selection persists to UserDefaults; put back what a test found.
        if let savedCards {
            UserDefaults.standard.set(savedCards, forKey: WorkspaceStore.scoreCardsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: WorkspaceStore.scoreCardsKey)
        }
        super.tearDown()
    }

    private func demoStore() -> WorkspaceStore {
        WorkspaceStore(
            demoMode: true, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] })
    }

    private func devices(_ word: String, _ count: Int) -> [MobileSummary.Device] {
        (0..<count).map { _ in MobileSummary.Device(managed: true, platform: word) }
    }

    private func day(
        _ date: String, macs: Int = 0, mobile: [MobileSummary.Device]? = nil
    ) -> DailySummary {
        let block = mobile.flatMap {
            MobileSummary.build($0, latestByFeed: [:], staleDays: 30, now: now)
        }
        return DailySummary(
            date: date, totalDevices: macs, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: block?.managed, mobile: block)
    }

    /// What an Overview load reports after it reads `summaries`.
    private func report(_ summaries: [DailySummary], to store: WorkspaceStore) {
        store.revalidateLens(
            platforms: TrendPlatforms.lensChoices(TrendPlatforms.ordered(summaries)),
            for: store.profile)
    }

    private func mixedDay() -> [DailySummary] {
        [day("2026-10-19", macs: 5, mobile: devices("iPadOS", 3) + devices("iOS", 2))]
    }

    private func chooseIPadOS(in store: WorkspaceStore) {
        report(mixedDay(), to: store)
        store.platformLens = .iPadOS
        XCTAssertEqual(store.lensPlatforms, [.macOS, .iPadOS, .iOS])
    }

    // MARK: - What clears the lens and the list

    func testSetProfileClearsLensAndList() {
        let store = demoStore()
        chooseIPadOS(in: store)

        store.setProfile(edu)

        XCTAssertEqual(store.profile, edu)
        XCTAssertNil(store.platformLens)
        XCTAssertEqual(store.lensPlatforms, [])
    }

    func testSetProfileToTheSameNameKeepsThem() {
        let store = demoStore()
        chooseIPadOS(in: store)

        store.setProfile(store.profile)

        XCTAssertEqual(store.platformLens, .iPadOS)
        XCTAssertEqual(store.lensPlatforms.count, 3)
    }

    func testSetDemoModeInAndOutClearsBoth() {
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] })
        chooseIPadOS(in: store)

        store.setDemoMode(true)
        XCTAssertTrue(store.demoMode)
        XCTAssertNil(store.platformLens)
        XCTAssertEqual(store.lensPlatforms, [])

        chooseIPadOS(in: store)
        // The flip out is the property itself: `setDemoMode(false)` reloads from this Mac's
        // jamf-cli profiles, which a test cannot rely on, and ends in `reloadFromDisk`.
        store.demoMode = false
        XCTAssertNil(store.platformLens)
        XCTAssertEqual(store.lensPlatforms, [])
    }

    func testReloadFromDiskFallingBackToDemoClears() {
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] },
            discoverProfiles: { [] })
        chooseIPadOS(in: store)
        XCTAssertFalse(store.demoMode)

        store.reloadFromDisk()

        XCTAssertTrue(store.demoMode)
        XCTAssertNil(store.platformLens)
        XCTAssertEqual(store.lensPlatforms, [])
    }

    // MARK: - revalidateLens

    func testRevalidateKeepsALensStillInTheList() {
        let store = demoStore()
        chooseIPadOS(in: store)

        report(mixedDay(), to: store)

        XCTAssertEqual(store.platformLens, .iPadOS)
    }

    func testRevalidateClearsALensWhosePlatformLeft() {
        let store = demoStore()
        chooseIPadOS(in: store)

        report([day("2026-10-20", macs: 5, mobile: devices("iOS", 2))], to: store)

        XCTAssertNil(store.platformLens)
        XCTAssertEqual(store.lensPlatforms, [.macOS, .iOS])
    }

    func testRevalidateForAnotherProfileIsIgnored() {
        let store = demoStore()
        let loaded = store.profile
        store.setProfile(edu)

        store.revalidateLens(platforms: [.macOS, .iPadOS], for: loaded)

        XCTAssertEqual(store.lensPlatforms, [], "a load that finished after a switch")
    }

    func testANewestDayWithNoMobileBlockDoesNotClearIPadOS() {
        let store = demoStore()
        report([
            day("2026-10-18", macs: 5, mobile: devices("iPadOS", 3)),
            day("2026-10-19", macs: 5),
        ], to: store)
        store.platformLens = .iPadOS

        report([
            day("2026-10-18", macs: 5, mobile: devices("iPadOS", 3)),
            day("2026-10-19", macs: 5),
        ], to: store)

        XCTAssertEqual(store.platformLens, .iPadOS)
        XCTAssertEqual(store.lensPlatforms, [.macOS, .iPadOS])
    }

    func testNothingIsWrittenToUserDefaults() {
        let store = demoStore()
        let before = Set(UserDefaults.standard.dictionaryRepresentation().keys)

        chooseIPadOS(in: store)
        store.platformLens = .iOS
        store.revalidateLens(platforms: [.macOS], for: store.profile)

        let added = Set(UserDefaults.standard.dictionaryRepresentation().keys)
            .subtracting(before)
        XCTAssertEqual(added, [])
        XCTAssertNil(UserDefaults.standard.object(forKey: "platformLens"))
    }

    // MARK: - Demo fleets

    func testDemoWorkspaceListsTheDemoFleetsPlatforms() {
        let store = demoStore()
        XCTAssertEqual(store.profile, prod)

        store.revalidateLens(
            platforms: TrendPlatforms.lensChoices(DemoData.platforms(for: prod)), for: prod)

        XCTAssertTrue(store.lensPlatforms.contains(.macOS))
        XCTAssertTrue(store.lensPlatforms.contains(.iPadOS))
        XCTAssertEqual(store.lensPlatforms.count,
                       DemoData.platforms(for: prod).filter { $0.devices > 0 }
                        .filter { $0.key != TrendPlatforms.otherKey }.count)
    }

    // MARK: - The visibility rule (spec 2.6)

    func testShowsPlatformLensForAMixedWorkspace() {
        let store = demoStore()
        report(mixedDay(), to: store)
        XCTAssertTrue(store.showsPlatformLens)
    }

    func testShowsPlatformLensIsHiddenForMacsOnly() {
        let store = demoStore()
        report([day("2026-10-19", macs: 9)], to: store)
        XCTAssertFalse(store.showsPlatformLens)
        store.setProfile(sandbox)
        store.revalidateLens(
            platforms: TrendPlatforms.lensChoices(DemoData.platforms(for: sandbox)), for: sandbox)
        XCTAssertFalse(store.showsPlatformLens, "the macs-only demo workspace")
    }

    func testShowsPlatformLensIsHiddenForOneMobilePlatform() {
        let store = demoStore()
        report([day("2026-10-19", mobile: devices("iPadOS", 4))], to: store)
        XCTAssertEqual(store.lensPlatforms, [.iPadOS])
        XCTAssertFalse(store.showsPlatformLens)
    }

    func testShowsPlatformLensIsHiddenForProtectOnly() {
        let store = demoStore()
        store.revalidateLens(platforms: [], for: store.profile)
        XCTAssertFalse(store.showsPlatformLens)
    }

    func testShowsPlatformLensForSchoolWithTwoPlatforms() {
        let store = demoStore()
        store.setProfile(edu)
        store.revalidateLens(
            platforms: TrendPlatforms.lensChoices(DemoData.platforms(for: edu)), for: edu)
        XCTAssertGreaterThanOrEqual(store.lensPlatforms.count, 2)
        XCTAssertTrue(store.showsPlatformLens)
    }

    // MARK: - The lens never edits the stored score cards (spec 2.3)

    private func scoreCardsString() -> String? {
        UserDefaults.standard.string(forKey: WorkspaceStore.scoreCardsKey)
    }

    func testSettingTheLensNeverEditsTheStoredSelection() {
        let store = demoStore()
        let cardsBefore = store.selectedScoreCards
        let storedBefore = scoreCardsString()

        chooseIPadOS(in: store)
        XCTAssertEqual(store.selectedScoreCards, cardsBefore)
        XCTAssertEqual(scoreCardsString(), storedBefore)

        store.platformLens = nil
        XCTAssertEqual(store.selectedScoreCards, cardsBefore)
        XCTAssertEqual(scoreCardsString(), storedBefore)
    }

    func testMovingOrTogglingACardUnderALensStoresNoPlatformValue() throws {
        let store = demoStore()
        chooseIPadOS(in: store)
        let cards = store.selectedScoreCards
        let first = try XCTUnwrap(cards.first)
        let last = try XCTUnwrap(cards.last)

        store.moveScoreCard(first, to: last)
        store.setScoreCard(.mobileManaged, shown: true)
        store.setScoreCard(.mobileManaged, shown: false)

        XCTAssertFalse(store.selectedScoreCards.contains(where: \.isPlatformLine))
        XCTAssertFalse(
            (scoreCardsString() ?? "").contains(TrendSeries.Metric.platformPrefix))
    }

    func testALensStaysOnlyWhileTheControlIsOffered() {
        let store = demoStore()
        chooseIPadOS(in: store)

        // The workspace now holds one platform: no control to clear a lens, so no lens.
        report([day("2026-10-20", mobile: devices("iPadOS", 3))], to: store)

        XCTAssertEqual(store.lensPlatforms, [.iPadOS])
        XCTAssertNil(store.platformLens)
    }
}
