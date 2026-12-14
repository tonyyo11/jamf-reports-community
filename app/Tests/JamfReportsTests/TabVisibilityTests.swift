import Foundation
import XCTest
@testable import JamfReports

final class TabVisibilityTests: XCTestCase {

    // MARK: - Defaults

    func testDefaultVisibilityShowsAllTabs() {
        let v = TabVisibility()
        for tab in Tab.allCases {
            XCTAssertTrue(v.isVisible(tab),
                          "Default visibility must show every tab, including \(tab.rawValue)")
        }
    }

    // MARK: - Core-tab protection

    func testCoreTabsCannotBeHiddenEvenIfPersistedRaw() {
        // Simulate a corrupted/stale @AppStorage value that names a core tab.
        let v = TabVisibility.parse("overview,settings,devices,patch,updates")

        // Core tabs stay visible despite their slugs being in raw storage.
        XCTAssertTrue(v.isVisible(.overview), "Overview is a core tab — must stay visible")
        XCTAssertTrue(v.isVisible(.settings), "Settings is a core tab — must stay visible")
        XCTAssertTrue(v.isVisible(.devices),  "Computers is a core tab — must stay visible")
        XCTAssertTrue(v.isVisible(.sources),  "Sources is a core tab — must stay visible")
        XCTAssertTrue(v.isVisible(.onboarding), "Onboarding is core — must stay visible")

        // Non-core tabs in the slug list ARE hidden.
        XCTAssertFalse(v.isVisible(.patch))
        XCTAssertFalse(v.isVisible(.updates))
    }

    func testToggleIsNoopOnCoreTabs() {
        var v = TabVisibility()
        v.toggle(.overview)
        v.toggle(.settings)
        v.toggle(.devices)
        XCTAssertTrue(v.isVisible(.overview))
        XCTAssertTrue(v.isVisible(.settings))
        XCTAssertTrue(v.isVisible(.devices))
    }

    // MARK: - Toggle round-trip

    func testToggleHidesAndUnhidesNonCoreTabs() {
        var v = TabVisibility()
        XCTAssertTrue(v.isVisible(.patch))
        v.toggle(.patch)
        XCTAssertFalse(v.isVisible(.patch))
        v.toggle(.patch)
        XCTAssertTrue(v.isVisible(.patch))
    }

    func testShowAllRestoresEveryTab() {
        var v = TabVisibility()
        v.toggle(.patch)
        v.toggle(.updates)
        v.toggle(.trends)
        XCTAssertEqual(
            [v.isVisible(.patch), v.isVisible(.updates), v.isVisible(.trends)],
            [false, false, false]
        )
        v.showAll()
        XCTAssertTrue(v.isVisible(.patch))
        XCTAssertTrue(v.isVisible(.updates))
        XCTAssertTrue(v.isVisible(.trends))
    }

    // MARK: - Persistence round-trip

    func testParseSerializeRoundTrip() {
        var v = TabVisibility()
        v.toggle(.patch)
        v.toggle(.updates)
        let raw = v.serialize()
        let restored = TabVisibility.parse(raw)
        XCTAssertFalse(restored.isVisible(.patch))
        XCTAssertFalse(restored.isVisible(.updates))
        XCTAssertTrue(restored.isVisible(.trends))
    }

    func testSerializeOutputIsSortedForStability() {
        var a = TabVisibility()
        a.toggle(.updates)
        a.toggle(.patch)
        var b = TabVisibility()
        b.toggle(.patch)
        b.toggle(.updates)
        XCTAssertEqual(a.serialize(), b.serialize(),
                       "Serialized form must not depend on toggle order")
    }

    func testParseTolerantToGarbageAndWhitespace() {
        let v = TabVisibility.parse("  patch , , updates,not-a-tab,  ")
        XCTAssertFalse(v.isVisible(.patch))
        XCTAssertFalse(v.isVisible(.updates))
        // Unknown slugs are silently dropped, not crashed on.
        XCTAssertTrue(v.isVisible(.trends))
    }

