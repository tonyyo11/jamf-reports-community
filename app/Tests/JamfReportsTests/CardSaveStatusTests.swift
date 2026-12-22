import XCTest
@testable import JamfReports

/// What a card tells the person about a save once the reload, the profile switch or the screen
/// it was made on has gone: a refusal or a partial save is theirs to read, for the profile it
/// was made for, and a failed read is not a new value.
@MainActor
final class CardSaveStatusTests: XCTestCase {
    private let profile = "card-status"
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-card-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func configURL() -> URL {
        root.appendingPathComponent(profile).appendingPathComponent("config.yaml")
    }

    private func write(_ yaml: String) throws {
        try yaml.write(to: configURL(), atomically: true, encoding: .utf8)
    }

    private struct Refused: LocalizedError { var errorDescription: String? { "refused" } }

    // MARK: Customize: a partial save's banner belongs to its profile

    /// Apply made for one profile can fail after the profile was switched; its banner is read
    /// for that profile only, as the save note is, and does not describe another workspace.
    func testAPartialApplyBannerIsReadOnlyForTheProfileItWasMadeFor() {
        let partial = CustomizeView.PartialApply(htmlKept: true, underlying: Refused())
        let banner = CustomizeView.failureBanner(
            partial, profile: "a", options: .defaults, in: WorkspaceStore(demoMode: true))
        XCTAssertEqual(banner.line(for: "a"), partial.errorDescription)
        XCTAssertNil(banner.line(for: "b"))
    }

    func testABannerForAnApplyThatSavedNothingLeadsWithSaveFailed() {
        let banner = CustomizeView.failureBanner(
            Refused(), profile: "a", options: .defaults, in: WorkspaceStore(demoMode: true))
        XCTAssertEqual(banner.line(for: "a"), "Save failed: refused")
    }

    // MARK: Customize: a failed read of the number format is not one decimal

    /// After a partial Apply the screens adopt the display format as the file holds it now.
    /// A file that does not load holds no format to adopt, so the live one stays; before, it
    /// flipped to one decimal though no display write had been made.
    func testAPartialApplyWhoseDisplayReadFailsLeavesTheLiveFormatAlone() throws {
        try write("display:\n  percent_decimals: 0\noutput: \"not a mapping\"\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        store.percentFormat = .whole
        _ = CustomizeView.settle(
            CustomizeView.PartialApply(htmlKept: true, underlying: Refused()),
            options: .defaults, in: store)
        XCTAssertEqual(store.percentFormat, .whole)
    }

    func testAReadableFileSetsTheLiveFormatAndAnAbsentOneIsTheDefault() throws {
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try write("display:\n  percent_decimals: 0\n")
        store.reloadPercentFormat()
        XCTAssertEqual(store.percentFormat, .whole)

        try FileManager.default.removeItem(at: configURL())
        store.reloadPercentFormat()
        XCTAssertEqual(store.percentFormat, .standard, "no config.yaml is the default, not a failure")
    }

    // MARK: Notifications: a refused save keeps its message

    private func edit(_ forProfile: String, url: String) -> PendingNotifySave {
        PendingNotifySave(
            profile: forProfile, enabled: true, provider: "slack", url: url, detail: "full",
            heartbeat: false)
    }

    /// A save made while the card reloads or goes away (a profile switch, leaving the screen) is
    /// refused after the card's own state is gone, so the workspace keeps the message for that
    /// profile. Another profile does not show it, and a save that lands clears it.
    func testARefusedNotifySaveLeavesItsMessageOnTheWorkspaceForItsProfile() throws {
        try write("notify:\n  enabled: false\n")
        let store = WorkspaceStore(demoMode: true)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        try write("notify:\n  enabled: false\n  url: https://hooks.example.com/peer\n")

        guard case .refused(let changedOnDisk) = NotificationsCard.write(
            edit(profile, url: "https://hooks.example.com/mine"), base: base, in: store)
        else { return XCTFail("a block a peer changed must be refused") }
        XCTAssertTrue(changedOnDisk)
        XCTAssertTrue(
            try XCTUnwrap(store.notifySaveRefusals[profile])
                .hasPrefix("Couldn't save notification settings"))
        XCTAssertNil(store.notifySaveRefusals["another-profile"])

        let fresh = ConfigService.blockBase(key: "notify", profile: profile)
        guard case .landed = NotificationsCard.write(
            edit(profile, url: "https://hooks.example.com/mine"), base: fresh, in: store)
        else { return XCTFail("a save on the block as it is must land") }
        XCTAssertNil(store.notifySaveRefusals[profile])
    }
}
