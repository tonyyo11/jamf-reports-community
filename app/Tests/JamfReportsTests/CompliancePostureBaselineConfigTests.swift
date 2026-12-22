import XCTest
@testable import JamfReports

/// A config.yaml that is there and does not load is not one that names no mSCP baselines: the
/// screen says it could not read the file, instead of falling back to the control-gap proxy as
/// if that were the user's choice (review checklist class 16).
@MainActor
final class CompliancePostureBaselineConfigTests: XCTestCase {
    private let profile = "baselineconfigprof"

    private func workspace(config: String?) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-BaselineConfig-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let folder = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        if let config {
            try config.write(to: folder.appendingPathComponent("config.yaml"),
                             atomically: true, encoding: .utf8)
        }
        return folder
    }

    func testAConfigThatDoesNotDecodeIsUnreadableNotNoBaselines() throws {
        _ = try workspace(config: "compliance:\n  baselines: [unterminated\n")
        let outcome = CompliancePostureView.loadBaselineOutcome(profile: profile)
        XCTAssertTrue(outcome.configUnreadable)
        XCTAssertTrue(outcome.results.isEmpty)
        XCTAssertFalse(outcome.unreadable)
    }

    func testALinkedConfigIsUnreadableToo() throws {
        let folder = try workspace(config: nil)
        let elsewhere = folder.deletingLastPathComponent().appendingPathComponent("other.yaml")
        try "jamf_cli:\n  profile: x\n".write(to: elsewhere, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("config.yaml"), withDestinationURL: elsewhere)
        XCTAssertTrue(CompliancePostureView.loadBaselineOutcome(profile: profile).configUnreadable)
    }

    /// A config.yaml the path rules refuse makes the data folder unusable too: the screen shows
    /// the error card alone, not that card beside notes about a proxy it does not draw. An empty
    /// fleet draws the empty state, which has no proxy either; only the figures do.
    func testTheMSCPNotesStayOffEveryViewThatDrawsNoProxy() {
        XCTAssertFalse(CompliancePostureView.showsMSCPBanners(
            snapshot: .failed(.folderNotUsed), baselines: []))
        XCTAssertFalse(CompliancePostureView.showsMSCPBanners(snapshot: .empty, baselines: []),
                       "no devices: the empty state is drawn, with no proxy to stand in")
        let withDevices = CompliancePostureService.Snapshot(
            totalDevices: 3, bands: ComplianceBandingService.bands(failures: [0, 1, 2]),
            perOSMajor: [], controlGaps: [], sourceFile: nil, snapshotDate: nil)
        XCTAssertEqual(CompliancePostureView.shown(snapshot: withDevices, baselines: []), .figures)
        XCTAssertTrue(CompliancePostureView.showsMSCPBanners(
            snapshot: withDevices, baselines: []))
    }

    func testNoConfigAndAConfigWithNoBaselinesAreNotUnreadable() throws {
        _ = try workspace(config: nil)
        XCTAssertFalse(CompliancePostureView.loadBaselineOutcome(profile: profile).configUnreadable)
        let folder = try workspace(config: "jamf_cli:\n  profile: x\n")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("config.yaml").path))
        let outcome = CompliancePostureView.loadBaselineOutcome(profile: profile)
        XCTAssertFalse(outcome.configUnreadable)
        XCTAssertFalse(outcome.unreadable)
        XCTAssertTrue(outcome.results.isEmpty)
    }
}