    func testEmptyStringParsesToAllVisible() {
        let v = TabVisibility.parse("")
        for tab in Tab.allCases { XCTAssertTrue(v.isVisible(tab)) }
    }

    // MARK: - Devices label

    func testDevicesTabIsLabelledDevicesWithPersistedRawValueUnchanged() {
        XCTAssertEqual(Tab.devices.label, "Devices")
        // The raw value is persisted in hiddenTabs and used by deep links.
        XCTAssertEqual(Tab.devices.rawValue, "devices")
    }
    // MARK: - Jamf Security Cloud and Posture by product

    private func tabs(_ products: EnvironmentProducts.Product...) -> TabVisibility {
        TabVisibility().limited(
            to: EnvironmentProducts(products: Set(products), composition: .unknown))
    }

    func testSecurityCloudIsOfferedOnlyWithTheProduct() {
        XCTAssertFalse(tabs(.jamfPro).isAvailable(.securityCloud))
        XCTAssertTrue(tabs(.jamfPro, .securityCloud).isAvailable(.securityCloud))
        XCTAssertFalse(tabs(.jamfSchool).isAvailable(.securityCloud))
        XCTAssertTrue(tabs(.jamfSchool, .securityCloud).isAvailable(.securityCloud))
        XCTAssertFalse(tabs(.protect).isAvailable(.securityCloud))
        XCTAssertTrue(tabs(.protect, .securityCloud).isAvailable(.securityCloud))
    }

    func testSecurityCloudOnlyWorkspaceHasNoPostureAndKeepsSecurityCloud() {
        let only = tabs(.securityCloud)
        XCTAssertTrue(only.isAvailable(.securityCloud))
        XCTAssertFalse(only.isAvailable(.securityPosture))
        XCTAssertTrue(only.isAvailable(.patch), "existing behaviour: every other tab stays")
    }

    func testPostureIsUnavailableWithoutJamfPro() {
        XCTAssertTrue(tabs(.jamfPro).isAvailable(.securityPosture))
        XCTAssertFalse(tabs(.platform).isAvailable(.securityPosture))
        XCTAssertFalse(tabs(.jamfSchool, .securityCloud).isAvailable(.securityPosture))
        XCTAssertFalse(tabs(.protect, .securityCloud).isAvailable(.securityPosture))
    }

    func testTheStoredNameOfEachPartStillResolves() {
        XCTAssertEqual(Tab.resolving("securityCloud"), .securityCloud)
        XCTAssertEqual(Tab.resolving("securityPosture"), .securityPosture)
        XCTAssertEqual(Tab.resolving("protectDashboard"), .protectDashboard)
    }

    func testHidingSecurityCloudIsTheUsersChoiceAndItsNameRoundTrips() {
        var visibility = tabs(.jamfPro, .securityCloud)
        visibility.toggle(.securityCloud)
        XCTAssertFalse(visibility.isVisible(.securityCloud))
        XCTAssertTrue(TabVisibility.parse(visibility.serialize()).serialize()
            .contains("securityCloud"))
    }

    // MARK: - The Security row

    private func visibleParts(_ visibility: TabVisibility) -> [Tab] {
        Tab.security.parts.filter { visibility.isVisible($0) }
    }

    /// One row per workspace kind: the parts it offers, in switcher order, and whether the
    /// Security row shows.
    func testSecurityRowForEachWorkspaceKind() {
        let rows: [(String, TabVisibility, [Tab])] = [
            ("Jamf Pro", tabs(.jamfPro), [.securityPosture]),
            ("Jamf Pro + Protect", tabs(.jamfPro, .protect),
             [.securityPosture, .protectDashboard]),
            ("Jamf Pro + Security Cloud", tabs(.jamfPro, .securityCloud),
             [.securityPosture, .securityCloud]),
            ("Jamf Pro + both", tabs(.jamfPro, .protect, .securityCloud),
             [.securityPosture, .protectDashboard, .securityCloud]),
            ("Jamf School", tabs(.jamfSchool), []),
            ("Jamf School + Protect", tabs(.jamfSchool, .protect), [.protectDashboard]),
            ("Protect", tabs(.protect), [.protectDashboard]),
            ("Protect + Security Cloud", tabs(.protect, .securityCloud),
             [.protectDashboard, .securityCloud]),
            ("Security Cloud alone", tabs(.securityCloud), [.securityCloud]),
            ("Platform alone", tabs(.platform), []),
        ]
        for (name, visibility, parts) in rows {
            XCTAssertEqual(visibleParts(visibility), parts, name)
            XCTAssertEqual(visibility.isVisible(.security), !parts.isEmpty, name)
            XCTAssertEqual(visibility.isAvailable(.security), !parts.isEmpty, name)
        }
    }

