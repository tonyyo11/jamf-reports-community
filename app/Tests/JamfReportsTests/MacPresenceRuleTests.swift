import Foundation
import XCTest
@testable import JamfReports

/// "Does this environment have Macs" has one rule, `EnvironmentComposition.hasMacs(kept:leftOut:)`:
/// a Mac the unmanaged scope left out is still a Mac, so a day whose kept count is zero still has
/// them. Every surface that asks reads the same summaries the same way; a surface that counts the
/// kept Macs as a figure (the Mac count series, alerts, the period report) is a measurement, not
/// this question, and `UnmanagedScopeBoundaryTests` pins its gap.
final class MacPresenceRuleTests: XCTestCase {

    private static let everyMacOut = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 7)
    private static let noneLeftOut = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 0)

    private func day(
        macs: Int, scope: RecordedFleetScope? = nil, mobileCount: Int? = 5
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: macs, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: mobileCount, fleetScope: scope)
    }

    /// Each fleet shape and whether it has Macs. A fleet whose scope left none out and kept none
    /// has none, as a fleet with no marker does.
    private var shapes: [(name: String, summary: DailySummary, hasMacs: Bool)] {
        [("kept Macs", day(macs: 12), true),
         ("every Mac left out", day(macs: 0, scope: Self.everyMacOut), true),
         ("none kept, none left out", day(macs: 0, scope: Self.noneLeftOut), false),
         ("no Macs", day(macs: 0), false)]
    }

    func testTheOneRuleCountsALeftOutMacAsAMac() {
        XCTAssertTrue(EnvironmentComposition.hasMacs(kept: 0, leftOut: 7))
        XCTAssertFalse(EnvironmentComposition.hasMacs(kept: 0, leftOut: 0))
        XCTAssertFalse(EnvironmentComposition.hasMacs(kept: 0, leftOut: nil))
        XCTAssertTrue(EnvironmentComposition.hasMacs(kept: 3, leftOut: nil))
    }

    func testEverySurfaceReadsTheSameFleetShapeTheSameWay() {
        for (name, summary, has) in shapes {
            XCTAssertEqual(EnvironmentComposition.hasMacs(summary), has, name)
            // The HTML report's light parse of a summary file.
            let snapshot = HtmlReport.SummarySnapshot(
                date: summary.date, totalDevices: summary.totalDevices, fileVaultPct: nil,
                sipPct: nil, compliancePct: nil, macsLeftOut: summary.fleetScope?.macsLeftOut)
            XCTAssertEqual(snapshot.hasMacs, has, name)
            // The on-device model's input names the Macs when there are some.
            let labels = FleetInsightInput.fleet(current: summary, previous: nil).facts.map(\.label)
            XCTAssertEqual(labels.contains { $0.hasPrefix("Macs") }, has, "\(name): \(labels)")
        }
    }

    /// A fresh run that read no Macs does not replace a day that left every Mac out, and does not
    /// protect a day that had none.
    func testTheRewriteGateProtectsADayWhoseMacsWereAllLeftOut() {
        let readNoMacs = day(macs: 0)
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(
            existing: day(macs: 0, scope: Self.everyMacOut), fresh: readNoMacs))
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(
            existing: day(macs: 12), fresh: readNoMacs))
    }

    func testTheScopeNoteDoesNotCallAFleetWhoseMacsWereAllLeftOutMacless() throws {
        let allOut = try XCTUnwrap(day(macs: 0, scope: Self.everyMacOut).scopeNote)
        XCTAssertFalse(allOut.macsAbsent)
        XCTAssertEqual(allOut.macsLeftOut, 7)
        let uncounted = RecordedFleetScope(macsKey: nil, securityWholeFleet: true)
        XCTAssertTrue(try XCTUnwrap(day(macs: 0, scope: uncounted).scopeNote).macsAbsent)
        // No marker the app writes has a left-out count and no key, but a hand-edited file can:
        // it still counted Macs, so it is not "no Macs" (the key check does not hide the rule).
        let handWritten = RecordedFleetScope(macsKey: nil, macsLeftOut: 7)
        XCTAssertFalse(try XCTUnwrap(day(macs: 0, scope: handWritten).scopeNote).macsAbsent)
    }

    func testTheSecurityScreensEmptyLineIsForAFleetWhoseMacsWereAllLeftOut() {
        for (name, summary, has) in shapes where summary.fleetScope != nil {
            XCTAssertEqual(
                SecurityPostureService.allMacsLeftOutLine(summary.scopeNote) != nil, has, name)
        }
    }

    @MainActor
    func testTheTrendsMacMetricsAreOfferedForAFleetWhoseMacsWereAllLeftOut() {
        for (name, summary, has) in shapes {
            XCTAssertEqual(TrendStore(summaries: [summary]).offers(.managedDevices), has, name)
        }
    }

    func testTheGlanceSaysWhyItHasNoFiguresInTheWordsOfTheFleetShape() throws {
        let expected = [
            "every Mac left out": "every Mac is unmanaged and left out, and the six figures are "
                + "Mac figures",
            "no Macs": "the fleet has no Macs, and the six figures are Mac figures"]
        for (name, summary, _) in shapes where expected[name] != nil {
            let root = GoldenFleetWorkspace.freshRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            try GoldenFleetWorkspace.writeJSON(
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)),
                to: root.appendingPathComponent("snapshots/summaries/summary_2026-12-02.json"))
            let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
            let glance = report.buildAtAGlance(report.loadInputs(for: [.atAGlance]))
            XCTAssertEqual(glance.omission, expected[name], name)
        }
    }
}
