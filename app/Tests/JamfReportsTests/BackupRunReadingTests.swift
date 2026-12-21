import XCTest
@testable import JamfReports

/// What the Back up now pill says about a finished run (`BackupRunReading`), decided from the
/// same watcher and `RunOutcome.backup` the CLI records its outcome with.
final class BackupRunReadingTests: XCTestCase {
    private func reading(exit: Int32, lines: [String]) -> BackupRunReading {
        let honesty = CollectHonestyWatcher()
        lines.forEach(honesty.observe)
        return .of(exit: exit, honesty: honesty)
    }

    func testAJamfProPartHeldBackReadsPartialForEveryHeldKind() {
        for kind in [ProBackup.SkipKind.asking, .awaitingConfirmation, .unreadable] {
            XCTAssertTrue(kind.makesRunPartial)
            XCTAssertEqual(
                reading(exit: 0, lines: ["[info] backing up", ProBackup.partialLine(for: kind)]),
                .partial, "\(kind) exits 0 and must not read as EXIT 0")
        }
    }

    func testTheReadingIsTheOutcomeTheCLIRecords() {
        for kind in [ProBackup.SkipKind.asking, .awaitingConfirmation, .unreadable] {
            let honesty = CollectHonestyWatcher()
            honesty.observe(ProBackup.partialLine(for: kind))
            XCTAssertEqual(
                RunOutcome.backup(code: 0, keptNothing: true, incomplete: honesty.incomplete),
                .partial)
            XCTAssertEqual(BackupRunReading.of(exit: 0, honesty: honesty), .partial)
        }
    }

    func testAnyOtherPartialMarkerReadsPartialToo() {
        XCTAssertEqual(
            reading(exit: 0, lines: ["[partial] Jamf Protect was not backed up"]), .partial)
    }

    func testARunWithNoMarkerKeepsItsExitCode() {
        XCTAssertEqual(reading(exit: 0, lines: ["[info] backup complete"]), .exit(0))
        XCTAssertEqual(reading(exit: 0, lines: []), .exit(0))
    }

    func testTheOperatorsNoIsNotPartial() {
        XCTAssertFalse(ProBackup.SkipKind.declined.makesRunPartial)
        XCTAssertEqual(reading(exit: 0, lines: ["[info] Jamf Pro not backed up (a no)"]), .exit(0))
    }

    func testANonZeroExitKeepsItsNumberWithOrWithoutTheMarker() {
        XCTAssertEqual(reading(exit: 1, lines: []), .exit(1))
        XCTAssertEqual(
            reading(exit: 7, lines: [ProBackup.partialLine(for: .unreadable)]), .exit(7))
        XCTAssertEqual(reading(exit: -2, lines: []), .exit(-2))
    }
}
