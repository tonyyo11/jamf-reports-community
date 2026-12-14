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
    /// A row whose text wraps to two lines (the Health Audit findings at the minimum width). An
    /// estimate, not yet measured: check the last row against a blank strip in a render.
    static let wrappedRowHeight: CGFloat = 40
    /// The Overview Recent Activity rows, which render at about 26 (measured on beta 2908);
    /// sized at `richRowHeight` the table drew a blank strip under its last Mac.
    static let activityRowHeight: CGFloat = 26
    /// The horizontal scroller a table shows when its columns are wider than the card; it sits
    /// over the last row unless the height leaves room (a one-row Failed Plans table and a
    /// six-Mac Devices table both lost their last row to it). A table that does not scroll
    /// sideways keeps a thin strip under its last row.
    static let scrollerAllowance: CGFloat = 16
    /// What a page keeps back from the viewport for the card's title and the page's padding, so
    /// a table at its limit still ends above the bottom edge.
    static let reserved: CGFloat = 120

    /// The table's own height when every row is shown, never less than one row's.
    static func contentHeight(rows: Int, rowHeight: CGFloat = rowHeight) -> CGFloat {
        headerHeight + rowInsets + scrollerAllowance + CGFloat(max(rows, 1)) * rowHeight
    }

    /// Every row when they fit in the viewport, otherwise one screenful that scrolls inside.
    /// A table in a `ScrollView` is not offered the page's height, so with a fixed
    /// `minHeight` it showed seven rows and left the rest of a tall window empty; stopping at
    /// the rows it has keeps a short list from drawing empty striped rows.
    static func height(
        rows: Int, rowHeight: CGFloat = rowHeight, viewport: CGFloat
    ) -> CGFloat {
        let content = contentHeight(rows: rows, rowHeight: rowHeight)
        guard viewport.isFinite, viewport > 0 else { return content }
        let screenful = max(viewport - reserved, contentHeight(rows: 3, rowHeight: rowHeight))
        return min(content, screenful)
    }
}

extension View {
    /// Sizes a `Table` in a `PageScaffold` to its rows, up to the visible height of the page.
    func pageTableHeight(rows: Int, rowHeight: CGFloat = PageTableMetrics.rowHeight) -> some View {
        containerRelativeFrame(.vertical, alignment: .top) { viewport, _ in
            PageTableMetrics.height(rows: rows, rowHeight: rowHeight, viewport: viewport)
        }
    }
}
