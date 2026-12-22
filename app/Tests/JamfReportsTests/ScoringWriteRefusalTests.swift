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

    /// A name with a line separator is written with a space in its place, so the list the
    /// store keeps after the save has to be the file's, or the next save compares two lists and
    /// is refused as a change on disk with nobody else having touched the file.
    func testASecondListSaveAfterANameWithALineSeparatorIsNotRefused() throws {
        let (store, file) = try store(config: readable)
        typealias Factor = SecurityScoreFactor
        try store.saveScoreFactors([Factor(.agent, weight: 5, target: "Fal\u{2028}con")])
        XCTAssertNoThrow(try store.saveScoreFactors(
            [Factor(.agent, weight: 6, target: "Fal\u{2028}con")]))
        XCTAssertEqual(store.securityPolicy.scoreFactors?.first?.target, "Fal con")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("weight: 6"))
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

    /// A file the read itself refuses (a second hard link) gives the card's own wording, not the
    /// loader's English with the path.
    func testAHardLinkedConfigIsRefusedInTheCardsWording() throws {
        let (store, file) = try store(config: readable)
        try FileManager.default.linkItem(
            at: file, to: file.deletingLastPathComponent().appendingPathComponent("copy.yaml"))
        XCTAssertThrowsError(
            try store.saveScoreFactors(SecurityScoreFactor.nativeDefaults)
        ) { error in
            guard case SecurityPolicyConfigWriter.WriteError.configUnreadable(let text) = error
            else { return XCTFail("expected configUnreadable, got \(error)") }
            XCTAssertTrue(text.contains("hard link"), text)
            XCTAssertFalse(text.contains(file.path), "no path in the card's banner")
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), readable)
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
        let (_, file) = try store(config: unreadable)
        let demo = WorkspaceStore(
            demoMode: true, jamfCLIProfileNames: { [] }, discoverProfiles: { [] },
            jamfCLIInstallation: { nil })
        // The demo store's own profile has no workspace here; point it at the one that does not
        // load, or the test passes whether or not demo mode is checked.
        demo.profile = profile
        XCTAssertNoThrow(try demo.saveScoreFactors(SecurityScoreFactor.nativeDefaults))
        XCTAssertNoThrow(try demo.saveEDRAgent("Falcon"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), unreadable)
    }

    // MARK: The check and the write are about the same bytes

    private struct Stop: Error {}

    /// The load check is asked about the text the write read, not about a second read: a file
    /// rewritten between two reads cannot pass one and be written over by the other.
    func testTheLoadCheckIsAskedAboutTheTextTheWriteRead() throws {
        let (_, file) = try store(config: readable)
        var asked: [String] = []
        XCTAssertThrowsError(try ConfigService.saveBlock(
            key: "security_policy", profile: profile,
            verifyText: { asked.append($0); throw Stop() }) { _ in }) { error in
            XCTAssertTrue(error is Stop, "\(error)")
        }
        XCTAssertEqual(asked, [readable], "asked once, of the file's bytes")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), readable)
    }

    func testTheWriterRefusesTextThatDoesNotLoadOnlyWhenAskedTo() throws {
        let (_, file) = try store(config: unreadable)
        XCTAssertThrowsError(try SecurityPolicyConfigWriter.save(
            .edrAgent("Falcon"), profile: profile, requireLoadable: true)) { error in
            guard case SecurityPolicyConfigWriter.WriteError.configUnreadable = error else {
                return XCTFail("expected configUnreadable, got \(error)")
            }
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), unreadable)
        try SecurityPolicyConfigWriter.save(.edrAgent("Falcon"), profile: profile)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Falcon"))
    }
}