    func testStoredHiddenValuesForBothOldIdentifiersStillHide() {
        let hidden = TabVisibility.parse("securityPosture,protectDashboard")
            .limited(to: EnvironmentProducts(
                products: [.jamfPro, .protect, .securityCloud], composition: .unknown))
        XCTAssertFalse(hidden.isVisible(.securityPosture))
        XCTAssertFalse(hidden.isVisible(.protectDashboard))
        XCTAssertEqual(visibleParts(hidden), [.securityCloud])
        XCTAssertTrue(hidden.isVisible(.security), "one visible part keeps the row")
        var all = hidden
        all.toggle(.securityCloud)
        XCTAssertFalse(all.isVisible(.security), "no part left, no row")
    }

    func testSecurityCloudOnlyWorkspaceOffersOnePartAndNoSwitcher() {
        let parts = visibleParts(tabs(.securityCloud))
        XCTAssertEqual(parts, [.securityCloud])
        XCTAssertNil(PartHostView.switcherParts(visibleParts: parts))
    }

    func testStoredSecurityKeepsNoBit() {
        let stored = TabVisibility.parse("security,patch")
        XCTAssertEqual(stored.serialize(), "patch")
        XCTAssertTrue(stored.isVisible(.security))
        XCTAssertEqual(TabVisibility(hidden: [.security]).serialize(), "")
    }

    func testToggleSecurityDoesNothing() {
        var visibility = TabVisibility()
        visibility.toggle(.security)
        XCTAssertTrue(visibility.isVisible(.security))
        XCTAssertEqual(visibility.serialize(), "")
    }

    func testSecurityVisibilityFollowsItsParts() {
        var visibility = tabs(.jamfPro, .protect)
        XCTAssertTrue(visibility.isVisible(.security))
        visibility.toggle(.securityPosture)
        XCTAssertTrue(visibility.isVisible(.security), "Jamf Protect is still visible")
        visibility.toggle(.protectDashboard)
        XCTAssertFalse(visibility.isVisible(.security))
        XCTAssertTrue(visibility.isAvailable(.security), "hidden is not unavailable")
        visibility.toggle(.protectDashboard)
        XCTAssertTrue(visibility.isVisible(.security))
    }

    func testSchoolProtectSecurityCloudKeepsBoth() {
        let school = tabs(.jamfSchool, .protect, .securityCloud)
        XCTAssertEqual(visibleParts(school), [.protectDashboard, .securityCloud])
        XCTAssertFalse(school.isAvailable(.securityPosture))
    }

    func testProtectOnlyKeepsProtectAndSecurityCloud() {
        let protectOnly = tabs(.protect, .securityCloud)
        XCTAssertEqual(visibleParts(protectOnly), [.protectDashboard, .securityCloud])
        XCTAssertFalse(protectOnly.isVisible(.securityPosture))
    }

    func testNavigationToTheRowRefusesOnlyWithNoPart() {
        XCTAssertNil(tabs(.jamfPro).navigationRefusal(to: .security))
        XCTAssertEqual(tabs(.jamfSchool).navigationRefusal(to: .security),
                       "Security is not available for this workspace")
        var hidden = tabs(.jamfPro)
        hidden.toggle(.securityPosture)
        XCTAssertEqual(hidden.navigationRefusal(to: .security),
                       "Security is hidden; show it in Settings › Sidebar Visibility")
    }
}
