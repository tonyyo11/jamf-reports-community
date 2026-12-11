import XCTest
@testable import JamfReports

final class AttentionReasonTests: XCTestCase {
    private func device(_ source: DeviceSource) -> FleetDevice {
        FleetDevice(key: "k", source: source, platform: .macOS, sourceID: "1", collected: Date())
    }

    func testOrderHasEveryReasonOnceAndOnlyGapOrWarningFindings() {
        let all = AttentionReason.allInOrder
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertEqual(all.first, .jailbroken)
        for case .management(let finding) in all { XCTAssertNotEqual(finding.kind, .neutral) }
    }

    func testTheDeviceVerdictsJoinTheChecksInSeverityOrder() {
        var mac = device(.jamfProComputer)
        mac.riskLevel = .high
        if let neutral = ManagementHealth.Finding.allCases.first(where: { $0.kind == .neutral }) {
            mac.managementFindings = [neutral]
        }
        mac.protect = ProtectFacts(signaturesBehind: true)
        XCTAssertEqual(AttentionReason.reasons(for: mac, checks: [.stale, .noJamfBinary]),
                       [.noJamfBinary, .highRisk, .stale, .signaturesBehind],
                       "a neutral finding is no reason")
        mac.riskLevel = .medium
        XCTAssertFalse(AttentionReason.reasons(for: mac, checks: []).contains(.highRisk))
    }

    func testMobileFindingsMapAndStaleIsLeftToTheRules() {
        XCTAssertEqual(AttentionReason(mobile: .jailbreak), .jailbroken)
        XCTAssertEqual(AttentionReason(mobile: .passcode), .passcode)
        XCTAssertNil(AttentionReason(mobile: .stale))
    }

    func testReasonsOverTheirLevelMoveFirst() {
        let order = AttentionReason.order(overLevel: [.staleDevices])
        XCTAssertEqual(order.first, .stale)
        XCTAssertEqual(Array(order.dropFirst()), AttentionReason.allInOrder.filter { $0 != .stale })
        XCTAssertNil(AttentionReason.stale.issueFigure(for: .jamfSchool))
    }
}
