import XCTest
@testable import JamfReports

/// What screens read and derive, timed on synthetic fleets of thousands of Macs.
final class LargeFleetScreenTimingTests: XCTestCase {
    private let clock = ContinuousClock()

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    // MARK: - Blueprints: the per-device DDM scan

    /// One blueprint's declarations on every Mac, plus one identifier only that Mac has.
    private func scan(macs: Int) -> DDMDeviceStatusService.Snapshot {
        let blueprint = (0..<42).map {
            "Blueprint_00000000-0000-0000-0000-000000000000_s1_c\($0)_sys_act1"
        }
        let records = (0..<macs).map { mac in
            DDMDeviceStatusRecord(
                deviceId: "\(mac)", name: "Mac-\(mac)", managementId: "m\(mac)", osVersion: "26.6",
                reportDate: nil, ddmReported: true,
                declarations: (blueprint + ["only-\(mac)"]).map {
                    .init(identifier: $0, active: true, valid: true)
                },
                softwareUpdate: .empty)
        }
        return .init(
            records: records, isDetected: true, readFailed: false, snapshotDate: nil,
            sourceDates: [:])
    }

    /// A debug build took 27 s here while the grouping grew with the square of the fleet and 2 s
    /// once linear, so the bound leaves a loaded machine room and still fails the square.
    func testBlueprintsDerivationStaysLinearInTheFleet() {
        let snapshot = scan(macs: 10_000)
        let took = seconds(clock.measure {
            let overview = snapshot.identifierOverview
            _ = DDMDeviceStatusService.grouped(overview.notable).map(\.deviceCount)
            _ = snapshot.failingDeclarationCount
        })
        print("[perf] blueprints: 10,000 Macs x 43 declarations, \(took) s")
        XCTAssertLessThan(took, 12, "deriving the identifier list took \(took) s")
    }
}
