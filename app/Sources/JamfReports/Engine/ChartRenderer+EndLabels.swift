import Foundation
import CoreGraphics

extension ChartRenderer {

    /// The longest a line-end name runs before it is cut with an ellipsis.
    static let endLabelCap: CGFloat = 170

    /// One series named at the end of its line: a swatch in the line's colour and the name in
    /// ink, so it reads on white whatever the line's own colour is.
    struct EndLabel: Sendable {
        let text: String
        let color: CGColor
        let swatch: CGRect
        /// The text's left edge and its vertical centre.
        let origin: CGPoint
        /// Swatch and text together, for the overlap checks in tests.
        let rect: CGRect
    }

    /// The width the plot gives up on the right so the longest of `names`, cut at
    /// `endLabelCap`, ends inside the image's padding. Zero with no names.
    static func endLabelInset(_ names: [String], size: CGSize) -> CGFloat {
        let widest = names.map { textWidth($0, fontSize: Style.legendFont) }.max() ?? 0
        return min(widest, endLabelCap, size.width * 0.25).rounded(.up)
    }

    /// Each series' name just right of its last point. Heights are spread so no two touch and
    /// kept inside the plot by `PatchView.spreadLabels`, as the Patch velocity chart's end
    /// labels are.
    static func endLabels(
        series: [ChartSeries], ends: [(index: Int, point: CGPoint)], plot: CGRect, size: CGSize
    ) -> [EndLabel] {
        let height = lineHeight(Style.legendFont)
        // `spreadLabels` moves labels apart upward from small to large, so screen y is negated.
        let spread = PatchView.spreadLabels(
            ends.map { Double(-$0.point.y) }, minGap: Double(height + 2),
            range: Double(-(plot.maxY - height / 2))...Double(-(plot.minY + height / 2)))
        return zip(ends, spread).map { end, placed in
            let s = series[end.index]
            let y = CGFloat(-placed)
            let swatchX = end.point.x + 8
            let textX = swatchX + Style.swatch + Style.swatchGap
            let room = size.width - Style.pad - textX
            let text = fitted(s.label, fontSize: Style.legendFont,
                              maxWidth: min(endLabelCap, room))
            let width = textWidth(text, fontSize: Style.legendFont)
            return EndLabel(
                text: text, color: s.color,
                swatch: CGRect(x: swatchX, y: y - Style.swatch / 2, width: Style.swatch,
                               height: Style.swatch),
                origin: CGPoint(x: textX, y: y),
                rect: CGRect(x: swatchX, y: y - height / 2, width: textX + width - swatchX,
                             height: height))
        }
    }

    static func drawEndLabels(ctx: CGContext, labels: [EndLabel]) {
        for label in labels {
            ctx.setFillColor(label.color)
            ctx.fill(label.swatch)
            drawText(ctx: ctx, text: label.text, at: label.origin, fontSize: Style.legendFont,
                     color: ink, alignment: .left)
        }
    }
}
