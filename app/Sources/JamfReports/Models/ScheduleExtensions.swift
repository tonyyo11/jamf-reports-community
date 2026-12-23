import Foundation

extension Schedule {
    /// Plain-language summary of this schedule's cadence and mode.
    func plainLanguageSummary(locale: Locale = .autoupdatingCurrent) -> String {
        let modeSummary: String
        switch mode {
        case .snapshotOnly:
            modeSummary = L("collects snapshots only")
        case .jamfCLIOnly:
            modeSummary = L("builds a workbook from cached data")
        case .jamfCLIFull:
            modeSummary = L("collects snapshots and builds a workbook")
        case .backup:
            modeSummary = L("backs up Jamf Pro configuration objects")
        }
        // A cadence shown as stored ("manual") still starts the line with a capital.
        let cadence = ScheduleCadenceText.shown(schedule, locale: locale)
        let capitalized = cadence.prefix(1).uppercased() + cadence.dropFirst()
        return L("\(capitalized) — \(modeSummary)")
    }

    /// True if this schedule predates PR-20 and should show migration nudge.
    /// Pre-PR-20 plists lack the --mode flag and get defaulted to .jamfCLIOnly.
    /// Since PR-21 changed the meaning of .jamfCLIOnly (from collect+generate to generate-only),
    /// legacy plists need re-saving to migrate to explicit mode selection.
    var needsMigrationNudge: Bool {
        // If the schedule has an explicit launchAgentLabel, we can check the underlying plist
        // for presence of the --mode flag. However, for simplicity, we'll use a heuristic:
        // schedules with mode .jamfCLIOnly that were created before PR-20 would not have
        // explicitly chosen that mode, so they likely need migration.
        //
        // Since we can't easily distinguish between explicitly chosen .jamfCLIOnly and
        // defaulted .jamfCLIOnly from the Schedule model alone, we'll use the presence
        // of a launchAgentLabel as a proxy for "this was parsed from a plist" and
        // combine that with .jamfCLIOnly mode as the signal.
        return mode == .jamfCLIOnly && launchAgentLabel != nil
    }
}