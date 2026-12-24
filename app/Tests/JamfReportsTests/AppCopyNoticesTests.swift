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
        XCTAssertEqual(Array(callers.keys), ["OtherCopyBanner.swift"])
    }

    func testDemoModeShowsNoOtherCopyAndDoesNotLook() async {
        let found = await AppCopyNotices.search(demoMode: true) {
            XCTFail("demo mode looked for other copies")
            return ([URL(fileURLWithPath: "/Applications/JamfReports.app")], "TEAMABCDEF")
        }
        XCTAssertEqual(found.copies, [])
    }

    func testOutsideDemoModeWhatIsFoundIsShown() async {
        let copy = URL(fileURLWithPath: "/Applications/JamfReports.app")
        let found = await AppCopyNotices.search(demoMode: false) { ([copy], "TEAMABCDEF") }
        XCTAssertEqual(found.copies, [copy])
        XCTAssertEqual(found.teamID, "TEAMABCDEF")
    }

    /// The view's wiring, which no test draws: the search, the demo gate and the second sentence.
    func testTheNoticesLookGateAndSayWhatTheyShould() throws {
        let text = try XCTUnwrap(Self.sources()["OtherCopyBanner.swift"])
        for line in [
            "content.task(id: workspace.demoMode) {",
            "searched = await Self.search(demoMode: workspace.demoMode)",
            "if !workspace.demoMode {\n            "
                + "if let warning = ManagedAutomation.bundleLocationWarning() {",
            "let found = pinned ?? searched",
            "let running = RenameUpgrade.bundle(holding: Bundle.main.executableURL)",
            "copy: copy, teamID: found.teamID,",
            "searched.copies.removeAll { $0 == copy }",
            "try await RenameUpgrade.remove($0, teamID: $1)",
            "copy, teamID: teamID, remove: remove, onRemoved: onRemoved)",
            "failure = nil\n                isMoving = true",
            "failure = failed",
            "if failure.offersFinder {",
            "startsRuns: RenameUpgrade.mayStartScheduledRuns(",
            "copy, running: running, status: workspace.tickerStatus)",
            "Self.sentences(copy: copy, startsRuns: startsRuns)",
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
            runs.last, "Scheduled runs can still be started by that copy. Remove it with Move "
                + "to Trash to move them to this app.")
    }

    func testOnlyACleanRemovalTakesTheBannerAway() async {
        let copy = URL(fileURLWithPath: "/Applications/JamfReports.app")
        var removals = 0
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
                onRemoved: { removals += 1 })
        }
        let changed = await attempt(.success(.changed))
        let busy = await attempt(.success(.busy))
        let failed = await attempt(.failure(CocoaError(.fileWriteNoPermission)))
        XCTAssertEqual(removals, 0, "the banner stays")
        let removed = await attempt(.success(.removed))
        XCTAssertNil(removed)
        XCTAssertEqual(removals, 1)
        XCTAssertEqual(changed?.offersFinder, true)
        XCTAssertEqual(busy?.offersFinder, false, "a run holds the lock")
        XCTAssertEqual(failed?.offersFinder, true)
        XCTAssertEqual(Set([changed, busy, failed].compactMap { $0?.message }).count, 3)
        XCTAssertEqual(failed?.message.hasPrefix("Could not move it to the Trash: "), true)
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
