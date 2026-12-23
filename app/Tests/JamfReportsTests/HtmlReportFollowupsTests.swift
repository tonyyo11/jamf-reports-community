import XCTest
@testable import JamfReports

/// The HTML report follow-ups to #274, #275 and #276: the stale figure says how many of its
/// Macs lack the Jamf binary, Agent Health names the Macs missing each agent, and a Mobile
/// devices section exists. Every workspace and device is invented.
final class HtmlReportFollowupsTests: XCTestCase {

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

    private func computer(_ name: String, managed: Bool, checkIn: Double?) -> [String: Any] {
        let stamp: Any = checkIn.map { iso(daysAgo: $0) } ?? NSNull()
        return [
            "id": name,
            "general": ["name": name, "lastCheckIn": stamp, "reportDate": stamp,
                        "lastContact": NSNull(), "remoteManagement": ["managed": managed]],
            "hardware": ["serialNumber": "SER-\(name)"],
        ]
    }

    private func workspace(
        yaml: String = "",
        snapshots: [(kind: String, rows: [[String: Any]])] = [],
        staleCount: Int? = nil, countedRule: RecordedStaleRule? = nil
    ) throws -> HtmlReport {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for entry in snapshots {
            try GoldenFleetWorkspace.writeSnapshot(
                kind: entry.kind, dataDir: dataDir, at: GoldenFleetClock.anchorNoon(),
                rows: entry.rows)
        }
        if let staleCount {
            let summary = DailySummary(
                date: GoldenFleetClock.daySummaryString(GoldenFleetClock.anchorNoon()),
                totalDevices: 20, fileVaultPct: 95, compliancePct: 85, staleCount: staleCount,
                osCurrentPct: 60, crowdstrikePct: nil, patchPct: 70, source: "jamf-cli",
                provenance: nil, securityScore: 80, actionItemsP0: 1, complianceIsProxy: true,
                patchPctBasis: DailySummary.deviceWeightedPatchBasis, staleRule: countedRule)
            try GoldenFleetWorkspace.writeJSON(
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)),
                to: root.appendingPathComponent("snapshots/summaries/summary_\(summary.date).json"))
        }
        return HtmlReport(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
    }

    // MARK: - #274: the stale figure and the binary-missing Macs

    private var depFleet: [[String: Any]] {
        [computer("Healthy", managed: true, checkIn: 2),
         computer("StaleOnly", managed: true, checkIn: 60),
         computer("DEP - C02AAA", managed: false, checkIn: nil),
         computer("DEP - C02BBB", managed: false, checkIn: nil)]
    }

    func testTheStaleTileAndSentenceSayHowManyLackTheBinary() throws {
        // The summary still counts all three, by decision; the table lists two apart.
        let report = try workspace(snapshots: [("computers", depFleet)], staleCount: 3)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))

        let tile = report.buildAtAGlance(inputs).html
        XCTAssertTrue(tile.contains(
            "<div class=\"glance-sub\">includes 2 without the Jamf binary, listed apart</div>"),
            tile)
        XCTAssertEqual(tile.components(separatedBy: "listed apart").count - 1, 1,
                       "only the Stale tile carries the note")

        let stale = try XCTUnwrap(
            report.attentionItems(inputs, shown: [.interventionList]).first)
        XCTAssertEqual(
            stale.text,
            "3 Macs have not checked in for more than 30 days "
                + "(includes 2 without the Jamf binary, listed apart).")
        XCTAssertEqual(stale.anchor, "intervention-list")
    }

    /// The stale figure is the day's own count, measured under the rule the day recorded: the
    /// check-in alone when the configured basis needs a `computers` snapshot the run lacked. The
    /// sentence names that rule, not the configured one the figure did not use.
    func testTheStaleSentenceNamesTheRuleTheDayWasCountedUnder() throws {
        let both = "thresholds:\n  stale_basis: [check_in, inventory]\n"
        let counted = try workspace(
            yaml: both, staleCount: 2, countedRule: RecordedStaleRule(StaleRule(days: 30)))
        XCTAssertEqual(
            counted.attentionItems(counted.loadInputs(for: Set(SectionID.allCases)), shown: [])
                .first?.text,
            "2 Macs have not checked in for more than 30 days.")
        let unrecorded = try workspace(yaml: both, staleCount: 2)
        XCTAssertEqual(
            unrecorded.attentionItems(
                unrecorded.loadInputs(for: Set(SectionID.allCases)), shown: []).first?.text,
            "2 Macs have gone more than 30 days without a check-in or inventory update.",
            "a day that records no rule takes the configured one")
    }

    func testNothingIsAddedWithoutBinaryMissingMacsOrWithoutTheSnapshot() throws {
        let plain = [computer("Healthy", managed: true, checkIn: 2),
                     computer("StaleOnly", managed: true, checkIn: 60)]
        for snapshots in [[(kind: "computers", rows: plain)], []] {
            let report = try workspace(snapshots: snapshots, staleCount: 2)
            let inputs = report.loadInputs(for: Set(SectionID.allCases))
            XCTAssertFalse(report.buildAtAGlance(inputs).html.contains("glance-sub"))
            XCTAssertEqual(
                report.attentionItems(inputs, shown: []).first?.text,
                "2 Macs have not checked in for more than 30 days.")
        }
    }

    func testTheSentenceKeepsTheNoteOffACountTakenFromTheSnapshot() throws {
        // No daily summary: the stale count comes from the computers snapshot, which already
        // leaves the binary-missing Macs out, so the clause would be wrong.
        let report = try workspace(snapshots: [("computers", depFleet)])
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(
            report.attentionItems(inputs, shown: []).first?.text,
            "1 Mac has not checked in for more than 30 days.")
    }

    func testTheDevicesHeadlineUsesTheSameStaleFigureAsTheTileAndTheSentence() throws {
        let report = try workspace(snapshots: [("computers", depFleet)], staleCount: 3)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(
            report.groupSummary(.devices, shown: [], inputs: inputs),
            "3 Macs idle over 30 days (includes 2 without the Jamf binary, listed apart)")
    }

    /// A day with no stale count (the computers file it needs could not be read) and no computers
    /// to count from gives the Devices headline no idle figure: "0 Macs idle" would be a
    /// measurement nobody made, beside sections that say the file was not read.
    func testTheDevicesHeadlineHasNoIdleFigureWhenNothingMeasuredOne() throws {
        let report = try workspace()
        let folder = report.dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("null".utf8).write(to: folder.appendingPathComponent(
            "computers_\(GoldenFleetClock.stamp(GoldenFleetClock.anchorNoon())).json"))
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertNil(HtmlReport.staleFigure(inputs))
        XCTAssertFalse(
            report.groupSummary(.devices, shown: [], inputs: inputs).contains("idle over"))
        XCTAssertFalse(
            report.attentionItems(inputs, shown: []).contains { $0.text.contains("checked in") })
    }

    /// The Devices headline's days are the day's own: a count taken under 14 days is not
    /// "idle over 30 days" because the setting now says 30.
    func testTheDevicesHeadlineNamesTheDaysTheDayWasCountedUnder() throws {
        let report = try workspace(
            staleCount: 3, countedRule: RecordedStaleRule(StaleRule(days: 14)))
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(
            report.groupSummary(.devices, shown: [], inputs: inputs), "3 Macs idle over 14 days")
        let unrecorded = try workspace(staleCount: 3)
        XCTAssertEqual(
            unrecorded.groupSummary(
                .devices, shown: [],
                inputs: unrecorded.loadInputs(for: Set(SectionID.allCases))),
            "3 Macs idle over 30 days", "a day that records no rule takes the configured one")
    }

    /// The At a glance tile reads the newest day's stale count, so its label names the days the
    /// day counted under, not the configured ones.
    func testTheGlanceTileNamesTheDaysTheDayWasCountedUnder() throws {
        func tile(_ report: HtmlReport) -> String {
            report.buildAtAGlance(report.loadInputs(for: Set(SectionID.allCases))).html
        }
        let recorded = tile(try workspace(
            staleCount: 3, countedRule: RecordedStaleRule(StaleRule(days: 14))))
        XCTAssertTrue(recorded.contains("Stale Macs (&gt;14 days)"), recorded)
        XCTAssertFalse(recorded.contains("30 days"), recorded)
        XCTAssertTrue(
            tile(try workspace(staleCount: 3)).contains("Stale Macs (&gt;30 days)"),
            "a day that records no rule takes the configured one")
    }

    /// The appendix words the day's figures by the rule the day recorded and the lists by the
    /// rule the snapshots allow today, and says so only when the two differ.
    func testTheAppendixWordsTheStaleRuleTheDayWasCountedUnder() throws {
        let both = "thresholds:\n  stale_basis: [check_in, inventory]\n"
        let snapshots: [(kind: String, rows: [[String: Any]])] = [("computers", depFleet)]
        func appendix(_ report: HtmlReport) -> String {
            report.buildAuditAppendix(
                report.loadInputs(for: Set(SectionID.allCases)), omissions: [], glance: nil)
        }
        let other = try workspace(
            yaml: both, snapshots: snapshots, staleCount: 3,
            countedRule: RecordedStaleRule(StaleRule(days: 14)))
        let text = appendix(other)
        XCTAssertTrue(
            text.contains("A Mac with no check-in for more than 14 days"), text)
        XCTAssertTrue(
            text.contains("the lists count a Mac with no check-in or inventory update for more "
                + "than 30 days"), text)
        let same = try workspace(
            yaml: both, snapshots: snapshots, staleCount: 3,
            countedRule: RecordedStaleRule(StaleRule(
                days: 30, basis: [.checkIn, .inventory])))
        let sameText = appendix(same)
        XCTAssertTrue(sameText.contains(
            "A Mac with no check-in or inventory update for more than 30 days"), sameText)
        XCTAssertFalse(sameText.contains("its day recorded"), sameText)
    }

    func testThePatchShareIsComputedFromTheCountsNotTheRoundedText() throws {
        let report = try workspace()
        // 99 of 200 is 49.5%; the row's rounded text says 50%.
        let rounded: [String: Any] = ["on_latest": 99, "total": 200, "compliance_pct": "50%"]
        XCTAssertEqual(try XCTUnwrap(report.patchTitlePct(rounded)), 49.5, accuracy: 0.001)
        let strings: [String: Any] = ["on_latest": "249", "total": "500", "compliance_pct": "50%"]
        XCTAssertLessThan(try XCTUnwrap(report.patchTitlePct(strings)), 50)
        XCTAssertNil(report.patchTitlePct(["on_latest": 0, "total": 0, "compliance_pct": "0%"]),
                     "a title with no devices is not a share")
        XCTAssertEqual(try XCTUnwrap(report.patchTitlePct(["compliance_pct": "83%"])), 83)
        XCTAssertNil(report.patchTitlePct(["title": "Empty"]))
    }

    // MARK: - #276: the Macs missing each agent

    private let agentYAML = """
    security_agents:
      - name: "Falcon"
        column: "Falcon - Status"
        connected_value: "Running"
    """

    private func eaRows(_ rows: [[String: Any]]) throws -> [EAResultRow] {
        try XCTUnwrap(
            EAResultRow.decodeSnapshot(JSONSerialization.data(withJSONObject: rows)).rows)
    }

    private func tableCells(_ html: String) -> [[String]] {
        let body = html.components(separatedBy: "<tbody>").dropFirst()
        return body.flatMap { chunk -> [[String]] in
            chunk.components(separatedBy: "</tr>").compactMap { row in
                let cells = row.components(separatedBy: "<td>").dropFirst()
                    .map { $0.components(separatedBy: "</td>")[0] }
                return cells.isEmpty ? nil : cells
            }
        }
    }

    func testAgentHealthNamesTheMacsWithoutTheAgentAndSaysWhenItHasOnlyAName() throws {
        let rows = try eaRows([
            ["computer_id": "1", "serial": "SA", "computer_name": "A-ok",
             "ea_name": "Falcon - Status", "value": "Running"],
            ["computer_id": "2", "serial": "SB", "computer_name": "B-stopped",
             "ea_name": "Falcon - Status", "value": "Not Running"],
            ["computer_id": "3", "computer_name": "C-empty",
             "ea_name": "Falcon - Status", "value": ""],
            ["device": "D-name", "ea_name": "Falcon - Status", "value": "Stopped"],
            ["computer_id": "5", "serial": "SE", "computer_name": "E-other",
             "ea_name": "Other EA", "value": "x"],
        ])
        let report = try workspace(yaml: agentYAML)
        let html = report.buildAgentHealth(eaRows: rows, fleet: 5).html

        let table = html.components(separatedBy: "Value seen")[1]
        XCTAssertEqual(tableCells(table), [
            ["B-stopped", "SB", "Falcon", "Not Running"],
            ["C-empty", "ID 3", "Falcon", "no value"],
            ["D-name", "name only", "Falcon", "Stopped"],
            ["E-other", "SE", "Falcon", "no value"],
        ])
        XCTAssertTrue(html.contains("4 Macs without a connected agent"), html)
        XCTAssertTrue(html.contains("marked name only carries no serial or ID"), html)
        XCTAssertFalse(table.contains("A-ok"))
    }

    /// "Not Running" holds the connected value "Running" but reads as off: the table uses
    /// `SecurityAgentCheck`, the comparison the coverage counts use, not a substring test.
    func testTheTableAndTheCoverageCountsAgreeOnWhoIsConnected() throws {
        let falcon = SecurityAgentConfig(
            name: "Falcon", column: "Falcon - Status", connectedValue: "Running")
        let rows = try eaRows((1...6).map { index in
            ["computer_id": "\(index)", "serial": "S\(index)", "computer_name": "Mac-\(index)",
             "ea_name": "Falcon - Status",
             "value": ["Running", "Not Running", "running", "", "Stopped", "RUNNING"][index - 1]]
        })
        let coverage = try XCTUnwrap(
            SecurityAgentCoverage.compute(rows: rows, agents: [falcon]).first)
        let missing = SecurityAgentCoverage.missing(rows: rows, agents: [falcon])

        XCTAssertEqual(coverage.installed, 3)
        XCTAssertEqual(missing.count, 6 - coverage.installed)
        XCTAssertEqual(missing.map(\.device), ["Mac-2", "Mac-4", "Mac-5"])
    }

    func testTheAgentTableIsCappedAndSaysHowManyMoreAreInTheWorkbook() throws {
        let rows = try eaRows((1...120).map { index in
            ["computer_id": "\(index)", "serial": "S\(index)", "computer_name": "Mac-\(index)",
             "ea_name": "Falcon - Status", "value": "Stopped"]
        })
        let html = try workspace(yaml: agentYAML).buildAgentHealth(eaRows: rows, fleet: 120).html

        XCTAssertTrue(html.contains("Show 100 of 120"), html)
        XCTAssertTrue(html.contains("20 more rows are in the workbook"), html)
        XCTAssertEqual(tableCells(html).filter { $0.count == 4 }.count, 100,
                       "the first 10 show and the rest sit behind Show all, up to the cap")
    }

    func testAnAgentNoMacReportsAddsNoRows() throws {
        let rows = try eaRows([
            ["computer_id": "1", "serial": "S1", "computer_name": "Mac-1",
             "ea_name": "Other EA", "value": "x"],
        ])
        let report = try workspace(yaml: agentYAML)
        XCTAssertEqual(report.buildAgentHealth(eaRows: rows, fleet: 1).isShown, false)
    }

    // MARK: - #275: the Mobile devices section

    private func mobile(
        _ id: String, identifier: String, model: String, os: String, managed: Bool,
        supervised: Bool, passcode: Bool? = nil, lock: Bool? = nil, jailbroken: Bool? = nil
    ) -> [String: Any] {
        var security: [String: Any] = [:]
        if let passcode { security["passcodeCompliant"] = passcode }
        if let lock { security["activationLockEnabled"] = lock }
        if let jailbroken { security["jailBreakDetected"] = jailbroken }
        return [
            "mobileDeviceId": id, "deviceType": "iOS",
            "hardware": ["model": model, "modelIdentifier": identifier,
                         "serialNumber": "MSER\(id)"],
            "general": ["displayName": "Secret-Name-\(id)", "osVersion": os,
                        "managed": managed, "supervised": supervised],
            "security": security,
        ]
    }

    private var mobileFleet: [[String: Any]] {
        [mobile("1", identifier: "iPad13,1", model: "iPad Air", os: "17.4", managed: true,
                supervised: true, passcode: true, jailbroken: false),
         mobile("2", identifier: "iPad14,3", model: "iPad Pro", os: "17.4", managed: true,
                supervised: false, passcode: false, jailbroken: true),
         mobile("3", identifier: "iPhone16,1", model: "iPhone 15", os: "18.0", managed: true,
                supervised: true, passcode: true),
         mobile("4", identifier: "AppleTV5,3", model: "Apple TV 4K", os: "18.0", managed: false,
                supervised: false)]
    }

    private func mobileSection(_ report: HtmlReport) -> HtmlBlock {
        report.buildMobileFleet(report.loadInputs(for: [.mobileFleet]).mobile)
    }

    func testTheMobileSectionCountsFormFactorsPostureAndVersionsWithoutADeviceTable() throws {
        let report = try workspace(snapshots: [(MobileFleetService.deviceKind, mobileFleet)])
        let block = mobileSection(report)
        let html = block.html

        XCTAssertTrue(block.isShown)
        XCTAssertTrue(html.contains("Mobile devices (4)"), html)
        func card(_ name: String) -> String? {
            html.components(separatedBy: "<div class=\"count-card\">").dropFirst().first {
                $0.contains("<div class=\"count-label\">\(name)</div>")
            }
        }
        XCTAssertTrue(card("iPad")?.contains("<div class=\"count-value\">2</div>") == true)
        XCTAssertTrue(card("iPhone")?.contains("<div class=\"count-value\">1</div>") == true)
        XCTAssertTrue(card("Apple TV")?.contains("<div class=\"count-value\">1</div>") == true)
        XCTAssertTrue(card("Managed")?.contains(">3<") == true)
        XCTAssertTrue(card("Managed")?.contains("of 4") == true)
        XCTAssertTrue(card("Supervised")?.contains(">2<") == true)
        XCTAssertTrue(card("Passcode compliant")?.contains(">2<") == true)
        XCTAssertTrue(card("Passcode compliant")?.contains("of 3 reporting") == true)
        // No device carries the Activation Lock field: unknown, never 0.
        let lock = try XCTUnwrap(card("Activation Lock on"))
        XCTAssertTrue(lock.contains(">Unknown<"), lock)
        XCTAssertFalse(lock.contains(">0<"), lock)
        // #275: the jailbreak status the Mobile Devices screen shows is in the report too.
        let jailbreak = try XCTUnwrap(card("Jailbreak detected"))
        XCTAssertTrue(jailbreak.contains(">1<"), jailbreak)
        XCTAssertTrue(jailbreak.contains("of 2 reporting"), jailbreak)

        XCTAssertEqual(html.components(separatedBy: "cohort-bar-row\"").count - 1, 3,
                       "one CSS bar per platform and version; the iPhone and Apple TV on 18.0 apart")
        for label in ["iPadOS 17.4", "iOS 18.0", "tvOS 18.0"] {
            XCTAssertTrue(html.contains(">\(label)<"), label)
        }
        XCTAssertFalse(html.contains("<table"), "no per-device table")
        XCTAssertFalse(html.contains("Secret-Name") || html.contains("MSER"))
    }

    func testASingleMobileDeviceHasNoRedundantTotalTile() throws {
        let report = try workspace(snapshots: [(MobileFleetService.deviceKind, Array(mobileFleet.prefix(1)))])
        let html = mobileSection(report).html
        XCTAssertTrue(html.contains("Mobile devices (1)"), html)
        XCTAssertFalse(html.contains("<div class=\"count-label\">Mobile devices</div>"), html)
    }

    func testAnUnresolvedAppIsListedAsUnknownNotByItsId() throws {
        let failures: [[String: Any]] = [
            ["device_type": "Computer", "devices": 1, "errors": 2, "id": "21",
             "name": "Test App A", "top_error": "x"],
            ["device_type": "Computer", "devices": 1, "errors": 1, "id": "-5",
             "name": "-5", "top_error": "y"],
        ]
        let report = try workspace(snapshots: [("app-status", [[
            "summary": ["days": 30, "total_errors": 3, "unique_apps": 2, "unique_devices": 1],
            "failures": failures, "device_failures": [], "device_pending": [],
        ]])])
        let html = report.buildAppStatusSection(
            report.loadInputs(for: [.appTable]).appStatus).html
        XCTAssertTrue(html.contains("Unknown app (ID -5)"), html)
        XCTAssertTrue(html.contains("Apps failing to install (2)"), html)
        XCTAssertFalse(html.contains(">-5<"), html)
    }

    func testAListOnlySnapshotCountsDevicesAndSaysWhatItLacks() throws {
        let list: [[String: Any]] = [
            ["id": "1", "name": "n1", "model": "iPad Air", "type": "iPad"],
            ["id": "2", "name": "n2", "model": "iPhone 15", "type": "iPhone"],
        ]
        let report = try workspace(snapshots: [(MobileFleetService.deviceKind, list)])
        let html = mobileSection(report).html

        XCTAssertTrue(html.contains("Mobile devices (2)"), html)
        XCTAssertTrue(html.contains("Only the device list was collected"), html)
        XCTAssertFalse(html.contains("<div class=\"count-label\">Managed</div>"))
        XCTAssertFalse(html.contains("cohort-bar-row"))
    }

    func testTheLegacyInventoryKindStillFillsTheSection() throws {
        let report = try workspace(
            snapshots: [(MobileFleetService.legacyInventoryKind, mobileFleet)])
        XCTAssertTrue(mobileSection(report).html.contains("Mobile devices (4)"))
    }

    func testNoMobileSnapshotIsListedAsNotIncluded() throws {
        let report = try workspace()
        let block = mobileSection(report)
        XCTAssertEqual(block.omission, "No mobile device data collected")

        let html = report.buildTemplatedHTML(
            outputURL: URL(fileURLWithPath: "/tmp/unused.html"), profileName: "p",
            sections: [.mobileFleet, .auditAppendix]).html
        XCTAssertTrue(html.contains("Mobile devices — No mobile device data collected"), html)
        XCTAssertFalse(html.contains("id=\"grp-mobile\""))
    }

    func testARecordedFailureCauseIsNamedInTheReason() throws {
        let report = try workspace()
        let state = StateFileStore(
            directory: report.dataDir.appendingPathComponent("state", isDirectory: true))
        state.record(
            .failed(exitCode: 5), report: MobileFleetService.deviceKind, at: Date(),
            cause: FailureCause(
                kind: .missingPermission, names: ["Inventory: Devices (Read)"], hint: nil,
                exitCode: 5))

        XCTAssertEqual(
            mobileSection(report).omission,
            "No mobile device data collected: the last attempt failed "
                + "(missing permission: Inventory: Devices (Read))")
    }

    func testAVisionProGetsItsOwnCardAndHeadlinePart() throws {
        var vision = mobile("9", identifier: "RealityDevice14,1", model: "Apple Vision Pro",
                            os: "26.1", managed: true, supervised: true)
        vision["deviceType"] = "visionOS"
        let fleet = [mobile("1", identifier: "iPad13,1", model: "iPad Air", os: "17.4",
                            managed: true, supervised: true), vision]
        let report = try workspace(snapshots: [(MobileFleetService.deviceKind, fleet)])
        let html = mobileSection(report).html
        XCTAssertTrue(html.contains("<div class=\"count-label\">Vision Pro</div>"), html)
        let snapshot = try XCTUnwrap(report.loadInputs(for: [.mobileFleet]).mobile)
        XCTAssertEqual(report.mobileHeadline(snapshot), ["2 devices", "1 iPad", "1 Vision Pro"])
    }

    func testAnEmptySnapshotIsNotCalledUncollected() throws {
        let report = try workspace(snapshots: [(MobileFleetService.deviceKind, [])])
        XCTAssertEqual(
            mobileSection(report).omission, "the mobile device snapshot lists no devices")
    }

    func testTheSectionRendersInItsOwnGroupAndTheDataSourceIsListed() throws {
        let report = try workspace(snapshots: [(MobileFleetService.deviceKind, mobileFleet)])
        let html = report.buildTemplatedHTML(
            outputURL: URL(fileURLWithPath: "/tmp/unused.html"), profileName: "p",
            sections: [.mobileFleet, .auditAppendix]).html

        XCTAssertTrue(html.contains("id=\"grp-mobile\""), html)
        XCTAssertTrue(html.contains("4 devices · 2 iPad · 1 iPhone · 1 Apple TV"), html)
        XCTAssertTrue(html.contains("Mobile devices (mobile-devices-list)"), html)
    }

    func testEachNewlyListedTemplateRendersMobileDevicesAndListsAnAbsentOneAsNotIncluded() throws {
        let withMobile = try workspace(snapshots: [(MobileFleetService.deviceKind, mobileFleet)])
        let macOnly = try workspace()
        for template in [
            ExecutiveTemplate(), OperationalTemplate(), ComplianceTemplate(),
            SecurityPostureTemplate(),
        ] as [any ReportTemplate] {
            let url = URL(fileURLWithPath: "/tmp/unused.html")
            let shown = withMobile.buildTemplatedHTML(
                outputURL: url, profileName: "p", sections: template.htmlSections).html
            XCTAssertTrue(shown.contains("id=\"grp-mobile\""), template.identifier)
            XCTAssertTrue(shown.contains("4 devices"), template.identifier)

            // Same listing as every other section with nothing to show (Protect, patch
            // titles...): one line in the appendix, no group.
            let absent = macOnly.buildTemplatedHTML(
                outputURL: url, profileName: "p", sections: template.htmlSections).html
            XCTAssertFalse(absent.contains("id=\"grp-mobile\""), template.identifier)
            XCTAssertTrue(
                absent.contains("Mobile devices — No mobile device data collected"),
                template.identifier)
        }
    }

    /// The five shipped templates with an HTML report list the section, so a fleet of iPads
    /// and iPhones with no Macs gets its devices whichever template it picks; School has no
    /// HTML report, and a Custom selection follows its sheets.
    func testEveryHTMLTemplateListsTheSection() {
        let withMobile = TemplateResolver.allTemplates.filter {
            $0.htmlSections.contains(.mobileFleet)
        }.map(\.identifier)
        XCTAssertEqual(
            Set(withMobile),
            ["full-instance", "asset", "executive", "operational", "compliance",
             "security-posture"])
        for template in TemplateResolver.allTemplates
        where template.identifier != "school"
            && (template.includedSheets.contains(.mobileFleetSummary)
                || template.includedSheets.contains(.mobileInventory)) {
            XCTAssertTrue(template.htmlSections.contains(.mobileFleet), template.identifier)
        }
        XCTAssertTrue(CustomTemplate(includedSheets: [.mobileSupervisionStatus])
            .htmlSections.contains(.mobileFleet))
        XCTAssertFalse(CustomTemplate(includedSheets: [.patchCompliance])
            .htmlSections.contains(.mobileFleet))
    }
}
