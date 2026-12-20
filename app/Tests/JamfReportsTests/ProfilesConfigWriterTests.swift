import XCTest
@testable import JamfReports

final class ProfilesConfigWriterTests: XCTestCase {
    private var root: URL!
    private let ws = "profileswriter"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-ProfilesWriter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(ws, isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private var configURL: URL {
        root.appendingPathComponent(ws).appendingPathComponent("config.yaml")
    }
    private var support: URL { root.appendingPathComponent("support", isDirectory: true) }
    private func write(_ text: String) throws {
        try text.write(to: configURL, atomically: true, encoding: .utf8)
    }
    private func readBack() throws -> String { try String(contentsOf: configURL, encoding: .utf8) }
    private func environment() throws -> EnvironmentProfiles {
        EnvironmentProfiles.resolve(
            config: try ConfigLoader.load(from: configURL), workspace: ws)
    }
    /// `auth` is what jamf-cli says about the workspace's own login; `nil` is "could not ask".
    private func save(
        _ slot: ProfilesConfigWriter.Slot, _ name: String?,
        auth: ProfileAuthMethod.Resolved? = .init(authMethod: "oauth2", isTenantLevel: false)
    ) throws {
        try ProfilesConfigWriter.save(
            slot, to: name, workspace: ws, appSupport: support, workspaceAuth: { _ in auth })
    }
    private func resolved(_ method: String) -> ProfileAuthMethod.Resolved {
        .init(authMethod: method, isTenantLevel: false)
    }
    private let protectOff = "protect:\n  enabled: false\n  profile: \"profileswriter-Protect\"\n"

    /// The first write turns the derived slots into the block and leaves the old keys (D14).
    func testTheFirstWriteKeepsTheDerivedSlotsAndTheOldKeys() throws {
        try write("""
            # team note
            jamf_cli:
              data_dir: jamf-cli-data
            protect:
              enabled: true
              profile: "\(ws)-Protect"
            """)
        try save(.platform, "\(ws)-API")
        let after = try environment()
        XCTAssertEqual(after.source, .profilesBlock)
        XCTAssertEqual(after.jamfPro, ws)
        XCTAssertEqual(after.platform, "\(ws)-API")
        XCTAssertEqual(after.protect, "\(ws)-Protect")
        let text = try readBack()
        XCTAssertTrue(text.contains("profile: \"\(ws)-Protect\""), "old protect.profile kept")
        XCTAssertTrue(text.contains("# team note"), "comment outside the block kept")
    }

    func testClearingASlotRemovesOnlyThatSlot() throws {
        try write("profiles:\n  jamf_pro: \(ws)\n  protect: \(ws)-Protect\n"
            + "  platform: \(ws)-API\n")
        try save(.protect, nil)
        let after = try environment()
        XCTAssertNil(after.protect)
        XCTAssertEqual(after.platform, "\(ws)-API")
        XCTAssertEqual(after.jamfPro, ws)
    }

    /// D17: only the first-write seed writes the MDM slot; the writer refuses set and clear.
    func testTheMDMSlotsAreNeverWritten() throws {
        try write("profiles:\n  jamf_pro: \(ws)\n")
        for (slot, name) in [(ProfilesConfigWriter.Slot.jamfPro, ws as String?),
                             (.jamfPro, "other"), (.jamfPro, nil), (.jamfSchool, ws)] {
            XCTAssertThrowsError(try save(slot, name)) {
                XCTAssertEqual($0 as? ProfilesConfigWriter.WriteError, .mdmIsTheWorkspace)
            }
        }
        XCTAssertEqual(try readBack(), "profiles:\n  jamf_pro: \(ws)\n")
    }

    func testASchoolPrimarySeedHasJamfSchoolAndNoJamfPro() throws {
        try write("school_cli:\n  enabled: true\n")
        try save(.platform, "\(ws)-API")
        let text = try readBack()
        XCTAssertTrue(text.contains("jamf_school: \(ws)"))
        XCTAssertFalse(text.contains("jamf_pro"))
    }

    func testAnUndecodableConfigIsRefusedAndUnchanged() throws {
        let bad = "profiles: [unclosed\nthresholds:\n  stale_device_days: {\n"
        try write(bad)
        XCTAssertThrowsError(try save(.platform, "\(ws)-API")) {
            guard case .configDoesNotLoad = $0 as? ProfilesConfigWriter.WriteError else {
                return XCTFail("wrong error \($0)")
            }
        }
        XCTAssertEqual(try readBack(), bad)
    }

    /// A config.yaml that is a link is not read, so the block is not written; the reason is
    /// shown on a screen without the link's path.
    func testALinkedConfigIsRefusedAsALinkWithNoPath() throws {
        let target = root.appendingPathComponent("outside.yaml")
        try "thresholds:\n  stale_device_days: 45\n".write(
            to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: configURL, withDestinationURL: target)
        XCTAssertThrowsError(try save(.platform, "\(ws)-API")) {
            guard case .configDoesNotLoad(let reason)? = $0 as? ProfilesConfigWriter.WriteError
            else { return XCTFail("wrong error \($0)") }
            XCTAssertTrue(reason.contains("is a link to another file"), reason)
            XCTAssertFalse(reason.contains(root.lastPathComponent), "no path: \(reason)")
        }
        XCTAssertEqual(
            try String(contentsOf: target, encoding: .utf8), "thresholds:\n  stale_device_days: 45\n")
    }

    func testProtectOnWithNoProfileIsRefusedAndUnchanged() throws {
        let text = "protect:\n  enabled: true\n"
        try write(text)
        XCTAssertThrowsError(try save(.platform, "\(ws)-API")) {
            XCTAssertEqual($0 as? ProfilesConfigWriter.WriteError, .protectHasNoProfile)
        }
        XCTAssertEqual(try readBack(), text)
    }

    /// The pin takes the written token: on a shared workspace the slot is confirmed.
    func testAWrittenPlatformSlotIsConfirmedOnASharedWorkspace() throws {
        try write("shared_workspace:\n  enabled: true\n")
        SharedConfigPin.checkpoint(profile: ws, appSupport: support, onLine: nil)
        try save(.platform, "\(ws)-API")
        XCTAssertTrue(SharedConfigPin.platformAllowed(profile: ws, name: "\(ws)-API", appSupport: support))
    }

    /// The property the writer relies on: a token that differs from the file confirms nothing,
    /// so a peer's value synced in after the write stays drift.
    func testConfirmWrittenLeavesAPeersDifferentValueDrifted() throws {
        try write("shared_workspace:\n  enabled: true\n")
        SharedConfigPin.checkpoint(profile: ws, appSupport: support, onLine: nil)
        try save(.platform, "\(ws)-API")
        try write("profiles:\n  jamf_pro: \(ws)\n  platform: other-tenant\n")
        SharedConfigPin.confirmWritten(
            "\(ws)-API", key: .platformProfile, profile: ws, appSupport: support)
        XCTAssertFalse(SharedConfigPin.platformAllowed(profile: ws, name: "\(ws)-API", appSupport: support))
    }

    func testAnUnusableSlotNameIsRefused() throws {
        try write("profiles:\n  jamf_pro: \(ws)\n")
        XCTAssertThrowsError(try save(.platform, "bad\u{7}name"))
        XCTAssertFalse(try readBack().contains("bad"))
    }

    /// D14: a scoped save of another block on a file without `profiles:` keeps the old keys.
    func testTheBackupsProtectSwitchKeepsProtectProfile() throws {
        try write("protect:\n  enabled: true\n  profile: \"\(ws)-Protect\"\n")
        try BackupChoiceConfigWriter.save(.protect, on: true, profile: ws)
        XCTAssertEqual(try environment().protect, "\(ws)-Protect")
    }

    func testTheWriterKeysAreKnownToTheConfigScreen() {
        XCTAssertTrue(ConfigEditedKeys.paths.contains(["profiles", "platform"]))
        XCTAssertTrue(ConfigEditedKeys.paths.contains(["profiles", "protect"]))
    }

    // MARK: - The seed keeps the Platform route (D19)

    /// A Platform API workspace on the old shape collects the Platform kinds as its own profile;
    /// the seeded block must keep that, and nothing may refuse.
    func testSeedingKeepsPlatformKindsForAPlatformWorkspace() throws {
        let text = "protect:\n  enabled: true\n  profile: \"\(ws)-Protect\"\n"
        try write(text)
        let before = try environment()
        XCTAssertEqual(before.platformRoute(workspace: ws, platformPinAllows: true), .workspaceProfile)
        try save(.protect, nil, auth: resolved("platform"))
        let after = try environment()
        XCTAssertEqual(after.platform, ws)
        XCTAssertNil(after.protect)
        XCTAssertNil(after.refusal(workspace: ws))
        let route = after.platformRoute(workspace: ws, platformPinAllows: true)
        XCTAssertEqual(route, .profile(ws))
        let auth = resolved("platform")
        let inputs = EnvironmentProfiles.platformInputs(
            route: route, workspace: ws, workspaceAuth: auth, resolve: { _ in nil })
        XCTAssertEqual(inputs.auth, auth, "judged by the workspace's own auth, as before")
        XCTAssertNil(inputs.unavailable)
    }

    func testSeedingWritesNoPlatformSlotForAKnownNonPlatformWorkspace() throws {
        try write("protect:\n  enabled: true\n  profile: \"\(ws)-Protect\"\n")
        try save(.protect, nil, auth: resolved("oauth2"))
        let after = try environment()
        XCTAssertNil(after.platform)
        XCTAssertEqual(after.platformRoute(workspace: ws, platformPinAllows: true),
                       .unavailable(EnvironmentProfiles.noPlatformReason))
        XCTAssertNil(after.refusal(workspace: ws))
    }

    /// Not knowing what the login is, the writer does not guess a `platform` slot into a block
    /// it would be the first to write: it refuses and the file stays as it was.
    func testSeedingWithUnknownAuthIsRefusedAndTheFileIsUnchanged() throws {
        try write(protectOff)
        XCTAssertThrowsError(try save(.protect, nil, auth: nil)) { error in
            XCTAssertEqual(error as? ProfilesConfigWriter.WriteError, .workspaceAuthUnknown(ws))
            XCTAssertTrue(error.localizedDescription.contains(ws))
        }
        XCTAssertEqual(try readBack(), protectOff)
    }

    /// A Platform write sets the slot itself, so it needs no answer about the workspace's login.
    func testAPlatformWriteOnAnOldKeyFileNeedsNoAnswerFromJamfCLI() throws {
        try write(protectOff)
        try save(.platform, "\(ws)-API", auth: nil)
        XCTAssertEqual(try environment().platform, "\(ws)-API")
    }

    /// A block that exists is not seeded, so a write under it asks nothing of jamf-cli.
    func testAWriteUnderAnExistingBlockNeedsNoAnswerFromJamfCLI() throws {
        try write("profiles:\n  jamf_pro: \(ws)\n")
        try save(.platform, "\(ws)-API", auth: nil)
        XCTAssertEqual(try environment().platform, "\(ws)-API")
    }

    func testTheFirstWriteLeavesNothingRefusingAndAnExplicitPlatformSlotWins() throws {
        try write("jamf_cli:\n  data_dir: jamf-cli-data\n")
        try save(.platform, "\(ws)-API", auth: resolved("platform"))
        let after = try environment()
        XCTAssertNil(after.refusal(workspace: ws))
        XCTAssertEqual(after.platform, "\(ws)-API")
    }

    func testASchoolSeedGetsNoPlatformSlotWhateverTheAuth() throws {
        try write("school_cli:\n  enabled: true\n")
        try save(.protect, "\(ws)-Protect", auth: nil)
        XCTAssertNil(try environment().platform)
    }

    // MARK: - Pin tokens the seed moves

    /// The seed drops a disabled `protect.profile` from the pin's view; this Mac's own write
    /// confirms it, so only a peer sees the drift.
    func testTheSeedConfirmsTheProtectTokenItMoved() throws {
        try write("shared_workspace:\n  enabled: true\n" + protectOff)
        SharedConfigPin.checkpoint(profile: ws, appSupport: support, onLine: nil)
        try save(.platform, "\(ws)-API", auth: resolved("oauth2"))
        XCTAssertTrue(SharedConfigPin.protectAllowed(profile: ws, name: "", appSupport: support))
    }

    func testTheSeededPlatformSlotIsNotDriftOnASharedWorkspace() throws {
        try write("shared_workspace:\n  enabled: true\n" + protectOff)
        SharedConfigPin.checkpoint(profile: ws, appSupport: support, onLine: nil)
        try save(.protect, nil, auth: resolved("platform"))
        XCTAssertTrue(SharedConfigPin.platformAllowed(profile: ws, name: ws, appSupport: support))
        XCTAssertTrue(SharedConfigPin.protectAllowed(profile: ws, name: "", appSupport: support))
    }
}
