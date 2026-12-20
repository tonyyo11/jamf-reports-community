import XCTest
@testable import JamfReports

/// Two rows of one Mac that disagree about a fact leave it unknown, and a third row that
/// carries a value must not bring one of the two answers back: the verdict cannot depend on the
/// order the rows come in. The facts merged this way are `management` and `hardwareEncrypted`.
final class DeviceRecordMergeOrderTests: XCTestCase {

    private func permutations<T>(_ items: [T]) -> [[T]] {
        guard items.count > 1 else { return [items] }
        return items.indices.flatMap { index -> [[T]] in
            var rest = items
            let head = rest.remove(at: index)
            return permutations(rest).map { [head] + $0 }
        }
    }

    private func record(supervised: Bool?) -> DeviceInventoryRecord {
        var row = DeviceInventoryRecord.empty(id: "a", source: "computers.json")
        row.management = supervised.map { ManagementFacts(item: ["general": ["supervised": $0]]) }
        return row
    }

    private func merged(_ rows: [DeviceInventoryRecord]) -> DeviceInventoryRecord {
        var result = rows[0]
        for next in rows.dropFirst() { result.merge(next) }
        return result
    }

    /// A row with no facts (another source) is neither an answer nor a disagreement.
    func testManagementFactsAreUnknownForADisagreeingMacWhateverTheOrderOfItsRows() {
        let sets: [[Bool?]] = [[false, true, true], [false, false, true], [false, true, nil],
                               [false, true, true, true]]
        for set in sets {
            for order in permutations(set) {
                XCTAssertNil(
                    merged(order.map { record(supervised: $0) }).management, "\(order)")
            }
        }
    }

    func testManagementFactsOfAgreeingRowsStayWhateverTheOrder() {
        let sets: [[Bool?]] = [[true, true, true], [false, false, false], [true, nil, true]]
        for set in sets {
            let expected = record(supervised: set.compactMap { $0 }[0]).management
            for order in permutations(set) {
                XCTAssertEqual(
                    merged(order.map { record(supervised: $0) }).management, expected, "\(order)")
            }
        }
    }

    /// Merging two merged Macs keeps the disagreement of either.
    func testADisagreementSurvivesMergingTwoMergedRecords() {
        let disagreeing = merged([record(supervised: true), record(supervised: false)])
        let agreeing = merged([record(supervised: true), record(supervised: true)])
        var left = agreeing
        left.merge(disagreeing)
        var right = disagreeing
        right.merge(agreeing)
        XCTAssertNil(left.management)
        XCTAssertNil(right.management)
    }

    private func record(hardware: Bool?) -> DeviceInventoryRecord {
        var row = DeviceInventoryRecord.empty(id: "serial:s1", source: "computers.json")
        row.hardwareEncrypted = hardware
        return row
    }

    /// The same through the inventory load that builds the records, three `computers` rows of one
    /// Mac whose model says Apple silicon, an Intel Mac without a T2 chip, and Apple silicon again.
    func testHardwareEncryptionOfThreeComputersRowsIsUnknownInEveryOrder() {
        func row(appleSilicon: Bool) -> [String: Any] {
            ["id": "1", "general": ["name": "Mac-1", "managed": true] as [String: Any],
             "hardware": ["serialNumber": "SER1", "appleSilicon": appleSilicon,
                          "modelIdentifier": appleSilicon ? "Mac14,2" : "MacBookPro14,1"]
                as [String: Any]]
        }
        for order in permutations([true, false, true]) {
            let records = DeviceInventoryService.records(
                computerRows: order.map { row(appleSilicon: $0) }, complianceRows: [],
                snapshotDate: Date()).records
            XCTAssertEqual(records.count, 1, "\(order)")
            XCTAssertNil(records.first?.hardwareEncrypted, "\(order)")
        }
    }

    func testHardwareEncryptionIsUnknownForADisagreeingMacWhateverTheOrderOfItsRows() {
        let sets: [[Bool?]] = [[false, true, true], [true, false, false], [false, true, nil]]
        for set in sets {
            for order in permutations(set) {
                XCTAssertNil(
                    merged(order.map { record(hardware: $0) }).hardwareEncrypted, "\(order)")
            }
        }
        for order in permutations([Bool?.some(true), true, nil]) {
            XCTAssertEqual(
                merged(order.map { record(hardware: $0) }).hardwareEncrypted, true, "\(order)")
        }
    }
}
