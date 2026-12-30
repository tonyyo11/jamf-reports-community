import Foundation
import XCTest
@testable import JamfReports

/// One Mac total, its source and its whole-fleet count, chosen in one place (unmanaged-exclusion
/// design, Decision 4): the summary, the workbook, the HTML report and the screens read the
/// same aggregate, label the same base, divide an agent's installed count by the same whole
/// fleet, and recount the `security` rows only when they are what the aggregate came from.
final class UnmanagedMacTotalTests: XCTestCase {

    private var fixture: FleetScopeWorkspace!
    private static let on = FleetScopeWorkspace.on

    private static let agentsYAML = FleetScopeWorkspace.configText + """
        security_agents:
          - name: Falcon
            column: Falcon State
            connected_value: connected
        """

    /// The same, scored by the agent factor alone, so the score is the agent share.
    private static let agentScoreYAML = agentsYAML + """

        security_policy:
          score_factors:
            - factor: agent
              agent: Falcon
              weight: 100
        """

    override func setUpWithError() throws {
        fixture = try FleetScopeWorkspace(profile: "mac-total", test: self)
        try fixture.install()
    }

    /// The fixture's `security` rows with `total_devices` set, and `devices` in place of its
    /// per-Mac rows when given.
    private func setSecurityTotal(_ total: Int, devices: [[String: Any]]? = nil) throws {
        var rows = try fixture.fixtureRows("security")
        var data = try XCTUnwrap(rows[0]["data"] as? [String: Any])
        data["total_devices"] = total
        rows[0]["data"] = data
        if let devices {
            rows = rows.filter { $0["section"] as? String != "device" } + devices
        }
        try fixture.write("security", rows: rows)
    }

    private func setOverview(managed: Int, unmanaged: Int) throws {
        var rows = try fixture.fixtureRows("overview")
        for index in rows.indices {
            switch rows[index]["resource"] as? String {
            case "Managed Computers": rows[index]["value"] = String(managed)
            case "Unmanaged Computers": rows[index]["value"] = String(unmanaged)
            default: break
            }
        }
        try fixture.write("overview", rows: rows)
    }

    private func writeInventory(_ count: Int) throws {
        try fixture.write("inventory-summary", rows: [["os_version": "26.1", "count": count]])
    }

    /// `reporting` Macs report Falcon connected.
    private func writeAgents(reporting: Int) throws {
        try fixture.write("ea-results", rows: (1...reporting).map {
            GoldenFleetWorkspace.eaRow(
                device: String(format: "Fleet-Mac-%02d", $0), ea: "Falcon State",
                value: "connected")
        })
    }

    private func overview(managed: String, unmanaged: String) -> [Any] {
        [["section": "Fleet", "resource": "Managed Computers", "value": managed],
         ["section": "Fleet", "resource": "Unmanaged Computers", "value": unmanaged]]
    }

    // MARK: 2: the aggregate and its source

    func testASecurityTotalOfZeroIsNotTheBaseWhenTheInventoryCountsTheMacs() throws {
        try setSecurityTotal(0)
        try writeInventory(30)
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        let scope = try XCTUnwrap(day.fleetScope)
        XCTAssertEqual(day.totalDevices, 26, "30 from the inventory less the 4 left out")
        XCTAssertEqual(scope.macsBase, "inventory-summary", "the total came from the inventory")
        XCTAssertTrue(
            scope.securityWholeFleet,
            "the security rows are not what the aggregate counted: they stay whole fleet")
    }

    func testTheWorkbookAndTheReportChooseTheSameAggregateAndBaseAsTheSummary() throws {
        try setSecurityTotal(0)
        try writeInventory(30)
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        let workbook = try XCTUnwrap(fixture.dashboard().scopeRun)
        let (report, inputs) = try fixture.inputs()
        let html = try XCTUnwrap(report.makeScopeRun(inputs))
        for (name, run) in [("workbook", workbook), ("report", html)] {
            XCTAssertEqual(run.aggregate, 30, name)
            XCTAssertEqual(run.base, "inventory-summary", name)
            XCTAssertEqual(run.keptMacs, day.totalDevices, name)
            XCTAssertEqual(run.recorded?.macsBase, day.fleetScope?.macsBase, name)
        }
    }

