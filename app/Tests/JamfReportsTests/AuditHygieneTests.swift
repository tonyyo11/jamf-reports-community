import Foundation
import XCTest
@testable import JamfReports

final class AuditHygieneTests: XCTestCase {

    func testAuditFindingDecoding() throws {
        let json = """
        [
            {
                "name": "Audit failure halt",
                "affected": 52,
                "category": "Logging and Auditing",
                "recommendation": "Configure audit_failure_halt to 2 (suspend)",
                "severity": "CRITICAL"
            },
            {
                "name": "Audit record generation",
                "affected": 0,
                "category": "Logging and Auditing",
                "recommendation": "Ensure auditd is running",
                "severity": "OK"
            }
        ]
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let findings = try decoder.decode([AuditFinding].self, from: json)

        XCTAssertEqual(findings.count, 2)
        XCTAssertEqual(findings[0].name, "Audit failure halt")
        XCTAssertEqual(findings[0].severity, "CRITICAL")
        XCTAssertEqual(findings[1].severity, "OK")
    }

    // MARK: - findings CSV

    /// Finding text comes from jamf-cli; a leading formula sign or a CRLF must not
    /// reach Excel as a formula or a second record.
    func testFindingsCSVNeutralisesFormulasAndQuotesCRLF() {
        let findings = [
            AuditFinding(
                name: "=HYPERLINK(\"http://evil\",\"x\")", affected: 3, category: "Sec, Ops",
                recommendation: "Fix\r\n=1+1", severity: "CRITICAL"),
            AuditFinding(
                name: "@SUM(A1)", affected: 0, category: "+x", recommendation: "-y",
                severity: "OK"),
        ]
        XCTAssertEqual(
            AuditFinding.csv(findings),
            "Severity,Name,Category,Affected,Recommendation\n"
                + "CRITICAL,\"\t=HYPERLINK(\"\"http://evil\"\",\"\"x\"\")\",\"Sec, Ops\",3,"
                + "\"Fix\r\n=1+1\"\n"
                + "OK,\t@SUM(A1),\t+x,0,\t-y")
    }

    // MARK: - affectedDisplay

    /// CRITICAL/WARNING findings with affected==0 must display "—" because
    /// `pro audit` is an instance-config check with no per-device breakdown;
    /// "0 affected" next to CRITICAL would mislead operators into thinking
    /// no remediation is required.
    func testAffectedDisplayDashForNonOKZero() {
        let critical = AuditFinding(
            name: "FileVault Unencrypted",
            affected: 0,
            category: "Encryption",
            recommendation: "Enable FileVault",
            severity: "CRITICAL"
        )
        XCTAssertEqual(critical.affectedDisplay, "—")

        let warning = AuditFinding(
            name: "Outdated OS Version",
            affected: 0,
            category: "Update",
            recommendation: "Install latest OS",
            severity: "WARNING"
        )
        XCTAssertEqual(warning.affectedDisplay, "—")
    }

    /// OK findings with affected==0 must display "0" because the control
    /// passed; "—" here would hide a meaningful zero.
    func testAffectedDisplayZeroForOKFindings() {
        let ok = AuditFinding(
            name: "Audit record generation",
            affected: 0,
            category: "Logging",
            recommendation: "Ensure auditd is running",
            severity: "OK"
        )
        XCTAssertEqual(ok.affectedDisplay, "0")
    }

    /// Findings with a non-zero affected count always display the integer.
    func testAffectedDisplayNumericForNonZero() {
        let critical = AuditFinding(
            name: "Audit failure halt",
            affected: 52,
            category: "Logging",
            recommendation: "Configure audit_failure_halt",
            severity: "CRITICAL"
        )
        XCTAssertEqual(critical.affectedDisplay, "52")
    }

    func testUnusedGroupDecoding() throws {
        let json = """
        [
            {
                "id": "14",
                "name": "All Managed Clients",
                "memberCount": 850,
                "type": "computer_group",
                "reason": "Referenced by 12 policies"
            },
            {
                "id": "101",
                "name": "Unused Test Group",
                "memberCount": 0,
                "type": "smart_group",
                "reason": null
            }
        ]
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let groups = try decoder.decode([UnusedGroup].self, from: json)

        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].id, "14")
        XCTAssertEqual(groups[0].reason, "Referenced by 12 policies")
        XCTAssertEqual(groups[1].reasonLabel, "Not referenced by any policy or profile.")
    }

    /// The analyzer prints 0 for every group. The platform snapshot is the count; with no record
    /// a 0 is unknown, not a count, and a non-zero analyzer count is kept.
    func testMergingLeavesAnUncountedGroupUnknownNotZero() throws {
        func group(_ id: String, _ count: Int) -> UnusedGroup {
            UnusedGroup(id: id, name: id, memberCount: count, type: "smart", reason: nil)
        }
        let analyzed = [group("1", 0), group("2", 0), group("3", 4)]
        let snapshot = Data(#"""
        [{"groupJamfProId": "1", "groupType": "COMPUTER", "membershipCount": 0},
         {"groupJamfProId": "9", "groupType": "COMPUTER", "membershipCount": 5}]
        """#.utf8)
        let merged = UnusedGroup.merging(analyzed, withGroupCounts: snapshot)
        XCTAssertEqual(merged.map(\.memberCount), [0, nil, 4], "1 is a real empty group")
        let none = UnusedGroup.merging(analyzed, withGroupCounts: nil)
        XCTAssertEqual(none.map(\.memberCount), [nil, nil, 4])
        let unreadable = UnusedGroup.merging(analyzed, withGroupCounts: Data("not json".utf8))
        XCTAssertEqual(unreadable.map(\.memberCount), [nil, nil, 4])
    }

    /// A computer and a mobile group can share an id; the analyzer lists computer groups, so
    /// the mobile group's count is never the computer group's, in either row order.
    func testMergingJoinsOnTheComputerRowWhenAMobileGroupSharesTheId() {
        let analyzed = [UnusedGroup(id: "12", name: "g", memberCount: 0, type: "smart", reason: nil)]
        for rows in [
            #"[{"groupJamfProId":"12","groupType":"COMPUTER","membershipCount":0},"#
                + #"{"groupJamfProId":"12","groupType":"MOBILE","membershipCount":40}]"#,
            #"[{"groupJamfProId":"12","groupType":"MOBILE","membershipCount":40},"#
                + #"{"groupJamfProId":"12","groupType":"COMPUTER","membershipCount":0}]"#,
        ] {
            let merged = UnusedGroup.merging(analyzed, withGroupCounts: Data(rows.utf8))
            XCTAssertEqual(merged.map(\.memberCount), [0], rows)
        }
        let mobileOnly = Data(
            #"[{"groupJamfProId":"12","groupType":"MOBILE","membershipCount":40}]"#.utf8)
        XCTAssertEqual(UnusedGroup.merging(analyzed, withGroupCounts: mobileOnly).map(\.memberCount),
                       [nil])
    }

    func testTheMembersPillSaysDashForUncountedRedForEmptyAndAmberUpToFive() {
        func pill(_ count: Int?) -> String {
            let pill = UnusedGroup.memberPill(count)
            return "\(pill.text) \(pill.tone)"
        }
        XCTAssertEqual(pill(nil), "— muted")
        XCTAssertEqual(pill(0), "0 danger")
        XCTAssertEqual(pill(5), "5 warn")
        XCTAssertEqual(pill(6), "6 muted")
    }

    // MARK: - Take-action routing (#184 follow-on)

    private func finding(_ name: String, category: String = "Security") -> AuditFinding {
        AuditFinding(name: name, affected: 1, category: category,
                     recommendation: "r", severity: "WARNING")
    }

    func testAuditActionDestinationRoutesKnownFindings() {
        XCTAssertEqual(auditActionDestination(for: finding("Unencrypted devices"))?.tab, .securityPosture)
        XCTAssertEqual(auditActionDestination(for: finding("Stale check-in (>14 days)", category: "Compliance"))?.tab, .outreach)
        XCTAssertEqual(auditActionDestination(for: finding("Policies with no scope", category: "Hygiene"))?.tab, .policyProfile)
        XCTAssertEqual(auditActionDestination(for: finding("Gatekeeper disabled"))?.tab, .securityPosture)
        let failedFinding = finding("Devices with failed MDM commands", category: "Command health")
        XCTAssertEqual(auditActionDestination(for: failedFinding)?.tab, .devices)
        let staleFinding = finding(
            "MDM commands pending more than 7 days", category: "Command health"
        )
        XCTAssertEqual(auditActionDestination(for: staleFinding)?.tab, .devices)
    }

    func testAuditActionDestinationCategoryFallback() {
        XCTAssertEqual(auditActionDestination(for: finding("Mystery finding", category: "Compliance"))?.tab, .compliancePosture)
        XCTAssertNil(auditActionDestination(for: finding("Mystery finding", category: "Inventory")),
                     "unknown name + category routes nowhere rather than somewhere wrong")
    }

    // MARK: - Name-based routes not previously covered

    func testAuditActionDestinationPatchNameRoutesToPatch() {
        XCTAssertEqual(auditActionDestination(for: finding("Patch compliance gap"))?.tab, .patch)
    }

    func testAuditActionDestinationUpdateNameRoutesToUpdates() {
        XCTAssertEqual(auditActionDestination(for: finding("Update plan failures"))?.tab, .updates)
    }

    func testAuditActionDestinationExtensionAttributeNameRoutesToEA() {
        XCTAssertEqual(
            auditActionDestination(for: finding("Extension attribute coverage low"))?.tab,
            .extensionAttributes
        )
    }

    func testAuditActionDestinationGroupNameRoutesToGroupInventory() {
        XCTAssertEqual(auditActionDestination(for: finding("Unused group detected"))?.tab, .groupInventory)
    }
}
