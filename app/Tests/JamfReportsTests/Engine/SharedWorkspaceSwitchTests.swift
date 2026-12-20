import Foundation
import XCTest
@testable import JamfReports

/// `ConfigLoader.sharedWorkspaceSwitch`: the one answer for `shared_workspace.enabled` that the
/// shared-config pin, the backup's prune scope and the account-name gate read.
final class SharedWorkspaceSwitchTests: XCTestCase {

    private func read(_ yaml: String?) -> ConfigLoader.SharedWorkspaceSwitch {
        ConfigLoader.sharedWorkspaceSwitch(text: yaml)
    }

    func testTheBooleansAreTheSwitchInAnyCaseQuotedOrNot() {
        XCTAssertEqual(read("shared_workspace:\n  enabled: true\n"), .enabled)
        XCTAssertEqual(read("shared_workspace:\n  enabled: TRUE\n"), .enabled)
        XCTAssertEqual(read("shared_workspace:\n  enabled: \"true\"\n"), .enabled)
        XCTAssertEqual(read("shared_workspace:\n  enabled: false\n"), .disabled)
        XCTAssertEqual(read("shared_workspace:\n  enabled: \"False\"\n"), .disabled)
        XCTAssertEqual(
            read("shared_workspace:\n  enabled: false\n  enabled: true\n"), .enabled,
            "a repeated key holds its last value, as the decoder reads it")
    }

    func testNoSwitchIsDisabled() {
        XCTAssertEqual(read("notify:\n  enabled: true\n"), .disabled, "another block's enabled")
        XCTAssertEqual(read("shared_workspace:\n  claim_ttl_minutes: 45\n"), .disabled)
        XCTAssertEqual(read("shared_workspace:\n  # enabled: true\n"), .disabled, "an empty block")
        XCTAssertEqual(read("shared_workspace:\n  enabled:\n"), .disabled, "an empty value")
        XCTAssertEqual(read("shared_workspace:\n"), .disabled)
        XCTAssertEqual(read("jamf_cli:\n  profile: ws\n"), .disabled)
    }

    func testWhatCannotBeReadIsUnreadable() {
        XCTAssertEqual(read(nil), .unreadable, "no text")
        XCTAssertThrowsError(try YAMLCodec.decode("- one\n- two\n"))
        XCTAssertEqual(read("- one\n- two\n"), .unreadable, "not a mapping")
        XCTAssertEqual(read("shared_workspace:\n  enabled: yes\n"), .unreadable)
        XCTAssertEqual(read("shared_workspace:\n  enabled: 1\n"), .unreadable)
        XCTAssertEqual(read("shared_workspace: \"yes\"\n"), .unreadable, "not a mapping")
    }

    func testAWorkspaceReadsItsConfigThroughTheSameAnswer() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("jrc-switch-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let config = folder.appendingPathComponent("config.yaml")
        XCTAssertNil(ConfigLoader.sharedWorkspaceSwitch(workspace: folder), "no file")

        try "shared_workspace:\n  enabled: true\n"
            .write(to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(ConfigLoader.sharedWorkspaceSwitch(workspace: folder), .enabled)
        try Data([0xFF, 0xFE, 0xFD, 0x00]).write(to: config)
        XCTAssertEqual(ConfigLoader.sharedWorkspaceSwitch(workspace: folder), .unreadable)

        let real = folder.appendingPathComponent("real.yaml")
        try "shared_workspace:\n  enabled: false\n"
            .write(to: real, atomically: true, encoding: .utf8)
        try fm.removeItem(at: config)
        try fm.createSymbolicLink(at: config, withDestinationURL: real)
        XCTAssertEqual(ConfigLoader.sharedWorkspaceSwitch(workspace: folder), .unreadable, "a link")
        try fm.removeItem(at: real)
        XCTAssertEqual(
            ConfigLoader.sharedWorkspaceSwitch(workspace: folder), .unreadable, "a dangling link")
    }
}
