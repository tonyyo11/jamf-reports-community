import Foundation
import XCTest
@testable import JamfReports

/// `manifest.json` is integrity metadata, and `ReportEngine` writes it after the
/// snapshot it describes — so in every kind directory it is the newest `.json`.
/// This service has its own file picker and never received the exclusion
/// `FileManager.newestJSONFile` has had since 2.6, which made enabling
/// `jamf_cli.require_manifest` silently empty the Devices screen.
final class DeviceInventoryManifestExclusionTests: XCTestCase {

    private var root: URL!
    private let profile = "manifestpick"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-manifest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true
        )
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, to url: URL, modified: Date) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    /// The regression: a manifest newer than the snapshot must not be picked as
    /// the device source. If it is, the kind reads as zero devices and the whole
    /// screen reads as empty.
    func testManifestNeverOutranksTheSnapshotItDescribes() throws {
        let kindDir = root
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
            .appendingPathComponent("computers", isDirectory: true)

        try write(
            """
            [{"general": {"name": "Fresh Mac", "id": "42"}, \
            "hardware": {"serialNumber": "FRESH001"}}]
            """,
            to: kindDir.appendingPathComponent("computers_20260825T090000.json"),
            modified: Date().addingTimeInterval(-600)
        )

        // Written last, exactly as ReportEngine does — so it is the newest .json
        // in the directory and wins any mtime ordering that does not exclude it.
        try write(
            #"{"algorithm": "SHA-256", "files": {"computers_20260825T090000.json": "abc123"}}"#,
            to: kindDir.appendingPathComponent("manifest.json"),
            modified: Date()
        )

        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)

        XCTAssertEqual(snapshot.devices.count, 1,
                       "the snapshot must still be read when a newer manifest sits beside it")
        XCTAssertEqual(snapshot.devices.first?.serial, "FRESH001")
        XCTAssertFalse(
            snapshot.sourceFiles.contains { $0.lowercased().contains("manifest.json") },
            "integrity metadata must never be reported as a device source"
        )
    }

    /// Guards the fix against being written as a blanket "*.json in a kind dir"
    /// rule: a snapshot whose own name merely contains the word must still load.
    func testOnlyTheManifestFilenameIsExcludedNotEveryNameContainingIt() throws {
        let kindDir = root
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
            .appendingPathComponent("computers", isDirectory: true)

        try write(
            """
            [{"general": {"name": "Odd Name", "id": "7"}, \
            "hardware": {"serialNumber": "ODD007"}}]
            """,
            to: kindDir.appendingPathComponent("computers_manifest_20260825T090000.json"),
            modified: Date()
        )

        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.first?.serial, "ODD007")
    }
    /// The computers file's own day is carried to the enrollment check, whatever newer source
    /// sits beside it: that day is what the rows are, not the newest file in the workspace.
    func testTheInventoryCarriesTheDayOfTheComputersFileItRead() throws {
        let kindDir = root
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
        try write(
            #"[{"general": {"name": "Mac", "id": "1"}, "hardware": {"serialNumber": "S1"}}]"#,
            to: kindDir.appendingPathComponent("computers/computers_20260825T090000.json"),
            modified: Date())
        try write(
            #"[{"serial": "S1", "name": "Mac", "managed": true}]"#,
            to: kindDir.appendingPathComponent(
                "device-compliance/device-compliance_20260827T090000.json"),
            modified: Date())
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        let day = try XCTUnwrap(snapshot.computersDate)
        XCTAssertEqual(
            Calendar.current.dateComponents([.year, .month, .day], from: day),
            DateComponents(year: 2026, month: 8, day: 25))
    }

    private var dataFolder: URL {
        root.appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
    }

    /// A plain file where the computers folder belongs is a snapshot the app cannot use, not a
    /// kind never collected: the load says so and names the folder.
    func testAPlainFileWhereTheComputersFolderBelongsIsUnreadableNotNeverCollected() throws {
        try write("x", to: dataFolder.appendingPathComponent("computers_list"), modified: Date())
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertNotNil(snapshot.computersUnreadable)
        XCTAssertTrue(
            snapshot.warnings.contains { $0.contains("computers_list") },
            "\(snapshot.warnings)")
    }

    func testAPlainFileUnderAnyComputersSpellingIsUnreadable() throws {
        for name in ["computers", "computers-list", "computers_list"] {
            let file = dataFolder.appendingPathComponent(name)
            try write("x", to: file, modified: Date())
            XCTAssertNotNil(
                DeviceInventoryService.load(profile: profile, demoMode: false).computersUnreadable,
                name)
            try FileManager.default.removeItem(at: file)
        }
    }

    /// The compliance and failure-scan folders say the same as the computers folder does.
    func testAPlainFileWhereAComplianceOrScanFolderBelongsIsUnreadable() throws {
        for kind in ["device-compliance", "patch-device-failures"] {
            try write("x", to: dataFolder.appendingPathComponent(kind), modified: Date())
        }
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertNotNil(snapshot.unreadable["device-compliance"])
        XCTAssertNotNil(snapshot.unreadable["patch-device-failures"])
    }

    /// The same plain file beside a usable computers folder hides nothing: the rows read, and
    /// the file is still named.
    func testAStrayPlainFileBesideAUsableComputersFolderStillReadsTheRows() throws {
        try write("x", to: dataFolder.appendingPathComponent("computers_list"), modified: Date())
        try write(
            #"[{"general": {"name": "Mac", "id": "1"}, "hardware": {"serialNumber": "S1"}}]"#,
            to: dataFolder.appendingPathComponent("computers/computers_20260825T090000.json"),
            modified: Date())
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertNil(snapshot.computersUnreadable)
        XCTAssertEqual(snapshot.devices.first?.serial, "S1")
        XCTAssertTrue(snapshot.warnings.contains { $0.contains("computers_list") })
    }

    /// An empty computers list is no Macs, not a file that could not be read: a stray plain
    /// file at another spelling does not change that for the card or its enrollment check.
    func testAStrayPlainFileBesideAnEmptyComputersListIsNotAnUnreadInventory() throws {
        try write("x", to: dataFolder.appendingPathComponent("computers_list"), modified: Date())
        try write(
            "[]",
            to: dataFolder.appendingPathComponent("computers/computers_20260825T090000.json"),
            modified: Date())
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertNil(snapshot.computersUnreadable)
        XCTAssertTrue(
            snapshot.warnings.contains { $0.contains("computers_list") },
            "\(snapshot.warnings)")
        XCTAssertFalse(ManagementCard.unreadableInventory(snapshot))
    }

    /// A computers file that did not read dates nothing: rows that came from another source are
    /// not the device list's inventory of that file's day (the enrollment check asks).
    func testAComputersFileThatDidNotReadGivesNoInventoryDate() throws {
        let kindDir = root
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
        try write(
            "{\"truncated",
            to: kindDir.appendingPathComponent("computers/computers_20260825T090000.json"),
            modified: Date())
        try write(
            #"[{"serial": "COMP001", "name": "Mac", "managed": true}]"#,
            to: kindDir.appendingPathComponent(
                "device-compliance/device-compliance_20260825T090000.json"),
            modified: Date())
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertNotNil(snapshot.unreadable["computers"])
        XCTAssertNil(snapshot.computersDate)
    }
}
