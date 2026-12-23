import XCTest
@testable import JamfReports

/// `ContactGap`: a Mac MDM reaches while its Jamf binary or its inventory has fallen behind.
final class ContactGapTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private func gap(
        checkIn: Date?, checkInDays: Int? = nil, asOf: Date? = nil, inventory: Date?,
        contact: Date?, staleDays: Int = 30, gapDays: Int = 14
    ) -> ContactGap? {
        ContactGap.of(checkIn: checkIn, checkInDays: checkInDays, checkInDaysAsOf: asOf,
                      inventory: inventory, contact: contact, staleDays: staleDays,
                      gapDays: gapDays, now: now)
    }

    func testAJamfBinarySilentWhileContactIsCurrent() {
        let contact = ago(1)
        XCTAssertEqual(gap(checkIn: contact.addingTimeInterval(-20 * 86_400),
                           inventory: contact, contact: contact), .binarySilent)
    }

    func testInventoryNotUpdatingWhileTheMacChecksIn() {
        let contact = ago(1)
        XCTAssertEqual(gap(checkIn: contact.addingTimeInterval(-2 * 86_400),
                           inventory: contact.addingTimeInterval(-20 * 86_400), contact: contact),
                       .inventoryStale)
    }

    func testBothLaggingIsTheSilentBinary() {
        let contact = ago(1)
        let old = contact.addingTimeInterval(-60 * 86_400)
        XCTAssertEqual(gap(checkIn: old, inventory: old, contact: contact), .binarySilent)
    }

    func testALagOfExactlyTheGapIsNoGapAndOneDayMoreIs() {
        let contact = ago(1)
        func lagged(_ days: Double) -> Date { contact.addingTimeInterval(-days * 86_400) }
        XCTAssertNil(gap(checkIn: lagged(14), inventory: contact, contact: contact))
        XCTAssertEqual(gap(checkIn: lagged(15), inventory: contact, contact: contact),
                       .binarySilent)
        XCTAssertNil(gap(checkIn: contact, inventory: lagged(14), contact: contact))
        XCTAssertEqual(gap(checkIn: contact, inventory: lagged(15), contact: contact),
                       .inventoryStale)
        XCTAssertNil(gap(checkIn: lagged(7), inventory: lagged(7), contact: contact, gapDays: 7))
        XCTAssertEqual(gap(checkIn: lagged(8), inventory: lagged(7), contact: contact, gapDays: 7),
                       .binarySilent)
    }

    /// The lag is measured from Last Contact. Measured from today it would flag a Mac whose
    /// contact is 20 days old and whose check-in is 5 days older, which is no gap.
    func testTheLagIsMeasuredFromLastContactNotFromToday() {
        let contact = ago(20)
        let checkIn = ago(25)
        XCTAssertNil(gap(checkIn: checkIn, inventory: checkIn, contact: contact))
    }

    func testAMacWithoutALastContactIsLeftOut() {
        XCTAssertNil(gap(checkIn: ago(90), inventory: ago(90), contact: nil))
    }

    func testAMacSilentOnEveryChannelIsStaleNotAGap() {
        let old = ago(31)
        XCTAssertNil(gap(checkIn: ago(120), inventory: ago(120), contact: old),
                     "contact 31 days old is more than stale_device_days")
        XCTAssertEqual(gap(checkIn: ago(120), inventory: ago(120), contact: ago(30)),
                       .binarySilent, "contact at exactly the threshold is still current")
    }

    func testAMissingCheckInOrInventoryIsOlderThanAnyGap() {
        XCTAssertEqual(gap(checkIn: nil, inventory: ago(1), contact: ago(1)), .binarySilent)
        XCTAssertEqual(gap(checkIn: ago(1), inventory: nil, contact: ago(1)), .inventoryStale)
    }

    func testACheckInAfterTheContactIsNoLag() {
        XCTAssertNil(gap(checkIn: ago(0), inventory: ago(0), contact: ago(1)))
    }

    func testEachKindHasANameARecommendationAndALabel() {
        for kind in ContactGap.allCases {
            XCTAssertFalse(kind.findingName.isEmpty)
            XCTAssertFalse(kind.label.isEmpty)
            XCTAssertTrue(kind.recommendation(gapDays: 9).contains("9 days"))
        }
        XCTAssertTrue(ContactGap.binarySilent.recommendation(gapDays: 14).contains("jamf policy"))
        XCTAssertTrue(ContactGap.inventoryStale.recommendation(gapDays: 14).contains("jamf recon"))
    }

    // MARK: - On inventory records and snapshots

    private func record(
        _ id: String, checkIn: Date?, inventory: Date?, contact: Date?
    ) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: id, source: "computers.json")
        record.name = "Mac-\(id)"
        record.serial = "SER\(id)"
        record.checkInDate = checkIn
        record.inventoryDate = inventory
        record.contactDate = contact
        record.carriesDates = true
        return record
    }

    /// A Mac whose check-in only `device-compliance` carries has no check-in date, only a count of
    /// days since it: the count dates the lag, since a missing date is not older than any gap.
    func testACheckInKnownOnlyAsADayCountDatesTheLagFromContact() {
        let contact = ago(1)
        func gapFor(_ days: Int?, checkIn: Date? = nil) -> ContactGap? {
            gap(checkIn: checkIn, checkInDays: days, asOf: now, inventory: contact,
                contact: contact)
        }
        XCTAssertNil(gapFor(2), "a check-in 2 days ago is a day behind a contact of yesterday")
        XCTAssertNil(gapFor(15), "14 days behind is exactly the gap")
        XCTAssertEqual(gapFor(16), .binarySilent, "15 days behind is more than the gap")
        XCTAssertEqual(gapFor(nil), .binarySilent, "no date and no count is older than any gap")
        XCTAssertEqual(
            gapFor(2, checkIn: contact.addingTimeInterval(-20 * 86_400)), .binarySilent,
            "a check-in date is read as before; the count is for the Mac that has none")
    }

    /// The count path reads the lag as the date path does: a count at or under the days since
    /// contact is no lag, a date wins over a large count, and the inventory is still judged.
    func testTheCountPathKeepsTheEdgesOfTheDatePath() {
        let contact = ago(20)
        func gapFor(_ days: Int?, checkIn: Date? = nil, inventory: Date? = nil) -> ContactGap? {
            gap(checkIn: checkIn, checkInDays: days, asOf: now, inventory: inventory ?? contact,
                contact: contact)
        }
        XCTAssertNil(gapFor(0), "a count under the days since contact is a negative lag")
        XCTAssertNil(gapFor(20), "a check-in as old as the contact is no lag")
        XCTAssertNil(gapFor(34), "14 days behind is exactly the gap")
        XCTAssertEqual(gapFor(35), .binarySilent)
        XCTAssertNil(gapFor(90, checkIn: contact), "a current check-in date wins over a count")
        XCTAssertEqual(
            gapFor(21, inventory: contact.addingTimeInterval(-20 * 86_400)), .inventoryStale,
            "a count that is no lag still lets a lagging inventory show")
    }

    /// `days_since_contact` comes from a file a peer Mac can write. A count at either end of Int,
    /// with a contact in the past or the future, is a lag or none, never a trap on the subtraction.
    func testACountAtTheEndsOfIntIsAnAnswerNotACrash() {
        for contact in [ago(1), now.addingTimeInterval(2 * 86_400)] {
            func gapFor(_ days: Int) -> ContactGap? {
                gap(checkIn: nil, checkInDays: days, asOf: now, inventory: contact,
                    contact: contact)
            }
            XCTAssertNil(gapFor(Int.min), "no check-in is older than the longest-ago contact")
            XCTAssertEqual(gapFor(Int.max), .binarySilent, "a count past any gap is a gap")
        }
    }

    func testARecordWhoseCheckInIsOnlyACountIsDatedByTheCount() {
        let contact = ago(1)
        var counted = record("5", checkIn: nil, inventory: contact, contact: contact)
        let rule = StaleRule(days: 30)
        counted.checkInDaysAsOf = now
        counted.daysSinceContact = 2
        XCTAssertNil(counted.contactGap(rule: rule, gapDays: 14, now: now))
        counted.daysSinceContact = 30
        XCTAssertEqual(counted.contactGap(rule: rule, gapDays: 14, now: now), .binarySilent)
    }

    func testARecordAndASnapshotGroupMacsByKind() {
        let contact = ago(1)
        let silent = record("1", checkIn: ago(40), inventory: contact, contact: contact)
        let lagging = record("2", checkIn: contact, inventory: ago(40), contact: contact)
        let fine = record("3", checkIn: contact, inventory: contact, contact: contact)
        let noContact = record("4", checkIn: ago(90), inventory: ago(90), contact: nil)
        let rule = StaleRule(days: 30)
        XCTAssertEqual(silent.contactGap(rule: rule, gapDays: 14, now: now), .binarySilent)
        XCTAssertNil(fine.contactGap(rule: rule, gapDays: 14, now: now))
        XCTAssertNil(noContact.contactGap(rule: rule, gapDays: 14, now: now))

        var snapshot = DeviceInventorySnapshot.empty
        snapshot.devices = [silent, lagging, fine, noContact]
        let groups = snapshot.contactGaps(staleDays: 30, now: now)
        XCTAssertEqual(groups[.binarySilent]?.map(\.id), ["1"])
        XCTAssertEqual(groups[.inventoryStale]?.map(\.id), ["2"])
        snapshot.contactGapDays = 60
        XCTAssertTrue(snapshot.contactGaps(staleDays: 30, now: now).isEmpty,
                      "a 60-day gap holds a 40-day lag")
    }

    func testMergingTwoRecordsKeepsTheNewestDateOfEach() {
        var first = record("1", checkIn: ago(10), inventory: ago(30), contact: nil)
        first.carriesDates = false
        let second = record("1", checkIn: ago(3), inventory: ago(50), contact: ago(2))
        first.merge(second)
        XCTAssertEqual(first.checkInDate, ago(3))
        XCTAssertEqual(first.inventoryDate, ago(30))
        XCTAssertEqual(first.contactDate, ago(2))
        XCTAssertTrue(first.carriesDates)
    }

    // MARK: - A count is as old as the snapshot it came from

    /// `days_since_contact` was true the day `device-compliance` was collected. A Mac with
    /// contact yesterday and a count of 10 on a snapshot ten days old last checked in 20 days ago,
    /// 19 days behind its contact; counted back from today the same 10 reads 9, which hides it.
    func testACountIsAgedFromTheSnapshotItCameFrom() {
        let contact = ago(1)
        func gapFor(asOf: Date?) -> ContactGap? {
            gap(checkIn: nil, checkInDays: 10, asOf: asOf, inventory: contact, contact: contact)
        }
        XCTAssertEqual(gapFor(asOf: ago(10)), .binarySilent)
        XCTAssertNil(gapFor(asOf: now), "the same count as of today is 9 days behind")
        XCTAssertNil(gapFor(asOf: ago(5)), "14 days behind is exactly the gap")
        XCTAssertEqual(gapFor(asOf: ago(6)), .binarySilent)
    }

    /// A count whose day is unknown dates nothing, so it rules nothing out: the Mac stays a
    /// candidate whatever the count says, as one with no check-in information does.
    func testACountWithNoKnownDayRulesNothingOut() {
        let contact = ago(0)
        for days in [0, 1, 2, 14, Int.min, Int.max] {
            XCTAssertEqual(
                gap(checkIn: nil, checkInDays: days, asOf: nil, inventory: contact,
                    contact: contact),
                gap(checkIn: nil, checkInDays: nil, asOf: nil, inventory: contact,
                    contact: contact),
                "count \(days)")
        }
        XCTAssertEqual(gap(checkIn: nil, checkInDays: 0, asOf: nil, inventory: contact,
                           contact: contact), .binarySilent, "contact today, count 0, no day")
        XCTAssertNil(gap(checkIn: nil, checkInDays: 0, asOf: now, inventory: contact,
                         contact: contact), "the same count as of now is no lag")
        XCTAssertNil(gap(checkIn: nil, checkInDays: 0, asOf: nil, inventory: contact,
                         contact: nil), "a Mac with no Last Contact is still left out")
        XCTAssertNil(gap(checkIn: contact, checkInDays: 0, asOf: nil, inventory: contact,
                         contact: contact), "a check-in date is read, whatever the count")
    }

    /// A count as of now, which is what a count worked out from a date at load is, ages from now.
    func testAnAsOfOfNowIsTheCountAgedFromNow() {
        let contact = ago(20)
        for days in [0, 5, 20, 34, 35, 36, 90] {
            XCTAssertEqual(
                gap(checkIn: nil, checkInDays: days, asOf: now, inventory: contact,
                    contact: contact),
                days > 34 ? .binarySilent : nil, "count \(days)")
        }
    }

    func testAnAsOfAfterNowShortensTheLag() {
        let contact = ago(20)
        let later = now.addingTimeInterval(2 * 86_400)
        XCTAssertEqual(gap(checkIn: nil, checkInDays: 35, asOf: now, inventory: contact,
                           contact: contact), .binarySilent, "35 - 20 days is 15")
        XCTAssertNil(gap(checkIn: nil, checkInDays: 35, asOf: later, inventory: contact,
                         contact: contact), "35 - 22 days is 13")
    }

    /// Whether Last Contact is current is a fact about now: an old snapshot does not make a Mac
    /// that is silent on every channel a gap.
    func testTheContactIsStillJudgedAtNow() {
        let contact = ago(31)
        XCTAssertNil(gap(checkIn: nil, checkInDays: 99, asOf: ago(40), inventory: contact,
                         contact: contact))
    }

    func testACountAtTheEndsOfIntIsAnAnswerWithAnAsOfToo() {
        let later = now.addingTimeInterval(2 * 86_400)
        for contact in [ago(1), later] {
            for asOf in [ago(10), later] {
                func gapFor(_ days: Int) -> ContactGap? {
                    gap(checkIn: nil, checkInDays: days, asOf: asOf, inventory: contact,
                        contact: contact)
                }
                XCTAssertNil(gapFor(Int.min))
                XCTAssertEqual(gapFor(Int.max), .binarySilent)
            }
        }
    }

    func testARecordAgesItsCountFromTheSnapshotItCameFrom() {
        let contact = ago(1)
        var counted = record("5", checkIn: nil, inventory: contact, contact: contact)
        counted.daysSinceContact = 10
        let rule = StaleRule(days: 30)
        XCTAssertEqual(counted.contactGap(rule: rule, gapDays: 14, now: now), .binarySilent,
                       "no day for the count: still a candidate")
        counted.checkInDaysAsOf = now
        XCTAssertNil(counted.contactGap(rule: rule, gapDays: 14, now: now))
        counted.checkInDaysAsOf = ago(10)
        XCTAssertEqual(counted.contactGap(rule: rule, gapDays: 14, now: now), .binarySilent)
    }

    /// The count a loader reads has the time it was true: a compliance file's count the file's
    /// day (nil when that is unreadable), a count worked out from a date the `now` it was
    /// worked out against. `daysSinceContact != nil` implies `checkInDaysAsOf != nil`, except
    /// for a reported count whose file has no readable date.
    func testEveryLoadedCountHasItsTimeExceptAnUnreadableSnapshotDate() {
        let snapshot = ago(10)
        let iso = ISO8601DateFormatter().string(from: ago(3))
        func compliance(_ extra: [String: Any], date: Date?) -> DeviceInventoryRecord {
            DeviceInventoryService.recordFromCompliance(
                ["name": "Mac-1", "serial": "SER1"].merging(extra) { $1 },
                source: "device-compliance.json", now: now, complianceDate: date)
        }
        func computer(_ lastCheckIn: String?) -> DeviceInventoryRecord {
            var general: [String: Any] = ["name": "Mac-1"]
            if let lastCheckIn { general["lastCheckIn"] = lastCheckIn }
            return DeviceInventoryService.recordFromComputer(
                ["id": "1", "general": general, "hardware": ["serialNumber": "SER1"]],
                source: "computers.json", now: now)
        }
        let reported = compliance(["days_since_contact": "10"], date: snapshot)
        XCTAssertEqual(reported.daysSinceContact, 10)
        XCTAssertEqual(reported.checkInDaysAsOf, snapshot)
        let both = compliance(["days_since_contact": "10", "last_contact": iso], date: snapshot)
        XCTAssertEqual(both.checkInDaysAsOf, snapshot, "a reported count is the file's")
        let dated = compliance(["last_contact": iso], date: snapshot)
        XCTAssertEqual(dated.daysSinceContact, 3)
        XCTAssertEqual(dated.checkInDaysAsOf, now, "worked out against `now`")
        let worded = compliance(["last_contact": "12 days"], date: nil)
        XCTAssertEqual(worded.daysSinceContact, 12)
        XCTAssertEqual(worded.checkInDaysAsOf, now, "worked out against `now`, whatever the file")
        let unreadable = compliance(["days_since_contact": "10"], date: nil)
        XCTAssertEqual(unreadable.daysSinceContact, 10)
        XCTAssertNil(unreadable.checkInDaysAsOf, "the one case with a count and no time")
        let none = compliance([:], date: nil)
        XCTAssertNil(none.daysSinceContact)
        XCTAssertNil(none.checkInDaysAsOf)

        let fromComputer = computer(ISO8601DateFormatter().string(from: ago(4)))
        XCTAssertEqual(fromComputer.daysSinceContact, 4)
        XCTAssertEqual(fromComputer.checkInDaysAsOf, now)
        let neverCheckedIn = computer(nil)
        XCTAssertNil(neverCheckedIn.daysSinceContact)
        XCTAssertNil(neverCheckedIn.checkInDaysAsOf)

        // Through the one body of the loads: the file's day reaches only its own counts.
        let merger = DeviceInventoryService.records(
            computerRows: [["id": "1", "general": ["name": "Mac-1"],
                            "hardware": ["serialNumber": "SER1"]]],
            complianceRows: [["name": "Mac-1", "serial": "SER1", "days_since_contact": "10"]],
            snapshotDate: now, complianceDate: snapshot)
        XCTAssertEqual(merger.records.map(\.checkInDaysAsOf), [snapshot])
    }

    /// Demo records are dated through their Last Check-in, so `ContactGap` never reads a count
    /// on one, and each count carries its time all the same.
    func testNoDemoRecordHasACountWithoutItsTime() {
        let records = DemoData.fleetInventory.devices + DemoData.deviceSnapshot.devices
            + DemoData.outreachRecords
        XCTAssertFalse(records.isEmpty)
        for record in records where record.daysSinceContact != nil {
            XCTAssertNotNil(record.checkInDaysAsOf, record.name)
        }
    }

    /// Of two counts the merge keeps the one that dates the later check-in (its day minus its
    /// count) when they are a day or more apart, and otherwise the smaller count, as it always
    /// has; a known day beats an unknown one; two unknown keep the smaller count. The same in
    /// either order.
    func testMergingKeepsTheCountThatDatesTheLaterCheckIn() {
        func counted(_ days: Int?, asOf: Date?) -> DeviceInventoryRecord {
            var counted = record("1", checkIn: nil, inventory: nil, contact: nil)
            counted.daysSinceContact = days
            counted.checkInDaysAsOf = asOf
            return counted
        }
        typealias Pair = (DeviceInventoryRecord, DeviceInventoryRecord)
        func merged(_ pair: Pair) -> DeviceInventoryRecord {
            var first = pair.0
            first.merge(pair.1)
            return first
        }
        func check(_ a: DeviceInventoryRecord, _ b: DeviceInventoryRecord, keeps days: Int?,
                   asOf: Date?, _ note: String, line: UInt = #line) {
            for pair in [(a, b), (b, a)] {
                XCTAssertEqual(merged(pair).daysSinceContact, days, note, line: line)
                XCTAssertEqual(merged(pair).checkInDaysAsOf, asOf, note, line: line)
            }
        }
        // Checked in 12 days ago by one count, 9 by the other: the later check-in wins, which is
        // the larger count when it was taken later.
        check(counted(2, asOf: ago(10)), counted(8, asOf: ago(1)), keeps: 8, asOf: ago(1),
              "a larger count taken later dates the later check-in")
        check(counted(3, asOf: ago(2)), counted(9, asOf: ago(2)), keeps: 3, asOf: ago(2),
              "on one day the smaller count dates the later check-in")
        check(counted(5, asOf: ago(10)), counted(5, asOf: ago(2)), keeps: 5, asOf: ago(2),
              "the same count taken later dates the later check-in")
        check(counted(8, asOf: ago(1)), counted(2, asOf: ago(7)), keeps: 2, asOf: ago(7),
              "the same check-in by two counts keeps the smaller one, as the merge always has")
        check(counted(8, asOf: ago(1)), counted(2, asOf: ago(7) + 6 * 3_600), keeps: 2,
              asOf: ago(7) + 6 * 3_600, "six hours apart is still one reading: the smaller count")
        check(counted(8, asOf: ago(0)), counted(2, asOf: ago(7) + 3_600), keeps: 2,
              asOf: ago(7) + 3_600, "23 hours apart is still one reading: the smaller count")
        check(counted(8, asOf: ago(0)), counted(2, asOf: ago(7)), keeps: 8, asOf: ago(0),
              "a day apart: the later check-in wins, though its count is larger")
        check(counted(5, asOf: ago(9)), counted(5, asOf: ago(2)), keeps: 5, asOf: ago(2),
              "equal counts keep the later `asOf`")
        check(counted(9, asOf: ago(2)), counted(1, asOf: nil), keeps: 9, asOf: ago(2),
              "a known day beats an unknown one, whatever the counts")
        check(counted(7, asOf: nil), counted(4, asOf: nil), keeps: 4, asOf: nil,
              "two unknown days keep the smaller count")
        check(counted(3, asOf: ago(10)), counted(nil, asOf: nil), keeps: 3, asOf: ago(10),
              "a side with no count brings none")
    }

    /// The Mac a load gives for a `computers` row with a Last Contact yesterday and no check-in
    /// date, and a `device-compliance` row that carries only a count, in a file stamped
    /// `complianceDaysAgo` days before the `computers` one (negative: ahead of now).
    private func loaded(
        count: String, complianceDaysAgo: Int
    ) throws -> (mac: DeviceInventoryRecord, snapshot: DeviceInventorySnapshot) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-gapasof-\(UUID().uuidString)", isDirectory: true)
        let profile = "gapasof"
        let data = root.appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        func iso(daysAgo days: Double) -> String {
            ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400 - 3_600))
        }
        let today = GoldenFleetClock.anchorNoon()
        let compliance = GoldenFleetClock.timestamp(
            dayOffset: -complianceDaysAgo, hour: 12, minute: 0, relativeTo: today)
        try GoldenFleetWorkspace.writeJSON(
            [["id": "8",
              "general": ["name": "Mac-8", "reportDate": iso(daysAgo: 2),
                          "lastContact": iso(daysAgo: 1)],
              "hardware": ["serialNumber": "SER8"]]],
            to: data.appendingPathComponent(
                "computers/computers_\(GoldenFleetClock.stamp(today)).json"))
        try GoldenFleetWorkspace.writeJSON(
            [["name": "Mac-8", "serial": "SER8", "days_since_contact": count]],
            to: data.appendingPathComponent(
                "device-compliance/device-compliance_\(GoldenFleetClock.stamp(compliance)).json"))
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        let mac = try XCTUnwrap(snapshot.devices.first { $0.serial == "SER8" })
        XCTAssertNil(mac.checkInDate, "set up: the check-in is known only as a count")
        return (mac, snapshot)
    }

    /// Site B, through the loader: the Devices list, the Health Audit card and the Needs
    /// attention counts read this record. `device-compliance` is ten days older than `computers`.
    func testTheLoaderAgesACountFromItsComplianceSnapshot() throws {
        let (mac, snapshot) = try loaded(count: "10", complianceDaysAgo: 10)
        XCTAssertEqual(mac.daysSinceContact, 10)
        let tenDaysBack = GoldenFleetClock.timestamp(
            dayOffset: -10, hour: 12, minute: 0, relativeTo: GoldenFleetClock.anchorNoon())
        XCTAssertEqual(mac.checkInDaysAsOf, tenDaysBack, "the compliance file's day")
        let groups = snapshot.contactGaps(staleDays: snapshot.staleDays, now: Date())
        XCTAssertEqual(groups[.binarySilent]?.map(\.serial), ["SER8"])
    }

    /// A file whose name is dated three days ahead has no readable day, so its count of 2 has no
    /// time and rules nothing out: the Mac stays a candidate although a count of 2 beside
    /// yesterday's contact would be no lag.
    func testTheLoaderKeepsAMacWhoseComplianceSnapshotHasNoReadableDate() throws {
        XCTAssertNil(
            FileManager.snapshotDate(of: URL(fileURLWithPath: "/x/device-compliance_"
                + GoldenFleetClock.stamp(Date().addingTimeInterval(3 * 86_400)) + ".json")),
            "set up: a stamp three days ahead is unreadable")
        let (mac, snapshot) = try loaded(count: "2", complianceDaysAgo: -3)
        XCTAssertEqual(mac.daysSinceContact, 2)
        XCTAssertNil(mac.checkInDaysAsOf)
        let groups = snapshot.contactGaps(staleDays: snapshot.staleDays, now: Date())
        XCTAssertEqual(groups[.binarySilent]?.map(\.serial), ["SER8"])
    }
}
