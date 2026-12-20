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

    /// A share of the few that reported reads as a pass unless the row says how many did not.
    func testARowMostMacsDidNotReportCarriesTheTotal() {
        let mostly = gap(total: 40, notReported: 30)
        XCTAssertTrue(CompliancePostureView.controlBarCountText(mostly)
            .contains("not reported: 30 of 40"))
        XCTAssertTrue(CompliancePostureView.controlBarAccessibilityLabel(mostly, format: .standard)
            .contains("not reported: 30 of 40"))
        let few = gap(total: 40, notReported: 3)
        XCTAssertTrue(CompliancePostureView.controlBarCountText(few).contains("not reported: 3"))
        XCTAssertFalse(CompliancePostureView.controlBarCountText(few).contains(" of 40"))
    }

    /// The report's tiles and the workbook's rows use `SecurityFleetCounts`; a control row on this
    /// screen must flip at the same count or the two disagree about one control. The report
    /// asks the instance, built from its own counts, not the static the row calls.
    func testTheRowAndTheReportDrawTheLineAtTheSameCount() {
        for total in [1, 2, 3, 10, 101] {
            for notReported in 0...total {
                let report = SecurityFleetCounts(
                    totalDevices: total,
                    controls: [.sip: .init(
                        level: .fail, on: 0, fail: 0, warning: 0, notReported: notReported)],
                    fileVaultOffHardwareEncrypted: 0)
                XCTAssertEqual(
                    gap(total: total, notReported: notReported).mostlyUnreported,
                    report.mostlyUnreported(.sip), "\(notReported) of \(total)")
                XCTAssertEqual(
                    report.mostlyUnreported(.sip),
                    SecurityFleetCounts.mostlyUnreported(notReported: notReported, of: total))
            }
        }
        XCTAssertFalse(SecurityFleetCounts.mostlyUnreported(notReported: 0, of: 0))
    }

    func testMostlyUnreportedIsMoreThanHalfOfAllMacs() {
        XCTAssertTrue(gap(total: 10, notReported: 6).mostlyUnreported)
        XCTAssertFalse(gap(total: 10, notReported: 5).mostlyUnreported)
        XCTAssertFalse(gap(total: 0, notReported: 0).mostlyUnreported)
    }
}
