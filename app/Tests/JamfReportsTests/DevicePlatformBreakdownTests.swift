import XCTest
@testable import JamfReports

final class DevicePlatformBreakdownTests: XCTestCase {
    private func keys(_ b: DevicePlatformBreakdown?) -> [String] { b?.segments.map(\.key) ?? [] }

    func testMacsLeadAndMobileSplitsByFormFactor() {
        let b = DevicePlatformBreakdown.build(
            computers: 40, mobile: 15, formFactors: ["iPhone": 3, "iPad": 12, "Apple TV": 0])
        XCTAssertEqual(keys(b), ["Mac", "iPad", "iPhone"])
        XCTAssertEqual(b?.total, 55)
        XCTAssertEqual(b?.spokenText, "Macs 40, iPad 12, iPhone 3")
    }

    func testOnePlatformHasNoBar() {
        XCTAssertNil(DevicePlatformBreakdown.build(computers: 40, mobile: nil, formFactors: nil))
        XCTAssertNil(DevicePlatformBreakdown.build(computers: 0, mobile: 9, formFactors: ["iPad": 9]))
    }

    func testMobileOnlyFleetSplitsByFormFactor() {
        let b = DevicePlatformBreakdown.build(computers: 0, mobile: 10, formFactors: ["iPad": 9, "iPhone": 1])
        XCTAssertEqual(keys(b), ["iPad", "iPhone"])
    }

    /// A split that does not add up to the tile's total, a missing map and an unknown key all
    /// fall back to one Mobile segment.
    func testASplitThatDisagreesWithTheTotalIsOneMobileSegment() {
        for forms: [String: Int]? in [nil, ["iPad": 4], ["iPad": 9, "Watch": 1]] {
            let b = DevicePlatformBreakdown.build(computers: 40, mobile: 10, formFactors: forms)
            XCTAssertEqual(keys(b), ["Mac", "Mobile"])
            XCTAssertEqual(b?.total, 50)
        }
    }
}
