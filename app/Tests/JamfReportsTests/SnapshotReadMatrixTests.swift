import XCTest
@testable import JamfReports

/// The read seam's matrix for the four Jamf Protect kinds: one input state per row, one case out
/// (the read-seam review, section D). Rows 5 and 12 (an older file standing in on purpose, rows
/// that did not decode) are not Protect behaviour yet, and row 11 (a refused data folder) is the
/// Protect loader's own (`ProtectDashboardUnreadableTests`). A size refusal is `.unreadable`
/// until the failure type grows `.tooLarge`.
@MainActor
final class SnapshotReadMatrixTests: XCTestCase {
    /// A read with its rows counted, so one table serves all four row types.
    private enum Outcome: Equatable {
        case notCollected
        case notRead(PostureReadFailure)
        case rows(Int)

        init<Row>(_ read: SnapshotRead<[Row]>) {
            switch read {
            case .notCollected: self = .notCollected
            case .notRead(let failure): self = .notRead(failure)
            case .value(let rows): self = .rows(rows.count)
            }
        }
    }

    private struct Result {
        let file: URL?
        let outcome: Outcome
    }

    private func result<Row>(_ newest: (file: URL?, read: SnapshotRead<[Row]>)) -> Result {
        Result(file: newest.file, outcome: Outcome(newest.read))
    }

    private func readNewest(_ kind: SnapshotKindRow, in dir: URL) -> Result {
        switch kind.name {
        case "protect-overview":
            return result(kind.readNewest(ProtectOverviewItem.self, in: dir))
        case "protect-alerts":
            return result(kind.readNewest(ProtectAlertRow.self, in: dir))
        case "protect-computers":
            return result(kind.readNewest(ProtectComputerRow.self, in: dir))
        default:
            // A fifth row would be decoded as plans and still pass, so say so.
            XCTAssertEqual(kind.name, "protect-plans", "no row type for \(kind.name)")
            return result(kind.readNewest(ProtectPlanRow.self, in: dir))
        }
    }

    override func tearDown() async throws {
        BoundedFile.resetSizeRefusals()
    }

