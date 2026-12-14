import XCTest
@testable import JamfReports

final class ScreenCapsTests: XCTestCase {
    func testAcronymsWrittenWithInnerCapitalsKeepTheirCase() {
        XCTAssertEqual("mSCP compliance".screenCaps, "mSCP COMPLIANCE")
        XCTAssertEqual("macOS and iPadOS".screenCaps, "macOS AND iPadOS")
        XCTAssertEqual("tvOS, visionOS".screenCaps, "tvOS, visionOS")
        XCTAssertEqual("the (mSCP) baseline".screenCaps, "THE (mSCP) BASELINE")
        XCTAssertEqual("mSCP: failing".screenCaps, "mSCP: FAILING")
    }

    func testOtherWordsAreUpperCased() {
        XCTAssertEqual("Fleet-wide".screenCaps, "FLEET-WIDE")
        XCTAssertEqual("SOFA".screenCaps, "SOFA")
        XCTAssertEqual("".screenCaps, "")
    }
}
