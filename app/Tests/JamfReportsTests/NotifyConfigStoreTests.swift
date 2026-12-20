import Foundation
import XCTest
@testable import JamfReports

/// Round-trip tests for `NotifyConfigLoader`/`NotifyConfigWriter` — the Automation
/// screen's Notifications panel read/write seam. Redirects
/// `ProfileService.workspaceURL` to a temp directory via
/// `JRC_TEST_WORKSPACES_ROOT`, the same idiom as `AIConfigPersistenceTests`.
final class NotifyConfigStoreTests: XCTestCase {

    private func makeWorkspace(profile: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotifyConfigStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return workspace
    }

    private func profileName() -> String { "notify-test-\(UUID().uuidString.lowercased())" }

    func testLoaderReturnsDisabledDefaultWhenNoConfigExists() throws {
        let profile = profileName()
        _ = try makeWorkspace(profile: profile)

        let config = NotifyConfigLoader.load(profile: profile)
        XCTAssertFalse(config.isEnabled)
        XCTAssertFalse(config.isUsable)
        XCTAssertEqual(config.resolvedProvider, .teams)
        XCTAssertEqual(config.resolvedDetail, .full)
    }

    /// `effective(at:)`: the full decode's block, else the block read alone, so a typo elsewhere in
    /// config.yaml leaves the webhook a card or the overdue digest goes to.
    func testEffectiveReadsTheBlockOfAConfigTheFullDecodeRejects() throws {
        let workspace = try makeWorkspace(profile: profileName())
        let url = workspace.appendingPathComponent("config.yaml")
        let block = "notify:\n  enabled: true\n  provider: slack\n  url: https://hooks.example.com/x\n"

        XCTAssertNil(NotifyConfigLoader.effective(at: url), "no file, no block")

        try block.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(NotifyConfigLoader.effective(at: url)?.resolvedProvider, .slack)

        try (block + "output: \"not a mapping\"\n").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.load(from: url), "the file is one the full decode rejects")
        let rescued = try XCTUnwrap(NotifyConfigLoader.effective(at: url))
        XCTAssertTrue(rescued.isUsable)
        XCTAssertEqual(rescued.resolvedURL, "https://hooks.example.com/x")

