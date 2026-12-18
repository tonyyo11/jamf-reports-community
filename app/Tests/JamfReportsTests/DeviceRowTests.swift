import XCTest
@testable import JamfReports

@MainActor
final class DeviceRowTests: XCTestCase {
    private let rule = StaleRule(days: 30)

    private func device(
        _ source: DeviceSource = .jamfProComputer, age: StaleAge? = nil, stale: Bool = false
    ) -> FleetDevice {
        var device = FleetDevice(
            key: "k", source: source, platform: source == .jamfProComputer ? .macOS : .iPadOS,
            name: "Lab", sourceID: "1", collected: DemoData.referenceDate)
        device.staleAge = age
        device.reasons = stale ? [.stale] : []
        return device
    }

    /// A value a source does not carry shows "—" on screen, not a blank cell; the export keeps
    /// an empty field, and a present value shows as is.
    func testAnAbsentTextValueShowsADash() {
        var mac = device()
        for column in [DeviceColumn.serial, .os, .user, .model] {
            XCTAssertEqual(DeviceCell.shownText(column, of: mac), "—")
            XCTAssertEqual(DeviceColumns.text(column, of: mac, export: true), "")
        }
        mac.serial = ""
        XCTAssertEqual(DeviceCell.shownText(.serial, of: mac), "—", "an empty string is absent too")
        mac.serial = "C02XK1ZZJGH5"
        XCTAssertEqual(DeviceCell.shownText(.serial, of: mac), "C02XK1ZZJGH5")
        XCTAssertEqual(DeviceCell.shownText(.reason, of: mac), "", "no reasons is not a missing value")
    }

    /// Warn when stale, danger past six times the stale days; a device that is not stale stays
    /// plain however old its date.
    func testLastContactToneFollowsTheBands() {
        XCTAssertEqual(DeviceCell.contactTone(device(age: .days(31), stale: true), rule: rule),
                       .warn)
        XCTAssertEqual(DeviceCell.contactTone(device(age: .days(180), stale: true), rule: rule),
                       .warn, "exactly 6x is not past it")
        XCTAssertEqual(DeviceCell.contactTone(device(age: .days(181), stale: true), rule: rule),
                       .danger)
        XCTAssertEqual(DeviceCell.contactTone(device(age: .never, stale: true), rule: rule),
                       .danger)
        XCTAssertEqual(DeviceCell.contactTone(device(age: .days(400)), rule: rule), .normal)
    }

    func testTheSpokenValueLeadsWithStale() {
        var stale = device(age: .days(40), stale: true)
        stale.lastContact = LastContact(date: DemoData.referenceDate, kind: .checkIn)
        let text = DeviceColumns.text(.lastContact, of: stale)
        XCTAssertEqual(DeviceCell.contactAccessibilityValue(stale, rule: rule), "Stale, \(text)")
        XCTAssertEqual(DeviceCell.contactAccessibilityValue(device(), rule: rule), "Unknown")
    }

    /// With no date the cell says what the source gave: never, a day count, or nothing.
    func testLastContactWithNoDate() {
        XCTAssertEqual(DeviceColumns.text(.lastContact, of: device(age: .never)), "Never")
        XCTAssertEqual(DeviceColumns.text(.lastContact, of: device(age: .days(12))),
                       "12 days ago")
        XCTAssertEqual(DeviceColumns.text(.lastContact, of: device(age: .days(1))),
                       "1 day ago")
        XCTAssertEqual(DeviceColumns.text(.lastContact, of: device(age: .days(0))), "Today")
        XCTAssertEqual(DeviceColumns.text(.lastContact, of: device()), "Unknown")
    }

    func testCellTextPerSourceAndReading() {
        var mac = device()
        mac.readings[.fileVault] = .notReported
        mac.readings[.patchFailures] = .value("3")
        mac.riskLevel = .high
        mac.riskScore = 72
        mac.lastContact = LastContact(date: DemoData.referenceDate, kind: .inventory)
        XCTAssertEqual(DeviceColumns.text(.fact(.fileVault), of: mac), "Not reported")
        XCTAssertEqual(DeviceColumns.text(.fact(.patchFailures), of: mac), "3")
        XCTAssertEqual(DeviceColumns.text(.fact(.passcode), of: mac), "", "not this platform")
        XCTAssertEqual(DeviceCell.priorityRiskBadgeText(mac), "High · 72")
        XCTAssertTrue(DeviceColumns.text(.lastContact, of: mac, export: true)
            .hasSuffix(" (inventory)"))
        XCTAssertEqual(DeviceCell.riskTone(for: .critical), .danger)

        var pad = device(.jamfProMobile)
        pad.readings[.passcode] = .notCollected(.neverCollected)
        XCTAssertEqual(DeviceColumns.text(.fact(.passcode), of: pad), "Not collected")
        XCTAssertEqual(DeviceColumns.text(.platform, of: pad), "iPadOS")
    }

