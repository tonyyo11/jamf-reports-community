import XCTest
@testable import JamfReports

/// The change log compares two days of facts (change log step 5). The days are built in memory
/// from keys and values the tests choose: the comparison reads no file, so no row shape is
/// written here. The reader-side rules (reversals, rollouts) run over the lines it returns.
final class ChangeLogCompareTests: XCTestCase {

    private let mac = DeviceSource.jamfProComputer
    private let rule = StaleRule(days: 30)

    // MARK: - Helpers

    private func date(_ day: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: "\(day) 12:00") ?? Date()
    }

    private func day(
        _ day: String, _ devices: [String: [ChangeFact: String]],
        source: DeviceSource = .jamfProComputer, serverIDs: [String: String] = [:],
        repeated: Set<String> = [], stale: [String: DayStaleInputs] = [:]
    ) -> DayFacts {
        var kinds: [String: Int] = [:]
        for key in Set(devices.keys).union(repeated) {
            kinds[ChangeLogFacts.keyKind(key), default: 0] += 1
        }
        return DayFacts(
            source: source, day: day, file: "computers_\(day).json", complianceFile: nil,
            keyKinds: kinds, repeatedKeys: repeated, devices: devices, serverIDs: serverIDs,
            staleInputs: stale, snapshotDate: date(day), lookupUnread: 0)
    }

    private func changes(_ lines: [ChangeLogLine]) -> [ChangeLine] {
        lines.compactMap { if case .change(let line) = $0 { line } else { nil } }
    }

    private func seen(_ lines: [ChangeLogLine]) -> [SeenLine] {
        lines.compactMap { if case .seen(let line) = $0 { line } else { nil } }
    }

    private func dayLine(_ lines: [ChangeLogLine]) throws -> DayLine {
        guard case .day(let line)? = lines.first else {
            XCTFail("the first line of a day is its day line")
            throw CocoaError(.fileReadUnknown)
        }
        return line
    }

    private func fleet(
        _ count: Int, fact: ChangeFact = .os, value: String
    ) -> [String: [ChangeFact: String]] {
        Dictionary(uniqueKeysWithValues: (0..<count).map { ("udid:\($0)", [fact: value]) })
    }

    // MARK: - Baseline, change, absent

    func testFirstDayIsBaseline() throws {
        let lines = ChangeLogCompare.compare(
            prior: nil, current: day("2026-12-01", fleet(5, value: "26.1")), keep: nil, rule: rule)
        XCTAssertEqual(lines.count, 1, "a first day is a baseline and nothing else, not 5 seen")
        let line = try dayLine(lines)
        XCTAssertEqual(line.st, .baseline)
        XCTAssertNil(line.prior)
        XCTAssertEqual(line.file, "computers_2026-12-01.json")
    }

    func testOnToOffIsOneChange() throws {
        let lines = ChangeLogCompare.compare(
            prior: day("2026-12-01", ["udid:a": [.fileVault: "on", .sip: "on"]]),
            current: day("2026-12-02", ["udid:a": [.fileVault: "off", .sip: "on"]]), keep: nil,
            rule: nil)
        XCTAssertEqual(changes(lines), [ChangeLine(
            d: "2026-12-02", s: mac, k: "udid:a", f: .fileVault, a: "on", b: "off")])
        XCTAssertTrue(seen(lines).isEmpty)
        let line = try dayLine(lines)
        XCTAssertEqual(line.st, .compared)
        XCTAssertEqual(line.prior, "2026-12-01")
        XCTAssertEqual([line.n, line.joined, line.left, line.rekeyed], [1, 0, 0, 0])
        XCTAssertEqual(line.large, false)
        XCTAssertNil(line.rule, "no rule, so no stale judgement and none recorded")
    }

    func testAbsentOnEitherSideIsNotCompared() {
        let withValue: [String: [ChangeFact: String]] = ["udid:a": [.fileVault: "on", .name: "A"]]
        let without: [String: [ChangeFact: String]] = ["udid:a": [.name: "A"]]
        for (before, after) in [(withValue, without), (without, withValue)] {
            let lines = ChangeLogCompare.compare(
                prior: day("2026-12-01", before), current: day("2026-12-02", after), keep: nil,
                rule: nil)
            XCTAssertTrue(changes(lines).isEmpty, "a fact one day does not report is not a change")
        }
    }

    func testCompareReturningNothingFailsTheSuite() {
        let lines = ChangeLogCompare.compare(
            prior: day("2026-12-01", fleet(3, value: "26.1")),
            current: day("2026-12-02", fleet(3, value: "26.2")), keep: nil, rule: nil)
        XCTAssertEqual(changes(lines).count, 3, "a seeded pair must give its three OS changes")
        XCTAssertEqual(lines.count, 4)
    }

    // MARK: - Reversals and rollouts, applied on read

    /// `compare` over consecutive days from `days`, the first as the baseline.
    private func history(
        _ days: [(String, [String: [ChangeFact: String]])]
    ) -> [[ChangeLogLine]] {
        var result: [[ChangeLogLine]] = []
        var previous: DayFacts?
        for (name, devices) in days {
            let facts = day(name, devices)
            result.append(ChangeLogCompare.compare(
                prior: previous, current: facts, keep: nil, rule: nil))
            previous = facts
        }
        return result
    }

    func testOnOffOnIsHiddenAndDatedInReversalsInEitherCompareOrder() {
        let days = history([
            ("2026-12-01", ["udid:a": [.fileVault: "on"]]),
            ("2026-12-02", ["udid:a": [.fileVault: "off"]]),
            ("2026-12-03", ["udid:a": [.fileVault: "on"]]),
        ])
        XCTAssertEqual(changes(days.flatMap { $0 }).count, 2)
        for order in [days.flatMap { $0 }, days.reversed().flatMap { $0 }] {
            let view = ChangeLogView.visible(order)
            XCTAssertTrue(changes(view.lines).isEmpty, "both halves of the reversal are hidden")
            XCTAssertEqual(view.reversals["udid:a"]?[.fileVault], ["2026-12-02"])
        }
    }

    func testTwoDevicesReversingOnDifferentDaysGetOnlyTheirOwnDates() {
        let view = ChangeLogView.visible(history([
            ("2026-12-01", ["udid:a": [.sip: "on"], "udid:b": [.sip: "on"]]),
            ("2026-12-02", ["udid:a": [.sip: "off"], "udid:b": [.sip: "on"]]),
            ("2026-12-03", ["udid:a": [.sip: "on"], "udid:b": [.sip: "off"]]),
            ("2026-12-04", ["udid:a": [.sip: "on"], "udid:b": [.sip: "on"]]),
        ]).flatMap { $0 })
        XCTAssertEqual(view.reversals["udid:a"]?[.sip], ["2026-12-02"])
        XCTAssertEqual(view.reversals["udid:b"]?[.sip], ["2026-12-03"])
        XCTAssertTrue(changes(view.lines).isEmpty)
    }

    func testAChangeThatIsNotUndoneTheNextCompareDayStays() {
        let view = ChangeLogView.visible(history([
            ("2026-12-01", ["udid:a": [.os: "26.1"]]),
            ("2026-12-02", ["udid:a": [.os: "26.2"]]),
            ("2026-12-03", ["udid:a": [.os: "26.3"]]),
        ]).flatMap { $0 })
        XCTAssertEqual(changes(view.lines).map(\.b), ["26.2", "26.3"])
        XCTAssertTrue(view.reversals.isEmpty)
    }

    func testTwentyEqualChangesAreOneGroupNineteenAreLines() {
        for (count, groups) in [(20, 1), (19, 0)] {
            let lines = ChangeLogCompare.compare(
                prior: day("2026-12-01", fleet(count, value: "26.1")),
                current: day("2026-12-02", fleet(count, value: "26.2")), keep: nil, rule: nil)
            let view = ChangeLogView.visible(lines)
            XCTAssertEqual(view.groups.count, groups, "\(count) devices")
            XCTAssertEqual(changes(view.lines).count, count, "every device keeps its line")
            if let group = view.groups.first {
                XCTAssertEqual(group.keys.count, 20)
                XCTAssertEqual(group.fact, .os)
                XCTAssertEqual([group.a, group.b], ["26.1", "26.2"])
            }
        }
    }

    func testReversingMemberLeavesItsGroup() throws {
        let days = history([
            ("2026-12-01", fleet(21, value: "26.1")),
            ("2026-12-02", fleet(21, value: "26.2")),
            ("2026-12-03", fleet(20, value: "26.2").merging(["udid:0": [.os: "26.1"]]) { $1 }),
        ])
        let view = ChangeLogView.visible(days.flatMap { $0 })
        let group = try XCTUnwrap(view.groups.first)
        XCTAssertEqual(group.keys.count, 20)
        XCTAssertFalse(group.keys.contains("udid:0"))
        XCTAssertEqual(view.reversals["udid:0"]?[.os], ["2026-12-02"])
    }

    // MARK: - Identity

    func testKindFlipOverHalfIsIdentifiersDiffer() throws {
        func fleet(_ count: Int, flipped: Int) -> (DayFacts, DayFacts) {
            var before: [String: [ChangeFact: String]] = [:], after = before
            var ids: [String: String] = [:], newIDs = ids
            for index in 0..<count {
                let old = "udid:\(index)"
                let new = index < flipped ? "id:jamfProComputer:\(index)" : old
                before[old] = [.os: "26.1"]
                after[new] = [.os: "26.1"]
                ids[old] = "\(index)"
                newIDs[new] = "\(index)"
            }
            return (day("2026-12-01", before, serverIDs: ids),
                    day("2026-12-02", after, serverIDs: newIDs))
        }
        let over = fleet(10, flipped: 6)
        let lines = ChangeLogCompare.compare(
            prior: over.0, current: over.1, keep: nil, rule: nil)
        let line = try dayLine(lines)
        XCTAssertEqual(line.st, .notCompared)
        XCTAssertEqual(line.why, "identifiersDiffer")
        XCTAssertEqual(lines.count, 1, "no fact is compared on that day")
        XCTAssertEqual(line.rekeyed, 6, "the pairs are still found and counted")
        let half = fleet(10, flipped: 5)
        XCTAssertEqual(
            try dayLine(ChangeLogCompare.compare(
                prior: half.0, current: half.1, keep: nil, rule: nil)).st, .compared,
            "exactly half is not more than half")
    }

    func testIdentifiersDifferDayStillRekeysItsPairs() throws {
        let lines = ChangeLogCompare.compare(
            prior: day("2026-12-01", ["udid:a": [.os: "26.1"], "udid:b": [.os: "26.1"]],
                       serverIDs: ["udid:a": "1", "udid:b": "2"]),
            current: day("2026-12-02", ["id:jamfProComputer:1": [.os: "26.2"],
                                        "id:jamfProComputer:2": [.os: "26.2"]],
                         serverIDs: ["id:jamfProComputer:1": "1", "id:jamfProComputer:2": "2"]),
            keep: nil, rule: nil)
        let line = try dayLine(lines)
        XCTAssertEqual(line.st, .notCompared)
        XCTAssertEqual(line.why, "identifiersDiffer")
        XCTAssertEqual(line.rekeyed, 2)
        XCTAssertEqual(lines.count, 1)
    }

    /// Mac 7 is keyed `id:` for three days between `udid:` days, on a fleet of five.
    private func threeDaysKeyedByID() -> [DayFacts] {
        func fleet(
            _ key: String, os: String
        ) -> ([String: [ChangeFact: String]], [String: String]) {
            var devices: [String: [ChangeFact: String]] = [key: [.os: os]]
            var ids = [key: "7"]
            for index in 1...4 {
                devices["udid:\(index)"] = [.os: "26.1"]
                ids["udid:\(index)"] = "\(index)"
            }
            return (devices, ids)
        }
        let plan: [(String, String, String)] = [
            ("2026-12-01", "udid:U7", "26.1"), ("2026-12-02", "id:jamfProComputer:7", "26.1"),
            ("2026-12-03", "id:jamfProComputer:7", "26.2"),
            ("2026-12-04", "id:jamfProComputer:7", "26.2"), ("2026-12-05", "udid:U7", "26.2"),
        ]
        return plan.map {
            let (devices, ids) = fleet($1, os: $2)
            return day($0, devices, serverIDs: ids)
        }
    }

    func testMacKeyedByIDForThreeDaysKeepsOneHistoryUnderTheNewKey() throws {
        let days = threeDaysKeyedByID()
        let newest = ["7": "udid:U7"]
        func pass(_ order: [Int]) -> [ChangeLogLine] {
            order.flatMap { index in
                ChangeLogCompare.compare(
                    prior: index == 0 ? nil : days[index - 1], current: days[index], keep: nil,
                    rule: nil, by: .build, newestKeys: newest)
            }
        }
        let forward = pass([0, 1, 2, 3, 4]), backward = pass([4, 3, 2, 1, 0])
        XCTAssertEqual(Set(forward.map { String(decoding: $0.jsonLine(), as: UTF8.self) }),
                       Set(backward.map { String(decoding: $0.jsonLine(), as: UTF8.self) }))
        let view = ChangeLogView.visible(forward)
        XCTAssertEqual(changes(view.lines).map { [$0.d, $0.k, $0.a, $0.b] },
                       [["2026-12-03", "udid:U7", "26.1", "26.2"]],
                       "one history under the key the newest day has")
        XCTAssertTrue(seen(forward).isEmpty, "neither side of the flip is a join")
        let flips = forward.compactMap { line -> DayLine? in
            if case .day(let day) = line, (day.rekeyed ?? 0) != 0 { day } else { nil }
        }
        XCTAssertEqual(flips.map(\.d), ["2026-12-02", "2026-12-05"])
        XCTAssertEqual(flips.map(\.rekeyed), [1, 1])
        XCTAssertEqual(flips.map(\.left), [0, 0])
        XCTAssertEqual(flips.map(\.joined), [0, 0])
        // A collect on the newest day names no other day: its pair takes that day's key.
        let collect = ChangeLogCompare.compare(
            prior: days[3], current: days[4], keep: nil, rule: nil)
        XCTAssertEqual(try dayLine(collect).rekeyed, 1)
        XCTAssertTrue(seen(collect).isEmpty)
    }

    func testKeyRepeatedOnTwoDaysKeepsItsLines() throws {
        let before = day("2026-12-01", ["udid:a": [.os: "26.1"]], repeated: ["udid:r"])
        let after = day("2026-12-02", ["udid:a": [.os: "26.1"]], repeated: ["udid:r"])
        let lines = ChangeLogCompare.compare(prior: before, current: after, keep: nil, rule: nil)
        XCTAssertEqual(try dayLine(lines).rep, 1)
        let keep = try XCTUnwrap(ChangeLogCompare.keep(
            prior: before, current: after, currentDay: dayLine(lines),
            priorDay: DayLine(d: "2026-12-01", s: mac, st: .baseline, by: .collect, file: "f")))
        XCTAssertTrue(keep.keys.contains("udid:r"), "a repeated key is never dropped")
        // A key repeated on only one day is not a join or a departure either.
        let lone = ChangeLogCompare.compare(
            prior: day("2026-12-01", ["udid:a": [.os: "26.1"], "udid:r": [.os: "26.1"]]),
            current: day("2026-12-02", ["udid:a": [.os: "26.1"]], repeated: ["udid:r"]),
            keep: nil, rule: nil)
        XCTAssertEqual(try dayLine(lone).left, 0)
        let loneBack = ChangeLogCompare.compare(
            prior: day("2026-12-01", ["udid:a": [.os: "26.1"]], repeated: ["udid:r"]),
            current: day("2026-12-02", ["udid:a": [.os: "26.1"], "udid:r": [.os: "26.1"]]),
            keep: nil, rule: nil)
        XCTAssertTrue(seen(loneBack).isEmpty)
    }

    // MARK: - What a pass may remove

    private func compared(_ large: Bool = false) -> DayLine {
        DayLine(d: "2026-12-02", s: mac, st: .compared, by: .collect, file: "f", large: large)
    }

    func testKeyKindInNeitherKeepDayIsNotRemoved() throws {
        let both = day("2026-12-01", ["udid:a": [.os: "1"], "serial:S": [.os: "1"]])
        let udidOnly = day("2026-12-02", ["udid:a": [.os: "1"]])
        let keep = try XCTUnwrap(ChangeLogCompare.keep(
            prior: both, current: udidOnly, currentDay: compared(),
            priorDay: DayLine(d: "2026-12-01", s: mac, st: .baseline, by: .collect, file: "f")))
        XCTAssertEqual(keep.kinds, ["udid"], "serial keys are on one day only, so none is dropped")
        XCTAssertEqual(keep.keys, ["udid:a", "serial:S"])
    }

    func testPriorWithNoDayLineOrNotComparedGivesNoRemoval() {
        let before = day("2026-12-01", ["udid:a": [.os: "1"]])
        let after = day("2026-12-02", ["udid:a": [.os: "1"]])
        func keep(prior: DayLine?, current: DayLine) -> ChangeLogCompare.Keep? {
            ChangeLogCompare.keep(
                prior: before, current: after, currentDay: current, priorDay: prior)
        }
        func line(_ state: DayState, large: Bool = false) -> DayLine {
            DayLine(d: "2026-12-01", s: mac, st: state, by: .collect, file: "f", large: large)
        }
        XCTAssertNil(keep(prior: nil, current: compared()), "a day no pass recorded")
        XCTAssertNil(keep(prior: line(.notCompared), current: compared()))
        XCTAssertNotNil(keep(prior: line(.baseline), current: compared()))
        XCTAssertNotNil(keep(prior: line(.compared), current: compared()))
        XCTAssertNil(keep(prior: line(.compared, large: true), current: compared()))
        XCTAssertNil(keep(prior: line(.compared), current: compared(true)))
        XCTAssertNil(keep(prior: line(.compared), current: line(.notCompared)))
    }

    func testLightMobileDayIsNeverPriorAndFourLightDaysKeepEveryUdidLine() throws {
        let mobile = DeviceSource.jamfProMobile
        let first = day("2026-12-01", ["udid:a": [.os: "18.1"], "udid:b": [.os: "18.1"]],
                        source: mobile)
        let second = day("2026-12-06", ["udid:a": [.os: "18.2"], "udid:b": [.os: "18.1"]],
                         source: mobile)
        var lines = ChangeLogCompare.compare(prior: nil, current: first, keep: nil, rule: nil)
        let firstDay = try dayLine(lines)
        for light in 2...5 {
            let line = ChangeLogCompare.notCompared(
                .lightList, source: mobile, day: "2026-12-0\(light)", file: "list.json")
            lines.append(line)
            guard case .day(let lightDay) = line else { return XCTFail("a day line") }
            XCTAssertEqual(lightDay.why, "lightList")
            XCTAssertNil(ChangeLogCompare.keep(
                prior: first, current: second, currentDay: lightDay, priorDay: firstDay),
                "a light day removes nothing")
        }
        // The second full day is compared with the first, skipping the four light days.
        let result = ChangeLogCompare.compare(prior: first, current: second, keep: nil, rule: nil)
        let secondDay = try dayLine(result)
        XCTAssertEqual(secondDay.prior, "2026-12-01")
        let keep = try XCTUnwrap(ChangeLogCompare.keep(
            prior: first, current: second, currentDay: secondDay, priorDay: firstDay))
        XCTAssertEqual(keep.keys, ["udid:a", "udid:b"], "every udid line stays")
    }

    func testOversizeDayXGivesOneNotComparedDayAndXPlusOneComparesWithXMinusOne() throws {
        let tooLarge = SnapshotReadFailure(.tooLarge)
        let line = ChangeLogCompare.notCompared(
            .unreadable(tooLarge), source: mac, day: "2026-12-02", file: "computers_x.json")
        guard case .day(let notCompared) = line else { return XCTFail("a day line") }
        XCTAssertEqual(notCompared.st, .notCompared)
        XCTAssertEqual(notCompared.why, "too_large")
        XCTAssertEqual(notCompared.file, "computers_x.json")
        let result = ChangeLogCompare.compare(
            prior: day("2026-12-01", fleet(2, value: "26.1")),
            current: day("2026-12-03", fleet(2, value: "26.2")), keep: nil, rule: nil)
        let next = try dayLine(result)
        XCTAssertEqual(next.prior, "2026-12-01", "day X+1 names X-1, the day that was used")
        XCTAssertEqual(changes(result).count, 2)
        let legacy = ChangeLogCompare.notCompared(
            .legacyLayout(file: "computers-list_1.json"), source: mac, day: "2026-12-02", file: "")
        guard case .day(let legacyDay) = legacy else { return XCTFail("a day line") }
        XCTAssertEqual([legacyDay.why, legacyDay.file], ["legacyLayout", "computers-list_1.json"])
    }

    // MARK: - Large, stale, keep

    func testLargeChangeSetsLarge() throws {
        let before = day("2026-12-01", fleet(100, value: "26.1"))
        func grown(_ extra: Int) -> DayFacts {
            var devices = fleet(100, value: "26.1")
            for index in 0..<extra { devices["udid:new\(index)"] = [.os: "26.1"] }
            return day("2026-12-02", devices)
        }
        let big = ChangeLogCompare.compare(prior: before, current: grown(30), keep: nil, rule: nil)
        let bigDay = try dayLine(big)
        XCTAssertEqual(bigDay.large, true)
        XCTAssertEqual(bigDay.joined, 30)
        XCTAssertEqual(seen(big).count, 30)
        let small = try dayLine(
            ChangeLogCompare.compare(prior: before, current: grown(5), keep: nil, rule: nil))
        XCTAssertEqual(small.large, false)
    }

    func testSeenOnLargeDayOrAfterLargePriorIsNotFilterEligible() {
        func seenLine(_ day: String) -> ChangeLogLine {
            .seen(SeenLine(d: day, s: mac, k: "udid:\(day)"))
        }
        func dayLine(_ day: String, prior: String?, large: Bool) -> ChangeLogLine {
            .day(DayLine(d: day, s: mac, st: .compared, by: .collect, file: "f", prior: prior,
                         large: large))
        }
        let lines: [ChangeLogLine] = [
            dayLine("2026-12-01", prior: nil, large: false),
            dayLine("2026-12-02", prior: "2026-12-01", large: true),
            dayLine("2026-12-03", prior: "2026-12-02", large: false),
            dayLine("2026-12-04", prior: "2026-12-03", large: false),
            seenLine("2026-12-02"), seenLine("2026-12-03"), seenLine("2026-12-04"),
        ]
        XCTAssertEqual(ChangeLogView.filterEligible(lines).map(\.d), ["2026-12-04"],
                       "the large day's own seen lines and the day after it are out")
    }

    private func macStale(daysOld: Int, on day: String) -> DayStaleInputs {
        .mac(StaleInputs(checkIn: date(day).addingTimeInterval(-Double(daysOld) * 86_400),
                         carriesDates: true), binaryMissing: false)
    }

    func testStaleRuleChangeBetweenDaysWritesNoStaleLine() {
        // 20 and 21 days old: fresh under D's rule (30 days) on both days, whatever rule the
        // earlier day was recorded under.
        let lines = ChangeLogCompare.compare(
            prior: day("2026-12-01", ["udid:a": [.os: "1"]],
                       stale: ["udid:a": macStale(daysOld: 20, on: "2026-12-01")]),
            current: day("2026-12-02", ["udid:a": [.os: "1"]],
                         stale: ["udid:a": macStale(daysOld: 21, on: "2026-12-02")]),
            keep: nil, rule: rule)
        XCTAssertTrue(changes(lines).isEmpty)
    }

    func testStaleLineOnlyWithARule() throws {
        let before = day("2026-12-01", ["udid:a": [.os: "1"]],
                         stale: ["udid:a": macStale(daysOld: 20, on: "2026-12-01")])
        let after = day("2026-12-02", ["udid:a": [.os: "1"]],
                        stale: ["udid:a": macStale(daysOld: 35, on: "2026-12-02")])
        let with = ChangeLogCompare.compare(prior: before, current: after, keep: nil, rule: rule)
        XCTAssertEqual(changes(with), [ChangeLine(
            d: "2026-12-02", s: mac, k: "udid:a", f: .stale, a: "fresh", b: "stale")])
        XCTAssertEqual(try dayLine(with).rule, RecordedStaleRule(rule).key)
        let without = ChangeLogCompare.compare(prior: before, current: after, keep: nil, rule: nil)
        XCTAssertTrue(changes(without).isEmpty)
        XCTAssertNil(try dayLine(without).rule)
    }

    func testMobileAndSchoolStaleUseDaysAndAnAbsentDateIsNotCompared() throws {
        let seenAt = { (days: Int, day: String) in
            self.date(day).addingTimeInterval(-Double(days) * 86_400)
        }
        let before = day("2026-12-01", ["udid:a": [.os: "1"], "udid:b": [.os: "1"]],
                         source: .jamfProMobile,
                         stale: ["udid:a": .mobile(lastSeen: seenAt(10, "2026-12-01")),
                                 "udid:b": .mobile(lastSeen: nil)])
        let after = day("2026-12-02", ["udid:a": [.os: "1"], "udid:b": [.os: "1"]],
                        source: .jamfProMobile,
                        stale: ["udid:a": .mobile(lastSeen: seenAt(40, "2026-12-02")),
                                "udid:b": .mobile(lastSeen: seenAt(40, "2026-12-02"))])
        let lines = ChangeLogCompare.compare(prior: before, current: after, keep: nil, rule: rule)
        XCTAssertEqual(changes(lines).map(\.k), ["udid:a"], "b had no date on the first day")
        XCTAssertEqual(try dayLine(lines).rule, "30d", "mobile and School record days alone")
    }

    func testKeyOutsideKeepIsNotWritten() throws {
        let lines = ChangeLogCompare.compare(
            prior: day("2026-12-01", ["udid:a": [.os: "1"], "udid:b": [.os: "1"]]),
            current: day("2026-12-02", ["udid:a": [.os: "2"], "udid:b": [.os: "2"],
                                        "udid:c": [.os: "2"], "udid:d": [.os: "2"]]),
            keep: ChangeLogCompare.Keep(keys: ["udid:a", "udid:c"], kinds: ["udid"]), rule: nil)
        XCTAssertEqual(changes(lines).map(\.k), ["udid:a"])
        XCTAssertEqual(seen(lines).map(\.k), ["udid:c"])
        XCTAssertEqual(try dayLine(lines).joined, 2, "the counts still cover every key")
    }

    func testKeyOfAKindOutsideKeepKindsIsWritten() {
        // `serial:` keys are on one of the two days only, so the pass drops none of them.
        let lines = ChangeLogCompare.compare(
            prior: day("2026-12-01", ["udid:a": [.os: "1"], "serial:b": [.os: "1"]]),
            current: day("2026-12-02", ["udid:a": [.os: "2"], "serial:b": [.os: "2"],
                                        "serial:c": [.os: "2"], "udid:d": [.os: "2"]]),
            keep: ChangeLogCompare.Keep(keys: ["udid:a"], kinds: ["udid"]), rule: nil)
        XCTAssertEqual(changes(lines).map(\.k), ["serial:b", "udid:a"])
        XCTAssertEqual(seen(lines).map(\.k), ["serial:c"], "udid:d is outside keep")
    }
}
