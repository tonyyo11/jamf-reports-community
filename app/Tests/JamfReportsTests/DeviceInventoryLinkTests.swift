import Foundation
import XCTest
@testable import JamfReports

/// #207 M4: Devices judged a link only after resolving it, so a link to a file or folder inside
/// the workspace passed every check. A link at the entry itself is now refused, config.yaml
/// included, as `ConfigLoader` refuses it.
final class DeviceInventoryLinkTests: XCTestCase {

    private var root: URL!
    private let profile = "links"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-inventory-links-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private var workspace: URL {
        root.appendingPathComponent(profile, isDirectory: true)
    }

    private func write(_ text: String, to relative: String) throws {
        let url = workspace.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func link(_ relative: String, to target: String) throws {
        let url = workspace.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: url, withDestinationURL: workspace.appendingPathComponent(target)
        )
    }

    private func computers(named name: String, id: String) -> String {
        """
        [{"id": "\(id)", "general": {"name": "\(name)"},
          "hardware": {"serialNumber": "SER\(id)"}}]
        """
    }

    private func deviceNames() -> [String] {
        DeviceInventoryService.load(profile: profile, demoMode: false).devices.map(\.name)
    }

    func testARegularSnapshotIsRead() throws {
        try write(computers(named: "Mac-A", id: "1"),
                  to: "jamf-cli-data/computers/computers_20261015T060000.json")
        XCTAssertEqual(deviceNames(), ["Mac-A"])
    }

