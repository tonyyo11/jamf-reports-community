import XCTest
@testable import JamfReports

/// Present's slide images stay English like the workbook chart they copy (spec §7).
final class SlideImageTests: XCTestCase {
    private let figures = AdoptionFigures(
        bars: OSAdoptionChart.bars(
            rows: [InventorySummaryRow(osVersion: "15.4", count: 80),
                   InventorySummaryRow(osVersion: "", count: 3)],
            sofaRows: []),
        hasFeed: false, asOf: Date(timeIntervalSince1970: 1_796_000_000))

    func testTheAdoptionSlideIsEnglishUnderPseudoLocalization() throws {
        let marker = "\u{27E6}"
        let (slide, png) = Localization.$isPseudo.withValue(true) {
            XCTAssertTrue(L("x").contains(marker), "the seam marks text in this scope")
            let chart = SlideImage.chart(from: figures)
            return (chart, SlideImage.render(chart))
        }
        guard case .adoption(let adoption) = slide else { return XCTFail("adoption slide") }
        let text = [OSAdoptionChart.title, OSAdoptionChart.yLabel, adoption.footnote]
            + adoption.data.categories + (adoption.data.subLabels ?? [])
            + (adoption.data.valueLabels ?? [])
        for line in text { XCTAssertFalse(line.contains(marker), line) }
        XCTAssertTrue(adoption.data.categories.contains("Version not reported"))
        XCTAssertNotNil(png)
    }
}
