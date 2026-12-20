import Foundation

/// Where the figures under a chart came from, worded for the footer of an image that can leave
/// the machine. A summary carries a `source` string; it is a stored value, so one this app does
/// not know is said as "saved summaries" and never copied onto an image.
enum FigureSource {
    static let jamfCLI = "jamf-cli snapshots"
    static let demo = "demo data"
    static let csv = "CSV export"
    static let saved = "saved summaries"

    /// The source a chart footnote names: the report command it reads, or demo data in the demo
    /// workspace, whose figures no command produced.
    static func named(_ live: String, demo isDemo: Bool) -> String { isDemo ? demo : live }

    /// `name(of:demo:)` for the days a chart draws. A day without a figure for the chart's metric
    /// is not drawn, so its source is not named.
    static func name(
        of summaries: [DailySummary], drawnOn days: [Date], demo isDemo: Bool = false
    ) -> String {
        let drawn = Set(days)
        return name(of: summaries.filter { drawn.contains($0.parsedDate) }, demo: isDemo)
    }

    /// The sources of `summaries`, each named once and joined by " + ": jamf-cli first, then the
    /// CSV export, demo data and any unknown value. Demo mode says demo data whatever the days
    /// carry, since a demo chart is drawn from demo series. No summaries name nothing known.
    static func name(of summaries: [DailySummary], demo isDemo: Bool = false) -> String {
        name(ofSources: Set(summaries.map(\.source)), demo: isDemo)
    }

    /// `name(of:demo:)` for stored source values already read off the days a chart draws.
    static func name(ofSources stored: Set<String>, demo isDemo: Bool = false) -> String {
        if isDemo { return demo }
        let known = [("jamf-cli", jamfCLI), ("csv", csv), ("demo", demo)]
        let names = known.filter { stored.contains($0.0) }.map(\.1)
            + (stored.isSubset(of: known.map(\.0)) ? [] : [saved])
        return names.isEmpty ? saved : names.joined(separator: " + ")
    }
}
