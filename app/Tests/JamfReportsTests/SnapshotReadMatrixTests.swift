import XCTest
@testable import JamfReports

/// The read seam's matrix for the four Jamf Protect kinds: one input state per row, one case out
/// (the read-seam review, section D). Rows 5 and 12 (an older file standing in, rows that did
/// not decode) are not Protect behaviour yet, and row 11 (a refused data folder) is the Protect
/// loader's own (`ProtectDashboardUnreadableTests`). A size refusal is `.unreadable` until the
/// failure type grows `.tooLarge`.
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

    private func readNewest(
        _ kind: SnapshotKindRow, in dir: URL
    ) -> (file: URL?, outcome: Outcome) {
        switch kind {
        case .protectOverview:
            let result = kind.readNewest(ProtectOverviewItem.self, in: dir)
            return (result.file, Outcome(result.read))
        case .protectAlerts:
            let result = kind.readNewest(ProtectAlertRow.self, in: dir)
            return (result.file, Outcome(result.read))
        case .protectComputers:
            let result = kind.readNewest(ProtectComputerRow.self, in: dir)
            return (result.file, Outcome(result.read))
        default:
            let result = kind.readNewest(ProtectPlanRow.self, in: dir)
            return (result.file, Outcome(result.read))
        }
    }

    override func tearDown() async throws {
        BoundedFile.resetSizeRefusals()
    }

    private func dataDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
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
        try eachKind { kind, dir in
            try write(kind, "[]", in: dir)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .rows(0), kind.name)
        }
        try eachKind { kind, dir in
            try write(kind, "null", in: dir)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .rows(0), kind.name)
        }
        try eachKind { kind, dir in
            try write(kind, #"[{"uuid": "U-1"}, {"uuid": "U-2"}]"#, in: dir)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .rows(2), kind.name)
        }
    }

    func testAFileThatIsNotAListOfRowsIsDamagedAndNamesItself() throws {
        // Truncated, an object, a scalar, and rows that are not objects: the file is not read.
        for text in [#"{"truncated"#, "{}", "3", #""text""#, "[1, 2]"] {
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

    func testAPlainFileWhereTheFolderShouldBeIsNotReadAndIsNotCollectedNever() throws {
        try eachKind { kind, dir in
            try "not a folder".write(
                to: dir.appendingPathComponent(kind.name), atomically: true, encoding: .utf8)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .notRead(.folderNotUsed), kind.name)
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
    /// stand in: the kind says it could not be read, never the older figures as the latest.
    func testALinkAtTheNewestStampIsNotReadAndTheOlderFileDoesNotStandIn() throws {
        try eachKind { kind, dir in
            let older = try write(kind, "[]", in: dir, secondsAgo: 7200)
            let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-60))
            try FileManager.default.createSymbolicLink(
                at: older.deletingLastPathComponent()
                    .appendingPathComponent("\(kind.name)_\(stamp).json"),
                withDestinationURL: older)
            XCTAssertEqual(readNewest(kind, in: dir).outcome, .notRead(.folderNotUsed), kind.name)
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

    /// The URL seam: a file that is not there is nothing collected, not a file that failed.
    func testAFileGoneBeforeTheReadIsNotCollected() throws {
        let gone = try dataDir()
            .appendingPathComponent("protect-alerts/protect-alerts_20261220-120000.json")
        let alerts = SnapshotKindRow.protectAlerts
        XCTAssertEqual(Outcome(alerts.read(ProtectAlertRow.self, file: gone)), .notCollected)
        XCTAssertEqual(Outcome(alerts.read(ProtectAlertRow.self, file: nil)), .notCollected)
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
