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

    /// `countsUnplaced` says a serial belongs to a Mac the join cannot place, so a `security` row
    /// of a Mac `unplacedCount` already holds is not counted again.
    func testCountsUnplacedSaysWhetherASerialBelongsToAMacTheJoinCannotPlace() throws {
        let twins: [[String: Any]] = [
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
            computer(id: "3", serial: "OK", remote: false),
        ]
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: twins, compliance: []))
        XCTAssertEqual(keys.unplacedCount, 2)
        XCTAssertTrue(keys.countsUnplaced(serial: "TWIN"))
        XCTAssertTrue(keys.countsUnplaced(serial: " twin "), "trimmed and lowercased")
        XCTAssertFalse(keys.countsUnplaced(serial: "OK"), "placed by its ID")
        XCTAssertFalse(keys.countsUnplaced(serial: "NOT-LISTED"))
        XCTAssertFalse(keys.countsUnplaced(serial: nil))
        XCTAssertFalse(keys.countsUnplaced(serial: "  "))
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
}
