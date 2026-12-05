import Foundation

/// What `charts.story: annotated` labels on a line: its highest and lowest points and its
/// largest change from one point to the next. A change never spans a segment break (a gap in
/// the history or a changed definition), so it compares two days measured the same way.
struct TrendHighlights: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let date: Date
        let value: Double
    }

    let high: Point
    let low: Point
    /// The two joined points the largest move ran between; nil with no two joined points or no
    /// move at all.
    let largestChange: (from: Point, to: Point)?

    static func == (a: TrendHighlights, b: TrendHighlights) -> Bool {
        a.high == b.high && a.low == b.low && a.largestChange?.from == b.largestChange?.from
            && a.largestChange?.to == b.largestChange?.to
    }

    /// How many of `values` sit past an alert level: under it for a `below` rule, over it for
    /// an `above` one. A value on the level is not past it, as the alert does not fire there.
    static func countPast(_ values: [Double], threshold: Double, below: Bool) -> Int {
        values.filter { below ? $0 < threshold : $0 > threshold }.count
    }

    /// Nil with fewer than two points, or when every point has the same value (a flat line
    /// has no high or low worth a label). `segments` is one index per point, as the chart draws
    /// them; equal indices are joined. The latest of equal highs, lows or changes is taken.
    static func compute(_ points: [Point], segments: [Int]) -> TrendHighlights? {
        guard points.count >= 2,
              let high = points.last(where: { $0.value == points.map(\.value).max() }),
              let low = points.last(where: { $0.value == points.map(\.value).min() }),
              high.value != low.value else { return nil }
        var largest: (from: Point, to: Point)?
        for index in points.indices.dropFirst()
        where segments.indices.contains(index) && segments[index] == segments[index - 1] {
            let move = abs(points[index].value - points[index - 1].value)
            if move > 0, move >= abs((largest?.to.value ?? 0) - (largest?.from.value ?? 0)) {
                largest = (points[index - 1], points[index])
            }
        }
        return TrendHighlights(high: high, low: low, largestChange: largest)
    }
}
