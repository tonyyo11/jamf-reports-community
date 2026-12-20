import XCTest
@testable import JamfReports

/// The Jamf Security Cloud part's model: what it says in each state, how it counts the risk
/// list, and when it may draw a matched-device figure or a link. The rows are built in place:
/// each case needs a few fields set, and the committed fixture is not shaped for them.
final class SecurityCloudPartTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_762_000_000)

    private func row(
        _ udid: String? = nil, _ category: String? = nil, os: String? = "macOS",
        status: String? = nil, connector: String? = nil, deployment: String? = nil
    ) -> SecurityRiskRow {
        SecurityRiskRow(
            externalId: udid, riskCategory: category, status: status,
            connectorState: connector, deploymentState: deployment, osType: os)
    }

    private func device(_ key: String, category: String?) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: .jamfProComputer, platform: .macOS, name: key, sourceID: key,
            collected: day)
        device.securityCloud = SecurityCloudFacts(riskCategory: category)
        device.layers[.securityCloud] = category == nil ? .noRecord : .record
        return device
    }

    private func make(
        read: SecurityRiskRead? = nil, correlation: SecurityCloudCorrelation? = nil,
        devices: [FleetDevice] = [], withheld: Int? = nil, skip: String? = nil,
        confirmed: Bool = true, matchable: Bool = true, opens: Bool = true,
        mobileUnreadable: Bool = false
    ) -> SecurityCloudPartModel {
        SecurityCloudPartModel.make(
            read: read, correlation: correlation, devices: devices, withheldHours: withheld,
            skipReason: skip, confirmed: confirmed, collected: day, matchable: matchable,
            opensDeviceList: opens, mobileUnreadable: mobileUnreadable)
    }

    private func rows(_ categories: [String?]) -> SecurityRiskRead {
        .rows(categories.enumerated().map { row("udid-\($0.offset)", $0.element) })
    }

    // MARK: - Categories

    func testCategoryOrderKnownKeysThenAlphabetical() {
        let model = make(read: rows([
            "MEDIUM", "zeta", "Secure", "HIGH", "alpha", "low", "SECURED", "high",
        ]))
        XCTAssertEqual(model.categories.map(\.key),
                       ["high", "medium", "low", "secured", "secure", "alpha", "zeta"])
        XCTAssertEqual(model.categories.map(\.rows), [2, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(model.categories.first?.label, "HIGH", "the first spelling seen labels it")
    }

    func testTheOrderIsOneFunctionOfKeys() {
        XCTAssertEqual(
            SecurityCloudPartModel.orderedKeys(["b", "secure", "low", "a", "high", "medium"]),
            ["high", "medium", "low", "secure", "a", "b"])
    }

    func testBlankCategoryCountsAsNoCategory() {
        let model = make(read: rows([nil, "", "   ", "HIGH"]))
        XCTAssertEqual(model.noCategory, 3)
        XCTAssertEqual(model.categories.map(\.key), ["high"])
    }

    func testMatchedDevicesPerCategoryFollowTheWinningRow() {
        // Two rows name one Mac (LOW older, HIGH newer): the device carries the winning row.
        let model = make(
            read: rows(["HIGH", "LOW", "LOW"]),
            devices: [device("a", category: "HIGH"), device("b", category: " low "),
                      device("c", category: nil), device("d", category: "HIGH")])
        let high = model.categories.first { $0.key == "high" }
        XCTAssertEqual(high?.rows, 1)
        XCTAssertEqual(high?.matchedDevices, 2, "devices outnumber rows only after the join")
        let low = model.categories.first { $0.key == "low" }
        XCTAssertEqual(low?.matchedDevices, 1)
        XCTAssertEqual(
            high?.query,
            DeviceQuery(predicates: [.field(.securityCloudRisk, "high")],
                        shown: ShownFigure(count: 2, figure: .other)))
    }

    func testACategoryWithNoMatchedDeviceDrawsZeroAndNoLink() {
        let model = make(read: rows(["HIGH", "LOW"]), devices: [device("a", category: "HIGH")])
        let low = model.categories.first { $0.key == "low" }
        XCTAssertEqual(low?.rows, 1)
        XCTAssertEqual(low?.matchedDevices, 0)
        XCTAssertNil(low?.query, "a link to an empty list says nothing")
    }

    // MARK: - States

    func testEmptyListIsEmptyNotNeverCollected() {
        XCTAssertEqual(make(read: .rows([])).state, .empty(collected: day))
    }

    func testMissingFileIsNeverCollected() {
        XCTAssertEqual(make(read: .notCollected(.neverCollected)).state, .neverCollected)
    }

    func testUnreadableCarriesItsReason() {
        let model = make(read: .notCollected(.unreadable("larger than the read limit")))
        XCTAssertEqual(model.state, .unreadable("larger than the read limit"))
        XCTAssertEqual(
            SecurityCloudPartModel.stateText(model.state),
            "The Security Cloud risk list could not be read: larger than the read limit.")
    }

    func testSkipReasonGivesSkippedAndConfirmWinsOverSkip() {
        let read = rows(["HIGH"])
        XCTAssertEqual(make(read: read, skip: "why").state, .skipped(reason: "why"))
        XCTAssertEqual(make(read: read, skip: "why", confirmed: false).state, .heldUntilConfirm)
        XCTAssertEqual(make(read: read, confirmed: false).state, .heldUntilConfirm)
    }

    func testNilReadIsLoadingNotNeverCollected() {
        XCTAssertEqual(make(read: nil).state, .loading)
        XCTAssertEqual(make(read: nil, skip: "why").state, .skipped(reason: "why"),
                       "a skip is known before the store loads")
    }

    func testStateTextWordsEachState() {
        typealias Model = SecurityCloudPartModel
        XCTAssertEqual(
            Model.stateText(.heldUntilConfirm),
            "Jamf Security Cloud is not collected until its profile is confirmed in Config Doctor.")
        XCTAssertEqual(Model.stateText(.neverCollected),
                       "No Jamf Security Cloud data yet. It arrives with the next collect.")
        XCTAssertEqual(
            Model.stateText(.skipped(reason: CollectSourcesPlan.collectSkipText)),
            "Turned off in collect_skip.")
        XCTAssertEqual(
            Model.stateText(.skipped(reason: "'a' is a Jamf Pro profile")),
            "'a' is a Jamf Pro profile", "a refusal is the plan's own sentence")
        XCTAssertTrue(Model.stateText(.empty(collected: day))
            .hasPrefix("Jamf Security Cloud returned no devices on "))
        XCTAssertEqual(Model.stateText(.empty(collected: nil)),
                       "Jamf Security Cloud returned no devices.")
        XCTAssertEqual(Model.stateText(.data), "")
    }

    func testThePlansCollectSkipSentenceIsTheOneTheTextRecognises() {
        XCTAssertEqual(CollectSourcesPlan.collectSkipText, "listed in jamf_cli.collect_skip")
    }

    // MARK: - Matching

    func testSchoolIsNotMatchableAndDrawsNoZeroDevices() {
        let model = make(read: rows(["HIGH", "LOW"]), matchable: false)
        XCTAssertEqual(model.match, .notMatchable)
        XCTAssertEqual(model.categories.map(\.rows), [1, 1])
        XCTAssertTrue(model.categories.allSatisfy { $0.matchedDevices == nil && $0.query == nil })
    }

    func testNoInventoryIsNotMatchable() {
        let model = make(read: rows(["HIGH"]), correlation: nil, devices: [], matchable: false)
        XCTAssertEqual(model.match, .notMatchable)
        XCTAssertNil(model.categories.first?.matchedDevices)
    }

    func testNoDeviceInTheInventoryGivesNoDeviceFigure() {
        let model = make(read: rows(["HIGH"]), devices: [])
        XCTAssertEqual(model.state, .data)
        XCTAssertNil(model.categories.first?.matchedDevices, "an absent inventory is not 0")
        XCTAssertNil(model.categories.first?.query)
    }

    func testDevicesWhoseSecurityCloudLayerIsNotCollectedGiveNoDeviceFigure() {
        var unread = device("a", category: nil)
        unread.layers[.securityCloud] = .notCollected(.neverCollected)
        let model = make(read: rows(["HIGH"]), devices: [unread])
        XCTAssertNil(model.categories.first?.matchedDevices)
    }

    func testAnIdentifiedDeviceWithNoRecordGivesAMeasuredZero() {
        let model = make(read: rows(["HIGH"]), devices: [device("a", category: nil)])
        XCTAssertEqual(model.categories.first?.matchedDevices, 0)
        XCTAssertNil(model.categories.first?.query, "nothing to open for 0 devices")
    }

    func testTheMatchCardReadsInTheSingularForOneRow() {
        XCTAssertEqual(
            SecurityCloudPartModel.matchLines(
                .share(MobileSummary.Share(met: 1, of: 1), otherPlatformRows: 0,
                       unrecognisedPlatformRows: 0)).first,
            "1 of 1 Security Cloud device matches a Jamf Pro device.")
        XCTAssertEqual(
            SecurityCloudPartModel.matchLines(
                .share(MobileSummary.Share(met: 1, of: 2), otherPlatformRows: 0,
                       unrecognisedPlatformRows: 0)).first,
            "1 of 2 Security Cloud devices match a Jamf Pro device.")
    }

    func testWithheldKeepsRowCountsAndDropsDevicesAndQueries() {
        let model = make(
            read: rows(["HIGH", "HIGH"]), devices: [device("a", category: "HIGH")], withheld: 168)
        XCTAssertEqual(model.state, .data)
        XCTAssertEqual(model.match, .withheld(hours: 168))
        XCTAssertEqual(model.categories.map(\.rows), [2])
        XCTAssertNil(model.categories.first?.matchedDevices)
        XCTAssertNil(model.categories.first?.query)
    }

    func testAnUnreadableMobileListGivesNoMatchFigureAndNoDeviceCounts() {
        let model = make(
            read: rows(["HIGH", "HIGH"]), devices: [device("a", category: "HIGH")],
            mobileUnreadable: true)
        XCTAssertEqual(model.state, .data)
        XCTAssertEqual(model.match, .mobileListUnreadable)
        XCTAssertEqual(model.categories.map(\.rows), [2])
        XCTAssertNil(model.categories.first?.matchedDevices)
        XCTAssertNil(model.categories.first?.query)
        XCTAssertEqual(
            SecurityCloudPartModel.matchLines(.mobileListUnreadable),
            ["No match figure: the mobile device snapshot could not be read."])
        let readable = make(read: rows(["HIGH"]), devices: [device("a", category: "HIGH")])
        XCTAssertEqual(readable.categories.first?.matchedDevices, 1, "set up: counts without it")
    }

    func testAnOlderInventoryReasonOutranksAnUnreadableMobileList() {
        let model = make(read: rows(["HIGH"]), withheld: 168, mobileUnreadable: true)
        XCTAssertEqual(model.match, .withheld(hours: 168))
    }

    func testOpensDeviceListFalseKeepsCountsAndDropsQueries() {
        let model = make(
            read: rows(["HIGH"]), devices: [device("a", category: "HIGH")], opens: false)
        XCTAssertEqual(model.categories.first?.matchedDevices, 1)
        XCTAssertNil(model.categories.first?.query)
    }

    func testTheMatchCardCarriesTheAppleShareAndTheCountsLeftOut() {
        let udid = "11111111-0000-4000-8000-000000000001"
        var record = DeviceInventoryRecord.empty(id: "1", source: "test")
        record.jamfID = "1"
        record.udid = udid
        let list = [row(udid, "HIGH"), row("android-1", "LOW", os: "ANDROID"), row("x", "LOW", os: nil)]
        let correlation = SecurityCloudCorrelation.build(rows: list, inventory: [record])
        let model = make(read: .rows(list), correlation: correlation)
        XCTAssertEqual(
            model.match, .share(correlation.appleShare, otherPlatformRows: 1,
                                unrecognisedPlatformRows: 1))
        XCTAssertEqual(correlation.appleShare, .init(met: 1, of: 1))
    }

    // MARK: - Other fields and over time

    func testOtherPlatformAndUnrecognisedOsTypeValuesAreRowsInOtherFields() {
        let list: [SecurityRiskRow] = [
            row("a", "HIGH", os: "macOS", status: "NOTIFIED", connector: "SYNCED_METADATA",
                deployment: "NONE"),
            row("b", "LOW", os: "ANDROID", status: "NOTIFIED"),
            row("c", "LOW", os: "ZEPHYR"), row("d", "LOW", os: "MAC_OS"), row("e", "LOW", os: nil),
        ]
        let fields = make(read: .rows(list)).otherFields
        func count(_ field: String, _ value: String) -> Int? {
            fields.first { $0.field == field && $0.value == value }?.rows
        }
        XCTAssertEqual(count("osType", "macOS"), 1)
        XCTAssertEqual(count("osType", "MAC_OS"), 1, "spellings are Jamf's, not merged")
        XCTAssertEqual(count("osType", "ANDROID"), 1)
        XCTAssertEqual(count("osType", "ZEPHYR"), 1)
        XCTAssertEqual(count("status", "NOTIFIED"), 2)
        XCTAssertEqual(count("connectorState", "SYNCED_METADATA"), 1)
        XCTAssertEqual(count("deploymentState", "NONE"), 1)
        XCTAssertEqual(fields.filter { $0.field == "osType" }.count, 4, "a blank value is no row")
        XCTAssertEqual(fields.map(\.field).first, "status", "the fields keep one order")
    }

    func testOverTimeEqualsRiskCountsOfTheSameRows() throws {
        let list = [row("a", "HIGH"), row("b", "high"), row("c", "MEDIUM"), row("d", "LOW")]
        let model = make(read: .rows(list))
        let counts = try XCTUnwrap(SecurityRiskRow.riskCounts(list))
        let overTime = try XCTUnwrap(model.overTime)
        XCTAssertEqual(overTime.high, counts["high"])
        XCTAssertEqual(overTime.medium, counts["medium"])
        XCTAssertEqual(overTime.date, day)
        XCTAssertEqual(model.categories.first { $0.key == "high" }?.rows, overTime.high)
    }

    func testAKeyAbsentFromACollectedListIsZeroOverTime() throws {
        let overTime = try XCTUnwrap(make(read: rows(["LOW"])).overTime)
        XCTAssertEqual(overTime.high, 0)
        XCTAssertEqual(overTime.medium, 0)
        XCTAssertNil(make(read: .rows([])).overTime, "no list, no line")
        XCTAssertNil(make(read: rows([nil, " "])).overTime, "no category on any row is absent")
    }

    func testOverTimeCarriesTheTrendsDestination() throws {
        XCTAssertEqual(try XCTUnwrap(make(read: rows(["HIGH"])).overTime).opens, .trends)
    }

    func testTheHeaderListsThePlatformsJamfNamesMostRowsFirst() {
        let list = [row("a", "HIGH", os: "iPadOS"), row("b", "LOW", os: "macOS"),
                    row("c", "LOW", os: "macOS"), row("d", "LOW", os: nil)]
        XCTAssertEqual(make(read: .rows(list)).coversLine, "Covers: macOS and iPadOS")
        XCTAssertNil(make(read: .rows([row("a", "HIGH", os: nil)])).coversLine)
        XCTAssertNil(make(read: .notCollected(.neverCollected)).coversLine)
    }

    func testRowAndDeviceFiguresReadSingularAndPlural() {
        typealias Model = SecurityCloudPartModel
        XCTAssertEqual(Model.rowsText(1, of: 1), "1 of 1 row")
        XCTAssertEqual(Model.rowsText(3, of: 40), "3 of 40 rows")
        XCTAssertEqual(Model.devicesText(1), "1 matched device")
        XCTAssertEqual(Model.devicesText(0), "0 matched devices")
        XCTAssertEqual(Model.noCategoryText(2), "No risk category: 2")
        XCTAssertEqual(make(read: rows(["HIGH", nil, "LOW"])).totalRows, 3)
    }

    func testTheMatchCardWordsEachMatch() {
        typealias Model = SecurityCloudPartModel
        XCTAssertEqual(Model.matchLines(.notMatchable), [])
        XCTAssertEqual(
            Model.matchLines(.withheld(hours: 168)),
            ["Not matched: the inventory is more than 168 hours older than this list."])
        let lines = Model.matchLines(
            .share(.init(met: 391, of: 400), otherPlatformRows: 1, unrecognisedPlatformRows: 2))
        XCTAssertEqual(lines.first, "391 of 400 Security Cloud devices match a Jamf Pro device.")
        XCTAssertTrue(lines.contains("1 other-platform row not counted"))
        XCTAssertTrue(lines.contains("2 rows with no OS type not counted"))
        XCTAssertTrue(lines.last?.hasPrefix("Config Doctor and Trends count every row") == true,
                      "the page says why its figure can differ")
        XCTAssertTrue(Model.matchLines(.share(nil, otherPlatformRows: 0, unrecognisedPlatformRows: 0))
            .first?.hasPrefix("No match figure yet") == true)
    }

    func testTheOverTimeLineNamesTheFiguresAndTheDay() throws {
        let line = try XCTUnwrap(make(read: rows(["HIGH", "HIGH", "MEDIUM"])).overTime)
        let text = SecurityCloudPartModel.overTimeText(line)
        XCTAssertTrue(text.hasPrefix("High: 2 · Medium: 1 on "), text)
        XCTAssertEqual(
            SecurityCloudPartModel.overTimeText(.init(high: 0, medium: 4, date: nil, opens: .trends)),
            "High: 0 · Medium: 4")
    }

    // MARK: - Demo mode

    func testDemoModeNeverCallsTheGateReader() {
        let gate = SecurityCloudPartModel.gate(demoMode: true) {
            XCTFail("the demo workspace has no pin and no jamf-cli to ask")
            return .init(confirmed: false, skipReason: "no")
        }
        XCTAssertEqual(gate, .init(confirmed: true, skipReason: nil))
    }

    func testOutsideDemoTheGateIsTheReaders() {
        let read = SecurityCloudPartModel.Gate(confirmed: false, skipReason: "held")
        XCTAssertEqual(SecurityCloudPartModel.gate(demoMode: false) { read }, read)
    }

    func testDemoInputsGiveStateData() {
        let model = make(read: .rows(DemoData.securityRiskRows), skip: nil, confirmed: true)
        XCTAssertEqual(model.state, .data)
        XCTAssertEqual(
            make(read: .rows(DemoData.securityRiskRows), confirmed: false).state, .heldUntilConfirm,
            "the demo workspace has no pin, so the view must pass confirmed: true")
        XCTAssertFalse(model.categories.isEmpty)
    }
}
