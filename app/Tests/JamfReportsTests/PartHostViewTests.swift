import XCTest
@testable import JamfReports

/// What the Security host draws and loads, through its pure functions. The `.task(id:)` and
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

    // MARK: - Header

    private nonisolated static func coverage(devices: [FleetDevice]) -> SecurityCoverage.Result {
        SecurityCoverage.compute(
            devices: devices, counted: [.securityCloud], inventory: .jamfPro, protect: nil,
            securityCloud: nil, withheld: [:], dates: .init(), layerHistory: [])
    }

    private var oneMac: FleetDevice {
        FleetDevice(
            key: "m1", source: .jamfProComputer, platform: .macOS, name: "m1", sourceID: "m1",
            collected: Date(timeIntervalSince1970: 1_762_000_000))
    }

    private func header(
        _ products: EnvironmentProducts, composition: EnvironmentComposition = .mixed,
        shown: Tab = .securityPosture, parts: [Tab] = [.securityPosture],
        coverage: SecurityCoverage.Result? = nil
    ) -> PartHostView.HeaderChoice {
        PartHostView.headerChoice(
            visibleParts: parts, shown: shown, products: products, composition: composition,
            coverage: coverage)
    }

    func testHeaderSchoolWithSecurityCloudShowsRowAndNoPartNotice() {
        let school = products(.jamfSchool, .protect, .securityCloud)
        let choice = header(school, shown: .securityCloud)
        XCTAssertTrue(choice.row, "School with Protect has a counted layer, so the row is expected")
        XCTAssertNil(choice.notice, "the School line is the row's caption, never also the part's")
    }

    func testHeaderSchoolWithSecurityCloudOnlyShowsNoRowAndThePartNotice() {
        let school = products(.jamfSchool, .securityCloud)
        let choice = header(school, shown: .securityCloud)
        XCTAssertFalse(choice.row)
        XCTAssertEqual(choice.notice, .schoolSecurityCloudNotMatched)
        XCTAssertNil(header(school, shown: .securityPosture).notice)
    }

    func testHeaderMobileOnlyWithProtectOnlyShowsNothing() {
        let choice = header(
            products(.jamfPro, .protect), composition: .mobileOnly, shown: .protectDashboard,
            parts: [.securityPosture, .protectDashboard])
        XCTAssertFalse(choice.row, "no Macs and no mobile layer: nothing to cover")
        XCTAssertNil(choice.notice)
        XCTAssertEqual(choice.switcher, [.securityPosture, .protectDashboard])
    }

    func testHeaderMobileOnlyWithSecurityCloudShowsRow() {
        XCTAssertTrue(header(
            products(.jamfPro, .securityCloud), composition: .mobileOnly).row)
    }

    func testHeaderWorkspaceWithoutInventoryShowsTheNoInventoryNotice() {
        let choice = header(products(.protect), shown: .protectDashboard)
        XCTAssertFalse(choice.row)
        XCTAssertEqual(choice.notice, .noInventory)
    }

    func testHeaderRowHidesWhenTheComputedResultHasNoLines() {
        let cloud = products(.jamfPro, .securityCloud)
        let empty = Self.coverage(devices: [])
        XCTAssertFalse(empty.hasLine)
        XCTAssertFalse(header(cloud, coverage: empty).row)
        XCTAssertTrue(
            header(cloud, coverage: nil).row, "no result yet: the row draws its loading state")
        let withLine = Self.coverage(devices: [oneMac])
        XCTAssertTrue(withLine.hasLine)
        XCTAssertTrue(header(cloud, coverage: withLine).row)
    }

    // MARK: - Coverage reset

    func testCoverageKeptKeepsTheResultForTheSameLoadedWorkspace() {
        let result = Self.coverage(devices: [oneMac])
        XCTAssertEqual(
            PartHostView.coverageKept(
                result, loadedSource: "false|a", source: "false|a", rowExpected: true,
                storeLoaded: true), result)
    }

    func testCoverageKeptClearsOnSourceChangeStoreNotLoadedAndRowNotExpected() {
        let result = Self.coverage(devices: [oneMac])
        XCTAssertNil(PartHostView.coverageKept(
            result, loadedSource: "false|a", source: "false|b", rowExpected: true,
            storeLoaded: true), "another profile")
        XCTAssertNil(PartHostView.coverageKept(
            result, loadedSource: "false|a", source: "true|a", rowExpected: true,
            storeLoaded: true), "demo mode flipped")
        XCTAssertNil(PartHostView.coverageKept(
            result, loadedSource: "false|a", source: "false|a", rowExpected: true,
            storeLoaded: false))
        XCTAssertNil(PartHostView.coverageKept(
            result, loadedSource: "false|a", source: "false|a", rowExpected: false,
            storeLoaded: true))
        XCTAssertNil(PartHostView.coverageKept(
            result, loadedSource: nil, source: "false|a", rowExpected: true, storeLoaded: true))
    }

    func testAStaleReadLeavesTheOldResultAlone() async {
        let old = Self.coverage(devices: [oneMac])
        let fresh = await ScreenLoad.paint(
            stillCurrent: { false }, read: { Self.coverage(devices: []) })
        XCTAssertNil(fresh, "the key moved on while the read ran")
        XCTAssertEqual(PartHostView.coverageAfterRead(current: old, fresh: fresh), old)
        let replacement = Self.coverage(devices: [])
        XCTAssertEqual(
            PartHostView.coverageAfterRead(current: old, fresh: replacement), replacement)
    }

    // MARK: - Every host

    func testSegmentLabelsAreTheShortFormsAndTheSpokenLabelStaysFull() {
        XCTAssertEqual(PartHostView.segmentLabel(.securityPosture), "Posture")
        XCTAssertEqual(PartHostView.segmentLabel(.compliancePosture), "Posture")
        XCTAssertEqual(PartHostView.segmentLabel(.complianceBenchmarks), "Benchmarks")
        XCTAssertEqual(PartHostView.segmentLabel(.patch), "Patch")
        XCTAssertEqual(PartHostView.segmentLabel(.updates), "OS Updates")
        XCTAssertEqual(PartHostView.segmentLabel(.reports), "Generated")
        XCTAssertEqual(PartHostView.segmentLabel(.runs), "Run History")
        XCTAssertEqual(PartHostView.segmentLabel(.protectDashboard), "Jamf Protect")
        XCTAssertEqual(PartHostView.segmentLabel(.securityCloud), "Jamf Security Cloud")
        XCTAssertNotEqual(Tab.securityPosture.label, Tab.compliancePosture.label)
    }

    func testEveryHostHasASegmentPerVisiblePartAndNoneAtOne() {
        for host in Tab.allCases where !host.parts.isEmpty {
            XCTAssertEqual(PartHostView.switcherParts(visibleParts: host.parts),
                           host.parts.count < 2 ? nil : host.parts, host.rawValue)
            XCTAssertNil(PartHostView.switcherParts(visibleParts: [host.parts[0]]), host.rawValue)
        }
    }

    /// One `PartHostView` arm serves every host, so the load key carries the host: Security
    /// opened after Compliance gets a new key and the store load starts.
    func testTheStoreLoadKeyChangesWithTheHost() {
        let keys = Tab.allCases.filter { !$0.parts.isEmpty }.map {
            PartHostView.storeLoadKey(host: $0, health: "same")
        }
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertNotEqual(PartHostView.storeLoadKey(host: .compliance, health: "a"),
                          PartHostView.storeLoadKey(host: .security, health: "a"))
    }
}
