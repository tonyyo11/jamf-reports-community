import XCTest
@testable import JamfReports

/// An Extension Attributes read that did not happen (a refused data folder, a linked kind
/// folder, a damaged file) is not "no Extension Attribute data yet": the loader says so in
/// `loadError`, and the screen shows the error card, or a banner over the rows that did read
/// (review checklist class 16; `DDMBlueprintUnreadableTests` is the model).
@MainActor
final class ExtensionAttributeUnreadableTests: XCTestCase {
    private let profile = "unreadableeaprof"

    private struct Fixture {
        let dataDir: URL
        var resultsDir: URL { dataDir.appendingPathComponent("ea-results", isDirectory: true) }
        var definitionsDir: URL {
            dataDir.appendingPathComponent("computer-extension-attributes", isDirectory: true)
        }
        let results: URL
        let definitions: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadableEA-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  data_dir: \"\(dataDir)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let at = Date().addingTimeInterval(-3600)
        let results = try GoldenFleetWorkspace.writeSnapshot(
            kind: "ea-results", dataDir: data, at: at,
            rows: [["computer_id": "1", "computer_name": "Device-001", "serial": "C1",
                    "ea_id": "10", "ea_name": "FileVault Status", "value": "Encrypted"],
                   ["computer_id": "2", "computer_name": "Device-002", "serial": "C2",
                    "ea_id": "10", "ea_name": "FileVault Status", "value": "Not Encrypted"]])
        let definitions = try GoldenFleetWorkspace.writeSnapshot(
            kind: "computer-extension-attributes", dataDir: data, at: at,
            rows: [["id": "10", "name": "FileVault Status", "dataType": "STRING",
                    "inputType": "SCRIPT", "enabled": true]])
        return Fixture(dataDir: data, results: results, definitions: definitions)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.definedEAs, 1)
        XCTAssertEqual(snapshot.reportingEAs, 1)
        XCTAssertEqual(snapshot.totalDevices, 2)
    }

    func testNothingCollectedIsStillNoDataYet() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.resultsDir)
        try FileManager.default.removeItem(at: made.definitionsDir)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot, .empty)
        XCTAssertNil(snapshot.loadError)
        XCTAssertNil(ExtensionAttributeService.load(resultsURL: nil, definitionsURL: nil))
    }

    func testARefusedDataFolderIsAFailureNotNoDataYet() throws {
        _ = try fixture(dataDir: "/etc")
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertEqual(snapshot.definedEAs + snapshot.reportingEAs, 0)
        XCTAssertNotEqual(snapshot, .empty, "a refusal is not the empty snapshot")
    }

    func testALinkedKindFolderIsAFailureAndTheOtherKindStillReads() throws {
        let made = try fixture()
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.definitionsDir, to: real)
        try FileManager.default.createSymbolicLink(
            at: made.definitionsDir, withDestinationURL: real)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertEqual(snapshot.definedEAs, 0, "the linked folder is not read")
        XCTAssertEqual(snapshot.unreadableKinds, ["computer-extension-attributes"])
        XCTAssertEqual(snapshot.reportingEAs, 1, "the other kind folder still is")
    }

    func testBothKindFoldersLinkedIsAFailureWithNothingToShow() throws {
        let made = try fixture()
        let elsewhere = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for dir in [made.resultsDir, made.definitionsDir] {
            try FileManager.default.removeItem(at: dir)
            try FileManager.default.createSymbolicLink(at: dir, withDestinationURL: elsewhere)
        }
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertEqual(snapshot.definedEAs + snapshot.reportingEAs, 0)
    }

    /// A file that is there and does not decode names itself; the other file's rows still show.
    func testADamagedFileNamesItselfAndKeepsTheOtherFilesRows() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.definitions)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.definitions.lastPathComponent))
        XCTAssertEqual(snapshot.unreadableKinds, ["computer-extension-attributes"])
        XCTAssertEqual(snapshot.definedEAs, 0)
        XCTAssertEqual(snapshot.reportingEAs, 1)
        XCTAssertTrue(ExtensionAttributeService.text(for: snapshot.loadError ?? .unreadable)
            .contains(made.definitions.lastPathComponent))
        // The Optional seam keeps the rows and carries the failure too.
        let seam = ExtensionAttributeService.load(
            resultsURL: made.results, definitionsURL: made.definitions)
        XCTAssertEqual(seam?.loadError, .damaged(made.definitions.lastPathComponent))
    }

    func testADamagedResultsFileKeepsTheDefinitions() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.results)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.results.lastPathComponent))
        XCTAssertEqual(snapshot.unreadableKinds, ["ea-results"])
        XCTAssertEqual(snapshot.definedEAs, 1)
        XCTAssertEqual(snapshot.reportingEAs, 0)
    }

    /// The header counts the half that read as if it were the whole: "defined; no results yet"
    /// would be false for a results file that could not be read.
    func testTheHeaderMakesNoCountBesideAFailedRead() throws {
        let made = try fixture()
        XCTAssertNotNil(ExtensionAttributesView.subtitle(
            for: ExtensionAttributeService.load(profile: profile)))
        try Data("{ not json".utf8).write(to: made.results)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot.definedEAs, 1)
        XCTAssertNil(ExtensionAttributesView.subtitle(for: snapshot))
    }

    /// A file that is there and did not read has no date, so a "never" chip would sit beside the
    /// banner that says it could not be read.
    func testAnUnreadFileGetsNoNeverChip() throws {
        let made = try fixture()
        XCTAssertEqual(
            ExtensionAttributesView.expectedFreshnessKinds(
                ExtensionAttributeService.load(profile: profile)),
            ["ea-results", "computer-extension-attributes"])
        try Data("{ not json".utf8).write(to: made.results)
        XCTAssertEqual(
            ExtensionAttributesView.expectedFreshnessKinds(
                ExtensionAttributeService.load(profile: profile)),
            ["computer-extension-attributes"])
    }

    func testBothFilesDamagedLeavesAFailureNotTheEmptySnapshot() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.results)
        try Data("{ not json".utf8).write(to: made.definitions)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertNotNil(snapshot.loadError)
        XCTAssertEqual(
            snapshot.unreadableKinds.sorted(), ["computer-extension-attributes", "ea-results"])
        XCTAssertEqual(snapshot.definedEAs + snapshot.reportingEAs, 0)
        XCTAssertNotEqual(snapshot, .empty)
        XCTAssertNil(ExtensionAttributeService.load(
            resultsURL: made.results, definitionsURL: made.definitions),
            "the Optional seam still says no input read")
    }

    /// The file name comes from a folder a peer can write; the sentence shows it as display
    /// text, with no control character in it.
    func testADamagedFilesNameIsShownAsDisplayText() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.definitions)
        try FileManager.default.removeItem(at: made.resultsDir)
        let url = made.definitionsDir
            .appendingPathComponent("computer-extension-attributes_1\u{1B}[31m.json")
        try Data("{ not json".utf8).write(to: url)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        guard case .damaged(let shown)? = snapshot.loadError else {
            return XCTFail("a damaged file names itself: \(String(describing: snapshot.loadError))")
        }
        XCTAssertFalse(shown.unicodeScalars.contains { $0.value < 0x20 }, shown)
        XCTAssertTrue(shown.hasPrefix("computer-extension-attributes_1"), shown)
    }

    func testAFileNamedNullIsStillAnEmptyListNotDamage() throws {
        let made = try fixture()
        try Data("null".utf8).write(to: made.definitions)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.definedEAs, 0)
        XCTAssertEqual(snapshot.reportingEAs, 1)
    }

    func testEveryFailureHasASentenceThatNamesTheExtensionAttributeSnapshot() {
        let cases: [PostureReadFailure] = [
            .configUnreadable, .folderNotUsed,
            .damaged("computer-extension-attributes_2026-12-20.json"), .unreadable,
        ]
        for failure in cases {
            let text = ExtensionAttributeService.text(for: failure)
            XCTAssertTrue(text.contains("extension attribute snapshot"), text)
        }
    }

    /// A cut-off results file is part of the fleet, so no coverage figure comes from it.
    func testACutOffResultsFileIsDamagedAndGivesNoCoverage() throws {
        let made = try fixture()
        var text = try String(contentsOf: made.results, encoding: .utf8)
        text.removeLast(20)
        let cut = Data(text.utf8)
        XCTAssertTrue(EAResultRow.isSalvageReason(EAResultRow.decodeSnapshot(cut).reason))
        try cut.write(to: made.results)
        let snapshot = ExtensionAttributeService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.results.lastPathComponent))
        XCTAssertEqual(snapshot.unreadableKinds, ["ea-results"])
        XCTAssertEqual(snapshot.definedEAs, 1)
        XCTAssertEqual(snapshot.reportingEAs, 0)
    }
}
