import XCTest
@testable import JamfReports

/// What the Jamf Protect load says about each kind it could not read. These passed on `development`
/// before the read moved onto `SnapshotRead` and pass after it: the same folders read the same.
/// A plain file where a kind folder should be (layer 49 entry 1) is an unreadable kind, not "not
/// collected"; a damaged file still dates its kind; neither a damaged newest file nor a link at the
/// newest stamp is replaced by an older one; the agent baselines
/// (`protect-signature-versions` and `protect-installer`) are unreadable kinds beside the four
/// the dashboard decodes, and `protectAgentFigures` reads them.
@MainActor
final class ProtectReadStatePinTests: XCTestCase {
    private static let kinds = [
        "protect-overview", "protect-alerts", "protect-computers", "protect-plans",
    ]

    private func dataDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ProtectPin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The refusal record is process-wide: leave none for a later class.
        addTeardownBlock {
            BoundedFile.resetSizeRefusals()
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func write(
        _ kind: String, in dir: URL, at date: Date, text: String = "[]"
    ) throws -> URL {
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(kind)_\(GoldenFleetClock.stamp(date)).json")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Every protect kind readable as an empty list, except `except`.
    private func collect(except: String? = nil, in dir: URL, at date: Date) throws {
        for kind in Self.kinds where kind != except { _ = try write(kind, in: dir, at: date) }
    }

    func testAPlainFileWhereAKindFolderShouldBeIsThatKindUnreadableAndNothingElse() throws {
        for kind in Self.kinds {
            let dir = try dataDir()
            try collect(except: kind, in: dir, at: Date().addingTimeInterval(-3600))
            try "not a folder".write(
                to: dir.appendingPathComponent(kind), atomically: true, encoding: .utf8)
            let snapshot = ProtectDashboardService.load(dataDir: dir)
            XCTAssertEqual(snapshot.unreadableKinds, [kind], kind)
            XCTAssertNil(snapshot.loadError, kind)
            XCTAssertTrue(snapshot.isDetected, "the other three read: \(kind)")
        }
    }

    func testALinkAtTheNewestStampIsThatKindUnreadable() throws {
        for kind in Self.kinds {
            let dir = try dataDir()
            try collect(except: kind, in: dir, at: Date().addingTimeInterval(-3600))
            let older = try write(kind, in: dir, at: Date().addingTimeInterval(-7200))
            let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-60))
            let link = older.deletingLastPathComponent()
                .appendingPathComponent("\(kind)_\(stamp).json")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: older)
            let snapshot = ProtectDashboardService.load(dataDir: dir)
            XCTAssertEqual(snapshot.unreadableKinds, [kind], kind)
            XCTAssertTrue(snapshot.isDetected, kind)
        }
    }

    /// A link at the newest stamp is that kind's file: it is refused and the older regular file
    /// under it is not shown in its place (the banner names the kind, the page has no rows).
    func testALinkAtTheNewestStampIsNotReplacedByTheOlderFile() throws {
        let dir = try dataDir()
        try collect(except: "protect-computers", in: dir, at: Date().addingTimeInterval(-3600))
        let older = try write(
            "protect-computers", in: dir, at: Date().addingTimeInterval(-7200),
            text: #"[{"uuid": "U-1", "hostName": "mac-1"}]"#)
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-60))
        try FileManager.default.createSymbolicLink(
            at: older.deletingLastPathComponent().appendingPathComponent(
                "protect-computers_\(stamp).json"),
            withDestinationURL: older)
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertEqual(snapshot.unreadableKinds, ["protect-computers"])
        XCTAssertEqual(snapshot.totalComputers, 0, "the older file's row is not shown")
        XCTAssertNil(snapshot.sourceDates["protect-computers"],
                     "the older file does not date a kind whose newest was refused")
    }

    /// The same when the link points outside the kind's folder: refused as a planted entry, with
    /// no rows, no date and the older file's figures not shown.
    func testALinkAtTheNewestStampPointingOutsideTheFolderIsRefusedToo() throws {
        let dir = try dataDir()
        try collect(except: "protect-computers", in: dir, at: Date().addingTimeInterval(-3600))
        let older = try write(
            "protect-computers", in: dir, at: Date().addingTimeInterval(-7200),
            text: #"[{"uuid": "U-1", "hostName": "mac-1"}]"#)
        let outside = dir.deletingLastPathComponent()
            .appendingPathComponent("outside-\(UUID().uuidString).json")
        try #"[{"uuid": "U-9"}]"#.write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-60))
        try FileManager.default.createSymbolicLink(
            at: older.deletingLastPathComponent().appendingPathComponent(
                "protect-computers_\(stamp).json"),
            withDestinationURL: outside)
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertEqual(snapshot.unreadableKinds, ["protect-computers"])
        XCTAssertEqual(snapshot.totalComputers, 0)
        XCTAssertNil(snapshot.sourceDates["protect-computers"])
    }

    /// A newest file that is regular but damaged is that kind's file: the older good one is not
    /// read in its place.
    func testADamagedNewestFileIsNotReplacedByTheOlderOne() throws {
        let dir = try dataDir()
        _ = try write("protect-computers", in: dir, at: Date().addingTimeInterval(-7200),
                      text: #"[{"uuid": "U-1"}]"#)
        let damaged = try write(
            "protect-computers", in: dir, at: Date().addingTimeInterval(-3600),
            text: "{\"truncated")
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertEqual(snapshot.unreadableKinds, ["protect-computers"])
        XCTAssertEqual(snapshot.totalComputers, 0)
        XCTAssertEqual(snapshot.sourceFile, damaged)
    }

    func testADamagedFileStillDatesItsKindAndTheSnapshot() throws {
        let dir = try dataDir()
        _ = try write("protect-computers", in: dir, at: Date().addingTimeInterval(-7200))
        let damaged = try write(
            "protect-alerts", in: dir, at: Date().addingTimeInterval(-3600), text: "{\"truncated")
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertEqual(snapshot.unreadableKinds, ["protect-alerts"])
        XCTAssertNotNil(snapshot.sourceDates["protect-alerts"], "the chip row dates what is there")
        XCTAssertEqual(snapshot.sourceFile, damaged, "the newest file is the damaged one")
        XCTAssertNotNil(snapshot.snapshotDate)
        XCTAssertTrue(snapshot.isDetected, "computers read")
    }

    /// The page's date is the data's: a damaged file keeps its date for its own kind and gives
    /// the page none.
    func testAFileThatWasNotReadDoesNotDateThePage() throws {
        let dir = try dataDir()
        let older = try write("protect-computers", in: dir, at: Date().addingTimeInterval(-7200),
                              text: #"[{"uuid": "U-1"}]"#)
        let damaged = try write(
            "protect-alerts", in: dir, at: Date().addingTimeInterval(-3600), text: "{\"truncated")
        let mixed = ProtectDashboardService.load(dataDir: dir)
        XCTAssertNotEqual(mixed.snapshotDate, FileManager.snapshotDate(of: damaged))
        XCTAssertEqual(mixed.snapshotDate, FileManager.snapshotDate(of: older))

        let lone = try dataDir()
        let only = try write(
            "protect-computers", in: lone, at: Date().addingTimeInterval(-3600),
            text: "{\"truncated")
        let unread = ProtectDashboardService.load(dataDir: lone)
        XCTAssertNil(unread.snapshotDate)
        XCTAssertEqual(unread.sourceDates["protect-computers"], FileManager.snapshotDate(of: only))
        XCTAssertEqual(unread.screenRead.measured?.unreadableKinds, ["protect-computers"],
                       "the page is drawn and says so, not the never-collected state")
    }

    func testAnObjectOrAScalarWhereAListShouldBeIsUnreadableAndNullIsNoRows() throws {
        for (text, unreadable) in [("{}", true), ("3", true), ("\"x\"", true), ("null", false)] {
            let dir = try dataDir()
            let hourAgo = Date().addingTimeInterval(-3600)
            _ = try write("protect-alerts", in: dir, at: hourAgo, text: text)
            let snapshot = ProtectDashboardService.load(dataDir: dir)
            XCTAssertEqual(snapshot.unreadableKinds, unreadable ? ["protect-alerts"] : [], text)
            XCTAssertEqual(snapshot.isDetected, !unreadable, text)
        }
    }

    func testTheAgentBaselinesAreUnreadableKindsBesideTheFourThatDecode() throws {
        let dir = try dataDir()
        let now = Date().addingTimeInterval(-3600)
        _ = try write("protect-computers", in: dir, at: now,
                      text: #"[{"uuid":"U-1","hostName":"mac-1","serial":"S1"}]"#)
        _ = try write(
            ReportEngine.protectSignatureVersionsKind, in: dir, at: now, text: "{\"truncated")
        try "not a folder".write(
            to: dir.appendingPathComponent(ReportEngine.protectInstallerKind),
            atomically: true, encoding: .utf8)
        _ = try write("protect-alerts", in: dir, at: now, text: "{\"truncated")
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertEqual(
            snapshot.unreadableKinds,
            ["protect-alerts", ReportEngine.protectSignatureVersionsKind,
             ReportEngine.protectInstallerKind])
        // protectAgentFigures reads them: a baseline that cannot be read is no share.
        let landed: Set<String> = [
            "protect-computers", ReportEngine.protectSignatureVersionsKind,
            ReportEngine.protectInstallerKind,
        ]
        let agent = try XCTUnwrap(ReportEngine.protectAgentFigures(snapshot, landed: landed))
        XCTAssertNil(agent.signaturesBehind)
        XCTAssertNil(agent.agentBehind)
        XCTAssertNotNil(agent.disconnected, "the computers file read")
    }
}
