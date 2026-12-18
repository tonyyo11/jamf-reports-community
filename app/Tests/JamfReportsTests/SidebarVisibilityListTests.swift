import XCTest
@testable import JamfReports

final class SidebarVisibilityListTests: XCTestCase {

    private var listed: [Tab] {
        SettingsView.toggleableGroups(environment: .demo).flatMap(\.tabs)
    }

    /// Every tab the user may hide has a switch, once, and no tab that cannot be hidden does.
    /// The Security row has none: its parts do, and hiding all of them hides the row.
    func testEveryHideableTabHasExactlyOneSwitch() {
        let hideable = Tab.allCases.filter { !$0.isCoreTab && $0.parts.isEmpty }
        XCTAssertEqual(Set(listed), Set(hideable))
        XCTAssertEqual(listed.count, hideable.count, "no tab listed twice")
        XCTAssertTrue(listed.allSatisfy { !$0.isCoreTab })
    }

    func testGroupsAndSearchesCanBeHidden() {
        XCTAssertTrue(listed.contains(.groupInventory))
        var visibility = TabVisibility()
        visibility.toggle(.groupInventory)
        XCTAssertFalse(visibility.isVisible(.groupInventory))
        XCTAssertTrue(TabVisibility.parse(visibility.serialize()).isVisible(.protectDashboard))
    }

    /// One group per sidebar group, in its order, keyed by the stable id; Settings and the
    /// other core rows are not listed, so CONFIGURATION still lists its hideable rows.
    func testTheGroupsAreTheSidebarsInTheSidebarsOrder() {
        let groups = SettingsView.toggleableGroups(environment: .demo)
        XCTAssertEqual(groups.map(\.id), Tab.navGroups.map(\.id))
        XCTAssertEqual(groups.map(\.label), Tab.navGroups.map(\.label))
        XCTAssertEqual(Set(groups.map(\.id)).count, groups.count, "ids are unique")
        let sidebar = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.tabs) })
        XCTAssertEqual(sidebar[.today], [.fleet, .trends, .audit])
        XCTAssertEqual(sidebar[.configuration], [.config, .customize, .backups])
    }

    /// A host has no switch; its available, non-core parts are plain rows in its own group,
    /// next to the group's other rows, in the sidebar's order.
    func testHostPartsAreRowsInTheirHostsGroup() {
        let groups = Dictionary(uniqueKeysWithValues:
            SettingsView.toggleableGroups(environment: .demo).map { ($0.id, $0.tabs) })
        XCTAssertEqual(groups[.security],
                       [.securityPosture, .protectDashboard, .securityCloud,
                        .compliancePosture, .complianceBenchmarks])
        XCTAssertEqual(groups[.operations],
                       [.patch, .updates, .ddmBlueprints, .policyProfile, .extensionAttributes,
                        .groupInventory, .outreach])
        XCTAssertEqual(groups[.reports], [.reports, .runs, .schedules])
        let flat = groups.values.flatMap { $0 }
        for host in [Tab.security, .compliance, .patchUpdates, .reportHistory] {
            XCTAssertFalse(flat.contains(host), "\(host) has no switch of its own")
        }
    }

    func testTheCoreHelpTextNamesTheCoreRowsInSidebarOrder() {
        XCTAssertEqual(SettingsView.coreTabNames, "Overview, Devices, Data Sources, and Settings")
    }

    /// A Jamf School workspace lists only the tabs it has.
    func testSchoolListsOnlyItsOwnTabs() {
        let school = SettingsView.toggleableGroups(
            environment: SchoolWorkspaceTests.env(.jamfSchool)).flatMap(\.tabs)
        XCTAssertEqual(Set(school), Tab.schoolTabs.filter { !$0.isCoreTab })
        XCTAssertFalse(school.contains(.devices), "Devices is the School core tab")
        XCTAssertTrue(school.contains(.fleet), "a School workspace has Fleet, and may hide it")
        XCTAssertFalse(school.contains(.protectDashboard))
        let withProtect = SettingsView.toggleableGroups(
            environment: SchoolWorkspaceTests.env(.jamfSchool, .protect))
            .flatMap(\.tabs)
        XCTAssertEqual(Set(withProtect), Set(school).union([.protectDashboard, .backups]))
    }

    /// A School workspace with Protect lists Jamf Protect in the Security group.
    func testSchoolWithProtectShowsJamfProtectInTheSecurityGroup() {
        let groups = SettingsView.toggleableGroups(
            environment: SchoolWorkspaceTests.env(.jamfSchool, .protect))
        XCTAssertEqual(groups.first { $0.id == .security }?.tabs, [.protectDashboard])
        let none = SettingsView.toggleableGroups(
            environment: SchoolWorkspaceTests.env(.jamfSchool))
        XCTAssertNil(none.first { $0.id == .security })
        XCTAssertNil(none.first { $0.id == .operations }, "no Jamf Pro tab, no group")
    }
}
