import Foundation
import XCTest
@testable import JamfReports

/// One placement rule (unmanaged-exclusion design, Decision 5): a Mac is placed when a row that
/// carries all of its own identifiers finds it, which is how the row filter reads a `security`
/// or compliance row. The left-out, unknown and no-binary counts and `keptComputers` all use it,
/// so the Macs a day subtracts are the Macs its rows drop.
final class UnmanagedPlacementTests: XCTestCase {

    private let on = FleetScope(excludesUnmanaged: true)

    private func computer(
        id: String?, serial: String?, remote: Any? = nil, general: Any? = nil
    ) -> [String: Any] {
        var generalBlock: [String: Any] = [:]
        if let remote { generalBlock["remoteManagement"] = ["managed": remote] }
        if let general { generalBlock["managed"] = general }
        var row: [String: Any] = ["general": generalBlock]
        if let id { row["id"] = id }
        if let serial { row["hardware"] = ["serialNumber": serial] }
        return row
    }

    func testAMacWhoseSerialAnotherMacSharesIsPlacedByItsId() throws {
        let computers = [
            computer(id: "1", serial: "SHARED", remote: false),
            computer(id: "2", serial: "SHARED", remote: true),
            computer(id: "3", serial: "OK", remote: false),
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: []))
        XCTAssertEqual(keys.placedCount, 3, "an ID that resolves alone places the Mac")
        XCTAssertEqual(keys.unplacedCount, 0)
        XCTAssertEqual(keys.unmanagedCount, 2, "Mac 1 is dropped by its row, so it is subtracted")
        XCTAssertEqual(on.keeps(jamfID: "1", serial: "SHARED", keys: keys), .leftOut)
        XCTAssertEqual(on.keeps(jamfID: "2", serial: "SHARED", keys: keys), .kept)
    }

    func testTheCountsAndTheRowFilterDropTheSameMacs() throws {
        // Every identifier shape: unique, shared serial, shared id, a missing id, a missing serial,
        // and a Mac with neither. Unmanaged, managed and unknown states throughout.
        let computers = [
            computer(id: "1", serial: "A", remote: false),
            computer(id: "2", serial: "B", remote: true),
            computer(id: "3", serial: "S", remote: false),
            computer(id: "4", serial: "S", remote: false),
            computer(id: "5", serial: "C", remote: false),
            computer(id: "5", serial: "D", remote: false),
            computer(id: nil, serial: "E", remote: false),
            computer(id: "6", serial: nil, remote: false),
            computer(id: nil, serial: "S", remote: false),
            computer(id: "7", serial: "F"),
            computer(id: nil, serial: nil, remote: false),
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: []))
        let kept = on.keptComputers(computers, keys: keys)
        // Counted by hand from the rows, not through the index the code under test uses: an id or
        // a serial that no other row shares places a Mac (rows 1 to 8 and 10); the last
        // serial-only "S" row shares its serial and the last row has neither, so neither is
        // placed. Of the nine placed, rows 1 and 3 to 8 are flagged false, row 2 true, row 10
        // unset.
        XCTAssertEqual(keys.macCount, 11)
        XCTAssertEqual(keys.placedCount, 9)
        XCTAssertEqual(keys.unplacedCount, 2)
        XCTAssertEqual(keys.unmanagedCount, 7)
        XCTAssertEqual(keys.unknownCount, 1)
        XCTAssertEqual(
            computers.count - kept.count, keys.unmanagedCount,
            "the Macs the rows drop are the Macs the day subtracts")
    }

    func testAnUnplacedMacIsKeptWhateverItsFlagSays() throws {
        let computers = [
            computer(id: "1", serial: "S", remote: false),
            computer(id: nil, serial: "S", remote: false),
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: []))
        // Mac 1 resolves by its id; the serial-only record shares its serial with Mac 1 and so
        // resolves to nothing.
        XCTAssertEqual(keys.placedCount, 1)
        XCTAssertEqual(keys.unplacedCount, 1)
        XCTAssertEqual(keys.unmanagedCount, 1)
        XCTAssertEqual(on.keptComputers(computers, keys: keys).count, 1)
    }

    func testTheNoBinaryCountReadsTheSamePlacement() throws {
        // A Mac with no check-in date and a shared serial but a unique id: placed, left out, and
        // one of the Macs Outreach still lists.
        let computers = [
            computer(id: "1", serial: "SHARED", remote: false),
            computer(id: "2", serial: "SHARED", remote: false),
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: []))
        XCTAssertEqual(keys.unmanagedCount, 2)
        XCTAssertEqual(keys.unmanagedNoBinaryCount, 2)
    }
}

/// A day's matched shares (Protect, Security Cloud) leave out the Macs the day's own summary
/// did: the summary's resolved keys travel to the finalize step (`LandedSources.scopeKeys`)
/// instead of the loaders rebuilding them from whatever files are newest.
final class UnmanagedFinalizeKeysTests: XCTestCase {

