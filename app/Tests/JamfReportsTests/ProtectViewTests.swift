import XCTest
import SwiftUI
@testable import JamfReports

/// Protect page tests: the agent-version card and the page's pure helpers.
@MainActor
final class ProtectViewTests: XCTestCase {

    /// The card was the deep dive's; it now shows for everyone whenever there are computers.
    func testAgentVersionsShownWithoutAnyFlag() {
        XCTAssertTrue(ProtectView.showsAgentVersions(DemoData.protectSnapshot))
        XCTAssertFalse(ProtectView.showsAgentVersions(.empty))
    }

    func testViewConstructs() throws {
        let workspace = WorkspaceStore()
        workspace.demoMode = true
        _ = ProtectView().environment(workspace)
    }

    func testPlanTelemetryTagNamesTheAssignedConfiguration() {
        XCTAssertEqual(ProtectView.telemetryTag("Standard Telemetry"),
                       "Telemetry: Standard Telemetry")
        XCTAssertEqual(ProtectView.telemetryTag(nil), "No telemetry")
        XCTAssertEqual(ProtectView.telemetryTag(""), "No telemetry")
    }

    /// Protect's real ALERT_STATUS values get a spaced display form; an
    /// unrecognised value passes through unchanged; empty/nil is "Unknown".
    func testStatusLabelMapsRealAlertStatusValues() {
        XCTAssertEqual(ProtectView.statusLabel("New"), "New")
        XCTAssertEqual(ProtectView.statusLabel("InProgress"), "In Progress")
        XCTAssertEqual(ProtectView.statusLabel("Resolved"), "Resolved")
        XCTAssertEqual(ProtectView.statusLabel("AutoResolved"), "Auto Resolved")
        XCTAssertEqual(ProtectView.statusLabel("SomeFutureStatus"), "SomeFutureStatus")
        XCTAssertEqual(ProtectView.statusLabel(nil), "Unknown")
        XCTAssertEqual(ProtectView.statusLabel(""), "Unknown")
    }

    func testAlertCountTextSaysHowManyAreOpenWhenTheyDiffer() {
        XCTAssertEqual(ProtectView.alertCountText(total: 8, open: 2), "8 alerts (2 open)")
        XCTAssertEqual(ProtectView.alertCountText(total: 1, open: 0), "1 alert (0 open)")
        XCTAssertEqual(ProtectView.alertCountText(total: 3, open: 3), "3 alerts")
    }

    /// Demo data must stay inside Jamf Protect's own enums — the screen shipped
    /// with Critical/Open/Investigating/Closed, none of which Protect sends, so
    /// the demo tenant advertised states the real one can never reach.
    func testDemoAlertsUseValuesProtectActuallySends() {
        let severities: Set<String> = ["High", "Medium", "Low", "Informational"]
        let statuses: Set<String> = ["New", "InProgress", "Resolved", "AutoResolved"]
        let alerts = DemoData.protectSnapshot.alerts
        XCTAssertFalse(alerts.isEmpty)
        for alert in alerts {
            XCTAssertTrue(severities.contains(alert.severity ?? ""),
                          "\(alert.severity ?? "nil") is not a Protect SEVERITY")
            XCTAssertTrue(statuses.contains(alert.status ?? ""),
                          "\(alert.status ?? "nil") is not a Protect ALERT_STATUS")
        }
    }

    /// Protect leaves a field out when it has no value for it (CLAUDE.md, "jamf-cli JSON Shapes"),
    /// and `ProtectComputerRow` decodes an absent or unrecognised Full Disk Access status to nil.
    func testStatePillShowsUnknownInTheNeutralToneWhenNotReported() {
        let unknown = ProtectView.statePill(nil, trueLabel: "Yes", falseLabel: "No")
        XCTAssertEqual(unknown.text, "Unknown")
        XCTAssertEqual(unknown.tone, .muted)
        XCTAssertNil(unknown.icon)
    }

    func testStatePillKeepsTheReportedLabels() {
        let granted = ProtectView.statePill(true, trueLabel: "Yes", falseLabel: "No")
        XCTAssertEqual(granted.text, "Yes")
        XCTAssertEqual(granted.tone, .teal)
        XCTAssertEqual(granted.icon, "checkmark")
        let denied = ProtectView.statePill(false, trueLabel: "Yes", falseLabel: "No")
        XCTAssertEqual(denied.text, "No")
        XCTAssertEqual(denied.tone, .muted)
        XCTAssertEqual(denied.icon, "xmark")
    }

    func testSpokenStateSaysUnknownNotDenied() {
        XCTAssertEqual(
            ProtectView.spokenState(nil, trueWord: "granted", falseWord: "denied"), "unknown")
        XCTAssertEqual(
            ProtectView.spokenState(true, trueWord: "granted", falseWord: "denied"), "granted")
        XCTAssertEqual(
            ProtectView.spokenState(false, trueWord: "granted", falseWord: "denied"), "denied")
    }

    /// The alert fixture is synthetic (its README says so); its first two alerts carry the
    /// comma-joined analytic names Protect writes, the third carries none.
    func testAnalyticsIsDecodedAsRule() throws {
        let fixtures = TestFixtures.dir("jamf-cli-data")
        let alerts = ProtectDashboardService.load(
            overviewURL: nil,
            alertsURL: fixtures.appendingPathComponent("protect-alerts/alerts_happy.json"),
            computersURL: nil).alerts
        XCTAssertEqual(alerts[0].analytics,
                       "Suspicious Process Execution, Unsigned Binary Launch")
        XCTAssertEqual(alerts[1].analytics, "Document Drop")
        XCTAssertNil(alerts[2].analytics, "an absent analytics is nil, not an empty rule")
    }

