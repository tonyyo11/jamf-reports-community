import Foundation
import XCTest
@testable import JamfReports

/// The seam: one predicate, one partition, one join, one denominator, one query scope.
final class FleetScopeTests: XCTestCase {

    private let on = FleetScope(excludesUnmanaged: true)

    // MARK: - Predicate and partition

    func testOnlyAnExplicitFalseIsUnmanaged() {
        for text in ["false", "no", "0", "Unmanaged", " FALSE "] {
            XCTAssertFalse(on.keeps(managedText: text), text)
        }
        for text in ["true", "yes", "1", "Managed", "", "  ", "pending", "maybe"] {
            XCTAssertTrue(on.keeps(managedText: text), text)
        }
        XCTAssertTrue(on.keeps(managed: nil))
        XCTAssertFalse(on.keeps(managed: false))
    }

    func testPartitionCountsLeftOutAndUnknownApart() {
        let states: [Bool?] = [true, false, nil, false, true, nil, nil]
        let result = on.partition(states) { $0 }
        XCTAssertEqual(result.kept.count, 5)
        XCTAssertEqual(result.leftOut, 2)
        XCTAssertEqual(result.unknown, 3)
    }

    func testOffReturnsTheInputAndCountsNothingLeftOut() {
        let states: [Bool?] = [true, false, nil]
        let result = FleetScope.whole.partition(states) { $0 }
        XCTAssertEqual(result.kept.count, 3)
        XCTAssertEqual(result.leftOut, 0)
        XCTAssertEqual(result.unknown, 0)
        XCTAssertTrue(FleetScope.whole.keeps(managedText: "false"))
        XCTAssertNil(FleetScope.whole.unmanagedKeys(computers: [], compliance: []))
        XCTAssertEqual(FleetScope.whole.queryScope(DeviceQuery()), DeviceQuery())
    }

    // MARK: - The join

    private func computer(
        id: String, serial: String?, remote: Any? = nil, general: Any? = nil
    ) -> [String: Any] {
        var generalBlock: [String: Any] = [:]
        if let remote { generalBlock["remoteManagement"] = ["managed": remote] }
        if let general { generalBlock["managed"] = general }
        var row: [String: Any] = ["id": id, "general": generalBlock]
        if let serial { row["hardware"] = ["serialNumber": serial] }
        return row
    }

