import XCTest
@testable import JamfReports

// Pure helpers — no @MainActor needed. All inputs are value types.
final class KeyboardNavigationTests: XCTestCase {

    // MARK: - nextVisibleTab

    func testNextTabAdvancesInSidebarOrder() {
        let v = TabVisibility()
        let result = nextVisibleTab(from: .overview, in: v)
        // .fleet is the second entry in Tab.sidebarOrder
        XCTAssertEqual(result, .fleet)
    }

    func testNextTabWrapsAroundFromLastToFirst() {
        let v = TabVisibility()
        // .settings is the last entry in Tab.sidebarOrder
        let result = nextVisibleTab(from: .settings, in: v)
        XCTAssertEqual(result, .overview)
    }

    func testNextTabSkipsHiddenTab() {
        var v = TabVisibility()
        v.toggle(.fleet)
        // Starting from .overview the next visible should skip .fleet → .devices
        let result = nextVisibleTab(from: .overview, in: v)
        XCTAssertEqual(result, .devices)
    }

    func testNextTabSkipsHiddenTabAtBoundary() {
        // .settings is core (cannot be hidden), so use .backups (non-core, second-to-last).
        // Hide .backups; from .sources (immediately before it), next should skip to .settings.
        var v = TabVisibility()
        v.toggle(.backups)
        let result = nextVisibleTab(from: .sources, in: v)
        XCTAssertEqual(result, .settings)
    }

    func testNextTabIsNonNilBecauseCoreTabsAlwaysRemainVisible() {
        // nil is unreachable in practice: Tab.sidebarOrder includes .overview
        // (core, cannot be hidden) so the ordered-visible list is never empty.
        let v = TabVisibility()
        XCTAssertNotNil(nextVisibleTab(from: .overview, in: v))
    }

    func testNextTabCurrentNotInSidebarOrderReturnsFirstVisible() {
        // .onboarding is a core tab that is NOT in Tab.sidebarOrder.
        let v = TabVisibility()
        let result = nextVisibleTab(from: .onboarding, in: v)
        XCTAssertEqual(result, Tab.sidebarOrder.first)
    }

    // MARK: - previousVisibleTab

    /// Cmd-[ has one owner: on an open device page Previous Tab goes back to the list.
    func testPreviousTabClosesAnOpenDevicePageFirst() {
        let v = TabVisibility()
        XCTAssertEqual(previousTabStep(from: .devices, in: v, devicePageOpen: true),
                       .closeDevicePage)
        XCTAssertEqual(previousTabStep(from: .devices, in: v, devicePageOpen: false),
                       previousVisibleTab(from: .devices, in: v).map(PreviousTabStep.tab))
        XCTAssertEqual(previousTabStep(from: .fleet, in: v, devicePageOpen: true), .tab(.overview),
                       "a stale flag on another tab does not hold Cmd-[")
    }

    func testPrevTabMovesBackwardInSidebarOrder() {
        let v = TabVisibility()
        // .fleet is index 1; prev should be .overview (index 0)
        let result = previousVisibleTab(from: .fleet, in: v)
        XCTAssertEqual(result, .overview)
    }

    func testPrevTabWrapsAroundFromFirstToLast() {
        let v = TabVisibility()
        // .overview is first; wrapping backward lands on the last entry (.settings)
        let result = previousVisibleTab(from: .overview, in: v)
        XCTAssertEqual(result, Tab.sidebarOrder.last)
    }

    func testPrevTabSkipsHiddenTab() {
        var v = TabVisibility()
        v.toggle(.fleet)
        // Backward from .devices, .fleet is hidden → should land on .overview
        let result = previousVisibleTab(from: .devices, in: v)
        XCTAssertEqual(result, .overview)
    }

    func testPrevTabSkipsHiddenTabAtBoundary() {
        var v = TabVisibility()
        // Hide .fleet (index 1). Backward from .devices (index 2) skips it → .overview.
        v.toggle(.fleet)
        let result = previousVisibleTab(from: .devices, in: v)
        XCTAssertEqual(result, .overview)
    }

    func testPrevTabCurrentNotInSidebarOrderReturnsFirstVisible() {
        let v = TabVisibility()
        let result = previousVisibleTab(from: .onboarding, in: v)
        XCTAssertEqual(result, Tab.sidebarOrder.first)
    }

    // MARK: - profileAt

