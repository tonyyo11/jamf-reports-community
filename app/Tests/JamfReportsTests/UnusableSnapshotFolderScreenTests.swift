import XCTest
@testable import JamfReports

/// The screens that pick their own snapshot file ask the folder rule the reports ask: a folder
/// that cannot be read as one is unread, never "nothing collected", and a newer link does not let
/// an older file stand in.
final class UnusableSnapshotFolderScreenTests: XCTestCase {
    private var root: URL!
    private var dataDir: URL!
    private let profile = "unusablefolderprof"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-screens-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        dataDir = workspaces.appendingPathComponent("\(profile)/jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private enum Planted: CaseIterable {
        case plainFile, linkedFolder, unlistable, linkedNewest, danglingNewest
    }

    private func save(_ kind: String, _ json: String, stamp: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private func plant(_ planted: Planted, kind: String, json: String) throws {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let outside = root.appendingPathComponent("outside-\(UUID().uuidString)", isDirectory: true)
        try save(kind, json, stamp: "20261220T080000", in: outside)
        switch planted {
        case .plainFile:
            try Data("x".utf8).write(to: folder)
        case .linkedFolder:
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside)
        case .unlistable:
            try save(kind, json, stamp: "20261220T080000", in: folder)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0], ofItemAtPath: folder.path)
            addTeardownBlock {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: folder.path)
            }
        case .linkedNewest:
            try save(kind, json, stamp: "20261201T080000", in: folder)
            try FileManager.default.createSymbolicLink(
                at: folder.appendingPathComponent("\(kind)_20261221T080000.json"),
                withDestinationURL: outside.appendingPathComponent("\(kind)_20261220T080000.json"))
        case .danglingNewest:
            try save(kind, json, stamp: "20261201T080000", in: folder)
            try FileManager.default.createSymbolicLink(
                at: folder.appendingPathComponent("\(kind)_20261221T080000.json"),
                withDestinationURL: outside.appendingPathComponent("gone.json"))
        }
    }

    func testASchoolListThatCannotBeReadIsUnreadNotEmptyNorOlder() throws {
        let kind = SchoolFleetService.devicesKind
        let json = SchoolRows.json([SchoolRows.device(1)])
        XCTAssertTrue(SchoolFleetService.load(dataDir: dataDir).nothingCollected, "baseline")
        for planted in Planted.allCases {
            try plant(planted, kind: kind, json: json)
            let snapshot = SchoolFleetService.load(dataDir: dataDir)
            XCTAssertTrue(snapshot.unreadable.contains(kind), "\(planted)")
            XCTAssertTrue(snapshot.devices.isEmpty, "\(planted)")
            XCTAssertFalse(snapshot.nothingCollected, "\(planted)")
            if planted == .unlistable {
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: dataDir.appendingPathComponent(kind).path)
            }
        }
    }

    func testASourceIsNotDatedByAFileBehindANewerLink() throws {
        for planted in [Planted.linkedNewest, .danglingNewest] {
            try plant(planted, kind: SchoolFleetService.devicesKind,
                      json: SchoolRows.json([SchoolRows.device(1)]))
            try plant(planted, kind: "protect-computers", json: "[]")
            let facts = FleetDeviceStore.readFacts(
                source: .init(workspace: profile, demoMode: false, school: true, protect: true,
                              securityCloud: false),
                stamps: [:])
            XCTAssertNil(facts.judgedAt[.jamfSchool], "\(planted)")
            XCTAssertNil(facts.layerStamps[.protect], "\(planted)")
        }
    }

    /// These two screens say what they could not read themselves, so their pick must leave the
    /// report run's record alone.
    func testAScreenPickLeavesNoSkippedNameOnTheRunRecord() throws {
        BoundedFile.resetSizeRefusals()
        defer { BoundedFile.resetSizeRefusals() }
        for (current, old) in [("patch-device-failures", "patch-failures"),
                               ("update-device-failures", "update-failures")] {
            try save(current, "[]", stamp: "20261201T080000",
                     in: dataDir.appendingPathComponent(current, isDirectory: true))
            try Data("x".utf8).write(to: dataDir.appendingPathComponent(old))
        }
        _ = PatchStatusService.load(dataDir: dataDir)
        _ = UpdateStatusService.load(dataDir: dataDir)
        XCTAssertTrue(BoundedFile.noteSkippedFolder("patch-failures"), "not yet on record")
        XCTAssertTrue(BoundedFile.noteSkippedFolder("update-failures"), "not yet on record")
    }

    func testPatchComplianceReadsTheFailureScanUnderItsOtherSpelling() throws {
        // The scan's rows are shown beside the titles, so a summary stands too.
        try save("patch-status",
                 #"[{"title":"Firefox","id":"1","on_latest":5,"on_other":5,"total":10,"#
                     + #""latest":"132.0","compliance_pct":"50%"}]"#,
                 stamp: "20261201T080000",
                 in: dataDir.appendingPathComponent("patch-status", isDirectory: true))
        let kind = "patch_device_failures"
        try save(kind, "[]", stamp: "20261201T080000",
                 in: dataDir.appendingPathComponent(kind, isDirectory: true))
        let read = PatchStatusService.load(dataDir: dataDir)
        XCTAssertTrue(read.failuresScanned)
        XCTAssertFalse(read.failuresUnreadable)

        for planted in [Planted.linkedNewest, .danglingNewest] {
            try plant(planted, kind: kind, json: "[]")
            let linked = PatchStatusService.load(dataDir: dataDir)
            XCTAssertTrue(linked.failuresUnreadable, "\(planted)")
            XCTAssertFalse(linked.failuresScanned, "the older scan does not stand in: \(planted)")
        }
    }

    func testOSUpdatesReadsTheFailureScanUnderItsOtherSpelling() throws {
        let kind = "update_device_failures"
        let json = #"[{"total":10,"status_summary":[],"error_devices":[],"failed_plans":[],"#
            + #""plan_total":0,"plan_state_summary":[]}]"#
        try save(kind, json, stamp: "20261201T080000",
                 in: dataDir.appendingPathComponent(kind, isDirectory: true))
        let read = UpdateStatusService.load(dataDir: dataDir)
        XCTAssertTrue(read.scanFailuresAvailable)
        XCTAssertFalse(read.scanFailuresUnreadable)

        for planted in [Planted.linkedNewest, .danglingNewest] {
            try plant(planted, kind: kind, json: json)
            let linked = UpdateStatusService.load(dataDir: dataDir)
            XCTAssertTrue(linked.scanFailuresUnreadable, "\(planted)")
            XCTAssertFalse(linked.scanFailuresAvailable, "the older scan stands in: \(planted)")
        }
    }
}
