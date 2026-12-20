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
        for (file, function) in [
            ("AuditView.swift", "func loadMobileFindings"), ("RunsView.swift", "func reload()"),
            ("Sidebar.swift", "func loadBadgeCounts"),
            ("EnvironmentCard.swift", "func reloadPendingMerge"),
        ] {
            let text = try String(
                contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            let start = try XCTUnwrap(text.range(of: function), "\(file) lost \(function)")
            let body = text[start.upperBound...].prefix { _ in true }
                .components(separatedBy: "\n    }\n").first ?? ""
            XCTAssertTrue(body.contains(".begin()"), "\(file) \(function) takes no ticket")
            XCTAssertTrue(body.contains(".isLatest("), "\(file) \(function) never asks it")
        }
    }
}
