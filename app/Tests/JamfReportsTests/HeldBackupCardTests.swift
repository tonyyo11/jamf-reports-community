import XCTest
@testable import JamfReports

/// A Jamf Pro backup the next backup would hold back is named, in fixed English, on the daily
/// heartbeat and on the success card; a workspace with nothing held gets the cards it always did.
final class HeldBackupCardTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let notify = "notify:\n  enabled: true\n  provider: teams\n  heartbeat: true\n"
        + "  url: \"\(WebhookCapture.webhookURL)\"\n"
    private let shared = "shared_workspace:\n  enabled: true\n"
    private let optIn = "backup:\n  pro_on_synced_storage: true\n"
    private let held: [ProBackup.SkipKind] = [.asking, .awaitingConfirmation, .unreadable]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("held-card-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT",
               root.appendingPathComponent("Jamf-Reports", isDirectory: true).path, 1)
        WebhookCapture.start()
    }

    override func tearDownWithError() throws {
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    /// A workspace of its own for each case: this Mac's pin of a shared workspace outlives a
    /// config.yaml that stops saying so, as it should.
    private func workspace(_ kind: ProBackup.SkipKind?) throws -> String {
        let profile = "held-\(kind.map { "\($0)" } ?? "local")"
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("config.yaml")
        func write(_ yaml: String) throws {
            try yaml.write(to: url, atomically: true, encoding: .utf8)
        }
        switch kind {
        case .asking?:
            try write(shared + notify)
            _ = SharedConfigPin.check(profile: profile)
        case .awaitingConfirmation?:
            try write(shared + notify)
            _ = SharedConfigPin.check(profile: profile)
            try write(shared + notify + optIn)
        case .unreadable?:
            try write(shared + notify)
            _ = SharedConfigPin.check(profile: profile)
            try write(shared + notify + "thresholds: not-a-mapping\n")
        case .declined?:
            try write(shared + notify + "backup:\n  pro_on_synced_storage: false\n")
            _ = SharedConfigPin.check(profile: profile)
        case nil:
            try write(notify)
        }
        return profile
    }

    // MARK: - The source

    func testTheSourceNamesEachHeldKindAndNothingElse() throws {
        for kind in held {
            let profile = try workspace(kind)
            XCTAssertEqual(ProBackup.currentSkipKind(profile: profile), kind)
            XCTAssertEqual(ProBackup.cardValue(profile: profile), kind.cardText)
            XCTAssertNotNil(kind.cardText)
        }
        let declined = try workspace(.declined)
        XCTAssertEqual(ProBackup.currentSkipKind(profile: declined), .declined)
        XCTAssertNil(ProBackup.cardValue(profile: declined), "the operator's no is not held")
        let local = try workspace(nil)
        XCTAssertNil(ProBackup.currentSkipKind(profile: local), "local storage runs")
        XCTAssertNil(ProBackup.cardValue(profile: local))
    }

    /// A card is built for a shared workspace this Mac has not seen yet, from the tick: it reads
    /// what a backup would do and leaves the first pin to the run that is meant to write it.
    func testReadingTheSourceForAWorkspaceNeverSeenPinsNothing() throws {
        let profile = "held-unseen"
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (shared + notify + optIn).write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile))
        XCTAssertEqual(ProBackup.currentSkipKind(profile: profile), .awaitingConfirmation)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile), "the card pinned the workspace")
    }

    func testTheTextIsFixedAndNamesNoPathNoWorkspaceAndNoDecodeError() throws {
        let texts = held.compactMap(\.cardText)
        XCTAssertEqual(Set(texts).count, 3)
        for text in texts {
            XCTAssertFalse(text.contains("/"), text)
            XCTAssertFalse(text.contains("held"), text)
            XCTAssertFalse(text.contains("not-a-mapping"), text)
        }
    }

    // MARK: - The fact builders

    func testBothCardsCarryTheFactInFullDetailForEveryHeldKindAndNotInMinimal() throws {
        for kind in held {
            let text = try XCTUnwrap(kind.cardText)
            let fact = WebhookNotifier.Fact(label: "Jamf Pro backup", value: text)
            XCTAssertEqual(
                heartbeatFacts(detail: .full, profile: "p", newestSummaryDay: nil, proBackup: text)
                    .last, fact)
            XCTAssertEqual(
                successFacts(detail: .full, profile: "p", mode: .jamfCLIFull, artifact: nil,
                             sheetFailures: 0, proBackup: text).last, fact)
            XCTAssertFalse(heartbeatFacts(
                detail: .minimal, profile: "p", newestSummaryDay: nil, proBackup: text)
                .contains { $0.label == fact.label })
            XCTAssertFalse(successFacts(
                detail: .minimal, profile: "p", mode: .jamfCLIFull, artifact: nil,
                sheetFailures: 0, proBackup: text).contains { $0.label == fact.label })
        }
    }

    func testNothingHeldLeavesBothFactListsAsTheyWere() {
        for detail in [NotifyConfig.Detail.full, .minimal] {
            XCTAssertEqual(
                heartbeatFacts(detail: detail, profile: "p", newestSummaryDay: "2026-10-18",
                               products: "Jamf Pro"),
                heartbeatFacts(detail: detail, profile: "p", newestSummaryDay: "2026-10-18",
                               products: "Jamf Pro", proBackup: nil))
            XCTAssertEqual(
                successFacts(detail: detail, profile: "p", mode: .jamfCLIFull, artifact: "a.xlsx",
                             sheetFailures: 0, products: "Jamf Pro", scope: "All sites"),
                successFacts(detail: detail, profile: "p", mode: .jamfCLIFull, artifact: "a.xlsx",
                             sheetFailures: 0, products: "Jamf Pro", scope: "All sites",
                             proBackup: nil))
        }
        XCTAssertEqual(
            heartbeatFacts(detail: .full, profile: "p", newestSummaryDay: nil).map(\.label),
            ["Profile", "Status", "Newest summary"])
        XCTAssertEqual(
            successFacts(detail: .full, profile: "p", mode: .jamfCLIFull, artifact: nil,
                         sheetFailures: 0).map(\.label),
            ["Profile", "Run", "Status"])
    }

    // MARK: - The cards a run sends

    /// The fact list of the card's body, which is the card without its dated footer.
    private func factSet(of body: String) throws -> String {
        let range = try XCTUnwrap(
            body.range(of: #""facts":\[.*?\]"#, options: .regularExpression), body)
        return String(body[range])
    }

    private func beat(_ profile: String) async {
        await ScheduledRunSignals.notifyHeartbeats(
            profiles: [profile], stateRoot: root.appendingPathComponent("beats"), now: .testNoon)
    }

    func testTheHeartbeatNamesEachHeldKind() async throws {
        for kind in held {
            let profile = try workspace(kind)
            let before = WebhookCapture.posted.count
            await beat(profile)
            XCTAssertEqual(WebhookCapture.posted.count, before + 1, "\(kind)")
            let body = try XCTUnwrap(WebhookCapture.posted.last)
            XCTAssertTrue(body.contains("Jamf Pro backup"), "\(kind): \(body)")
            XCTAssertTrue(body.contains(try XCTUnwrap(kind.cardText)), "\(kind): \(body)")
            XCTAssertFalse(body.contains(root.path), "no path in the card")
        }
    }

    func testTheHeartbeatOfAWorkspaceWithNothingHeldIsTheCardItAlwaysWas() async throws {
        let kinds: [ProBackup.SkipKind?] = [nil, .declined]
        for kind in kinds {
            let profile = try workspace(kind)
            await beat(profile)
            let body = try XCTUnwrap(WebhookCapture.posted.last, "\(String(describing: kind))")
            XCTAssertFalse(body.contains("Jamf Pro backup"), body)
            let expected = try XCTUnwrap(WebhookNotifier.payload(
                provider: .teams, title: "t",
                facts: heartbeatFacts(
                    detail: .full, profile: profile, newestSummaryDay: nil,
                    products: EnvironmentProducts.webhookValue(workspace: profile))))
            XCTAssertEqual(try factSet(of: body),
                           try factSet(of: String(decoding: expected, as: UTF8.self)))
        }
    }

    /// An unreadable config.yaml leaves the success card no notify block to post through, so
    /// that card cannot go out in that state; the other two kinds are checked end to end.
    func testTheSuccessCardNamesAHeldKindAWorkspaceCanStillPostIn() async throws {
        func digest(_ profile: String) async throws -> String {
            let url = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
                .appendingPathComponent("config.yaml")
            await ScheduledRunSignals.notifyScheduledRun(
                config: try ConfigLoader.load(from: url), profile: profile, mode: .jamfCLIFull,
                artifact: "r.xlsx", partial: false, recorder: nil, now: .testNoon)
            return try XCTUnwrap(WebhookCapture.posted.last, "no card for \(profile)")
        }
        for kind in [ProBackup.SkipKind.asking, .awaitingConfirmation] {
            let body = try await digest(try workspace(kind))
            XCTAssertTrue(body.contains(try XCTUnwrap(kind.cardText)), "\(kind): \(body)")
        }
        let before = WebhookCapture.posted.count
        let plain = try await digest(try workspace(nil))
        XCTAssertEqual(WebhookCapture.posted.count, before + 1)
        XCTAssertFalse(plain.contains("Jamf Pro backup"), plain)
    }
}
