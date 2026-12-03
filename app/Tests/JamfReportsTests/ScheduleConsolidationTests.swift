import os
import XCTest
@testable import JamfReports

final class ScheduleConsolidationTests: XCTestCase {
    private let prefix = LaunchAgentWriter.labelPrefix

    private func schedule(_ label: String, profile: String = "alpha") -> Schedule {
        Schedule(
            name: label.components(separatedBy: ".").last ?? label, profile: profile,
            schedule: "Daily 06:20", cadence: "custom", mode: .jamfCLIFull, next: "—",
            last: "—", lastStatus: .ok, artifacts: [], enabled: true, launchAgentLabel: label)
    }

    func testOnlyImportedPlistsStillOnDiskAreCandidates() {
        let imported = schedule("\(prefix).alpha.nightly")
        let notImported = schedule("\(prefix).alpha.weird")
        let managed = schedule("\(prefix).multi.managed-scan", profile: "")
        let out = ScheduleConsolidation.stillLoaded(
            installed: [imported, notImported, managed],
            storeLabels: ["\(prefix).alpha.nightly"],
            fileNames: ["\(prefix).alpha.nightly.plist", "\(prefix).alpha.weird.plist"])
        XCTAssertEqual(out.map(\.label), ["\(prefix).alpha.nightly"])
        XCTAssertEqual(out.first?.coveredBy, "the JamfReports background item")
    }

    func testNoPlistsNoCandidates() {
        XCTAssertTrue(ScheduleConsolidation.stillLoaded(
            installed: [], storeLabels: ["x"], fileNames: []).isEmpty)
    }

    /// The retire reads `<label>.plist` only, so a plist under another name is not offered
    /// (Config Doctor still names it).
    func testAPlistUnderAnotherFileNameIsNotOffered() {
        let label = "\(prefix).alpha.nightly"
        let out = ScheduleConsolidation.stillLoaded(
            installed: [schedule(label)], storeLabels: [label],
            fileNames: ["\(prefix).alpha.nightly-copy.plist"])
        XCTAssertEqual(out, [])
    }

    /// The card's Retire takes a hold of its own, so it never runs inside a report's hold.
    @MainActor
    func testRetireIsRefusedWhileAReportIsBeingGenerated() async throws {
        _ = useTemporaryTickLock()
        let removed = OSAllocatedUnfairLock(initialState: false)
        do {
            try await CLIBridge.holdingGenerate {
                _ = try await ScheduleConsolidation.retire(["x"]) { labels in
                    removed.withLock { $0 = true }
                    return LaunchAgentService.ConsolidationRemovalResult(
                        removed: labels, rejected: [], archiveDir: nil)
                }
            }
            XCTFail("the retire ran inside the report's hold")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .generateInProgress)
        }
        XCTAssertFalse(removed.withLock { $0 })
    }

    @MainActor
    func testRetireIsRefusedWhileACollectRunsOrATickHoldsTheLock() async throws {
        let lock = useTemporaryTickLock()
        let removed = OSAllocatedUnfairLock(initialState: false)
        let remove: @Sendable ([String]) -> LaunchAgentService.ConsolidationRemovalResult = {
            removed.withLock { $0 = true }
            return LaunchAgentService.ConsolidationRemovalResult(
                removed: $0, rejected: [], archiveDir: nil)
        }
        do {
            try await CLIBridge.holdingTickLock {
                _ = try await ScheduleConsolidation.retire(["x"], remove: remove)
            }
            XCTFail("the retire ran inside a collect's hold")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .collectInProgress)
        }
        guard case .acquired(let tick) = lock.claim(pid: 4242) else {
            return XCTFail("the test could not take the lock")
        }
        defer { tick.release() }
        do {
            _ = try await ScheduleConsolidation.retire(["x"], remove: remove)
            XCTFail("the retire ran while a tick held the lock")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .tickLockHeld)
        }
        XCTAssertFalse(removed.withLock { $0 })
    }
}