    func testTheComputersTextWinsWhenNotBlankElseTheComplianceFlag() throws {
        let computers = [
            computer(id: "1", serial: "AAA", remote: false),
            computer(id: "2", serial: "BBB", remote: true),
            computer(id: "3", serial: "CCC"),                       // no flag: compliance decides
            computer(id: "4", serial: "DDD", general: "pending"),   // unparseable text wins
        ]
        let compliance: [[String: Any]] = [
            ["serial": "AAA", "managed": true],     // disagrees; computers wins
            ["serial": "BBB", "managed": false],    // disagrees; computers wins
            ["serial": "CCC", "managed": false],
            ["serial": "DDD", "managed": false],    // computers text is unparseable: unknown
            ["serial": "EEE", "managed": false],    // only compliance lists it
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: compliance))
        XCTAssertEqual(on.keeps(jamfID: "1", serial: nil, keys: keys), .leftOut)
        XCTAssertEqual(on.keeps(jamfID: "2", serial: nil, keys: keys), .kept)
        XCTAssertEqual(on.keeps(jamfID: nil, serial: "ccc", keys: keys), .leftOut)
        XCTAssertEqual(on.keeps(jamfID: "4", serial: "DDD", keys: keys), .kept)
        XCTAssertEqual(on.keeps(jamfID: nil, serial: "EEE", keys: keys), .leftOut)
        XCTAssertEqual(keys.unmanagedCount, 3)
        XCTAssertEqual(keys.unknownCount, 1)
        XCTAssertEqual(keys.macCount, 5)
    }

    func testASharedSerialAndARowWithNoKeyAreUnmatchedAndKept() throws {
        let computers = [
            computer(id: "1", serial: "SHARED", remote: false),
            computer(id: "2", serial: "SHARED", remote: true),
            computer(id: "3", serial: "OK", remote: false),
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: []))
        // Macs 1 and 2 share a serial, so a row keyed by it alone keeps both and matches neither.
        // Each has an ID of its own, so a row carrying both identifiers finds it: they are placed
        // and counted like the rows drop them (Decision 5, one placement rule).
        XCTAssertEqual(keys.macCount, 3)
        XCTAssertEqual(keys.placedCount, 3)
        XCTAssertEqual(keys.unmanagedCount, 2)
        XCTAssertEqual(on.keeps(jamfID: nil, serial: "SHARED", keys: keys), .unmatched)
        XCTAssertEqual(on.keeps(jamfID: nil, serial: nil, keys: keys), .unmatched)
        XCTAssertEqual(on.keeps(jamfID: "", serial: " ", keys: keys), .unmatched)
        XCTAssertEqual(on.keeps(jamfID: nil, serial: "NOT-LISTED", keys: keys), .unmatched)
        XCTAssertEqual(on.keeps(jamfID: nil, serial: "OK", keys: keys), .leftOut)
        XCTAssertTrue(FleetScope.KeepResult.unmatched.isKept)
        XCTAssertFalse(FleetScope.KeepResult.leftOut.isKept)
    }

    /// `unplaced(serial:)` says how many Macs `unplacedCount` holds for a serial, so the `security`
    /// rows of those Macs are not counted again.
    func testUnplacedCountsTheMacsTheJoinCannotPlaceForASerial() throws {
        let twins: [[String: Any]] = [
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
            computer(id: "3", serial: "OK", remote: false),
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: twins, compliance: []))
        XCTAssertEqual(keys.unplacedCount, 2)
        XCTAssertEqual(keys.unplaced(serial: "TWIN"), 2)
        XCTAssertEqual(keys.unplaced(serial: " twin "), 2, "trimmed and lowercased")
        XCTAssertEqual(keys.unplaced(serial: "OK"), 0, "placed by its ID")
        XCTAssertEqual(keys.unplaced(serial: "NOT-LISTED"), 0)
        XCTAssertEqual(keys.unplaced(serial: nil), 0)
        XCTAssertEqual(keys.unplaced(serial: "  "), 0)
    }

    /// The `security` rows of Macs the join cannot tie to a flag, as a run counts them.
    private func unmatchedSecurityMacs(
        computers: [[String: Any]], rows: [(name: String?, serial: String?)],
        recounted: Bool = true
    ) throws -> (total: Int, unplaced: Int) {
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: []))
        let run = SummaryScopeRun(
            pairedByHand: on, keys: keys, aggregate: computers.count, base: "security",
            overview: nil)
        let items = try JSONDecoder().decode([SecurityReportItem].self, from: try JSONSerialization
            .data(withJSONObject: rows.map { row -> [String: Any] in
                var item: [String: Any] = ["section": "device"]
                if let name = row.name { item["name"] = name }
                if let serial = row.serial { item["serial"] = serial }
                return item
            }))
        let added = ReportEngine.unmatchedSecurityMacs(run: run, items: items, recounted: recounted)
        return (keys.unplacedCount + added, keys.unplacedCount)
    }

    /// Two Macs with no Jamf ID share a serial, and each has a `security` row: the note counts
    /// the two Macs once, as `unplacedCount` does.
    func testSecurityRowsOfTheMacsTheJoinCannotPlaceAreNotCountedTwice() throws {
        let twins: [[String: Any]] = [
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
        ]
        let counted = try unmatchedSecurityMacs(
            computers: twins, rows: [("a", "TWIN"), ("b", "twin ")])
        XCTAssertEqual(counted.unplaced, 2)
        XCTAssertEqual(counted.total, 2, "the rows name the two Macs the join already counts")
        let more = try unmatchedSecurityMacs(
            computers: twins, rows: [("a", "TWIN"), ("b", "TWIN"), ("c", "TWIN")])
        XCTAssertEqual(more.total, 3, "a third Mac beyond the two the join holds")
    }

    /// One Mac of a shared serial is placed by its own ID and the other is not: their rows carry
    /// no ID, so both are unmatched, and the placed Mac's row is counted beyond the unplaced one.
    func testASharedSerialPlacedByOneMacAndNotTheOtherCountsBothRows() throws {
        let computers: [[String: Any]] = [
            computer(id: "3", serial: "SHARED", remote: true),
            ["general": [String: Any](), "hardware": ["serialNumber": "SHARED"]],
        ]
        let counted = try unmatchedSecurityMacs(
            computers: computers, rows: [("placed", "SHARED"), ("unplaced", "SHARED")])
        XCTAssertEqual(counted.unplaced, 1)
        XCTAssertEqual(counted.total, 2)
    }

    func testASecurityRowWithNoSerialIsCountedOncePerRow() throws {
        let counted = try unmatchedSecurityMacs(
            computers: [computer(id: "1", serial: "ONE", remote: true)],
            rows: [("x", nil), ("x", nil), ("y", nil), (nil, nil), (nil, nil)])
        XCTAssertEqual(counted.total, 4, "x once, y, and each row with no name or serial")
    }

    func testSecurityRowsAreNotCountedWhenTheyDidNotRecountTheShares() throws {
        let counted = try unmatchedSecurityMacs(
            computers: [computer(id: "1", serial: "ONE", remote: true)],
            rows: [("x", "UNLISTED")], recounted: false)
        XCTAssertEqual(counted.total, 0)
    }

    func testNoReadableSourceGivesNoKeysNotZeroLeftOut() {
        XCTAssertNil(on.unmanagedKeys(computers: nil, compliance: nil))
        XCTAssertEqual(
            on.unmanagedKeys(computers: [], compliance: nil)?.unreadable, [.compliance])
        XCTAssertEqual(
            on.unmanagedKeys(computers: nil, compliance: [])?.unreadable, [.computers])
        XCTAssertEqual(on.unmanagedKeys(computers: [], compliance: [])?.unreadable, [])
    }

    func testOffKeepsEveryRowWithoutKeys() {
        XCTAssertEqual(FleetScope.whole.keeps(jamfID: "1", serial: "A", keys: nil), .kept)
    }

    // MARK: - Denominator and query

    private func overview(managed: String, unmanaged: String) -> [Any] {
        [["section": "Fleet", "resource": "Managed Computers", "value": managed],
         ["section": "Fleet", "resource": "Unmanaged Computers", "value": unmanaged]]
    }

    func testKeptMacTotalSubtractsWhenTheAggregateIsManagedPlusUnmanaged() {
        let totals = FleetScope.keptMacTotal(
            aggregate: 600, macsLeftOut: 40, overview: overview(managed: "560", unmanaged: "40"))
        XCTAssertEqual(totals.kept, 560)
        XCTAssertEqual(totals.wholeFleet, 600)
        XCTAssertFalse(totals.aggregateAlreadyExcluded)
    }

    func testKeptMacTotalIsUnknownNotSubtractedWithMacsLeftOutAndNoReadableOverview() {
        let none = FleetScope.keptMacTotal(aggregate: 600, macsLeftOut: 40, overview: nil)
        XCTAssertNil(none.kept, "the base is unknown: subtracting could remove them twice")
        XCTAssertEqual(none.wholeFleet, 600)
        XCTAssertNil(FleetScope.keptMacTotal(
            aggregate: 600, macsLeftOut: 40, overview: overview(managed: "N/A", unmanaged: "40"))
            .kept, "an overview row that cannot be read says nothing about the base either")
        XCTAssertEqual(
            FleetScope.keptMacTotal(aggregate: 600, macsLeftOut: 0, overview: nil).kept, 600,
            "nothing left out: the base cannot matter")
    }

    func testKeptMacTotalSubtractsNothingWhenTheAggregateIsAlreadyManagedOnly() {
        let totals = FleetScope.keptMacTotal(
            aggregate: 560, macsLeftOut: 40, overview: overview(managed: "560", unmanaged: "40"))
        XCTAssertEqual(totals.kept, 560, "subtracting would remove the 40 twice")
        XCTAssertEqual(totals.wholeFleet, 600, "the agent denominator still counts them")
        XCTAssertTrue(totals.aggregateAlreadyExcluded)
    }

    func testAnOverviewWithNoUnmanagedMacsNeverMakesTheAggregateAlreadyExcluded() {
        let zero = FleetScope.keptMacTotal(
            aggregate: 100, macsLeftOut: 0, overview: overview(managed: "100", unmanaged: "0"))
        XCTAssertEqual(zero.kept, 100)
        XCTAssertFalse(zero.aggregateAlreadyExcluded)
    }

    func testKeptMacTotalIsNilNotZeroWhenMoreRowsAreLeftOutThanTheAggregateHolds() {
        let known = overview(managed: "0", unmanaged: "5")
        let totals = FleetScope.keptMacTotal(aggregate: 5, macsLeftOut: 9, overview: known)
        XCTAssertNil(totals.kept)
        XCTAssertEqual(totals.wholeFleet, 5)
        XCTAssertEqual(FleetScope.keptMacTotal(aggregate: 5, macsLeftOut: 5, overview: known).kept,
                       0, "every Mac left out is a measured zero")
    }

    func testQueryScopeAddsTheKeptPredicateOnce() {
        let scoped = on.queryScope(DeviceQuery(predicates: [.needsAttention]))
        XCTAssertEqual(scoped.predicates, [.needsAttention, FleetScope.keptPredicate])
        XCTAssertEqual(on.queryScope(scoped), scoped)
    }

    func testQueriesForBinaryMissingUnmanagedAndSafetyNetKeepEveryMac() {
        let stamps = EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)
        let seeing: [DevicePredicate] = [
            .reason(.noJamfBinary), .reason(.unmanaged), .noPrestage(stamps),
            .reading(.managed, .off), .anyOf([.reason(.stale), .reason(.noJamfBinary)]),
        ]
        for predicate in seeing {
            let query = DeviceQuery(predicates: [.needsAttention, predicate])
            XCTAssertEqual(on.queryScope(query), query, "\(predicate)")
        }
        let other = DeviceQuery(predicates: [.reason(.stale)])
        XCTAssertNotEqual(on.queryScope(other), other)
    }

    func testTheKeptPredicateIsOnNotReportedOrNotCollectedNeverOff() {
        guard case .anyOf(let options) = FleetScope.keptPredicate else {
            return XCTFail("expected anyOf")
        }
        XCTAssertEqual(options, [
            .reading(.managed, .on), .reading(.managed, .notReported),
            .reading(.managed, .notCollected),
        ])
    }

    // MARK: - The agreement fixture

    func testTheFixtureFleetJoinsAsTheSpecDescribes() throws {
        let dir = TestFixtures.dir("fleet-scope")
        func rows(_ kind: String) throws -> [[String: Any]] {
            let data = try Data(contentsOf: dir.appendingPathComponent("\(kind)/\(kind).json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        }
        let keys = try XCTUnwrap(on.unmanagedKeys(
            computers: try rows("computers"), compliance: try rows("device-compliance")))
        XCTAssertEqual(keys.macCount, 30)
        XCTAssertEqual(keys.unmanagedCount, 4)
        XCTAssertEqual(keys.unknownCount, 2)
        var kept = 0, left = 0, unmatched = 0
        for row in try rows("security") where row["section"] as? String == "device" {
            switch on.keeps(jamfID: nil, serial: row["serial"] as? String, keys: keys) {
            case .kept: kept += 1
            case .leftOut: left += 1
            case .unmatched: unmatched += 1
            }
        }
        // Macs 7 and 8 share a serial and Mac 9 has none: three rows cannot be placed.
        XCTAssertEqual(left, 4)
        XCTAssertEqual(unmatched, 3)
        XCTAssertEqual(kept + left + unmatched, 30)
        let mobile = try rows("mobile-devices-list")
        let split = on.partition(mobile) {
            ($0["general"] as? [String: Any])?["managed"] as? Bool
        }
        XCTAssertEqual(split.kept.count, 8)
        XCTAssertEqual(split.leftOut, 2)
    }

    /// The fixture's two binary-missing Macs (one unmanaged, one managed and never inventoried)
    /// stay binary missing through the merge, and the scope never touches that count.
    func testTheFixtureHasExactlyTwoBinaryMissingMacs() throws {
        let dir = TestFixtures.dir("fleet-scope")
        func rows(_ kind: String) throws -> [[String: Any]] {
            let data = try Data(contentsOf: dir.appendingPathComponent("\(kind)/\(kind).json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        }
        let records = DeviceInventoryService.records(
            computerRows: try rows("computers"), complianceRows: try rows("device-compliance"),
            snapshotDate: Date(timeIntervalSince1970: 1_797_000_000)).records
        XCTAssertEqual(records.count, 30)
        XCTAssertEqual(records.filter(\.isBinaryMissing).count, 2)
    }

    /// A serial several compliance rows share names no one Mac, so its contact is not counted.
    func testASharedComplianceSerialIsNoContact() throws {
        let computers = [computer(id: "1", serial: "A", remote: false)]
        let row: [String: Any] = ["serial": "A", "days_since_contact": "2"]
        func noBinary(_ compliance: [[String: Any]]) throws -> Int {
            try XCTUnwrap(on.unmanagedKeys(computers: computers, compliance: compliance))
                .unmanagedNoBinaryCount
        }
        XCTAssertEqual(try noBinary([row]), 0, "one row dates a contact")
        XCTAssertEqual(try noBinary([row, row]), 1)
    }
}
