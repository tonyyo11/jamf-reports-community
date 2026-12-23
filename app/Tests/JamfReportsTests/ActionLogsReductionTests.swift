import XCTest
@testable import JamfReports

/// `ServerHealthReduction` for `pro action-logs list`: counts of `actionType` by `status` for the
/// last 30 days, waiting actions of any age, and nothing else. Every status other than COMPLETED
/// and every type other than DELETE comes from `action-logs-list-synthetic-unobserved.json`: no
/// server printed one.
final class ActionLogsReductionTests: XCTestCase {

    /// 2026-12-22T12:00:00Z, the day the synthetic fixture is written against.
    private let now = Date(timeIntervalSince1970: 1_797_940_800)

    private func reduce(_ json: String, now: Date? = nil) throws -> [String: Any]? {
        let data = ServerHealthReduction.reduce(
            kind: ServerHealth.actionLogsKind, payload: Data(json.utf8), now: now ?? self.now)
        return try data.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
    }

    private func fixture(_ name: String) throws -> String {
        try String(contentsOf: TestFixtures.dir("server-health/\(name)"), encoding: .utf8)
    }

    private func count(_ saved: [String: Any]?, _ type: String, _ status: String) -> Int? {
        ((saved?["byTypeStatus"] as? [String: Any])?[type] as? [String: Any])?[status] as? Int
    }

    // Matrix row 1.
    func testTheCapturedRowIsCounted() throws {
        let saved = try reduce(fixture("action-logs-list.json"))
        XCTAssertEqual(count(saved, "DELETE", "COMPLETED"), 1)
        XCTAssertEqual(saved?["notRecognised"] as? Int, 0)
        XCTAssertEqual(saved?["windowDays"] as? Int, 30)
        XCTAssertNotNil(saved?["capturedAt"] as? String)
    }

    // Rows 2 to 6, 26: every status, an unknown type and status, nulls, an odd row, the window.
    func testEveryStatusLandsInItsOwnBucket() throws {
        let saved = try reduce(fixture("action-logs-list-synthetic-unobserved.json"))
        // Two COMPLETED (one with a null target name and deviceCount), MIXED and PROCESSING.
        XCTAssertEqual(count(saved, "DELETE", "COMPLETED"), 2)
        XCTAssertEqual(count(saved, "DELETE", "MIXED"), 1)
        XCTAssertEqual(count(saved, "DELETE", "PROCESSING"), 1)
        XCTAssertEqual(count(saved, "WIPE", "FAILED"), 1)
        XCTAssertEqual(count(saved, "WIPE", "AWAITING_APPROVAL"), 1)
        XCTAssertEqual(count(saved, "LOCK", "NOT_EXECUTED"), 1)
        XCTAssertEqual(count(saved, "UNMANAGE", "CANCELED"), 1)
    }

    // Row 4, 6: an unknown status, an unknown type, a row that is not an object and a terminal
    // row with no readable createdTime are "not recognised"; the rest still count.
    func testWhatIsNotRecognisedIsCountedApartAndTheRestStillCounts() throws {
        let saved = try reduce(fixture("action-logs-list-synthetic-unobserved.json"))
        XCTAssertEqual(saved?["notRecognised"] as? Int, 4)
        XCTAssertNil(count(saved, "DELETE", "QUEUED"))
        XCTAssertNil((saved?["byTypeStatus"] as? [String: Any])?["ERASE"])
    }

    // Row 26: a terminal row older than 30 days is dropped, a PENDING of the same age is kept.
    func testAnOldTerminalRowIsDroppedAndAnOldWaitingOneKept() throws {
        let saved = try reduce(fixture("action-logs-list-synthetic-unobserved.json"))
        XCTAssertEqual(count(saved, "WIPE", "COMPLETED"), nil, "the October row is outside 30 days")
        XCTAssertEqual(count(saved, "LOCK", "PENDING"), 2, "September's PENDING is still open")
    }

    // Row 24: one window from the run's `now`, so a run that crosses midnight cuts every row the
    // same way; the boundary is `now` minus 30 days.
    func testTheWindowIsCutFromTheRunsNow() throws {
        let row = #"[{"actionType":"DELETE","status":"COMPLETED","createdTime":"2026-11-22T12:00:00.000Z"}]"#
        XCTAssertEqual(count(try reduce(row), "DELETE", "COMPLETED"), 1, "exactly 30 days is in")
        let later = now.addingTimeInterval(1)
        XCTAssertNil(count(try reduce(row, now: later), "DELETE", "COMPLETED"),
                     "one second later it is out")
        XCTAssertEqual(try reduce(row, now: later)?["notRecognised"] as? Int, 0,
                       "an old row is dropped, not unrecognised")
    }

    // Row 7: an empty list is a measured zero.
    func testAnEmptyListIsAMeasuredZeroAndNullIsEmpty() throws {
        for payload in ["[]", "null"] {
            let saved = try reduce(payload)
            XCTAssertEqual((saved?["byTypeStatus"] as? [String: Any])?.count, 0, payload)
            XCTAssertEqual(saved?["notRecognised"] as? Int, 0, payload)
        }
    }

    func testAShapeThatIsNotAListSavesNothing() throws {
        XCTAssertNil(try reduce(#"{"error":"nope"}"#))
        XCTAssertNil(try reduce(#""text""#))
    }

    // Row 21, the reduction half: nothing but counts reaches the saved bytes.
    func testNoRequestorTargetOrIdIsSaved() throws {
        let data = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: ServerHealth.actionLogsKind,
            payload: Data(fixture("action-logs-list-synthetic-unobserved.json").utf8), now: now))
        let text = String(decoding: data, as: UTF8.self)
        for leaked in ["Made Up", "Lab Mac", "requestor", "target", "\"id\"", "deviceCount", "100"] {
            XCTAssertFalse(text.contains(leaked), "\(leaked) in \(text)")
        }
    }

    // A list with entries and no record among them is not an action log: nothing is saved.
    func testAListOfNonRecordsSavesNothing() {
        for payload in [#"["a","b"]"#, "[1,2]"] {
            XCTAssertNil(ServerHealthReduction.reduce(
                kind: ServerHealth.actionLogsKind, payload: Data(payload.utf8), now: now), payload)
        }
    }
}
