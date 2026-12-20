import XCTest
@testable import JamfReports

/// What a shared workspace's first sight on this Mac does with the values already in its
/// config.yaml: which wait for a Confirm, which are listed for one acknowledgement, and who
/// caused the first sight.
final class SharedConfigFirstSightTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "firstsight"
    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!
    /// A folder under home, outside the workspace and not a reserved one (the temp folder is).
    private var away: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-first-\(UUID().uuidString.prefix(8))", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        away = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
            "jrc-first-away-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: away, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
        try? fileManager.removeItem(at: away)
    }

    private func write(_ yaml: String) throws {
        try yaml.write(to: workspace.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    private func check(persist: Bool = true) -> SharedConfigPin.Check {
        SharedConfigPin.check(profile: profile, appSupport: appSupport, persist: persist)
    }

    private func confirmAll() throws {
        try SharedConfigPin.confirm(
            profile: profile, drifts: check().drifts, appSupport: appSupport)
    }

    // MARK: - branding.logo_path

    private func logoConfig(_ typed: String) throws {
        try write("""
        shared_workspace:
          enabled: true
        branding:
          logo_path: "\(typed)"
        """)
    }

    private func loadedLogo() throws -> Data? {
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        return ReportLogo.load(from: config, profile: profile, warn: { _ in })
    }

    func testAnAbsoluteLogoOutsideTheWorkspaceWaitsForAConfirmAtFirstSight() throws {
        let png = away.appendingPathComponent("logo.png")
        try pngBytes.write(to: png)
        try logoConfig(png.path)
        let first = check()
        XCTAssertEqual(first.drifts.map(\.key), [.brandingLogoPath])
        XCTAssertEqual(first.pinned?.unconfirmed, [SharedConfigPin.Key.brandingLogoPath.rawValue])
        XCTAssertNil(try loadedLogo(), "a held logo path reads as no logo")
        try confirmAll()
        XCTAssertEqual(try loadedLogo(), pngBytes)
    }

    func testALogoInsideTheWorkspaceIsNotHeldAtFirstSight() throws {
        try pngBytes.write(to: workspace.appendingPathComponent("logo.png"))
        for typed in ["logo.png", workspace.appendingPathComponent("logo.png").path] {
            try? fileManager.removeItem(
                at: SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport)!)
            try logoConfig(typed)
            XCTAssertTrue(check().drifts.isEmpty, typed)
            XCTAssertEqual(try loadedLogo(), pngBytes, typed)
        }
    }

    // MARK: - The first-sight review

    private typealias Key = SharedConfigPin.Key

    /// Everything the review lists, each set to something other than its default.
    private func writeInherited(
        webhook: String = "https://hooks.example.com/a", detail: String = "minimal",
        heartbeat: Bool = true, protect: String = "protect-a", logo: String = "logo.png"
    ) throws {
        try write("""
        shared_workspace:
          enabled: true
        notify:
          enabled: true
          url: "\(webhook)"
          detail: \(detail)
          heartbeat: \(heartbeat)
        protect:
          enabled: true
          profile: "\(protect)"
        branding:
          logo_path: "\(logo)"
        """)
    }

    private let allReviewed: [Key] = [
        .protectProfile, .notifyDetail, .notifyURL, .notifyHeartbeat, .brandingLogoPath,
    ]

    private func storedPin() throws -> SharedConfigPin {
        try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    private func acknowledge(_ entries: [SharedConfigPin.ReviewEntry]) throws {
        try SharedConfigPin.acknowledgeFirstSightReview(
            profile: profile, shown: entries, appSupport: appSupport)
    }

    func testAFirstSightListsWhatItInheritedAndKeepsItWorking() throws {
        try writeInherited()
        let first = check()
        XCTAssertEqual(first.review.map(\.key), allReviewed)
        XCTAssertEqual(first.pinned?.firstSightReview, allReviewed.map(\.rawValue))
        XCTAssertTrue(first.drifts.isEmpty, "nothing in the list is held")
        let notify = SharedConfigPin.effectiveNotify(
            NotifyConfig(enabled: true, url: "https://hooks.example.com/a", detail: "minimal",
                         heartbeat: true), profile: profile, appSupport: appSupport)
        XCTAssertEqual(notify?.heartbeat, true, "the webhook is used before the review")
        XCTAssertTrue(SharedConfigPin.protectAllowed(
            profile: profile, name: "protect-a", appSupport: appSupport))
    }

    func testTheListShowsTheWebhookAsItsHostNeverTheFullURL() throws {
        try writeInherited(webhook: "https://hooks.example.com/services/T0/B0/secrettoken")
        let shown = try XCTUnwrap(check().review.first { $0.key == .notifyURL })
        XCTAssertTrue(shown.current.hasPrefix("hooks.example.com"), shown.current)
        XCTAssertFalse(shown.current.contains("secrettoken"), shown.current)
    }

    func testAcknowledgingClearsTheListAndSurvivesAReload() throws {
        try writeInherited()
        let shown = check().review
        try acknowledge(shown)
        XCTAssertTrue(check().review.isEmpty)
        let reloaded = try storedPin()
        XCTAssertTrue(reloaded.firstSightReview.isEmpty)
        XCTAssertTrue(reloaded.unconfirmed.isEmpty, "the acknowledgement holds nothing")
        XCTAssertEqual(reloaded.notifyDetail, "minimal")
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testAValueChangedBetweenShowAndConfirmIsRefusedAndNothingIsCleared() throws {
        try writeInherited()
        let shown = check().review
        try writeInherited(webhook: "https://hooks.example.com/other")
        XCTAssertThrowsError(try acknowledge(shown)) { error in
            guard case SharedConfigPin.ConfirmError.reviewChanged(let key) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(key, .notifyURL)
        }
        XCTAssertEqual(try storedPin().firstSightReview, allReviewed.map(\.rawValue))
    }

    func testATokenThatIsNotTheValueInForceIsRefusedAndNothingIsCleared() throws {
        try writeInherited()
        var shown = check().review
        let index = try XCTUnwrap(shown.firstIndex { $0.key == .notifyHeartbeat })
        shown[index] = SharedConfigPin.ReviewEntry(
            key: .notifyHeartbeat, current: shown[index].current, currentToken: "false")
        XCTAssertThrowsError(try acknowledge(shown))
        XCTAssertEqual(try storedPin().firstSightReview, allReviewed.map(\.rawValue))
    }

    func testAnEntryWithNoPinToClearIsRefusedAndNeverPinsTheWorkspace() throws {
        try writeInherited()
        let shown = check(persist: false).review
        XCTAssertFalse(shown.isEmpty)
        XCTAssertThrowsError(try acknowledge(shown))
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
    }

    func testDefaultsListNothing() throws {
        try write("""
        shared_workspace:
          enabled: true
        notify:
          enabled: false
          detail: full
          heartbeat: false
        """)
        let first = check()
        XCTAssertTrue(first.review.isEmpty)
        XCTAssertTrue(first.pinned?.firstSightReview.isEmpty == true)
        try write("shared_workspace:\n  enabled: true\n")
        try? fileManager.removeItem(
            at: try XCTUnwrap(SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport)))
        XCTAssertTrue(check().review.isEmpty, "an absent notify block is the defaults")
    }

    func testAProtectLoginNamingTheWorkspaceIsHeldNotListed() throws {
        try writeInherited(protect: profile)
        let first = check()
        XCTAssertEqual(first.drifts.map(\.key), [.protectProfile])
        XCTAssertFalse(first.review.contains { $0.key == .protectProfile })
    }

    func testAHeldKeyCannotBeAcceptedThroughTheReview() throws {
        let png = away.appendingPathComponent("logo.png")
        try writeInherited(logo: png.path)
        let first = check()
        XCTAssertEqual(first.drifts.map(\.key), [.brandingLogoPath])
        XCTAssertFalse(first.review.contains { $0.key == .brandingLogoPath })
        // A pin file that lists the held key all the same still never clears it here.
        var forged = try storedPin()
        forged.firstSightReview.append(Key.brandingLogoPath.rawValue)
        try SharedConfigPin.save(forged, profile: profile, appSupport: appSupport)
        let held = try XCTUnwrap(first.drifts.first)
        let entry = SharedConfigPin.ReviewEntry(
            key: .brandingLogoPath, current: held.current, currentToken: held.currentToken)
        XCTAssertThrowsError(try acknowledge([entry]))
        XCTAssertEqual(try storedPin().unconfirmed, [Key.brandingLogoPath.rawValue])
        XCTAssertEqual(check().drifts.map(\.key), [.brandingLogoPath])
    }

    func testAKeyThatDriftedAfterFirstSightShowsOnlyAsDrift() throws {
        try writeInherited()
        _ = check()
        try writeInherited(heartbeat: false)
        let later = check()
        XCTAssertEqual(later.drifts.map(\.key), [.notifyHeartbeat])
        XCTAssertEqual(later.review.map(\.key), allReviewed.filter { $0 != .notifyHeartbeat })
    }

    func testConfirmingADriftedReviewKeyDoesNotListItAgain() throws {
        try writeInherited()
        _ = check()
        try writeInherited(detail: "full")
        try confirmAll()
        XCTAssertFalse(check().review.contains { $0.key == .notifyDetail })
        XCTAssertFalse(try storedPin().firstSightReview.contains(Key.notifyDetail.rawValue))
    }

    func testASaveOnThisMacClearsOnlyTheEntriesForTheKeysItWrote() throws {
        try writeInherited()
        _ = check()
        SharedConfigPin.confirmWritten(
            [.notifyDetail: "minimal"], profile: profile, appSupport: appSupport)
        XCTAssertEqual(check().review.map(\.key), allReviewed.filter { $0 != .notifyDetail })
    }

    func testAConfigThisMacWroteIsNotListedForReview() throws {
        try writeInherited()
        let url = workspace.appendingPathComponent("config.yaml")
        let text = try String(contentsOf: url, encoding: .utf8)
        SharedConfigPin.confirmWrittenConfig(
            text, at: url, profile: profile, appSupport: appSupport)
        XCTAssertTrue(check().review.isEmpty)
    }

    func testAPinFromAnEarlierBuildAsksNothingAndLosesNothing() throws {
        try writeInherited()
        let first = check()
        // The same pin as an earlier build wrote it: no `firstSightReview` entry at all.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(try storedPin())) as? [String: Any])
        object.removeValue(forKey: "firstSightReview")
        let url = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let later = check()
        XCTAssertTrue(later.review.isEmpty, "a pin from before the review asks nothing")
        XCTAssertTrue(later.drifts.isEmpty)
        XCTAssertEqual(try storedPin().notifyURLHash, first.pinned?.notifyURLHash)
        XCTAssertEqual(try storedPin().notifyDetail, "minimal")
        XCTAssertEqual(try storedPin().protectProfile, "protect-a")
    }

    func testAnUpgradeAdoptingAKeyListsNothingForIt() throws {
        try writeInherited()
        _ = check()
        var stored = try storedPin()
        stored.pinnedKeys.removeAll { $0 == Key.notifyHeartbeat.rawValue }
        stored.firstSightReview.removeAll()
        try SharedConfigPin.save(stored, profile: profile, appSupport: appSupport)
        let later = check()
        XCTAssertTrue(later.review.isEmpty, "a key learned on upgrade never joins the list")
        XCTAssertTrue(try storedPin().firstSightReview.isEmpty)
        XCTAssertTrue(try storedPin().pinnedKeys.contains(Key.notifyHeartbeat.rawValue))
    }

    func testTheReviewFieldSurvivesASaveAndReloadFromDisk() throws {
        try writeInherited()
        _ = check()
        let stored = try storedPin()
        XCTAssertEqual(stored.firstSightReview, allReviewed.map(\.rawValue))
        var edited = stored
        edited.firstSightReview = [Key.notifyURL.rawValue]
        try SharedConfigPin.save(edited, profile: profile, appSupport: appSupport)
        XCTAssertEqual(try storedPin().firstSightReview, [Key.notifyURL.rawValue])
    }

    func testTheKeyCountStaysAtTwentyFour() {
        XCTAssertEqual(Key.allCases.count, 24)
    }

    // MARK: - One test per product where the config shape differs

    func testAJamfSchoolWorkspaceListsItsWebhook() throws {
        try write("""
        shared_workspace:
          enabled: true
        profiles:
          jamf_school: \(profile)
        notify:
          url: "https://hooks.example.com/a"
        """)
        XCTAssertEqual(check().review.map(\.key), [.notifyURL])
    }

    func testAProtectOnlyWorkspaceHoldsItsLoginAndListsItsWebhook() throws {
        try write("""
        shared_workspace:
          enabled: true
        profiles:
          protect: \(profile)
        notify:
          url: "https://hooks.example.com/a"
        """)
        let first = check()
        XCTAssertEqual(first.drifts.map(\.key), [.protectProfile])
        XCTAssertEqual(first.review.map(\.key), [.notifyURL])
    }

    func testAProtectLoginInTheProfilesBlockIsListed() throws {
        try write("""
        shared_workspace:
          enabled: true
        profiles:
          jamf_pro: \(profile)
          protect: other-protect
        """)
        XCTAssertEqual(check().review.map(\.key), [.protectProfile])
    }
}
