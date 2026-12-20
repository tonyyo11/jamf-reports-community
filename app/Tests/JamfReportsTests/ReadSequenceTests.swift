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
        let older = reads.begin()
        let olderPaint = Task {
            await ScreenLoad.paint(
                stillCurrent: { reads.isLatest(older) },
                read: { release.wait(); return "older" })
        }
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

    /// The reloads this class covers each take a ticket before reading and ask it before painting.
    func testEveryUnstructuredReloadTakesATicket() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        for (file, function, checks) in [
            ("AuditView.swift", "func loadMobileFindings", 1),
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
