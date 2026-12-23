import XCTest
@testable import JamfReports

/// The five sidebar groups and the rows each workspace kind shows (sidebar spec, "Before and
/// after"): same order everywhere, a row absent when its product is, no empty group.
final class SidebarGroupsTests: XCTestCase {
    private func shown(_ products: EnvironmentProducts.Product...) -> [(Tab.NavGroup.ID, [Tab])] {
        shown(EnvironmentProducts(products: Set(products), composition: .unknown))
    }

    private func shown(_ environment: EnvironmentProducts) -> [(Tab.NavGroup.ID, [Tab])] {
        let visibility = TabVisibility().limited(to: environment)
        return Tab.navGroups.compactMap { group in
            let rows = group.items.filter { visibility.isVisible($0) }
            return rows.isEmpty ? nil : (group.id, rows)
        }
    }

    private func assertGroups(
        _ actual: [(Tab.NavGroup.ID, [Tab])], _ expected: [(Tab.NavGroup.ID, [Tab])],
        _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(actual.map(\.0), expected.map(\.0), message, file: file, line: line)
        XCTAssertEqual(actual.map(\.1), expected.map(\.1), message, file: file, line: line)
    }

    private let proRows: [(Tab.NavGroup.ID, [Tab])] = [
        (.today, [.overview, .fleet, .devices, .trends, .audit]),
        (.security, [.security, .compliance]),
        (.operations, [.patchUpdates, .ddmBlueprints, .policyProfile, .extensionAttributes,
                       .groupInventory, .outreach]),
        (.reports, [.reportHistory, .schedules]),
        (.configuration, [.config, .customize, .sources, .backups, .settings]),
    ]

    func testJamfProWithEveryProductHasTwentyRowsInFiveGroups() {
        let all = shown(.jamfPro, .platform, .protect, .securityCloud)
        assertGroups(all, proRows, "Jamf Pro with every product")
        XCTAssertEqual(all.flatMap(\.1).count, 20)
        assertGroups(shown(EnvironmentProducts.demo), proRows, "the demo's full workspace")
    }

    /// No Platform API: Benchmarks and the add-ons go, the rows stay (a host stays while one
    /// part is available).
    func testJamfProAloneKeepsEveryRow() {
        assertGroups(shown(.jamfPro), proRows, "Jamf Pro alone")
    }

    func testJamfSchoolHasNineRowsInThreeGroups() {
        let school = shown(.jamfSchool)
        assertGroups(school, [
            (.today, [.overview, .fleet, .devices, .trends]),
            (.reports, [.reportHistory, .schedules]),
            (.configuration, [.config, .sources, .settings]),
        ], "Jamf School")
        XCTAssertEqual(school.flatMap(\.1).count, 9)
    }

    func testJamfSchoolWithProtectAddsSecurityAndBackups() {
        let school = shown(.jamfSchool, .protect)
        assertGroups(school, [
            (.today, [.overview, .fleet, .devices, .trends]),
            (.security, [.security]),
            (.reports, [.reportHistory, .schedules]),
            (.configuration, [.config, .sources, .backups, .settings]),
        ], "Jamf School with Protect")
        XCTAssertEqual(school.flatMap(\.1).count, 11)
    }

    func testProtectOnlyHasEightRowsInFourGroups() {
        let protectOnly = shown(.protect)
        assertGroups(protectOnly, [
            (.today, [.overview, .trends]),
            (.security, [.security]),
            (.reports, [.reportHistory, .schedules]),
            (.configuration, [.config, .sources, .settings]),
        ], "Protect only")
        XCTAssertEqual(protectOnly.flatMap(\.1).count, 8)
    }

    func testAHostKeepsItsRowWhileOnePartShows() {
        let visibility = TabVisibility().limited(to: EnvironmentProducts(
            products: [.protect, .securityCloud], composition: .unknown))
        XCTAssertTrue(visibility.isVisible(.security))
        XCTAssertEqual(Tab.security.parts.filter { visibility.isVisible($0) },
                       [.protectDashboard, .securityCloud])
        XCTAssertFalse(visibility.isVisible(.compliance))
    }

    func testGroupIdsAreUniqueAndEveryGroupHasAnId() {
        let ids = Tab.navGroups.map(\.id)
        XCTAssertEqual(ids, Tab.NavGroup.ID.allCases)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    /// Compact mode shows icons only, so no two rows may share one.
    func testRowSymbolsAreUnique() {
        let rows = Tab.sidebarOrder
        XCTAssertEqual(Set(rows.map(\.sfSymbol)).count, rows.count)
    }

    func testEveryRowIsAHostOrAPlainTabAndNoPartIsListed() {
        let listed = Tab.sidebarOrder
        XCTAssertEqual(listed.count, Set(listed).count)
        for row in listed { XCTAssertEqual(row.host, row, "\(row) is a part, not a row") }
        let parts = Set(Tab.allCases.flatMap(\.parts))
        XCTAssertTrue(Set(listed).isDisjoint(with: parts))
        XCTAssertEqual(Set(listed).union(parts).union([.onboarding]), Set(Tab.allCases))
    }

    func testEveryHostPartBelongsToOneHost() {
        let hosts = Tab.allCases.filter { !$0.parts.isEmpty }
        XCTAssertEqual(Set(hosts), [.security, .compliance, .patchUpdates, .reportHistory])
        let parts = hosts.flatMap(\.parts)
        XCTAssertEqual(parts.count, Set(parts).count)
        for host in hosts { for part in host.parts { XCTAssertEqual(part.host, host) } }
    }

    func testTheGeneratedCountSitsOnTheReportHistoryRowOnly() {
        func badge(_ tab: Tab) -> String? {
            Sidebar.badgeText(
                for: tab, trends: 3, reports: 12, schedules: 2, visibility: TabVisibility(),
                schedulesUnreadable: false)
        }
        XCTAssertEqual(badge(.reportHistory), "12")
        XCTAssertEqual(badge(.trends), "3")
        XCTAssertEqual(badge(.schedules), "2")
        for tab in Tab.allCases where ![.reportHistory, .trends, .schedules].contains(tab) {
            XCTAssertNil(badge(tab), "\(tab) has no badge")
        }
        XCTAssertNil(Sidebar.badgeText(
            for: .reportHistory, trends: 0, reports: 0, schedules: 0, visibility: TabVisibility(),
            schedulesUnreadable: false))
    }

    func testTheGeneratedCountHidesWithTheGeneratedPart() {
        var visibility = TabVisibility()
        visibility.toggle(.reports)
        XCTAssertNil(Sidebar.badgeText(
            for: .reportHistory, trends: 3, reports: 12, schedules: 2, visibility: visibility,
            schedulesUnreadable: false))
        XCTAssertEqual(Sidebar.badgeText(
            for: .trends, trends: 3, reports: 12, schedules: 2, visibility: visibility,
            schedulesUnreadable: false), "3")
    }
}
