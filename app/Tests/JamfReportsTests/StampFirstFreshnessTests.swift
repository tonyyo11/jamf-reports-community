import XCTest
@testable import JamfReports

/// The freshness chips and the "collected" dates read the stamp in a snapshot's file name, as
/// `FileManager.snapshotDate` does, not the file's modification time. Each file here is copied
/// just now, so its modification time is today; only the stamp can give April.
final class StampFirstFreshnessTests: XCTestCase {

    private nonisolated(unsafe) var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stamp-first-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// One stamp per kind, so a date taken from the wrong file does not match.
    private let stamps = [
        "patch-status": "2026-04-13T120100000000",
        "patch-device-failures": "2026-04-13T120200000000",
        "policy-status": "2026-04-13T120300000000",
        "profile-status": "2026-04-13T120400000000",
        "update-status": "2026-04-13T120500000000",
        "update-device-failures": "2026-04-13T120600000000",
        "security": "2026-04-13T120700000000",
        "ea-results": "2026-04-13T120800000000",
        "computer-extension-attributes": "2026-04-13T120900000000",
    ]

    /// A fixture copied into the folder under its own stamped name.
    private func stamped(_ kind: String) throws -> URL {
        let url = folder.appendingPathComponent("\(kind)_\(try XCTUnwrap(stamps[kind])).json")
        try TestFixtures.copyFile(TestFixtures.dir("jamf-cli-data/\(kind)/\(kind).json"), to: url)
        return url
    }

    private func expected(_ kind: String) throws -> Date {
        let stamp = try XCTUnwrap(stamps[kind])
        return try XCTUnwrap(CloudStorage.snapshotTimestamp(stem: "\(kind)_\(stamp)"))
    }

    private func assertIsTheStamp(
        _ date: Date?, _ kind: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let want = try expected(kind)
        XCTAssertEqual(date, want, "\(kind) is dated by its stamp", file: file, line: line)
    }

    func testPatchStatusDatesBothFilesByTheirStamps() throws {
        let titles = try stamped("patch-status")
        let failures = try stamped("patch-device-failures")
        let snapshot = try XCTUnwrap(PatchStatusService.load(from: titles, failuresURL: failures))
        try assertIsTheStamp(snapshot.snapshotDate, "patch-status")
        try assertIsTheStamp(snapshot.sourceDates["patch-status"], "patch-status")
        try assertIsTheStamp(snapshot.sourceDates["patch-device-failures"], "patch-device-failures")
    }

    func testPolicyHealthDatesBothFilesByTheirStamps() throws {
        let policy = try stamped("policy-status")
        let profile = try stamped("profile-status")
        let snapshot = try XCTUnwrap(
            PolicyHealthService.load(policyURL: policy, profileURL: profile))
        try assertIsTheStamp(snapshot.snapshotDate, "policy-status")
        try assertIsTheStamp(snapshot.sourceDates["policy-status"], "policy-status")
        try assertIsTheStamp(snapshot.sourceDates["profile-status"], "profile-status")
    }

    func testUpdateStatusDatesBothFilesByTheirStamps() throws {
        let status = try stamped("update-status")
        let failures = try stamped("update-device-failures")
        let snapshot = UpdateStatusService.load(statusURL: status, failuresURL: failures)
        try assertIsTheStamp(snapshot.sourceDates["update-status"], "update-status")
        try assertIsTheStamp(
            snapshot.sourceDates["update-device-failures"], "update-device-failures")
        let scanOnly = UpdateStatusService.load(statusURL: nil, failuresURL: failures)
        try assertIsTheStamp(scanOnly.sourceDates["update-status"], "update-device-failures")
    }

    func testCompliancePostureIsDatedByItsStamp() throws {
        let security = try stamped("security")
        let snapshot = try XCTUnwrap(
            CompliancePostureService.load(from: security, policy: .default, hardware: [:]))
        try assertIsTheStamp(snapshot.snapshotDate, "security")
    }

    func testExtensionAttributesAreDatedByTheirStamps() throws {
        let results = try stamped("ea-results")
        let definitions = try stamped("computer-extension-attributes")
        let snapshot = try XCTUnwrap(
            ExtensionAttributeService.load(resultsURL: results, definitionsURL: definitions))
        try assertIsTheStamp(snapshot.snapshotDate, "computer-extension-attributes")
        try assertIsTheStamp(
            snapshot.sourceDates["computer-extension-attributes"], "computer-extension-attributes")
        try assertIsTheStamp(snapshot.sourceDates["ea-results"], "ea-results")
    }
}
