import XCTest
@testable import JamfReports

/// A snapshot named for the year 2999 dates no figure (L64 siblings).
final class SnapshotStampFamilyTests: XCTestCase {
    private func planted(kind: String, json: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stamp-\(UUID().uuidString)/\(kind)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let url = dir.appendingPathComponent("\(kind)_29990101T000000.json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testMDMAndDDMSnapshotsDoNotTakeAFarFutureDate() throws {
        let mdm = try planted(kind: "mdm-command-health", json: "[]")
        XCTAssertNil(MDMCommandHealthService.load(url: mdm).snapshotDate)
        let ddm = try planted(kind: "ddm-device-status", json: "[]")
        XCTAssertNil(DDMDeviceStatusService.load(url: ddm).snapshotDate)
    }
}
