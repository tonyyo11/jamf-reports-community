import XCTest
@testable import JamfReports

final class DeviceQueryTests: XCTestCase {
    private func device(
        _ key: String, _ platform: DevicePlatform = .macOS, name: String? = nil,
        age: StaleAge? = nil, department: String? = nil, reasons: [AttentionReason] = [],
        fileVault: Reading<String>? = nil
    ) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: platform == .macOS ? .jamfProComputer : .jamfProMobile,
            platform: platform, name: name ?? key, sourceID: key, collected: Date())
        device.staleAge = age
        device.groups.department = department
        device.reasons = reasons
        if let fileVault { device.readings[.fileVault] = fileVault }
        return device
    }

    func testPredicatesPlatformsAndSearchCombine() {
        let devices = [
            device("a", age: .days(40), reasons: [.stale]),
            device("b", .iPadOS, age: .days(40), reasons: [.stale]),
            device("c", age: .days(10)),
            device("d", age: .never, reasons: [.stale]),
            device("e"),
        ]
        func keys(_ query: DeviceQuery) -> [String] {
            query.apply(to: devices, resolved: .none).rows.map(\.key)
        }
        XCTAssertEqual(keys(DeviceQuery(predicates: [.needsAttention])), ["a", "b", "d"])
        XCTAssertEqual(keys(DeviceQuery(platforms: [.macOS], predicates: [.reason(.stale)])),
                       ["a", "d"])
        XCTAssertEqual(keys(DeviceQuery(predicates: [.ageBand(overDays: 30, upToDays: 90)])),
                       ["a", "b"], "no age matches no band")
        XCTAssertEqual(keys(DeviceQuery(predicates: [.ageBand(overDays: 180, upToDays: nil)])),
                       ["d"], "never contacted is the oldest band")
        XCTAssertEqual(keys(DeviceQuery(predicates: [.anyOf([.reason(.stale), .ageBand(
            overDays: -1, upToDays: 30)])], search: "C")), ["c"])
    }

    /// Fleet's last-seen bands: never seen apart, the oldest band without it, and under a day
    /// taking in the negative days a future date gives. An open band without the flag still
    /// matches never seen, as the Overview's links expect.
    func testNeverSeenAndFleetsBands() {
        let devices = [
            device("never", age: .never), device("future", age: .days(-2)),
            device("today", age: .days(0)), device("one", age: .days(1)),
            device("six", age: .days(6)), device("seven", age: .days(7)), device("none"),
        ]
        func keys(_ predicate: DevicePredicate) -> [String] {
            DeviceQuery(predicates: [predicate]).apply(to: devices, resolved: .none).rows
                .map(\.key).sorted()
        }
        XCTAssertEqual(keys(.neverSeen), ["never"])
        XCTAssertEqual(keys(.ageBand(overDays: Int.min, upToDays: 0)), ["future", "today"])
        XCTAssertEqual(keys(.ageBand(overDays: 0, upToDays: 6)), ["one", "six"])
        XCTAssertEqual(keys(.ageBand(overDays: 6, upToDays: nil, excludesNever: true)), ["seven"])
        XCTAssertEqual(keys(.ageBand(overDays: 6, upToDays: nil)), ["never", "seven"])
        XCTAssertEqual(keys(.ageBand(overDays: 6, upToDays: nil, excludesNever: false)),
                       ["never", "seven"])
    }

    /// A query saved before `excludesNever` existed decodes with it nil, so its meaning holds.
    func testAnOldSavedBandDecodes() throws {
        let old = #"{"ageBand":{"overDays":30,"upToDays":90}}"#
        XCTAssertEqual(try JSONDecoder().decode(DevicePredicate.self, from: Data(old.utf8)),
                       .ageBand(overDays: 30, upToDays: 90, excludesNever: nil))
        let open = #"{"ageBand":{"overDays":180}}"#
        XCTAssertEqual(try JSONDecoder().decode(DevicePredicate.self, from: Data(open.utf8)),
                       .ageBand(overDays: 180, upToDays: nil))
        for predicate in [DevicePredicate.neverSeen,
                          .ageBand(overDays: 6, upToDays: nil, excludesNever: true)] {
            let data = try JSONEncoder().encode(predicate)
            XCTAssertEqual(try JSONDecoder().decode(DevicePredicate.self, from: data), predicate)
        }
    }

    func testReadingStatesKeepAbsentApart() {
        let devices = [
            device("on", fileVault: .value(FleetDevice.on)),
            device("off", fileVault: .value(FleetDevice.off)),
            device("unreported", fileVault: .notReported),
            device("uncollected", fileVault: .notCollected(.neverCollected)),
            device("none"),
        ]
        func keys(_ state: ReadingState) -> [String] {
            DeviceQuery(predicates: [.reading(.fileVault, state)])
                .apply(to: devices, resolved: .none).rows.map(\.key)
        }
        XCTAssertEqual(keys(.off), ["off"])
        XCTAssertEqual(keys(.notReported), ["unreported"])
        XCTAssertEqual(keys(.notCollected), ["uncollected"])
        let counts = [device("p", fileVault: .value("3")), device("q", fileVault: .value("0"))]
        XCTAssertEqual(DeviceQuery(predicates: [.reading(.fileVault, .some)])
            .apply(to: counts, resolved: .none).rows.map(\.key), ["p"])
    }

    func testResolvedSetsMatchNothingUntilResolved() {
        let devices = [device("a"), device("b")]
        let stamps = EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)
        let query = DeviceQuery(predicates: [.noPrestage(stamps)])
        XCTAssertTrue(query.apply(to: devices, resolved: .none).rows.isEmpty)
        XCTAssertEqual(query.apply(to: devices, resolved: .init(noPrestageKeys: ["b"]))
            .rows.map(\.key), ["b"])
    }

    func testGroupsPutNotSetLastAndOfferOnlyVaryingFields() throws {
        let devices = [
            device("a", department: "Sales"), device("b"), device("c", department: "Finance"),
        ]
        let result = DeviceQuery(group: .department).apply(to: devices, resolved: .none)
        XCTAssertEqual(try XCTUnwrap(result.groups).map(\.name), ["Finance", "Sales", ""])
        XCTAssertEqual(result.groups?.map(\.rows.count), [1, 1, 1])
        XCTAssertEqual(DeviceQuery.offeredGroupFields(in: devices), [.department])
        XCTAssertEqual(DeviceQuery.offeredGroupFields(in: [device("x", department: "A")]), [])
    }

    /// Jamf's own "None" site and a missing site field are one "Not set" group, and "None" is
    /// not a second site for the Group by control to offer.
    func testJamfNoneSiteIsNotSet() throws {
        var record = DeviceInventoryRecord.empty(id: "1", source: "test")
        record.site = " None "
        let converted = FleetDeviceConverters.device(
            mac: record, collected: Date(), policy: .default, patchCollected: false)
        XCTAssertNil(converted.groups.site)
        var east = device("east"); east.groups = DeviceGroups(site: "East")
        var none = device("none"); none.groups = DeviceGroups(site: "None")
        let unset = device("unset")
        let devices = [east, none, unset]
        let result = DeviceQuery(group: .site).apply(to: devices, resolved: .none)
        XCTAssertEqual(try XCTUnwrap(result.groups).map(\.name), ["East", ""])
        XCTAssertEqual(result.groups?.map(\.rows.count), [1, 2])
        XCTAssertEqual(DeviceQuery.offeredGroupFields(in: [none, unset]), [],
                       "only None and unset: no site to group by")
        XCTAssertEqual(DeviceGroups(site: "None Of Them").site, "None Of Them")
    }

    /// A reason whose issues-block figure is over its level groups and sorts first; each part
    /// keeps the severity order.
    func testAReasonOverItsLevelComesFirst() throws {
        let devices = [device("a", reasons: [.stale]), device("b", reasons: [.noJamfBinary])]
        var resolved = DeviceQueryInputs()
        func groups(_ query: DeviceQuery) -> [String] {
            query.apply(to: devices, resolved: resolved).groups?.map(\.name) ?? []
        }
        func sorted() -> [String] {
            DeviceQuery(sort: DeviceSort(column: DeviceSort.reason, ascending: true))
                .apply(to: devices, resolved: resolved).rows.map(\.key)
        }
        let byReason = DeviceQuery(group: .reason)
        XCTAssertEqual(groups(byReason), ["noJamfBinary", "stale"])
        XCTAssertEqual(sorted(), ["b", "a"])
        resolved.reasonOrder = DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
            certWarningDays: 30, diskLevels: .defaults, overLevel: [.staleMacs]).reasonOrder
        XCTAssertEqual(groups(byReason), ["stale", "noJamfBinary"])
        XCTAssertEqual(sorted(), ["a", "b"])
    }

    func testSortPutsMissingValuesLastBothWays() {
        let devices = [
            device("b", name: "Bravo"), device("n", name: ""), device("a", name: "Alpha"),
        ]
        for ascending in [true, false] {
            let rows = DeviceSort(column: DeviceSort.name, ascending: ascending).sorted(devices)
            XCTAssertEqual(rows.last?.key, "n")
        }
        XCTAssertEqual(DeviceSort(column: DeviceSort.name, ascending: false).sorted(devices)
            .map(\.key), ["b", "a", "n"])
    }

    func testALinkRoundTripsAndABadChangeFilterIsRefused() throws {
        let query = DeviceQuery(platforms: [.iPadOS], predicates: [.reason(.stale)],
                                group: .reason, shown: ShownFigure(count: 4, figure: .staleMacs))
        let info = query.navigationUserInfo()
        XCTAssertEqual(info["tab"] as? String, Tab.devices.rawValue)
        XCTAssertEqual(DeviceQuery(userInfo: info), query)
        XCTAssertNil(DeviceQuery(userInfo: ["tab": Tab.devices.rawValue]))
        XCTAssertNil(DeviceQuery(userInfo: [DeviceQuery.userInfoKey: "{not json"]))

        let good = ChangeFilter(kind: .joined, currentStamp: "20261019T080000",
                                baselineStamp: "20261012T080000")
        let linked = DeviceQuery(predicates: [.anyOf([.change(good)])])
        XCTAssertEqual(DeviceQuery(userInfo: linked.navigationUserInfo()), linked)
        var bad = good
        bad.baselineStamp = "../../secrets"
        let planted = DeviceQuery(predicates: [.anyOf([.change(bad)])]).navigationUserInfo()
        XCTAssertNil(DeviceQuery(userInfo: planted), "a stamp that is not a stamp is refused")
    }

    /// Risk sorts by level, then score within the level; a Mac with no rating sorts last.
    func testRiskSortsByLevelThenScore() {
        func rated(_ key: String, _ level: DeviceRisk.Level?, _ score: Int?) -> FleetDevice {
            var mac = device(key)
            mac.riskLevel = level
            mac.riskScore = score
            return mac
        }
        let devices = [rated("low", .low, 5), rated("none", nil, nil), rated("crit", .critical, 30),
                       rated("high2", .high, 22), rated("high1", .high, 18), rated("med", .medium, nil)]
        func order(_ ascending: Bool) -> [String] {
            DeviceSort(column: DeviceSort.risk, ascending: ascending).sorted(devices).map(\.key)
        }
        XCTAssertEqual(order(false), ["crit", "high2", "high1", "med", "low", "none"])
        XCTAssertEqual(order(true), ["low", "med", "high1", "high2", "crit", "none"])
    }

    /// Same level and score keep name order, whichever way risk sorts.
    func testEqualRisksKeepNameOrder() {
        func rated(_ key: String, _ level: DeviceRisk.Level, _ score: Int) -> FleetDevice {
            var mac = device(key)
            mac.riskLevel = level
            mac.riskScore = score
            return mac
        }
        let devices = [rated("c", .high, 22), rated("d", .low, 0), rated("b", .high, 22),
                       rated("a", .high, 22), rated("z", .high, 12)]
        for ascending in [false, true] {
            let order = DeviceSort(column: DeviceSort.risk, ascending: ascending)
                .sorted(devices).map(\.key)
            XCTAssertEqual(order, ascending ? ["d", "z", "a", "b", "c"] : ["a", "b", "c", "z", "d"])
        }
    }

    /// Oldest contact first; a Mac with no date sorts last, ascending or not.
    func testLastContactSortsByDateAndAMissingDateLast() {
        func seen(_ key: String, daysAgo: Int?) -> FleetDevice {
            var mac = device(key)
            mac.lastContact = daysAgo.map {
                LastContact(date: Date(timeIntervalSince1970: 1_800_000_000 - Double($0) * 86_400),
                            kind: .checkIn)
            }
            return mac
        }
        let devices = [seen("old", daysAgo: 90), seen("never", daysAgo: nil),
                       seen("today", daysAgo: 0), seen("mid", daysAgo: 7)]
        func order(_ ascending: Bool) -> [String] {
            DeviceSort(column: DeviceSort.lastContact, ascending: ascending)
                .sorted(devices).map(\.key)
        }
        XCTAssertEqual(order(true), ["old", "mid", "today", "never"])
        XCTAssertEqual(order(false), ["today", "mid", "old", "never"])
    }

    func testPatchSortsByFailureCountWithTiesInNameOrder() {
        func patched(_ key: String, _ failures: Int) -> FleetDevice {
            var mac = device(key)
            mac.readings[.patchFailures] = .value("\(failures)")
            return mac
        }
        let devices = [patched("b", 2), patched("c", 0), patched("a", 2), patched("d", 5)]
        func order(_ ascending: Bool) -> [String] {
            DeviceSort(column: DeviceFact.patchFailures.rawValue, ascending: ascending)
                .sorted(devices).map(\.key)
        }
        XCTAssertEqual(order(true), ["c", "a", "b", "d"])
        XCTAssertEqual(order(false), ["d", "a", "b", "c"])
    }

    /// A request is held only for a navigation to Devices, so a stale one cannot apply to a
    /// later visit.
    func testAQueryRidesOnlyANavigationToDevices() {
        let carried = DeviceQuery(predicates: [.reason(.jailbroken)])
        let info = carried.navigationUserInfo()
        XCTAssertEqual(DeviceQuery.pending(from: info, destination: .devices), carried)
        XCTAssertNil(DeviceQuery.pending(from: info, destination: .overview))
        XCTAssertNil(DeviceQuery.pending(from: ["tab": Tab.devices.rawValue], destination: .devices),
                     "a plain visit keeps the list as it was")
        XCTAssertNil(DeviceQuery.pending(from: nil, destination: .devices))
    }

    func testARefusedLinkIsToldAndAPlainVisitIsNot() {
        var bad = DeviceQuery(predicates: [.change(ChangeFilter(
            kind: .joined, currentStamp: "../x", baselineStamp: "20261012T080000"))])
            .navigationUserInfo()
        XCTAssertNil(DeviceQuery.pending(from: bad, destination: .devices))
        XCTAssertTrue(DeviceQuery.refusedLink(bad, destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(bad, destination: .audit))
        bad[DeviceQuery.userInfoKey] = "{not json"
        XCTAssertTrue(DeviceQuery.refusedLink(bad, destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(
            DeviceQuery().navigationUserInfo(), destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(["tab": "devices"], destination: .devices))
    }
}
