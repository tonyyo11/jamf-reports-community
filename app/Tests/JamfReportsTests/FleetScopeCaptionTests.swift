import Foundation
import XCTest
@testable import JamfReports

/// Every figure that counts the whole fleet says so (unmanaged-exclusion design, Decision 4),
/// in the workbook, the HTML report and the Security Posture screen, over the fleet-scope
/// fixture with the switch on.
@MainActor
final class FleetScopeCaptionTests: XCTestCase {

    private nonisolated(unsafe) var fixture: FleetScopeWorkspace!
    private let profile = "fleetscopecaptions"

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: profile, test: self)
    }

    // MARK: 19: the shares that could not be recounted

    func testTheWorkbookNoteNamesSecurityPostureWhenTheSharesCouldNotBeRecounted() throws {
        try fixture.install(securityDevices: false)
        let note = try XCTUnwrap(try fixture.dashboard().scopeNote)
        XCTAssertTrue(note.wholeFleetFigures.contains("Security Posture"), "\(note.wholeFleetFigures)")
    }

    func testTheHtmlNoteNamesSecurityPostureWhenTheSharesCouldNotBeRecounted() throws {
        try fixture.install(securityDevices: false)
        let (report, inputs) = try fixture.inputs()
        let note = try XCTUnwrap(report.scopeNote(inputs))
        XCTAssertTrue(note.wholeFleetFigures.contains("Security Posture"), "\(note.wholeFleetFigures)")
    }

    func testNeitherNoteNamesSecurityPostureWhenTheRowsRecountedTheShares() throws {
        try fixture.install()
        let workbook = try XCTUnwrap(try fixture.dashboard().scopeNote)
        XCTAssertFalse(workbook.wholeFleetFigures.contains("Security Posture"))
        let (report, inputs) = try fixture.inputs()
        XCTAssertFalse(try XCTUnwrap(report.scopeNote(inputs)).wholeFleetFigures
            .contains("Security Posture"))
    }

    // MARK: 21: the stale note follows the summary that holds the figure

    private func staleNote(_ yaml: String?) throws -> String? {
        let (_, inputs) = try fixture.inputs(yaml)
        XCTAssertNotNil(inputs.summaries.last?.staleCount, "set up: the report reads a summary")
        return HtmlReport.binaryMissingNote(inputs)
    }

    func testAWholeFleetSummaryKeepsTheWholeFleetBinaryMissingCountWithTheSwitchOn() throws {
        try fixture.install()
        try fixture.writeSummary(config: "")
        XCTAssertEqual(
            try staleNote(nil), "includes 2 without the Jamf binary, listed apart",
            "the summary's stale count holds both, one of them left out of this run's rows")
    }

    func testAScopedSummaryDropsTheBinaryMissingClauseWithTheSwitchOff() throws {
        try fixture.install()
        try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertNil(try staleNote(""), "this run cannot say which Macs the summary left out")
    }

    func testAScopedSummaryAndAScopedRunNameTheKeptBinaryMissingMacs() throws {
        try fixture.install()
        try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(try staleNote(nil), "includes 1 without the Jamf binary, listed apart")
    }

    func testTheSwitchOffAndAWholeFleetSummaryAreUnchanged() throws {
        try fixture.install()
        try fixture.writeSummary(config: "")
        XCTAssertEqual(try staleNote(""), "includes 2 without the Jamf binary, listed apart")
    }

    // MARK: 38: the Security Posture note

    func testThePostureNoteNamesEveryWholeFleetFigureTheScreenShows() throws {
        try fixture.install()
        let posture = SecurityPostureService.load(profile: profile, scope: FleetScopeWorkspace.on)
        let figures = try XCTUnwrap(posture.scopeNote).wholeFleetFigures
        let kinds = Set(posture.scoreFactors.map(\.kind))
        XCTAssertTrue(kinds.contains(.patchCompliance), "set up: the score has a patch factor")
        XCTAssertFalse(posture.osVersions.isEmpty, "set up: the screen shows the version rows")
        XCTAssertTrue(figures.contains("Action Items"), "\(figures)")
        XCTAssertTrue(figures.contains("Agent coverage"), "\(figures)")
        XCTAssertTrue(figures.contains("macOS Version Distribution"), "\(figures)")
        XCTAssertTrue(figures.contains("Patch compliance"), "\(figures)")
        XCTAssertEqual(figures.contains("Compliance benchmark"), kinds.contains(.mscp), "\(figures)")
        XCTAssertEqual(Set(figures).count, figures.count, "each figure once: \(figures)")
    }

    /// The fixture's score has no baseline, so the benchmark line is tested over the helper.
    func testThePostureNoteNamesTheBenchmarkOnlyWhenTheScoreHasABenchmarkFactor() {
        let with = SecurityPostureService.wholeFleetFigures(
            [], factors: [SecurityScoreFactor(.mscp, weight: 10)], hasVersions: false)
        XCTAssertEqual(with, ["Compliance benchmark"])
        let without = SecurityPostureService.wholeFleetFigures(
            [], factors: [SecurityScoreFactor(.fileVault, weight: 15)], hasVersions: false)
        XCTAssertEqual(without, [])
    }

    /// The exposure card counts the `os_version` rows against every Mac, so the note names it
    /// beside the version card, and only where it has a figure to draw.
    func testThePostureNoteNamesTheExposureCardOnlyWhenItHasAFigure() {
        let none: [SecurityScoreFactor] = []
        XCTAssertEqual(
            SecurityPostureService.wholeFleetFigures(
                [], factors: none, hasVersions: true, hasExposure: true),
            ["macOS Version Distribution", "Actively Exploited Vulnerabilities"])
        XCTAssertEqual(
            SecurityPostureService.wholeFleetFigures(
                [], factors: none, hasVersions: true, hasExposure: false),
            ["macOS Version Distribution"], "no cached feed, no figure")
    }

    func testTheHtmlNoteNamesTheVersionDistributionItsChartDraws() throws {
        try fixture.install()
        let (report, inputs) = try fixture.inputs()
        XCTAssertTrue(
            inputs.security.contains { $0["section"] as? String == "os_version" },
            "set up: the security report holds the version rows the OS chart draws")
        let figures = try XCTUnwrap(report.scopeNote(inputs)).wholeFleetFigures
        XCTAssertTrue(figures.contains("macOS Version Distribution"), "\(figures)")
    }

    func testThePostureNoteStaysOffWithTheSwitchOff() throws {
        try fixture.install()
        XCTAssertNil(SecurityPostureService.load(profile: profile, scope: .whole).scopeNote)
    }
}
