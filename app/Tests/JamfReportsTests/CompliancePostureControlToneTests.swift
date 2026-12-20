import SwiftUI
import XCTest
@testable import JamfReports

/// A control with 0 failing is not "ok" when most Macs never reported it: the share of the rest
/// says nothing about the fleet, and the workbook already leaves such a row ungraded.
@MainActor
final class CompliancePostureControlToneTests: XCTestCase {
    private typealias Gap = CompliancePostureService.Snapshot.ControlGap

    private func gap(total: Int, notReported: Int, failing: Int = 0) -> Gap {
        Gap(control: "FileVault", failingDevices: failing, totalDevices: total,
            notReportedDevices: notReported)
    }

    func testMostMacsUnreportedDrawsNeitherTheOkColourNorTheCheck() {
        let mostly = gap(total: 10, notReported: 8)
        XCTAssertEqual(CompliancePostureView.controlIcon(for: mostly), "minus.circle")
        XCTAssertEqual(CompliancePostureView.barColor(for: mostly, contrast: .standard),
                       Theme.Text.tertiary(.standard))
    }

    func testExactlyHalfUnreportedStillReadsAsOk() {
        let half = gap(total: 10, notReported: 5)
        XCTAssertEqual(CompliancePostureView.controlIcon(for: half), "checkmark.circle.fill")
        XCTAssertEqual(CompliancePostureView.barColor(for: half, contrast: .standard),
                       Theme.Colors.ok)
    }

    func testAFailingShareKeepsItsColourWhenMostMacsDidNotReport() {
        let failing = gap(total: 10, notReported: 8, failing: 2)
        XCTAssertEqual(CompliancePostureView.barColor(for: failing, contrast: .standard),
                       Theme.Colors.danger)
    }

    func testMostlyUnreportedIsMoreThanHalfOfAllMacs() {
        XCTAssertTrue(gap(total: 10, notReported: 6).mostlyUnreported)
        XCTAssertFalse(gap(total: 10, notReported: 5).mostlyUnreported)
        XCTAssertFalse(gap(total: 0, notReported: 0).mostlyUnreported)
    }
}
