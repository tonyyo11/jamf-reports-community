import XCTest
@testable import JamfReports

/// A Mac enrolled through Automated Device Enrollment that never received the Jamf binary
/// (#274): unmanaged and never checked in. It is its own state, not stale and not a contact
/// gap. Every Mac is invented; ages keep an hour clear of a day boundary.
final class BinaryMissingTests: XCTestCase {

    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private func iso(daysAgo days: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400 - 3_600))
    }

    /// A `computers` element. `managed` nil leaves the field out; `checkIn` nil is JSON null.
    private func computer(
        _ name: String, managed: Bool?, checkIn: Double?, contact: Double? = nil
    ) -> [String: Any] {
        var general: [String: Any] = [
            "name": name,
            "lastCheckIn": checkIn.map { iso(daysAgo: $0) } ?? NSNull(),
            "reportDate": checkIn.map { iso(daysAgo: $0) } ?? NSNull(),
            "lastContact": contact.map { iso(daysAgo: $0) } ?? NSNull(),
        ]
        if let managed { general["remoteManagement"] = ["managed": managed] }
        return ["id": name, "general": general, "hardware": ["serialNumber": "SER-\(name)"]]
    }

    /// A `computers` element Jamf never got an inventory for: `reportDate` and the OS version
    /// are present and null (shape of a real snapshot; values invented).
    private func uninventoried(_ name: String, managed: Bool?) -> [String: Any] {
        var item = computer(name, managed: managed, checkIn: nil)
        item["operatingSystem"] = ["version": NSNull(), "name": NSNull()]
        return item
    }

    private func record(_ item: [String: Any]) -> DeviceInventoryRecord {
        DeviceInventoryService.recordFromComputer(item, source: "computers")
    }

    private let rule = StaleRule(days: 30)

    // MARK: - The rule

    /// `settled` returns an unmanaged text from either source, else the first text that is not
    /// blank; a first text no flag parses from ("Unknown") is kept over a parseable second.
    func testSettledTakesAnUnmanagedTextFromEitherSourceElseTheFirstNotBlank() {
        let cases: [(String, String, String)] = [
            ("true", "false", "false"), ("false", "true", "false"),
            ("Managed", "Unmanaged", "Unmanaged"), ("pending", "false", "false"),
            ("", "true", "true"), ("  ", "true", "true"), ("true", "", "true"),
            ("Unknown", "true", "Unknown"), ("", "", ""),
        ]
        for (first, second, expected) in cases {
            XCTAssertEqual(BinaryMissing.settled(first, second), expected, "\(first)|\(second)")
        }
    }

    func testTheRuleNeedsUnmanagedAndNeverCheckedIn() {
        XCTAssertTrue(BinaryMissing.isMissing(managedState: "Unmanaged", neverCheckedIn: true))
        XCTAssertTrue(BinaryMissing.isMissing(managedState: "false", neverCheckedIn: true))
        XCTAssertFalse(BinaryMissing.isMissing(managedState: "Managed", neverCheckedIn: true))
        XCTAssertFalse(BinaryMissing.isMissing(managedState: "Unmanaged", neverCheckedIn: false))
        XCTAssertFalse(BinaryMissing.isMissing(managedState: "", neverCheckedIn: true),
                       "an unknown managed state is not unmanaged")
        XCTAssertFalse(BinaryMissing.isMissing(managedState: "Pending", neverCheckedIn: true))
    }

    func testAManagedMacWithNoInventoryAndNoCheckInIsMissingTheBinary() {
        XCTAssertTrue(BinaryMissing.isMissing(
            managedState: "Managed", neverCheckedIn: true, neverInventoried: true))
        XCTAssertFalse(BinaryMissing.isMissing(
            managedState: "Managed", neverCheckedIn: false, neverInventoried: true))
        XCTAssertFalse(BinaryMissing.isMissing(managedState: "Managed", neverCheckedIn: true))

        let managed = uninventoried("M", managed: true)
        XCTAssertTrue(BinaryMissing.isMissing(computer: managed))
        XCTAssertTrue(record(managed).isBinaryMissing)
        XCTAssertTrue(BinaryMissing.isMissing(computer: uninventoried("U", managed: nil)),
                      "never inventoried counts whatever the managed state says")

        var inventoried = computer("I", managed: true, checkIn: nil)
        inventoried["general"] = (inventoried["general"] as? [String: Any] ?? [:])
            .merging(["reportDate": iso(daysAgo: 3)]) { $1 }
        inventoried["operatingSystem"] = ["version": "26.1"]
        XCTAssertFalse(BinaryMissing.isMissing(computer: inventoried))
        XCTAssertFalse(record(inventoried).isBinaryMissing)

        XCTAssertFalse(BinaryMissing.isMissing(computer: computer("K", managed: nil, checkIn: nil)),
                       "keys missing and managed unknown: no evidence")
        XCTAssertFalse(record(computer("K", managed: nil, checkIn: nil)).isBinaryMissing)
        XCTAssertTrue(BinaryMissing.isMissing(computer: uninventoried("X", managed: false)))
    }

    func testAManagedNeverInventoriedMacIsListedApartAndTheSummaryStaleFigureStands() throws {
        let fleet = fleet + [uninventoried("Managed-DEP", managed: true)]
        let html = try report(computers: fleet)
            .buildInterventionList(computersInventory: fleet, now: Date()).html
        XCTAssertEqual(try tableRows(html).first { $0[0] == "Managed-DEP" }?[5],
                       "Jamf binary missing")
        let inputs = try report(computers: fleet).loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.binaryMissingCount, 3)
        XCTAssertEqual(inputs.staleMacCount, 1, "the stale figure the report shows is unchanged")
    }

    func testARecordFollowsTheRuleAndNeverTheName() {
        let missing = record(computer("DEP - C02ABC", managed: false, checkIn: nil))
        XCTAssertTrue(missing.isBinaryMissing)
        XCTAssertEqual(missing.managedState, "Unmanaged")

        let renamed = record(computer("Reception iMac", managed: false, checkIn: nil))
        XCTAssertTrue(renamed.isBinaryMissing, "a renamed record is found by its data")
        let namedLikeIt = record(computer("DEP - C02XYZ", managed: true, checkIn: 2))
        XCTAssertFalse(namedLikeIt.isBinaryMissing, "the name alone proves nothing")

        XCTAssertFalse(record(computer("A", managed: true, checkIn: nil)).isBinaryMissing)
        XCTAssertFalse(record(computer("B", managed: false, checkIn: 90)).isBinaryMissing)
        XCTAssertFalse(record(computer("C", managed: nil, checkIn: nil)).isBinaryMissing)
    }

    func testARecordFromASourceThatDoesNotDateEveryMacIsNeverFlagged() {
        var csvLike = DeviceInventoryRecord.empty(id: "x", source: "export.csv")
        csvLike.managedState = "Unmanaged"
        XCTAssertFalse(csvLike.carriesDates)
        XCTAssertFalse(csvLike.isBinaryMissing, "a blank check-in there proves nothing")
        csvLike.carriesDates = true
        XCTAssertTrue(csvLike.isBinaryMissing)
    }

    // MARK: - Stale and contact gap

    func testAMacWithoutTheBinaryIsNotStaleButAnUnmanagedMacThatCheckedInStillCan() {
        XCTAssertFalse(record(computer("A", managed: false, checkIn: nil)).isStale(rule, now: Date()))
        XCTAssertTrue(record(computer("B", managed: true, checkIn: nil)).isStale(rule, now: Date()),
                      "managed and never checked in: still stale as before")
        XCTAssertTrue(record(computer("C", managed: false, checkIn: 90)).isStale(rule, now: Date()))
        XCTAssertFalse(record(computer("D", managed: false, checkIn: 90)).isBinaryMissing)
    }

    func testAMacWithoutTheBinaryShowsNoContactGapEvenWhenMDMReachesIt() {
        let reached = record(computer("A", managed: false, checkIn: nil, contact: 1))
        XCTAssertTrue(reached.isBinaryMissing, "Last Contact does not make it checked in")
        XCTAssertNil(reached.contactGap(rule: rule, gapDays: 14, now: Date()))
        let silent = record(computer("B", managed: true, checkIn: nil, contact: 1))
        XCTAssertEqual(silent.contactGap(rule: rule, gapDays: 14, now: Date()), .binarySilent)
    }

    func testTheDevicesStaleCountAndTheBinaryMissingCountDoNotOverlap() {
        let devices = [
            record(computer("Missing1", managed: false, checkIn: nil)),
            record(computer("Missing2", managed: false, checkIn: nil, contact: 1)),
            record(computer("Stale", managed: true, checkIn: 60)),
            record(computer("Fine", managed: true, checkIn: 2)),
        ]
        var snapshot = DeviceInventorySnapshot.empty
        snapshot.devices = devices
        XCTAssertEqual(snapshot.devices.filter { $0.isStale(rule, now: Date()) }.count, 1)
        XCTAssertEqual(snapshot.binaryMissingCount, 2)
        XCTAssertTrue(snapshot.contactGaps(staleDays: 30, now: Date()).isEmpty)
        XCTAssertEqual(snapshot.totalDevices, 4, "the Mac is still in the inventory")
    }

    // MARK: - Judged on the merged Mac

    private func complianceRow(
        _ name: String, managed: Bool?, daysSinceContact: Int? = nil
    ) -> [String: Any] {
        var row: [String: Any] = ["name": name, "serial": "SER-\(name)"]
        if let managed { row["managed"] = managed }
        if let daysSinceContact { row["days_since_contact"] = String(daysSinceContact) }
        return row
    }

    private func merged(
        _ computers: [String: Any], _ compliance: [String: Any]
    ) -> [DeviceInventoryRecord] {
        DeviceInventoryService.records(
            computerRows: [computers], complianceRows: [compliance], snapshotDate: Date()).records
    }

    /// One rule on the Devices list, Outreach, the HTML report and the workbook, judged on the
    /// merged Mac (the HTML and workbook halves are in `ManagementReadersMergedTests` and
    /// `ContactGapReportsTests`): never checked in, and either source calls it unmanaged. A row
    /// with no managed flag of its own that only `device-compliance` calls unmanaged is that Mac;
    /// this half pins what the Devices list and Outreach already did, and passes without the
    /// change.
    func testAFlagLessRowOnlyComplianceCallsUnmanagedIsBinaryMissingOnDevicesAndOutreach() {
        let bare = computer("Bare", managed: nil, checkIn: nil)
        XCTAssertFalse(record(bare).isBinaryMissing, "set up: the row alone has no evidence")
        let records = merged(bare, complianceRow("Bare", managed: false))
        XCTAssertEqual(records.map(\.isBinaryMissing), [true], "the Devices list's predicate")
        let outreach = StaleDeviceService.snapshot(
            from: records, staleDays: 30, dataCollectedDate: Date())
        XCTAssertEqual(outreach.binaryMissingCount, 1)
        XCTAssertEqual(outreach.totalDevices, 0, "it is not also in the tiers")
    }

    /// Unmanaged by either source makes the Mac binary missing, whichever source or row came
    /// first; a check-in either source carries clears it. The record's managed text is not part
    /// of this (`testTheRecordKeepsTheComputersManagedTextWhileEitherSourceJudgesIt`).
    func testSourcesThatDisagreeOnManagedStateJudgeTheMacBinaryMissingInEitherOrder() {
        let managed = computer("Both", managed: true, checkIn: nil)
        let records = merged(managed, complianceRow("Both", managed: false))
        XCTAssertEqual(records.map(\.isBinaryMissing), [true])
        XCTAssertEqual(
            StaleDeviceService.snapshot(
                from: records, staleDays: 30, dataCollectedDate: Date()).binaryMissingCount,
            1, "Outreach counts the merged Mac")

        let fromComputers = record(managed)
        let fromCompliance = DeviceInventoryService.recordFromCompliance(
            complianceRow("Both", managed: false), source: "device-compliance",
            staleThresholdDays: 30, now: Date())
        var first = fromComputers
        first.merge(fromCompliance)
        var second = fromCompliance
        second.merge(fromComputers)
        XCTAssertEqual([first.isBinaryMissing, second.isBinaryMissing], [true, true])

        let dated = merged(managed, complianceRow("Both", managed: false, daysSinceContact: 2))
        XCTAssertEqual(dated.map(\.isBinaryMissing), [false], "a merged check-in clears it")
        let agree = merged(managed, complianceRow("Both", managed: true))
        XCTAssertEqual(agree.map(\.isBinaryMissing), [false], "managed by both is not it")
    }

    /// The Managed column, the scope's flag and `MembershipByKeysTests` read the record's managed
    /// text, which is the `computers` row's, first row winning, as the unmanaged-exclusion design
    /// (Decision 5) has it. Only the binary-missing judgement takes the other source's
    /// "unmanaged", in both directions.
    func testTheRecordKeepsTheComputersManagedTextWhileEitherSourceJudgesIt() {
        let managedHere = merged(
            computer("A", managed: true, checkIn: nil), complianceRow("A", managed: false))
        XCTAssertEqual(managedHere.map(\.managedState), ["Managed"])
        XCTAssertEqual(managedHere.map(\.isBinaryMissing), [true])
        let unmanagedHere = merged(
            computer("B", managed: false, checkIn: nil), complianceRow("B", managed: true))
        XCTAssertEqual(unmanagedHere.map(\.managedState), ["Unmanaged"])
        XCTAssertEqual(unmanagedHere.map(\.isBinaryMissing), [true])
    }

    /// A source that said unmanaged is not forgotten by a later merge, or by merging a record
    /// that carries it into one that did not hear it, whatever either record's own text reads.
    func testTheUnmanagedFactSurvivesFurtherMergesAndRecordsThatCarryIt() {
        let computers = record(computer("C", managed: true, checkIn: nil))
        func compliance(_ managed: Bool) -> DeviceInventoryRecord {
            DeviceInventoryService.recordFromCompliance(
                complianceRow("C", managed: managed), source: "device-compliance",
                staleThresholdDays: 30, now: Date())
        }
        var folded = computers
        folded.merge(compliance(false))
        folded.merge(compliance(true))
        XCTAssertEqual(folded.managedState, "Managed")
        XCTAssertTrue(folded.isBinaryMissing, "a later managed source does not undo it")

        var heard = record(computer("C", managed: true, checkIn: nil))
        heard.merge(compliance(false))
        var fresh = record(computer("C", managed: true, checkIn: nil))
        fresh.merge(heard)
        XCTAssertEqual(fresh.managedState, "Managed")
        XCTAssertTrue(fresh.isBinaryMissing, "a record that carries it passes it on")

        var untouched = record(computer("C", managed: true, checkIn: nil))
        untouched.merge(compliance(true))
        XCTAssertFalse(untouched.isBinaryMissing, "managed by both is still not it")
    }

    func testOutreachTiersLeaveTheMacOutAndCountItApart() {
        let devices = [
            record(computer("Missing", managed: false, checkIn: nil)),
            record(computer("Stale", managed: true, checkIn: 60)),
            record(computer("Fine", managed: true, checkIn: 2)),
        ]
        let snapshot = StaleDeviceService.snapshot(from: devices, staleDays: 30)
        XCTAssertEqual(snapshot.totalDevices, 2)
        XCTAssertEqual(snapshot.binaryMissingCount, 1)
        XCTAssertEqual(snapshot.tierCounts[.dormant], 0, "it was dormant (never) before #274")
        XCTAssertEqual(snapshot.tierCounts[.offline], 1)
        XCTAssertEqual(snapshot.tierCounts[.recent], 1)
        let all = snapshot.devicesByTier.values.flatMap { $0 }.map(\.name)
        XCTAssertFalse(all.contains("Missing"))
    }

    func testTheScopeLeavesUnmanagedMacsOutOfTheTiersAndNeverTheBinaryMissingCount() {
        let devices = [
            record(computer("Missing", managed: false, checkIn: nil)),
            record(computer("OffStale", managed: false, checkIn: 60)),
            record(computer("OffFine", managed: false, checkIn: 2)),
            record(computer("Stale", managed: true, checkIn: 60)),
            record(computer("Fine", managed: true, checkIn: 2)),
            record(computer("Unknown", managed: nil, checkIn: 2)),
        ]
        let whole = StaleDeviceService.snapshot(from: devices, staleDays: 30)
        let kept = StaleDeviceService.snapshot(
            from: devices, staleDays: 30, scope: FleetScope(excludesUnmanaged: true))
        XCTAssertEqual(whole.binaryMissingCount, 1)
        XCTAssertEqual(kept.binaryMissingCount, whole.binaryMissingCount,
                       "the finding counts every Mac, left out or not")
        XCTAssertEqual(whole.totalDevices, 5)
        XCTAssertEqual(kept.totalDevices, 3, "the unknown Mac is kept")
        XCTAssertEqual(kept.macsLeftOut, 2, "the Mac with no binary is not counted twice")
        XCTAssertEqual(whole.macsLeftOut, 0)
        XCTAssertEqual(kept.tierCounts[.offline], 1)
        XCTAssertEqual(kept.tierCounts[.recent], 2)
        XCTAssertEqual(whole.tierCounts[.offline], 2)
    }

    func testOnlyBinaryMissingMacsStillGiveAnOutreachSnapshotThatNamesThem() {
        let snapshot = StaleDeviceService.snapshot(
            from: [record(computer("Missing", managed: false, checkIn: nil))],
            staleDays: 30, dataCollectedDate: Date())
        XCTAssertEqual(snapshot.totalDevices, 0)
        XCTAssertEqual(snapshot.binaryMissingCount, 1)
    }

    // MARK: - HTML report

    private func report(computers: [[String: Any]]) throws -> HtmlReport {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: GoldenFleetClock.anchorNoon(),
            rows: computers)
        return HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
    }

    private func tableRows(_ html: String) throws -> [[String]] {
        let body = try XCTUnwrap(html.components(separatedBy: "<tbody>").dropFirst().first)
        return body.components(separatedBy: "</tr>").compactMap { row in
            let cells = row.components(separatedBy: "<td>").dropFirst()
                .map { $0.components(separatedBy: "</td>")[0] }
            return cells.isEmpty ? nil : cells
        }
    }

    private var fleet: [[String: Any]] {
        [computer("Healthy", managed: true, checkIn: 2, contact: 1),
         computer("StaleOnly", managed: true, checkIn: 60),
         computer("DEP - C02AAA", managed: false, checkIn: nil),
         computer("Renamed", managed: false, checkIn: nil, contact: 1)]
    }

    func testTheInterventionListGivesTheMacsItsOwnReasonAndKeepsThemOutOfStale() throws {
        let report = try report(computers: fleet)
        let html = report.buildInterventionList(computersInventory: fleet, now: Date()).html
        let rows = try tableRows(html)

        XCTAssertEqual(rows.map { $0[0] }, ["DEP - C02AAA", "Renamed", "StaleOnly"],
                       "the binary-missing Macs first, so the row cap never hides them")
        let byName = Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0) })
        XCTAssertEqual(byName["StaleOnly"]?[5], "—")
        XCTAssertEqual(byName["DEP - C02AAA"]?[5], "Jamf binary missing")
        XCTAssertEqual(byName["DEP - C02AAA"]?[3], "never")
        XCTAssertEqual(byName["Renamed"]?[5], "Jamf binary missing",
                       "Last Contact does not turn it into a contact gap")
        XCTAssertTrue(html.contains("Macs to follow up (3)"), html)
        XCTAssertTrue(
            html.contains("1 with no check-in for more than 30 days, "
                + "2 enrolled without the Jamf binary."), html)
        XCTAssertTrue(html.contains("own summaries and may still include them"), html)
        XCTAssertFalse(html.contains("A Mac that is both"), "no gap, no gap sentence")
    }

    func testTheSentenceTheHeadlineAndTheTableCountTheSameMacs() throws {
        let report = try report(computers: fleet)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))

        XCTAssertEqual(inputs.staleMacCount, 1)
        XCTAssertEqual(inputs.binaryMissingCount, 2)
        XCTAssertTrue(inputs.contactGapCounts.isEmpty)
        XCTAssertEqual(
            report.groupSummary(.devices, shown: [], inputs: inputs),
            "1 Mac idle over 30 days · 2 without the Jamf binary")

        let items = report.attentionItems(inputs, shown: [.interventionList])
        let line = try XCTUnwrap(items.first { $0.text.contains("Jamf binary") })
        XCTAssertTrue(line.text.hasPrefix("2 Macs enrolled but never received the Jamf binary"),
                      line.text)
        XCTAssertTrue(line.text.contains("sudo profiles renew -type enrollment"), line.text)
        XCTAssertEqual(line.anchor, "intervention-list")
        let stale = try XCTUnwrap(items.first { $0.text.contains("not checked in") })
        XCTAssertTrue(stale.text.hasPrefix("1 Mac has"), stale.text)
    }

    func testNoSentenceWhenNoMacIsMissingTheBinary() throws {
        let healthy = [computer("Healthy", managed: true, checkIn: 2, contact: 1)]
        let report = try report(computers: healthy)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.binaryMissingCount, 0)
        XCTAssertFalse(report.attentionItems(inputs, shown: []).contains {
            $0.text.contains("Jamf binary")
        })
    }

    func testTheSingularSentence() {
        XCTAssertTrue(BinaryMissing.attentionSentence(count: 1).hasPrefix(
            "1 Mac enrolled but never received the Jamf binary: never checked in, and not managed"))
    }
}
