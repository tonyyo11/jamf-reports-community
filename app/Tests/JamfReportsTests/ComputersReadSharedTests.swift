import XCTest
@testable import JamfReports

/// One run reads the newest `computers` snapshot once for every match it makes: a fleet of 12,000
/// Macs is a 115 MB file, and each extra parse added about a quarter to a finalize.
final class ComputersReadSharedTests: XCTestCase {
    /// No workspace has this name, so a loader that reads the file itself finds no snapshot.
    private let profile = "no-such-workspace-shared-read"

    private func read(_ udids: [String]) -> DeviceInventoryService.ComputerRecordsRead {
        .read(
            kept: udids.map { SecurityCloudCorrelation.udidRecord($0, source: "computers") },
            leftOut: [], keys: nil)
    }

    private var noMobile: MobileFleetService.Snapshot {
        MobileFleetService.Snapshot(
            isDetected: false, lightDevices: [], richDevices: [], profiles: [],
            sourceFile: nil, snapshotDate: nil)
    }

    func testTheSecurityCloudMatchCountsTheReadItIsGiven() {
        let rows = [SecurityRiskRow(externalId: "udid-a", osType: "macOS")]
        XCTAssertNil(
            SecurityCloudCorrelation.load(rows: rows, profile: profile, mobile: noMobile),
            "set up: the workspace has no snapshot of its own")
        let match = SecurityCloudCorrelation.load(
            rows: rows, profile: profile, mobile: noMobile, computers: read(["UDID-A"]))
        XCTAssertEqual(match?.matched, 1)
        XCTAssertNil(
            SecurityCloudCorrelation.load(
                rows: rows, profile: profile, mobile: noMobile, computers: .unreadable),
            "a read that failed is not an inventory of no Macs")
    }

    func testTheProtectMatchCountsTheReadItIsGiven() throws {
        let object: [String: Any] = ["hostname": "host", "uuid": "udid-a"]
        let protect = try JSONDecoder().decode(
            [ProtectComputerRow].self, from: JSONSerialization.data(withJSONObject: [object]))
        XCTAssertNil(
            ProtectProCorrelation.load(protect: protect, profile: profile, demoMode: false),
            "set up: the workspace has no snapshot of its own")
        let match = ProtectProCorrelation.load(
            protect: protect, profile: profile, demoMode: false, computers: read(["UDID-A"]))
        XCTAssertEqual(match?.matchedShare, MobileSummary.Share(met: 1, of: 1))
        XCTAssertNil(
            ProtectProCorrelation.load(
                protect: protect, profile: profile, demoMode: false, computers: .absent))
    }

    /// Finalize makes the one read and hands it to both matches; a call that left the argument
    /// out would parse the file again.
    func testFinalizeReadsTheFileOnceAndPassesItToBothMatches() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(
                    "Sources/JamfReports/Engine/ReportEngine+EnvironmentFinalize.swift"),
            encoding: .utf8)
        XCTAssertEqual(source.components(separatedBy: "readComputerRecordsSplit(").count - 1, 1)
        for call in ["ProtectProCorrelation.load(", "SecurityCloudCorrelation.load("] {
            let start = try XCTUnwrap(source.range(of: call), call)
            XCTAssertTrue(source[start.upperBound...].prefix(400).contains("computers: computers"),
                          "\(call) is not given the shared read")
        }
    }
}
