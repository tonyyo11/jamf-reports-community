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

    /// The 28 raw values the 2.12.0 sidebar and links carried. `resolving` still reads each one;
    /// each lands on a row of the 3.0 sidebar (or is the unlisted onboarding tab), and a part
    /// of a host keeps its own name and its own hidden bit.
    func testEvery2_12RawValueStillResolvesToARowOrAPartOfOne() {
        let raw2_12 = [
            "overview", "fleet", "trends", "audit", "devices", "deviceLookup", "mobileFleet",
            "schoolDevices", "reports", "runs", "schedules", "securityPosture", "protectDashboard",
            "compliancePosture", "complianceBenchmarks", "patch", "updates", "ddmBlueprints",
            "policyProfile", "extensionAttributes", "groupInventory", "outreach", "config",
            "customize", "sources", "backups", "settings", "onboarding",
        ]
        XCTAssertEqual(raw2_12.count, 28)
        for name in raw2_12 {
            guard let tab = Tab.resolving(name) else { XCTFail("\(name) resolves"); continue }
            XCTAssertTrue(Tab.sidebarOrder.contains(tab.host) || tab.host == .onboarding, name)
        }
        XCTAssertEqual(Tab.resolving("patch")?.host, .patchUpdates)
        XCTAssertEqual(Tab.resolving("runs")?.host, .reportHistory)
        XCTAssertEqual(Tab.resolving("reports")?.host, .reportHistory)
        XCTAssertEqual(Tab.resolving("complianceBenchmarks")?.host, .compliance)
    }

    /// A stored `patch` hides Patch Compliance and leaves OS Updates; a host name hides nothing.
    func testAStoredPartNameHidesThatPartOnlyAndAHostNameHidesNothing() {
        let part = TabVisibility.parse("patch,runs,complianceBenchmarks")
        XCTAssertFalse(part.isVisible(.patch))
        XCTAssertTrue(part.isVisible(.updates))
        XCTAssertFalse(part.isVisible(.runs))
        XCTAssertTrue(part.isVisible(.reports))
        XCTAssertFalse(part.isVisible(.complianceBenchmarks))
        XCTAssertTrue(part.isVisible(.compliance), "one visible part keeps the row")
        let host = TabVisibility.parse("security,compliance,patchUpdates,reportHistory")
        XCTAssertEqual(host.serialize(), "")
        for hostTab in [Tab.security, .compliance, .patchUpdates, .reportHistory] {
            XCTAssertTrue(host.isVisible(hostTab))
        }
    }

    func testAPostedHostNameLandsOnItsDefaultPart() {
        let visibility = TabVisibility().limited(to: EnvironmentProducts(
            products: [.jamfPro, .platform], composition: .unknown))
        for (host, first) in [(Tab.compliance, Tab.compliancePosture), (.patchUpdates, .patch),
                              (.reportHistory, .reports)] {
            XCTAssertEqual(Tab.landing(Tab.resolving(host.rawValue) ?? .overview, current: .overview,
                                       visibility: visibility, composition: .unknown), first)
        }
    }

    /// All of a host's parts hidden hides the row; a forced managed value per part hides that
    /// part only.
    func testHidingEveryPartOfAHostHidesItsRow() {
        let all = TabVisibility.parse("patch,updates")
        XCTAssertFalse(all.isVisible(.patchUpdates))
        XCTAssertNotNil(all.navigationRefusal(to: .patchUpdates))
    }
}
