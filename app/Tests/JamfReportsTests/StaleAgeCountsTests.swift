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

    // MARK: - The managed state

    /// The Devices record reads a Mac as unmanaged when either the `computers` row or the
    /// compliance row says so (`BinaryMissing.settled`), else from whichever has a state; the
    /// Active verdict does the same, so the card and the list agree. Before, the `computers` text
    /// won when both had one (eb2af5eb).
    func testUnmanagedByEitherTheComputersTextOrTheRowsFlagCounts() throws {
        let never: [String: Any] = ["id": 9, "name": "M", "serial": "S9", "stale": false,
                                    "os_version": "26.0"]
        let unmanagedHere = try decoded([never.merging(["managed": true]) { $1 }])[0]
        let managedHere = try decoded([never.merging(["managed": false]) { $1 }])[0]
        func index(_ text: String) -> ComputerDateIndex {
            ComputerDateIndex([ComputerDates(jamfID: "9", serial: "S9", managedState: text)])
        }
        XCTAssertTrue(unmanagedHere.isBinaryMissing(computers: index("false")),
                      "computers says unmanaged, the row says managed")
        XCTAssertTrue(managedHere.isBinaryMissing(computers: index("true")),
                      "computers says managed, the row says unmanaged: unmanaged by either counts")
        XCTAssertFalse(unmanagedHere.isBinaryMissing(computers: index("true")),
                       "both say managed")
        XCTAssertTrue(managedHere.isBinaryMissing(computers: index("")),
                      "no computers text: the row's flag decides")
        XCTAssertFalse(unmanagedHere.isBinaryMissing(computers: index("")))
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

    // MARK: - Active, stale and unaged

    /// Every Mac is in exactly one of active, stale and unaged, at any threshold, and a Mac
    /// the rule cannot age (no date, a future date) is the unaged one.
    func testEveryMacOfTheCheckInBasisIsActiveStaleOrUnaged() throws {
        let macs = try decoded(checkInRows)
        let ages = StaleAgeCounts.measure(
            macs, rule: StaleRule(days: 30), computers: nil, now: now).ages
        XCTAssertEqual(ages.future, 1)
        XCTAssertEqual(ages.undated, 1)
        XCTAssertEqual(ages.binaryMissing, [:])
        let answers = [0, 30, 45].map { t in
            [ages.active(atDays: t), ages.count(atDays: t), ages.unaged(atDays: t)]
        }
        XCTAssertEqual(answers, [[1, 5, 2], [2, 4, 2], [3, 3, 2]])
        for t in [0, 1, 30, 31, 45, 1000] {
            let sum = try XCTUnwrap(ages.active(atDays: t)) + XCTUnwrap(ages.count(atDays: t))
                + XCTUnwrap(ages.unaged(atDays: t))
            XCTAssertEqual(sum, macs.count, "at \(t)")
        }
    }

    func testEveryMacOfTheContactBasisIsActiveStaleOrUnaged() throws {
        let macs = try decoded(contactRows)
        let rule = StaleRule(days: 30, basis: [.contact])
        let ages = StaleAgeCounts.measure(macs, rule: rule, computers: contactIndex, now: now).ages
        XCTAssertEqual(ages.future, 1)
        XCTAssertEqual(ages.undated, 1)
        XCTAssertEqual(ages.binaryMissing, ["5": 1, "100": 1, "2": 1])
        let answers = [3, 30, 100].map { t in
            [ages.active(atDays: t), ages.count(atDays: t), ages.unaged(atDays: t)]
        }
        XCTAssertEqual(answers, [[0, 3, 3], [1, 1, 4], [1, 0, 5]])
        for t in [0, 2, 3, 5, 30, 99, 100, 101] {
            let sum = try XCTUnwrap(ages.active(atDays: t)) + XCTUnwrap(ages.count(atDays: t))
                + XCTUnwrap(ages.unaged(atDays: t))
            XCTAssertEqual(sum, macs.count, "at \(t)")
        }
    }

    /// The Mac verdict and the day's answer are one rule: `StaleAgeCounts.active` equals the
    /// Macs `StaleRule.isActive` passes, at every threshold, and a binary-missing Mac is read
    /// from the row (a managed Mac that was never inventoried, with a recent contact date,
    /// counts as missing under `[contact]`).
    func testTheDaysAnswerEqualsTheVerdictOfEachMac() throws {
        let contact = try decoded(contactRows)
        let rule = StaleRule(days: 30, basis: [.contact])
        XCTAssertEqual(
            contact.map { $0.isBinaryMissing(computers: contactIndex) },
            [false, true, true, false, false, true])
        XCTAssertFalse(contact[0].isBinaryMissing(computers: nil), "no match, no verdict")
        let ages = StaleAgeCounts.measure(contact, rule: rule, computers: contactIndex, now: now).ages
        let checkIn = try decoded(checkInRows)
        let checkInAges = StaleAgeCounts.measure(
            checkIn, rule: StaleRule(days: 30), computers: nil, now: now).ages
        for t in [0, 2, 3, 5, 30, 99, 100, 101] {
            let at = rule.with(days: t)
            XCTAssertEqual(
                ages.active(atDays: t),
                contact.filter { $0.isActive(at, computers: contactIndex, now: now) }.count,
                "contact at \(t)")
            let checkInAt = StaleRule(days: t)
            XCTAssertEqual(
                checkInAges.active(atDays: t),
                checkIn.filter { $0.isActive(checkInAt, computers: nil, now: now) }.count,
                "check-in at \(t)")
        }
    }

    /// A binary-missing Mac whose contact date is in the future is a future Mac alone, so it is
    /// not taken out of the active count twice.
    func testAFutureBinaryMissingMacIsCountedOnce() throws {
        let rows = try decoded([["id": 1, "name": "M", "serial": "S1", "managed": false,
                                 "stale": false, "os_version": "26.0"]])
        let index = ComputerDateIndex([
            ComputerDates(jamfID: "1", serial: "S1", contact: now.addingTimeInterval(4 * 86_400))])
        let rule = StaleRule(days: 30, basis: [.contact])
        let ages = StaleAgeCounts.measure(rows, rule: rule, computers: index, now: now).ages
        XCTAssertTrue(rows[0].isBinaryMissing(computers: index))
        XCTAssertEqual(ages.future, 1)
        XCTAssertEqual(ages.binaryMissing, [:])
        XCTAssertEqual([ages.active(atDays: 30), ages.count(atDays: 30), ages.unaged(atDays: 30)],
                       [0, 0, 1])
    }

    /// A rule that does not read `computers` never reads a Mac's missing binary from them.
    func testTheCheckInBasisIgnoresTheComputersIndexForBinaryMissing() throws {
        let macs = try decoded(contactRows)
        let ages = StaleAgeCounts.measure(
            macs, rule: StaleRule(days: 30), computers: contactIndex, now: now).ages
        XCTAssertEqual(ages.binaryMissing, [:])
    }

    // MARK: - What is recorded

    func testAFleetWithNoUnagedMacStillRecordsTheThreeFields() throws {
        let macs = try decoded([checkInRows[0]])
        let ages = StaleAgeCounts.measure(
            macs, rule: StaleRule(days: 30), computers: nil, now: now).ages
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(ages)) as? [String: Any])
        XCTAssertEqual(object["future"] as? Int, 0)
        XCTAssertEqual(object["undated"] as? Int, 0)
        XCTAssertEqual((object["binaryMissing"] as? [String: Int]), [:])
        XCTAssertEqual(ages.active(atDays: 30), 1)
    }

    /// Mobile and School devices cannot tell a future date: they record the buckets alone and
    /// have no active verdict.
    func testLastSeenAgesRecordNoActiveFields() throws {
        let ages = StaleAgeCounts(lastSeen: [now.addingTimeInterval(-86_400)], now: now)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(ages)) as? [String: Any])
        XCTAssertNil(object["future"])
        XCTAssertNil(object["undated"])
        XCTAssertNil(object["binaryMissing"])
        XCTAssertNil(ages.active(atDays: 30))
        XCTAssertNil(ages.unaged(atDays: 30))
        XCTAssertEqual(ages.count(atDays: 30), 0)
    }

    private func decode(_ json: String) throws -> StaleAgeCounts {
        try JSONDecoder().decode(StaleAgeCounts.self, from: Data(json.utf8))
    }

    func testADayWrittenBeforeTheActiveVerdictHasNoAnswerNotZero() throws {
        let old = try decode(#"{"days":{"3":2,"40":1},"older":1,"flagged":0}"#)
        XCTAssertNil(old.future)
        XCTAssertNil(old.binaryMissing)
        XCTAssertNil(old.undated)
        XCTAssertNil(old.active(atDays: 30))
        XCTAssertNil(old.unaged(atDays: 30))
        XCTAssertEqual(old.count(atDays: 30), 2, "the stale count still answers")
    }

    func testADamagedActiveFieldReadsAsAbsentAndLeavesTheStaleCount() throws {
        let day = #""days":{"3":2,"40":1},"older":1,"flagged":0"#
        for damage in [#","future":-1,"undated":0,"binaryMissing":{}"#,
                       #","future":0,"undated":"x","binaryMissing":{}"#,
                       #","future":0,"undated":0,"binaryMissing":{"abc":1}"#,
                       #","future":0,"undated":0,"binaryMissing":{"3":-1}"#,
                       #","future":0,"undated":0,"binaryMissing":{"2000":1}"#,
                       #","future":9223372036854775807,"undated":0,"binaryMissing":{"3":1}"#,
                       #","future":0,"undated":2000000000,"binaryMissing":{}"#,
                       #","future":0,"undated":0,"binaryMissing":{"3":9223372036854775807}"#,
                       #","future":0,"undated":0,"binaryMissing":[1]"#] {
            let ages = try decode("{\(day)\(damage)}")
            XCTAssertNil(ages.active(atDays: 30), damage)
            XCTAssertNil(ages.unaged(atDays: 30), damage)
            XCTAssertEqual(ages.count(atDays: 30), 2, damage)
        }
    }

    /// A cached measurement is read without the summary's range check, so a count no sum can
    /// hold is left for the cache to measure again; the sums never trap.
    func testACountPastTheRangeIsNotSummed() throws {
        let sum = try decode(
            #"{"days":{"0":1},"older":0,"flagged":0,"future":9223372036854775807,"undated":0,"binaryMissing":{"0":1}}"#)
        XCTAssertNil(sum.active(atDays: 30))
        XCTAssertFalse(try decode(
            #"{"days":{"3":9223372036854775807},"older":9223372036854775807,"flagged":0}"#)
            .countsAreInRange)
        XCTAssertTrue(StaleAgeCounts.tenMacs.countsAreInRange)
    }

    /// An overlay larger than the bucket it is part of is a damaged day: no figure, never a
    /// clamped one, and the stale count stays as recorded.
    func testAnOverlayLargerThanItsBucketGivesNoActiveAnswer() throws {
        let moreFuture = try decode(
            #"{"days":{"0":1,"3":1},"older":0,"flagged":0,"future":2,"undated":0,"binaryMissing":{}}"#)
        let moreMissing = try decode(
            #"{"days":{"3":1},"older":0,"flagged":0,"future":0,"undated":0,"binaryMissing":{"3":2}}"#)
        let together = try decode(
            #"{"days":{"0":1},"older":0,"flagged":0,"future":1,"undated":0,"binaryMissing":{"0":1}}"#)
        for damaged in [moreFuture, moreMissing, together] {
            XCTAssertNil(damaged.active(atDays: 30))
            XCTAssertNil(damaged.unaged(atDays: 30))
            XCTAssertEqual(damaged.count(atDays: 30), 0)
        }
        let sound = try decode(
            #"{"days":{"0":2,"3":1},"older":0,"flagged":0,"future":1,"undated":0,"binaryMissing":{"3":1}}"#)
        XCTAssertEqual([sound.active(atDays: 30), sound.unaged(atDays: 30)], [1, 2])
    }

    func testAThresholdTheBucketsCannotAnswerGivesNothing() throws {
        let ages = try decode(
            #"{"days":{"3":1},"older":0,"flagged":0,"future":0,"undated":0,"binaryMissing":{}}"#)
        XCTAssertNil(ages.active(atDays: -1))
        XCTAssertNil(ages.active(atDays: StaleAgeCounts.maxDays + 1))
        XCTAssertEqual(ages.active(atDays: StaleAgeCounts.maxDays), 1)
    }

    func testTheRangeCheckSeesTheNewCounts() throws {
        let ages = try decode(
            #"{"days":{"3":1},"older":0,"flagged":0,"future":4,"undated":5,"binaryMissing":{"3":6}}"#)
        XCTAssertEqual(Set(ages.counts), [1, 0, 4, 5, 6])
        XCTAssertEqual(ages.total, 1, "the stale share's denominator is unchanged")
    }

    func testWithoutActivityKeepsTheStaleBucketsAlone() throws {
        let ages = try decode(
            #"{"days":{"0":2,"3":1},"older":1,"flagged":1,"future":1,"undated":2,"binaryMissing":{}}"#)
        let stripped = ages.withoutActivity
        XCTAssertNil(stripped.active(atDays: 30))
        XCTAssertEqual(stripped.days, ages.days)
        XCTAssertEqual(stripped.count(atDays: 1), ages.count(atDays: 1))
        XCTAssertEqual(stripped.total, ages.total)
    }
}