    /// The list's cell marks an inventory date with a glyph, so the date never truncates; the
    /// text keeps the note for the help, the spoken value and the device page.
    func testALastContactFromInventoryCanDropItsNote() {
        let contact = LastContact(date: DemoData.referenceDate, kind: .inventory)
        XCTAssertTrue(DeviceColumns.lastContactText(contact).hasSuffix(" (inventory)"))
        XCTAssertFalse(DeviceColumns.lastContactText(contact, inventoryNote: false)
            .contains("inventory"))
    }

    /// A full table (name and four data columns) fits the page's table width in every language,
    /// at the spacing `columnsWidth` counts: name takes what the others leave. Name is back at
    /// 170, where "MERIDIAN-AA-MBP" shows whole, except where French "Aucun problème" or the
    /// Differentiate Without Color glyph widens Risk.
    func testAFullSetOfScreenColumnsFitsTheMinimumPageInEveryLanguage() {
        let keys = ["Clean", "Low", "Medium", "High", "Critical"]
        let catalog = LocalizationCatalogTests.catalog
        func value(_ key: String, _ language: String) -> String {
            catalog.first { $0.key == key }?.units[language]?.first?.value ?? key
        }
        let languages = ["en"] + (catalog.first { $0.key == "Clean" }?.units.keys.sorted() ?? [])
        XCTAssertGreaterThan(languages.count, 6, "the catalog read found no translations")
        let worst: [DeviceColumn] = [.name, .fact(.fileVault), .reason, .lastContact, .os]
        let typical: [DeviceColumn] = [.name, .os, .lastContact, .user, .risk]
        for language in languages {
            let levels = keys.map { value($0, language) }
            for differentiate in [false, true] {
                let risk = DeviceColumns.riskWidth(
                    levels: levels, title: value("Risk", language), differentiate: differentiate)
                XCTAssertGreaterThanOrEqual(
                    risk, PageTableMetrics.pillWidth(levels, glyph: differentiate), language)
                for set in [worst, typical] {
                    let ideals = set.map {
                        DeviceColumns.screenWidth($0, among: set, riskWidth: risk).ideal
                    }
                    XCTAssertLessThanOrEqual(
                        PageTableMetrics.columnsWidth(ideals),
                        PageTableMetrics.pageTableWidth, "\(language) \(set)")
                }
                let name = DeviceColumns.screenWidth(.name, among: typical, riskWidth: risk).ideal
                if language != "fr", !differentiate { XCTAssertEqual(name, 170, language) }
            }
        }
        let french = DeviceColumns.riskWidth(levels: keys.map { value($0, "fr") })
        XCTAssertGreaterThan(french, DeviceColumns.riskWidth(levels: keys), "fr Risk is wider")
    }

    func testANotCollectedCellSaysWhy() {
        var pad = device(.jamfProMobile)
        pad.readings[.passcode] = .notCollected(.needsProduct("Jamf Protect"))
        pad.readings[.supervised] = .notReported
        XCTAssertEqual(DeviceCell.notCollectedHelp(.fact(.passcode), pad),
                       "Not collected: needs Jamf Protect")
        XCTAssertEqual(DeviceCell.notCollectedHelp(.fact(.supervised), pad), "")
        XCTAssertEqual(DeviceCell.notCollectedHelp(.name, pad), "")
    }

    func testTheListPillAndThePageBadgeNameTheSameBand() {
        for level in [DeviceRisk.Level.clean, .low, .medium, .high, .critical] {
            var mac = device()
            mac.riskLevel = level
            mac.riskScore = 12
            XCTAssertEqual(DeviceCell.riskPillText(level), level.displayLabel)
            XCTAssertEqual(DeviceCell.priorityRiskBadgeText(mac), "\(level.displayLabel) · 12")
        }
        var high = device()
        high.riskLevel = .high
        high.riskScore = 15
        XCTAssertEqual(DeviceCell.riskPillText(.high), "High")
        XCTAssertEqual(DeviceCell.priorityRiskBadgeText(high), "High · 15")
        high.riskScore = nil
        XCTAssertEqual(DeviceCell.priorityRiskBadgeText(high), "High", "no score, the level alone")
    }

    func testEveryBandHasItsOwnTone() {
        let bands: [DeviceRisk.Level] = [.clean, .low, .medium, .high, .critical]
        XCTAssertEqual(bands.map { DeviceCell.riskTone(for: $0) },
                       [.teal, .muted, .gold, .warn, .danger])
    }

    /// A list row copies its name and serial; a device without one gets no empty command.
    func testARowCopiesTheNameAndSerialItHas() {
        var device = FleetDevice(key: "k", source: .jamfProComputer, platform: .macOS,
                                 name: "Lab-01", sourceID: "1", collected: Date())
        device.serial = "C02X"
        XCTAssertEqual(DeviceTable.copyItems(device).map(\.label),
                       ["Copy Name", "Copy Serial Number"])
        XCTAssertEqual(DeviceTable.copyItems(device).map(\.value), ["Lab-01", "C02X"])
        device.name = nil
        device.serial = ""
        XCTAssertTrue(DeviceTable.copyItems(device).isEmpty)
    }
}
