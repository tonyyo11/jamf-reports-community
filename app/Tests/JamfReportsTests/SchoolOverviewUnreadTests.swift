import SwiftUI
import XCTest
@testable import JamfReports

/// A School list that does not read keeps its place on the Overview and says so.
@MainActor
final class SchoolOverviewUnreadTests: XCTestCase {
    private let overviewRows = SchoolRows.json([
        SchoolRows.row("school-overview", 1, ["resource": "Classes", "value": "7"]),
    ])

    /// The Overview's text for a workspace holding `lists` (kind: file text).
    private func overview(
        _ lists: [String: String], config: String? = nil, showing expected: String
    ) async throws -> [String] {
        let fixture = try FleetScopeWorkspace(profile: "schoolunread", test: self)
        if let config {
            try Data(config.utf8)
                .write(to: fixture.workspace.appendingPathComponent("config.yaml"))
        }
        for (kind, text) in lists {
            let folder = fixture.dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8)
                .write(to: folder.appendingPathComponent("\(kind)_20261019T080000.json"))
        }
        let store = WorkspaceStore(demoMode: false, tickerRegistrar: StubTickerRegistrar())
        store.profile = fixture.profile
        return try await AccessibilityTree.text(
            of: SchoolOverviewView().environment(store), showing: expected)
    }

    private func saysUnread(_ title: String, _ text: [String]) -> Bool {
        text.contains { $0.hasPrefix(title) && $0.contains("could not be read") }
    }

    func testAnUnreadDeviceListKeepsACardAndTheCountsStay() async throws {
        let text = try await overview(
            [SchoolFleetService.devicesKind: "not json",
             SchoolFleetService.overviewKind: overviewRows], showing: "Classes")
        XCTAssertTrue(saysUnread("Devices", text), "\(text)")
        XCTAssertFalse(saysUnread("In Jamf School", text), "\(text)")
        XCTAssertTrue(text.contains { $0.contains("Classes") }, "\(text)")
    }

    func testAnUnreadOverviewKeepsACardAndTheDeviceTilesStay() async throws {
        let text = try await overview(
            [SchoolFleetService.devicesKind: SchoolRows.json([SchoolRows.device(1)]),
             SchoolFleetService.overviewKind: "not json"], showing: "In Jamf School")
        XCTAssertTrue(saysUnread("In Jamf School", text), "\(text)")
        XCTAssertFalse(saysUnread("Devices", text), "\(text)")
        XCTAssertTrue(text.contains { $0.hasPrefix("Supervised") }, "\(text)")
    }

    func testAnUnreadEnrollmentListKeepsItsCard() async throws {
        let title = "Automated Device Enrollment"
        let text = try await overview(
            [SchoolFleetService.devicesKind: SchoolRows.json([SchoolRows.device(1)]),
             SchoolFleetService.depDevicesKind: "not json"], showing: title)
        // The Device health row starts with the same words; the card is the other element.
        XCTAssertTrue(text.contains {
            $0.hasPrefix(title) && $0.contains("could not be read") && !$0.contains("not enrolled")
        }, "\(text)")
    }

    /// With no other snapshot the unread overview is all there is, and it is not "no data".
    func testAnUnreadOverviewAloneSaysSoAndIsNotNeverCollected() async throws {
        let text = try await overview(
            [SchoolFleetService.overviewKind: "not json"], showing: "In Jamf School")
        XCTAssertTrue(saysUnread("In Jamf School", text), "\(text)")
        XCTAssertFalse(text.contains { $0.contains("No Jamf School data yet") }, "\(text)")
    }

    /// A data folder the path rules refuse proves no collect, so the step stays to do, names
    /// the folder and offers Data Sources: a School workspace has no Config Doctor.
    func testARefusedDataFolderDoesNotTickTheCollectStep() async throws {
        let text = try await overview(
            [:], config: "profiles:\n  jamf_school: schoolunread\njamf_cli:\n  data_dir: \"/etc\"\n",
            showing: "could not be read")
        XCTAssertTrue(
            text.contains { $0.contains("incomplete. jamf_cli.data_dir is not used") }, "\(text)")
        XCTAssertTrue(text.contains("Go to Sources"), "\(text)")
        // The collecting line's own sentence, as one element.
        XCTAssertTrue(
            text.contains(SourcesView.dataFolderNotUsedText(
                .folderNotUsed, doctorAvailable: false)), "\(text)")
        XCTAssertFalse(text.contains { $0.contains("Config Doctor") }, "\(text)")
        XCTAssertFalse(text.contains("Collect now"), "\(text)")
    }

    func testAWorkspaceThatCollectedNothingSaysNothingWasUnread() async throws {
        let text = try await overview([:], showing: "No Jamf School data yet")
        XCTAssertTrue(text.contains { $0.contains("No Jamf School data yet") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("could not be read") }, "\(text)")
    }
}
