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

    /// The sources of `summaries`, each named once and joined by " + ": jamf-cli first, then the
    /// CSV export, demo data and any unknown value. Demo mode says demo data whatever the days
    /// carry, since a demo chart is drawn from demo series. No summaries name nothing known.
    static func name(of summaries: [DailySummary], demo isDemo: Bool = false) -> String {
        if isDemo { return demo }
        let stored = Set(summaries.map(\.source))
        let known = [("jamf-cli", jamfCLI), ("csv", csv), ("demo", demo)]
        let names = known.filter { stored.contains($0.0) }.map(\.1)
            + (stored.isSubset(of: known.map(\.0)) ? [] : [saved])
        return names.isEmpty ? saved : names.joined(separator: " + ")
    }
}
