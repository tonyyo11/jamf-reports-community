import XCTest
@testable import JamfReports

/// A Groups & Searches read that did not happen (a refused data folder, a linked inventory
/// folder, a damaged file) is not "no group data detected": the loader says so in `loadError`,
/// and the screen shows the error card, or a banner over what did read (review checklist class
/// 16; `DDMBlueprintUnreadableTests` is the model).
@MainActor
final class GroupInventoryUnreadableTests: XCTestCase {
    private let profile = "unreadablegroupprof"

    private struct Fixture {
        let dataDir: URL
        func folder(_ kind: String) -> URL {
            dataDir.appendingPathComponent(kind, isDirectory: true)
        }
        let computer: URL
        let mobile: URL
        let searches: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadableGroups-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  data_dir: \"\(dataDir)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let at = Date().addingTimeInterval(-3600)
        let computer = try GoldenFleetWorkspace.writeSnapshot(
            kind: "classic-computer-groups", dataDir: data, at: at,
            rows: [["id": 1, "name": "All Macs", "is_smart": true],
                   ["id": 2, "name": "Lab", "is_smart": false]])
        let mobile = try GoldenFleetWorkspace.writeSnapshot(
            kind: "classic-mobile-device-groups", dataDir: data, at: at,
            rows: [["id": 5, "name": "iPads", "is_smart": true]])
        let searches = data.appendingPathComponent("advanced-mobile-device-searches")
            .appendingPathComponent(
                "advanced-mobile-device-searches_\(GoldenFleetClock.stamp(at)).json")
        try FileManager.default.createDirectory(
            at: searches.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"totalCount": 1, "results": [{"id": "9", "name": "No passcode"}]}"#.utf8)
            .write(to: searches)
        return Fixture(dataDir: data, computer: computer, mobile: mobile, searches: searches)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.classicComputerGroupCount, 2)
        XCTAssertEqual(snapshot.classicMobileGroupCount, 1)
        XCTAssertEqual(snapshot.advancedSearchCount, 1)
    }

    func testNothingCollectedIsStillNoGroupData() throws {
        let made = try fixture()
        for kind in ["classic-computer-groups", "classic-mobile-device-groups",
                     "advanced-mobile-device-searches"] {
            try FileManager.default.removeItem(at: made.folder(kind))
        }
        XCTAssertEqual(GroupInventoryService.load(profile: profile), .empty)
        XCTAssertEqual(GroupInventoryService.load(profile: "noworkspacegroups"), .empty)
    }

    func testARefusedDataFolderIsAFailureNotNoGroupData() throws {
        _ = try fixture(dataDir: "/etc")
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertFalse(snapshot.isDetected)
        XCTAssertNotEqual(snapshot, .empty, "a refusal is not the empty snapshot")
    }

    func testALinkedInventoryFolderIsAFailureAndTheOtherKindsStillRead() throws {
        let made = try fixture()
        let folder = made.folder("classic-computer-groups")
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: real)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: real)
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertEqual(snapshot.classicComputerGroupCount, 0, "the linked folder is not read")
        XCTAssertEqual(snapshot.unreadableKinds, ["classic-computer-groups"])
        XCTAssertEqual(snapshot.classicMobileGroupCount, 1, "the other kinds still are")
        XCTAssertTrue(snapshot.isDetected)
    }

    func testEveryInventoryFolderLinkedIsAFailureWithNothingToShow() throws {
        let made = try fixture()
        let elsewhere = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for kind in ["classic-computer-groups", "classic-mobile-device-groups",
                     "advanced-mobile-device-searches"] {
            try FileManager.default.removeItem(at: made.folder(kind))
            try FileManager.default.createSymbolicLink(
                at: made.folder(kind), withDestinationURL: elsewhere)
        }
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertFalse(snapshot.isDetected)
    }

    /// A file that is there and does not decode names itself; the other files' rows still show.
    func testADamagedFileNamesItselfAndKeepsTheOtherFilesRows() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.computer)
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.computer.lastPathComponent))
        XCTAssertEqual(snapshot.unreadableKinds, ["classic-computer-groups"])
        XCTAssertEqual(snapshot.classicComputerGroupCount, 0)
        XCTAssertEqual(snapshot.classicMobileGroupCount, 1)
        XCTAssertEqual(snapshot.advancedSearchCount, 1)
        XCTAssertTrue(snapshot.isDetected, "what was read still shows")
        XCTAssertTrue(GroupInventoryService.text(for: snapshot.loadError ?? .unreadable)
            .contains(made.computer.lastPathComponent))
    }

    /// The member counts and the unused count are about the groups, so a group list that did
    /// not read makes them unknown instead of a count of the half that did.
    func testAnUnreadComputerListLeavesOutTheFiguresThatNeedIt() throws {
        let made = try fixture()
        let at = Date().addingTimeInterval(-3600)
        _ = try GoldenFleetWorkspace.writeSnapshot(
            kind: "groups", dataDir: made.dataDir, at: at,
            rows: [["groupJamfProId": "1", "groupType": "COMPUTER", "membershipCount": 0],
                   ["groupJamfProId": "5", "groupType": "MOBILE", "membershipCount": 3]])
        _ = try GoldenFleetWorkspace.writeSnapshot(
            kind: "group-tools-analyze", dataDir: made.dataDir, at: at, rows: [["id": "2"]])
        let whole = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(whole.emptyGroupCount, 1)
        XCTAssertEqual(whole.unusedGroupCount, 1)
        XCTAssertTrue(whole.unreadableKinds.isEmpty)

        try Data("{ not json".utf8).write(to: made.computer)
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.unreadableKinds, ["classic-computer-groups"])
        XCTAssertNil(snapshot.emptyGroupCount)
        XCTAssertNil(snapshot.unusedGroupCount)
    }

    /// A Mac-only tenant has no mobile groups; a computer file that did not read must not mark
    /// the mobile half unread, which read as empty.
    func testAnUnreadComputerListDoesNotMarkTheMobileHalfUnread() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.mobile)
        try Data("{ not json".utf8).write(to: made.computer)
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.unreadableKinds, ["classic-computer-groups"])
        XCTAssertFalse(snapshot.unreadableKinds.contains("classic-mobile-device-groups"))
        XCTAssertEqual(snapshot.classicMobileGroupCount, 0)
    }

    /// A damaged `groups` or `policy-status` file is named, not shown as "not collected yet".
    func testADamagedMembershipOrPolicyStatusFileIsNamedAndMarkedUnread() throws {
        let made = try fixture()
        let at = Date().addingTimeInterval(-3600)
        let groups = try GoldenFleetWorkspace.writeSnapshot(
            kind: "groups", dataDir: made.dataDir, at: at,
            rows: [["groupJamfProId": "1", "groupType": "COMPUTER", "membershipCount": 0]])
        let policy = try GoldenFleetWorkspace.writeSnapshot(
            kind: "policy-status", dataDir: made.dataDir, at: at, rows: [["summary": [:]]])
        try Data("{ not json".utf8).write(to: groups)
        try Data("{ not json".utf8).write(to: policy)
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.unreadableKinds.sorted(), ["groups", "policy-status"])
        XCTAssertEqual(snapshot.loadError, .damaged(groups.lastPathComponent))
        XCTAssertNil(snapshot.emptyGroupCount)
        XCTAssertNil(snapshot.unscopedPolicyCount)
        XCTAssertEqual(snapshot.classicComputerGroupCount, 2, "the lists still read")
    }

    func testADamagedSearchesFileIsAFailureToo() throws {
        let made = try fixture()
        try Data(#"{"totalCount": 0, "results": "none"}"#.utf8).write(to: made.searches)
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.searches.lastPathComponent))
        XCTAssertEqual(snapshot.advancedSearchCount, 0)
        XCTAssertEqual(snapshot.classicComputerGroupCount, 2)
    }

    func testEveryFileDamagedLeavesAFailureNotTheEmptySnapshot() throws {
        let made = try fixture()
        for url in [made.computer, made.mobile, made.searches] {
            try Data("{ not json".utf8).write(to: url)
        }
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertFalse(snapshot.isDetected)
        XCTAssertNotNil(snapshot.loadError)
        XCTAssertEqual(snapshot.unreadableKinds.sorted(), [
            "advanced-mobile-device-searches", "classic-computer-groups",
            "classic-mobile-device-groups",
        ])
        XCTAssertNotEqual(snapshot, .empty)
    }

    /// The file name comes from a folder a peer can write; the sentence shows it as display
    /// text, with no control character in it.
    func testADamagedFilesNameIsShownAsDisplayText() throws {
        let made = try fixture()
        let folder = made.folder("classic-mobile-device-groups")
        let url = folder.appendingPathComponent("classic-mobile-device-groups_1\u{1B}[31m.json")
        try FileManager.default.removeItem(at: made.mobile)
        try Data("{ not json".utf8).write(to: url)
        let snapshot = GroupInventoryService.load(profile: profile)
        guard case .damaged(let shown)? = snapshot.loadError else {
            return XCTFail("a damaged file names itself: \(String(describing: snapshot.loadError))")
        }
        XCTAssertFalse(shown.unicodeScalars.contains { $0.value < 0x20 }, shown)
        XCTAssertTrue(shown.hasPrefix("classic-mobile-device-groups_1"), shown)
    }

    func testAFileNamedNullIsStillAnEmptyListNotDamage() throws {
        let made = try fixture()
        try Data("null".utf8).write(to: made.computer)
        let snapshot = GroupInventoryService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.classicComputerGroupCount, 0)
        XCTAssertEqual(snapshot.classicMobileGroupCount, 1)
    }

    func testEveryFailureHasASentenceThatNamesTheGroupSnapshot() {
        let cases: [PostureReadFailure] = [
            .configUnreadable, .folderNotUsed, .damaged("classic-computer-groups_2026-12-20.json"),
            .unreadable,
        ]
        for failure in cases {
            let text = GroupInventoryService.text(for: failure)
            XCTAssertTrue(text.contains("group snapshot"), text)
        }
    }
}
