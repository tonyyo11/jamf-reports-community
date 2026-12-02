import XCTest
@testable import JamfReports

@MainActor
final class SecurityPostureServiceTests: XCTestCase {

    func testLoadWithNonexistentProfileReturnsEmpty() {
        let snapshot = SecurityPostureService.load(profile: "nonexistent")
        XCTAssertEqual(snapshot, SecurityPostureService.Snapshot.empty)
        XCTAssertEqual(snapshot.totalDevices, 0)
    }

    /// A summary with no `total_devices` is no total of 0: the snapshot says it is not reported.
    func testSnapshotWithoutTotalDevicesIsMarkedNotReported() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("posture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("security_20260101T000000.json")
        try Data(#"[{"section":"summary","data":{"filevault_encrypted":3}}]"#.utf8).write(to: url)
        let snapshot = try SecurityPostureService.load(from: url, policy: .default, hardware: [:])
        XCTAssertFalse(snapshot.hasTotal)
        XCTAssertNil(snapshot.fleetCounts.p0)
        let items = SecurityPostureView.actionItems(snapshot)
        XCTAssertNil(items.p0, "no total: P0 is not 0")
        XCTAssertNil(items.p1, "no total: P1 is not 0")
        XCTAssertTrue(SecurityPostureService.Snapshot.empty.hasTotal)
    }

    // MARK: - CacheSource derivation

    func testCacheSourceWithNilSnapshotDate() {
        let snapshot = SecurityPostureService.Snapshot(
            totalDevices: 0,
            fileVaultEncrypted: nil,
            sipEnabled: nil,
            firewallEnabled: nil,
            gatekeeperEnabled: nil,
            osVersions: [],
            sourceFile: nil,
            snapshotDate: nil
        )
        XCTAssertEqual(snapshot.cacheSource, .neverFetchedLive)
    }

    func testCacheSourceWithFreshSnapshotDate() {
        let recent = Date(timeIntervalSinceNow: -1800) // 30 minutes ago
        let snapshot = SecurityPostureService.Snapshot(
            totalDevices: 100,
            fileVaultEncrypted: 80,
            sipEnabled: 95,
            firewallEnabled: 70,
            gatekeeperEnabled: 90,
            osVersions: [],
            sourceFile: nil,
            snapshotDate: recent
        )
        XCTAssertEqual(snapshot.cacheSource, .fresh)
    }

    func testCacheSourceWithStaleSnapshotDate() {
        let stale = Date(timeIntervalSinceNow: -48 * 3600) // 48 hours ago
        let snapshot = SecurityPostureService.Snapshot(
            totalDevices: 100,
            fileVaultEncrypted: 80,
            sipEnabled: 95,
            firewallEnabled: 70,
            gatekeeperEnabled: 90,
            osVersions: [],
            sourceFile: nil,
            snapshotDate: stale
        )
        XCTAssertEqual(snapshot.cacheSource, .stale(at: stale))
    }
}