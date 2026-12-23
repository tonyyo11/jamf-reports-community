import XCTest

@testable import JamfReports

/// What a platform choice does to the Jamf Pro Overview's cards and sections: one pure rule
/// (`OverviewLens`), so the cards drawn and the names listed as left out cannot disagree.
@MainActor
final class OverviewLensTests: XCTestCase {
    typealias Metric = TrendSeries.Metric

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private let sixMacCards: [Metric] = [
        .stability, .compliance, .fileVault, .osCurrent, .stale, .patch,
    ]

    private func lines(_ word: String, _ figures: [TrendSeries.MobileFigure]) -> Set<Metric> {
        Set(figures.map { .mobilePlatform(word, $0) })
    }

    private func result(
        _ shown: [Metric], lens: DevicePlatform?, offered: Set<Metric> = []
    ) -> OverviewLens.Result {
        OverviewLens.cards(shown: shown, lens: lens, offered: offered)
    }

    // MARK: - cards

    func testNoLensIsTheIdentity() {
        let shown: [Metric] =
            sixMacCards + [.mobileOSCurrent, .protectComputers, .lapsPending, .jamfProNotifications]

        let out = result(shown, lens: nil)

        XCTAssertEqual(out.cards.map(\.shown), shown)
        XCTAssertEqual(out.cards.map(\.drawn), shown)
        XCTAssertEqual(out.cards.compactMap(\.note), [])
        XCTAssertEqual(out.leftOut, [])
    }

    func testAMobileCardSwapsToTheChosenPlatformsLineWhenItIsOffered() {
        let out = result(
            [.mobileManaged, .mobileOSCurrent], lens: .iPadOS,
            offered: lines("iPadOS", [.managed, .osCurrent]))

        XCTAssertEqual(out.cards.map(\.shown), [.mobileManaged, .mobileOSCurrent])
        XCTAssertEqual(out.cards.map(\.drawn), [
            .mobilePlatform("iPadOS", .managed), .mobilePlatform("iPadOS", .osCurrent),
        ])
        XCTAssertEqual(out.cards.compactMap(\.note), [], "a swapped card carries no note")
    }

    func testAMobileCardStaysAllMobileWithTheNoteWhenItsLineIsNotOffered() {
        // tvOS has no OS-current line here (no release feed), but does offer passcode.
        let out = result(
            [.mobileOSCurrent, .mobilePasscode], lens: .tvOS,
            offered: lines("tvOS", [.passcode]))

        XCTAssertEqual(out.cards.map(\.drawn), [
            .mobileOSCurrent, .mobilePlatform("tvOS", .passcode),
        ])
        XCTAssertEqual(out.cards.map(\.note), [.coversAllMobile, nil])
        XCTAssertEqual(out.leftOut, [])
    }

    func testAMobileCardOfAnotherPlatformsOfferIsNotBorrowed() {
        let out = result([.mobileManaged], lens: .tvOS, offered: lines("iPadOS", [.managed]))
        XCTAssertEqual(out.cards.map(\.drawn), [.mobileManaged])
        XCTAssertEqual(out.cards.map(\.note), [.coversAllMobile])
    }

    func testMacLapsAndProtectCardsAreLeftOutUnderAMobileLens() {
        let shown: [Metric] = sixMacCards + [
            .lapsPending, .appInstallersAtLevel, .patchPoliciesAtLevel, .protectComputers,
            .protectOpenAlerts, .managedDevices, .agent("Falcon"),
        ]

        let out = result(shown, lens: .iOS)

        XCTAssertEqual(out.cards, [])
        XCTAssertEqual(out.leftOut, shown)
    }

    func testServerAndSecurityCloudCardsStayWithTheirNotes() {
        for lens in [DevicePlatform.iPadOS, .macOS] {
            let out = result([.jamfProNotifications, .securityCloudHighRisk], lens: lens)

            XCTAssertEqual(out.cards.map(\.drawn), [.jamfProNotifications, .securityCloudHighRisk])
            XCTAssertEqual(
                out.cards.map(\.note), [.coversEveryPlatform, .coversSecurityCloud],
                "\(lens)")
            XCTAssertEqual(out.leftOut, [])
        }
    }

