import Foundation

/// A schedule's cadence as a sentence on screen. The stored cadence string ("Daily 06:00",
/// "Mon 06:00", "5th 06:00") is a value the launch-agent writer parses and the CLI prints, so it
/// never changes; this reads it back through that same parser and says it in the app's language,
/// with the time in the Mac's region.
enum ScheduleCadenceText {
    /// The cadence in `stored` as one sentence, or `stored` itself when the launch-agent writer
    /// cannot read it ("manual", "Disabled", a hand-built cadence): a text it cannot say is shown
    /// as it was written, never dropped.
    nonisolated static func shown(
        _ stored: String, locale: Locale = .autoupdatingCurrent
    ) -> String {
        guard let intervals = try? LaunchAgentWriter.calendarIntervals(for: stored),
              let first = intervals.first,
              let hour = first["Hour"], let minute = first["Minute"] else {
            return severalAWeek(stored, locale: locale) ?? stored
        }
        let clock = time(hour: hour, minute: minute, locale: locale)
        if intervals.count > 1 { return L("Every weekday at \(clock)") }
        if let weekday = first["Weekday"], (0...6).contains(weekday) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Localization.languageLocale
            return L("Every \(calendar.weekdaySymbols[weekday]) at \(clock)")
        }
        if let day = first["Day"] { return L("Day \(day) of each month at \(clock)") }
        return L("Daily at \(clock)")
    }

    /// "5× weekly · Mon 08:00" is how a launch agent with several weekly times is read back, and
    /// no cadence the writer takes: only the first time is in it.
    private nonisolated static func severalAWeek(_ stored: String, locale: Locale) -> String? {
        guard stored.contains("×"),
              let match = stored.firstMatch(of: #/(\d{2}):(\d{2})/#),
              let hour = Int(match.1), let minute = Int(match.2) else { return nil }
        return L("Multiple times per week at \(time(hour: hour, minute: minute, locale: locale))")
    }

    /// A time of day in the Mac's region ("14:05" or "2:05 PM"). The zone is fixed so a daylight
    /// saving change never moves the printed time.
    nonisolated static func time(
        hour: Int, minute: Int, locale: Locale = .autoupdatingCurrent
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let moment = calendar.date(from: DateComponents(
            year: 2001, month: 1, day: 1, hour: hour, minute: minute)) else {
            return "\(hour):\(minute)"
        }
        return moment.formatted(Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, timeZone: .gmt))
    }

    /// The time left, in the app's language: "2d 3h 5m", "2日3時間5分". Seconds are dropped.
    nonisolated static func remaining(
        seconds: Int, locale: Locale = Localization.languageLocale
    ) -> String {
        let style = Duration.UnitsFormatStyle(
            allowedUnits: [.days, .hours, .minutes], width: .narrow, zeroValueUnits: .hide,
            fractionalPart: .hide(rounded: .down)).locale(locale)
        return Duration.seconds(seconds).formatted(style)
    }
}
