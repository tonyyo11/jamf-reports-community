import XCTest
@testable import JamfReports

final class PageTableMetricsTests: XCTestCase {

    func testAShortListStopsAtItsRows() {
        // 32 header + 14 insets + 16 scroller + 5 * 28 = 202, well inside a 760 pt viewport.
        XCTAssertEqual(PageTableMetrics.height(rows: 5, viewport: 760), 202)
        XCTAssertEqual(PageTableMetrics.height(rows: 0, viewport: 760), 90, "one row's height")
    }

    /// A long list is one screenful, not the 200 pt (seven rows) it was before, and not the
    /// whole list.
    func testALongListFillsTheViewportLessWhatThePageKeepsBack() {
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 760), 640)
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 1000), 880)
        XCTAssertGreaterThan(PageTableMetrics.height(rows: 500, viewport: 760), 200)
    }

    func testAShortViewportStillShowsAFewRows() {
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 100), 32 + 14 + 16 + 3 * 28)
    }

    func testAnUnusableViewportShowsEveryRow() {
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: 0), 342)
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: .infinity), 342)
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: .nan), 342)
    }

    /// The Health Audit's six findings sat in a 264 pt table (36 pt a row plus 48), which drew
    /// a seventh, empty striped row under them.
    func testAShortListOfRichRowsStopsAtItsRows() {
        let height = PageTableMetrics.height(
            rows: 6, rowHeight: PageTableMetrics.richRowHeight, viewport: 900)
        XCTAssertEqual(height, 32 + 14 + 16 + 6 * 30)
        XCTAssertLessThan(height, 264)
    }

    /// A table wider than its card scrolls sideways, and the scroller covers the last row unless
    /// the height holds it.
    func testTheHeightLeavesRoomForTheHorizontalScroller() {
        XCTAssertGreaterThanOrEqual(
            PageTableMetrics.contentHeight(rows: 1) - PageTableMetrics.headerHeight
                - PageTableMetrics.rowInsets - PageTableMetrics.rowHeight,
            PageTableMetrics.scrollerAllowance)
        XCTAssertEqual(PageTableMetrics.scrollerAllowance, 16)
    }

    func testTallerRowsScaleTheContentHeight() {
        XCTAssertEqual(PageTableMetrics.contentHeight(rows: 4, rowHeight: 40), 222)
    }

    /// A two-row table scrolled and clipped its first row on macOS 27.3: measured, it needs a
    /// 27 pt header, 5 pt above the first row, two 23 pt rows and 9 pt below the last. The
    /// height it is given must hold all of it.
    func testATwoRowTableHoldsItsHeaderInsetsAndRows() {
        let needed: CGFloat = 27 + 5 + 2 * 23 + 9
        XCTAssertGreaterThanOrEqual(
            PageTableMetrics.contentHeight(rows: 2, rowHeight: 23), needed)
    }
}
