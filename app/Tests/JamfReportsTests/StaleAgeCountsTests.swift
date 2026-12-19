import XCTest
@testable import JamfReports

/// `StaleAgeCounts`: the Macs by stale age under one rule. Rows are built here (the committed
/// device-compliance fixture has no Mac within 30 days, so it cannot show a case), judged at a
/// fixed `now`.
final class StaleAgeCountsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func iso(_ daysAgo: Double) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(-daysAgo * 86_400))
    }

    private func decoded(_ items: [[String: Any]]) throws -> [DeviceComplianceRow] {
        try JSONDecoder().decode(
            [DeviceComplianceRow].self, from: JSONSerialization.data(withJSONObject: items))
    }

    /// Eight Macs a row alone can age, under the check-in basis: two within 30 days (one at the
    /// boundary), two over it, one that never checked in, one flagged stale with no date, one
    /// with no date and no flag, and one whose count is negative (a check-in in the future).
    private var checkInRows: [[String: Any]] {
        func mac(_ name: String, days: Int? = nil, stale: Bool = false, os: String = "26.0",
                 contact: String? = nil) -> [String: Any] {
            var row: [String: Any] = [
                "name": name, "serial": name, "managed": true, "stale": stale, "os_version": os]
            if let days { row["days_since_contact"] = String(days) }
            if let contact { row["last_contact"] = contact }
            return row
        }
        return [
            mac("fresh", days: 0, contact: iso(0)), mac("edge", days: 30, contact: iso(30)),
            mac("over", days: 31, contact: iso(31)), mac("old", days: 1500, contact: iso(1500)),
            mac("never", os: ""), mac("flagged", stale: true), mac("unflagged"),
            mac("future", days: -5, contact: iso(-5)),
        ]
    }

    /// Six Macs under `[contact]`, with the `computers` records that date them. `bm5` and `bm2`
    /// are binary-missing (unmanaged and never checked in; managed and never inventoried),
    /// with recent contact dates; `bmOld` is one too, 100 days out of contact.
    private var contactRows: [[String: Any]] {
        func mac(_ id: Int, managed: Bool = true, os: String = "26.0", days: Int? = nil,
                 contact: String? = nil) -> [String: Any] {
            var row: [String: Any] = [
                "id": id, "name": "Mac-\(id)", "serial": "S\(id)", "managed": managed,
                "stale": false, "os_version": os]
            if let days { row["days_since_contact"] = String(days) }
            if let contact { row["last_contact"] = contact }
            return row
        }
        return [
            mac(1, days: 5, contact: iso(5)),  // active
            mac(2, managed: false),  // bm5
            mac(3, managed: false),  // bmOld
            mac(4, days: 0, contact: iso(0)),  // future contact date
            mac(5, days: 2, contact: iso(2)),  // no contact date
            mac(6, os: ""),  // bm2: managed, never inventoried
        ]
    }

    private var contactIndex: ComputerDateIndex {
        func dates(_ id: Int, checkIn: Double?, contact: Double?) -> ComputerDates {
            ComputerDates(
                jamfID: String(id), serial: "S\(id)",
                checkIn: checkIn.map { now.addingTimeInterval(-$0 * 86_400) },
                contact: contact.map { now.addingTimeInterval(-$0 * 86_400) })
        }
        return ComputerDateIndex([
            dates(1, checkIn: 5, contact: 5), dates(2, checkIn: nil, contact: 5),
            dates(3, checkIn: nil, contact: 100), dates(4, checkIn: 0, contact: -3),
            dates(5, checkIn: 2, contact: nil), dates(6, checkIn: nil, contact: 2),
        ])
    }

    // MARK: - The stale count does not move

    /// `count(atDays:)` is what `isStale` gives row by row, at any threshold, and these numbers
    /// are what the code gave before the active verdict was added.
    func testTheStaleCountIsTheOneEveryRowGives() throws {
        let macs = try decoded(checkInRows)
        let measured = StaleAgeCounts.measure(
            macs, rule: StaleRule(days: 30), computers: nil, now: now)
        for threshold in [0, 1, 29, 30, 31, 45, 1000] {
            let rule = StaleRule(days: threshold)
            XCTAssertEqual(
                measured.ages.count(atDays: threshold),
                macs.filter { $0.isStale(rule, computers: nil, now: now) }.count,
                "at \(threshold)")
        }
        XCTAssertEqual([0, 30, 45].map { measured.ages.count(atDays: $0) }, [5, 4, 3])
    }

    func testTheStaleCountOfAContactBasisIsTheOneEveryRowGives() throws {
        let macs = try decoded(contactRows)
        let rule = StaleRule(days: 30, basis: [.contact])
        let measured = StaleAgeCounts.measure(macs, rule: rule, computers: contactIndex, now: now)
        for threshold in [0, 1, 3, 5, 30, 99, 100, 101] {
            let at = rule.with(days: threshold)
            XCTAssertEqual(
                measured.ages.count(atDays: threshold),
                macs.filter { $0.isStale(at, computers: contactIndex, now: now) }.count,
                "at \(threshold)")
        }
        XCTAssertEqual([0, 3, 30].map { measured.ages.count(atDays: $0) }, [4, 3, 1])
    }
}
