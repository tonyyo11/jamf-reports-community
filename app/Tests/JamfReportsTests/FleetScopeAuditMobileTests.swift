import Foundation
import XCTest
@testable import JamfReports

/// The Audit's mobile findings under the scope when every mobile device is unmanaged: the
/// "Not managed" finding stays, counting the devices the scope left out, so the card that holds
/// the scope note does not vanish with the kept devices.
final class FleetScopeAuditMobileTests: XCTestCase {

    private var fixture: FleetScopeWorkspace!
    private let profile = "fleetscopeauditmobile"

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: profile, test: self)
    }

    func testEveryMobileDeviceUnmanagedLeavesTheNotManagedFindingAndTheNote() throws {
        try fixture.install(allMobileOut: true)
        let audit = mobileDevicesFindings(
            profile: profile, staleDays: 30, now: FleetScopeWorkspace.day,
            scope: FleetScopeWorkspace.on)
        let notManaged = try XCTUnwrap(
            audit.findings.first { $0.mobileFilter == MobileFinding.unmanaged.rawValue },
            "every device the scope left out is exactly what this finding lists")
        XCTAssertEqual(notManaged.affected, 10)
        XCTAssertEqual(audit.findings.count, 1, "the kept devices hold nothing else to judge")
        XCTAssertNotNil(audit.scopeNote)
    }

    func testTheSwitchOffKeepsEveryFindingAsBefore() throws {
        try fixture.install()
        let off = mobileDevicesFindings(
            profile: profile, staleDays: 30, now: FleetScopeWorkspace.day, scope: .whole)
        XCTAssertEqual(
            off.findings.first { $0.mobileFilter == MobileFinding.unmanaged.rawValue }?.affected, 2)
    }
}
