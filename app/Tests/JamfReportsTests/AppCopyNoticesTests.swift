import Foundation
import XCTest
@testable import JamfReports

/// The second-copy offer and the outside-Applications warning. The Automation tab shows one of two
/// screens by the managed setting, so a notice drawn by one alone is never seen under the other.
@MainActor
final class AppCopyNoticesTests: XCTestCase {

    func testBothAutomationScreensShowTheAppCopyNotices() throws {
        let sources = try Self.sources()
        // On the header itself: not commented out, and in no condition of its own.
        let onHeader = #"\n *(header|\))\n *\.modifier\(AppCopyNotices\(\)\)\n"#
        for screen in ["AutomationView.swift", "SchedulesView.swift"] {
            XCTAssertNotNil(
                sources[screen]?.range(of: onHeader, options: .regularExpression), screen)
        }
    }

    /// One look, so the two screens cannot come to differ.
    func testOnlyTheNoticesLookForOtherCopies() throws {
        let callers = try Self.sources().filter { _, text in
            text.components(separatedBy: "\n").contains {
                $0.contains("findOtherCopies(") && !$0.contains("func findOtherCopies(")
            }
        }
        XCTAssertEqual(Array(callers.keys), ["WorkspaceStore+OtherCopies.swift"])
    }

    private let oldCopy = URL(fileURLWithPath: "/Applications/JamfReports.app")

    private func makeStore(demoMode: Bool = false) -> WorkspaceStore {
        let connections = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-copies-\(UUID().uuidString).json")
        return WorkspaceStore(
            demoMode: demoMode, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIProfileNames: { [] }, discoverProfiles: { [] },
            jamfCLIInstallation: { nil }, connectionStore: ConnectionStore(url: connections))
    }

    func testDemoModeShowsNoOtherCopyAndDoesNotLook() async {
        let store = makeStore(demoMode: true)
        await store.refreshOtherCopies {
            XCTFail("demo mode looked for other copies")
            return ([self.oldCopy], "TEAMABCDEF")
        }
        XCTAssertEqual(store.otherCopies.copies, [])
        // Found before the flip: nothing is said of it in demo mode.
        store.otherCopies = ([oldCopy], "TEAMABCDEF")
        XCTAssertNil(store.otherCopyState)
    }

    func testOutsideDemoModeWhatIsFoundIsKept() async {
        let store = makeStore()
        await store.refreshOtherCopies { ([self.oldCopy], "TEAMABCDEF") }
        XCTAssertEqual(store.otherCopies.copies, [oldCopy])
        XCTAssertEqual(store.otherCopies.teamID, "TEAMABCDEF")
    }

    func testTheStateSaysWhetherACopyCanStartTheRuns() async {
        let defaults = AppSupport.defaults
        let saved = defaults.object(forKey: RenameUpgrade.recordPathKey)
        defaults.removeObject(forKey: RenameUpgrade.recordPathKey)
        defer { defaults.set(saved, forKey: RenameUpgrade.recordPathKey) }
        let store = makeStore()
        XCTAssertNil(store.otherCopyState)
        store.otherCopies = ([oldCopy], "T")
        store.tickerStatus = .enabled
        XCTAssertEqual(store.otherCopyState, .startsRuns)
        store.tickerStatus = .notRegistered
        XCTAssertEqual(store.otherCopyState, .present)
    }

    /// The banner for a trashed copy outlives the screen it was clicked on, until the item moves.
    func testATrashedCopyStaysListedWhileItsItemIsStillToMove() {
        let store = makeStore()
        store.otherCopies = ([oldCopy], "T")
        store.otherCopyTrashed(oldCopy, registered: false)
        XCTAssertEqual(store.otherCopies.copies, [])
        XCTAssertEqual(store.copyAwaitingTickerMove, oldCopy)
        XCTAssertNil(store.otherCopyState, "the health strip is about a copy that is there")
        XCTAssertEqual(AppCopyNotices.listed([], waiting: oldCopy), [oldCopy])
        XCTAssertEqual(AppCopyNotices.listed([oldCopy], waiting: oldCopy), [oldCopy])
        XCTAssertEqual(AppCopyNotices.listed([], waiting: nil), [])

        store.otherCopyTrashed(oldCopy, registered: true)
        XCTAssertNil(store.copyAwaitingTickerMove)
    }

