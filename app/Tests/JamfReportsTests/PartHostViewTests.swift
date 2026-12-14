import XCTest
@testable import JamfReports

/// What the Security host draws and loads, through its two pure functions. The `.task(id:)` and
/// `.refreshActiveTab` modifiers only call `needsStore`; firing them takes a rendered view.
@MainActor
final class PartHostViewTests: XCTestCase {

    private func products(_ list: EnvironmentProducts.Product...) -> EnvironmentProducts {
        EnvironmentProducts(products: Set(list), composition: .mixed)
    }

    func testSwitcherPartsNilForZeroAndOnePart() {
        XCTAssertNil(PartHostView.switcherParts(visibleParts: []))
        XCTAssertNil(PartHostView.switcherParts(visibleParts: [.securityPosture]))
    }

    func testSwitcherPartsKeepsOrderForTwoAndThree() {
        let two: [Tab] = [.securityPosture, .securityCloud]
        XCTAssertEqual(PartHostView.switcherParts(visibleParts: two), two)
        let three = Tab.security.parts
        XCTAssertEqual(PartHostView.switcherParts(visibleParts: three), three)
    }

    func testNeedsStoreFalseForPostureOnly() {
        XCTAssertFalse(PartHostView.needsStore(
            parts: [.securityPosture], products: products(.jamfPro), composition: .mixed))
    }

    func testNeedsStoreTrueForProtectWithInventoryAndForSecurityCloud() {
        XCTAssertTrue(PartHostView.needsStore(
            parts: [.securityPosture, .protectDashboard],
            products: products(.jamfPro, .protect), composition: .mixed))
        XCTAssertTrue(PartHostView.needsStore(
            parts: [.protectDashboard], products: products(.jamfSchool, .protect),
            composition: .mixed), "a School inventory counts")
        XCTAssertTrue(PartHostView.needsStore(
            parts: [.securityPosture, .securityCloud],
            products: products(.jamfPro, .securityCloud), composition: .mixed))
        XCTAssertTrue(PartHostView.needsStore(
            parts: [.securityCloud], products: products(.securityCloud), composition: .mixed))
    }

    func testNeedsStoreFalseForProtectWithNoInventory() {
        XCTAssertFalse(PartHostView.needsStore(
            parts: [.protectDashboard], products: products(.protect), composition: .mixed))
    }

    func testNeedsStoreTrueForProtectWithPostureOnlyVisible() {
        XCTAssertTrue(PartHostView.needsStore(
            parts: [.securityPosture], products: products(.jamfPro, .protect),
            composition: .mixed), "the coverage row reads the store whichever part is visible")
        XCTAssertTrue(PartHostView.needsStore(
            parts: [.securityPosture], products: products(.jamfPro, .securityCloud),
            composition: .unknown))
    }

    func testNeedsStoreFalseForPostureOnlyWithNoAddOnOrNoMacsToCover() {
        XCTAssertFalse(PartHostView.needsStore(
            parts: [.securityPosture], products: products(.jamfPro), composition: .mixed))
        XCTAssertFalse(PartHostView.needsStore(
            parts: [.securityPosture], products: products(.jamfPro, .protect),
            composition: .mobileOnly), "no Macs and no mobile layer: no row, so no load")
    }
}
