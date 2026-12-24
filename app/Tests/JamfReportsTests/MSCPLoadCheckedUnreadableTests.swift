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

    /// A data folder the path rules refuse is a read that did not happen, not "no results yet".
    func testADataFolderTheAppRefusesIsUnreadable() throws {
        let dir = try dataDir()
        try Data("jamf_cli:\n  data_dir: \"/etc\"\n".utf8).write(
            to: dir.deletingLastPathComponent().appendingPathComponent("config.yaml"))
        let loaded = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        XCTAssertTrue(loaded.results.isEmpty)
        XCTAssertTrue(loaded.unreadable)
    }

    func testANewestSnapshotThatIsALinkIsUnreadable() throws {
        let dir = try dataDir()
        let results = dir.appendingPathComponent("ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: results.appendingPathComponent("ea-results_\(GoldenFleetClock.stamp(Date())).json"),
            withDestinationURL: target)
        let loaded = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        XCTAssertTrue(loaded.results.isEmpty)
        XCTAssertTrue(loaded.unreadable)
    }

    func testAResultsFolderThatCannotBeListedIsUnreadable() throws {
        let dir = try dataDir()
        let results = dir.appendingPathComponent("ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: results.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: results.path)
        }
        let loaded = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        XCTAssertTrue(loaded.results.isEmpty)
        XCTAssertTrue(loaded.unreadable)
    }

    func testNoBaselinesNeverReadsTheFolder() throws {
        let dir = try dataDir()
        try Data("x".utf8).write(to: dir.appendingPathComponent("ea-results"))
        XCTAssertFalse(MSCPComplianceService.loadChecked(profile: profile, baselines: []).unreadable)
    }

    /// A cut-off file is part of the fleet: banding it would state figures without the rest.
    func testACutOffResultsFileIsUnreadable() throws {
        let dir = try dataDir()
        let results = dir.appendingPathComponent("ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let file = results.appendingPathComponent(
            "ea-results_\(GoldenFleetClock.stamp(Date())).json")
        let row = #"{"computer_id":"1","computer_name":"Device-001","ea_name":"stig","value":"0"}"#
        try Data("[\(row),\(row)]".utf8).write(to: file)
        XCTAssertEqual(
            MSCPComplianceService.loadChecked(profile: profile, baselines: baselines).results.count,
            1)
        let cut = Data("[\(row),{\"computer_id\":\"2\",\"ea_na".utf8)
        XCTAssertTrue(EAResultRow.isSalvageReason(EAResultRow.decodeSnapshot(cut).reason))
        try cut.write(to: file)
        let loaded = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        XCTAssertTrue(loaded.results.isEmpty)
        XCTAssertTrue(loaded.unreadable)
    }
}
