import AppKit
import SwiftUI

/// Height arithmetic for a `Table` inside a scrolling page, kept apart from the modifier so it
/// can be tested without a view hierarchy.
enum PageTableMetrics {
    /// A table's column header, and a row at the default text size. Larger text makes rows
    /// taller than this, and the table then scrolls a little sooner.
    static let headerHeight: CGFloat = 32
    /// The space a table keeps above its first row and below its last: about 5 and 9 pt on
    /// macOS Golden Gate 27.3 (measured 2026-11-20). Without it a one- or two-row table
    /// scrolled and clipped its first row.
    static let rowInsets: CGFloat = 14
    static let rowHeight: CGFloat = 28
    /// A row holding a pill, a bar or a button, as the Health Audit findings do (measured at
    /// the default text size). Two points taller than `rowHeight`: sized at 28, the last row of
    /// a short list would scroll.
    static let richRowHeight: CGFloat = 30
    /// A row of one line of text and no pill, as the Patch Titles rows (measured 24 in a render
    /// at 640 pt, 2026-12-14).
    static let textRowHeight: CGFloat = 24
    /// A row whose text wraps to two lines, or whose cells are kept to a 34 pt minimum, as the
    /// Health Audit findings (measured 42 in a render at 640 pt).
    static let wrappedRowHeight: CGFloat = 42
    /// The Overview Recent Activity rows, which hold pills (measured 26 in a render at 640 pt);
    /// sized at `richRowHeight` the table drew a blank strip under its last Mac.
    static let activityRowHeight: CGFloat = 26
    /// A Generated reports row: an icon, a mono name and one-line cells (measured 24 in a render
    /// at 640 pt, 2026-12-14).
    static let reportRowHeight: CGFloat = 24
    /// A Backups row: a two-line label cell and the row's buttons (measured 37 apart).
    static let backupRowHeight: CGFloat = 38
    /// An Automation schedule row: name, summary, label and two pill stacks (about 52 to 61 apart
    /// in a render at 640 pt; sized at 54 the last row still scrolled). A row with the "Re-save to
    /// migrate" line is about 13 taller and scrolls a little sooner.
    static let scheduleRowHeight: CGFloat = 58
    /// The Devices name cell's minimum height: two lines (name, then model and kind), so a row
    /// without a second line is as tall as one with it and the computed height is exact.
    static let deviceNameMinHeight: CGFloat = 34
    /// A Devices row (measured 42 in a render at 640 pt, 2026-12-14). Sized at
    /// `rowHeight` the table clipped its last two rows under its own scroller.
    static let deviceRowHeight: CGFloat = 42
    /// The horizontal scroller a table shows when its columns are wider than the card; it sits
    /// over the last row unless the height leaves room. Added only for a table that says it
    /// scrolls sideways (`scrollsSideways`): on a table that fits it showed as an empty striped
    /// strip under the last row.
    static let scrollerAllowance: CGFloat = 16
    /// What a page keeps back from the viewport for the card's title and the page's padding, so
    /// a table at its limit still ends above the bottom edge.
    static let reserved: CGFloat = 120

    /// The table's own height when every row is shown, never less than one row's.
    static func contentHeight(
        rows: Int, rowHeight: CGFloat = rowHeight, scrollsSideways: Bool = false
    ) -> CGFloat {
        headerHeight + rowInsets + (scrollsSideways ? scrollerAllowance : 0)
            + CGFloat(max(rows, 1)) * rowHeight
    }

    /// Every row when they fit in the viewport, otherwise one screenful that scrolls inside.
    /// A table in a `ScrollView` is not offered the page's height, so with a fixed
    /// `minHeight` it showed seven rows and left the rest of a tall window empty; stopping at
    /// the rows it has keeps a short list from drawing empty striped rows.
    static func height(
        rows: Int, rowHeight: CGFloat = rowHeight, scrollsSideways: Bool = false,
        viewport: CGFloat
    ) -> CGFloat {
        let content = contentHeight(
            rows: rows, rowHeight: rowHeight, scrollsSideways: scrollsSideways)
        guard viewport.isFinite, viewport > 0 else { return content }
        let screenful = max(viewport - reserved, contentHeight(
            rows: 3, rowHeight: rowHeight, scrollsSideways: scrollsSideways))
        return min(content, screenful)
    }
}

extension PageTableMetrics {
    /// The width a table's columns ask for: their ideals plus the 16 pt of cell spacing each
    /// costs (measured in the 2.13 renders). A table scrolls sideways when this is more than
    /// its card, and not otherwise.
    static func columnsWidth(_ ideals: [CGFloat]) -> CGFloat {
        ideals.reduce(0, +) + CGFloat(ideals.count) * 16
    }

    /// A column's width range with its header title kept whole: the title's width at the table
    /// header's 11 pt plus 12 pt of cell margin is the least any bound may be. The ranges were
    /// set for the English titles, which this leaves alone; a longer translation ("Veröffentlicht",
    /// "コンプライアンス") widens the column instead of ending in an ellipsis.
    static func headerFit(
        _ title: String, min: CGFloat, ideal: CGFloat, max: CGFloat? = nil
    ) -> (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        let font = NSFont.systemFont(ofSize: 11)
        let needed = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 12
        return (Swift.max(min, needed), Swift.max(ideal, needed), max.map { Swift.max($0, needed) })
    }

    /// Whether a table whose columns ask for `columns` scrolls sideways in `width`. Unknown
    /// width (before the first layout) is not scrolling.
    static func scrollsSideways(columns: [CGFloat], width: CGFloat) -> Bool {
        width > 0 && columnsWidth(columns) > width
    }
}

extension View {
    /// Sizes a `Table` in a `PageScaffold` to its rows, up to the visible height of the page.
    /// `columns` is the table's column ideals: the sideways scroller's allowance is kept only
    /// while they do not fit the table's width. A wide window fits them, and the allowance then
    /// showed as an empty band under the last row. Omit it for a table that always fits.
    func pageTableHeight(
        rows: Int, rowHeight: CGFloat = PageTableMetrics.rowHeight, columns: [CGFloat] = []
    ) -> some View {
        modifier(PageTableHeightModifier(rows: rows, rowHeight: rowHeight, columns: columns))
    }
}

private struct PageTableHeightModifier: ViewModifier {
    let rows: Int
    let rowHeight: CGFloat
    let columns: [CGFloat]
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .containerRelativeFrame(.vertical, alignment: .top) { viewport, _ in
                let scrolls = PageTableMetrics.scrollsSideways(columns: columns, width: width)
                return PageTableMetrics.height(
                    rows: rows, rowHeight: rowHeight, scrollsSideways: scrolls, viewport: viewport)
            }
    }
}
