import XCTest
@testable import JamfReports

/// A data folder on shared storage is written by every Mac that syncs it, so a file name or a
/// value read from it is another Mac's text. Where the app shows it on a screen or writes it to
/// the run log, it goes through `ConfigSchema.displayText`: a line break or a right-to-left
/// override in it must not split, forge or reorder a line (review checklist class 11).
private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func append(_ text: String) { lock.withLock { stored.append(text) } }
    var texts: [String] { lock.withLock { stored } }
}

@MainActor
final class PeerFileTextRoutingTests: XCTestCase {
    /// A name another Mac could write: a break that would start a forged line, and an override.
    private static let hostile = "20261101T060000\n[error] forged\u{202E}"

    /// No line break, control character or embedding or override. The isolates the localizer
    /// puts around an inserted value are not one of these.
    private func isOneLine(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.newlines.contains(scalar)
                && scalar.properties.generalCategory != .control
                && !(0x202A...0x202E).contains(scalar.value)
        }
    }

    private func workspace(_ profile: String, config: String? = nil) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-PeerText-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        if let config {
            try config.write(to: workspace.appendingPathComponent("config.yaml"),
                             atomically: true, encoding: .utf8)
        }
        return workspace
    }

    // MARK: Devices

    func testTheLeftOutLineNamesItsFileAsOneLine() {
        let lines = DeviceInventoryService.leftOutWarnings(["computers_\(Self.hostile).json": 2])
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines.allSatisfy(isOneLine), "\(lines)")
        XCTAssertTrue(lines[0].contains("left out 2 rows"), lines[0])
    }

    /// The whole path a Devices screen takes: a computers file whose name holds a break, rows
    /// the match cannot tie to one Mac, the warning the inventory builds and the lines the
    /// Devices list shows from it.
    func testALeftOutWarningForAFileWithALineBreakReachesTheListAsOneLine() throws {
        let profile = "peertextleftout"
        let workspace = try workspace(profile)
        let dir = workspace.appendingPathComponent(
            "jamf-cli-data/computers-list", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func mac(_ id: String, _ serial: String) -> String {
            #"{"id":"\#(id)","general":{"name":"DUP","remoteManagement":{"managed":true}},"#
                + #""hardware":{"serialNumber":"\#(serial)"}}"#
        }
        let nameOnly = #"{"general":{"name":"DUP"}}"#
        try Data("[\(mac("1", "S1")),\(mac("2", "S2")),\(nameOnly)]".utf8)
            .write(to: dir.appendingPathComponent("computers_\(Self.hostile).json"))

        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        let left = inventory.warnings.filter { $0.contains("left out") }
        XCTAssertEqual(left.count, 1, "\(inventory.warnings)")
        XCTAssertTrue(left.allSatisfy(isOneLine), "\(left)")
        XCTAssertFalse(inventory.sourceFiles.isEmpty)
        XCTAssertTrue(inventory.sourceFiles.allSatisfy(isOneLine), "\(inventory.sourceFiles)")

        let facts = FleetDeviceStore.readFacts(
            source: FleetDeviceStore.Source(
                workspace: profile, demoMode: false, school: false, protect: false),
            stamps: [:])
        let shown = DeviceListText.problemLines(
            unreadable: facts.unreadable, warnings: facts.readWarnings)
        XCTAssertTrue(shown.contains { $0.contains("left out") }, "\(shown)")
        XCTAssertTrue(shown.allSatisfy(isOneLine), "\(shown)")
    }

    // MARK: Security and Compliance Posture, patch release dates

    private func hostileSecurityFile(_ profile: String) throws {
        let workspace = try workspace(profile)
        let dir = workspace.appendingPathComponent("jamf-cli-data/security", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: dir.appendingPathComponent("security_\(Self.hostile).json"))
    }

    func testASecurityFileThatDoesNotDecodeIsNamedOnOneLine() throws {
        let profile = "peertextsecurity"
        try hostileSecurityFile(profile)
        let reason = SecurityPostureService.text(
            for: try XCTUnwrap(SecurityPostureService.load(profile: profile).loadError))
        XCTAssertTrue(reason.contains("forged"), "the file is the one named: \(reason)")
        XCTAssertTrue(isOneLine(reason), reason)
    }

    func testACompliancePostureFileThatDoesNotDecodeIsNamedOnOneLine() throws {
        let profile = "peertextcompliance"
        try hostileSecurityFile(profile)
        let reason = CompliancePostureService.text(
            for: try XCTUnwrap(CompliancePostureService.load(profile: profile).loadError))
        XCTAssertTrue(reason.contains("forged"), "the file is the one named: \(reason)")
        XCTAssertTrue(isOneLine(reason), reason)
    }

    func testAPatchReleaseDateFileRefusedIsNamedOnOneLine() {
        let url = URL(fileURLWithPath: "/var/empty/version-dates_\(Self.hostile).json")
        guard case .unreadable(let reason) = PatchReleaseDateService.versionDates(at: url) else {
            return XCTFail("a file with no readable stamp is refused")
        }
        XCTAssertTrue(reason.contains("forged"), reason)
        XCTAssertTrue(isOneLine(reason), reason)
    }

    // MARK: Run log

    /// The prune and release lines name a backup folder. They can carry no other Mac's text
    /// because the order check refuses any name that is not a stamp: a name ending in a line
    /// break is "non-standard", and the prune then deletes and names nothing.
    func testNoBackupFolderNameWithAControlCharacterReachesAPruneLine() throws {
        XCTAssertNil(CloudStorage.backupDirectoryTimestamp(name: "20260501T010101-1\n"))
        XCTAssertNil(CloudStorage.backupDirectoryTimestamp(name: "20260501T010101\u{202E}"))
        let workspace = try workspace("peertextbackup")
        let backups = workspace.appendingPathComponent("backups", isDirectory: true)
        for name in ["20260501T010101-1\n", "20260502T010101", "20260503T010101"] {
            let dir = backups.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["label": "scheduled-x", "file_count": 3])
                .write(to: dir.appendingPathComponent("manifest.json"))
        }
        let lines = LineBox()
        BackupMaintenance.pruneScheduledBackups(profile: "peertextbackup", keep: 1) {
            lines.append($0.text)
        }
        XCTAssertEqual(lines.texts.count, 1, "\(lines.texts)")
        XCTAssertTrue(lines.texts[0].contains("non-standard names"), lines.texts[0])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: backups.path).count, 3,
            "nothing was deleted")
    }

    // MARK: Walkthrough

    func testTheWalkthroughNamesAFailedCSVOnOneLine() {
        let text = CSVEAWalkthroughSheet.importFailureText(
            CocoaError(.fileReadCorruptFile), fileName: "export\n[error] forged\u{202E}.csv")
        XCTAssertTrue(text.contains("forged"), text)
        XCTAssertTrue(text.split(separator: ":").first.map { isOneLine(String($0)) } ?? false,
                      text)
    }

    /// The sheet draws names and sample values read from collected data or a CSV, so none is
    /// handed to a view as it is. The raw name stays for the config column it is adopted under.
    func testTheWalkthroughShowsNoRawNameOrValueFromTheFile() throws {
        let source = try String(
            contentsOfFile: sourcePath("Views/CSVEAWalkthroughSheet.swift"), encoding: .utf8)
        let raw = [
            #"(?<![A-Za-z])Text\(ea\.name\)"#, #"Mono\(text: ea\.column"#,
            #"e\.g\. \\\(ea\.sampleValue\)"#,
            #"Mono\(text: importedCSVName\)"#, #"accessibilityLabel\("\\\(ea\.name\)"#,
        ]
        for pattern in raw {
            XCTAssertNil(source.range(of: pattern, options: .regularExpression),
                         "the sheet draws \(pattern) without display text")
        }
        XCTAssertGreaterThanOrEqual(
            source.components(separatedBy: "ConfigSchema.displayText(").count - 1, 6)
    }

    private func sourcePath(_ relative: String, file: StaticString = #filePath) -> String {
        URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/\(relative)").path
    }
}
