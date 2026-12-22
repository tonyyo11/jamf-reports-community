import XCTest

@testable import JamfReports

/// "Treat this workspace as shared on this Mac": a folder other people reach in a way the app
/// cannot see (File Sharing from this Mac, a sync tool with no marker) looks local, so nothing
/// is pinned there. The action saves the first pin a shared workspace gets, after listing what
/// it holds; it confirms nothing and writes nothing to config.yaml.
final class SharedConfigTreatAsSharedTests: XCTestCase {

    private typealias Key = SharedConfigPin.Key
    private let fileManager = FileManager.default
    private let profile = "treat"
    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!
    /// A folder under home, outside the workspace and not a reserved one (the temp folder is).
    private var away: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-treat-\(UUID().uuidString.prefix(8))", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        away = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
            "jrc-treat-away-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: away, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
        try? fileManager.removeItem(at: away)
    }

    private var configURL: URL { workspace.appendingPathComponent("config.yaml") }

    private func write(_ yaml: String) throws {
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private func logo() throws -> String {
        let png = away.appendingPathComponent("logo.png")
        try pngBytes.write(to: png)
        return png.path
    }

    private func proConfig() throws -> String {
        """
        branding:
          logo_path: "\(try logo())"
        notify:
          url: "https://hooks.example.com/a"
        """
    }

    private func preview() throws -> SharedConfigPin.TreatAsShared? {
        try SharedConfigPin.previewTreatAsShared(profile: profile, appSupport: appSupport)
    }

    private var storeExists: Bool {
        SharedConfigPin.hasPin(profile: profile, appSupport: appSupport)
    }

    // MARK: - The listing

    func testAWorkspaceThatLooksLocalHasNoPinAndTheListingWritesNothing() throws {
        try write(try proConfig())
        XCTAssertTrue(SharedConfigPin.check(profile: profile, appSupport: appSupport).isLocal)
        let shown = try XCTUnwrap(preview())
        XCTAssertEqual(shown.held.map(\.key), [.brandingLogoPath])
        XCTAssertEqual(shown.review.map(\.key), [.notifyDetail, .notifyURL])
        XCTAssertFalse(storeExists, "listing what would be held saves nothing")
    }

    func testAWorkspaceWithNothingToHoldStillListsAnEmptyAnswer() throws {
        try write("")
        let shown = try XCTUnwrap(preview())
        XCTAssertTrue(shown.held.isEmpty)
        XCTAssertTrue(shown.review.isEmpty)
    }

    // MARK: - The save

    func testSavingPinsTheWorkspaceHoldsTheLogoAndConfirmsNothing() throws {
        try write(try proConfig())
        let before = try Data(contentsOf: configURL)
        try SharedConfigPin.treatAsShared(
            profile: profile, shown: try XCTUnwrap(preview()), appSupport: appSupport)
        XCTAssertTrue(storeExists)
        let after = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertFalse(after.isLocal, "the pin applies from now on")
        XCTAssertEqual(after.drifts.map(\.key), [.brandingLogoPath], "held, not confirmed")
        XCTAssertEqual(after.pinned?.unconfirmed, [Key.brandingLogoPath.rawValue])
        XCTAssertEqual(after.review.map(\.key), [.notifyDetail, .notifyURL])
        XCTAssertEqual(try Data(contentsOf: configURL), before, "config.yaml is not written")
        let config = try ConfigLoader.load(from: configURL)
        XCTAssertNil(ReportLogo.load(from: config, profile: profile, warn: { _ in }),
                     "a held logo path reads as no logo")
    }

    func testAValueChangedBetweenShowingAndSavingIsRefusedAndNothingIsSaved() throws {
        try write(try proConfig())
        let shown = try XCTUnwrap(preview())
        try write(try proConfig().replacingOccurrences(
            of: "hooks.example.com/a", with: "hooks.example.com/other"))
        XCTAssertThrowsError(try SharedConfigPin.treatAsShared(
            profile: profile, shown: shown, appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown)
        }
        XCTAssertFalse(storeExists)
    }

    func testAValueTheListsDoNotShowChangedBetweenShowingAndSavingIsRefusedToo() throws {
        try write("output:\n  file_prefix: \"team\"\n")
        let shown = try XCTUnwrap(preview())
        XCTAssertTrue(shown.held.isEmpty && shown.review.isEmpty, "nothing listed for this key")
        try write("output:\n  file_prefix: \"other\"\n")
        XCTAssertThrowsError(try SharedConfigPin.treatAsShared(
            profile: profile, shown: shown, appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown)
        }
        XCTAssertFalse(storeExists)
    }

    func testAWorkspaceThisMacAlreadyPinsHasNothingToTreat() throws {
        try write("shared_workspace:\n  enabled: true\n")
        _ = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertTrue(storeExists)
        XCTAssertNil(try preview())
        XCTAssertThrowsError(try SharedConfigPin.treatAsShared(
            profile: profile, shown: .init(held: [], review: []), appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .alreadyPinned)
        }
    }

    func testAConfigThatCannotBeReadIsRefusedWithItsReasonAndNothingIsSaved() throws {
        XCTAssertThrowsError(try preview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .configUnreadable)
        }
        try fileManager.createSymbolicLink(at: configURL, withDestinationURL: away)
        XCTAssertThrowsError(try preview())
        XCTAssertFalse(storeExists)
    }

    // MARK: - The Config Doctor rows

    private func rows() -> [DoctorRow] {
        ConfigDoctorService.sharedConfigRows(profile: profile, appSupport: appSupport)
    }

    func testALocalWorkspaceGetsOnePassRowThatListsWhatItWouldHoldAndCarriesTheAction() throws {
        try write(try proConfig())
        let row = try XCTUnwrap(rows().first { $0.id == "shared_config.treat_as_shared" })
        XCTAssertEqual(row.severity, .pass, "a pass row stays out of check --json and the warn count")
        XCTAssertTrue(row.detail.contains(Key.brandingLogoPath.rawValue))
        XCTAssertTrue(row.detail.contains(Key.notifyURL.rawValue))
        XCTAssertFalse(row.detail.contains("hooks.example.com/a"), "the webhook is never shown")
        guard case .treatAsShared(let named, let shown)? = row.action else {
            return XCTFail("no action")
        }
        XCTAssertEqual(named, profile, "the action names the workspace the row was built for")
        XCTAssertEqual(shown.held.map(\.key), [.brandingLogoPath])
        XCTAssertFalse(storeExists, "showing the row saves nothing")
    }

    func testAConfigThatCannotBeReadGetsNoTreatRow() {
        XCTAssertNil(rows().first { $0.id == "shared_config.treat_as_shared" })
    }

    func testAfterSavingTheRowSaysItStaysPinnedOnThisMac() throws {
        try write(try proConfig())
        try SharedConfigPin.treatAsShared(
            profile: profile, shown: try XCTUnwrap(preview()), appSupport: appSupport)
        let after = rows()
        XCTAssertNil(after.first { $0.id == "shared_config.treat_as_shared" })
        let row = try XCTUnwrap(after.first { $0.id == "shared_config.pinned_here" })
        XCTAssertEqual(row.severity, .pass)
        XCTAssertTrue(row.detail.contains("stays pinned on this Mac"))
        XCTAssertNotNil(after.first { $0.id == "shared_config.drift" }, "the held logo still waits")
    }

    func testAWorkspaceThatSaysItIsSharedHasNeitherRow() throws {
        try write("shared_workspace:\n  enabled: true\n")
        let all = rows()
        XCTAssertNil(all.first { $0.id == "shared_config.treat_as_shared" })
        XCTAssertNil(all.first { $0.id == "shared_config.pinned_here" })
    }

    // MARK: - The CLI command

    func testTheCommandListsWithoutApplyAndSavesWithIt() throws {
        try write(try proConfig())
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: false, appSupport: appSupport), 0)
        XCTAssertFalse(storeExists)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 0)
        XCTAssertTrue(storeExists)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 0,
                       "already pinned is not an error")
    }

    func testTheCommandSaysAPinItCannotReadIsNotAlreadyPinned() throws {
        try write(try proConfig())
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try fileManager.createDirectory(
            at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a pin".utf8).write(to: store)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 1)
        XCTAssertEqual(try Data(contentsOf: store), Data("not a pin".utf8), "left as it was")
    }

    /// A pin that reads is "already pinned" whatever state config.yaml is in; only a pin file that
    /// cannot be read is the pin's fault.
    func testTheCommandDoesNotBlameThePinForAConfigThatCannotBeRead() throws {
        try write(try proConfig())
        try SharedConfigPin.treatAsShared(
            profile: profile, shown: try XCTUnwrap(preview()), appSupport: appSupport)
        try fileManager.removeItem(at: configURL)
        try fileManager.createSymbolicLink(at: configURL, withDestinationURL: away)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 0,
                       "already pinned, as the stored pin says")
        XCTAssertTrue(storeExists)
    }

    func testTheCommandRefusesAConfigThatCannotBeReadAndSavesNothing() {
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 1)
        XCTAssertFalse(storeExists)
    }

    // MARK: - One test per product where the config shape differs

    func testAJamfSchoolWorkspaceListsItsWebhook() throws {
        try write("""
        profiles:
          jamf_school: \(profile)
        notify:
          url: "https://hooks.example.com/a"
        """)
        let shown = try XCTUnwrap(preview())
        XCTAssertTrue(shown.held.isEmpty)
        XCTAssertEqual(shown.review.map(\.key), [.notifyDetail, .notifyURL])
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown, appSupport: appSupport)
        XCTAssertTrue(storeExists)
    }

    func testAProtectOnlyWorkspaceHoldsItsLoginAndListsItsWebhook() throws {
        try write("""
        profiles:
          protect: \(profile)
        notify:
          url: "https://hooks.example.com/a"
        """)
        let shown = try XCTUnwrap(preview())
        XCTAssertEqual(shown.held.map(\.key), [.protectProfile])
        XCTAssertEqual(shown.review.map(\.key), [.notifyDetail, .notifyURL])
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown, appSupport: appSupport)
        XCTAssertEqual(
            SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts.map(\.key),
            [.protectProfile])
    }
}
