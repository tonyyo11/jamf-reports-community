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
        webhook: String = "https://hooks.example.com/a", detail: String = "full",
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
            NotifyConfig(enabled: true, url: "https://hooks.example.com/a", detail: "full",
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
        XCTAssertEqual(reloaded.notifyDetail, "full")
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

    /// `detail` and `heartbeat` say what a webhook receives: with none they send nothing, and the
    /// `minimal` level is the safe one, so neither is worth a person's attention.
    func testDetailAndHeartbeatAreListedOnlyBesideAWebhookAndOnlyWhenTheyShareMore() throws {
        try writeInherited(detail: "minimal", heartbeat: false)
        XCTAssertEqual(check().review.map(\.key), [.protectProfile, .notifyURL, .brandingLogoPath])
        try? fileManager.removeItem(
            at: try XCTUnwrap(SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport)))
        try write("""
        shared_workspace:
          enabled: true
        notify:
          enabled: true
          detail: full
          heartbeat: true
        """)
        XCTAssertTrue(check().review.isEmpty, "no webhook: nothing is sent, nothing to review")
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
        try writeInherited(detail: "minimal")
        try confirmAll()
        XCTAssertFalse(check().review.contains { $0.key == .notifyDetail })
        XCTAssertFalse(try storedPin().firstSightReview.contains(Key.notifyDetail.rawValue))
    }

    func testASaveOnThisMacClearsOnlyTheEntriesForTheKeysItWrote() throws {
        try writeInherited()
        _ = check()
        SharedConfigPin.confirmWritten(
            [.notifyDetail: "full"], profile: profile, appSupport: appSupport)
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
        XCTAssertEqual(try storedPin().notifyDetail, "full")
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

    func testTheKeyCountStaysAtTwentyFive() {
        XCTAssertEqual(Key.allCases.count, 25)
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
        XCTAssertEqual(check().review.map(\.key), [.notifyDetail, .notifyURL],
                       "an absent detail is full, which the webhook receives")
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
        XCTAssertEqual(first.review.map(\.key), [.notifyDetail, .notifyURL])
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

    // MARK: - Who caused the first sight

    private struct Boom: Error {}

    private final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private let inheritedNotify = NotifyConfig(
        enabled: true, url: "https://hooks.example.com/a", detail: "full", heartbeat: true)

    private var webhookInForce: NotifyConfig? {
        SharedConfigPin.effectiveNotify(inheritedNotify, profile: profile, appSupport: appSupport)
    }

    private var protectLoginAllowed: Bool {
        SharedConfigPin.protectAllowed(
            profile: profile, name: "protect-a", appSupport: appSupport)
    }

    /// A first sight inside `origin`, as the run that causes it would write the pin.
    private func firstSight(_ origin: SharedConfigPin.FirstSightOrigin) throws {
        try SharedConfigPin.withFirstSightOrigin(origin) {
            try writeInherited()
            _ = check()
        }
    }

    func testAnUnattendedFirstSightSendsNoCardAndUsesNoBorrowedProtectLogin() throws {
        try firstSight(.unattended)
        XCTAssertNil(webhookInForce, "no card goes out")
        XCTAssertFalse(protectLoginAllowed, "the Protect login is not used")
        let pin = try storedPin()
        XCTAssertEqual(pin.heldAtUnattendedFirstSight,
                       [Key.protectProfile.rawValue, Key.notifyURL.rawValue])
        XCTAssertEqual(Set(pin.unconfirmed), Set(pin.heldAtUnattendedFirstSight))
        XCTAssertEqual(check().review.map(\.key),
                       [.notifyDetail, .notifyHeartbeat, .brandingLogoPath],
                       "held keys show as their held rows, not in the review")
    }

    /// Nothing changed since: the rows of an unattended first sight claim no edit.
    func testTheDoctorsHeldRowOfAFirstSightClaimsNoChange() throws {
        try firstSight(.unattended)
        let row = try XCTUnwrap(
            ConfigDoctorService.sharedConfigRows(profile: profile, appSupport: appSupport)
                .first { $0.id == "shared_config.drift" })
        XCTAssertEqual(row.title, "Shared settings that this Mac has not confirmed")
        XCTAssertTrue(row.hint?.contains("or a run on this Mac saw the key first") == true)
    }

    func testAPersonsFirstSightOfTheSameWorkspaceSendsAndUsesTheLogin() throws {
        try firstSight(.person)
        XCTAssertEqual(webhookInForce?.heartbeat, true)
        XCTAssertTrue(protectLoginAllowed)
        XCTAssertTrue(try storedPin().heldAtUnattendedFirstSight.isEmpty)
    }

    func testTheHeldRowsOfAnUnattendedFirstSightAreConfirmedOnePerKey() throws {
        try firstSight(.unattended)
        let protect = try XCTUnwrap(check().drifts.first { $0.key == .protectProfile })
        try SharedConfigPin.confirm(profile: profile, drifts: [protect], appSupport: appSupport)
        XCTAssertTrue(protectLoginAllowed)
        XCTAssertNil(webhookInForce, "the webhook still waits for its own Confirm")
        XCTAssertEqual(try storedPin().heldAtUnattendedFirstSight, [Key.notifyURL.rawValue])
        try confirmAll()
        XCTAssertNotNil(webhookInForce)
        XCTAssertTrue(try storedPin().heldAtUnattendedFirstSight.isEmpty)
    }

    func testAnUnattendedFirstSightStillRunsTheMdmCollect() async throws {
        try firstSight(.unattended)
        let calls = LineBox(), lines = LineBox()
        try await collect(calls: calls, lines: lines)
        XCTAssertEqual(calls.all, ["pro"], "the Jamf login is this Mac's own: the run collects")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("[skip] protect:") }, "\(lines.all)")
    }

    func testAPersonsFirstSightRunsTheProtectAddOnToo() async throws {
        try firstSight(.person)
        let calls = LineBox()
        try await collect(calls: calls, lines: LineBox())
        XCTAssertEqual(calls.all, ["pro", "protect protect-a"])
    }

    private func collect(calls: LineBox, lines: LineBox) async throws {
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: profile), config: config, now: .testNoon,
            proCollect: { _, _, _, _, _, _, _ in calls.add("pro"); return .collected },
            schoolCollect: { _, _, _, _, _, _, _ in calls.add("school") },
            protectCollect: { name, _, _, _ in calls.add("protect \(name)"); return [] },
            resolved: { _ in nil },
            gate: { _, _, _, _, _, _ in .proceed(holdsClaim: false, coordinating: false) },
            onLine: { lines.add($0.text) })
    }

    func testAnUnattendedFirstSightOfASchoolWorkspaceHoldsItsWebhook() throws {
        try SharedConfigPin.withFirstSightOrigin(.unattended) {
            try write("""
            shared_workspace:
              enabled: true
            profiles:
              jamf_school: \(profile)
            notify:
              url: "https://hooks.example.com/a"
            """)
            _ = check()
        }
        XCTAssertNil(webhookInForce)
        XCTAssertEqual(try storedPin().heldAtUnattendedFirstSight, [Key.notifyURL.rawValue])
    }

    func testAnUnattendedProtectOnlyFirstSightHoldsTheWebhookAndKeepsOneReason() throws {
        try SharedConfigPin.withFirstSightOrigin(.unattended) {
            try write("""
            shared_workspace:
              enabled: true
            profiles:
              protect: \(profile)
            notify:
              url: "https://hooks.example.com/a"
            """)
            _ = check()
        }
        XCTAssertNil(webhookInForce)
        let pin = try storedPin()
        XCTAssertEqual(pin.heldAtUnattendedFirstSight, [Key.notifyURL.rawValue],
                       "a login naming the workspace is already held, for another reason")
        XCTAssertEqual(Set(pin.unconfirmed), [Key.notifyURL.rawValue, Key.protectProfile.rawValue])
    }

    func testAnUnattendedFirstSightWithNothingToHoldRecordsNoReason() throws {
        try SharedConfigPin.withFirstSightOrigin(.unattended) {
            try write("shared_workspace:\n  enabled: true\n")
            _ = check()
        }
        XCTAssertTrue(try storedPin().heldAtUnattendedFirstSight.isEmpty)
        XCTAssertTrue(try storedPin().unconfirmed.isEmpty)
    }

    func testAnUpgradeAdoptingTheWebhookHoldsNothingWhateverTheOrigin() throws {
        try firstSight(.person)
        var stored = try storedPin()
        stored.pinnedKeys.removeAll {
            $0 == Key.notifyURL.rawValue || $0 == Key.protectProfile.rawValue
        }
        try SharedConfigPin.save(stored, profile: profile, appSupport: appSupport)
        try SharedConfigPin.withFirstSightOrigin(.unattended) { _ = check() }
        XCTAssertNotNil(webhookInForce)
        XCTAssertTrue(protectLoginAllowed)
        XCTAssertTrue(try storedPin().heldAtUnattendedFirstSight.isEmpty)
    }

    func testThePathOverridesJudgementAgreesWithThePinATickWrites() throws {
        let png = away.appendingPathComponent("logo.png")
        try SharedConfigPin.withFirstSightOrigin(.unattended) {
            try writeInherited(logo: png.path)
            let judged = check(persist: false)
            XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
            let written = check()
            XCTAssertEqual(judged.drifts.map(\.key), written.drifts.map(\.key))
            XCTAssertEqual(
                judged.drifts.map(\.key), [.protectProfile, .notifyURL, .brandingLogoPath])
            XCTAssertEqual(judged.pinned, written.pinned)
        }
    }

    func testTheOriginHelperPutsTheOriginBackAfterAThrowAndAfterNesting() async throws {
        XCTAssertEqual(SharedConfigPin.firstSightOrigin, .person)
        XCTAssertThrowsError(try SharedConfigPin.withFirstSightOrigin(.unattended) {
            XCTAssertEqual(SharedConfigPin.firstSightOrigin, .unattended)
            throw Boom()
        })
        XCTAssertEqual(SharedConfigPin.firstSightOrigin, .person)
        SharedConfigPin.withFirstSightOrigin(.unattended) {
            SharedConfigPin.withFirstSightOrigin(.person) {}
            XCTAssertEqual(SharedConfigPin.firstSightOrigin, .unattended)
        }
        do {
            try await SharedConfigPin.withFirstSightOrigin(.unattended) {
                await Task.yield()
                throw Boom()
            }
        } catch {}
        XCTAssertEqual(SharedConfigPin.firstSightOrigin, .person)
    }

    func testTheUnattendedReasonSurvivesASaveAndReloadFromDisk() throws {
        try firstSight(.unattended)
        let stored = try storedPin()
        XCTAssertEqual(stored.heldAtUnattendedFirstSight,
                       [Key.protectProfile.rawValue, Key.notifyURL.rawValue])
        var edited = stored
        edited.heldAtUnattendedFirstSight = [Key.notifyURL.rawValue]
        try SharedConfigPin.save(edited, profile: profile, appSupport: appSupport)
        XCTAssertEqual(try storedPin().heldAtUnattendedFirstSight, [Key.notifyURL.rawValue])
    }

    func testAPinFromAnEarlierBuildRecordsNoUnattendedReason() throws {
        try firstSight(.person)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(try storedPin())) as? [String: Any])
        object.removeValue(forKey: "heldAtUnattendedFirstSight")
        let url = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        XCTAssertTrue(try storedPin().heldAtUnattendedFirstSight.isEmpty)
        XCTAssertTrue(check().drifts.isEmpty)
    }

    // MARK: - A first sight nobody on this Mac chose

    private func writePeerWorkspace(_ name: String) throws {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        shared_workspace:
          enabled: true
        profiles:
          jamf_pro: \(name)
          protect: peer-protect
        notify:
          enabled: true
          url: "https://hooks.example.com/peer"
        """.write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    /// Config Doctor judges the slots of every other workspace to find a tenant two of them
    /// share. That read must not write the other workspace's first pin: written by a person's
    /// Doctor run it would be a person's first sight, and no later scheduled run would hold the
    /// webhook or the Protect login.
    func testADoctorRunInOneWorkspaceWritesNoFirstPinForAnother() throws {
        try write("profiles:\n  jamf_pro: \(profile)\n  protect: shared-protect\n")
        try writePeerWorkspace("peerws")
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))

        _ = ConfigDoctorService.profileSharedRows(profile: profile, config: config)

        XCTAssertNil(SharedConfigPin.load(profile: "peerws", appSupport: appSupport),
                     "a workspace nobody on this Mac opened has no pin")
        SharedConfigPin.withFirstSightOrigin(.unattended) {
            _ = SharedConfigPin.check(profile: "peerws", appSupport: appSupport)
        }
        let pin = SharedConfigPin.load(profile: "peerws", appSupport: appSupport)
        XCTAssertEqual(pin?.heldAtUnattendedFirstSight,
                       [Key.protectProfile.rawValue, Key.notifyURL.rawValue],
                       "the scheduled run that sees it first is the first sight")
    }

    /// The same read through `ProfileService.isProtectOnlyWorkspace`, which a profile listing
    /// runs for a Protect login that names a workspace folder.
    func testListingAProtectOnlyWorkspaceWritesNoFirstPin() throws {
        let folder = root.appendingPathComponent("peer-protect", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        shared_workspace:
          enabled: true
        profiles:
          protect: peer-protect
        notify:
          enabled: true
          url: "https://hooks.example.com/peer"
        """.write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)

        _ = ProfileService.isProtectOnlyWorkspace(
            "peer-protect", root: root, appSupport: appSupport)

        XCTAssertNil(SharedConfigPin.load(profile: "peer-protect", appSupport: appSupport))
    }

    /// The app's own daily catch-up collects every runnable workspace on launch or focus,
    /// whether or not anyone opened it. A teammate's folder named after one of this Mac's logins
    /// is then first seen by the app, not by a person, so it is an unattended first sight: the
    /// pin exists, with the webhook and the Protect login held, before the collect reads it.
    func testACatchUpCollectOfAWorkspaceNobodyOpenedPinsItAsUnattended() async throws {
        try writeInherited()
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        let seen = PinSeen()
        let appSupport = self.appSupport!
        let refused = await WorkspaceStore.catchUpOne(profile) { name, _ in
            seen.set(SharedConfigPin.load(profile: name, appSupport: appSupport))
        }
        XCTAssertFalse(refused)
        let pin = try XCTUnwrap(seen.value, "the pin is written before the collect runs")
        XCTAssertEqual(pin.heldAtUnattendedFirstSight,
                       [Key.protectProfile.rawValue, Key.notifyURL.rawValue])
    }

    /// The hold the catch-up writes is the only thing between a teammate's webhook and Protect
    /// login and the collect that reads them: the collect runs in the app, whose first sights
    /// are a person's, so a first pin that could not be saved leaves it nothing to hold. The
    /// workspace waits for a pass that can save the pin, and that pass still holds the values.
    func testACatchUpCollectStandsDownWhenItsFirstPinCannotBeSaved() async throws {
        try writeInherited()
        let locked = try lockedSupportFolder()
        let ran = CollectRan()
        let refused = await WorkspaceStore.catchUpOne(profile, appSupport: locked) { _, _ in
            ran.mark()
        }
        XCTAssertFalse(refused, "a pin that cannot be saved is not a stand-down of the whole sweep")
        XCTAssertFalse(ran.value, "the collect must not read values nothing holds")

        _ = await WorkspaceStore.catchUpOne(profile) { _, _ in ran.mark() }
        XCTAssertTrue(ran.value, "once the pin can be saved the collect runs")
        XCTAssertEqual(try storedPin().heldAtUnattendedFirstSight,
                       [Key.protectProfile.rawValue, Key.notifyURL.rawValue])
    }

    /// A folder this Mac cannot write, in place of `appSupport`, which `AppSupport.directory()`
    /// sets back to writable. Skips where the folder stays writable (running as root).
    private func lockedSupportFolder() throws -> URL {
        let locked = root.appendingPathComponent(".locked", isDirectory: true)
        try fileManager.createDirectory(at: locked, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: locked.path)
        }
        try XCTSkipIf(fileManager.isWritableFile(atPath: locked.path),
                      "the folder is writable (running as root?)")
        return locked
    }

    private func september8(hour: Int) throws -> Date {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 9; parts.day = 8; parts.hour = hour
        return try XCTUnwrap(Calendar(identifier: .gregorian).date(from: parts))
    }

    /// The open workspace is a person's: it is collected with an unsaved pin, as before.
    func testTheOpenWorkspaceIsCollectedEvenWhenItsPinCannotBeSaved() async throws {
        try writeInherited()
        let locked = try lockedSupportFolder()
        let ran = CollectRan()
        _ = await WorkspaceStore.catchUpOne(
            profile, openProfile: profile, appSupport: locked
        ) { _, _ in ran.mark() }
        XCTAssertTrue(ran.value)
        XCTAssertTrue(RunHistoryService.list(profile: profile).isEmpty, "nothing was skipped")
    }

    /// The skip's record is a Background refresh run like the others, so it counts toward the
    /// ten kept: the oldest go, not the new one.
    func testASkippedCatchUpRecordIsKeptWithinTheBackgroundRefreshLimit() async throws {
        try writeInherited()
        let locked = try lockedSupportFolder()
        for index in 0..<(WorkspaceStore.keptAppRefreshRuns + 2) {
            let seed = try XCTUnwrap(ScheduledRunRecorder(
                workspace: workspace, label: WorkspaceStore.appRefreshRunLabel,
                now: try september8(hour: 0).addingTimeInterval(Double(index - 20) * 86_400)))
            seed.record("seeded")
            seed.finish(outcome: .ok, exitCode: 0)
        }
        _ = await WorkspaceStore.catchUpOne(
            profile, appSupport: locked, now: try september8(hour: 10)
        ) { _, _ in }
        let runs = RunHistoryService.list(profile: profile)
        XCTAssertEqual(runs.count, WorkspaceStore.keptAppRefreshRuns)
        XCTAssertEqual(runs.filter { $0.status == .fail }.count, 1, "the new record survives")
    }

    /// A skipped catch-up is not silent: Run History shows one failed "Background refresh"
    /// record a day per workspace, in fixed words (the log lives in the workspace folder, which
    /// can be shared storage, so no path of this Mac's goes into it).
    func testASkippedCatchUpLeavesOneRunHistoryRecordADay() async throws {
        try writeInherited()
        let locked = try lockedSupportFolder()
        let morning = try september8(hour: 10)
        let ran = CollectRan()

        for hour in 0..<3 {
            _ = await WorkspaceStore.catchUpOne(
                profile, appSupport: locked, now: morning.addingTimeInterval(Double(hour) * 3600)
            ) { _, _ in ran.mark() }
        }
        XCTAssertFalse(ran.value)
        let runs = RunHistoryService.list(profile: profile)
        XCTAssertEqual(runs.count, 1, "three passes in one day leave one record")
        let run = try XCTUnwrap(runs.first)
        XCTAssertEqual(run.name, "Background refresh")
        XCTAssertEqual(run.status, .fail)
        let text = RunHistoryService.loadLog(run.logURL).map(\.text).joined(separator: "\n")
        XCTAssertTrue(text.contains("could not save its first look"), text)
        // The write error names the folder and the pin file; neither is in the record.
        XCTAssertFalse(text.contains(".locked"), text)
        XCTAssertFalse(text.contains("shared-config-pin"), text)
        // The day stamp is this Mac's: nothing in the workspace a peer could plant or share.
        let automation = workspace.appendingPathComponent("automation").path
        XCTAssertFalse(
            ((try? fileManager.contentsOfDirectory(atPath: automation)) ?? [])
                .contains { $0.contains("catch-up-first-pin") })

        _ = await WorkspaceStore.catchUpOne(
            profile, appSupport: locked, now: morning.addingTimeInterval(86_400)
        ) { _, _ in ran.mark() }
        XCTAssertEqual(RunHistoryService.list(profile: profile).count, 2, "the next day adds one")
    }

    /// The answer for each state `check` leaves behind. A config.yaml that cannot be read yet (a
    /// first sync has not delivered it) has no first pin written, and the file can land before
    /// the collect's own check, which would write a person's: so that is not ready either.
    func testTheAutomaticRunPinIsReadyOnlyWhenAPinHoldsOrNoneApplies() throws {
        typealias Outcome = SharedConfigPin.AutomaticRunPin
        let local = SharedConfigPin.Check(
            workspace: workspace, pinned: nil, drifts: [], isLocal: true)
        XCTAssertEqual(SharedConfigPin.automaticRunPin(after: local, stored: .absent), .ready)

        let loadError = ConfigLoader.LoadError.fileNotFound(
            workspace.appendingPathComponent("config.yaml"))
        let reason = ConfigLoader.unreadableText(for: loadError)
        let missing = SharedConfigPin.Check(
            workspace: workspace, pinned: nil, drifts: [], unreadableConfig: loadError)
        XCTAssertEqual(
            SharedConfigPin.automaticRunPin(after: missing, stored: .absent),
            Outcome.notHeld(.configUnreadable(reason: reason)))
        XCTAssertEqual(Outcome.NotHeld.configUnreadable(reason: reason).summary, reason)
        XCTAssertFalse(reason.contains(workspace.path), "the reason names no path")
        let write = Outcome.NotHeld.couldNotSave(detail: "disk write failed at /some/folder")
        XCTAssertFalse(write.summary.contains("/some/folder"), "the summary carries no write error")
        XCTAssertEqual(write.detail, "disk write failed at /some/folder")
        XCTAssertEqual(
            SharedConfigPin.automaticRunPin(after: missing, stored: .unreadable), .ready,
            "a pin file nobody can read fails the collect's own check closed")

        try writeInherited()
        let first = check()
        let pin = try XCTUnwrap(first.pinned)
        XCTAssertEqual(SharedConfigPin.automaticRunPin(after: first, stored: .pin(pin)), .ready)
        var unsaved = first
        unsaved.notes = ["[warn] shared config could not be pinned on this Mac: x"]
        XCTAssertEqual(
            SharedConfigPin.automaticRunPin(after: unsaved, stored: .absent),
            Outcome.notHeld(.couldNotSave(
                detail: "[warn] shared config could not be pinned on this Mac: x")))
    }

    /// A workspace a person already opened has a pin: the catch-up leaves it alone.
    func testACatchUpCollectLeavesAnExistingPinAlone() async throws {
        try writeInherited()
        _ = check()
        let before = try storedPin()
        _ = await WorkspaceStore.catchUpOne(profile) { _, _ in }
        XCTAssertEqual(try storedPin(), before)
        XCTAssertTrue(before.heldAtUnattendedFirstSight.isEmpty)
    }

    /// The Settings screen asks every listed login whether `pro auth token` applies. For a
    /// Protect-only shaped workspace that is a look, not a first sight.
    func testTheAuthProbeForAProtectOnlyShapeWritesNoFirstPin() throws {
        try write("""
        shared_workspace:
          enabled: true
        profiles:
          protect: \(profile)
        notify:
          enabled: true
          url: "https://hooks.example.com/a"
        """)
        _ = ProfileAuthMethod.skipsProAuthProbe(profile: profile, configFile: nil)
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    private final class CollectRan: @unchecked Sendable {
        private let lock = NSLock()
        private var ran = false
        func mark() { lock.lock(); ran = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return ran }
    }

    private final class PinSeen: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: SharedConfigPin?
        func set(_ pin: SharedConfigPin?) { lock.lock(); stored = pin; lock.unlock() }
        var value: SharedConfigPin? { lock.lock(); defer { lock.unlock() }; return stored }
    }

    // MARK: - The run's one line

    private func runCheckpoints(times: Int = 2) async -> [String] {
        let box = LineBox()
        await SharedConfigPin.announcingOnce {
            for _ in 0..<times {
                SharedConfigPin.checkpoint(
                    profile: profile, appSupport: appSupport, onLine: { box.add($0.text) })
            }
        }
        return box.all
    }

    func testAnUnattendedHoldPrintsOneWarnPerRunNamingTheWorkspace() async throws {
        try SharedConfigPin.withFirstSightOrigin(.unattended) {
            try writeInherited()
        }
        let lines = try await SharedConfigPin.withFirstSightOrigin(.unattended) {
            await runCheckpoints()
        }
        let held = lines.filter { $0.contains("unattended") }
        XCTAssertEqual(held.count, 1, "\(lines)")
        let line = try XCTUnwrap(held.first, "\(lines)")
        XCTAssertTrue(line.hasPrefix("[warn]"), line)
        XCTAssertTrue(line.contains(profile), line)
        XCTAssertTrue(line.contains("the webhook"), line)
        XCTAssertTrue(line.contains("the Protect login"), line)
        XCTAssertTrue(line.contains("Config Doctor"), line)
        XCTAssertFalse(lines.contains { $0.contains("shared config changed notify.url") },
                       "no second line for the same key: \(lines)")
        XCTAssertFalse(lines.contains { $0.contains("shared config changed protect.profile") },
                       "\(lines)")
    }

    func testAPersonsFirstSightPrintsNoUnattendedLine() async throws {
        try writeInherited()
        let lines = await runCheckpoints()
        XCTAssertTrue(lines.isEmpty, "\(lines)")
    }

    func testAKeyConfirmedOnThisMacLeavesTheUnattendedLine() async throws {
        try firstSight(.unattended)
        let protect = try XCTUnwrap(check().drifts.first { $0.key == .protectProfile })
        try SharedConfigPin.confirm(profile: profile, drifts: [protect], appSupport: appSupport)
        let lines = await runCheckpoints()
        let held = lines.filter { $0.contains("unattended") }
        XCTAssertEqual(held.count, 1, "\(lines)")
        let line = try XCTUnwrap(held.first, "\(lines)")
        XCTAssertTrue(line.contains("the webhook"), line)
        XCTAssertFalse(line.contains("Protect"), line)
    }

    // MARK: - The process entry

    func testOnlyTheScheduledEntriesAreUnattended() {
        let unattended = [
            ["jamf-reports", "--tick"],
            ["jamf-reports", "--tick", "--now", "nightly"],
            ["jamf-reports", "--scheduled-run", "--profile", "p"],
        ]
        for arguments in unattended {
            XCTAssertEqual(
                SharedConfigPin.firstSightOrigin(forArguments: arguments), .unattended,
                "\(arguments)")
        }
        let person: [[String]] = [
            [], ["jamf-reports"], ["jamf-reports", "-psn_0_4242"],
            ["jamf-reports", "report", "--profile", "p"],
            ["jamf-reports", "schedules", "list"], ["jamf-reports", "--profile", "--tick"],
            ["jamf-reports", "tick"], ["jamf-reports", "--ticker"],
        ]
        for arguments in person {
            XCTAssertEqual(
                SharedConfigPin.firstSightOrigin(forArguments: arguments), .person,
                "\(arguments)")
        }
    }

    func testTheEntryTurnsTheProcessUnattendedAndNothingTurnsItBack() {
        SharedConfigPin.withFirstSightOrigin(.person) {
            SharedConfigPin.adoptProcessFirstSightOrigin(arguments: ["jamf-reports", "report"])
            XCTAssertEqual(SharedConfigPin.firstSightOrigin, .person)
            SharedConfigPin.adoptProcessFirstSightOrigin(arguments: ["jamf-reports", "--tick"])
            XCTAssertEqual(SharedConfigPin.firstSightOrigin, .unattended)
            SharedConfigPin.adoptProcessFirstSightOrigin(arguments: ["jamf-reports", "report"])
            XCTAssertEqual(SharedConfigPin.firstSightOrigin, .unattended)
        }
        XCTAssertEqual(SharedConfigPin.firstSightOrigin, .person, "the helper puts it back")
    }

    /// The entry itself ends in `exit`, so a test cannot run it: this reads its source. The call
    /// sits above every entry branch, and the entry is the only caller.
    func testTheProcessEntryAdoptsTheOriginAboveItsFirstBranchAndNothingElseDoes() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let entry = try String(
            contentsOf: sources.appendingPathComponent("App/HeadlessRun.swift"), encoding: .utf8)
        let adopt = try XCTUnwrap(entry.range(
            of: "SharedConfigPin.adoptProcessFirstSightOrigin(arguments: cliArgs)"))
        let firstBranch = try XCTUnwrap(entry.range(of: #"cliArgs[1] == "--tick""#))
        XCTAssertLessThan(adopt.lowerBound, firstBranch.lowerBound)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil))
        var callers = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            callers += text.components(separatedBy: "adoptProcessFirstSightOrigin(").count - 1
        }
        XCTAssertEqual(callers, 2, "the definition and the one call in the process entry")
    }

    // MARK: - Config Doctor

    private static let reviewRowID = "shared_config.first_sight_review"

    private func doctorRows() -> [DoctorRow] {
        ConfigDoctorService.sharedConfigRows(profile: profile, appSupport: appSupport)
    }

    private func reviewRow() -> DoctorRow? { doctorRows().first { $0.id == Self.reviewRowID } }

    func testTheDoctorShowsTheReviewAsOneSuggestRowWithOneConfirm() throws {
        try writeInherited()
        _ = check()
        XCTAssertEqual(doctorRows().map(\.id), [Self.reviewRowID], "no drift row: nothing is held")
        let row = try XCTUnwrap(reviewRow())
        XCTAssertEqual(row.severity, .suggest, "the values work, so the row is not a warning")
        XCTAssertEqual(row.items.map(\.id), allReviewed.map(\.rawValue))
        XCTAssertTrue(row.items.allSatisfy { $0.text.contains("  in use: ") }, "no comparison")
        XCTAssertFalse(row.items.contains { $0.text.contains("now:") })
        let hint = try XCTUnwrap(row.hint)
        XCTAssertTrue(hint.contains("Confirm keeps the values shown whole in use"), hint)
        XCTAssertTrue(hint.contains("a value with a note under it stays"), "not everything clears")
        XCTAssertFalse(hint.contains("first saw it"), "a peer can add a section later")
        XCTAssertTrue(row.items.allSatisfy { $0.action == nil }, "one Confirm for the row")
        XCTAssertEqual(row.action, .acknowledgeFirstSightReview(check().review))
    }

    func testTheDoctorShowsTheWebhookAsItsHostNeverTheFullURL() throws {
        try writeInherited(webhook: "https://hooks.example.com/services/T0/B0/secrettoken")
        _ = check()
        let row = try XCTUnwrap(reviewRow())
        let shown = row.detail + row.items.map(\.text).joined()
        XCTAssertTrue(shown.contains("hooks.example.com"), shown)
        XCTAssertFalse(shown.contains("secrettoken"), shown)
        XCTAssertFalse(shown.contains("https://"), shown)
    }

    func testTheConfirmAnswersWithTheTokensShownAndClearsTheRow() throws {
        try writeInherited()
        _ = check()
        guard case .acknowledgeFirstSightReview(let entries)? = reviewRow()?.action else {
            return XCTFail("expected the review action")
        }
        try acknowledge(entries)
        XCTAssertTrue(doctorRows().isEmpty)
        XCTAssertNotNil(webhookInForce, "the webhook keeps working")
    }

    func testAChangeAfterTheRowWasShownIsRefusedAndTheRowStays() throws {
        try writeInherited()
        _ = check()
        guard case .acknowledgeFirstSightReview(let entries)? = reviewRow()?.action else {
            return XCTFail("expected the review action")
        }
        try writeInherited(webhook: "https://hooks.example.com/b")
        XCTAssertThrowsError(try acknowledge(entries)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .reviewChanged(.notifyURL))
        }
        XCTAssertEqual(try storedPin().firstSightReview.count, allReviewed.count)
    }

    func testAHeldKeyShowsInTheDriftRowAndNotInTheReviewRow() throws {
        try SharedConfigPin.withFirstSightOrigin(.unattended) {
            try writeInherited()
            _ = check()
        }
        let rows = doctorRows()
        XCTAssertEqual(Set(rows.map(\.id)), [Self.reviewRowID, "shared_config.drift"])
        let drift = try XCTUnwrap(rows.first { $0.id == "shared_config.drift" })
        XCTAssertEqual(Set(drift.items.map(\.id)),
                       [Key.protectProfile.rawValue, Key.notifyURL.rawValue])
        let review = try XCTUnwrap(rows.first { $0.id == Self.reviewRowID })
        XCTAssertEqual(review.items.map(\.id), [
            Key.notifyDetail.rawValue, Key.notifyHeartbeat.rawValue, Key.brandingLogoPath.rawValue,
        ])
    }

    func testADriftedReviewKeyLeavesTheReviewRowForTheDriftRow() throws {
        try writeInherited()
        _ = check()
        try writeInherited(webhook: "https://hooks.example.com/b")
        let rows = doctorRows()
        let drift = try XCTUnwrap(rows.first { $0.id == "shared_config.drift" })
        XCTAssertEqual(drift.items.map(\.id), [Key.notifyURL.rawValue])
        let review = try XCTUnwrap(rows.first { $0.id == Self.reviewRowID })
        XCTAssertFalse(review.items.contains { $0.id == Key.notifyURL.rawValue })
    }

    func testAJamfSchoolWorkspaceShowsOnlyItsWebhookAndDetailForReview() throws {
        try write("""
        shared_workspace:
          enabled: true
        profiles:
          jamf_school: \(profile)
        notify:
          enabled: true
          url: "https://hooks.example.com/a"
          detail: full
        """)
        _ = check()
        XCTAssertEqual(try XCTUnwrap(reviewRow()).items.map(\.id),
                       [Key.notifyDetail.rawValue, Key.notifyURL.rawValue])
    }

    func testAProtectOnlyWorkspaceShowsItsLoginAsHeldAndItsWebhookForReview() throws {
        try write("""
        shared_workspace:
          enabled: true
        profiles:
          protect: \(profile)
        notify:
          enabled: true
          url: "https://hooks.example.com/a"
        """)
        _ = check()
        let rows = doctorRows()
        XCTAssertEqual(try XCTUnwrap(rows.first { $0.id == "shared_config.drift" }).items.map(\.id),
                       [Key.protectProfile.rawValue])
        XCTAssertEqual(try XCTUnwrap(rows.first { $0.id == Self.reviewRowID }).items.map(\.id),
                       [Key.notifyDetail.rawValue, Key.notifyURL.rawValue])
    }

    func testAValueWithHiddenCharactersIsShownButLeftOutOfTheConfirm() throws {
        try writeInherited(logo: "logo\u{200B}.png")
        _ = check()
        let row = try XCTUnwrap(reviewRow())
        let hidden = try XCTUnwrap(row.items.first { $0.id == Key.brandingLogoPath.rawValue })
        XCTAssertTrue(hidden.text.contains("hidden characters"), hidden.text)
        guard case .acknowledgeFirstSightReview(let entries)? = row.action else {
            return XCTFail("the other values can still be confirmed")
        }
        XCTAssertFalse(entries.contains { $0.key == .brandingLogoPath })
        XCTAssertEqual(entries.count, allReviewed.count - 1)
    }

    func testAValueTooLongToBeShownWholeIsListedButNeverConfirmed() throws {
        try writeInherited(logo: String(repeating: "a", count: 1100) + ".png")
        _ = check()
        let row = try XCTUnwrap(reviewRow())
        let long = try XCTUnwrap(row.items.first { $0.id == Key.brandingLogoPath.rawValue })
        XCTAssertTrue(long.text.contains("longer than the part shown"), long.text)
        guard case .acknowledgeFirstSightReview(let entries)? = row.action else {
            return XCTFail("the other values can still be confirmed")
        }
        XCTAssertFalse(entries.contains { $0.key == .brandingLogoPath })
    }

    /// The seam refuses what the row leaves out, so a caller that passes every entry (the
    /// command line's confirm, later) cannot clear a value nobody saw whole.
    func testTheSeamRefusesAnEntryNotShownWhole() throws {
        for logo in ["logo\u{200B}.png", String(repeating: "a", count: 1100) + ".png"] {
            try writeInherited(logo: logo)
            _ = check()
            let entries = check().review
            XCTAssertThrowsError(try acknowledge(entries), "logo \(logo.count) characters") {
                XCTAssertEqual($0 as? SharedConfigPin.ConfirmError,
                               .notShownWhole(.brandingLogoPath))
            }
            XCTAssertEqual(try storedPin().firstSightReview.count, allReviewed.count,
                           "nothing is cleared when one entry is refused")
            try fileManager.removeItem(at: XCTUnwrap(
                SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport)))
        }
    }

    func testTheReviewRowNeverSendsAPersonToHandEditConfigYaml() throws {
        try writeInherited(logo: "logo\u{200B}.png")
        _ = check()
        let row = try XCTUnwrap(reviewRow())
        let words = ([row.title, row.detail, row.hint ?? ""] + row.items.map(\.text))
            .joined(separator: " ")
        XCTAssertFalse(words.contains("fix it in config.yaml"), words)
    }

    func testNothingToReviewIsNoRow() throws {
        try write("shared_workspace:\n  enabled: true\n")
        _ = check()
        XCTAssertNil(reviewRow())
    }
}
