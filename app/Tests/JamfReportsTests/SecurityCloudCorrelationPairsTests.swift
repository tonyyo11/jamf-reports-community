import XCTest
@testable import JamfReports

/// What `SecurityCloudCorrelation` keeps per row and per record, beyond the counts
/// `SecurityCloudSummaryTests` covers: the pairs, the records that are ambiguous or carry no
/// identifier, and the share of Apple rows.
final class SecurityCloudCorrelationPairsTests: XCTestCase {

    private func record(_ udid: String?, serial: String = "") -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: "r", source: "test")
        record.udid = udid
        record.serial = serial
        return record
    }

    private func row(
        _ id: String?, os: String? = "macOS", dns: TimeInterval? = nil
    ) -> SecurityRiskRow {
        SecurityRiskRow(
            externalId: id, osType: os, lastDnsTraffic: dns.map { Date(timeIntervalSince1970: $0) })
    }

    private func build(
        _ rows: [SecurityRiskRow], _ inventory: [DeviceInventoryRecord]
    ) -> SecurityCloudCorrelation {
        SecurityCloudCorrelation.build(rows: rows, inventory: inventory)
    }

    private func pairs(_ result: SecurityCloudCorrelation) -> [[Int]] {
        result.pairs.map { [$0.rowIndex, $0.recordIndex] }
    }

    // MARK: - Pairs

    func testPairsMapEachRowToItsRecord() {
        let result = build([row("aaa"), row("bbb")], [record("BBB"), record("AAA")])
        XCTAssertEqual(pairs(result), [[0, 1], [1, 0]])
    }

    func testDuplicateRowCountsOnceAndIsNotPaired() {
        let result = build([row("aaa"), row("AAA")], [record("AAA")])
        XCTAssertEqual(pairs(result), [[0, 0]])
        XCTAssertEqual([result.matched, result.duplicates], [1, 1])
    }

    func testDeviceWithTwoRowsPairsWithTheNewestDnsRow() {
        let old = row("aaa", dns: 1_700_000_000)
        let current = row("aaa", dns: 1_760_000_000)
        let result = build([old, current], [record("AAA")])
        XCTAssertEqual(pairs(result), [[1, 0]])
        XCTAssertEqual([result.matched, result.duplicates], [1, 1], "the counts do not change")
    }

    func testDatelessRowSortsAfterDatedRowsAndTiesKeepFileOrder() {
        let datedSecond = build([row("aaa"), row("aaa", dns: 1_760_000_000)], [record("AAA")])
        XCTAssertEqual(pairs(datedSecond), [[1, 0]])
        let tie = build(
            [row("aaa", dns: 1_760_000_000), row("aaa", dns: 1_760_000_000)], [record("AAA")])
        XCTAssertEqual(pairs(tie), [[0, 0]])
        let bothDateless = build([row("aaa"), row("aaa")], [record("AAA")])
        XCTAssertEqual(pairs(bothDateless), [[0, 0]])
    }

    func testAmbiguousRowIsNotPairedAndIsInAmbiguousRecords() {
        let result = build([row("dup")], [record("DUP"), record("DUP"), record("OTHER")])
        XCTAssertTrue(result.pairs.isEmpty)
        XCTAssertEqual(result.ambiguousRecords, [0, 1])
        XCTAssertEqual(result.ambiguous, 1)
    }

    func testRecordWithoutUDIDIsInNoIdentifierRecords() {
        let result = build([row("aaa")], [record(nil, serial: "C02A"), record("AAA"), record("")])
        XCTAssertEqual(result.noIdentifierRecords, [0, 2],
                       "a Mac with a serial and no UDID is in it")
    }

    func testRecordWhoseUDIDMoreThanFiftyRecordsShareIsInNoIdentifierRecords() {
        let cap = DeviceRecordMerger.maxRecordsPerSharedIdentifier
        let shared = (0...cap).map { _ in record("PLACEHOLDER") }
        let result = build([row("aaa")], shared + [record("AAA")])
        XCTAssertEqual(result.noIdentifierRecords, Set(0...cap))
    }

    func testMacsAndMobileInOneInventoryShareOneIndexSpace() {
        let macsThenMobile = [record("MAC-1"), record("PHONE-1"), record("BOTH"), record("BOTH")]
        let result = build([row("mac-1"), row("phone-1", os: "iOS"), row("both")], macsThenMobile)
        XCTAssertEqual(pairs(result), [[0, 0], [1, 1]])
        XCTAssertEqual(result.ambiguousRecords, [2, 3], "a UDID on a Mac and a phone is ambiguous")
    }

    // MARK: - The Apple share

    func testKnownNonAppleUnmatchedRowIsLeftOutOfAppleShare() {
        let result = build([row("aaa"), row("zzz", os: "ANDROID")], [record("AAA")])
        XCTAssertEqual(result.appleShare, .init(met: 1, of: 1))
        XCTAssertEqual(result.otherPlatformRows, 1)
    }

    func testNamedNonAppleUnmatchedRowsAreOtherAndBlankOnesAreUnrecognised() {
        let result = build(
            [row("aaa"), row("zzz", os: "ZEPHYR"), row("yyy", os: nil), row("xxx", os: " ")],
            [record("AAA")])
        XCTAssertEqual(result.appleShare, .init(met: 1, of: 1))
        XCTAssertEqual(result.otherPlatformRows, 1, "a named platform that is not Apple's five")
        XCTAssertEqual(result.unrecognisedPlatformRows, 2, "no osType, or a blank one")
    }

    func testRowThatMatchedADeviceIsAppleWhateverItsOsType() {
        let result = build(
            [row("aaa"), row("bbb", os: "ANDROID"), row("ccc", os: nil), row("ddd", os: "")],
            [record("AAA"), record("BBB"), record("CCC"), record("DDD")])
        XCTAssertEqual(result.appleShare, .init(met: 4, of: 4))
        XCTAssertEqual(result.otherPlatformRows, 0)
        XCTAssertEqual(result.unrecognisedPlatformRows, 0)
        XCTAssertEqual(result.appleShare?.met, result.matchedShare?.met,
                       "the share and the layer reading `.record` agree")
    }

    func testDuplicateRowOfAMatchedDeviceIsAppleWhateverItsOsType() {
        let result = build([row("aaa"), row("AAA", os: nil)], [record("AAA")])
        XCTAssertEqual(result.appleShare, .init(met: 1, of: 1))
        XCTAssertEqual(result.unrecognisedPlatformRows, 0)
    }

    func testNonAppleAmbiguousRowIsLeftOutOfOfAndCounted() {
        let result = build(
            [row("aaa"), row("dup", os: "ANDROID")], [record("AAA"), record("DUP"), record("DUP")])
        XCTAssertEqual(result.appleShare, .init(met: 1, of: 1))
        XCTAssertEqual(result.otherPlatformRows, 1)
    }

    func testAppleAmbiguousRowStaysInOf() {
        let result = build([row("dup")], [record("DUP"), record("DUP")])
        XCTAssertEqual(result.appleShare, .init(met: 0, of: 1))
        XCTAssertEqual(result.otherPlatformRows, 0)
    }

    func testAppleDuplicateLeavesTheAppleDenominator() {
        let result = build([row("aaa"), row("AAA"), row("bbb")], [record("AAA"), record("CCC")])
        XCTAssertEqual(result.appleShare, .init(met: 1, of: 2))
    }

    func testAppleShareIsNilWithNoIdentifiedAppleRowOrNoInventory() {
        XCTAssertNil(build([row(nil)], [record("AAA")]).appleShare)
        let onlyAndroid = build([row("zzz", os: "ANDROID")], [record("AAA")])
        XCTAssertNil(onlyAndroid.appleShare)
        XCTAssertEqual(onlyAndroid.otherPlatformRows, 1)
        XCTAssertNil(build([row("aaa")], []).appleShare)
    }

    func testARowWithNoExternalIdIsInNeitherTheShareNorOtherPlatform() {
        let result = build([row(nil, os: "ANDROID"), row(" ", os: "ANDROID"), row("aaa")],
                           [record("AAA")])
        XCTAssertEqual(result.otherPlatformRows, 0)
        XCTAssertEqual(result.appleShare, .init(met: 1, of: 1))
        XCTAssertEqual(result.noIdentifier, 2)
    }

    func testMatchedShareStillCountsEveryRow() {
        let result = build(
            [row("aaa"), row("zzz", os: "ANDROID"), row("yyy", os: "ZEPHYR")], [record("AAA")])
        XCTAssertEqual(result.matchedShare, .init(met: 1, of: 3))
    }

    // MARK: - The platform list

    func testEachOfTheFiveAppleNamesCounts() {
        for name in ["macOS", "iOS", "iPadOS", "tvOS", "visionOS"] {
            XCTAssertTrue(SecurityRiskRow.isApplePlatform(name), name)
        }
    }

    func testSpellingVariantsOfAnAppleNameCount() {
        for name in ["MAC_OS", "Mac OS", "mac-os", " iPadOS ", "IOS", "VISION_OS", "tv-OS"] {
            XCTAssertTrue(SecurityRiskRow.isApplePlatform(name), name)
        }
    }

    func testAnyOtherValueIsNotApple() {
        for name in ["watchOS", "ANDROID", "Windows", "ZEPHYR", "iOS_DEVICE", "", "  ", "-_"] {
            XCTAssertFalse(SecurityRiskRow.isApplePlatform(name), name)
        }
        XCTAssertFalse(SecurityRiskRow.isApplePlatform(nil))
    }
}
