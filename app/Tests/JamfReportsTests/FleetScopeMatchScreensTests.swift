import Foundation
import XCTest
@testable import JamfReports

/// The Protect and Security Cloud screens show the match share the summary records
/// (unmanaged-exclusion design, Decision 4 and the rule "one figure, one source"): both read
/// the scoped entry points in `DeviceCorrelation`, so with the switch on the share counts the
/// kept devices on both sides and its note says only what was left out.
@MainActor
final class FleetScopeMatchScreensTests: XCTestCase {
    private let profile = "matchscreens"
    private let on = FleetScope(excludesUnmanaged: true)
    private nonisolated(unsafe) var dataDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-MatchScreens-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try "jamf_cli:\n  data_dir: \"jamf-cli-data\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: Fixtures

    private func installComputers() throws {
        func mac(_ name: String, id: String, serial: String, managed: Bool) -> [String: Any] {
            ["id": id, "general": ["name": name, "remoteManagement": ["managed": managed]],
             "udid": "UDID-\(name)", "hardware": ["serialNumber": serial]]
        }
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows = [mac("Left", id: "301", serial: "SER301", managed: false),
                    mac("Kept", id: "302", serial: "SER302", managed: true)]
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: folder.appendingPathComponent("computers_20261217T060000.json"))
    }

    private func protectRow(uuid: String, serial: String? = nil) throws -> ProtectComputerRow {
        var object: [String: Any] = ["hostname": "host", "uuid": uuid]
        object["serial"] = serial
        let data = try JSONSerialization.data(withJSONObject: [object])
        return try XCTUnwrap(JSONDecoder().decode([ProtectComputerRow].self, from: data).first)
    }

    private func mac(_ key: String, managed: Bool) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: .jamfProComputer, platform: .macOS, name: key, sourceID: key,
            collected: Date(timeIntervalSince1970: 1_790_000_000))
        device.readings[.managed] = FleetDevice.onOff(managed)
        return device
    }

    // MARK: The coverage row above both screens

    func testTheCoverageRowCountsTheSameMatchAsTheProtectScreenWithTheSwitchOn() throws {
        try installComputers()
        let protect = [try protectRow(uuid: "udid-left", serial: "SER301"),
                       try protectRow(uuid: "udid-kept", serial: "SER302"),
                       try protectRow(uuid: "udid-stranger", serial: "SER999")]
        let whole = ProtectProCorrelation.load(
            protect: protect, profile: profile, demoMode: false)
        let matches = PartHostView.coverageMatches(
            stored: (protect: whole, securityCloud: nil), counted: [.protect],
            inventory: .jamfPro, profile: profile, demoMode: false, scope: on, withheld: [:],
            protectRows: { protect }, securityCloudRead: nil)
        XCTAssertEqual(whole?.matchedShare, MobileSummary.Share(met: 2, of: 3))
        XCTAssertEqual(matches.protect?.matchedShare, MobileSummary.Share(met: 1, of: 2),
                       "the row of the left-out Mac leaves both sides, as on the screen below")
    }

    func testTheCoverageRowKeepsTheStoresMatchWithTheSwitchOffAndReadsNoRows() throws {
        try installComputers()
        let protect = [try protectRow(uuid: "udid-left", serial: "SER301"),
                       try protectRow(uuid: "udid-kept", serial: "SER302"),
                       try protectRow(uuid: "udid-stranger", serial: "SER999")]
        let stored = ProtectProCorrelation.load(protect: protect, profile: profile, demoMode: false)
        XCTAssertEqual(stored?.matchedShare, MobileSummary.Share(met: 2, of: 3))
        var read = false
        let matches = PartHostView.coverageMatches(
            stored: (protect: stored, securityCloud: nil), counted: [.protect],
            inventory: .jamfPro, profile: profile, demoMode: false, scope: .whole, withheld: [:],
            protectRows: { read = true; return [] }, securityCloudRead: nil)
        XCTAssertEqual(matches.protect?.matchedShare, MobileSummary.Share(met: 2, of: 3))
        XCTAssertFalse(read, "no scope, nothing to rebuild")
    }

    /// jamf-cli prints `[]` for no Macs, so a `null` computers file is as unreadable to the match
    /// as a truncated one, and `[]` is an inventory of no Macs.
    func testANullComputersFileIsUnreadableToTheMatchAndAnEmptyListIsNoMacs() throws {
        try installComputers()
        let file = dataDir.appendingPathComponent("computers/computers_20261217T060000.json")
        try Data("null".utf8).write(to: file)
        guard case .unreadable = DeviceInventoryService.readComputerRecordsSplit(
            profile: profile, scope: on) else { return XCTFail("a null file is unreadable") }
        try Data("[]".utf8).write(to: file)
        guard case .read(let kept, _, _) = DeviceInventoryService.readComputerRecordsSplit(
            profile: profile, scope: on) else { return XCTFail("an empty list is read") }
        XCTAssertTrue(kept.isEmpty)
    }

    /// A `computers` file that is there and cannot be read is not an inventory of no Macs: the
    /// Protect screen, the Security Cloud screen and the coverage row all keep the match the
    /// store holds, where an empty inventory would have replaced it with "no inventory".
    func testAnUnreadableComputersFileLeavesTheStoredMatchAtEveryScreen() throws {
        try installComputers()
        let protect = [try protectRow(uuid: "udid-left", serial: "SER301"),
                       try protectRow(uuid: "udid-kept", serial: "SER302")]
        let stored = ProtectProCorrelation.load(protect: protect, profile: profile, demoMode: false)
        XCTAssertEqual(stored?.matchedShare, MobileSummary.Share(met: 2, of: 2), "set up")
        let file = dataDir.appendingPathComponent("computers/computers_20261217T060000.json")
        try Data("[{\"id\": ".utf8).write(to: file)

        XCTAssertNil(DeviceInventoryService.cachedComputerRecordsSplit(profile: profile, scope: on))
        guard case .unreadable = DeviceInventoryService.readComputerRecordsSplit(
            profile: profile, scope: on) else { return XCTFail("a truncated file is unreadable") }
        let made = ProtectPartModel.matchUnderScope(
            protect: protect, profile: profile, demoMode: false, school: false,
            devices: [mac("a", managed: true)], scope: on)
        XCTAssertNil(made.match, "the store's own match stands")
        let mobile = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [], richDevices: [], profiles: [],
            sourceFile: nil, snapshotDate: nil)
        XCTAssertNil(
            SecurityCloudCorrelation.load(
                rows: [SecurityRiskRow(externalId: "udid-kept", osType: "macOS")], profile: profile,
                mobile: mobile, scope: on, mobileScope: on),
            "mobile devices alone would be a different inventory from the one the store matched")
        let matches = PartHostView.coverageMatches(
            stored: (protect: stored, securityCloud: nil), counted: [.protect],
            inventory: .jamfPro, profile: profile, demoMode: false, scope: on, withheld: [:],
            protectRows: { protect }, securityCloudRead: nil)
        XCTAssertEqual(matches.protect?.matchedShare, stored?.matchedShare)
    }

    /// The store builds no match for a withheld layer, so the row must not rebuild one: it
    /// would print platform lines from a list the card says it is withholding.
    func testTheCoverageRowRebuildsNoWithheldLayerAndReadsNoRowsForIt() throws {
        try installComputers()
        let protect = [try protectRow(uuid: "udid-left", serial: "SER301"),
                       try protectRow(uuid: "udid-kept", serial: "SER302"),
                       try protectRow(uuid: "udid-stranger", serial: "SER999")]
        let stored = ProtectProCorrelation.load(protect: protect, profile: profile, demoMode: false)
        var read = false
        let matches = PartHostView.coverageMatches(
            stored: (protect: stored, securityCloud: nil), counted: [.protect],
            inventory: .jamfPro, profile: profile, demoMode: false, scope: on,
            withheld: [.protect: 24], protectRows: { read = true; return protect },
            securityCloudRead: nil)
        XCTAssertEqual(matches.protect?.matchedShare, stored?.matchedShare,
                       "a rebuild over the kept devices would be 1 of 2")
        XCTAssertFalse(read)
    }

    /// The row and the card are one function over one fixture: the same share, not a literal.
    func testTheCoverageRowAndTheProtectCardShowOneShare() throws {
        try installComputers()
        let protect = [try protectRow(uuid: "udid-left", serial: "SER301"),
                       try protectRow(uuid: "udid-kept", serial: "SER302"),
                       try protectRow(uuid: "udid-stranger", serial: "SER999")]
        let row = PartHostView.coverageMatches(
            stored: (protect: nil, securityCloud: nil), counted: [.protect],
            inventory: .jamfPro, profile: profile, demoMode: false, scope: on, withheld: [:],
            protectRows: { protect }, securityCloudRead: nil).protect
        let card = ProtectPartModel.matchUnderScope(
            protect: protect, profile: profile, demoMode: false, school: false,
            devices: [], scope: on).match
        XCTAssertNotNil(row?.matchedShare)
        XCTAssertEqual(row?.matchedShare, card?.matchedShare)
    }

    // MARK: What the Protect screen rebuilds the match from

    func testTheProtectScreenRebuildsItsCountsWhenTheSnapshotLands() {
        func key(_ revision: Int) -> String {
            ProtectPartModel.noRecordKey(
                source: "false|p", storeRevision: 3, storeLoaded: true, withheld: nil,
                hasInventory: true, school: false, opensDeviceList: true, snapshotRevision: revision)
        }
        XCTAssertNotEqual(key(0), key(1),
                          "the counts copy the snapshot's rows when they start, so a later one restarts them")
        XCTAssertEqual(key(1), key(1))
    }

    /// The key function is pure; this pins that the screen raises the revision when its snapshot
    /// lands and feeds it to the key, so deleting either line fails here.
    func testTheProtectScreenFeedsItsSnapshotRevisionToTheKey() throws {
        let view = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/ProtectView.swift")
        let text = try String(contentsOf: view, encoding: .utf8)
        XCTAssertTrue(text.contains("loadedSource = source\n        snapshotRevision += 1"))
        XCTAssertTrue(text.contains("snapshotRevision: snapshotRevision)"))
        XCTAssertTrue(text.contains("loadedSource == dataSource"),
                      "the counts wait for the snapshot they copy")
    }

    /// The demo Protect match is built from every demo Mac, scope or not; it is the kept share
    /// only while no demo Mac is unmanaged. If one ever is, the demo match must be rebuilt.
    func testNoDemoMacIsLeftOutSoTheDemoProtectMatchIsTheKeptShare() {
        let split = on.partition(DemoData.outreachRecords) { BinaryMissing.managed($0.managedState) }
        XCTAssertEqual(split.leftOut, 0)
        XCTAssertFalse(DemoData.outreachRecords.isEmpty)
    }

    // MARK: Protect

    func testTheProtectScreenCountsTheKeptMacsOnBothSidesUnderTheScope() throws {
        try installComputers()
        let protect = [try protectRow(uuid: "udid-left", serial: "SER301"),
                       try protectRow(uuid: "udid-kept", serial: "SER302"),
                       try protectRow(uuid: "udid-stranger", serial: "SER999")]
        let devices = [mac("a", managed: true), mac("b", managed: false)]
        let made = ProtectPartModel.matchUnderScope(
            protect: protect, profile: profile, demoMode: false, school: false,
            devices: devices, scope: on)
        let match = try XCTUnwrap(made.match)
        XCTAssertEqual(match.matchedShare, .init(met: 1, of: 2),
                       "the row of the left-out Mac is not counted, as the summary counts it")
        let note = try XCTUnwrap(made.note)
        XCTAssertEqual(note.macsLeftOut, 1)
        XCTAssertFalse(note.englishText.contains("count every device"),
                       "the share no longer counts the whole fleet")
        XCTAssertTrue(note.englishText.contains("1 unmanaged Mac is left out of these figures."))
    }

    func testTheProtectScreenKeepsTheStoresMatchWithTheSwitchOff() throws {
        try installComputers()
        let made = ProtectPartModel.matchUnderScope(
            protect: [try protectRow(uuid: "udid-kept", serial: "SER302")], profile: profile,
            demoMode: false, school: false, devices: [], scope: .whole)
        XCTAssertNil(made.match, "the store's whole-fleet match is the figure")
        XCTAssertNil(made.note)
    }

    /// A match the screen rebuilds reads the newest files of any age, where the day's summary
    /// reads them under the cache limit, so both cards say so; the store's own match does not.
    func testARebuiltMatchSaysItReadsTheNewestFilesWhateverTheirAge() throws {
        try installComputers()
        let sentence = "This match reads the newest collected files, whatever their age."
        let rebuilt = ProtectPartModel.matchUnderScope(
            protect: [try protectRow(uuid: "udid-kept")], profile: profile, demoMode: false,
            school: false, devices: [mac("a", managed: true)], scope: on)
        XCTAssertNotNil(rebuilt.match)
        XCTAssertTrue(try XCTUnwrap(rebuilt.note).englishText.contains(sentence))
        let stored = ProtectPartModel.matchUnderScope(
            protect: [try protectRow(uuid: "udid-kept")], profile: profile, demoMode: false,
            school: false, devices: [mac("a", managed: true)], scope: .whole)
        XCTAssertNil(stored.note, "the switch off draws no note")
        let direct = FleetScopeNote.matchShare(
            devices: [mac("a", managed: true)], scope: on, macsOnly: true, rebuilt: true)
        XCTAssertEqual(direct?.sentences.last, sentence)
        XCTAssertFalse(try XCTUnwrap(FleetScopeNote.matchShare(
            devices: [mac("a", managed: true)], scope: on, macsOnly: true)).englishText
            .contains("newest collected files"))
    }

    func testTheProtectScreenSaysItCountsEveryMacWhenTheScopedMatchCannotBeRead() throws {
        // No computers snapshot: the scoped entry point returns nil, the store's match stays,
        // and the note says that match counts every device.
        let made = ProtectPartModel.matchUnderScope(
            protect: [try protectRow(uuid: "udid-kept")], profile: profile, demoMode: false,
            school: false, devices: [mac("a", managed: true)], scope: on)
        XCTAssertNil(made.match)
        XCTAssertTrue(try XCTUnwrap(made.note).englishText.contains(
            "count every device, unmanaged ones included: Protect match."))
    }

    func testAnUnreadableConfigSaysTheMacsCouldNotBeCountedOnTheProtectScreen() throws {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        let made = ProtectPartModel.matchUnderScope(
            protect: [], profile: profile, demoMode: false, school: false, devices: [],
            scope: unreadable)
        XCTAssertNil(made.match)
        XCTAssertEqual(made.note?.sentences, ["Unmanaged Macs could not be counted this run."])
    }

    // MARK: Security Cloud

    func testTheSecurityCloudScreenReadsTheScopedMatchTheSummaryReads() throws {
        try installComputers()
        let rows = ["udid-left", "udid-kept", "stranger"].map {
            SecurityRiskRow(externalId: $0, osType: "macOS")
        }
        let match = try XCTUnwrap(SecurityCloudPartModel.correlationUnderScope(
            read: .rows(rows), profile: profile, demoMode: false, scope: on))
        XCTAssertEqual(match.securityCount, 2, "the row of the left-out Mac is not counted")
        XCTAssertNil(SecurityCloudPartModel.correlationUnderScope(
            read: .rows(rows), profile: profile, demoMode: false, scope: .whole),
                     "the switch off keeps the store's match")
    }

    func testTheSecurityCloudNoteNamesTheWholeFleetShareOnlyWhenTheShareIsWholeFleet() {
        var kept = mac("a", managed: true)
        kept.layers[.securityCloud] = .record
        var left = mac("b", managed: false)
        left.layers[.securityCloud] = .record
        func note(scoped: Bool) -> String? {
            SecurityCloudPartModel.make(
                read: .rows([SecurityRiskRow(externalId: "a", osType: "macOS")]),
                correlation: nil, devices: [kept, left], withheldHours: nil, skipReason: nil,
                confirmed: true, collected: nil, matchable: true, opensDeviceList: false,
                scope: on, matchIsScoped: scoped).scopeNote?.englishText
        }
        XCTAssertFalse(try XCTUnwrap(note(scoped: true)).contains("count every device"))
        XCTAssertTrue(try XCTUnwrap(note(scoped: false)).contains(
            "count every device, unmanaged ones included: Security Cloud match."))
    }
}
