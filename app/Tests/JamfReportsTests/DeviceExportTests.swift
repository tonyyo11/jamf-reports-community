import XCTest
@testable import JamfReports

final class DeviceExportTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_796_000_000)

    private func device(
        _ key: String, _ platform: DevicePlatform = .macOS, name: String? = nil,
        department: String? = nil, reasons: [AttentionReason] = [],
        fileVault: Reading<String>? = nil, passcode: Reading<String>? = nil
    ) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: platform == .macOS ? .jamfProComputer : .jamfProMobile,
            platform: platform, name: name ?? key, sourceID: key, collected: day)
        device.serial = "S-\(key)"
        device.groups.department = department
        device.reasons = reasons
        if let fileVault { device.readings[.fileVault] = fileVault }
        if let passcode { device.readings[.passcode] = passcode }
        return device
    }

    private func lines(_ csv: String) -> [String] {
        csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
    }

    func testRowsFollowTheQueryAndItsOrder() {
        let devices = [device("b"), device("a"), device("c", .iPadOS)]
        let csv = DeviceExport.csv(
            devices: devices, query: DeviceQuery(platforms: [.macOS]), resolved: .none)
        let rows = lines(csv)
        XCTAssertEqual(rows.first, "Name,Platform,Serial,OS,Last contact,Collected")
        XCTAssertEqual(rows.dropFirst().map { $0.components(separatedBy: ",")[0] }, ["a", "b"])
    }

    func testAGroupedExportListsGroupByGroupWithAGroupColumn() {
        let devices = [
            device("a", department: "Sales"), device("b"), device("c", department: "Art"),
        ]
        let rows = lines(DeviceExport.csv(
            devices: devices, query: DeviceQuery(group: .department), resolved: .none))
        XCTAssertTrue(rows[0].hasSuffix(",Group,Collected"))
        XCTAssertEqual(rows.dropFirst().map { $0.components(separatedBy: ",")[0] },
                       ["c", "a", "b"], "groups alphabetically, Not set last")
        XCTAssertTrue(rows[3].contains(",Not set,"))
    }

    func testNeedsAttentionAddsTheReasonColumnInWords() {
        let devices = [device("a", reasons: [.stale, .contactGap]), device("b")]
        let rows = lines(DeviceExport.csv(
            devices: devices, query: DeviceQuery(predicates: [.needsAttention], group: .reason),
            resolved: .none))
        XCTAssertTrue(rows[0].hasSuffix(",Group,Reason,Collected"), rows[0])
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows[1].contains(",Stale,\"Stale, Contact gap\","), rows[1])
    }

    /// A change query's devices come from the resolved keys, as on screen.
    func testAChangeQueryExportsItsResolvedDevices() {
        let filter = ChangeFilter(
            kind: .joined, currentStamp: "20261102T060000", baselineStamp: "20261101T060000")
        var resolved = DeviceQueryInputs()
        resolved.changeKeys[filter] = ["b"]
        let rows = lines(DeviceExport.csv(
            devices: [device("a"), device("b")], query: DeviceQuery(predicates: [.change(filter)]),
            resolved: resolved))
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows[1].hasPrefix("b,"))
    }

    /// Readings say not reported and not collected, never off; a typed formula opens as text,
    /// and a name with a quote and a line break stays one field.
    func testAbsentReadingsFormulasAndQuotes() {
        let devices = [
            device("a", name: "=cmd|' /C calc'!A0", fileVault: .notReported),
            device("b", name: "Lab \"2\"\r\nB", fileVault: .notCollected(.neverCollected)),
            device("c", fileVault: .value(FleetDevice.off)),
        ]
        let csv = DeviceExport.csv(devices: devices, query: DeviceQuery(), resolved: .none)
        XCTAssertTrue(csv.contains("\t=cmd"))
        XCTAssertTrue(csv.contains("\"Lab \"\"2\"\"\r\nB\""))
        XCTAssertTrue(csv.contains(",Not reported,"))
        XCTAssertTrue(csv.contains(",Not collected,"))
        XCTAssertTrue(csv.contains(",Off,"))
    }

    /// The column rule: a fact shows when a device of a listed platform has it; platform is
    /// dropped for a one-platform workspace; reason only with Needs attention.
    func testShownColumnsFollowTheListedPlatforms() {
        var mac = device("a", fileVault: .value(FleetDevice.on))
        mac.model = "MacBook Air"
        let pad = device("b", .iPadOS, passcode: .value(FleetDevice.on))
        XCTAssertEqual(DeviceColumns.shown(devices: [mac], query: DeviceQuery()),
                       [.name, .serial, .os, .lastContact, .model, .fact(.fileVault)])
        XCTAssertEqual(DeviceColumns.shown(devices: [mac, pad], query: DeviceQuery()),
                       [.name, .platform, .serial, .os, .lastContact, .model,
                        .fact(.fileVault), .fact(.passcode)])
        XCTAssertEqual(
            DeviceColumns.shown(devices: [mac, pad], query: DeviceQuery(
                platforms: [.iPadOS], predicates: [.needsAttention])),
            [.name, .platform, .serial, .os, .lastContact, .fact(.passcode), .reason])
    }

    /// A fact not collected for any listed device draws no column; one device with a value
    /// draws it, and the others show "Not collected" in it.
    func testAFactNotCollectedForEveryListedDeviceIsNotDrawn() {
        let missing = Reading<String>.notCollected(.neverCollected)
        let a = device("a", fileVault: missing)
        let b = device("b", fileVault: missing)
        XCTAssertFalse(DeviceColumns.shown(devices: [a, b], query: DeviceQuery())
            .contains(.fact(.fileVault)))
        let c = device("c", fileVault: .notReported)
        XCTAssertTrue(DeviceColumns.shown(devices: [a, b, c], query: DeviceQuery())
            .contains(.fact(.fileVault)), "not reported is collected")
    }

    /// The screen drops what the glyph and name line say and caps the rest at four (serial goes first); the export
    /// keeps every shown column.
    func testScreenColumnsFitTheMinimumWidth() {
        var mac = device("a", fileVault: .value(FleetDevice.on))
        mac.model = "MacBook Air"
        mac.user = "u"
        mac.riskLevel = .low
        let pad = device("b", .iPadOS, passcode: .value(FleetDevice.on))
        let shown = DeviceColumns.shown(devices: [mac, pad], query: DeviceQuery())
        XCTAssertEqual(DeviceColumns.screenColumns(shown, query: DeviceQuery()),
                       [.name, .os, .lastContact, .user, .risk])
        let query = DeviceQuery(predicates: [.reading(.fileVault, .off)])
        XCTAssertTrue(DeviceColumns.screenColumns(shown, query: query).contains(.fact(.fileVault)))
    }

    /// With no user or risk to take the places, a workspace with Security Cloud draws its risk
    /// column; a user and a risk push it (and serial) out of the four.
    func testSecurityCloudRiskIsDrawnUnlessUserAndRiskTakeTheColumns() {
        var mac = device("a")
        mac.layers[.securityCloud] = .record
        let shown = DeviceColumns.shown(devices: [mac], query: DeviceQuery())
        XCTAssertEqual(DeviceColumns.screenColumns(shown, query: DeviceQuery()),
                       [.name, .serial, .os, .lastContact, .securityCloudRisk])

        mac.user = "u"
        mac.riskLevel = .low
        let crowded = DeviceColumns.shown(devices: [mac], query: DeviceQuery())
        XCTAssertTrue(crowded.contains(.securityCloudRisk))
        XCTAssertEqual(DeviceColumns.screenColumns(crowded, query: DeviceQuery()),
                       [.name, .os, .lastContact, .user, .risk])
    }

    func testNameDetailIsModelThenKind() {
        var mac = device("a")
        mac.model = "MacBook Air"
        XCTAssertEqual(DeviceColumns.nameDetail(mac), "MacBook Air · Mac")
        var pad = device("b", .iPadOS)
        pad.model = "iPad (10th generation)"
        XCTAssertEqual(DeviceColumns.nameDetail(pad), "iPad (10th generation)")
        pad.readings[.sharedIPad] = .value(FleetDevice.on)
        XCTAssertEqual(DeviceColumns.nameDetail(pad), "iPad (10th generation) · Shared iPad")
    }

    /// The screen says "High or critical risk"; the export's Reason cell keeps "High risk".
    func testHighRiskReasonIsRenamedOnScreenOnly() {
        let high = device("a", reasons: [.highRisk])
        XCTAssertEqual(DeviceColumns.text(.reason, of: high), "High or critical risk")
        XCTAssertEqual(DeviceColumns.text(.reason, of: high, export: true), "High risk")
    }

    func testTheRiskColumnIsTheLevelAndScore() {
        var rated = device("a")
        rated.riskLevel = .low
        rated.riskScore = 5
        let rows = lines(DeviceExport.csv(devices: [rated], query: DeviceQuery(), resolved: .none))
        XCTAssertTrue(rows[0].contains(",Risk,"), rows[0])
        XCTAssertTrue(rows[1].contains(",Low · 5,"), rows[1])
    }

    /// Department follows the shown columns when a listed device has one; a list with none
    /// writes no empty column.
    func testDepartmentIsWrittenWhenAListedDeviceHasOne() {
        var a = device("a")
        a.groups.department = "Finance"
        let b = device("b")
        let rows = lines(DeviceExport.csv(devices: [a, b], query: DeviceQuery(), resolved: .none))
        XCTAssertTrue(rows[0].contains(",Department,Collected"), rows[0])
        XCTAssertEqual(rows.filter { $0.contains(",Finance,") }.count, 1)
        let none = lines(DeviceExport.csv(devices: [b], query: DeviceQuery(), resolved: .none))
        XCTAssertFalse(none[0].contains("Department"))
    }

    // MARK: - Security Cloud risk column

    private func withRisk(_ key: String, _ state: LayerState, category: String? = nil)
        -> FleetDevice {
        var row = device(key)
        row.layers[.securityCloud] = state
        if let category { row.securityCloud = SecurityCloudFacts(riskCategory: category) }
        return row
    }

    /// The whole header line, so the column's place (after Last contact, before the facts and
    /// the collect date) is pinned.
    func testExportHeaderRowWithSecurityCloudIsPinnedInFull() {
        let rows = lines(DeviceExport.csv(
            devices: [withRisk("a", .record, category: " High "), withRisk("b", .noRecord)],
            query: DeviceQuery(), resolved: .none))
        XCTAssertEqual(rows[0], "Name,Serial,OS,Last contact,Security Cloud risk,Collected")
        XCTAssertEqual(rows[1].components(separatedBy: ",")[4], "High", "as Jamf wrote it, trimmed")
        XCTAssertEqual(rows[2].components(separatedBy: ",")[4], "no record")
    }

    /// Passes before the change as well: a workspace without Security Cloud keeps its export.
    func testExportHeaderRowWithoutSecurityCloudIsUnchanged() {
        let rows = lines(DeviceExport.csv(
            devices: [device("a"), device("b")], query: DeviceQuery(), resolved: .none))
        XCTAssertEqual(rows[0], "Name,Serial,OS,Last contact,Collected")
    }

    /// `L` is English under test, so the pseudo-language mark proves no cell or title went
    /// through the app's language.
    func testExportColumnIsEnglishWhateverTheLanguage() {
        let withheld = withRisk("w", .notCollected(.inventoryOlderThanSource(hours: 24)))
        let csv = Localization.$isPseudo.withValue(true) {
            DeviceExport.csv(
                devices: [withheld, withRisk("n", .noIdentifier)], query: DeviceQuery(),
                resolved: .none)
        }
        XCTAssertFalse(csv.contains("\u{27E6}"), csv)
        XCTAssertTrue(csv.contains("not matched: the inventory is more than 24 hours older"), csv)
        XCTAssertTrue(csv.contains("no identifier"), csv)
        let shown = Localization.$isPseudo.withValue(true) {
            DeviceColumns.title(.securityCloudRisk)
        }
        XCTAssertTrue(shown.contains("\u{27E6}"), "outside the export the title is the app's")
    }
}
