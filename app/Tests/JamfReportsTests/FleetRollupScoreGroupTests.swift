import XCTest
@testable import JamfReports

/// The group's current Security Score is absent, never 0 and never the blend, where the
/// workspaces that scored it recorded different bases: a device-weighted mean of two scales is a
/// level no workspace was scored on. Each reader of the group figure (the fleet CSV, the Fleet
/// Summary sheet and the Security Posture sheet) shows it as "—" with the cause beside it.
final class FleetRollupScoreGroupTests: XCTestCase {

    private static let heavier = "filevault=20,sip=10"
    private static let lighter = "filevault=15,sip=10"
    /// A default-config upgrader's two bases, built by the writer and its mark stripper.
    private static let upgraded = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
    private static let older = SecurityScoreFactor.withoutDefinitionMarks(upgraded)

    private func day(
        _ date: String, score: Double? = 60, basis: String? = nil, devices: Int = 10
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: 80, compliancePct: nil,
            staleCount: 2, osCurrentPct: 50, crowdstrikePct: nil,
            patchPct: 70, source: "jamf-cli", sipPct: 80, firewallPct: 80, gatekeeperPct: 80,
            securityScore: score, securityScoreBasis: basis)
    }

    private typealias Member = (profile: String, summaries: [DailySummary])

    /// Two workspaces on two days, `a` scored 90 over 10 Macs and `b` 50 over 30: the blend a
    /// device-weighted mean would print is 60.
    private func twoWorkspaces(a: String?, b: String?) -> [Member] {
        [("a", [day("2026-12-01", score: 90, basis: a), day("2026-12-02", score: 90, basis: a)]),
         ("b", [day("2026-12-01", score: 50, basis: b, devices: 30),
                day("2026-12-02", score: 50, basis: b, devices: 30)])]
    }

    private func rollup(_ members: [Member]) throws -> FleetRollup {
        try XCTUnwrap(FleetReportEmitter.rollup(
            for: ReportGroup(name: "g", workspaces: members.map(\.profile)),
            summariesByProfile: members.map(\.summaries), lookbackDays: 1))
    }

    private func score(_ rollup: FleetRollup) throws -> FleetRollup.Metric {
        try XCTUnwrap(rollup.metrics.first { $0.key == "securityScore" })
    }

    /// The workbook's sheet cells as (row, column, text).
    private func cells(_ members: [Member], sheet name: String) throws
        -> [(row: Int, col: Int, text: String)] {
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let sheet = try XCTUnwrap(FleetWorkbookEmitter.workbook(for: model).sheet(named: name))
        return sheet.cells.compactMap { cell in
            if case .string(let text) = cell.value { return (cell.row, cell.col, text) }
            return nil
        }
    }

    // MARK: The roll-up

    func testWorkspacesScoredDifferentlyHaveNoGroupScoreNotTheirBlend() throws {
        let out = try rollup(twoWorkspaces(a: Self.lighter, b: Self.heavier))
        let metric = try score(out)
        XCTAssertNil(metric.value, "the blend would be 60")
        XCTAssertNil(metric.previous)
        XCTAssertNil(metric.delta)
        XCTAssertEqual(out.withheld, [FleetRollup.scoreGroupNote],
                       "said once, in place of the Previous sentence")
        // Only the score is withheld: the other percent figures keep theirs.
        XCTAssertNotNil(out.metrics.first { $0.key == "fileVault" }?.value)
    }

    func testAMissingBasisIsADifferentBasisToo() throws {
        // A score from before the basis was recorded weighed other inputs.
        XCTAssertNil(try score(rollup(twoWorkspaces(a: Self.lighter, b: nil))).value)
    }

    /// Still no group score, but the note names the upgrade rolling out, not a changed factor.
    func testADifferenceOfTheCheckedInMarkAloneIsNoGroupScoreEitherAndSaysSo() throws {
        let out = try rollup(twoWorkspaces(a: Self.older, b: Self.upgraded))
        XCTAssertNil(try score(out).value)
        XCTAssertEqual(out.withheld, [FleetRollup.scoreGroupMarkNote])
    }

    func testOneDefinitionKeepsTheDeviceWeightedScore() throws {
        let out = try rollup(twoWorkspaces(a: Self.lighter, b: Self.lighter))
        let metric = try score(out)
        XCTAssertEqual(try XCTUnwrap(metric.value), 60, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(metric.previous), 60, accuracy: 0.001)
        XCTAssertFalse(out.withheld.contains(FleetRollup.scoreGroupNote))
    }

    func testAWorkspaceWithNoDevicesAddsNoDefinitionToTheMean() throws {
        let members: [Member] = [
            ("a", [day("2026-12-02", score: 90, basis: Self.lighter)]),
            ("b", [day("2026-12-02", score: 50, basis: Self.heavier, devices: 0)]),
        ]
        let out = try rollup(members)
        XCTAssertEqual(try XCTUnwrap(score(out).value), 90, accuracy: 0.001)
        XCTAssertFalse(out.withheld.contains(FleetRollup.scoreGroupNote))
    }

    /// The Previous is judged on the workspaces that count devices in the score on both days, as
    /// the current figure is: one with no devices adds no definition to either.
    func testAWorkspaceWithNoDevicesKeepsThePreviousToo() throws {
        let members: [Member] = [
            ("a", [day("2026-12-01", score: 90, basis: Self.lighter),
                   day("2026-12-02", score: 90, basis: Self.lighter)]),
            ("b", [day("2026-12-01", score: 50, basis: Self.heavier, devices: 0),
                   day("2026-12-02", score: 50, basis: Self.heavier, devices: 0)]),
        ]
        let out = try rollup(members)
        let metric = try score(out)
        XCTAssertEqual(try XCTUnwrap(metric.value), 90, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(metric.previous), 90, accuracy: 0.001)
        XCTAssertTrue(out.withheld.isEmpty, "\(out.withheld)")
    }

    /// A definition that changed between the two days leaves the current figure alone: it is one
    /// definition today, and only its Previous is withheld, as before.
    func testAChangeBetweenTheTwoDaysWithholdsOnlyThePrevious() throws {
        let members: [Member] = [
            ("a", [day("2026-12-01", score: 90, basis: Self.lighter),
                   day("2026-12-02", score: 70, basis: Self.heavier)]),
        ]
        let out = try rollup(members)
        let metric = try score(out)
        XCTAssertEqual(try XCTUnwrap(metric.value), 70, accuracy: 0.001)
        XCTAssertNil(metric.previous)
        XCTAssertEqual(out.withheld, [FleetRollup.scoreBasisNote])
    }

    func testTheRollupAndTheFleetTrendAgreeOnTheDay() throws {
        let members = twoWorkspaces(a: Self.lighter, b: Self.heavier)
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let row = try XCTUnwrap(
            model.universal.first { $0.key == "securityScore" }, "set up: the row")
        XCTAssertNil(row.value)
        XCTAssertEqual(model.trend.map(\.date), ["2026-12-01", "2026-12-02"], "set up: both days")
        XCTAssertTrue(model.trend.allSatisfy { $0.securityScore == nil })
    }

    // MARK: Each reader of the group figure

    /// Two groups with no score: one whose workspaces differ in a factor or weight, one whose
    /// differ only in how "Checked in" counts. Each reader says the cause of its own.
    private var groupsWithNoScore: [(members: [Member], note: String)] {
        [(twoWorkspaces(a: Self.lighter, b: Self.heavier), FleetRollup.scoreGroupNote),
         (twoWorkspaces(a: Self.older, b: Self.upgraded), FleetRollup.scoreGroupMarkNote)]
    }

    func testTheFleetCSVReadsTheScoreAsDashesAndSaysWhy() throws {
        for (members, note) in groupsWithNoScore {
            let csv = FleetReportEmitter.csv(for: try rollup(members))
            let lines = csv.split(separator: "\n").map(String.init)
            XCTAssertTrue(lines.contains("Security Score,—,—,—"), "\(lines)")
            // CSV doubles the quotes inside a quoted field.
            let field = note.replacingOccurrences(of: "\"", with: "\"\"")
            XCTAssertTrue(lines.contains { $0.contains(field) }, "\(lines)")
            XCTAssertFalse(csv.contains("Security Score,0"), "\(lines)")
            XCTAssertFalse(csv.contains("Security Score,60"), "\(lines)")
        }
    }

    func testTheFleetSummaryScoreRowReadsDashesAndCarriesTheNote() throws {
        for (members, note) in groupsWithNoScore {
            let all = try cells(members, sheet: "Fleet Summary")
            let label = try XCTUnwrap(all.first { $0.col == 0 && $0.text == "Security Score" })
            let row = all.filter { $0.row == label.row }.sorted { $0.col < $1.col }.map(\.text)
            XCTAssertEqual(row, ["Security Score", "—", "—", "—"])
            XCTAssertTrue(all.contains { $0.text == "Note: " + note }, note)
        }
    }

    func testTheSecurityPostureSheetReadsDashesAndSaysWhyInTheFreeRowBelow() throws {
        for (members, text) in groupsWithNoScore {
            let all = try cells(members, sheet: "Security Posture")
            let label = try XCTUnwrap(all.first { $0.col == 0 && $0.text == "Security Score" })
            XCTAssertEqual(all.first { $0.row == label.row && $0.col == 1 }?.text, "—")
            let note = try XCTUnwrap(all.first { $0.text == "Note: " + text }, text)
            let controls = all.filter { $0.col == 0 && $0.row > 0 && $0.row < note.row }
            XCTAssertEqual(note.row, controls.map(\.row).max().map { $0 + 1 },
                           "the note sits directly under the table, so no row of it moves")
            XCTAssertEqual(all.first { $0.text == "FileVault %" }.flatMap { file in
                all.first { $0.row == file.row && $0.col == 1 }?.text }, "80.0%",
                "the other controls keep their figures")
        }
    }

    func testAGroupOnOneDefinitionKeepsTheScoreAndShowsNoNoteOnEitherSheet() throws {
        let members = twoWorkspaces(a: Self.lighter, b: Self.lighter)
        for name in ["Fleet Summary", "Security Posture"] {
            let all = try cells(members, sheet: name)
            XCTAssertFalse(all.contains { $0.text.contains(FleetRollup.scoreGroupNote) }, name)
            let label = try XCTUnwrap(all.first { $0.col == 0 && $0.text == "Security Score" })
            XCTAssertEqual(all.first { $0.row == label.row && $0.col == 1 }?.text, "60.0%", name)
        }
    }

    // MARK: The chart

    /// The Security Posture chart sits where it did whichever way the score reads, with one bar
    /// fewer when it is absent. `JRC_PREVIEW_OUT=<folder>` saves both pictures.
    func testThePostureChartKeepsItsPlaceAndDropsOnlyTheScoreBar() throws {
        // Where no workspace recorded a score at all the chart has no score bar either, with no
        // note: it is the picture the absent case must equal, so only that bar went.
        let unscored: [Member] = [
            ("a", [day("2026-12-01", score: nil), day("2026-12-02", score: nil)]),
            ("b", [day("2026-12-01", score: nil, devices: 30),
                   day("2026-12-02", score: nil, devices: 30)]),
        ]
        var pictures: [String: Data] = [:]
        var rows: [Int] = []
        for (name, members) in [
            ("fleet-posture-score-absent", twoWorkspaces(a: Self.lighter, b: Self.heavier)),
            ("fleet-posture-score-shown", twoWorkspaces(a: Self.lighter, b: Self.lighter)),
            ("fleet-posture-no-score-recorded", unscored)] {
            let model = try XCTUnwrap(FleetWorkbookModel.build(
                groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
            let sheet = try XCTUnwrap(
                FleetWorkbookEmitter.workbook(for: model).sheet(named: "Security Posture"))
            let image = try XCTUnwrap(sheet.imageEmbeds.first, name)
            pictures[name] = image.data
            rows.append(image.row)
            if name == "fleet-posture-score-absent" {
                let note = try XCTUnwrap(sheet.cells.first {
                    if case .string(let text) = $0.value { return text.hasPrefix("Note: ") }
                    return false
                })
                XCTAssertGreaterThan(image.row, note.row, "the picture sits below the note")
            }
            let out = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"]
            if let folder = out, !folder.isEmpty {
                let dir = URL(fileURLWithPath: folder, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try image.data.write(to: dir.appendingPathComponent("\(name).png"))
            }
        }
        XCTAssertEqual(Set(rows).count, 1, "the picture is anchored on the same row either way")
        XCTAssertNotEqual(pictures["fleet-posture-score-absent"],
                          pictures["fleet-posture-score-shown"], "the score bar is the difference")
        XCTAssertEqual(pictures["fleet-posture-score-absent"],
                       pictures["fleet-posture-no-score-recorded"],
                       "nothing but the score bar is missing")
    }
}
