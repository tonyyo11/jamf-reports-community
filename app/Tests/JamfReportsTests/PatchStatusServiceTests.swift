import XCTest
import SwiftUI
@testable import JamfReports

/// Tests for the PatchStatusService and PatchView. Confirms the service can
/// decode jamf-cli patch-status JSON shapes and compute aggregate metrics,
/// and that the view instantiates without crashing in both demo and live modes.
@MainActor
final class PatchStatusServiceTests: XCTestCase {

    func testPatchViewInstantiatesInDemoMode() throws {
        let workspace = WorkspaceStore()
        workspace.profile = "test"
        workspace.demoMode = true

        _ = PatchView().environment(workspace)
    }

    func testPatchViewInstantiatesOutsideDemoMode() throws {
        let workspace = WorkspaceStore()
        workspace.profile = "test"
        workspace.demoMode = false

        _ = PatchView().environment(workspace)
    }

    // MARK: - Service decode parity

    func testPatchStatusServiceDecodeParity() throws {
        let titlesJSON = """
        [
          {"title": "Firefox", "id": "123", "on_latest": 80, "on_other": 20,
           "total": 100, "latest": "132.0", "compliance_pct": "80%"},
          {"title": "Chrome", "id": "124", "on_latest": 45, "on_other": 55,
           "total": 100, "latest": "131.0", "compliance_pct": "45%"},
          {"title": "Office", "id": "125", "on_latest": 95, "on_other": 5,
           "total": 100, "latest": "16.91", "compliance_pct": "95%"}
        ]
        """

        let failuresJSON = """
        [
          {"policy": "Firefox", "policy_id": "123", "device": "Mac-001",
           "device_id": "1001", "status_date": "2025-01-08", "attempt": 2,
           "last_action": "Failed", "serial": "ABC123", "os_version": "15.4.1",
           "username": "jdoe"},
          {"policy": "Chrome", "policy_id": "124", "device": "Mac-002",
           "device_id": "1002", "status_date": "2025-01-07", "attempt": 1,
           "last_action": "Retrying", "serial": "XYZ789", "os_version": "14.7.5",
           "username": "asmith"},
          {"policy": "Firefox", "policy_id": "123", "device": "Mac-003",
           "device_id": "1003", "status_date": "2025-01-06", "attempt": 3,
           "last_action": "Download Failed", "serial": "DEF456", "os_version": "15.4.1",
           "username": ""}
        ]
        """

        let tmp = FileManager.default.temporaryDirectory
        let titlesURL = tmp.appendingPathComponent("titles-\(UUID().uuidString).json")
        let failuresURL = tmp.appendingPathComponent("failures-\(UUID().uuidString).json")

        try Data(titlesJSON.utf8).write(to: titlesURL)
        try Data(failuresJSON.utf8).write(to: failuresURL)
        defer {
            try? FileManager.default.removeItem(at: titlesURL)
            try? FileManager.default.removeItem(at: failuresURL)
        }

        let snapshot = try XCTUnwrap(PatchStatusService.load(from: titlesURL, failuresURL: failuresURL))

        // Title counts
        XCTAssertEqual(snapshot.totalTitles, 3)
        XCTAssertEqual(snapshot.compliantTitleCount, 1, "Only Office at 95%")
        XCTAssertEqual(snapshot.failingTitleCount, 1, "Only Chrome at 45%")

        // Fleet compliance: weighted average
        // Firefox: 80% × 100 devices = 8000
        // Chrome: 45% × 100 devices = 4500
        // Office: 95% × 100 devices = 9500
        // Total: 22000 / 300 = 73.33%
        XCTAssertEqual(try XCTUnwrap(snapshot.fleetCompliancePct), 73.33, accuracy: 0.01)

        // Failure counts
        XCTAssertEqual(snapshot.failures.count, 3)
        XCTAssertEqual(snapshot.devicesWithFailures, 3, "3 unique device IDs")

        let failing = try XCTUnwrap(snapshot.failingDevicesByTitle)
        XCTAssertEqual(failing["Firefox"], 2, "2 Firefox failures")
        XCTAssertEqual(failing["Chrome"], 1, "1 Chrome failure")
        XCTAssertEqual(failing["Office"], nil, "No Office failures")
    }