    func testProfileAtZeroReturnsFirstProfile() {
        let profiles = makeProfiles(["alpha", "beta", "gamma"])
        XCTAssertEqual(profileAt(index: 0, in: profiles)?.name, "alpha")
    }

    func testProfileAtLastValidIndexReturnsLastProfile() {
        let profiles = makeProfiles(["alpha", "beta", "gamma"])
        XCTAssertEqual(profileAt(index: 2, in: profiles)?.name, "gamma")
    }

    func testProfileAtOutOfRangeReturnsNil() {
        let profiles = makeProfiles(["alpha", "beta", "gamma"])
        // Cmd-4 with 3 profiles → no-op
        XCTAssertNil(profileAt(index: 3, in: profiles))
        XCTAssertNil(profileAt(index: 9, in: profiles))
    }

    func testProfileAtNegativeIndexReturnsNil() {
        let profiles = makeProfiles(["alpha"])
        XCTAssertNil(profileAt(index: -1, in: profiles))
    }

    func testProfileAtOnEmptyListReturnsNil() {
        XCTAssertNil(profileAt(index: 0, in: []))
    }

    func testCmdOneWithOneProfileReturnsFirstProfile() {
        // Cmd-1 always maps to index 0
        let profiles = makeProfiles(["solo"])
        XCTAssertEqual(profileAt(index: 0, in: profiles)?.name, "solo")
    }

    func testCmdFiveWithThreeProfilesReturnsNil() {
        let profiles = makeProfiles(["a", "b", "c"])
        XCTAssertNil(profileAt(index: 4, in: profiles))
    }

    // MARK: - sidebarOrder sanity

    func testSidebarOrderContainsNoDuplicates() {
        let order = Tab.sidebarOrder
        XCTAssertEqual(order.count, Set(order).count, "Tab.sidebarOrder must not contain duplicates")
    }

    func testSidebarOrderDoesNotContainOnboarding() {
        // .onboarding is core but not shown in the sidebar nav groups
        XCTAssertFalse(Tab.sidebarOrder.contains(.onboarding))
    }

    func testSidebarOrderContainsAllNonOnboardingNonPartCases() {
        let expected = Set(Tab.allCases).subtracting([.onboarding])
            .subtracting(Tab.allCases.flatMap(\.parts))
        let actual = Set(Tab.sidebarOrder)
        XCTAssertEqual(actual, expected,
            "sidebarOrder must list every Tab except .onboarding and the part cases")
    }

    // MARK: - Security parts

    private func products(
        _ list: EnvironmentProducts.Product..., composition: EnvironmentComposition = .mixed
    ) -> (TabVisibility, EnvironmentComposition) {
        (TabVisibility().limited(to: EnvironmentProducts(products: Set(list), composition: composition)),
         composition)
    }

    /// Cmd-] and Cmd-[ step over the row, so from any part they land after or before its host,
    /// and a step that names a host lands on a part.
    func testCmdBracketNeverYieldsAHost() {
        let (visibility, composition) = products(.jamfPro, .protect, .securityCloud)
        for part in Tab.security.parts {
            let next = nextVisibleTab(from: part, in: visibility)
            XCTAssertEqual(next, .compliance, "\(part.rawValue) steps past the row")
            XCTAssertEqual(previousVisibleTab(from: part, in: visibility), .audit,
                           "\(part.rawValue) steps back past the row")
        }
        for part in Tab.compliance.parts {
            XCTAssertEqual(nextVisibleTab(from: part, in: visibility), .patchUpdates)
            XCTAssertEqual(previousVisibleTab(from: part, in: visibility), .security)
        }
        XCTAssertEqual(nextVisibleTab(from: .audit, in: visibility), .security)
        for current in Tab.allCases {
            for step in [nextVisibleTab(from: current, in: visibility),
                         previousVisibleTab(from: current, in: visibility)] {
                guard let step else { continue }
                let landed = Tab.landing(
                    step, current: current, visibility: visibility, composition: composition)
                XCTAssertTrue(landed.parts.isEmpty, "\(current) stepped onto a host")
            }
        }
    }

    func testLandingOnAVisibleCurrentPartKeepsIt() {
        let (visibility, composition) = products(.jamfPro, .protect, .securityCloud)
        for part in Tab.security.parts {
            XCTAssertEqual(Tab.landing(.security, current: part, visibility: visibility,
                                       composition: composition), part)
        }
    }

