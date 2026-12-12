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
            certWarningDays: 30, overLevel: [.staleMacs]).reasonOrder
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
}