    /// Prod shape: jamf-cli 1.28 and 1.29 write `attempt` as text. A strict Int
    /// decode dropped the whole array and Patch read "Devices with Failures: 0".
    func testFailingDevicesFallBackToTheNameWhenTheIdIsEmpty() throws {
        let failuresJSON = """
        [
          {"policy": "Firefox", "device": "Mac-001", "device_id": ""},
          {"policy": "Firefox", "device": "Mac-001", "device_id": ""},
          {"policy": "Firefox", "device": "Mac-002", "device_id": ""}
        ]
        """
        let tmp = FileManager.default.temporaryDirectory
        let titlesURL = tmp.appendingPathComponent("titles-\(UUID().uuidString).json")
        let failuresURL = tmp.appendingPathComponent("failures-\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: titlesURL)
        try Data(failuresJSON.utf8).write(to: failuresURL)
        defer {
            try? FileManager.default.removeItem(at: titlesURL)
            try? FileManager.default.removeItem(at: failuresURL)
        }
        let snapshot = try XCTUnwrap(
            PatchStatusService.load(from: titlesURL, failuresURL: failuresURL))
        XCTAssertEqual(snapshot.devicesWithFailures, 2, "two devices, not one empty id")
    }

    func testFailureRowsDecodeWhenAttemptIsText() throws {
        let failuresJSON = """
        [
          {"policy": "Firefox", "policy_id": "123", "device": "Mac-001",
           "device_id": "1001", "status_date": "2026-09-09", "attempt": "3",
           "last_action": "Retrying", "serial": "ABC123", "os_version": "26.0",
           "username": "jdoe"},
          {"policy": "Firefox", "policy_id": "123", "device": "Mac-002",
           "device_id": "1002", "status_date": "2026-09-09", "attempt": "",
           "last_action": "Failed", "serial": "DEF456", "os_version": "26.0",
           "username": ""}
        ]
        """
        let tmp = FileManager.default.temporaryDirectory
        let titlesURL = tmp.appendingPathComponent("titles-\(UUID().uuidString).json")
        let failuresURL = tmp.appendingPathComponent("failures-\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: titlesURL)
        try Data(failuresJSON.utf8).write(to: failuresURL)
        defer {
            try? FileManager.default.removeItem(at: titlesURL)
            try? FileManager.default.removeItem(at: failuresURL)
        }

        let snapshot = try XCTUnwrap(
            PatchStatusService.load(from: titlesURL, failuresURL: failuresURL))
        XCTAssertEqual(snapshot.failures.map(\.attempt), [3, nil])
        XCTAssertEqual(snapshot.devicesWithFailures, 2)
    }

    /// The same lesson for the other fields: ids as JSON numbers, or a row with
    /// no username, cost that field and never the whole failures array.
    func testFailureRowsDecodeWithNumericIdsAndAMissingField() throws {
        let failuresJSON = """
        [
          {"policy": "Firefox", "policy_id": 123, "device": "Mac-001",
           "device_id": 1001, "status_date": "2026-09-09", "attempt": 3,
           "last_action": "Retrying", "serial": "ABC123", "os_version": "26.0",
           "username": "jdoe"},
          {"policy": "Firefox", "policy_id": 123, "device": "Mac-002",
           "device_id": 1002, "status_date": "2026-09-09", "attempt": 1,
           "last_action": "Failed", "serial": "DEF456", "os_version": "26.0"}
        ]
        """
        let tmp = FileManager.default.temporaryDirectory
        let titlesURL = tmp.appendingPathComponent("titles-\(UUID().uuidString).json")
        let failuresURL = tmp.appendingPathComponent("failures-\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: titlesURL)
        try Data(failuresJSON.utf8).write(to: failuresURL)
        defer {
            try? FileManager.default.removeItem(at: titlesURL)
            try? FileManager.default.removeItem(at: failuresURL)
        }

        let snapshot = try XCTUnwrap(
            PatchStatusService.load(from: titlesURL, failuresURL: failuresURL))
        XCTAssertEqual(snapshot.failures.count, 2, "both rows must decode")
        XCTAssertEqual(snapshot.failures.map(\.policyId), ["123", "123"])
        XCTAssertEqual(snapshot.failures.map(\.deviceId), ["1001", "1002"])
        XCTAssertEqual(snapshot.failures.map(\.username), ["jdoe", ""])
        XCTAssertEqual(snapshot.failures.map(\.id), ["1001-123", "1002-123"])
    }

    func testEmptyInputHandling() throws {
        let emptyTitlesJSON = "[]"
        let emptyFailuresJSON = "[]"

        let tmp = FileManager.default.temporaryDirectory
        let titlesURL = tmp.appendingPathComponent("empty-titles-\(UUID().uuidString).json")
        let failuresURL = tmp.appendingPathComponent("empty-failures-\(UUID().uuidString).json")

        try Data(emptyTitlesJSON.utf8).write(to: titlesURL)
        try Data(emptyFailuresJSON.utf8).write(to: failuresURL)
        defer {
            try? FileManager.default.removeItem(at: titlesURL)
            try? FileManager.default.removeItem(at: failuresURL)
        }

        let snapshot = try XCTUnwrap(PatchStatusService.load(from: titlesURL, failuresURL: failuresURL))

        XCTAssertEqual(snapshot.totalTitles, 0)
        XCTAssertEqual(snapshot.compliantTitleCount, 0)
        XCTAssertEqual(snapshot.failingTitleCount, 0)
        XCTAssertNil(snapshot.fleetCompliancePct, "no title has devices: no figure, not 0%")
        XCTAssertEqual(snapshot.devicesWithFailures, 0)
        XCTAssertEqual(snapshot.failingDevicesByTitle, [:], "a scan with no rows: 0, not a dash")
    }

    func testTheFailuresTileShowsADashAndTheReasonWithoutAScan() {
        XCTAssertEqual(PatchView.failuresTile(nil, unreadable: false).value, "—")
        XCTAssertEqual(PatchView.failuresTile(nil, unreadable: false).sub, "Failure scan not run")
        XCTAssertEqual(
            PatchView.failuresTile(0, unreadable: false).value, "0", "a scan that found none: 0")
        XCTAssertEqual(PatchView.failuresTile(0, unreadable: false).sub, "Requiring attention")
        XCTAssertEqual(PatchView.failuresTile(12, unreadable: false).value, "12")
    }

    func testAFailureFileThatCannotBeReadIsNotSaidToBeUnrun() throws {
        let titlesJSON = """
        [{"title": "Firefox", "id": "1", "on_latest": 5, "on_other": 5, "total": 10,
          "latest": "132.0", "compliance_pct": "50%"}]
        """
        let tmp = FileManager.default.temporaryDirectory
        let titlesURL = tmp.appendingPathComponent("unreadable-titles-\(UUID().uuidString).json")
        let failuresURL = tmp.appendingPathComponent("unreadable-fail-\(UUID().uuidString).json")
        try Data(titlesJSON.utf8).write(to: titlesURL)
        try Data("[{\"policy\": ".utf8).write(to: failuresURL)
        defer {
            try? FileManager.default.removeItem(at: titlesURL)
            try? FileManager.default.removeItem(at: failuresURL)
        }

        let snapshot = try XCTUnwrap(
            PatchStatusService.load(from: titlesURL, failuresURL: failuresURL))

        XCTAssertFalse(snapshot.failuresScanned)
        XCTAssertTrue(snapshot.failuresUnreadable)
        XCTAssertNil(snapshot.devicesWithFailures, "an unreadable scan gives no count, not 0")
        XCTAssertNotNil(
            snapshot.sourceDates["patch-device-failures"],
            "the freshness chip shows the newest file on disk, read or not")
        XCTAssertEqual(
            PatchView.failuresColumnFallback(unreadable: true), "Failure scan could not be read")
        XCTAssertEqual(
            PatchView.failuresColumnFallback(unreadable: false), "No failure scan collected")
        XCTAssertEqual(
            PatchView.failuresTile(nil, unreadable: true).sub, "Failure scan could not be read")
        XCTAssertEqual(PatchView.failuresTile(nil, unreadable: true).value, "—")
        XCTAssertEqual(PatchView.failuresTile(nil, unreadable: false).sub, "Failure scan not run")

        let none = try XCTUnwrap(PatchStatusService.load(from: titlesURL, failuresURL: nil))
        XCTAssertFalse(none.failuresUnreadable, "no failure file at all is not unreadable")
    }

    func testAScanFolderThatIsPlantedIsUnreadableNotUnrun() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-pdf-\(UUID().uuidString)", isDirectory: true)
        let titles = dir.appendingPathComponent("patch-status", isDirectory: true)
        let scan = dir.appendingPathComponent("patch-device-failures", isDirectory: true)
        for folder in [titles, scan] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try Data("""
        [{"title": "Firefox", "id": "1", "on_latest": 5, "on_other": 5, "total": 10,
          "latest": "132.0", "compliance_pct": "50%"}]
        """.utf8).write(to: titles.appendingPathComponent("patch-status_20261111T120000.json"))
        try Data("[]".utf8)
            .write(to: scan.appendingPathComponent("patch-device-failures_20261111T120000.json"))
        let baseline = PatchStatusService.load(dataDir: dir)
        XCTAssertTrue(baseline.failuresScanned, "baseline")
        XCTAssertFalse(baseline.failuresUnreadable)

        // A newer entry that is a link: the picker would drop it and the older scan would
        // stand in as the newest one.
        let target = dir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: scan.appendingPathComponent("patch-device-failures_20261112T120000.json"),
            withDestinationURL: target)
        let linked = PatchStatusService.load(dataDir: dir)
        XCTAssertTrue(linked.failuresUnreadable)
        XCTAssertFalse(linked.failuresScanned, "the older scan does not stand in")
        XCTAssertNil(linked.devicesWithFailures)
        XCTAssertEqual(linked.titles.count, 1, "the titles still read")

        // The folder itself a link.
        try FileManager.default.removeItem(at: scan)
        let folder = dir.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: scan, withDestinationURL: folder)
        XCTAssertTrue(PatchStatusService.load(dataDir: dir).failuresUnreadable)

        // No scan folder at all is a scan never run.
        try FileManager.default.removeItem(at: scan)
        XCTAssertFalse(PatchStatusService.load(dataDir: dir).failuresUnreadable)
    }