    /// The Mac count and its link replaced the "Macs have no Protect record" line and the
    /// capped list: the note list no longer carries it.
    func testMatchNotesNoLongerCarryTheMacsWithoutProtectLine() {
        let match = ProtectProCorrelation(
            protectCount: 3, matched: 1, proWithoutProtect: [proMac("A")])
        XCTAssertEqual(ProtectView.matchNotes(match), [])
    }

    // MARK: - Jamf Pro match text

    private func protectRows(_ count: Int) throws -> [ProtectComputerRow] {
        let data = try JSONSerialization.data(
            withJSONObject: (0..<count).map { ["uuid": "u\($0)", "hostname": "h\($0)"] })
        return try JSONDecoder().decode([ProtectComputerRow].self, from: data)
    }

    private func proMac(_ serial: String) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: serial, source: "test")
        record.serial = serial
        return record
    }

    /// Every Mac left out by the Unmanaged setting is not an inventory that was never collected:
    /// the card says so instead of telling the admin to collect it again.
    func testAnInventoryTheScopeLeftEveryMacOutOfSaysSoNotToCollectIt() throws {
        let left = try ProtectProCorrelation.build(
            protect: protectRows(2), pro: [], leftOut: [proMac("L1"), proMac("L2")])
        XCTAssertEqual(left.inventorySize, 0)
        XCTAssertEqual(left.leftOutSize, 2)
        XCTAssertEqual(
            ProtectView.emptyInventoryText(left),
            "Every Jamf Pro Mac was left out because unmanaged devices are left out, so there is "
                + "nothing to match Protect computers to.")
        let never = try ProtectProCorrelation.build(protect: protectRows(2), pro: [], leftOut: [])
        XCTAssertEqual(never.leftOutSize, 0)
        XCTAssertEqual(
            ProtectView.emptyInventoryText(never),
            "Collect Jamf Pro inventory to match Protect computers to Jamf Pro.")
        // A kept Mac with no serial or UDID is not inventory, and it was not left out: the line
        // names the Macs the setting took, not every Mac.
        var unplaced = DeviceInventoryRecord.empty(id: "u", source: "test")
        unplaced.name = "kept, no identifiers"
        let mixed = try ProtectProCorrelation.build(
            protect: protectRows(2), pro: [unplaced], leftOut: [proMac("L1")])
        XCTAssertEqual(mixed.inventorySize, 0)
        XCTAssertEqual(mixed.leftOutSize, 1)
        XCTAssertEqual(
            ProtectView.emptyInventoryText(mixed),
            "Every Jamf Pro Mac with a serial number or UDID was left out because unmanaged "
                + "devices are left out, so there is nothing to match Protect computers to.")
        // A left-out record with no UDID or serial could never have matched, so it is no reason.
        var blank = DeviceInventoryRecord.empty(id: "x", source: "test")
        blank.name = "no identifiers"
        XCTAssertEqual(
            try ProtectProCorrelation.build(protect: protectRows(1), pro: [], leftOut: [blank])
                .leftOutSize, 0)
    }

    func testMatchTextOmitsZeroCounts() {
        let match = ProtectProCorrelation(protectCount: 12, matched: 12)
        XCTAssertEqual(ProtectView.matchSummary(match),
                       "12 of 12 Protect computers match a Jamf Pro computer.")
        XCTAssertEqual(ProtectView.matchNotes(match), [])
    }

    func testMatchTextPlural() throws {
        let match = ProtectProCorrelation(
            protectCount: 10, matched: 3, ambiguous: 2, noIdentifier: 2, duplicates: 2,
            notInPro: try protectRows(3), proWithoutProtect: [proMac("A"), proMac("B")])
        XCTAssertEqual(ProtectView.matchNotes(match), [
            "3 Protect computers have no Jamf Pro record.",
            "2 Protect computers match more than one Jamf Pro computer and are not counted.",
            "2 Protect computers repeat a matched Jamf Pro computer and are counted once.",
            "2 Protect computers report no UUID or serial.",
        ])
    }

    func testMatchTextSingular() throws {
        let match = ProtectProCorrelation(
            protectCount: 1, matched: 0, ambiguous: 1, noIdentifier: 1, duplicates: 1,
            notInPro: try protectRows(1), proWithoutProtect: [proMac("A")])
        XCTAssertEqual(ProtectView.matchSummary(match),
                       "0 of 1 Protect computer matches a Jamf Pro computer.")
        XCTAssertEqual(ProtectView.matchNotes(match), [
            "1 Protect computer has no Jamf Pro record.",
            "1 Protect computer matches more than one Jamf Pro computer and is not counted.",
            "1 Protect computer repeats a matched Jamf Pro computer and is counted once.",
            "1 Protect computer reports no UUID or serial.",
        ])
    }

    /// On a Jamf School workspace the card matches against School inventory and says so.
    func testSchoolMatchTextNamesJamfSchool() throws {
        let match = ProtectProCorrelation(
            inventory: .jamfSchool, protectCount: 2, matched: 1,
            notInPro: try protectRows(1), proWithoutProtect: [proMac("A")])
        XCTAssertEqual(ProtectView.matchSummary(match),
                       "1 of 2 Protect computers match a Jamf School computer.")
        XCTAssertEqual(ProtectView.matchNotes(match), [
            "1 Protect computer has no Jamf School record.",
        ])
        XCTAssertEqual(ProtectView.noInventoryText(.jamfSchool),
                       "Collect Jamf School inventory to match Protect computers to Jamf School.")
        XCTAssertEqual(ProtectView.noInventoryText(.jamfPro),
                       "Collect Jamf Pro inventory to match Protect computers to Jamf Pro.")
    }
}