        try "notify: [unclosed\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(NotifyConfigLoader.effective(at: url), "a block that cannot be read gives none")
    }

    /// The overdue digest's webhook comes from the same reader, so a typo elsewhere in
    /// config.yaml does not make the digest go silent.
    func testTheOverdueDigestReadsTheBlockOfAConfigTheFullDecodeRejects() throws {
        let profile = profileName()
        let workspace = try makeWorkspace(profile: profile)
        let url = workspace.appendingPathComponent("config.yaml")
        try ("notify:\n  enabled: true\n  provider: teams\n  url: https://hooks.example.com/y\n"
            + "output: \"not a mapping\"\n").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.load(from: url))
        let notify = try XCTUnwrap(WorkspaceStore.loadNotifyConfig(profile: profile))
        XCTAssertTrue(notify.isUsable)
    }

    func testSaveThenLoadRoundTripsAllFields() throws {
        let profile = profileName()
        _ = try makeWorkspace(profile: profile)

        try NotifyConfigWriter.save(
            enabled: true,
            provider: "slack",
            url: "https://hooks.example.com/webhook",
            detail: "minimal",
            profile: profile
        )

        let reloaded = NotifyConfigLoader.load(profile: profile)
        XCTAssertTrue(reloaded.isEnabled)
        XCTAssertEqual(reloaded.resolvedProvider, .slack)
        XCTAssertEqual(reloaded.resolvedURL, "https://hooks.example.com/webhook")
        XCTAssertEqual(reloaded.resolvedDetail, .minimal)
        XCTAssertTrue(reloaded.isUsable)
    }

    func testDetailRoundTripsThroughResolvedDetail() throws {
        let profile = profileName()
        _ = try makeWorkspace(profile: profile)

        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://x.example.com", detail: "minimal",
            profile: profile
        )
        XCTAssertEqual(NotifyConfigLoader.load(profile: profile).resolvedDetail, .minimal)

        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://x.example.com", detail: "full",
            profile: profile
        )
        XCTAssertEqual(NotifyConfigLoader.load(profile: profile).resolvedDetail, .full)
    }

    func testSaveTrimsURLWhitespace() throws {
        let profile = profileName()
        _ = try makeWorkspace(profile: profile)

        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "  https://trim.example.com/hook  ",
            detail: "full", profile: profile
        )
        XCTAssertEqual(NotifyConfigLoader.load(profile: profile).resolvedURL,
                       "https://trim.example.com/hook")
    }

    func testSavePreservesUnrelatedTopLevelKeys() throws {
        let profile = profileName()
        let workspace = try makeWorkspace(profile: profile)
        let configURL = workspace.appendingPathComponent("config.yaml")
        try """
        columns:
          computer_name: Computer Name
        thresholds:
          stale_device_days: 30
        """.write(to: configURL, atomically: true, encoding: .utf8)

        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://example.com/webhook",
            detail: "full", profile: profile
        )

        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(text.contains("computer_name: Computer Name"))
        XCTAssertTrue(text.contains("stale_device_days: 30"))
        XCTAssertTrue(text.contains("notify:"))

        let reloaded = try ConfigLoader.load(from: configURL)
        XCTAssertEqual(reloaded.notify?.isEnabled, true)
        XCTAssertEqual(reloaded.thresholds?.staleDeviceDays, 30)
    }

    /// The panel models four keys; one it does not model stays in the block a save rewrites.
    func testSaveKeepsAKeyThePanelDoesNotModel() throws {
        let profile = profileName()
        let workspace = try makeWorkspace(profile: profile)
        let configURL = workspace.appendingPathComponent("config.yaml")
        try """
        notify:
          enabled: false
          provider: teams
          mention_group: night-desk
          url: https://first.example.com
        """.write(to: configURL, atomically: true, encoding: .utf8)

        try NotifyConfigWriter.save(
            enabled: true, provider: "slack", url: "https://second.example.com",
            detail: "minimal", profile: profile
        )

        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(text.contains("  mention_group: night-desk"), text)
        let reloaded = NotifyConfigLoader.load(profile: profile)
        XCTAssertTrue(reloaded.isEnabled)
        XCTAssertEqual(reloaded.resolvedProvider, .slack)
        XCTAssertEqual(reloaded.resolvedURL, "https://second.example.com")
        XCTAssertEqual(reloaded.resolvedDetail, .minimal)
    }

    func testSaveOverwritesPreviousNotifyBlockRatherThanDuplicating() throws {
        let profile = profileName()
        let workspace = try makeWorkspace(profile: profile)

        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://first.example.com",
            detail: "full", profile: profile
        )
        try NotifyConfigWriter.save(
            enabled: true, provider: "slack", url: "https://second.example.com",
            detail: "minimal", profile: profile
        )

        let reloaded = NotifyConfigLoader.load(profile: profile)
        XCTAssertEqual(reloaded.resolvedProvider, .slack)
        XCTAssertEqual(reloaded.resolvedURL, "https://second.example.com")

        let text = try String(
            contentsOf: workspace.appendingPathComponent("config.yaml"), encoding: .utf8
        )
        let occurrences = text.components(separatedBy: "\nnotify:").count - 1
            + (text.hasPrefix("notify:") ? 1 : 0)
        XCTAssertEqual(occurrences, 1, "notify: block must appear exactly once")
    }

    func testWriterThrowsOnInvalidProfileName() {
        XCTAssertThrowsError(
            try NotifyConfigWriter.save(
                enabled: true, provider: "teams", url: "https://x.example.com",
                detail: "full", profile: "not-a\nslug"
            )
        ) { error in
            guard case NotifyConfigWriter.WriteError.invalidProfile = error else {
                return XCTFail("expected invalidProfile, got \(error)")
            }
        }
    }

    /// `YAMLCodec.decode` already refuses a non-mapping top-level root before
    /// `save`'s own defensive `.mapping` guard is ever reached, so this exercises
    /// the observable contract (save throws, never silently no-ops) via that
    /// decode-level seam rather than the local guard directly.
    func testSaveThrowsWhenConfigRootIsNotAMapping() throws {
        let profile = profileName()
        let workspace = try makeWorkspace(profile: profile)
        let configURL = workspace.appendingPathComponent("config.yaml")
        try "- just\n- a\n- list\n".write(to: configURL, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(
            try NotifyConfigWriter.save(
                enabled: true, provider: "teams", url: "https://x.example.com",
                detail: "full", profile: profile
            ),
            "save must throw rather than silently no-op on a non-mapping config root"
        )
    }

    func testMissingURLWarningPredicate() {
        XCTAssertTrue(NotifyConfigWriter.showsMissingURLWarning(enabled: true, url: " "))
        XCTAssertFalse(NotifyConfigWriter.showsMissingURLWarning(enabled: false, url: ""),
                       "disabled never warns")
        XCTAssertFalse(NotifyConfigWriter.showsMissingURLWarning(enabled: true, url: "https://x.com"))
    }

    func testInsecureURLWarningPredicate() {
        XCTAssertFalse(NotifyConfigWriter.showsInsecureURLWarning(enabled: false, url: "http://x"),
                       "disabled never warns")
        XCTAssertFalse(NotifyConfigWriter.showsInsecureURLWarning(enabled: true, url: "  "),
                       "empty URL never warns")
        XCTAssertFalse(NotifyConfigWriter.showsInsecureURLWarning(enabled: true, url: "https://x.com"),
                       "https URL does not warn")
        XCTAssertTrue(NotifyConfigWriter.showsInsecureURLWarning(enabled: true, url: "http://x.com"),
                      "enabled non-https warns")
        XCTAssertTrue(NotifyConfigWriter.showsInsecureURLWarning(enabled: true, url: "example.com"),
                      "enabled schemeless warns")
    }
}