    /// The summary's own folder is read through the same folder rule as the scan's: a newer link
    /// in it must not let an older summary stand in, and a link where the folder should be is
    /// not "never collected".
    func testASummaryFolderThatIsPlantedIsUnreadableNotUnrunNorOlder() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-pds-\(UUID().uuidString)", isDirectory: true)
        let titles = dir.appendingPathComponent("patch-status", isDirectory: true)
        try FileManager.default.createDirectory(at: titles, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try Data("""
        [{"title": "Firefox", "id": "1", "on_latest": 5, "on_other": 5, "total": 10,
          "latest": "132.0", "compliance_pct": "50%"}]
        """.utf8).write(to: titles.appendingPathComponent("patch-status_20261111T120000.json"))
        let baseline = PatchStatusService.load(dataDir: dir)
        XCTAssertEqual(baseline.titles.count, 1, "baseline")
        XCTAssertFalse(baseline.summaryUnreadable)

        let target = dir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: titles.appendingPathComponent("patch-status_20261112T120000.json"),
            withDestinationURL: target)
        let linked = PatchStatusService.load(dataDir: dir)
        XCTAssertTrue(linked.summaryUnreadable)
        XCTAssertTrue(linked.titles.isEmpty, "the older summary does not stand in")

        try FileManager.default.removeItem(at: titles)
        let folder = dir.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: titles, withDestinationURL: folder)
        XCTAssertTrue(PatchStatusService.load(dataDir: dir).summaryUnreadable)

        try FileManager.default.removeItem(at: titles)
        let unrun = PatchStatusService.load(dataDir: dir)
        XCTAssertFalse(unrun.summaryUnreadable, "no summary folder at all is a collect never run")
        XCTAssertEqual(unrun, .empty)
    }

    /// With no summary the screen shows its empty state; a scan folder that cannot be read is
    /// still carried, so the state can say so, as the OS Updates empty state does.
    func testAScanFolderThatIsPlantedWithNoSummaryIsStillFlagged() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-pds-\(UUID().uuidString)", isDirectory: true)
        let scan = dir.appendingPathComponent("patch-device-failures", isDirectory: true)
        let folder = dir.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createSymbolicLink(at: scan, withDestinationURL: folder)

        let snapshot = PatchStatusService.load(dataDir: dir)
        XCTAssertTrue(snapshot.failuresUnreadable)
        XCTAssertFalse(snapshot.summaryUnreadable)
        XCTAssertEqual(PatchView.unreadableNotes(snapshot), ["Failure scan could not be read"])
    }

    /// A summary file that is there and cannot be read (it does not decode) is not "never
    /// collected"; a list with no titles is a report. A scan file that cannot be read is said
    /// with no summary too: the loader stopped at the empty state and never opened it.
    func testAFileThatCannotBeReadIsUnreadableNotUnrunWithOrWithoutTheOther() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-pds-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        func plant(_ kind: String, _ text: String) throws {
            let folder = dir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(
                to: folder.appendingPathComponent("\(kind)_20261111T120000.json"))
        }
        try plant("patch-status", "not json")
        let summary = PatchStatusService.load(dataDir: dir)
        XCTAssertTrue(summary.summaryUnreadable)
        XCTAssertFalse(summary.failuresUnreadable)
        XCTAssertEqual(PatchView.unreadableNotes(summary), ["Status summary could not be read"])
        XCTAssertEqual(PatchView.emptyTitle(summary), "Patch status could not be read")
        XCTAssertTrue(
            PatchView.emptyMessage(summary).contains("could not be read"),
            "not a collect never run")
        // The card takes both from the helpers: the view itself is not rendered here.
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/PatchView.swift"),
            encoding: .utf8)
        for pinned in [#"title:\s*Self\.emptyTitle\(snapshot\)"#,
                       #"message:\s*Self\.emptyMessage\(snapshot\)"#] {
            XCTAssertNotNil(source.range(of: pinned, options: .regularExpression), pinned)
        }

        try plant("patch-status", "[]")
        let empty = PatchStatusService.load(dataDir: dir)
        XCTAssertFalse(empty.summaryUnreadable, "a list with no titles is a report")
        XCTAssertEqual(PatchView.unreadableNotes(empty), [])
        XCTAssertEqual(PatchView.emptyTitle(empty), "No patch data yet")
        XCTAssertTrue(PatchView.emptyMessage(empty).hasPrefix("Collect data for this screen"))

        try plant("patch-device-failures", "not json")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("patch-status"))
        let scan = PatchStatusService.load(dataDir: dir)
        XCTAssertFalse(scan.summaryUnreadable)
        XCTAssertTrue(scan.failuresUnreadable)
        XCTAssertEqual(PatchView.unreadableNotes(scan), ["Failure scan could not be read"])

        try plant("patch-device-failures", "[]")
        XCTAssertFalse(PatchStatusService.load(dataDir: dir).failuresUnreadable, "[] is a scan")
    }

    /// Both files there and neither readable: both are said, the summary first, each chip dated by
    /// its own file, and no banner claims no live data was ever fetched.
    func testBothFilesUnreadableAreSaidInOrderAndDatedByTheirFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-pds-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        var files: [String: URL] = [:]
        for (kind, stamp) in [("patch-status", "20261111T120000"),
                              ("patch-device-failures", "20261112T120000")] {
            let folder = dir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(kind)_\(stamp).json")
            try Data("not json".utf8).write(to: file)
            files[kind] = file
        }
        let snapshot = PatchStatusService.load(dataDir: dir)
        XCTAssertTrue(snapshot.summaryUnreadable)
        XCTAssertTrue(snapshot.failuresUnreadable)
        XCTAssertEqual(
            PatchView.unreadableNotes(snapshot),
            ["Status summary could not be read", "Failure scan could not be read"])
        for (kind, file) in files {
            let date = try XCTUnwrap(FileManager.snapshotDate(of: file), kind)
            XCTAssertEqual(snapshot.sourceDates[kind], date, "\(kind): its own file's date")
        }
        XCTAssertFalse(snapshot.cacheSource.shouldDisplayBanner)
    }

    /// `==` tells a snapshot that could not be read from the empty one.
    func testASnapshotThatCouldNotBeReadIsNotTheEmptyOne() {
        var snapshot = PatchStatusService.Snapshot.empty
        snapshot.summaryUnreadable = true
        XCTAssertNotEqual(snapshot, .empty)
    }

    func testTheEmptyStateNamesWhatCouldNotBeRead() {
        var snapshot = PatchStatusService.Snapshot.empty
        XCTAssertEqual(PatchView.unreadableNotes(snapshot), [])
        snapshot.summaryUnreadable = true
        XCTAssertEqual(PatchView.unreadableNotes(snapshot), ["Status summary could not be read"])
        snapshot.failuresUnreadable = true
        XCTAssertEqual(
            PatchView.unreadableNotes(snapshot),
            ["Status summary could not be read", "Failure scan could not be read"])
    }

    /// A kind that could not be read and has no file date is left out of the chips, not drawn
    /// as "never" beside the note that says it could not be read; a dated one keeps its chip.
    func testTheChipsLeaveOutWhatCouldNotBeReadAndHasNoDate() {
        let both = ["patch-status", "patch-device-failures"]
        var snapshot = PatchStatusService.Snapshot.empty
        XCTAssertEqual(PatchView.expectedKinds(snapshot), both)
        snapshot.failuresUnreadable = true
        XCTAssertEqual(PatchView.expectedKinds(snapshot), ["patch-status"])
        snapshot.summaryUnreadable = true
        XCTAssertEqual(PatchView.expectedKinds(snapshot), [])
        snapshot.sourceDates["patch-device-failures"] = Date()
        XCTAssertEqual(PatchView.expectedKinds(snapshot), ["patch-device-failures"])
    }

    /// The Failures tile already says an unreadable scan beside titles; the notes are for the
    /// state with none, so a screen with titles draws no banner.
    func testNoNoteBesideTitles() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pds-n-\(UUID().uuidString).json")
        try Data("""
        [{"title": "Firefox", "id": "1", "on_latest": 5, "on_other": 5, "total": 10,
          "latest": "132.0", "compliance_pct": "50%"}]
        """.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        var snapshot = try XCTUnwrap(PatchStatusService.load(from: url))
        snapshot.failuresUnreadable = true
        snapshot.summaryUnreadable = true
        XCTAssertEqual(PatchView.unreadableNotes(snapshot), [])
    }

    /// The card and the notes under it announced at once and cut each other off.
    func testAnUnreadSummaryIsOneAnnouncementWithTheRecovery() {
        var snapshot = PatchStatusService.Snapshot.empty
        snapshot.summaryUnreadable = true
        snapshot.failuresUnreadable = true
        let spoken = PatchView.emptyAnnouncement(snapshot) ?? ""
        XCTAssertTrue(spoken.contains(PatchView.emptyMessage(snapshot)), spoken)
        XCTAssertTrue(spoken.hasSuffix(" Failure scan could not be read"), spoken)
        XCTAssertFalse(spoken.contains("Status summary could not be read"), spoken)
        XCTAssertNil(PatchView.notesAnnouncement(snapshot))

        snapshot.summaryUnreadable = false
        XCTAssertNil(PatchView.emptyAnnouncement(snapshot))
        XCTAssertEqual(
            PatchView.notesAnnouncement(snapshot), "Failure scan could not be read")
    }

    /// The notes and the chips' kinds are tested as functions; this holds that the screen draws
    /// the notes under its empty state, the one place they show, and takes its chips from
    /// `expectedKinds` (the view is not rendered here).
    func testThePatchScreenDrawsTheNotesAndTakesItsChipsFromTheRules() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/PatchView.swift"),
            encoding: .utf8)
        for pinned in [#"emptyState\s*PatchUnreadableNotes\(snapshot: snapshot\)"#,
                       #"expectedKinds:\s*Self\.expectedKinds\(snapshot\)"#] {
            XCTAssertNotNil(source.range(of: pinned, options: .regularExpression), pinned)
        }
    }

    func testDevicesWithFailuresCountsDevicesOnceOnceScanned() {
        func failure(_ policy: String, device: String) -> PatchFailureRow {
            PatchFailureRow(
                policy: policy, policyId: policy, device: device, deviceId: device,
                statusDate: "2026-11-01", attempt: 1, lastAction: "Failed", serial: "",
                osVersion: "", username: "")
        }
        var snapshot = PatchStatusService.Snapshot(
            titles: [], failures: [failure("Firefox", device: "1"), failure("Zoom", device: "1"),
                                   failure("Zoom", device: "2")],
            sourceFile: nil, snapshotDate: nil)
        snapshot.failuresScanned = true
        XCTAssertEqual(snapshot.devicesWithFailures, 2, "two devices across three rows")
    }

    func testFailingDevicesJoinPolicyNamesToTitlesAndCountDevicesOnce() {
        func failure(_ policy: String, device: String) -> PatchFailureRow {
            PatchFailureRow(
                policy: policy, policyId: policy, device: device, deviceId: device,
                statusDate: "2026-11-01", attempt: 1, lastAction: "Failed", serial: "",
                osVersion: "", username: "")
        }
        var snapshot = PatchStatusService.Snapshot(
            titles: [sampleRow(title: "Google Chrome"), sampleRow(title: "Google Chrome Canary"),
                     sampleRow(title: "Firefox")],
            failures: [
                failure("Firefox 130.0", device: "1"), failure("Firefox 131.0", device: "1"),
                failure("Firefox", device: "2"),
                failure("Google Chrome Canary 140", device: "3"),
                failure("Google Chrome 139", device: "4"),
                failure("Zoom 6.1", device: "5"),
            ],
            sourceFile: nil, snapshotDate: nil)
        XCTAssertNil(snapshot.failingDevicesByTitle, "no scan read")
        snapshot.failuresScanned = true
        XCTAssertEqual(snapshot.failingDevicesByTitle, [
            "Firefox": 2, "Google Chrome": 1, "Google Chrome Canary": 1,
        ], "devices, not rows; the longest title wins; a policy named like no title counts for none")
    }

    func testCompliancePctParsing() throws {
        // Normal cases
        XCTAssertEqual(PatchStatusService.parseCompliancePct("83%"), 83.0)
        XCTAssertEqual(PatchStatusService.parseCompliancePct("100%"), 100.0)
        XCTAssertEqual(PatchStatusService.parseCompliancePct("0%"), 0.0)
        XCTAssertEqual(PatchStatusService.parseCompliancePct("50"), 50.0)

        // Edge cases
        XCTAssertEqual(PatchStatusService.parseCompliancePct(" 75% "), 75.0)
        XCTAssertNil(PatchStatusService.parseCompliancePct(""))
        XCTAssertNil(PatchStatusService.parseCompliancePct("invalid"))
        XCTAssertNil(PatchStatusService.parseCompliancePct("N/A"))
    }

    // MARK: - Compliance CSV export

    private func sampleRow(
        title: String, latest: String = "1.0",
        onLatest: Int = 5, onOther: Int = 5,
        total: Int = 10, compliancePct: String = "50%"
    ) -> PatchStatusRow {
        PatchStatusRow(
            title: title, id: "id-\(title)", onLatest: onLatest,
            onOther: onOther, total: total, latest: latest,
            compliancePct: compliancePct
        )
    }

    func testComplianceCSVMatchesSheetColumnShape() {
        let rows = [
            sampleRow(title: "Firefox", latest: "132.0", onLatest: 80,
                      onOther: 20, total: 100, compliancePct: "80%"),
            sampleRow(title: "Chrome", latest: "131.0", onLatest: 45,
                      onOther: 55, total: 100, compliancePct: "45%"),
        ]
        let csv = PatchStatusService.complianceCSV(rows)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)

        // Header matches the engine's "Patch Compliance" sheet columns.
        XCTAssertEqual(String(lines[0]), "Title,Latest,On Latest,On Other,Total,Compliance %")
        // Rows follow input order — same as CoreDashboard.writePatch.
        XCTAssertEqual(String(lines[1]), "Firefox,132.0,80,20,100,80%")
        XCTAssertEqual(String(lines[2]), "Chrome,131.0,45,55,100,45%")
        XCTAssertTrue(csv.hasSuffix("\n"), "CSV should end with a trailing newline")
    }

    func testComplianceCSVQuotesFieldsContainingCommas() {
        let rows = [sampleRow(title: "Acme, Inc. Security Agent", latest: "2.0")]
        let csv = PatchStatusService.complianceCSV(rows)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(
            String(lines[1]),
            "\"Acme, Inc. Security Agent\",2.0,5,5,10,50%",
            "A title with a comma must be wrapped in double-quotes per RFC 4180"
        )
    }

    func testComplianceCSVQuotesATitleWithACRLFPair() {
        let rows = [sampleRow(title: "Agent\r\n=1+1", latest: "1.0")]
        let csv = PatchStatusService.complianceCSV(rows)
        XCTAssertTrue(csv.contains("\"Agent\r\n=1+1\",1.0"),
                      "A CRLF inside a title must be quoted, not start a new record")
    }

    func testComplianceCSVEmptyTitlesYieldsHeaderOnly() {
        XCTAssertEqual(
            PatchStatusService.complianceCSV([]),
            PatchStatusService.complianceCSVHeader + "\n"
        )
    }

    func testComplianceCSVNeutralizesFormulaInjection() {
        // Patch titles originate from jamf-cli / Jamf Pro patch definitions;
        // a leading =,+,-,@ must be tab-guarded so opening the CSV in Excel
        // or Numbers treats it as text, not a formula — matching the xlsx path.
        let rows = [
            sampleRow(title: "=HYPERLINK(\"http://evil\",\"x\")", latest: "1.0"),
            sampleRow(title: "@SUM(A1:A9)", latest: "+1+1"),
        ]
        let lines = PatchStatusService.complianceCSV(rows)
            .split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertTrue(String(lines[1]).contains("\t=HYPERLINK"),
                      "A '=' title must be tab-prefixed")
        XCTAssertTrue(String(lines[2]).contains("\t@SUM"),
                      "A '@' title must be tab-prefixed")
        XCTAssertTrue(String(lines[2]).contains("\t+1+1"),
                      "A '+' value in any column must be tab-prefixed")
    }

    // MARK: - CacheSource derivation

    func testCacheSourceWithNilSnapshotDate() {
        let snapshot = PatchStatusService.Snapshot(
            titles: [],
            failures: [],
            sourceFile: nil,
            snapshotDate: nil
        )
        XCTAssertEqual(snapshot.cacheSource, .neverFetchedLive)
    }

    func testCacheSourceWithFreshSnapshotDate() {
        let recent = Date(timeIntervalSinceNow: -1800) // 30 minutes ago
        let snapshot = PatchStatusService.Snapshot(
            titles: [],
            failures: [],
            sourceFile: nil,
            snapshotDate: recent
        )
        XCTAssertEqual(snapshot.cacheSource, .fresh)
    }

    func testCacheSourceWithStaleSnapshotDate() {
        let stale = Date(timeIntervalSinceNow: -48 * 3600) // 48 hours ago
        let snapshot = PatchStatusService.Snapshot(
            titles: [],
            failures: [],
            sourceFile: nil,
            snapshotDate: stale
        )
        XCTAssertEqual(snapshot.cacheSource, .stale(at: stale))
    }

    func testFailuresOnlyWithoutTitles() throws {
        // Test that we can handle missing failures file gracefully
        let titlesJSON = """
        [
          {"title": "Firefox", "id": "123", "on_latest": 50, "on_other": 50,
           "total": 100, "latest": "132.0", "compliance_pct": "50%"}
        ]
        """

        let tmp = FileManager.default.temporaryDirectory
        let titlesURL = tmp.appendingPathComponent("solo-titles-\(UUID().uuidString).json")

        try Data(titlesJSON.utf8).write(to: titlesURL)
        defer { try? FileManager.default.removeItem(at: titlesURL) }

        // Pass nil for failuresURL
        let snapshot = try XCTUnwrap(PatchStatusService.load(from: titlesURL, failuresURL: nil))

        XCTAssertEqual(snapshot.totalTitles, 1)
        XCTAssertEqual(snapshot.failures.count, 0)
        XCTAssertNil(snapshot.devicesWithFailures, "no scan read: no count, not 0")
        XCTAssertNil(snapshot.failingDevicesByTitle, "no scan read: a dash, not 0")
        XCTAssertEqual(snapshot.fleetCompliancePct, 50.0)
    }

    func testNotApplicableTitleIsNotZeroPercent() {
        XCTAssertNil(PatchStatusService.parseCompliancePct("N/A"))
        XCTAssertEqual(PatchStatusService.parseCompliancePct("0%"), 0.0)
    }

    func testSortPutsUnmeasuredTitlesLast() {
        func row(_ pct: String) -> PatchStatusRow {
            PatchStatusRow(title: pct, id: pct, onLatest: 0, onOther: 0, total: 0,
                           latest: "", compliancePct: pct)
        }
        let sorted = [row("N/A"), row("90%"), row(""), row("10%")]
            .sorted(by: PatchStatusService.sortsBefore).map(\.title)
        XCTAssertEqual(Array(sorted.prefix(2)), ["10%", "90%"])
        XCTAssertEqual(Set(sorted.suffix(2)), ["N/A", ""])
    }

    @MainActor
    func testStatusDateIsTheLocalDayInTheRegionsFormOnlyWhenItIsATimestamp() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        func shown(_ raw: String) -> String {
            PatchView.shortStatusDate(raw, locale: Locale(identifier: "de_DE"), timeZone: tokyo)
        }
        // Late on the 25th in UTC is the 26th in Tokyo.
        XCTAssertEqual(shown("2026-11-25T22:56:47.123Z"), "26.11.2026")
        // The captured scan names no zone: the day as written, never shifted.
        XCTAssertEqual(shown("2026-11-25T22:56:47.671"), "25.11.2026")
        XCTAssertEqual(shown("2026-11-25T00:30:00.000"), "25.11.2026")
        XCTAssertEqual(shown("2026-04-25"), "2026-04-25")
        XCTAssertEqual(shown(""), "")
    }

    /// Every header stays whole in every catalog language: Title gives up what they cost down to
    /// its floor, and past that the table scrolls sideways (German, Brazilian Portuguese) rather
    /// than cut Title or the last column. English fits the card at 640 pt.
    func testThePatchTitlesColumnsFitTheCardInEveryLanguage() {
        let catalog = LocalizationCatalogTests.catalog
        func value(_ key: String, _ language: String) -> String {
            catalog.first { $0.key == key }?.units[language]?.first?.value ?? key
        }
        let ranges: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("Latest", 56, 60, 72), ("Released", 58, 62, 70), ("Behind", 46, 48, 56),
            ("Compliance", 76, 80, 90), ("Failures", 54, 56, 64),
        ]
        let languages = ["en"] + (catalog.first { $0.key == "Failures" }?.units.keys.sorted() ?? [])
        XCTAssertGreaterThan(languages.count, 6, "the catalog read found no translations")
        for language in languages {
            let others = ranges.map {
                PageTableMetrics.headerFit(value($0.0, language), min: $0.1, ideal: $0.2, max: $0.3)
                    .ideal
            }
            let title = PatchView.titleWidth(others: others)
            XCTAssertGreaterThanOrEqual(title, PatchView.titleFloor, language)
            let fits = !PageTableMetrics.scrollsSideways(
                columns: [title] + others, width: PageTableMetrics.pageTableWidth - 2 * 18)
            if language == "en" { XCTAssertTrue(fits, "English scrolls sideways") }
            if !fits { XCTAssertEqual(title, PatchView.titleFloor, language) }
        }
    }
}
