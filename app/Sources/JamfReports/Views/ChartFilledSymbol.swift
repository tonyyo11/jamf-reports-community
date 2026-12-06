import Charts
import SwiftUI

extension ChartContent {
    /// A line's point, filled. A `LineMark` strokes its `.symbol(_:)` with the line's own width,
    /// which leaves a hole once the symbol is a few times wider than the line. `area` is in
    /// square points, as `.symbolSize(_:)` takes it.
    func filledSymbol<S: ChartSymbolShape>(
        _ shape: S, color: Color, area: CGFloat
    ) -> some ChartContent {
        let side = area.squareRoot()
        return symbol { shape.fill(color).frame(width: side, height: side) }
    }
}