    func testTheHealthStripNamesAnotherCopyInBothStates() throws {
        let stale = [DataFreshnessIssue(
            snapshotKind: "security", tier: .refresh, kind: .stale,
            lastSuccess: Date(timeIntervalSince1970: 1_700_000_000), consecutiveFailures: 0,
            lastFailure: nil)]
        let plain = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: stale, automation: [], otherCopy: .present))
        let runs = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: stale, automation: [], otherCopy: .startsRuns))
        XCTAssertEqual(plain.text, "Another copy of this app is on this Mac")
        XCTAssertEqual(runs.text, plain.text)
        XCTAssertEqual(plain.detail, "Both use one workspace and one background item")
        XCTAssertEqual(runs.detail, "Scheduled runs can still be started by that copy")
        XCTAssertNil(GlobalHealthBanner.headline(freshness: [], automation: []))
        for state in [RenameUpgrade.OtherCopyState.present, .startsRuns] {
            XCTAssertEqual(GlobalHealthBanner.primaryAction(
                freshness: stale, canCollect: true, otherCopy: state), .openAutomation)
        }

        // Nothing runs while the item is off, whoever would have started it.
        let off = AutomationHealthIssue(
            label: AutomationHealth.tickerLabel, displayName: "Background item disabled",
            kind: .tickerDisabled, isMulti: true, profile: "",
            expectedFire: nil, lastRunFinishedAt: nil)
        XCTAssertEqual(
            GlobalHealthBanner.headline(
                freshness: [], automation: [off], otherCopy: .startsRuns)?.detail,
            "JamfReports is not allowed to run in the background")
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [], canCollect: true, firstSightReview: ["notify.url"],
            otherCopy: .present), .openAutomation)

        // The strip as built: the words and the button both take the copy.
        var opened = 0
        var collected = 0
        let strip = GlobalHealthBanner(
            freshnessIssues: stale, automationIssues: [], isRemediating: false,
            otherCopy: .present, onOpenAutomation: { opened += 1 },
            onCollectNow: { collected += 1 })
        XCTAssertEqual(strip.shownHeadline?.text, plain.text)
        strip.bannerAction().handler()
        XCTAssertEqual([opened, collected], [1, 0])

        // A source that is failing to collect still leads, with its own button.
        let failing = [DataFreshnessIssue(
            snapshotKind: "security", tier: .refresh, kind: .failing,
            lastSuccess: nil, consecutiveFailures: 2, lastFailure: nil)]
        XCTAssertNotEqual(GlobalHealthBanner.headline(
            freshness: failing, automation: [], otherCopy: .startsRuns)?.text, plain.text)
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: failing, canCollect: true, otherCopy: .startsRuns), .collectNow)
    }

    func testTheShellFeedsTheStripAndLooksAtLaunch() throws {
        let text = try XCTUnwrap(Self.sources()["ContentView.swift"])
        XCTAssertNotNil(text.range(
            of: #"\n +otherCopy: workspace\.otherCopyState,\n"#, options: .regularExpression))
        XCTAssertNotNil(text.range(
            of: #"\n +\.task\(id: workspace\.demoMode\) "#
                + #"\{ await workspace\.refreshOtherCopies\(\) \}\n"#,
            options: .regularExpression))
    }

    /// The view's wiring, which no test draws: the search, the demo gate and the second sentence.
    func testTheNoticesLookGateAndSayWhatTheyShould() throws {
        let text = try XCTUnwrap(Self.sources()["OtherCopyBanner.swift"])
        for line in [
            "content.task(id: workspace.demoMode) { await workspace.refreshOtherCopies() }",
            "if !workspace.demoMode {\n            "
                + "if let warning = ManagedAutomation.bundleLocationWarning() {",
            "let found = pinned ?? workspace.otherCopies",
            "let waiting = workspace.copyAwaitingTickerMove",
            "ForEach(Self.listed(found.copies, waiting: waiting), id: \\.self) { copy in",
            "isGone: copy == waiting && !found.copies.contains(copy),",
            "onRemoved: { workspace.otherCopyTrashed(copy, registered: true) },",
            "onNotRegistered: { workspace.otherCopyTrashed(copy, registered: false) })",
            "let running = RenameUpgrade.bundle(holding: Bundle.main.executableURL)",
            "copy: copy, teamID: found.teamID,",
            "try await RenameUpgrade.remove($0, teamID: $1)",
            "await RenameUpgrade.moveAfterTrash()",
            "copy, teamID: teamID, remove: Self.action(isGone: isGone, remove: remove, "
                + "retry: retry),",
            "onRemoved: onRemoved, onNotRegistered: onNotRegistered)",
            "label: isGone ? L(\"Retry\") : L(\"Move to Trash\"),",
            "let lines = isGone ? [Self.notMoved] : "
                + "Self.sentences(copy: copy, startsRuns: startsRuns)",
            "if let failure, !lines.contains(failure.message) {",
            "Text(failure.message)",
            "failure = nil\n                isMoving = true",
            "failure = failed",
            "if failure.offersFinder {",
            "startsRuns: RenameUpgrade.mayStartScheduledRuns(",
            "copy, running: running, status: workspace.tickerStatus)",
            "help: copy.path",
            ".announces(lines.joined(",
            "AccessibilityNotification.Announcement(failed.message).post()",
        ] {
            XCTAssertTrue(text.contains(line), line)
        }
    }

    func testTheBannerNamesTheRunsOnlyWhileThatCopyCanStartThem() {
        let copy = URL(fileURLWithPath: "/Applications/JamfReports.app")
        let plain = OtherCopyBanner.sentences(copy: copy, startsRuns: false)
        XCTAssertEqual(plain, [
            "Another copy of this app is at /Applications/JamfReports.app. Both use one "
                + "workspace and one background item."
        ])
        let runs = OtherCopyBanner.sentences(copy: copy, startsRuns: true)
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.first, plain.first)
        XCTAssertEqual(
            runs.last, "Scheduled runs can still be started by that copy. Remove it to move "
                + "them to this app.")
    }

    func testOnlyACleanRemovalTakesTheBannerAway() async {
        let copy = URL(fileURLWithPath: "/Applications/JamfReports.app")
        var removals = 0
        var notRegistered = 0
        func attempt(
            _ result: Result<RenameUpgrade.Removal, any Error>
        ) async -> OtherCopyBanner.Failure? {
            await OtherCopyBanner.attempt(
                copy, teamID: "T",
                remove: { asked, team in
                    XCTAssertEqual(asked, copy)
                    XCTAssertEqual(team, "T")
                    return try result.get()
                },
                onRemoved: { removals += 1 }, onNotRegistered: { notRegistered += 1 })
        }
        let changed = await attempt(.success(.changed))
        let busy = await attempt(.success(.busy))
        // What macOS answered for a copy a package installed.
        let refused = "You do not have permission to move the file “JamfReports” to the trash."
        let failed = await attempt(.failure(NSError(
            domain: NSCocoaErrorDomain, code: 513,
            userInfo: [NSLocalizedDescriptionKey: refused])))
        XCTAssertEqual(removals, 0, "the banner stays")
        XCTAssertEqual(notRegistered, 0)
        let notMoved = await attempt(.success(.removedNotRegistered))
        XCTAssertEqual(notRegistered, 1)
        XCTAssertEqual(removals, 0, "not a clean removal")
        XCTAssertEqual(notMoved?.message, OtherCopyBanner.notMoved)
        XCTAssertEqual(notMoved?.offersFinder, false, "the copy is in the Trash")
        let removed = await attempt(.success(.removed))
        XCTAssertNil(removed)
        XCTAssertEqual(removals, 1)
        XCTAssertEqual(changed?.offersFinder, true)
        XCTAssertEqual(busy?.offersFinder, false, "a run holds the lock")
        XCTAssertEqual(failed?.offersFinder, true)
        XCTAssertEqual(Set([changed, busy, failed].compactMap { $0?.message }).count, 3)
        XCTAssertEqual(
            failed?.message, "Could not move it to the Trash: \(refused) An app installed by a "
                + "package needs an administrator to remove it, for example with your "
                + "management tool.")
    }

    /// Retry, offered once the copy is in the Trash, makes the item and removes nothing.
    func testRetryRemovesNothing() async throws {
        var removes = 0
        var retries = 0
        let copy = URL(fileURLWithPath: "/Applications/JamfReports.app")
        for gone in [true, false] {
            let action = OtherCopyBanner.action(
                isGone: gone, remove: { _, _ in removes += 1; return .removed },
                retry: { retries += 1; return .removedNotRegistered })
            let result = try await action(copy, "T")
            XCTAssertEqual(result, gone ? .removedNotRegistered : .removed)
            XCTAssertEqual([removes, retries], gone ? [0, 1] : [1, 1])
        }
    }

    /// File name to text, for every Swift file of the app.
    private static func sources() throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        var sources: [String: String] = [:]
        for case let path as String in walker where path.hasSuffix(".swift") {
            sources[URL(fileURLWithPath: path).lastPathComponent] = try String(
                contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        return sources
    }
}
