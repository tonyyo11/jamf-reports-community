import XCTest
@testable import JamfReports

/// The Audit screen's read of a newest snapshot: absent, a list, or there and not a list.
final class AuditNewestReadTests: XCTestCase {

    func testNoSnapshotIsAbsent() {
        guard case .absent = AuditRows.newest(nil, of: AuditFinding.self) else {
            return XCTFail("nil data is no snapshot")
        }
    }

    /// A file that is there and is not a list of findings is not read; it is not "never run" and
    /// it is not an audit that found nothing.
    func testAFileThatIsNotAListOfFindingsIsNotRead() {
        for text in ["null", #"{"a": 1}"#, "42", #""audit""#, #"[{"name": 1}]"#] {
            guard case .notRead = AuditRows.newest(Data(text.utf8), of: AuditFinding.self) else {
                return XCTFail("\(text) is not a list of findings")
            }
        }
    }

    func testAnEmptyListIsAnAuditThatFoundNothing() {
        guard case .rows(let rows) = AuditRows.newest(Data("[]".utf8), of: AuditFinding.self) else {
            return XCTFail("[] is a list")
        }
        XCTAssertTrue(rows.isEmpty)
    }

    func testAListOfFindingsIsRead() {
        let text = #"""
        [{"name": "No FileVault", "affected": 3, "category": "security",
          "recommendation": "Enable it", "severity": "WARNING"}]
        """#
        guard case .rows(let rows) = AuditRows.newest(Data(text.utf8), of: AuditFinding.self) else {
            return XCTFail("a list of findings is read")
        }
        XCTAssertEqual(rows.map(\.name), ["No FileVault"])
    }

    /// The group analysis reads the same way: `null` is not "no unused groups".
    func testTheGroupAnalysisReadsTheSameWay() {
        guard case .notRead = AuditRows.newest(Data("null".utf8), of: UnusedGroup.self) else {
            return XCTFail("null is not an analysis")
        }
        guard case .rows(let rows) = AuditRows.newest(Data("[]".utf8), of: UnusedGroup.self) else {
            return XCTFail("[] is an analysis that found none")
        }
        XCTAssertTrue(rows.isEmpty)
    }
}
