import ArgumentParser
import XCTest
@testable import JamfReports

final class ScheduleCommandsTests: XCTestCase {

    /// `schedules run` waits on `--tick --now`, here a stub exiting 7 or 75, and exits with it.
    func testRunExitsSevenForPartialAndSeventyFiveForQueued() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tick-stub-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let label = "com.github.tonyyo11.jamf-reports-community.alpha.daily"
        for code in [Int32(7), TickRunner.queuedExitCode] {
            let stub = dir.appendingPathComponent("tick-\(code)")
            try "#!/bin/sh\nexit \(code)\n".write(to: stub, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: stub.path)
            let spawned = await TickRunner.spawnNow(label: label, wait: true, executable: stub)
            XCTAssertEqual(spawned, code)
            XCTAssertThrowsError(
                try Schedules.Run.end(code: spawned, label: label, mode: .snapshotOnly)
            ) { XCTAssertEqual(($0 as? ExitCode)?.rawValue, code) }
        }
        XCTAssertNoThrow(try Schedules.Run.end(code: 0, label: label, mode: .snapshotOnly))
    }

    func testABackupsSevenNamesBothCases() {
        let backup = Schedules.Run.partialLine(label: "x", mode: .backup)
        XCTAssertTrue(backup.contains("jamf-cli's export was partial"), backup)
        XCTAssertTrue(backup.contains("Protect fell short"), backup)
        XCTAssertTrue(Schedules.Run.partialLine(label: "x", mode: .snapshotOnly)
            .contains("finished partial"))
    }

    func testAddBuildsARecordFromFlags() throws {
        let r = try Schedules.Add.record(
            name: "Nightly Snapshot", profile: "alpha", allProfiles: false, exclude: nil,
            mode: "snapshot-only", cadence: "Daily 06:20", tiers: "refresh,scan", disabled: false)
        XCTAssertEqual(r.label, "com.github.tonyyo11.jamf-reports-community.alpha.nightly-snapshot")
        XCTAssertEqual(r.mode, "snapshot-only")
        XCTAssertEqual(r.tiers, ["refresh", "scan"])
        XCTAssertTrue(r.enabled)
    }

    /// A list that names no tier is no list, as `--scheduled-run --tiers ,` reads it: the
    /// schedule's mode picks its tiers, not "every tier" stored in the record.
    func testAddWithAnEmptyTierListStoresNoTiers() throws {
        for list in ["", ",", " , "] {
            let r = try Schedules.Add.record(
                name: "n", profile: "alpha", allProfiles: false, exclude: nil,
                mode: "snapshot-only", cadence: "Daily 06:20", tiers: list, disabled: false)
            XCTAssertNil(r.tiers, "--tiers '\(list)'")
        }
    }

    func testAddAllProfilesWithExclusions() throws {
        let r = try Schedules.Add.record(
            name: "fleet", profile: "alpha", allProfiles: true, exclude: "dummy, sandbox",
            mode: "jamf-cli-full", cadence: "Mon 07:00", tiers: nil, disabled: true)
        XCTAssertTrue(r.allWorkspaces)
        XCTAssertEqual(r.excludedWorkspaces, ["dummy", "sandbox"])
        XCTAssertFalse(r.enabled)
        XCTAssertNil(r.tiers)
    }

    func testAddRejectsBadModeCadenceProfileOrManagedName() {
        XCTAssertThrowsError(try Schedules.Add.record(
            name: "x", profile: "alpha", allProfiles: false, exclude: nil,
            mode: "nope", cadence: "Daily 06:20", tiers: nil, disabled: false))
        XCTAssertThrowsError(try Schedules.Add.record(
            name: "x", profile: "alpha", allProfiles: false, exclude: nil,
            mode: "backup", cadence: "whenever", tiers: nil, disabled: false))
        XCTAssertThrowsError(try Schedules.Add.record(
            name: "x", profile: "Bad Profile ", allProfiles: false, exclude: nil,
            mode: "backup", cadence: "Mon 07:00", tiers: nil, disabled: false))
        XCTAssertThrowsError(try Schedules.Add.record(
            name: "managed-scan", profile: "alpha", allProfiles: true, exclude: nil,
            mode: "backup", cadence: "Mon 07:00", tiers: nil, disabled: false))
    }

    func testAddRejectsTheRetiredCSVAssistedModeNamingJamfCLIFull() {
        XCTAssertThrowsError(try Schedules.Add.record(
            name: "x", profile: "alpha", allProfiles: false, exclude: nil,
            mode: "csv-assisted", cadence: "Daily 06:20", tiers: nil, disabled: false)) {
            XCTAssertTrue("\($0)".contains("jamf-cli-full"), "\($0)")
        }
    }

    /// The spec's usage code: an unknown `--tiers` token is a mistyped word, exit 64 as for
    /// `collect --tiers`, not the 1 of a refused schedule. `run()` ends the process for the
    /// refusals it words itself (`Invalid`), so a bad token must leave it as the thrown error.
    func testAddWithAnUnknownTierTokenThrowsUsageForExitSixtyFour() async throws {
        let add = try Schedules.Add.parse([
            "--name", "nightly", "--profile", "alpha", "--mode", "snapshot-only",
            "--cadence", "Daily 06:20", "--tiers", "bogus",
        ])
        do {
            try await add.run()
            XCTFail("an unknown tier must not save a schedule")
        } catch {
            XCTAssertTrue(error is ValidationError, "\(error)")
            XCTAssertEqual(CLIRun.failure(for: error)?.code, 64)
        }
    }

    /// `schedules run`, the Schedules screen, and the health-card button all
    /// branch on this exact value to say "queued" instead of reporting a run
    /// that has not happened. It is a shared contract, not an internal detail.
    func testQueuedExitCodeIsTempFail() {
        XCTAssertEqual(TickRunner.queuedExitCode, 75)
    }

    func testSchedulesIsAKnownSubcommand() {
        XCTAssertTrue(JamfReportsCLI.isKnownSubcommand("schedules"))
    }
}
