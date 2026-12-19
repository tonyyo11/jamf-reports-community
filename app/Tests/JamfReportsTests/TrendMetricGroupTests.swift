import XCTest

@testable import JamfReports

final class TrendMetricGroupTests: XCTestCase {
    typealias Metric = TrendSeries.Metric

    private var productLists: [(Metric.Group, [Metric])] {
        [
            (.allMobile, Metric.mobileMetrics), (.protect, Metric.protectMetrics),
            (.securityCloud, Metric.securityCloudMetrics), (.server, Metric.serverHealthMetrics),
            (.deployment, Metric.deploymentMetrics), (.macs, Metric.managementMetrics),
        ]
    }

    func testEveryMetricInAllCasesAndEveryAgentIsUnderMacs() {
        for metric in Metric.allCases + [.agent("Falcon"), .agent("a:b,c")] {
            XCTAssertEqual(metric.group, .macs, metric.rawValue)
        }
    }

    func testEachProductListHasTheHeadingOfItsList() {
        for (group, list) in productLists {
            XCTAssertFalse(list.isEmpty)
            for metric in list { XCTAssertEqual(metric.group, group, metric.rawValue) }
        }
    }

    /// Table 1.1 of the design, written out so a wrong switch and a wrong list cannot agree.
    func testTableRowsOfSpecSection11MatchExactly() {
        let table: [(Metric, Metric.Group)] = [
            (.stability, .macs), (.activeDevices, .macs), (.compliance, .macs),
            (.fileVault, .macs), (.osCurrent, .macs), (.edrAgent, .macs), (.stale, .macs),
            (.patch, .macs), (.securityScore, .macs), (.mscpBandTrend, .macs),
            (.managedDevices, .macs), (.sip, .macs), (.firewall, .macs), (.gatekeeper, .macs),
            (.agent("X"), .macs),
            (.mobileManaged, .allMobile), (.mobileOSCurrent, .allMobile),
            (.mobilePasscode, .allMobile), (.mobileSupervised, .allMobile),
            (.mobileDataProtection, .allMobile), (.mobileStale, .allMobile),
            (.mobileJailbroken, .allMobile),
            (.protectComputers, .protect), (.protectMatched, .protect),
            (.protectOpenAlerts, .protect), (.protectSignaturesBehind, .protect),
            (.protectAgentBehind, .protect), (.protectDisconnected, .protect),
            (.securityCloudDevices, .securityCloud), (.securityCloudMatched, .securityCloud),
            (.securityCloudHighRisk, .securityCloud),
            (.serverCredentialSoonestDays, .server), (.jamfProNotifications, .server),
            (.lapsPending, .server), (.adeSyncFailing, .server),
            (.appInstallersAtLevel, .deployment), (.patchPoliciesAtLevel, .deployment),
            (.mdmProfileNotExpired, .macs), (.userApprovedMdm, .macs),
            (.automatedEnrollment, .macs), (.attested, .macs),
        ]
        XCTAssertEqual(table.count, 41)
        for (metric, group) in table { XCTAssertEqual(metric.group, group, metric.rawValue) }
    }

    func testNoMetricIsInTwoLists() {
        let lists = productLists.map(\.1) + [Metric.allCases]
        let all = lists.flatMap { $0 }
        XCTAssertEqual(all.count, Set(all).count)
    }

    func testSchoolMetricsHaveNoHeadingOfTheirOwn() {
        for metric in Metric.schoolMetrics {
            let home: Metric.Group = metric.isMobile ? .allMobile : .macs
            XCTAssertEqual(metric.group, home, metric.rawValue)
        }
        XCTAssertTrue(Metric.schoolMetrics.contains { $0.group == .macs })
        XCTAssertTrue(Metric.schoolMetrics.contains { $0.group == .allMobile })
    }

    func testPlatformLineGroupIsItsOwnPlatformForAllSevenFigures() {
        XCTAssertEqual(TrendSeries.MobileFigure.allCases.map(\.metric), Metric.mobileMetrics)
        for figure in TrendSeries.MobileFigure.allCases {
            XCTAssertEqual(Metric.mobilePlatform("iPadOS", figure).group, .platform("iPadOS"))
            XCTAssertEqual(Metric.mobilePlatform("Other", figure).group, .platform("Other"))
        }
    }

    /// Table 1.1's Covers column, written out so a wrong switch and a wrong list cannot agree.
    func testCoversMatchesTableRowsForEveryMetric() {
        let table: [(Metric, Metric.Coverage)] = [
            (.stability, .macs), (.activeDevices, .macs), (.compliance, .macs),
            (.fileVault, .macs), (.osCurrent, .macs), (.edrAgent, .macs), (.stale, .macs),
            (.patch, .macs), (.securityScore, .macs), (.mscpBandTrend, .macs),
            (.managedDevices, .macs), (.sip, .macs), (.firewall, .macs), (.gatekeeper, .macs),
            (.agent("X"), .macs),
            (.mobileManaged, .allMobile), (.mobileOSCurrent, .allMobile),
            (.mobilePasscode, .allMobile), (.mobileSupervised, .allMobile),
            (.mobileDataProtection, .allMobile), (.mobileStale, .allMobile),
            (.mobileJailbroken, .allMobile),
            (.protectComputers, .protectComputers), (.protectMatched, .protectComputers),
            (.protectOpenAlerts, .protectComputers), (.protectSignaturesBehind, .protectComputers),
            (.protectAgentBehind, .protectComputers), (.protectDisconnected, .protectComputers),
            (.securityCloudDevices, .securityCloud), (.securityCloudMatched, .securityCloud),
            (.securityCloudHighRisk, .securityCloud),
            (.serverCredentialSoonestDays, .server), (.jamfProNotifications, .server),
            (.lapsPending, .macsFromServer), (.adeSyncFailing, .server),
            (.appInstallersAtLevel, .macsFromServer), (.patchPoliciesAtLevel, .macsFromServer),
            (.mdmProfileNotExpired, .macs), (.userApprovedMdm, .macs),
            (.automatedEnrollment, .macs), (.attested, .macs),
            (.mobilePlatform("iPadOS", .managed), .platform),
        ]
        XCTAssertEqual(table.count, 42)
        for (metric, covers) in table { XCTAssertEqual(metric.covers, covers, metric.rawValue) }
    }
}
