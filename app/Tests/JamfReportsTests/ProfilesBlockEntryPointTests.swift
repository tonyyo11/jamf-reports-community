import XCTest
@testable import JamfReports

/// A `profiles:` block that cannot run stops every Jamf Pro entry point through
/// `CLIBridge.refusesProCommand`, and the old-key product writers refuse to write keys a block
/// makes unread.
final class ProfilesBlockEntryPointTests: XCTestCase {
    private let ws = "blockws"
    private var root: URL!
    private let refusal = "profiles.jamf_pro names 'tenant-b' but this workspace is 'blockws', "
        + "so nothing runs. Set profiles.jamf_pro to 'blockws'."

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BlockEntry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(ws, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        try writeConfig("profiles:\n  jamf_pro: tenant-b\n")
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private var configURL: URL {
        root.appendingPathComponent(ws, isDirectory: true).appendingPathComponent("config.yaml")
    }

    private func writeConfig(_ yaml: String) throws {
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private func assertRefused(
        _ operation: String, _ run: () async throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await run()
            XCTFail("\(operation) ran under a block that cannot run", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? CLIBridgeError, .wrongProduct(refusal), operation,
                           file: file, line: line)
        }
    }

    func testRefusesProCommandAppliesTheBlockRefusalFirst() async {
        let lines = ProductGuardLines()
        let answer = await CLIBridge.refusesProCommand(
            profile: ws, operation: "Health audit", onLine: lines.add,
            resolved: { _ in XCTFail("asked jamf-cli before the block refusal"); return nil })
        XCTAssertEqual(answer, refusal)
        XCTAssertEqual(lines.all, ["[error] \(refusal)"])
    }

    func testHealthAuditIsRefused() async {
        let bridge = CLIBridge()
        await assertRefused("Health audit") {
            _ = try await bridge.audit(profile: ws, category: nil) { _ in }
        }
    }

    func testGroupAnalysisIsRefused() async {
        let bridge = CLIBridge()
        await assertRefused("Group analysis") {
            _ = try await bridge.groupHygiene(profile: ws) { _ in }
        }
    }

    func testBackupIsRefused() async {
        let bridge = CLIBridge()
        await assertRefused("Backup") {
            _ = try await bridge.backup(profile: ws, label: nil) { _ in }
        }
    }

    func testBackupDiffIsRefused() async {
        let bridge = CLIBridge()
        let dir: URL = root
        await assertRefused("Backup diff") {
            _ = try await bridge.diffBackups(profile: ws, left: dir, right: dir) { _ in }
        }
    }

    func testDeviceLookupsAreRefusedBeforeJamfCLI() async {
        let bridge = CLIBridge()
        let lookups: [(String, (ProductGuardLines) async -> CLIBridge.DeviceDetailResult?)] = [
            ("device", { await bridge.deviceDetailWithProvenance(
                profile: self.ws, deviceID: "1", onLine: $0.add) }),
            ("mobile", { await bridge.mobileDeviceDetailWithProvenance(
                profile: self.ws, deviceID: "1", onLine: $0.add) }),
        ]
        for (name, lookup) in lookups {
            let lines = ProductGuardLines()
            let result = await lookup(lines)
            XCTAssertNil(result, name)
            XCTAssertEqual(lines.all, ["[error] \(refusal)"], name)
        }
    }

    func testTheCLIDeviceCommandIsRefused() async {
        let answer = await Device.refusal(profile: ws)
        XCTAssertEqual(answer, refusal)
    }

    // MARK: - Old-key writers

    private func assertWriteRefused(
        saying sentence: String, _ write: () throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        try writeConfig("profiles:\n  jamf_pro: blockws\n  protect: blockws-protect\n")
        let before = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertThrowsError(try write(), file: file, line: line) { error in
            XCTAssertEqual(error.localizedDescription, sentence, file: file, line: line)
        }
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), before,
                       file: file, line: line)
    }

    private func protectSlot() throws -> String? {
        EnvironmentProfiles.resolve(config: try ConfigLoader.load(from: configURL), workspace: ws)
            .protect
    }

    func testDisconnectingProtectUnderABlockClearsTheSlot() throws {
        try writeConfig("profiles:\n  jamf_pro: blockws\n  protect: blockws-protect\n")
        try ProtectConnection.disconnect(
            workspace: ws, appSupport: root.appendingPathComponent(".support"))
        XCTAssertNil(try protectSlot())
    }

    @MainActor
    func testConnectingProtectUnderABlockWritesTheSlot() throws {
        try writeConfig(
            "shared_workspace:\n  enabled: true\nprofiles:\n  jamf_pro: blockws\n")
        let support = root.appendingPathComponent(".support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        _ = SharedConfigPin.check(profile: ws, appSupport: support)
        try OnboardingFlow.writeProtectConfig(
            profileSlug: ws, protectProfileName: "blockws-Protect", appSupport: support)
        XCTAssertEqual(try protectSlot(), "blockws-Protect")
        XCTAssertFalse(try String(contentsOf: configURL, encoding: .utf8).contains("\nprotect:\n"))
        XCTAssertFalse(
            SharedConfigPin.check(profile: ws, appSupport: support).isDrifted(.protectProfile))
    }

    func testHasProfilesBlockReadsTheRawYAML() throws {
        try? FileManager.default.removeItem(at: configURL)
        XCTAssertFalse(ProfilesConfigWriter.hasProfilesBlock(workspace: ws))
        try writeConfig("profiles:\n  jamf_pro: blockws\n")
        XCTAssertTrue(ProfilesConfigWriter.hasProfilesBlock(workspace: ws))
        try writeConfig("protect:\n  enabled: true\n  profile: p\n")
        XCTAssertFalse(ProfilesConfigWriter.hasProfilesBlock(workspace: ws))
        try writeConfig(Self.undecodableOldShape)
        XCTAssertFalse(ProfilesConfigWriter.hasProfilesBlock(workspace: ws))
        try writeConfig(Self.undecodableWithBlock)
        XCTAssertTrue(ProfilesConfigWriter.hasProfilesBlock(workspace: ws))
    }

    private static let undecodableOldShape =
        "protect:\n  enabled: true\n  profile: p\njamf_cli: oops\n"
    private static let undecodableWithBlock =
        "profiles:\n  jamf_pro: blockws\njamf_cli: oops\n"

    func testDisconnectOnAnUndecodableOldShapeFileStillClearsOldKeys() throws {
        try writeConfig(Self.undecodableOldShape)
        try ProtectConnection.disconnect(
            workspace: ws, appSupport: root.appendingPathComponent(".support"))
        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(text.contains("enabled: false"), text)
        XCTAssertFalse(text.contains("profile: p"), text)
    }

    @MainActor
    func testConnectOnAnUndecodableOldShapeFileStillWritesOldKeys() throws {
        try writeConfig(Self.undecodableOldShape)
        try OnboardingFlow.writeProtectConfig(
            profileSlug: ws, protectProfileName: "q",
            appSupport: root.appendingPathComponent(".support"))
        XCTAssertTrue(try String(contentsOf: configURL, encoding: .utf8).contains("profile: q"))
    }

    /// A config.yaml the app cannot read goes to the writer, which says so, rather than
    /// receiving old keys nothing would read.
    @MainActor
    func testConnectingProtectToAFileThatDoesNotLoadThrowsTheWriterError() throws {
        try writeConfig(Self.undecodableWithBlock)
        XCTAssertThrowsError(
            try OnboardingFlow.writeProtectConfig(
                profileSlug: ws, protectProfileName: "p",
                appSupport: root.appendingPathComponent(".support"))
        ) {
            guard case .configDoesNotLoad = $0 as? ProfilesConfigWriter.WriteError else {
                return XCTFail("wrong error \($0)")
            }
        }
    }

    @MainActor
    func testWritingSchoolUnderABlockWritesNothing() throws {
        try assertWriteRefused(
            saying: "Jamf School uses its own workspace: add one with Settings › Add connection."
        ) {
            _ = try OnboardingFlow.writeProductBlock("school_cli", profile: ws, for: ws)
        }
    }

    @MainActor
    func testWritingProtectsOldKeysUnderABlockNamesTheEnvironmentCard() throws {
        try assertWriteRefused(
            saying: "config.yaml has a profiles block, so nothing was written here. Set the "
                + "protect login on the Environment card in Data Sources instead."
        ) {
            _ = try OnboardingFlow.writeProductBlock("protect", profile: "q", for: ws)
        }
    }

    /// The block already names this login: connecting it again changes nothing and is not an
    /// error.
    @MainActor
    func testConnectingTheLoginTheBlockNamesWritesNothingAndSucceeds() throws {
        try writeConfig("profiles:\n  jamf_pro: blockws\n  protect: blockws-protect\n")
        let before = try String(contentsOf: configURL, encoding: .utf8)
        let report = try OnboardingFlow.writeProtectConfig(
            profileSlug: ws, protectProfileName: " blockws-protect ",
            appSupport: root.appendingPathComponent(".support"))
        XCTAssertNil(report.backupName)
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), before)
    }

    func testOldShapeWritersStillWrite() throws {
        try writeConfig("protect:\n  enabled: true\n  profile: p\n")
        try ProtectConnection.disconnect(
            workspace: ws, appSupport: root.appendingPathComponent(".support"))
        XCTAssertNil(EnvironmentProfiles.read(workspace: ws).protect)
    }
}