    func testLandingIsTotalAndNeverReturnsAHost() {
        let kinds: [[EnvironmentProducts.Product]] = [
            [.jamfPro], [.jamfPro, .protect, .securityCloud], [.jamfSchool], [.jamfSchool, .protect],
            [.protect], [.securityCloud], [.platform],
        ]
        for kind in kinds {
            for composition in [EnvironmentComposition.macsOnly, .mobileOnly, .mixed, .unknown] {
                let visibility = TabVisibility().limited(to: EnvironmentProducts(
                    products: Set(kind), composition: composition))
                for target in Tab.allCases {
                    for current in Tab.allCases {
                        let landed = Tab.landing(
                            target, current: current, visibility: visibility,
                            composition: composition)
                        XCTAssertTrue(landed.parts.isEmpty,
                                      "\(target) from \(current) on \(kind) landed on a host")
                    }
                }
            }
        }
    }

    func testLandingOnAHostWithNoVisiblePartIsOverview() {
        let (visibility, composition) = products(.jamfSchool)
        XCTAssertEqual(Tab.landing(.security, current: .devices, visibility: visibility,
                                   composition: composition), .overview)
    }

    func testAnOtherTabLandsAsItself() {
        let (visibility, composition) = products(.jamfPro)
        XCTAssertEqual(Tab.landing(.patch, current: .securityPosture, visibility: visibility,
                                   composition: composition), .patch)
    }

    func testAfterVisibilityChangeMovesAHiddenPartToTheHostDefault() {
        // Protect was open and the products dropped it; Posture is still visible.
        let (visibility, composition) = products(.jamfPro)
        XCTAssertEqual(Tab.afterVisibilityChange(
            current: .protectDashboard, visibility: visibility, composition: composition),
                       .securityPosture)
        // A stored hidden Protect with Protect open does the same.
        let hidden = TabVisibility.parse("protectDashboard").limited(to: EnvironmentProducts(
            products: [.jamfPro, .protect], composition: .mixed))
        XCTAssertEqual(Tab.afterVisibilityChange(
            current: .protectDashboard, visibility: hidden, composition: .mixed),
                       .securityPosture)
    }

    /// Review on a refused Protect-only workspace opens Audit's Config Doctor before that
    /// workspace's products have loaded; loading them must not move it away.
    func testAfterVisibilityChangeKeepsTheTabAskedFor() {
        let protectOnly = TabVisibility().limited(
            to: EnvironmentProducts(products: [.protect], composition: .unknown))
        func settled(_ current: Tab, _ requested: Tab?) -> Tab {
            Tab.afterVisibilityChange(
                current: current, visibility: protectOnly, composition: .unknown,
                requested: requested)
        }
        XCTAssertEqual(settled(.audit, .audit), .audit)
        XCTAssertEqual(settled(.audit, nil), .overview, "positive control: Audit is hidden here")
        XCTAssertEqual(settled(.devices, .audit), .overview, "only the tab asked for stays")
    }

    func testTheConfigDoctorHoldEndsOnLeavingAuditOrSettlingAnotherWorkspace() {
        var hold = Tab.ConfigDoctorHold()
        XCTAssertNil(hold.requested(settling: "po"), "nothing was asked")
        hold.ask(for: "po")
        hold.landed(on: .audit)
        XCTAssertEqual(hold.requested(settling: "po"), .audit)
        XCTAssertEqual(hold.requested(settling: "po"), .audit, "settling twice keeps it")
        hold.landed(on: .overview)
        XCTAssertNil(hold.requested(settling: "po"), "leaving Audit ends it")
        hold.ask(for: "po")
        XCTAssertNil(hold.requested(settling: "other"))
        XCTAssertNil(hold.requested(settling: "po"), "a later visit is not held")
    }