    private func dataDir() throws -> URL {
        // The picker lists a kind folder by its real path, so the root is the real one too.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .resolvingSymlinksInPath()
            .appendingPathComponent("JRC-SnapshotRead-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @discardableResult
    private func write(
        _ kind: SnapshotKindRow, _ text: String, in dir: URL, secondsAgo: Double = 3600
    ) throws -> URL {
        let folder = dir.appendingPathComponent(kind.name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-secondsAgo))
        let url = folder.appendingPathComponent("\(kind.name)_\(stamp).json")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// A link at `secondsAgo` in the kind's folder, to `target`.
    private func link(
        _ kind: SnapshotKindRow, to target: URL, in dir: URL, secondsAgo: Double
    ) throws {
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-secondsAgo))
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent(kind.name)
                .appendingPathComponent("\(kind.name)_\(stamp).json"),
            withDestinationURL: target)
    }

    /// Each state, for every kind, in a folder of its own.
    private func eachKind(_ body: (SnapshotKindRow, URL) throws -> Void) throws {
        for kind in SnapshotKindRow.protect { try body(kind, try dataDir()) }
    }

    func testNothingThereIsNotCollectedWhetherTheFolderIsMissingOrEmpty() throws {
        try eachKind { kind, dir in
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .notCollected, kind.name)
            try FileManager.default.createDirectory(
                at: dir.appendingPathComponent(kind.name), withIntermediateDirectories: true)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .notCollected, kind.name)
        }
    }

    func testAnEmptyListIsAMeasuredZeroAndNullIsNoRowsForTheseKinds() throws {
        // jamf-cli ends its output with a newline, so a saved null may carry one.
        for (text, rows) in [("[]", 0), ("null", 0), ("null\n", 0),
                             (#"[{"uuid": "U-1"}, {"uuid": "U-2"}]"#, 2)] {
            try eachKind { kind, dir in
                try write(kind, text, in: dir)
                XCTAssertEqual(
                    readNewest(kind, in: dir).outcome, .rows(rows), "\(kind.name) \(text)")
            }
        }
    }

    func testAFileThatIsNotAListOfRowsIsDamagedAndNamesItself() throws {
        // Truncated, empty, an object, a scalar, rows that are not objects and one bad element.
        for text in [
            #"{"truncated"#, "", "{}", "3", #""text""#, "[1, 2]", #"[{"uuid": "U-1"}, 7]"#,
        ] {
            try eachKind { kind, dir in
                let file = try write(kind, text, in: dir)
                let result = readNewest(kind, in: dir)
                XCTAssertEqual(
                    result.outcome, .notRead(.damaged(file.lastPathComponent)),
                    "\(kind.name) \(text)")
                XCTAssertEqual(result.file, file, "a damaged file is still the kind's newest")
            }
        }
    }

    /// The picker takes the newest regular file; a damaged one is not replaced by an older good
    /// one, and a damaged older one does not matter when the newest reads.
    func testADamagedNewestIsNotReplacedByAnOlderFileAndAnOlderDamagedOneIsIgnored() throws {
        let rows = #"[{"uuid": "U-1"}]"#
        try eachKind { kind, dir in
            try write(kind, rows, in: dir, secondsAgo: 7200)
            let newest = try write(kind, "{truncated", in: dir, secondsAgo: 3600)
            let result = readNewest(kind, in: dir)
            XCTAssertEqual(result.outcome, .notRead(.damaged(newest.lastPathComponent)), kind.name)
            XCTAssertEqual(result.file, newest, kind.name)
        }
        try eachKind { kind, dir in
            try write(kind, "{truncated", in: dir, secondsAgo: 7200)
            try write(kind, rows, in: dir, secondsAgo: 3600)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .rows(1), kind.name)
        }
    }

    func testAPlainFileWhereTheFolderShouldBeIsNotReadAndIsNeverNotCollected() throws {
        try eachKind { kind, dir in
            try "not a folder".write(
                to: dir.appendingPathComponent(kind.name), atomically: true, encoding: .utf8)
            let result = readNewest(kind, in: dir)
            XCTAssertEqual(result.outcome, .notRead(.folderNotUsed), kind.name)
            XCTAssertNil(result.file, kind.name)
        }
    }

    func testALinkedKindFolderIsNotRead() throws {
        try eachKind { kind, dir in
            let real = dir.appendingPathComponent("elsewhere", isDirectory: true)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            try "[]".write(
                to: real.appendingPathComponent("\(kind.name)_20261220-120000.json"),
                atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(
                at: dir.appendingPathComponent(kind.name), withDestinationURL: real)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .notRead(.folderNotUsed), kind.name)
        }
    }

    /// A link at the newest stamp is not read, and the older regular file under it does not
    /// stand in: the kind says it could not be read, never the older figures as the latest
    /// (the same as before the seam: `ProtectReadStatePinTests`).
    func testALinkAtTheNewestStampIsNotReadAndTheOlderFileDoesNotStandIn() throws {
        try eachKind { kind, dir in
            let older = try write(kind, #"[{"uuid": "U-1"}]"#, in: dir, secondsAgo: 7200)
            try link(kind, to: older, in: dir, secondsAgo: 60)
            let result = readNewest(kind, in: dir)
            XCTAssertEqual(result.outcome, .notRead(.folderNotUsed), kind.name)
            XCTAssertNil(result.file, "\(kind.name): the older file does not date a refused kind")
        }
    }

    func testAFileOverTheSizeLimitIsNotRead() throws {
        try eachKind { kind, dir in
            let file = try write(kind, "[]", in: dir)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(BoundedFile.limit(for: file) + 1))
            try handle.close()
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .notRead(.unreadable), kind.name)
        }
    }

    /// `read(_:file:)` decides from the read's own error: a file that is gone is nothing
    /// collected; a link swapped in after the pick, or a kind folder that became a link, is
    /// not a missing file.
    func testTheDirectReadTellsAGoneFileFromARefusedOne() throws {
        let kind = SnapshotKindRow.protectAlerts
        let dir = try dataDir()
        let gone = dir.appendingPathComponent("protect-alerts/protect-alerts_20261220-120000.json")
        XCTAssertEqual(Outcome(kind.read(ProtectAlertRow.self, file: gone)), .notCollected)
        XCTAssertEqual(Outcome(kind.read(ProtectAlertRow.self, file: nil)), .notCollected)

        try FileManager.default.createDirectory(
            at: gone.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: gone, withDestinationURL: dir.appendingPathComponent("nowhere.json"))
        XCTAssertEqual(Outcome(kind.read(ProtectAlertRow.self, file: gone)), .notRead(.unreadable),
                       "a dangling link is refused, not missing")

        let real = try dataDir()
        let inside = try write(kind, "[]", in: real)
        let swapped = try dataDir()
        try FileManager.default.createSymbolicLink(
            at: swapped.appendingPathComponent("protect-alerts"),
            withDestinationURL: inside.deletingLastPathComponent())
        let viaLink = swapped.appendingPathComponent("protect-alerts/\(inside.lastPathComponent)")
        XCTAssertEqual(Outcome(kind.read(ProtectAlertRow.self, file: viaLink)),
                       .notRead(.unreadable), "a file under a linked kind folder is refused")
    }

    func testTheDirectReadOfADamagedFileIsDamagedAndTheUrlSeamNamesTheKind() throws {
        let dir = try dataDir()
        let file = try write(.protectOverview, "{truncated", in: dir)
        XCTAssertEqual(
            Outcome(SnapshotKindRow.protectOverview.read(ProtectOverviewItem.self, file: file)),
            .notRead(.damaged(file.lastPathComponent)))
        let snapshot = ProtectDashboardService.load(
            overviewURL: file, alertsURL: nil, computersURL: nil)
        XCTAssertEqual(snapshot.unreadableKinds, ["protect-overview"])
        XCTAssertFalse(snapshot.isDetected)
    }

    /// No Protect row is strict about `null` today, so the strict branch is held here for the
    /// kinds that join with `nullIsEmpty: false`: a saved `null` is a file that is not a list.
    func testARowThatIsStrictAboutNullReadsNullAsDamaged() throws {
        let strict = SnapshotKindRow(name: "protect-alerts", nullIsEmpty: false)
        let dir = try dataDir()
        let file = try write(strict, "null", in: dir)
        XCTAssertEqual(strict.readNewest(ProtectAlertRow.self, in: dir).file, file)
        XCTAssertEqual(
            Outcome(strict.readNewest(ProtectAlertRow.self, in: dir).read),
            .notRead(.damaged(file.lastPathComponent)))
        try write(strict, "[]", in: dir, secondsAgo: 60)
        XCTAssertEqual(Outcome(strict.readNewest(ProtectAlertRow.self, in: dir).read), .rows(0))
    }

    func testMeasuredIsNilUnlessRowsWereRead() {
        let none = SnapshotRead<[Int]>.notCollected
        let failed = SnapshotRead<[Int]>.notRead(.unreadable)
        let zero = SnapshotRead<[Int]>.value([])
        XCTAssertNil(none.measured)
        XCTAssertNil(failed.measured)
        XCTAssertEqual(zero.measured, [], "a measured zero is not nil")
        XCTAssertEqual(failed.failure, .unreadable)
        XCTAssertNil(zero.failure)
        XCTAssertEqual(zero, .value([]))
    }

    /// A row's name is the folder a Protect collect writes, so a typo reads as "not collected".
    func testEveryProtectRowNamesAKindTheProtectCollectWrites() {
        let written = Set(ReportEngine.protectCommandMatrix(profile: "p").map(\.kind))
        for kind in SnapshotKindRow.protect {
            XCTAssertTrue(written.contains(kind.name), kind.name)
        }
        XCTAssertEqual(Set(SnapshotKindRow.protect.map(\.name)).count, 4)
    }
}