    private nonisolated(unsafe) var fixture: FleetScopeWorkspace!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: "finalize-keys", test: self)
    }

    /// Mac 5 has no flag in `computers`; only a `device-compliance` file older than
    /// `max_cache_age_hours` calls it unmanaged. The summary ignores that file as absent.
    private func installWithAnOldComplianceFile() throws -> String {
        try fixture.install()
        var compliance = try fixture.fixtureRows("device-compliance")
        for index in compliance.indices where compliance[index]["serial"] as? String == "FXTR0205FS" {
            compliance[index]["managed"] = false
        }
        try FileManager.default.removeItem(
            at: fixture.dataDir.appendingPathComponent("device-compliance"))
        try fixture.write(
            "device-compliance", rows: compliance,
            day: FleetScopeWorkspace.day.addingTimeInterval(-10 * 3600))
        return FleetScopeWorkspace.configText + "jamf_cli:\n  max_cache_age_hours: 2\n"
    }

    func testTheSummaryHandsItsKeysToTheRun() throws {
        let yaml = try installWithAnOldComplianceFile()
        let landed = LandedSources()
        let day = try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: yaml)
        }
        XCTAssertEqual(day.fleetScope?.macsLeftOut, 4, "set up: the old file is ignored")
        XCTAssertEqual(landed.scopeKeys?.unmanagedCount, 4)
    }

    func testTheSplitFollowsTheKeysItIsGivenNotTheNewestFiles() throws {
        let yaml = try installWithAnOldComplianceFile()
        let landed = LandedSources()
        let day = try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: yaml)
        }
        let on = FleetScopeWorkspace.on
        // Left to read the files itself, the split counts Mac 5 as well: it disagrees with the day.
        let alone = try XCTUnwrap(
            DeviceInventoryService.cachedComputerRecordsSplit(profile: fixture.profile, scope: on))
        XCTAssertEqual(alone.leftOut.count, (day.fleetScope?.macsLeftOut ?? 0) + 1)
        let given = try XCTUnwrap(DeviceInventoryService.cachedComputerRecordsSplit(
            profile: fixture.profile, scope: on, keys: landed.scopeKeys))
        XCTAssertEqual(given.leftOut.count, day.fleetScope?.macsLeftOut)
        XCTAssertEqual(given.kept.count + given.leftOut.count, 30)
    }
}

/// An unmanaged Mac that shares its serial with another and has an ID of its own: the `computers`
/// rows find it by that ID and drop it, while the `security` and `device-compliance` rows carry no
/// ID and look it up by serial alone, which a shared serial never matches. The Mac total drops
/// it; the control shares cannot be recounted without it, so they stay whole fleet and say so,
/// and a stale row of its own is still counted (Decision 5).
final class UnmanagedSharedSerialTests: XCTestCase {

    /// Mac 7 turns unmanaged; Mac 8 keeps its flag and the serial they share. `mac7Stale` marks
    /// Mac 7's `device-compliance` row stale.
    private func workspace(_ profile: String, mac7Stale: Bool = false) throws -> FleetScopeWorkspace {
        let fixture = try FleetScopeWorkspace(profile: profile, test: self)
        try fixture.install()
        var computers = try fixture.fixtureRows("computers")
        for index in computers.indices
        where (computers[index]["general"] as? [String: Any])?["name"] as? String == "Fleet-Mac-07" {
            var general = try XCTUnwrap(computers[index]["general"] as? [String: Any])
            var remote = try XCTUnwrap(general["remoteManagement"] as? [String: Any])
            remote["managed"] = false
            general["remoteManagement"] = remote
            computers[index]["general"] = general
        }
        try fixture.write("computers", rows: computers)
        if mac7Stale {
            var compliance = try fixture.fixtureRows("device-compliance")
            for index in compliance.indices
            where compliance[index]["name"] as? String == "Fleet-Mac-07" {
                compliance[index]["stale"] = true
                compliance[index]["days_since_contact"] = "90"
            }
            try fixture.write("device-compliance", rows: compliance)
        }
        return fixture
    }

    func testTheMacTotalDropsTheMacItsIDPlacesAndTheSharesStayWholeFleet() throws {
        let day = try workspace("shared-serial").writeSummary(config: FleetScopeWorkspace.configText)
        let scope = try XCTUnwrap(day.fleetScope)
        XCTAssertEqual(scope.macsLeftOut, 5, "the four unmanaged Macs and Mac 7, found by its ID")
        XCTAssertEqual(day.totalDevices, 25)
        XCTAssertTrue(
            scope.securityWholeFleet,
            "a serial-only row cannot find Mac 7, so the shares are not recounted and say so")
    }

    func testTheStaleCountOverRowsWithNoIDStillHoldsTheDroppedMac() throws {
        let fresh = try workspace("shared-serial-fresh")
            .writeSummary(config: FleetScopeWorkspace.configText)
        let stale = try workspace("shared-serial-stale", mac7Stale: true)
            .writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(stale.totalDevices, 25, "set up: Mac 7 is out of the total")
        XCTAssertEqual(
            try XCTUnwrap(stale.staleCount), try XCTUnwrap(fresh.staleCount) + 1,
            "its compliance row has no ID, so the dropped Mac's stale row is still counted")
    }
}
