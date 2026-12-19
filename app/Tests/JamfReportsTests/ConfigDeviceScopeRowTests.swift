import XCTest
@testable import JamfReports

/// The Settings switch for `devices.exclude_unmanaged` shows only where device records carry a
/// managed flag.
@MainActor
final class ConfigDeviceScopeRowTests: XCTestCase {

    private func offers(_ products: Set<EnvironmentProducts.Product>) -> Bool {
        ConfigView.offersDeviceScope(EnvironmentProducts(products: products, composition: .unknown))
    }

    func testJamfProAndJamfSchoolOfferTheSwitch() {
        XCTAssertTrue(offers([.jamfPro]))
        XCTAssertTrue(offers([.jamfPro, .platform, .protect, .securityCloud]))
        XCTAssertTrue(offers([.jamfSchool]), "School Macs and mobile devices follow the scope")
    }

    func testProtectOnlyAndSecurityCloudOnlyHideIt() {
        XCTAssertFalse(offers([.protect]))
        XCTAssertFalse(offers([.securityCloud]))
        XCTAssertFalse(offers([.protect, .securityCloud]))
        XCTAssertFalse(offers([.platform]))
    }

    func testDemoWorkspaceOffersIt() {
        XCTAssertTrue(ConfigView.offersDeviceScope(.demo))
    }
}
