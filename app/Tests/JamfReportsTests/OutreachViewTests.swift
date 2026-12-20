import SwiftUI
import XCTest
@testable import JamfReports

@MainActor
final class OutreachViewTests: XCTestCase {
    /// The collect banner reads the loaded snapshot's source, so it waits for the load.
    func testTheCollectBannerWaitsForTheLoad() {
        XCTAssertFalse(OutreachView.showsCollectBanner(
            loadedSource: nil, dataSource: "a", demoMode: false))
        XCTAssertFalse(OutreachView.showsCollectBanner(
            loadedSource: "b", dataSource: "a", demoMode: false))
        XCTAssertTrue(OutreachView.showsCollectBanner(
            loadedSource: "a", dataSource: "a", demoMode: false))
        XCTAssertFalse(OutreachView.showsCollectBanner(
            loadedSource: "a", dataSource: "a", demoMode: true))
    }

    func testTheFallbackSerialCellShowsADashForAMissingSerial() {
        XCTAssertEqual(OutreachView.fallbackSerial(""), "—")
        XCTAssertEqual(OutreachView.fallbackSerial("C02XK1ZZJGH5"), "C02XK1ZZJGH5")
    }

    // MARK: - Days Since cell

    /// The cell's text and its spoken label come from the stale age, so a Mac that never had
    /// the date is not read as "never days since check-in" and one with no date as "- days".
    func testTheDaysSinceCellSpeaksEachAgeInItsOwnWords() {
        let basis = "check-in"
        let one = OutreachView.daysSinceCell(.days(1), basis: basis)
        XCTAssertEqual(one.text, "1")
        XCTAssertEqual(one.spoken, "1 day since check-in")
        let many = OutreachView.daysSinceCell(.days(12), basis: basis)
        XCTAssertEqual(many.text, "12")
        XCTAssertEqual(many.spoken, "12 days since check-in")
        let never = OutreachView.daysSinceCell(.never, basis: basis)
        XCTAssertEqual(never.text, "Never")
        XCTAssertEqual(never.spoken, "Never", "no day count to speak")
        let none = OutreachView.daysSinceCell(nil, basis: basis)
        XCTAssertEqual(none.text, "\u{2014}")
        XCTAssertEqual(none.spoken, "Unknown", "no date: not '- days since check-in'")
    }

    /// The copied CSV keeps its English words: a day count, "never" or a dash.
    func testTheCopiedCSVAgeStaysEnglish() {
        XCTAssertEqual(OutreachView.csvAge(.days(5), fallbackDays: 9), "5")
        XCTAssertEqual(OutreachView.csvAge(.never, fallbackDays: nil), "never")
        XCTAssertEqual(OutreachView.csvAge(nil, fallbackDays: 7), "7")
        XCTAssertEqual(OutreachView.csvAge(nil, fallbackDays: nil), "\u{2014}")
    }

    // MARK: - Days Since colour

    private func daysSinceColor(_ age: StaleAge?, days: Int) -> Color {
        OutreachView.daysSinceColor(age, rule: StaleRule(days: days), contrast: .standard)
    }

    /// The colour is the band the tiers and the Devices list use, so it scales with
    /// `stale_device_days`: at 14 days a 20-day Mac is in Offline and is not painted as recent.
    func testDaysSinceFollowsTheBandTheTiersUseAtAnyRule() {
        for staleDays in [14, 30, 45] {
            for days in [0, staleDays, staleDays + 1, 3 * staleDays, 3 * staleDays + 1,
                         6 * staleDays, 6 * staleDays + 1, 400] {
                let expected: Color = switch StaleDeviceService.Tier.tier(
                    for: days, staleDays: staleDays) {
                case .recent: Theme.Colors.ok
                case .offline: Theme.Colors.goldBright
                case .inactive: Theme.Colors.warn
                case .dormant: Theme.Colors.danger
                }
                XCTAssertEqual(daysSinceColor(.days(days), days: staleDays), expected,
                               "\(days) days at a \(staleDays)-day rule")
            }
        }
        XCTAssertEqual(daysSinceColor(.days(20), days: 14), Theme.Colors.goldBright)
        XCTAssertEqual(daysSinceColor(.never, days: 14), Theme.Colors.danger,
                       "a Mac that never had a date is the oldest band")
    }

    func testAMacWithNoUsableDateHasNoStatusColour() {
        XCTAssertEqual(daysSinceColor(nil, days: 30), Theme.Text.tertiary(.standard))
        XCTAssertNotEqual(daysSinceColor(nil, days: 30), Theme.Colors.danger)
    }

    // MARK: - Macs in no tier

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func mac(_ id: String, checkInDays: Int?) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: id, source: "computers.json")
        record.name = id
        record.daysSinceContact = checkInDays
        record.checkInDate = checkInDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        record.carriesDates = checkInDays != nil
        return record
    }

    private func subtitle(_ records: [DeviceInventoryRecord]) -> String? {
        OutreachView.subtitle(
            StaleDeviceService.snapshot(from: records, staleDays: 30, now: now),
            staleRule: StaleRule(days: 30))
    }

    func testTheHeaderSaysHowManyMacsAreInNoTier() {
        let contact = mac("contact", checkInDays: 2)
        let bucketed = "1 computer bucketed by days since check-in."
        XCTAssertEqual(subtitle([contact]), bucketed)
        XCTAssertEqual(subtitle([contact, mac("a", checkInDays: nil)]),
                       bucketed + " 1 more has no usable date and is in no tier.")
        XCTAssertEqual(subtitle([contact, mac("a", checkInDays: nil), mac("b", checkInDays: -4)]),
                       bucketed + " 2 more have no usable date and are in no tier.")
    }

    /// A fleet whose every Mac is undated has Macs: the screen shows its tiles and header, not
    /// the empty state that asks for a collect.
    func testAFleetOfOnlyUndatedMacsIsNotAnEmptyScreen() {
        let snapshot = StaleDeviceService.snapshot(
            from: [mac("undated", checkInDays: nil)], staleDays: 30, now: now)
        XCTAssertEqual(snapshot.totalDevices, 0)
        XCTAssertNil(OutreachView.emptyKind(snapshot))
        XCTAssertNotNil(OutreachView.subtitle(snapshot, staleRule: StaleRule(days: 30)))
    }
}
