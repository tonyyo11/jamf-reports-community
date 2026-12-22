import XCTest
@testable import JamfReports

/// Two reads of one source that overlap (the profile's task and a reload an `onChange` started)
/// can finish in either order; only the one that started last may paint.
@MainActor
final class ReadSequenceTests: XCTestCase {
    func testOnlyTheLatestTicketIsCurrent() {
        let reads = ReadSequence()
        let first = reads.begin()
        XCTAssertTrue(reads.isLatest(first))
        let second = reads.begin()
        XCTAssertFalse(reads.isLatest(first), "a later read started")
        XCTAssertTrue(reads.isLatest(second))
    }

    func testAnOlderReadThatFinishesLastDoesNotPaint() async {
        let reads = ReadSequence()
        let release = DispatchSemaphore(value: 0)
        let (started, signalStarted) = AsyncStream<Void>.makeStream()
        let older = reads.begin()
        let olderPaint = Task {
            await ScreenLoad.paint(
                stillCurrent: { reads.isLatest(older) },
                read: { signalStarted.yield(); release.wait(); return "older" })
        }
        // The older read is running, with its ticket still current, before the newer one begins:
        // a ticket that was stale before the read started would pass a paint that never asks again
        // once the read returns.
        var running = started.makeAsyncIterator()
        await running.next()
        let newer = reads.begin()
        let painted = await ScreenLoad.paint(
            stillCurrent: { reads.isLatest(newer) }, read: { "newer" })
        XCTAssertEqual(painted, "newer")
        release.signal()
        let late = await olderPaint.value
        XCTAssertNil(late, "the older read came back last and must not replace the newer one")
    }

    func testAReadThatFinishesBeforeTheNextStartsPaints() async {
        let reads = ReadSequence()
        let only = reads.begin()
        let painted = await ScreenLoad.paint(
            stillCurrent: { reads.isLatest(only) }, read: { "only" })
        XCTAssertEqual(painted, "only")
    }

    /// A reload asked for while the screen's own load runs is kept, not dropped: the load may
    /// have read the old source before the change that asked.
    func testAReloadAskedForDuringTheLoadIsKeptUntilTheLoadLands() {
        var reloads = PendingReload()
        XCTAssertFalse(reloads.request(whileLoading: true), "not run now")
        XCTAssertTrue(reloads.take(), "run once the load lands")
        XCTAssertFalse(reloads.take(), "and only once")
    }

    func testAReloadAskedForOutsideTheLoadRunsAtOnceAndLeavesNothingPending() {
        var reloads = PendingReload()
        XCTAssertTrue(reloads.request(whileLoading: false))
        XCTAssertFalse(reloads.take())
    }

    /// Audit's saved-scope reload asks the pending flag when the load runs, and the load takes it
    /// after it has set its own key. The demo guard stays: demo mode reads no file.
    func testAuditKeepsAScopeReloadAskedForDuringItsLoad() throws {
        let text = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/AuditView.swift"),
            encoding: .utf8)
        let onChange = try XCTUnwrap(
            text.range(of: ".onChange(of: workspace.savedScopeLoadKey())"))
        let handler = String(text[onChange.upperBound...].prefix(400))
        XCTAssertTrue(handler.contains("!workspace.demoMode"), "the demo guard stays")
        XCTAssertTrue(
            handler.contains("scopeReloads.request(whileLoading: isLoading)"),
            "the notification is kept while the screen loads")
        XCTAssertFalse(handler.contains("!isLoading else"), "no silent drop while loading")
        XCTAssertTrue(
            text.contains("        loadedKey = key\n        if scopeReloads.take()"),
            "the load takes the kept reload once its own key is set")
        let read = try XCTUnwrap(
            text.range(of: "private func loadMobileFindings(profile: String) async {"))
        XCTAssertTrue(
            String(text[read.upperBound...].prefix(200)).contains("_ = scopeReloads.take()"),
            "a read clears the asks made before it, so a collect's end does not read twice")
    }

    /// The reloads this class covers each take a ticket before reading and ask it before painting.
    func testEveryUnstructuredReloadTakesATicket() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        for (file, function, checks) in [
            ("AuditView.swift", "func loadMobileFindings", 1),
            // Every paint asks `superseded()`, which asks the ticket once, in one place.
            ("AuditView.swift", "private func loadCached", 1),
            ("OverviewView+Layout.swift", "func loadLiveSectionsOffMain", 2),
            ("RunsView.swift", "func reload()", 1),
            ("Sidebar.swift", "func loadBadgeCounts", 2),
            ("EnvironmentCard.swift", "func reloadPendingMerge", 1),
            ("SourcesView.swift", "func reloadSourcesPlan", 1),
        ] {
            let text = try String(
                contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            let start = try XCTUnwrap(text.range(of: function), "\(file) lost \(function)")
            let body = text[start.upperBound...].prefix { _ in true }
                .components(separatedBy: "\n    }\n").first ?? ""
            XCTAssertTrue(body.contains(".begin()"), "\(file) \(function) takes no ticket")
            XCTAssertGreaterThanOrEqual(
                body.components(separatedBy: ".isLatest(").count - 1, checks,
                "\(file) \(function) asks the ticket less often than it paints")
        }
    }

    /// A write that sets the state outright, with no read behind it, has to outdate the reads in
    /// flight, or an older one lands after it.
    func testAMergeThatFinishedOutdatesTheJournalReadsInFlight() throws {
        let text = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/EnvironmentCard.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "func mergeFinished"))
        let body = text[start.upperBound...].components(separatedBy: "\n    }\n").first ?? ""
        let begin = try XCTUnwrap(body.range(of: "journalReads.begin()"))
        let clear = try XCTUnwrap(body.range(of: "pendingMerge = .none"))
        XCTAssertLessThan(begin.lowerBound, clear.lowerBound)
    }
}
