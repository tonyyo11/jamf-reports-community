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

    func testDemoModeTurnedOnDuringTheSearchKeepsNothing() async {
        let store = makeStore()
        await store.refreshOtherCopies {
            store.demoMode = true
            return ([self.oldCopy], "TEAMABCDEF")
        }
        XCTAssertEqual(store.otherCopies.copies, [])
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

    /// One background item serves every copy, so a later copy's move registers it too.
    func testALaterCopysRegistrationEndsTheWaitForAnEarlierOne() {
        let store = makeStore()
        store.otherCopyTrashed(oldCopy, registered: false)
        store.otherCopyTrashed(URL(fileURLWithPath: "/Users/Shared/Junco.app"), registered: true)
        XCTAssertNil(store.copyAwaitingTickerMove)
    }

    func testASearchFromBeforeAMoveDoesNotPutTheCopyBack() async {
        let store = makeStore()
        await store.refreshOtherCopies { ([self.oldCopy], "TEAMABCDEF") }
        await store.refreshOtherCopies {
            store.otherCopyTrashed(self.oldCopy, registered: true)
            return ([self.oldCopy], "TEAMABCDEF")
        }
        XCTAssertEqual(store.otherCopies.copies, [])
        // The next search is listened to again.
        let other = URL(fileURLWithPath: "/Users/Shared/Junco.app")
        await store.refreshOtherCopies { ([other], "TEAMABCDEF") }
        XCTAssertEqual(store.otherCopies.copies, [other])
    }

    /// The shell's search and an Automation screen's can overlap: only the newer is listened to.
    func testAnOlderSearchDoesNotReplaceANewerOne() async {
        let store = makeStore()
        await store.refreshOtherCopies {
            // The newer search runs to its end while this one is still looking.
            await store.refreshOtherCopies { ([], "TEAMABCDEF") }
            return ([self.oldCopy], "TEAMABCDEF")
        }
        XCTAssertEqual(store.otherCopies.copies, [])
    }

    func testTheHealthStripNamesAnotherCopyInBothStates() throws {
        let plain = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], otherCopy: .present))
        let runs = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], otherCopy: .startsRuns))
        XCTAssertEqual(plain.text, "Another copy of this app is on this Mac")
        XCTAssertEqual(runs.text, plain.text)
        XCTAssertEqual(plain.detail, "Both use one workspace and one background item")
        XCTAssertEqual(runs.detail, "Scheduled runs can still be started by that copy")
        XCTAssertNil(GlobalHealthBanner.headline(freshness: [], automation: []))

        // With the item off, that leads and the copy waits.
        let off = AutomationHealthIssue(
            label: AutomationHealth.tickerLabel, displayName: "Background item disabled",
            kind: .tickerDisabled, isMulti: true, profile: "",
            expectedFire: nil, lastRunFinishedAt: nil)
        XCTAssertEqual(
            GlobalHealthBanner.headline(
                freshness: [], automation: [off], otherCopy: .startsRuns)?.detail,
            "JamfReports is not allowed to run in the background")

        // The strip as built: the copy's words, and the button to its screen.
        var opened = 0
        var collected = 0
        let strip = GlobalHealthBanner(
            freshnessIssues: [], automationIssues: [], isRemediating: false,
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
    }

    /// A copy this account cannot remove stays, and would hide stale data for good.
    func testStaleDataOutranksAnotherCopyAndKeepsCollectNow() throws {
        let stale = [DataFreshnessIssue(
            snapshotKind: "security", tier: .refresh, kind: .stale,
            lastSuccess: Date(timeIntervalSince1970: 1_700_000_000), consecutiveFailures: 0,
            lastFailure: nil)]
        for state in [RenameUpgrade.OtherCopyState.present, .startsRuns] {
            XCTAssertEqual(GlobalHealthBanner.headline(
                freshness: stale, automation: [], otherCopy: state)?.text,
                "1 data source is far behind schedule")
            XCTAssertEqual(GlobalHealthBanner.primaryAction(
                freshness: stale, canCollect: true), .collectNow)
        }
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
        let store = try XCTUnwrap(Self.sources()["WorkspaceStore+OtherCopies.swift"])
        // Without the running copy the strip would not follow the record once it has moved.
        XCTAssertTrue(store.contains("$0, running: running, status: tickerStatus"))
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
            "canRemove: RenameUpgrade.canTrash(copy),",
            "try await RenameUpgrade.remove($0, teamID: $1)",
            "await RenameUpgrade.moveAfterTrash()",
            "copy, teamID: teamID, remove: Self.action(isGone: isGone, remove: remove, "
                + "retry: retry),",
            "onRemoved: onRemoved, onNotRegistered: onNotRegistered)",
            "label: isGone ? L(\"Retry\") : L(\"Move to Trash\"),",
            "let lines = isGone\n            ? [Self.notMoved]\n            : "
                + "Self.sentences(copy: copy, startsRuns: startsRuns, canRemove: canRemove)",
            "if let failure, !lines.contains(failure.message) {",
            "Text(failure.message)",
            "failure = nil\n            retryNote = nil\n            isMoving = true",
            "let wasGone = isGone",
            "failure = failed",
            "retryNote = Self.retryNote(wasGone: wasGone, failed: failed)",
            "Text(retryNote)",
            "if failure.offersFinder {",
            "startsRuns: RenameUpgrade.mayStartScheduledRuns(",
            "copy, running: running, status: workspace.tickerStatus)",
            "help: Self.shown(copy)",
            ".announces(lines.joined(",
            "AccessibilityNotification.Announcement(failed.message).post()",
        ] {
            XCTAssertTrue(text.contains(line), line)
        }
    }

    /// A copy this account cannot remove stays, so what has to be acted on keeps the strip.
    func testAnotherCopyRanksBelowWhatHasToBeActedOn() throws {
        let item = AttentionItem(
            code: .proBackupChoiceNeeded, message: "m", firstSeen: Date(), lastSeen: Date(),
            count: 1, profile: "a", runLog: nil)
        func run(_ kind: AutomationHealthIssue.Kind) -> AutomationHealthIssue {
            AutomationHealthIssue(
                label: "a", displayName: "a", kind: kind, isMulti: false, profile: "a",
                expectedFire: nil, lastRunFinishedAt: nil)
        }
        for (name, automation, config, refused, unreadable, attention) in [
            ("attention", [], [], false, nil, [item]),
            ("shared config", [], ["notify.url"], false, nil, []),
            ("refused folder", [], [], true, nil, []),
            ("unreadable schedules", [], [], false, "schedules.json could not be read.", []),
            ("an overdue run", [run(.overdue)], [], false, nil, []),
            ("a failing run", [run(.failing)], [], false, nil, []),
        ] as [(String, [AutomationHealthIssue], [String], Bool, String?, [AttentionItem])] {
            func shown(_ copy: RenameUpgrade.OtherCopyState?) -> GlobalHealthBanner.Headline? {
                GlobalHealthBanner.headline(
                    freshness: [], automation: automation, sharedConfig: config,
                    automationFolderRefused: refused, scheduleStoreUnreadable: unreadable,
                    attention: attention, otherCopy: copy)
            }
            XCTAssertNotNil(shown(nil), name)
            XCTAssertEqual(shown(.startsRuns)?.text, shown(nil)?.text, name)
        }

        // Nothing with something of its own to do gives the strip to a copy that may stay.
        let never = [DataFreshnessIssue(
            snapshotKind: "security", tier: .refresh, kind: .stale,
            lastSuccess: nil, consecutiveFailures: 0, lastFailure: nil)]
        for copy in [RenameUpgrade.OtherCopyState.present, .startsRuns] {
            XCTAssertEqual(GlobalHealthBanner.headline(
                freshness: never, automation: [], otherCopy: copy)?.text,
                "1 data source is not collected yet")
            XCTAssertEqual(GlobalHealthBanner.headline(
                freshness: [], automation: [run(.tickerDisabled)], otherCopy: copy)?.text,
                "Automation is off")
            XCTAssertEqual(GlobalHealthBanner.headline(
                freshness: [], automation: [], firstSightReview: ["notify.url"],
                otherCopy: copy)?.text,
                "Shared config values to review on this Mac")
        }
        var opened = 0
        var collected = 0
        let strip = GlobalHealthBanner(
            freshnessIssues: never, automationIssues: [], isRemediating: false,
            otherCopy: .startsRuns, onOpenAutomation: { opened += 1 },
            onCollectNow: { collected += 1 })
        strip.bannerAction().handler()
        XCTAssertEqual([opened, collected], [0, 1], "Collect now stays")
    }

    func testARetryThatMovedNothingSaysSo() {
        let notMoved = OtherCopyBanner.Failure(
            message: OtherCopyBanner.notMoved, offersFinder: false)
        XCTAssertEqual(
            OtherCopyBanner.retryNote(wasGone: true, failed: notMoved),
            "Retry did not move the background item.")
        // The first move says it once, on the standing line.
        XCTAssertNil(OtherCopyBanner.retryNote(wasGone: false, failed: notMoved))
        XCTAssertNil(OtherCopyBanner.retryNote(
            wasGone: true, failed: OtherCopyBanner.Failure(message: "other")))
    }

    func testAFolderNameCannotAddItsOwnLineToTheBanner() {
        let copy = URL(fileURLWithPath: "/tmp/a\n\u{202E}b/Junco.app")
        XCTAssertEqual(OtherCopyBanner.shown(copy), "/tmp/ab/Junco.app")
        XCTAssertTrue(OtherCopyBanner.sentences(copy: copy, startsRuns: false)[0]
            .contains("/tmp/ab/Junco.app."))
    }

    /// The other two places a name from disk reaches the same screens.
    func testNoOtherLineTakesAControlCharacterFromAName() async throws {
        let warning = try XCTUnwrap(ManagedAutomation.bundleLocationWarning(
            executablePath: "/Volumes/a\n\u{202E}b/Junco.app/Contents/MacOS/JamfReports"))
        XCTAssertTrue(warning.contains("/Volumes/ab/Junco.app"), warning)

        let failed = await OtherCopyBanner.attempt(
            oldCopy, teamID: "T",
            remove: { _, _ in
                throw NSError(
                    domain: "t", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "a\n\u{202E}b could not be moved."])
            }, onRemoved: {})
        let message = try XCTUnwrap(failed).message
        XCTAssertTrue(message.contains("ab could not be moved."), message)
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
            runs.last, "Opening this app moves the scheduled runs here, but that copy can take "
                + "them back. Remove it to end that.")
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
        let unverified = await attempt(.success(.unverified))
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
        XCTAssertEqual(unverified?.offersFinder, true)
        XCTAssertEqual(
            unverified?.message,
            "The signature of that copy could not be checked in time, so it was left where it is.")
        XCTAssertEqual(busy?.offersFinder, false, "a run holds the lock")
        XCTAssertEqual(failed?.offersFinder, true)
        XCTAssertEqual(Set([changed, busy, failed].compactMap { $0?.message }).count, 3)
        XCTAssertEqual(
            failed?.message, "Could not move it to the Trash: \(refused) An app installed by a "
                + "package needs an administrator to remove it, for example with your "
                + "management tool.")
    }

    @MainActor private final class Move {
        var asked = 0
        var finish: CheckedContinuation<RenameUpgrade.Removal, Never>?
    }

    /// Draws the banner and presses its button with a stand-in remover that is held open: the
    /// button is off while the move runs, and what it answers is drawn.
    func testTheBannerPressesItsButtonAndDrawsWhatTheMoveSaid() async throws {
        let move = Move()
        let banner = OtherCopyBanner(
            copy: oldCopy, teamID: "T", startsRuns: true, onRemoved: {},
            remove: { _, _ in
                move.asked += 1
                return await withCheckedContinuation { move.finish = $0 }
            })
        let busy = "Another run is still working"
        var step = 0
        let nodes = try await AccessibilityTree.nodes(of: banner) { nodes in
            let button = nodes.first {
                $0.role == "AXButton" && $0.texts.contains("Move to Trash")
            }
            switch step {
            case 0 where button != nil:
                button?.press()
                step = 1
            case 1 where move.finish != nil && button?.enabled == false:
                button?.press()
                move.finish?.resume(returning: .busy)
                move.finish = nil
                step = 2
            case 2:
                return button?.enabled == true
                    && nodes.contains { $0.texts.contains { $0.hasPrefix(busy) } }
            default:
                break
            }
            return false
        }
        XCTAssertEqual(step, 2, nodes.map(\.description).joined(separator: "\n"))
        // The wait above gives up without failing, so the button is asked again here.
        XCTAssertEqual(
            nodes.first { $0.role == "AXButton" && $0.texts.contains("Move to Trash") }?.enabled,
            true, "the button is offered again once the move answers")
        XCTAssertEqual(move.asked, 1, "a second press does nothing while the move runs")
        let texts = nodes.flatMap(\.texts)
        for line in OtherCopyBanner.sentences(copy: oldCopy, startsRuns: true) + [busy] {
            XCTAssertTrue(texts.contains { $0.contains(line) }, line)
        }
    }

    /// Finder would ask for an administrator's password; the app's own move would only fail.
    func testACopyThisAccountCannotRemoveGetsNoButton() async throws {
        let banner = OtherCopyBanner(
            copy: oldCopy, teamID: "T", canRemove: false, onRemoved: {})
        let nodes = try await AccessibilityTree.nodes(of: banner) { nodes in
            nodes.contains { $0.texts.contains { $0.contains("Another copy") } }
        }
        let texts = nodes.flatMap(\.texts)
        XCTAssertTrue(texts.contains { $0.contains("An administrator has to") }, "\(texts)")
        XCTAssertFalse(nodes.contains { $0.role == "AXButton" }, "\(texts)")
        // Retry moves no file, so a copy already in the Trash keeps it.
        let gone = OtherCopyBanner(
            copy: oldCopy, teamID: "T", canRemove: false, isGone: true, onRemoved: {})
        let after = try await AccessibilityTree.nodes(of: gone) { nodes in
            nodes.contains { $0.role == "AXButton" }
        }
        XCTAssertTrue(after.contains { $0.role == "AXButton" && $0.texts.contains("Retry") })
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

    /// File name to text without its comment lines, for every Swift file of the app: a call that
    /// was commented out is not a call.
    private static func sources() throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        var sources: [String: String] = [:]
        for case let path as String in walker where path.hasSuffix(".swift") {
            sources[URL(fileURLWithPath: path).lastPathComponent] = try String(
                contentsOf: root.appendingPathComponent(path), encoding: .utf8)
                .components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
        }
        return sources
    }
}
