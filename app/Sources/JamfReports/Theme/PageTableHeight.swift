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
    /// A Backups row: a two-line label cell and the row's buttons (measured 37 apart). A row with
    /// two notes is about 13 taller and scrolls a little sooner.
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
    /// The width a table on a page at `PageScaffold.minSupportedWidth` has: the page less its
    /// padding and the 17 pt the vertical scroller takes once the page is taller than the window
    /// (tables and cards end at x 595, not 612, in the 640 pt renders of 2026-12-18). A card
    /// around the table takes its own padding off this.
    static let pageTableWidth: CGFloat =
        PageScaffold<EmptyView>.minSupportedWidth - 2 * Theme.Metrics.pagePadH - 17

    /// The width a table's columns ask for: their ideals, 17 pt of cell spacing each and the
    /// table's 7 pt leading inset (every divider in the 2026-12-18 renders sits there; the
    /// 16 pt once assumed here left Patch's last column clipped). A table scrolls sideways when
    /// this is more than its card, and not otherwise.
    static func columnsWidth(_ ideals: [CGFloat]) -> CGFloat {
        ideals.isEmpty ? 0 : ideals.reduce(0, +) + CGFloat(ideals.count) * 17 + 7
    }

    /// A string's width in `font`, with `kern` after each character as `.tracking` draws it.
    static func textWidth(_ text: String, font: NSFont, kern: CGFloat = 0) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font, .kern: kern]).width)
    }

    /// The widest `Pill` among `labels`: its capitals in mono 10.5 pt semibold at 0.6 tracking
    /// and 16 pt of padding, plus the Differentiate Without Color glyph and its 4 pt gap when
    /// `glyph` is set. A pill given an `icon:` always draws it: pass those as `icons`.
    static func pillWidth(_ labels: [String], glyph: Bool = false, icons: [String] = []) -> CGFloat {
        let font = NSFont(name: "IBMPlexMono-SemiBold", size: 10.5)
            ?? .monospacedSystemFont(ofSize: 10.5, weight: .semibold)
        let text = labels.map { textWidth($0.screenCaps, font: font, kern: 0.6) }.max() ?? 0
        return text + 16 + (glyph || !icons.isEmpty ? symbolWidth(icons) + 4 : 0)
    }

    /// A column or row gutter of pills drawn from `labels`: the widest of them, never narrower
    /// than `floor` (the width set for English, which stays) nor, with a `title`, than its header.
    static func pillColumn(
        _ labels: [String], floor: CGFloat = 0, title: String? = nil, glyph: Bool,
        icons: [String] = [], sortable: Bool = false
    ) -> CGFloat {
        let pill = max(floor, pillWidth(labels, glyph: glyph, icons: icons))
        return title.map { headerFit($0, min: pill, ideal: pill, sortable: sortable).ideal } ?? pill
    }

    /// The widest of the Pill's status glyphs and `icons` at 9 pt semibold.
    private static func symbolWidth(_ icons: [String]) -> CGFloat {
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        return (["checkmark.circle.fill", "exclamationmark.triangle.fill", "xmark.octagon.fill"]
            + icons)
            .compactMap {
                NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                    .withSymbolConfiguration(config)?.size.width
            }
            .max().map(ceil) ?? 9
    }

    /// What a header's sort chevron takes beside the title.
    static let sortIndicatorWidth: CGFloat = 16

    /// A column's width range with its header title kept whole: the title's width at the table
    /// header's 11 pt plus 12 pt of cell margin is the least any bound may be. The ranges were
    /// set for the English titles, which this leaves alone; a longer translation ("Veröffentlicht",
    /// "コンプライアンス") widens the column instead of ending in an ellipsis. A `sortable`
    /// column also keeps room for the sort chevron its header draws once it is the sorted one:
    /// "Members" ended in "Memb…" at 64 pt (2026-12-18 render).
    static func headerFit(
        _ title: String, min: CGFloat, ideal: CGFloat, max: CGFloat? = nil, sortable: Bool = false
    ) -> (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        // The sorted column's title is drawn bold, 3 to 8 pt wider in the longer languages.
        let font: NSFont = sortable ? .boldSystemFont(ofSize: 11) : .systemFont(ofSize: 11)
        let needed = textWidth(title, font: font) + 12 + (sortable ? sortIndicatorWidth : 0)
        return (Swift.max(min, needed), Swift.max(ideal, needed), max.map { Swift.max($0, needed) })
    }

    /// The widest of `texts` in a table cell's 13 pt system font, plus the same 12 pt of cell
    /// margin a header title gets.
    static func cellWidth<S: Sequence<String>>(_ texts: S) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return (texts.map { textWidth($0, font: font) }.max() ?? 0) + 12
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

/// What a table cell says to a person who cannot read its dash or its cut-off text. One place
/// decides both, so a cell that gains a tooltip or a dash label cannot drift from its siblings.
enum TableCellText {
    static let dash = "—"

    /// VoiceOver's label for a cell showing `shown`: "Not available" for the dash, "None" where
    /// the dash means there is nothing to report (no error, nothing set), nil for any other text,
    /// which reads as it is. `nothing` comes from the row's own evidence, not a literal: a
    /// value missing because the source did not give it is unknown, not absent.
    static func spoken(_ shown: String, nothing: Bool = false) -> String? {
        guard shown == dash else { return nil }
        return nothing ? L("None") : L("Not available")
    }

    /// The tooltip of a cell showing `shown`: the whole value, where the cell cuts or shortens
    /// it (`whole`, else the text itself). A dash has none, so VoiceOver does not read a
    /// tooltip after "Not available".
    static func hover(_ shown: String, whole: String? = nil) -> String {
        shown == dash ? "" : whole ?? shown
    }
}

extension View {
    /// A table cell that shows "—" where it has no value: VoiceOver says "Not available", not
    /// the name of the dash, or "None" where the dash means there is nothing to report (no
    /// error, nothing set). Any other text is left to read as it is.
    @ViewBuilder
    func spokenDash(_ shown: String, nothing: Bool = false) -> some View {
        if let label = TableCellText.spoken(shown, nothing: nothing) {
            accessibilityLabel(label)
        } else {
            self
        }
    }

    /// A text cell of a table: its whole value on hover, which the narrowest window may cut,
    /// and its dash spoken. Every text cell of a sortable table goes through this.
    func tableCellText(_ shown: String, whole: String? = nil, nothing: Bool = false)
        -> some View {
        help(TableCellText.hover(shown, whole: whole)).spokenDash(shown, nothing: nothing)
    }
}
