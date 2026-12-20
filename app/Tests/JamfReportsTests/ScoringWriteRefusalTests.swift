import XCTest
@testable import JamfReports

/// A config.yaml that stopped loading after the Scoring card read it is not the file the card's
/// list was built from: the list and the EDR agent are not written over it. The level pickers
/// write one key and still save.
@MainActor
final class ScoringWriteRefusalTests: XCTestCase {
    private let profile = "scoring-refusal"
    private let readable = "security_policy:\n  controls:\n    sip: warning\n"
    private let unreadable =
        "thresholds: not-a-mapping\nsecurity_policy:\n  controls:\n    sip: warning\n"

    private func store(config: String) throws -> (WorkspaceStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-scoring-refusal-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let file = workspace.appendingPathComponent("config.yaml")
        try config.write(to: file, atomically: true, encoding: .utf8)
        let store = WorkspaceStore(
            demoMode: false, jamfCLIProfileNames: { [] }, discoverProfiles: { [] },
            jamfCLIInstallation: { nil })
        store.profile = profile
        return (store, file)
    }

    func testAFileThatLoadsTakesTheListAndTheAgent() throws {
        let (store, file) = try store(config: readable)
        try store.saveScoreFactors(SecurityScoreFactor.nativeDefaults)
        try store.saveEDRAgent("Falcon")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("score_factors"), text)
        XCTAssertTrue(text.contains("Falcon"), text)
    }

    func testAFileThatStoppedLoadingTakesNeitherTheListNorTheAgent() throws {
        let (store, file) = try store(config: unreadable)
        XCTAssertThrowsError(try ConfigLoader.loadIfPresent(from: file),
                             "the fixture must not load, or this proves nothing")
        for write in [{ try store.saveScoreFactors(SecurityScoreFactor.nativeDefaults) },
                      { try store.saveScoreFactors(nil) },
                      { try store.saveEDRAgent("Falcon") }] {
            XCTAssertThrowsError(try write()) { error in
                guard case SecurityPolicyConfigWriter.WriteError.configUnreadable = error else {
                    return XCTFail("expected configUnreadable, got \(error)")
                }
            }
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), unreadable,
                       "the file is left exactly as it was")
    }

    func testADanglingLinkTakesNeitherTheListNorTheAgent() throws {
        let (store, file) = try store(config: readable)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(
            atPath: file.path, withDestinationPath: file.deletingLastPathComponent()
                .appendingPathComponent("gone.yaml").path)
        XCTAssertThrowsError(try store.saveScoreFactors(SecurityScoreFactor.nativeDefaults))
        XCTAssertThrowsError(try store.saveEDRAgent("Falcon"))
    }

    func testTheLevelPickersStillSaveOverAFileThatDoesNotLoad() throws {
        let (store, file) = try store(config: unreadable)
        try store.saveSecurityLevel(.ignore, for: .sip)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("ignore"))
    }

    func testAnAbsentConfigIsNotARefusal() throws {
        let (store, file) = try store(config: readable)
        try FileManager.default.removeItem(at: file)
        XCTAssertNoThrow(try store.saveScoreFactors(SecurityScoreFactor.nativeDefaults))
    }

    func testDemoModeNeverReadsTheFile() throws {
        let (_, _) = try store(config: unreadable)
        let demo = WorkspaceStore(
            demoMode: true, jamfCLIProfileNames: { [] }, discoverProfiles: { [] },
            jamfCLIInstallation: { nil })
        XCTAssertNoThrow(try demo.saveScoreFactors(SecurityScoreFactor.nativeDefaults))
    }
}
