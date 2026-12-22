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

    /// Both mSCP notes say the baselines are not shown, so they stand wherever the screen draws
    /// something under them: the figures, and the empty state of a fleet nothing was collected
    /// for (a config that cannot be read also stops the collect the empty state offers). A failed
    /// read draws its error card alone, and a failed read that kept its baselines draws them
    /// under their own banner.
    func testTheMSCPNotesShowWhereTheBaselinesAreMissing() {
        XCTAssertFalse(CompliancePostureView.showsMSCPBanners(
            snapshot: .failed(.folderNotUsed), baselines: []))
        XCTAssertTrue(CompliancePostureView.showsMSCPBanners(snapshot: .empty, baselines: []),
                      "no devices and no baselines read: the empty state still says why")
        let withDevices = CompliancePostureService.Snapshot(
            totalDevices: 3, bands: ComplianceBandingService.bands(failures: [0, 1, 2]),
            perOSMajor: [], controlGaps: [], sourceFile: nil, snapshotDate: nil)
        XCTAssertEqual(CompliancePostureView.shown(snapshot: withDevices, baselines: []), .figures)
        XCTAssertTrue(CompliancePostureView.showsMSCPBanners(
            snapshot: withDevices, baselines: []))
        // A baseline that evaluated draws the figures beside an empty fleet, and a failed read
        // keeps its baselines under a banner, which is not a view with baselines missing.
        let baselines = DemoData.complianceBaselineResults
        XCTAssertFalse(baselines.isEmpty, "set up: the demo evaluated a baseline")
        XCTAssertTrue(CompliancePostureView.showsMSCPBanners(snapshot: .empty, baselines: baselines))
        XCTAssertFalse(CompliancePostureView.showsMSCPBanners(
            snapshot: .failed(.folderNotUsed), baselines: baselines))
    }

    /// A baseline is named in config.yaml, which a peer on a shared workspace writes; the screen
    /// and its accessibility labels read `displayName`, not the name as the file has it.
    func testABaselineNamedWithHiddenCharactersShowsWithoutThem() {
        let result = MSCPComplianceService.BaselineResult(
            name: "CIS\u{1B}[2J\u{202E}Level 1\nsecond line", failuresCountColumn: "failures",
            bands: [], noDataCount: 0, totalDevices: 0, compliancePct: nil)
        let hidden = CharacterSet.controlCharacters.union(.newlines)
        XCTAssertFalse(result.displayName.unicodeScalars.contains { hidden.contains($0) },
                       result.displayName)
        XCTAssertTrue(result.displayName.hasPrefix("CIS"), result.displayName)
        XCTAssertTrue(result.name.unicodeScalars.contains { hidden.contains($0) },
                      "set up: the name as the file has it holds the characters")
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
