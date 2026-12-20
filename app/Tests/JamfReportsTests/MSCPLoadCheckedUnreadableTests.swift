import XCTest
@testable import JamfReports

/// The Compliance Posture screen falls back to the control-gap proxy when no mSCP results exist
/// yet, and says so when the results folder is there and cannot be read.
@MainActor
final class MSCPLoadCheckedUnreadableTests: XCTestCase {
    private let profile = "mscp-unreadable"
    private let baselines = [
        ComplianceBaselineConfig(name: "STIG", failuresCountColumn: "stig", ruleCount: nil)
    ]

    private func dataDir() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-mscp-unreadable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let dir = try WorkspacePaths.dataDir(for: profile)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testNoResultsFolderYetIsNotUnreadable() throws {
        _ = try dataDir()
        let loaded = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        XCTAssertTrue(loaded.results.isEmpty)
        XCTAssertFalse(loaded.unreadable)
    }

    func testAPlainFileWhereTheResultsFolderShouldBeIsUnreadable() throws {
        let dir = try dataDir()
        try Data("x".utf8).write(to: dir.appendingPathComponent("ea-results"))
        let loaded = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        XCTAssertTrue(loaded.results.isEmpty)
        XCTAssertTrue(loaded.unreadable)
    }

    func testALinkedResultsFolderIsUnreadable() throws {
        let dir = try dataDir()
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("ea-results"),
            withDestinationURL: dir.appendingPathComponent("elsewhere"))
        let loaded = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        XCTAssertTrue(loaded.unreadable)
    }

    func testNoBaselinesNeverReadsTheFolder() throws {
        let dir = try dataDir()
        try Data("x".utf8).write(to: dir.appendingPathComponent("ea-results"))
        XCTAssertFalse(MSCPComplianceService.loadChecked(profile: profile, baselines: []).unreadable)
    }
}
