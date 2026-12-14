import XCTest
@testable import JamfReports

/// 2.13 folded Device Lookup, Mobile Devices and Jamf School Devices into Devices; a stored or
/// posted old name must still land somewhere.
final class LegacyTabTests: XCTestCase {
    func testTheThreeOldDeviceScreensResolveToDevices() {
        for old in ["deviceLookup", "mobileFleet", "schoolDevices"] {
            XCTAssertEqual(Tab.resolving(old), .devices, old)
            XCTAssertNil(Tab(rawValue: old), "\(old) is no longer a tab of its own")
        }
    }

    func testAnUnknownNameResolvesToNothing() {
        XCTAssertNil(Tab.resolving("nonsense"))
        XCTAssertNil(Tab.resolving(""))
    }

    func testACurrentNameResolvesToItself() {
        for tab in Tab.allCases { XCTAssertEqual(Tab.resolving(tab.rawValue), tab) }
    }

    /// A stored hide list from before 2.13 hides what it still names and nothing else; Devices
    /// is core, so the old Mobile Devices name hides nothing.
    func testAnOldHiddenListHidesOnlyWhatItStillNames() {
        let visibility = TabVisibility.parse("mobileFleet,audit")
        XCTAssertFalse(visibility.isVisible(.audit))
        XCTAssertTrue(visibility.isVisible(.devices))
        let hidden = Tab.allCases.filter { !visibility.isVisible($0) }
        XCTAssertEqual(hidden, [.audit])
    }

    func testAProtectOnlyWorkspaceHasNoDevicesOrFleet() {
        let products = EnvironmentProducts(products: [.protect], composition: .unknown)
        XCTAssertTrue(products.isProtectOnly)
        let visibility = TabVisibility().limited(to: products)
        XCTAssertFalse(visibility.isVisible(.devices))
        XCTAssertFalse(visibility.isVisible(.fleet))
        XCTAssertTrue(visibility.isVisible(.protectDashboard))
    }

    /// A stored or posted name for a part or the row resolves to its own case; the part
    /// identifiers are the ones before Security hosted them.
    func testEveryStoredAndPostedSecurityNameResolves() {
        for name in ["security", "securityPosture", "protectDashboard", "securityCloud"] {
            XCTAssertEqual(Tab.resolving(name)?.rawValue, name)
        }
    }

    /// A link to a hidden or unavailable part is refused in today's words with the part's own
    /// label, not "Security".
    func testALinkToAHiddenOrUnavailablePartIsRefusedInTodaysWords() {
        let pro = TabVisibility.parse("protectDashboard").limited(to: EnvironmentProducts(
            products: [.jamfPro, .protect], composition: .unknown))
        XCTAssertEqual(pro.navigationRefusal(to: .protectDashboard),
                       "Jamf Protect is hidden; show it in Settings › Sidebar Visibility")
        let noProtect = TabVisibility().limited(to: EnvironmentProducts(
            products: [.jamfPro], composition: .unknown))
        XCTAssertEqual(noProtect.navigationRefusal(to: .protectDashboard),
                       "Jamf Protect is not available for this workspace")
        XCTAssertEqual(noProtect.navigationRefusal(to: .securityCloud),
                       "Jamf Security Cloud is not available for this workspace")
    }
}
