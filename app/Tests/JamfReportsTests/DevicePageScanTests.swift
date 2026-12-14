import XCTest
@testable import JamfReports

@MainActor
final class DevicePageScanTests: XCTestCase {

    private func ddmSnapshot() -> DDMDeviceStatusService.Snapshot {
        .init(records: [
            .init(
                deviceId: "42", name: "Mac", managementId: "m", osVersion: "27.0",
                reportDate: "2026-09-04T07:00:00.000", ddmReported: true,
                declarations: [
                    .init(identifier: "D-1", active: true, valid: true),
                    .init(identifier: "D-2", active: false, valid: true)
                ],
                softwareUpdate: .init(
                    pendingOSVersion: "27.1", installState: "downloading", failureReason: nil))
        ], isDetected: true, readFailed: false,
           snapshotDate: Date(timeIntervalSince1970: 1_788_000_000),
           sourceDates: [:])
    }

    private func healthSnapshot() -> MDMCommandHealthService.Snapshot {
        .init(records: [
            .init(
                deviceId: "42", name: "Mac", failedCount: 1, pendingCount: 2,
                failedCommands: ["InstallApplication"], oldestPendingDays: 9)
        ], isDetected: true, readFailed: false, snapshotDate: nil, sourceDates: [:])
    }

    func testModelJoinsByJamfID() {
        let m = DevicePageView.scanSectionModel(
            ddm: ddmSnapshot(), health: healthSnapshot(), jamfID: "42")
        XCTAssertEqual(m.ddmLines.first?.0, "Reported")
        XCTAssertTrue(m.ddmLines.contains {
            $0.0 == "Declarations" && $0.1 == "2 (1 inactive)"
        })
        XCTAssertTrue(m.ddmLines.contains {
            $0.0 == "Pending update" && $0.1 == "27.1 (downloading)"
        })
        XCTAssertTrue(m.mdmLines.contains {
            $0.0 == "Failed" && $0.1 == "1 — Install application"
        })
        XCTAssertTrue(m.mdmLines.contains {
            $0.0 == "Pending" && $0.1 == "2, oldest 9d"
        })
        XCTAssertNotNil(m.ddmDate)
    }

    /// Each declaration count is one whole string; an unknown state counts as neither.
    func testTheDeclarationCountNamesInactiveAndInvalidOnes() {
        typealias D = DDMDeviceStatusRecord.Declaration
        func text(_ items: [(Bool?, Bool?)]) -> String {
            DevicePageView.declarationsText(
                items.map { D(identifier: "x", active: $0.0, valid: $0.1) })
        }
        XCTAssertEqual(text([(true, true), (nil, nil)]), "2")
        XCTAssertEqual(text([(false, true)]), "1 (1 inactive)")
        XCTAssertEqual(text([(true, false), (true, false)]), "2 (2 invalid)")
        XCTAssertEqual(text([(false, false), (true, true)]), "2 (1 inactive, 1 invalid)")
    }

    func testUnknownDeviceYieldsNoLines() {
        let m = DevicePageView.scanSectionModel(
            ddm: ddmSnapshot(), health: healthSnapshot(), jamfID: "7")
        XCTAssertTrue(m.ddmLines.isEmpty); XCTAssertTrue(m.mdmLines.isEmpty)
    }

    func testNilJamfIDYieldsNoLines() {
        let m = DevicePageView.scanSectionModel(
            ddm: ddmSnapshot(), health: healthSnapshot(), jamfID: nil)
        XCTAssertTrue(m.ddmLines.isEmpty); XCTAssertTrue(m.mdmLines.isEmpty)
    }

    /// A read failure first, then never collected, then the Mac's lines; a workspace collecting
    /// neither snapshot shows neither section.
    func testEachSectionShowsLinesNotCollectedUnreadableOrNothing() {
        func shown(_ failed: Bool, _ detected: Bool, other: Bool, lines: Bool)
            -> DevicePageView.ScanSection {
            DevicePageView.scanSection(
                readFailed: failed, detected: detected, otherCollected: other, hasLines: lines)
        }
        XCTAssertEqual(shown(true, false, other: false, lines: false), .unreadable)
        XCTAssertEqual(shown(false, false, other: true, lines: false), .notCollected)
        XCTAssertEqual(shown(false, false, other: false, lines: false), .hidden,
                       "neither collected: the scan is not run here")
        XCTAssertEqual(shown(false, true, other: true, lines: true), .lines)
        XCTAssertEqual(shown(false, true, other: true, lines: false), .hidden,
                       "collected, but no row for this Mac")
        XCTAssertEqual(shown(true, true, other: false, lines: true), .unreadable,
                       "a failed read wins over anything detected")
        XCTAssertEqual(shown(false, false, other: true, lines: false), .notCollected,
                       "the other snapshot failed to read: it still counts as collected")
    }
}
