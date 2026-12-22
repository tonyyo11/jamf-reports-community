import XCTest
@testable import JamfReports

/// The card's "Send test notification" posts only where a scheduled send would: the form's
/// webhook URL is held to this Mac's pin, so a URL another Mac wrote into config.yaml, which the
/// secure field hides, is not posted to until it is confirmed here or typed here.
@MainActor
final class NotificationsCardTestSendTests: XCTestCase {
    private let profile = "test-send"
    private let pinned = "https://hooks.example.com/pinned"
    private let peers = "https://hooks.example.com/peers"
    private let typed = "https://hooks.example.com/typed"
    private var root: URL!
    private var appSupport: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-send-\(UUID().uuidString)", isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func write(url: String, shared: Bool = true) throws {
        try """
        shared_workspace:
          enabled: \(shared)
        notify:
          enabled: true
          url: "\(url)"
        """.write(
            to: root.appendingPathComponent(profile, isDirectory: true)
                .appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
    }

    private func form(_ url: String) -> NotifyConfig {
        NotifyConfig(enabled: true, provider: "teams", url: url, detail: "full", heartbeat: false)
    }

    private func gate(_ url: String) -> NotifyConfig? {
        NotificationsCard.testSendConfig(form(url), profile: profile, appSupport: appSupport)
    }

    /// config.yaml holds `pinned`, this Mac has pinned it, then another Mac writes `peers`.
    private func pinThenPeerEdits() throws {
        try write(url: pinned)
        _ = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        try write(url: peers)
    }

    func testAUrlAnotherMacWroteIsNotPostedToBeforeItIsConfirmed() throws {
        try pinThenPeerEdits()
        XCTAssertNil(gate(peers), "config.yaml's URL is not confirmed on this Mac")
    }

    func testAUrlTypedAndSavedHereIsPostedTo() throws {
        try pinThenPeerEdits()
        // The save writes config.yaml, then confirms the value it wrote.
        try write(url: typed)
        SharedConfigPin.confirmWritten(
            [.notifyURL: typed], profile: profile, appSupport: appSupport)
        XCTAssertEqual(gate(typed)?.resolvedURL, typed)
    }

    func testATypedUrlWhoseSaveWasRefusedIsHeldNotPostedTo() throws {
        try pinThenPeerEdits()
        XCTAssertNil(gate(typed), "config.yaml still holds the peer's URL; nothing confirmed this")
    }

    /// The card's own save is the one that confirms a typed URL: through the writer, not by hand.
    func testAUrlSavedThroughTheNotificationsWriterIsPostedTo() throws {
        try pinThenPeerEdits()
        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: typed, detail: "full", profile: profile)
        XCTAssertEqual(gate(typed)?.resolvedURL, typed)
    }

    /// A save that leaves the URL as the file holds it does not confirm a peer's copy.
    func testSavingThePeersUrlUnchangedDoesNotConfirmIt() throws {
        try pinThenPeerEdits()
        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: peers, detail: "full", profile: profile)
        XCTAssertNil(gate(peers))
    }

    func testAWorkspaceThatIsNotSharedPostsToItsFormUrl() throws {
        try write(url: pinned, shared: false)
        XCTAssertEqual(gate(pinned)?.resolvedURL, pinned)
    }

    func testAFirstSightUrlFollowsTheScheduledSendRule() throws {
        try write(url: pinned)
        XCTAssertEqual(gate(pinned)?.resolvedURL, pinned,
                       "first sight pins what the file holds, as a scheduled send would find it")
        XCTAssertNotNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }
}
