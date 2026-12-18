import XCTest
@testable import JamfReports

final class PageTableMetricsTests: XCTestCase {

    func testAShortListStopsAtItsRows() {
        // 32 header + 14 insets + 5 * 28 = 186, well inside a 760 pt viewport.
        XCTAssertEqual(PageTableMetrics.height(rows: 5, viewport: 760), 186)
        XCTAssertEqual(PageTableMetrics.height(rows: 0, viewport: 760), 74, "one row's height")
    }

    /// A long list is one screenful, not the 200 pt (seven rows) it was before, and not the
    /// whole list.
    func testALongListFillsTheViewportLessWhatThePageKeepsBack() {
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 760), 640)
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 1000), 880)
        XCTAssertGreaterThan(PageTableMetrics.height(rows: 500, viewport: 760), 200)
    }

    func testAShortViewportStillShowsAFewRows() {
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 100), 32 + 14 + 3 * 28)
    }

    func testAnUnusableViewportShowsEveryRow() {
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: 0), 326)
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: .infinity), 326)
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: .nan), 326)
    }

    /// The Health Audit's six findings sat in a 264 pt table (36 pt a row plus 48), which drew
    /// a seventh, empty striped row under them.
    func testAShortListOfRichRowsStopsAtItsRows() {
        let height = PageTableMetrics.height(
            rows: 6, rowHeight: PageTableMetrics.richRowHeight, viewport: 900)
        XCTAssertEqual(height, 32 + 14 + 6 * 30)
        XCTAssertLessThan(height, 264)
    }

    /// A table wider than its card scrolls sideways, and the scroller covers the last row unless
    /// the height holds it; a table that fits keeps no such strip, which drew as an empty row.
    func testOnlyASidewaysScrollingTableLeavesRoomForTheScroller() {
        let fits = PageTableMetrics.contentHeight(rows: 4, rowHeight: 24)
        let scrolls = PageTableMetrics.contentHeight(
            rows: 4, rowHeight: 24, scrollsSideways: true)
        XCTAssertEqual(scrolls - fits, PageTableMetrics.scrollerAllowance)
        XCTAssertEqual(fits, 32 + 14 + 4 * 24)
        XCTAssertEqual(
            PageTableMetrics.height(rows: 4, rowHeight: 24, scrollsSideways: true, viewport: 900),
            scrolls)
        XCTAssertEqual(PageTableMetrics.height(rows: 4, rowHeight: 24, viewport: 900), fits)
    }

    /// Measured in renders at 640 pt (2026-12-14): the Patch Titles and Recent Activity rows.
    func testRowHeightsAreTheMeasuredOnes() {
        XCTAssertEqual(PageTableMetrics.textRowHeight, 24)
        XCTAssertEqual(PageTableMetrics.activityRowHeight, 26)
        XCTAssertEqual(PageTableMetrics.wrappedRowHeight, 42)
    }

    /// The Generated, Automation and Backups tables stop at their rows; they were fixed at 360,
    /// a floor of 200 and 390 pt and drew empty striped rows under a short list.
    func testReportScheduleAndBackupTablesStopAtTheirRows() {
        XCTAssertEqual(PageTableMetrics.reportRowHeight, 24)
        XCTAssertEqual(PageTableMetrics.backupRowHeight, 38)
        XCTAssertEqual(PageTableMetrics.scheduleRowHeight, 58)
        func height(_ rows: Int, _ rowHeight: CGFloat) -> CGFloat {
            PageTableMetrics.height(
                rows: rows, rowHeight: rowHeight, scrollsSideways: true, viewport: 900)
        }
        XCTAssertEqual(height(3, PageTableMetrics.reportRowHeight), 32 + 14 + 16 + 3 * 24)
        XCTAssertLessThan(height(3, PageTableMetrics.reportRowHeight), 360)
        XCTAssertEqual(height(1, PageTableMetrics.scheduleRowHeight), 32 + 14 + 16 + 58)
        XCTAssertLessThan(height(1, PageTableMetrics.scheduleRowHeight), 200)
        XCTAssertLessThan(height(5, PageTableMetrics.backupRowHeight), 390)
    }

    /// Devices rows hold a two-line name cell; sized at the one-line 28 the table clipped its
    /// last rows under its own scroller (6 Macs showed 4).
    func testDevicesTableHeightUsesTheTwoLineRowHeight() {
        XCTAssertEqual(PageTableMetrics.deviceRowHeight, 42)
        XCTAssertGreaterThanOrEqual(
            PageTableMetrics.deviceRowHeight, PageTableMetrics.deviceNameMinHeight + 8)
        let height = PageTableMetrics.height(
            rows: 6, rowHeight: PageTableMetrics.deviceRowHeight, viewport: 900)
        XCTAssertEqual(height, 32 + 14 + 6 * 42)
        XCTAssertGreaterThan(height, PageTableMetrics.height(rows: 6, viewport: 900))
    }

    func testTallerRowsScaleTheContentHeight() {
        XCTAssertEqual(PageTableMetrics.contentHeight(rows: 4, rowHeight: 40), 206)
    }

    /// A two-row table scrolled and clipped its first row on macOS 27.3: measured, it needs a
    /// 27 pt header, 5 pt above the first row, two 23 pt rows and 9 pt below the last. The
    /// height it is given must hold all of it.
    func testATwoRowTableHoldsItsHeaderInsetsAndRows() {
        let needed: CGFloat = 27 + 5 + 2 * 23 + 9
        XCTAssertGreaterThanOrEqual(
            PageTableMetrics.contentHeight(rows: 2, rowHeight: 23), needed)
    }

    /// The Generated table's column ideals: 777 pt with their spacing and inset, so it scrolls at
    /// the 640 pt minimum page width and not in a wide window, where its allowance was an empty
    /// band. A page at that width holds 567 pt of table once its scroller shows.
    func testTheScrollerAllowanceFollowsTheWidthTheColumnsNeed() {
        let columns: [CGFloat] = [240, 180, 44, 52, 56, 96]
        XCTAssertEqual(PageTableMetrics.columnsWidth(columns), 668 + 6 * 17 + 7)
        XCTAssertEqual(PageTableMetrics.columnsWidth([]), 0)
        XCTAssertEqual(PageTableMetrics.pageTableWidth, 640 - 2 * 28 - 17)
        XCTAssertTrue(PageTableMetrics.scrollsSideways(columns: columns, width: 640))
        XCTAssertFalse(PageTableMetrics.scrollsSideways(columns: columns, width: 1_000))
        XCTAssertFalse(PageTableMetrics.scrollsSideways(columns: columns, width: 0), "unmeasured")
        XCTAssertFalse(PageTableMetrics.scrollsSideways(columns: [], width: 640))
    }

    /// The ranges were set for the English titles and stay; a longer title widens every bound
    /// to the width it needs, so no column ends a header in an ellipsis.
    func testAHeaderFitLeavesEnglishAloneAndWidensALongTitle() {
        let english = PageTableMetrics.headerFit("Released", min: 58, ideal: 62, max: 70)
        XCTAssertEqual(english.min, 60, "the title needs 60 pt, 2 more than its range's floor")
        XCTAssertEqual(english.ideal, 62)
        XCTAssertEqual(english.max, 70)
        let german = PageTableMetrics.headerFit("Veröffentlicht", min: 58, ideal: 62, max: 70)
        XCTAssertGreaterThan(german.ideal, 62)
        XCTAssertGreaterThanOrEqual(german.min, german.ideal)
        XCTAssertEqual(german.max, german.ideal)
        XCTAssertNil(PageTableMetrics.headerFit("Veröffentlicht", min: 58, ideal: 62).max)
    }
}
