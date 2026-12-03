import XCTest
@testable import JamfReports

/// Apple TV and Vision Pro are judged against SOFA's tvOS and visionOS feeds, each device against
/// its own platform's feed and never a bare major (iOS, tvOS and visionOS all have a 26 and a
/// 27). The feeds are the captured ones in `Fixtures/sofa-captured`.
final class MobileOSFeedCurrencyTests: XCTestCase {

    private let now = ISO8601DateFormatter().date(from: "2026-12-02T12:00:00Z") ?? Date()

    private func rows(_ platform: String, dir: String) -> [SOFAFeedService.OSFamilyRow] {
        SOFAFeedService.load(
            from: TestFixtures.dir(dir).appendingPathComponent("\(platform)_data_feed.json"),
            platform: platform, referenceDate: now)
    }

    /// iOS from the hand-made feed (26.5, 18.7.8), tvOS (27.2.1, 26.6.1) and visionOS (27.2.1,
    /// 26.6.1, 2.6) as SOFA published them on 2026-12-02.
    private var latest: [String: [Int: String]] {
        SOFAFeedService.mobileLatestByMajor(
            rows("ios", dir: "sofa") + rows("tvos", dir: "sofa-captured")
                + rows("visionos", dir: "sofa-captured"))
    }

    private func item(_ identifier: String, _ version: String) throws -> MobileDeviceInventoryItem {
        let json = #"{"hardware":{"modelIdentifier":"\#(identifier)"},"#
            + #""general":{"osVersion":"\#(version)","managed":true}}"#
        return try JSONDecoder().decode(MobileDeviceInventoryItem.self, from: Data(json.utf8))
    }

    func testTheCapturedFeedsDecodeWithTheirFamilyNamesAndDates() {
        let tv = rows("tvos", dir: "sofa-captured")
        XCTAssertEqual(tv.map(\.osFamily), ["tvOS 27", "tvOS 26"])
        XCTAssertEqual(tv.map(\.platform), ["tvOS", "tvOS"])
        XCTAssertNotNil(tv.first?.daysSinceRelease, "a full timestamp parses")
        let vision = rows("visionos", dir: "sofa-captured")
        XCTAssertEqual(vision.map(\.osFamily), ["visionOS 27", "visionOS 26", "visionOS 2"])
        XCTAssertEqual(vision.map(\.platform), ["visionOS", "visionOS", "visionOS"])
        XCTAssertEqual(SOFAFeedService.platformLabels["visionos"], "visionOS")
        XCTAssertTrue(SOFAFeedService.allPlatforms.contains("visionos"))
    }

    func testEachFeedKeepsItsOwnMajorsAndAMissingFeedIsEmpty() {
        XCTAssertEqual(latest["ios"], [26: "26.5", 18: "18.7.8"])
        XCTAssertEqual(latest["tvos"], [27: "27.2.1", 26: "26.6.1"])
        XCTAssertEqual(latest["visionos"], [27: "27.2.1", 26: "26.6.1", 2: "2.6"])
        XCTAssertEqual(SOFAFeedService.mobileLatestByMajor([])["tvos"], [:])
    }

    func testIsCurrentReadsTheDevicesOwnFeedAndAnUnlistedMajorIsUnknown() {
        XCTAssertEqual(SOFAFeedService.isCurrent("26.6.1", feed: "tvos", in: latest), true)
        XCTAssertEqual(SOFAFeedService.isCurrent("26.5", feed: "tvos", in: latest), false,
                       "behind tvOS 26.6.1 although iOS 26's newest is 26.5")
        XCTAssertEqual(SOFAFeedService.isCurrent("26.5", feed: "ios", in: latest), true)
        XCTAssertNil(SOFAFeedService.isCurrent("18.4", feed: "tvos", in: latest),
                     "tvOS 18 is not in the captured feed: unknown, never behind")
        XCTAssertNil(SOFAFeedService.isCurrent("1.3", feed: "visionos", in: latest))
        XCTAssertNil(SOFAFeedService.isCurrent("26.6.1", feed: "tvos", in: [:]),
                     "no feed cached")
    }

    func testAJamfProAppleTVAndVisionProAreJudgedAgainstTheirOwnFeed() throws {
        let tv = MobileSummary.device(try item("AppleTV14,1", "26.5"))
        XCTAssertEqual(tv.os, .init(feed: "tvos", version: "26.5"))
        let vision = MobileSummary.device(try item("RealityDevice14,1", "26.6.1"))
        XCTAssertEqual(vision.os, .init(feed: "visionos", version: "26.6.1"))
        XCTAssertEqual(MobileSummary.device(try item("iPad13,1", "26.5")).os?.feed, "ios")
    }

    func testTheMobileShareCountsAppleTVAndVisionProWhereTheirFeedListsTheMajor() throws {
        let devices = try [
            item("iPhone15,4", "26.5"),           // iOS 26: current
            item("AppleTV14,1", "26.5"),          // tvOS 26: behind 26.6.1
            item("AppleTV14,1", "27.2.1"),        // tvOS 27: current
            item("RealityDevice14,1", "26.6.1"),  // visionOS 26: current
            item("RealityDevice14,1", "1.3"),     // visionOS 1: not in the feed, unknown
        ].map { MobileSummary.device($0) }
        let mobile = MobileSummary.build(devices, latestByFeed: latest, staleDays: 30, now: now)
        XCTAssertEqual(mobile?.osCurrent, .init(met: 3, of: 4))
        let iOSOnly = MobileSummary.build(
            devices, latestByFeed: ["ios": latest["ios"] ?? [:]], staleDays: 30, now: now)
        XCTAssertEqual(iOSOnly?.osCurrent, .init(met: 1, of: 1),
                       "with no tvOS or visionOS feed cached, those devices are unknown")
    }

    func testAJamfSchoolAppleTVAndVisionProAreJudgedAgainstTheirOwnFeed() {
        func school(_ os: String) -> MobileSummary.Device {
            MobileSummary.device(SchoolFleetService.Device(
                id: os, name: "", serial: "", model: "", os: os, isManaged: true,
                isSupervised: true, lastCheckin: nil, inTrash: false))
        }
        XCTAssertEqual(school("tvOS 26.5").os, .init(feed: "tvos", version: "26.5"))
        XCTAssertEqual(school("visionOS 26.6.1").os, .init(feed: "visionos", version: "26.6.1"))
        XCTAssertEqual(school("iPadOS 26.5").os, .init(feed: "ios", version: "26.5"))
        XCTAssertNil(school("macOS 26.6").os, "a Mac is not a mobile device")
        let mobile = MobileSummary.build(
            ["tvOS 26.5", "visionOS 26.6.1", "iOS 26.5"].map(school),
            latestByFeed: latest, staleDays: 30, now: now)
        XCTAssertEqual(mobile?.osCurrent, .init(met: 2, of: 3))
    }
}