    /// A total above the accepted range is not the report's aggregate, as in the workbook.
    func testASecurityTotalOutOfRangeIsNotTheReportsAggregate() throws {
        try writeInventory(30)
        let (report, loaded) = try fixture.inputs()
        var inputs = loaded
        inputs.security = try rowsWithATotalOutOfRangeFirst()
        XCTAssertEqual(report.makeScopeRun(inputs)?.aggregate, 30)
    }

    func testAReportWithASecurityTotalOutOfRangeLoads() throws {
        try writeInventory(30)
        try fixture.write("security", rows: rowsWithATotalOutOfRangeFirst())
        XCTAssertNotNil(try fixture.inputs().1.p0)
    }

    private func rowsWithATotalOutOfRangeFirst() throws -> [[String: Any]] {
        let rows = try fixture.fixtureRows("security")
        var first = rows[0]
        var data = try XCTUnwrap(first["data"] as? [String: Any])
        data["total_devices"] = 4_000_000_000_000_000_000
        first["data"] = data
        return [first] + rows
    }

    /// No reader pairs a total with a base by hand again: the raw init stays for tests, and the
    /// engine's own file is the one place that builds a run from its parts. The raw init has one
    /// label, `pairedByHand:`, so a call with a call in its `keys:` argument, a `.init(` or a
    /// typealias cannot slip past a pattern that tries to read the whole argument list. The
    /// engine's file must hold the label exactly once (its call), so a label renamed in the
    /// source and not here fails this test instead of leaving the scan matching nothing.
    func testNoReaderBuildsARunFromAnAggregateAndABaseOfItsOwn() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let pattern = try NSRegularExpression(pattern: #"\bpairedByHand\s*:"#)
        let owner = "ReportEngine+FleetScope.swift"
        var offenders: [String] = []
        var ownerCalls = 0
        for case let file as URL in try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil)) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            let hits = pattern.numberOfMatches(
                in: text, range: NSRange(text.startIndex..., in: text))
            if file.lastPathComponent == owner { ownerCalls = hits } else if hits > 0 {
                offenders.append(file.lastPathComponent)
            }
        }
        XCTAssertEqual(ownerCalls, 1, "the engine's one call, or the label was renamed")
        XCTAssertEqual(offenders, [])
    }

    /// The scope reads the newest `computers` and `device-compliance` snapshot across both
    /// spellings, as the management readers do: a newer empty list is the answer, so no Mac of an
    /// older file is counted.
    func testTheScopeKeysReadTheNewestSnapshotOfEitherSpellingEvenWhenItIsEmpty() throws {
        let before = SummaryScopeRun.screen(
            scope: Self.on, dataDir: fixture.dataDir, securityTotal: 30)?.keys
        XCTAssertGreaterThan(before?.macCount ?? 0, 0, "set up: the older files list Macs")
        let later = FleetScopeWorkspace.day.addingTimeInterval(86_400)
        try fixture.write("computers-list", rows: [], day: later)
        try fixture.write("device_compliance", rows: [], day: later)
        let after = try XCTUnwrap(
            SummaryScopeRun.screen(
                scope: Self.on, dataDir: fixture.dataDir, securityTotal: 30)?.keys,
            "the keys are built, from the empty lists, not left out")
        XCTAssertEqual(after.macCount, 0, "the empty newest lists are the answer")
    }

    /// The HTML report reads the same pick: its keys come from the newest list of either
    /// spelling, an empty one included, as the screens' do.
    func testTheReportsScopeKeysReadTheNewestSnapshotOfEitherSpellingEvenWhenItIsEmpty() throws {
        let (older, olderInputs) = try fixture.inputs()
        let before = try XCTUnwrap(older.makeScopeRun(olderInputs)?.keys)
        XCTAssertGreaterThan(before.macCount, 0, "set up: the older files list Macs")
        let later = FleetScopeWorkspace.day.addingTimeInterval(86_400)
        try fixture.write("computers-list", rows: [], day: later)
        try fixture.write("device_compliance", rows: [], day: later)
        let (report, inputs) = try fixture.inputs()
        let after = try XCTUnwrap(
            report.makeScopeRun(inputs)?.keys,
            "the keys are built, from the empty lists, not left out")
        XCTAssertEqual(after.macCount, 0, "the empty newest lists are the answer")
    }

    func testTheSummaryAndTheScreenChooseOneAggregateAndBase() throws {
        try setSecurityTotal(0)
        try writeInventory(30)
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        let screen = SummaryScopeRun.screen(
            scope: Self.on, dataDir: fixture.dataDir, securityTotal: 0)
        XCTAssertEqual(day.fleetScope?.macsBase, "inventory-summary")
        XCTAssertEqual(screen?.aggregate, 30)
        XCTAssertEqual(screen?.base, "inventory-summary")
        XCTAssertEqual(screen?.keptMacs, 26)
        XCTAssertEqual(screen?.keptMacs, day.totalDevices)
    }

    func testAPositiveSecurityTotalStaysTheBaseWhateverTheInventorySays() throws {
        try writeInventory(40)
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(day.totalDevices, 26)
        XCTAssertEqual(day.fleetScope?.macsBase, "security")
        let screen = SummaryScopeRun.screen(
            scope: Self.on, dataDir: fixture.dataDir, securityTotal: 30)
        XCTAssertEqual(screen?.aggregate, 30)
        XCTAssertEqual(screen?.base, "security")
    }

    func testASecurityTotalOfZeroWithNoInventoryCountsNoMacs() throws {
        try setSecurityTotal(0)
        let screen = SummaryScopeRun.screen(
            scope: Self.on, dataDir: fixture.dataDir, securityTotal: 0)
        XCTAssertEqual(screen?.aggregate, 0)
        XCTAssertEqual(screen?.macsScoped, false, "nothing to count the Macs over")
    }

    func testTheSecurityRowsAreRecountedOnlyWhenTheSecurityTotalWasTheBase() throws {
        try setSecurityTotal(0)
        try writeInventory(30)
        let screen = try XCTUnwrap(SummaryScopeRun.screen(
            scope: Self.on, dataDir: fixture.dataDir, securityTotal: 0))
        let items = try JSONDecoder().decode(
            [SecurityReportItem].self,
            from: JSONSerialization.data(withJSONObject: fixture.fixtureRows("security")
                .enumerated().map { index, row in
                    var row = row
                    if index == 0 {
                        var data = row["data"] as? [String: Any] ?? [:]
                        data["total_devices"] = 0
                        row["data"] = data
                    }
                    return row
                }))
        let basis = ReportEngine.securityBasis(
            items: items, run: screen, hardware: [:], policy: .default)
        XCTAssertEqual(basis?.recounted, false, "the aggregate came from the inventory")
    }

    // MARK: 8: the whole fleet from the overview

    func testAManagedOnlyAggregateTakesTheWholeFleetFromTheOverviewNotTheVisibleRows() {
        // A site-limited login reads 4 of the 40 unmanaged Macs the overview counts.
        let totals = FleetScope.keptMacTotal(
            aggregate: 26, macsLeftOut: 4, overview: overview(managed: "26", unmanaged: "40"))
        XCTAssertEqual(totals.kept, 26)
        XCTAssertEqual(totals.wholeFleet, 66, "managed plus unmanaged, not plus the rows seen")
        XCTAssertTrue(totals.aggregateAlreadyExcluded)
    }

    func testAgentCoverageDividesByTheOverviewsWholeFleetWhenTheAggregateIsManagedOnly() throws {
        try setSecurityTotal(26)
        try setOverview(managed: 26, unmanaged: 40)
        try writeAgents(reporting: 3)
        let day = try fixture.writeSummary(config: Self.agentsYAML)
        XCTAssertEqual(day.fleetScope?.macsBase, "security:managed-only")
        XCTAssertEqual(day.securityAgentCoverage?["Falcon"], 4.5, "3 of the 66 Macs")
    }

    // MARK: The whole-fleet count the marker stores

    /// The day's own whole-fleet Mac count is stored beside `macsLeftOut`, which on a managed-only
    /// day holds only the rows this login reads (4 here) while the overview counts 40.
    func testAManagedOnlyDayStoresTheOverviewsWholeFleetInItsMarker() throws {
        try setSecurityTotal(26)
        try setOverview(managed: 26, unmanaged: 40)
        let scope = try XCTUnwrap(try fixture.writeSummary(config: Self.agentsYAML).fleetScope)
        XCTAssertEqual(scope.macsBase, "security:managed-only")
        XCTAssertEqual(scope.macsLeftOut, 4)
        XCTAssertEqual(scope.macsWholeFleet, 66, "managed plus unmanaged, as the agent share uses")
    }

    func testADayWhoseAggregateCountedEveryMacStoresTheAggregate() throws {
        let day = try fixture.writeSummary(config: Self.agentsYAML)
        XCTAssertEqual(day.totalDevices, 26, "30 Macs less the 4 left out")
        let scope = try XCTUnwrap(day.fleetScope)
        XCTAssertEqual(scope.macsBase, "security")
        XCTAssertEqual(scope.macsWholeFleet, 30)
    }

    /// With Macs left out and no readable overview the base is unknown and the Macs are not
    /// scoped: the marker names no Mac key, so there is nothing to store, and never a 0.
    func testADayThatCouldNotScopeTheMacsStoresNoWholeFleet() throws {
        try FileManager.default.removeItem(
            at: fixture.dataDir.appendingPathComponent("overview", isDirectory: true))
        let scope = try XCTUnwrap(try fixture.writeSummary(config: Self.agentsYAML).fleetScope)
        XCTAssertNil(scope.macsKey)
        XCTAssertNil(scope.macsWholeFleet)
    }

    func testADayWithTheSwitchOffWritesNoMarkerAtAll() throws {
        let day = try fixture.writeSummary(config: "devices:\n  exclude_unmanaged: false\n")
        XCTAssertNil(day.fleetScope)
    }

    private func decoded(_ json: String) throws -> RecordedFleetScope {
        try JSONDecoder().decode(RecordedFleetScope.self, from: Data(json.utf8))
    }

    /// An older app's day has no such key: it decodes, and the count stays nil, never 0.
    func testADayWrittenBeforeTheFieldDecodesWithNoWholeFleet() throws {
        let old = try decoded(
            #"{"key":"unmanaged-out","macsKey":"unmanaged-out","macsBase":"security","#
            + #""macsLeftOut":4,"securityWholeFleet":false}"#)
        XCTAssertEqual(old.macsLeftOut, 4)
        XCTAssertNil(old.macsWholeFleet)
        let new = try decoded(#"{"macsKey":"unmanaged-out","macsLeftOut":4,"macsWholeFleet":66}"#)
        XCTAssertEqual(new.macsWholeFleet, 66)
        XCTAssertNil(try decoded(#"{"macsWholeFleet":-3}"#).macsWholeFleet, "a damaged count")
        XCTAssertNil(try decoded(#"{"macsWholeFleet":"many"}"#).macsWholeFleet)
    }

    func testTheCountIsWrittenOnlyWhenTheRunHasOne() throws {
        func keys(_ scope: RecordedFleetScope) throws -> [String] {
            let data = try JSONEncoder().encode(scope)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                .keys.sorted()
        }
        let without = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut)
        XCTAssertFalse(try keys(without).contains("macsWholeFleet"))
        var with = without
        with.macsWholeFleet = 66
        XCTAssertTrue(try keys(with).contains("macsWholeFleet"))
        let encoded = try JSONEncoder().encode(with)
        XCTAssertEqual(try JSONDecoder().decode(RecordedFleetScope.self, from: encoded), with)
        XCTAssertEqual(with.counts, [66], "the summary's range check reads it")
    }

    /// The off-by-a-few: a managed-only day's whole fleet was rebuilt from today's overview, so
    /// a Mac enrolled or unenrolled since moved a past day's agent share. The stored count does
    /// not move.
    func testAStoredWholeFleetIsTheDaysOwnWhateverTheOverviewSaysNow() throws {
        try setSecurityTotal(26)
        try setOverview(managed: 26, unmanaged: 40)
        let day = try fixture.writeSummary(config: Self.agentsYAML)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: day, overviewUnmanaged: 40), 66)
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: day, overviewUnmanaged: 43), 66,
            "three Macs unenrolled since: the day's figure is unchanged")
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: day), 66, "no overview now")
    }

    /// `day` with its marker edited: the marker it has, the field under test aside.
    private func day(
        _ day: DailySummary, editing edit: (inout RecordedFleetScope) -> Void
    ) throws -> DailySummary {
        var marker = try XCTUnwrap(day.fleetScope)
        edit(&marker)
        return DailySummary(
            date: day.date, totalDevices: day.totalDevices, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            fleetScope: marker)
    }

    /// `day` as an older app wrote it, or with `whole` stored.
    private func day(_ day: DailySummary, whole: Int?) throws -> DailySummary {
        try self.day(day) { $0.macsWholeFleet = whole }
    }

    /// The same day with its stored count removed is an older day: the fallback it always had.
    func testADayWithoutTheStoredCountKeepsTheFallback() throws {
        try setSecurityTotal(26)
        try setOverview(managed: 26, unmanaged: 40)
        let old = try day(fixture.writeSummary(config: Self.agentsYAML), whole: nil)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: old, overviewUnmanaged: 43), 69)
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: old), 30, "the rows this login reads")
    }

    func testADayWhoseAggregateCountedEveryMacReadsTheSameWithOrWithoutTheCount() throws {
        let written = try fixture.writeSummary(config: Self.agentsYAML)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: written), 30)
        let old = try day(written, whole: nil)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: old), 30)
    }

    func testAStoredCountBelowTheKeptMacsIsNotUsed() throws {
        let damaged = try day(fixture.writeSummary(config: Self.agentsYAML), whole: 3)
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: damaged), 30, "26 kept, 4 left out")
    }

    /// A day whose aggregate counted every Mac holds exactly the kept Macs plus the ones left
    /// out (26 and 4 here), which is what the writer stored. A count that differs, above or below
    /// the sum, is damaged: 27 passed the old floor of the kept Macs and read 27 where 30 is right.
    func testAStoredCountThatIsNotKeptPlusLeftOutIsNotUsedOnADayThatCountedEveryMac() throws {
        let written = try fixture.writeSummary(config: Self.agentsYAML)
        XCTAssertEqual(written.totalDevices, 26)
        XCTAssertEqual(written.fleetScope?.macsLeftOut, 4)
        for stored in [27, 29, 30, 31, 33, 1_000_000_000] {
            XCTAssertEqual(
                OverviewLiveDataLoader.wholeFleetMacs(of: try day(written, whole: stored)), 30,
                "stored \(stored)")
        }
    }

    /// A scoped day whose left-out count cannot be read has no whole fleet to divide by: the
    /// kept Macs alone would be a smaller figure that reads as a number. 0, as with no summary.
    func testAScopedDayWhoseLeftOutCountCannotBeReadHasNoWholeFleet() throws {
        let written = try fixture.writeSummary(config: Self.agentsYAML)
        let damaged = try day(written) { $0.macsLeftOut = nil }
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: damaged), 0)
        try setSecurityTotal(26)
        try setOverview(managed: 26, unmanaged: 40)
        let managedOnly = try day(fixture.writeSummary(config: Self.agentsYAML)) {
            $0.macsLeftOut = nil
        }
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: managedOnly), 66, "the day's own count")
        let noCount = try day(managedOnly, whole: nil)
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: noCount, overviewUnmanaged: 40), 66,
            "no stored count, the overview's own unmanaged count")
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: noCount), 0)
    }

    func testADayWithTheSwitchOffReadsItsTotal() throws {
        let day = try fixture.writeSummary(config: "devices:\n  exclude_unmanaged: false\n")
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: day, overviewUnmanaged: 9), 30)
    }

    // MARK: 28: one agent denominator

    func testTheScoreAndTheStandaloneAgentShareDivideByTheSameWholeFleet() throws {
        try setSecurityTotal(26)
        try setOverview(managed: 26, unmanaged: 40)
        try writeAgents(reporting: 3)
        let day = try fixture.writeSummary(config: Self.agentScoreYAML)
        let standalone = try XCTUnwrap(day.securityAgentCoverage?["Falcon"])
        XCTAssertEqual(standalone, 4.5)
        XCTAssertEqual(day.securityScore, standalone, "the agent factor is the only factor")
    }

    func testTheScoreAndTheStandaloneAgentShareAgreeWhenTheAggregateIsWholeFleet() throws {
        try writeAgents(reporting: 3)
        let day = try fixture.writeSummary(config: Self.agentScoreYAML)
        XCTAssertEqual(day.securityAgentCoverage?["Falcon"], 10, "3 of the 30 Macs")
        XCTAssertEqual(day.securityScore, 10)
    }

    /// The workbook's Security Score row and the Security Posture screen read the same agent
    /// share as summary.json: 3 of the 66 Macs, not 3 of the 26 the managed-only aggregate counts.
    @MainActor
    func testTheWorkbookAndThePostureScreenScoreTheAgentOverTheSameWholeFleet() throws {
        try setSecurityTotal(26)
        try setOverview(managed: 26, unmanaged: 40)
        try writeAgents(reporting: 3)
        try Self.agentScoreYAML.write(
            to: fixture.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let day = try fixture.writeSummary(config: Self.agentScoreYAML)
        XCTAssertEqual(day.securityScore, 4.5, "set up: 3 of the 66 Macs")

        let workbook = Workbook()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(Self.agentScoreYAML),
            dataDir: fixture.dataDir, workbook: workbook, now: FleetScopeWorkspace.day)
        let name = "Executive Summary"
        try XCTUnwrap(dash.sheetPlan.first { $0.name == name }?.write)()
        let rows = try XCTUnwrap(workbook.worksheets.first { $0.name == name }?.csvText())
            .split(separator: "\n").map { $0.split(separator: ",").map(String.init) }
        let sheetScore = rows.first { $0.first == "Security Score" }?.dropFirst().first
        XCTAssertTrue(sheetScore?.hasPrefix("4.5 / 100") == true, "the workbook: \(sheetScore ?? "none")")

        let posture = SecurityPostureService.load(profile: fixture.profile, scope: Self.on)
        let screen = SecurityScoreCalculator.score(
            factors: posture.scoreFactors, measures: posture.scoreMeasures)
        XCTAssertEqual(screen.value, 4.5, "the screen")
        let measure = try XCTUnwrap(posture.scoreMeasures.values.first { $0.evaluated == 66 })
        XCTAssertEqual(measure.passing, 3)
    }

    func testTheAgentFactorDividesByTheWholeFleetMacsItIsGiven() throws {
        let fleet = SecurityFleetCounts.build(
            totalDevices: 26, onCounts: [:], devices: [], hardware: [:], policy: .default)
        let factor = SecurityScoreFactor(.agent, weight: 100, target: "Falcon")
        let config = try ConfigLoader.loadFromString(Self.agentsYAML)
        let rows = try JSONDecoder().decode([EAResultRow].self, from: Data("""
            [{"computer_id": "1", "computer_name": "m1", "ea_name": "Falcon State", "value": "connected"},
             {"computer_id": "2", "computer_name": "m2", "ea_name": "Falcon State", "value": "connected"},
             {"computer_id": "3", "computer_name": "m3", "ea_name": "Falcon State", "value": "connected"}]
            """.utf8))
        var sources = SecurityScoreInputs.Sources()
        sources.eaRows = rows
        func measure(_ macs: Int?) -> SecurityScoreMeasure? {
            SecurityScoreInputs.measures(
                for: [factor], fleet: fleet, wholeFleet: fleet, wholeFleetMacs: macs,
                sources: sources, config: config, now: FleetScopeWorkspace.day)[factor.key]
        }
        XCTAssertEqual(measure(66)?.evaluated, 66)
        XCTAssertEqual(measure(66)?.passing, 3)
        XCTAssertEqual(measure(nil)?.evaluated, 26, "no count given: the fleet's own total")
        XCTAssertEqual(measure(0)?.evaluated, 26, "a zero count is no count")
    }

    // MARK: 29: a recount needs rows for every kept Mac

    private func securityDevice(named index: Int) throws -> [String: Any] {
        let name = String(format: "Fleet-Mac-%02d", index)
        return try XCTUnwrap(fixture.fixtureRows("security").first { $0["name"] as? String == name })
    }

    func testAManagedOnlyAggregateWithOnlyAnUnmanagedMacsRowIsNotRecounted() throws {
        try setSecurityTotal(26, devices: [securityDevice(named: 1)])
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(day.fleetScope?.macsBase, "security:managed-only")
        XCTAssertEqual(day.fleetScope?.securityWholeFleet, true, "no row to count the kept Macs on")
    }

    func testAManagedOnlyAggregateWithAPartialListOfKeptMacsIsNotRecounted() throws {
        try setSecurityTotal(26, devices: (5...14).map { try securityDevice(named: $0) })
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(day.fleetScope?.securityWholeFleet, true, "10 rows for 26 kept Macs")
    }

    func testRepeatedRowsOfOneMacDoNotMakeAListComplete() throws {
        let one = try securityDevice(named: 5)
        try setSecurityTotal(26, devices: Array(repeating: one, count: 30))
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(day.fleetScope?.securityWholeFleet, true, "one Mac, thirty rows")
    }

    func testAManagedOnlyAggregateWithEveryKeptMacsRowIsRecounted() throws {
        try setSecurityTotal(26)
        let day = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(day.fleetScope?.macsBase, "security:managed-only")
        XCTAssertEqual(day.fleetScope?.securityWholeFleet, false)
    }

    // MARK: A security row the join cannot place

    /// The `security` rows the workspace holds now, with the fixture's serial fixes applied.
    private func installedSecurityRows() throws -> [[String: Any]] {
        let folder = fixture.dataDir.appendingPathComponent("security", isDirectory: true)
        let file = try XCTUnwrap(FileManager.newestJSONFile(in: folder))
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
    }

    /// The installed rows with `total_devices` raised to cover `extra` per-Mac rows added.
    private func writeSecurity(adding extra: [[String: Any]]) throws {
        var rows = try installedSecurityRows()
        var data = try XCTUnwrap(rows[0]["data"] as? [String: Any])
        data["total_devices"] = (data["total_devices"] as? Int ?? 0) + Set(
            extra.compactMap { UnmanagedKeys.key($0["serial"] as? String) }).count
        rows[0]["data"] = data
        try fixture.write("security", rows: rows + extra)
    }

    private func orphan(_ serial: String) throws -> [String: Any] {
        var row = try securityDevice(named: 5)
        row["name"] = "Only-In-Security-\(serial)"
        row["serial"] = serial
        return row
    }

    /// A `security` row the join cannot tie to a flag is kept, and the note counts its Mac once
    /// however many rows name it: a serial no other source lists, as well as the fixture's two
    /// Macs that share a serial (their rows carry no Jamf ID) and its Mac with no serial.
    func testTheNoteCountsEverySecurityMacTheJoinCannotTieToAFlagOnce() throws {
        let before = SecurityPostureService.load(profile: fixture.profile, scope: Self.on)
        XCTAssertNotNil(before.wholeFleetCounts, "set up: the rows recount the kept Macs")
        XCTAssertEqual(before.scopeNote?.unmatched, 3, "Macs 7, 8 share a serial; Mac 9 has none")
        try writeSecurity(adding: [orphan("ONLY-A"), orphan("ONLY-A"), orphan("ONLY-B")])
        let after = SecurityPostureService.load(profile: fixture.profile, scope: Self.on)
        XCTAssertNotNil(after.wholeFleetCounts, "set up: the rows still recount")
        XCTAssertEqual(after.scopeNote?.unmatched, 5, "two more Macs, ONLY-A once")
    }

    /// A serial the join reads as one Mac (case and surrounding whitespace, a newline included)
    /// is one unmatched Mac, however the rows spell it.
    func testASerialTheJoinReadsAsOneMacIsCountedOnce() throws {
        try writeSecurity(adding: [orphan("ONLY-A"), orphan("only-a\n"), orphan("ONLY-B")])
        let after = SecurityPostureService.load(profile: fixture.profile, scope: Self.on)
        XCTAssertNotNil(after.wholeFleetCounts, "set up: the rows still recount")
        XCTAssertEqual(after.scopeNote?.unmatched, 5, "two more Macs, ONLY-A once")
    }

    /// The screen, the workbook and the HTML report recount the shares from the same rows, so
    /// their notes count the same unmatched Macs.
    func testTheScreenTheWorkbookAndTheReportCountTheSameUnmatchedMacs() throws {
        try writeSecurity(adding: [orphan("ONLY-A"), orphan("ONLY-A"), orphan("ONLY-B")])
        let screen = SecurityPostureService.load(profile: fixture.profile, scope: Self.on)
        XCTAssertNotNil(screen.wholeFleetCounts, "set up: the rows recount the kept Macs")
        let workbook = try XCTUnwrap(try fixture.dashboard().makeScopeNote())
        let (report, inputs) = try fixture.inputs()
        let html = try XCTUnwrap(report.scopeNote(inputs))
        XCTAssertEqual(screen.scopeNote?.unmatched, 5)
        XCTAssertEqual(workbook.unmatched, 5)
        XCTAssertEqual(html.unmatched, 5)
    }

    /// With the rows unable to recount the shares, no figure counted them: the note names only
    /// the Macs the `computers` and `device-compliance` join cannot place.
    func testASecurityRowIsNotCountedWhenTheRowsDoNotRecountTheShares() throws {
        try setSecurityTotal(30, devices: [orphan("ONLY-A")])
        let posture = SecurityPostureService.load(profile: fixture.profile, scope: Self.on)
        XCTAssertNil(posture.wholeFleetCounts, "set up: one row cannot recount 26 kept Macs")
        XCTAssertEqual(posture.scopeNote?.unmatched, 0, "the join places every listed Mac")
    }
}