    func testUnderTheMacOSLensMobileCardsAreLeftOutAndMacCardsStay() {
        let shown: [Metric] =
            sixMacCards + [.lapsPending, .protectComputers, .mobileManaged, .mobilePasscode]

        let out = result(shown, lens: .macOS, offered: lines("iPadOS", [.managed]))

        XCTAssertEqual(
            out.cards.map(\.drawn), sixMacCards + [.lapsPending, .protectComputers])
        XCTAssertEqual(out.cards.compactMap(\.note), [])
        XCTAssertEqual(out.leftOut, [.mobileManaged, .mobilePasscode])
    }

    func testAPlatformLineStaysOnlyUnderItsOwnPlatform() {
        let line = Metric.mobilePlatform("iPadOS", .managed)

        XCTAssertEqual(result([line], lens: .iPadOS).cards.map(\.drawn), [line])
        XCTAssertEqual(result([line], lens: .iOS).leftOut, [line])
        XCTAssertEqual(result([line], lens: .macOS).leftOut, [line])
    }

    func testLeftOutNamesAreTheCardsTheLineCounts() {
        let out = result(sixMacCards + [.mobileManaged], lens: .iPadOS)

        XCTAssertEqual(out.leftOut, sixMacCards)
        XCTAssertEqual(out.cards.map(\.shown), [.mobileManaged])
    }

    // MARK: - the line

    func testNotShownLineNamesSectionsAndCardCount() {
        let line = OverviewLens.notShownLine(
            lens: .iPadOS,
            sections: [.changes, .managedDevices, .scoreCards, .osDistribution,
                       .mobileDevices, .topFailingRules, .securityAgents],
            cards: 6)

        XCTAssertEqual(
            line,
            "Not shown for iPadOS: macOS Distribution, Top Failing Rules, Security Agents, "
                + "and 6 Mac score cards")
    }

    func testNotShownLineUnderMacOSNamesMobileSectionAndCards() {
        let line = OverviewLens.notShownLine(
            lens: .macOS, sections: [.osDistribution, .mobileDevices], cards: 1)

        XCTAssertEqual(line, "Not shown for macOS: Mobile Devices and 1 mobile score card")
    }

    func testNotShownLineIsNilWhenNothingIsLeftOut() {
        XCTAssertNil(OverviewLens.notShownLine(
            lens: .iPadOS, sections: [.changes, .managedDevices, .scoreCards], cards: 0))
        XCTAssertNil(OverviewLens.notShownLine(lens: .macOS, sections: [], cards: 0))
    }

    // MARK: - the Devices tile

    private func platformsFigures() -> [String: MobileSummary]? {
        let devices = (0..<3).map { _ in MobileSummary.Device(managed: true, platform: "iPadOS") }
            + (0..<2).map { _ in MobileSummary.Device(managed: true, platform: "iOS") }
        return MobileSummary.build(devices, latestByFeed: [:], staleDays: 30, now: now)?.platforms
    }

    func testDevicesCountIsTotalForMacOSAndThePlatformsDevicesForMobile() {
        let platforms = platformsFigures()

        XCTAssertEqual(
            OverviewLens.devicesCount(lens: .macOS, totalDevices: 40, platforms: platforms), 40)
        XCTAssertEqual(
            OverviewLens.devicesCount(lens: .iPadOS, totalDevices: 40, platforms: platforms), 3)
        XCTAssertEqual(
            OverviewLens.devicesCount(lens: .iOS, totalDevices: 40, platforms: platforms), 2)
    }

    func testDevicesCountIsNilNotZeroWhenTheEntryIsAbsent() {
        XCTAssertNil(OverviewLens.devicesCount(
            lens: .tvOS, totalDevices: 40, platforms: platformsFigures()))
        XCTAssertNil(OverviewLens.devicesCount(lens: .iPadOS, totalDevices: 40, platforms: nil))
        XCTAssertNil(OverviewLens.devicesCount(lens: .macOS, totalDevices: nil, platforms: nil))
    }

