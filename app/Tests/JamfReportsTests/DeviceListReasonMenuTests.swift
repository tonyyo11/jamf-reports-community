import XCTest
@testable import JamfReports

/// The Devices list's Reason menu: when it shows, what a choice does, and its counts.
@MainActor
final class DeviceListReasonMenuTests: XCTestCase {
    private func device(_ key: String, _ reasons: [AttentionReason]) -> FleetDevice {
        var device = FleetDevice(key: key, source: .jamfProComputer, platform: .macOS,
                                 name: key, sourceID: key, collected: Date())
        device.reasons = reasons
        return device
    }

    private var devices: [FleetDevice] {
        [device("a", [.stale, .highRisk]), device("b", [.stale]), device("c", [.highRisk]),
         device("d", [])]
    }

    /// An Overview link carries a reason without Needs attention; the menu still shows, and
    /// turning Needs attention off keeps a chosen reason and the menu.
    func testTheMenuShowsWhileAnyReasonFilterIs() {
        XCTAssertFalse(DeviceListView.showsReasonMenu(DeviceQuery()))
        let linked = DeviceQuery(predicates: [.reason(.stale)])
        XCTAssertTrue(DeviceListView.showsReasonMenu(linked))
        XCTAssertTrue(DeviceListView.showsReasonMenu(DeviceQuery(predicates: [.needsAttention])))
        let attention = DeviceListView.needsAttention(true, in: linked)
        let off = DeviceListView.needsAttention(false, in: attention)
        XCTAssertEqual(off.predicates, [.reason(.stale)])
        XCTAssertTrue(DeviceListView.showsReasonMenu(off))
        XCTAssertFalse(DeviceListView.showsReasonMenu(DeviceListView.showingAll(off)))
    }

    /// A link's several reasons show as "Several reasons"; choosing one replaces every reason
    /// filter, and All reasons clears them, leaving the other filters.
    func testChoosingAReasonReplacesEveryReasonFilter() {
        let several = DeviceQuery(predicates: [
            .needsAttention, .anyOf([.reason(.stale), .reason(.highRisk)]),
            .anyOf([.reason(.stale), .neverSeen]),
        ])
        XCTAssertEqual(DeviceListView.chosenReason(several), .several)
        XCTAssertEqual(DeviceListView.reasonMenuTitle(.several), "Several reasons")
        let chosen = DeviceListView.choosingReason(.highRisk, in: several)
        XCTAssertEqual(chosen.predicates, [
            .needsAttention, .anyOf([.reason(.stale), .neverSeen]), .reason(.highRisk),
        ], "an anyOf with a non-reason in it is not a reason filter")
        XCTAssertEqual(DeviceListView.chosenReason(chosen), .one(.highRisk))
        let all = DeviceListView.choosingReason(nil, in: chosen)
        XCTAssertEqual(DeviceListView.chosenReason(all), .all)
        XCTAssertEqual(all.predicates, [.needsAttention, .anyOf([.reason(.stale), .neverSeen])])
    }

    /// All reasons after a link's reason with Needs attention off turns Needs attention on, so
    /// the list does not widen to the whole fleet and the menu stays.
    func testAllReasonsKeepsTheListToDevicesNeedingAttention() {
        let linked = DeviceQuery(predicates: [.reason(.stale)])
        let all = DeviceListView.choosingReason(nil, in: linked)
        XCTAssertEqual(all.predicates, [.needsAttention])
        XCTAssertTrue(DeviceListView.showsReasonMenu(all))
        XCTAssertEqual(all.group, .reason)
    }

    /// A chosen reason no listed device has still shows, with 0, so it is checked.
    func testAChosenReasonWithNoDevicesStillShows() {
        let options = DeviceListView.reasonOptions(devices)
        let shown = DeviceListView.menuReasons(options, chosen: .one(.noJamfBinary))
        XCTAssertEqual(shown.last?.reason, .noJamfBinary)
        XCTAssertEqual(shown.last?.count, 0)
        XCTAssertEqual(DeviceListView.menuReasons(options, chosen: .one(.stale)).count,
                       options.count)
        XCTAssertEqual(DeviceListView.menuReasons(options, chosen: .all).count, options.count)
    }

    /// A device counts under every reason it has, and the counts ignore the chosen reason.
    func testReasonCountsIgnoreTheChosenReason() {
        let options = DeviceListView.reasonOptions(devices)
        XCTAssertEqual(options.map(\.reason), AttentionReason.allInOrder.filter {
            [.stale, .highRisk].contains($0)
        })
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: options.map { ($0.reason, $0.count) }),
                       [.stale: 2, .highRisk: 2])
        func computed(_ query: DeviceQuery) -> [AttentionReason: Int] {
            let result = DeviceListComputed(
                devices: devices, query: query, inputs: .none, noBinary: 0, revision: 0)
            return Dictionary(uniqueKeysWithValues: result.reasonOptions.map {
                ($0.reason, $0.count)
            })
        }
        let attention = DeviceQuery(predicates: [.needsAttention])
        XCTAssertEqual(computed(attention), [.stale: 2, .highRisk: 2])
        XCTAssertEqual(computed(DeviceListView.choosingReason(.stale, in: attention)),
                       [.stale: 2, .highRisk: 2])
        XCTAssertTrue(DeviceListComputed(devices: devices, query: DeviceQuery(), inputs: .none,
                                         noBinary: 0, revision: 0).reasonOptions.isEmpty)
    }
}