    /// Two workspaces can have the same products, and then nothing else settles on a switch.
    func testSwitchingWorkspacesSettlesTheConfigDoctorHold() throws {
        let content = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/ContentView.swift"),
            encoding: .utf8)
        // Settling, not only dropping the hold: nothing else moves the tab off Audit then.
        let wired = #"onChange\(of: workspace\.profile\)[^}]*settleOnVisibleTab\(\)"#
        XCTAssertNotNil(content.range(of: wired, options: .regularExpression))
    }

    func testAfterVisibilityChangeSendsAHiddenPartWithNoSiblingToOverview() {
        let (visibility, composition) = products(.jamfSchool)
        XCTAssertEqual(Tab.afterVisibilityChange(
            current: .protectDashboard, visibility: visibility, composition: composition),
                       .overview)
    }

    func testAfterVisibilityChangeSendsAHiddenNonPartTabToOverview() {
        let (visibility, composition) = products(.jamfSchool)
        XCTAssertEqual(Tab.afterVisibilityChange(
            current: .backups, visibility: visibility, composition: composition), .overview)
    }

    /// A managed `hiddenTabs` change that hides the open part or the open tab moves the window
    /// to the host's next visible part, or to Overview when the whole host is hidden.
    func testAManagedHiddenTabsChangeMovesTheOpenTab() {
        let environment = EnvironmentProducts(products: [.jamfPro], composition: .mixed)
        func settled(_ raw: String, from tab: Tab) -> Tab {
            Tab.afterVisibilityChange(
                current: tab, visibility: TabVisibility.parse(raw).limited(to: environment),
                composition: .mixed)
        }
        XCTAssertEqual(settled("patch", from: .patch), .updates)
        XCTAssertEqual(settled("patch,updates", from: .patch), .overview)
        XCTAssertEqual(settled("audit", from: .audit), .overview)
        XCTAssertEqual(settled("audit", from: .patch), .patch)
    }

    func testVisibleTabStays() {
        let (visibility, composition) = products(.jamfPro, .protect)
        for tab in [Tab.securityPosture, .protectDashboard, .patch, .devices] {
            XCTAssertEqual(Tab.afterVisibilityChange(
                current: tab, visibility: visibility, composition: composition), tab)
        }
    }

    func testDefaultPartIsTheFirstVisibleOfferedPartInSwitcherOrder() {
        let (visibility, composition) = products(.jamfPro, .protect, .securityCloud)
        XCTAssertEqual(Tab.defaultPart(of: .security, visibility: visibility,
                                       composition: composition), .securityPosture)
    }

    func testDefaultPartOnAMobileOnlyWorkspaceWithSecurityCloudIsSecurityCloud() {
        let (visibility, composition) = products(
            .jamfPro, .protect, .securityCloud, composition: .mobileOnly)
        XCTAssertEqual(Tab.defaultPart(of: .security, visibility: visibility,
                                       composition: composition), .securityCloud)
        let (noCloud, _) = products(.jamfPro, .protect, composition: .mobileOnly)
        XCTAssertEqual(Tab.defaultPart(of: .security, visibility: noCloud,
                                       composition: .mobileOnly), .securityPosture)
    }

    /// While the trend store has not loaded the composition is unknown, and the default is
    /// the first visible part rather than a guess about devices.
    func testDefaultPartWhileCompositionIsUnknownIsTheFirstVisibleOfferedPart() {
        let (visibility, composition) = products(
            .jamfPro, .securityCloud, composition: .unknown)
        XCTAssertEqual(Tab.defaultPart(of: .security, visibility: visibility,
                                       composition: composition), .securityPosture)
    }

    func testDefaultPartSkipsAHiddenPartInTheOrder() {
        let hidden = TabVisibility.parse("securityPosture").limited(to: EnvironmentProducts(
            products: [.jamfPro, .protect, .securityCloud], composition: .mixed))
        XCTAssertEqual(Tab.defaultPart(of: .security, visibility: hidden, composition: .mixed),
                       .protectDashboard)
    }

    func testDefaultPartOfAHostWithNoVisiblePartIsNil() {
        let (visibility, composition) = products(.jamfSchool)
        XCTAssertNil(Tab.defaultPart(of: .security, visibility: visibility,
                                     composition: composition))
    }

    func testHostMappingNamesTheRowForEveryPartAndSelfForEveryOtherTab() {
        let hosts = Tab.allCases.filter { !$0.parts.isEmpty }
        for tab in Tab.allCases {
            XCTAssertEqual(tab.host, hosts.first { $0.parts.contains(tab) } ?? tab)
        }
        XCTAssertEqual(Tab.security.parts, [.securityPosture, .protectDashboard, .securityCloud])
        XCTAssertEqual(Tab.compliance.parts, [.compliancePosture, .complianceBenchmarks])
        XCTAssertEqual(Tab.patchUpdates.parts, [.patch, .updates])
        XCTAssertEqual(Tab.reportHistory.parts, [.reports, .runs])
        XCTAssertTrue(Tab.overview.parts.isEmpty)
    }

    // MARK: - Helpers

    private func makeProfiles(_ names: [String]) -> [JamfCLIProfile] {
        names.map { JamfCLIProfile(name: $0, url: "", schedules: 0, status: .idle) }
    }
}