    func testFormFactorsKeepOnlyThePlatformsOwnType() {
        let forms = ["iPad": 12, "iPhone": 3, "Apple TV": 2, "Vision Pro": 1, "Other": 4]

        XCTAssertEqual(OverviewLens.formFactors(forms, lens: .iPadOS), ["iPad": 12])
        XCTAssertEqual(OverviewLens.formFactors(forms, lens: .iOS), ["iPhone": 3])
        XCTAssertEqual(OverviewLens.formFactors(forms, lens: .tvOS), ["Apple TV": 2])
        XCTAssertEqual(OverviewLens.formFactors(forms, lens: .visionOS), ["Vision Pro": 1])
        XCTAssertNil(OverviewLens.formFactors(nil, lens: .iPadOS))
    }

    // MARK: - the links

    func testDevicesTileOpensThePlatformWithTheFigureItShows() {
        let query = OverviewView.devicesTileQuery(
            opensDeviceList: true, lens: .iPadOS, count: 3)

        XCTAssertEqual(query?.platforms, [.iPadOS])
        XCTAssertEqual(query?.shown, ShownFigure(count: 3, figure: .fleet))
        XCTAssertEqual(OverviewView.devicesTileQuery(opensDeviceList: true), DeviceQuery())
        XCTAssertNil(OverviewView.devicesTileQuery(opensDeviceList: false, lens: .iPadOS, count: 3))
    }

    func testMobileCardOpensOnlyTheChosenPlatform() {
        XCTAssertEqual(
            OverviewView.mobileListQuery(opensDeviceList: true, platforms: [.tvOS])?.platforms,
            [.tvOS])
        XCTAssertEqual(
            OverviewView.mobileListQuery(opensDeviceList: true)?.platforms, DevicePlatform.mobile)
    }

    func testMobileTilesOpenOnlyTheChosenPlatform() {
        let devices = (0..<3).map { _ in MobileSummary.Device(managed: true, platform: "iPadOS") }
        let figures = MobileSummary.build(devices, latestByFeed: [:], staleDays: 30, now: now)
        let tiles = figures?.platforms?["iPadOS"]?.overviewTiles(
            format: .standard, formFactors: nil, platforms: [.iPadOS]) ?? []

        let queries = tiles.compactMap(\.query)
        XCTAssertFalse(queries.isEmpty)
        XCTAssertTrue(queries.allSatisfy { $0.platforms == [.iPadOS] })
        let all = figures?.overviewTiles(format: .standard, formFactors: nil).compactMap(\.query)
        XCTAssertTrue(all?.allSatisfy { $0.platforms == DevicePlatform.mobile } ?? false)
    }

    // MARK: - the inverse

    func testMobileFigureInverseRoundTripsForAllSevenFigures() {
        XCTAssertEqual(TrendSeries.MobileFigure.allCases.count, 7)
        for figure in TrendSeries.MobileFigure.allCases {
            XCTAssertEqual(TrendSeries.MobileFigure(metric: figure.metric), figure)
        }
    }

    func testMobileFigureInverseIsNilForAnythingButTheSevenMobileMetrics() {
        for metric in Metric.allCases + Metric.protectMetrics
            + [.mobilePlatform("iPadOS", .managed)] {
            XCTAssertNil(TrendSeries.MobileFigure(metric: metric), metric.rawValue)
        }
    }

    // MARK: - the notes

    func testNotesReadAsTheSpecWordsThem() {
        XCTAssertEqual(OverviewLens.Note.coversAllMobile.text, "Covers all mobile devices")
        XCTAssertEqual(
            OverviewLens.Note.coversSecurityCloud.text,
            "Covers Security Cloud devices on every platform")
        XCTAssertEqual(OverviewLens.Note.coversEveryPlatform.text, "Covers every platform")
    }
}
