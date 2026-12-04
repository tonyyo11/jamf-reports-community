import Foundation
import Observation

/// How much a chart says besides its data (`charts.story`). Definition-change markers are drawn
/// at every level: they keep a chart from misleading, so they are not storytelling.
enum ChartStory: String, CaseIterable, Sendable {
    /// The data, a colour legend and the definition markers.
    case plain
    /// Adds the takeaway sentence, the shading past an alert level, Patch velocity's milestone
    /// diamonds and line-end labels.
    case guided
    /// Adds the high and low points, the largest change between two days, and how much of a
    /// ranked list its top entries hold.
    case annotated

    static let standard: ChartStory = .guided

    /// A typed value, trimmed and in any case; nil for anything else.
    init?(typed: String) {
        self.init(rawValue: typed.trimmingCharacters(in: .whitespaces).lowercased())
    }

    var tellsTakeaway: Bool { self != .plain }
    var annotates: Bool { self == .annotated }
}

/// The colours a chart's categories take (`charts.palette`). The compliance bands are the same
/// in both: they already stay apart for colour-blind readers.
enum ChartColourSet: String, CaseIterable, Sendable {
    case standard
    /// Fewer hues, each told apart from the others for red-green and blue-yellow colour
    /// blindness (`ChartColourVisionTests`).
    case colourBlindSafe = "colour_blind_safe"

    /// A typed value: `colour_blind_safe` or `color_blind_safe`, with `_`, `-` or spaces, in
    /// any case; nil for anything else.
    init?(typed: String) {
        let key = typed.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "color", with: "colour")
        self.init(rawValue: key)
    }
}

extension ChartsConfig {
    /// `story`, or the standard level when absent or not one of the three.
    var resolvedStory: ChartStory { story?.value.flatMap(ChartStory.init(typed:)) ?? .standard }
    /// `palette`, or the standard colours when absent or not one of the two.
    var resolvedColourSet: ChartColourSet {
        palette?.value.flatMap(ChartColourSet.init(typed:)) ?? .standard
    }
}

extension ReportConfig {
    var chartStory: ChartStory { charts?.resolvedStory ?? .standard }
    var chartColourSet: ChartColourSet { charts?.resolvedColourSet ?? .standard }
}

/// The colour set the app's screens draw with: the active workspace's `charts.palette`.
/// Observable, so a view whose body read a chart colour redraws when it changes. Report
/// generation does not read it: it binds `ChartPalette.reportColourSet` to its own config.
final class ChartColourState: Observable, @unchecked Sendable {
    static let shared = ChartColourState()

    private let registrar = ObservationRegistrar()
    private let lock = NSLock()
    private var stored: ChartColourSet = .standard

    var colourSet: ChartColourSet {
        get {
            registrar.access(self, keyPath: \.colourSet)
            return lock.withLock { stored }
        }
        set {
            guard newValue != lock.withLock({ stored }) else { return }
            registrar.withMutation(of: self, keyPath: \.colourSet) {
                lock.withLock { stored = newValue }
            }
        }
    }
}