    /// A newest file that is a link is the snapshot, and it is not read: the list says so and no
    /// older day stands in for it, as in the reports.
    func testALinkedNewestSnapshotFileIsSaidUnreadNotPassedOver() throws {
        try write(computers(named: "Mac-A", id: "1"),
                  to: "jamf-cli-data/computers/computers_20261015T060000.json")
        try write(computers(named: "Mac-B", id: "2"),
                  to: "elsewhere/computers_20261016T060000.json")
        try link("jamf-cli-data/computers/computers_20261016T060000.json",
                 to: "elsewhere/computers_20261016T060000.json")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.map(\.name), [])
        let named = "Skipped computers_20261016T060000.json; it is not a regular file"
        XCTAssertEqual(snapshot.computersUnreadable, named)
        XCTAssertTrue(snapshot.warnings.contains(named), "\(snapshot.warnings)")
        XCTAssertNil(snapshot.computersDate)
        XCTAssertNil(snapshot.generatedDate, "no file was read, so the inventory has no date")
        XCTAssertNil(DeviceInventoryService.sourceDates(
            profile: profile, demoMode: false)["computers"], "a link's name dates nothing read")
        guard case .unreadable = DeviceInventoryService.readComputerRecordsSplit(profile: profile)
        else { return XCTFail("the match has no inventory it could read") }
    }

    private var source: FleetDeviceStore.Source {
        .init(workspace: profile, demoMode: false, school: false, protect: false)
    }

    private func day(_ date: Date?) -> String {
        guard let date else { return "none" }
        let parts = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    /// A compliance report read on 1 October beside a newer computers file that was not read:
    /// the Macs on screen are the report's, so every date is 1 October, and Outreach says the
    /// computers list was not read while it draws them.
    func testAnUnreadComputersFileDatesNothingAndOutreachSaysSo() throws {
        for unread in ["link", "null"] {
            try? FileManager.default.removeItem(at: workspace)
            try write(#"[{"name":"Mac-A","serial":"SERA","days_since_checkin":3}]"#,
                      to: "jamf-cli-data/device-compliance/device-compliance_20261001T120000.json")
            let newest = "jamf-cli-data/computers/computers_20261222T120000.json"
            if unread == "link" {
                try write("[]", to: "elsewhere/computers_20261222T120000.json")
                try link(newest, to: "elsewhere/computers_20261222T120000.json")
            } else {
                try write("null", to: newest)
            }

            let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
            XCTAssertEqual(snapshot.devices.map(\.name), ["Mac-A"], unread)
            XCTAssertEqual(day(snapshot.generatedDate), "10-1", unread)

            let outreach = StaleDeviceService.snapshot(profile: profile, demoMode: false)
            XCTAssertEqual(day(outreach.dataCollectedDate), "10-1", unread)
            XCTAssertEqual(day(outreach.judgedAt), "10-1", unread)
            let why = try XCTUnwrap(outreach.notRead, unread)
            let lines = OutreachView.unreadLines(outreach)
            XCTAssertTrue(
                lines.contains { $0.contains("could not be read: \(why)") }, "\(unread): \(lines)")

            let facts = FleetDeviceStore.readFacts(source: source, stamps: [:])
            XCTAssertEqual(day(facts.collected[.jamfProComputer]), "10-1", unread)
            XCTAssertEqual(day(facts.judgedAt[.jamfProComputer]), "10-1", unread)
        }
    }

    /// With files there and none read there is no date and no "never fetched" banner; with no
    /// files at all the banner still says so.
    func testOutreachSaysNeverFetchedOnlyWithNoFiles() throws {
        XCTAssertEqual(
            StaleDeviceService.snapshot(profile: profile, demoMode: false).cacheSource,
            .neverFetchedLive)
        try write("{", to: "jamf-cli-data/device-compliance/device-compliance_20261222T120000.json")
        let unread = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        XCTAssertNil(unread.dataCollectedDate)
        XCTAssertFalse(unread.cacheSource.shouldDisplayBanner)
    }

    /// A list other than the computers one that did not read: the screen names it, and does
    /// not say nothing was collected.
    func testOutreachSaysWhenAnotherListItReadsIsUnread() throws {
        try write("{", to: "jamf-cli-data/device-compliance/device-compliance_20261222T120000.json")
        let alone = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        XCTAssertEqual(alone.otherUnreadLines.count, 1)
        XCTAssertTrue(
            alone.otherUnreadLines.first?.hasPrefix("Device compliance report could not be read") ?? false,
            "\(alone.otherUnreadLines)")
        XCTAssertEqual(OutreachView.emptyKind(alone), .filesNotRead(alone.otherUnreadLines))

        try write(computers(named: "Mac-A", id: "1"),
                  to: "jamf-cli-data/computers/computers_20261222T120000.json")
        let beside = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        XCTAssertEqual(OutreachView.unreadLines(beside), alone.otherUnreadLines)
    }

    /// The computers list unread, or every Mac left out, does not hide another unread list.
    func testOutreachNamesTheOtherUnreadListInEveryEmptyState() throws {
        try write("{", to: "jamf-cli-data/device-compliance/device-compliance_20261222T120000.json")
        try write("{", to: "jamf-cli-data/computers/computers_20261222T120000.json")
        let both = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        let why = try XCTUnwrap(both.notRead)
        let other = try XCTUnwrap(both.otherUnreadLines.first)
        XCTAssertEqual(OutreachView.emptyKind(both), .notRead("\(why)\n\(other)"))

        var leftOut = StaleDeviceService.Snapshot.empty
        leftOut.macsLeftOut = 1
        leftOut.unreadable = ["device-compliance": "cut off"]
        XCTAssertEqual(OutreachView.emptyKind(leftOut),
                       .everyMacLeftOut(["Device compliance report could not be read: cut off"]))
    }

    /// The other files the list reads date it only when read, and a patch-failure file that was
    /// not read is not patch failures collected.
    func testAnUnreadSideFileDatesNothing() throws {
        try write(computers(named: "Mac-A", id: "1"),
                  to: "jamf-cli-data/computers/computers_20261001T120000.json")
        for kind in ["device-compliance", "patch-device-failures", "patch-status"] {
            try write("{", to: "jamf-cli-data/\(kind)/\(kind)_20261222T120000.json")
        }
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(day(snapshot.generatedDate), "10-1")
        let facts = FleetDeviceStore.readFacts(source: source, stamps: [:])
        XCTAssertEqual(day(facts.collected[.jamfProComputer]), "10-1")
        XCTAssertFalse(facts.patchCollected)
    }

    /// A link or a plain file where the `computers` folder belongs is an inventory that could not
    /// be read, also beside an older list at an old spelling.
    func testAStrayEntryAtTheComputersFolderIsUnreadBesideAnOlderList() throws {
        for stray in ["link", "file"] {
            try? FileManager.default.removeItem(at: workspace)
            try write(computers(named: "Mac-A", id: "1"),
                      to: "jamf-cli-data/computers-list/computers-list_20261015T060000.json")
            if stray == "link" {
                try write("[]", to: "elsewhere/computers_20261016T060000.json")
                try link("jamf-cli-data/computers", to: "elsewhere")
            } else {
                try write("x", to: "jamf-cli-data/computers")
            }
            let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
            XCTAssertEqual(snapshot.devices.map(\.name), [], stray)
            XCTAssertNotNil(snapshot.computersUnreadable, stray)
            guard case .unreadable = DeviceInventoryService.readComputerRecordsSplit(
                profile: profile) else { return XCTFail("\(stray): unread, not absent") }
        }
    }

    /// A link at an old spelling beside the folder the app collects into is named and passed over.
    func testAStrayLinkAtAnOldSpellingStillReadsTheComputersFolder() throws {
        try write(computers(named: "Mac-A", id: "1"),
                  to: "jamf-cli-data/computers/computers_20261015T060000.json")
        try write("[]", to: "elsewhere/computers-list_20261016T060000.json")
        try link("jamf-cli-data/computers-list", to: "elsewhere")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.map(\.name), ["Mac-A"])
        XCTAssertNil(snapshot.computersUnreadable)
        XCTAssertTrue(
            snapshot.warnings.contains {
                $0.contains("jamf-cli-data/computers-list — it is a symbolic link")
            }, "\(snapshot.warnings)")
    }

    /// A stray entry at a kind's other spelling is advice beside a file that was read, and
    /// nothing beside one that was not: the failed read says it.
    func testAFolderWarningIsAdviceOnlyWhenItsKindWasRead() throws {
        for (kind, stray, readable) in [
            ("computers", "computers-list", computers(named: "Mac-A", id: "1")),
            ("device-compliance", "device_compliance",
             #"[{"name":"Mac-A","serial":"SERA","days_since_checkin":3}]"#),
            ("patch-device-failures", "patch_device_failures", "[]"),
            ("patch-status", "patch_status", "[]"),
        ] {
            try? FileManager.default.removeItem(at: workspace)
            try write("x", to: "jamf-cli-data/\(stray)")
            try write("{", to: "jamf-cli-data/\(kind)/\(kind)_20261015T060000.json")
            let unread = DeviceInventoryService.load(profile: profile, demoMode: false)
            XCTAssertEqual(unread.advisories, [], kind)
            XCTAssertTrue(unread.warnings.contains { $0.contains(stray) }, kind)
            try write(readable, to: "jamf-cli-data/\(kind)/\(kind)_20261016T060000.json")
            let read = DeviceInventoryService.load(profile: profile, demoMode: false)
            XCTAssertEqual(read.advisories.count, 1, "\(kind): \(read.warnings)")
        }
    }

    /// The departments that name a Mac's department are there and cannot be read: said, where
    /// the names were blank without a word.
    func testALinkedDepartmentsFolderIsSaidNotRead() throws {
        try write(computers(named: "Mac-A", id: "1"),
                  to: "jamf-cli-data/computers/computers_20261015T060000.json")
        try write("[]", to: "elsewhere/departments_20261016T060000.json")
        try link("jamf-cli-data/departments", to: "elsewhere")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.map(\.name), ["Mac-A"])
        XCTAssertTrue(snapshot.warnings.contains {
            $0.hasPrefix("Could not read departments: its folder is a link")
        }, "\(snapshot.warnings)")
    }

    /// Loading the screen leaves no refusal for a report run of another workspace to print.
    func testLoadingTheScreenRecordsNoRefusalForAReportRun() throws {
        BoundedFile.resetSizeRefusals()
        try write("[]", to: "elsewhere/computers_20261016T060000.json")
        try link("jamf-cli-data/computers", to: "elsewhere")
        XCTAssertNotNil(DeviceInventoryService.load(
            profile: profile, demoMode: false).computersUnreadable)
        XCTAssertEqual(BoundedFile.allOtherRefusals, [])
    }

    /// An undated flat `computers.json` is read when there is no dated snapshot.
    func testAnUndatedFlatFileIsReadWhenThereIsNothingElse() throws {
        try write(computers(named: "Mac-A", id: "1"), to: "jamf-cli-data/computers.json")
        XCTAssertEqual(deviceNames(), ["Mac-A"])
        try write(computers(named: "Mac-B", id: "2"),
                  to: "jamf-cli-data/computers/computers_20200101T060000.json")
        XCTAssertEqual(deviceNames(), ["Mac-B"], "a dated snapshot is the one the reports read")
    }

    /// The undated file does not stand in for a folder that cannot be used, and is not read
    /// itself when it is a link.
    func testAnUndatedFlatFileNeitherStandsInNorIsReadThroughALink() throws {
        try write(computers(named: "Mac-A", id: "1"), to: "elsewhere/a.json")
        try link("jamf-cli-data/computers.json", to: "elsewhere/a.json")
        XCTAssertEqual(deviceNames(), [], "a link")
        try FileManager.default.removeItem(
            at: workspace.appendingPathComponent("jamf-cli-data/computers.json"))
        try write(computers(named: "Mac-A", id: "1"), to: "jamf-cli-data/computers.json")
        try link("jamf-cli-data/computers", to: "elsewhere")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.map(\.name), [], "beside a linked folder")
        XCTAssertNotNil(snapshot.computersUnreadable)
    }

    func testALinkedKindFolderIsNotRead() throws {
        try write(computers(named: "Mac-B", id: "2"),
                  to: "elsewhere/computers_20261016T060000.json")
        try link("jamf-cli-data/computers", to: "elsewhere")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.map(\.name), [])
        let linkWarnings = snapshot.warnings.filter { $0.contains("symbolic link") }
        XCTAssertEqual(linkWarnings.count, 1, "the folder is named once: \(snapshot.warnings)")
        XCTAssertTrue(linkWarnings.first?.contains("jamf-cli-data/computers") == true)
    }

    func testACSVDroppedInTheInboxIsNotRead() throws {
        try write("Computer Name,Serial Number\nMac-C,SER3\n", to: "csv-inbox/inventory.csv")
        try write(computers(named: "Mac-A", id: "1"),
                  to: "jamf-cli-data/computers/computers_20261015T060000.json")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.map(\.name), ["Mac-A"])
        XCTAssertFalse(snapshot.sourceFiles.contains { $0.hasSuffix(".csv") })
        XCTAssertTrue(snapshot.warnings.isEmpty, "\(snapshot.warnings)")
    }

    func testALinkedConfigYAMLIsNotReadAndTheScreenSaysSo() throws {
        try write("thresholds:\n  stale_device_days: 7\n", to: "shared/config.yaml")
        try link("config.yaml", to: "shared/config.yaml")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.staleDays, 30, "the target's 7 is not read: the default applies")
        XCTAssertTrue(snapshot.warnings.contains { $0.hasPrefix("config.yaml") },
                      "the default is not silent: \(snapshot.warnings)")
    }
}
