import XCTest
@testable import JamfReports

final class FigureSourceTests: XCTestCase {
    private func day(_ source: String) -> DailySummary {
        DailySummary(
            date: "2026-12-01", totalDevices: 1, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: source)
    }

    func testEachKnownSourceHasItsOwnName() {
        XCTAssertEqual(FigureSource.name(of: [day("jamf-cli")]), "jamf-cli snapshots")
        XCTAssertEqual(FigureSource.name(of: [day("csv")]), "CSV export")
        XCTAssertEqual(FigureSource.name(of: [day("demo")]), "demo data")
    }

    func testMixedDaysNameEachSourceOnceInAFixedOrder() {
        XCTAssertEqual(
            FigureSource.name(of: [day("csv"), day("jamf-cli"), day("csv"), day("jamf-cli")]),
            "jamf-cli snapshots + CSV export")
    }

    func testAnUnknownValueIsNotCopiedAndNoDaysNameNothingKnown() {
        XCTAssertEqual(FigureSource.name(of: [day("tenant-name-here")]), "saved summaries")
        XCTAssertEqual(
            FigureSource.name(of: [day("jamf-cli"), day("tenant-name-here")]),
            "jamf-cli snapshots + saved summaries")
        XCTAssertEqual(FigureSource.name(of: []), "saved summaries")
    }

    func testDemoModeSaysDemoDataWhateverTheDaysCarry() {
        XCTAssertEqual(FigureSource.name(of: [day("jamf-cli")], demo: true), "demo data")
        XCTAssertEqual(FigureSource.name(of: [], demo: true), "demo data")
    }

    /// A chart footnote that names a report command says demo data in the demo workspace, where
    /// no command ran.
    func testAFootnoteNamesItsCommandOnlyOutsideDemoMode() {
        XCTAssertEqual(
            FigureSource.named("pro report security", demo: false), "pro report security")
        XCTAssertEqual(FigureSource.named("pro report security", demo: true), "demo data")
    }
}
