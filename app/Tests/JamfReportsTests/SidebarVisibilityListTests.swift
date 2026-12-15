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

    func testTheGroupsAreTheSidebarsInTheSidebarsOrder() {
        let sidebar = Tab.navGroups.map(\.label)
        let shown = SettingsView.toggleableGroups(environment: .demo).map(\.label)
        XCTAssertEqual(shown.filter { $0 != Tab.security.label },
                       sidebar.filter { shown.contains($0) })
        let fleet = SettingsView.toggleableGroups(environment: .demo).first { $0.label == "FLEET" }
        XCTAssertEqual(fleet?.tabs, [.groupInventory], "Jamf Protect moved to Security")
        XCTAssertFalse(shown.contains("SYSTEM"), "Settings is core, so its group is empty")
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

    /// The Security group lists the three parts, sits just before the group that held the row,
    /// has no row for `.security` itself and keeps labels unique.
    func testTheSecurityGroupListsItsPartsBeforeTheGroupThatHeldIt() {
        let groups = SettingsView.toggleableGroups(environment: .demo)
        let labels = groups.map(\.label)
        XCTAssertEqual(Set(labels).count, labels.count, "labels stay unique")
        let security = groups.first { $0.label == "Security" }
        XCTAssertEqual(security?.tabs, [.securityPosture, .protectDashboard, .securityCloud])
        XCTAssertFalse(groups.flatMap(\.tabs).contains(.security))
        let index = labels.firstIndex(of: "Security")
        XCTAssertEqual(index.map { labels[$0 + 1] }, "POSTURE")
        let posture = groups.first { $0.label == "POSTURE" }
        XCTAssertEqual(posture?.tabs, [.compliancePosture, .complianceBenchmarks, .outreach],
                       "Posture left it for the Security group")
    }

    /// A School workspace with Protect gets a Security group with Jamf Protect only.
    func testSchoolWithProtectShowsJamfProtectInTheSecurityGroup() {
        let groups = SettingsView.toggleableGroups(
            environment: SchoolWorkspaceTests.env(.jamfSchool, .protect))
        XCTAssertEqual(groups.first { $0.label == "Security" }?.tabs, [.protectDashboard])
        let none = SettingsView.toggleableGroups(
            environment: SchoolWorkspaceTests.env(.jamfSchool))
        XCTAssertNil(none.first { $0.label == "Security" })
    }
}
